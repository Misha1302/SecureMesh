#!/usr/bin/env python3
"""Exercise the actual Flutter controls and API using a Chromium CTAP2 authenticator in place of mobile hardware."""
import base64
import concurrent.futures
import hashlib
import json
import os
import secrets
import subprocess
import sys
import tempfile
import uuid
from pathlib import Path
from urllib.parse import urlsplit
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
    from onboarding_recovery import GateProxy
    port = int(os.environ.get('SECUREMESH_TEST_PASSKEY_PORT', '15179'))
    d.BASE = f'https://localhost:{port}'
    with GateProxy('localhost', 0) as proxy, patch.dict(os.environ, {
            'Passkeys__Origin': proxy.endpoint, 'EnableLabAccountRemoval': 'true', 'VerificationEmail__Provider': 'Mailpit'}), local_services.database() as db:
        with d.Server(database=db, legacy_bootstrap=False), tempfile.TemporaryDirectory(dir=d.ROOT/'.local') as tmp:
            directory = Path(tmp)
            account = d.account(directory)
            device = account['device']
            session = account['session']
            me = d.request('/v1/users/me', token=session['accessToken'])
            device.call('profile_put', profile={**session, **me, 'username': account['username'], 'endpoint': proxy.endpoint,
                        'credentialVersion': 1, 'enrollmentVerified': True, 'requiresEnrollment': False})
            group = str(uuid.uuid4())
            device.call('create', group=group)
            queued = device.call('queue', group=group, id=str(uuid.uuid4()), text='offline fixture')
            env = dict(os.environ, SECUREMESH_PROFILE_DIRECTORY=tmp, SECUREMESH_API_ORIGIN=proxy.endpoint,
                       SECUREMESH_TEST_LOCAL_PASSWORD=device.password, SECUREMESH_CERT_FILE=str(d.ROOT/'.local/tls.pem'),
                       SECUREMESH_CRYPTO_LIB=str(d.ROOT/'src/crypto_core/target/debug/libsecuremesh_crypto.so'),
                       SECUREMESH_AUTHENTICATOR_SCRIPT=str(Path(__file__).resolve()))
            def run_client(client_env):
                subprocess.run([os.environ.get('SECUREMESH_TEST_FLUTTER', 'flutter'), 'test', '--no-pub',
                                'integration/native_passkey_hosted_test.dart'], cwd=d.ROOT/'apps/client_flutter', env=client_env, check=True, timeout=110)
            run_client(env)
            restored = device.call('profile')
            assert restored['userId'] == me['userId'] and restored['deviceId'] == device.identity
            assert restored['trustState'] == 'DEVICE_TRUSTED' and restored['refreshBinding'] == 'device-signature-v1'
            assert restored['accessToken'] != session['accessToken'] and device.call('identity')['public_key'] == device.public
            assert device.call('outbox')['messages'] == [queued] and list(directory.glob('*.db')) == [device.path]
            d.request('/v1/users/me', token=session['accessToken'], expected=401)
            assert d.request('/v1/users/me', token=restored['accessToken'])['deviceId'] == device.identity
            assert len(d.request('/v2/auth/passkeys', token=restored['accessToken'])['passkeys']) == 1
            print('PASS Flutter settings enrollment, logout, retained SQLCipher identity, passkey reauthentication and queued envelope using real CTAP2 + API.')

            fresh = directory/'signup'
            fresh.mkdir()
            name = 'pk_' + uuid.uuid4().hex[:16]
            local_key = secrets.token_urlsafe(27)
            def inspect(op, **fields):
                store, = fresh.glob('*.db')
                result = subprocess.run([str(d.ROOT/'src/crypto_core/target/debug/securemesh-crypto'), str(store)],
                    input=json.dumps({'op':op,'passphrase':local_key, **fields}), text=True, capture_output=True, check=True)
                return json.loads(result.stdout)

            def invalidate_previous_session(path):
                if path == '/v2/auth/passkeys/enroll/finish':
                    draft = inspect('onboarding_state')['draft']
                    assert draft['passkeyRegistration']['pendingUserId']
                    credential = draft['passkeyRegistration']['credential']
                    identity = inspect('identity')
                    challenge = d.request('/v1/auth/challenge', {'username':name, 'deviceId':identity['identity']})
                    signature = inspect('sign', payload=challenge['payload'])['signature']
                    d.request('/v2/auth/login', {'username':name, 'deviceId':identity['identity'],
                              'publicKey':identity['public_key'], 'credential':credential, 'signature':signature,
                              'challengeId':challenge['challengeId']}, expected=401)
                    token = draft['session']['accessToken']
                    d.request('/v1/auth/logout', method='POST', token=token, expected=204)
                    d.request('/v1/users/me', token=token, expected=401)

            proxy.after_drop = invalidate_previous_session
            proxy.drop_after_commit.update(('/v1/auth/verify-email', '/v2/auth/passkeys/enroll/finish'))
            grant_options = '/v2/auth/passkeys/remove-account/options'
            remove = '/v1/users/me/removal'
            proxy.arm(grant_options)
            proxy.drop_after_commit.add(remove)
            def before_confirm():
                if not proxy.hit.wait(100):
                    raise AssertionError('Passkey removal options not reached')
                try:
                    assert inspect('onboarding_state') == {'stage':'complete'}
                    saved = inspect('profile')
                    assert saved['username'] == name and 'passkeyRegistration' not in saved and 'credential' not in saved
                    assert saved['deviceId'] == inspect('identity')['identity'] and saved['trustState'] == 'DEVICE_TRUSTED'
                    assert len(d.request('/v2/auth/passkeys', token=saved['accessToken'])['passkeys']) == 1
                    assert len(d.request('/v1/devices', token=saved['accessToken'])) == 1
                    d.request(remove, {'requestId':saved['deviceId'],'passkeyConfirmation':'invalid'},
                              token=saved['accessToken'], expected=403)
                    return saved
                finally:
                    proxy.release.set()
            with concurrent.futures.ThreadPoolExecutor(max_workers=1) as pool:
                snapshot = pool.submit(before_confirm)
                try:
                    run_client(dict(env, SECUREMESH_PROFILE_DIRECTORY=str(fresh), SECUREMESH_TEST_SIGNUP=name,
                                    SECUREMESH_TEST_MAILPIT_PORT=str(urlsplit(local_services.mail_api()).port),
                                    SECUREMESH_TEST_LOCAL_PASSWORD=local_key))
                finally:
                    proxy.hit.set()
                    proxy.release.set()
                saved = snapshot.result()
            assert proxy.dropped == ['/v1/auth/verify-email', '/v2/auth/passkeys/enroll/finish', remove]
            assert not proxy.errors
            receipt = f"{remove}/receipt/{saved['deviceId']}"
            assert d.request(receipt, token=saved['accessToken'])['removed']
            d.request(receipt, token=restored['accessToken'], expected=404)
            d.request(f"{remove}/receipt/{uuid.uuid4()}", token=saved['accessToken'], expected=404)
            original_vault, = fresh.glob('*.db')
            subprocess.run([os.environ.get('SECUREMESH_TEST_FLUTTER', 'flutter'), 'test', '--no-pub',
                            'integration/account_removal_hosted_test.dart'], cwd=d.ROOT/'apps/client_flutter',
                           env={**env, 'SECUREMESH_PROFILE':str(original_vault), 'SECUREMESH_PROFILE_DIRECTORY':str(fresh),
                                'SECUREMESH_REMOVE_PASSPHRASE':local_key, 'SECUREMESH_TEST_REMOVAL_RECEIPT':'1'},
                           check=True, timeout=100)
            assert not list(fresh.glob('*.db*'))
            d.request('/v1/users/me', token=saved['accessToken'], expected=401)
            print('PASS explicit passkey-only account removal after user verification, lost deletion response, persisted receipt and local vault removal.')
            print('PASS native passkey-first registration, reopened journal, lost verified-email and passkey-enrollment replies, retired bootstrap 401, revoked enrollment session 401, cancelled prompt and same-device passwordless return.')


if __name__ == '__main__':
    authenticator() if sys.argv[1:] == ['--authenticator'] else exercise()
