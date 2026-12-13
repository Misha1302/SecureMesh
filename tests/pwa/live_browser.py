#!/usr/bin/env python3
"""Live browser messaging through isolated loopback Kestrel, PostgreSQL and Mailpit.

Requires the local database/mail fixture, Debug API, native key-package validator,
OpenSSL, PostgreSQL client tools and the selected Playwright browser engine.
"""

import argparse
import base64
import functools
import hashlib
import json
import os
import re
import secrets
import select
import socket
import ssl
import subprocess
import tempfile
import threading
import time
import urllib.parse
import urllib.request
import uuid
from contextlib import contextmanager
from http.server import BaseHTTPRequestHandler, SimpleHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

from playwright.sync_api import expect, sync_playwright


ROOT = Path(__file__).resolve().parents[2]
API_HOST = "securemesh.90-156-230-119.sslip.io"
API_ORIGIN = f"https://{API_HOST}"
MAIL_HTTP_PORT = int(os.environ.get("SECUREMESH_TEST_MAIL_HTTP_PORT") or os.environ.get("SECUREMESH_MAIL_UI_PORT", 58028))
MAIL_ORIGIN = f"http://127.0.0.1:{MAIL_HTTP_PORT}"


def port_number():
    with socket.socket() as sock:
        sock.bind(("127.0.0.1", 0))
        return sock.getsockname()[1]


def postgres_environment():
    dotenv = dict(line.split("=", 1) for line in (ROOT / ".env").read_text().splitlines() if "=" in line)
    password = dotenv["SECUREMESH_DB_PASSWORD"]
    port = int(os.environ.get("SECUREMESH_TEST_POSTGRES_PORT") or os.environ.get("SECUREMESH_DB_PORT", 55438))
    return dict(os.environ, PGHOST="127.0.0.1", PGPORT=str(port), PGUSER="securemesh", PGPASSWORD=password)


@contextmanager
def postgres_database():
    config = postgres_environment()
    database = "pwa_test_" + uuid.uuid4().hex
    subprocess.run(["createdb", database], env=config, check=True)
    try:
        yield f"Host=127.0.0.1;Port={config['PGPORT']};Database={database};Username=securemesh;Password={config['PGPASSWORD']}"
    finally:
        subprocess.run(["dropdb", "--force", database], env=config, check=True)


class Outage:
    """Disconnect only sockets of this disposable test, including reused HTTP connections."""
    def __init__(self):
        self.guard = threading.Lock()
        self.blocked = False
        self.upstreams = set()

    def set(self, blocked):
        with self.guard:
            self.blocked = blocked
            if blocked:
                for upstream in self.upstreams:
                    try:
                        upstream.shutdown(socket.SHUT_RDWR)
                    except OSError:
                        pass

    @contextmanager
    def track(self, upstream):
        with self.guard:
            online = not self.blocked
            if online:
                self.upstreams.add(upstream)
        try:
            yield online
        finally:
            with self.guard:
                self.upstreams.discard(upstream)


class StaticHandler(SimpleHTTPRequestHandler):
    def do_GET(self):
        outage = getattr(self.server, "outage", None)
        if outage and outage.blocked:
            self.close_connection = True
            self.connection.shutdown(socket.SHUT_RDWR)
            return
        if self.path == "/fixture-connectivity":
            self.send_response(204)
            self.send_header("Cache-Control", "no-store")
            self.end_headers()
            return
        super().do_GET()

    def log_message(self, *_):
        pass

    def end_headers(self):
        self.send_header("Content-Security-Policy",
                         "default-src 'none'; script-src 'self' 'wasm-unsafe-eval'; "
                         "style-src 'self'; img-src 'self' blob:; manifest-src 'self'; "
                         f"worker-src 'self'; connect-src 'self' {API_ORIGIN}; "
                         "base-uri 'none'; object-src 'none'; form-action 'none'; frame-ancestors 'none'")
        super().end_headers()


