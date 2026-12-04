"""Three independent MLS stores using the real HTTPS roster, sync, and revocation routes."""
import json
import os
import subprocess
import sys
import tempfile
import uuid
from pathlib import Path


def run(request, devices, tokens, on_joined=None, on_revoked=None, renew_sessions=None, change_in_ui=None, show_peer_notice=None):
    a,b,c=devices
    at,bt,ct=tokens
    group=str(uuid.uuid4())
    def post(route,data,token,expected=200):
        return request(route,data,token=token,expected=expected)
    def send(wire, token=None):
        return post('/v1/messages',dict(conversationId=group,clientMessageId=wire['id'],mlsEpoch=wire['epoch'],
                         envelopeKind=wire['kind'],ciphertext=wire['ciphertext']),token or at)
    def sync(token):
        return request('/v1/sync?conversationId='+group,token=token)['messages']
    def ingest(client,row,**options):
        return client.call('ingest',group=group,id=row['clientMessageId'],sender=row['senderDeviceId'],
                           seq=row['serverSequence'],epoch=row['mlsEpoch'],kind=row['envelopeKind'],
                           ciphertext=row['ciphertext'],digest=row['ciphertextSha256'],**options)
    a.pin(b);b.pin(a);c.pin(a);c.pin(b)
    a.call('create',group=group)
    initial=a.call('add',group=group,keypackage=b.call('keypackage')['keypackage'])
    b.call('join',group=group,welcome=initial['welcome'])
    post('/v1/conversations',dict(id=group,deviceIds=[a.identity,b.identity],initialEpoch=1),at,201)
    first=b.call('queue',group=group,id=str(uuid.uuid4()),text='before enrollment')
    send(first,bt);ingest(a,sync(at)[0]);ingest(b,sync(bt)[0])
    e=post('/v1/devices/enrollment',{},ct)
    path='/v1/devices/enrollment/'+e['id']
    proof=dict(account=request('/v1/users/me',token=ct)['userId'],payload=e['payload'])
    proof['candidate_signature']=c.call('enrollment_proof',**proof)['signature']
    post(path+'/proof',dict(signature=proof['candidate_signature']),ct,204)
    proof['grant_signature']=a.call('enrollment_approve',**proof,confirmed=True)['signature']
    post(path+'/approve',dict(signature=proof['grant_signature']),at,204)
    proof['activation_signature']=c.call('enrollment_accept',**proof,approver=a.identity)['activation_signature']
    post(path+'/activate',dict(signature=proof['activation_signature']),ct,204)
    for token in (at,ct):
        assert request(path,token=token)['activationSignature']==proof['activation_signature']
    request(path,token=bt,expected=404)
    post('/v1/crypto/keypackages',dict(payload=c.call('keypackage')['keypackage']),ct,201)
    rid=str(uuid.uuid4())
    route=f'/v1/conversations/{group}/roster-packages/{c.identity}/{rid}'
    post(route,{},bt,403)
    add=dict(group=group,device=c.identity,epoch=1,action='add')
    endpoint='/v1/roster/transitions'
    if change_in_ui:
        change_in_ui(group,True,at)
        t=request(f'/v1/conversations/{group}/roster/2',token=at)['transition']
    else:
        package=post(route,{},at)
        a.call('roster_approve',**add,approver=a.identity,confirmed=True,**proof)
        t=a.call('roster_stage',**add,id=rid,**package)
        post(endpoint,t|dict(seq=9),at,403)
        acknowledgment=post(endpoint,t,at)
        a.call('roster_saved',group=group,id=rid,**acknowledgment)
    assert post(endpoint,t,at)['alreadySaved']
    ingest(a,sync(at)[-1])
    change=request(f'/v1/conversations/{group}/roster/2',token=bt)
    b.call('roster_approve',**add,approver=a.identity,confirmed=True,**change['certificate'])
    ingest(b,sync(bt)[-1])
    assert sync(ct)==[]
    assert request('/v1/conversations',token=ct)[0]['peerDevice']==b.identity
    welcome=request('/v1/roster/welcomes',token=ct)[0]
    c.call('roster_join',transition=welcome,confirmed=True,expected_members=[x.identity for x in devices])
    post('/v1/acks',dict(conversationId=group,sequence=2),ct,204)
    assert request('/v1/roster/welcomes',token=ct)==[]
    if on_joined:
        on_joined(group)
    future=a.call('queue',group=group,id=str(uuid.uuid4()),text='new device future only')
    send(future);ingest(a,sync(at)[-1]);ingest(b,sync(bt)[-1])
    messages=sync(ct)
    assert [x['serverSequence'] for x in messages]==[3]
    assert ingest(c,messages[0])['event']['text']=='new device future only'
    # From B's perspective only the original device of account A can ratify
    # delivery of B's pre-join message. C belongs to A but only saw sequence 3.
    post('/v1/acks',dict(conversationId=group,sequence=3),ct,204)
    post('/v1/acks',dict(conversationId=group,sequence=3),bt,204)
    receipt=request('/v1/sync?conversationId='+group,token=bt)
    assert receipt['peerProcessedSequence']==0, 'linked or own-device ACK covered pre-join history'
    assert receipt['peerProcessedFromStart'] is True
    post('/v1/acks',dict(conversationId=group,sequence=1),at,204)
    assert request('/v1/sync?conversationId='+group,token=bt)['peerProcessedSequence']==1
    if renew_sessions:
        at,bt,ct=renew_sessions()
    # Device.call reopens its SQLCipher store in a fresh process for every
    # operation. All three group views must retain the exact distinct keys.
    expected_members={device.identity:device.public for device in devices}
    assert len(set(expected_members.values()))==3
    for device in devices:
        state=device.call('roster_state',group=group)
        assert state['epoch']==2
        assert {member['device']:member['key'] for member in state['members']}==expected_members
    sessions=((a,at),(b,bt),(c,ct))
    for sender,token,text in ((c,ct,'from the linked phone'),(b,bt,'reply to both devices')):
        outgoing=sender.call('queue',group=group,id=str(uuid.uuid4()),text=text)
        send(outgoing,token)
        for receiver,session in sessions:
            row=sync(session)[-1]
            assert row['clientMessageId']==outgoing['id'] and row['senderDeviceId']==sender.identity
            event=ingest(receiver,row)['event']
            assert event['own'] if receiver is sender else event['text']==text
            assert ingest(receiver,row)['duplicate']
    # Simulate a successful write whose response and sync echo have not yet
    # reached the sender when the account owner revokes the third device.
    ambiguous=a.call('queue',group=group,id=str(uuid.uuid4()),text='accepted before removal')
    send(ambiguous)
    request('/v1/devices/'+c.identity,token=at,method='DELETE',expected=204)
    request('/v1/sync?conversationId='+group,token=ct,expected=401)
    if on_revoked:
        on_revoked(group)
    offline=a.call('queue',group=group,id=str(uuid.uuid4()),text='saved during revocation')
    remove=dict(group=group,device=c.identity,epoch=2,action='remove')
    for client in (a,b):
        client.call('roster_approve',**remove,approver=a.identity,confirmed=True)
    t=a.call('roster_stage',**remove,id=str(uuid.uuid4()))
    assert a.call('roster_pending',group=group)['transition']==t
    assert a.call('outbox',dispatch=True)['messages']==[]
    conflict=post(endpoint,t,at,409)
    assert conflict['code']=='ROSTER_POSITION_CONFLICT'
    a.call('roster_rejected',group=group,id=t['id'],digest=t['digest'],epoch_conflict_confirmed=True)
    for client,token in ((a,at),(b,bt)):
        row=sync(token)[-1]
        assert row['clientMessageId']==ambiguous['id']
        ingest(client,row)
    if change_in_ui:
        change_in_ui(group,False,at)
        seq=sync(at)[-1]['serverSequence']
        t=request(f'/v1/conversations/{group}/roster/{seq}',token=at)['transition']
    else:
        a.call('roster_approve',**remove,approver=a.identity,confirmed=True)
        t=a.call('roster_stage',**remove,id=str(uuid.uuid4()))
        ack=post(endpoint,t,at)
        a.call('roster_saved',group=group,id=t['id'],**ack)
    assert post(endpoint,t,at)['alreadySaved']
    # Approval and relay acknowledgement alone cannot announce a removal.
    def notice():
        return b.call('timeline',group=group)['peerRevocation']
    assert notice() is None
    remote=sync(bt)[-1]
    ingest(b,remote,reject=True,crash_before_commit=True)
    assert notice() is None
    ingest(a,sync(at)[-1])
    ingest(b,remote)
    expected_notice={'group':group,'sourceEpoch':remove['epoch'],'count':1}
    assert notice()==expected_notice
    assert ingest(b,remote)['duplicate'] and notice()==expected_notice
    assert not b.call('roster_notice_seen',group=group,sourceEpoch=remove['epoch']-1)['acknowledged']
    assert notice()==expected_notice and a.call('timeline',group=group)['peerRevocation'] is None
    if show_peer_notice:
        show_peer_notice(group,bt)
    else:
        assert b.call('roster_notice_seen',group=group,sourceEpoch=remove['epoch'])['acknowledged']
    assert notice() is None and ingest(b,remote)['duplicate'] and notice() is None
    held=next(m for m in a.call('timeline',group=group)['messages'] if m['id']==offline['id'])
    assert held['status']=='held' and held['text']=='saved during revocation'
    assert all(row['clientMessageId']!=offline['id'] for row in sync(bt))
    last=a.call('queue',group=group,id=str(uuid.uuid4()),text='after removal')
    send(last)
    assert ingest(b,sync(bt)[-1])['event']['text']=='after removal'
    c.call('process',reject=True,group=group,ciphertext=last['ciphertext'])
    # A revoked device keeps messages it successfully decrypted before eviction.
    assert 'new device future only' in [row['text'] for row in c.call('timeline', group=group)['messages']]
    print('PASS HTTPS + PostgreSQL + three OpenMLS stores: authenticated enrollment, scoped package lease, signed transactional admission, immutable retry, history floor, Welcome ACK, future delivery, revoke and Remove.')


