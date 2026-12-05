"""Negative controls for requirement definition drift. Run with python3."""
import csv
import json
import shutil
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

sys.dont_write_bytecode = True
sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "tools"))
import check_requirements as inventory


class InventoryTest(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)
        files = [p for _, origin, working, _, _ in inventory.REGISTERS for p in (origin, working)]
        files += ["AGENTS.md", "PLAN.md", "docs/v3/PRODUCT_REQUIREMENTS_RU.md", inventory.SEC_DIR / "SEC_CRITERIA_RU.md", inventory.SEC_DIR / "RELEASE_MATRIX.json",
                  "tools/check_requirements.py", "tools/check_profile_release.py", "tools/check_completion.py"]
        for filename in files:
            dest = self.root / filename
            dest.parent.mkdir(parents=True, exist_ok=True)
            shutil.copyfile(inventory.ROOT / filename, dest)

    def test_inventory_and_completion_answer_different_questions(self):
        # Supply the referenced artifacts so this test isolates status gating.
        with (self.root / "reports/ACCEPTANCE_MATRIX.csv").open(newline="") as file:
            for row in csv.DictReader(file):
                if row["status"] == "PASS":
                    target = self.root / row["evidence"]
                    target.parent.mkdir(parents=True, exist_ok=True)
                    target.write_text("Test evidence")
        self.assertEqual(inventory.audit(self.root), [])
        result = self.completion()
        self.assertEqual(result.returncode, 1)
        self.assertIn("P0/P1 tests not PASS", result.stdout)

    def completion(self):
        return subprocess.run([sys.executable, str(self.root / "tools/check_completion.py")],
                              capture_output=True, text=True, check=False)

    def test_owner_instructions_survive_engineering_additions(self):
        path = self.root / "AGENTS.md"
        path.write_bytes(path.read_bytes().replace(b"Never invent", b"Always invent", 1))
        self.assertIn("AGENTS: owner instructions differ from baseline", inventory.audit(self.root))

    def test_recorded_at_pass_requires_a_nonempty_checkout_artifact(self):
        matrix = self.root / "reports/ACCEPTANCE_MATRIX.csv"
        with matrix.open(newline="") as file:
            reader = csv.DictReader(file)
            fields, rows = reader.fieldnames, list(reader)
        evidence = self.root / "reports/evidence"
        evidence.mkdir()
        (evidence / "run.log").write_text("Recorded fixture run")
        (evidence / "empty.log").touch()
        for row in rows:
            row.update(status="PASS", evidence="evidence/run.log")
        for value, expected in (("reports/evidence/run.log", 0), ("", 1),
                                ("evidence/missing.log", 1), ("evidence/empty.log", 1),
                                ("evidence", 1), ("../outside.log", 1)):
            with self.subTest(evidence=value):
                rows[0]["evidence"] = value
                with matrix.open("w", newline="") as file:
                    writer = csv.DictWriter(file, fields)
                    writer.writeheader()
                    writer.writerows(rows)
                result = self.completion()
                self.assertEqual(result.returncode, expected, result.stdout)
                if expected:
                    self.assertIn("AT-001:INSUFFICIENT_EVIDENCE", result.stdout)

    def test_completion_rejects_empty_working_matrix(self):
        path = self.root / "reports/ACCEPTANCE_MATRIX.csv"
        path.write_text(path.read_text().splitlines()[0] + "\n")
        result = self.completion()
        self.assertEqual(result.returncode, 1)
        self.assertIn("AT-001: missing ID", result.stdout)

    def test_duplicate_id_cannot_replace_missing_id(self):
        path = self.root / "reports/V3_ACCEPTANCE_MATRIX.csv"
        path.write_text(path.read_text().replace("V3-02,", "V3-01,", 1))
        issues = inventory.audit(self.root)
        self.assertIn("V3-02: missing ID", issues)
        self.assertIn("V3-01: duplicate ID", issues)

    def test_addendum_cannot_be_removed_from_both_registers(self):
        for name in ("PLAN.md", "reports/V3_ACCEPTANCE_MATRIX.csv"):
            path = self.root / name
            path.write_text("".join(line for line in path.read_text().splitlines(True)
                                    if not line.startswith(("| PQ-03 |", "PQ-03,"))))
        self.assertIn("V3: owner addenda differ from recorded baseline", inventory.audit(self.root))

    def test_first_contact_addendum_cannot_be_removed_from_both_registers(self):
        for name in ("docs/v3/PRODUCT_REQUIREMENTS_RU.md", "reports/V3_ACCEPTANCE_MATRIX.csv"):
            path = self.root / name
            path.write_text("".join(line for line in path.read_text().splitlines(True)
                                    if not line.startswith(("| NET-T12 |", '"NET-T12",'))))
        self.assertIn("V3: owner addenda differ from recorded baseline", inventory.audit(self.root))

    def test_identity_addendum_cannot_be_removed_from_both_registers(self):
        for name in ("docs/v3/PRODUCT_REQUIREMENTS_RU.md", "reports/V3_ACCEPTANCE_MATRIX.csv"):
            path = self.root / name
            path.write_text("".join(line for line in path.read_text().splitlines(True)
                                    if not line.startswith(("| NET-T16 |", '"NET-T16",'))))
        self.assertIn("V3: owner addenda differ from recorded baseline", inventory.audit(self.root))

    def test_hardening_addendum_cannot_be_removed_from_both_registers(self):
        for name in ("docs/v3/PRODUCT_REQUIREMENTS_RU.md", "reports/V3_ACCEPTANCE_MATRIX.csv"):
            path = self.root / name
            path.write_text("".join(line for line in path.read_text().splitlines(True)
                                    if not line.startswith(("| NET-T24 |", '"NET-T24",'))))
        self.assertIn("V3: owner addenda differ from recorded baseline", inventory.audit(self.root))

    def test_crypto_incident_addendum_cannot_be_removed_from_both_registers(self):
        for name in ("PLAN.md", "reports/V3_ACCEPTANCE_MATRIX.csv"):
            path = self.root / name
            path.write_text("".join(line for line in path.read_text().splitlines(True)
                                    if not line.startswith(("| PQ-10 |", '"PQ-10",'))))
        self.assertIn("V3: owner addenda differ from recorded baseline", inventory.audit(self.root))

    def test_lowering_priority_and_rewriting_criteria_are_detected(self):
        for _, _, working, fields, _ in inventory.REGISTERS:
            path = self.root / working
            with path.open(newline="") as file:
                reader = csv.DictReader(file)
                header, rows = reader.fieldnames, list(reader)
            for column in fields[1:]:
                rows[0][column] = "changed"
            with path.open("w", newline="") as file:
                writer = csv.DictWriter(file, header)
                writer.writeheader()
                writer.writerows(rows)
            issues = inventory.audit(self.root)
            for column in fields[1:]:
                self.assertIn(f"{rows[0][fields[0]]}: changed {column}", issues)

    def test_source_and_copy_changed_together_still_drift(self):
        for path in ("docs/v2/04_ACCEPTANCE_ROADMAP_RU.md", "reports/V2_ACCEPTANCE_MATRIX.csv"):
            target = self.root / path
            target.write_text(target.read_text().replace("ordinary account login", "any login"))
        self.assertIn("V2: owner criteria differ from recorded baseline", inventory.audit(self.root))

    def test_secure_profile_criteria_and_required_scope_are_checked(self):
        path = self.root / inventory.SEC_DIR / "SEC_CRITERIA_RU.md"
        path.write_text(path.read_text().replace("| SEC-04 |", "| SEC-99 |"))
        matrix = self.root / inventory.SEC_DIR / "RELEASE_MATRIX.json"
        data = json.loads(matrix.read_text())
        data["platforms"]["android"]["profiles"]["standard"]["checks"]["SEC-14"] = {}
        matrix.write_text(json.dumps(data))
        with patch.object(inventory.profiles, "COMMON", set()):
            issues = inventory.audit(self.root)
        self.assertIn("SEC: owner criteria differ from specification section 13", issues)
        self.assertIn("SEC/maximum: release gate scope differs from recorded requirements", issues)
        self.assertIn("android/standard/SEC-14: outside qualification scope", issues)


if __name__ == "__main__":
    unittest.main()
