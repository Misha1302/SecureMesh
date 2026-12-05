# Recovering a previously approved Add after observing revocation

On `f051978`, an existing device can ingest the exact Add it approved before observing the new leaf’s revocation. Flutter passes the original owner-signed journal transition when it stores consent and when it later consumes the contiguous commit. The native store requires the same signed transcript digest, group, committer, device, MLS epoch, sequence, ID and commit bytes. It verifies the signature against the pinned committer key and validates the complete MLS roster delta. The prior consent must still be valid. A legacy approval that lacks a transcript digest cannot authorize this recovery.

The native transaction consumes the grant and advances the MLS state and cursor together. A local marker requires journal Remove for the restricted leaf. Unsequenced processing and transport release stay gated while the group contains the revoked leaf. The permanent device tombstone survives Remove. Local text can still enter the outbox, and the authenticated journal can advance through text committed before the revocation.

## Observed behavior

The fixture used three independent SQLCipher/OpenMLS profiles and the real TLS API and PostgreSQL. The owner’s Add reached the server. The existing peer approved it and closed its store before applying it. The linked device joined and sent a text before revocation. The fixture then recorded the revocation in the existing peer’s unlocked profile and reopened it for production Dart `NativeDelivery`.

- The exact Add advanced the peer to epoch 2 and the authentic recovery Remove advanced both remaining peers to epoch 3. The Dart driver fails if it receives a fresh confirmation prompt. The earlier committed text appeared once, and the removed leaf could not decrypt the subsequent message.
- Missing consent and legacy tuple-only consent each failed to authorize the Add. The missing transition, a forged signature, changed metadata and an alternate owner-signed Add at the same group, ID, sequence and epoch were also rejected. The generic `process` operation rejected the eligible Add.
- SIGABRT immediately before commit left the peer at the original cursor and epoch. The exact Add then succeeded after reopening and its duplicate was idempotent. In an independent reopened copy at the intermediate epoch, dispatch, unsequenced text and raw Remove were denied. Its local queue and authenticated historical ingestion remained available.

| Check | Result |
|---|---|
| `4e39ef2` baseline with the new regression | Exit 1. The eligible Add rejected before the injected precommit abort. |
| `f051978` delayed Add recovery | Exit 0. Real Dart runner and SQLite transaction checks passed. |
| Healthy linked-device and NET-08 control | Exit 0. HTTPS/WSS, authenticated receipts, enrollment, recovery and Remove passed. |
| Existing automatic Remove and contention controls | Both exit 0. |
| Rust call, directory, dispatch and Nearby controls | 19 passed. |
| Flutter delivery replay tests | 11 passed. |
| Focused Dart analysis | No issues. |

## Reproduction

Build the native library and CLI at the source revision under test. Run `python -m grpc_tools.protoc -Icontracts/runtime --python_out=.local contracts/runtime/wire.proto` before the integration checks. Use disposable Compose PostgreSQL and Mailpit services and the Flutter SDK from project bootstrap. The TLS API binary in these runs was built at `38c3ea6`, whose API source matches `4e39ef2`.

```bash
cargo build --locked --manifest-path src/crypto_core/Cargo.toml
.local/venv/bin/python -u tests/integration/linked_device.py --reconcile-approved-delayed
.local/venv/bin/python -u tests/integration/linked_device.py
cargo test --locked --manifest-path src/crypto_core/Cargo.toml \
  --test dispatch_snapshot --test directory_bootstrap --test nearby_peer --test call_signals
```

This covers Linux native delivery after the peer has recorded revocation. The fixture supplies that recorded observation through the production native operation. Cross-account discovery of revocation, actual GUI confirmation and the full release matrix need separate verification.
