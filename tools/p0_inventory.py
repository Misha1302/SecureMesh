#!/usr/bin/env python3
"""Materialize the P0 trace for this checkout. Only the original registers award results."""
import argparse
import csv
import hashlib
import json
import re
import sys
from pathlib import Path

sys.dont_write_bytecode = True
import check_profile_release as profiles
import check_requirements as requirements

ROOT = requirements.ROOT
OUTPUT = Path("reports/P0_INVENTORY.json")
PRODUCT = "docs/v3/PRODUCT_REQUIREMENTS_RU.md"
V1 = "01_TZ_PRODUCT_RU.md"
V2 = "docs/v2/01_FEATURE_CATALOG_RU.md"
ROAD = "06_ROADMAP_RU.md"
MODERN = "docs/SECUREMESH_MODERNIZATION_TZ.md"
PASSWORDLESS = "docs/P0_PASSWORDLESS_CONTINUATION_RU.md"
KT = "docs/KEY_TRANSPARENCY_TZ_RU.md"
BACKLOG = "docs/quality/IMPROVEMENT_BACKLOG.md"

# Engineering cross-references, not acceptance equivalences. The scope of each
# owner requirement remains its source paragraph (including subsequent subclauses).
# A gate may exercise several components. An entry point can be a prerequisite
# or a lab implementation; the separate receipt establishes actual coverage.
AREAS = [
    ("account", "src/SecureMesh.Api/Identity.cs apps/client_flutter/lib/account_setup.dart src/SecureMesh.Api/Passkeys.cs",
     "synthetic accounts, real API/PostgreSQL and local verification mail",
     "AT-002 AT-019 V2-01 V3-05 V3-08 V3-09 V3-32 SEC-11 NET-T16"),
    ("device", "src/crypto_core/src/enrollment.rs src/SecureMesh.Api/DeviceTrust.cs apps/client_flutter/lib/linked_roster.dart",
     "independently enrolled clients, pending and revoked device fixtures",
     "AT-003 V2-02 V2-03 V2-07 V3-09 V3-10 V3-11 V3-13 V3-42 SEC-10 NET-T21"),
    ("history", "src/crypto_core/src/history_transfer.rs apps/client_flutter/lib/history_transfer.dart apps/client_flutter/lib/profile_archive.dart",
     "separate eligible sender/receiver histories and user-held recovery secret",
     "V2-04 V2-05 V2-09 V3-08 V3-12 SEC-18"),
    ("directory", "src/key_directory src/crypto_core/src/directory.rs src/SecureMesh.Api/MlsDirectory.cs",
     "independent witness trust and pinned account/device identities",
     "AT-007 V2-06 V3-14 SEC-09 NET-T09 NET-T10 NET-T11 NET-T12 NET-T13 NET-T14 NET-T15 NET-T16 NET-T21"),
    ("vault", "apps/client_flutter/lib/vault_lifecycle.dart src/crypto_core/src/session.rs apps/client_flutter/lib/profile_biometrics.dart",
     "installed candidate, OS-backed storage, lock, restart and restore fixtures",
     "V3-06 V3-07 SEC-01 SEC-02 SEC-03 SEC-04 SEC-05 SEC-06 SEC-08 SEC-13 SEC-14 SEC-15 SEC-16 SEC-20 NET-T17"),
    ("conversation", "src/crypto_core/src/api.rs src/crypto_core/src/roster.rs apps/client_flutter/lib/conversation_timeline.dart",
     "real MLS members with independent storage, including concurrent epoch changes",
     "AT-004 AT-005 AT-024 AT-040 V3-11 V3-18 V3-43 SEC-12"),
    ("delivery", "apps/client_flutter/lib/delivery_client.dart src/crypto_core/src/delivery_receipts.rs src/SecureMesh.Api/Delivery.cs",
     "independent SQLCipher clients, real API and PostgreSQL, isolated network profiles",
     "AT-008 AT-009 AT-010 AT-011 AT-012 AT-013 AT-014 AT-015 AT-016 AT-017 AT-040 V2-08 V3-27 V3-28 V3-29 V3-30 V3-31 V3-35 SEC-17 NET-T05 NET-T08"),
    ("nearby", "apps/client_flutter/lib/nearby_support.dart src/crypto_core/src/nearby.rs",
     "physical peers for radio gates, independent relays for DTN and no WAN for offline cases",
     "NET-T01 NET-T02 NET-T03 NET-T05 NET-T06 NET-T07 NET-T08 NET-T09 NET-T10 NET-T11 NET-T12 NET-T19 NET-T20"),
    ("tor", "apps/client_flutter/lib/transport.dart",
     "qualified embedded Tor transport and separate bridge fixtures",
     "NET-T04"),
    ("pq", "src/crypto_core/src/suite_policy.rs src/crypto_core/src/pq_store_lab.rs src/crypto_core/tests/pq_interop_lab.rs",
     "qualified crypto suite, identity and migration policy across clients; PQ store/interoperability code is laboratory scope",
     "PQ-01 PQ-02 PQ-03 PQ-04 PQ-05 PQ-06 PQ-07 PQ-08 PQ-09 PQ-10 PQ-11 PQ-12 PQ-13"),
    ("community", "apps/client_flutter/lib/public_channels.dart src/SecureMesh.Api/PublicChannels.cs src/SecureMesh.Api/ChannelComments.cs",
     "separate accounts and membership/role changes during active client sessions",
     "AT-018 AT-020 V3-17 V3-19 V3-20 V3-21 V3-44 SEC-21"),
    ("media", "src/crypto_core/src/attachments.rs apps/client_flutter/lib/voice_note.dart apps/client_flutter/lib/video_message.dart",
     "independent devices, cameras, microphones and encrypted blob service",
     "V3-22 V3-23 V3-24 SEC-07"),
    ("calls", "src/crypto_core/src/calls.rs apps/client_flutter/lib/private_call.dart",
     "two media-capable clients and isolated TURN/signaling",
     "V3-25"),
    ("notifications", "apps/client_flutter/lib/android_notifications.dart apps/client_flutter/ios",
     "signed apps with platform push and real background lifecycle",
     "V3-26 V3-41 SEC-06"),
    ("platform", "apps/client_flutter/android apps/client_flutter/ios apps/client_flutter/linux apps/client_flutter/windows",
     "corresponding native runner, installable artifact and physical device where specified",
     "V3-01 V3-02 V3-03 V3-04 V3-34 V3-40 V3-42 SEC-22"),
    ("ux", "apps/client_flutter/lib/account_hub.dart apps/client_flutter/lib/settings_hierarchy.dart apps/client_flutter/lib/onboarding.dart",
     "installed client, representative users and accessibility/input fixtures",
     "V3-15 V3-16 V3-34 V3-40 SEC-22"),
    ("qualification", "Makefile scripts/verify.sh deploy/backups .github/workflows",
     "isolated recovery environment, current dependency database, signed builds or independent auditors as applicable",
     "AT-001 AT-006 AT-021 AT-022 AT-023 AT-038 V2-19 V2-20 V3-33 V3-36 V3-37 V3-39 SEC-19 NET-T18 NET-T22 NET-T24"),
    ("web", "src/browser_crypto site",
     "browser-specific origin, storage, supply-chain and independent review",
     "NET-T23"),
]

