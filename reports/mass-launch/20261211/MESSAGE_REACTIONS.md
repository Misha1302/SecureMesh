# Native encrypted message reactions — bounded implementation increment

Base: `d5f8978`; branch `codex/mass-launch-message-actions`. Requirements: FEAT-01, UX-08, V3-18 (partial); existing delivery/security gates unchanged. Production/public launch qualification is not claimed.

## Contract

`reaction_queue` accepts `group`, a new UUID `id`, `target: {id, sender}`, and `emoji`. Supported values: 🔥 ❤️ 👍 😂 👏 🎉 🤝 🙏 😮 💯 🙂 😢; empty string removes the current device's reaction. Returns the ordinary persisted kind=1 MLS ciphertext envelope. Actor comes from the authenticated local identity; revision is allocated atomically. Exact retries return identical ciphertext; changed retry content fails.

`timeline.messages[*].reactions` returns `{emoji,count,own}` summaries. `reaction_summary` with `group` and `target` reads older live-history targets. Counts and `own` describe **device identities**, not consolidated accounts. Both the timeline target and summary carry `reactionsPending`, true while any own change (including removal) has a queued/held outbox entry; false does not imply peer-device confirmation. Unknown local targets and mismatched authors/groups cannot be composed. Incoming reordered actions remain invisible until their authenticated target arrives. Actions are not text bubbles, previews, unread increments, search hits or history pagination entries.

The SQLCipher reaction table retains each outbound action for exact retry and safe re-encryption. Remote states compact to one latest revision/tombstone per actor and target. At most 256 remote states for never-arrived targets are retained per conversation; further authenticated unknown-target controls are ignored while journal progress remains possible. Older/equivocal revisions cannot overwrite an accepted state. Equal-revision equivocation retains the first locally accepted state; global agreement under Byzantine actor equivocation is not claimed. Small ID-only control tombstones retain type reservations after payload compaction, with the same retention scope as the append-only authenticated journal. Their schema creation and legacy backfill are one atomic transaction. Strictly malformed/unsupported events still fail closed with the transaction rolled back, consistent with existing malformed-message ingress; no successful delivery is invented for rejected payloads.

Queued reactions follow the normal guarded IP outbox and self-update refresh. Roster recovery treats own reactions as user-authored data: they wait across membership changes; only a verified narrowing recovery Remove permits automatic re-encryption. Authenticated unknown sender, changed actor, group or target coordinates cannot alter another actor/target state.

## Deliberate limits

- This increment does not implement edit/delete/forward, multi-person groups or account-level reaction aggregation.
- Reactions are not included in the existing linked-device text-history transfer format. Full SQLCipher profile persistence retains them. Imported history cannot be falsely treated as a locally authenticated actionable target.
- The current nearby text-only route does not accept reaction controls. No BLE/DTN reaction delivery is claimed.
- Older clients have no negotiated reaction capability; mixed-version UI interoperability remains to be qualified.
- Native core tests do not establish GUI, API/WSS, physical-platform, 2G performance or independent audit acceptance. Parent integration owns the Flutter/API path and broader qualification.

## Verification log

- `cargo fmt --manifest-path src/crypto_core/Cargo.toml -- --check`: exit 0.
- `git diff --check`: exit 0.
- Initial compile was stopped after waiting on another Cargo package-cache lock. Offline retry exited 101 because the exact pinned SQLCipher git checkout was absent. Parent restored the pinned dependency without changing the lock. The initial vendored OpenSSL build then failed because `/tmp` exceeded its quota; retry used a dedicated worktree TMPDIR and two build jobs. That retry was stopped to reuse a reflink of the parent’s completed dependency target, then isolated core compilation resumed without changing dependencies.
- Core hostile-payload unit test: exit 0, 1 passed, 10.75 seconds; `reaction-core-unit-final.log`.
- Two-device integration: exit 0, 3 passed, 2.97 seconds; `reaction-integration.log`.
- Three-profile pending reaction + verified recovery Remove: exit 0, 1 passed, 3.04 seconds; `reaction-roster-recovery.log`.
- Adjacent full-directory/dispatch/history regressions and API/Flutter tests are delegated back to the integrating parent; not claimed here.

Commands (all from this worktree, same pinned Cargo.lock):

```sh
export TMPDIR="$PWD/.local/tmp"
export CARGO_BUILD_JOBS=2
export CARGO_TARGET_DIR=/home/micodiy/SecureMesh/.local/mass-launch-message-actions-cached-target
cargo test --locked --manifest-path src/crypto_core/Cargo.toml --lib message_actions -- --nocapture
cargo test --locked --manifest-path src/crypto_core/Cargo.toml --test message_reactions -- --nocapture
cargo test --locked --manifest-path src/crypto_core/Cargo.toml --test directory_bootstrap queued_reaction_does_not_deadlock -- --nocapture
```

Source and log SHA-256 values are in `reaction-receipt.json`. These are focused component receipts on the modified worktree; they do not promote the broader V3 criterion to PASS.

## Review

An internal security reviewer identified the roster-control classification liveness problem before integration. The patch extends all corresponding own-message predicates and adds a real MLS recovery regression. This is agent review, not an external audit. Additional review identified remote revision/orphan growth; bounded remote state retention and authenticated no-op controls address that implementation risk.
