# Native device key ownership on retry and removal

Tested source `d8276084dc9fe7e59ff391ff1802d50d2b830774` on Fedora x86_64. The regressions use disposable encrypted SQLCipher profiles and actual OpenMLS device credentials. The migration installs an insertion trigger in place, including databases that already contain aliases. Existing local history remains available. New transmissions and signed refresh requests require unambiguous ownership. A previously accepted transaction can be committed locally, and a uniquely authenticated remaining member can remove an ambiguous leaf.

| Check | Observed result |
|---|---|
| New `directory_bootstrap` regression scenarios against `f40f2a6` | Two failed assertions. The prior client returned a cached signed refresh and staged a new Add for a candidate whose key already had a second owner. |
| `cargo +1.100.0 test --locked --manifest-path src/crypto_core/Cargo.toml` | 42 passed, 1 ignored (`inspect_disposable_operator_snapshot`, requires a separate snapshot). All three `directory_bootstrap` scenarios passed. |
| Migration and old writer | Created aliases before migration, then reopened the encrypted database. An ordinary SQL `INSERT OR IGNORE` using a new device ID was rejected. An idempotent insert of an exact existing identity and key changed zero rows. |
| Retry and recovery | The tests exercised a fresh and cached refresh, cached Welcome, empty and signed pending status, fresh and cached Add, established pending transition, incoming application content, durable acceptance, confirmation replay, removal picker and scoped Remove including its empty Welcome. |
| `python3 tests/crypto/device_roster.py` | Three independent encrypted stores completed scoped enrollment, transaction rollback, future-only Welcome and exclusion after revocation. The harness selected the binary highlighted below via `process_spike.BIN`. |
| WASM/native interoperability | `node src/browser_crypto/tests/interop.mjs /tmp/securemesh-d827608-crypto` passed in both directions. Browser module at `0ed7d54`, WASM SHA-256 `76d5838234104181581bda8a4448988482937c329f815b85d67080363caf5294`. Runtime for this check was Node. |
| Optional native roster argument across revisions | Created a SQLCipher profile and one-member MLS group with the prior CLI. Opened the same profile sequentially with prior, candidate and prior CLI. Both `roster_state` requests (with and without `forRemoval: true`) returned identical member and epoch data in all three sessions. |
| Flutter | `flutter analyze --no-pub` found zero issues. `flutter test --no-pub --reporter expanded` passed 193 tests and skipped 3. |

Prior CLI SHA-256 `200069f695659462141a3db7bf3d1902c74672b8e2abdca79974d2bd56d7df00`. Candidate CLI SHA-256 `7f79fdad956e6291d04e7f87b160b3a240371989c707eaeaf15994fa10867efb`.

Downgrading the executable restores its original read and signing logic. On a migrated store the SQL trigger continues to reject new conflicting insertions by old writers. The stricter checks on pre-existing duplicates require the candidate or a newer client. These tests cover local client behavior. Physical device qualification, external audit and network/provider qualification remain separate gates.

## Account registration and final client pairing

API source `b56c6faaa844838d50d59bba8f872f000e129797`, Fedora 43 x86_64,
.NET 10, local PostgreSQL 17 and Mailpit. The registration check is scoped
to one account, under its existing transaction lock. A new device using a key
already recorded for a retired device was refused and the database still had
one row for the key. A newly generated key followed the ordinary pending
enrollment and approval flow. The database schema was unchanged.

`dotnet build src/SecureMesh.Api --no-restore -p:UseSharedCompilation=false` exited 0.
API DLL SHA-256 `cc96e41d572edd7db6d947732bf7a0b1c1a914de8e438be65fe8fb70ce9f6e87`.
Final Linux native SHA-256 `7f79fdad956e6291d04e7f87b160b3a240371989c707eaeaf15994fa10867efb`.
Browser WASM SHA-256 `079257bb158051c420e337b822d1b28634a446148a599131850a9f021b2f3091`.
The three commands below exited 0. Captured stdout follows each invocation.

`.local/venv/bin/python tests/integration/enrollment.py`

```text
Test API ready after 4.5s; prior probes: {'ConnectionRefusedError': 14}
PASS: pending login isolation; retired signing key rejected for a new device ID; independent device keys; owner/key-bound two-device signatures; pinned approver and explicit confirmation; durable immutable approval retry; activation proof only after local grant verification; invalid activation/proof/substitution/account/replay/expiry/IDOR/self-approval/race/revoked-approver denied; no automatic MLS/history access. This test covers the enrollment API and device proofs.
```

`.local/venv/bin/python tests/integration/enrollment_quota.py`

```text
Test API ready after 3.7s; prior probes: {'ConnectionRefusedError': 12}
Test API ready after 4.1s; prior probes: {'ConnectionRefusedError': 13}
PASS: 32 real new enrollment issuances across expired-row cleanup; same pending request retry does not consume quota; 33rd denied by ENROLLMENT_LIMIT, including after API restart; next rolling-day window allows issuance; candidate stays pending. Expiry/window timestamps advanced only in an owned isolated DB; no mocked API/crypto.
```

`node src/browser_crypto/tests/interop.mjs /tmp/securemesh-d827608-crypto`

```text
WASM/native MLS interoperability passed in both initiation and messaging directions
```
