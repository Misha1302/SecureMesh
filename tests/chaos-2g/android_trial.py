"""Drive the native trial APK on an explicitly selected disposable Android AVD."""
import hashlib
import json
from pathlib import Path
import re
import subprocess
import sys
import time

PACKAGE = 'com.example.securemesh_client'
ROOT = 'files/securemesh-netem'


def main(serial, apk, fixture):
    def adb(*args, **kwargs):
        return subprocess.run(['adb', '-s', serial, *args], check=True, **kwargs)

    def shell(*args):
        return adb('shell', *args, capture_output=True, text=True).stdout.strip()

    def app(*args):
        return shell('run-as', PACKAGE, *args)

    def put(name, data):
        path = f'{ROOT}/{name}'
        digest = hashlib.sha256(data).hexdigest()
        for attempt in range(3):
            try:
                # A one-way copy avoids echoing the SQLCipher database back through adbd.
                adb('shell', '-T', 'run-as', PACKAGE, 'dd', 'bs=65536', f'of={path}',
                    input=data, capture_output=True, timeout=15)
                if app('sha256sum', path).split()[0] != digest:
                    raise RuntimeError(f'Android fixture digest differs: {name}')
                return
            except subprocess.CalledProcessError as error:
                details = error.stderr or b''
                if isinstance(details, str):
                    details = details.encode()
                if attempt == 2 or not (b'offline' in details or b'not found' in details and b'device' in details):
                    raise
                adb('wait-for-device', timeout=10)
                if adb('emu', 'avd', 'name', capture_output=True, text=True).stdout.splitlines()[0].strip() != avd:
                    raise RuntimeError('Android fixture device changed during staging')

    if not re.fullmatch(r'emulator-[0-9]+', serial):
        raise ValueError('Expected a local disposable emulator')
    avd = adb('emu', 'avd', 'name', capture_output=True, text=True).stdout.splitlines()[0].strip()
    if not re.fullmatch(r'securemesh-netem-[A-Za-z0-9_-]+', avd):
        raise ValueError('Expected a project-owned securemesh-netem AVD')
    def installed_hash():
        path = shell('pm', 'path', PACKAGE).removeprefix('package:')
        return shell('sha256sum', path).split()[0] if path else None

    with apk.open('rb') as binary:
        digest = hashlib.file_digest(binary, 'sha256').hexdigest()
    if installed_hash() != digest:
        adb('install', '-r', '-t', apk, stdout=sys.stderr)
    if installed_hash() != digest:
        raise RuntimeError('Installed Android APK digest differs')
    adb('shell', 'am', 'force-stop', PACKAGE)
    # A host watchdog can kill this adapter before its finally block.
    # Drop stale SQLCipher sidecars, control markers and results before each launch.
    app('rm', '-rf', ROOT)
    app('mkdir', '-p', ROOT)
    ports = []
    data = json.loads(fixture.read_text())
    output, progress = Path(data['output']), Path(data['progress'])
    try:
        # Application support paths are private to the test APK's Android UID.
        base = app('pwd') + '/' + ROOT
        for i, device in enumerate(data['devices']):
            path = Path(device['path'])
            if Path(str(path) + '-wal').exists():
                raise RuntimeError('Fixture store still has a WAL')
            put(f'device-{i}.db', path.read_bytes())
            device['path'] = f'{base}/device-{i}.db'
            port = f'tcp:{15990+i}'
            owner = 'files/securemesh-netem-port-' + str(15990+i)
            mappings = [line.split()[-2:] for line in
                        adb('reverse', '--list', capture_output=True, text=True).stdout.splitlines()]
            existing = [pair for pair in mappings if len(pair) == 2 and pair[0] == port]
            if existing:
                if existing != [[port, port]] or owner.split('/')[-1] not in app('ls', 'files').split():
                    raise RuntimeError(f'Android port {port} is owned by a different fixture')
                adb('reverse', '--remove', port)
            app('touch', owner)
            adb('reverse', '--no-rebind', port, port, stdout=sys.stderr)
            ports.append((port, owner))
        put('tls.pem', Path(data['cert']).read_bytes())
        data['clock_ticks_per_second'] = int(shell('getconf', 'CLK_TCK'))
        data.update(cert=f'{base}/tls.pem', output=f'{base}/result.json', progress=f'{base}/progress.json',
                    library='libsecuremesh_crypto.so')
        put('fixture.json', json.dumps(data).encode())
        adb('shell', 'am', 'start', '-n', PACKAGE+'/.MainActivity', stdout=sys.stderr)
        def wait_marker(name, timeout):
            deadline = time.monotonic() + timeout
            while time.monotonic() < deadline:
                names = app('ls', ROOT).split()
                if 'failed' in names:
                    raise RuntimeError(app('cat', ROOT+'/failed'))
                if name in names:
                    return
                if 'progress.json' in names:
                    try:
                        snapshot = json.loads(app('cat', ROOT+'/progress.json'))
                    except json.JSONDecodeError:
                        pass
                    else:
                        progress.write_text(json.dumps(snapshot))
                time.sleep(2)
            raise TimeoutError('Android trial marker: ' + name)
        wait_marker('ready', 50)
        print('WARM_READY', flush=True)
        if sys.stdin.readline().strip() != 'RUN':
            raise RuntimeError('Missing netem start signal')
        app('touch', ROOT+'/run')
        wait_marker('finished', 1250)
        metadata = json.loads(app('cat', ROOT+'/result.json'))
        metadata['android'] = dict(avd=avd, api=shell('getprop', 'ro.build.version.sdk'),
                                   fingerprint=shell('getprop', 'ro.build.fingerprint'),
                                   abi=shell('getprop', 'ro.product.cpu.abi'), installed_apk_sha256=digest)
        output.write_text(json.dumps(metadata))
    finally:
        adb('shell', 'am', 'force-stop', PACKAGE)
        app('rm', '-rf', ROOT)
        for port, owner in ports:
            adb('reverse', '--remove', port)
            app('rm', '-f', owner)


if __name__ == '__main__':
    main(sys.argv[1], Path(sys.argv[2]).resolve(), Path(sys.argv[3]))
