# Authenticated message controls in journal recovery

PRODUCTION_APPROVED=false. This is compatibility within the existing authenticated two-leaf recovery protocol, not a DTN implementation or PQ qualification.

## Defect and change

A legitimate journal prefix containing a reaction (and subsequently an edit/delete) failed the recovery import's plain-text-only postcondition. Because recovery must verify a full ordered prefix, dropping the control from a bundle cannot recover later text. This regression is reproduced by a real two-device OpenMLS test; a valid full-prefix peer proof is rejected before the fix.

The importer now accepts a durable supported-action ID after the existing authenticated `ingest` succeeds. The action table is populated only by recognized, validated reaction/edit/delete processing, including no-op stale revisions and compacted tombstones. Exact journal digest/sender/sequence binding precedes this classification. No untrusted outer action/type field authorizes acceptance. Private-file and call-signal IDs remain excluded. The existing final full-prefix device receipt, unchanged membership and revocation checks remain mandatory, in the same SQLCipher/OpenMLS transaction. Existing limits remain 32 events and 256 KiB aggregate decoded ciphertext.

## Independent review of mutation implementation

Two findings were sent to the feature author and addressed there, not by this journal patch:

- Display views were absent from historical read-only snapshots and standalone text-recovery v1 files. Archive paging needs a strict legacy schema path, not fallback to original text on arbitrary projection errors.
- Nearby's text predicate could accept new edit/delete controls with `text` fields although its duplicate/rekey reconciliation requires `incoming` text. The text-only nearby path must reject these controls atomically until full support exists.

Static review also checked MLS sender/target author binding, terminal delete ordering, shared ID reservation after compaction, and queued-epoch/revocation recovery inclusion. This is engineering review, not an independent security audit. Best-effort deletion does not erase immutable originals, older transferred histories or another device's copies; no Byzantine convergence or universal deletion assurance is claimed.

## Execution evidence

All commands ran in `/home/micodiy/SecureMesh/.local/mass-launch-security-journal` using workspace TMPDIR, `CARGO_BUILD_JOBS=2`, and isolated `CARGO_TARGET_DIR=/home/micodiy/SecureMesh/.local/mass-launch-security-target`.

Before implementation, `cargo test --manifest-path src/crypto_core/Cargo.toml --locked --offline --test journal_controls` exited 101 (one failure). `journal-controls-red-confirmed.log` explicitly identifies rejected `journal_bundle_import`; initial `journal-controls-red.log` contains the same failure with a less specific assertion message.

On the old lock before the dependency remediation:

- `cargo test --manifest-path src/crypto_core/Cargo.toml --locked --offline --test journal_controls --test journal_bundle`: exit 0, seven passed (one new reaction recovery test, six existing negative/regression tests), none ignored. Log `journal-controls-reactions.log`.
- `cargo test --manifest-path src/crypto_core/Cargo.toml --locked --offline --test journal_controls own_action_echo_requires_peer_prefix_before_settling_outbox -- --exact`: exit 0, one passed, two filtered, none ignored. Log `journal-controls-own-echo.log`.

The old-lock logs are only development evidence, not final candidate qualification.

Final prerequisites: mutation commit `235079f` (local cherry-pick `2d7c325`) and dependency remediation `2cad6bd` (local `d2ba8a0`). Final crypto-core Cargo.lock SHA-256: `ccd6c139c68fdc37304bf09c9bfdc8032d377bcb9c93bc9fb9004b3626741fd3` (serde_json 1.0.157, serde family 1.0.230, ecdsa 0.17.1).

- Initial patched offline attempt exited 101 because ecdsa 0.17.1 was not cached. Preserved `journal-controls-patched-offline.log`.
- Retried with network enabled and the same locked versions: `cargo test --manifest-path src/crypto_core/Cargo.toml --locked --test journal_controls --test journal_bundle --test runtime_profile_policy --test message_mutations`: exit 0; 14 passed, 0 failed, 0 ignored. Log `journal-controls-patched.log`.
- After adding the explicit valid-call-prefix negative control, final `cargo test --manifest-path src/crypto_core/Cargo.toml --locked --offline --test journal_controls --test journal_bundle --test runtime_profile_policy --test message_mutations`: exit 0; **15 passed, 0 failed, 0 ignored** (journal controls 4, prior journal regressions 6, mutations 4, runtime policy 1). Log `journal-controls-final.log`.

The four new integration tests use independent real MLS/SQLCipher profiles and peer-generated full-prefix proofs. They cover reordered reaction revisions and removal tombstones, payload compaction, delete-before-original and later edits without resurrection, an independent active edit, exact replay after reopen, corrupt-proof rollback including action state and sender generations, own-action echo settlement only after valid proof, and a valid signed call-control prefix rejected atomically while normal journal ingestion still succeeds. Existing tests retain attachment, remote commit, revocation, group binding and ordering rejection.
