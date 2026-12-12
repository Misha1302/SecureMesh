# Current-candidate Linux native receipt validation

Previous renderer checked source hashes present in each receipt and binary consistency across six receipts, but not the complete Linux source/binary inventory or agreement with actual current binaries. An omitted source or consistently stale binary set could evade this component's provenance checks while the source HEAD remained unchanged.

The Linux path now requires exactly the existing five Dart measurement inputs and two native/API binaries already recorded by native_run.py, lowercase SHA256 digests, readable current files and matching content. Unknown receipt paths are rejected without reading them. The Android historical-commit validation path remains separate. All existing HEAD, p95, message count, duplicate, seed, process exit and cross-trial checks remain unchanged. No new fields or weakened thresholds.

Red receipt-validator tests used an extracted copy of the previous nonempty/source-match policy: missing inventories and stale current binaries failed to be rejected; malformed/unknown paths raised errors. The red log is a validator reproduction, not a network run. After fix, seven unit tests pass; scripts compile. Inputs are explicitly synthetic receipt fixtures, not crypto/network evidence. This does not complete NET-T18, NET-T24 or PQ-07 and does not qualify an artifact for production.

To qualify the actual candidate, finish the native build and freeze HEAD and binaries, source .env, set TMPDIR/PUB_CACHE, unset SECUREMESH_TEST_NATIVE_DIR, run native_run.py --profile gprs --seeds 7,19,41 --count 200 then severe with the same arguments. Default reports/evidence location is required by renderer. Shared resources are API5090, its Compose bridge gateway listener, proxies15990/15991 and .local/netem-suite.lock. Each trial owns its disposable DB. Run scripts/render_native_network_report.py before any new commit: the existing exact-HEAD policy also rejects later documentation-only commits. This patch makes no claim that the six current-candidate trials have run.

PRODUCTION_APPROVED=false.