@contextmanager
def origins(directory, connection, outage=None, *, passkeys=False):
    cert = directory / "test-cert.pem"
    key = directory / "test-key.pem"
    subprocess.run(["openssl", "req", "-x509", "-newkey", "rsa:2048", "-nodes", "-days", "1",
                    "-subj", f"/CN={API_HOST}", "-addext", f"subjectAltName=DNS:{API_HOST},DNS:localhost,IP:127.0.0.1",
                    "-keyout", str(key), "-out", str(cert)], check=True, capture_output=True)
    public_pem = subprocess.check_output(["openssl", "x509", "-pubkey", "-noout", "-in", str(cert)])
    public_der = subprocess.check_output(["openssl", "pkey", "-pubin", "-outform", "DER"], input=public_pem)
    pin = base64.b64encode(hashlib.sha256(public_der).digest()).decode()
    with ThreadingHTTPServer(("127.0.0.1", 0), functools.partial(StaticHandler, directory=ROOT / "site")) as static:
        static.outage = outage
        tls = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
        tls.load_cert_chain(cert, key)
        static.socket = tls.wrap_socket(static.socket, server_side=True)
        worker = threading.Thread(target=static.serve_forever, daemon=True)
        worker.start()
        host = "localhost" if passkeys else "127.0.0.1"
        app_origin = f"https://{host}:{static.server_port}"
        api_port = port_number()
        api_address = f"https://127.0.0.1:{api_port}"
        environment = dict(
            os.environ, ASPNETCORE_ENVIRONMENT="Development", ConnectionStrings__Database=connection,
            Kestrel__Certificates__Default__Path=str(cert), Kestrel__Certificates__Default__KeyPath=str(key),
            BrowserClientOrigin=app_origin, VerificationEmail__Provider="Mailpit",
            StateDirectory=str(directory / "api-state"),
        )
        if passkeys:
            environment["Passkeys__Origin"] = app_origin
        environment.setdefault("VerificationEmail__MailpitPort", os.environ.get("SECUREMESH_SMTP_PORT", "51028"))
        try:
            with (directory / "api.log").open("w") as log:
                process = subprocess.Popen(
                    ["dotnet", "src/SecureMesh.Api/bin/Debug/net10.0/SecureMesh.Api.dll", "--urls", api_address],
                    cwd=ROOT, env=environment, stdout=log, stderr=log,
                )
                try:
                    api_tls = ssl.create_default_context(cafile=str(cert))
                    deadline = time.monotonic() + 60  # Includes migrations on a fresh database.
                    while time.monotonic() < deadline:
                        if process.poll() is not None:
                            raise RuntimeError("The disposable API exited before readiness")
                        try:
                            with urllib.request.urlopen(api_address + "/health/ready", context=api_tls, timeout=1) as ready:
                                if ready.status == 200:
                                    break
                        except OSError:
                            time.sleep(0.1)
                    else:
                        raise RuntimeError("The disposable API did not become ready")
                    for origin, allowed in ((app_origin, True), ("https://unrelated.invalid", False)):
                        preflight = urllib.request.Request(
                            api_address + "/v1/users/me", method="OPTIONS",
                            headers={"Origin": origin, "Access-Control-Request-Method": "GET",
                                     "Access-Control-Request-Headers": "authorization"})
                        with urllib.request.urlopen(preflight, context=api_tls, timeout=3) as response:
                            assert response.headers.get("Access-Control-Allow-Origin") == (origin if allowed else None)
                            assert response.headers.get("Access-Control-Allow-Credentials") is None
                    yield app_origin, api_port, pin
                finally:
                    if process.poll() is None:
                        process.terminate()
                        try:
                            process.wait(timeout=10)
                        except subprocess.TimeoutExpired:
                            process.kill()
                            process.wait()
        finally:
            static.shutdown()
            worker.join()


def verification_token(email, subject="SecureMesh verification"):
    query = urllib.parse.urlencode({"query": f"to:{email}"})
    deadline = time.monotonic() + 30
    while time.monotonic() < deadline:
        with urllib.request.urlopen(f"{MAIL_ORIGIN}/api/v1/search?{query}", timeout=3) as response:
            messages = json.load(response)["messages"]
        matching = [message for message in messages if message["Subject"] == subject]
        if matching:
            with urllib.request.urlopen(f"{MAIL_ORIGIN}/api/v1/message/{matching[0]['ID']}", timeout=3) as response:
                token = json.load(response)["Text"].strip()
            assert re.fullmatch(r"[a-f0-9]{64}", token), "Unexpected verification token format"
            return token
        time.sleep(0.1)
    raise RuntimeError("Mailpit did not receive the disposable verification email")


def register(page, base, username, *, check_invalid_code=False, entered_username=None):
    password = secrets.token_urlsafe(25)
    email = f"{username}@securemesh.test"
    page.goto(base + "/app/profile.html")
    create_profile(page, entered_username or username, password)
    page.locator("#register [name=email]").fill(email)
    page.locator("#register button").click()
    code_input = page.locator("#verify [name=code]")
    expect(code_input).to_be_visible(timeout=20_000)
    if check_invalid_code:
        code_input.fill(secrets.token_hex(32))
        with page.expect_response(lambda r: r.url == API_ORIGIN + "/v1/auth/verify-email") as rejected:
            page.locator("#verify button").click()
        assert rejected.value.status == 400
        assert rejected.value.json()["code"] == "INVALID_TOKEN"
        expect(page.locator("#notice")).to_contain_text("Не удалось подтвердить код")
        expect(page.locator("#conversations")).to_be_hidden()
    code_input.fill(verification_token(email))
    page.locator("#verify button").click()
    expect(page.locator("#notice")).to_have_text("Почта подтверждена. Можно войти.", timeout=20_000)
    with page.expect_response(lambda r: r.url == API_ORIGIN + "/v2/auth/login" and r.request.method == "POST") as login:
        page.locator("#login button").click()
    assert login.value.status == 200
    expect(page.locator("#conversations")).to_be_visible(timeout=20_000)
    return device_code(page), password


def create_profile(page, username, password):
    page.locator("#entry [name=name]").fill(username)
    page.locator("#entry [name=username]").fill(username)
    page.locator("#password").fill(password)
    page.locator("#entry [name=remembered]").check()
    page.locator("#enter").click()


