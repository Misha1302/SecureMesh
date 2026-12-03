"""Run with the repository's native-account-recovery prerequisites on Linux."""
import hashlib
import os
import secrets
import subprocess
import sys
import tempfile
import uuid
from pathlib import Path
from unittest.mock import patch
from urllib.parse import urlsplit

ROOT = Path(__file__).resolve().parents[3]
sys.path.insert(0, str(ROOT / 'tests/integration'))

import delivery as d
import local_services
from native_account_recovery import login
from onboarding_recovery import GateProxy


def exercise(directory, proxy):
    name = 'lost_' + uuid.uuid4().hex[:16]
    email = name + '@securemesh.test'
    device = d.Device(directory)
    password = secrets.token_urlsafe(27)

    def derive(secret):
        return device.call('derive_server_credential_v2', endpoint=proxy.endpoint,
                           username=name, password=secret)['credential']

    previous = derive(secrets.token_urlsafe(27))
    new = derive(password)
    d.request('/v2/auth/register', dict(username=name, email=email, displayName='Recovery', credential=previous), expected=202)
    d.request('/v1/auth/verify-email', {'token': d.verification_token(email)}, expected=204)
    original = login(device, name, previous)
    me = d.request('/v1/users/me', token=original['accessToken'])
    before = hashlib.sha256(device.path.read_bytes()).digest()
    route = '/v2/auth/recovery/complete'
    proxy.drop_after_commit.add(route)
    env = dict(os.environ, SECUREMESH_API_ORIGIN=proxy.endpoint, SECUREMESH_PROFILE_DIRECTORY=str(directory),
               SECUREMESH_CERT_FILE=str(ROOT / '.local/tls.pem'),
               SECUREMESH_CRYPTO_LIB=str(ROOT / 'src/crypto_core/target/debug/libsecuremesh_crypto.so'),
               SECUREMESH_TEST_MAILPIT_PORT=str(urlsplit(local_services.mail_api()).port),
               SECUREMESH_TEST_RECOVERY_USER=name, SECUREMESH_TEST_RECOVERY_EMAIL=email,
               SECUREMESH_TEST_RECOVERY_PASSWORD=password, SECUREMESH_TEST_DROP_RESET_REPLY='1')
    subprocess.run([os.environ.get('SECUREMESH_TEST_FLUTTER', 'flutter'), 'test', '--no-pub',
                    'integration/account_recovery_hosted_test.dart'], cwd=ROOT / 'apps/client_flutter',
                   env=env, check=True, timeout=90)
    assert proxy.dropped == [route] and not proxy.errors
    assert list(directory.glob('*.db')) == [device.path] and hashlib.sha256(device.path.read_bytes()).digest() == before
    d.request('/v1/users/me', token=original['accessToken'], expected=401)
    login(device, name, previous, expected=401)
    resumed = login(device, name, new, account=me['userId'], trust='DEVICE_TRUSTED')
    assert resumed['deviceId'] == device.identity and resumed['trustState'] == 'DEVICE_TRUSTED'
    print('PASS committed reset with lost HTTPS reply, return to sign-in, unchanged vault and trusted-key reauthentication.')


if __name__ == '__main__':
    d.BASE = 'https://127.0.0.1:15185'
    with patch.dict(os.environ, {'VerificationEmail__Provider': 'Mailpit'}), local_services.database() as db:
        with d.Server(database=db, legacy_bootstrap=False), GateProxy(port=0) as proxy, tempfile.TemporaryDirectory(dir=ROOT/'.local') as tmp:
            exercise(Path(tmp), proxy)
