"""Check the owner's cumulative V3 stages and recorded evidence, without authorizing release."""
import argparse
import csv
import hashlib
import json
from pathlib import Path
import re
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[1]
STAGES = {"core":{"CORE","CONDITIONAL"}, "full":{"CORE","FULL","CONDITIONAL"},
          "production":{"CORE","FULL","CONDITIONAL","PRODUCTION"}}


def checked_path(root, value):
    if not isinstance(value, str) or not value.strip() or "\\" in value:
        raise ValueError("invalid evidence path")
    path = Path(value)
    if path.is_absolute() or any(part in {"", ".", "..", ".git"} for part in value.split("/")):
        raise ValueError("expected repository-relative evidence path")
    candidate = root / path
    if candidate.resolve(strict=True) != candidate or not candidate.is_file():
        raise ValueError("expected regular evidence file within checkout")
    return candidate


def checked_artifact(root, artifact, manifest):
    if not isinstance(artifact, dict) or not re.fullmatch(r"[a-f0-9]{64}", str(artifact.get("sha256", ""))):
        return False
    path = checked_path(root, artifact.get("path"))
    if path == manifest or path.stat().st_size == 0:
        return False
    with path.open("rb") as stream:
        return hashlib.file_digest(stream, "sha256").hexdigest() == artifact["sha256"]


def unique_fields(pairs):
    result = dict(pairs)
    if len(result) != len(pairs):
        raise ValueError("duplicate evidence field")
    return result


def net_t01_coverage(results):
    """Check physical BLE observations from hash-bound trial results."""
    required = {(pair, mode)
                for pair in (("android", "android"), ("android", "ios"), ("ios", "ios"))
                for mode in ("foreground", "background", "screen-lock")}
    covered = set()
    for result in results:
        if not isinstance(result, dict) or result.get("schema") != "securemesh.net-t01.v1":
            return False
        runs = result.get("runs")
        if not isinstance(runs, list) or not runs:
            return False
        for run in runs:
            if not isinstance(run, dict):
                return False
            phones = run.get("phones")
            if not isinstance(phones, list) or len(phones) != 2 or not all(
                isinstance(phone, dict) and phone.get("kind") == "physical-phone"
                and phone.get("platform") in ("android", "ios") and phone.get("ip_available") is False
                for phone in phones
            ):
                return False
            pair = tuple(sorted(phone["platform"] for phone in phones))
            mode = run.get("mode")
            actions = run.get("manual_transfer_actions")
            if (not isinstance(mode, str) or (pair, mode) not in required
                    or run.get("transports_used") != ["ble"] or run.get("already_trusted") is not True
                    or run.get("queued_out_of_range") is not True or run.get("brought_into_range") is not True
                    or type(actions) is not int or actions != 0):
                return False
            ids = []
            for field in ("accepted_ids", "stored_ids", "decrypted_ids"):
                values = run.get(field)
                if (not isinstance(values, list) or not values
                        or not all(isinstance(value, str) and re.fullmatch(r"test-[A-Za-z0-9_-]+", value)
                                   for value in values)
                        or len(set(values)) != len(values)):
                    return False
                ids.append(set(values))
            if ids[0] != ids[1] or ids[0] != ids[2]:
                return False
            covered.add((pair, mode))
    return covered == required


def lab_id(value):
    return isinstance(value, str) and re.fullmatch(r"[a-zA-Z0-9_-]+", value) is not None


