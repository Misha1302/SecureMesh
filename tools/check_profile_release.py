"""Evaluate the endpoint profile's evidence on a particular signed candidate."""
import argparse
import hashlib
import json
import re
import sys
from pathlib import Path

sys.dont_write_bytecode = True
ROOT = Path(__file__).resolve().parents[1]
MATRIX = ROOT / "docs/quality/profiles/RELEASE_MATRIX.json"
PLATFORMS = ("android", "ios", "windows", "linux", "pwa")
PROFILES = ("standard", "high", "maximum")

# SEC-13/14/16 contain profile-specific obligations. Basic clients still need
# to pass SEC-20 (unavailable capabilities) and the common cross-device gate.
COMMON = set(range(1, 13)) | {15, 17, 18, 19, 20, 21, 22}
EXTRA = {"standard": set(), "high": {13, 16}, "maximum": {13, 14, 16}}
# Owner addenda are mandatory even for Standard. A lab interoperability run
# cannot qualify the complete private product or its transport/trust chain.
PQ_NET = {f"PQ-{n:02}" for n in range(1, 14)} | {f"NET-T{n:02}" for n in range(1, 25)}


def requirement_receipt_verified(content, check, candidate, platform, profile, revision):
    try:
        evidence = json.loads(content)
    except (UnicodeError, ValueError):
        return False
    if not isinstance(evidence, dict) or not isinstance(revision, str):
        return False
    return bool(re.fullmatch(r"[0-9a-f]{40}", revision)) and all(
        evidence.get(key) == value for key, value in {
            "schema": "securemesh-release-requirement-v1",
            "check": check, "status": "PASS", "scope": "release-qualification",
            "candidate_sha256": candidate, "source_revision": revision,
            "platform": platform, "profile": profile,
        }.items())



PHYSICAL_VIDEO = "physical-video-playback"
VIDEO_OBSERVATIONS = ("motion", "colour", "orientation", "tone", "mute-unmute", "fullscreen")


PHYSICAL_BACKUP = "physical-backup-restore"
IOS_PROTECTION = "physical-file-protection"
WINDOWS_LOCK = "windows-session-lock"
PLATFORM_CHECKS = {
    "android": {PHYSICAL_VIDEO, PHYSICAL_BACKUP},
    "ios": {PHYSICAL_VIDEO, PHYSICAL_BACKUP, IOS_PROTECTION},
    "windows": {WINDOWS_LOCK},
}
ENVIRONMENTS = {
    "android": ("physical-android",),
    "ios": ("physical-ios",),
    "windows": ("physical-windows", "interactive-windows-vm"),
}
BACKUP_PATHS = {"android": ("cloud", "d2d"), "ios": ("icloud", "encrypted-local")}
BACKUP_OBSERVATIONS = ("control-restored", "private-files-excluded", "device-key-unavailable", "new-identity-pending")
IOS_FILES = ("control", "directory", "database", "wal", "shm", "journal")
SESSION_PATHS = ("win-l", "rdp-disconnect")


def has_text(evidence, names):
    return all(isinstance(evidence.get(k), str) and evidence[k].strip() for k in names)


