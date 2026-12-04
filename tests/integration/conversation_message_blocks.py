#!/usr/bin/env python3
"""Established MLS message pause through HTTPS/WSS and live PostgreSQL."""
import argparse
import hashlib
import json
import os
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
from subprocess import CalledProcessError
import tempfile
from unittest.mock import patch
import uuid

import delivery as d
from delivery_recovery_serialization import hold_row, scalar, wait_for
from directory import establish
from private_blobs import CHUNK, blob, database, postgres


def run(pre_block):
    d.BASE = 'https://127.0.0.1:5297'
    with database() as db, d.Server(db, legacy_bootstrap=False) as server, tempfile.TemporaryDirectory() as scratch:
        sender, receiver, outsider = (d.account(Path(scratch)) for _ in range(3))
        a, b = sender['device'], receiver['device']
        a.pin(b)
        b.pin(a)
        group = establish(sender, receiver)
        at, bt, ot = (account['session']['accessToken'] for account in (sender, receiver, outsider))
        route = f'/v1/conversations/{group}/message-block'
        messages = '/v1/messages'

        def queue(device, text):
            return device.call('queue', group=group, id=str(uuid.uuid4()), text=text)

        def observed(revision, blocked):
            for token in (at, bt):
                row, = (row for row in d.request('/v1/conversations', token=token) if row['id'] == group)
                assert row['messageBlock'] == {'revision': revision, 'blocked': blocked}
            assert all(row['id'] != group for row in d.request('/v1/conversations', token=ot))

        first = queue(a, 'Already accepted before the block')
        pending = queue(a, 'Pending until the recipient resumes')
        reverse = queue(b, 'Reverse delivery is also paused')
        saved = d.request(messages, d.envelope(first, group), token=at)
        assert saved['durable'] and saved['serverSequence'] == 1
        assert d.request(route, token=bt) == {'blockedByYou': False, 'paused': False}
        observed(0, False)
        missing = f'/v1/conversations/{uuid.uuid4()}/message-block'
        for method in ('GET', 'PUT', 'DELETE'):
            denied = d.request(route, token=ot, method=method, expected=404)
            assert denied == d.request(missing, token=ot, method=method, expected=404)
            assert denied == {'code': 'MESSAGE_BLOCK_UNAVAILABLE'}
        d.request(route, method='PUT', expected=401)

        # Start an attachment, then pause delivery before its final chunk.
        upload = f'/v1/conversations/{group}/blobs/{uuid.uuid4()}'
        single = f'/v1/conversations/{group}/blobs/{uuid.uuid4()}'
        payload = os.urandom(CHUNK + 32)
        headers = {'X-Blob-Length': str(len(payload)), 'X-Blob-SHA256': hashlib.sha256(payload).hexdigest()}
        def chunk(offset, status):
            return json.loads(blob(f'{upload}/parts?offset={offset}', at, 'PUT', status,
                                   payload[offset:offset+CHUNK], extra=headers))
        assert chunk(0, 200)['offset'] == CHUNK

        # Make the block waiter first on the same conversation row, then send.
        # Both observed requests begin before the artificial lock is released.
        with ThreadPoolExecutor(max_workers=2) as pool:
            with hold_row(db, f"SELECT id FROM conversations WHERE id='{group}' FOR UPDATE"):
                # A nonmember's access decision is independent of the member's held row.
                assert d.request(route, token=ot, expected=404) == {'code': 'MESSAGE_BLOCK_UNAVAILABLE'}
                blocking = pool.submit(d.request, route, token=bt, method='PUT')
                wait_for(db, "wait_event_type='Lock' AND query LIKE 'SELECT c.account_removed FROM conversations c%FOR UPDATE OF c%'")
                late = pool.submit(d.request, messages, d.envelope(pending, group), token=at, expected=409)
                wait_for(db, "wait_event_type='Lock' AND query LIKE 'SELECT epoch,next_seq,account_removed FROM conversations%'")
            assert blocking.result(timeout=10) == {'blockedByYou': True, 'paused': True}
            assert late.result(timeout=10) == {'code': 'CONVERSATION_MESSAGES_BLOCKED'}
        assert d.request(route, token=at) == {'blockedByYou': False, 'paused': True}
        assert d.request(route, token=bt, method='PUT')['blockedByYou']
        server.restart()
        observed(1, True)
        assert d.request(messages, d.envelope(first, group), token=at)['serverSequence'] == 1
        assert d.request(messages, d.envelope(reverse, group), token=bt, expected=409)['code'] == 'CONVERSATION_MESSAGES_BLOCKED'
        assert chunk(0, 200)['offset'] == CHUNK
        assert chunk(CHUNK, 409)['code'] == 'CONVERSATION_MESSAGES_BLOCKED'
        assert json.loads(blob(single, bt, 'PUT', 409, payload))['code'] == 'CONVERSATION_MESSAGES_BLOCKED'
        assert json.loads(blob(upload + '/parts', at, 'GET', 200))['offset'] == CHUNK
        stream = d.Stream(at, a)
        try:
            denied = stream.send(pending, group)
            assert denied.kind == d.wire.SERVER_ERROR and denied.server_error.stable_code == 'CONVERSATION_MESSAGES_BLOCKED'
            assert stream.send(first, group).durable_ack.server_sequence == 1
        finally:
            stream.close()
        if pre_block:
            # Both binaries share one DB. The old server cannot interpret the
            # block, so it returns its generic storage failure instead of an ACK.
            with patch.object(d, 'BASE', 'https://127.0.0.1:5298'), d.Server(
                db, legacy_bootstrap=False, api_dll=pre_block,
            ):
                assert d.request(messages, d.envelope(pending, group), token=at, expected=503)['code'] == 'STORAGE_UNAVAILABLE'
                assert d.request(messages, d.envelope(first, group), token=at)['serverSequence'] == 1
                old_stream = d.Stream(at, a)
                try:
                    denied = old_stream.send(pending, group)
                    assert denied.kind == d.wire.SERVER_ERROR and denied.server_error.code == 503
                    assert old_stream.send(first, group).durable_ack.server_sequence == 1
                finally:
                    old_stream.close()

        # Simulate a writer that mutates bookkeeping before INSERT (as roster
        # commit does). The guard must roll back all writes in that transaction.
        try:
            scalar(db, f"""BEGIN;
                UPDATE conversations SET next_seq=2,epoch=2 WHERE id='{group}';
                INSERT INTO messages(id,conversation_id,seq,device_id,client_id,ciphertext,digest,epoch,kind)
                SELECT gen_random_uuid(),conversation_id,2,device_id,gen_random_uuid(),ciphertext,digest,1,3
                FROM messages WHERE conversation_id='{group}' AND seq=1;
                COMMIT;""")
        except CalledProcessError as error:
            assert 'Conversation message delivery is paused' in error.stderr
        else:
            raise AssertionError('Database admitted a new envelope while paused')

        # A full restore installs trigger definitions after restoring already
        # accepted history and the active block rows.
        with database() as restored, tempfile.TemporaryFile() as dump:
            postgres('pg_dump', '-U', 'securemesh', '-d', db, '-Fc', stdout=dump)
            dump.seek(0)
            postgres('pg_restore', '-U', 'securemesh', '-d', restored, '--no-owner',
                     '--exit-on-error', stdin=dump)
            assert scalar(restored, f"SELECT count(*) FROM messages WHERE conversation_id='{group}'") == '1'
            assert scalar(restored, f"SELECT count(*) FROM conversation_message_blocks WHERE conversation_id='{group}'") == '1'
            assert scalar(restored, f"SELECT message_block_revision FROM conversations WHERE id='{group}'") == '1'
            assert scalar(restored, "SELECT count(*) FROM pg_trigger WHERE tgname='conversation_message_delivery_open'") == '1'
        assert scalar(db, f"SELECT next_seq,epoch FROM conversations WHERE id='{group}'") == '1|1'
        d.sync(b, bt, group)
        assert b.call('cursor', group=group)['seq'] == 1
        assert b.call('history', group=group)['events'][0]['text'] == 'Already accepted before the block'

        assert d.request(route, token=at, method='PUT') == {'blockedByYou': True, 'paused': True}
        observed(1, True)
        assert d.request(route, token=bt, method='DELETE') == {'blockedByYou': False, 'paused': True}
        observed(1, True)
        d.request(messages, d.envelope(pending, group), token=at, expected=409)
        assert d.request(route, token=at, method='DELETE') == {'blockedByYou': False, 'paused': False}
        observed(2, False)
        assert chunk(CHUNK, 200)['complete']
        blob(single, bt, 'PUT', 201, payload)
        assert blob(upload, bt, 'GET', 200) == payload
        assert d.request(messages, d.envelope(pending, group), token=at)['serverSequence'] == 2
        assert d.request(messages, d.envelope(reverse, group), token=bt)['serverSequence'] == 3
        d.sync(b, bt, group)
        d.sync(a, at, group)
        assert b.call('cursor', group=group)['seq'] == a.call('cursor', group=group)['seq'] == 3
        assert [e['text'] for e in b.call('history', group=group)['events']] == [
            'Already accepted before the block', 'Pending until the recipient resumes']
        assert [e['text'] for e in a.call('history', group=group)['events']] == [
            'Reverse delivery is also paused']
        # This preference does not silently activate the legacy invite block.
        assert d.request('/v1/contact-blocks', token=bt) == {'items': []}

        # The established-pair pause must not obstruct device revocation.
        assert d.request(route, token=bt, method='PUT')['paused']
        d.request(f'/v1/devices/{a.identity}', token=at, method='DELETE', expected=204)
        d.request(f'/v1/sync?conversationId={group}', token=at, expected=401)
        assert not d.request(route, token=bt, method='DELETE')['paused']
        revoked_peer_upload = f'/v1/conversations/{group}/blobs/{uuid.uuid4()}'
        assert json.loads(blob(revoked_peer_upload, bt, 'PUT', 409, payload))['code'] == 'MLS_ROSTER_REKEY_REQUIRED'
        assert json.loads(blob(revoked_peer_upload + '/parts?offset=0', bt, 'PUT', 409,
                               payload[:CHUNK], extra=headers))['code'] == 'MLS_ROSTER_REKEY_REQUIRED'
        after_revoke = queue(b, 'Must remain queued until a safe roster is available')
        assert d.request(messages, d.envelope(after_revoke, group), token=bt, expected=409)['code'] == 'MLS_ROSTER_REKEY_REQUIRED'
        assert scalar(db, f"SELECT next_seq,epoch FROM conversations WHERE id='{group}'") == '3|1'
    print('PASS established message blocks, concurrent gate, HTTPS/WSS, stable ACK, MLS resume and history')


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--pre-block', type=Path, help='Debug API DLL from before message blocking')
    run(parser.parse_args().pre_block)
