# Local receipt-checked journal page recovery (v1 subset)

The native crypto core provides the local operation `journal_bundle_import`. Any carrier may deliver the proposed bytes; the carrier is not an ordering authority. The caller must supply a currently trusted local actor, an existing active two-leaf MLS group, an ordered page, and the other independently pinned device's existing v1 delivery receipt at the exact terminal sequence.

```json
{"op":"journal_bundle_import","actor":"<local UUID>","group":"<group UUID>",
 "events":[{"seq":1,"id":"<message UUID>","sender":"<leaf UUID>","epoch":1,
            "kind":1,"ciphertext":"<base64 MLS ciphertext>"}],
 "deviceProof":"<base64 v1 delivery receipt>"}
```

The example illustrates the field shape, not an actual receipt. A page is limited to 32 events, 256 KiB of decoded ciphertext, and the existing 32 KiB per-MLS-message bound. The command has no carrier-specific authentication or server cursor field. Advance must start at the next local sequence; an exact replay ending at the current terminal can also be accepted. It returns the terminal `seq` and `duplicate` flag.

The operation requires canonical UUIDs, current supported trusted profile/enrollment, exactly two existing members whose pinned keys match and are unrevoked/unquarantined, and no pending roster transition. It accepts application text (including replies) and exact existing local non-roster self-update echoes only. It excludes attachments, call controls, all remote commits, roster changes, digest-only records, cursor tokens, and additional event fields. Existing MLS processing authenticates incoming application sender, group, epoch, kind and message ID; own echoes are compared with the persisted outgoing record. The v1 receipt covers the ordered full ciphertext prefix, terminal sequence, signer, group UUID and current MLS exporter. Its existing transcript and Ed25519 verification are reused unchanged.

Processing, outgoing settlement, pending self-update merge, cursor update, receipt confirmation, and MLS storage changes occur in one SQLCipher transaction. The proof is verified against the resulting MLS group and full prefix before commit. Membership and current trust are checked again. Any rejection rolls back all page changes. On advance, the server cursor token is empty and unverified; this operation never fabricates a server cursor. Independently verified revocations must be recorded through the existing separate trusted revocation path before attempting a bundle; they are not supplied by the carrier or rolled back with a rejected bundle.

This is deliberately not a consensus protocol. It requires an already independently confirmed common journal and will block on an unconfirmed branch, missing prefix, unsupported event or incompatible epoch. An independently trusted device can equivocate; the receipt does not prevent all forks across partitions or guarantee recovery availability. v2 suffix receipts are insufficient to prove a complete history starting at sequence 1. Remote commits and membership changes require an additional vetted mechanism binding the outer transition metadata and authorization to the exact journal event; the current v1 receipt authenticates ciphertext bytes, not arbitrary outer metadata. Do not treat this subset as group/roster recovery or a completed fallback transport integration.
