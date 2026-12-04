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
