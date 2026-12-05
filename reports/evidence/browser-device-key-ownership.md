# Unique signing keys in browser MLS device pins

On 4 December 2026 the browser source and shipped WASM at
`0ed7d54e53c9df83a8badcad258227748eaf50ed` were exercised with the native
MLS/SQLCipher client at `f40f2a6780729abbc77dd5153d967c4667362078`.
This covers the local browser device-key ownership check relevant to NET-12.

| Input | SHA-256 |
| --- | --- |
| Native x86_64 debugging executable, final pairing | `200069f695659462141a3db7bf3d1902c74672b8e2abdca79974d2bd56d7df00` |
| Shipped browser WASM | `76d5838234104181581bda8a4448988482937c329f815b85d67080363caf5294` |
| Shipped JavaScript loader | `f8f5822f830e2355febc7f5562f3a081d2ce2656ac8fb60e307c89c4b1c264c2` |
| Packaged SHA256SUMS at the browser source revision | `56b8ad541e21facbe37d6b42e8e14cd4584181335aa98037bde7f3a516438899` |

The runner used Fedora 43 x86_64, Linux 7.3.6-100.fc43.x86_64,
Rust 1.100.0, wasm-bindgen 0.2.130, Node v22.22.2, Python 3.14.10 and
Playwright 1.57.0 with Chromium headless-shell build 1200.

## Regression and interoperability

Against the earlier browser artifact from
`130c0f590d1a69f20f324010ddc81e3879361a10` (WASM SHA-256
`bdae53fabf8964ed24742c6dc7527971f289c8c03e5c8424bbe5459aa7599a17`)
the new interoperability assertion exited 1. Querying the local signer's
key with a new device UUID returned `unknown`, allowing the previous
confirmation path to treat it as available. The expected status was `changed`.

With the patched artifact the test exercised fresh independent browser and
native identities, real KeyPackages, signed Welcome, both directions of
encrypted messages, and a native rekey. An explicit confirmation for either
the local signer's key or the peer's key under a new UUID was rejected.
Confirming the original unique peer binding again succeeded.

The test also loaded profiles in the previous snapshot format with ambiguous
pins. The status consumed by the outgoing handoff returned `changed`. Cached
directory prepare, pending invitation retrieval, repeated join, queueing and
incoming MLS processing rejected the affected peer. A local signer alias
blocked creation of another KeyPackage. Two unrelated colliding entries
preserved the unaffected contact's `matches` result. The application could
still read its own identity and open an existing local encrypted attachment
when its own signing key had an alias. Synthetic fixtures were discarded.

Both suites passed with an earlier native working binary (SHA-256
`113c3b1dc80fad2f0d905e5bdc9ca48d5764040ab30edfb444d88cee61e268ee`).
They were run again with the final binary identified above. The native
attachment fixture expects that binary at src/crypto_core/target/debug/securemesh-crypto.

| Command from the browser checkout | Exit | Observed output |
| --- | --- | --- |
| `bash src/browser_crypto/build.sh` | 0 | Optimized WASM built with pinned Rust and bindgen. |
| `node src/browser_crypto/tests/interop.mjs "$native"` | 0 | WASM/native MLS interoperability passed in both initiation and messaging directions |
| `node tests/pwa/messenger_transport.mjs` | 0 | Browser messenger transport passed with real WASM |
| `python3 tests/pwa/package_origin.py` | 0 | 2 tests, OK |
| `python3 scripts/package-pwa.py "$bundle"` | 0 | Clean build matched securemesh_browser_crypto.js and securemesh_browser_crypto_bg.wasm byte for byte. |
| `(cd "$bundle" && sha256sum --check --strict SHA256SUMS)` | 0 | All 20 packaged files matched. |
| `python3 tests/pwa/sw_release.py "$bundle"` | 0 | PASS PWA release integrity, atomic install, rollback, and waiting activation |

For reproduction, `native` is the final executable above and `bundle` is
a new output directory. Set PLAYWRIGHT_BROWSERS_PATH if Chromium is
installed outside the default cache. Install on iPhone, independent audit,
global directory uniqueness and offline courier authentication require their
respective acceptance runs.

## Native store regression

Fedora 43 x86_64, rustc 1.94.1. The source and native binary are identified above.
The targeted regression first exited 101 when the same key under a second device
returned `unknown`. After the fix, the test opened an encrypted legacy database
containing ambiguous pins and checked that a previously queued envelope remained
in the outbox while dispatch was refused. New signatures and KeyPackages were
also refused for an ambiguous local signing key.

`cargo test --locked --manifest-path src/crypto_core/Cargo.toml` exited 0
(41 passed, one pre-existing ignored). Full local log SHA-256
`79e0f7a814057f3ff6000b2a963f904ab6b23db7838facc4177a874f7ff24d7c`.
`make crypto` exited 0 on the freshly compiled binary. Its complete output
(SHA-256 `3aa4fc4ebbf43bfe28e40d72508ba4e39a14c502f4078a4e9061de87faff1e4d`) was:

```text
python3 tests/crypto/process_spike.py
PASS: independent keys; Welcome; two-process Unicode message; add/remove/rekey; revoked member denied; replay rejected; pinned key substitution rejected; SQLCipher wrong key denied; durable immutable outbox; process abort rollback; restart decrypt.
python3 tests/crypto/device_roster.py
PASS: three independent stores, enrollment signatures, scoped roster consent, transaction rollback, future-only Welcome, and revoked leaf exclusion.
```
