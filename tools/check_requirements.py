#!/usr/bin/env python3
"""Check owner requirement identity and scope across the acceptance registers."""
import argparse
import csv
import hashlib
import json
import re
import sys
from pathlib import Path

sys.dont_write_bytecode = True
import check_profile_release as profiles

ROOT = Path(__file__).resolve().parents[1]
SEC_DIR = Path("docs/quality/profiles")
V2_SOURCE = "docs/v2/04_ACCEPTANCE_ROADMAP_RU.md"
REGISTERS = (
    ("AT", "checks/ACCEPTANCE_MATRIX.csv", "reports/ACCEPTANCE_MATRIX.csv",
     ("id", "priority", "scenario", "acceptance"), "a2b43595c026fb5969f0a33399f8f0ed0886cb802a499598fb3d572e9f540a57"),
    ("V2", V2_SOURCE, "reports/V2_ACCEPTANCE_MATRIX.csv",
     ("id", "priority", "scenario"), "6227fcfc37180ab53fc0edec7994a256cb672efce2a4dbd4ae4287dd2a1f7528"),
    ("V3", "docs/v3/ACCEPTANCE_MATRIX.csv", "reports/V3_ACCEPTANCE_MATRIX.csv",
     ("ID", "Stage", "Priority", "Scenario", "Platforms"), "5a1a66369d4543c8bdf8256f273e1d0c503dd134cf29ab5fab0060dd6c7a28cb"),
)
SPEC_SHA = "bcc374c89e9ebd53a5dab40fcae0b68e1179fca16fcc4b85313308fed2a2bf51"
SEC_TABLE_SHA = "1d4256ac70baa6854cd89c0b70a02f806bc7d8ce9bd16b54193e6c3ccbafdaad"


def csv_rows(path, fields):
    with path.open(newline="", encoding="utf-8") as file:
        reader = csv.DictReader(file, strict=True)
        headers = reader.fieldnames or []
        if len(set(headers)) != len(headers) or not set(fields).issubset(headers):
            raise ValueError(f"{path.name}: missing or duplicate column")
        result = []
        for row in reader:
            if None in row or None in row.values():
                raise ValueError(f"{path.name}:{reader.line_num}: incorrect number of columns")
            result.append(tuple(row[f] for f in fields))
        return result


def compare_rows(source, working, fields):
    errors = []
    actual = {}
    for row in working:
        if row[0] in actual:
            errors.append(f"{row[0]}: duplicate ID")
        actual[row[0]] = row
    expected = {row[0] for row in source}
    for key in sorted(actual.keys() - expected):
        errors.append(f"{key}: unknown ID")
    for row in source:
        key = row[0]
        if key not in actual:
            errors.append(f"{key}: missing ID")
            continue
        for field, a, b in zip(fields[1:], row[1:], actual[key][1:]):
            if a != b:
                errors.append(f"{key}: changed {field}")
    return errors


# Later owner addenda live in their original Markdown tables. Keep the 44-row
# baseline independent and append their exact scenarios to the same working register.
def v3_addenda(root):
    pq = re.findall(r"^\| (PQ-\d+) \| (P\d) \| ([^|]+?) \| [^|]+ \|$",
                    (root / "PLAN.md").read_text(encoding="utf-8"), re.M)
    net = re.findall(r"^\| (NET-T\d+) \| ([^|]+?) \| (P\d) / [^|]+ \|$",
                     (root / "docs/v3/PRODUCT_REQUIREMENTS_RU.md").read_text(encoding="utf-8"), re.M)
    rows = [(key, "PRODUCTION" if key == "PQ-07" else "FULL", priority, scenario, "Per owner scenario")
            for key, priority, scenario in pq]
    rows.extend((key, "FULL", priority, scenario, "Per owner scenario") for key, scenario, priority in net)
    return rows


def sec_lines(path):
    return [line for line in path.read_text(encoding="utf-8").splitlines() if line.startswith("| SEC-")]


