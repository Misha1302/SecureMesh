# Dependency graph for the mass-launch candidate

This is an execution graph, not another acceptance matrix. Status remains in the
canonical AT/V2/V3/SEC registers. All nodes below are OPEN unless their entire stated
result is observed on the integrated candidate. Task names are workstream labels,
not new requirement IDs. Existing historical receipts remain scoped to their SHA.

| Workstream / owner | Existing requirements and owner prompt section | Depends on | Smallest useful result and verification |
|---|---|---|---|
| Baseline / integration | AT-001, V3-33, §1–2, G0 | — | Preserve worktrees; inventory definitions; isolate services; bootstrap/demo/smoke/full verify/down with command exits. Historical failing completion gates remain visible. |
| Crypto / protocol | PQ-01–13, V3-14/33/36–38, NET-T14/15/18/22–24, §5 | Baseline | Current advisory triage, exact provider/algorithm inventory and authenticated minimum profile. Negative downgrade and full native interoperability before claiming PQ security. External crypto audit remains separate. |
| Identity / backend + native | AT-002/003/007/018/019/032, V2-01–07, V3-05–14/32/43, NET-T09–16/21 | Baseline, Crypto | Verified enrollment, current roster/KT at send, revoke, epoch races, account-only recovery boundary; three independent encrypted stores plus malicious directory and crash negatives. |
| Durable transport / network | AT-004/008–017/039/040, V3-27–30/35, NET-T01–08/20 | Baseline, Identity, Crypto | Transport-neutral queue/ACK and direct authenticated text; BLE/Wi-Fi/Tor; DTN relay persistence and independent-route ACK. Three network seeds, loss/dup assertions and physical background trials. |
| Native qualification / platform | AT-035–037, V3-01–04/06/07/26/41/42, NET-T06/17 | Identity, Durable transport | Signed Android/iOS/Linux/Windows installation, secure storage, push and cross-platform E2E; distinguish simulators from physical devices. macOS/Xcode/physical access explicitly blocked where unavailable. |
| Messaging / product | AT-005/025/029/032, V2-08–19, V3-11/16–18/22/34/43, §3–4 | Identity, Durable transport | Complete personal/group interaction states, encrypted attachments, durable search/drafts/actions; actual UI journeys with synthetic accounts and no plaintext server path. |
| Media + calls / native | AT-027/028/030, V3-23–25/35 | Messaging, Native qualification | Real microphone/camera/receiver playback and authenticated TURN calls; failures, retries, media fairness under 2G, endpoint permission denial. |
| Social + abuse / backend | AT-020/026/033, V3-17/19–21/44 | Identity, Messaging | Channel/feed/comments/moderation and public/private separation; ACL negatives, fanout and abuse controls on isolated data. |
| UX + accessibility / product review | AT-031, V3-15/16/31/40, §3 | Messaging, Media + calls, Social + abuse | Two substantive screen alternatives where needed; shipped components, screenshots, RU/EN narrow/desktop layouts, keyboard/a11y and observed usability tasks. |
| Operations / SRE | AT-006/021–024/038, V3-29/31/36/39, NET-T18/19, §7 | Baseline, Crypto, Durable transport | Bounded logs, dependency/SBOM, capacity/SLO, cold restore, migrations and rollback; fresh build/config hashes. No production fault injection. |
| Distribution + claims / release | V3-01–04/32/36–38, NET-T24, §8–9 | Native qualification, Operations, UX + accessibility | Verified signed packages and update paths; store/legal/support and factual claims dossier. Missing credentials/legal decisions remain explicit external actions. |
| Public release / owner + independent auditors | AT/V2/V3 full, SEC profile matrix, PQ-07, NET-T24, §9 G8 | All preceding workstreams | Independent audit findings/retest, exact artifact qualification, current explicit approval and canary rollback/live verification. BLOCKED; all readiness flags false. |

Rows may share requirements because one scenario spans multiple boundaries. No row
claims exclusive ownership of an acceptance ID or turns a component pass into
acceptance. All full canonical criteria, including IDs not explicitly enumerated
above, remain mandatory through the existing completion gates.

Parallel resources: separate worktrees and test namespaces; one integration owner
for shared migrations/Compose. Agents must agree file ownership before edits. After
integration rerun affected tests, then candidate-level gates. Physical, external audit,
signing/store and legal blockers do not stop independent local implementation.