def unlock_chats(page, password):
    page.locator("#password").fill(password)
    page.locator("#enter").click()
    expect(page.locator("#conversations")).to_be_visible(timeout=20_000)


def close_with_pending_draft(page, draft):
    # Hold the same origin lock as vault writers, modeling another tab already
    # committing. Edit and lock in the same turn before the draft autosave.
    page.evaluate("""async draft => {
      let acquired;
      const ready = new Promise(resolve => { acquired = resolve; });
      navigator.locks.request("securemesh-profile-vault", () => new Promise(release => {
        window.releaseDraftWriter = release;
        acquired();
      }));
      await ready;
      const field = document.querySelector('#compose textarea');
      field.value = draft;
      field.dispatchEvent(new Event('input', {bubbles: true}));
      document.querySelector('#lock').click();
    }""", draft)
    try:
        expect(page.locator("#messages li")).to_have_count(0)
        expect(page.locator("#entry")).to_be_hidden()
        expect(page.locator("#notice")).to_contain_text("Сохраняем")
    finally:
        page.evaluate("window.releaseDraftWriter()")
    expect(page.locator("#entry")).to_be_visible(timeout=20_000)
    expect(page.locator("#notice")).to_have_text("")


def device_code(page):
    code = page.locator("#my-code")
    expect(code).to_have_text(re.compile(r"^(?:[A-F0-9]{4} ){15}[A-F0-9]{4}$"))
    return code.text_content()


def exercise_archive(browser, exporter, app_origin, exporter_code, peer, messages, private_draft, options):
    secret = secrets.token_urlsafe(25)
    exporter.locator("#backup summary").click()
    exporter.locator("#export [name=secret]").fill(secret)
    with exporter.expect_download() as downloaded:
        exporter.locator("#export button").click()
    download = downloaded.value
    assert download.suggested_filename == "SecureMesh-history.smbackup"
    archive = download.path().read_bytes()
    assert all(text.encode() not in archive for text in messages)
    assert exporter_code.encode() not in archive

    with browser.new_context(**options) as context:
        viewer = context.new_page()
        viewer.goto(app_origin + "/app/profile.html")
        viewer.locator("#archives > summary").click()
        archive_view = viewer.locator("#archive-view")

        def open_file(content, password):
            file_input = viewer.locator("#restore input[type=file]")
            with viewer.expect_file_chooser() as chooser:
                file_input.click()
            chooser.value.set_files({
                "name": download.suggested_filename,
                "mimeType": "application/octet-stream",
                "buffer": content,
            })
            viewer.locator("#restore [name=secret]").fill(password)
            viewer.locator("#restore button").click()

        notice = viewer.locator("#notice")
        authentication_error = "Проверьте пароль. Открыть зашифрованные данные не удалось."
        open_file(archive, secrets.token_urlsafe(25))
        expect(notice).to_have_text(authentication_error)
        expect(archive_view).to_be_empty()
        record = json.loads(archive)
        old_ciphertext = record["ciphertext"]
        record["ciphertext"] = ("A" if old_ciphertext[0] != "A" else "B") + old_ciphertext[1:]
        open_file(json.dumps(record).encode(), secret)
        expect(notice).to_have_text(authentication_error)
        expect(archive_view).to_be_empty()

        # An authenticated file with identity data must also fail the text-only schema.
        malicious = viewer.evaluate("""async (password) => {
          const {exportBackup} = await import('/app/vault.js');
          return exportBackup(password, {
            type: 'securemesh-text-archive-v1', chats: [], identity: {secretKey: 'unexpected field'},
          });
        }""", secret)
        open_file(malicious.encode(), secret)
        expect(notice).to_have_text("Формат файла или ответа не поддерживается.")
        expect(archive_view).to_be_empty()

        open_file(archive, secret)
        expect(archive_view).to_contain_text("Архив для чтения")
        archive_view.get_by_text("@" + peer, exact=True).click()
        for message in messages:
            expect(archive_view.get_by_text(message)).to_be_visible()
        expect(archive_view.get_by_text(private_draft)).to_have_count(0)
        expect(viewer.locator("#conversations")).to_be_hidden()
        expect(viewer.locator("#my-code")).to_be_empty()
        assert viewer.evaluate("""async () => !(await (await import('/app/vault.js')).hasVault())""")

        create_profile(viewer, "archive_" + uuid.uuid4().hex[:12], secrets.token_urlsafe(25))
        expect(viewer.locator("#register")).to_be_visible(timeout=20_000)
        assert device_code(viewer) != exporter_code
        expect(archive_view).to_be_empty()
        viewer.locator("#lock").click()
        expect(archive_view).to_be_empty()
        expect(viewer.locator("#my-code")).to_be_empty()


