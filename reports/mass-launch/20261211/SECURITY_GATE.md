# Private release qualification gate: 11 December 2026

Baseline: `d5f89787b63055036c0d47c3ddf757e8188b5f89`.
Branch: `security/mass-launch-qualification-20261211`.
Scope: release evidence validation only; no crypto, queue, UI, deployment, or signing changes.

The existing `tools/check_profile_release.py` required endpoint SEC evidence but omitted mandatory PQ-01–13 and NET-T01–24. It now requires all 37 criteria for every supported private platform/profile, including Standard and PWA Standard. Unsupported PWA High/Maximum remain unsupported. Missing evidence is HOLD. Laboratory and unsigned development builds remain possible; this tool does not authorize distribution or enforce a runtime send restriction.

Each added check still requires a PASS record, exact signed-bundle SHA-256, nonempty confined artifact and matching digest. Its JSON artifact must additionally bind `schema=securemesh-release-requirement-v1`, `check` (the requirement ID), `status=PASS`, `scope=release-qualification`, `candidate_sha256`, `source_revision`, `platform`, and `profile`. The profile record supplies the full 40-character Git `source_revision`; it must match the receipt. Extra fields can carry the actual methods, observations, raw evidence and limitations. Laboratory receipts and other platform/profile/revision receipts are rejected.

This structural validation does not establish that observations are true or sufficient. The existing external signing-policy verification remains mandatory: the platform-signed actual bundle must match its digest, and an independent reviewer signature must commit to all evidence hashes and the independent report. No real audit, physical qualification, PQ implementation, or new acceptance PASS is claimed here. The current matrix remains on HOLD.

## Executed checks

All commands ran in the isolated worktree. No external production operations occurred.

| Command | Exit | Observation |
| --- | --- | --- |
| `git submodule update --init .engineering/framework` | 0 | Exact pinned checkout restored |
| `git -C .engineering/framework rev-parse HEAD` | 0 | `8bc9481bd1d63867081fab53b7a31eb94dfbbc1c`; tracked state clean |
| `python3 .engineering/framework/scripts/update_project.py --project . --auto` | 0 | Policy disabled; pin unchanged |
| `python3 .engineering/framework/scripts/route.py release --project-config .engineering/project.json` | 0 | Release route, production-critical/high-security profiles preserved |
| `python3 tests/quality/profile_release.py` before implementation | 1 | New coverage test failed for all 13 supported platform/profile combinations, demonstrating missing PQ/NET checks |
| `python3 tests/quality/profile_release.py` after implementation | 0 | 9 tests; missing requirements, malformed/lab receipts, wrong bindings, tampered evidence and positive synthetic controls |
| `python3 tests/quality/requirements_inventory.py` | 0 | 13 tests |
| `python3 tests/quality/profile_signatures.py` | 0 | 3 signature-policy tests |
| `python3 tests/quality/waiver_provenance.py` | 2 | Invocation error: missing checkout/revision arguments; no build/test executed. This unrelated build trial was not used as evidence |
| `python3 tools/check_profile_release.py linux standard aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa` | 1 | Expected HOLD: candidate identity missing/mismatched |

`crypto-advisories.json` records primary-source inspection and explicitly unreviewed sources/errata. This is AI-assisted triage, not independent cryptographic review. No claims that named ECC algorithms are practically broken are supported by the checked disclosures.

Remaining: full-stack PQ authenticated profile, migration, independent interoperability, physical NET tests, measured TLS and endpoint chains, external crypto/mobile/infra/DTN/web audits, and actual signed candidate qualification. Update PLAN/STATUS and acceptance references in the integration checkout; do not mark PQ or NET criteria PASS from these validator tests.

PRODUCTION_APPROVED=false
PUBLIC_LAUNCH_READY=false
SECURITY_QUALIFIED=false
