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

    def test_pq_and_transport_are_mandatory_for_every_private_profile(self):
        expected = {f"PQ-{n:02}" for n in range(1, 14)} | {f"NET-T{n:02}" for n in range(1, 25)}
        matrix = json.loads(gate.MATRIX.read_text())
        candidate = "a" * 64
        for platform in gate.PLATFORMS:
            for profile in gate.PROFILES:
                if platform == "pwa" and profile != "standard":
                    continue
                with self.subTest(platform=platform, profile=profile):
                    record = matrix["platforms"][platform]["profiles"][profile]
                    record["candidate_sha256"] = candidate
                    self.assertTrue(expected.issubset(gate.assess(
                        matrix, gate.MATRIX.parent, platform, profile, candidate)))

    @staticmethod
    def requirement_report(check, candidate):
        return dict(schema="securemesh-release-requirement-v1", check=check,
                    status="PASS", scope="release-qualification", candidate_sha256=candidate,
                    platform="android", profile="maximum", source_revision="1" * 40)

    def test_pq_transport_receipts_cannot_substitute_lab_or_other_candidate(self):
        candidate = "a" * 64
        matrix = json.loads(gate.MATRIX.read_text())
        record = matrix["platforms"]["android"]["profiles"]["maximum"]
        record.update(candidate_sha256=candidate, source_revision="1" * 40)
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            path = root / "receipt.json"
            for key in sorted(gate.PQ_NET):
                check = dict(status="PASS", candidate_sha256=candidate, artifact=path.name)
                record["checks"][key] = check
                good = self.requirement_report(key, candidate)
                def accepted(report):
                    path.write_text(json.dumps(report))
                    check["sha256"] = hashlib.sha256(path.read_bytes()).hexdigest()
                    return key not in gate.assess(matrix, root, "android", "maximum", candidate)
                with self.subTest(check=key):
                    self.assertTrue(accepted(good))
                    for changes in ({"scope": "lab"}, {"source_revision": "2" * 40},
                                    {"candidate_sha256": "b" * 64}, {"platform": "ios"},
                                    {"profile": "standard"}, {"status": "NOT_RUN"},
                                    {"check": "another"}, {"schema": "unknown"}):
                        self.assertFalse(accepted(good | changes))
                    for field in good:
                        self.assertFalse(accepted({k: v for k, v in good.items() if k != field}))
                    for malformed in (None, [], "PASS", {}):
                        self.assertFalse(accepted(malformed))
                    self.assertTrue(accepted(good))
                    path.write_text("tampered")
                    self.assertIn(key, gate.assess(matrix, root, "android", "maximum", candidate))
                    del record["source_revision"]
                    self.assertFalse(accepted(good))
                    record["source_revision"] = "1" * 40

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

    def test_ios_maximum_text_only_and_playback_after_reauthentication(self):
        candidate = "d" * 64
        report = self.platform_report(gate.PHYSICAL_VIDEO, "ios", "maximum", candidate)
        report.update(private_video_policy="text-only", observations=dict.fromkeys(
            ("default-record-denied", "default-open-denied", "export-denied"), "PASS"))

        def accepted():
            return gate.platform_receipt_verified(json.dumps(report), gate.PHYSICAL_VIDEO, candidate, "ios", "maximum")

        self.assertTrue(accepted())
        report["private_video_policy"] = "qualified-opt-in"
        report["observations"].update(dict.fromkeys(gate.VIDEO_OBSERVATIONS, "PASS"))
        self.assertFalse(accepted())
        report["observations"]["playback-after-reauth"] = "PASS"
        self.assertTrue(accepted())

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

    def test_platform_qualification_receipts_are_required_before_artifacts_exist(self):
        matrix = json.loads(gate.MATRIX.read_text())
        expected = {"android": {"physical-video-playback", "physical-backup-restore"},
                    "ios": {"physical-video-playback", "physical-backup-restore", "physical-file-protection"},
                    "windows": {"windows-session-lock"}}
        candidate = "d" * 64
        for platform, checks in expected.items():
            for profile in gate.PROFILES:
                record = matrix["platforms"][platform]["profiles"][profile]
                record["candidate_sha256"] = candidate
                self.assertTrue(checks.issubset(gate.assess(matrix, gate.MATRIX.parent, platform, profile, candidate)))
                for check in checks:
                    self.assertEqual(record["checks"][check]["status"], "BLOCKED")

    def platform_report(self, check, platform, profile, candidate):
        report = self.video_evidence(candidate, profile)
        report.update(check=check, platform=platform, environment=f"physical-{platform}")
        observations = report["observations"]
        if check == "physical-video-playback":
            observations["playback-after-reauth"] = "PASS"
        elif check == "physical-backup-restore":
            report.update(destination_model="lab target", destination_os_build="target build")
            paths = ("icloud", "encrypted-local") if platform == "ios" else ("cloud", "d2d")
            report["observations"] = {f"{path}.{key}": "PASS" for path in paths for key in
                                      ("control-restored", "private-files-excluded", "device-key-unavailable", "new-identity-pending")}
            if profile == "maximum":
                report["observations"].update({"archive-create-denied": "PASS", "archive-import-denied": "PASS"})
        elif check == "physical-file-protection":
            report["file_classes"] = dict.fromkeys(("control", "directory", "database", "wal", "shm", "journal"),
                                                   "NSFileProtectionComplete")
            report["observations"] = dict.fromkeys(("excluded-from-backup", "file-content-preserved",
                                                    "vault-closed-on-protected-data-unavailable"), "PASS")
        else:
            report["reopen_delay_ms"] = {"win-l": 900, "rdp-disconnect": 1250}
            draft = "ram-draft-cleared" if profile == "maximum" else "draft-after-reauth"
            report["observations"] = {f"{path}.{key}": "PASS" for path in ("win-l", "rdp-disconnect") for key in
                                      ("os-event", "same-session-and-process", "private-view-hidden", "vault-locked", draft)}
        return report

    def test_platform_receipts_reject_wrong_environment_check_and_missing_observation(self):
        matrix = json.loads(gate.MATRIX.read_text())
        candidate = "d" * 64
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            path = root / "proof.json"
            for platform, keys in gate.PLATFORM_CHECKS.items():
                for profile in gate.PROFILES:
                    record = matrix["platforms"][platform]["profiles"][profile]
                    record["candidate_sha256"] = candidate
                    for key in keys:
                        with self.subTest(platform=platform, profile=profile, key=key):
                            report = self.platform_report(key, platform, profile, candidate)
                            check = dict(status="PASS", candidate_sha256=candidate, artifact=path.name)
                            record["checks"][key] = check
                            def accepted(changes):
                                path.write_text(json.dumps(report | changes))
                                check["sha256"] = hashlib.sha256(path.read_bytes()).hexdigest()
                                return key not in gate.assess(matrix, root, platform, profile, candidate)
                            self.assertTrue(accepted({}))
                            for changes in ({"environment": "simulator"}, {"platform": "other"},
                                            {"check": "signed-build"}, {"profile": "other"},
                                            {"candidate_sha256": "e" * 64}, {"observations": {}}):
                                self.assertFalse(accepted(changes))
                            if key == gate.PHYSICAL_BACKUP:
                                first = next(iter(report["observations"]))
                                self.assertFalse(accepted({"observations": dict(report["observations"]) | {first: "NOT_RUN"}}))
                                self.assertFalse(accepted({"destination_model": ""}))
                            elif key == gate.IOS_PROTECTION:
                                self.assertFalse(accepted({"file_classes": report["file_classes"] | {"wal": "NSFileProtectionNone"}}))
                            elif key == gate.WINDOWS_LOCK:
                                self.assertTrue(accepted({"environment": "interactive-windows-vm"}))
                                self.assertFalse(accepted({"reopen_delay_ms": {"win-l": 500, "rdp-disconnect": 30000}}))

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
            self.assertEqual(len(required), 64)
            for key in required:
                record["checks"][key] = dict(status="PASS", artifact="sample", candidate_sha256=candidate,
                                             sha256=hashlib.sha256(path.read_bytes()).hexdigest())
            video = root / "device.json"
            video.write_text(json.dumps(self.video_evidence(candidate, "maximum")))
            record["checks"][gate.PHYSICAL_VIDEO].update(artifact=video.name, sha256=hashlib.sha256(video.read_bytes()).hexdigest())
            backup = root / "backup.json"
            backup.write_text(json.dumps(self.platform_report(gate.PHYSICAL_BACKUP, "android", "maximum", candidate)))
            record["checks"][gate.PHYSICAL_BACKUP].update(artifact=backup.name, sha256=hashlib.sha256(backup.read_bytes()).hexdigest())
            record["source_revision"] = "1" * 40
            for key in gate.PQ_NET:
                receipt = root / (key + ".json")
                receipt.write_text(json.dumps(self.requirement_report(key, candidate)))
                record["checks"][key].update(artifact=receipt.name,
                    sha256=hashlib.sha256(receipt.read_bytes()).hexdigest())
            self.assertFalse(gate.assess(matrix, root, "android", "maximum", candidate))
            empty = root / "empty"
            empty.write_bytes(b"")
            record["checks"]["SEC-14"].update(artifact=empty.name, sha256=hashlib.sha256(b"").hexdigest())
            self.assertEqual(gate.assess(matrix, root, "android", "maximum", candidate), ["SEC-14"])
            del record["checks"]["SEC-14"]
            self.assertEqual(gate.assess(matrix, root, "android", "maximum", candidate), ["SEC-14"])
            self.assertTrue(gate.assess(matrix, root, "android", "maximum", "b" * 64))
            self.assertEqual(gate.assess(matrix, root, "pwa", "maximum", candidate), ["UNSUPPORTED"])
            backup.write_bytes(b"changed")
            video.write_bytes(b"changed")
            path.write_bytes(b"changed")
            for key in gate.PQ_NET:
                (root / (key + ".json")).write_bytes(b"changed")
            self.assertEqual(len(gate.assess(matrix, root, "android", "maximum", candidate)), len(required))


if __name__ == "__main__":
    unittest.main()
