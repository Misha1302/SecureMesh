#!/usr/bin/env python3
import json
import os
import re
import subprocess
import tempfile
import time
import urllib.request
import urllib.error
from pathlib import Path

import local_services

ROOT=Path(__file__).resolve().parents[2]

def main():
    subprocess.run(['dotnet','build','src/SecureMesh.Api','--no-restore'],cwd=ROOT,check=True)
    subprocess.run(['docker','compose','up','-d','--wait','db'],cwd=ROOT,check=True)
    with local_services.database() as database:
        check_restart(database)

def check_restart(database):
    password=dict(line.split('=',1) for line in (ROOT/'.env').read_text().splitlines())['SECUREMESH_DB_PASSWORD']
    env=dict(os.environ, ASPNETCORE_ENVIRONMENT='Development',
             ConnectionStrings__Database=f'Host=127.0.0.1;Port={local_services.database_port()};Database={database};Username=securemesh;Password={password}')
    # Restart validates migration idempotence against the same persistent database.
    for _ in range(2):
        with tempfile.NamedTemporaryFile(dir=ROOT/'.local', prefix='api-smoke-', suffix='.log', delete=False) as log:
            logfile = Path(log.name)
            p=subprocess.Popen(['dotnet','src/SecureMesh.Api/bin/Debug/net10.0/SecureMesh.Api.dll','--urls','http://127.0.0.1:0'],cwd=ROOT,env=env,stdout=log,stderr=log)
            try:
                wait_ready(p, logfile)
            finally:
                stop_child(p)
        logfile.unlink()
    print('PASS: API build; real PostgreSQL readiness; EF migration; restart and migration idempotence.')

class _NoRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, request, response, code, message, headers, new_url):
        return None


def wait_ready(process, logfile, timeout=60):
    # This budget covers fresh database migrations and process startup only.
    # It never changes message latency or network acceptance thresholds.
    deadline = time.monotonic() + timeout
    origin = None
    opener = urllib.request.build_opener(urllib.request.ProxyHandler({}), _NoRedirect())
    while (remaining := deadline - time.monotonic()) > 0:
        if process.poll() is not None:
            raise RuntimeError(f'API stopped; inspect {logfile}')
        if origin is None:
            origin = listening_origin(logfile)
        if origin:
            url = origin + '/health/ready'
            try:
                with opener.open(url, timeout=min(2, remaining)) as response:
                    body = json.load(response)
                    if (response.status != 200 or response.geturl() != url
                            or not isinstance(body, dict) or body.get('status') != 'ready'):
                        raise RuntimeError('Unexpected API readiness response')
                # A child which exited during the probe cannot borrow another
                # process's readiness response at the same address.
                if process.poll() is not None:
                    raise RuntimeError(f'API stopped during readiness; inspect {logfile}')
                if time.monotonic() >= deadline:
                    raise RuntimeError(f'readiness timeout; inspect {logfile}')
                return origin
            except urllib.error.HTTPError as error:
                error.close()
                if error.code != 503:
                    raise RuntimeError(f'Unexpected API readiness HTTP {error.code}') from None
            except OSError:
                pass
        remaining = deadline - time.monotonic()
        if remaining > 0:
            time.sleep(min(.1, remaining))
    raise RuntimeError(f'readiness timeout; inspect {logfile}')


def stop_child(process, timeout=10):
    # Only the owned Popen child is signalled, never a port owner or process group.
    if process.poll() is not None:
        return
    process.terminate()
    try:
        process.wait(timeout=timeout)
    except subprocess.TimeoutExpired:
        process.kill()
        process.wait(timeout=timeout)


def listening_origin(logfile):
    # Only the process under test can publish this address in its own stdout.
    for line in logfile.read_bytes().splitlines(keepends=True):
        if not line.endswith(b'\n'):
            continue
        try:
            entry = json.loads(line)
        except (ValueError, UnicodeDecodeError):
            continue
        if not isinstance(entry, dict):
            continue
        if entry.get('Category') == 'Microsoft.Hosting.Lifetime' and entry.get('EventId') == 14:
            state = entry.get('State')
            address = state.get('address') if isinstance(state, dict) else None
            if (isinstance(address, str)
                    and re.fullmatch(r'http://127\.0\.0\.1:[1-9][0-9]{0,4}', address)
                    and int(address.rsplit(':', 1)[1]) <= 65535):
                return address
    return None


if __name__=='__main__': main()
