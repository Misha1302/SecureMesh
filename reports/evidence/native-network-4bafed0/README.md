# SecureMesh P0 verification on 4 December 2026

Product revision `4bafed0010b641bded0e029b2f152a75d1c7c55d`, PR 15. This branch carries the observations taken after the product revision was frozen. The product checkout and the acceptance registers are unchanged.

Ordered local runs of `make native-network-gprs`, `make native-network-severe` and `python3 scripts/render_native_network_report.py` all exited 0. Each of the six trials delivered 200 texts in each direction without a missing ID or duplicate. Individual observations, binary and network-image digests, UTC timestamps and exit codes are in this directory. Verify them with `sha256sum -c SHA256SUMS`. [Generated report](NATIVE_2G_REPORT.md)

| Profile | p95 seed 7, s | p95 seed 19, s | p95 seed 41, s |
|---|---:|---:|---:|
| GPRS | 5.216 | 7.055 | 6.575 |
| Severe | 157.046 | 147.534 | 249.957 |

GPRS has a warm p95 limit of 15 s. Severe requires eventual delivery; its higher latency remains open for investigation. The historical Linux severe receipts in the product checkout reported 66.683 (5192fb16), 70.228 (67a4da32), 67.514 (4dba72d4) s for the same nominal profiles. Comparing runs from different revisions and host load cannot isolate the cause. A controlled A/B on one machine should capture queue residence, reconnect timing, retries, airtime and host saturation. Physical radio and battery remain unmeasured.

CI `make verify` for the PR finished with 61 of 64 groups passing. Three acceptance groups returned exit 1. AT had 14 P0/P1 criteria open, V2 had 17 functional criteria open, and V3 full had 71 criteria open. The production gate evaluated separately had 73 open. The Android/Linux media check passed on this candidate. The APK uses an ephemeral CI test certificate. [Linux CI job](https://github.com/Misha1302/SecureMesh/actions/runs/47384169306/job/145235332661) · [Hosted raw evidence](https://github.com/Misha1302/SecureMesh/actions/runs/47384169306/artifacts/15869692698) · [Android interop](https://github.com/Misha1302/SecureMesh/actions/runs/47384169297/job/145224369067)

The separate local full run at `b3769d3a57e0a6281173fe1f7edf8a0fb08a7db9` reported 60 of 64 groups passing and process exit 2. At that time the host lacked network trials matching that build. The three acceptance groups were already open. [Per-group result and receipt hashes](verify-b3769d3-summary.json)

The full-history scan on this evidence branch found six additional generic-api-key matches in the six raw JSON files. Every matched line is the same API DLL digest in the binary_sha256 map. Comparison against the compiled DLL bytes and the unchanged set of 373 earlier reviewed fingerprints passed. Raw trial bytes are preserved.
