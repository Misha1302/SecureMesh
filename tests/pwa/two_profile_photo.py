#!/usr/bin/env python3
"""Loopback browser-to-browser MLS file/photo delivery, sign-out and device revocation."""
import base64
import hashlib
import re
import subprocess
import tempfile
import uuid
from pathlib import Path
from urllib.parse import urlsplit

from playwright.sync_api import expect, sync_playwright
import live_browser as live


def database_result(connection, sql):
    database = re.search(r";Database=(pwa_test_[0-9a-f]{32});", connection).group(1)
    return subprocess.check_output(
        ["psql", "-XAtq", "--set", "ON_ERROR_STOP=1", "-d", database],
        input=sql, text=True, env=live.postgres_environment(),
    ).strip()


def establish(sender, reader, sender_name, reader_name, sender_key, reader_key):
    sender.locator("#invite [name=peer]").fill(reader_name)
    sender.locator("#invite button").click()
    accept = reader.locator("[data-action=accept]")
    accept.locator("..").locator("input").fill(sender_key)
    accept.click()
    establish = sender.locator("[data-action=establish]")
    establish.locator("..").locator("input").fill(reader_key)
    establish.click()
    reader.locator("[data-action=join]").click()
    for page, peer in [(reader, sender_name), (sender, reader_name)]:
        page.locator("#chat-list").get_by_role("button", name=re.compile(peer)).click()


def send_and_download(sender, reader):
    original = b"SecureMesh binary fixture\x00" + bytes(range(256)) * 211
    original_sha = hashlib.sha256(original).hexdigest()
    filename = "приложение.bin"
    sender.locator("#file-picker summary").click()
    sender.locator("#send-file input").set_input_files({
        "name": filename, "mimeType": "application/octet-stream", "buffer": original
    })
    with sender.expect_response(lambda r: "/blobs/" in r.url and r.request.method == "PUT") as uploaded_file:
        sender.get_by_role("button", name="Отправить файл").click()
    assert uploaded_file.value.ok
    file_ciphertext = uploaded_file.value.request.post_data_buffer
    assert len(file_ciphertext) == len(original) + 16 and original[:48] not in file_ciphertext
    with reader.expect_download() as downloaded, reader.expect_response(
        lambda r: r.url == uploaded_file.value.url and r.request.method == "GET"
    ) as downloaded_blob:
        reader.get_by_role("button", name="Скачать " + filename, exact=True).click()
    assert downloaded_blob.value.ok
    # A service worker may release the response before DevTools retrieves its body.
    # Check the stored ciphertext through the recipient's normal authenticated GET.
    headers = downloaded_blob.value.request.all_headers()
    assert headers.get("authorization", "").startswith("Bearer ")
    stored_hash = reader.evaluate("""async ({url, authorization}) => {
        const response = await fetch(url, {headers: {Authorization: authorization}, cache: "no-store"});
        if (!response.ok) throw new Error("Recipient blob fetch failed");
        const hash = await crypto.subtle.digest("SHA-256", await response.arrayBuffer());
        return Array.from(new Uint8Array(hash), byte => byte.toString(16).padStart(2, "0")).join("");
    }""", {"url": downloaded_blob.value.url, "authorization": headers["authorization"]})
    assert stored_hash == hashlib.sha256(file_ciphertext).hexdigest()
    attachment = downloaded.value
    assert attachment.suggested_filename == filename
    saved = Path(attachment.path()).read_bytes()
    assert hashlib.sha256(saved).hexdigest() == original_sha and saved == original
    print(f"PASS private file original and saved SHA-256={original_sha}, {len(saved)} bytes")
    return urlsplit(uploaded_file.value.url).path


