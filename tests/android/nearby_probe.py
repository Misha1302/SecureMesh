"""Exercise foreground Bluetooth discovery and diagnostic data exchange in the installed app on disposable API 31+ emulators."""
import argparse
import os
import re
from pathlib import Path
import subprocess
import time

from android_ui import PACKAGE, adb, bounds, tap, text_node, wait_node

START = 'Start Bluetooth check'
DENIED = 'Allow Nearby devices to run the check.'
EMPTY = 'No compatible signal detected.'
FOUND = 'Compatible Bluetooth signal detected. The sender is unverified.'
EXCHANGED = 'Test data exchanged in both directions. The peer’s identity is unverified.'


def select(serial):
    os.environ['ANDROID_SERIAL'] = serial
    guard = Path(__file__).with_name('emulator-serial.sh')
    assert subprocess.check_output(['bash', guard], text=True).strip() == serial
    assert int(adb('shell', 'getprop', 'ro.build.version.sdk')) >= 31


def offline_bluetooth():
    assert adb('shell', 'settings', 'get', 'global', 'mobile_data').strip() == '0'
    assert 'Wifi is disabled' in adb('shell', 'cmd', 'wifi', 'status')
    assert 'Active default network: none' in adb('shell', 'dumpsys', 'connectivity')
    assert 'state: ON' in adb('shell', 'dumpsys', 'bluetooth_manager')


def granted():
    names = ('SCAN', 'CONNECT', 'ADVERTISE')
    state = adb('shell', 'dumpsys', 'package', PACKAGE)
    return all(f'android.permission.BLUETOOTH_{name}: granted=true' in state for name in names)


def permission(button):
    label = 'permission_' + button + '_button'
    for _ in range(3):
        target = wait_node('Android Nearby permission sheet',
                           lambda n: n.get('resource-id', '').endswith('/' + label),
                           packages=('com.android.permissioncontroller',
                                     'com.google.android.permissioncontroller'))
        # The permission controller can discard taps during its entry animation.
        time.sleep(1)
        tap(target)
        deadline = time.monotonic() + 4
        while time.monotonic() < deadline:
            focus = adb('shell', 'dumpsys', 'window')
            if any('mCurrentFocus' in row and PACKAGE + '/' in row for row in focus.splitlines()):
                return
            time.sleep(.25)
        if 'GrantPermissionsActivity' not in adb('shell', 'dumpsys', 'activity', 'top'):
            return
    raise AssertionError('The Android permission sheet did not close')


def isolated(serial):
    select(serial)
    offline_bluetooth()
    assert not granted(), 'Use a fresh install for the permission trial'
    tap(text_node(START))
    permission('deny')
    text_node(DENIED)
    assert not granted()
    tap(text_node(START))
    permission('allow')
    text_node(EMPTY, timeout=40)
    assert granted()
    tap(text_node(START))
    tap(text_node('Stop check', timeout=7))
    text_node('Check stopped.')
    text_node(START)
    offline_bluetooth()
    print(f'{serial}: permission denial, grant, isolated timeout and manual stop passed.')


def pair(first, second, *, advertise_only=False):
    if first == second:
        raise ValueError('Select two distinct emulators')
    starts = []
    prior_scans = {}
    for serial in (first, second):
        select(serial)
        offline_bluetooth()
        assert granted(), 'Run the isolated trial on both emulators first'
        if adb('shell', 'getprop', 'ro.build.version.sdk').strip() == '35':
            prior_scans[serial] = scan_counts(adb('shell', 'dumpsys', 'bluetooth_manager'))
        x1, y1, x2, y2 = bounds(text_node(START))
        starts.append((serial, (x1 + x2) // 2, (y1 + y2) // 2))
    start = time.monotonic()
    for serial, x, y in starts:
        adb('-s', serial, 'shell', 'input', 'tap', str(x), str(y))
    assert time.monotonic() - start < 5, 'The two 10-second sessions must overlap'
    for serial in (first, second):
        select(serial)
        text_node(FOUND if advertise_only else EXCHANGED, timeout=40)
        text_node(START)
        if serial in prior_scans:
            expected = tuple(count + 1 for count in prior_scans[serial])
            assert scan_counts(adb('shell', 'dumpsys', 'bluetooth_manager')) == expected, 'Expected one new completed scan'
        offline_bluetooth()
    if advertise_only:
        print('Compatible advertisements detected on both clients without a reported data exchange.')
    else:
        print('Both installed clients confirmed bidirectional diagnostic data exchange over Bluetooth.')


def scan_counts(dump):
    counts = re.search(re.escape(PACKAGE) + r'(?: \(Registered\))?\s+LE scans \(started/stopped\)\s*:\s*(\d+) / (\d+)', dump)
    return tuple(map(int, counts.groups())) if counts else (0, 0)


def background(serial):
    select(serial)
    assert adb('shell', 'getprop', 'ro.build.version.sdk').strip() == '35', 'Battery accounting fixture uses API 35'
    offline_bluetooth()

    def radio_state():
        dump = adb('shell', 'dumpsys', 'bluetooth_manager')
        registered = dump.split('Registered App\n', 1)[1].split('GATT Scanner Map', 1)[0]
        servers = registered.split('Server:', 1)[1]
        return scan_counts(dump), PACKAGE in servers, PACKAGE in registered

    (started, stopped), has_server, is_registered = radio_state()
    assert not has_server and not is_registered
    assert started == stopped
    tap(text_node(START))
    deadline = time.monotonic() + 8
    while radio_state() != ((started + 1, stopped), True, True):
        assert time.monotonic() < deadline, 'Foreground scan was not observed'
        time.sleep(.15)
    adb('shell', 'input', 'keyevent', 'KEYCODE_HOME')
    while radio_state() != ((started + 1, stopped + 1), False, False):
        assert time.monotonic() < deadline, 'Background scan did not stop before its 10-second expiration'
        time.sleep(.15)
    assert time.monotonic() < deadline
    offline_bluetooth()
    print(f'{serial}: Android stopped the scan and unregistered the app’s GATT server on HOME before timeout.')


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('serial', help='Disposable emulator showing the expanded English Nearby connections section')
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument('--background', action='store_true', help='Verify Android 35 scan cleanup on HOME after a normal trial')
    mode.add_argument('--peer', help='Second emulator prepared the same way, with the isolated trial completed on both')
    mode.add_argument('--advertise-only-peer', help='Second emulator running the earlier discovery-only build')
    args = parser.parse_args()
    if args.background:
        background(args.serial)
    elif args.advertise_only_peer:
        pair(args.serial, args.advertise_only_peer, advertise_only=True)
    elif args.peer:
        pair(args.serial, args.peer)
    else:
        isolated(args.serial)
