# Root authority peer review follow-up — 2026-12-11

Fix reviewed: `0d8fb3a` in `.local/mass-launch-root-authority`. This is static review and inspection of the implementing agent's execution artifacts; the reviewer ran no tests/builds. The final source manifest was independently rehashed and matches. Exact hashes, including unchanged denial callers and execution logs, are recorded in `root-authority-peer-followup-inputs.json`.

**RA-01 resolved in this snapshot.** `check_founding_lifetime_on` calls `current_freshness_on` with the final clock sample before deciding lifetime from the persisted effective floor. It also rechecks witness validity at that same sample. Root signing, full consent and founding admission callers commit verifier state when this check rejects. No later unsaved clock sample remains in the lifetime decision. The injectable clock is a private Rust helper seam; production passes the real clock and exposes no clock override through FFI.

The deterministic SQLCipher regression models a verifier ending at 10001, then a final observation at 10003 after invitation expiry at 10002. Actual RED log shows the reopened floor remained 10001; GREEN verifies durable 10003 and rejects a later rollback to 10001. This is a private controlled-clock/reopen test, not a real OS clock-change or scheduling measurement.

**RA-02 resolved in this snapshot.** The possession helper now requires the existing unambiguous own pin to equal the stored actual public key before using the native signer. A changed, missing or aliased self pin therefore blocks root creation/status/initial roster just as it blocks ordinary native signing. The root lifecycle test also changes the own pin before typed invitation signing and restores it before the successful signature. The dedicated test restores the exact root and roster after each negative. Its alias case explicitly simulates pre-guard/corrupted stored aliases by temporarily removing the insertion trigger only inside the disposable fixture, then restores it; normal API alias insertion was already denied.

The actual self-pin RED log fails because root creation succeeds with a changed pin while ordinary native signing rejects. GREEN passes all three quarantine variants. The separate initial alias fixture failure is retained and is not treated as a product RED.

**RA-03 resolved in this fixture.** The expired fresh-ID invitation check now runs before the artificial 64-intent saturation. Fresh valid signing/acceptance has already succeeded under the same evidence, and the unrelated quota can no longer explain this expiry rejection. The capacity test remains an explicitly SQL-seeded boundary test, not 64 independently approved user actions.

Final inspected commands report **12 distinct PASS**: six freshness tests, one founding admission test, two consent tests, and three root-authority tests. One pending-server fixture is ignored and is not counted as passed. The earlier failed request for an unavailable group-activation test target is retained as a command/fixture-selection error. Integrated group/TLS and related core validation are owned separately by root; these component results do not replace them.

Evidence limitation: the RED source snapshots were not separately archived. The implementing agent reports that the clock RED used the extracted helper with the old `max(clock(), floor)` logic before adding `current_freshness_on`, and the self-pin RED ran before adding the equality check. The raw failure logs and command exits are preserved. No retrospective RED source hashes or independent reviewer rerun are claimed. Final GREEN source hashes are available and verified.

No new concrete bypass was found in this follow-up. Prior limits remain: bootstrap is not independent trust, no complete publication/rotation/recovery workflow, no runtime root-bearing archive qualification, no arbitrary-sign/export runtime oracle, no memory-forensic or hardware non-cloning guarantee, no four-platform/PQ qualification, and no external audit.

PRODUCTION_APPROVED=false
