#!/usr/bin/env python3
"""Chromium PWA recovery against live Kestrel, PostgreSQL and Mailpit."""
import json
import re
import secrets
import tempfile
import time
import urllib.parse
import urllib.request
import uuid
from pathlib import Path

from playwright.sync_api import expect, sync_playwright

import live_browser as live


def recovery_token(email):
    query = urllib.parse.urlencode({"query": f"to:{email}"})
    deadline = time.monotonic() + 15
    while time.monotonic() < deadline:
        with urllib.request.urlopen(f"{live.MAIL_ORIGIN}/api/v1/search?{query}", timeout=3) as response:
            messages = json.load(response)["messages"]
        for message in messages:
            if "recovery" not in message.get("Subject", "").lower():
                continue
            with urllib.request.urlopen(f"{live.MAIL_ORIGIN}/api/v1/message/{message['ID']}", timeout=3) as response:
                token = json.load(response)["Text"].strip()
            assert re.fullmatch(r"[a-f0-9]{64}", token)
            return token
        time.sleep(.1)
    raise AssertionError("Mailpit did not receive the recovery email")


def browser_args(api_port, pin):
    return ["--no-proxy-server",
        f"--host-resolver-rules=MAP {live.API_HOST} 127.0.0.1:{api_port}, MAP * ~NOTFOUND, EXCLUDE 127.0.0.1",
        f"--ignore-certificate-errors-spki-list={pin}"]


