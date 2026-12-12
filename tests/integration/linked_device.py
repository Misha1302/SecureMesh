"""Three independent MLS stores using the real HTTPS roster, sync, and revocation routes."""
import base64
import copy
import hashlib
import json
import os
import shutil
import signal
import subprocess
import sys
import tempfile
import uuid
from urllib.parse import urlencode
from pathlib import Path


def run(request, devices, tokens, on_joined=None, on_revoked=None, renew_sessions=None, change_in_ui=None, show_peer_notice=None, revoke_pending=None, guard_staged=None):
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
    def run_native(participants,epoch,**options):
        fixture=Path(a.path).with_name('automatic-remove.json')
        fixture.touch(mode=0o600)
        fixture.write_text(json.dumps(dict(group=group,epoch=epoch,endpoint=d.BASE,
            cert=str(d.ROOT/'.local/tls.pem'),library=str(NATIVE_DIR/'libsecuremesh_crypto.so'),
            devices=[dict(id=device.identity,path=str(device.path),password=device.password,
                          session=request('/v1/users/me',token=token)|dict(accessToken=token))
                     for device,token in participants],**options)))
        process=subprocess.run([d.ROOT/'.local/flutter/bin/dart','run','tool/roster_recovery_trial.dart',fixture],
                               cwd=d.ROOT/'apps/client_flutter',text=True,capture_output=True,timeout=120)
        if options.get('loseRecoveryAck') or options.get('loseAddAck'):
            assert process.returncode == -signal.SIGKILL, process.stdout[-1000:]+process.stderr[-1200:]
            return
        assert process.returncode==0, process.stdout[-2500:]+process.stderr[-2500:]
        return json.loads(process.stdout.splitlines()[-1])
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
        if revoke_pending=='approved-delayed':
            alternate_owner=copy.copy(a)
            alternate_owner.path=Path(a.path).with_name('alternate-owner.db')
            shutil.copyfile(a.path,alternate_owner.path)
            alternate=alternate_owner.call('roster_stage',**add,id=rid,**package)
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
            delayed=revoke_pending=='approved-delayed'
            absent_control=revoke_pending in ('controls-absent','rekey-absent')
            controls=revoke_pending=='controls-accepted' or absent_control
            automatic=revoke_pending in ('automatic','contention','remove-lost-ack','add-lost-ack','detached-notice') or controls or delayed
            if revoke_pending=='add-lost-ack':
                session=request('/v1/users/me',token=at)|dict(accessToken=at,endpoint=d.BASE)
                a.call('profile_put',profile=session)
                run_native(((a,at),),2,loseAddAck=True)
                assert a.call('roster_pending',group=group)['transition']['id']==rid
                assert sum(row['clientMessageId']==rid for row in sync(at))==1
            elif revoke_pending == 'committed' or automatic:
                assert post(endpoint,t,at)['durable']  # Response intentionally never reaches local MLS.
            if automatic:
                old_call=None
                if revoke_pending=='controls-absent':
                    # This is a genuine legacy call signal. Older profiles could
                    # queue it between staging Add and committing the Welcome.
                    command=dict(op='call_queue',group=group,id=str(uuid.uuid4()),
                                 call=str(uuid.uuid4()),peer=b.identity,signal=dict(kind='invite',media='audio'),
                                 confirmed=True,passphrase=a.password)
                    from process_spike import BIN
                    old_cli=os.environ.get('SECUREMESH_TEST_LEGACY_CALL_CLI',str(BIN))
                    created=subprocess.run([old_cli,a.path],input=json.dumps(command),
                                           text=True,capture_output=True,check=True)
                    old_call=json.loads(created.stdout)
                # The peer consented to and processed the original Add. The linked device
                # really received the Welcome and could decrypt in the previous epoch.
                change=request(f'/v1/conversations/{group}/roster/{t["seq"]}',token=bt)
                if delayed:
                    unapproved=copy.copy(b)
                    unapproved.path=Path(b.path).with_name('unapproved.db')
                    shutil.copyfile(b.path,unapproved.path)
                    legacy=copy.copy(b)
                    legacy.path=Path(b.path).with_name('legacy-approval.db')
                    shutil.copyfile(b.path,legacy.path)
                    legacy.call('roster_approve',**add,approver=a.identity,confirmed=True,**change['certificate'])
                b.call('roster_approve',**add,approver=a.identity,confirmed=True,
                       **(dict(transition=t) if delayed else {}),**change['certificate'])
                if not delayed:
                    ingest(b,sync(bt)[-1])
                welcome=request('/v1/roster/welcomes',token=ct)[0]
                c.call('roster_join',transition=welcome,confirmed=True,expected_members=[a.identity,b.identity,c.identity])
                post('/v1/acks',dict(conversationId=group,sequence=t['seq']),ct,204)
                if delayed:
                    historic=c.call('queue',group=group,id=str(uuid.uuid4()),text='committed before revocation')
                    assert send(historic,ct)['durable']
                else:
                    early=b.call('queue',group=group,id=str(uuid.uuid4()),text='known to linked device')
                    send(early,bt)
                    ingest(b,sync(bt)[-1])
                    assert ingest(c,sync(ct)[-1])['event']['text']=='known to linked device'
                    if controls:
                        a.call('roster_saved',group=group,id=rid,durable=True,seq=t['seq'],digest=t['digest'])
                        for row in sync(at)[1:]:
                            ingest(a,row)
                    rekey=(a if controls else b).call('stage_rekey',group=group,id=str(uuid.uuid4()))
                    if not absent_control:
                        send(rekey,at if controls else bt)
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
            if revoke_pending == 'unsaved' and guard_staged:
                # The relay still considers the target trusted. A leaked Add
                # would be accepted, which the retained 404 below detects.
                guard_staged(group, at, t)
                lookup(expected=404)
            request('/v1/devices/'+c.identity,token=at,method='DELETE',expected=204)
            if not automatic:
                a.call('profile_put',profile=dict(deviceId=a.identity,trustState='DEVICE_TRUSTED'))
            else:
                observation=next(row for row in request('/v1/devices',token=at) if row['id']==c.identity)
                assert observation['revoked'] is True
            a.call('remember_device_revocations',actor=a.identity,devices=[c.identity])
            if automatic:
                held=None
                if controls:
                    ctrl_candidates=[rekey] if old_call is None else [old_call,rekey]
                    for controlled in ctrl_candidates:
                        digest=base64.b64encode(hashlib.sha256(
                            base64.b64decode(controlled['ciphertext'])).digest()).decode()
                        query=dict(device=c.identity,epoch=controlled['epoch'],kind=controlled['kind'],digest=digest)
                        locate_control=f'/v1/conversations/{group}/recovery-control/{controlled["id"]}'
                        route_control=locate_control+'?'+urlencode(query)
                        request(route_control,token=bt,expected=404)
                        verdict_control=request(route_control,token=at)
                        assert verdict_control['committed']==(revoke_pending=='controls-accepted')
                        if verdict_control['committed']:
                            request(locate_control+'?'+urlencode(query|dict(digest=base64.b64encode(bytes(32)).decode())),
                                    token=at,expected=409)
                            a.call('roster_retire_recovery_control',**verdict_control,reject=True)
                            # Even dishonest absence cannot bypass a journal
                            # head we have not yet consumed.
                            optimistic=verdict_control|dict(committed=False,serverSequence=None)
                            check=a.call('roster_retire_recovery_control',**optimistic)
                            assert not check['retired']
                        else:
                            a.call('roster_retire_recovery_control',
                                   **(verdict_control|dict(serverSequence=verdict_control['head'])),reject=True)
                            ahead=verdict_control|dict(head=verdict_control['head']+1)
                            assert not a.call('roster_retire_recovery_control',**ahead)['retired']
                            a.call('roster_retire_recovery_control',**(verdict_control|dict(digest='bad')),reject=True)
                if delayed:
                    # A second recipient snapshot sees the signed Remove before the
                    # Add journal entry, independently of any server revoke list.
                    def snapshot(device, filename):
                        peer=copy.copy(device)
                        peer.path=Path(device.path).with_name(filename)
                        shutil.copyfile(device.path,peer.path)
                        return peer
                    early_peer=snapshot(b,'before-add-peer.db')
                    early_owner=snapshot(a,'before-add-owner.db')
                    for row in sync(at)[1:]:
                        ingest(early_owner,row)
                    ahead=early_owner.call('roster_stage_recovery',group=group)['transition']
                    for peer in (unapproved,legacy):
                        peer.call('roster_authorize_recovery',transition=ahead,reject=True)
                    early_peer.call('roster_authorize_recovery',transition=ahead|dict(signature=base64.b64encode(bytes(64)).decode()),reject=True)
                    assert early_peer.call('roster_authorize_recovery',transition=ahead)==dict(approved=False,quarantined=True)
                    assert early_peer.call('cursor',group=group)['seq']==1
                    assert early_peer.call('roster_state',group=group)['epoch']==1
                    peer_profile=request('/v1/users/me',token=bt)
                    for peer in (b,unapproved,legacy):
                        peer.call('profile_put',profile=peer_profile)
                        peer.call('remember_device_revocations',actor=b.identity,devices=[c.identity])
                    journal=sync(bt)
                    add_row=next(row for row in journal if row['clientMessageId']==rid)
                    historic_row=next(row for row in journal if row['clientMessageId']==historic['id'])
                    assert add_row['serverSequence']==2
                    ingest(unapproved,add_row,rosterTransition=t,reject=True)
                    ingest(legacy,add_row,rosterTransition=t,reject=True)
                    b.call('process',group=group,sender=a.identity,epoch=t['epoch'],
                           kind=3,ciphertext=t['commit'],rosterTransition=t,reject=True)
                    ingest(b,add_row,reject=True)
                    for fields in (dict(signature=base64.b64encode(bytes(64)).decode()),
                                   dict(id=str(uuid.uuid4())),dict(seq=3),dict(epoch=0),
                                   dict(welcome=base64.b64encode(b'wrong welcome').decode())):
                        ingest(b,add_row,rosterTransition=t|fields,reject=True)
                    assert alternate['digest']!=t['digest']
                    alternate_wire=base64.b64decode(alternate['commit'])
                    alternate_row=add_row|dict(ciphertext=alternate['commit'],
                                            ciphertextSha256=base64.b64encode(hashlib.sha256(alternate_wire).digest()).decode())
                    ingest(b,alternate_row,rosterTransition=alternate,reject=True)
                    ingest(early_peer,alternate_row,rosterTransition=alternate,reject=True)
                    ingest(early_peer,add_row,rosterTransition=t)
                    assert early_peer.call('peer_key_status',identity=c.identity,public_key=c.public)['status']=='matches'
                    early_peer.call('stage_rekey',group=group,id=str(uuid.uuid4()),reject=True)
                    assert ingest(early_peer,historic_row)['event']['text']=='committed before revocation'
                    crashed=subprocess.run(
                        [str(NATIVE_DIR/'securemesh-crypto'),str(b.path)],
                        input=json.dumps(dict(op='ingest',passphrase=b.password,group=group,id=rid,
                                              seq=2,sender=a.identity,epoch=t['epoch'],kind=3,
                                              ciphertext=t['commit'],digest=add_row['ciphertextSha256'],
                                              rosterTransition=t,crash_before_commit=True)),
                        text=True,capture_output=True,
                    )
                    assert crashed.returncode==-signal.SIGABRT, f'restricted ingest did not reach the precommit crash ({crashed.returncode})'
                    assert b.call('cursor',group=group)['seq']==1
                    assert b.call('roster_state',group=group)['epoch']==1
                    isolated=copy.copy(b)
                    isolated.path=Path(b.path).with_name('restricted-epoch.db')
                    shutil.copyfile(b.path,isolated.path)
                    assert ingest(isolated,add_row,rosterTransition=t)['event']['epoch']==2
                    assert ingest(isolated,add_row)['duplicate']
                    assert isolated.call('peer_key_status',identity=c.identity,public_key=c.public)['status']=='changed'
                    queued=isolated.call('queue',group=group,id=str(uuid.uuid4()),text='local-only queued text')
                    isolated.call('dispatch_current',reject=True,**queued)
                    isolated.call('process',group=group,ciphertext=historic['ciphertext'],reject=True)
                    isolated.call('remove',group=group,identity=c.identity,reject=True)
                    assert ingest(isolated,historic_row)['event']['text']=='committed before revocation'
                if revoke_pending=='detached-notice':
                    # Owner reconciles late Add and the subsequent peer rekey. At this
                    # point the other peer has received no device-revocation notification.
                    for row in sync(at)[1:]:
                        ingest(a,row)
                    notice=a.call('roster_stage_recovery',group=group)['transition']
                    assert notice['recovery'] and not notice['welcome']
                    before=b.call('cursor',group=group)['seq']
                    assert not any(row['clientMessageId']==notice['id'] for row in sync(bt))
                    pending_text=b.call('queue',group=group,id=str(uuid.uuid4()),text='saved before signed removal')
                    assert b.call('dispatch_current',**pending_text)['current']
                    b.call('roster_authorize_recovery',transition=notice|dict(signature=base64.b64encode(bytes(64)).decode()),reject=True)
                    assert b.call('dispatch_current',**pending_text)['current']
                    # Hand a detached copy to the receiving native core, independent
                    # of the HTTP journal. Device.call reopens the vault on each step.
                    assert b.call('roster_authorize_recovery',transition=notice)['approved']
                    assert b.call('cursor',group=group)['seq']==before
                    assert b.call('roster_state',group=group,forRemoval=True)['epoch']==notice['epoch']
                    b.call('dispatch_current',**pending_text,reject=True)
                    assert b.call('roster_authorize_recovery',transition=notice)['approved']
                    assert any(m['id']==pending_text['id'] for m in b.call('timeline',group=group)['messages'])
                if revoke_pending == 'contention':
                    assert lookup()['durable']
                    held=a.call('queue',group=group,id=str(uuid.uuid4()),text='held during recovery')
                    stale=a.call('roster_stage_recovery',group=group)['transition']
                    assert stale['recovery'] and stale['epoch']==2 and stale['seq']==3
                    # An unsigned change to the recovery marker cannot turn this into a manual Remove.
                    post(endpoint,stale|dict(recovery=False),at,403)
                target_epoch=3 if delayed or absent_control else 4
                def run_recovery(**overrides):
                    return run_native(((a,at),(b,bt)),target_epoch,
                        denyStatus=delayed or revoke_pending in ('automatic','add-lost-ack'),
                        forbidAddRetry=revoke_pending=='add-lost-ack',**overrides)
                if absent_control:
                    assert run_recovery(interruptControlLookup=True)=={'controlLookupInterrupted':True}
                    pending_controls=a.call('roster_stage_recovery',group=group)['controls']
                    assert {row['id'] for row in pending_controls}=={item['id'] for item in ctrl_candidates}
                if revoke_pending=='remove-lost-ack':
                    run_recovery(loseRecoveryAck=True)
                    reserved=a.call('roster_pending',group=group)['transition']
                    assert reserved['action']=='remove' and reserved['recovery']
                    assert sum(row['clientMessageId']==reserved['id'] for row in sync(at))==1
                    result=run_recovery(denyRecoveryPost=True)
                    assert result['recoveryPosts']==[reserved['id']]
                elif revoke_pending in ('contention','detached-notice'):
                    selected=held if revoke_pending=='contention' else pending_text
                    result=run_recovery(awaitDelivery=selected['id'])
                    delivered=[m for m in sync(bt) if m['clientMessageId']==selected['id']]
                    assert len(delivered)==1 and delivered[0]['mlsEpoch']==target_epoch
                    c.call('process',reject=True,group=group,ciphertext=delivered[0]['ciphertext'])
                else:
                    result=run_recovery()
                assert result['forgedRejected']>0,result
                if revoke_pending=='contention':
                    assert result['conflicts']==1 and len(set(result['recoveryPosts']))==2,result
                    row=next(row for row in a.call('timeline',group=group)['messages'] if row['id']==held['id'])
                    assert row['status'] not in ('held','queued') and row['text']=='held during recovery'
                elif controls:
                    assert result['conflicts']==0 and len(set(result['recoveryPosts']))==1,result
                    assert result['controlLookups']==(0 if revoke_pending=='controls-accepted' else len(ctrl_candidates)),result
                    assert a.call('dispatch_settled',attempt=rekey)['alreadySaved']==(revoke_pending=='controls-accepted')
                    if absent_control:
                        for envelope in ctrl_candidates:
                            assert not a.call('dispatch_settled',attempt=envelope)['alreadySaved']
                            send_statuses=request('/v1/messages',dict(conversationId=group,clientMessageId=envelope['id'],
                                mlsEpoch=envelope['epoch'],envelopeKind=envelope['kind'],ciphertext=envelope['ciphertext']),
                                token=at,expected=409)
                            assert send_statuses['code']=='MLS_EPOCH_CONFLICT'
                    else:
                        assert sum(row['clientMessageId']==rekey['id'] for row in sync(at))==1
                elif revoke_pending=='add-lost-ack':
                    assert result['addPosts']==0 and len(set(result['recoveryPosts']))==1,result
                    assert sum(row['clientMessageId']==rid for row in sync(at))==1
                elif revoke_pending=='detached-notice':
                    assert result['conflicts']==0 and set(result['recoveryPosts'])=={notice['id']},result
                    assert sum(row['clientMessageId']==notice['id'] for row in sync(bt))==1
                    messages=b.call('timeline',group=group)['messages']
                    assert sum(m['id']==pending_text['id'] and m['text']=='saved before signed removal' for m in messages)==1
                elif revoke_pending!='remove-lost-ack':
                    assert result['statusLookups']>0 and result['conflicts']==0 and len(set(result['recoveryPosts']))==1,result
                for device in (a,b):
                    state=device.call('roster_state',group=group)
                    assert state['epoch']==target_epoch and {m['device'] for m in state['members']}=={a.identity,b.identity}
                assert a.call('peer_key_status',identity=c.identity,public_key=c.public)['status']=='changed'
                if delayed:
                    assert b.call('peer_key_status',identity=c.identity,public_key=c.public)['status']=='changed'
                    ordered=sync(bt)[-1]
                    removed=request(f'/v1/conversations/{group}/roster/{ordered["serverSequence"]}',token=bt)['transition']
                    assert early_peer.call('roster_authorize_recovery',transition=removed)['approved']
                    ingest(early_peer,ordered,rosterTransition=removed)
                    restored=early_peer.call('roster_state',group=group)
                    assert {m['device'] for m in restored['members']}=={a.identity,b.identity} and restored['epoch']==target_epoch
                    assert [row['text'] for row in b.call('timeline',group=group)['messages']].count('committed before revocation')==1
                assert 'before enrollment' in [row['text'] for row in a.call('timeline',group=group)['messages']]
                if not delayed:
                    assert 'known to linked device' in [row['text'] for row in c.call('timeline',group=group)['messages']]
                assert b.call('timeline',group=group)['peerRevocation']['sourceEpoch']==target_epoch-1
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
    b.call('roster_approve',**add,approver=a.identity,confirmed=True,
           transition=change['transition'],**change['certificate'])
    ingest(b,sync(bt)[-1],rosterTransition=change['transition'])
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
    from process_spike import NATIVE_DIR
    modes = ('committed','unsaved','automatic','contention','controls-accepted','controls-absent','rekey-absent','approved-delayed','remove-lost-ack','add-lost-ack','detached-notice')
    revoked_mode=next((mode for mode in modes if f'--reconcile-{mode}' in sys.argv),None)
    recovery_port=int(os.environ.get('SECUREMESH_TEST_ROSTER_PORT', '35219'))
    d.BASE=(f'https://127.0.0.1:{recovery_port}' if revoked_mode else
            'https://127.0.0.1:35150' if '--flutter-notice' in sys.argv else
            'https://127.0.0.1:35149' if '--flutter-roster' in sys.argv else 'https://127.0.0.1:5123')
    with d.local_services.database() as db,d.Server(database=db),tempfile.TemporaryDirectory(dir=d.ROOT/'.local') as tmp:
        a,b=[d.account(Path(tmp)) for _ in range(2)]
        c=d.Device(Path(tmp))
        ct=d.login(a['username'],a['password'],c)['accessToken']
        def flutter_handoff(group, token, **options):
            device=a['device']
            profile=d.request('/v1/users/me',token=token)
            device.call('profile_put',profile=profile)
            fixture=dict(path=str(device.path),password=device.password,token=token,group=group,profile=profile,
                         endpoint=d.BASE,ca=str(d.ROOT/'.local/tls.pem'),**options)
            subprocess.run([os.environ.get('SECUREMESH_TEST_FLUTTER','flutter'),'test','--no-pub',
                            'integration/linked_roster_hosted_test.dart'],cwd=d.ROOT/'apps/client_flutter',
                           env={**os.environ,'SECUREMESH_ROSTER_FIXTURE':json.dumps(fixture),
                                'SECUREMESH_CRYPTO_LIB':str(NATIVE_DIR/'libsecuremesh_crypto.so')},check=True)
        def change_in_ui(group, adding, token):
            if adding:
                d.request('/v1/devices/me/name',{'name':'Fixture phone'},method='PUT',token=ct,expected=204)
            flutter_handoff(group, token, adding=adding)
        def guard_staged(group, token, transition):
            flutter_handoff(group, token, revokeBeforeEnqueue=True, transition=transition)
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
                                'SECUREMESH_CRYPTO_LIB':str(NATIVE_DIR/'libsecuremesh_crypto.so'),
                                'DBUS_SESSION_BUS_ADDRESS':'unix:path='+str(Path(tmp)/'no-session-bus')},check=True)
        def renew_sessions():
            return [d.login(owner['username'],owner['password'],device)['accessToken']
                    for owner,device in ((a,a['device']),(b,b['device']),(a,c))]
        run(d.request,[a['device'],b['device'],c],[a['session']['accessToken'],b['session']['accessToken'],ct],
            renew_sessions=renew_sessions,change_in_ui=change_in_ui if '--flutter-roster' in sys.argv else None,
            show_peer_notice=show_peer_notice if '--flutter-notice' in sys.argv else None,
            revoke_pending=revoked_mode,guard_staged=guard_staged if '--flutter-guard' in sys.argv else None)