def net_t03_run(run):
    """Check one eligible message's observed forward hops, durability and return ACK."""
    if not isinstance(run, dict):
        return None
    sender, recipient = run.get("sender"), run.get("recipient")
    message, digest = run.get("message_id"), run.get("inner_sha256")
    if (not all(lab_id(v) for v in (sender, recipient, message)) or sender == recipient
            or not isinstance(digest, str) or not re.fullmatch(r"[0-9a-f]{64}", digest)
            or type(run.get("manual_transfer_actions")) is not int or run["manual_transfer_actions"] != 0
            or run.get("stored_ids") != [message] or run.get("decrypted_ids") != [message]
            or run.get("visible_ids") != [message]):
        return None
    hops = run.get("hops")
    if not isinstance(hops, list) or not hops:
        return None
    route = [sender]
    transports = set()
    last_end = -1
    for hop in hops:
        if not isinstance(hop, dict):
            return None
        start, end = hop.get("contact_start"), hop.get("contact_end")
        if (hop.get("from") != route[-1] or not lab_id(hop.get("to")) or hop["to"] in route
                or type(start) is not int or type(end) is not int or not last_end < start <= end
                or hop.get("message_id") != message or hop.get("inner_sha256") != digest
                or hop.get("transport") not in ("ble", "wifi", "ip")):
            return None
        route.append(hop["to"])
        transports.add(hop["transport"])
        last_end = end
    if route[-1] != recipient:
        return None
    relays = route[1:-1]
    if relays and run.get("endpoints_in_range") is not False:
        return None
    inspections = run.get("relay_inspections")
    if not isinstance(inspections, dict) or set(inspections) != set(relays):
        return None
    restarted = False
    for index, relay in enumerate(relays):
        result = inspections[relay]
        if (not isinstance(result, dict) or result.get("consented") is not True
                or result.get("mls_member") is not False or result.get("chat_keys_found") is not False
                or result.get("plaintext_found") is not False or result.get("decrypted") is not False):
            return None
        if "restarted_at" in result:
            tick = result["restarted_at"]
            if type(tick) is not int or not hops[index]["contact_end"] < tick < hops[index+1]["contact_start"]:
                return None
            restarted = True
    ack = run.get("ack")
    if (not isinstance(ack, dict) or ack.get("issued_by") != recipient or ack.get("message_id") != message
            or ack.get("context_verified_by") != sender or ack.get("authenticated") is not True
            or ack.get("after_durable_ingest") is not True
            or ack.get("sender_delivered_before_ack") is not False or ack.get("sender_delivered_after_ack") is not True):
        return None
    back = ack.get("route")
    if (not isinstance(back, list) or len(back) < 2 or not all(lab_id(node) for node in back)
            or back[0] != recipient or back[-1] != sender or len(set(back)) != len(back)):
        return None
    instances = run.get("client_instances")
    if (not isinstance(instances, dict) or set(instances) != set(route + back)
            or not all(lab_id(instance) for instance in instances.values())
            or len(set(instances.values())) != len(instances)):
        return None
    return (len(relays), restarted, bool(relays) and back != route[::-1],
            bool(relays) and len(transports) > 1)


def net_t03_coverage(results):
    lengths = set()
    restart = alternate = mixed = False
    for result in results:
        if not isinstance(result, dict) or result.get("schema") != "securemesh.net-t03.v1":
            return False
        runs = result.get("runs")
        if not isinstance(runs, list) or not runs:
            return False
        for run in runs:
            coverage = net_t03_run(run)
            if coverage is None:
                return False
            relays, restarted, alternate_ack, mixed_forward = coverage
            lengths.add(min(relays, 3))
            restart |= restarted
            alternate |= alternate_ack
            mixed |= mixed_forward
    return lengths == {0, 1, 2, 3} and restart and alternate and mixed


