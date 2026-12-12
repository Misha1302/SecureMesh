# GPRS delivery with authenticated peer receipts

The Linux NativeDelivery candidate on `8c4e0a774b7e87de4a2d4c3e6f06c12627b640ab` delivered all 1,200 offered messages. All three p95 measurements met the 15 s gate. The same-host control used `9ec77fa17dda82f2e288aaa2a4cf1aa4aa97124f`, the parent of the first receipt implementation.

| Seed | Before p95, s | Candidate p95, s | Before WSS app bytes | Candidate WSS app bytes | Before CPU, s | Candidate CPU, s |
|---|---:|---:|---:|---:|---:|---:|
| 7 | 5.056 | 7.293 | 848,308 | 875,513 | 57.46 | 66.73 |
| 19 | 7.813 | 5.891 | 820,759 | 849,129 | 48.00 | 66.05 |
| 41 | 5.892 | 8.063 | 827,531 | 862,832 | 68.53 | 52.45 |

Total WSS application traffic changed from 2,496,598 to 2,587,474 bytes (+3.64%). CPU time covers both clients in the Dart process and their native debug libraries. A read-only query on the disposable database during candidate seed 41 found an 89-byte device proof for each of the two device cursors at sequences 248 and 249.

Each run used a fresh database and independently initialized MLS/SQLCipher clients, 200 messages in each direction, 20 kbit/s per direction, 1,500 ms RTT and 3% random loss per leg. Both revisions ran sequentially on the same host, candidate first, using Rust 1.94.1, Dart 3.14.0, local TLS and PostgreSQL. All six runs used WSS. Each committed recipient inbox contained its 200 messages. Across the 2,400 deliveries there were zero duplicate or missing message IDs. The 95th percentiles were recomputed from the individual records. Source and binary hashes were checked against each detached build.

Use `tests/chaos-2g/native_run.py --profile gprs --seeds 7,19,41 --count 200` with its standard Compose topology. For these runs the harness bound its second API listener and the two proxies to the isolated bridge gateway 10.247.201.1. Bandwidth, RTT, packet loss, offered load and latency thresholds were unchanged. The retained per-run JSON includes the tc configuration and counters, both directions, process RSS, CPU time, transport counters and each message timing.

The p95 difference changes direction between seeds 7 and 19. One run per revision and seed does not isolate a causal tail-latency change. The measured traffic and CPU differences remain relevant to the performance review. Physical radio, phone energy use, severe-network profiles and the combined crash/outage scenario require their own measurements.

Raw results are grouped by revision in [the pre-receipt control](before-9ec77fa/) and [the candidate](candidate-8c4e0a7/).
