"""Check the reachable commit history with pinned, redacted Gitleaks results."""
import argparse
from collections import defaultdict
from functools import lru_cache
from hashlib import sha256
import json
from pathlib import Path
import subprocess
import tempfile

VERSION = "8.30.1"
MERGE_NORMALIZATION_BASE = "bd04a37894733afd513e1ead6b9977582cdf429a"
# Fingerprints reviewed through 2f8424f (310 added over the 961 pinned at 4cc0a31,
# 0 removed). Scope, composition and reproduction are in AT023_SUPPLY_CHAIN_RU.md.
REVIEWED_COUNT = 1271
REVIEWED_FINGERPRINTS_SHA256 = "24a2254123de77a219cfb63721c2a428c7b64eb65b025e526691d07b173e6236"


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


def historical_findings(repo, findings, base, head):
    merge = git(repo, "rev-parse", "HEAD")
    if git(repo, "show", "-s", "--format=%P", merge).split() != [base, head]:
        raise SystemExit("PR checkout differs from the event's merge parents")
    # Apply the event-specific checks before classifying a disposable CI merge.
    if (git(repo, "rev-parse", merge + "^{tree}") != git(repo, "rev-parse", head + "^{tree}")
            or git(repo, "merge-base", base, head) != base):
        return findings

    # The checkout tree is head's tree, so the merge adds no byte of its own and
    # every finding attributed to it is a re-report of a line head already has.
    # Gitleaks anchors such a re-report to the merge's own diff against base, so
    # its line numbers need not coincide with the introducing commit's; matching
    # whole-file blobs therefore fails whenever any other line of that file was
    # refreshed. Dropping the whole merge attribution is safe precisely because
    # the trees are equal: the introducing commit is in head's history and is
    # scanned on its own.
    return [row for row in findings if row["Commit"] != merge]


def without_merge_copies(repo, findings, candidates):
    def location(row):
        return tuple(row[k] for k in ("File", "RuleID", "StartLine", "EndLine", "StartColumn", "EndColumn"))

    @lru_cache(maxsize=None)
    def blob(commit, path):
        return git(repo, "rev-parse", "--verify", commit + ":" + path)

    @lru_cache(maxsize=None)
    def source_lines(commit, path):
        # Raw bytes: `git()` strips whitespace, which would shift the columns a
        # finding is anchored to on the first and last line of the file.
        result = subprocess.run(["git", "-C", repo, "show", commit + ":" + path],
                                stdout=subprocess.PIPE, stderr=subprocess.DEVNULL)
        return result.stdout.split(b"\n") if result.returncode == 0 else None

    def same_source(commit, row, old_commit, old):
        # A merge copy is the same matched text at the same anchor, not the same
        # whole-file blob. Refreshing an unrelated line of a report (a timestamp,
        # another artifact's hash) must not turn every finding in that file into
        # a new one: that made the documented single-argument run and the CI run
        # disagree on the same tree.
        for version_commit, version_row in ((commit, row), (old_commit, old)):
            lines = source_lines(version_commit, version_row["File"])
            line = version_row["StartLine"]
            if lines is None or not 1 <= line <= len(lines):
                return False
        mine = source_lines(commit, row["File"])[row["StartLine"] - 1][row["StartColumn"] - 1:row["EndColumn"]]
        theirs = source_lines(old_commit, old["File"])[old["StartLine"] - 1][old["StartColumn"] - 1:old["EndColumn"]]
        return mine == theirs

    @lru_cache(maxsize=None)
    def ancestor(commit, parent):
        result = subprocess.run(["git", "-C", repo, "merge-base", "--is-ancestor", commit, parent])
        if result.returncode not in (0, 1):
            raise SystemExit("Could not establish finding ancestry")
        return result.returncode == 0

    prior = defaultdict(list)
    for row in findings:
        prior[location(row)].append(row)
    retained = []
    for row in findings:
        commit = row["Commit"]
        if commit in candidates:
            # A matching source must be in the history of the identical parent.
            # Strict ancestry also prevents two merge copies from proving each other.
            if any(ancestor(old["Commit"], parent) and
                   same_source(commit, row, old["Commit"], old)
                   for parent in candidates[commit] for old in prior[location(row)]):
                continue
        retained.append(row)
    return retained


