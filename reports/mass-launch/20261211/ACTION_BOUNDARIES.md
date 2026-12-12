# Action boundary regressions, 2026-12-11

Self-review of the action implementation, with concrete native reproductions; this is not an independent security audit. PRODUCTION_APPROVED=false.

Two defects reproduced against the integrated native binary: a deleted reply left a stale draft reference and rejected later typed text; Nearby selected the immutable original of an edited/deleted message while its text-only transport cannot deliver the mutation. Both red commands exited1 (logs action-boundaries-{draft,nearby}-red.log).

Fix: draft_put validates the conversation/author reference, drops a deleted reference and persists latest typing, returning replyDropped. draft_get clears an already-persisted deleted reference. Actual send still rejects deleted references. Nearby's shared selection/final signed handoff check rejects any mutated source; server outbox remains unchanged for source+action delivery.

Green: SECUREMESH_TEST_NATIVE_DIR=/home/micodiy/SecureMesh/.local/mass-launch-message-actions-cached-target/debug python3 tests/crypto/message_action_boundaries.py exited0: draft durability/invalid author plus edit/delete before selection and after handshake selection, with normal MLS source/action delivery preserved. cargo test --test conversation_drafts --test nearby_peer exited0, 3passed. Build uses this worktree's existing dependency lock, not integration's later patched dependency lock; integrated rebuild remains necessary.

Flutter clears only the matching reply in the same conversation generation, refreshes the UI, preserves typed text, and cancels a send captured before the clear for user review. Dedicated Dart6tests pass, including late replies, new recipient, newer selection and in-flight typing. Native refresh hook is a minimal patch; integrated platform packaging remains separate.

No network service, real user data, acceptance threshold, or crypto algorithm changed. Nearby still does not transport action controls; this fix prevents stale original dispatch, not retroactive erasure from peers that previously received it.
