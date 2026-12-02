#!/usr/bin/env python3
"""Cold replacement/rollback drill with disposable PostgreSQL instances and real encrypted media."""
import argparse
import base64
import hashlib
import json
import os
import secrets
import shutil
import socket
import subprocess
import sys
import tempfile
import time
import urllib.error
import urllib.parse
import urllib.request
import uuid
from contextlib import contextmanager
from pathlib import Path

import delivery as d
from directory import establish
from private_blobs import blob

sys.path.insert(0, str(d.ROOT / 'scripts'))
import recovery_bundle as backup


def docker(*args, **kwargs):
    return subprocess.run(['docker', *args], check=True, **kwargs)


@contextmanager
def container(image, ports, env=None):
    cmd = ['run', '-d', '--rm', '--pull=never']
    for port in ports:
        cmd.extend(['-p', f'127.0.0.1::{port}'])
    for name in env or {}:
        cmd.extend(['-e', name])
    container_id = docker(*cmd, image, env=os.environ | (env or {}),
                          capture_output=True, text=True).stdout.strip()
    try:
        yield container_id
    finally:
        docker('rm', '-fv', container_id, stdout=subprocess.DEVNULL)


def port(container_id, internal):
    return int(docker('port', container_id, f'{internal}/tcp', capture_output=True,
                      text=True).stdout.strip().rsplit(':', 1)[1])


def postgres(cluster, tool, *args, **kwargs):
    return docker('exec', '-i', cluster, tool, '-U', 'securemesh', '-d', 'securemesh',
                  *args, **kwargs)


class Host(d.Server):
    def __init__(self, source, password, mail, app_root, state, discriminator=None, api_dll=None):
        super().__init__('securemesh', legacy_bootstrap=False, api_dll=api_dll)
        app_root.mkdir(exist_ok=True)
        self.settings = dict(
            ConnectionStrings__Database=f'Host=127.0.0.1;Port={port(source, 5432)};Database=securemesh;Username=securemesh;Password={password}',
            VerificationEmail__Provider='Mailpit', VerificationEmail__MailpitPort=str(port(mail, 1025)),
            ASPNETCORE_CONTENTROOT=str(app_root), StateDirectory=str(state),
        )
        self.discriminator = discriminator

    def start(self):
        self.env.update(self.settings)
        self.env.pop('DataProtection__ApplicationDiscriminator', None)
        if self.discriminator is not None:
            self.env['DataProtection__ApplicationDiscriminator'] = self.discriminator
        super().start()


def sync_page(group, token, cursor=None, expected=200):
    query = {'conversationId': group, 'limit': 1}
    if cursor:
        query['cursor'] = cursor
    # Keep protected cursors out of exceptions if a control regresses.
    request = urllib.request.Request(d.BASE + '/v1/sync?' + urllib.parse.urlencode(query),
                                     headers={'Authorization': 'Bearer ' + token})
    try:
        response = urllib.request.urlopen(request, context=d.TLS, timeout=15)
    except urllib.error.HTTPError as error:
        response = error
    with response:
        payload = json.load(response)
        if response.status != expected:
            code = 'INVALID_CURSOR' if payload.get('code') == 'INVALID_CURSOR' else 'UNEXPECTED'
            raise AssertionError(f'Protected cursor expected HTTP {expected}, got {response.status} ({code})')
        return payload


def backup_identity(vault, name):
    key = vault / name
    exe = backup.AGE_DIR / 'age-keygen'
    subprocess.run([exe, '-o', key], check=True, capture_output=True)
    public = subprocess.check_output([exe, '-y', key], text=True).strip()
    return key, public


def snapshot(cluster, state, domain, recipient, bundle):
    with tempfile.TemporaryDirectory(dir=bundle.parent) as tmp:
        dump = Path(tmp) / 'database.dump'
        with dump.open('xb') as out:
            postgres(cluster, 'pg_dump', '-Fc', stdout=out)
        backup.seal(dump, state / 'cursor-keys', domain, recipient, bundle)


def restore(cluster, bundle, key, state):
    with tempfile.TemporaryDirectory(dir=state.parent) as tmp:
        stage = Path(tmp) / 'authenticated'
        backup.open_bundle(bundle, key, stage)
        with (stage / 'database.dump').open('rb') as inp:
            postgres(cluster, 'pg_restore', '--single-transaction', '--no-owner', stdin=inp)
        state.mkdir()
        shutil.move(stage / 'cursor-keys', state / 'cursor-keys')
        return (stage / 'application-discriminator').read_bytes().decode('utf-8')


