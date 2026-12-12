# Mass-launch baseline — 11 December 2026

`PRODUCTION_APPROVED=false`. `PUBLIC_LAUNCH_READY=false`.
This dossier records the start of a new local qualification cycle, not a released product.

## Candidate and preservation

The starting candidate is `d5f89787b63055036c0d47c3ddf757e8188b5f89`, PR #15,
`integration/securemesh-20261203`. GitHub readback on 11 December returned that exact SHA.
The original checkout remains at `30f56477da63a90eb7168e4bbbfe95ff1dc42834` with a modified
Flutter analyzer file and untracked Windows generated files/nested worktree. It was not reset.
The existing cycle and three `mass-launch/{network,security,ui}` worktrees were clean at d5f8978.
No commits for a prior mass-launch cycle were found. New work uses isolated worktrees.

Open PR chain, head to base:

| PR | Head | Base |
|---|---|---|
| 15 | integration/securemesh-20261203 | fix/registration-existing-account |
| 14 | fix/registration-existing-account | deploy/nodata-production-candidate |
| 13 | deploy/nodata-production-candidate | ux/native-messenger |
| 10 | ux/native-messenger | quality/device-and-acceptance |
| 9 | quality/device-and-acceptance | quality/compilationlab-onboarding |
| 8 | quality/compilationlab-onboarding | quality/endpoint-security-profiles |
| 7 | quality/endpoint-security-profiles | quality/product-evidence-20261130 |
| 6 | quality/product-evidence-20261130 | integration/securemesh-product-20261128 |
| 5 | integration/securemesh-product-20261128 | modernization-integration |
| 3 | modernization-integration | main |

`origin/main` contains owner commits `84cdbf9` and `1250975` absent by ancestry from
this candidate. Their defense-in-depth and PQC-first content is already synchronized by
`a37edb2`. Comparing PRODUCT_REQUIREMENTS_RU.md shows only NET-T registration wording.
No source specification was edited or requirement merge manufactured in this task.

## Existing failure and repeated gates

[Linux CI job 145719401054](https://github.com/Misha1302/SecureMesh/actions/runs/47532428604/job/145719401054)
ended with `Verification failed: 3 check groups failed`, `make verify` exit 2.
The three failures are AT completion (14 required criteria open), V2 (17 functional
criteria open), and V3 full (71 open). Other PR #15 jobs passed, including six netem
trials, platform builds, browser/Safari and Android/Linux interoperability. This is
historical CI evidence, not execution of those applications in this new cycle.

[GATES.json](GATES.json) retains actual new local command argv, exit codes, stdout,
stderr, baseline SHA and hashes of canonical inputs. All product/launch flags are false.
The inventory command passes; full acceptance commands fail honestly. `--check`
repeats the existing commands and rejects changed inputs, altered failure output or
promoted launch flags. It is not a replacement for `make verify`, independent audit,
physical qualification or signed-binary verification. A successful dossier check means
only that the retained incomplete snapshot is consistent.

The V2 raw output reports historical `PRODUCTION_APPROVED=true` from the baseline
site metadata. The current explicit owner instruction takes precedence: **false**.
The retained raw receipt is not rewritten to hide the conflict. Source authority and
technical release qualification remain separate.

## Requirement preservation audit and limits

The existing `tools/check_requirements.py` checks exact canonical definitions for
40 AT, 20 V2, 44 V3 plus 37 PQ/NET addenda, and 22 SEC criteria. This cycle repeated
that check successfully. All docs/checks files, original numbered briefs, PLAN,
AGENTS, canonical matrices, script/tool implementations and site status are hash-bound
in the snapshot. Documentation headings and the existing P0 inventory were inspected;
this is source coverage and identity checking, not proof every feature is implemented.

Requirements remain cumulative: four native platforms; passkey/device-trust and
independent recovery; MLS groups; private media and calls; public social/moderation;
2G durability; physical BLE/Wi-Fi and multihop DTN; Tor; offline first contact;
anti-impersonation/KT; PQC-first authentication and migration; operations, supply
chain and independent audits. No unknown or unavailable platform is silently omitted.
SMS remains P2. NET-T01–24 and PQ-01–13 remain mandatory at their existing stages.
Private web needs separate qualification or an enforced disabled profile.

The 11 December owner prompt adds detailed UX comparisons, distribution/store/legal,
marketing-claims and launch-operation deliverables. These must be tracked alongside
existing IDs and sections; the older matrix inventory cannot attest those new
non-ID deliverables. G1/G5/G6/G7/G8 therefore remain unproven even if a future legacy
matrix becomes green. The owner prompt is external and immutable; this dossier does
not copy it into a replacement specification.

## Resume commands

Run from the integrated candidate after reviewing changes:

```sh
python3 tools/launch_dossier.py --write reports/mass-launch/20261211/GATES.json
python3 tools/launch_dossier.py --check reports/mass-launch/20261211/GATES.json
python3 tests/quality/launch_dossier.py
```

A refreshed snapshot must accompany changed source or requirement/gate bytes.
The checker records tracked non-report file hashes, dirty status, visible untracked
paths and gitlinks. Commit source changes before writing the snapshot; committing
previously dirty source afterwards correctly changes the recorded source state.
`consistency_is_qualification=false` explicitly prevents interpreting metadata
consistency as application or release qualification. Its baseline is
an ancestor of HEAD because committing the receipt creates a later commit; it does
not certify later application changes. Execute the full documented bootstrap/demo/
smoke/verify/down lifecycle separately in an isolated runtime and retain that SHA,
build hashes and results before claiming G0/G4. Do not stop or reuse unrelated services.

See [TASK_GRAPH.md](TASK_GRAPH.md) for dependencies and [CHECKS.txt](CHECKS.txt) for
this tool's test receipt. No deployment, store submission, paid action or external
audit was performed by this dossier task.
