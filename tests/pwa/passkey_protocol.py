#!/usr/bin/env python3
"""Real Chromium CTAP2 + native device signing + loopback HTTPS API + PostgreSQL."""
import base64
import json
import os
import secrets
import subprocess
import sys
import tempfile
import time
import urllib.parse
import urllib.request
import uuid
from unittest.mock import patch
from pathlib import Path

from playwright.sync_api import sync_playwright
import live_browser as live

sys.path.insert(0, str(live.ROOT / "tests/crypto"))
from process_spike import Device


def proof(device, ceremony, challenge):
    raw = base64.urlsafe_b64decode(challenge + "=" * (-len(challenge) % 4))
    payload = f"securemesh/passkey/{ceremony}/1/{base64.b64encode(raw).decode()}"
    return device.call("sign", payload=base64.b64encode(payload.encode()).decode())["signature"]


def exercise(directory, site, api_port, pin, database, mode):
    name = "test_" + uuid.uuid4().hex[:12]
    account_api = "/v1/auth" if mode == "legacy" else "/v2/auth"
    secret_field = "password" if mode == "legacy" else "credential"
    def new_secret():
        return secrets.token_urlsafe(34) if mode == "legacy" else base64.b64encode(secrets.token_bytes(32)).decode()
    password = new_secret()
    trusted = Device(directory)
    with sync_playwright() as pw, live.launch_browser(pw, "chromium", site, api_port, pin, None) as (browser, options):
        context = browser.new_context(**options)
        page = context.new_page()
        page.goto(site + "/app/profile.html")
        cdp = context.new_cdp_session(page)
        cdp.send("WebAuthn.enable")

        def authenticator():
            return cdp.send("WebAuthn.addVirtualAuthenticator", {"options": {
                "protocol": "ctap2", "transport": "internal", "hasResidentKey": True,
                "hasUserVerification": True, "isUserVerified": True
            }})["authenticatorId"]

        def request(path, data=None, token=None, status=200, method="POST"):
            answer = page.evaluate("""async ({url, data, token, method}) => {
                const headers = {};
                if (token) headers.Authorization = "Bearer " + token;
                if (data !== null) headers["Content-Type"] = "application/json";
                const r = await fetch(url, {method, headers, body: data === null ? undefined : JSON.stringify(data)});
                return {status:r.status, text:await r.text()};
            }""", {"url": live.API_ORIGIN + path, "data": data, "token": token, "method": method})
            assert answer["status"] == status, (path, answer["status"], status)
            if answer["text"]:
                return json.loads(answer["text"])

        registration = {"username": name, "email": name+"@securemesh.test", secret_field: password, "displayName": "Test"}
        if mode == "bootstrap":
            registration["bootstrapOnly"] = True
            request(account_api+"/register", registration, status=400)
            request("/v2/auth/passkeys/register", registration, status=202)
        else:
            request(account_api+"/register", registration, status=202)
        request("/v1/auth/verify-email", {"token": live.verification_token(name+"@securemesh.test")}, status=204)
        def sql(query):
            db_name = database.split(";Database=")[1].split(";")[0]
            return subprocess.check_output(["psql","-XAtq","-v","ON_ERROR_STOP=1","-d",db_name], env=live.postgres_environment(),
                input=query, text=True).strip()

        def notice(subject):
            search = urllib.parse.urlencode({"query":"to:"+name+"@securemesh.test"})
            deadline = time.monotonic() + 15
            while time.monotonic() < deadline:
                with urllib.request.urlopen(f"{live.MAIL_ORIGIN}/api/v1/search?{search}", timeout=3) as response:
                    rows = [r for r in json.load(response)["messages"] if r["Subject"] == subject]
                if rows:
                    assert len(rows) == 1
                    with urllib.request.urlopen(f"{live.MAIL_ORIGIN}/api/v1/message/{rows[0]['ID']}", timeout=3) as response:
                        mail = json.load(response)
                    assert mail["To"][0]["Address"] == name+"@securemesh.test"
                    assert not mail["HTML"] and not mail["Attachments"] and "SecureMesh" in mail["Text"]
                    assert name not in mail["Text"] and trusted.identity not in mail["Text"] and "https://" not in mail["Text"]
                    return
                time.sleep(.1)
            raise AssertionError("Missing account-change notification")

        def password_session(secret, device=trusted, status=200):
            challenge = request("/v1/auth/challenge", {"username": name, "deviceId": device.identity})
            return request(account_api+"/login", {"username": name, secret_field: secret, "deviceId": device.identity,
                "publicKey": device.public, "challengeId": challenge["challengeId"],
                "signature": device.call("sign", payload=challenge["payload"])["signature"]}, status=status)

        session = password_session(password)
        access = session["accessToken"]
        me = request("/v1/users/me", token=access, method="GET")
        prefix = "/v2/auth/passkeys"
        assert request(prefix+"/capabilities", method="GET") == {"enabled": True, "bootstrapOnlyRegistration": True, "accountRemoval": True, "origin": site, "rpId": "localhost", "androidOrigins": []}

        def enroll(label, first=False):
            opts = request(prefix+"/enroll/options", {}, access)
            cred = page.evaluate("""async o => (await navigator.credentials.create({
                publicKey: PublicKeyCredential.parseCreationOptionsFromJSON(o)
            })).toJSON()""", opts["publicKey"])
            finish = {"name": label, "challengeId": opts["challengeId"], "credential": cred,
                      "proof": proof(trusted, "enroll", opts["publicKey"]["challenge"])}
            if first and mode == "bootstrap":
                password_session(password, Device(directory), status=401)
                # Fail after the credential insert, before commit, on this isolated database.
                sql("""CREATE FUNCTION reject_fixture_notice() RETURNS trigger LANGUAGE plpgsql AS
                    $$ BEGIN RAISE EXCEPTION 'fixture write failure'; END $$;
                    CREATE TRIGGER reject_fixture_notice BEFORE INSERT ON verification_email_queue
                    FOR EACH ROW EXECUTE FUNCTION reject_fixture_notice()""")
                try:
                    request(prefix+"/enroll/finish", finish, access, status=503)
                    assert request(prefix, token=access, method="GET")["passkeys"] == []
                    assert password_session(password)["deviceId"] == trusted.identity
                finally:
                    sql("DROP TRIGGER reject_fixture_notice ON verification_email_queue; DROP FUNCTION reject_fixture_notice()")
            if first and mode == "bootstrap":
                statuses = page.evaluate("""async ([url, body, access]) => Promise.all([0,1].map(async () =>
                    (await fetch(url, {method:"POST", headers:{"Content-Type":"application/json",
                        Authorization:"Bearer "+access}, body:JSON.stringify(body)})).status))""",
                    [live.API_ORIGIN + prefix+"/enroll/finish", finish, access])
                assert sorted(statuses) == [204,400], statuses
            else:
                request(prefix+"/enroll/finish", finish, access, status=204)
            request(prefix+"/enroll/finish", finish, access, status=400)
            return cred

        request("/v1/users/me/security-email", {"enabled":True}, access, method="PUT")
        a = authenticator()
        enroll("Первый ключ", first=True)
        password_session(password, status=401 if mode == "bootstrap" else 200)
        cdp.send("WebAuthn.removeVirtualAuthenticator", {"authenticatorId": a})
        authenticator()
        enroll("Второй ключ")
        notice("SecureMesh: изменены ключи входа")
        request("/v1/users/me/security-email", {"enabled":False}, access, method="PUT")
        keys = request(prefix, token=access, method="GET")["passkeys"]
        assert [k["name"] for k in keys] == ["Первый ключ", "Второй ключ"]

        def assertion(device, existing):
            start = {"username":name, "deviceId":device.identity, "publicKey":device.public}
            if existing:
                start.update(expectedUserId=me["userId"], expectedTrustState="DEVICE_TRUSTED")
            opts = request(prefix+"/login/options", start)
            cred = page.evaluate("""async o => (await navigator.credentials.get({
                publicKey: PublicKeyCredential.parseRequestOptionsFromJSON(o)
            })).toJSON()""", opts["publicKey"])
            return {"challengeId":opts["challengeId"], "credential":cred,
                    "proof":proof(device,"login",opts["publicKey"]["challenge"])}

        def removal_grant(token):
            request_id = str(uuid.uuid4())
            start = request(prefix+"/remove-account/options", {"requestId":request_id}, token)
            options = start["publicKey"]
            assert options["userVerification"] == "required" and options["allowCredentials"]
            credential = page.evaluate("""async o => (await navigator.credentials.get({
                publicKey: PublicKeyCredential.parseRequestOptionsFromJSON(o)
            })).toJSON()""", options)
            # A user-bound assertion with allowCredentials can omit userHandle.
            credential["response"].pop("userHandle", None)
            finish = {"requestId":request_id, "challengeId":start["challengeId"], "credential":credential,
                      "proof":proof(trusted, "remove-account", options["challenge"])}
            request(prefix+"/remove-account/finish", {**finish, "requestId":str(uuid.uuid4())}, token, status=401)
            request(prefix+"/remove-account/finish", {**finish, "proof":proof(trusted,"login",options["challenge"])}, token, status=401)
            wrong_handle = {**credential, "response":{**credential["response"], "userHandle":"Aw"}}
            request(prefix+"/remove-account/finish", {**finish, "credential":wrong_handle}, token, status=401)
            grant = request(prefix+"/remove-account/finish", finish, token)["confirmation"]
            request(prefix+"/remove-account/finish", finish, token, status=401)
            return {"requestId":request_id,"passkeyConfirmation":grant}

        # Sign a real discoverable assertion at the same RP ID on a different HTTPS origin.
        # The second port is the loopback API from the same fixture and presents the pinned certificate.
        opts = request(prefix+"/login/options", {"username":name, "deviceId":trusted.identity,"publicKey":trusted.public})
        page.goto(f"https://localhost:{api_port}/health/ready")
        other_origin = page.evaluate("""async o => (await navigator.credentials.get({
            publicKey: PublicKeyCredential.parseRequestOptionsFromJSON(o)
        })).toJSON()""", opts["publicKey"])
        page.goto(site + "/app/profile.html")
        request(prefix+"/login/finish", {"challengeId":opts["challengeId"], "credential":other_origin,
            "proof":proof(trusted,"login",opts["publicKey"]["challenge"])}, status=400)

        successful = assertion(trusted, True)
        statuses = page.evaluate("""async ([url, body]) => Promise.all([0,1].map(async () =>
            (await fetch(url, {method:"POST", headers:{"Content-Type":"application/json"}, body:JSON.stringify(body)})).status))""",
            [live.API_ORIGIN + prefix+"/login/finish", successful])
        assert sorted(statuses) == [200,401], statuses
        request(prefix+"/login/finish", successful, status=401)
        known = request(prefix+"/login/finish", assertion(trusted, True))
        assert known["deviceId"] == trusted.identity and known["trustState"] == "DEVICE_TRUSTED"
        other = Device(directory)
        grant = removal_grant(access)
        remove = "/v1/users/me/removal"
        request(remove, {**grant, "requestId":str(uuid.uuid4())}, access, status=403)
        request(remove, grant, known["accessToken"], status=403)
        if mode == "bootstrap" and os.environ.get("SECUREMESH_TEST_REAL_PASSKEY_EXPIRY") == "1":
            time.sleep(181)
            request(remove, grant, access, status=403)
            request("/v1/users/me", token=access, method="GET")
            print("PASS passkey removal confirmation expired on the original authenticated session", flush=True)
        pending = request(prefix+"/login/finish", assertion(other, False))
        assert pending["deviceId"] == other.identity and pending["trustState"] == "DEVICE_PENDING_TRUST"
        request(prefix+"/enroll/options", {}, pending["accessToken"], status=403)
        before_recovery = assertion(trusted, True)
        reset_password = new_secret()
        request("/v1/auth/recovery/request", {"email":name+"@securemesh.test"}, status=202)
        reset_token = live.verification_token(name+"@securemesh.test", "SecureMesh account recovery")
        sql("UPDATE verification_email_budget SET attempts=60,hour_started_at=date_trunc('hour',now(),'UTC')")
        request(account_api+"/recovery/complete", {"username":name, "token":reset_token, secret_field:reset_password}, status=204)
        request(prefix+"/login/finish", before_recovery, status=401)
        request("/v1/users/me", token=access, method="GET", status=401)
        session = password_session(reset_password)
        access = session["accessToken"]
        # Legacy workers skip the protected notice, and opt-out only cancels optional delivery.
        request("/v1/users/me/security-email", {"enabled":False}, access, method="PUT")
        assert sql("SELECT count(*) FROM verification_email_queue WHERE required_notice_owner IS NOT NULL AND credential_hash IS NULL AND next_attempt_at>now() AND notice_due_at<=now()") == "1"
        sql("UPDATE verification_email_budget SET attempts=1")
        notice("SecureMesh: доступ к аккаунту восстановлен")
        restored = request(prefix+"/login/finish", assertion(trusted, True))
        rotated = request("/v1/auth/refresh", {"token":restored["refreshToken"]})
        request("/v1/users/me", token=rotated["accessToken"], method="GET")
        grant = removal_grant(access)
        request(prefix+"/"+keys[1]["id"], token=access, status=204, method="DELETE")
        request(remove, grant, access, status=403)
        request("/v1/users/me", token=rotated["accessToken"], status=401, method="GET")
        request(prefix+"/login/finish", assertion(trusted, True), status=401)
        assert [k["name"] for k in request(prefix, token=access, method="GET")["passkeys"]] == ["Первый ключ"]
        # Explicitly age only the account authentication time on the disposable account.
        sql("UPDATE sessions SET strong_auth_at=now()-interval '6 minutes' WHERE device_id='"+str(uuid.UUID(trusted.identity))+"'")
        rotated_password = request("/v1/auth/refresh", {"token":session["refreshToken"]})
        access = rotated_password["accessToken"]
        request(prefix+"/enroll/options", {}, access, status=403)
        request(prefix+"/"+keys[0]["id"], token=access, method="DELETE", status=403)
        print(f"PASS Chromium CTAP2 ({mode} registration): two credentials, exact HTTPS origin, challenge single-use under concurrent finish, existing device reentry, new device pending, stale enrollment after refresh, email reset invalidates in-flight ceremony, rotated-family revocation, optional passkey notice, transactional recovery-completion notice, action-scoped deletion confirmation bound to request, session and active credential")


if __name__ == "__main__":
    for mode in ("bootstrap", "regular", "legacy"):
        with tempfile.TemporaryDirectory() as tmp, live.postgres_database() as db:
            with patch.dict(os.environ, {"EnableLabAccountRemoval":"true"}), live.origins(Path(tmp), db, passkeys=True) as args:
                exercise(Path(tmp), *args, db, mode)
