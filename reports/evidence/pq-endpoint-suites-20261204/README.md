# MLS ciphersuite observed at both endpoints

Revision `f3432fc185ac0a5239391b944dba7f0953029557` records the numeric identifier returned by each active OpenMLS group's `ciphersuite()` after joining and rekey. At both endpoints of the shaped GPRS route (seed 7, one 128-byte logical record per direction), the observed identifiers were:

| Requested | Sender group | Receiver group | Pinned provider |
|---:|---:|---:|---|
| 1 | 0x0001 | 0x0001 | X25519 / Ed25519 |
| 78 | 0x004e | 0x004e | hybrid ML-KEM-768 / Ed25519 |
| 82 | 0x0052 | 0x0052 | hybrid ML-KEM-768 / ML-DSA-44 |

The two endpoints use the same provider. IETF draft -08 lists the latter two combinations under different values (0x0011 and 0x0020). Numeric interoperability with that draft remains open. [IETF draft -08, Table 1](https://www.ietf.org/archive/id/draft-ietf-mls-pq-ciphersuites-08.html#section-3.1)

The Linux x86_64 binary built with rustc 1.94.1 has SHA-256 `2365afa38b828571141e4ffc94c1597e767c7cc73907f59e03c33caf53d839a8`. Cargo.lock SHA-256 is `12b8707ab6ce7c207e5e73a786b22f9f1caf92bb320bdb43c5ca806c24710cd7`. All three short controls returned driver exit 0. With the previous real binary (`ea94e3c28589629b674de414c23e49acd087058e76c27820f487612ab4425a88`), MLS exchanged both records and the child returned 0, but the driver returned 1 because the endpoint IDs were absent. Its raw output is preserved in `old-binary-negative.json`. The bound driver also rejects differing endpoint IDs in the contract tests. Each short control tested one record per direction and establishes only its observed identifier. The earlier unbound burst experiment has its own [sample definition and limits](../pq-burst-link-20261204/README.md).

From the repository root, build the test and set `TRIAL_BINARY` to the printed executable. Each trial requires a fresh output filename and an unused isolated private /28.

```sh
cargo +1.94.1 test --locked --manifest-path src/crypto_core/Cargo.toml --features pq-interop-lab --test pq_interop_lab
python3 -m unittest discover -s tests/chaos-2g -p test_pq_wire_trial.py
python3 tests/chaos-2g/pq_wire_trial.py "$TRIAL_BINARY" --suite 82 --profile gprs --seed 7 --batch 1 --count 1 --subnet 10.243.98.32/28 --output /tmp/securemesh-suite82-control.json
```

All recorded JSON has SHA-256 entries in `SHA256SUMS`. Run `sha256sum -c SHA256SUMS` in this directory.


## Full-size observed-ID wire trials

In twelve isolated, concurrent runs on the same host, both endpoint groups reported 0x0052. Each receiver verified the ID, direction and complete body of all 200 scheduled logical texts. Across the two endpoints and three seeds per condition, the trial checked 4,800 texts. Each driver exited 0. First-contact, SQLCipher, API/PG, user-traffic handoff and signed receipt latency remain outside this wire measurement.

| Link | Max texts/frame | Frames each way | Total MLS bytes, both ways | p95 seed 7, s | p95 seed 19, s | p95 seed 41, s |
|---|---:|---:|---:|---:|---:|---:|
| gprs | 1 | 200 | 1060000 | 37.947 | 32.100 | 37.733 |
| gprs | 2 | 101 | 560644 | 2.305 | 2.499 | 2.582 |
| severe | 1 | 200 | 1060000 | 170.586 | 181.516 | 172.917 |
| severe | 2 | 101 | 560644 | 7.138 | 6.098 | 7.739 |

Use the same driver and binary as the short controls, with `--suite 82 --count 200`. Use both values of `--batch` (1 and 2), both values of `--profile` (gprs and severe), and `--seed` 7, 19 and 41. The driver fixes GPRS at 20 kbit/s, 1.5 s RTT, 3% random loss and 1 s logical cadence in each direction; severe uses 10 kbit/s, 3 s RTT, 10% loss and 1.5 s logical cadence. The samples include time spent waiting for a second logical text, up to 1.6 s. Each JSON keeps 400 individual delays, all three percentiles, CPU/wall measurements and Linux queue counters. The unbatched GPRS runs exceeded 15 s on every seed. The two-text GPRS runs stayed below 15 s on each seed. The severe profile requires eventual delivery and has no numerical SLA here. Machine load and packet scheduling influence the measured delays.
