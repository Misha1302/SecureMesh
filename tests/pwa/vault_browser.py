"""Exercise real WebCrypto and IndexedDB with python tests/pwa/vault_browser.py."""

import argparse
from functools import partial
from http.server import SimpleHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from threading import Thread

from playwright.sync_api import expect, sync_playwright


class QuietHandler(SimpleHTTPRequestHandler):
    def do_GET(self):
        if self.path == "/":
            self.send_response(200)
            self.send_header("Content-Type", "text/html; charset=utf-8")
            self.end_headers()
            self.wfile.write(b"<!doctype html><title>SecureMesh Vault Test</title>")
        elif self.path.startswith("/app/"):
            super().do_GET()
        else:
            self.send_error(404)

    def log_message(self, *_):
        pass


def mobile_entry(browser, origin):
    with browser.new_context(viewport={"width": 360, "height": 740}) as context:
        page = context.new_page()
        page.route("https://**/*", lambda route: route.abort())
        page.goto(origin + "/app/profile.html")
        name = page.locator("#entry [name=name]")
        username = page.locator("#entry [name=username]")
        password = page.locator("#password")
        submit = page.locator("#enter")
        expect(name).to_be_visible()
        expect(page.locator("#entry-new")).to_be_checked()
        assert submit.bounding_box()["y"] + submit.bounding_box()["height"] <= 740
        page.locator("#entry-new").focus()
        page.keyboard.press("ArrowRight")
        expect(page.locator("#entry-existing")).to_be_checked()
        expect(name).to_be_hidden()
        expect(page.locator("#entry-help")).to_contain_text("историю")
        username.fill("@Existing_User")
        password.fill("short")
        page.locator("#entry [name=remembered]").check()
        submit.click()
        expect(password).to_be_focused()
        expect(page.locator("#entry-error")).to_contain_text("16")
        expect(page.locator("#account")).to_be_hidden()
        assert not page.evaluate("async () => (await import('/app/vault.js')).hasVault()")
        password.fill("my local profile password")
        # Inspect the pending state in the submit turn, even on a fast machine.
        assert submit.evaluate("""button => {
          button.click();
          return button.disabled && button.textContent.includes("Создаём") &&
            document.querySelector("#entry-new").matches(":disabled") &&
            document.querySelector("#password").matches(":disabled");
        }""")
        login = page.locator("#existing-login [name=password]")
        expect(login).to_be_visible(timeout=20000)
        expect(login).to_have_value("")
        expect(page.locator("#register")).to_be_hidden()
        expect(page.locator("#account-name")).to_have_text("@existing_user")
        expect(page.locator("#recovery")).to_be_visible()
        expect(page.locator("#conversations")).to_be_hidden()
        page.reload()
        expect(page.locator("#entry-existing")).to_be_hidden()
        expect(password).to_have_value("")
        password.fill("wrong local profile password")
        submit.click()
        expect(page.locator("#notice")).to_contain_text("Проверьте пароль", timeout=20000)
        expect(password).to_be_enabled()
        expect(submit).to_be_enabled()
        expect(submit).to_have_text("Разблокировать")
        expect(page.locator("#account")).to_be_hidden()
        password.fill("my local profile password")
        submit.click()
        expect(login).to_be_visible(timeout=20000)
        expect(page.locator("#register")).to_be_hidden()
        assert page.evaluate("document.documentElement.scrollWidth <= innerWidth")
        login.fill("unsent account password")
        page.locator("#switch-to-register").click()
        expect(page.locator("#register [name=email]")).to_be_focused()
        expect(login).to_have_value("")
        expect(page.locator("#existing-account")).to_be_visible()
        expect(page.locator("#conversations")).to_be_hidden()


