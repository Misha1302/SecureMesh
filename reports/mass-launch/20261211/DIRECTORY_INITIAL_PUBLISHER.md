# Typed initial directory publisher — local component

Base151b0cc. Branch `security/directory-initial-publisher-20261211`, isolated worktree `.local/mass-launch-directory-publisher`. PRODUCTION_APPROVED=false; FULL_PRODUCT_DONE=false. No server route, worker, deployment, independent pin, witness renewal or current-roster readiness is enabled by this change.

## Native intent

An explicit owner publication action requires the already created actual local root, the actual native device signer and its unquarantined self pin. It generates only the existing self-only version1 signed roster, derives account/device/key/VRF/root from that profile, and persists one immutable operation/artifact. The device endorsement covers the exact operation, account, device/key, directory VRF, root and signed-roster hash in reserved `SecureMesh/directory-initial/publication/v1` domain. Generic device signing rejects that namespace. There is no arbitrary-root or arbitrary-roster signing API and no implicit root creation or pinning.

The local candidate can exist before the intent transaction; it has no publication authority. Endorsement and immutable operation/artifact persist together. An intent storage failure leaves no intent, an exact retry is stable, a changed operation rejects, and self-pin quarantine rejects even a cached retry. Existing root/self-pin implementation is reused via module-visible helpers; its policy/clock logic is unchanged.

## Writer transaction

`Writer::publish_initial_roster` additionally requires an `InitialAccountSnapshot`: caller-supplied authenticated account and its complete active device/key set. Only exactly one device matching the endorsed candidate is accepted. An internally valid attacker-root packet does not match the existing authenticated device key. This struct is not itself authentication, a Postgres generation fence or evidence of currentness; the eventual caller must supply it under authoritative account/device locks and bind its generation/digest in its durable outbox.

The same SQLCipher transaction persists both actual AKD records (root-signed roster and device key), head, stable publication receipt, and immutable account/root/operation/canonical binding. Registered labels are guarded against overwrite by the current generic Writer API; preexisting unregistered labels cannot be silently adopted. No raw arbitrary-label network API exists. This local guard is not a claim that older writer binaries or a malicious server cannot alter server data; independent client root/proof verification remains mandatory.

Read-only `historical_initial_receipt` provides side-effect-free reconciliation even when the current active-device snapshot has drifted: it checks exact canonical/root/operation/prior/AKD receipt/VRF bindings, returns None without creating schema or advancing the head, and never authorizes republishing.

Retries require the exact original prior, operation and canonical bytes and return the original historical receipt even after unrelated subsequent epochs. Changed root, operation, directory, endorsement or bytes reject. Crash before commit rolls back records, binding and receipt; crash after commit/lost ACK recovers all three without inventing a new operation/root. The current snapshot argument does not make the receipt current: subsequent trusted-device changes can leave this valid historical leaf stale.

## Next boundary: PostgreSQL and runtime service

HTTP/worker activation stays disabled until the reviewed generation fence exists. Device-set changes must bump an authoritative generation (active membership/key/owner changes, not metadata/pending login/no-op). An outbox must durably bind original operation/prior/bytes/generation/digest. Worker ordering is global writer serialization, account lock, device snapshot; after a cross-store crash, reconcile the original receipt even if the device generation changed, marking historical/current=false rather than pretending an AKD commit can be removed.

Directory-enabled proof/admission/activation/message gates must cover every relevant account. Authoritative database write barriers must check generation/current set themselves, not treat a caller-set marker as authority. Old/raw device-first DML can deadlock against account-first paths; PostgreSQL rollback and bounded full-transaction retry are required. Independent account-root/VRF/witness pins are never supplied by accepting the publication response. Runtime VRF/witness ownership and proof serving are separate work; test-only hardcoded VRF is not installed as a runtime default.

## Evidence

Actual native profile/root/device endorsement feeds the real SQLCipher AKD Writer and detached consistency/inclusion verification. Other controls cover generic-sign rejection, missing authority, storage rollback, retry/reopen/self-pin quarantine, valid attacker-root substitution against authenticated-device snapshot, more-than-one active device, root replacement, preexisting/managed labels, concurrent initial intents and real process aborts before/after commit. Execution results are recorded in companion logs/results; specifications and static review do not substitute for those results.

The first cold `cargo check` log retains an actual MutexGuard coercion compile error; it was corrected with explicit dereference. The first test-build log retains fixture VrfError conversion errors, corrected with explicit error mapping. The isolated target builds with Cargo jobs1 and offline locked dependencies. No execution credentials or fixture private profiles are committed.

Final ordinary default-thread regression: 57 passed,0 failed,2 ignored,exit0. The bounded RED mutation omitting authenticated snapshot validation produced the expected assertion failure for an internally valid attacker-root packet; the exact source was restored before final regression. No new heavy tests/builds were started after the root requested the Android compilation/probe window.
