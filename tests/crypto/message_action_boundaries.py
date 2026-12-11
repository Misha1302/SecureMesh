#!/usr/bin/env python3
"""Real MLS regression: stale reply drafts and text-only Nearby mutation guards."""
from pathlib import Path
import tempfile
import uuid
from process_spike import Device, PersistentDevice, ROOT


def uid():
    return str(uuid.uuid4())


def pair(root):
    a, b = Device(root), Device(root)
    a.pin(b)
    b.pin(a)
    g = uid()
    a.call('create', group=g)
    welcome = a.call('add', group=g, keypackage=b.call('keypackage')['keypackage'])
    b.call('join', group=g, welcome=welcome['welcome'])
    return a, b, g


def drafts(root):
    a, b, g = pair(root)
    source = a.call('queue', group=g, id=uid(), text='source')
    b.call('process', group=g, ciphertext=source['ciphertext'])
    target = dict(id=source['id'], sender=a.identity)
    b.call('draft_put', group=g, text='old draft', replyTo=target)
    deletion = a.call('delete_queue', group=g, id=uid(), target=target)
    b.call('process', group=g, ciphertext=deletion['ciphertext'])
    assert b.call('draft_get', group=g) == {'text': 'old draft'}
    result = b.call('draft_put', group=g, text='latest typed text', replyTo=target)
    assert result['replyDropped'] is True
    assert b.call('draft_get', group=g) == {'text': 'latest typed text'}
    b.call('queue', reject=True, group=g, id=uid(), text='reply', replyTo=target)
    b.call('draft_put', reject=True, group=g, text='bad reference',
           replyTo=dict(id=source['id'], sender=b.identity))
    assert b.call('draft_get', group=g) == {'text': 'latest typed text'}
    print('PASS deleted draft reference cleared, typing durable, invalid author rejected', flush=True)


def nearby(root, op, after_selection):
    a, b, g = pair(root)
    for own, peer in ((a, b), (b, a)):
        own.call('profile_put', profile={'deviceId': own.identity,
                 'trustState': 'DEVICE_TRUSTED', 'verifiedChats': {
                     g: {'device': peer.identity, 'key': peer.public}}})
        own.call('observe_message_blocks', conversations=[{'id': g,
                 'mode': 'E2EE_PRIVATE', 'peerDevice': peer.identity,
                 'peerKey': peer.public, 'messageBlock': {'revision': 0, 'blocked': False}}])
    source = a.call('queue', group=g, id=uid(), text='immutable original')
    pa, pb = PersistentDevice.wrap(a), PersistentDevice.wrap(b)
    try:
        hello = pb.call('nearby_hello', group=g)
        if after_selection:
            request = pa.call('nearby_request_text', group=g, id=source['id'], hello=hello['hello'])
            response = pb.call('nearby_respond_text', group=g, request=request['request'])
        args = dict(group=g, id=uid(), target={'id': source['id'], 'sender': a.identity})
        if op == 'edit_queue':
            args['text'] = 'updated text'
        action = pa.call(op, **args)
        if after_selection:
            pa.call('nearby_verify_text', reject=True, group=g, response=response['response'])
        else:
            pa.call('nearby_request_text', reject=True, group=g, id=source['id'], hello=hello['hello'])
        assert pa.call('outbox')['messages'] == [source, action]
        assert pb.call('timeline', group=g)['messages'] == []
        pb.call('process', group=g, ciphertext=source['ciphertext'])
        pb.call('process', group=g, ciphertext=action['ciphertext'])
        row = pb.call('timeline', group=g)['messages'][0]
        assert row['text'] == ('updated text' if op == 'edit_queue' else '')
        assert row['deleted'] == (op == 'delete_queue')
    finally:
        pa.close()
        pb.close()
    print(f'PASS Nearby {op} guard after_selection={after_selection}; server outbox preserved', flush=True)


if __name__ == '__main__':
    import sys
    with tempfile.TemporaryDirectory(prefix='action-boundaries-', dir=ROOT / '.local') as tmp:
        root = Path(tmp)
        if len(sys.argv) == 1 or sys.argv[1] == 'draft':
            drafts(root)
        if len(sys.argv) == 1 or sys.argv[1] == 'nearby':
            for op in ('edit_queue', 'delete_queue'):
                for selected in (False, True):
                    nearby(root, op, selected)
