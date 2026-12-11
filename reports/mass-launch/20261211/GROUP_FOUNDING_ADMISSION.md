# Founding MLS admission prerequisite — 2026-12-11

PRODUCTION_APPROVED=false. Rust component only; no server or native UI group lifecycle is enabled. This is agent implementation/testing with agent peer review, not an external security audit or PQ qualification.

## Implemented boundary

`Store::offer_founding_group`, `prepare_founding_group`, and `join_founding_group` reuse the saved immutable root-signed founding invitation and every account's acceptance. Each operation, including an exact replay, rechecks trusted supported local profile, self pin, exact current independently pinned witnessed directory checkpoint, active full account rosters, local account/device ownership, clock floor, and expiry. The shared consent checker runs under the same SQLCipher writer transaction as the MLS changes. The observed freshness floor commits on rejection; a savepoint rolls back failed admission changes.

A recipient's offer generates a real OpenMLS KeyPackage and reserves its hash reference and local lease identifier for this exact consent. Changed retries are rejected. The creator validates every recipient's actual AKD device-key proof, signed KeyPackage identity/key/hash, exact audience, unique lease and reference, then calls OpenMLS `add_members` once with all recipient packages. The resulting group must have epoch 1 and precisely the consented devices and signing keys. The creator's existing device signer binds the consent digest, full canonical reference/lease map, Welcome hash and commit hash under a reserved `SecureMesh/group-founding/prepared/v1` domain. Generic JSON `sign` refuses the entire founding prefix.

Join requires the saved local offer, creator signature, exact Welcome recipient reference set, and final exact epoch-1 MLS roster. It cannot consume a KeyPackage from a different local reservation. A failed operation rolls back pins, reservations, group state, KeyPackage consumption and cached result. Exact successful retries return the saved result without a second MLS mutation, while still rechecking current trust/time. Replays after a later MLS epoch are conservatively rejected.

Limits: 3–16 accounts inherited from consent, at most 64 total leaves, 63 recipient packages, 256 KiB combined device/roster proof budget, 256 KiB aggregate KeyPackage bytes, 16 KiB/package, 32 KiB each serialized Welcome/commit, invitation lifetime at most 24 hours. Hard local lifetime caps are 64 saved offers and 4096 unique reservation tombstones; these are not silently recycled at expiry. Expired consent cannot authorize an operation. Safe cleanup/cancellation and a user-facing capacity lifecycle remain future work; reaching a cap fails closed. Reservation uniqueness is local to a profile.

## Actual validation

Commands run in `.local/mass-launch-security-admission`, never root's frozen artifact/target:

```
CARGO_BUILD_JOBS=2 TMPDIR="$PWD/.local/tmp" CARGO_TARGET_DIR=/home/micodiy/SecureMesh/.local/mass-launch-security-target cargo check --locked --offline --manifest-path src/key_directory/Cargo.toml
CARGO_BUILD_JOBS=2 TMPDIR="$PWD/.local/tmp" CARGO_TARGET_DIR=/home/micodiy/SecureMesh/.local/mass-launch-security-target cargo test --locked --offline --manifest-path src/key_directory/Cargo.toml --test group_admission --test group_invitations --test group_rosters --test package_set -- --test-threads=1
```

Check passed. Final test result is recorded in the accompanying final verification log and completion addendum below. Initial failures are retained: mistyped existing target `groups` instead of `group_rosters` (exit 101); initial new test used `received.message.text` instead of existing API `received.text` (0/1, exit 101); a parallel existing `package_set` assertion saw the native process-global try-lock's `operation would block` instead of expected `trusted handoff owner required` (2/3, exit 101). Its assertion was not weakened; serial rerun separates that concurrency limitation from this admission change.

The new executable fixture uses four independent native SQLCipher profiles in three account rosters, actual AKD proofs and three independently pinned witness observations. It tests one actual batch Add (not sequential Adds), all three recipient joins, complete epoch-1 roster, encrypted text to all recipients, restart and encrypted response. Negative paths include absent saved consent, changed self pin, wrong account/device proof, missing/duplicate package, mismatched KeyPackage bytes, duplicate lease ID, changed offer retry, modified Welcome/lease/consent digest, malformed current roster proof, stale replay, and reserved generic-sign context. A SQL trigger deliberately fails final persistence after MLS staging; the test checks that precise failure, absence of the new group, and successful subsequent use of the same KeyPackage. A near-capacity fixture verifies the own reservation is counted once at 4096 rows.

Pinned `src/key_directory/Cargo.lock` remained unchanged, SHA-256 `9a8b577b6e77b3210dd50183483745495e473a590ee3a4b315ebc67408705f22`.

## Remaining integration

The lease identifiers here are locally reserved identifiers, NOT authenticated server grants. No server lease issuance/expiry/atomic consumption, account-group ACL, founding establishment request, authenticated server receipt, Welcome delivery/recovery, or protected group dispatch is added. Existing two-party establishment, same-account roster Add and receipt checks remain unchanged. The typed crypto functions are mechanisms for a trusted Rust orchestrator; callers must retain the directory transaction boundary and roll back all failures. They are not a replacement consent authority.

The next integration hook is a typed server-authorized founding establishment that atomically binds this exact consent digest, audience, issuer-authenticated lease references and prepared Welcome/commit, produces an authenticated receipt, and verifies that receipt against current directory/roster policy before any group transport. Group membership evolution, role changes, revocation/rekey recovery, invitation renewal after checkpoint advancement and UI account-root signing/acceptance remain unimplemented. This slice uses the existing Standard suite; it does not qualify PQ-first production or claim an independent PQ trust anchor.

## Agent peer review

The quality agent read the admission modules and shared consent checker without editing them. It found no concrete authorization/atomicity bypass in that bounded static review and identified a conservative near-capacity double-count of the recipient's existing offer. The implementation now checks the actual resulting unique row count inside the savepoint; the executable test covers successful admission at exactly 4096 rows. Self-review additionally brought the local self-pin check in line with existing generic KeyPackage operations. Neither review is an external independent audit.

## Final completion evidence

Final source run `group-admission-tests-verified.log`: exit 0, **13 tests passed** (new admission 1, founding consent 2, group rosters 7, package sets 3), no ignored tests. The final admission test includes the changed self-pin negative case and successful exact-limit reservation accounting. Earlier serial run also exited 0; its source preceded those two final refinements. `cargo fmt --manifest-path src/key_directory/Cargo.toml -- --check`, `rustfmt --edition 2021 --check src/crypto_core/src/founding_admission.rs`, and `git diff --check` exited 0. No production service, root-frozen binary/target, or real user data was used.

The first staged whitespace check flagged trailing blank lines in two captured logs; only trailing newlines were normalized before the final clean check. Test output content is otherwise unchanged.
