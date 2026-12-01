"""Verify the reviewer and build receipts under the release operator's external trust policy."""
from datetime import datetime, timezone, date
from hashlib import file_digest, sha256
from pathlib import Path
import json
import subprocess
import sys
import tempfile

FRAMEWORK = Path(__file__).resolve().parents[1] / ".engineering/framework/scripts"


def verify_release(root, matrix, platform, profile, candidate, bundle, policy_path):
    if bundle is None or policy_path is None:
        raise ValueError("Supply the candidate bundle and the release operator's trusted signing policy")
    raw_policy = policy_path.read_bytes()
    pin = subprocess.run(["bash","scripts/engineering-pin.sh"], cwd=FRAMEWORK.parents[2],
                         capture_output=True, text=True)
    if pin.returncode or json.loads(raw_policy)["framework_commit"] != pin.stdout.strip():
        raise ValueError("Framework differs from the release operator's trusted revision")
    sys.path.insert(0, str(FRAMEWORK))
    from library import confined, parse_json
    from waiver import verify_document

    with bundle.open("rb") as stream:
        if bundle.stat().st_size == 0 or file_digest(stream, "sha256").hexdigest() != candidate:
            raise ValueError("Candidate bundle digest differs")
    rule = parse_json(raw_policy)["platforms"][platform][profile]
    if date.fromisoformat(rule["expires"]) <= datetime.now(timezone.utc).date():
        raise ValueError("Trusted policy expired")
    if rule["build_key"] == rule["audit_key"]:
        raise ValueError("An independent audit key is required")
    checks = matrix["platforms"][platform]["profiles"][profile]["checks"]

    def signed(check, key, namespace):
        path = confined(root, checks[check]["artifact"])
        signature = confined(root, checks[check]["artifact"] + ".sig")
        raw = path.read_bytes()
        if sha256(raw).hexdigest() != checks[check]["sha256"]:
            raise ValueError(f"{check}: evidence digest differs")
        with tempfile.TemporaryDirectory() as temp:
            fixed = Path(temp) / "statement.json"
            fixed.write_bytes(raw)
            record = verify_document(fixed, signature, rule[key], namespace)
        if (record.get("candidate_sha256"), record.get("platform"), record.get("profile")) != (
                candidate, platform, profile):
            raise ValueError(f"{check}: signature is for a different candidate, platform or profile")
        # Commitments below are compared to the same signed JSON returned by verify_document.
        return record

    build = signed("signed-build", "build_key", "securemesh-profile-build-v1")
    if (build.get("platform_signature_verified") is not True or not rule["distribution_identity"]
            or build.get("distribution_identity") != rule["distribution_identity"]):
        raise ValueError("Distribution signing identity has not been verified")
    audit = signed("independent-review", "audit_key", "securemesh-profile-audit-v1")
    covered = {key: value["sha256"] for key, value in checks.items() if key != "independent-review"}
    if (audit.get("decision") != "PASS" or audit.get("evidence_sha256") != covered
            or audit.get("spec_sha256") != rule["spec_sha256"] or matrix["spec_sha256"] != rule["spec_sha256"]):
        raise ValueError("Independent audit does not approve the criteria and current evidence")
    report = confined(root, audit["audit_report"]).read_bytes()
    if not report.strip() or sha256(report).hexdigest() != audit.get("audit_report_sha256"):
        raise ValueError("Independent audit report missing or changed")
