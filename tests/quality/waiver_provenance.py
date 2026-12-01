"""Build the real consumer from a pinned, trusted local checkout; retain no private keys."""
import argparse
from datetime import datetime, timedelta, timezone
import hashlib
import json
from pathlib import Path
import re
import subprocess
import sys
import tarfile
import tempfile


REPO = "Misha1302/SecureMesh"
RECIPE = "securemesh-api-dotnet-release-locked-v1"


def run(*cmd, cwd=None):
    return subprocess.check_output(cmd, cwd=cwd, text=True).strip()


def save(path, data):
    path.write_text(json.dumps(data, indent=2) + "\n")


def key(directory, name):
    private = directory / name
    run("ssh-keygen", "-q", "-t", "ed25519", "-N", "", "-f", private)
    return private, " ".join(Path(str(private) + ".pub").read_text().split()[:2])


def trial(checkout, revision, work, framework):
    source = work / "source"
    source.mkdir()
    archive = work / "source.tar"
    run("git", "-C", checkout, "archive", "-o", archive, revision,
        "global.json", "contracts/runtime/wire.proto", "src/SecureMesh.Api")
    with tarfile.open(archive) as tar:
        tar.extractall(source, filter="data")
    project = "src/SecureMesh.Api/SecureMesh.Api.csproj"
    empty_feed = work / "offline-feed"
    empty_feed.mkdir()
    run("dotnet", "restore", project, "--locked-mode", "--source", empty_feed, cwd=source)
    run("dotnet", "build", project, "--no-restore", "-c", "Release", "--disable-build-servers",
        "-p:UseSharedCompilation=false", f"-p:PathMap={source}=/src", cwd=source)
    artifact = source / "src/SecureMesh.Api/bin/Release/net10.0/SecureMesh.Api.dll"
    sha = hashlib.sha256(artifact.read_bytes()).hexdigest()
    builder, build_public = key(work, "builder")
    reviewer, approval_public = key(work, "reviewer")
    today = datetime.now(timezone.utc).date()
    expires = str(today + timedelta(days=1))
    subject = dict(repository=REPO, revision=revision, artifact_sha256=sha)
    provenance = work / "build.json"
    save(provenance, dict(subject, builder="fixture-builder", recipe=RECIPE, sdk=run("dotnet", "--version", cwd=source)))
    approval = work / "waiver.json"
    save(approval, dict(subject, id="trial-hardware", rule="physical-device", scope="isolated-api-trial",
                        risk="physical UI remains untested", compensation="withhold public release",
                        owner_role="trial lead", approver_role="trial reviewer", approver="fixture-reviewer",
                        review_signal="first real device", effective=str(today), expires=expires, status="approved"))
    for signer, path, purpose in ((builder, provenance, "build"), (reviewer, approval, "waiver")):
        run("ssh-keygen", "-Y", "sign", "-q", "-n", f"compilationlab-{purpose}-v1", "-f", signer, path)
    policy = dict(repository=REPO, expires=expires, revoked_waivers=[],
                  builder=dict(id="fixture-builder", recipe=RECIPE, key=build_public),
                  grants=[dict(rule="physical-device", scope="isolated-api-trial", role="trial reviewer",
                               approver="fixture-reviewer", key=approval_public)])
    policy_path = work / "policy.json"
    save(policy_path, policy)
    cmd = [sys.executable, framework/"scripts/waiver.py", "verify", approval, "--provenance", provenance,
           "--artifact", artifact, "--policy", policy_path, "--revision", revision,
           "--rule", "physical-device", "--scope", "isolated-api-trial"]
    if run(*cmd) != "VERIFIED_EXCEPTION":
        raise RuntimeError("Missing acceptance of the signed exception")
    policy["revoked_waivers"].append("trial-hardware")
    save(policy_path, policy)
    rejection = subprocess.run(cmd, capture_output=True, text=True)
    if rejection.returncode != 1 or "revoked waiver ID" not in rejection.stderr:
        raise RuntimeError("Revocation did not invalidate this real candidate")
    return dict(subject, sdk=run("dotnet", "--version", cwd=source), recipe=RECIPE,
                valid="VERIFIED_EXCEPTION", revoked="HOLD", keys="ephemeral local trial")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("checkout", type=Path)
    parser.add_argument("--framework", type=Path, default=Path(__file__).resolve().parents[2] / "tooling/compilationlab")
    parser.add_argument("revision", help="full trusted SecureMesh source SHA")
    args = parser.parse_args()
    if not re.fullmatch(r"[a-f0-9]{40}|[a-f0-9]{64}", args.revision):
        parser.error("Pass a full commit ID")
    with tempfile.TemporaryDirectory() as temp:
        print(json.dumps(trial(args.checkout.resolve(), args.revision, Path(temp), args.framework.resolve()), indent=2))
