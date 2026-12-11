# Live runtime profile enforcement — 2026-12-11

PRODUCTION_APPROVED=false. This change does not implement PQ cryptography, a trust-anchor migration, immutable minimum-policy storage, or H1 qualification.

## Reproduced defect and correction

`open_store` already rejects an unsupported persisted `securityProfile`, and protected network handoff checks the live profile. However an existing `NativeClient` remained usable after another open handle wrote `high`, `maximum`, or an unknown mode with `profile_put`. The new regression reproduced issuance of a classical KeyPackage under `high` (red exit 101). Thus reopen policy was stricter than live command policy; the UI profile label could disagree with newly generated crypto material even though protected handoff separately rejected it.

The command transaction now checks the current persisted mode before executing operations. Unsupported and malformed modes fail closed by default, including future command names. Explicit local inspection and the existing profile metadata repair API remain available. `outbox` is inspection only when `dispatch` is not true: dispatch preparation can re-encrypt queued messages and must pass the guard. The check and the operation share the SQLite transaction, so a concurrent writer cannot change the mode between them.

This does not treat editing `securityProfile` back to `standard` as a cryptographic migration. That pre-existing metadata repair API is unchanged. Every actual stored group still independently passes `suite_policy::check`, which admits only the existing classical v1 suite. No non-v1/PQ group can become usable by relabeling its metadata. A future real stronger policy requires separately designed authenticated, immutable minimum metadata and complete native migration; this patch makes no such claim.

## Evidence

Environment: Rust 1.94.1; pinned Cargo.lock unchanged; isolated target `/home/micodiy/SecureMesh/.local/mass-launch-security-target`; workspace TMPDIR because global /tmp has limited capacity; `CARGO_BUILD_JOBS=2`. No production services or data touched.

Commands run from this worktree with prefix:

```
TMPDIR="$PWD/.local/tmp" CARGO_BUILD_JOBS=2 CARGO_TARGET_DIR=/home/micodiy/SecureMesh/.local/mass-launch-security-target
```

- Before the lib hook: `cargo test --manifest-path src/crypto_core/Cargo.toml --locked --offline --test runtime_profile_policy` → exit 101; 0 passed, 1 failed. Failure: accepted `keypackage` under `high`. Log `runtime-profile-red.log`.
- After hook: `cargo test --manifest-path src/crypto_core/Cargo.toml --locked --offline --test runtime_profile_policy --test dispatch_snapshot --test profile_archive --test nearby_peer` → exit 0; 18 passed, 0 failed, 0 ignored. Log `runtime-profile-green.log`.
- Final run of that same command after narrowing the read-only exception list → exit 0; 18 passed, 0 failed, 0 ignored. Log `runtime-profile-final.log`.

The new real SQLCipher/NativeClient test uses two simultaneously open handles, five unsupported/malformed modes, failed reopen, KeyPackage/group/message/signing/dispatch rejection, unchanged outbox, explicit existing metadata repair, successful classical commands afterwards, and successful restart. Group creation after repair also proves rejected attempts did not leave the proposed group behind. Adjacent regressions cover live handoff, archive behavior and nearby authorization. SQLCipher wrong-key diagnostics in archive tests are intentional negative controls, not hidden failures.
