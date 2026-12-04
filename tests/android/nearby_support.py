#!/usr/bin/env python3
"""From the unlocked English Advanced settings page, verify the installed Android client."""
import os
from pathlib import Path
import subprocess

from android_ui import adb, tap, text_node, wait_node


def verify():
    guard = Path(__file__).with_name('emulator-serial.sh')
    os.environ['ANDROID_SERIAL'] = subprocess.check_output(['bash', guard], text=True).strip()
    declarations = set(adb('shell', 'pm', 'list', 'features').splitlines())
    tap(text_node('Nearby connections'))
    for label, feature in (
        ('Bluetooth LE', 'android.hardware.bluetooth_le'),
        ('Wi-Fi Direct', 'android.hardware.wifi.direct'),
        ('Wi-Fi Aware', 'android.hardware.wifi.aware'),
    ):
        status = 'Supported' if f'feature:{feature}' in declarations else 'Unsupported'
        wait_node(label, lambda n: {label, status}.issubset(n.get('content-desc', '').splitlines()))
        print(f'{label}: {status}')
    tap(text_node('Close'))
    text_node('Nearby connections')


if __name__ == '__main__':
    verify()
