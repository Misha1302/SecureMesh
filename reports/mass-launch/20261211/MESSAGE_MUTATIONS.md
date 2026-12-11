# Encrypted text edit/delete slice

PRODUCTION_APPROVED=false. Local implementation evidence only; not release approval or independent security audit.

## Contract

`edit_queue {group,id,target:{id,sender},text}` and `delete_queue {group,id,target}` return the ordinary MLS application outbox envelope `{group,id,epoch,kind:1,ciphertext}`. Action IDs must be fresh UUIDs. Exact retries return saved ciphertext. Only the original author **device** can mutate its text; shared-account/linked-device delegation is not claimed. Text limit is the existing 4000 Unicode scalar limit.

Timeline rows keep their original coordinates, timestamp, reply reference and delivery status, and add `edited`, `deleted`, `mutationPending`. A local action projects immediately; pending means an own action remains queued/held/local_pending, not that a remote device acknowledged the change. Deleted rows retain a placeholder with empty text and hidden reactions. Local replies, reactions, further edits and new deletes against a deleted target are rejected; delayed authenticated remote replies/reactions do not block receipt. Exact retry of a prior edit/delete remains allowed.

## Persistence and security boundaries

Mutations are authenticated MLS application messages, never clear server metadata. Authenticated event actor must equal original target sender. Original authored/incoming events remain immutable in SQLCipher for exact ciphertext/rekey/direct-reconciliation checks; display views apply the latest author edit or any terminal deletion. Delete wins regardless of delivery order; stale/equal edit revisions cannot change an accepted state. Same-revision actor equivocation is first-local-arrival, not Byzantine cross-device convergence.

Shared append-only control ID reservations prevent a compacted mutation/reaction ID from later becoming a visible text. Remote current materialized state is compacted; missing-target materialized states are bounded at 256 per conversation. Over-budget authenticated actions are ignored without blocking the journal cursor. Thus unbounded hostile orphan floods cannot force unlimited materialized state, but may cause later legitimate missing-target actions to be ignored; no guaranteed convergence under that flood is claimed. Journal and ID metadata remain append-only. Outbound records remain available for exact retry and trusted epoch refresh.

Mutations follow the normal durable queue, self-update re-encryption and verified revocation recovery; membership widening holds own actions alongside text/reactions. Nearby remains text-only and rejects incoming control events transactionally. Journal bundle recovery integration is owned by the security agent.

## Local read behavior and limits

Timeline, incoming history, literal search, paginated history, favorites, pin, link directory and conversation preview resolve effective text. Deleted entries are excluded from search/favorites/pin/links. Original immutable content is not returned by those display paths. Old read-only snapshots and standalone text archives lacking the mutation schema retain their versioned reader path; missing views when a mutation schema exists are errors, never a fallback to original text.

This slice only edits/deletes **text**. Attachment/caption mutation is rejected; no media deletion guarantee is claimed. New linked-device text-history exports and standalone text recovery copies omit mutated originals until an authenticated mutation export protocol exists. Already transferred `restored_history`, old archive snapshots, screenshots, peer copies and external backups do not retroactively change. Deletion is a best-effort participant display request, not secure erase. Full encrypted profile snapshots retain internal originals and mutation records.

## Validation

Final command logs and results accompany the commit. An initial reorder fixture failed because it skipped six sender generations and then requested the source beyond OpenMLS's existing reorder window; the test was split into bounded reorder plus independent late-peer-control cases without relaxing cryptographic configuration. An initial run passed edit/delete reader projection, restart and self-update, with that reorder fixture failing. Final results are recorded below after execution.

Final execution (all exit 0), using `TMPDIR=$PWD/.local/tmp`, `CARGO_BUILD_JOBS=2`, isolated `CARGO_TARGET_DIR=/home/micodiy/SecureMesh/.local/mass-launch-message-actions-cached-target`:

- `cargo test --locked --manifest-path src/crypto_core/Cargo.toml --lib --test message_mutations --test profile_archive --test history_pages --test history_search --test favorites --test media_directory -- --nocapture`: 27 passed across seven test binaries; `mutation-regressions-final.log`. Includes real MLS forged author/actor rejection, first-revision equivocation no-op, compacted-ID anti-reuse, transactional persistence failure rollback, unsupported nearby-control rollback, mutated export omission, old snapshot/fresh standalone text archive. Negative SQLCipher password/corrupt-copy tests intentionally print authentication errors.
- `cargo test --locked --manifest-path src/crypto_core/Cargo.toml --test message_mutations -- --nocapture`: final expanded four tests pass; `mutation-focused-final.log`. Edits/delete across restart, every secondary display reader, exact retries, unknown target/group and other-device rejection, terminal delete before edit/source, delayed reply/reaction, edit-only reorder, self-update re-encryption/drain, attachment rejection. Attachment test fixture uses a canonical UUID conversation as required by the existing attachment protocol.
- `cargo test --locked --manifest-path src/crypto_core/Cargo.toml --test directory_bootstrap queued_mutation_does_not_deadlock -- --nocapture`: one passed; `mutation-roster-recovery.log`. Real three-device verified membership Add/revoke/Remove, pending mutation re-encrypts and decrypts on remaining observer.
- `cargo fmt --manifest-path src/crypto_core/Cargo.toml -- --check` and `git diff --check`: exit 0.

The adjacent favorites suite initially exposed missing IDs/actors on legacy display-only rows. The decorator now preserves those rows without treating them as authenticated mutable targets; final favorites and archive regressions pass. Broader API/native/chaos gates remain with root integration; mutation orphan-flood behavior is statically reviewed here, not claimed as a dedicated runtime stress test. Tests use actual OpenMLS and SQLCipher, no fake crypto or shared database/netem resources.
