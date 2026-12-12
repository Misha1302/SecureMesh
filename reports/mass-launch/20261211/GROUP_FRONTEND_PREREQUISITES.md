# Private group frontend prerequisites — read-only inspection

Inspected server worktree commit `0df6888` on 2026-12-11. This is a dependency map and proposed implementation contract, not execution qualification. PRODUCTION_APPROVED=false. No UI was enabled and no build was run for this inspection.

## Existing implementation and missing authority

- `src/crypto_core/src/lib.rs:456` initializes an OpenMLS **device** SignatureKeyPair, stores identity/public key and self device pin. `onboarding.rs` and Flutter `account_setup.dart` persist resumable device login/session/profile state. They do not provision an account-root SigningKey.
- `src/key_directory/src/group_invitation.rs` signs invitations and acceptances with a caller-provided root SigningKey. These pure functions do not establish persistent local root ownership. `store/rosters.rs::pin_account_root` persists only public roots and rejects replacement.
- `Store::consent_founding_group`, `offer_founding_group`, `prepare_founding_group`, `join_founding_group_with_receipt`, `accept_founding_activation` and guarded queued-group handoff provide distinct crypto/trust stages. Consent is not transport authority; preparation is not activation.
- The API exposes `/v1/group-foundings`, offer, lease, establish-pending, join-receipt, activate and activation routes. These are separate from the DM flow.
- `/v1/directory/witness-observations` reads a configured absolute file containing already-created signatures. It does not generate witness observations. Inspection of API route registrations found no account-root/AKD roster publication, lookup-proof or checkpoint-advance HTTP service. Rust writer/verification components are not evidence of such a deployed service.
- Flutter calls crypto_core via generated FRB NativeClient. Its existing LinuxDirectoryHandoff is explicitly Linux-only and supplies attach/freshness/handoff, not group creation or root signing. No private-group creation/formation UI was found in the inspected Flutter lib. Existing DM flow cannot supply missing group authority.

## Next minimal complete Standard component

Implement local account-root custody and typed signing inside the SQLCipher-backed native Store before activating group UI. Reuse existing Ed25519 and canonical roster/invitation/acceptance formats; do not create a crypto protocol.

1. Explicit owner action creates a root only when authority is absent. Persist the secret only in the encrypted profile, bound immutably to canonical account, owner device and directory VRF. Expose status/public fingerprint only; never export the seed through Dart, generic JSON, archive conveniences or logs. Review encrypted archive/recovery semantics explicitly rather than accidentally including authority in portable profile data.
2. Creation is not independent trust, directory publication or a witnessed current roster. If a public account pin already exists and the local secret is absent, deny replacement: generating a random key cannot recover the existing authority. Existing local authority must match the pinned public root and immutable binding. Account login success alone cannot establish that match.
3. Keep bootstrap pending until independent pin/publication and current self roster evidence exist. The initial local root can sign a constrained first roster as a publication candidate, but cannot authorize group founding while publication/freshness is missing. This bootstrap dependency must be solved explicitly; requiring an already-published self roster before initial key creation is circular.
4. Typed invitation/acceptance operations derive the signing account from stored authority, check current trusted self device, independent root pin, canonical exact audience and fresh witnessed KT evidence, and sign only their reserved domains. No generic arbitrary-byte root-sign operation. Persist immutable invitation intent and replay identity before returning a signed artifact; recover the same artifact after restart.
5. Test actual SQLCipher close/reopen, stable public key, wrong passphrase, wrong account/device/VRF, existing pin mismatch, repeated create, absent secret with existing pin, stale/revoked self proof, wrong audience, domain confusion, failure rollback and simultaneous create. Use real Ed25519 verification and actual Store fixtures; never claim fixtures constitute production directory provisioning or PQ qualification.

## Frontend orchestration contract after prerequisites

The following are proposed semantic stages, not claims of currently exported FFI methods. Native persisted state must be the source of truth; Dart presents it and transports exact native artifacts.

| Stage | Required action and authority |
|---|---|
| root unavailable | Show actionable local authority/provisioning status; no Create submission |
| audience draft | Resolve independently pinned accounts and full current device rosters; select explicit owner/member roles |
| invitation signed | Native validates and signs immutable audience/checkpoint/TTL/nonce; UI displays exact participant/device audience |
| collecting consent | Each account explicitly approves and signs its own acceptance with local root; no implicit approval from session or server |
| consent recorded | Native validates complete acceptance set and current proofs; persist exact transcript before any offer |
| offering | Native reserves per-device one-use KeyPackage; publish exact artifact with stable invitation/lease identity |
| preparing | Creator leases exact complete audience packages and native produces one batch Add/epoch-one transcript |
| establishment pending | POST exact native result; on ambiguous network result reconcile by invitation before retrying identical bytes |
| adopting | Each recipient native verifies full roster/consent/transcript and joins atomically; persist join receipt before upload |
| activation pending | Server collects all device receipts; native verifies returned activation certificate against local founding state |
| active | Only guarded native dispatch plus current self/KT/freshness checks permits queued text transport |

Every mutation requires durable idempotency/restart semantics. Native rejection leaves the UI in a resumable held state and preserves the reason; changed audience/checkpoint/expiry requires a new reviewed invitation, not mutation of a signed intent. Lock/dispose cancels frontend work and invalidates connection capabilities. Never infer active from a successful HTTP response alone, fill a generic DM verifiedChats entry to bypass admission, or use ordinary signing/DM creation as fallback.

Remaining contracts to settle before frontend implementation: native root-custody API and bootstrap trust flow; real directory publication/proof acquisition and independent witness operation; signed invitation/acceptance exchange/storage routes; cross-platform attached Store bridge; durable aggregate formation state/query and exact error taxonomy. These are implementation dependencies, not reasons to activate placeholder UI.
