#!/usr/bin/env python3
"""Actual SIGABRT boundaries for MLS actions, SQLCipher queue/projection and cursor.

No network service is involved. `saved` models the local persistence of a durable
ACK; server-commit ambiguity is covered separately by message_actions_run.py.
Every command opens the real CLI in a new OS process.
"""
import json
from pathlib import Path
import signal
import subprocess
import tempfile
import uuid

from process_spike import BIN, ROOT, Device


def identifier():
    return str(uuid.uuid4())


def abort(device, op, **args):
    process = subprocess.run(
        [str(BIN), str(device.path)],
        input=json.dumps(dict(op=op, passphrase=device.password,
                              crash_before_commit=True, **args)),
        text=True, capture_output=True, timeout=30)
    # A rejected request isn't evidence of the intended post-write crash point.
    assert process.returncode == -signal.SIGABRT, (op, process.returncode)
    assert not process.stdout, 'A pre-COMMIT crash returned a successful result'


def source_row(device, group, source):
    rows = device.call('timeline', group=group)['messages']
    return next(row for row in rows if row['id'] == source)


def scenario(directory, op):
    alice, bob = Device(directory), Device(directory)
    alice.pin(bob)
    bob.pin(alice)
    group = identifier()
    alice.call('create', group=group)
    welcome = alice.call('add', group=group,
                         keypackage=bob.call('keypackage')['keypackage'])
    bob.call('join', group=group, welcome=welcome['welcome'])
    source = alice.call('queue', group=group, id=identifier(), text='source sentinel')
    for device in (alice, bob):
        device.call('ingest', **source, sender=alice.identity, seq=1)
    sender, recipient = (bob, alice) if op == 'reaction_queue' else (alice, bob)
    target = dict(id=source['id'], sender=alice.identity)
    args = dict(group=group, id=identifier(), target=target)
    if op == 'reaction_queue':
        args['emoji'] = '👍'
    elif op == 'edit_queue':
        args['text'] = 'edited sentinel'
    sender_before = sender.call('timeline', group=group)
    recipient_before = recipient.call('timeline', group=group)

    # Crypto ratchet, action state, control-ID reservation and outgoing ciphertext
    # must all roll back, or the same-ID retry either fails or silently disappears.
    abort(sender, op, **args)
    assert sender.call('outbox')['messages'] == []
    assert sender.call('timeline', group=group) == sender_before
    action = sender.call(op, **args)
    assert sender.call(op, **args) == action
    assert sender.call('outbox')['messages'] == [action]
    local = source_row(sender, group, source['id'])
    pending_field = 'reactionsPending' if op == 'reaction_queue' else 'mutationPending'
    assert local[pending_field] is True
    if op == 'reaction_queue':
        assert local['reactions'] == [dict(emoji='👍', count=1, own=True)]
    elif op == 'edit_queue':
        assert local['edited'] is True and local['text'] == 'edited sentinel'
    else:
        assert local['deleted'] is True and local['text'] == ''

    packet = dict(**action, sender=sender.identity, seq=2)
    # The receiver aborts after decrypt/apply/journal/cursor writes. Reopening must
    # expose neither a partial materialized action nor a receipt for uncommitted seq2.
    abort(recipient, 'ingest', **packet)
    assert recipient.call('timeline', group=group) == recipient_before
    cursor = recipient.call('cursor', group=group, receiptAfter=1)
    assert cursor['seq'] == 1 and 'deliveryReceipt' not in cursor
    applied = recipient.call('ingest', **packet)
    assert applied['event']['revision'] == 1
    assert recipient.call('ingest', **packet)['duplicate'] is True
    assert recipient.call('cursor', group=group)['seq'] == 2
    peer = source_row(recipient, group, source['id'])
    if op == 'reaction_queue':
        assert peer['reactions'] == [dict(emoji='👍', count=1, own=False)]
    elif op == 'edit_queue':
        assert peer['edited'] is True and peer['text'] == 'edited sentinel'
    else:
        assert peer['deleted'] is True and peer['text'] == ''

    ack = dict(group=group, id=action['id'], seq=2)
    abort(sender, 'saved', **ack)
    assert sender.call('outbox')['messages'] == [action]
    assert source_row(sender, group, source['id'])[pending_field] is True
    assert sender.call(op, **args) == action
    sender.call('saved', **ack)
    assert sender.call('saved', **ack)['already_saved'] is True
    assert sender.call('outbox')['messages'] == []
    assert source_row(sender, group, source['id'])[pending_field] is False
    sender.call('ingest', **packet)
    assert sender.call('ingest', **packet)['duplicate'] is True
    # Even post-ACK retries (including terminal delete) preserve the exact envelope.
    assert sender.call(op, **args) == action

    following = sender.call('queue', group=group, id=identifier(), text='after crash sentinel')
    for device in (sender, recipient):
        device.call('ingest', **following, sender=sender.identity, seq=3)
        rows = device.call('timeline', group=group)['messages']
        assert len(rows) == 2 and {row['id'] for row in rows} == {source['id'], following['id']}
        assert next(row for row in rows if row['id'] == following['id'])['text'] == 'after crash sentinel'
        assert device.call('cursor', group=group)['seq'] == 3
        assert device.call('outbox')['messages'] == []
        # Persisted action originals and visible text remain encrypted at rest.
        for path in (device.path, Path(str(device.path) + '-wal')):
            if path.exists():
                raw = path.read_bytes()
                assert b'source sentinel' not in raw and b'after crash sentinel' not in raw
    return dict(action=op, aborts=3, receiver_cursor=3, visible_rows=2, exact_retry=True)


def main():
    with tempfile.TemporaryDirectory(prefix='securemesh-actions-crash-', dir=ROOT / '.local') as tmp:
        results = [scenario(Path(tmp), op) for op in ('reaction_queue', 'edit_queue', 'delete_queue')]
    print(json.dumps({'outcome': 'PASS', 'actual_sigabrt_count': 9, 'cases': results}))


if __name__ == '__main__':
    main()
