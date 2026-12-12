"""One-use, same-account MLS history transfer between independent SQLCipher clients."""
import base64
import json
import os
import sys
import signal
import subprocess
import tempfile
from pathlib import Path

import delivery as d
import linked_device
import local_services
from process_spike import BIN


def exercise(root):
    first, peer = [d.account(root) for _ in range(2)]
    a, b = first['device'], peer['device']
    c = d.Device(root)
    at, bt = [account['session']['accessToken'] for account in (first, peer)]
    ct = d.login(first['username'], first['password'], c)['accessToken']
    saved = {}

    def trusted(token):
        return [v['id'] for v in d.request('/v1/devices', token=token)
                if v['trustState'] == 'DEVICE_TRUSTED' and not v['revoked']]

    def joined(group):
        for owner, token in ((a, at), (b, bt), (c, ct)):
            me = d.request('/v1/users/me', token=token)
            owner.call('profile_put', profile={**me, 'endpoint': d.BASE})
        source = dict(group=group, activeDevices=trusted(at))
        target = dict(group=group, activeDevices=trusted(ct))
        def offer():
            return c.call('history_transfer_request', **target)['request']
        def export(req):
            return a.call('history_transfer_export', **source, request=req)['package']
        def restore(package, **kw):
            return c.call('history_transfer_import', **target, package=package, **kw)
        def previously_restored():
            return c.call('history_transfer_list', group=group)['messages']
        old = export(offer())
        req = offer()
        package = export(req)
        saved['request'] = req
        assert 'before enrollment' not in json.dumps(package)
        b.call('history_transfer_export', group=group, activeDevices=trusted(bt), request=req, reject=True)
        restore(dict(package, ciphertext='A' * 180000), reject=True)
        a.call('history_transfer_export', **source, request=dict(req, body='A' * 12000), reject=True)
        restore(old, reject=True)
        restore(dict(old, requestId=package['requestId']), reject=True)
        wire = bytearray(base64.b64decode(package['ciphertext']))
        wire[-1] ^= 1
        restore(dict(package, ciphertext=base64.b64encode(wire).decode()), reject=True)
        before = c.call('timeline', group=group)
        assert not previously_restored()
        command = dict(op='history_transfer_import', passphrase=c.password, package=package,
                       crash_before_commit=True, **target)
        crash = subprocess.run([BIN, c.path], input=json.dumps(command), text=True, capture_output=True)
        assert crash.returncode == -signal.SIGABRT
        assert not previously_restored()
        if '--flutter' in sys.argv:
            env = dict(os.environ, SECUREMESH_HISTORY_FIXTURE=json.dumps({
                'root': str(root), 'devices': [
                    {'path': str(device.path), 'passphrase': device.password} for device in (a,c)],
                'group': group, 'active': trusted(at)}),
                SECUREMESH_CRYPTO_LIB=str(BIN.parent/'libsecuremesh_crypto.so'))
            subprocess.run([os.environ.get('SECUREMESH_TEST_FLUTTER','flutter'), 'test','--no-pub',
                            'integration/linked_history_hosted_test.dart'],
                           cwd=d.ROOT/'apps/client_flutter',env=env,check=True)

            package = export(offer())
        assert restore(package)['count'] == 1
        assert restore(package)['alreadyImported']
        after = c.call('timeline', group=group)
        assert not before.pop('hasRestoredHistory') and after.pop('hasRestoredHistory')
        assert after == before
        rows = previously_restored()
        assert [(r['text'],r['seq'],r['own']) for r in rows] == [('before enrollment',1,False)]


    def revoked(group):
        a.call('history_transfer_export', group=group, activeDevices=trusted(at),
               request=saved['request'], reject=True)
        d.request('/v1/devices', token=ct, expected=401)

    linked_device.run(d.request, (a,b,c), (at,bt,ct), joined, revoked)
    print('PASS linked history: two authenticated own devices, peer denied, wrong key, corruption, '
          'precommit process death, durable retry, separate timeline and live revocation.')


if __name__ == '__main__':
    d.BASE = 'https://127.0.0.1:15184'
    with local_services.database() as db, d.Server(database=db), tempfile.TemporaryDirectory(dir=d.ROOT/'.local') as tmp:
        exercise(Path(tmp))
