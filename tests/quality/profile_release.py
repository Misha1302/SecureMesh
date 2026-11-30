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

    @staticmethod
    def video_evidence(candidate, profile):
        return dict(candidate_sha256=candidate, profile=profile, private_video_policy="qualified-opt-in", environment="physical-android",
                    screen_protection="enabled", device_model="fixture", os_build="fixture",
                    fixture="moving test card", reviewer="test operator",
                    observations={k: "PASS" for k in (*gate.VIDEO_OBSERVATIONS, "default-record-denied", "default-open-denied", "export-denied")})

    def test_maximum_defaults_to_text_only_and_optional_video_requires_both_paths(self):
        candidate = "d" * 64
        report = self.video_evidence(candidate, "maximum")
        report["private_video_policy"] = "text-only"
        report["observations"] = {key: "PASS" for key in
                                  ("default-record-denied", "default-open-denied", "export-denied")}
        def accepted():
            return gate.physical_video_verified(json.dumps(report).encode(), candidate, "maximum")
        self.assertTrue(accepted())
        del report["observations"]["default-open-denied"]
        self.assertFalse(accepted())
        report["observations"]["default-open-denied"] = "PASS"
        report["private_video_policy"] = "qualified-opt-in"
        self.assertFalse(accepted())
        report["observations"].update({key: "PASS" for key in gate.VIDEO_OBSERVATIONS})
        self.assertTrue(accepted())
        del report["private_video_policy"]
        self.assertFalse(accepted())

    def test_physical_video_evidence_required_for_every_android_profile(self):
        matrix = json.loads(gate.MATRIX.read_text())
        candidate = "c" * 64
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            path = root / "device.json"
            for profile in gate.PROFILES:
                with self.subTest(profile=profile):
                    record = matrix["platforms"]["android"]["profiles"][profile]
                    record["candidate_sha256"] = candidate
                    check = dict(status="PASS", candidate_sha256=candidate)
                    def pending():
                        return gate.assess(matrix, root, "android", profile, candidate)
                    self.assertIn(gate.PHYSICAL_VIDEO, pending())
                    record["checks"][gate.PHYSICAL_VIDEO] = check
                    self.assertIn(gate.PHYSICAL_VIDEO, pending())
                    check["artifact"] = ""
                    self.assertIn(gate.PHYSICAL_VIDEO, pending())
                    check["artifact"] = path.name
                    for changes in ({"environment": "emulator"}, {"candidate_sha256": "b" * 64},
                                    {"profile": "another"}, {"observations": {"motion": "PASS"}}, {}):
                        path.write_text(json.dumps(self.video_evidence(candidate, profile) | changes))
                        check["sha256"] = hashlib.sha256(path.read_bytes()).hexdigest()
                        self.assertEqual(gate.PHYSICAL_VIDEO in pending(), bool(changes))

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
            self.assertEqual(len(required), 26)
            for key in required:
                record["checks"][key] = dict(status="PASS", artifact="sample", candidate_sha256=candidate,
                                             sha256=hashlib.sha256(path.read_bytes()).hexdigest())
            video = root / "device.json"
            video.write_text(json.dumps(self.video_evidence(candidate, "maximum")))
            record["checks"][gate.PHYSICAL_VIDEO].update(artifact=video.name, sha256=hashlib.sha256(video.read_bytes()).hexdigest())
            self.assertFalse(gate.assess(matrix, root, "android", "maximum", candidate))
            del record["checks"]["SEC-14"]
            self.assertEqual(gate.assess(matrix, root, "android", "maximum", candidate), ["SEC-14"])
            self.assertTrue(gate.assess(matrix, root, "android", "maximum", "b" * 64))
            self.assertEqual(gate.assess(matrix, root, "pwa", "maximum", candidate), ["UNSUPPORTED"])
            video.write_bytes(b"changed")
            path.write_bytes(b"changed")
            self.assertEqual(len(gate.assess(matrix, root, "android", "maximum", candidate)), len(required))


if __name__ == "__main__":
    unittest.main()
