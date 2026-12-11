# Local implementation checkpoint — 2026-12-11

This is ongoing development, not release approval. `PRODUCTION_APPROVED=false`.
Original dirty workspace preserved; implementation branch is `mass-launch/integration-20261211` in `.local/mass-launch`.

Executed on the isolated Linux candidate:

- `make bootstrap`: exit 0 after fixing workspace dependency/cache setup. Earlier dependency-fetch and system `/tmp` quota failures remain in raw logs. Tests use workspace `TMPDIR`.
- `make demo`: API started on isolated loopback port 5188; trusted-certificate GET `/health/ready` returned `{"status":"ready"}`. Owned process stopped after this check.
- `make smoke`: initial run exit 2 due to fixed 10-second startup allowance. After bounded, owned-process readiness fix, exit 0: migrations/restart plus real API/PostgreSQL/MLS/HTTPS/WSS durable delivery checks. Nine readiness regression tests passed.
- `cargo test --locked --manifest-path src/crypto_core/Cargo.toml`: exit 0, 81 tests passed, two explicitly ignored (operator snapshot supplied by private_blobs integration; connected Android GATT instrument), 21 test/doc-test groups. This run includes encrypted reactions, before the later runtime profile policy patch. It is not PQ-feature or physical-platform qualification.
- Flutter reaction/draft/timeline integration: exit 0, 26 tests passed. Analyzer before subsequent edit/delete work: exit 0, no issues.
- Real reaction API integration: first attempt used the old CLI and failed `reaction_queue`; after explicit CLI rebuild, exit 0. Four journal events, two text rows; persistent offline reaction, lost ACK/server restart, outsider denial, removal, follow-up text and durable receipt. Binary SHA is recorded in `reactions-api-retry.log`.
- Edit dialog: initial red missing implementation; first green attempt exposed missing test-frame pump; corrected test execution exit 0, two tests passed. Save failure preserves replacement; cancellation/blank/unchanged input does not enqueue.
- Reaction-era GPRS series: exit 0, seeds 7/19/41, 400 messages per seed (1,200 total), no loss/duplicates, p95 10.638/6.969/4.694 seconds against unchanged 15-second gate. This binary predates later changes; see scope below.
- Patched dependencies plus text mutations/runtime policy and PQ laboratory: exit 0, 95 tests passed, four explicitly ignored, 25 groups (`crypto-patched-mutations-pq.log`). Integrated journal-action/runtime/mutation focused rerun: 15 passed (`journal-controls-integrated.log`).
- Separate platform ML-DSA component rerun: exit 0, ML-DSA-44/65/87 signatures cross-verified in both directions between Rust and .NET (`pq-platform-signatures.log`). This does not qualify full MLS interoperability or production PQ.
- Flutter edit/delete controls: 33 focused tests passed and analyzer reports no issues. Native edit/delete API scenario: exit 0, six journal events, restart/idempotent retry, unauthorized edit denial, no deleted-text search exposure (`mutations-api.log`).
- Native GPRS message actions: exit 0, seed 19, five queued actions/texts survive full blackout and a fresh process. Deliberately lost edit ACK, six unique server events, empty final queues, both verified cursors at six, three timeline rows and terminal delete. Recovery 58.37 seconds includes cold process/TLS and deliberate lost ACK; this is a functional result, not a p95 benchmark. See MESSAGE_ACTIONS_TRANSPORT.md and actions-gprs/.
- Full `make verify` is running; no aggregate success asserted. Android debug build is running; no installed-platform result asserted.

Agent-scoped receipts are separate: actual PQ ReInit lab and runtime profile guard tests are in their named reports. Integrated post-merge reruns remain required. Full `make verify`, final `make down`, signed native builds, full acceptance, independent audits and owner launch authorization are not asserted by this checkpoint.

Current limitations include device-scoped reaction counts, no authenticated reaction/mutation history-transfer export, author-device-only text mutations, and unqualified BLE/DTN/physical platforms. Text mutation component and UI tests do not establish all-four-platform product completion. All canonical acceptance gates remain in force.

The completed three-seed GPRS series uses the reaction-era binary SHA recorded in each JSON. It predates the runtime guard, text mutations and dependency remediation and cannot qualify the final candidate. All subsequent source commits are separate from that binary.
