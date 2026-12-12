"""Regression controls for the read-only P0 projection."""
import csv
import json
import shutil
import sys
import tempfile
import unittest
from pathlib import Path

sys.dont_write_bytecode = True
ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "tools"))
import p0_inventory as projection


class P0Report(unittest.TestCase):
    def setUp(self):
        # Copy only the report's dependencies. All receipt mutations stay local.
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.root = Path(temporary.name)
        report = json.loads((ROOT / projection.OUTPUT).read_text())
        paths = {"AGENTS.md", *report["source_sha256"], *report["evidence_sha256"]}
        for area in report["areas"].values():
            paths.update(area["entry_points"])
        for path in sorted(paths):
            dest = self.root / path
            if (ROOT / path).is_dir():
                dest.mkdir(parents=True, exist_ok=True)
            else:
                dest.parent.mkdir(parents=True, exist_ok=True)
                shutil.copyfile(ROOT / path, dest)

    def test_owner_scope_and_separate_historical_outcomes(self):
        report = projection.generate(self.root)
        self.assertEqual(len(report["criteria"]), 139)
        self.assertNotIn("NET-10", report["requirements"])
        self.assertIn("V3-42", report["requirements"]["PL-02"]["related_criteria"])
        self.assertIn("NET-T24", report["requirements"]["NET-13"]["related_criteria"])
        self.assertNotIn("recorded_status", report["requirements"]["MD-06"])
        profiles = report["criteria"]["SEC-14"]["platform_profile_results"]
        self.assertEqual(set(profiles), {f"{p}/maximum" for p in ("android", "ios", "linux", "windows")})

    def test_historical_receipt_swap_changes_view_and_missing_file_fails(self):
        report = projection.generate(self.root)
        path = self.root / report["criteria"]["AT-001"]["evidence_path"]
        old_digests = report["evidence_sha256"]
        path.write_text("changed bytes")
        self.assertNotEqual(projection.generate(self.root)["evidence_sha256"], old_digests)
        path.unlink()
        with self.assertRaisesRegex(ValueError, "AT-001"):
            projection.generate(self.root)

    def test_unknown_new_p0_requires_an_explicit_link(self):
        with (self.root / projection.PRODUCT).open("a") as doc:
            doc.write("\n- PL-07 [P0] new gate\n")
        with self.assertRaisesRegex(KeyError, "PL-07"):
            projection.generate(self.root)

    def test_register_result_is_never_promoted_by_component_presence(self):
        path = self.root / "reports/V3_ACCEPTANCE_MATRIX.csv"
        with path.open(newline="") as stream:
            reader = csv.DictReader(stream)
            fields, rows = reader.fieldnames, list(reader)
        row = next(item for item in rows if item["ID"] == "V3-13")
        row.update(Status="FAIL", Notes="candidate mismatch")
        with path.open("w", newline="") as stream:
            writer = csv.DictWriter(stream, fieldnames=fields)
            writer.writeheader()
            writer.writerows(rows)
        entry = projection.generate(self.root)["criteria"]["V3-13"]
        self.assertEqual(entry["recorded_status"], "FAIL")
        self.assertEqual(entry["notes"], "candidate mismatch")


if __name__ == "__main__":
    unittest.main()