# Groups of criteria by requirement, deliberately explicit to catch new owner IDs.
LINKS = {}
def link(ids, criteria):
    for key in ids.split():
        if key in LINKS:
            raise ValueError(f"duplicate mapping for {key}")
        LINKS[key] = criteria.split()


link("PL-01", "V3-01 V3-41 V3-42")
link("PL-02", "V3-02 V3-41 V3-42")
link("PL-03", "V3-03 V3-42")
link("PL-04", "V3-04 V3-42")
link("UX-01", "V3-05 V3-15 V3-40")
link("UX-02", "V3-05 V3-06 V3-07")
link("UX-03", "V3-16 V3-34")
link("UX-04 M01", "AT-004 AT-007 V3-14")
link("UX-05", "V3-15 V3-16 SEC-21")
link("UX-06 A02", "V3-09 V3-10 V3-11 V3-13")
link("UX-07 UX-09", "V3-34 V3-40 SEC-22")
link("AU-01", "V2-01 V3-06 V3-08 SEC-11")
link("AU-02 AU-03", "V3-06 V3-07 SEC-03 SEC-20")
link("AU-04 A01", "AT-002 V3-05 V3-09 SEC-11")
link("AU-05 A04", "V2-05 V3-08 V3-12 SEC-18")
link("AU-06", "V3-32")
link("MD-01", "V2-01 V2-02 V3-09 V3-10")
link("MD-02 MD-03 A03", "V2-03 V3-11 V3-42 V3-43")
link("MD-04", "V2-04 V2-05 V2-09 V3-12")
link("MD-05", "V2-07 V3-13 SEC-10")
link("MD-06", "V2-06 V3-14 SEC-09")
link("FEAT-01 M03", "AT-004 V3-16 V3-34")
link("FEAT-02 M02", "AT-005 V3-18 V3-43")
link("FEAT-03", "V3-17 V3-19 V3-20 V3-21 V3-44")
link("FEAT-04", "V3-22 SEC-07")
link("FEAT-05", "V3-23 V3-24")
link("FEAT-06", "V3-25")
link("FEAT-07", "V3-26 V3-41")
link("FEAT-08", "V3-21 V3-32 SEC-08 SEC-21")
link("M04", "V2-09 SEC-13 SEC-14 SEC-18")
link("M05", "AT-008 AT-009 AT-011 V3-29")
link("NFR3-01", "V3-27 V3-28 V3-29")
link("NFR3-02", "V3-30")
link("NFR3-03", "V3-31 V3-40")
link("NFR3-04", "AT-017 V3-35")
link("NFR3-05", "AT-023 V3-36 SEC-19")
link("NFR3-06", "V3-29 V3-33 V3-34")
link("NFR3-07", "AT-001 AT-038 V3-37")
link("NET-01", "AT-009 NET-T01 NET-T03 NET-T05")
link("NET-02", "NET-T01 NET-T06")
link("NET-03", "NET-T02 NET-T06")
link("NET-04", "NET-T03 NET-T07 NET-T08 NET-T20")
link("NET-05", "NET-T06 NET-T08 NET-T17")
link("NET-06", "NET-T05 NET-T08")
link("NET-07", "NET-T04")
link("NET-08", "NET-T03 NET-T05 NET-T07")
link("NET-09", " ".join(f"NET-T{i:02}" for i in range(1, 25)))
link("NET-11", "NET-T09 NET-T10 NET-T11 NET-T12")
link("NET-12", "NET-T13 NET-T14 NET-T15 NET-T16")
link("NET-12.1 NET-12.2", "NET-T13 NET-T14")
link("NET-12.3", "NET-T15 SEC-09")
link("NET-12.4", "NET-T13 NET-T15 NET-T16")
link("NET-12.5", "NET-T14 NET-T15 SEC-09")
link("NET-13", " ".join(f"NET-T{i:02}" for i in range(17, 25)))
for index in range(1, 7):
    link(f"NET-13.{index}", f"NET-T{16+index}")
