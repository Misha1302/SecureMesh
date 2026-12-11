# Retryable roster writer contention

During root full verify, --reconcile-contention failed with ROSTER_HANDOFF_REQUIRED. A clean-candidate rerun on isolated port35229/disposable DB passed before this patch (root log contention-clean-candidate.log with exact binary hashes). The original transient failure cannot be conclusively attributed because the C ABI intentionally hides its underlying authorization error.

A concrete bug was then reproduced deterministically: a valid pending roster handoff encountering another SQLCipher writer returned0 (authorization failure), while the standard message handoff returns-1 for the same retryable lock. NativeDelivery propagated this as a failed sync on its next tick. Native test red log roster-busy-red.log exit101 proves the misclassification, with callback never entered.

Fix shares existing busy classification between standard and roster handoffs. Mutex WouldBlock or SQLite BUSY/LOCKED returns-1; all invalid/changed/revoked transitions remain0. Dart postpones only ProfileWriterBusy, preserving the exact pending control and not writing roster_saved/rejected. If a callback already ran, NativeWriteHandoff still returns TransportHandoffUncertain, never a falsely safe retry.

Validation: directory_bootstrap +dispatch_snapshot24 tests PASS with default test concurrency, then24PASS serial. Both actual SQLCipher second-writer and same-profile mutex contention assert-1 and zero additional callback invocations. Existing wrong payload, enrollment, revoked target and failed callback denials remain tested. First broad concurrent attempt hit an unrelated existing direct with_directory_profile unwrap WouldBlock in past_epoch_recovery_quarantines_only_the_current_admission; rerun passed, so that transient is not claimed eliminated. Flutter scheduling4tests PASS, analyzer clean. Flutter test double covers scheduling only; native tests use real MLS/SQLCipher. Build uses isolated branch lock; root patched-lock integration must rebuild.

PRODUCTION_APPROVED=false. This narrows a demonstrated retry classification defect; it does not prove that every possible cause of the original full-verify failure is fixed.