def scalar(cluster, sql):
    return postgres(cluster, 'psql', '-XAtc', sql, capture_output=True, text=True).stdout.strip()


def check_rejected_backup(target, bundle, identity, state):
    tables = "SELECT count(*) FROM pg_tables WHERE schemaname = 'public'"
    assert scalar(target, tables) == '0'
    try:
        restore(target, bundle, identity, state)
    except subprocess.CalledProcessError as error:
        assert error.cmd[:2] == [backup.AGE_DIR / 'age', '-d'] and error.returncode == 1
    else:
        raise AssertionError('Invalid recovery archive was accepted')
    assert not state.exists() and scalar(target, tables) == '0'


def exercise(root, source, target, onward, password, mail, previous_api):
    original, replacement = root / 'original-install', root / 'different-install'
    old_state, new_state = root / 'original-state', root / 'replacement-state'
    with Host(source, password, mail, original, old_state, api_dll=previous_api):
        a,b = [d.account(root) for _ in range(2)]
        a['device'].pin(b['device']); b['device'].pin(a['device'])
        group = establish(a, b)
        sender, receiver = a['device'], b['device']
        owner, peer = a['session']['accessToken'], b['session']['accessToken']
        mid = str(uuid.uuid4())
        text = 'replacement-' + uuid.uuid4().hex
        encrypted = sender.call('queue', group=group, id=mid, text=text)
        first = d.request('/v1/messages', d.envelope(encrypted, group), token=owner)
        assert first['durable'] and first['serverSequence'] == 1
        sender.call('saved', group=group, id=mid, seq=1)
        # Persist an actual offline recipient cursor at seq 1 before the snapshot.
        d.sync(receiver, peer, group)
        cursor = receiver.call('cursor', group=group)['cursor']
        assert cursor and receiver.call('history', group=group)['events'][0]['text'] == text
        attachment = {'group': group, 'id': str(uuid.uuid4())}
        plain = os.urandom(96 * 1024)
        staged = sender.call('attachment_prepare', **attachment, name='fixture.bin',
                             media='file', data=base64.b64encode(plain).decode())
        sealed = base64.b64decode(sender.call('attachment_ciphertext', **attachment)['ciphertext'])
        route = f"/v1/conversations/{group}/blobs/{staged['blobId']}"
        blob(route, owner, 'PUT', 201, sealed)
        envelope = sender.call('attachment_queue', **attachment)
        second = d.request('/v1/messages', d.envelope(envelope, group), token=owner)
        assert second['durable'] and second['serverSequence'] == 2

    vault = root / 'operator-identities'
    vault.mkdir(mode=0o700)
    key, recipient = backup_identity(vault, 'recovery.agekey')
    unrelated, _ = backup_identity(vault, 'unrelated.agekey')
    archive = root / 'cold-snapshot.age'
    snapshot(source, old_state, str(original) + os.sep, recipient, archive)
    check_rejected_backup(target, archive, unrelated, new_state)
    damaged = root / 'damaged.age'
    shutil.copyfile(archive, damaged)
    with damaged.open('r+b') as out:
        out.seek(-1, os.SEEK_END)
        last = out.read(1)[0]
        out.seek(-1, os.SEEK_END)
        out.write(bytes([last ^ 1]))
    check_rejected_backup(target, damaged, key, new_state)
    domain = restore(target, archive, key, new_state)

    with Host(target, password, mail, replacement, new_state):
        assert sync_page(group, peer, cursor, 400)['code'] == 'INVALID_CURSOR'
    with Host(target, password, mail, replacement, root / 'foreign-state', domain):
        assert sync_page(group, peer, cursor, 400)['code'] == 'INVALID_CURSOR'
        assert sync_page(group, peer)['messages'][0]['clientMessageId'] == mid
    with Host(target, password, mail, replacement, new_state, domain):
        page = sync_page(group, peer, cursor)
        assert [item['clientMessageId'] for item in page['messages']] == [attachment['id']]
        assert sync_page(group, owner, cursor, 400)['code'] == 'INVALID_CURSOR'
        d.sync(receiver, peer, group)
        assert receiver.call('cursor', group=group)['seq'] == 2
        recovered = blob(route, peer, 'GET', 200)
        assert recovered == sealed
        opened = receiver.call('attachment_open', **attachment,
                               ciphertext=base64.b64encode(recovered).decode())
        assert hashlib.sha256(base64.b64decode(opened['data'])).digest() == hashlib.sha256(plain).digest()
        retry = d.request('/v1/messages', d.envelope(envelope, group), token=owner)
        assert retry['alreadyCommitted'] and retry['serverSequence'] == 2
    # Return to the untouched source before allowing new user writes on the target.
    with Host(source, password, mail, original, old_state, api_dll=previous_api):
        assert sync_page(group, peer, cursor)['messages'][0]['clientMessageId'] == attachment['id']
        assert sync_page(group, peer, page['nextCursor'])['messages'] == []
        assert blob(route, peer, 'GET', 200) == sealed
    # Admit a first new write. The original source now lacks acknowledged data.
    with Host(target, password, mail, replacement, new_state, domain):
        sender.call('saved', group=group, id=attachment['id'], seq=2)
        fresh_id, fresh_text = str(uuid.uuid4()), 'post-cutover-' + uuid.uuid4().hex
        fresh = sender.call('queue', group=group, id=fresh_id, text=fresh_text)
        fresh_ack = d.request('/v1/messages', d.envelope(fresh, group), token=owner)
        assert fresh_ack['durable'] and fresh_ack['serverSequence'] == 3
        sender.call('saved', group=group, id=fresh_id, seq=3)
        sender.call('profile_put', profile={**a['session'], 'endpoint': d.BASE})
        pending = sender.call('refresh_prepare', endpoint=d.BASE)['request']
        # The server commits; the client deliberately leaves the receipt unread
        # and its old token journaled when this host is fenced for backup.
        d.request('/v1/auth/refresh/device', pending)
    count_fresh = "SELECT count(*) FROM messages WHERE seq=3"
    assert scalar(source, count_fresh) == '0' and scalar(target, count_fresh) == '1'
    # Keep the stale source fenced. Recover forward into a third empty cluster.
    current = root / 'post-cutover.age'
    snapshot(target, new_state, domain, recipient, current)
    third_state = root / 'onward-state'
    third_domain = restore(onward, current, key, third_state)
    with Host(onward, password, mail, root / 'onward-install', third_state, third_domain):
        retry = sender.call('refresh_prepare', endpoint=d.BASE)['request']
        assert retry == pending
        reply = d.request('/v1/auth/refresh/device', retry)
        owner = sender.call('refresh_complete', response=reply)['profile']['accessToken']
        assert d.request('/v1/users/me', token=owner)['deviceId'] == sender.identity
        assert sync_page(group, peer, page['nextCursor'])['messages'][0]['clientMessageId'] == fresh_id
        d.sync(receiver, peer, group)
        assert receiver.call('cursor', group=group)['seq'] == 3
        assert any(e.get('text') == fresh_text for e in receiver.call('history', group=group)['events'])
        assert blob(route, peer, 'GET', 200) == sealed
        replay = d.request('/v1/messages', d.envelope(fresh, group), token=owner)
        assert replay['alreadyCommitted'] and replay['serverSequence'] == 3
    print('PASS: wrong identity and corrupt tail rejected before SQL/key installation; previous cursor, '
          'encrypted attachment and deduplication survived recipient-encrypted restore; pre-write rollback '
          'and post-write recovery to a third cluster preserved acknowledged seq 3 and the signed refresh receipt.')


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--source-api', type=Path, help='optional previous trusted API DLL for source and rollback hosts')
    args = parser.parse_args()
    os.umask(0o077)
    images = [docker('compose', '--profile', 'mail', 'config', '--images', name,
                     cwd=d.ROOT, capture_output=True, text=True).stdout.strip() for name in ('db', 'mailpit')]
    password = secrets.token_urlsafe(32)
    pg_env = dict(POSTGRES_PASSWORD=password, POSTGRES_USER='securemesh')
    with tempfile.TemporaryDirectory(prefix='replacement-', dir=d.ROOT / '.local') as tmp, \
            container(images[0], [5432], pg_env) as source, container(images[0], [5432], pg_env) as target, \
            container(images[0], [5432], pg_env) as onward, container(images[1], [8025,1025]) as mail:
        for cluster in (source, target, onward):
            for _ in range(120):
                ready = subprocess.run(['docker','exec',cluster,'pg_isready','-h','127.0.0.1','-U','securemesh'],
                                       capture_output=True)
                if ready.returncode == 0:
                    break
                time.sleep(.25)
            else:
                raise TimeoutError('Disposable PostgreSQL did not start')
        with socket.socket() as sock:
            sock.bind(('127.0.0.1', 0))
            api_port = sock.getsockname()[1]
        d.BASE = f'https://127.0.0.1:{api_port}'
        os.environ['SECUREMESH_TEST_URLS'] = d.BASE
        os.environ['SECUREMESH_TEST_MAIL_HTTP_PORT'] = str(port(mail,8025))
        exercise(Path(tmp), source, target, onward, password, mail, args.source_api)


if __name__ == '__main__':
    main()
