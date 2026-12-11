# Directory generation/dirty fence — independent read-only review

Inspected integration `151b0cccba7adbdb07a26a7f005576f5f73530c0`. No API, trigger or worker is implemented by this report; no tests/builds run for this review. HTTP/worker activation must remain disabled until these dependencies are implemented and tested. PRODUCTION_APPROVED=false.

## Existing mutation inventory

| Mutation | Existing source and serialization | Generation effect |
|---|---|---|
| New device registration; first device may be trusted | `Identity.cs:416` FinishDeviceSignIn; caller holds users FOR UPDATE; existing device FOR UPDATE, then INSERT at447. Password/passkey sign-in share this function. | Increment only if new device is trusted and not revoked. Pending registration alone does not change active roster. |
| Enrollment activation | `DeviceTrust.cs:129` LockAuthenticatedProfileOwner, then trusted=true at147. Helper locks users FOR UPDATE and rechecks session. | Increment on actual transition into active set. Exact activation replay does not increment. |
| Revoke device | `Identity.cs:408` LockTrustedProfileOwner, then revoked=true at409. | Increment if previously active. Repeated revoke does not increment. |
| Account deletion | `AccountRemoval.cs:108` users FOR UPDATE; devices sorted FOR UPDATE at133; explicit DELETE devices at163 before user deletion. | Active removals invalidate directory state. Missing account/registration must never default to clean. Historical AKD records cannot be deleted by rolling back a head. |
| Metadata/login updates | `DeviceMetadata.cs:40`, `Identity.cs:452`: device_name, client_os, last_login_at | No active-set generation change. |
| Active id/user_id/public_key changes, trusted demotion, unrevocation, raw INSERT/DELETE | Not found in ordinary application mutation paths; possible older/admin/migration DML | Trigger must cover semantic change despite absent new-API checks. Owner changes affect both old and new accounts. |

`Security.cs:69` locks account FOR UPDATE for profile mutations. Delivery helper at86 locks actor account FOR SHARE. Group pending validation (`GroupFoundingPending.cs:35`) locks every account in sorted order FOR UPDATE and active devices FOR SHARE. Activated send (`GroupFoundingActivation.cs:34`) locks every account sorted FOR SHARE and compares exact active device/key set. Existing current paths therefore already share the necessary account serialization. This does not prove arbitrary old/raw DML does so.

## Authoritative generation mechanism

A database trigger on INSERT/UPDATE/DELETE of devices should increment users.directory_device_generation only when the projected active roster changes: active means trusted AND NOT revoked; its tuple is account ID, device ID, signing key. Metadata and unchanged active tuples do not count. Increment both affected owners in deterministic order for a moved active device. Multiple changes in one statement may advance more than once; only monotonicity/equality is required. Overflow must reject, not wrap. Missing state for an account required by a current operation is an error, not generation zero.

A row trigger protects ordinary old-binary DML even if the application has no generation code. It does not by itself protect reads or confer trust. Existing users-first mutations remain preferred. Device-first older/raw UPDATE can already hold a device row before its trigger takes the user lock, producing a deadlock against user-first group/worker operations. Let PostgreSQL abort the entire transaction and retry only a bounded idempotent operation; do not catch that failure and continue publication. Test this lock inversion explicitly. Application roles must not bypass triggers or independently edit authoritative generation/registration state. Existing development connection permissions are not evidence of such production separation.

## Outbox and worker state

Initial native roster has one self device, so publication rejects accounts with multiple active devices. It never silently signs/publishes a partial roster. The accepted outbox binds account, actor device/key, immutable root, exact signed bytes, stable publication ID, current generation and full roster digest. One initial registration per account; conflicting root/bytes/id is an error, never implicit rotation.

The worker acquires the global writer serialization lock, then sorted account locks, then reads the complete current device set. Before the first attempt it persists the exact prior AKD head and job bytes; retries preserve that original prior/id/batch. SQLCipher Writer atomically commits records, head and receipt. PostgreSQL and Writer do not share an atomic commit: after a crash, inspect/replay the existing receipt rather than generating a new operation.

