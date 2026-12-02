"""Check the reachable commit history with pinned, redacted Gitleaks results."""
import argparse
from hashlib import sha256
import json
from pathlib import Path
import subprocess
import tempfile

VERSION = "8.30.1"
# Reviewed through 85ea610. Scope and reproduction are in AT023_SUPPLY_CHAIN_RU.md.
REVIEWED_COUNT = 137
REVIEWED_FINGERPRINTS_SHA256 = "d425d2ed83176799c7b0e4ce5d211d6d7042746ae9ed80d9bbe70e1ee671aa74"


def git(repo, *args):
    return subprocess.check_output(["git", "-C", repo, *args], text=True).strip()


def scan(program, repo, config, ignore, report):
    result = subprocess.run([
        program, "git", "--no-banner", "--redact=100", "--exit-code=3",
        "--log-opts=--full-history -m HEAD", "--config", config,
        "--gitleaks-ignore-path", ignore, "--ignore-gitleaks-allow",
        "--report-path", report, ".",
    ], cwd=repo, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    if result.returncode not in (0, 3):
        raise SystemExit(f"Gitleaks scanner error (exit {result.returncode})")
    findings = json.loads(report.read_bytes())
    if not isinstance(findings, list) or bool(findings) != (result.returncode == 3):
        raise SystemExit("Gitleaks exit code and report disagree")
    return findings


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("gitleaks", type=Path)
    args = parser.parse_args()
    program = args.gitleaks.resolve(strict=True)
    if subprocess.check_output([program, "version"], text=True).strip() != VERSION:
        raise SystemExit(f"Use Gitleaks {VERSION}")
    repo = Path(git(".", "rev-parse", "--show-toplevel"))
    if git(repo, "rev-parse", "--is-shallow-repository") != "false":
        raise SystemExit("A full Git history is required")
    with tempfile.TemporaryDirectory() as temp:
        private = Path(temp)
        config = private / "default.toml"
        config.write_text("[extend]\nuseDefault = true\n")
        ignore = private / "empty.ignore"
        ignore.touch()
        control = private / "control"
        control.mkdir()
        git(control, "init", "-q")
        marker = control / "fixture.txt"
        marker.write_text("test_token = " + "gh" + "p_" + sha256(b"synthetic fixture only").hexdigest()[:36] + "\n")
        git(control, "add", "fixture.txt")
        identity = ["-c", "user.name=Fixture", "-c", "user.email=fixture@example.invalid",
                    "-c", "commit.gpgsign=false", "-c", "core.hooksPath=/dev/null", "commit", "-qm"]
        git(control, *identity, "Add synthetic marker")
        flagged_commit = git(control, "rev-parse", "HEAD")
        git(control, "rm", "-q", "fixture.txt")
        git(control, *identity, "Remove synthetic marker")
        findings = scan(program, control, config, ignore, private / "control.json")
        if not any(row["RuleID"] == "github-pat" and row["Commit"] == flagged_commit
                   and row["File"] == "fixture.txt" for row in findings):
            raise SystemExit("Historical positive control was not detected")

        findings = scan(program, repo, config, ignore, private / "candidate.json")
        fingerprints = sorted(row["Fingerprint"] for row in findings)
        digest = sha256("\n".join(fingerprints).encode()).hexdigest()
        if len(fingerprints) != REVIEWED_COUNT or digest != REVIEWED_FINGERPRINTS_SHA256:
            raise SystemExit(f"Review required: {len(fingerprints)} findings; fingerprint digest {digest}")
        print(f"Gitleaks {VERSION} at {git(repo, 'rev-parse', 'HEAD')}: removed marker detected, "
              f"{len(fingerprints)} reviewed historical findings, no additional matches.")


if __name__ == "__main__":
    main()
