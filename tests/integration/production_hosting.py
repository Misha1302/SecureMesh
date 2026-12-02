"""Start the candidate in Production on loopback. Resend uses a disposable unreadable-to-outsiders key; no mail is queued."""
from contextlib import contextmanager
import http.client
import json
import os
from pathlib import Path
import resource
import secrets
import socket
import subprocess
import tempfile
import time

from readiness_recovery import ROOT, postgres


@contextmanager
def process(dll, env, logfile):
    with logfile.open("wb") as stream:
        api = subprocess.Popen(["dotnet", str(dll)], stdout=stream, stderr=subprocess.STDOUT, env=env)
        try:
            yield api
        finally:
            if api.poll() is None:
                api.terminate()
                api.wait(15)


def request(port, path, headers=None, source="127.0.0.1"):
    client = http.client.HTTPConnection("127.0.0.1", port, timeout=5, source_address=(source, 0))
    try:
        client.request("GET", path, headers={"Host": "api.securemesh.test", **(headers or {})})
        response = client.getresponse()
        return response.status, response.read()
    finally:
        client.close()


def main():
    resource.setrlimit(resource.RLIMIT_CORE, (0, 0))
    dll = ROOT / "src/SecureMesh.Api/bin/Debug/net10.0/SecureMesh.Api.dll"
    validator = Path(os.environ.get("SECUREMESH_CRYPTO_BIN", ROOT / "src/crypto_core/target/debug/securemesh-crypto")).resolve(strict=True)
    with postgres() as (_, connection), tempfile.TemporaryDirectory() as work:
        root = Path(work)
        connection += ";Database=postgres"
        secret = "re_" + secrets.token_urlsafe(24)
        (root / "db").write_text(connection)
        (root / "mail").write_text(secret)
        for name in ("db", "mail"):
            (root / name).chmod(0o400)
        with socket.create_server(("127.0.0.1", 0)) as probe:
            port = probe.getsockname()[1]
        env = dict(os.environ, ASPNETCORE_ENVIRONMENT="Production", ASPNETCORE_URLS=f"http://127.0.0.1:{port}",
                   AllowedHosts="api.securemesh.test", BrowserClientOrigin="https://app.securemesh.test",
                   KeyPackageValidator=str(validator), StateDirectory=str(root), DataProtection__ApplicationDiscriminator="test.fixture",
                   ConnectionStrings__DatabaseFile=str(root/"db"), VerificationEmail__Provider="Resend",
                   VerificationEmail__From="auth@securemesh.test", VerificationEmail__ApiKeyFile=str(root/"mail"),
                   Production__TrustedProxy="127.0.0.1")
        for key, value in (("VerificationEmail__Provider","Mailpit"), ("Production__TrustedProxy","*"),
                           ("AllowedHosts","*"), ("EnableLegacyConversationBootstrap","true"),
                           ("EnableLabAccountRemoval","true"), ("BrowserClientOrigin","http://app.securemesh.test"),
                           ("VerificationEmail__ApiKeyFile",str(root/"absent")), ("KeyPackageValidator",str(root/"missing")),
                           ("ConnectionStrings__Database","invalid")):
            with process(dll, env | {key: value}, root/"log") as app:
                assert app.wait(10) != 0, key
            assert secret not in (root/"log").read_text()
        (root / "mail").chmod(0o444)
        with process(dll, env, root/"log") as app:
            assert app.wait(10) != 0, "world-readable production secret accepted"
        (root / "mail").chmod(0o400)
        with process(dll, env, root/"log") as app:
            for _ in range(160):
                assert app.poll() is None, "Production startup failed"
                try:
                    code, body = request(port, "/health/ready")
                    if code == 200 and json.loads(body)["status"] == "ready":
                        break
                except OSError:
                    pass
                time.sleep(.2)
            else:
                raise TimeoutError("Production readiness")
            forwarded = {"X-Forwarded-Proto":"https","X-Forwarded-For":"192.0.2.1"}
            assert request(port, "/v1/users/me")[0] == 403
            assert request(port, "/v1/users/me", forwarded, "127.0.0.2")[0] == 403
            assert request(port, "/v1/users/me", forwarded | {"X-Forwarded-Proto":"http"})[0] == 403
            assert request(port, "/v1/users/me", forwarded)[0] == 401
            assert request(port, "/v1/users/me", forwarded | {"Host":"incorrect.test"})[0] == 400
            statuses = [request(port,"/v1/users/me",forwarded)[0] for _ in range(121)]
            assert 429 in statuses and 401 in statuses and set(statuses) <= {401,429}
            assert request(port, "/v1/users/me", forwarded | {"X-Forwarded-For":"192.0.2.2"})[0] == 401
        raw = (root/"log").read_text()
        assert secret not in raw and connection not in raw
        print("PASS Production + PostgreSQL migrations, readiness, 10 startup refusal cases, exact ingress and HTTPS, auth, host checks, client-isolated rate limits, credentials absent from diagnostics. SMTP delivery not exercised.")


if __name__ == "__main__":
    main()