def addendum_evidence(row, root):
    """Version 1 receipt: requirement_id, commit, environment, platform,
    build {id, path, sha256} and tests [{argv, exit_code, artifacts: [{path, sha256}]}].
    build.path identifies retained build bytes or their reproducible build manifest.
    Paths are relative to the repository. Commands are observations and never executed.
    """
    sha = row["Commit"]
    if not re.fullmatch(r"[a-f0-9]{40}", sha):
        return False
    path = checked_path(root, row["Evidence"])
    # The receipt may be committed after the build. Its committed content anchors
    # the recorded artifact hashes independently of working-tree modifications.
    stored = subprocess.run(["git", "show", "HEAD:" + row["Evidence"]], cwd=root,
                            stdout=subprocess.PIPE, stderr=subprocess.DEVNULL)
    if stored.returncode or stored.stdout.decode("utf-8").replace("\r\n", "\n") != path.read_text(encoding="utf-8"):
        return False
    kind = subprocess.run(["git", "cat-file", "-t", sha], cwd=root, capture_output=True)
    if kind.stdout.strip() != b"commit" or subprocess.run(
        ["git", "merge-base", "--is-ancestor", sha, "HEAD"], cwd=root,
        stderr=subprocess.DEVNULL,
    ).returncode:
        return False
    doc = json.loads(stored.stdout, object_pairs_hook=unique_fields)
    if not isinstance(doc, dict):
        return False
    build = doc.get("build")
    if (type(doc.get("version")) is not int or doc["version"] != 1
            or doc.get("requirement_id") != row["ID"] or doc.get("commit") != sha
            or doc.get("environment") != row["Environment"]
            or not isinstance(doc.get("platform"), str) or not doc["platform"].strip()
            or not checked_artifact(root, build, path)
            or not isinstance(build.get("id"), str) or not build["id"].strip()):
        return False
    tests = doc.get("tests")
    if not isinstance(tests, list) or not tests:
        return False
    coverage_check = {"NET-T01": net_t01_coverage, "NET-T03": net_t03_coverage}.get(row["ID"])
    net_results = []
    for test in tests:
        if not isinstance(test, dict):
            return False
        argv, artifacts = test.get("argv"), test.get("artifacts")
        if (type(test.get("exit_code")) is not int or test["exit_code"] != 0
                or not isinstance(argv, list) or not argv
                or not all(isinstance(arg, str) for arg in argv) or not argv[0].strip()
                or not isinstance(artifacts, list) or not artifacts
                or not all(checked_artifact(root, a, path) and a["path"] != build["path"] for a in artifacts)):
            return False
        if coverage_check:
            for artifact in artifacts:
                if artifact.get("role") == row["ID"].lower() + "-runs":
                    content = checked_path(root, artifact["path"]).read_bytes()
                    if hashlib.sha256(content).hexdigest() != artifact["sha256"]:
                        return False
                    net_results.append(json.loads(content, object_pairs_hook=unique_fields))
    return coverage_check(net_results) if coverage_check else True


def pending(rows, stage, root):
    gaps = []
    for row in rows:
        if row["Stage"] not in STAGES[stage]:
            continue
        if row["Status"] != "PASS":
            gaps.append((row["ID"], row["Status"]))
            continue
        try:
            if re.fullmatch(r"PQ-(?:0[1-9]|1[0-3])|NET-T(?:0[1-9]|1[0-9]|2[0-4])", row["ID"]):
                valid = (row["ExitCode"] == "0" and row["Environment"].strip()
                         and addendum_evidence(row, root.resolve()))
            else:
                path = (root / row["Evidence"]).resolve()
                sha = row["Commit"]
                valid = (row["ExitCode"] == "0" and row["Environment"].strip()
                         and path.is_relative_to(root) and path.is_file() and path.stat().st_size > 0
                         and re.fullmatch(r"[a-f0-9]{7,40}", sha)
                         and subprocess.run(["git", "cat-file", "-e", sha + "^{commit}"], cwd=root,
                                            stderr=subprocess.DEVNULL).returncode == 0)
        except (OSError, ValueError, RuntimeError):
            valid = False
        if not valid:
            gaps.append((row["ID"], "INSUFFICIENT_EVIDENCE"))
    return gaps


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--stage", choices=STAGES, default="full")
    stage = parser.parse_args().stage
    # Check every original ID, platform, stage and criterion before filtering.
    subprocess.run([sys.executable, ROOT/"tools/check_requirements.py"], check=True)
    with (ROOT/"reports/V3_ACCEPTANCE_MATRIX.csv").open(newline="", encoding="utf-8") as file:
        gaps = pending(csv.DictReader(file), stage, ROOT)
    print(f"V3 {stage}: {len(gaps)} open. " + ", ".join(f"{key}={status}" for key,status in gaps))
    return int(bool(gaps))


if __name__ == "__main__":
    sys.exit(main())