link("NET-13.7", "NET-T23 NET-T24")

# Locations of unnumbered sections have local trace IDs only. Select the heading
# or first table cell by text so inserting another row does not shift the link.
SECTIONS = [
    (MODERN, "Добро пожаловать, аккаунт", "V3-05 V3-06 V3-07"),
    (MODERN, "Доверие и восстановление", "V3-10 V3-12 V3-13"),
    (MODERN, "Первый контакт", "AT-007 V3-14 NET-T09"),
    (MODERN, "Очередь и статусы", "AT-008 AT-009 V3-29"),
    (MODERN, "Устройства и настройки", "V3-09 V3-10 V3-13"),
    (MODERN, "Платформы, сайт и обновления", "V3-01 V3-02 V3-03 V3-04 SEC-19 NET-T23"),
    (MODERN, "Нагрузка и безопасность", "V3-29 V3-31 V3-36 V3-37"),
    (PASSWORDLESS, "2. P0:", "AT-002 V3-05 V3-06 V3-07 SEC-11"),
    (PASSWORDLESS, "3. P0:", "V2-01 V3-05 V3-09 V3-13"),
    (PASSWORDLESS, "4. P0:", "V2-04 V2-05 V3-08 V3-12 SEC-18"),
    (KT, "Приёмочные сценарии", "AT-007 V2-06 V3-14 SEC-09 NET-T15"),
    (BACKLOG, "P0. Проверка зависимостей", "AT-023 V3-36"),
    (BACKLOG, "P0. Независимое подтверждение", "V2-06 V3-37 NET-T24"),
    (BACKLOG, "P0. В directed matrix", "V3-01 V3-02 V3-04 V3-42"),
    (requirements.V2_SOURCE, "S0 [P0]", "V3-36 V3-14 AT-016 V3-05"),
    (requirements.V2_SOURCE, "S1 [P0]", "V2-01 V2-02 V2-03 V2-04 V2-05 V2-06 V2-07 V2-09"),
    (ROAD, "M0 —", "AT-001"),
    (ROAD, "M1 —", "AT-004 AT-005 AT-006"),
    (ROAD, "M2 —", "AT-002 AT-003 AT-007"),
    (ROAD, "M3 —", "AT-008 AT-009 AT-010 AT-011 AT-012 AT-013 AT-014 AT-015 AT-016 AT-017"),
    (ROAD, "M4 —", "AT-005 AT-020"),
    (ROAD, "M7 —", "AT-021 AT-022 AT-023 V3-37"),
    (ROAD, "M8 —", "AT-038"),
]

