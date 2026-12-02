#!/usr/bin/env python3
"""Real Chromium CTAP2 + native device signing + loopback HTTPS API + PostgreSQL."""
import base64
import json
import secrets
import subprocess
import sys
import tempfile
import time
import urllib.parse
import urllib.request
import uuid
from pathlib import Path

from playwright.sync_api import sync_playwright
import live_browser as live

sys.path.insert(0, str(live.ROOT / "tests/crypto"))
from process_spike import Device


def proof(device, ceremony, challenge):
    raw = base64.urlsafe_b64decode(challenge + "=" * (-len(challenge) % 4))
    payload = f"securemesh/passkey/{ceremony}/1/{base64.b64encode(raw).decode()}"
    return device.call("sign", payload=base64.b64encode(payload.encode()).decode())["signature"]


def exercise(directory, site, api_port, pin, database):
    name = "test_" + uuid.uuid4().hex[:12]
    password = secrets.token_urlsafe(34)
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

        request("/v1/auth/register", {"username": name, "email": name+"@securemesh.test", "password": password}, status=202)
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

        def password_session(secret):
            challenge = request("/v1/auth/challenge", {"username": name, "deviceId": trusted.identity})
            return request("/v1/auth/login", {"username": name, "password": secret, "deviceId": trusted.identity,
                "publicKey": trusted.public, "challengeId": challenge["challengeId"],
                "signature": trusted.call("sign", payload=challenge["payload"])["signature"]})

        session = password_session(password)
        access = session["accessToken"]
        me = request("/v1/users/me", token=access, method="GET")
        prefix = "/v2/auth/passkeys"
        assert request(prefix+"/capabilities", method="GET") == {"enabled": True, "bootstrapOnlyRegistration": True, "origin": site, "rpId": "localhost", "androidOrigins": []}

        def enroll(label):
            opts = request(prefix+"/enroll/options", {}, access)
            cred = page.evaluate("""async o => (await navigator.credentials.create({
                publicKey: PublicKeyCredential.parseCreationOptionsFromJSON(o)
            })).toJSON()""", opts["publicKey"])
            finish = {"name": label, "challengeId": opts["challengeId"], "credential": cred,
                      "proof": proof(trusted, "enroll", opts["publicKey"]["challenge"])}
            request(prefix+"/enroll/finish", finish, access, status=204)
            request(prefix+"/enroll/finish", finish, access, status=400)
            return cred

        request("/v1/users/me/security-email", {"enabled":True}, access, method="PUT")
        a = authenticator()
        enroll("Первый ключ")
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
        pending = request(prefix+"/login/finish", assertion(other, False))
        assert pending["deviceId"] == other.identity and pending["trustState"] == "DEVICE_PENDING_TRUST"
        request(prefix+"/enroll/options", {}, pending["accessToken"], status=403)
        before_recovery = assertion(trusted, True)
        reset_password = secrets.token_urlsafe(34)
        request("/v1/auth/recovery/request", {"email":name+"@securemesh.test"}, status=202)
        reset_token = live.verification_token(name+"@securemesh.test", "SecureMesh account recovery")
        sql("UPDATE verification_email_budget SET attempts=60,hour_started_at=date_trunc('hour',now(),'UTC')")
        request("/v1/auth/recovery/complete", {"username":name, "token":reset_token, "password":reset_password}, status=204)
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
        request(prefix+"/"+keys[1]["id"], token=access, status=204, method="DELETE")
        request("/v1/users/me", token=rotated["accessToken"], status=401, method="GET")
        request(prefix+"/login/finish", assertion(trusted, True), status=401)
        assert [k["name"] for k in request(prefix, token=access, method="GET")["passkeys"]] == ["Первый ключ"]
        # Explicitly age only the account authentication time on the disposable account.
        sql("UPDATE sessions SET strong_auth_at=now()-interval '6 minutes' WHERE device_id='"+str(uuid.UUID(trusted.identity))+"'")
        rotated_password = request("/v1/auth/refresh", {"token":session["refreshToken"]})
        access = rotated_password["accessToken"]
        request(prefix+"/enroll/options", {}, access, status=403)
        request(prefix+"/"+keys[0]["id"], token=access, method="DELETE", status=403)
        print("PASS Chromium CTAP2: two credentials, exact HTTPS origin, challenge single-use under concurrent finish, existing device reentry, new device pending, stale enrollment after refresh, email reset invalidates in-flight ceremony, rotated-family revocation, optional passkey notice and transactional recovery-completion notice")


if __name__ == "__main__":
    with tempfile.TemporaryDirectory() as tmp, live.postgres_database() as db:
        with live.origins(Path(tmp), db, passkeys=True) as args:
            exercise(Path(tmp), *args, db)
