#!/usr/bin/env python3
"""Unlock one fresh SQLCipher profile in an already cold-booted disposable emulator.

The caller owns emulator reboot/CA provisioning/installation. This test never
claims cold boot based on merely restarting the app. No message-action or
physical-platform qualification is inferred from successful profile opening.
"""
import argparse
import hashlib
import json
import os
from pathlib import Path
import re
import ssl
import subprocess
import tempfile
import time

import android_ui as ui
import interop
from interop import d, establish

ROOT = Path(__file__).resolve().parents[2]


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--port', type=int, default=51911)
    parser.add_argument('--output', type=Path, required=True)
    parser.add_argument('--expected-apk-sha256', required=True)
    args = parser.parse_args()
    if not re.fullmatch(r'[0-9a-f]{64}', args.expected_apk_sha256):
        parser.error('Expected an explicit SHA256 for the frozen APK')
    if not 1024 <= args.port <= 65535:
        parser.error('Invalid local API port')
    serial = os.environ['ANDROID_SERIAL']
    selected = subprocess.check_output(['bash', str(Path(__file__).with_name('emulator-serial.sh'))], text=True).strip()
    assert selected == serial == 'emulator-5586'
    assert ui.adb('emu', 'avd', 'name').splitlines()[0] == 'securemesh_mass_launch_actions'
    uptime = float(ui.adb('shell', 'cat', '/proc/uptime').split()[0])
    # The orchestrator must provide a newly booted emulator, not a warm process.
    if uptime > 180:
        raise RuntimeError('Expected newly booted emulator (uptime <=180s)')
    apk = Path(os.environ['SECUREMESH_TEST_APK'])
    sha = hashlib.sha256(apk.read_bytes()).hexdigest()
    if sha != args.expected_apk_sha256:
        raise RuntimeError('Unexpected frozen APK candidate')
    package = ui.adb('shell', 'pm', 'path', ui.PACKAGE).strip()
    assert package.startswith('package:') and '\n' not in package
    assert ui.adb('shell', 'sha256sum', package.removeprefix('package:')).split()[0] == sha
    args.output.mkdir(parents=True, exist_ok=True)
    sources = ['tests/android/android_ui.py', 'tests/android/cold_unlock.py', 'tests/android/interop.py']
    result = {'apkSha256': sha, 'apkSourceCommit': os.environ['APK_SOURCE_SHA'],
              'harnessHead': subprocess.check_output(['git', 'rev-parse', 'HEAD'], cwd=ROOT, text=True).strip(),
              'harnessWorkingFileSha256': {s: hashlib.sha256((ROOT / s).read_bytes()).hexdigest() for s in sources},
              'harnessWorkingTreeStatus': subprocess.check_output(['git', 'status', '--porcelain'], cwd=ROOT, text=True),
              'androidApi': ui.adb('shell', 'getprop', 'ro.build.version.sdk').strip(),
              'bootUptimeSecondsAtStart': uptime, 'profileOpened': False,
              'physicalDeviceQualification': False, 'productionApproved': False,
              'focusObservations': []}
    active = False
    original_wait, original_snapshot = ui.wait_field_focus, ui.snapshot
    def observed_snapshot(*values, **options):
        nodes = original_snapshot(*values, **options)
        if active:
            result['focusObservations'].append([
                {'focused': n.get('focused'), 'password': n.get('password')}
                for n in nodes if n.get('package') == ui.PACKAGE and n.get('class') == 'android.widget.EditText'])
        return nodes
    def observed_wait(index, count, *values, **options):
        nonlocal active
        result['targetEditorIndex'] = index
        result['expectedEditorCount'] = count
        active = True
        try:
            return original_wait(index, count, *values, **options)
        finally:
            active = False
    ui.snapshot, ui.wait_field_focus = observed_snapshot, observed_wait
    d.BASE = f'https://127.0.0.1:{args.port}'
    d.TLS = ssl.create_default_context(cafile=str(ROOT / '.local/interop/root.pem'))
    started = time.monotonic()
    try:
        with d.local_services.database() as database, tempfile.TemporaryDirectory(dir=ROOT / '.local') as tmp, \
                interop.InteropServer(database=database, legacy_bootstrap=False):
            try:
                android, peer = [d.account(Path(tmp)) for _ in range(2)]
                phone = android['device']
                phone.pin(peer['device']); peer['device'].pin(phone)
                group = establish(android, peer)
                phone.call('profile_put', profile={
                    **android['session'], 'endpoint': d.BASE, 'group': group,
                    'peerDevice': peer['device'].identity, 'peerName': peer['username'],
                    'peerKey': peer['device'].public, 'trustConfirmed': True,
                })
                interop.setup_android(phone)
                result['profileOpened'] = True
                result['exitCode'] = 0
            except Exception as failure:
                result['failureType'] = type(failure).__name__
                # Diagnostic failure must not replace the original launch/input
                # failure. Never persist password or editor values.
                try:
                    rows = []
                    for n in ui.snapshot():
                        if n.get('package') != ui.PACKAGE:
                            continue
                        row = dict(n.attrib)
                        for key in ('text', 'content-desc', 'hint'):
                            if n.get('password') == 'true' or n.get('class') == 'android.widget.EditText':
                                row[key] = '[REDACTED INPUT]'
                            elif row.get(key):
                                row[key] = re.sub(r'u_[0-9a-f]{20}', '[SYNTHETIC ACCOUNT]', row[key])
                        rows.append(row)
                    (args.output / 'failed-ui-redacted.json').write_text(json.dumps(rows, indent=2) + '\n')
                    result['failureUiCaptured'] = True
                except Exception as capture_failure:
                    result['failureUiCaptured'] = False
                    result['failureUiCaptureError'] = type(capture_failure).__name__
                raise
            finally:
                ui.adb('shell', 'am', 'force-stop', ui.PACKAGE, check=False)
                ui.adb('shell', 'pm', 'clear', ui.PACKAGE, check=False)
                ui.adb('shell', 'rm', '-f', '/sdcard/interop-ui.xml', check=False)
                ui.adb('reverse', '--remove', f'tcp:{args.port}', check=False)
    except BaseException:
        result['exitCode'] = 1
        raise
    finally:
        ui.snapshot, ui.wait_field_focus = original_snapshot, original_wait
        result['elapsedSeconds'] = time.monotonic() - started
        (args.output / 'receipt.json').write_text(json.dumps(result, indent=2) + '\n')
    print('PASS: frozen installed APK opened a fresh verified SQLCipher profile after observed input focus.')


if __name__ == '__main__':
    main()
