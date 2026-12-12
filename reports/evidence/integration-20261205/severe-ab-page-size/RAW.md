# A/B severe — sync page size (raw evidence)

## Premise resolution (IMPORTANT DEVIATION)
The task said: "adaptive = same file + pageLimit, which currently lies as uncommitted
change in this worktree". Verified against git:

- Worktree HEAD = 811fe14 (severe). Its delivery_client.dart (git blob sha
  803ce5b6...) does NOT contain the localPendingCount/_heldGroups changes.
- Cycle HEAD = 93ae2d9. Its delivery_client.dart (git blob sha 5d5e958e...)
  ADDITIONALLY adds localPendingCount/_heldGroups (6 lines, 2 hunks) vs 811fe14.
- The uncommitted worktree file = 811fe14 + pageLimit hunk (sha
  80f79bda...). It is *not* "cycle-HEAD + pageLimit".

Therefore using worktree-candidate vs cycle-HEAD-baseline would differ in TWO
variables (pageLimit AND _heldGroups pull-rotation), violating "differ ONLY in
page size". Resolution: build adaptive = cycle-HEAD + the exact pageLimit hunk
(byte-identical to the worktree candidate's hunk). Both arms are then cycle-HEAD
and differ ONLY in pageLimit.

## Arms (sha256)
- baseline-delivery.dart : 5d5e958e7fc603cbc5a520f0ee85d9b7089b7e61d3bb45fcae85244e6857c113  (= cycle HEAD)
- adaptive-delivery.dart : 7444c2a5af702afa4d1b7733c5f5376848d9a068b2a4fa907e53b1d701bd348a  (= cycle HEAD + pageLimit)
- candidate-delivery.dart (worktree uncommitted, restored at end) : 80f79bda1d0b17f5c00b0291cb540d45fd6857a0c95d40d379d43dd357e6e98b

diff baseline->adaptive is ONLY the pageLimit hunk (var pageLimit=6; limit:
pageLimit; grow to 12 when hasMore && rows==pageLimit && encodedBytes<=limit*900).

## Shared binaries (identical all 4 runs, reused not rebuilt)
- src/crypto_core/target/debug/libsecuremesh_crypto.so : a933e767ceb0fca12c8ef0c03f228240a50e99a4cc776bd90ab3c4ad641ae74a
- src/SecureMesh.Api/bin/Debug/net10.0/SecureMesh.Api.dll : 55ab47cf8c35aa90c5a32f9512930a382da108a99ee1c5af349c40e23528f5b6

## Runs (order: baseline-pair1, adaptive-pair1, adaptive-pair2, baseline-pair2)
Each: --profile severe --seeds 41 --count 200 --trace-sync-pages
All exit=0, child_exit_code=0, timed_out=False.

| run            | p50   | p95    | p99    | elapsed | dup | miss | retr | https | recvKB | sentKB | pages | hasMore% | sub6% | avgRows | peakIF | recvLB_s | sentLB_s |
|----------------|-------|--------|--------|---------|-----|------|------|-------|--------|--------|-------|----------|-------|---------|--------|----------|----------|
| baseline-pair1 | 78.40 | 168.34 | 174.14 | 470.1   | 0   | 0    | 0    | 0     | 448.7  | 352.7  | 189   | 24.3     | 63.0  | 4.23    | 3      | 367.6    | 288.9    |
| adaptive-pair1 | 37.18 | 145.42 | 149.97 | 447.6   | 0   | 0    | 0    | 0     | 448.4  | 352.3  | 184   | 13.6     | 67.4  | 4.35    | 3      | 367.3    | 288.6    |
| adaptive-pair2 | 48.68 | 112.99 | 117.58 | 410.3   | 0   | 0    | 0    | 0     | 444.5  | 348.4  | 172   | 16.3     | 58.1  | 4.65    | 3      | 364.1    | 285.4    |
| baseline-pair2 | 54.64 | 144.24 | 154.12 | 451.9   | 0   | 0    | 0    | 0     | 446.8  | 350.7  | 180   | 27.8     | 53.9  | 4.44    | 3      | 366.0    | 287.3    |

p95 mean: baseline 156.29 (n=2, stdev 17.0), adaptive 129.21 (n=2, stdev 22.9).
delta = -27.08 s. Earlier p95 severe seed 41 records (5 independent files, sixth is a
byte copy): 64.43-135.12, sd 31.0. The summary script's hardcoded 34 s was not
derived from data; corrected here.

## Page-size mechanism check (rows histogram in sync_pages)
baseline max rows=6 (0 pages above 6); adaptive reaches 7-12 (pair1: 4 pages ==12,
several 7-11; pair2: up to 10). Adaptive hasMore% lower (13.6/16.3 vs 24.3/27.8):
larger pages => fewer hasMore backlogs. This confirms the pageLimit actually engaged.

## Bandwidth bound (10 kbit/s = 1250 B/s each direction)
recvLB (sum recv / 1250) ≈ 364-368 s every run; observed p95 (113-168 s) sits
BELOW the recvLB because p95 is per-message delivery latency measured from each
message's start (overlapped pipeline), not wall-clock for the whole byte stream.
Observed elapsed (410-470 s) is what brackets recvLB (364-368 s) + sentLB total.
Utilisation of measured recv throughput 977-1109 B/s = 78-89% of the 1250 B/s cap.
