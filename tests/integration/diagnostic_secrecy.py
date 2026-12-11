"""AT-021: exercise registration and a recoverable storage error in an owned API/PG fixture."""
import json
import os
from pathlib import Path
import secrets
import socket
import subprocess
import tempfile
import urllib.error
import urllib.request
from xml.etree import ElementTree

from readiness_recovery import ROOT, await_ready, docker, postgres


def register(origin, markers):
    req = urllib.request.Request(
        origin + "/v1/auth/register?q=" + markers["query"],
        data=json.dumps({k: markers[k] for k in ("username", "email", "password")}).encode(),
        headers={"Content-Type": "application/json", "Authorization": "Bearer " + markers["bearer"]},
    )
    try:
        with urllib.request.urlopen(req, timeout=15) as result:
            return result.status, result.read()
    except urllib.error.HTTPError as error:
        return error.code, error.read()


def present(source, markers):
    # JSON console can escape ordinary Base64 characters, e.g. '+' as a Unicode escape.
    parts = [source]
    for line in source.splitlines():
        try:
            event = json.loads(line)
        except ValueError:
            continue
        parts.append(json.dumps(event, ensure_ascii=False))
    text = "\n".join(parts)
    return {name for name, value in markers.items() if value in text}


def check_events(output):
    events = [json.loads(line) for line in output.splitlines() if line.strip()]
    raw_scopes = sum(1 for e in events if e.get("Scopes"))
    if raw_scopes:
        raise AssertionError("Raw API request scopes must stay out of JSON console events")
    warnings = [e for e in events if e.get("State", {}).get("{OriginalFormat}") ==
                "Storage operation failed ({Type}, SQLSTATE {State}, transient {Transient})."]
    if len(warnings) != 1:
        raise AssertionError("Expected one structured API storage warning for the request")
    e = warnings[0]
    state = e["State"]
    if (e.get("LogLevel") != "Warning" or e.get("Exception") or
            not state.get("Type") or not state.get("State") or
            not isinstance(state.get("Transient"), bool)):
        raise AssertionError("Missing or unexpected diagnostic context in storage warning")
    return len(events), raw_scopes


def main():
    with tempfile.TemporaryDirectory() as temp, postgres() as (container, connection), socket.socket() as smtp:
        root = Path(temp)
        # Keep test mail local and undelivered by reserving a port without listening.
        smtp.bind(("127.0.0.1", 0))
        with socket.create_server(("127.0.0.1", 0)) as bound:
            origin = f"http://127.0.0.1:{bound.getsockname()[1]}"
        markers = {key: secrets.token_hex(14) for key in ("username", "password", "bearer", "query")}
        markers["email"] = secrets.token_hex(10) + "@securemesh.test"
        markers["database_password"] = next(s[9:] for s in connection.split(";") if s.startswith("Password="))
        dll = ROOT / "src/SecureMesh.Api/bin/Debug/net10.0/SecureMesh.Api.dll"
        env = dict(os.environ, ASPNETCORE_ENVIRONMENT="Development", StateDirectory=temp,
                   # Exercise the privacy boundary even with an explicit formatter override.
                   Logging__Console__FormatterOptions__IncludeScopes="true",
                   ConnectionStrings__Database=connection, VerificationEmail__Provider="Mailpit",
                   VerificationEmail__MailpitPort=str(smtp.getsockname()[1]))
        with (root / "out").open("xb") as out, (root / "err").open("xb") as err:
            with subprocess.Popen(["dotnet", str(dll), "--urls", origin], env=env, cwd=temp,
                                  stdout=out, stderr=err) as proc:
                try:
                    await_ready(origin, proc)
                    if register(origin, markers) != (202, b""):
                        raise AssertionError("Expected successful test registration")
                    keys = list((root / "cursor-keys").glob("key-*.xml"))
                    if len(keys) != 1:
                        raise AssertionError("Expected one fresh Data Protection key")
                    value = ElementTree.parse(keys[0]).findtext(".//masterKey/value")
                    if not value or len(value) < 32:
                        raise AssertionError("Missing disposable protection key marker")
                    markers["protection_key"] = value
                    docker("stop", "-t", "5", container)
                    status, body = register(origin, markers)
                    if status != 503 or json.loads(body) != {"code": "STORAGE_UNAVAILABLE"}:
                        raise AssertionError("Expected a bounded storage error")
                finally:
                    proc.terminate()
                    try:
                        proc.wait(timeout=10)
                    except subprocess.TimeoutExpired:
                        proc.kill()
                        raise
        sources = {"api_stdout": (root / "out").read_text(), "api_stderr": (root / "err").read_text()}
        pg = subprocess.run(["docker", "logs", container], check=True, capture_output=True, text=True, timeout=10)
        sources.update(postgres_stdout=pg.stdout, postgres_stderr=pg.stderr)
        if "database system is shut down" not in pg.stdout + pg.stderr:
            raise AssertionError("Missing PostgreSQL shutdown control")
        matches = {}
        for name, source in sources.items():
            hits = present(source, markers)
            if hits:
                raise AssertionError(f"Sensitive fields in {name}: {sorted(hits)}")
            matches[name] = len(hits)
        for name, value in markers.items():
            control = json.dumps({"deliberate_scanner_control": value}).replace("+", r"\u002B")
            if name not in present(control, markers):
                raise AssertionError(f"Scanner missed control for {name}")
        events, raw_scopes = check_events(sources["api_stdout"])
        # marker_matches is summed over every captured source, not assumed: a scanner that
        # silently stops matching would otherwise still report zero and look like a pass.
        print(json.dumps(dict(api_events=events, category_controls=len(markers),
                              sources={k: len(v.encode()) for k, v in sources.items()},
                              http=[202, 503], marker_matches=sum(matches.values()),
                              marker_matches_by_source=matches,
                              raw_console_scopes=raw_scopes)))


if __name__ == "__main__":
    main()
