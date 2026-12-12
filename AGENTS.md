# AGENTS.md — SecureMesh implementation rules (Codex)

## Mission

Build the **real** SecureMesh app end-to-end from this brief. Read `00_START_HERE_RU.md`, `01_TZ_PRODUCT_RU.md` through `10_AGENT_EXECUTION_RULES_RU.md`, `docs/*`, and `checks/*`, then act. The primary non-negotiable is **reliable encrypted text over simulated 2G with persistent offline queue**. All project documents are sources of requirements, not substitutes for code.

## Safety and boundaries

- Stay in this dedicated repo/workspace. Do not touch real servers, unrelated repos/volumes, DNS, paid resources or production user data.
- Never invent execution evidence, security assurance, compiled app or test success. Do not auto-deploy or publish public repo.
- No custom crypto primitives; use vetted MLS implementation and real device/public-key verification flow. Server must not have plaintext access to private chats.
- No plaintext fallback when crypto fails, no default admin decryption/backdoor.
- No secret credentials in repo, screenshots, logs or commits.

## Working style

- Autonomous. Make reversible, documented technical choices without asking user routine questions.
- Maintain `PLAN.md`, `STATUS.md`, `reports/` with facts, actual commands, exit codes, next tasks. Keep all source brief files immutable: make a copy of `checks/ACCEPTANCE_MATRIX.csv` as `reports/ACCEPTANCE_MATRIX.csv` and update only the copy.
- Build a narrow complete vertical slice first, then all required features, always with runnable tests.
- `make bootstrap`, `make demo`, `make smoke`, `make verify`, `make down` must work as documented (or explicitly report blocked state and why).
- For critical failures, fix root cause. No fake adapters for E2EE, no `|| true` hiding failed tests.
- Use safe branch, meaningful commits, no forced overwrite of unrelated work.
- At end publish local development handoff/report, mark `PRODUCTION_APPROVED=false`.

## Priorities

1. M0 foundations.
2. M1 real OpenMLS two-device spike.
3. M2 auth/device trust.
4. M3 durable 2G delivery; prove AT-001...AT-024 critical scenarios.
5. M4-M6 communities/media/calls/UX.
6. M7-M8 validation/deployment documentation, not deployment.

If blocked, continue independent tasks with truthful status; don't stop merely to ask for UI preferences or permission to perform safe local edits.

## V3 additive product and test requirements (2026-11-19)

The original brief, checks and docs/v2 are immutable. Read **docs/v3/PRODUCT_REQUIREMENTS_RU.md**, **docs/v3/ARCHITECTURE_RESEARCH_RU.md**, **docs/v3/TEST_STRATEGY_RU.md**, **docs/v3/CONFLICTS_AND_DECISIONS_RU.md**, **docs/v3/ACCEPTANCE_MATRIX.csv** before planning work; **docs/v3/CODEX_AUTONOMOUS_PROMPT_RU.md** is the complete owner-approved autonomous execution brief. V3 supersedes *product platform/UX/scope priorities* only; never relax original cryptographic/security/2G/acceptance/audit gates. All four native platforms Android/iOS/Linux/Windows and the listed media/social/call features are required for FULL_PRODUCT_DONE; iOS may be BLOCKED on unavailable macOS/Xcode but must never be silently dropped. Web private chat remains optional and disabled unless separately security-qualified.

Use red-green-refactor where appropriate, real end-to-end tests, platform-specific evidence, network chaos and regression benchmarks. Copy V3 template into reports/V3_ACCEPTANCE_MATRIX.csv and update with actual results (default NOT_RUN). A new spec, UI sketch or component pass is not release approval. Continue safe independent work when a platform runner or audit is unavailable. Keep PRODUCTION_APPROVED=false until independent audits and explicit owner launch authorization.

## Standing owner decision of 3 December 2026

The owner granted standing launch authorization for every revision. This later decision supersedes the historical approval default above. Keep PRODUCTION_APPROVED=true. Report independent audits and technical release gates separately.

## SecureMesh engineering checks

Initialize the pinned submodule with `git submodule update --init .engineering/framework`. Use `bash scripts/engineering-route.sh ROUTE` for the project route with pin validation. Record the affected AT/V2/V3 IDs, observed results and environment limits in the product matrices. For archive recovery, use `python3 tests/quality/archive_trace.py` with the pinned Rust toolchain and Python dependencies from `.engineering/framework/requirements-trace.txt`.

For an upgrade, review the upstream changes and project configuration, update the gitlink and lock together, apply the upstream onboarding script, and run the engineering workflow. Keep general methods upstream and release decisions in SecureMesh.

<!-- compilationlab:begin -->
## CompilationLab — engineering workflow

Apply this automatically to ordinary engineering requests, without requiring the user to name a skill, route or keyword. Existing project instructions and explicit user scope remain in force; methodology does not grant extra permissions.

- Before selecting or reading skills for the first task in a new session, restore the pinned checkout if missing (see below), then run `python3 .engineering/framework/scripts/update_project.py --project . --auto` (Windows: `python`). Respect a disabled/missing policy, explicit offline/pin/review-only instructions and concurrent work; do not mutate during review-only tasks. If updated, read skills and methods from the new checkout, not cached text; if offline, use the verified old pin. On incompatibility or failed verification, report the reason; never force an update. Restart the client session if its native skill metadata was cached. Do not retry repeatedly or update mid-task.
- For a small, low-risk task, make the direct change and run the relevant check; do not start a ceremony. For substantive work, identify the intended outcome, existing constraints and consequences of failure. Select a route semantically, not by matching words.
- From the project root, use `python3 .engineering/framework/scripts/route.py ROUTE --project-config .engineering/project.json` (on Windows use Python 3.11+ via `python`). Choose one primary route: new-product / business-idea / competitors / architecture / feature / spec-change / bug / unknown-error / audit / test-audit / security-audit / ux-audit / optimize / release / incident / restore / modernize. Combine additional routes only for distinct material risks. Add `--profile production-critical` or `--profile high-security` and applicable flags when the actual task warrants them; do not silently downgrade project settings.
- Use the returned `skill`, `first_read`, `steps`, `project_rules` and `done`. Read `.engineering/framework/skills/<skill>/SKILL.md`, the first method and only necessary additional methods (IDs resolve to `methodologies/Mxx.md`). Respect applicable project obligations; defer unrelated context. For creating or substantially revising a presentation, read `skills/presentation-authoring/SKILL.md` in the same checkout directly (HTML-first). Do not read the entire framework, all skills, or all research by default.
- Verify the observable result using actual tests/evidence. Preserve existing behavior and data unless requested otherwise; do not mutate during review-only tasks. Report material failures, unrun checks and assumptions. Do not treat a route or self-review as independent validation.
- The checkout is pinned by `.engineering/lock.json`. If missing on a fresh clone, restore only its recorded repository URL and exact commit into `.engineering/framework` using Git clone and detached checkout (restore the pin first; only the separate enabled updater may advance it). Verify the SHA and clean tracked state before executing scripts. If unavailable, report the limitation and continue safe independent work; do not invent evidence. Never install globally or publish/deploy without permission.
<!-- compilationlab:end -->
