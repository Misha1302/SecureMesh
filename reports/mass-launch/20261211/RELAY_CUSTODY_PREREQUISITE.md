# Opaque custody prerequisite, 2026-12-11

This is a native SQLCipher storage component, not a complete DTN implementation or platform adapter. PRODUCTION_APPROVED=false. NET-T03/T07 remain open.

## Contract and authority

The existing native store now has explicit relay_custody_config(enabled), relay_custody_accept(packet,ttlSeconds), relay_custody_list, relay_custody_forward(id), relay_custody_forget(id). Default is disabled; schema migration never opts a user in. Commands require the current trusted supported local profile. No Flutter toggle, discovery/radio/IP ingress or automatic routing is enabled.

Packets are opaque bytes, indexed by SHA256. The store does not authenticate their contents or acquire endpoint trust. Tested payloads are existing Nearby sealed frames and existing signed direct-device receipts; cryptography and endpoint trust verification are unchanged. No new signature scheme, KDF, cipher, MLS exporter or generic signing API was introduced. A custody result means durable local storage only. It never advances an MLS ratchet, server cursor, sender outbox or delivered status. Returning a frame from storage is not a protected transport handoff authorization.

Each decoded frame is <=4096 bytes; base64 length is bounded before decoding and existing native request size limits apply before JSON parsing. Maximum 256 rows includes tombstones, maximum 1 MiB live payload bytes, maximum 4 local forwarding attempts per packet. Those are local resource controls, not authenticated global hop/copy limits. SQLCipher's existing write transaction accounts bytes/rows and forwarding count atomically. Failed acceptance cannot partly consume quota; process death before COMMIT cannot acknowledge custody.

TTL is 1..60 seconds from first acceptance at each node, never extended by a live duplicate. Expired/retired packet tombstones last until original local expiry + 60 seconds; quotas count these too. Disable immediately retires all cached payloads, retaining only bounded tombstones. Payload retirement is logical deletion in encrypted SQLite, not forensic secure erasure. Expiry cleanup runs on custody operations. An independent relay-only transaction persists observed wall-clock milliseconds and expiry cleanup even if the subsequent payload request rejects or crashes. Equal time is allowed; backward time rejects, forward time expires custody; no client-supplied production clock override exists.

## Actual validation

- Four real native SQLCipher stores A/C/D/B. A/B have an existing independently pinned two-device MLS chat and the existing verified Nearby policy. C/D have no conversation membership or endpoint keys. A produces one existing sealed Nearby wire frame. It passes A→C→D→B via sequential component calls, with both relays closed/reopened between contacts. Identical bytes survive each hop; relay MLS decrypt attempts reject. Modified wire rejects at B, then the correct wire decrypts once.
- The existing endpoint receipt returns B→C→D→A, a different relay order from the reverse outbound path. Custody identifiers and forged receipts cannot confirm delivery. Genuine ACK sets device_confirmed; reopening A preserves confirmation and exact ACK replay is idempotent. B's server cursor remains 0; A's original server outbox remains unchanged for later journal reconciliation.
- Deterministic clock/quota test covers identical-time operations, rollback, forward expiry including a rejected expired packet, duplicate TTL, tombstone quota, oversize frame and forwarding limit, and transaction rollback.
- Three real SIGABRT cases before COMMIT: accept, forward-counter update, retirement. Each fresh CLI reopen observes rollback; retry succeeds without duplicate state. The crash fixture uses opaque synthetic bytes for storage only; it is not additional crypto evidence.
- Focused existing Nearby and message mutation regressions: 5 passed. Raw outcomes are in relay-custody-green.log, relay-custody-crash.log, relay-custody-regressions.log and relay-custody-build.log. Build uses the actual patched dependency lock inherited from 281739d; root's frozen network binaries were untouched.

## Explicit limits and next boundary

The four-store fixture completes an existing unlock-scoped 60-second Nearby handshake; it proves no arbitrary long delay, endpoint restart mid-handshake, automatic contact discovery, physical BLE/Wi-Fi/background delivery, group/multiple-device forwarding, remote first contact or current-directory offline trust refresh. Existing directory-provisioned profiles remain denied by Nearby endpoint policy. Only the local storage component may operate independently of endpoint membership.

An adversary can fill the bounded cache, repeatedly submit unrelated bytes or resend an old packet after its tombstone retention ends. Local limits bound storage; no global spam, loop, traffic/energy or end-to-end TTL guarantee is claimed. Frame IDs and sizes enable correlation to anyone who can inspect the forwarded frames. No anonymous-discovery or privacy-budget qualification is claimed. Safe full DTN still needs authenticated immutable routing/lifetime bindings, bounded opportunistic routing and current KT/profile admission, then radio/background/crash tests and independent review.

RFC 9171 describes bundle lifetime/age, forwarding and hop-count processing; RFC 9172 separates bundle integrity/confidentiality and security policy. This prerequisite reuses existing SecureMesh cryptography and does not claim BPv7/BPSec compatibility: https://www.rfc-editor.org/rfc/rfc9171.html and https://www.rfc-editor.org/rfc/rfc9172.html .

Validation commands (all exit 0):

```sh
CARGO_BUILD_JOBS=2 CARGO_TARGET_DIR=/home/micodiy/SecureMesh/.local/mass-launch-message-actions-cached-target cargo test --manifest-path src/crypto_core/Cargo.toml --locked --lib relay_custody
CARGO_BUILD_JOBS=2 CARGO_TARGET_DIR=/home/micodiy/SecureMesh/.local/mass-launch-message-actions-cached-target cargo test --manifest-path src/crypto_core/Cargo.toml --locked --test relay_custody
CARGO_BUILD_JOBS=2 CARGO_TARGET_DIR=/home/micodiy/SecureMesh/.local/mass-launch-message-actions-cached-target cargo test --manifest-path src/crypto_core/Cargo.toml --locked --test nearby_peer --test message_mutations
CARGO_BUILD_JOBS=2 CARGO_TARGET_DIR=/home/micodiy/SecureMesh/.local/mass-launch-message-actions-cached-target cargo build --manifest-path src/crypto_core/Cargo.toml --locked --bin securemesh-crypto
SECUREMESH_TEST_NATIVE_DIR=/home/micodiy/SecureMesh/.local/mass-launch-message-actions-cached-target/debug TMPDIR="$PWD/.local/tmp" python3 tests/crypto/relay_custody_crash.py
cargo fmt --manifest-path src/crypto_core/Cargo.toml --check
```

Agent peer review by the security agent found no concrete authorization or atomicity bypass in this bounded component. It was read-only review without executing tests, and is not an independent external security audit. It confirmed the arbitrary-byte, tombstone-retention and absent global hop-proof limitations above.
