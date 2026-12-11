# Root authority review follow-up

Base `860a8d1`; scoped review findings RA01/RA02/RA03. PRODUCTION_APPROVED=false; Standard component only. No UI, production publication, PQ qualification or deployment claim.

## RA01: persist the final founding clock observation

The shared founding verifier sampled the clock once more after its witnessed-roster check but did not persist that final observation. A pause could therefore produce an expired-invitation rejection at a later time, followed by revival after a small clock rollback. The deterministic SQLCipher regression first produced RED (exit 101): after rejecting at 10003 and reopening, floor remained 10001. Raw log: `founding-clock-floor/red.log`.

The final check now calls the existing `current_freshness_on` with its final sample, which persists the monotonic floor and rechecks witness validity at that same sample. Invitation validity then uses the persisted floor without taking another clock sample. Private clock injection is internal test machinery, not a production clock override. GREEN checks rejection survives actual close/reopen and a subsequent rollback cannot revive the invitation.

Existing consent, root-signing and founding admission (offer/prepare/join) callers already commit verifier denial before returning, preserving clock/quarantine effects; mutation savepoints start afterward. These callers were inspected and remain unchanged. No completed-own-receipt recovery route is changed here. The newer integrated activation/recovery path is outside this worktree's base and requires its own integration regression.

## RA02: root custody honors the ordinary self-pin quarantine

Possession of the native device signer alone did not enforce the ordinary `pins[owner]` check. A changed self pin rejected ordinary native signing but still allowed root operations. The regression produced RED (exit 101): `root creation bypassed changed self pin`.

`trusted_device_signing_public` now uses the same `pinned_key` lookup and exact public-key comparison as ordinary native signing, returning `KEY_CHANGED_REJECTED` on changed, missing or aliased pins. Tests verify changed/missing/legacy-alias denial, restoration and stable root/initial roster; the full signing fixture also verifies denial under changed self pin before restoring it and signing successfully.

The first alias fixture attempt was correctly rejected by the existing `pins_no_new_alias` SQL trigger (exit 101, retained log). The final corruption/legacy-state fixture deliberately disables that trigger only inside its synthetic database to insert duplicate stored keys, then restores it. Production guards were not removed or weakened.

## RA03: expiry oracle cannot pass because of a full intent quota

Moved the expired-invitation assertion before filling the 64-intent table. The expiry control now fails for expiry independently of quota exhaustion. The separate quota and exact-retry controls remain.

## Validation and limitations

All commands use private `.local/root-target`, workspace TMPDIR, `CARGO_BUILD_JOBS=1`, locked/offline dependencies and serial tests. Exact commands, exit codes, raw logs and final source hashes are in `founding-clock-floor/`.

- Clock RED 101, GREEN 0; final freshness regression 6 PASS, 0 ignored.
- Self-pin RED 101, GREEN 0; full affected integration regression: admission 1 PASS, full consent 2 PASS, root lifecycle 3 PASS. Exit 0.
- `group_pending_server` has one ignored test in this invocation: it is not counted as executed evidence. An earlier requested `group_activation_server` target did not exist in this base and exited 101; retained `regression.log` and `commands.json` report that command failure. No activation/server runtime PASS is claimed.
- Total final distinct executed regression tests: 12 PASS. Standalone RED/GREEN runs repeat some of those tests and are not added to that total.

Expected SQLCipher wrong-password errors remain visible in negative-control logs. No root secrets were logged. Raw-sign/export/archive-exclusion guarantees beyond the typed API and existing recovery projection remain source inspection, not newly executed platform/archive tests.
