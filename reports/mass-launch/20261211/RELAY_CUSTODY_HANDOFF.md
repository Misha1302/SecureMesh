# Protected opaque custody handoff — implementation contract

Base: 180583d. Status: implemented; final targeted unit and integration regressions PASS. PRODUCTION_APPROVED=false.

This slice supplies a typed synchronous native transport handoff for an already stored opaque frame. It does not interpret frame contents, grant endpoint/group trust, refresh KT, route packets, confirm device delivery, advance MLS/journal state, or qualify asynchronous DTN. Existing 60-second endpoint handshake limits remain.

Resource bounds stay unchanged: payload at most 4096 bytes; 256 rows including tombstones; 1 MiB live payload; local TTL at most 60 seconds; four local forwarding attempts. These are local bounds, not global hop/copy/TTL proofs. Default relay consent remains disabled.

The caller supplies an unlocked profile token and canonical frame SHA-256 ID, not arbitrary outbound bytes. The implementation borrows the exact unlocked native profile, checks supported trusted profile and opt-in consent, persists observed clock/expiry cleanup, reserves and commits an attempt before any transport callback, then reacquires a writer snapshot and checks current trust, consent, exact stored bytes/hash/expiry. The callback receives those bounded bytes directly and runs once while the writer/profile guard remains held. A detached return value is not authorization.

No callback may run for an invalid/locked/revoked/unsupported profile, disabled consent, retired/expired/missing/changed frame, backward clock, or exhausted local budget. If state changes after durable reservation but before enqueue, rejection conservatively consumes the reservation. A failed, partial or uncertain enqueue and process death after reservation never refund the attempt. Successful enqueue is not a custody ACK or final endpoint receipt.

The trusted callback must be an already-ready, synchronous, nonblocking transport enqueue; it must not wait for readiness or ACK and must not reenter the store. Arbitrary callback execution time cannot be forcibly bounded by this API. Tests will use ready socket pairs and deliberate errors/crashes, not real radio adapters.

Required evidence before completion: callback-zero negatives, exact bytes and quota accounting, consent/trust/expiry race at the two-transaction boundary, writer lock exclusion, callback error/partial-write accounting, reopen, real process abort before/after durable reservation and at callback, plus relevant existing custody/Nearby regressions. Builds ran only after the parent released the resource window, with CARGO_BUILD_JOBS=1 in the separate cached native target. Actual outcomes are recorded below.

## Implementation and evidence

`api::handoff_relay_custody(token, id, enqueue)` borrows the exact live profile with the existing nonblocking native profile guard. New `relay_custody/handoff.rs` holds reservation and final writer transactions; the original custody JSON/storage API remains compatible but its detached frame output is still not transport authority. No radio adapter or C/Flutter ABI is claimed by this Rust-only slice.

The reservation transaction commits both the observed clock floor and attempt before the callback. Failed ordinary final validation or callback errors commit final maintenance too. On process death during the callback, the earlier reservation/floor survives; the final additional clock sample/cleanup may roll back. This is not a claim that every sampled time or callback outcome can be made durable atomically with an external transport. An enqueue callback must obey the ready/nonblocking contract; the API cannot police the runtime of an arbitrary trusted callback.

First targeted run: exit 0, six unit harness entries passed (five substantive tests plus the subprocess child entry that returns immediately when not invoked by its parent). Four real SIGABRT child processes test before reservation COMMIT, after COMMIT, before enqueue, and inside callback. Core dumps are disabled with prlimit. Reopening/reusing the actual SQLCipher store observes zero reserved attempts only before COMMIT, one in the other three cases, and a fresh retry consumes one more.

The ready Unix socket fixture checks exact ciphertext bytes, a deliberate partial write followed by error, durable quota across lock/reopen, maximum four attempts, and rejection of nested typed reentry. A second real SQLCipher connection cannot change policy while the callback writer guard is held. Callback-zero controls cover unknown/locked profile, invalid ID, pending/unsupported/unenrolled owner, corrupt stored bytes, and post-reservation consent withdrawal, revocation, changed bytes, expiry and clock rollback. Expiry cleanup/floor persists even when the expired attempt rejects. No source-group/outbox authority is created.

Actual RED mutation run: replace final live current-frame lookup with the reserved snapshot AND refund the attempt when the callback returns error. Exit 101; two tests fail: disabled consent reaches the callback, and partial-write budget is 1 instead of 2. Four other harness entries pass. Raw: custody-handoff-red.log. This is deliberate mutation evidence, not a claim that the preexisting storage-only implementation exposed this new API.

Restored final unit GREEN: exit 0, seven entries pass (the six handoff entries above plus the existing clock/quota/storage rollback test); raw custody-handoff-green.log. `cargo fmt --check` and `git diff --check` pass.

Commands from this worktree use `CARGO_BUILD_JOBS=1`, `CARGO_TARGET_DIR=/home/micodiy/SecureMesh/.local/mass-launch-message-actions-cached-target`, `TMPDIR=$PWD/.local/tmp`:

```
cargo test --offline --locked --manifest-path src/crypto_core/Cargo.toml --lib relay_custody -- --test-threads=1
cargo test --offline --locked --manifest-path src/crypto_core/Cargo.toml --test relay_custody --test nearby_peer --test direct_pending_bound -- --test-threads=1
```

The related existing integration tests use real MLS/SQLCipher and component-level Nearby transfer; they do not make this new ready-socket handoff a physical radio or asynchronous multihop test. Arbitrary long delay, endpoint restart of the 60-second handshake, directory-admitted Nearby, authenticated end-to-end routing/lifetime, global copy/hop limits, platform background transport and external audit remain open.

Peer review: the group implementation agent read the initial custody source without editing or executing it and found no concrete authority/refund bypass. It suggested a final clock sample after SQL/hash validation, immediately before enqueue. That hardening was implemented with controlled third-sample expiry and rollback cases. A dedicated RED mutation replacing the last sample with the earlier timestamp exits 101 on the `enqueue_expiry` callback-zero case (custody-handoff-deadline-red.log). The mutation was restored. A scheduler pause after the last sample or inside an arbitrary trusted callback remains outside any hard TTL guarantee.

Final restored-source validation: `custody-handoff-final-green.log` records 7 passed/0 failed (4.68s); `custody-handoff-final-regressions.log` records all three existing integration targets passed/0 failed, command exit 0. No production source changed after these final runs. The finalized source and input hashes are in custody-handoff-inputs.json. Intermediate logs remain separately named, and the final runs include the pre-enqueue clock hardening.