def exercise(site, api_port, pin, connection):
    suffix = uuid.uuid4().hex[:8]
    sender_name, reader_name = "sender_" + suffix, "reader_" + suffix
    with sync_playwright() as pw, live.launch_browser(
        pw, "chromium", site, api_port, pin, live.Outage(), chromium_channel="chromium",
    ) as (browser, options):
        sender = browser.new_context(**options).new_page()
        reader = browser.new_context(**options).new_page()
        for page in [sender, reader]:
            page.set_default_timeout(30_000)
        sender_key, _ = live.register(sender, site, sender_name)
        with reader.expect_response(lambda r: r.url == live.API_ORIGIN + "/v2/auth/login") as reader_login:
            reader_key, reader_password = live.register(reader, site, reader_name)
        device_id = uuid.UUID(reader_login.value.json()["deviceId"])
        establish(sender, reader, sender_name, reader_name, sender_key, reader_key)
        content = sender.evaluate("""() => {
            const c = document.createElement('canvas');
            c.width = 19; c.height = 37;
            const ctx = c.getContext('2d');
            ctx.fillStyle = '#22c34a'; ctx.fillRect(0,0,c.width,c.height);
            return c.toDataURL('image/png').split(',')[1];
        }""")
        sender.locator("#photo-picker summary").click()
        sender.locator("#send-photo input").set_input_files({
            "name": "private-fixture.png", "mimeType": "image/png", "buffer": base64.b64decode(content)
        })
        with sender.expect_response(lambda r: "/blobs/" in r.url and r.request.method == "PUT") as upload:
            sender.get_by_role("button", name="Отправить фото").click()
        assert upload.value.ok
        sealed = upload.value.request.post_data_buffer
        assert sealed and not sealed.startswith((b"\x89PNG", b"\xff\xd8"))
        with reader.expect_response(lambda r: r.url == upload.value.url and r.request.method == "GET") as fetch:
            reader.get_by_role("button", name="Посмотреть фото").click()
        assert fetch.value.ok and fetch.value.body() == sealed
        preview = reader.locator("#messages img.private-photo-preview")
        expect(preview).to_be_visible()
        dimensions, pixel = preview.evaluate("""async img => {
            await img.decode();
            const ctx = document.createElement('canvas').getContext('2d');
            ctx.drawImage(img, 0, 0);
            return [[img.naturalWidth, img.naturalHeight], [...ctx.getImageData(1,1,1,1).data]];
        }""")
        assert dimensions == [19, 37] and all(abs(v-e) < 8 for v, e in zip(pixel, [34,195,74,255]))
        desktop = reader.viewport_size
        reader.set_viewport_size({"width": 390, "height": 844})
        blob_path = send_and_download(sender, reader)
        assert reader.locator("#compose textarea").bounding_box()["width"] >= 160
        assert reader.evaluate("document.documentElement.scrollWidth <= window.innerWidth")
        reader.get_by_role("button", name="Все чаты").click()
        reader.set_viewport_size(desktop)
        third = browser.new_context(**options).new_page()
        with third.expect_response(lambda r: r.url == live.API_ORIGIN + "/v2/auth/login") as third_login:
            live.register(third, site, "outsider_" + suffix)
        direct = pw.request.new_context(base_url=f"https://127.0.0.1:{api_port}", ignore_https_errors=True)
        third_auth = {"Authorization": "Bearer " + third_login.value.json()["accessToken"]}
        try:
            assert direct.get(blob_path, headers=third_auth).status == 403
            assert direct.get(blob_path).status == 401
        finally:
            direct.dispose()
        print("PASS third registered account denied file 403, unauthenticated download denied 401")
        # Expire only this synthetic access token in the disposable database. Logout
        # must rotate through the real API and disable the newly issued family member.
        family = uuid.UUID(database_result(connection, f"""
            UPDATE sessions SET expires_at=now()-interval '1 second'
            WHERE device_id='{device_id}' AND NOT used AND NOT revoked RETURNING family;
        """))
        reader.locator('#security-mode summary').first.click()
        with reader.expect_response(lambda r: r.url == live.API_ORIGIN + "/v1/auth/logout" and r.status == 204) as logout:
            reader.get_by_role("button", name="Завершить сеанс на сервере").click()
        assert logout.value.status == 204
        expect(reader.locator("#entry")).to_be_visible()
        token_header = logout.value.request.all_headers()["authorization"]
        # The disposable API is only reachable on loopback; the browser pins its test certificate.
        direct = pw.request.new_context(base_url=f"https://127.0.0.1:{api_port}", ignore_https_errors=True)
        try:
            assert direct.get("/v1/users/me", headers={"Authorization": token_header}).status == 401
        finally:
            direct.dispose()
        assert database_result(connection, f"""
            SELECT count(*),bool_and(revoked) FROM sessions WHERE family='{family}';
        """) == "2|t", "Rotated session family was not fully revoked"
        reader.locator("#password").fill(reader_password)
        reader.locator("#enter").click()
        with reader.expect_response(lambda r: r.url.endswith("/v2/auth/reauthenticate") and r.ok) as fresh_login:
            reader.locator("#login button").click()
        expect(reader.locator("#conversations")).to_be_visible()
        assert database_result(connection, f"""
            SELECT count(*) FROM sessions WHERE device_id='{device_id}' AND family<>'{family}'
            AND NOT used AND NOT revoked;
        """) == "1"
        fresh = fresh_login.value.json()
        direct = pw.request.new_context(base_url=f"https://127.0.0.1:{api_port}", ignore_https_errors=True)
        auth = {"Authorization": "Bearer " + fresh["accessToken"]}
        try:
            assert direct.get(blob_path, headers=auth).ok
            assert direct.delete(f"/v1/devices/{device_id}", headers=third_auth).status == 404
            assert direct.delete(f"/v1/devices/{device_id}", headers=auth).status == 204
            assert direct.get(blob_path, headers=auth).status == 401
            assert direct.post("/v1/auth/refresh", data={"token":fresh["refreshToken"]}).status == 401
            assert direct.get("/v1/users/me", headers=third_auth).ok
        finally:
            direct.dispose()
        print("PASS unrelated account cannot revoke device; owner revoke 204, authenticated blob and refresh denied 401")
        print("PASS access expiry, real refresh, full family revoke, reauthentication creates a fresh session")
        print("PASS two Chromium profiles: out-of-band fingerprints, encrypted blob PUT/GET, "
              "receiver decoded image dimensions and pixel, explicit logout 204, former bearer denied 401")


if __name__ == "__main__":
    with tempfile.TemporaryDirectory(prefix="securemesh-photo-pair-") as tmp, live.postgres_database() as db:
        with live.origins(Path(tmp), db) as (site, port, pin):
            exercise(site, port, pin, db)
