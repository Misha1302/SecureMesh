# Action process-death atomicity

PRODUCTION_APPROVED=false. Local Linux crypto/store evidence; no network or other-platform claim.

Coverage audit found existing actual process-abort tests for standard text enqueue (`process_spike.py`), receiver text ingestion (`delivery.py`) and rekey ACK persistence (`process_spike.py`). New reaction/edit/delete coverage previously included SQLite-trigger failure and graceful native restart, but not actual process death of action projection/control-ID persistence alongside the queue/cursor/receipt.

Added `tests/crypto/message_actions_crash.py` to `make crypto`. It uses real OpenMLS/SQLCipher and a fresh native CLI OS process for every request. It asserts exact `-SIGABRT` termination at the existing `crash_before_commit` fault hook, rather than treating an arbitrary rejection as successful crash injection. Core dumps are disabled by the existing process fixture. No production code changes.

Command (exit 0):

```sh
TMPDIR="$PWD/.local/tmp" SECUREMESH_TEST_NATIVE_DIR=/home/micodiy/SecureMesh/.local/mass-launch/src/crypto_core/target/debug python3 tests/crypto/message_actions_crash.py
```

Binary SHA256: `8f08354c1674e1269c7c8775d0f97c5763e3c3695da28d3075248c8476e43a83` (combined integration build with patched dependencies and journal-control recovery). Raw result: `message-actions-crash.log`.

All three action types passed all three real abort boundaries (nine SIGABRTs total):

- Enqueue abort rolls back MLS ratchet, action state, control-ID reservation and outgoing ciphertext; fresh-process same-ID retry succeeds and remains ciphertext-idempotent.
- Receiver ingest abort exposes neither action projection nor a new cursor/receipt; exact ciphertext retry applies once, duplicate ingest is harmless, and first revision remains 1.
- Local durable-ACK-save abort retains exact queued ciphertext and pending state; retry settles once and clears pending. Post-ACK command retry and own journal echo remain idempotent, including terminal deletion.

Every case subsequently decrypts a new text after restart. Each side ends at cursor 3 with exactly two source/text rows, no control bubble and empty outbox. SQLCipher DB/WAL files do not contain the synthetic plaintext sentinels. Python syntax compilation and `git diff --check` also exit 0.

This test exercises pre-COMMIT process death via the existing abort hook, not power-loss hardware semantics. `saved` models local persistence of a received durable ACK; actual relay/server ambiguity was independently exercised by the GPRS action trial. No API5090, PostgreSQL, netem or root verification resource was used.
