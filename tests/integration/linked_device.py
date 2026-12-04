"""Three independent MLS stores using the real HTTPS roster, sync, and revocation routes."""
import base64
import json
import os
import subprocess
import sys
import tempfile
import uuid
from urllib.parse import urlencode
from pathlib import Path


def run(request, devices, tokens, on_joined=None, on_revoked=None, renew_sessions=None, change_in_ui=None, show_peer_notice=None, revoke_pending=None):
    import delivery as d
    from delivery import Stream, wire
    from process_spike import NATIVE_DIR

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
    def stored_proof(client, after=0):
        return client.call('cursor',group=group,receiptAfter=after).get('deliveryReceipt')

    def status(client, message):
        return next(row['status'] for row in client.call('timeline',group=group)['messages']
                    if row['id']==message['id'])

    def verify(client, receipt):
        return client.call('device_receipt_verify',group=group,deviceProof=receipt)['accepted']

    def sync_proof(token, known=0):
        return request(f'/v1/sync?conversationId={group}&knownDeviceSequence={known}',token=token).get('deviceProof')

    a.pin(b);b.pin(a);c.pin(a);c.pin(b)
    a.call('create',group=group)
    initial=a.call('add',group=group,keypackage=b.call('keypackage')['keypackage'])
    b.call('join',group=group,welcome=initial['welcome'])
    post('/v1/conversations',dict(id=group,deviceIds=[a.identity,b.identity],initialEpoch=1),at,201)
    first=b.call('queue',group=group,id=str(uuid.uuid4()),text='before enrollment')
    send(first,bt);ingest(a,sync(at)[0]);ingest(b,sync(bt)[0])
    old_prefix=stored_proof(a)['proof']
    assert base64.b64decode(old_prefix)[0]==1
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
        if revoke_pending is not None:
            locate=f'/v1/conversations/{group}/roster-status/{rid}'
            coordinate=dict(device=c.identity,seq=t['seq'],digest=t['digest'])
            def lookup(token=at, expected=200, **changes):
                return request(locate+'?'+urlencode(coordinate|changes),token=token,expected=expected)
            lookup(expected=404)
            a.call('roster_rejected',group=group,id=rid,seq=t['seq'],digest=t['digest'],
                   revokedUncommitted=True,reject=True)
            automatic=revoke_pending in ('automatic','contention')
            if revoke_pending == 'committed' or automatic:
                assert post(endpoint,t,at)['durable']  # Response intentionally never reaches local MLS.
            if automatic:
                # The peer consented to and processed the original Add. The linked device
                # really received the Welcome and could decrypt in the previous epoch.
                change=request(f'/v1/conversations/{group}/roster/{t["seq"]}',token=bt)
                b.call('roster_approve',**add,approver=a.identity,confirmed=True,**change['certificate'])
                ingest(b,sync(bt)[-1])
                welcome=request('/v1/roster/welcomes',token=ct)[0]
                c.call('roster_join',transition=welcome,confirmed=True,expected_members=[a.identity,b.identity,c.identity])
                post('/v1/acks',dict(conversationId=group,sequence=t['seq']),ct,204)
                early=b.call('queue',group=group,id=str(uuid.uuid4()),text='known to linked device')
                send(early,bt)
                ingest(b,sync(bt)[-1])
                assert ingest(c,sync(ct)[-1])['event']['text']=='known to linked device'
                rekey=b.call('stage_rekey',group=group,id=str(uuid.uuid4()))
                send(rekey,bt)
                ingest(b,sync(bt)[-1])
                ingest(c,sync(ct)[-1])
                for device,token in ((a,at),(b,bt)):
                    profile=request('/v1/users/me',token=token)
                    device.call('profile_put',profile=profile|dict(endpoint=d.BASE,accessToken=token))
            if automatic:
                if revoke_pending=='contention':
                    # A directory-only observation may block content but cannot
                    # authorize a new membership signature.
                    a.call('remember_device_revocations',actor=a.identity,devices=[c.identity])
                    a.call('roster_saved',group=group,id=rid,durable=True,seq=t['seq'],digest=t['digest'])
                    add_echo=next(row for row in sync(at) if row['clientMessageId']==rid)
                    ingest(a,add_echo)
                    assert a.call('roster_stage_recovery',group=group)['transition'] is None
                a.call('record_device_revocation_intent',actor=a.identity,devices=[c.identity])
                if revoke_pending=='automatic':
                    assert a.call('peer_key_status',identity=c.identity,public_key=c.public)['status']=='matches'
            request('/v1/devices/'+c.identity,token=at,method='DELETE',expected=204)
            if not automatic:
                a.call('profile_put',profile=dict(deviceId=a.identity,trustState='DEVICE_TRUSTED'))
            else:
                observation=next(row for row in request('/v1/devices',token=at) if row['id']==c.identity)
                assert observation['revoked'] is True
            a.call('remember_device_revocations',actor=a.identity,devices=[c.identity])
            if automatic:
                held=None
                if revoke_pending == 'contention':
                    assert lookup()['durable']
                    held=a.call('queue',group=group,id=str(uuid.uuid4()),text='held during recovery')
                    stale=a.call('roster_stage_recovery',group=group)['transition']
                    assert stale['recovery'] and stale['epoch']==2 and stale['seq']==3
                    # An unsigned change to the recovery marker cannot turn this into a manual Remove.
                    post(endpoint,stale|dict(recovery=False),at,403)
                root=Path(a.path).parent
                fixture=root/'automatic-remove.json'
                fixture.write_text(json.dumps(dict(group=group,epoch=4,denyStatus=revoke_pending=='automatic',
                    endpoint=d.BASE,cert=str(d.ROOT/'.local/tls.pem'),
                    library=str(NATIVE_DIR/'libsecuremesh_crypto.so'),
                    devices=[dict(id=device.identity,path=str(device.path),password=device.password,
                                  session=request('/v1/users/me',token=token)|dict(accessToken=token))
                             for device,token in ((a,at),(b,bt))])))
                fixture.chmod(0o600)
                dart=d.ROOT/'.local/flutter/bin/dart'
                process=subprocess.run([dart,'run','tool/roster_recovery_trial.dart',fixture],
                                       cwd=d.ROOT/'apps/client_flutter',text=True,capture_output=True,timeout=120)
                assert process.returncode==0, process.stdout[-2500:]+process.stderr[-2500:]
                result=json.loads(process.stdout.splitlines()[-1])
                assert result['forgedRejected']>0,result
                if revoke_pending=='contention':
                    assert result['conflicts']==1 and len(set(result['recoveryPosts']))==2,result
                    row=next(row for row in a.call('timeline',group=group)['messages'] if row['id']==held['id'])
                    assert row['status']=='held' and row['text']=='held during recovery'
                else:
                    assert result['statusLookups']>0 and result['conflicts']==0 and len(set(result['recoveryPosts']))==1,result
                for device in (a,b):
                    state=device.call('roster_state',group=group)
                    assert state['epoch']==4 and {m['device'] for m in state['members']}=={a.identity,b.identity}
                assert a.call('peer_key_status',identity=c.identity,public_key=c.public)['status']=='changed'
                assert 'before enrollment' in [row['text'] for row in a.call('timeline',group=group)['messages']]
                assert 'known to linked device' in [row['text'] for row in c.call('timeline',group=group)['messages']]
                assert b.call('timeline',group=group)['peerRevocation']['sourceEpoch']==3
                after=a.call('queue',group=group,id=str(uuid.uuid4()),text='after automatic recovery')
                send(after)
                assert ingest(b,sync(bt)[-1])['event']['text']=='after automatic recovery'
                c.call('process',reject=True,group=group,ciphertext=after['ciphertext'])
                request('/v1/sync?conversationId='+group,token=ct,expected=401)
                print(f'PASS automatic Remove ({revoke_pending}): native runner, rekey, peer authorization, future ciphertext denied to former MLS member.')
                return
            redacted=a.call('roster_pending',group=group)
            assert redacted==dict(transition=None,reconciliation=dict(id=rid,**coordinate))
            a.call('roster_stage',**add,id=rid,**package,reject=True)
            lookup(token=bt,expected=404)
            lookup(token=ct,expected=401)
            verdict=lookup()
            assert verdict == dict(durable=revoke_pending=='committed',
                                   revokedUncommitted=revoke_pending=='unsaved',
                                   seq=t['seq'],digest=t['digest'])
            if verdict['durable']:
                lookup(expected=409,seq=t['seq']+1)
                lookup(expected=409,digest=base64.b64encode(bytes(32)).decode())
                a.call('roster_saved',group=group,id=rid,**verdict)
                assert a.call('roster_saved',group=group,id=rid,**verdict)['already_saved']
                a.call('roster_rejected',group=group,id=rid,seq=t['seq'],digest=t['digest'],
                       revokedUncommitted=True,reject=True)
                ingest(a,sync(at)[-1])
                change=request(f'/v1/conversations/{group}/roster/{t["seq"]}',token=bt)
                b.call('roster_approve',**add,approver=a.identity,confirmed=True,**change['certificate'])
                ingest(b,sync(bt)[-1])
                remove=dict(group=group,device=c.identity,epoch=2,action='remove')
                for device in (a,b):
                    device.call('roster_approve',**remove,approver=a.identity,confirmed=True)
                removal=a.call('roster_stage',**remove,id=str(uuid.uuid4()))
                a.call('roster_saved',group=group,id=removal['id'],**post(endpoint,removal,at))
                ingest(a,sync(at)[-1])
                ingest(b,sync(bt)[-1])
                assert a.call('roster_state',group=group)['epoch']==3
            else:
                post(endpoint,t,at,403)
                a.call('roster_rejected',group=group,id=rid,**(verdict|dict(seq=t['seq']+1)),reject=True)
                assert a.call('roster_pending',group=group)==redacted
                a.call('roster_rejected',group=group,id=rid,**verdict)
                assert a.call('roster_rejected',group=group,id=rid,**verdict)['rejected']
                assert a.call('roster_state',group=group)['epoch']==1
                assert len(sync(at))==1
            assert a.call('roster_pending',group=group)=={'transition':None}
            after=a.call('queue',group=group,id=str(uuid.uuid4()),text='after recovery')
            send(after)
            assert ingest(b,sync(bt)[-1])['event']['text']=='after recovery'
            request('/v1/sync?conversationId='+group,token=ct,expected=401)
            print(f'PASS revoked pending Add ({revoke_pending}): exact redacted reconciliation, no phantom Welcome, original chat usable.')
            return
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
    assert stored_proof(c) is None and stored_proof(a,1) is None and stored_proof(b,1) is None
    assert not verify(b,old_prefix) and not verify(c,old_prefix)
    post('/v1/acks',dict(conversationId=group,sequence=2),ct,204)
    assert request('/v1/roster/welcomes',token=ct)==[]
    if on_joined:
        on_joined(group)
    future=a.call('queue',group=group,id=str(uuid.uuid4()),text='new device future only')
    send(future);ingest(a,sync(at)[-1]);ingest(b,sync(bt)[-1])
    messages=sync(ct)
    assert [x['serverSequence'] for x in messages]==[3]
    ingest(c,messages[0],reject=True,crash_before_commit=True)
    assert stored_proof(c) is None
    assert ingest(c,messages[0])['event']['text']=='new device future only'
    signed_cursor=stored_proof(c)
    assert signed_cursor is not None, 'Durable post-Welcome cursor lacks a signed receipt'
    first_suffix=signed_cursor['proof']
    raw=base64.b64decode(first_suffix,validate=True)
    assert raw[0]==2 and raw[1:17]==uuid.UUID(c.identity).bytes
    assert not verify(a,first_suffix)  # Its cryptographically bound sibling.
    assert not verify(c,first_suffix)
    assert not verify(b,base64.b64encode(raw[:-1]+bytes([raw[-1]^1])).decode())
    assert verify(b,first_suffix)
    assert status(b,first)!='device_confirmed'
    assert status(a,future)!='device_confirmed'
    # From B's perspective only the original device of account A can ratify
    # delivery of B's pre-join message. C belongs to A but only saw sequence 3.
    signed_ack=dict(conversationId=group,sequence=3,deviceProof=first_suffix)
    post('/v1/acks',signed_ack,at,400)
    post('/v1/acks',signed_ack|dict(sequence=2),ct,400)
    post('/v1/acks',signed_ack,ct,204)
    post('/v1/acks',signed_ack,ct,204)
    assert sync_proof(at) is None
    assert sync_proof(bt)==first_suffix and sync_proof(bt,3) is None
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
        seq=row['serverSequence']
        receiver,receiver_token=(b,bt) if sender is c else (c,ct)
        signed=stored_proof(receiver,seq-1)['proof']
        ws=Stream(receiver_token,receiver)
        try:
            frame=wire.Frame(protocol_version=1,kind=wire.PROCESSED_ACK)
            frame.processed_ack.conversation_id=uuid.UUID(group).bytes
            frame.processed_ack.highest_contiguous_persisted_sequence=seq
            frame.processed_ack.device_proof=base64.b64decode(signed)
            assert ws.exchange(frame).kind==wire.PROCESSED_ACK
        finally:
            ws.close()
        ws=Stream(token,sender)
        try:
            frame=wire.Frame(protocol_version=1,kind=wire.SYNC_REQUEST)
            frame.sync_request.conversation_id=uuid.UUID(group).bytes
            frame.sync_request.known_device_sequence=seq-1
            reply=ws.exchange(frame)
            assert reply.kind==wire.SYNC_RESPONSE
            relayed=base64.b64encode(reply.sync_response.device_proof).decode()
        finally:
            ws.close()
        assert relayed==signed and verify(sender,relayed)
        assert status(sender,outgoing)=='device_confirmed'
        assert status(b,first)!='device_confirmed'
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
    ingest(a,sync(at)[-1])
    c.call('process',reject=True,group=group,ciphertext=last['ciphertext'])
    assert not verify(b,first_suffix) and sync_proof(bt)!=first_suffix
    assert status(b,outgoing)=='device_confirmed'
    restored_prefix=stored_proof(a)['proof']
    assert base64.b64decode(restored_prefix)[0]==1
    assert verify(b,restored_prefix) and status(b,first)=='device_confirmed'
    print('PASS NET-08: late-device signed suffix delivery over HTTPS and WSS, both directions, no pre-Welcome marking, sibling or modified proof, crash/reopen, repeated ACK, revocation and legacy prefix recovery.')
    # A revoked device keeps messages it successfully decrypted before eviction.
    assert 'new device future only' in [row['text'] for row in c.call('timeline', group=group)['messages']]
    print('PASS HTTPS + PostgreSQL + three OpenMLS stores: authenticated enrollment, scoped package lease, signed transactional admission, immutable retry, history floor, Welcome ACK, future delivery, revoke and Remove.')


if __name__=='__main__':
    import delivery as d
    revoked_mode=next((mode for mode in ('committed','unsaved','automatic','contention') if f'--reconcile-{mode}' in sys.argv),None)
    recovery_port=int(os.environ.get('SECUREMESH_TEST_ROSTER_PORT', '35219'))
    d.BASE=(f'https://127.0.0.1:{recovery_port}' if revoked_mode else
            'https://127.0.0.1:35150' if '--flutter-notice' in sys.argv else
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
            show_peer_notice=show_peer_notice if '--flutter-notice' in sys.argv else None,
            revoke_pending=revoked_mode)
