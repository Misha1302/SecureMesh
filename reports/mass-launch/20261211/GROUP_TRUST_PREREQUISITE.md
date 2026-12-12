# Immutable group consent and witnessed roster matching

Component-only implementation on integration baseline `9bd5513`. `PRODUCTION_APPROVED=false`.
No native/server dispatch, establishment, invitation, or UI integration was enabled. No PQ/H1 or complete private-group claim.

## Implementation

`Store::consent_group_accounts` records an explicit, immutable local account set in the encrypted profile. It requires the existing trusted supported owner check, includes the actual local account, and requires independently pinned roots and accepted rosters for every account. Reordering the same set is idempotent; another account set or local account is rejected atomically. This Rust-only API represents an explicit consent operation; future UI must present exactly that set and establish the roots independently. It must not be called implicitly from a directory response.

`Client::check_consented_group_rosters` checks a real queued MLS snapshot under the native profile transaction. The saved account set, owner/profile binding, current accepted signed rosters, AKD lookup proofs at the pinned checkpoint, and existing witnessed freshness/clock floor all participate. It compares every active roster device/key with every MLS leaf exactly, rejects duplicate IDs or keys across accounts, requires the local device in its own account roster and every account nonempty. Bounds are 3..16 accounts, 64 active devices total, 256KiB aggregate proof bytes. It returns no dispatch token; success is only a snapshot prerequisite and cannot survive subsequent state changes as authorization.

Existing DM proof and transport logic is unchanged. The only existing helper edits are sibling visibility for `pinned_roster_on`/`roster_at`, plus the module/export declaration. No dependency or lock changes.

## Evidence

All cargo commands used `CARGO_BUILD_JOBS=2`, `TMPDIR=$PWD/.local/tmp`, `CARGO_TARGET_DIR=/home/micodiy/SecureMesh/.local/mass-launch-security-target` from this worktree.

- `cargo test --manifest-path src/key_directory/Cargo.toml --test group_rosters`: exit101, initial compile exposed missing sibling visibility for `pinned_roster_on`; retained `group-rosters-first.log`, fixed narrowly.
- `cargo test --locked --manifest-path src/key_directory/Cargo.toml --test group_rosters`: second/final/bounds-final logs record successive coverage additions. All three: exit0,6passed,0ignored. Bounds-final is the final source run.
- `cargo test --locked --manifest-path src/key_directory/Cargo.toml --test package_set`: exit0,3passed,0ignored (`group-dm-regression.log`). Existing account-package, queued-DM and detached-revocation/reopen scenarios.
- Initial repository-wide `cargo fmt --manifest-path src/key_directory/Cargo.toml -- --check`: exit1 (new-file formatting); retained log. No blanket formatting applied. Targeted `rustfmt --edition 2021 --check src/key_directory/src/store/groups.rs src/key_directory/tests/group_rosters.rs`: exit0. `git diff --check`: exit0.
- key_directory lock SHA256: `9a8b577b6e77b3210dd50183483745495e473a590ee3a4b315ebc67408705f22` (patched baseline dependencies).

Six test cases use independent real native stores/keys/KeyPackages and real OpenMLS Add operations to populate the creator's cryptographic roster. Real AKD publication/lookup proofs contain account-root-signed rosters; real 3-of-4 witness observations establish freshness. The successful fixture has four MLS leaves belonging to exactly three consented accounts and survives SQLCipher restart. A fourth separately pinned/published account exists only to test immutable-set replacement and extra-proof rejection.

Negative coverage: revoked leaf; missing/extra MLS leaf; duplicate device ownership; distinct IDs sharing a key across accounts; missing/duplicate/extra account proofs; malformed proof; stale checkpoint; absent/insufficient quorum; authentic expired quorum signatures and expired saved observations after restart; local-account replacement; unsupported/null security mode; malformed/pending enrollment; untrusted profile; aggregate proof-byte/count overflow. Ordinary dispatch remains rejected after successful verification. The tests do not demonstrate all four clients joined and exchanging application messages, or a supported multi-account admission flow. The fixture's low-level native group construction is test setup only and is not wired into production bootstrap.

## Remaining protocol and deployment gaps

1. Versioned multi-account invitation/consent transcript with independently verified account roots, complete account/device audience, roles, inviter authorization, lease/Welcome references and explicit epoch binding. Current directory establishment is two-leaf/epoch1 and must stay strict.
2. Server atomic establishment and ACL membership for third accounts; current roster Add grants only enrolled devices of an existing owner. Account admission must not be implemented by weakening owner checks or using legacy bootstrap.
3. Revocation-aware authenticated Add handoff for directory groups; current detached Add is deliberately rejected. Role-authorized remove/add and queued-audience transitions need negative/reorder/recovery tests.
4. Supported protected group dispatch that rechecks consent, roster freshness and exact encrypted attempt at side-effect time. This snapshot checker is not a substitute.
5. Group receipts/journal recovery over >=4 devices and account membership changes. Existing receipt assumptions cover DM or narrow same-account expansions.
6. Native group invitation/roles/UX, four-device E2E and restart/offline/2G/DTN tests, platform runners, independent audit, mandatory PQ trust/migration qualification, explicit launch authorization. V3 group acceptance remains incomplete.
