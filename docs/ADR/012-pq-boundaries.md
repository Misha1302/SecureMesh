# Post-quantum migration boundaries for SecureMesh v1

The native client keeps a single MLS 1.0 suite in existing conversations. A change to the suite requires an authenticated migration involving every remaining device. A server capability flag cannot authorize that change. This decision covers the native integration candidate. The browser crypto implementation and platform-specific key stores still need separate compatibility evidence.

| Boundary | Current mechanism and evidence in source | Consequence for migration |
|---|---|---|
| Conversation content and membership | OpenMLS, X25519 / AES-128-GCM / SHA-256 / Ed25519. See `src/crypto_core/src/lib.rs` and `roster.rs`. | Stored welcomes and commits enter the recorded-traffic threat model. Bind any future suite transition to the group, epoch and authenticated roster. Include revoked and offline devices in interoperability trials. |
| Identity and directory | Ed25519 device keys, owner-signed roster and Ed25519 witness quorum. See `src/key_directory/README.md`. | A hybrid KEM alone leaves active impersonation and forged directory attestations in scope. Rotate identity and witness trust anchors with independently authenticated continuity. |
| TLS | The Dart native client uses the configured SecurityContext for HTTPS and WSS. See `apps/client_flutter/lib/tls_client.dart`. | Record the actual TLS negotiation on each platform. Application MLS cannot protect server-readable metadata or channel publications from the server. |
| Local history and recovery | SQLCipher stores live state. The Standard archive reader opens a separate read-only snapshot. Linked history uses a recipient-bound HPKE transfer. See `profile_archive.rs` and `history_transfer.rs`. | Previously issued transfers and archived secrets retain their original exposure. Recovery must preserve the authenticated minimum policy across restart and restore. Endpoint compromise can reveal unlocked plaintext under either suite. |
| Attachments and calls | Attachments use AES-256-GCM. Call invitations and SDP travel inside MLS, while the platform WebRTC stack establishes its own media session. See `attachments.rs` and `calls.rs`. | Review attachment key distribution and lifetime. Verify negotiated media security separately on both endpoints. A new MLS KEM alone cannot establish the protection of recorded media. |

## Provider decision

The native lockfile pins OpenMLS 0.10.0-rc.1, RustCrypto 0.7.0-rc.1 and SQLite storage 0.4.0-rc.1. RustCrypto exposes draft hybrid suites behind the feature `draft-ietf-mls-pq-ciphersuites`. The provider's `supports` implementation explicitly excludes several hybrid variants. Inspect the resolved release graph with `cargo tree --locked -e features --manifest-path src/crypto_core/Cargo.toml` when evaluating a candidate.

Evaluate the upstream hybrid provider in an isolated two-client trial. Compare encoded KeyPackage, Welcome and Commit sizes, CPU, peak memory, and delivery over the existing GPRS profile with the same message and group sizes. Include persisted-state reopen and interrupted migration. Enabling draft suites by default would change wire compatibility before these measurements. A bespoke KEM combiner would introduce an additional protocol and audit burden.

RFC 9420 specifies MLS. FIPS 203 and FIPS 204 specify primitives. Consult the IETF draft and suite registry for wire-level interoperability before adopting a profile. [RFC 9420](https://www.rfc-editor.org/rfc/rfc9420.html) · [IETF MLS PQ suites](https://datatracker.ietf.org/doc/draft-ietf-mls-pq-ciphersuites/) · [FIPS 203](https://doi.org/10.6028/NIST.FIPS.203) · [FIPS 204](https://doi.org/10.6028/NIST.FIPS.204)

### Wire identifiers checked on 4 December 2026

The pinned `openmls_traits 0.7.0-rc.1` assigns 0x004e and 0x0052 to the two hybrid suites measured here. Revision 08 of the IETF proposal, dated 18 November 2026, requests 0x0011 for the AES-256-GCM/Ed25519 variant and 0x0020 for the ChaCha20-Poly1305/ML-DSA-44 variant with ML-KEM-768/X25519. The IANA MLS registry consulted for this review lists neither measured identifier. The lab peers used the same pinned provider. Leave both suites disabled for product negotiation. Requalify the upstream wire format, HPKE identifiers, signatures, test vectors and an independent implementation before any migration. Rewriting just the two suite bytes would invalidate signed protocol inputs. [Draft revision 08, IANA considerations](https://www.ietf.org/archive/id/draft-ietf-mls-pq-ciphersuites-08.txt) · [IANA MLS cipher suites](https://www.iana.org/assignments/mls/mls.xhtml#mls-cipher-suites)

## Trial outcome on 4 December

Keep the deployed suite policy classical. The test binary at `5a97730` decrypted all 400 scheduled application frames in each of 18 runs. At one 128-byte text per second in each direction the GPRS wire trial exceeded the 15-second target for suite 82 on every seed. Its frame alone occupies 2650 bytes. Suite 78 used 294 bytes and met the wire-level target on all three seeds. Product-stack latency, mobile resource use, migration and interoperability remain open. [Raw traces and trial limits](../../reports/evidence/pq-link-20261204/README.md)

Suite 78 is a candidate for the next protocol-version experiment. Its 48-byte KeyPackage reference crosses the current 32-byte validator, Welcome binding, stored directory proof and database contracts. Suite 82 additionally requires a 1312-byte device verification key. Introduce version-bound types and an authenticated migration before either suite can enter an existing client conversation. A global increase in accepted field lengths would leave prior-client interpretation and downgrade protection unresolved.

A separate three-member OpenMLS trial at `822d0b5` applied an authenticated Remove under suites 1, 78 and 82. The evicted device could not read subsequent traffic with either its retained group state or after processing Remove. The remaining peer rejected a damaged frame and accepted the original. The endpoints used the same upstream provider implementation.

## Burst trial and the mandatory PQC-first profile

PQ-08 through PQ-13 require active-attack resistance for both key agreement and authentication. The earlier recommendation to investigate suite 78 addressed recorded ciphertext. Its Ed25519 credentials still leave PQ authentication open. The deployed v1 policy remains a compatibility boundary and lacks qualification under the new minimum.

Suite 82 warrants a full-client burst trial. On identical GPRS workloads, MLS records containing up to two independently numbered texts used 560,644 bytes across both directions compared with 1,060,000 bytes for single-text records. The endpoints verified all 400 texts on each seed. The batching deadline counts toward each logical text's measured latency. Keep the alternative confined to the lab until durable per-message IDs, receipts, atomic storage, mixed versions, epoch/profile/retention separation and authenticated migration work in the client. Two-text batching changes the application payload format. A compact signature-free record would remove a required authentication property. [Matched link measurements](../../reports/evidence/pq-burst-link-20261204/README.md)