if __name__=='__main__':
    import delivery as d
    d.BASE=('https://127.0.0.1:35150' if '--flutter-notice' in sys.argv else
            'https://127.0.0.1:35149' if '--flutter-roster' in sys.argv else 'https://127.0.0.1:5123')
    with d.local_services.database() as db,d.Server(database=db),tempfile.TemporaryDirectory(dir=d.ROOT/'.local') as tmp:
        a,b=[d.account(Path(tmp)) for _ in range(2)]
        c=d.Device(Path(tmp))
        ct=d.login(a['username'],a['password'],c)['accessToken']
        def change_in_ui(group, adding, token):
            device=a['device']
            if adding:
                d.request('/v1/devices/me/name',{'name':'Fixture phone'},method='PUT',token=ct,expected=204)
            profile=d.request('/v1/users/me',token=token)
            fixture=dict(path=str(device.path),password=device.password,token=token,group=group,profile=profile,
                         endpoint=d.BASE,ca=str(d.ROOT/'.local/tls.pem'),adding=adding)
            subprocess.run([os.environ.get('SECUREMESH_TEST_FLUTTER','flutter'),'test','--no-pub',
                            'integration/linked_roster_hosted_test.dart'],cwd=d.ROOT/'apps/client_flutter',
                           env={**os.environ,'SECUREMESH_ROSTER_FIXTURE':json.dumps(fixture),
                                'SECUREMESH_CRYPTO_LIB':str(d.ROOT/'src/crypto_core/target/debug/libsecuremesh_crypto.so')},check=True)
        def show_peer_notice(group, token):
            device=b['device']
            peer=a['device']
            profile=d.request('/v1/users/me',token=token)
            device.call('profile_put',profile=dict(**profile,username=b['username'],endpoint=d.BASE,accessToken=token,
                group=group,trustConfirmed=True,peerDevice=peer.identity,peerKey=peer.public,peerName=a['username']))
            subprocess.run([os.environ.get('SECUREMESH_TEST_FLUTTER','flutter'),'test','--no-pub',
                            'integration/peer_revocation_notice_hosted_test.dart'],cwd=d.ROOT/'apps/client_flutter',
                           env={**os.environ,'SECUREMESH_PROFILE':str(device.path),'SECUREMESH_NOTICE_PASSWORD':device.password,
                                'SECUREMESH_CERT_FILE':str(d.ROOT/'.local/tls.pem'),
                                'SECUREMESH_CRYPTO_LIB':str(d.ROOT/'src/crypto_core/target/debug/libsecuremesh_crypto.so'),
                                'DBUS_SESSION_BUS_ADDRESS':'unix:path='+str(Path(tmp)/'no-session-bus')},check=True)
        def renew_sessions():
            return [d.login(owner['username'],owner['password'],device)['accessToken']
                    for owner,device in ((a,a['device']),(b,b['device']),(a,c))]
        run(d.request,[a['device'],b['device'],c],[a['session']['accessToken'],b['session']['accessToken'],ct],
            renew_sessions=renew_sessions,change_in_ui=change_in_ui if '--flutter-roster' in sys.argv else None,
            show_peer_notice=show_peer_notice if '--flutter-notice' in sys.argv else None)
