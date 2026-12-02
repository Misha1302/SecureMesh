#!/usr/bin/env python3
"""Exercise native recovery against disposable HTTPS, PostgreSQL, Mailpit and the native Rust core."""
import hashlib
import os
import secrets
import subprocess
import tempfile
import uuid
from pathlib import Path
from unittest.mock import patch
from urllib.parse import urlsplit

import local_services

import delivery as d
from private_blobs import database


def login(device, username, credential, expected=200, account=None, trust=None):
    challenge = d.request('/v1/auth/challenge', dict(username=username, deviceId=device.identity))
    signature = device.call('sign', payload=challenge['payload'])['signature']
    route = '/v2/auth/login' if account is None else '/v2/auth/reauthenticate'
    binding = {} if account is None else dict(expectedUserId=account, expectedTrustState=trust)
    return d.request(route, dict(
        username=username, credential=credential, deviceId=device.identity, publicKey=device.public,
        challengeId=challenge['challengeId'], signature=signature, **binding,
    ), expected=expected)


def run(scratch):
    name = 'recover_' + uuid.uuid4().hex[:16]
    email = name + '@securemesh.test'
    old_password, new_password = [secrets.token_urlsafe(24) for _ in range(2)]
    device = d.Device(scratch)

    def credential(password):
        return device.call('derive_server_credential_v2', endpoint=d.BASE, username=name, password=password)['credential']

    old, new = credential(old_password), credential(new_password)
    d.request('/v2/auth/register', dict(username=name, email=email, displayName='Native recovery', credential=old), expected=202)
    d.request('/v1/auth/verify-email', {'token': d.verification_token(email)}, expected=204)
    initial = login(device, name, old)
    assert initial['trustState'] == 'DEVICE_TRUSTED'
    me = d.request('/v1/users/me', token=initial['accessToken'])
    group = str(uuid.uuid4())
    device.call('create', group=group)
    queued = device.call('queue', group=group, id=str(uuid.uuid4()), text='offline fixture')
    device.call('profile_put', profile={**initial, 'userId': me['userId'], 'username': name,
        'endpoint': d.BASE, 'credentialVersion': 2, 'requiresEnrollment': False,
        'enrollmentVerified': True})
    before = hashlib.sha256(device.path.read_bytes()).digest()
    files_before = set(scratch.iterdir())
    flutter = os.environ.get('SECUREMESH_TEST_FLUTTER', 'flutter')
    env = dict(os.environ, SECUREMESH_API_ORIGIN=d.BASE, SECUREMESH_PROFILE_DIRECTORY=str(scratch),
               SECUREMESH_TEST_MAILPIT_PORT=os.environ.get('SECUREMESH_TEST_MAILPIT_PORT') or str(urlsplit(local_services.mail_api()).port),
               SECUREMESH_CERT_FILE=str(d.ROOT/'.local/tls.pem'),
               SECUREMESH_CRYPTO_LIB=str(d.ROOT/'src/crypto_core/target/debug/libsecuremesh_crypto.so'),
               SECUREMESH_TEST_RECOVERY_USER=name, SECUREMESH_TEST_RECOVERY_EMAIL=email,
               SECUREMESH_TEST_RECOVERY_PASSWORD=new_password)
    subprocess.run([flutter, 'test', '--no-pub', 'integration/account_recovery_hosted_test.dart'],
                   cwd=d.ROOT/'apps/client_flutter', env=env, check=True, timeout=75)

    assert set(scratch.iterdir()) == files_before
    assert hashlib.sha256(device.path.read_bytes()).digest() == before
    d.request('/v1/users/me', token=initial['accessToken'], expected=401)
    login(device, name, old, expected=401)
    # Restart at the ordinary welcome screen. The old local unlock secret is independent
    # of the reset account password and must still open the same SQLCipher store.
    env.pop('SECUREMESH_PROFILE', None)
    next_password = secrets.token_urlsafe(24)
    env.update(SECUREMESH_TEST_LOCAL_PASSWORD=device.password, SECUREMESH_TEST_PROFILE=str(device.path),
               SECUREMESH_TEST_NEXT_PASSWORD=next_password)
    subprocess.run([flutter, 'test', '--no-pub', 'integration/same_device_signin_hosted_test.dart'],
                   cwd=d.ROOT/'apps/client_flutter', env=env, check=True, timeout=100)
    assert set(scratch.glob('*.db')) == {device.path}
    assert device.call('identity')['public_key'] == device.public
    restored = device.call('profile')
    assert restored['deviceId'] == device.identity and restored['enrollmentVerified']
    assert restored['userId'] == me['userId'] and not restored['requiresEnrollment']
    assert d.request('/v1/users/me', token=restored['accessToken'])['deviceId'] == device.identity
    assert device.call('outbox')['messages'] == [queued]
    assert len(d.request('/v1/devices', token=restored['accessToken'])) == 1

    login(device, name, new, expected=401)
    foreign = d.Device(scratch)
    current_credential = credential(next_password)
    assert login(foreign, name, current_credential)['trustState'] == 'DEVICE_PENDING_TRUST'
    login(foreign, name, current_credential, expected=403, account=me['userId'], trust='DEVICE_TRUSTED')
    d.request('/v1/devices/' + foreign.identity, token=restored['accessToken'], method='DELETE', expected=204)
    login(foreign, name, current_credential, expected=403, account=me['userId'], trust='DEVICE_PENDING_TRUST')
    assert d.request('/v1/users/me', token=restored['accessToken'])['deviceId'] == device.identity


def main():
    d.BASE = 'https://127.0.0.1:5191'
    mail = {'VerificationEmail__Provider': 'Mailpit', 'VerificationEmail__MailpitPort': local_services.smtp_port()}
    with patch.dict(os.environ, mail), database() as db:
        with d.Server(database=db, legacy_bootstrap=False), tempfile.TemporaryDirectory(dir=d.ROOT/'.local') as scratch:
            run(Path(scratch))
    print('PASS native password reset, same-device sign-in and logout, retained SQLCipher identity/outbox and pending enrollment for a new key.')


if __name__ == '__main__':
    main()
