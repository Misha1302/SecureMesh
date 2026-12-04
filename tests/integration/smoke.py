#!/usr/bin/env python3
import json
import os
import re
import subprocess
import tempfile
import time
import urllib.request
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
                origin = None
                for attempt in range(100):
                    if p.poll() is not None: raise RuntimeError(f'API stopped; inspect {logfile}')
                    if origin is None:
                        origin = listening_origin(logfile)
                    if origin:
                        try:
                            with urllib.request.urlopen(origin+'/health/ready',timeout=1) as r:
                                if json.load(r).get('status') != 'ready':
                                    raise ValueError('unexpected readiness response')
                            break
                        except OSError:
                            pass
                    time.sleep(.1)
                else: raise RuntimeError(f'readiness timeout; inspect {logfile}')
            finally:
                p.terminate(); p.wait(timeout=10)
        logfile.unlink()
    print('PASS: API build; real PostgreSQL readiness; EF migration; restart and migration idempotence.')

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
            address = entry['State']['address']
            if re.fullmatch(r'http://127\.0\.0\.1:[1-9][0-9]{0,4}', address):
                return address
    return None


if __name__=='__main__': main()
