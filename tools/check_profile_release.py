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


PHYSICAL_VIDEO = "physical-video-playback"
VIDEO_OBSERVATIONS = ("motion", "colour", "orientation", "tone", "mute-unmute", "fullscreen")


def physical_video_verified(content, candidate, profile):
    try:
        evidence = json.loads(content)
    except (UnicodeError, ValueError):
        return False
    if not isinstance(evidence, dict):
        return False
    required = set(VIDEO_OBSERVATIONS)
    if profile == "maximum":
        # The default client is text-only. A qualified optional viewer must
        # also prove that the default policy still refuses private media.
        mode = evidence.get("private_video_policy")
        if mode not in ("text-only", "qualified-opt-in"):
            return False
        if mode == "text-only":
            required.clear()
        required.update(("default-record-denied", "default-open-denied", "export-denied"))
    observations = evidence.get("observations")
    return (evidence.get("candidate_sha256") == candidate and evidence.get("profile") == profile
            and evidence.get("environment") == "physical-android" and evidence.get("screen_protection") == "enabled"
            and all(isinstance(evidence.get(k), str) and evidence[k].strip()
                    for k in ("device_model", "os_build", "fixture", "reviewer"))
            and isinstance(observations, dict) and all(observations.get(k) == "PASS" for k in required))


def required_sec(profile):
    return {f"SEC-{number:02}" for number in COMMON | EXTRA[profile]}


def assess(matrix, root, platform, profile, candidate):
    if platform == "pwa" and profile != "standard":
        return ["UNSUPPORTED"]
    data = matrix["platforms"][platform]["profiles"][profile]
    if not re.fullmatch(r"[0-9a-f]{64}", candidate) or data["candidate_sha256"] != candidate:
        return ["signed candidate identity missing or mismatched"]
    required = required_sec(profile)
    required |= {"independent-review", "signed-build", "platform-qualification"}
    if platform == "android":
        required.add(PHYSICAL_VIDEO)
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
        if hashlib.sha256(content).hexdigest() != check.get("sha256"):
            missing.append(key)
        elif key == PHYSICAL_VIDEO and not physical_video_verified(content, candidate, profile):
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