@contextmanager
def launch_browser(playwright, engine, app_origin, api_port, pin, outage, *, chromium_channel=None):
    if engine == "chromium":
        browser = playwright.chromium.launch(channel=chromium_channel, args=[
            "--no-proxy-server",
            f"--host-resolver-rules=MAP {API_HOST} 127.0.0.1:{api_port}, MAP localhost 127.0.0.1, MAP * ~NOTFOUND, EXCLUDE 127.0.0.1",
            f"--ignore-certificate-errors-spki-list={pin}",
        ])
        try:
            yield browser, {}
        finally:
            browser.close()
        return

    # Only these two TLS sockets exist on the test network. Applications keep
    # the production origin and CORS path even on engines without host rules.
    sockets = {f"{API_HOST}:443": api_port,
               urllib.parse.urlparse(app_origin).netloc: urllib.parse.urlparse(app_origin).port}

    class LoopbackTunnel(BaseHTTPRequestHandler):
        def log_message(self, *_):
            pass

        def do_CONNECT(self):
            if self.path not in sockets:
                self.send_error(403)
                return
            if outage.blocked:
                self.send_error(503)
                return
            with socket.create_connection(("127.0.0.1", sockets[self.path])) as upstream, outage.track(upstream) as online:
                if not online:
                    self.send_error(503)
                    return
                self.send_response(200)
                self.end_headers()
                try:
                    while True:
                        ready, _, _ = select.select([upstream, self.connection], [], [], 60)
                        if not ready:
                            return
                        for source in ready:
                            data = source.recv(65536)
                            if not data:
                                return
                            destination = self.connection if source is upstream else upstream
                            destination.sendall(data)
                except OSError:
                    return

    with ThreadingHTTPServer(("127.0.0.1", 0), LoopbackTunnel) as tunnel:
        thread = threading.Thread(target=tunnel.serve_forever, daemon=True)
        thread.start()
        try:
            browser = playwright[engine].launch(proxy={"server": f"http://127.0.0.1:{tunnel.server_port}"})
            try:
                yield browser, {"ignore_https_errors": True}
            finally:
                browser.close()
        finally:
            tunnel.shutdown()
            thread.join()


def exercise_peer_profile(playwright, api_port, owner, viewer, editor, viewer_name, owner_row):
    button = viewer.locator("#peer-profile-open")
    card = viewer.locator("#peer-profile")
    peer_bio = card.locator("#peer-profile-bio")
    peer_status = card.locator("#peer-profile-status")
    target = re.compile(r"/v1/conversations/[0-9a-f-]+/profile-text/[0-9a-f-]+$")
    with viewer.expect_response(lambda r: target.search(r.url) and r.ok):
        button.click()
    expect(card.get_by_role("status")).to_have_text("Нет доступных сведений.")
    expect(peer_bio).to_have_text("")
    expect(peer_status).to_have_text("")
    button.click()
    expect(card).to_be_hidden()

    editor.locator("summary").click()
    editor.get_by_label("Показывать собеседникам").check()
    editor.get_by_label("О себе", exact=True).fill("Строка анкеты <b>литеральный текст</b>")
    with owner.expect_response(lambda r: r.url.endswith("/v1/users/me/profile-text/with-visibility") and r.ok) as saved:
        editor.get_by_role("button", name="Сохранить", exact=True).click()
    expect(editor.get_by_role("status")).to_have_text("Сохранено")
    authorization = saved.value.request.all_headers()["authorization"]
    editor.locator("summary").click()

    # Playwright pages are two independently registered devices. The direct API
    # call below changes the owner's real block setting using that same session.
    direct = playwright.request.new_context(base_url=f"https://127.0.0.1:{api_port}", ignore_https_errors=True)
    blocked = False
    block_route = "/v1/contact-blocks/" + viewer_name
    try:
        button.click()
        expect(peer_bio).to_have_text("Строка анкеты <b>литеральный текст</b>")
        expect(peer_bio.locator("b")).to_have_count(0)
        expect(peer_status).to_have_text("В отпуске")
        viewport = viewer.viewport_size
        evidence = os.environ.get("SECUREMESH_PEER_PROFILE_SCREENSHOTS")
        if evidence:
            target = Path(evidence)
            target.mkdir(parents=True, exist_ok=True)
            viewer.set_viewport_size({"width": 1280, "height": 800})
            viewer.screenshot(path=target / "desktop.png", animations="disabled")
        viewer.set_viewport_size({"width": 390, "height": 844})
        expect(button).to_be_in_viewport()
        expect(peer_bio).to_be_in_viewport()
        expect(viewer.locator("#compose button")).to_be_in_viewport(ratio=1)
        # Measure the rendered height directly; subtracting projected corner coordinates
        # in Playwright can lose fractional precision at non-integer offsets in Firefox.
        timeline_height = viewer.locator("#timeline").evaluate("el => el.getBoundingClientRect().height")
        assert timeline_height >= 320, f"390×844 viewport: timeline height was {timeline_height}px"
        expect(viewer.locator("#security-email")).to_be_hidden()
        if evidence:
            viewer.screenshot(path=target / "phone.png", animations="disabled")
        viewer.set_viewport_size(viewport)
        button.click()
        expect(card).to_be_hidden()
        expect(peer_bio).to_have_text("")
        expect(peer_status).to_have_text("")

        # Hold the real, authorized response after HTTPS has returned. Leaving
        # the selected conversation must discard the response even after unblock.
        viewer.evaluate("""() => {
          const request = window.fetch;
          window.fetch = async (...args) => {
            const response = await request(...args);
            if (!String(args[0]).includes('/profile-text/') || window.releasePeerFixture) return response;
            await new Promise(resolve => {
              window.releasePeerFixture = resolve;
              document.documentElement.dataset.peerFixtureHeld = "yes";
            });
            delete document.documentElement.dataset.peerFixtureHeld;
            window.fetch = request;
            return response;
          };
        }""")
        button.click()
        expect(viewer.locator("html")).to_have_attribute("data-peer-fixture-held", "yes")
        owner_view = viewer.viewport_size
        viewer.set_viewport_size({"width": 390, "height": 844})
        viewer.locator("#to-chats").click()
        expect(card).to_be_hidden()
        expect(viewer.locator("#security-email")).to_be_visible()
        response = direct.put(block_route, headers={"Authorization": authorization})
        assert response.status == 204
        blocked = True
        viewer.evaluate("window.releasePeerFixture()")
        owner_row.click()
        viewer.set_viewport_size(owner_view)
        expect(card).to_be_hidden()
        expect(peer_bio).to_have_text("")
        button.click()
        expect(card.get_by_role("status")).to_have_text("Нет доступных сведений.")
        expect(peer_status).to_have_text("")
        button.click()
        response = direct.delete(block_route, headers={"Authorization": authorization})
        assert response.status == 204
        blocked = False
        button.click()
        expect(peer_bio).to_have_text("Строка анкеты <b>литеральный текст</b>")
    finally:
        if blocked:
            direct.delete(block_route, headers={"Authorization": authorization})
        direct.dispose()


