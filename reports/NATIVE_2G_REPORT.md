# Native Linux 2G measurements — component gate

The executable Dart driver uses the same NativeDelivery, MeshTransport, AccountSession and Rust bridge as Flutter, with real OpenMLS/SQLCipher, TLS API and PostgreSQL. Initial DM setup uses the consented KeyPackage/Welcome API. This is not a GUI timing benchmark or an Android/carrier/battery test.

Each trial offers 200 Unicode messages in each direction (400 distinct IDs), one per second/device for GPRS and every 1.5 seconds/device for severe. Time starts before local encryption/outbox COMMIT and ends after recipient decryption/inbox COMMIT. TLS/WSS sessions are warmed before impairments. Owned disposable netem containers apply 20 kbit/s per direction / RTT 1.5s / 3% loss for GPRS and 10 kbit/s / RTT 3s / 10% loss for severe. No host network interface is changed. Raw records, counters, exact source/binary hashes and source HEAD at each launch are retained. Builds/GUI tests may run concurrently; this is shared development hardware.

| Profile | Seed | Result | p50 seconds | p95 seconds | p99 seconds | Raw evidence |
|---|---:|---|---:|---:|---:|---|
| gprs | 7 | FAIL | 3.064 | 5.547 | 6.843 | [native-netem-gprs-7-200.json](evidence/native-netem-gprs-7-200.json) |
| gprs | 19 | FAIL | 7.907 | 22.662 | 24.456 | [native-netem-gprs-19-200.json](evidence/native-netem-gprs-19-200.json) |
| gprs | 41 | FAIL | 3.132 | 4.707 | 5.673 | [native-netem-gprs-41-200.json](evidence/native-netem-gprs-41-200.json) |
| severe | 7 | FAIL | 108.257 | 201.389 | 208.992 | [native-netem-severe-7-200.json](evidence/native-netem-severe-7-200.json) |
| severe | 19 | FAIL | 53.278 | 165.275 | 169.201 | [native-netem-severe-19-200.json](evidence/native-netem-severe-19-200.json) |
| severe | 41 | FAIL | 51.074 | 209.077 | 219.082 | [native-netem-severe-41-200.json](evidence/native-netem-severe-41-200.json) |

GPRS gate remains p95 <=15 seconds in every full trial. Severe requires eventual delivery, with a 1300-second parent watchdog and no claimed latency SLA. The raw failure from the first native seed 19 (p95 18.559 seconds) is preserved in v2-native-gprs-initial-fail.txt and native-netem-gprs-initial-19-200.json. No impairment, count or threshold was reduced. The fix removes batch-wide ACK/sync waiting: bounded writes refill independently from sync, immutable ciphertext remains in SQLCipher until durable ACK, and MLS control commits remain serial barriers.

A separate earlier severe trial delivered 400 IDs but failed to terminate with a CLOSE_WAIT socket. Both unsuccessful SDK-close variants remain FAIL; see [WEBSOCKET_CLOSE_FIX.md](WEBSOCKET_CLOSE_FIX.md). The measured fix explicitly owns and destroys the detached TLS socket after a validated Upgrade. Printed measurements from a hanging child are insufficient: the parent requires successful process exit. The renderer checks each run's checkout identity and transport source hashes, the consistency of its percentiles and the equality of the measured binary hashes across all six runs. Previous releases' measurements stay in version history.

WSS byte counters cover application framing, not TLS/network overhead or an exact 100-character envelope. Historical Python-client figures are separate in 2G_REPORT.md. These steady-link measurements do not complete the combined 60-second blackout, lost-ACK, SIGKILL, half-open, DB interruption and competing-media schedule. AT-013 and V2-08 remain partial. No universal 2G or production claim.

Validation checkout: `0d5a35ad0a548e3a7d6cb58390e513c63cccb382`. A successful older measurement does not qualify changed source or binaries.

Observed reasons for failing this candidate gate:

- gprs/7: measurement belongs to a different checkout, measured binary differs from current candidate: src/crypto_core/target/debug/libsecuremesh_crypto.so
- gprs/19: successful native process exit not confirmed, measurement belongs to a different checkout, p95 exceeds unchanged 15-second gate, measured binary differs from current candidate: src/crypto_core/target/debug/libsecuremesh_crypto.so
- gprs/41: measurement belongs to a different checkout, measured source differs from current candidate: apps/client_flutter/lib/delivery_client.dart, measured source differs from current candidate: apps/client_flutter/lib/session.dart, measured source differs from current candidate: apps/client_flutter/lib/transport.dart, measured source differs from current candidate: apps/client_flutter/tool/network_trial.dart, measured binary differs from current candidate: src/SecureMesh.Api/bin/Debug/net10.0/SecureMesh.Api.dll, measured binary differs from current candidate: src/crypto_core/target/debug/libsecuremesh_crypto.so, binary set differs between trials
- severe/7: measurement belongs to a different checkout, measured binary differs from current candidate: src/crypto_core/target/debug/libsecuremesh_crypto.so
- severe/19: measurement belongs to a different checkout, measured binary differs from current candidate: src/crypto_core/target/debug/libsecuremesh_crypto.so
- severe/41: measurement belongs to a different checkout, measured binary differs from current candidate: src/crypto_core/target/debug/libsecuremesh_crypto.so
