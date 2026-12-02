#!/usr/bin/env python3
import argparse
import json
import os
import subprocess
import tempfile
import uuid
import signal
from pathlib import Path
import delivery as d
from onboarding_recovery import GateProxy


def sql(statement):
    return subprocess.check_output(['docker','compose','exec','-T','db','psql','-U','securemesh','-d','securemesh','-v','ON_ERROR_STOP=1','-Atc',statement],cwd=d.ROOT,text=True).strip()


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument('--previous-api', type=Path, help='API DLL from before the signed refresh migration')
    args = parser.parse_args()
    d.BASE = 'https://127.0.0.1:5097'
    with d.Server(legacy_bootstrap=False) as server, GateProxy() as proxy, tempfile.TemporaryDirectory(
            prefix='securemesh-native-session-', dir=d.ROOT / '.local') as tmp:
        root = Path(tmp)
        account = d.account(root)
        device = account['device']
        device_id = str(uuid.UUID(device.identity))
        device.call('profile_put', profile={**account['session'], 'endpoint': proxy.endpoint,
                                            'marker': 'retained-local-profile'})
        sql(f"UPDATE sessions SET expires_at=now()-interval '1 second' WHERE device_id='{device_id}'")
        fixture = root / 'fixture.json'
        fixture.write_text(json.dumps(dict(endpoint=proxy.endpoint, path=str(device.path),
            passphrase=device.password, device=device_id, cert=str(d.ROOT / '.local/tls.pem'),
            library=str(d.ROOT / 'src/crypto_core/target/debug/libsecuremesh_crypto.so'), expectedRotations=2)))
        fixture.chmod(0o600)
        command = [str(d.ROOT / '.local/flutter/bin/dart'), 'run', 'tool/session_smoke.dart', str(fixture)]
        options = dict(cwd=d.ROOT / 'apps/client_flutter', env={**os.environ, 'PUB_CACHE': str(d.ROOT / '.local/pub-cache')})
        proxy.arm('/v1/auth/refresh/device')
        with subprocess.Popen(command, start_new_session=True, **options) as first:
            try:
                assert proxy.hit.wait(45), 'Signed rotation did not reach the post-commit response barrier'
                assert sql(f"SELECT count(*) FROM refresh_rotations WHERE device_id='{device_id}'") == '1'
            finally:
                if first.poll() is None:
                    os.killpg(first.pid, signal.SIGKILL)
                first.wait(timeout=10)
                proxy.release.set()
        pending = device.call('refresh_status')['pending']['request']
        # The old bearer cannot consume or invalidate the exact signed retry.
        assert d.request('/v1/auth/refresh', {'token': pending['token']}, expected=401)['code'] == 'INVALID_REFRESH'
        # Stay offline until the successor access token has expired. The client
        # must store the recovered successor before rotating it one more time.
        sql(f"UPDATE sessions SET expires_at=now()-interval '1 second' WHERE device_id='{device_id}' AND NOT used")
        server.stop()
        server.start()
        subprocess.run(command, **options, check=True, timeout=60)
        assert sql(f"SELECT count(*) FROM sessions WHERE device_id='{device_id}'") == '3'
        assert sql(f"SELECT count(*) FROM sessions WHERE device_id='{device_id}' AND revoked") == '0'
        assert device.call('refresh_status')['pending'] is None
        current = device.call('profile')
        assert current['marker'] == 'retained-local-profile'
        assert current['refreshBinding'] == 'device-signature-v1'
        assert d.request('/v1/users/me', token=current['accessToken'])['deviceId'] == device_id
        assert d.request('/v1/auth/refresh/device', pending, expected=401)['code'] == 'REFRESH_RECOVERY_EXPIRED'
        if args.previous_api:
            current_origin = d.BASE
            try:
                d.BASE = 'https://127.0.0.1:15097'
                with d.Server(legacy_bootstrap=False, api_dll=args.previous_api):
                    for token in [pending['token'], current['refreshToken']]:
                        assert d.request('/v1/auth/refresh', {'token': token}, expected=401)['code'] == 'INVALID_REFRESH'
                print('PASS: previous API cannot rotate either the upgraded token or signed successor as a bearer.')
            finally:
                d.BASE = current_origin
        # Signed rotation inherits the family's inactivity clock; recovering a
        # reply or rotating again must never grant the account extra idle time.
        assert sql(f"SELECT count(DISTINCT last_interactive_at) FROM sessions WHERE device_id='{device_id}'") == '1'
        fresh = device.call('refresh_prepare', endpoint=proxy.endpoint)['request']
        sql(f"UPDATE sessions SET last_interactive_at=now()-interval '10 days',idle_timeout_days=7 WHERE device_id='{device_id}'")
        assert d.request('/v1/auth/refresh/device', fresh, expected=401)['code'] == 'INVALID_REFRESH'
        assert not proxy.errors
        print('PASS: SQLCipher journal survived client SIGKILL and API restart, expired access recovered once, eight callers share rotation.')


if __name__ == '__main__':
    main()
