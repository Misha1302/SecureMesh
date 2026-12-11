# RFC 9420 ReInit laboratory trial

Scope: pinned OpenMLS 0.10.0-rc.1, RustCrypto 0.7.0-rc.1, native SQLCipher profile schema, two synthetic devices. Source: `src/crypto_core/tests/pq_reinit_lab.rs`; opt-in feature `pq-interop-lab` only. No product send policy or production suite changes.

This test uses the upstream ReInit commit, resumption PSK, successor builder and Welcome verifier. It changes classical suite 1 to the provider's experimental hybrid ML-KEM-768/X25519 + ChaCha20-Poly1305 + ML-DSA-44 suite. New signature keys keep the two BasicCredential names. This is **not independent PQ identity continuity**: the predecessor's classical authentication remains the migration trust assumption. It does not satisfy H1/PQ-08 or make a private release safe.

Checks implemented:

- commit ReInit and suspend both predecessor groups; attempts to send from them fail;
- persist authenticated ReInitInfo in SQLCipher, close connections and reopen before building/joining the successor;
- retain exact credential roster, verify successor suite and confirmation-tag agreement;
- reject damaged Welcome in a rolled-back transaction, then accept the original;
- exchange real MLS-encrypted text in both directions after reopen; reject tamper and replay, including replay after another reopen;
- reject a successor where the proposer replaces Alice's credential with Mallory; roll back the failed join and retain no successor group;
- use real native profile initialization/migrations and the same JSON storage codec; no fake cryptographic provider.

ReInitInfo includes secret key material: the test stores it only in disposable encrypted profiles, never in the evidence log. The trial does not implement native queue migration, competing successor arbitration, offline device policy, transport negotiation or network benchmarks. Its in-test journal acceptance is synthetic and provides no production authority. Tests use the same provider on both sides, not independent full-protocol interoperability.

Upstream constraints verified against the downloaded pinned source:

- `MlsGroup::reinit_info(proposal)` checks `Inactive`; it does not persist or authenticate the proposal for the caller. The application must atomically record the actual verified ReInit proposal and distinguish suspension from eviction. The trial extracts the receiver's proposal from the staged authenticated commit.
- The application must create only one successor and keep default member checks enabled. Product integration requires an atomic transition/reservation around group, roster, queue and persisted predecessor metadata.
- [Tagged upstream ReInit documentation](https://raw.githubusercontent.com/openmls/openmls/openmls-v0.10.0-rc.1/book/src/user_manual/reinit.md) describes the supported APIs. The old validation-status page saying ReInit is unimplemented is stale for this pin.
- [PR #2354](https://github.com/openmls/openmls/pull/2354), merged 4 December, changes experimental suite IDs to draft-08. It is an unreleased incompatible change; this trial does not upgrade dependencies or rewrite signed bytes.

## Commands and results

Build uses a separate reflink copy of the completed root target, two compilation jobs and workspace TMPDIR to avoid the environment's nearly full tmpfs.

```sh
TMPDIR="$PWD/.local/tmp" CARGO_BUILD_JOBS=2 \
 CARGO_TARGET_DIR=/home/micodiy/SecureMesh/.local/mass-launch-security-target \
 cargo test --locked --manifest-path src/crypto_core/Cargo.toml \
 --features pq-interop-lab --test pq_reinit_lab -- --nocapture
```

- Attempt 1 included `--offline`: exit 101, missing cached `keccak v0.2.2`; no test executed. See `pq-reinit-attempt-1.log`.
- Attempt 2 permits normal locked downloads: exit 101 during compilation, because the new test omitted `JsonCodec: Default` and used the config-builder method name on `MlsGroupBuilder`. Corrected only the laboratory test. See `pq-reinit-attempt-2.log`.
- Attempt 3, with cached dependencies and `--offline`: exit 0; **2 passed, 0 failed, 0 ignored**, execution 12.29 seconds, build 10.76 seconds. See `pq-reinit-attempt-3.log`.
- Adjacent existing PQ bootstrap/add/remove/rekey regression: `cargo test --locked --offline --manifest-path src/crypto_core/Cargo.toml --features pq-interop-lab --test pq_interop_lab classical_and_draft_hybrid_bootstrap_delivery_and_epoch_update -- --exact --nocapture` with the same environment: exit 0; **1 passed, 0 failed, 0 ignored, 4 filtered out**, execution 7.89 seconds. See `pq-reinit-regression.log`. This also checks that the real product KeyPackage validator still rejects the experimental suites.

This is incremental evidence for PQ-05/11 laboratory work only. Those acceptance criteria remain NOT_RUN for the full product. No independent audit, platform, GPRS, full-client migration or H1 qualification is claimed.

PRODUCTION_APPROVED=false
PUBLIC_LAUNCH_READY=false
SECURITY_QUALIFIED=false

Environment: Linux x86_64; `rustc 1.94.1 (e408947bf 2026-03-25)`.
Source parent before this laboratory change: `87518c0`; the hashes below bind the executed test and unchanged lockfile. The binary is an **unsigned laboratory test executable**, not an installable or release-approved app.

| Artifact | SHA-256 |
| --- | --- |
| `src/crypto_core/Cargo.lock` | `d63e132d52586c4ed9f1ed551b06eb6173ab1e6ca1b60f5ca6df6a21f336cd7d` |
| `src/crypto_core/tests/pq_reinit_lab.rs` | `2ddc9a6056c06fb8f2b6dd229fe8b46ec905b5ee6e5f452abd1e58d88efb459d` |
| `pq_reinit_lab-ed451e20da48b106` | `2c237571f36c400ab9f661c63b27cd256555f95a0796ac2d5d9572d740e73bdb` |
