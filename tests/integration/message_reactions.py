#!/usr/bin/env python3
"""Real TLS/API/PostgreSQL and independent persistent MLS reaction clients."""
import base64
import hashlib
import json
import socket
import tempfile
import uuid
from pathlib import Path

import delivery as d
import local_services


def main():
    with socket.socket() as reservation:
        reservation.bind(('127.0.0.1', 0))
        port = reservation.getsockname()[1]
    d.BASE = f'https://127.0.0.1:{port}'
    with local_services.database() as database, d.Server(database=database) as server, tempfile.TemporaryDirectory(
        prefix='reaction-e2e-', dir=d.ROOT / '.local'
    ) as directory:
        root = Path(directory)
        a, b, outsider = [d.account(root) for _ in range(3)]
        da, db = a['device'], b['device']
        at, bt = a['session']['accessToken'], b['session']['accessToken']
        da.pin(db)
        db.pin(da)
        group = str(uuid.uuid4())
        da.call('create', group=group)
        joined = da.call('add', group=group, keypackage=db.call('keypackage')['keypackage'])
        db.call('join', group=group, welcome=joined['welcome'])
        d.request('/v1/conversations', dict(id=group, deviceIds=[da.identity, db.identity],
                  initialEpoch=joined['epoch']), token=at, expected=201)
        first = da.call('queue', group=group, id=str(uuid.uuid4()), text='Private reaction target')
        stream = d.Stream(at, da)
        try:
            ack = stream.send(first, group)
            assert ack.kind == d.wire.DURABLE_ACK
        finally:
            stream.close()
        d.sync(da, at, group)
        d.sync(db, bt, group)
        target = dict(id=first['id'], sender=da.identity)

        # Each Device.call opens a fresh OS process and encrypted database.
        reaction = db.call('reaction_queue', group=group, id=str(uuid.uuid4()), target=target, emoji='❤️')
        assert reaction in db.call('outbox')['messages']
        assert reaction['kind'] == first['kind'] == 1
        assert db.call('reaction_summary', group=group, target=target)['reactions'] == [
            dict(emoji='❤️', count=1, own=True)]
        saved = d.request('/v1/messages', d.envelope(reaction, group), token=bt)
        # Lost ACK, server restart and repeated immutable ciphertext.
        server.restart()
        retry = d.request('/v1/messages', d.envelope(reaction, group), token=bt)
        assert retry['alreadyCommitted'] and retry['serverSequence'] == saved['serverSequence']
        d.request('/v1/messages', d.envelope(reaction, group),
                  token=outsider['session']['accessToken'], expected=403)
        d.sync(da, at, group, limit=1)
        d.sync(db, bt, group, limit=1)
        assert da.call('reaction_summary', group=group, target=target)['reactions'] == [
            dict(emoji='❤️', count=1, own=False)]
        assert len(da.call('timeline', group=group)['messages']) == 1
        assert len(db.call('timeline', group=group)['messages']) == 1
        assert not db.call('outbox')['messages']

        # Removal is another durable encrypted event; it does not delete the text.
        remove = db.call('reaction_queue', group=group, id=str(uuid.uuid4()), target=target, emoji='')
        d.request('/v1/messages', d.envelope(remove, group), token=bt)
        d.sync(da, at, group)
        d.sync(db, bt, group)
        assert da.call('reaction_summary', group=group, target=target)['reactions'] == []
        after = da.call('queue', group=group, id=str(uuid.uuid4()), text='Text still delivers after reaction removal')
        d.request('/v1/messages', d.envelope(after, group), token=at)
        d.sync(da, at, group)
        d.sync(db, bt, group)
        assert len(db.call('timeline', group=group)['messages']) == 2
        assert db.call('cursor', group=group)['seq'] == 4
        proof = db.call('cursor', group=group, receiptAfter=0).get('deliveryReceipt')
        assert proof is not None, 'Durable journal receipt must survive non-text application events'
        assert b'Private reaction target' not in base64.b64decode(first['ciphertext'])
        # Only the original author device can edit/delete the target. Each
        # operation remains an opaque kind-1 envelope with durable retry.
        db.call('edit_queue', reject=True, group=group, id=str(uuid.uuid4()),
                target=target, text='Unauthorized replacement')
        edit = da.call('edit_queue', group=group, id=str(uuid.uuid4()),
                       target=target, text='Edited private target')
        assert edit in da.call('outbox')['messages']
        d.request('/v1/messages', d.envelope(edit, group), token=at)
        d.sync(da, at, group)
        d.sync(db, bt, group)
        changed = next(m for m in db.call('timeline', group=group)['messages'] if m['id'] == first['id'])
        assert changed['edited'] and changed['text'] == 'Edited private target'
        assert not db.call('search_history', group=group, query='Private reaction target')['messages']
        assert db.call('search_history', group=group, query='Edited private target')['messages']
        deletion = da.call('delete_queue', group=group, id=str(uuid.uuid4()), target=target)
        assert deletion in da.call('outbox')['messages']
        saved_delete = d.request('/v1/messages', d.envelope(deletion, group), token=at)
        server.restart()
        duplicate_delete = d.request('/v1/messages', d.envelope(deletion, group), token=at)
        assert duplicate_delete['alreadyCommitted'] and duplicate_delete['serverSequence'] == saved_delete['serverSequence']
        d.sync(da, at, group, limit=1)
        d.sync(db, bt, group, limit=1)
        deleted = next(m for m in db.call('timeline', group=group)['messages'] if m['id'] == first['id'])
        assert deleted['deleted'] and deleted['text'] == ''
        assert not db.call('search_history', group=group, query='Edited private target')['messages']
        da.call('edit_queue', reject=True, group=group, id=str(uuid.uuid4()),
                target=target, text='Cannot resurrect deleted text')
        assert db.call('cursor', group=group)['seq'] == 6
        assert not da.call('outbox')['messages']
        print(json.dumps({
            'result': 'PASS', 'scope': 'Linux process/API reaction integration, not platform qualification',
            'journal_events': 6, 'visible_messages': 2,
            'binary_sha256': hashlib.sha256(d.Device.call.__globals__['BIN'].read_bytes()).hexdigest(),
            'checks': ['offline-persistence', 'lost-ack-retry', 'server-restart', 'unauthorized-sender',
                       'encrypted-reaction', 'remove', 'no-action-bubble', 'subsequent-text', 'durable-receipt', 'author-only-edit', 'delete-retry', 'search-projection', 'no-resurrection'],
        }, ensure_ascii=False))


if __name__ == '__main__':
    main()
