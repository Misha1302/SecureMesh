"""Both emulator entry points must leave other connected devices untouched."""
import contextlib
import os
from pathlib import Path
import subprocess
import sys
import tempfile
from types import SimpleNamespace
import unittest
from unittest.mock import patch

ANDROID = Path(__file__).resolve().parent
# The preflight only needs ADB; real server dependencies belong to the CI E2E job.
# `database()` must stay a real context manager: interop.main() enters it before
# reaching the exchange, and every test here expects the run to stop earlier.
with patch.dict(sys.modules, delivery=SimpleNamespace(Server=object,
                                                     local_services=SimpleNamespace(database=contextlib.nullcontext)),
                directory=SimpleNamespace(establish=None)):
    import interop


class EmulatorGuardTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)
        self.log = self.root / 'adb.log'
        fake = self.root / 'adb'
        fake.write_text('''#!/bin/sh
printf '%s|%s\\n' "$ANDROID_SERIAL" "$*" >> "$CALLS"
case "$*" in
    get-serialno) echo "$DEVICE";;
    *"shell getprop ro.kernel.qemu") echo "$QEMU";;
esac
''')
        fake.chmod(0o700)
        env = dict(PATH=str(self.root) + os.pathsep + os.environ['PATH'],
                   ANDROID_SERIAL='', CALLS=str(self.log), DEVICE='physical-test', QEMU='0')
        self.enterContext(patch.dict(os.environ, env))
        self.enterContext(patch.object(interop, 'InteropServer', return_value=contextlib.nullcontext()))
        self.enterContext(patch.object(interop, 'ROOT', self.root))
        (self.root / '.local').mkdir()
        self.enterContext(patch.object(interop.ssl, 'create_default_context'))
        self.enterContext(patch.object(sys, 'argv', ['interop.py', 'video']))

    def test_device_rejected_before_provisioning_exchange_or_cleanup(self):
        for serial, qemu in [('physical-test', '0'), ('emulator-5554', '0')]:
            with self.subTest(serial=serial), patch.dict(os.environ, DEVICE=serial, QEMU=qemu):
                self.log.write_text('')
                provision = subprocess.run(['bash', str(ANDROID / 'prepare-emulator.sh'), '35'],
                                           capture_output=True)
                self.assertNotEqual(provision.returncode, 0)
                with patch.object(interop, 'exchange', side_effect=RuntimeError('unexpected exchange')) as exchange:
                    with self.assertRaises((RuntimeError, subprocess.CalledProcessError)):
                        interop.main()
                self.assertFalse(exchange.called, 'exchange entered for an unverified device')
                calls = self.log.read_text().splitlines()
                self.assertTrue(calls)
                self.assertTrue(all(call.endswith('get-serialno') or
                                    call.endswith('shell getprop ro.kernel.qemu') for call in calls), calls)

    def test_provisioning_checks_sdk_on_selected_emulator(self):
        with patch.dict(os.environ, DEVICE='emulator-5562', QEMU='1'):
            # No SDK value is returned, so provisioning stops before touching the target.
            result = subprocess.run(['bash', str(ANDROID / 'prepare-emulator.sh'), '35'],
                                    capture_output=True)
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(self.log.read_text().splitlines(), [
            '|get-serialno', '|-s emulator-5562 shell getprop ro.kernel.qemu',
            'emulator-5562|shell getprop ro.build.version.sdk',
        ])

    def test_exchange_failure_cleans_up_only_pinned_emulator(self):
        with patch.dict(os.environ, DEVICE='emulator-5562', QEMU='1'):
            def interrupted(*args):
                self.assertEqual(os.environ['ANDROID_SERIAL'], 'emulator-5562')
                os.environ['DEVICE'] = 'physical-test'  # The default target changed.
                raise RuntimeError('interrupted synthetic exchange')

            with patch.object(interop, 'exchange', side_effect=interrupted):
                with self.assertRaisesRegex(RuntimeError, 'interrupted synthetic exchange'):
                    interop.main()
        cleanup = [line for line in self.log.read_text().splitlines() if 'getprop' not in line
                   and 'get-serialno' not in line]
        self.assertIn('emulator-5562|shell pm clear ' + interop.PACKAGE, cleanup)
        self.assertTrue(all(line.startswith('emulator-5562|') for line in cleanup), cleanup)