def exercise(app_origin, api_port, pin, lost_reset_reply=False):
    username = "recover_" + uuid.uuid4().hex[:16]
    email = username + "@securemesh.test"
    old_password = secrets.token_urlsafe(25)
    new_password = secrets.token_urlsafe(25)
    old_sessions = []
    new_sessions = []
    recovery_requests = []

    with sync_playwright() as playwright, playwright.chromium.launch(args=browser_args(api_port, pin)) as browser:
        original = browser.new_context().new_page()
        original.set_default_timeout(25_000)
        original.on("response", lambda response: old_sessions.append(response.json())
                    if response.url == live.API_ORIGIN + "/v2/auth/login" and response.ok else None)
        original.goto(app_origin + "/app/profile.html")
        live.create_profile(original, username, old_password)
        original.locator("#register [name=email]").fill(email)
        original.locator("#register button").click()
        original.locator("#verify [name=code]").fill(live.verification_token(email))
        original.locator("#verify button").click()
        original.locator("#login button").click()
        expect(original.locator("#conversations")).to_be_visible(timeout=20_000)
        assert old_sessions and old_sessions[-1]["trustState"] == "DEVICE_TRUSTED"

        if not lost_reset_reply:
            # A conflicting address produces the same pending local state as
            # restoring a browser profile whose server registration is gone.
            # Ordinary resend must not create an account. Explicit signup can.
            retry = browser.new_context().new_page()
            retry.goto(app_origin + "/app/profile.html")
            retry_name = "retry_" + uuid.uuid4().hex[:16]
            retry_email = retry_name + "@securemesh.test"
            live.create_profile(retry, retry_name, new_password)
            retry.locator("#register [name=email]").fill(email)
            retry.locator("#register button").click()
            expect(retry.locator("#verify")).to_be_visible()
            with retry.expect_response(lambda r: r.url.endswith("/auth/resend-verification")) as resend:
                retry.locator("#resend-verification button").click()
            assert resend.value.status == 202
            retry.reload()
            retry.locator("#password").fill(new_password)
            retry.locator("#enter").click()
            retry.locator("#retry-signup summary").click()
            retry.locator("#retry-registration [name=email]").fill(retry_email)
            retry.locator("#retry-registration button").click()
            retry.locator("#verify [name=code]").fill(live.verification_token(retry_email))
            retry.locator("#verify button").click()
            retry.locator("#login button").click()
            expect(retry.locator("#conversations")).to_be_visible(timeout=20_000)
            retry.context.close()

            # A second device should reach sign-in without attempting registration.
            with browser.new_context(viewport={"width": 360, "height": 740}) as second:
                returning = second.new_page()
                registrations = []
                returning.on("request", lambda r: registrations.append(r.url)
                             if r.url.endswith("/register") else None)
                returning.goto(app_origin + "/app/profile.html")
                returning.locator("#entry-existing").check()
                returning.locator("#entry [name=username]").fill("@" + username)
                returning.locator("#password").fill(secrets.token_urlsafe(25))
                returning.locator("#entry [name=remembered]").check()
                returning.locator("#enter").click()
                returning.locator("#existing-login [name=password]").fill(old_password)
                with returning.expect_response(lambda r: r.url.endswith("/v2/auth/login")) as login:
                    returning.locator("#existing-login button").click()
                assert login.value.json()["trustState"] == "DEVICE_PENDING_TRUST"
                expect(returning.locator("#pending-help")).to_be_visible()
                expect(returning.locator("#conversations")).to_be_hidden()
                assert not registrations
                print("PASS existing account on a fresh browser reached pending trust without signup")

            duplicate = browser.new_context().new_page()
            duplicate.goto(app_origin + "/app/profile.html")
            live.create_profile(duplicate, username, new_password)
            duplicate.locator("#register [name=email]").fill(email)
            duplicate.locator("#register button").click()
            expect(duplicate.locator("#verify")).to_contain_text("Если имя или почта уже использовались")
            duplicate.locator("#existing-account summary").click()
            password_field = duplicate.locator("#existing-login [name=password]")
            password_field.fill(new_password)
            with duplicate.expect_response(lambda r: r.url.endswith("/v2/auth/login")) as rejected:
                duplicate.locator("#existing-login button").click()
            assert rejected.value.status == 401
            expect(duplicate.locator("#verify")).to_be_visible()
            password_field.fill(old_password)
            with duplicate.expect_response(lambda r: r.url.endswith("/v2/auth/login")) as signed_in:
                duplicate.locator("#existing-login button").click()
            assert signed_in.value.json()["trustState"] == "DEVICE_PENDING_TRUST"
            expect(duplicate.locator("#notice")).to_contain_text("Подтвердите новое устройство")
            expect(duplicate.locator("#conversations")).to_be_hidden()
            duplicate.context.close()

        replacement = browser.new_context().new_page()
        replacement.set_default_timeout(25_000)
        replacement.on("request", lambda request: recovery_requests.append(request.post_data_json)
                       if request.url == live.API_ORIGIN + "/v2/auth/recovery/complete" else None)
        replacement.on("response", lambda response: new_sessions.append(response.json())
                       if response.url == live.API_ORIGIN + "/v2/auth/login" and response.ok else None)
        replacement.goto(app_origin + "/app/profile.html")
        live.create_profile(replacement, username, new_password)
        expect(replacement.locator("#recovery")).to_be_visible()
        replacement.locator("#recovery summary").click()
        replacement.locator("#recovery-request [name=email]").fill(email)
        replacement.locator("#recovery-request button").click()
        expect(replacement.locator("#notice")).to_contain_text("Если адрес подтверждён")
        token = recovery_token(email)
        replacement.locator("#recovery-complete [name=code]").fill(token)
        if lost_reset_reply:
            replacement.evaluate("""() => {
              const send = window.fetch;
              window.fetch = async (...args) => {
                const reply = await send(...args);
                if (reply.ok && new URL(reply.url).pathname.endsWith('/recovery/complete')) {
                  window.fetch = send;
                  throw new TypeError('Fixture dropped reset confirmation');
                }
                return reply;
              };
            }""")
        replacement.locator("#recovery-complete button").click()
        if lost_reset_reply:
            expect(replacement.locator("#recovery-uncertain")).to_be_visible()
        else:
            expect(replacement.locator("#notice")).to_contain_text("Пароль аккаунта восстановлен")
        assert recovery_requests and recovery_requests[-1]["username"] == username
        assert recovery_requests[-1]["token"] == token
        assert set(recovery_requests[-1]) == {"username", "token", "credential"}
        assert new_password not in json.dumps(recovery_requests[-1])

        replacement.locator("#login button").click()
        expect(replacement.locator("#notice")).to_contain_text("ожидает независимой проверки")
        assert replacement.locator("#conversations").is_hidden()
        expect(replacement.locator("#recovery-uncertain")).to_be_hidden()
        if lost_reset_reply:
            print("PASS new device recovered account-only access after losing the reset confirmation")
        assert new_sessions and new_sessions[-1]["trustState"] == "DEVICE_PENDING_TRUST"

        old_status = original.evaluate("""async token => (await fetch(
          "https://securemesh.90-156-230-119.sslip.io/v1/users/me",
          {headers: {Authorization: `Bearer ${token}`}, cache: "no-store"})).status""",
          old_sessions[-1]["accessToken"])
        assert old_status == 401, old_status
        old_refresh = original.evaluate("""async token => (await fetch(
          "https://securemesh.90-156-230-119.sslip.io/v1/auth/refresh",
          {method: "POST", headers: {"Content-Type": "application/json"},
           body: JSON.stringify({token}), cache: "no-store"})).status""",
          old_sessions[-1]["refreshToken"])
        assert old_refresh == 401, old_refresh
        pending_status = replacement.evaluate("""async token => (await fetch(
          "https://securemesh.90-156-230-119.sslip.io/v1/conversations",
          {headers: {Authorization: `Bearer ${token}`}, cache: "no-store"})).status""",
          new_sessions[-1]["accessToken"])
        assert pending_status == 403, pending_status
        replacement.locator("#security-mode > summary").click()
        with replacement.expect_response(lambda r: r.url == live.API_ORIGIN + "/v1/auth/logout" and r.status == 204):
            replacement.locator("#logout button").click()
        expect(replacement.locator("#entry")).to_be_visible(timeout=10_000)
        logged_out = replacement.evaluate("""async token => (await fetch(
          "https://securemesh.90-156-230-119.sslip.io/v1/users/me",
          {headers: {Authorization: `Bearer ${token}`}, cache: "no-store"})).status""",
          new_sessions[-1]["accessToken"])
        assert logged_out == 401, logged_out
        # Reopen the original vault with its unchanged local secret, then enter the
        # new account password without replacing the original device identity.
        original.reload()
        original.locator("#password").fill(old_password)
        original.locator("#enter").click()
        expect(original.locator("#login")).to_be_visible(timeout=25_000)
        original.locator("#different-password summary").click()
        original.locator("#login [name=accountPassword]").fill(new_password)
        try:
            with original.expect_response(lambda r: r.url.endswith("/v2/auth/reauthenticate")) as reauth:
                original.locator("#login button").click()
        except Exception:
            print("Original profile after re-entry:", original.locator("#title").inner_text(),
                  original.locator("#notice").inner_text(), flush=True)
            raise
        assert reauth.value.ok, reauth.value.status
        resumed = reauth.value.json()
        assert resumed["deviceId"] == old_sessions[-1]["deviceId"] and resumed["trustState"] == "DEVICE_TRUSTED"
        expect(original.locator("#conversations")).to_be_visible()
        print("PASS saved vault reopened after password reset on another device; original trusted device ID retained")
        browser.close()


if __name__ == "__main__":
    with tempfile.TemporaryDirectory(prefix="securemesh-recovery-pwa-") as directory, live.postgres_database() as connection:
        with live.origins(Path(directory), connection) as (app_origin, api_port, pin):
            exercise(app_origin, api_port, pin)
            exercise(app_origin, api_port, pin, lost_reset_reply=True)
    print("Chromium PWA recovery reset a v2 credential, invalidated the previous session, and let the pending device end its session while private conversations stayed blocked")
