# PQ-06 / PQ-12 bounded burst trial

Two independent OpenMLS endpoints using draft suite 82 authenticated and decrypted 4,400 synthetic logical texts in 11 completed runs. The twelfth run timed out on the unbatched severe baseline. Each run scheduled 200 texts of 128 bytes in each direction and checked direction, sequential ID and every body byte. The baseline uses one MLS signature per text. Burst mode sends the first text immediately, packs at most two during sustained arrivals and bounds any pending text's extra assembly delay to 1.6 seconds. A pair shares one MLS application signature and contains two authenticated logical IDs. For this fixed-rate workload both endpoints pre-encrypt their scheduled records. Timing starts at each logical text's scheduled arrival and ends when the recipient has decrypted and checked its entire record.

| Link | Max texts/frame | Frames each way | Total MLS bytes, both ways | p95 seed 7, s | p95 seed 19, s | p95 seed 41, s | Process user CPU, s |
|---|---:|---:|---:|---:|---:|---:|---:|
| gprs | 1 | 200 | 1060000 | 40.721 | 40.772 | 32.415 | 69.5–71.0 |
| gprs | 2 | 101 | 560644 | 2.287 | 2.539 | 2.763 | 36.3–37.5 |
| severe | 1 | 200 | 1060000 | 332.467 | 149.167 | FAIL | 69.9–70.4 |
| severe | 2 | 101 | 560644 | 6.974 | 6.144 | 8.060 | 35.4–39.7 |

GPRS used 20 kbit/s per direction, 1.5 s RTT, 3% random loss and one text per direction per second. Severe used 10 kbit/s, 3 s RTT, 10% loss and a 1.5 s arrival interval. Each JSON includes the individual samples, p50/p95/p99, queue discipline statistics, total process user/system CPU and wall time. CPU covers both in-process endpoints, key generation, warm group setup, encryption, delivery and verification. The tests ran concurrently on one development host with separate Linux bridge, HTB/netem queues and TCP proxy per run. Machine load and packet scheduling influence timings. MLS byte counts exclude TCP, framing and retransmissions. Group setup preceded the timed link; all measurements used the same build, group size, crypto policy and logical cadence.

The baseline exceeded 15 s on every GPRS seed; the bounded burst reached the wire-level target on all three. Two-text batching reduced MLS traffic from 2,650 to 1,401.61 bytes per logical text averaged over the full schedule (including two singleton frames per direction). All three bounded severe runs completed. On the unbatched severe seed 41, the existing socket deadline was reached after 718 seconds. The driver returned 1 and emitted no complete sample. The original trace is in `severe-41-b1-attempt1.txt`. The harness rejects duplicate, out-of-order, truncated, oversized and cross-direction records; its strict ordering assumes a reliable stream. The environment provides no application outbox, persisted per-logical-message receipts, receipt traffic, mobile energy measurements or independent provider interop. Further work must bind each logical UUID, security/retention policy, membership and epoch to an immutable batch, commit ratchet and logical inbox atomically, reconcile retry/ACK/rekey, and test the actual native clients with the same workload. PQ-06 and PQ-12 remain open.

The original seed 41 severe baseline then ran alone on a fresh shaped route with the identical binary, suite selection, impairment, logical cadence and socket deadline. It completed with p95 153.430 s (`severe-41-b1-retry.json`). The first failure still applies and repeated outcomes are **FLAKY**. The optional TCP observer returned zero snapshots; both network attempts together establish neither a specific TCP fault nor a severe SLA. The retry driver's revision field records Git HEAD at start; its driver included the revision-capture change subsequently committed as `f178b64`.

These older JSON files record the driver-requested suite number. The pinned Rust exchange checked that Bob's group matched the selected upstream enum after processing Alice's Welcome. Neither endpoint's numeric group ID was emitted into the observation. Treat these traces as measurements of this pinned provider and binary. They do not establish numeric interoperability with another implementation or draft revision.

## Reproduction

The tested revision is `a3db6f635adb0b248bcce3de92fcc8cc48cbec5b`. Fedora 43 x86_64, rustc 1.94.1, debug build, Cargo.lock SHA-256 `12b8707ab6ce7c207e5e73a786b22f9f1caf92bb320bdb43c5ca806c24710cd7`, disposable image `securemesh-netem:local` ID `sha256:8eadb39317fe1503fec72ff26d8646afcc2dc5febbd5ed123a7f14b98b0787f9`. Test binary SHA-256 `ea94e3c28589629b674de414c23e49acd087058e76c27820f487612ab4425a88`. Eleven driver processes returned 0 and one returned 1. The regular PQ Cargo test run returned 0 with two tests passed and the external-route test ignored until invoked by the driver. To repeat from the repository root, build the test, set `TRIAL_BINARY` to the printed executable, then run one command per combination. Supply a separate unused private /28 for each concurrently active trial and a fresh output filename.

```sh
cargo +1.94.1 test --locked --manifest-path src/crypto_core/Cargo.toml --features pq-interop-lab --test pq_interop_lab
python3 tests/chaos-2g/pq_wire_trial.py "$TRIAL_BINARY" --suite 82 --profile gprs --seed 7 --batch 2 --count 200 --subnet 10.243.99.16/28 --output /tmp/securemesh-pq-gprs7-b2.json
```

Generate the other observations with profiles `gprs,severe`, seeds `7,19,41` and batch limits `1,2`. Validate the recorded artifacts with `sha256sum -c SHA256SUMS` from this directory.
