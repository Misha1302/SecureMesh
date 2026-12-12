# Persisted reaction retry after remote deletion

Peer /root/security reproduced a valid exact reaction_queue retry rejecting after the target author deletes its source. Existing ciphertext remains queued; this was API idempotence failure, not loss of the durable outbox. Independent agent red run exit101 is preserved in reaction-retry-red.log. This is agent peer review, not external audit.

The queue now compares an existing own event and returns its immutable envelope before new-action target checks. Altered target/emoji still reject; a new action against deleted source still rejects. Regression uses real two-device MLS, source and remote delete, exact retry, changed target/emoji, new ID rejection, then SQLCipher reopen and byte-identical envelope/outbox checks. cargo test --test reaction_retry_review exit0 (1passed); log reaction-retry-green.log.

PRODUCTION_APPROVED=false. Dependency caveat: this isolated compile uses the original branch lock; root patched-lock integration must rebuild.