# Earlier unprioritized product IDs provide context to the narrowed V3/AT gates.
# An old optional subclause does not become an additional P0 release gate.
link("FR-A01 FR-A02", "AT-002 AT-019")
link("FR-A03", "V3-05 V3-13 V3-21")
link("FR-A04 FR-A05 FR-M10", "V3-16 NET-T13")
link("FR-A06 FR-M08", "V2-02 V2-03 V3-11")
link("FR-A07", "V3-32 SEC-08")
link("FR-M01", "AT-004 AT-007")
link("FR-M02", "AT-005 V3-18")
link("FR-M03 FR-M04", "V3-16 SEC-22")
link("FR-M05 FR-M06 FR-U04", "AT-008 V3-16 V3-35")
link("FR-M07 NFR-2", "AT-009 AT-010 V3-29")
link("FR-M09 FR-O01 FR-S02", "V3-21 SEC-21")
link("FR-S01 FR-S03", "V3-19 V3-20")
link("FR-S04", "V3-17")
link("FR-S05", "V3-44")
link("FR-F01 FR-F02 FR-F05 FR-F06 FR-F08", "V3-22 SEC-07")
link("FR-F03", "V3-23")
link("FR-F04", "V3-24")
link("FR-F07 FR-U05", "V3-27 V3-35")
link("FR-C01 FR-C02 FR-C03 FR-C04", "V3-25")
link("FR-U01", "V3-01 V3-02 V3-03 V3-04 NET-T23")
link("FR-U02 FR-U07", "V3-16 V3-34")
link("FR-U03 NFR-7", "V3-40 SEC-22")
link("FR-U06 FR-O02", "V3-31")
link("FR-O03 NFR-3", "AT-021")
link("FR-O04 NFR-6", "AT-018 V3-21")
link("FR-O05", "AT-022 V3-39")
link("NFR-1 NFR-9", "AT-006 AT-021 V3-32")
link("NFR-4", "AT-001 V2-19")
link("NFR-5", "AT-024 V3-33 V3-34")
link("NFR-8", "AT-038")
link("NFR-10", "AT-023 V3-36 V3-37")


