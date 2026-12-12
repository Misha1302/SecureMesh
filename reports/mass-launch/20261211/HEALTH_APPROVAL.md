# Liveness is not launch approval

Baseline e736a38 API returned `productionApproved: true` unconditionally from `/health/live`, including when the environment explicitly said false. Current user instructions require false until independent audits and owner launch authorization; neither process liveness nor a caller-controlled environment flag supplies those approvals.

The local candidate now reports false. The isolated HTTPS API regression also sets the environment flag true and asserts that it cannot turn liveness into authorization. `health-approval-integration-retry.log`: exit 0. Existing production-image/readiness contracts were updated to expect false; those full image scenarios have not yet been rerun on this patch. Locked restore and API build: exit 0, no warnings. Initial unsupported build flag and missing generated protobuf fixture failures are retained; they are not passing evidence.

No production service or public deployment was accessed. `PRODUCTION_APPROVED=false`.
