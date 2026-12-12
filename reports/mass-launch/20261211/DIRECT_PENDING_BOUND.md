# Direct-ingress reconciliation backpressure

Base: f1078cc, isolated branch codex/mass-launch-direct-pending-bound. Linux native Rust/OpenMLS/SQLCipher component; synthetic accounts/messages only. PRODUCTION_APPROVED=false.

## Problem and change

Off-server ingress previously retained an unbounded direct_pending reconciliation spool. The new profile-wide limit is256 unreconciled logical messages. A new logical message is rejected before MLS generation processing when the spool is full. Existing rows/history are never evicted or expired to make space. An exact authenticated duplicate remains ACK-able at capacity and after profile restart. Authenticated server journal reconciliation frees one slot, allowing the same previously rejected ciphertext to be retried.

This limits the reconciliation spool, not total conversation history, the sender's durable server outbox, or global DTN copies/hops. A participant can fill its peer's bounded off-server backlog; the sender must retain unsent/unacknowledged ciphertext and wait for reconciliation. This introduces backpressure without granting custody, delivery, server sequence or membership authority. The ordinary server path remains available. If accepted off-server messages can never appear in the server journal, their slots remain occupied; this slice deliberately does not invent an unsafe eviction or expiration rule. A future explicit retention/recovery policy is needed for that long-lived case before full offline/DTN qualification.

## Actual validation

The final fixture creates64 real independently pinned sender profiles and one receiver. Each sender queues four MLS texts in its own two-device chat, then transfers them through existing signed/sealed Nearby handshakes. This fills the receiver's global spool with256 actual messages without fabricating pending rows or server ACKs. Each source remains within the existing five-generation per-chat dispatch window. The257th text is the first sender's fifth queued generation.

With the bound active, that ciphertext is rejected; incoming/pending counts and server cursor remain unchanged, and the original outgoing ciphertext remains queued. SQLCipher close/reopen preserves the full condition. A duplicate of the first accepted text still yields the identical genuine endpoint receipt, verified by its sender. Journal ingestion of that original text frees exactly one slot. The same rejected ciphertext then succeeds once, with its exact original text; another retry is duplicate-only. Only actual journal ingestion advances the server cursor to1.

NativeClient exposes the stable CRYPTO_OR_STORE_REJECTED boundary, not the internal backlog explanation. The negative control uses the identical valid final fixture against the exact f1078cc direct_ingress.rs source: it fails because the257th message is accepted and issues a device receipt. This is the actual RED; the earlier fixture failures are not counted as evidence for the defect.

| Receipt | Actual outcome | Meaning |
| --- | --- | --- |
| direct-pending-red.log | exit101 | Initial single-sender fixture hit the pre-existing dispatch window before overflow; not valid RED. |
| direct-pending-green.log | exit101 | Same initial fixture issue with cap present. |
| direct-pending-fixture-diagnostic.log | exit101 | Named nearby_request_wire as the rejecting operation; generic native errors intentionally preserve boundary. |
| direct-pending-green-fixture-fixed.log | exit101 | Three senders were still insufficient for the five-generation per-chat window. |
| direct-pending-green-final.log | exit0,1 test,47.22s | Final64-sender fixture passed. |
| direct-pending-red-actual.log | exit101,1 test,36.85s | Exact baseline ingress accepted257th message, falsifying required bound. |
| direct-pending-regressions.log | exit0,7 tests | Bound restored: final fixture1, mutations4, Nearby1, relay custody1 all passed. |

Commands use CARGO_BUILD_JOBS=1, CARGO_TARGET_DIR=/home/micodiy/SecureMesh/.local/mass-launch-message-actions-cached-target, TMPDIR=$PWD/.local/tmp and cargo test --offline --locked --manifest-path src/crypto_core/Cargo.toml. The focused case is --test direct_pending_bound -- --test-threads=1; final related tests also select --test nearby_peer --test message_mutations --test relay_custody. For the actual RED, the green ingress source was backed up locally, replaced with git show HEAD:src/crypto_core/src/direct_ingress.rs at f1078cc, and restored immediately after the test exit. Root's source, binaries and network measurements were untouched.

No physical radio, automatic routing, asynchronous DTN, directory-admitted Nearby or independent security audit is claimed. Journal reconciliation is tested at the native ingest boundary, not through an HTTPS server in this fixture. Earlier fixture failures and corrected final controls are retained rather than hidden.

Final cargo fmt check exited0. direct-pending-results.json records exact source/lock and focused test-binary hashes plus toolchain identity. Timings are execution receipts under shared-host load, not a performance benchmark.
