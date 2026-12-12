"""Measure local readiness and restart only a PostgreSQL container created by this test."""
import concurrent.futures
from contextlib import contextmanager
import json
import math
import os
from pathlib import Path
import secrets
import socket
import subprocess
import tempfile
import time
import urllib.error
import urllib.request

ROOT = Path(__file__).resolve().parents[2]
POSTGRES = "postgres:17-bookworm@sha256:665dc7b37ac52a17e298511414c21d23ffa4e6a6ef6225b3e5d59c7afb35e994"


def docker(*args, env=None):
    return subprocess.check_output(["docker", *args], text=True, env=env, timeout=60).strip()


@contextmanager
def postgres():
    password = secrets.token_urlsafe(24)
    # Docker can allocate a different ephemeral host port across stop/start.
    with socket.create_server(("127.0.0.1", 0)) as probe:
        port = probe.getsockname()[1]
    container = docker("run", "-d", "--pull=never", "-e", "POSTGRES_PASSWORD",
                       "-p", f"127.0.0.1:{port}:5432", POSTGRES, env=dict(os.environ, POSTGRES_PASSWORD=password))
    try:
        for _ in range(100):
            probe = subprocess.run(["docker", "exec", container, "pg_isready", "-h", "127.0.0.1"],
                                   capture_output=True, timeout=5)
            if probe.returncode == 0:
                break
            time.sleep(.2)
        else:
            raise TimeoutError("fixture PostgreSQL startup")
        yield container, f"Host=127.0.0.1;Port={port};Username=postgres;Password={password};Timeout=2;Maximum Pool Size=2"
    finally:
        docker("rm", "-fv", container)


def request(origin, path):
    try:
        with urllib.request.urlopen(origin + "/health/" + path, timeout=5) as response:
            return response.status, json.load(response)
    except urllib.error.HTTPError as error:
        return error.code, None


def await_ready(origin, process):
    start = time.monotonic()
    while time.monotonic() - start < 45:
        if process.poll() is not None:
            raise RuntimeError("owned API exited")
        try:
            if request(origin, "ready") == (200, {"status": "ready"}):
                return round(time.monotonic() - start, 3)
        except OSError:
            pass
        time.sleep(.2)
    raise TimeoutError("readiness deadline")


def sample(origin, workers, count):
    def observe(_):
        start = time.perf_counter()
        status, body = request(origin, "ready")
        if (status, body) != (200, {"status": "ready"}):
            raise AssertionError(f"unexpected readiness result {status}")
        return 1000 * (time.perf_counter() - start)

    start = time.perf_counter()
    with concurrent.futures.ThreadPoolExecutor(workers) as pool:
        latencies = sorted(pool.map(observe, range(count)))
    return dict(concurrency=workers, count=count, errors=0,
                requests_per_second=round(count / (time.perf_counter() - start), 2),
                latency_ms={f"p{p}": round(latencies[math.ceil(count * p / 100) - 1], 2)
                            for p in (50, 95, 99)})


def main():
    with postgres() as (container, connection), tempfile.TemporaryDirectory() as state:
        with socket.create_server(("127.0.0.1", 0)) as probe:
            origin = f"http://127.0.0.1:{probe.getsockname()[1]}"
        dll = ROOT / "src/SecureMesh.Api/bin/Debug/net10.0/SecureMesh.Api.dll"
        env = dict(os.environ, ASPNETCORE_ENVIRONMENT="Development", StateDirectory=state,
                   ConnectionStrings__Database=connection, VerificationEmail__Provider="Mailpit")
        with subprocess.Popen(["dotnet", str(dll), "--urls", origin], env=env, cwd=state,
                              stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL) as process:
            try:
                await_ready(origin, process)
                measurements = [sample(origin, concurrency, 32) for concurrency in (1, 4)]
                # Continue legitimate requests across multiple idle mail-worker sweeps.
                for _ in range(8):
                    time.sleep(.25)
                    sample(origin, 4, 4)
                docker("stop", "-t", "5", container)
                live, live_body = request(origin, "live")
                unavailable, _ = request(origin, "ready")
                if live != 200 or live_body != {"status": "live", "productionApproved": False} or unavailable != 503:
                    raise AssertionError(f"unexpected outage probes live={live}, ready={unavailable}")
                start = time.monotonic()
                docker("start", container)
                await_ready(origin, process)
                restored, body = request(origin, "ready")
                if restored != 200 or body != {"status": "ready"}:
                    raise AssertionError(f"readiness changed after recovery: {restored}")
                print(json.dumps(dict(samples=measurements, live_during_outage=live,
                                      ready_during_outage=unavailable, ready_after_restart=restored,
                                      recovery_seconds=round(time.monotonic() - start, 3)), indent=2))
            finally:
                process.terminate()
                try:
                    process.wait(timeout=10)
                except subprocess.TimeoutExpired:
                    process.kill()


if __name__ == "__main__":
    main()
