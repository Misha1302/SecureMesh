"""Evaluate the endpoint profile's evidence on a particular signed candidate."""
import argparse
import hashlib
import json
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
MATRIX = ROOT / "docs/quality/profiles/RELEASE_MATRIX.json"
PLATFORMS = ("android", "ios", "windows", "linux", "pwa")
PROFILES = ("standard", "high", "maximum")

# SEC-13/14/16 contain profile-specific obligations. Basic clients still need
# to pass SEC-20 (unavailable capabilities) and the common cross-device gate.
COMMON = set(range(1, 13)) | {15, 17, 18, 19, 20, 21, 22}
EXTRA = {"standard": set(), "high": {13, 16}, "maximum": {13, 14, 16}}


def assess(matrix, root, platform, profile, candidate):
    if platform == "pwa" and profile != "standard":
        return ["UNSUPPORTED"]
    data = matrix["platforms"][platform]["profiles"][profile]
    if not re.fullmatch(r"[0-9a-f]{64}", candidate) or data["candidate_sha256"] != candidate:
        return ["signed candidate identity missing or mismatched"]
    required = {f"SEC-{number:02}" for number in COMMON | EXTRA[profile]}
    required |= {"independent-review", "signed-build", "platform-qualification"}
    missing = []
    for key in sorted(required):
        check = data["checks"].get(key, {})
        if check.get("status") != "PASS" or check.get("candidate_sha256") != candidate:
            missing.append(key)
            continue
        artifact = Path(check["artifact"])
        path = (root / artifact).resolve()
        if (artifact.is_absolute() or not path.is_relative_to(root) or not path.is_file()
                or hashlib.sha256(path.read_bytes()).hexdigest() != check.get("sha256")):
            missing.append(key)
    if data.get("qualification") != "PASS":
        missing.append("qualification")
    return missing


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("platform", choices=PLATFORMS)
    parser.add_argument("profile", choices=PROFILES)
    parser.add_argument("candidate", help="SHA-256 of the signed candidate bundle")
    args = parser.parse_args()
    problems = assess(json.loads(MATRIX.read_text()), MATRIX.parent, args.platform, args.profile, args.candidate)
    if problems:
        print("HOLD", *problems, sep="\n")
        return 1
    print("PASS")
    return 0


if __name__ == "__main__":
    sys.exit(main())