def generate(root):
    issues = requirements.audit(root)
    if issues:
        raise ValueError("; ".join(issues))

    sources = {}
    def lines(path):
        content = (root / path).read_bytes()
        sources[str(path)] = hashlib.sha256(content).hexdigest()
        return content.decode("utf-8").splitlines()

    areas = {}
    gate_areas = {}
    for area, paths, dependency, ids in AREAS:
        for path in paths.split():
            if not (root / path).exists():
                raise ValueError(f"{area}: missing implementation or qualification path {path}")
        areas[area] = {"entry_points": paths.split(), "dependencies": dependency}
        for key in ids.split():
            gate_areas.setdefault(key, []).append(area)

    evidence_digests = {}
    criteria = {}
    for family, origin, working, _, _ in requirements.REGISTERS:
        lines(origin)
        lines(working)
        with (root / working).open(encoding="utf-8", newline="") as stream:
            for record in csv.DictReader(stream):
                row = {k.lower(): v for k, v in record.items()}
                if row["priority"] != "P0":
                    continue
                key = row["id"]
                source = origin
                if key.startswith("NET-T"):
                    source = PRODUCT
                if key.startswith("PQ-"):
                    source = "PLAN.md"
                # A recorded pass belongs to its historical receipt. No new
                # candidate status is inferred by rendering this view.
                criteria[key] = {
                    "source": source, "register": working, "areas": gate_areas[key],
                    "next_check": row.get("acceptance") or row["scenario"],
                    "recorded_status": row["status"],
                }
                artifact = requirements.evidence_path(root, row.get("evidence"))
                if artifact:
                    relative = str(artifact.relative_to(root))
                    if relative not in evidence_digests:
                        with artifact.open("rb") as stream:
                            evidence_digests[relative] = hashlib.file_digest(stream, "sha256").hexdigest()
                    criteria[key]["evidence_path"] = relative
                elif row["status"] == "PASS":
                    raise ValueError(f"{key}: recorded PASS has no checkout artifact")
                for field in ("evidence", "commit", "environment", "platforms", "command", "notes", "stage"):
                    if row.get(field):
                        criteria[key][field] = row[field]

    lines("PLAN.md")
    sec_dir = str(requirements.SEC_DIR)
    sec_matrix = f"{sec_dir}/RELEASE_MATRIX.json"
    lines(sec_matrix)
    matrix = json.loads((root / sec_matrix).read_text())
    sec_source = f"{sec_dir}/SEC_CRITERIA_RU.md"
    for line in lines(sec_source):
        if not line.startswith("| SEC-"):
            continue
        key, _, acceptance = (s.strip() for s in line.strip("|").split("|"))
        outcomes = {}
        for platform in profiles.PLATFORMS:
            for profile in profiles.PROFILES:
                if key not in profiles.required_sec(profile) or (platform == "pwa" and profile != "standard"):
                    continue
                run = matrix["platforms"][platform]["profiles"][profile]
                receipt = run["checks"].get(key)
                outcomes[f"{platform}/{profile}"] = receipt if receipt else {"status": "NOT_RUN"}
        criteria[key] = {
            "source": sec_source, "register": sec_matrix, "areas": gate_areas[key],
            "next_check": acceptance, "platform_profile_results": outcomes,
        }
    if set(gate_areas) != set(criteria):
        raise ValueError(f"unmatched criterion mappings: {sorted(set(gate_areas) ^ set(criteria))}")

    obligations = {}
    def add(key, path, number, links, scope):
        if key in obligations or not links or not set(links) <= criteria.keys():
            raise ValueError(f"missing, duplicate or unlinked obligation: {key}")
        obligations[key] = {"source": path, "line": number, "related_criteria": links, "scope": scope}

    for path in (V1, V2, PRODUCT):
        in_v2_p0 = False
        for number, line in enumerate(lines(path), start=1):
            if path == PRODUCT:
                match = re.match(r"^- ([A-Z0-9]+-\d+) \[P0(?: [^\]]+)?\]|^  \*\*(NET-\d+\.\d+) —", line)
            elif path == V1:
                match = re.match(r"^- \[((?:NFR|FR)-[A-Z]?\d+)\]", line)
            else:
                if line.startswith("## "):
                    in_v2_p0 = line.startswith("## P0 ")
                match = re.match(r"^- ([A-Z]\d+):", line) if in_v2_p0 else None
            if match:
                key = next(x for x in match.groups() if x)
                add(key, path, number, LINKS[key], "related V1 scope" if path == V1 else "P0")

    if set(LINKS) != set(obligations):
        raise ValueError(f"unmatched requirement mappings: {sorted(set(LINKS) ^ set(obligations))}")
    for path, anchor, references in SECTIONS:
        matches = [(i, s) for i, s in enumerate(lines(path), start=1)
                   if s.lstrip("#| ").startswith(anchor)]
        if len(matches) != 1:
            raise ValueError(f"expected exactly one owner section for {path}: {anchor}")
        add(f"{path}#{anchor}", path, matches[0][0], references.split(), "P0 section")

    return {
        "usage": "Derived from working registers. An area identifies existing code or a prerequisite. "
                 "Consult the complete source section and the governing gate for every claim. "
                 "Recorded results and notes refer to their original runs. Open criteria require "
                 "the full next_check on the specified fixtures; no new run or acceptance is implied. "
                 "Regenerate with python3 tools/p0_inventory.py --write.",
        "source_sha256": sources, "evidence_sha256": evidence_digests, "areas": areas, "criteria": criteria, "requirements": obligations,
    }


def render(report):
    # One line per row keeps code review scoped to changed requirements/receipts.
    sections = []
    for field, value in report.items():
        name = json.dumps(field)
        if field in ("evidence_sha256", "source_sha256"):
            # Keep integrity values self-describing when exported apart from this index.
            value = {path: "sha256:" + digest for path, digest in value.items()}
        if isinstance(value, dict):
            rows = [f"    {json.dumps(key, ensure_ascii=False)}: "
                    f"{json.dumps(row, ensure_ascii=False, sort_keys=True)}" for key, row in sorted(value.items())]
            sections.append(f"  {name}: {{\n" + ",\n".join(rows) + "\n  }")
        else:
            sections.append(f"  {name}: " + json.dumps(value, ensure_ascii=False))
    return "{\n" + ",\n".join(sections) + "\n}\n"


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--write", action="store_true", help="refresh reports/P0_INVENTORY.json")
    args = parser.parse_args()
    output = ROOT / OUTPUT
    expected = render(generate(ROOT))
    if args.write:
        output.write_text(expected, encoding="utf-8")
    elif not output.exists() or output.read_text(encoding="utf-8") != expected:
        print(f"{OUTPUT} is stale; run python3 tools/p0_inventory.py --write", file=sys.stderr)
        return 1
    print(f"{OUTPUT} matches its source registers. No qualification checks were executed.")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