def drop_first_message_ack(page, playwright, api_port, accepted):
    # Forward the browser's real envelope to its own disposable TLS endpoint.
    # Abort only after Kestrel returns the response following its DB transaction.
    endpoint = f"https://127.0.0.1:{api_port}/v1/messages"

    def intercept(route):
        request = route.request
        if request.method != "POST" or accepted:
            route.continue_()
            return
        direct = playwright.request.new_context(ignore_https_errors=True)
        try:
            response = direct.post(endpoint, data=request.post_data_buffer, headers={
                "authorization": request.header_value("authorization"), "content-type": "application/json",
            })
            assert response.ok, f"Disposable API rejected the first envelope ({response.status})"
            accepted.append(request.post_data_json)
            route.abort("connectionreset")
        finally:
            direct.dispose()

    page.route(API_ORIGIN + "/v1/messages", intercept)


def assert_single_message_row(connection, envelope):
    database = re.search(r";Database=(pwa_test_[0-9a-f]{32});", connection).group(1)
    group = uuid.UUID(envelope["conversationId"])
    client_id = uuid.UUID(envelope["clientMessageId"])
    count = subprocess.check_output(
        ["psql", "-XAt", "--set", "ON_ERROR_STOP=1", "-d", database],
        input=f"SELECT count(*) FROM messages WHERE conversation_id='{group}' AND client_id='{client_id}';",
        text=True, env=postgres_environment(),
    )
    assert count.strip() == "1", "Duplicate or missing committed message"


