# Dependency remediation — 2026-12-11

Fresh `cargo-audit 0.23.0` returned exit 1 for the prior native lock: `serde_json 1.0.154` matched three vulnerability advisories. Raw input/result: `rustsec-current.json`; database revision `9af89d8dc6de67777f9d58b78106c8add835ea2b`.

All three Rust lockfiles are updated using targeted Cargo resolution:

- `serde_json 1.0.157`: [RawValue validation](https://rustsec.org/advisories/RUSTSEC-2026-0649.html), [untrusted Value stack exhaustion](https://rustsec.org/advisories/RUSTSEC-2026-0650.html), and [non-UTF-8 error from boolean map keys](https://rustsec.org/advisories/RUSTSEC-2026-0659.html). The key-directory manifest's exact pin is updated too.
- `serde`, `serde_core`, `serde_derive 1.0.230`: replaces yanked 1.0.229. The maintainer's [resolver/MSRV issue](https://github.com/serde-rs/serde/issues/3088) explains the withdrawal; this is not presented as an additional security exploit.
- `ecdsa 0.17.1`: replaces yanked 0.17.0. The upstream [changelog](https://github.com/RustCrypto/signatures/blob/master/ecdsa/CHANGELOG.md) identifies a P-521 prehash security fix and invalid-Unicode error handling fix. The selected product MLS suite is X25519/AES128GCM/Ed25519; the current locks contain no p521 package. No production keys or data were accessed or rotated.

Cargo also re-resolved bindgen's compatible syn dependency from the already-present 3.x to already-present 2.x in native/browser locks. No MLS wire suite or provider pin is changed. Update command logs are retained under `serde-update-*`, `serde-family-update-*` and `ecdsa-update-*`.

Compilation, native/WASM/directory regression and platform artifacts must be regenerated from these pins. Old binaries retain their old dependency graph. A clean vulnerability feed does not constitute independent security qualification. `PRODUCTION_APPROVED=false`.

Post-update audit loop exited 0 for native, browser and key-directory locks, against the same fetched database with `--no-fetch`. Each reports zero vulnerability advisories and no yanked packages; `proc-macro-error2` remains the pre-existing unmaintained informational advisory. Raw results: `rustsec-patched-crypto_core.json`, `rustsec-patched-browser_crypto.json`, `rustsec-patched-key_directory.json`. Pub OSV check also exited 0 for 112 locked packages with its positive control detected. These are dependency feed results, not application exploit-reachability or audit approval.
