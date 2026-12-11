# Group activation follow-up peer review — 2026-12-11

This is an agent's static source review plus inspection of another agent's execution artifacts, not an external audit, independent rerun, platform qualification or launch approval. Reviewed worktree: `.local/mass-launch-security-server`, base `0df6888`, with uncommitted activation changes. Exact inspected source SHA-256 values are in `group-activation-peer-reviewed-inputs.json`; later edits require re-review or an explicit equivalence assessment.

## Findings and disposition

1. **Fixed in inspected source: kind 1 was not a text-only gate.** Native MLS application kind 1 also carries attachment and mutation payloads. `store/group_activation.rs` now reads the immutable `authored` row, checks exact group/id/sender/text, and permits only original text/reply/local-display fields while holding the same SQLCipher writer transaction. It does not read mutable display projections. The fixture creates real queued edit and attachment envelopes, first proves that their ordinary queued snapshot succeeds, then invokes the group gate with a panic callback and expects rejection. The attachment case additionally checks the specific unsupported-payload error. This prevents a false negative caused only by a malformed or non-dispatchable fixture. Server kind 1 admission cannot independently establish plaintext subtype.

2. **Expiry evidence corrected in inspected fixture.** The original PostgreSQL `expires_at` fault did not age the signed `context.expires`. The updated fixture signs a real invitation with `now + 180 seconds`, waits until actual wall time exceeds `prepared.context.expires`, renews genuine witness freshness, adopts the exact completed certificate and invokes guarded handoff. It also checks that the live founding receipt operation still rejects after expiry. This supports recovery of completed admission only; it does not revive unjoined expired invitations.

3. **Current trust evidence strengthened.** The fixture signs historical witness observations at `now - 301 seconds`, injects them into only its disposable SQLCipher freshness cache, and requires callback-zero failure. A genuine fresh observation renewal restores positive handoff. This is controlled signed stale-cache injection, not five-minute real-time aging. Separately, a real AKD successor and root-signed roster revoke a linked member; genuine witness progression/freshness and refreshed roster proofs then reject both certificate adoption and callback handoff.

## Other examined boundaries

Core receipts bind group, invitation, canonical prepared hash, device and epoch under a reserved signing domain. Receipt creation requires exact persisted real local admission/MLS state; joined state and receipt persist atomically. Certificate adoption requires all exact signature-verified receipts, the stored own receipt and original prepared state, current consented account/MLS device equality, supported trusted local profile, and enrolled fresh witness policy. Recovery skips invitation expiry only for this completed immutable state. Attached-handle adoption reuses these checks; a separate group C ABI does not broaden the DM ABI.

Server activation rechecks exact current accounts/devices/keys and prepared offers under canonical account locks, then atomically writes a conversation, certificate and separate group membership. The transaction-local dispatch marker and database triggers reject old-binary message inserts and legacy epoch/membership writes. The marker is a rollback barrier, not a cryptographic capability. Existing account removal and roster changes fail closed. Shared DM/profile APIs continue to require legacy members/bootstrap conditions. Contact blocks intentionally permit already established conversations, so their absence from repeated group sends is consistent with the existing contract. Generic peerProcessed is not an all-group read receipt.

No additional concrete authorization, receipt-binding or lock-order bypass was identified in this bounded static review. This is not a proof of absence. The original source bug and evidence gaps above were sent to the implementing agent before its final run.

## Evidence boundary

The reviewer did not execute the group fixture. The initial 67.82-second and expanded 40.42-second PASS logs refer to earlier source variants and cannot demonstrate the later 180-second signed-expiry scenario. A separate signed-expiry intermediate run is retained with its source manifest; the final expanded source and execution manifest are assessed separately below. Compilation failures remain in the implementing agent's reports rather than being described as security RED tests.

Still open: real Flutter/FFI adoption and formation orchestration, final merged-image/migration execution, 2G group acceptance, platform/background behavior, role changes, member addition/removal and rekey, media/calls, all-group read receipts, and independent protocol/endpoint/infra audits. Source-level C wrappers are not runtime FFI qualification.

PRODUCTION_APPROVED=false

Final artifact inspection: `group-activation-integration-final.log` records **exit 0, 1 passed, 0 failed/ignored, 188.23 seconds**. The implementing agent's `group-activation-final-source.sha256` verifies against the inspected current files. The reviewer's broader 14-file source manifest was independently rehashed after the run with no changes; hashes of the run log, implementing manifest and scope report are appended to the review JSON. Thus the final source contains, and the reported fixture executes, the non-text callback-zero, signed stale-cache/renewal, signed expiry and real revoked-roster controls described above. The reviewer observed these artifacts; no second independent test execution is claimed.