def audit(root, security_spec=None):
    errors = []
    # The owner instructions through the V3 addendum are immutable. Engineering
    # routes may be appended after those exact baseline bytes (6091e44).
    owner_prefix = (root / "AGENTS.md").read_bytes()[:3674]
    if hashlib.sha256(owner_prefix).hexdigest() != "6955e4693a9a3ca25974698e22ac61ebe64ec3f26b58bd2bc71cbe47236a854b":
        errors.append("AGENTS: owner instructions differ from baseline")
    for family, origin, working, fields, digest in REGISTERS:
        if family == "V2":
            original = re.findall(r"^- (V2-\d+) \[(P\d+)\]: (.*)$", (root / origin).read_text(), re.M)
        else:
            original = csv_rows(root / origin, fields)
        encoded = json.dumps(sorted(original), ensure_ascii=False, separators=(",", ":")).encode()
        if hashlib.sha256(encoded).hexdigest() != digest:
            errors.append(f"{family}: owner criteria differ from recorded baseline")
        if family == "V3":
            addenda = v3_addenda(root)
            digest = hashlib.sha256(json.dumps(sorted(addenda), ensure_ascii=False, separators=(",", ":")).encode()).hexdigest()
            # Owner addendum: identity/username anti-impersonation NET-T13–NET-T16; all earlier rows preserved.
            if digest != "d195c1c5fba006bc51bd2d56d2b372b112a48351a19caf48aa3bc900baf87ace":
                errors.append("V3: owner addenda differ from recorded baseline")
            original += addenda
        errors.extend(compare_rows(original, csv_rows(root / working, fields), fields))

    lines = sec_lines(root / SEC_DIR / "SEC_CRITERIA_RU.md")
    if hashlib.sha256(("\n".join(lines) + "\n").encode()).hexdigest() != SEC_TABLE_SHA:
        errors.append("SEC: owner criteria differ from specification section 13")
    source_ids = {line.split("|")[1].strip() for line in lines}
    matrix = json.loads((root / SEC_DIR / "RELEASE_MATRIX.json").read_text())
    if matrix["spec_sha256"] != SPEC_SHA:
        errors.append("SEC: release matrix uses a different owner specification")
    if security_spec is not None:
        if hashlib.sha256(security_spec.read_bytes()).hexdigest() != SPEC_SHA or sec_lines(security_spec) != lines:
            errors.append("SEC: supplied owner specification does not match the recorded source")
    for profile in profiles.PROFILES:
        applicable = source_ids.copy()
        if profile == "standard":
            applicable -= {"SEC-13", "SEC-14", "SEC-16"}
        elif profile == "high":
            applicable.discard("SEC-14")
        if applicable != profiles.required_sec(profile):
            errors.append(f"SEC/{profile}: release gate scope differs from recorded requirements")
        for platform in profiles.PLATFORMS:
            checks = matrix["platforms"][platform]["profiles"][profile]["checks"]
            for key in checks:
                if key.startswith("SEC-") and key not in applicable:
                    errors.append(f"{platform}/{profile}/{key}: outside qualification scope")
    return errors


def has_evidence(root, reference):
    # The AT register uses both repository-relative and reports-relative paths.
    relative = Path((reference or "").strip())
    if relative.is_absolute() or ".." in relative.parts:
        return False
    for base in (root, root / "reports"):
        artifact = (base / relative).resolve()
        if (artifact.is_relative_to(root) and ".git" not in artifact.relative_to(root).parts
                and artifact.is_file() and artifact.stat().st_size > 0):
            return True
    return False


def missing_at_evidence(root):
    with (root / "reports/ACCEPTANCE_MATRIX.csv").open(newline="", encoding="utf-8") as file:
        return [f"{row['id']}:INSUFFICIENT_EVIDENCE" for row in csv.DictReader(file)
                if row["priority"] in ("P0", "P1") and row["status"] == "PASS"
                and not has_evidence(root, row["evidence"])]


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--security-spec", type=Path, help="verify the supplied complete owner Markdown by SHA-256")
    args = parser.parse_args()
    try:
        problems = audit(ROOT, args.security_spec) + missing_at_evidence(ROOT)
    except (OSError, KeyError, TypeError, ValueError, csv.Error) as error:
        problems = [str(error)]
    if problems:
        print("Requirements inventory incomplete:", *problems, sep="\n")
        return 1
    print("Requirement definitions agree: AT 40, V2 20, V3 44 + 23 addenda, SEC 22. Product outcomes are checked separately.")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
