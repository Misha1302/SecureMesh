"""Actual HTTPS/PG relay issuance; no TURN service or real user data required."""
import base64
import hashlib
import hmac
import json
import os
from pathlib import Path
import secrets
import subprocess
import tempfile
import time
import uuid
import urllib.error
import urllib.request

import delivery as d
from directory import establish
from local_services import database, postgres


def issue_relay(group, token, expected=200):
    # Never include a successful response body in a failed negative assertion:
    # it contains a live ephemeral bearer credential.
    headers = {'Authorization': 'Bearer ' + token} if token else {}
    request = urllib.request.Request(d.BASE + f'/v1/conversations/{group}/call-relay',
                                     method='POST', headers=headers)
    try:
        with urllib.request.urlopen(request, context=d.TLS, timeout=10) as response:
            status, body = response.status, response.read()
    except urllib.error.HTTPError as error:
        status, body = error.code, error.read()
    assert status == expected, f'Relay issuance: expected HTTP {expected}, received {status}'
    return json.loads(body)


def reject_invalid_startup(folder):
    short = folder / 'short-secret'; short.write_bytes(b'bad')
    newline = folder / 'newline-secret'; newline.write_bytes(b'A' * 32 + b'\n')
    absent = folder / 'private-operator-secret-path'
    cases = [(str(absent), 'turn:127.0.0.1:34783?transport=udp'),
             (str(short), 'turn:127.0.0.1:34783?transport=udp'),
             (str(newline), 'turn:127.0.0.1:34783?transport=udp'),
             (str(short), 'stun:127.0.0.1:34783')]
    for file, url in cases:
        environment = dict(os.environ, ASPNETCORE_ENVIRONMENT='Development',
                           ConnectionStrings__Database='Host=127.0.0.1;Port=9;Database=unused;Username=unused',
                           StateDirectory=str(folder), CallRelay__SecretFile=file, CallRelay__Urls__0=url)
        result = subprocess.run(['dotnet', str(d.ROOT / 'src/SecureMesh.Api/bin/Debug/net10.0/SecureMesh.Api.dll'),
                                 '--urls', 'https://127.0.0.1:35269'], cwd=d.ROOT, env=environment,
                                capture_output=True, text=True, timeout=15)
        assert result.returncode != 0, 'Invalid relay configuration must reject API startup'
        output = result.stdout + result.stderr
        assert 'Invalid call relay' in output, 'Expected relay configuration rejection'
        assert file not in output, 'Operator secret path must not appear in startup errors'


def run():
    d.BASE = 'https://127.0.0.1:' + os.getenv('SECUREMESH_TEST_RELAY_PORT', '35249')
    with tempfile.TemporaryDirectory(dir=d.ROOT / '.local') as tmp, database() as db:
        folder = Path(tmp)
        reject_invalid_startup(folder)
        secret = secrets.token_hex(32).encode()
        secret_file = folder / 'turn-secret'
        secret_file.write_bytes(secret)
        secret_file.chmod(0o600)
        os.environ['CallRelay__SecretFile'] = str(secret_file)
        os.environ['CallRelay__Urls__0'] = 'turn:127.0.0.1:34783?transport=udp'
        with d.Server(db, legacy_bootstrap=False):
            alice, bob, outsider = [d.account(folder) for _ in range(3)]
            alice['device'].pin(bob['device'])
            bob['device'].pin(alice['device'])
            group = establish(alice, bob)
            route = f'/v1/conversations/{group}/call-relay'
            token = alice['session']['accessToken']
            def issue(expected=200, token=token):
                return issue_relay(group, token, expected)
            issue(401, None)
            issue(403, outsider['session']['accessToken'])
            pending = d.login(alice['username'], alice['password'], d.Device(folder))
            issue(403, pending['accessToken'])
            issue_relay(uuid.uuid4(), token, 403)
            block = f'/v1/conversations/{group}/message-block'
            d.request(block, token=bob['session']['accessToken'], method='PUT')
            issue(409)
            d.request(block, token=bob['session']['accessToken'], method='DELETE')
            postgres('psql', '-U', 'securemesh', '-d', db, '-v', 'ON_ERROR_STOP=1', '-qc',
                     f"UPDATE conversations SET account_removed=true WHERE id='{uuid.UUID(group)}'")
            issue(409)
            postgres('psql', '-U', 'securemesh', '-d', db, '-v', 'ON_ERROR_STOP=1', '-qc',
                     f"UPDATE conversations SET account_removed=false WHERE id='{uuid.UUID(group)}'")
            result = issue()
            assert result['version'] == 1 and result['policy'] == 'relay'
            assert 1790 <= result['expiresAt'] - int(time.time()) <= 1800
            server, = result['iceServers']
            assert server['urls'] == ['turn:127.0.0.1:34783?transport=udp']
            assert server['username'].startswith(str(result['expiresAt']) + ':')
            assert server['credential'] == base64.b64encode(hmac.digest(secret, server['username'].encode(), hashlib.sha1)).decode()
            # Never include the actual credential in evidence/logs.
            for _ in range(11):
                issue()
            issue(429)
            # Durable budget remains enforced across API restart below.
        with d.Server(db, legacy_bootstrap=False):
            issue(429)
            postgres('psql', '-U', 'securemesh', '-d', db, '-v', 'ON_ERROR_STOP=1', '-qc',
                     "UPDATE call_relay_budgets SET window_start=now()-interval '6 minutes'")
            issue()
            # Current revocation invalidates previously authenticated sessions.
            postgres('psql', '-U', 'securemesh', '-d', db, '-v', 'ON_ERROR_STOP=1', '-qc',
                     f"UPDATE devices SET revoked=true WHERE id='{uuid.UUID(alice['device'].identity)}'")
            issue(401)
        del os.environ['CallRelay__SecretFile']
        del os.environ['CallRelay__Urls__0']
        with d.Server(db, legacy_bootstrap=False):
            # Bob's group is stale following Alice's revocation: authorization
            # rejects it before reporting unconfigured relay infrastructure.
            issue(409, bob['session']['accessToken'])
            carol, dan = [d.account(folder) for _ in range(2)]
            carol['device'].pin(dan['device'])
            dan['device'].pin(carol['device'])
            fresh_group = establish(carol, dan)
            issue_relay(fresh_group, carol['session']['accessToken'], 503)
    print(json.dumps({'httpsApi': True, 'temporaryCredentialMatchesCoturnRest': True,
                      'pendingOutsiderRevokedDenied': True, 'durableBudgetAndRestart': True,
                      'invalidConfigurationRejectsStartup': True, 'turnMediaTested': False, 'productionApproved': False}))


if __name__ == '__main__':
    run()