def platform_receipt_verified(content, check, candidate, platform, profile):
    try:
        evidence = json.loads(content)
    except (UnicodeError, ValueError):
        return False
    if not isinstance(evidence, dict) or check not in PLATFORM_CHECKS.get(platform, set()):
        return False
    # The original Android video report identified its platform and check by environment and shape.
    legacy = platform == "android" and check == PHYSICAL_VIDEO
    if (evidence.get("candidate_sha256") != candidate or evidence.get("profile") != profile
            or evidence.get("environment") not in ENVIRONMENTS[platform]
            or evidence.get("platform", platform if legacy else None) != platform
            or evidence.get("check", check if legacy else None) != check
            or not has_text(evidence, ("device_model", "os_build", "fixture", "reviewer"))):
        return False
    observations = evidence.get("observations")
    if not isinstance(observations, dict):
        return False

    if check == PHYSICAL_VIDEO:
        if evidence.get("screen_protection") != "enabled":
            return False
        required = set(VIDEO_OBSERVATIONS)
        if profile == "maximum":
            mode = evidence.get("private_video_policy")
            if mode not in ("text-only", "qualified-opt-in"):
                return False
            if mode == "text-only":
                required.clear()
            required.update(("default-record-denied", "default-open-denied", "export-denied"))
        if platform == "ios" and "motion" in required:
            required.add("playback-after-reauth")
    elif check == PHYSICAL_BACKUP:
        if not has_text(evidence, ("destination_model", "destination_os_build")):
            return False
        required = {f"{path}.{observation}" for path in BACKUP_PATHS[platform] for observation in BACKUP_OBSERVATIONS}
        if profile == "maximum":
            required.update(("archive-create-denied", "archive-import-denied"))
    elif check == IOS_PROTECTION:
        classes = evidence.get("file_classes")
        if not isinstance(classes, dict) or any(classes.get(k) != "NSFileProtectionComplete" for k in IOS_FILES):
            return False
        required = {"excluded-from-backup", "file-content-preserved", "vault-closed-on-protected-data-unavailable"}
    else:
        delays = evidence.get("reopen_delay_ms")
        if not isinstance(delays, dict) or any(type(delays.get(k)) is not int or not 0 < delays[k] < 30000
                                               for k in SESSION_PATHS):
            return False
        draft = "ram-draft-cleared" if profile == "maximum" else "draft-after-reauth"
        required = {f"{path}.{observation}" for path in SESSION_PATHS for observation in
                    ("os-event", "same-session-and-process", "private-view-hidden", "vault-locked", draft)}
    return all(observations.get(k) == "PASS" for k in required)


def physical_video_verified(content, candidate, profile):
    return platform_receipt_verified(content, PHYSICAL_VIDEO, candidate, "android", profile)


def required_sec(profile):
    return {f"SEC-{number:02}" for number in COMMON | EXTRA[profile]}


def assess(matrix, root, platform, profile, candidate):
    if platform == "pwa" and profile != "standard":
        return ["UNSUPPORTED"]
    data = matrix["platforms"][platform]["profiles"][profile]
    if not re.fullmatch(r"[0-9a-f]{64}", candidate) or data["candidate_sha256"] != candidate:
        return ["signed candidate identity missing or mismatched"]
    required = required_sec(profile) | PQ_NET
    required |= {"independent-review", "signed-build", "platform-qualification"}
    platform_checks = PLATFORM_CHECKS.get(platform, set())
    required |= platform_checks
    missing = []
    for key in sorted(required):
        check = data["checks"].get(key, {})
        if check.get("status") != "PASS" or check.get("candidate_sha256") != candidate:
            missing.append(key)
            continue
        name = check.get("artifact")
        if not isinstance(name, str) or not name.strip():
            missing.append(key)
            continue
        artifact = Path(name)
        path = (root / artifact).resolve()
        if artifact.is_absolute() or not path.is_relative_to(root) or not path.is_file():
            missing.append(key)
            continue
        try:
            content = path.read_bytes()
        except OSError:
            missing.append(key)
            continue
        if not content or hashlib.sha256(content).hexdigest() != check.get("sha256"):
            missing.append(key)
        elif key in PQ_NET and not requirement_receipt_verified(
                content, key, candidate, platform, profile, data.get("source_revision")):
            missing.append(key)
        elif key in platform_checks and not platform_receipt_verified(content, key, candidate, platform, profile):
            missing.append(key)
    if data.get("qualification") != "PASS":
        missing.append("qualification")
    return missing


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("platform", choices=PLATFORMS)
    parser.add_argument("profile", choices=PROFILES)
    parser.add_argument("candidate", help="SHA-256 of the signed candidate bundle")
    parser.add_argument("--bundle", type=Path, help="actual platform-signed bundle")
    parser.add_argument("--policy", type=Path, help="current signing policy supplied by the release operator")
    args = parser.parse_args()
    from profile_signatures import verify_release
    try:
        matrix = json.loads(MATRIX.read_text())
        problems = assess(matrix, MATRIX.parent, args.platform, args.profile, args.candidate)
        if not problems:
            verify_release(MATRIX.parent, matrix, args.platform, args.profile, args.candidate,
                           args.bundle, args.policy)
    except (ValueError, KeyError, TypeError, OSError) as exc:
        problems = [str(exc)]
    if problems:
        print("HOLD", *problems, sep="\n")
        return 1
    print("PASS")
    return 0


if __name__ == "__main__":
    sys.exit(main())
