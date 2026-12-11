#!/usr/bin/env python3
"""Installed GTK UI edits/deletes -> durable SQLCipher -> a real MLS peer.

Runs without a delivery server. This proves desktop UI/core persistence and peer
processing, not API delivery, physical platforms or PQ release qualification.
Invoke under a disposable Xvfb + session bus; all profile data is synthetic.
"""
import argparse
import hashlib
import json
import os
import re
from pathlib import Path
import subprocess
import sys
import tempfile
import time
import uuid

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / 'tests/crypto'))
from process_spike import Device
from linux_screen_lock import screenshot, wait_word, click_word
from profile_unlock import wait_store_passphrase


def wait_for(check, description, timeout=30):
    until = time.monotonic() + timeout
    while time.monotonic() < until:
        if check():
            return
        time.sleep(.15)
    raise AssertionError(description)


def keys(*args):
    subprocess.run(['xdotool', *args], check=True, timeout=8)


def exercise(client, output):
    output.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(prefix='linux-actions-') as name:
        folder = Path(name)
        alice, bob = Device(folder), Device(folder)
        alice.pin(bob)
        bob.pin(alice)
        group = str(uuid.uuid4())
        alice.call('create', group=group)
        welcome = alice.call('add', group=group, keypackage=bob.call('keypackage')['keypackage'])
        bob.call('join', group=group, welcome=welcome['welcome'])
        source = alice.call('queue', group=group, id=str(uuid.uuid4()), text='MeshOriginal')
        for device in (alice, bob):
            device.call('ingest', **source, sender=alice.identity, seq=1)
        alice.call('profile_put', profile=dict(username='meshfixture',
                   trustState='DEVICE_TRUSTED', endpoint='https://127.0.0.1:1',
                   deviceId=alice.identity, accessToken='test-only', group=group,
                   peerDevice=bob.identity, peerName='meshpeer', peerKey=bob.public,
                   trustConfirmed=True))
        (folder / 'ui-language').write_text('en')
        env = dict(os.environ, HOME=name, XDG_CONFIG_HOME=name, XDG_DATA_HOME=name,
                   XDG_CACHE_HOME=str(folder / 'cache'), GDK_BACKEND='x11',
                   LIBGL_ALWAYS_SOFTWARE='1', SECUREMESH_PROFILE=str(alice.path),
                   SECUREMESH_PROFILE_DIRECTORY=name)
        env.setdefault('SECUREMESH_CRYPTO_LIB', str(ROOT / 'src/crypto_core/target/debug/libsecuremesh_crypto.so'))
        app_log = (output / 'app.log').open('w')
        app = subprocess.Popen([str(client)], env=env, stdout=app_log, stderr=subprocess.STDOUT)
        window = None
        def capture(label):
            image = subprocess.check_output(['import', '-window', window, 'png:-'], timeout=8)
            (output / (label + '.png')).write_bytes(image)
        def open_actions(word):
            item = wait_word(window, word)
            keys('mousemove', '--window', window,
                 str(int(item['left']) + int(item['width']) // 2),
                 str(int(item['top']) + int(item['height']) // 2), 'click', '3')
        def row():
            rows = alice.call('timeline', group=group)['messages']
            assert len(rows) == 1
            return rows[0]
        def draft():
            wait_word(window, 'meshdraft')
            wait_for(lambda: alice.call('draft_get', group=group)['text'] == 'MeshDraft',
                     'Composer draft was not preserved exactly')
        try:
            window = subprocess.check_output(['xdotool', 'search', '--sync', '--onlyvisible',
                '--name', '^securemesh_client$'], text=True, timeout=30).splitlines()[0]
            keys('windowsize', window, '1280', '720')
            keys('windowfocus', '--sync', window)
            x, y = wait_store_passphrase(window)
            keys('mousemove', '--window', window, str(x), str(y), 'click', '1')
            subprocess.run(['xdotool', 'type', '--file', '-'], input=alice.password,
                           text=True, check=True, timeout=8)
            keys('key', 'Return')
            wait_word(window, 'meshoriginal')
            # The one-word composer placeholder is distinct from the source bubble.
            entries = screenshot(window)
            fields = [r for r in entries if r['text'].casefold() == 'message']
            assert fields, 'Missing composer placeholder'
            field = max(fields, key=lambda r: int(r['top']))
            keys('mousemove', '--window', window, str(int(field['left']) + 10),
                 str(int(field['top']) + int(field['height']) // 2), 'click', '1')
            keys('type', '--clearmodifiers', 'MeshDraft')
            draft()
            capture('01-source-draft')
            open_actions('meshoriginal')
            wait_word(window, 'edit')
            capture('02-actions-menu')
            click_word(window, 'edit')
            capture('02-after-edit-click')
            # The dialog editor initially contains the authenticated original.
            wait_word(window, 'change')
            keys('key', 'ctrl+a')
            keys('type', '--clearmodifiers', 'MeshReplacement')
            wait_word(window, 'meshreplacement')
            capture('02-edit-dialog')
            # Fixed 1280x720 Xvfb fixture: observed dialog Save button.
            # OCR excludes white text on this filled button; retain the screenshot.
            keys('mousemove', '--window', window, '818', '452', 'click', '1')
            wait_for(lambda: row().get('text') == 'MeshReplacement' and row().get('edited'),
                     'UI edit did not persist')
            draft()
            capture('03-edited-queued')
            open_actions('meshreplacement')
            click_word(window, 'delete')
            wait_word(window, 'copies')
            keys('key', 'Escape')
            assert row()['text'] == 'MeshReplacement' and not row().get('deleted')
            assert len(alice.call('outbox')['messages']) == 1
            draft()
            open_actions('meshreplacement')
            click_word(window, 'delete')
            wait_word(window, 'copies')
            capture('04-delete-confirmation')
            # Filled button observed in this fixed-size English fixture.
            keys('mousemove', '--window', window, '971', '406', 'click', '1')
            wait_for(lambda: row().get('deleted') and row().get('text') == '',
                     'UI deletion did not persist')
            wait_word(window, 'deleted')
            draft()
            capture('04-deleted-queued')
        except BaseException:
            if window is not None:
                capture('failure')
            raise
        finally:
            app.terminate()
            try:
                app.wait(timeout=10)
            except subprocess.TimeoutExpired:
                app.kill()
                app.wait(timeout=5)
            app_log.close()
            log_path = output / 'app.log'
            log_path.write_text(re.sub(r'The Dart VM service is listening on .*',
                                      'Dart VM debug service address omitted.',
                                      log_path.read_text()))
        # Fresh CLI process after window termination verifies persisted actions.
        queued = alice.call('outbox')['messages']
        assert len(queued) == 2 and len({m['id'] for m in queued}) == 2
        for seq, envelope in enumerate(queued, start=2):
            bob.call('ingest', **envelope, sender=alice.identity, seq=seq)
        remote = bob.call('timeline', group=group)['messages']
        assert len(remote) == 1 and remote[0]['deleted'] and remote[0]['text'] == ''
        assert alice.call('draft_get', group=group)['text'] == 'MeshDraft'
        result = dict(installedGtkUi=True, offline=True, editsQueued=1, deletesQueued=1,
                      cancellationPreservedMessage=True, draftRetainedExactly=True,
                      peerDecryptedActions=True, apiDeliveryQualified=False,
                      physicalPlatformQualified=False, buildMode='debug',
                      executableSha256=hashlib.sha256(client.read_bytes()).hexdigest(),
                      cryptoLibrarySha256=hashlib.sha256(Path(env['SECUREMESH_CRYPTO_LIB']).read_bytes()).hexdigest(),
                      bundleFiles={str(p.relative_to(client.parent)): hashlib.sha256(p.read_bytes()).hexdigest()
                                   for p in sorted(client.parent.rglob('*')) if p.is_file()})
        (output / 'result.json').write_text(json.dumps(result, indent=2) + '\n')
        print(json.dumps(result))


if __name__ == '__main__':
    parser = argparse.ArgumentParser()
    parser.add_argument('client', type=Path)
    parser.add_argument('output', type=Path)
    args = parser.parse_args()
    exercise(args.client.resolve(), args.output.resolve())
