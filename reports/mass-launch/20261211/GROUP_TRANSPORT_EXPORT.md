# Synthetic group transport fixture export

Follow-up to e6226cc. PRODUCTION_APPROVED=false; FULL_PRODUCT_DONE=false.

`SECUREMESH_GROUP_TRIAL_DIR` optionally names an existing empty, real directory with mode0700. The complete `tests/integration/group_founding_activation.py` fixture exports after its real signed-invitation expiry and genuine witness renewal, before membership revocation. No test returns early or substitutes export for its assertions.

SQLCipher `ATTACH ... KEY` / `sqlcipher_export` copies the activated native profile to `profile.db` under a distinct synthetic fixture passphrase. `fixture.json` contains passphrase, owner, VRF, the proved queued text attempt, exact activation and `freshness:current`; it contains no connection-local handle. `fresh.bundle` and `stale.bundle` contain signed synthetic witness evidence. All four files are mode0600. The export directory and artifacts remain private, ignored `.local` data and are not committed.

The fixture itself reopens the export using NativeClient, obtains a new handle, adopts the exact certificate using cached current proof state and positively checks the same queued group text handoff. It then completes the original revocation negatives. Compile the Dart driver before running the fixture: fresh evidence has a300-second policy lifetime and is renewed immediately before export.

Actual command used the same private DB/helper environment as the activation fixture, plus `SECUREMESH_GROUP_TRIAL_DIR=$PWD/.local/group-transport-export-20261211`, then `.local/venv/bin/python -u tests/integration/group_founding_activation.py`. Result:1passed,0failed,189.95s, exit0 in `group-activation-export-integration.log`; source hash is in `group-activation-export-source.sha256`. The parent was notified immediately upon completion for its separate actual Dart TLS/WSS observer run. This follow-up alone does not claim that transport run or any production qualification.
