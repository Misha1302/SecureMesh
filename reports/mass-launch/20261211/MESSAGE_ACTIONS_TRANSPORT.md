# Native encrypted actions over GPRS

PRODUCTION_APPROVED=false. Targeted real functional evidence; not the canonical latency qualification or external security audit.

Implementation: `apps/client_flutter/tool/message_actions_trial.dart` and `tests/chaos-2g/message_actions_run.py` (component commit `190aac3`, integrated as `4aa0cd9`). Dart analyze reports no issues; Dart format, Python compile and git diff check exit 0.

Execution on the combined integration checkout `/home/micodiy/SecureMesh/.local/mass-launch`, source HEAD `4aa0cd9`, using the final patched-dependency crypto CLI/shared library containing journal-control recovery:

```sh
set -a
source .env
set +a
export TMPDIR="$PWD/.local/tmp"
.local/venv/bin/python -u tests/chaos-2g/message_actions_run.py --seed 19 --output-dir reports/mass-launch/20261211/actions-gprs
```

Exit 0. Combined stdout/stderr is `actions-gprs.log`. Full result with source/binary SHA256, actual qdisc counters and process identities is `actions-gprs/native-message-actions-gprs-19.json`. The raw withheld edit durable ACK sequence is retained in `actions-gprs/message-actions-edit-ack-withheld.txt`; both Dart phase stderr files are empty.

The fixture used production `NativeDelivery`, `MeshTransport`, `NativeWriteHandoff`, `AccountSession`, real OpenMLS/SQLCipher/FRB, a disposable PostgreSQL database and test API/TLS. It shares the canonical suite lock and exact GPRS profile (20 kbit/s each direction, 1500 ms RTT, 3% loss per leg); no thresholds changed and no fake transport/crypto adapters were used.

Observed sequence:

1. Native baseline delivered one source text to both profiles. Both proxy links then used 100% netem packet loss.
2. Offline Alice queued edit, delete and later text; Bob queued a reaction to the original and a later text. A real delivery attempt occurred. All five envelopes remained durable; PostgreSQL still had only the baseline row.
3. The first Dart process exited (PID 44233). A different process (PID 45670) reopened the same SQLCipher stores and confirmed all five queued IDs before dispatch.
4. GPRS was restored. The loopback relay withheld the real correlated durable ACK for the edit at server sequence 6. This also exercised an edit arriving after deletion and other traffic. Automatic transport recovery ended in HTTPS for Alice and WSS for Bob.
5. Recovery took 58.37 seconds, including process startup/TLS and deliberate ACK loss. This single targeted run is not a p95 latency claim. PostgreSQL contained exactly six unique expected envelopes and no logical duplicates.
6. Both profiles had verified contiguous cursor 6, empty outboxes and exactly three timeline rows: a deleted-source placeholder plus the two subsequent texts. The deleted source had empty text, no visible reactions and no pending mutation; searching its old text returned no results. A further fresh native CLI open independently reconfirmed cursor, queue and projection.

Actual proxy traffic deltas: A rx 30,801 / tx 28,919 bytes; B rx 42,997 / tx 42,612 bytes. Full qdisc/drop evidence is in the JSON. Both proxies were stopped and API/database contexts closed after execution. API5090/netem ownership was explicitly released before root's next validation.

Scope limits: one seed and a small functional sequence, no new rekey or service-process crash in this transport scenario, no mobile platform claim. Core rekey/revocation tests and root's separate multi-seed canonical transport runs provide their own evidence. This scenario establishes control-event durability and journal/timeline liveness under offline restart and ambiguous ACK, not universal convergence under malicious peers or deletion of external copies.