If devices drift after Writer commit but before the PostgreSQL receipt is committed/reconciled, retain the committed historical leaf/receipt and mark published_stale/held. Never claim the leaf was unpublished, rewrite it, advance published_generation to current without a matching signed update, or return ready based on receipt existence alone. Generation equality and exact digest/set checks are both required. Registration/account deletion must remain fail-closed when historical publication data still exists.

No broad account freeze is required: allow revocation/enrollment normally, make only the affected directory-backed operations dirty/held, and implement the separately authorized root-signed versioned update lifecycle before claiming those operations automatically recover.

## Required gate coverage

| Surface | Required behavior |
|---|---|
| Initial registration acceptance | Current trusted authenticated actor, native device-possession endorsement, exact root-signed self-only roster, locked current generation. A backend root registration is not an independent client pin. |
| Worker commit/recovery and status | Recheck exact current generation/set under lock. Historical receipt may be returned as historical/current=false; readiness requires matching publication plus witnessed evidence. |
| Current roster lookup/batched group proofs | All requested accounts must be present, clean and match the typed published roster. Proofs and witness evidence must name the same checkpoint. Do not mix latest Writer proofs with older witnessed heads. Current Writer lookup has no externally exposed historical-checkpoint HTTP contract. |
| Checkpoint, consistency, witness observation reads | These establish mathematical directory continuity/freshness, not equality with current PostgreSQL device state. Historical reads may remain available with explicit semantics; one dirty account must not globally disable unrelated accounts. No response may install client VRF/root/witness pins automatically. |
| Group create/offer/lease/establish/join/activate | Gate all involved accounts on generation/digest and existing exact full-audience checks. Completed-own-receipt recovery may return historical bytes without granting a new current activation. |
| Group send and queued dispatch | Gate current authoritative directory state for all audience accounts as well as native KT checks. HTTP and WSS share Delivery.Send (`Stream.cs:64`); enforce centrally per operation, not only once at socket open. |
| Sync/ack and other reads | Current `Delivery.Sync:102` and Ack:146 recheck actor session/membership, but do not call the full group send validator. Historical ciphertext reads are distinct from claims of current roster/activation readiness. Decide and test the policy explicitly; do not claim a write trigger protects SELECT. If current group readiness is exposed here, apply the same clean-state predicate. |
| Old-binary writes | Database guards for group activation and message INSERT must independently evaluate clean state and exact audience under account locks. A transaction-local “checked” marker alone is not authoritative. Preserve existing pending-group namespace isolation and rollback barriers. |

PostgreSQL has no SELECT trigger. New read gates need explicit handlers/security views or separately audited RLS; adding a generation trigger alone cannot qualify old-binary read behavior. Current activation migration already has write guards, and pending migration purges founding state on device deletion, but neither implements this directory-generation contract.

Clients may retain a valid witnessed proof until its bounded freshness window ends. A server trigger cannot promise immediate offline/direct-transport knowledge of revocation or dirty state. Maintain server-side gates even when a client supplies a cryptographically valid cached proof; do not claim the new database mechanism removes that distributed freshness boundary.

## Minimum real regression matrix before enabling the service

Actual PostgreSQL plus persisted SQLCipher Writer and separate witness ledgers: register/replay/conflicting root; multi-device initial rejection; pending vs active insertion; activation/revoke/no-op/metadata; raw old-style DML and alias/key/owner changes; account deletion; lock inversion/rollback; two workers; crash before/after Writer commit and before PostgreSQL ACK; restart with generation drift; witnesses lag/quorum recovery; stale/mixed-head proof rejection; current proof and group admission/send hold while dirty; HTTP/WSS parity; existing unrelated DM/profile actions remain usable. A historical receipt and an ordinary Writer unit PASS are not service activation qualification.
