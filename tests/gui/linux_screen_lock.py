#!/usr/bin/env python3
"""Exercise the Linux bundle with a real session bus, disposable vault and Xvfb."""
import csv
import io
import os
import signal as signals
from pathlib import Path
import subprocess
import sys
import tempfile
import time

import dbus
import dbus.lowlevel

from profile_unlock import wait_store_passphrase

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / 'tests/crypto'))
import process_spike

SERVICE = 'org.freedesktop.ScreenSaver'
OBJECT = '/org/freedesktop/ScreenSaver'


def signal(bus, signature, value):
    event = dbus.lowlevel.SignalMessage(OBJECT, SERVICE, 'ActiveChanged')
    event.append(value, signature=signature)
    bus.send_message(event)
    bus.flush()


def screenshot(window):
    image = subprocess.check_output(['import', '-window', window, 'png:-'], timeout=5)
    tsv = subprocess.run(['tesseract', 'stdin', 'stdout', '-l', 'eng', '--psm', '11', 'tsv'],
                         input=image, capture_output=True, check=True, timeout=8).stdout
    return list(csv.DictReader(io.StringIO(tsv.decode()), delimiter='\t', quoting=csv.QUOTE_NONE))


def wait_word(window, word):
    deadline = time.monotonic() + 15
    while time.monotonic() < deadline:
        for item in screenshot(window):
            if word in item['text'].lower():
                return item
        time.sleep(.15)
    raise AssertionError('Missing visible UI text: ' + word)


def click_word(window, word):
    item = wait_word(window, word)
    x = int(item['left']) + int(item['width']) // 2
    y = int(item['top']) + int(item['height']) // 2
    subprocess.run(['xdotool', 'mousemove', '--window', window, str(x), str(y), 'click', '1'], check=True)


def exercise(client, folder):
    if 'SECUREMESH_CRYPTO_CLI' in os.environ:
        process_spike.BIN = Path(os.environ['SECUREMESH_CRYPTO_CLI']).resolve()
    device = process_spike.Device(folder)
    device.call('profile_put', profile=dict(username='meshfixture', trustState='DEVICE_TRUSTED',
                endpoint='https://127.0.0.1:1', deviceId=device.identity, accessToken='test-only'))
    (folder / 'ui-language').write_text('en')
    env = dict(os.environ, HOME=str(folder), XDG_CONFIG_HOME=str(folder), XDG_DATA_HOME=str(folder),
               XDG_CACHE_HOME=str(folder / 'cache'),
               SECUREMESH_PROFILE=str(device.path), SECUREMESH_PROFILE_DIRECTORY=str(folder),
               GDK_BACKEND='x11', LIBGL_ALWAYS_SOFTWARE='1')
    if not (client.parent / 'lib/libsecuremesh_crypto.so').is_file():
        env.setdefault('SECUREMESH_CRYPTO_LIB', str(ROOT / 'src/crypto_core/target/debug/libsecuremesh_crypto.so'))
    owner = dbus.SessionBus(private=True)
    other = dbus.SessionBus(private=True)
    assert owner.request_name(SERVICE, dbus.bus.NAME_FLAG_DO_NOT_QUEUE) == dbus.bus.REQUEST_NAME_REPLY_PRIMARY_OWNER
    app = subprocess.Popen([client], env=env)
    try:
        window = subprocess.check_output(['xdotool', 'search', '--sync', '--onlyvisible', '--name',
                                          '^securemesh_client$'], text=True, timeout=30).splitlines()[0]
        subprocess.run(['xdotool', 'windowfocus', '--sync', window], check=True, timeout=5)

        def open_settings():
            x, y = wait_store_passphrase(window)
            subprocess.run(['xdotool', 'mousemove', '--window', window, str(x), str(y), 'click', '1'], check=True)
            subprocess.run(['xdotool', 'type', '--file', '-'], input=device.password, text=True, check=True)
            subprocess.run(['xdotool', 'key', 'Return'], check=True)
            # The first unlock opens the two-pane inbox. Reopening retains
            # Settings and its navigation rail. Match the visible state first.
            deadline = time.monotonic() + 15
            while time.monotonic() < deadline:
                words = screenshot(window)
                if any('settings' in item['text'].lower() for item in words):
                    break
                search = next((item for item in words if item['text'].lower() == 'search'), None)
                if search:
                    y = int(search['top']) + int(search['height']) // 2
                    subprocess.run(['xdotool', 'mousemove', '--window', window, '32', str(y),
                                    'click', '1'], check=True)
                    break
                time.sleep(.15)
            click_word(window, 'settings')
            wait_word(window, 'meshfixture')

        open_settings()
        signal(other, 'b', True)
        signal(owner, 's', 'true')
        signal(owner, 'b', False)
        for _ in range(3):
            assert any('meshfixture' in row['text'].lower() for row in screenshot(window))
        signal(owner, 'b', True)
        wait_store_passphrase(window)
        signal(owner, 'b', False)
        assert not any('meshfixture' in item['text'].lower() for item in screenshot(window))
        open_settings()
        print('PASS Linux ScreenSaver owner activation locked the open profile; manual reopen restored its identity.')
        if os.environ.get('SECUREMESH_TEST_DUMP_POLICY') == '1':
            # Inspect only procfs ownership. The fixture never reads process memory.
            assert os.geteuid() != 0 and Path('/proc/self/status').stat().st_uid == os.geteuid(), 'unprivileged control required'
            assert Path(f'/proc/{app.pid}/status').stat().st_uid == 0, 'unlocked client is dumpable'
            app.send_signal(signals.SIGABRT)
            result = os.waitid(os.P_PID, app.pid, os.WEXITED | os.WNOWAIT)
            assert result.si_code == os.CLD_KILLED and result.si_status == signals.SIGABRT, result
            assert app.wait(timeout=5) == -signals.SIGABRT
            print('PASS unlocked Linux release process terminated by SIGABRT without a kernel core dump.')

    finally:
        app.terminate()
        try:
            app.wait(timeout=5)
        except subprocess.TimeoutExpired:
            app.kill()
            app.wait()


if __name__ == '__main__':
    if len(sys.argv) == 3 and sys.argv[1] == '--isolated':
        with tempfile.TemporaryDirectory(prefix='securemesh-screen-lock-') as folder:
            exercise(Path(sys.argv[2]).resolve(), Path(folder))
    elif len(sys.argv) != 2:
        raise SystemExit('usage: linux_screen_lock.py /absolute/path/to/bundle/securemesh_client')
    else:
        with tempfile.TemporaryDirectory(prefix='securemesh-screen-bus-') as runtime:
            config = Path(runtime) / 'bus.conf'
            config.write_text('<busconfig><type>session</type><listen>unix:tmpdir=/tmp</listen>'
                              '<policy context="default"><allow own="*"/><allow send_destination="*"/>'
                              '<allow receive_sender="*"/></policy></busconfig>')
            env = dict(os.environ, XDG_RUNTIME_DIR=runtime,
                       GIO_USE_VFS='local', NO_AT_BRIDGE='1')
            subprocess.run(['dbus-run-session', '--config-file', str(config), '--', 'xvfb-run', '-a',
                            sys.executable, __file__, '--isolated', sys.argv[1]], env=env, check=True, timeout=120)
