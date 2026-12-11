# Unchanged-candidate GPRS19 diagnostic — executed

Frozen source HEAD: e736a3828b5f924a61c5da5dc6076d60837dffc1. The preceding GPRS series passed seed7 (p95 5.546543s) and failed seed19 (22.662068s > unchanged15s criterion), both400/400 with zero duplicates. Seed41 was not reached. Original failure remains at reports/evidence/native-netem-gprs-19-200.json; this repetition writes a separate directory and cannot replace that failure.

Read-only stage analysis found a transient simultaneous local-call slowdown around trial t24–50s. Awaited queue/ingest durations include native execution, FRB scheduling and Dart callback delay. They do not isolate Rust CPU time. Shared host PSI and our overlapping builds make memory/IO pressure a plausible confounder; no contemporaneous1s samples existed to prove it. A later pressure snapshot is not causal evidence for the earlier stall.

All our agents were asked to finish existing tests then pause cargo/APK/Flutter builds and emulator execution. Only our emulator5586 was stopped; unrelated workloads are untouched. The severe7/19/41 sequence completed before this repeat. Keep the candidate's source and binaries frozen. This diagnostic records vmstat, memory/IO/CPU PSI and the existing per-message stages at the unchanged rate/payload/count/seed/threshold.

Command from the integration worktree, after the current series exits:

```bash
set -a
source .env
set +a
export TMPDIR="$PWD/.local/tmp"
export PUB_CACHE="$PWD/.local/pub-cache"
unset SECUREMESH_TEST_NATIVE_DIR SECUREMESH_CRYPTO_LIB
python3 reports/mass-launch/20261211/gprs19-pressure-repro/run.py
```

A successful repetition would show environment sensitivity, not erase the failed trial or prove a product root cause. Reproducible failure with low pressure requires separate instrumentation of FRB wait/native transaction duration and dispatch scheduling. PRODUCTION_APPROVED=false.

## Actual result

Command exited0. Repeated seed19 p95=5.213037s, missing0, duplicates0. Both the entire recorded source-hash map and binary-hash map exactly equal the failed22.662068s trial. In messages starting t20–50s, nearest-rank p95 queue await fell4.329004→0.014470s and ingest await1.689384→0.017466s; these are awaited durations, not isolated Rust CPU. See receipt.json, pressure.jsonl, vmstat.log and stage-comparison.json. The script records the precise quantile convention for stage comparisons.

The original six-trial renderer still exits1: original seed19 fails and seed41 GPRS was never reached (historical receipt rejected as a different candidate). No failing receipt was replaced. Severe7/19/41 all exited0, missing/duplicates0, p95 respectively201.388599/165.275038/209.077093s. These are measurements, not an assertion that all severe/product/platform gates are satisfied. Further final-candidate qualification must run all seeds in a documented resource window.