def unchanged_tree_merges(repo, since, exclude=None):
    merges = {}
    for line in git(repo, "rev-list", "--merges", "--parents", since + "..HEAD").splitlines():
        commit, *parents = line.split()
        if commit != exclude:
            tree = git(repo, "rev-parse", commit + "^{tree}")
            identical = [p for p in parents if git(repo, "rev-parse", p + "^{tree}") == tree]
            if identical:
                merges[commit] = identical
    return merges


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("gitleaks", type=Path)
    parser.add_argument("--pr-merge-parents", nargs=2, metavar=("BASE", "HEAD"))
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
                    "-c", "commit.gpgsign=false", "-c", "core.hooksPath=/dev/null"]
        git(control, *identity, "commit", "-qm", "Add synthetic marker")
        flagged_commit = git(control, "rev-parse", "HEAD")
        git(control, "rm", "-q", "fixture.txt")
        git(control, *identity, "commit", "-qm", "Remove synthetic marker")
        findings = scan(program, control, config, ignore, private / "control.json")
        if not any(row["RuleID"] == "github-pat" and row["Commit"] == flagged_commit
                   and row["File"] == "fixture.txt" for row in findings):
            raise SystemExit("Historical positive control was not detected")

        # Reproduce -m on a real, unchanged-tree merge. The second parent removed
        # the marker. Both original introductions must survive normalization.
        removed = git(control, "rev-parse", "HEAD")
        git(control, "checkout", "-q", "--detach", flagged_commit)
        extra = control / "other.txt"
        extra.write_text("test_token = " + "gh" + "p_" + sha256(b"second synthetic marker").hexdigest()[:36] + "\n")
        git(control, "add", extra.name)
        git(control, *identity, "commit", "-qm", "Add independent synthetic marker")
        side = git(control, "rev-parse", "HEAD")
        git(control, *identity, "merge", "-q", "--no-ff", "-s", "ours", "-m", "Unchanged tree", removed)
        merge = git(control, "rev-parse", "HEAD")
        # A merge resolution can introduce a marker of its own. Its tree differs
        # from both parents, so the scanner must retain that exact merge finding.
        git(control, "checkout", "-q", "--detach", removed)
        git(control, *identity, "commit", "--allow-empty", "-qm", "Another branch")
        other = git(control, "rev-parse", "HEAD")
        git(control, "checkout", "-q", "--detach", merge)
        git(control, *identity, "merge", "--no-commit", "-q", "-s", "ours", other)
        resolution = control / "resolution.txt"
        resolution.write_bytes(extra.read_bytes())
        git(control, "add", resolution.name)
        git(control, *identity, "commit", "-qm", "Resolve with synthetic marker")
        changed = git(control, "rev-parse", "HEAD")
        findings = scan(program, control, config, ignore, private / "merge-control.json")
        merges = unchanged_tree_merges(control, flagged_commit)
        retained = without_merge_copies(control, findings, merges)
        actual = {(r["Commit"], r["File"]) for r in retained if r["RuleID"] == "github-pat"}
        required = {(flagged_commit, marker.name), (side, extra.name), (changed, resolution.name)}
        if (not required <= actual or len(findings) <= len(retained) or merge not in merges
                or any(commit == merge for commit, _ in actual)):
            raise SystemExit("Unchanged-tree control lost an original finding or retained its copy")

        findings = scan(program, repo, config, ignore, private / "candidate.json")
        historical = historical_findings(repo, findings, *args.pr_merge_parents) if args.pr_merge_parents else findings
        head = git(repo, "rev-parse", "HEAD")
        merges = unchanged_tree_merges(repo, MERGE_NORMALIZATION_BASE, head if args.pr_merge_parents else None)
        reviewed = without_merge_copies(repo, historical, merges)
        fingerprints = sorted(row["Fingerprint"] for row in reviewed)
        digest = sha256("\n".join(fingerprints).encode()).hexdigest()
        if len(fingerprints) != REVIEWED_COUNT or digest != REVIEWED_FINGERPRINTS_SHA256:
            raise SystemExit(f"Review required: {len(fingerprints)} findings; fingerprint digest {digest}")
        print(f"Gitleaks {VERSION} at {git(repo, 'rev-parse', 'HEAD')}: removed marker detected, "
              f"{len(fingerprints)} reviewed historical findings, {len(findings) - len(historical)} verified CI merge copies, "
              f"{len(historical) - len(reviewed)} verified unchanged-tree merge copies, no additional matches.")


if __name__ == "__main__":
    main()