def run(origin, engine):
    with sync_playwright() as playwright:
        browser = playwright[engine].launch()
        mobile_entry(browser, origin)
        context = browser.new_context()
        page = context.new_page()
        other = context.new_page()
        for tab in (page, other):
            tab.goto(origin)
        page.evaluate(
            """async () => {
              const vault = await import("/app/vault.js");
              window.vault = vault;
              window.password = "👨‍👩‍👧‍👦".repeat(16);
              window.assert = (condition, label) => {
                if (!condition) throw new Error(label);
              };
              window.expectError = async (func, code) => {
                try { await func(); } catch (error) {
                  if (error.code === code) return;
                  throw error;
                }
                throw new Error("Expected " + code);
              };
              assert(!(await vault.hasVault()), "fresh origin");
              await expectError(() => vault.unlockVault(password), "missing");
              await expectError(() => vault.createVault("👨‍👩‍👧‍👦".repeat(15), {}), "password");
              const state = {
                snapshot: "plaintext-wasm-snapshot", outbox: ["initial"], cursor: 1,
              };
              window.profile = await vault.createVault(password, state);
              assert(await vault.hasVault(), "created profile");
              await expectError(() => vault.createVault(password, {}), "exists");
              await expectError(() => vault.unlockVault("wrong password test value"), "authentication");
              window.readRecord = () => new Promise((resolve, reject) => {
                const request = indexedDB.open("securemesh-profile");
                request.onerror = () => reject(request.error);
                request.onsuccess = () => {
                  const db = request.result;
                  const tx = db.transaction("vault");
                  const read = tx.objectStore("vault").get("profile");
                  tx.onabort = () => reject(tx.error);
                  tx.oncomplete = () => { db.close(); resolve(read.result); };
                };
              });
              const stored = await readRecord();
              assert(Object.keys(stored).sort().join() === "ciphertext,format,iv,revision,salt,version",
                "only encrypted record");
              assert(!JSON.stringify(stored).includes(state.snapshot), "no plaintext in database");
              for (const securityProfile of ["high", "maximum", null, "future"]) {
                await expectError(() => vault.commitVault(profile, { ...state, securityProfile }), "security-profile");
              }
              const unchanged = await readRecord();
              assert(unchanged.ciphertext === stored.ciphertext && unchanged.revision === stored.revision,
                "rejected profile changes preserve encrypted state and revision");
              window.firstIv = stored.iv;
            }"""
        )
        other.evaluate(
            """async () => {
              window.vault = await import("/app/vault.js");
              window.profile = await vault.unlockVault("👨‍👩‍👧‍👦".repeat(16));
            }"""
        )
        page.evaluate(
            """async () => {
              const first = vault.commitVault(profile, { snapshot: "next", outbox: ["queued"], cursor: 2 });
              const second = vault.commitVault(profile, { snapshot: "other", outbox: [], cursor: 3 });
              const results = await Promise.allSettled([first, second]);
              assert(results.filter((entry) => entry.status === "fulfilled").length === 1, "one winning commit");
              assert(results.filter((entry) => entry.reason?.code === "conflict").length === 1, "one conflict");
              assert(profile.revision === 1, "revision advances once");
              assert((await readRecord()).iv !== firstIv, "fresh IV per commit");
            }"""
        )
        other.evaluate(
            """async () => {
              try {
                await vault.commitVault(profile, { snapshot: "stale", outbox: [], cursor: 4 });
              } catch (error) {
                if (error.code === "conflict") return;
                throw error;
              }
              throw new Error("stale tab overwrote profile");
            }"""
        )
        expected = page.evaluate("JSON.stringify(profile.state)")
        page.reload()
        persisted = page.evaluate(
            """async () => {
              const vault = await import("/app/vault.js");
              const handle = await vault.unlockVault("👨‍👩‍👧‍👦".repeat(16));
              const state = JSON.stringify(handle.state);
              vault.closeVault(handle);
              if (handle.state !== undefined) throw new Error("closed state remains accessible");
              try {
                await vault.commitVault(handle, {});
              } catch (error) {
                if (error.code === "locked") return state;
                throw error;
              }
              throw new Error("closed session remained active");
            }"""
        )
        assert persisted == expected
        # Same-origin tabs use the production IndexedDB and Web Locks handoff.
        page.evaluate(
            """async () => {
              window.vault = await import("/app/vault.js");
              window.password = "👨‍👩‍👧‍👦".repeat(16);
              window.profile = await vault.unlockVault(password);
              await vault.commitVault(profile, {
                ...profile.state,
                messenger: { chats: { group: { id: "group" } }, outbox: { queued: "ciphertext" } },
              });
            }"""
        )
        other.evaluate("""async () => {
          window.password = "👨‍👩‍👧‍👦".repeat(16);
          window.profile = await vault.unlockVault(password);
        }""")
        page.evaluate("""async () => {
          await vault.commitVault(profile, { ...profile.state, unrelatedDraft: "new local edit" });
        }""")
        other.evaluate(
            """async () => {
              try { await vault.persistBindingConflicts(profile, ["group"]); }
              catch (error) { if (error.code === "conflict") return; throw error; }
              throw new Error("stale tab remained eligible to send");
            }"""
        )
        page.evaluate(
            """async () => {
              window.profile = await vault.unlockVault(password);
              const chat = profile.state.messenger.chats.group;
              if (!chat.bindingConflict || profile.state.unrelatedDraft !== "new local edit")
                throw new Error("conflict save overwrote newer profile data or was lost");
              const clean = structuredClone(profile.state);
              delete clean.messenger.chats.group.bindingConflict;
              await vault.commitVault(profile, clean);
              window.actualHandoffs = 0;
              window.pending = vault.handoffVault(profile, () => new Promise((resolve) => {
                window.releaseCheck = resolve;
              }), () => {
                actualHandoffs++;
                return new Promise((resolve) => { window.finishRequest = resolve; });
              });
            }"""
        )
        page.wait_for_function("typeof window.releaseCheck === 'function'")
        other.evaluate(
            """async () => {
              window.profile = await vault.unlockVault(password);
              window.conflictWrite = vault.persistBindingConflicts(profile, ["group"]);
            }"""
        )
        page.wait_for_function(
            "async () => (await navigator.locks.query()).pending.some((lock) => lock.name === 'securemesh-profile-vault')"
        )
        page.evaluate("window.releaseCheck()")
        other.evaluate("async () => await window.conflictWrite")
        page.evaluate(
            """async () => {
              if (actualHandoffs !== 1) throw new Error("handoff did not precede conflict save");
              window.finishRequest();
              await pending;
              const send = () => { actualHandoffs++; };
              const reject = async (action, code) => {
                try { await action(); } catch (error) {
                  if (error.code === code) return;
                  throw error;
                }
                throw new Error("Expected " + code);
              };
              await reject(() => vault.handoffVault(profile, () => {}, send), "conflict");
              window.profile = await vault.unlockVault(password);
              await reject(() => vault.handoffVault(profile, () => {
                if (profile.state.messenger.chats.group.bindingConflict)
                  throw Object.assign(new Error("blocked saved contact"), { code: "changed-key" });
              }, send), "changed-key");
              if (actualHandoffs !== 1 || profile.state.messenger.outbox.queued !== "ciphertext")
                throw new Error("a blocked queued entry was sent or removed");
              Object.defineProperty(navigator, "locks", { value: undefined, configurable: true });
              try {
                await reject(() => vault.handoffVault(profile, () => {}, send), "handoff-unavailable");
                if (actualHandoffs !== 1) throw new Error("sent without a shared origin lock");
              } finally { delete navigator.locks; }
            }"""
        )
        backup = page.evaluate(
            """async () => {
              const vault = await import("/app/vault.js");
              return vault.exportBackup("archive password string", { messages: ["private transcript"] });
            }"""
        )
        restored = browser.new_context().new_page()
        restored.goto(origin)
        restored.evaluate(
            """async (backup) => {
              const vault = await import("/app/vault.js");
              const password = "archive password string";
              const reject = async (func, code) => {
                try { await func(); } catch (error) {
                  if (error.code === code) return;
                  throw error;
                }
                throw new Error("Expected " + code);
              };
              const record = JSON.parse(backup);
              await reject(() => vault.importVault(password, "{"), "format");
              await reject(() => vault.importVault(password, "a".repeat(vault.maxBackupLength + 1)), "size");
              await reject(() => vault.importVault(password, JSON.stringify({ ...record, version: 2 })), "format");
              await reject(() => vault.importVault(password, JSON.stringify({ ...record, revision: 1 })), "authentication");
              const corrupted = (record.ciphertext[0] === "A" ? "B" : "A") + record.ciphertext.slice(1);
              await reject(() => vault.importVault(password, JSON.stringify({ ...record, ciphertext: corrupted })), "authentication");
              await reject(() => vault.importVault(password, backup, () => false), "format");
              const archive = await vault.readBackup(password, backup, (state) => Array.isArray(state.messages));
              if (archive.messages[0] !== "private transcript") throw new Error("lost archive data");
              if (await vault.hasVault()) throw new Error("invalid backup created local profile");
              const handle = await vault.importVault(password, backup, (state) => Array.isArray(state.messages));
              if (handle.state.messages[0] !== "private transcript") throw new Error("lost restored data");
              await reject(() => vault.importVault(password, backup), "exists");
            }""",
            backup,
        )
        with browser.new_context() as isolated:
            page = isolated.new_page()
            page.clock.install()
            page.goto(origin + "/app/profile.html")
            archive = page.evaluate("""async () => {
              const {exportBackup} = await import("/app/vault.js");
              return exportBackup("archive password string", {
                type: "securemesh-text-archive-v1",
                chats: [{name: "fixture", messages: [{mine: false, text: "offline fixture"}]}],
              });
            }""")
            page.locator("#archives > summary").click()
            page.locator("#restore input[type=file]").set_input_files(
                {"name": "fixture.smbackup", "mimeType": "application/octet-stream", "buffer": archive.encode()}
            )
            page.locator("#restore [name=secret]").fill("archive password string")
            page.locator("#restore button").click()
            page.locator("#archive-view summary").click()
            expect(page.locator("#archive-view")).to_contain_text("offline fixture")
            page.clock.fast_forward(300_001)
            expect(page.locator("#archive-view")).to_be_empty()
            # A pre-login import still decrypting when a new vault opens must
            # never render its previous owner's transcript in that vault.
            page.locator("#archives").evaluate("el => el.open = true")
            page.locator("#restore input[type=file]").set_input_files(
                {"name": "pending.smbackup", "mimeType": "application/octet-stream", "buffer": archive.encode()}
            )
            page.locator("#restore [name=secret]").fill("archive password string")
            page.evaluate("""() => {
              // File wrappers can be recreated between DOM accesses in WebKit.
              // Intercept this named fixture once and preserve the real bytes.
              const read = Blob.prototype.text;
              Blob.prototype.text = function () {
                if (this.name !== "pending.smbackup") return read.call(this);
                Blob.prototype.text = read;
                return new Promise(resolve => {
                  window.resumeArchiveRead = () => resolve(read.call(this));
                });
              };
            }""")
            page.locator("#restore button").click()
            page.wait_for_function("typeof window.resumeArchiveRead === 'function'")
            page.locator("#entry [name=name]").fill("Clock fixture")
            handle_input = page.locator("#entry [name=username]")
            handle_input.fill("ClocK_fixture")
            assert not handle_input.evaluate("el => el.checkValidity()")
            handle_input.fill("ClOcK_FIXTURE")
            assert handle_input.evaluate("el => el.checkValidity()")
            page.locator("#password").fill("idle lock fixture password")
            page.locator("#entry [name=remembered]").check()
            page.locator("#enter").click()
            expect(page.locator("#lock")).to_be_visible(timeout=20000)
            page.evaluate("window.resumeArchiveRead()")
            expect(page.locator("#restore button")).to_be_enabled()
            expect(page.locator("#archive-view")).to_be_empty()
            page.clock.fast_forward(240_000)
            page.keyboard.press("Tab")  # Trusted input renews the window.
            page.clock.fast_forward(240_000)
            expect(page.locator("#lock")).to_be_visible()
            page.evaluate('document.dispatchEvent(new KeyboardEvent("keydown", {bubbles: true}))')
            page.clock.fast_forward(60_001)
            expect(page.locator("#entry")).to_be_visible()
            expect(page.locator("#my-code")).to_be_empty()
            expect(page.locator("#account-name")).to_be_empty()
            expect(page.locator("#archives")).to_be_hidden()
            page.locator("#password").fill("idle lock fixture password")
            page.locator("#enter").click()
            expect(page.locator("#account-name")).to_contain_text("clock_fixture", timeout=20000)
            page.locator("#security-mode > summary").click()
            expect(page.locator("#security-mode")).to_contain_text("Maximum")
            # Resume without firing idle timers, as after suspension. Focus must
            # conceal the profile before the next pointer or keyboard action.
            now = page.evaluate("Date.now()")
            page.clock.set_system_time(now + 300_001)
            page.evaluate('window.dispatchEvent(new Event("focus"))')
            expect(page.locator("#account-name")).to_be_empty(timeout=1000)
            expect(page.locator("#entry")).to_be_visible()
        browser.close()


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--browser", choices=("chromium", "firefox", "webkit"), default="chromium")
    args = parser.parse_args()
    root = Path(__file__).resolve().parents[2]
    with ThreadingHTTPServer(("127.0.0.1", 0), partial(QuietHandler, directory=root / "site")) as server:
        thread = Thread(target=server.serve_forever, daemon=True)
        thread.start()
        try:
            run(f"http://127.0.0.1:{server.server_port}", args.browser)
        finally:
            server.shutdown()
            thread.join()
    print(f"{args.browser}: browser vault tests passed")
