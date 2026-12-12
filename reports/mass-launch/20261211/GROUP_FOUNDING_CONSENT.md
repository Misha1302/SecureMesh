# Founding-group consent prerequisite

Base `ed674ea`. Component-only; `PRODUCTION_APPROVED=false`. FR-M02, FEAT-02, V3-18/V3-43 remain incomplete. No deployment, server publication, real-user consent, group transport enablement, PQ qualification or external audit.

## What is executable

New `group_invitation` wire module uses existing `ed25519-dalek` strict signature verification and SHA256 with distinct `SecureMesh/group-founding/invitation/v1` and `.../acceptance/v1` domains. It introduces no cryptographic primitive. The bounded, canonical invitation binds:

- Nonzero canonical group and invitation UUIDs; exact directory VRF, checkpoint epoch and checkpoint root.
- Existing classical suite1 and terminal founding epoch1 only. This means a future single batch Add from epoch0; this component does not perform it.
- Issued/expiry seconds with maximum24-hour lifetime; inviter account and active device.
- Sorted complete3..16-account audience with exactly one owner, who must be the inviter; explicit owner/admin/member roles; sorted full active device IDs and signing keys, maximum64total and20/account, no duplicate device or key ownership.

The independently pinned inviter account root signs the invitation, thereby authorizing the named active inviter device to propose this exact founding audience. Each participating account root separately signs the exact invitation digest and its own account under the acceptance domain. A device, role, group, expiry or directory change changes the accepted transcript. No unknown key supplied by a relay is trusted. The existing account-root lifecycle used by roster publication is assumed for signing; native UI/root-key handling is not implemented here. No new generic native device signer was added.

`FoundingInvitation::inspect_unverified` provides bounded display fields, always `verified:false`; parsing is not verification. `Store::consent_founding_group` is an explicit local-consent operation after presenting the exact proposal. It checks the existing trusted supported local profile, actual pinned account roots, accepted signed roster bytes, real AKD proofs at the exact pinned checkpoint, witnessed freshness, local active account/device, every participant acceptance, and exact full roster coverage. It then atomically persists the complete signed invitation and all signed acceptances in SQLCipher, with immutable group digest and one-use invitation-ID reservation across groups. It also binds the same immutable account set used by the earlier MLS roster matcher.

Exact retries while valid are idempotent. Every retry repeats signature/proof/current-roster/freshness/expiry checks, including after restart. Changed invitations, role changes, cross-group nonce reuse and expired/revoked retries reject. A savepoint rolls back consent writes on a conflict while the surrounding transaction retains the witnessed monotonic clock floor. This is a local reservation, not globally enforced uniqueness or an admission/dispatch capability.

## Actual validation

From this worktree, all cargo tests used `CARGO_BUILD_JOBS=2`, `TMPDIR=$PWD/.local/tmp`, `CARGO_TARGET_DIR=/home/micodiy/SecureMesh/.local/mass-launch-security-target` and `--locked`.

1. `cargo test --locked --manifest-path src/key_directory/Cargo.toml --test group_invitations`: first exit101; test called nonexistent `Witness::advance`. Corrected to existing verified `Witness::cosign`; no production crypto change. Original `group-invitations-first.log` retained.
2. Same command, second run: exit0,2passed,0ignored (`group-invitations-second.log`).
3. `cargo test --locked --manifest-path src/key_directory/Cargo.toml --test group_invitations --test group_rosters --test package_set`: exit0,12passed,0ignored (`group-invitations-final.log`):2new consent+7group matcher+3existing DM/package/revocation tests.
4. Same consent-only command adds a fresh-checkpoint, freshly proven revoked inviter negative beyond the stale-anchor replay check: exit0,2passed,0ignored (`group-invitations-revocation-final.log`). Final authority run adds a fully signed wrong checkpoint root and a local account/device-owner mismatch: `group-invitations-authority-final.log`, exit0,2passed,0ignored.
5. Targeted `rustfmt --edition 2021 --check` on the3new Rust files and `git diff --check`: exit0 (`group-invitations-format.log`). No dependency/lock changes. key_directory lock SHA256 `9a8b577b6e77b3210dd50183483745495e473a590ee3a4b315ebc67408705f22`.

The fixture creates four independent real NativeClient keys/KeyPackages belonging to three accounts (plus a fifth wrong-key negative). All four profiles independently pin the roots, accept real root-signed AKD roster proofs, enroll real3-of-4 witness observations and save the exact same consent. This is **pre-establishment**: it creates no MLS group, performs no Add, and explicitly verifies that queuing to the proposed group still fails. It does not claim that a sequential Add fixture reached founding epoch1.

Negative coverage includes missing acceptance/proof, wrong root signer, wrong accepting account/order, malformed/truncated/trailing/oversized wire, wrong epoch/unknown role, wrong key and device-account reassignment, fully signed foreign checkpoint root and mismatching local account, invalid owner/device/roles, unsorted or duplicate device audience, overlong/future/expired invitations, exact saved replay after real expiry, validly re-signed role changes, cross-group nonce reuse, acceptance reuse for another proposal, restart and stale proof rejection. A real audited AKD successor and witness cosignatures revoke a device; old saved acceptance rejects, and a newly signed proposal naming that revoked inviter rejects even with current proofs. Mutation/rekey/MLS-group tests are covered separately, not implied by this consent fixture.

Quality agent performed read-only peer review of the format, exact root/roster checks and savepoint/clock-floor handling and reported no concrete authorization/atomicity issue. This is internal agent review, not external independent assurance.

## Next concrete integration hook and remaining gates

Implement a typed native `prepare_group_foundation` path orchestrated under the same key_directory/native writer transaction. It must load and reverify the saved full certificate, reject an already established group or existing conflicting conversation binding, and obtain every recipient's actual one-use KeyPackage using existing `verify_package_set`/OpenMLS validation. Bind invitation digest, each leased KeyPackage reference, batch Welcome bytes/hash and resulting epoch1 context in the establishment transcript. Use the vetted OpenMLS batch `add_members` API for all founding leaves in **one** commit; verify the exact roster and roles on every recipient before activating membership. Do not repurpose the current two-leaf directory flow or same-owner roster Add.

Server counterpart must atomically consume all invitation/KeyPackage leases and create the complete account/device ACL and role state. Locally persisted nonce uniqueness alone does not provide this cross-device/server reservation. No lease, KeyPackage allocation/consumption, Welcome or server membership is bound by this component yet.

Next validation must prove all four real native clients join the same epoch1 group and exchange/restart encrypted text, then add offline/reorder/recovery/revocation and per-device receipt evidence for >=4devices. Current DM receipt limits remain closed. Add-to-existing-group, role transfer/removal, account replacement and supersession require separate protocols and explicit new consent. Because this founding version pins an exact checkpoint and immutable transcript, a directory advancement may require a new proposal/group rather than silently refreshing the saved certificate; a safe explicit replacement protocol is not implemented.

Do not treat saved consent or a successful verifier return as a transferable authority. Fresh account/roster/profile/expiry checks and exact MLS attempt verification remain necessary at preparation, join and transport side-effect time. Native consent UI/root-key lifecycle, backend endpoints/ACL, complete invitation lifecycle, PQ trust/migration, multi-platform validation and independent audits remain outstanding.
