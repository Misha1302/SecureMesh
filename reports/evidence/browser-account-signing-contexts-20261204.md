# Browser device signing boundaries

Tested revision `be4fa603360bcd006c11fa6f644a8989c89da349` on Fedora 43. The baseline was `7ed0a71`. CompilationLab security-audit route at `8bc9481`, M05. All data was synthetic and all application traffic stayed on loopback.

The native CLI used in interoperability checks had SHA-256 `36535282ef22dfc9742466feca4ce8db42c6cee9587af80cc169884e9a1f5cf6`. The public browser WASM operation takes an unlocked profile and a transcript supplied by the account controller. Its previous implementation signed arbitrary bytes after checking the local identity pin. The updated boundary permits the existing device login challenge and two passkey proof types. A native delivery receipt, nearby exchange or unknown future purpose is outside this interface. The operation retains the N−1 request schema and returns signatures over the existing API bytes.

For a device login, WASM checks a canonical nonzero challenge UUID, the current profile’s device ID, username grammar and a 64-digit lowercase hexadecimal server nonce. The account controller additionally matches the username and challenge ID against its pending login. The Rust snapshot contains the device identity, not an account username. For a passkey, WASM enforces the enrollment/login purpose and a canonical 16–1024-byte base64 challenge. The server verifies that challenge against its stored ceremony, the WebAuthn assertion or registration and device proof. These controls do not establish integrity of code executing with a compromised unlocked browser.

| Local check | Observed outcome |
|---|---|
| `src/browser_crypto/build.sh`, offline registry | Rust 1.100.0 and wasm-bindgen 0.2.130 produced SHA-256 `079257bb158051c420e337b822d1b28634a446148a599131850a9f021b2f3091` for the WASM. |
| `CARGO_NET_OFFLINE=true python3 scripts/package-pwa.py .local/pwa-websign-package` | Fresh temporary Cargo target reproduced the checked-in WASM and JS byte for byte. `sha256sum --check --strict SHA256SUMS` passed for all 20 packaged assets. |
| `python3 tests/pwa/sw_release.py .local/pwa-websign-package` | Chromium passed PWA release integrity, atomic install, rollback and waiting activation. |
| `node tests/pwa/account.mjs` | Account protocol, origin checks and session rotation passed. |
| `node src/browser_crypto/tests/interop.mjs <native-debug-cli>` | WebCrypto verified the real Ed25519 signatures for all three permitted transcripts. Unsupported contexts, wrong device, invalid challenge fields and invalid passkey lengths were rejected. Native/browser MLS initiation and messaging passed in both directions. |
| N−1 WASM reconstructed with `git show 7ed0a71:site/app/crypto/...` and current WASM in separate module instances | Each initialized a profile. Its counterpart loaded that snapshot and signed all three account proof types. WebCrypto verified six signatures, using the public key returned by the creating version. |
| `dotnet build src/SecureMesh.Api -p:RestoreLockedMode=true`, then `python3 tests/pwa/passkey_profile.py` | Chromium 158, virtual CTAP2 authenticator, loopback Kestrel, PostgreSQL and Mailpit. Email-verified signup, device login, passkey enrollment, removal, logout, unlock, trusted login and fresh-device pending trust passed. The original vault also recovered from an interrupted enrollment response. |
| `python3 tests/pwa/live_browser.py --browser chromium` | Two accounts exchanged verified MLS text via Kestrel. Offline reload kept the queued message and draft; on reconnection the peer received it. Fresh-browser encrypted archive reading and private-log canary checks passed. The first launch lacked the full Chromium channel; the successful retry used the installed Fedora Chromium binary. |

Full independent cryptographic audit, physical passkey devices, other browser engines and production deployment are outside these results.
