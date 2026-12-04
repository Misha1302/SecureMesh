# Native text delivery on the severe 2G profile

The Linux candidate coalesces cumulative receipts for six seconds after a completed receipt round trip exceeds 2.5 seconds. The next eligible sync reads the latest durable sequence and obtains its signed proof. Receipt failures remain retryable.

On severe seed 41, observed delivery p95 fell from 238.505 s to 162.963 s. All 400 texts arrived once in each trial. The candidate still took 95.449 s longer at p95 than the historical 67.514 s result on `4dba72d4`. The current severe acceptance condition covers eventual unique delivery and has no latency SLA.

| Run | p50, s | p95, s | p99, s | Elapsed, s | Shaped packets | Packet drops | Client CPU, s |
|---|---:|---:|---:|---:|---:|---:|---:|
| `4bafed0` control with timing probes | 91.296 | 238.505 | 244.485 | 547.483 | 3,883 | 429 | 138.54 |
| `a10e3e8` receipt coalescing | 46.956 | 162.963 | 165.825 | 469.326 | 3,350 | 358 | 103.38 |
| `14499a1` additional send slot experiment | 43.271 | 151.905 | 156.182 | 442.673 | 3,143 | 335 | 119.72 |

All three used WSS with zero application retries, reconnects or timeouts. The candidate recorded 13.7% fewer shaped packets, 16.6% fewer drops, and 2.4% fewer WSS application bytes than the control. The wider-window experiment ran while host contention changed. It was reverted because the incremental effect was inconclusive and peer ingest after the dispatch check was slower. [Per-trial metrics, input hashes and timings](SHA256-INPUTS)

## Where the texts waited

| Stage p95, s | Control | Receipt coalescing | Additional slot |
|---|---:|---:|---:|
| Offer to queue commit | 0.139 | 0.046 | 0.046 |
| Queue commit to first completed dispatch check | 225.976 | 155.052 | 138.763 |
| Dispatch check to local durable ACK save | 9.465 | 9.269 | 9.325 |
| Dispatch check to peer ingest start | 18.430 | 16.978 | 21.529 |
| Peer ingest start to peer ingest commit | 0.187 | 0.063 | 0.076 |

The queue accounted for most of the delay. The control directions measured 241.697 s and 114.985 s at p95. Current-group readiness requires a complete sync before dispatch can resume after an incomplete page or roster transition. The historical revision predates this readiness requirement. Each stage is its own distribution. The pre-write check ends before the socket write, and the delivery clock stops when the peer observes the decrypted message in its durable local history.

## Setup and evidence

The proxies shape each direction to 10 kbit/s with 3 s RTT and 10% seeded packet loss. Each endpoint offered 200 texts, paced at one every 1.5 s. The harness independently verifies content, recipient and unique durable history with production `NativeDelivery` and `MeshTransport`, OpenMLS, SQLCipher, TLS and a disposable PostgreSQL database. Both streams were warmed before applying the profile. The API and native debug binary hashes match across all three runs. The baseline had the equivalent test probes with a formatting-only difference, whose source digest is preserved in the input manifest. The common netem image ID was `sha256:bb3935d3fb67cab42fc5dbc89e32038942edfd1352b05b52147f852746058ad0`.

The host recorded 0% idle CPU and swap pressure during part of the baseline. The wider-window run also experienced swap pressure and emulator contention. The results describe sequential measurements on this host. Host contention and packet ordering limit causal attribution. The host trace starts at approximately 18:50:50 UTC on 4 December 2026 and uses 10-second sampling after its first cumulative row. [Host samples](host-vmstat.txt) · [Uncontended paired-run procedure and CI setup](REPEAT.md)

| Arm | Approximate shaped start in UTC | Worker elapsed, s | Exit |
|---|---|---:|---:|
| Control | 18:49:16 | 547.483 | 0 |
| Receipt coalescing | 18:59:40 | 469.326 | 0 |
| Additional slot | 19:08:36 | 442.673 | 0 |

The CSV files preserve every message timing with synthetic participant identifiers replaced by endpoint indexes. The original fixture observations stay in the local qualification directory. The JSON summaries include the original receipt digest, tc configuration, network counters, process resources and endpoint transport state. [Control metrics](baseline-severe-41.json) · [Receipt coalescing metrics](candidate-severe-41.json) · [Additional-slot metrics](widened-severe-41.json)

## Correctness checks

The targeted receipt test failed on the baseline, which sent sequence 2 immediately after sequence 1. The candidate passed and sent sequence 3 with its matching proof after the hold. All 12 replay tests and the focused Dart analysis passed. The native transport integration confirmed 11 messages exactly once across both clients, signed peer-device delivery, HTTPS fallback, WSS recovery and an idempotent retry after a lost durable acknowledgement.

The selected build still needs a quiet paired repeat to quantify the residual severe latency. The measurements cover the native Linux lab fixture and two original direct-chat devices. Android, iOS, Windows, physical radio, phone energy and the integrated NET-08 revision need separate measurements.
