# Pending founding server ledger — bounded integration, not group dispatch

Base: c4252b5 (typed signed-consent/KT/OpenMLS founding admission). Worktree: `.local/mass-launch-security-server`, branch `security/group-pending-server-20261211`. PRODUCTION_APPROVED=false. No deployment, production users or external email service was used.

## Implemented

A separate `/v1/group-foundings` namespace stores the immutable signed invitation transcript, exact account/device/key/role audience, each authenticated recipient device's offered KeyPackage and globally unique lease/reference, and an exact creator-signed prepared Welcome/commit. Every operation rechecks the trusted session and complete current device audience. Account locks use PostgreSQL UUID order before the request/device/package locks. Contact blocks prevent pending admission. Each recipient must explicitly submit its own offer bound to both the invitation digest and exact transcript hash; a proposer cannot submit offers for other devices. Batch leasing requires all devices, including the owner's other devices. Pending establishment commits the canonical prepared record atomically; changed retries fail.

The standalone `founding_public` parser uses the same Rust invitation grammar and OpenMLS creator-signature/Welcome-reference verification as native join. Its output explicitly says account-root/KT `verified:false`. The API does not possess an independently pinned account-root registry and does not misrepresent authenticated server sessions as root/witness verification. Real clients still require the existing saved root-signed consent, all account acceptances, pinned AKD/witness evidence, and exact local offer before MLS join. The server independently checks its authenticated current account/device/key ownership.

No row is inserted into `conversations`, `members`, or a generic group dispatch capability. Existing DM KeyPackage uniqueness and lease rules are unchanged. New pending references enter the existing global package registry already leased; they cannot be selected by the DM pool's `lease_id IS NULL` query. `consumed_by` is not fabricated to point to a nonexistent conversation. Pending completion is not an authenticated activation receipt. Generic delivery remains denied, including with a real encrypted four-leaf epoch-1 application message.

Short allocation leases last at most ten minutes, bounded by the signed invitation expiry; initial package retention is at most an hour. Once pending establishment commits, exact recovery of that immutable prepared record can outlive the allocation lease, but not the invitation or current roster/session checks. The actual restart regression covers this distinction. A failed storage transaction leaves no prepared record. Concurrent identical commits produce one new commit and one exact retry.

## Capacity, expiry and deletion

Unaccepted incoming proposals do not spend a recipient's proposal quota. The owner has at most64 retained pending proposals across its devices. Before a new proposal, at most8 of that creator's expired records are pruned. Each cleanup uses a separate transaction before the new proposal's locks: lock the old proposal's entire account audience in canonical order, recheck trusted session, ownership, expiry and immutable audience, then delete only the pending ledger. Global KeyPackage references and lease reservations remain, so expiry does not return cryptographic material to an issuable pool. Offers additionally enforce64 unexpired packages and4096 historical package rows per offering device. The latter is a conservative safety bound; a reviewed reservation-compaction lifecycle is still needed before treating capacity as a finished consumer experience.

The existing five-per-day creator/recipient proposal rate remains separate. These are local service resource controls, not Sybil resistance or a global anti-abuse qualification. The new E2E capacity test uses64 actual HTTPS proposals without recipient offers, and deliberately ages only the pair-rate window in its disposable database to isolate the storage-quota behavior. It must not be interpreted as a bypass of the ordinary daily rate.

Deleting any participating device as part of account removal purges the entire pending audience through a database trigger and cascades. This also applies if an older API binary executes deletion. Revocation alone remains a current-roster denial, not silent removal of a signed MLS leaf. The test removes an actual account through its password-confirmed API and checks that pending records disappear.

Only authenticated `establish-pending` accepts a body up to512KiB, allowing the bounded Welcome/commit byte-array JSON representation. Ordinary endpoints retain their global128KiB budget. Native input, invitation, prepared fields, device counts and ciphertext limits remain bounded. A150KiB malformed prepared object reaches the bounded validator and is rejected; it is not admitted because of the larger transport budget.

## Validation and retained failures

Commands were run with `CARGO_BUILD_JOBS=1`, `TMPDIR=$PWD/.local/tmp`, and the separate `CARGO_TARGET_DIR=/home/micodiy/SecureMesh/.local/mass-launch-security-target`. Root's frozen runtime outputs were not written.

- `cargo build --locked --offline --manifest-path src/key_directory/Cargo.toml --bin founding_public`: exit0.
- `cargo build --locked --offline --manifest-path src/crypto_core/Cargo.toml --bin securemesh-crypto`: exit0.
- `dotnet restore src/SecureMesh.Api --locked-mode` and successive `dotnet build src/SecureMesh.Api --no-restore`: exit0, no build warnings/errors.
- `cargo test --locked --offline --manifest-path src/key_directory/Cargo.toml --test package_set` with ordinary default test threads:3/3PASS. Independent fixtures now serialize around the process-wide native unlock registry; their explicit writer/contention assertions remain intact. Registry `try_lock` may legitimately return WouldBlock before an exact authorization diagnostic, so unrelated fixtures must not race that diagnostic assertion.
- The pre-quota-refinement HTTPS/PostgreSQL/native test passed1/1, including real registration, actual linked-device enrollment, four devices in three accounts, a real single batch Add at epoch1, all joins and decryption, forged prepared rejection, injected storage failure, concurrent duplicate commit, API restart after allocation-lease expiry, generic-delivery rejection, revocation and account deletion.
- Native regression with default test threads passed13/13: admission1, invitations2, rosters7, package sets3. See `group-pending-native-regression.log`.
- Expanded creator-quota/expiry regression: exit0,1/1PASS in137.29s; see `group-pending-quota-integration.log`. It verifies64 actual unaccepted proposals, creator cap429, unblocked recipient-owned proposal, expiry cleanup, three retained leased references after pruning, and rejection of a genuinely expired signed transcript.

Retained failures: the first new fixture expectedHTTP500 for the injected database error, while the existing API correctly returned503 `STORAGE_UNAVAILABLE`; its exact assertion was corrected. The second fixture passed a JSON list of allowed statuses into a helper requiring a tuple; conversion was corrected without widening the intended200/201 outcomes. Both original logs remain. No failure was converted into a claim of product acceptance.

## Packaging and open work

`make bootstrap` and `make verify` now build the tracked standalone validator source; verify also runs the actual pending-server fixture. `deploy/api.Dockerfile` builds/copies the helper and sets `FoundingValidator=/app/founding_public` without changing the existing DM validator path. Its prebuilt target requires that executable. The image test includes execution of the helper's malformed-input rejection. These container changes have NOT yet been built/run in this worktree; local HTTPS success is not container qualification. No production image or platform artifact is claimed.

Remaining product work: authenticated establishment receipt and client activation, authorized group transport and recovery, role changes, group revocation/rekey, invitation/cancellation and capacity UX, whole-platform tests, network chaos, PQ-first qualification, and independent audit. The helper is deliberately not a replacement for root/KT verification. Agent peer review is not an external audit.

Peer review identified the original recipient lifetime-quota trap and a potential deletion lock-order inversion. Both were corrected before the final quota test. The reviewer found no concrete bypass in the resulting separate old-audience cleanup transaction. The validator source was explicitly added despite the repository's broad **/bin/ ignore; no build artifacts are force-added. Docker image qualification is deferred to the integrated candidate containing the separate health-approval/TURN changes, rather than mislabeling this older branch base as a release image.

Final formatting verification passed after removing only excess trailing blank lines from captured logs; test output content is retained. The final source checks use cargo fmt/rustfmt, Python compilation and shell syntax checks.
