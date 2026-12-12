"""Use the browser profile UI, a CTAP2 authenticator and real loopback services."""
import secrets
import tempfile
import uuid
from pathlib import Path

from playwright.sync_api import expect, sync_playwright
import live_browser as live


def authenticator(context, page):
    cdp = context.new_cdp_session(page)
    cdp.send("WebAuthn.enable")
    aid = cdp.send("WebAuthn.addVirtualAuthenticator", {"options": {
        "protocol": "ctap2", "transport": "internal", "hasResidentKey": True,
        "hasUserVerification": True, "isUserVerified": True,
    }})["authenticatorId"]
    return cdp, aid


def exercise(site, port, pin, lost_enrollment_reply=False):
    username = "pw_" + uuid.uuid4().hex[:16]
    email = username + "@securemesh.test"
    vault_secret = secrets.token_urlsafe(27)
    with sync_playwright() as pw, live.launch_browser(pw, "chromium", site, port, pin, None) as (browser, options):
        context = browser.new_context(**options)
        page = context.new_page()
        page.goto(site + "/app/profile.html")
        cdp, aid = authenticator(context, page)
        live.create_profile(page, username, vault_secret)
        expect(page.locator("#passkey-register")).to_be_visible()
        expect(page.locator("[name=withPasskey]")).to_be_checked()
        page.locator("#register [name=email]").fill(email)
        page.locator("#register button").click()
        page.locator("#verify [name=code]").fill(live.verification_token(email))
        page.locator("#verify button").click()
        if lost_enrollment_reply:
            page.evaluate("""() => {
              const send = window.fetch;
              window.fetch = async (...args) => {
                const reply = await send(...args);
                if (reply.ok && new URL(reply.url).pathname.endsWith('/passkeys/enroll/finish')) {
                  window.fetch = send;
                  throw new TypeError('Fixture dropped the committed enrollment reply');
                }
                return reply;
              };
            }""")
            page.locator("#login button").click()
            expect(page.locator("#notice")).to_contain_text("Нет соединения")
            expect(page.locator("#passkey-setup-hint")).to_be_visible()
            page.locator("#passkey-reauth-settings summary").click()
            with page.expect_response(lambda r: r.url.endswith("/passkeys/login/finish")) as resumed:
                page.locator("#passkey-reauth button").click()
            assert resumed.value.ok
            expect(page.locator("#passkey-setup-hint")).to_be_hidden()
            expect(page.locator("#conversations")).to_be_visible()
            print("PASS original vault completed signup with the stored passkey after losing the enrollment reply")
            return
        with page.expect_response(lambda r: r.url.endswith("/passkeys/enroll/finish")) as added:
            page.locator("#login button").click()
        assert added.value.ok, added.value.status
        expect(page.locator("#passkey-setup-hint")).to_be_hidden()
        page.locator("#passkey-list summary").click()
        expect(page.locator("#passkey-items")).to_contain_text("Первый ключ доступа")
        # A second authenticator can be removed without disabling the original.
        credential, = cdp.send("WebAuthn.getCredentials", {"authenticatorId": aid})["credentials"]
        cdp.send("WebAuthn.removeVirtualAuthenticator", {"authenticatorId": aid})
        second, second_id = authenticator(context, page)
        page.locator("#passkey-enroll [name=name]").fill("Запасной ключ")
        page.locator("#passkey-enroll button").click()
        spare = page.locator("#passkey-items li").filter(has_text="Запасной ключ")
        expect(spare).to_be_visible()
        page.once("dialog", lambda dialog: dialog.accept())
        spare.get_by_role("button").click()
        expect(spare).to_have_count(0)
        expect(page.locator("#passkey-items li")).to_have_count(1)
        second.send("WebAuthn.removeVirtualAuthenticator", {"authenticatorId": second_id})
        cdp, aid = authenticator(context, page)
        cdp.send("WebAuthn.addCredential", {"authenticatorId": aid, "credential": credential})
        print("PASS browser settings enrolled, listed and revoked a second passkey")
        page.locator("#security-mode summary").first.click()
        page.locator("#logout button").click()
        expect(page.locator("#entry")).to_be_visible()
        page.locator("#password").fill(vault_secret)
        page.locator("#enter").click()
        with page.expect_response(lambda r: r.url.endswith("/passkeys/login/finish")) as again:
            page.locator("#passkey-login button").click()
        assert again.value.ok and again.value.json()["trustState"] == "DEVICE_TRUSTED"
        expect(page.locator("#conversations")).to_be_visible()

        # Model only a synced passkey. The new browser has a fresh vault and MLS identity.
        credential, = cdp.send("WebAuthn.getCredentials", {"authenticatorId": aid})["credentials"]
        other = browser.new_context(**options)
        replacement = other.new_page()
        replacement.goto(site + "/app/profile.html")
        copy, new_aid = authenticator(other, replacement)
        copy.send("WebAuthn.addCredential", {"authenticatorId": new_aid, "credential": credential})
        live.create_profile(replacement, username, secrets.token_urlsafe(27))
        with replacement.expect_response(lambda r: r.url.endswith("/passkeys/login/finish")) as fresh:
            replacement.locator("#passkey-login button").click()
        assert fresh.value.ok and fresh.value.json()["trustState"] == "DEVICE_PENDING_TRUST"
        assert fresh.value.json()["deviceId"] != again.value.json()["deviceId"]
        expect(replacement.locator("#conversations")).to_be_hidden()
        expect(replacement.locator("#notice")).to_contain_text("ожидает подтверждения")
        print("PASS email-verified signup, CTAP2 enrollment, logout, original vault unlock and trusted passkey login")
        print("PASS synced passkey on a new browser returned a distinct pending device and no chats")


if __name__ == "__main__":
    with tempfile.TemporaryDirectory() as tmp, live.postgres_database() as db:
        with live.origins(Path(tmp), db, passkeys=True) as args:
            exercise(*args)
            exercise(*args, lost_enrollment_reply=True)
