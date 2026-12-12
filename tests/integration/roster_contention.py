"""Compete two independently approved MLS Adds at one journal position over real TLS."""
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
import tempfile
from threading import Barrier
import uuid

import delivery as d


def prepare(owner, group, root):
    device = owner['device']
    token = owner['session']['accessToken']
    candidate = d.Device(root)
    candidate.pin(device)
    ct = d.login(owner['username'], owner['password'], candidate)['accessToken']
    enrollment = d.request('/v1/devices/enrollment', {}, ct)
    path = '/v1/devices/enrollment/' + enrollment['id']
    certificate = dict(account=d.request('/v1/users/me', token=ct)['userId'], payload=enrollment['payload'])
    for step, actor, command, field, auth, extra in [
        ('proof', candidate, 'enrollment_proof', 'candidate_signature', ct, {}),
        ('approve', device, 'enrollment_approve', 'grant_signature', token, {'confirmed': True}),
        ('activate', candidate, 'enrollment_accept', 'activation_signature', ct, {'approver': device.identity}),
    ]:
        answer = actor.call(command, **certificate, **extra)
        signature = answer['activation_signature' if step == 'activate' else 'signature']
        certificate[field] = signature
        d.request(f'{path}/{step}', {'signature': signature}, auth, expected=204)
    d.request('/v1/crypto/keypackages', {'payload': candidate.call('keypackage')['keypackage']}, ct, expected=201)
    rid = str(uuid.uuid4())
    package = d.request(f'/v1/conversations/{group}/roster-packages/{candidate.identity}/{rid}', {}, token)
    args = dict(group=group, epoch=1, action='add', device=candidate.identity)
    device.call('roster_approve', **args, **certificate, approver=device.identity, confirmed=True)
    transition = device.call('roster_stage', **args, id=rid, **package)
    return device, token, certificate, transition


def run(root):
    accounts = [d.account(root), d.account(root)]
    a, b = [account['device'] for account in accounts]
    a.pin(b)
    b.pin(a)
    group = str(uuid.uuid4())
    a.call('create', group=group)
    welcome = a.call('add', group=group, keypackage=b.call('keypackage')['keypackage'])
    b.call('join', group=group, welcome=welcome['welcome'])
    d.request('/v1/conversations', dict(id=group, deviceIds=[a.identity, b.identity], initialEpoch=1),
              accounts[0]['session']['accessToken'], expected=201)
    contenders = [prepare(account, group, root) for account in accounts]
    barrier = Barrier(2)

    def commit(record):
        _, token, _, transition = record
        barrier.wait(timeout=10)
        return d.request('/v1/roster/transitions', transition, token, expected=(200, 409))

    with ThreadPoolExecutor(max_workers=2) as pool:
        results = list(pool.map(commit, contenders))
    winner, = [i for i, result in enumerate(results) if result.get('durable') is True]
    loser = 1 - winner
    assert results[loser]['code'] == 'ROSTER_POSITION_CONFLICT'
    w, token, certificate, accepted = contenders[winner]
    l, loser_token, _, rejected = contenders[loser]
    l.call('roster_rejected', group=group, id=rejected['id'], digest=rejected['digest'], epoch_conflict_confirmed=True)
    l.call('roster_approve', group=group, device=accepted['device'], action='add', epoch=1,
           approver=w.identity, confirmed=True, **certificate)
    for device, reader_token in [(w, token), (l, loser_token)]:
        row, = d.request('/v1/sync?conversationId=' + group, token=reader_token)['messages']
        assert row['clientMessageId'] == accepted['id']
        event = dict(group=group, id=row['clientMessageId'], sender=row['senderDeviceId'], seq=row['serverSequence'],
                     epoch=row['mlsEpoch'], kind=row['envelopeKind'], ciphertext=row['ciphertext'], digest=row['ciphertextSha256'])
        device.call('ingest', **event)
        assert device.call('ingest', **event)['duplicate']
        roster = device.call('roster_state', group=group)
        assert roster['epoch'] == 2
        assert {m['device'] for m in roster['members']} == {a.identity, b.identity, accepted['device']}
    message = l.call('queue', group=group, id=str(uuid.uuid4()), text='after simultaneous device changes')
    event = w.call('process', group=group, id=message['id'], sender=l.identity, epoch=message['epoch'],
                   kind=message['kind'], ciphertext=message['ciphertext'])
    assert event['text'] == 'after simultaneous device changes'
    print('PASS simultaneous owner Adds, one durable winner, losing rollback, lost ACK, replay and resumed MLS text')


if __name__ == '__main__':
    d.BASE = 'https://127.0.0.1:35224'
    with d.local_services.database() as db, d.Server(database=db), tempfile.TemporaryDirectory(dir=d.ROOT/'.local') as tmp:
        run(Path(tmp))
