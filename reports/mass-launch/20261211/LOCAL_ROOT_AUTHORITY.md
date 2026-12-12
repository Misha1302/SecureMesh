# Local account-root authority — Standard component only

Base: `180583d76bd8e7334bda67a6883c5a947e88b268`. Isolated worktree `mass-launch-root-authority`. PRODUCTION_APPROVED=false. PQ_FIRST_QUALIFIED=false. No UI, server publication, group formation transport or production provisioning is enabled by this change.

## Behavior

Native Store now exposes explicit local authority creation/status, a typed first self-only roster publication candidate, and typed founding invitation/acceptance signing. The root is a separately generated existing Ed25519 key held only in the SQLCipher profile; temporary seed buffers use Zeroizing and dalek SigningKey has its existing zeroize feature. No root generic signer, secret export, Dart/FFI entry, rotation or import was added.

Authority is immutably bound to local_profile userId, device owner and pinned directory VRF. Creation is idempotent and only generates an absent authority. An existing independent root pin without local authority rejects creation. A later pin mismatch rejects use without replacing either key. Bootstrap does not insert a pin, publish a roster, create witnessed trust or authorize transport. Existing profiles are not automatically migrated into root holders.

Native device possession is checked by loading the actual OpenMLS signer and verifying its signature over a fixed internal challenge against the local public key, in addition to the existing trusted-device profile check. Merely changing app_meta public is insufficient. Initial roster signing accepts no caller-specified devices: version 1, zero predecessor, actual local owner/key only, exact cached retry.

Founding signing reuses existing canonical invitation/acceptance formats and the current Store full-audience proof verifier. It requires independently pinned matching account roots, fresh witnessed KT, full current device sets, the actual active self key, correct local inviter when creating, and invitation lifetime. It neither manufactures other accounts' consent nor grants MLS/server access. Full consent verification continues requiring every acceptance. Clock rollback/quarantine effects survive denied signing; intent writes roll back separately. Signed intents have immutable invitation/group/digest binding and a 64-intent cap; exact retries do not consume additional slots. There is deliberately no silent cleanup/expiry/reuse; reviewed lifecycle cleanup is future work.

## Actual validation

Commands use `CARGO_BUILD_JOBS=1`, private reflink target `.local/root-target`, workspace TMPDIR, `--locked --offline`, serial tests. Source hashes and command/exit receipts are in `local-root-authority/`.

- Initial cargo check exit 0. First integration test run exit 101: the expired-test fixture accidentally used equal issued/expires, rejected by the existing constructor (`invalid invitation lifetime`). Preserved as `initial-fixture-failure.log`; this is a fixture failure, not claimed product red/green proof.
- Existing `group_invitations`: 2 PASS, exit 0, after full-verifier refactor and native possession check. `consent-and-root-regression.log` also contains the earlier 2 root integration PASS.
- Final root lifecycle test: 1 PASS, including actual SQLCipher close/reopen, real locally generated roots, real AKD publication/proofs and 3 witnesses, all-account signatures accepted by unchanged full-consent verification, expiry/changed intent/bad signature/partial proof rejection, 64-slot boundary and exact retry. Root signing artifacts remain identical after Store reopen.
- Final generation test: 1 PASS, including simultaneous separate-connection creation, no implicit pin table, mismatching independent pin, altered profile device, forged cached public without native signer, exact first roster retry and preserved root after rejection.
- Final private unit fault test: 1 PASS, injecting entropy and SQL insertion failures; no authority remains after failure and exact existing-authority retry does not invoke entropy. The injection seam is private Rust implementation, not a production bridge.
- Wrong-password negative controls emit SQLCipher page authentication errors in logs; tests assert rejection. No keys/passphrases or account secrets are printed by production operations.

This totals 5 scoped tests (3 new custody/signing tests plus 2 existing consent tests), not app or platform qualification. Final receipt filters are explicit: root-name filter runs one unit plus one integration test; the generation test has its own separate successful receipt.

## Recovery and remaining dependencies

Existing history recovery writer creates a new database with a display-only table whitelist; root authority is not part of that projection. This is code inspection, not a new archive runtime qualification. Losing the local secret while a root is pinned blocks bootstrap; no fabricated recovery or automatic rotation is offered. A full copied live profile remains the same authority and requires its existing SQLCipher key; native custody does not claim anti-cloning hardware protection.

Independent root/bootstrap provisioning, actual directory publication/proof HTTP APIs, live independent witness operations, signed invitation/acceptance exchange, cross-platform attached Store bridge and full frontend orchestration remain separate prerequisites. The API witness endpoint only serves pre-created observation bytes. These Rust component tests do not establish those missing services or PQ-first security qualification.
