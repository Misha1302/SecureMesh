"""Negative controls for the security-profile release gate. Run with python3."""
import hashlib
import json
import sys
import tempfile
import unittest
from pathlib import Path

sys.dont_write_bytecode = True
sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "tools"))
import check_profile_release as gate


class ProfileReleaseTest(unittest.TestCase):
    def test_platforms_are_explicit_and_all_current_decisions_hold(self):
        matrix = json.loads(gate.MATRIX.read_text())
        for platform in gate.PLATFORMS:
            self.assertEqual(set(matrix["platforms"][platform]["profiles"]), set(gate.PROFILES))
            for profile in gate.PROFILES:
                self.assertTrue(gate.assess(matrix, gate.MATRIX.parent, platform, profile, "0" * 64))

    def test_candidate_binding_scope_missing_or_changed_artifacts(self):
        matrix = json.loads(gate.MATRIX.read_text())
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            candidate = "a" * 64
            record = matrix["platforms"]["android"]["profiles"]["maximum"]
            record["candidate_sha256"] = candidate
            path = root / "sample"
            path.write_bytes(b"synthetic test")
            record["qualification"] = "PASS"
            required = gate.assess(matrix, root, "android", "maximum", candidate)
            self.assertEqual(len(required), 25)
            for key in required:
                record["checks"][key] = dict(status="PASS", artifact="sample", candidate_sha256=candidate,
                                             sha256=hashlib.sha256(path.read_bytes()).hexdigest())
            self.assertFalse(gate.assess(matrix, root, "android", "maximum", candidate))
            del record["checks"]["SEC-14"]
            self.assertEqual(gate.assess(matrix, root, "android", "maximum", candidate), ["SEC-14"])
            self.assertTrue(gate.assess(matrix, root, "android", "maximum", "b" * 64))
            self.assertEqual(gate.assess(matrix, root, "pwa", "maximum", candidate), ["UNSUPPORTED"])
            path.write_bytes(b"changed")
            self.assertEqual(len(gate.assess(matrix, root, "android", "maximum", candidate)), len(required))


if __name__ == "__main__":
    unittest.main()
