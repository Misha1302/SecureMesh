#!/usr/bin/env python3
"""Exercise the actual Flutter controls and API using a Chromium CTAP2 authenticator in place of mobile hardware."""
import base64
import hashlib
import json
import os
import subprocess
import sys
import tempfile
import uuid
from pathlib import Path
from unittest.mock import patch


def authenticator():
    from playwright.sync_api import sync_playwright
    sys.path.insert(0, str(Path(__file__).resolve().parents[1] / 'pwa'))
    from passkey_profile import authenticator as attach
    from live_browser import launch_browser
    endpoint = os.environ['SECUREMESH_API_ORIGIN']
    pem = subprocess.check_output(['openssl', 'x509', '-in', os.environ['SECUREMESH_CERT_FILE'], '-pubkey', '-noout'])
    der = subprocess.check_output(['openssl', 'pkey', '-pubin', '-outform', 'DER'], input=pem)
    pin = base64.b64encode(hashlib.sha256(der).digest()).decode()
    with sync_playwright() as pw, launch_browser(pw, 'chromium', endpoint, int(endpoint.rsplit(':', 1)[1]), pin, None) as (browser, options):
        context = browser.new_context(**options)
        page = context.new_page()
        page.goto(endpoint + '/health/ready')
        cdp, authenticator_id = attach(context, page)
        enrolled = False
        for line in sys.stdin:
            call = json.loads(line)
            method = call['method']
            assert method in ('create', 'get')
            if method == 'create' and enrolled:
                # The user selected a different authenticator after revoking the first.
                cdp.send('WebAuthn.removeVirtualAuthenticator', {'authenticatorId': authenticator_id})
                cdp, authenticator_id = attach(context, page)
            if method == 'create':
                enrolled = True
            credential = page.evaluate('''async ({method, options}) => {
              const publicKey = method === "create"
                ? PublicKeyCredential.parseCreationOptionsFromJSON(options)
                : PublicKeyCredential.parseRequestOptionsFromJSON(options);
              return (await navigator.credentials[method]({publicKey})).toJSON();
            }''', call)
            print(json.dumps(credential), flush=True)


def exercise():
    import delivery as d
    import local_services
    port = int(os.environ.get('SECUREMESH_TEST_PASSKEY_PORT', '15179'))
    d.BASE = f'https://localhost:{port}'
    with patch.dict(os.environ, {'Passkeys__Origin': d.BASE, 'VerificationEmail__Provider': 'Mailpit'}), local_services.database() as db:
        with d.Server(database=db, legacy_bootstrap=False), tempfile.TemporaryDirectory(dir=d.ROOT/'.local') as tmp:
            directory = Path(tmp)
            account = d.account(directory)
            device = account['device']
            session = account['session']
            me = d.request('/v1/users/me', token=session['accessToken'])
            device.call('profile_put', profile={**session, **me, 'username': account['username'], 'endpoint': d.BASE,
                        'credentialVersion': 1, 'enrollmentVerified': True, 'requiresEnrollment': False})
            group = str(uuid.uuid4())
            device.call('create', group=group)
            queued = device.call('queue', group=group, id=str(uuid.uuid4()), text='offline fixture')
            env = dict(os.environ, SECUREMESH_PROFILE_DIRECTORY=tmp, SECUREMESH_API_ORIGIN=d.BASE,
                       SECUREMESH_TEST_LOCAL_PASSWORD=device.password, SECUREMESH_CERT_FILE=str(d.ROOT/'.local/tls.pem'),
                       SECUREMESH_CRYPTO_LIB=str(d.ROOT/'src/crypto_core/target/debug/libsecuremesh_crypto.so'),
                       SECUREMESH_AUTHENTICATOR_SCRIPT=str(Path(__file__).resolve()))
            subprocess.run([os.environ.get('SECUREMESH_TEST_FLUTTER', 'flutter'), 'test', '--no-pub',
                            'integration/native_passkey_hosted_test.dart'], cwd=d.ROOT/'apps/client_flutter', env=env, check=True, timeout=110)
            restored = device.call('profile')
            assert restored['userId'] == me['userId'] and restored['deviceId'] == device.identity
            assert restored['trustState'] == 'DEVICE_TRUSTED' and restored['refreshBinding'] == 'device-signature-v1'
            assert restored['accessToken'] != session['accessToken'] and device.call('identity')['public_key'] == device.public
            assert device.call('outbox')['messages'] == [queued] and list(directory.glob('*.db')) == [device.path]
            d.request('/v1/users/me', token=session['accessToken'], expected=401)
            assert d.request('/v1/users/me', token=restored['accessToken'])['deviceId'] == device.identity
            assert len(d.request('/v2/auth/passkeys', token=restored['accessToken'])['passkeys']) == 1
            print('PASS Flutter settings enrollment, logout, retained SQLCipher identity, passkey reauthentication and queued envelope using real CTAP2 + API.')


if __name__ == '__main__':
    authenticator() if sys.argv[1:] == ['--authenticator'] else exercise()
