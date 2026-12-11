#!/usr/bin/env python3
"""Actual SIGABRT after custody writes, before payload transaction COMMIT."""
import base64
import json
from pathlib import Path
import signal
import subprocess
import tempfile
from process_spike import BIN, ROOT, Device


def crash(device, op, **args):
    p = subprocess.run([str(BIN), str(device.path)], input=json.dumps({
        'op': op, 'passphrase': device.password, 'crash_before_commit': True, **args}),
        text=True, capture_output=True, timeout=30)
    assert p.returncode == -signal.SIGABRT, (op, p.returncode)
    assert not p.stdout


with tempfile.TemporaryDirectory(prefix='custody-crash-', dir=ROOT / '.local') as tmp:
    device = Device(Path(tmp))
    device.call('profile_put', profile={'deviceId': device.identity, 'trustState': 'DEVICE_TRUSTED'})
    device.call('relay_custody_config', enabled=True)
    packet = base64.b64encode(b'opaque test bytes; this fixture tests atomicity only').decode()
    args = dict(packet=packet, ttlSeconds=60)
    crash(device, 'relay_custody_accept', **args)
    assert device.call('relay_custody_list')['frames'] == []
    stored = device.call('relay_custody_accept', **args)
    crash(device, 'relay_custody_forward', id=stored['id'])
    assert device.call('relay_custody_list')['frames'][0]['forwardAttempts'] == 0
    assert device.call('relay_custody_forward', id=stored['id'])['packet'] == packet
    crash(device, 'relay_custody_forget', id=stored['id'])
    assert len(device.call('relay_custody_list')['frames']) == 1
    assert device.call('relay_custody_accept', **args)['duplicate'] is True
    device.call('relay_custody_forget', id=stored['id'])
    device.call('relay_custody_accept', reject=True, **args)
    assert device.call('outbox')['messages'] == []
    print(json.dumps({'outcome': 'PASS', 'actual_sigabrt_count': 3,
                      'scope': 'custody atomicity; no endpoint crypto claim'}))
