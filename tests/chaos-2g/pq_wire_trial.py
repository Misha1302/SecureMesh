"""Measure bidirectional authenticated MLS frames on a disposable Linux netem route."""

import argparse
import hashlib
import ipaddress
import json
import math
import os
from pathlib import Path
import platform
import resource
import subprocess
import time
import uuid

ROOT = Path(__file__).resolve().parents[2]


def docker(*args):
    return subprocess.check_output(["docker", *args], text=True).strip()


def observed_delivery(output, count, batch, suite):
    records = [
        line.removeprefix("LINK_RESULT ")
        for line in output.splitlines()
        if line.startswith("LINK_RESULT ")
    ]
    if len(records) != 1:
        raise ValueError("expected exactly one MLS delivery result")
    record = json.loads(records[0])
    sample = {key: record[key] for key in
              ("received_a_ms", "received_b_ms", "mls_bytes", "frames_each_way", "max_batch",
               "group_suite_a", "group_suite_b")}
    for field in ("group_suite_a", "group_suite_b"):
        if type(sample[field]) is not int or sample[field] != suite:
            raise ValueError(f"{field} differs from requested MLS suite {suite}")
    timings = []
    for field in ("received_a_ms", "received_b_ms"):
        direction = sample[field]
        if (not isinstance(direction, list) or len(direction) != count
                or any(type(v) is not int or v < 0 for v in direction)):
            raise ValueError("invalid per-direction delivery samples")
        timings.extend(direction)
    frames = sample["frames_each_way"]
    if (type(sample["max_batch"]) is not int or sample["max_batch"] != batch
            or type(frames) is not int or not math.ceil(count / batch) <= frames <= count):
        raise ValueError("invalid batch mode or frame count")
    if type(sample["mls_bytes"]) is not int or sample["mls_bytes"] <= 0:
        raise ValueError("missing MLS byte count")
    timings.sort()
    for percentile in (50, 95, 99):
        sample[f"p{percentile}_ms"] = timings[math.ceil(percentile * len(timings) / 100) - 1]
    return sample


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "binary", type=Path, help="pq_interop_lab Cargo integration test executable"
    )
    parser.add_argument("--suite", type=int, choices=[1, 78, 82], required=True)
    parser.add_argument("--batch", type=int, choices=[1, 2], default=1)
    parser.add_argument("--profile", choices=["gprs", "severe"], required=True)
    parser.add_argument("--seed", choices=[7, 19, 41], type=int, required=True)
    parser.add_argument(
        "--count", type=int, default=200, choices=range(1, 201), metavar="1..200"
    )
    parser.add_argument(
        "--subnet", required=True, help="unused private IPv4 /28 for this trial"
    )
    parser.add_argument("--output", type=Path, required=True)
    args = parser.parse_args()
    network = ipaddress.IPv4Network(args.subnet)
    if not network.is_private or network.prefixlen != 28:
        parser.error("expected a private /28")
    if args.output.exists():
        parser.error("output already exists")
    binary = args.binary.resolve(strict=True)
    revision = subprocess.check_output(
        ["git", "-C", ROOT, "rev-parse", "HEAD"], text=True
    ).strip()
    name = "securemesh-pq-" + uuid.uuid4().hex
    gateway = str(network.network_address + 1)
    rate, rtt, loss, interval = (
        (20, 1500, 3, 1000) if args.profile == "gprs" else (10, 3000, 10, 1500)
    )
    configure = (ROOT / "tests/chaos-2g/configure.sh").read_text()
    docker("network", "create", "--internal", "--subnet", str(network), name)
    try:
        # Connect directly to the private bridge address on Linux. An internal
        # network needs neither a published host port nor an external route.
        container = docker(
            "run",
            "-d",
            "--network",
            name,
            "--cap-drop",
            "ALL",
            "--cap-add",
            "NET_ADMIN",
            "--security-opt",
            "no-new-privileges",
            "-e",
            "UPSTREAM_HOST=" + gateway,
            "securemesh-netem:local",
        )
        try:
            address = docker(
                "inspect",
                "--format",
                "{{range .NetworkSettings.Networks}}{{.IPAddress}}{{end}}",
                container,
            )
            # Container creation precedes Python binding the listener. Observe
            # LISTEN inside the namespace before applying seeded loss.
            docker(
                "exec",
                container,
                "sh",
                "-ec",
                'for i in $(seq 1 100); do ss -ltn | grep -q ":15090 " && exit 0; sleep .1; done; exit 1',
            )
            subprocess.run(
                [
                    "docker",
                    "exec",
                    "-i",
                    container,
                    "sh",
                    "-s",
                    "--",
                    str(rate),
                    str(rtt),
                    str(loss),
                    str(args.seed),
                ],
                input=configure,
                text=True,
                capture_output=True,
                check=True,
            )
            started = time.monotonic()
            cpu_before = resource.getrusage(resource.RUSAGE_CHILDREN)
            try:
                result = subprocess.run(
                    [
                        binary,
                        "--ignored",
                        "--exact",
                        "scheduled_hybrid_wire_delivery",
                        "--nocapture",
                    ],
                    env=dict(
                        os.environ,
                        SM_PQ_SUITE=str(args.suite),
                        SM_PQ_COUNT=str(args.count),
                        SM_PQ_BATCH=str(args.batch),
                        SM_PQ_BIND=gateway + ":5090",
                        SM_PQ_CONNECT=address + ":15090",
                        SM_PQ_INTERVAL_MS=str(interval),
                    ),
                    text=True,
                    stdout=subprocess.PIPE,
                    stderr=subprocess.STDOUT,
                    timeout=1600,
                )
                test_exit = result.returncode
                test_output = result.stdout
            except subprocess.TimeoutExpired as timeout:
                test_exit = None
                test_output = (timeout.stdout or b"").decode(errors="replace")
            elapsed = time.monotonic() - started
            cpu_after = resource.getrusage(resource.RUSAGE_CHILDREN)
            evidence = dict(
                driver_commit=revision,
                host=platform.system() + " " + platform.release() + " " + platform.machine(),
                exit_code=test_exit,
                trial_wall_seconds=round(elapsed, 3),
                trial_user_seconds=round(cpu_after.ru_utime - cpu_before.ru_utime, 3),
                trial_system_seconds=round(cpu_after.ru_stime - cpu_before.ru_stime, 3),
                suite=args.suite,
                profile=args.profile,
                seed=args.seed,
                messages_each_way=args.count,
                rate_kbit=rate,
                rtt_ms=rtt,
                loss_pct=loss,
                interval_ms=interval,
                plaintext_bytes=128,
                binary_sha256=hashlib.file_digest(
                    binary.open("rb"), "sha256"
                ).hexdigest(),
                qdisc=docker(
                    "exec", container, "tc", "-s", "qdisc", "show", "dev", "eth0"
                ),
                method="Scheduled pre-encrypted MLS frames through one full-duplex TCP proxy; elapsed through decryption",
            )
            try:
                if test_exit is None:
                    raise ValueError("MLS test exceeded 1600-second deadline")
                if test_exit != 0:
                    raise ValueError(f"MLS test exited {test_exit}")
                evidence.update(observed_delivery(test_output, args.count, args.batch, args.suite))
            except (KeyError, TypeError, ValueError) as error:
                evidence.update(status="FAIL", reason=str(error), requested_batch=args.batch,
                                test_output=test_output)
            with args.output.open("x") as output:
                output.write(json.dumps(evidence, indent=2) + "\n")
            if evidence.get("status") == "FAIL":
                raise RuntimeError(f"{evidence['reason']}; diagnostics in {args.output}")
            print(args.profile, args.seed, args.suite, evidence["p95_ms"], flush=True)
        finally:
            docker("rm", "-f", container)
    finally:
        docker("network", "rm", name)


if __name__ == "__main__":
    main()
