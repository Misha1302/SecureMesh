# Native text delivery on the severe 2G profile

The Linux candidate coalesces cumulative receipts for six seconds after a completed receipt round trip exceeds 2.5 seconds. The next eligible sync reads the latest durable sequence and obtains its signed proof. Receipt failures remain retryable.

On severe seed 41, observed delivery p95 fell from 238.505 s to 162.963 s in the first pair and from 227.446 s to 195.004 s in a quieter reverse-order repeat. All 400 texts arrived once in each trial. The repeat candidate still took 127.490 s longer at p95 than the historical 67.514 s result on `4dba72d4`. The severe acceptance condition covers eventual unique delivery and has no latency SLA.

| Run in execution order | p50, s | p95, s | p99, s | Elapsed, s | Shaped packets | Packet drops | Client CPU, s |
|---|---:|---:|---:|---:|---:|---:|---:|
| `4bafed0` control with timing probes | 91.296 | 238.505 | 244.485 | 547.483 | 3,883 | 429 | 138.54 |
| `a10e3e8` receipt coalescing | 46.956 | 162.963 | 165.825 | 469.326 | 3,350 | 358 | 103.38 |
| `14499a1` additional send slot experiment | 43.271 | 151.905 | 156.182 | 442.673 | 3,143 | 335 | 119.72 |
| `a10e3e8` repeat with receipt coalescing | 74.733 | 195.004 | 197.947 | 494.392 | 3,370 | 364 | 101.96 |
| `26097cb` repeat control with timing probes | 57.640 | 227.446 | 232.367 | 530.177 | 3,798 | 417 | 108.42 |

All five used WSS with zero application retries, reconnects or timeouts. Receipt coalescing reduced p95 by 31.7% in the first pair and 14.3% in the reverse pair. The median rose in the reverse pair. The reverse-pair candidate recorded 11.3% fewer shaped packets and 2.4% fewer WSS application bytes. At about 150 seconds, it had 15 PostgreSQL cursor updates compared with 41 for the control. Each arm inserted two cursor rows and both rows carried 89-byte proofs. [Cursor observations](receipt-observation.tsv)

The wider-window experiment ran while host contention changed. It was reverted because the incremental effect was inconclusive and peer ingest after the dispatch check was slower in that observation.

## Where the texts waited

| Stage p95, s | First control | First receipt candidate | Repeat control | Repeat receipt candidate |
|---|---:|---:|---:|---:|
| Offer to queue commit | 0.139 | 0.046 | 0.048 | 0.029 |
| Queue commit to first completed dispatch check | 225.976 | 155.052 | 217.955 | 186.764 |
| Dispatch check to local durable ACK save | 9.465 | 9.269 | 9.405 | 9.185 |
| Dispatch check to peer ingest start | 18.430 | 16.978 | 22.125 | 16.449 |
| Peer ingest start to peer ingest commit | 0.187 | 0.063 | 0.065 | 0.061 |

The queue accounted for most of the delay. The first control directions measured 241.697 s and 114.985 s at p95. Current-group readiness requires a complete sync before dispatch can resume after an incomplete page or roster transition. The historical revision predates this readiness requirement. Each stage is its own distribution. The pre-write check ends before the socket write, and the delivery clock stops when the peer observes the decrypted message in its durable local history.

## Setup and evidence

The proxies shape each direction to 10 kbit/s with 3 s RTT and 10% seeded packet loss. Each endpoint offered 200 texts, paced at one every 1.5 s. The harness independently verifies content, recipient and unique durable history with production `NativeDelivery` and `MeshTransport`, OpenMLS, SQLCipher, TLS and a disposable PostgreSQL database. Both streams were warmed before applying the profile. The API and native debug binary hashes match across all five runs. The first baseline used the same probes with a formatting-only difference, whose source digest is preserved in the input manifest. The common netem image ID was `sha256:bb3935d3fb67cab42fc5dbc89e32038942edfd1352b05b52147f852746058ad0`. [Input fingerprints](SHA256-INPUTS)

The host recorded 0% idle CPU and swap pressure during part of the first baseline. The wider-window run also experienced swap pressure and emulator contention. The emulator work was paused during the reverse pair. Host contention and packet ordering still limit attribution of the latency effect. The host trace starts at approximately 18:50:50 UTC on 4 December 2026 and uses 10-second sampling after its first cumulative row. [Host samples](host-vmstat.txt) · [Paired-run procedure and CI setup](REPEAT.md)

| Arm | Approximate shaped start in UTC | Worker elapsed, s | Exit |
|---|---|---:|---:|
| First control | 18:49:16 | 547.483 | 0 |
| First receipt candidate | 18:59:40 | 469.326 | 0 |
| Additional slot | 19:08:36 | 442.673 | 0 |
| Repeat receipt candidate | 19:20:59 | 494.392 | 0 |
| Repeat control | 19:30:01 | 530.177 | 0 |

The CSV files preserve every message timing with synthetic participant identifiers replaced by endpoint indexes. The original fixture observations stay in the local qualification directory. The JSON summaries include the original receipt digest, tc configuration, network counters, process resources and endpoint transport state. [First control](baseline-severe-41.json) · [First receipt candidate](candidate-severe-41.json) · [Additional-slot experiment](widened-severe-41.json) · [Repeat receipt candidate](repeat-candidate-severe-41.json) · [Repeat control](repeat-baseline-severe-41.json)

## GPRS acceptance

Native Linux `15f23bc` used the same receipt-only product sources as the reverse-order candidate. All three seeds met the 15 s warm p95 limit and delivered 1,200 unique texts. The first run and part of the second overlapped a short emulator check. Host samples cover that overlap.

| Seed | p50, s | p95, s | p99, s | Unique texts | Evidence |
|---|---:|---:|---:|---:|---|
| 7 | 4.556 | 8.882 | 11.554 | 400 | [Metrics](candidate-gprs-7.json) |
| 19 | 3.150 | 4.955 | 5.577 | 400 | [Metrics](candidate-gprs-19.json) |
| 41 | 3.513 | 6.188 | 8.108 | 400 | [Metrics](candidate-gprs-41.json) |

## Correctness checks

The targeted receipt test failed on the baseline, which sent sequence 2 immediately after sequence 1. The candidate passed and sent sequence 3 with its matching proof after the hold. All 12 replay tests and the focused Dart analysis passed. The native transport integration confirmed 11 messages exactly once across both clients, signed peer-device delivery, HTTPS fallback, WSS recovery and an idempotent retry after a lost durable acknowledgement.

The offline backlog test killed the producer with SIGKILL and recovered 1,000 queued texts in 79.125 s after reopening. The recipient and PostgreSQL had the exact expected IDs, the sender outbox drained, and three repeated submissions produced zero extra rows. The processed receipt reached sequence 1,000. [Offline replay result](offline-backlog.json)

The measurements cover the native Linux lab fixture and two original direct-chat devices. The residual severe latency, other severe seeds, Android, iOS, Windows, physical radio, phone energy and the integrated NET-08 revision need separate measurements.