def exercise(app_origin, api_port, pin, connection, engine="chromium", outage=None):
    # The full headless Chromium supports service-worker notifications. The shell denies them.
    with sync_playwright() as playwright, launch_browser(
        playwright, engine, app_origin, api_port, pin, outage, chromium_channel="chromium",
    ) as (browser, options):
        pages = [browser.new_context(**options).new_page() for _ in range(2)]
        traffic = []
        session_tokens = set()
        browser_log = []

        def record_response(response):
            if not response.ok:
                return
            if response.url == API_ORIGIN + "/v1/messages" and response.request.method == "POST":
                traffic.append(response.request.post_data_json)
            elif response.url == API_ORIGIN + "/v2/auth/login" and response.request.method == "POST":
                session = response.json()
                session_tokens.update((session["accessToken"], session["refreshToken"]))

        for page in pages:
            page.set_default_timeout(25_000)
            page.on("response", record_response)
            page.context.on("console", lambda event: browser_log.append(event.text))
            page.context.on("weberror", lambda event: browser_log.append(str(event.error)))
        alice, bob = pages
        suffix = uuid.uuid4().hex[:12]
        alice_name, bob_name = f"mila_{suffix[:6]}", f"alex_{suffix[:6]}"
        alice_code, alice_password = register(alice, app_origin, alice_name, check_invalid_code=True)
        bob_code, bob_password = register(bob, app_origin, bob_name)
        assert alice_code != bob_code
        profile_panel = alice.locator("#profile-text")
        profile_panel.locator("summary").click()
        bio = profile_panel.get_by_label("О себе", exact=True)
        status = profile_panel.get_by_label("Статус", exact=True)
        share = profile_panel.get_by_label("Показывать собеседникам")
        bio.fill("Тестовое описание")
        status.fill("В отпуске")
        share.uncheck()
        profile_panel.get_by_role("button", name="Сохранить", exact=True).click()
        expect(profile_panel.get_by_role("status")).to_have_text("Сохранено")
        profile_panel.locator("summary").click()
        with alice.expect_response(lambda r: r.url.endswith("/v1/users/me/profile-text") and r.ok):
            profile_panel.locator("summary").click()
        expect(bio).to_have_value("Тестовое описание")
        expect(status).to_have_value("В отпуске")
        expect(share).not_to_be_checked()
        # A second unlocked tab commits a newer revision while the first holds a draft.
        bio.fill("Локальный черновик")
        second_tab = alice.context.new_page()
        try:
            second_tab.goto(app_origin + "/app/profile.html")
            second_tab.locator("#password").fill(alice_password)
            second_tab.locator("#enter").click()
            second_editor = second_tab.locator("#profile-text")
            second_editor.locator("summary").click()
            second_editor.get_by_label("О себе", exact=True).fill("Новая версия")
            second_editor.get_by_role("button", name="Сохранить", exact=True).click()
            expect(second_editor.get_by_role("status")).to_have_text("Сохранено")
        finally:
            second_tab.close()
        profile_panel.get_by_role("button", name="Сохранить", exact=True).click()
        expect(profile_panel.get_by_role("status")).to_contain_text("изменён на другом устройстве")
        expect(bio).to_have_value("Локальный черновик")
        profile_panel.get_by_role("button", name="Загрузить с сервера").click()
        expect(bio).to_have_value("Новая версия")
        profile_panel.locator("summary").click()
        panel = alice.locator("#security-email")
        panel.locator("summary").click()
        preference = alice.locator("#security-email-enabled")
        expect(preference).to_be_enabled()
        expect(preference).not_to_be_checked()
        preference.check()
        expect(alice.locator("#security-email-status")).to_have_text("Сохранено")
        panel.locator("summary").click()
        with alice.expect_response(lambda r: r.url == API_ORIGIN + "/v1/users/me/security-email" and r.request.method == "GET"):
            panel.locator("summary").click()
        expect(alice.locator("#security-email-status")).to_have_text("")
        expect(preference).to_be_enabled()
        expect(preference).to_be_checked()
        alice.context.set_offline(True)
        preference.uncheck()
        expect(alice.locator("#security-email-retry")).to_be_visible()
        expect(preference).to_be_disabled()
        alice.context.set_offline(False)
        alice.locator("#security-email-retry").click()
        expect(preference).to_be_enabled()
        expect(preference).to_be_checked()
        preference.uncheck()
        expect(alice.locator("#security-email-status")).to_have_text("Сохранено")
        panel.locator("summary").click()
        alice.locator("#invite [name=peer]").fill(bob_name)
        alice.locator("#invite button").click()
        expect(alice.locator("#waiting-requests")).to_contain_text(f"@{bob_name} примет приглашение", timeout=20_000)
        accept = bob.locator("[data-action=accept]")
        expect(accept).to_be_visible(timeout=20_000)
        accept.locator("..").locator("input").fill(alice_code)
        accept.click()
        expect(bob.locator("#waiting-requests")).to_contain_text(f"@{alice_name} создаст чат", timeout=20_000)
        establish = alice.locator("[data-action=establish]")
        expect(establish).to_be_visible(timeout=20_000)
        establish.locator("..").locator("input").fill(bob_code)
        establish.click()
        bob.locator("[data-action=join]").click()
        expect(bob.locator("#waiting-requests")).to_be_empty()
        expect(alice.locator("#waiting-requests")).to_be_empty()
        alice.locator("#chat-list").get_by_role("button", name=re.compile(bob_name)).click()
        first, second, reply = "Привет! Ты получил приглашение?", "Сообщение после включения", "Да, вижу наш чат."
        bob_row = bob.locator("#chat-list").get_by_role("button", name=re.compile(alice_name))
        mute = bob_row.locator("..").get_by_role("button", name="Без звука", exact=True)
        badge = bob_row.locator(".chat-unread")
        expect(bob_row).to_be_visible(timeout=20_000)  # Joining commits the new MLS state asynchronously.
        bob.set_viewport_size({"width": 390, "height": 844})
        expect(mute).to_have_attribute("aria-pressed", "false")
        expect(mute).to_have_accessible_description("@" + alice_name)
        expect(mute).to_be_in_viewport()
        notifications = """async () => {
          const registration = await navigator.serviceWorker.ready;
          const notices = await registration.getNotifications({tag: 'securemesh-incoming'});
          return notices.map(({title, body, data}) => ({title, body, data}));
        }"""
        if engine == "chromium":
            bob.context.grant_permissions(["notifications"], origin=app_origin)
            bob.locator("#chat-notifications summary").click()
            expect(bob.locator("#chat-notification-status")).to_have_text("Уведомления разрешены.")
            bob.locator("#chat-notifications summary").click()
        mute.focus()
        mute.press("Space")
        expect(mute).to_have_attribute("aria-pressed", "true")
        accepted_before_disconnect = []
        if engine == "chromium":
            drop_first_message_ack(alice, playwright, api_port, accepted_before_disconnect)
        alice.locator("#compose textarea").fill(first)
        alice.locator("#compose button").click()
        if engine == "chromium":
            first_row = alice.locator("#messages li").filter(has_text=first)
            expect(first_row).to_contain_text("Сервер сообщил о доставке", timeout=45_000)
        expect(badge).to_have_text("1", timeout=25_000)
        if engine == "chromium":
            assert bob.evaluate(notifications) == []
        bob.locator("#lock").click()
        expect(bob.locator("#chat-list button")).to_have_count(0)
        expect(bob.locator("#chat-notification-status")).to_be_empty()
        unlock_chats(bob, bob_password)
        expect(badge).to_have_text("1")
        expect(mute).to_have_attribute("aria-pressed", "true")
        mute.click()
        expect(mute).to_have_attribute("aria-pressed", "false")
        alice.locator("#compose textarea").fill(second)
        alice.locator("#compose button").click()
        expect(badge).to_have_text("2", timeout=25_000)
        if engine == "chromium":
            # OS dismissal can occur between two reads. Inspect the snapshot that
            # satisfied the wait, preserving the exact content and cardinality check.
            snapshot = bob.wait_for_function(f"""async () => {{
              const notices = await ({notifications})();
              return notices.length === 1 && notices;
            }}""")
            assert snapshot.json_value() == [{"title": "SecureMesh", "body": "Новое сообщение", "data": None}]
        bob.locator("#lock").click()
        if engine == "chromium":
            bob.wait_for_function(f"async () => (await ({notifications})()).length === 0")
        expect(mute).to_have_count(0)
        bob.set_viewport_size({"width": 1280, "height": 900})
        unlock_chats(bob, bob_password)
        expect(mute).to_have_attribute("aria-pressed", "false")
        expect(badge).to_have_text("2")
        bob_row.click()
        expect(bob.locator("#messages").get_by_text(first, exact=True)).to_be_visible()
        bob.locator("#messages li").last.scroll_into_view_if_needed()
        expect(badge).to_be_hidden()
        bob.locator("#lock").click()
        unlock_chats(bob, bob_password)
        expect(bob_row).to_be_visible()
        expect(badge).to_be_hidden()
        bob_row.click()
        bob.locator("#compose textarea").fill(reply)
        bob.locator("#compose button").click()
        expect(alice.locator("#messages").get_by_text(reply, exact=True)).to_be_visible(timeout=20_000)

        exercise_peer_profile(playwright, api_port, alice, bob, profile_panel, bob_name, bob_row)
        bob.locator("#lock").click()
        expect(bob.locator("#peer-profile")).to_be_hidden()
        expect(bob.locator("#peer-profile-bio")).to_have_text("")
        expect(bob.locator("#peer-profile-status")).to_have_text("")
        unlock_chats(bob, bob_password)
        bob_row.click()
        expect(bob.locator("#peer-profile")).to_be_hidden()

        evidence = os.environ.get("SECUREMESH_CHAT_SCREENSHOTS")
        if evidence:
            target = Path(evidence)
            target.mkdir(parents=True, exist_ok=True)
            alice.screenshot(path=target / "desktop.png", animations="disabled")
        previous_viewport = alice.viewport_size
        alice.set_viewport_size({"width": 390, "height": 844})
        expect(alice.locator("#chat-sidebar")).to_be_hidden()
        expect(alice.locator("#to-chats")).to_be_visible()
        expect(alice.locator("#messages time")).to_have_count(3)
        expect(alice.locator("#compose button")).to_be_in_viewport(ratio=1)
        if evidence:
            alice.screenshot(path=target / "phone.png", animations="disabled")
        alice.locator("#compose textarea").fill("Черновик при возврате")
        alice.locator("#to-chats").click()
        expect(alice.locator("#thread")).to_be_hidden()
        alice.locator("#chat-list").get_by_role("button", name=re.compile(bob_name)).click()
        expect(alice.locator("#compose textarea")).to_have_value("Черновик при возврате")
        alice.set_viewport_size(previous_viewport)

        # Enter the offline scenario only after the client has installed its offline shell.
        deadline = time.monotonic() + 15
        while not alice.evaluate("Boolean(navigator.serviceWorker.controller)"):
            if time.monotonic() >= deadline:
                raise AssertionError("Offline shell did not take control")
            time.sleep(.1)
        if engine == "chromium":
            alice.context.set_offline(True)
        else:
            # On WebKit Playwright's synthetic offline mode may reject even a
            # service-worker cache hit. Disconnect the actual fixture sockets.
            probe = """async () => {
              try { return (await fetch('/fixture-connectivity', {cache: 'no-store'})).status; }
              catch { return 0; }
            }"""
            assert alice.evaluate(probe) == 204
            outage.set(True)
            offline_status = alice.evaluate(probe)
            assert offline_status == 0 or 500 <= offline_status <= 599, offline_status
        message_canary = "message-" + uuid.uuid4().hex
        queued = "Очередь сохраняется после блокировки 🔐 " + message_canary
        alice.locator("#compose textarea").fill(queued)
        draft_canary = "draft-" + uuid.uuid4().hex
        next_draft = "Текст следующего сообщения " + draft_canary
        alice.locator("#compose").evaluate("""(form, draft) => {
            form.requestSubmit();
            form.elements.text.value = draft;
            form.elements.text.dispatchEvent(new Event('input', {bubbles: true}));
        }""", next_draft)
        row = alice.locator("#messages li").filter(has_text=queued)
        expect(row).to_contain_text("В очереди")
        expect(alice.locator("#compose textarea")).to_have_value(next_draft)
        next_draft += " (последняя правка)"
        close_with_pending_draft(alice, next_draft)
        expect(profile_panel).to_be_hidden()
        expect(bio).to_have_value("")
        expect(status).to_have_value("")
        # Recreate the entire page while disconnected. The service worker serves
        # the shell and IndexedDB owns the queued envelope and next draft.
        alice.reload()
        expect(alice.locator("#messages li")).to_have_count(0)
        unlock_chats(alice, alice_password)
        alice.locator("#chat-list").get_by_role("button", name=re.compile(bob_name)).click()
        expect(alice.locator("#compose textarea")).to_have_value(next_draft)
        expect(row).to_contain_text("В очереди")
        expect(bob.locator("#messages").get_by_text(queued, exact=True)).to_have_count(0)
        if engine == "chromium":
            alice.context.set_offline(False)
        else:
            outage.set(False)
        # With a real socket blackout the OS stays online. Sender backoff can
        # reach 30s (+15% jitter), followed by the recipient's poll and decrypt.
        reconnect_deadline = 20_000 if engine == "chromium" else 65_000
        expect(bob.locator("#messages").get_by_text(queued, exact=True)).to_be_visible(timeout=reconnect_deadline)
        expect(row).to_contain_text("Сервер сообщил о доставке", timeout=reconnect_deadline)

        if engine == "chromium":
            assert len(accepted_before_disconnect) == 1, "The lost-ACK fault did not occur"
            first_envelope = accepted_before_disconnect[0]
            assert traffic.count(first_envelope) == 1, "Retry changed the envelope or was never acknowledged"
            assert_single_message_row(connection, first_envelope)
            for page in (alice, bob):
                expect(page.locator("#messages").get_by_text(first, exact=True)).to_have_count(1)
            print("PASS AT-009 Chromium: discarded committed ACK, identical retry, one DB row and one message per UI")
        assert len(traffic) == 4, "Expected four durably stored encrypted messages"
        assert len({row["conversationId"] for row in traffic}) == 1
        assert len({row["clientMessageId"] for row in traffic}) == 4
        for row in traffic:
            assert set(row) == {"conversationId", "clientMessageId", "mlsEpoch", "envelopeKind", "ciphertext"}
            wire = base64.b64decode(row["ciphertext"], validate=True)
            assert row["envelopeKind"] == 1 and len(wire) > 32
            assert not any(word.encode() in wire for word in (first, second, reply, queued))
        expect(bob.locator("#compose textarea")).to_have_value("")
        exercise_archive(browser, alice, app_origin, alice_code, bob_name, [first, second, reply, queued], next_draft, options)
        alice.reload()
        unlock_chats(alice, alice_password)
        alice.locator("#chat-list").get_by_role("button", name=re.compile(bob_name)).click()
        expect(alice.locator("#compose textarea")).to_have_value(next_draft)
        # Delete the draft and lock in the same JS turn, before autosave fires.
        alice.locator("#compose textarea").evaluate("""field => {
            field.value = '';
            field.dispatchEvent(new Event('input', {bubbles: true}));
            document.querySelector('#lock').click();
        }""")
        unlock_chats(alice, alice_password)
        alice.locator("#chat-list").get_by_role("button", name=re.compile(bob_name)).click()
        expect(alice.locator("#compose textarea")).to_have_value("")

        # Verify the collector with a harmless marker before inspecting private values.
        probe = "diagnostic-probe-" + uuid.uuid4().hex
        with alice.expect_console_message(predicate=lambda event: event.text == probe):
            alice.evaluate("marker => console.info(marker)", probe)
        assert probe in browser_log and len(session_tokens) >= 4
        canaries = {alice_password, bob_password, message_canary, draft_canary, *session_tokens}
        assert_no_canaries("\n".join(browser_log), canaries, "browser console or page error")
        return canaries


def assert_no_canaries(output, canaries, sink):
    if any(value in output for value in canaries):
        raise AssertionError(f"Synthetic private value appeared in {sink}")


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--browser", choices=("chromium", "firefox", "webkit"), default="chromium")
    args = parser.parse_args()
    with tempfile.TemporaryDirectory(prefix="securemesh-live-pwa-") as directory, postgres_database() as connection:
        outage = Outage()
        with origins(Path(directory), connection, outage) as (app_origin, api_port, pin):
            canaries = exercise(app_origin, api_port, pin, connection, args.browser, outage)
        # origins() has stopped Kestrel and closed the combined stdout/stderr log.
        api_log = (Path(directory) / "api.log").read_text()
        assert_no_canaries(api_log, canaries, "API log")
    print(f"Two isolated {args.browser} profiles exchanged verified MLS text through live .NET, PostgreSQL, and Mailpit")
    print("An offline page reload preserved the queued message and next draft until reconnect")
    print("Private fixture canaries were absent from the captured API and two browser context logs")
    print("A fresh browser opened an encrypted history archive and rejected wrong passwords, tampering, and identity data")
