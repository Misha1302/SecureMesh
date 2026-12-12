#!/usr/bin/env python3
import base64
import concurrent.futures
import tempfile
import uuid
from pathlib import Path
import delivery as d
from private_blobs import blob

def main():
    d.BASE='https://127.0.0.1:5092'
    with d.Server(),tempfile.TemporaryDirectory(prefix='securemesh-epochs-',dir=d.ROOT/'.local') as tmp:
        a,b=[d.account(Path(tmp)) for _ in range(2)];da,db=a['device'],b['device'];at=a['session']['accessToken'];bt=b['session']['accessToken']
        da.pin(db);db.pin(da);group=str(uuid.uuid4());da.call('create',group=group)
        welcome=da.call('add',group=group,keypackage=db.call('keypackage')['keypackage']);db.call('join',group=group,welcome=welcome['welcome'])
        d.request('/v1/conversations',dict(id=group,deviceIds=[da.identity,db.identity],initialEpoch=welcome['epoch']),token=at,expected=201)
        commits=[who.call('stage_rekey',group=group,id=str(uuid.uuid4())) for who in (da,db)]
        def send(index):
            m=commits[index]
            # This scenario permits either contender to win; no fixed expected winner.
            import json,urllib.error,urllib.request
            req=urllib.request.Request(d.BASE+'/v1/messages',data=json.dumps(d.envelope(m,group)).encode(),headers={'Content-Type':'application/json','Authorization':'Bearer '+[at,bt][index]})
            try:
                with urllib.request.urlopen(req,context=d.TLS) as response:return response.status,json.load(response)
            except urllib.error.HTTPError as e:return e.code,json.load(e)
        with concurrent.futures.ThreadPoolExecutor(max_workers=2) as pool: results=list(pool.map(send,range(2)))
        assert sorted(r[0] for r in results)==[200,409]
        winner=next(i for i,r in enumerate(results) if r[0]==200);loser=1-winner
        clients=[da,db];tokens=[at,bt]
        assert results[loser][1]['code']=='MLS_EPOCH_CONFLICT'
        # An uncertain ACK is retried with identical ciphertext before deciding whether to merge.
        saved=d.request('/v1/messages',d.envelope(commits[winner],group),token=tokens[winner])
        assert saved['alreadyCommitted'] and saved['serverSequence']==1
        clients[winner].call('commit_saved',group=group,id=commits[winner]['id'],seq=1)
        clients[loser].call('commit_rejected',group=group,id=commits[loser]['id'],epoch_conflict_confirmed=True)
        d.sync(clients[loser],tokens[loser],group);d.sync(clients[winner],tokens[winner],group)
        rebased=clients[loser].call('stage_rekey',group=group,id=str(uuid.uuid4()))
        assert rebased['epoch']==2
        saved=d.request('/v1/messages',d.envelope(rebased,group),token=tokens[loser]);assert saved['serverSequence']==2
        clients[loser].call('commit_saved',group=group,id=rebased['id'],seq=2)
        d.sync(clients[winner],tokens[winner],group);d.sync(clients[loser],tokens[loser],group)
        for i,client in enumerate(clients):
            msg=client.call('queue',group=group,id=str(uuid.uuid4()),text='after concurrent epoch resolution')
            assert msg['epoch']==3
            d.request('/v1/messages',d.envelope(msg,group),token=tokens[i])
        for i,client in enumerate(clients):
            d.sync(client,tokens[i],group,limit=1)
            assert client.call('cursor',group=group)['seq']==4
            assert len(client.call('history',group=group)['events'])==1
        # The relay has already accepted one envelope but its author lost the ACK.
        # Another is still offline when the peer commits a same-membership update.
        lost=da.call('queue',group=group,id=str(uuid.uuid4()),text='accepted before update')
        d.request('/v1/messages',d.envelope(lost,group),token=at)
        queued=da.call('queue',group=group,id=str(uuid.uuid4()),text='offline before update',
                       replyTo={'id':lost['id'],'sender':da.identity})
        file_id = str(uuid.uuid4())
        plaintext = b'attachment prepared before peer update'
        staged = da.call('attachment_prepare', group=group, id=file_id, name='offline.txt',
                         media='file', data=base64.b64encode(plaintext).decode())
        sealed = da.call('attachment_ciphertext', group=group, id=file_id)['ciphertext']
        route = f"/v1/conversations/{group}/blobs/{staged['blobId']}"
        blob(route, at, 'PUT', 201, base64.b64decode(sealed))
        old_file = da.call('attachment_queue', group=group, id=file_id)
        update=db.call('stage_rekey',group=group,id=str(uuid.uuid4()))
        ack=d.request('/v1/messages',d.envelope(update,group),token=bt)
        db.call('commit_saved',group=group,id=update['id'],seq=ack['serverSequence'])
        db.call('commit_rejected',group=group,id=update['id'],epoch_conflict_confirmed=True,reject=True)
        d.sync(da,at,group,limit=1)
        pending=da.call('outbox',dispatch=True)['messages']
        assert [m['id'] for m in pending] == [queued['id'], file_id]
        # The previous epoch's accepted ciphertext stays settled while a sibling is rewrapped.
        assert da.call('dispatch_current', **lost) == {'current': False, 'alreadySaved': True}
        assert da.call('dispatch_settled', attempt=lost) == {'alreadySaved': True}
        assert da.call('dispatch_settled', attempt=queued) == {'alreadySaved': False}
        da.call('dispatch_current', reject=True, **(lost | {'epoch': lost['epoch'] + 1}))
        replacement=pending[0]
        assert replacement['epoch']==4 and replacement['ciphertext']!=queued['ciphertext'], replacement['epoch']
        da.call('dispatch_current',reject=True,**queued)
        assert da.call('dispatch_current',**replacement)['current']
        assert da.call('outbox',dispatch=True)['messages']==pending
        ack=d.request('/v1/messages',d.envelope(replacement,group),token=at)
        assert not ack['alreadyCommitted']
        assert pending[1]['epoch']==4 and pending[1]['ciphertext']!=old_file['ciphertext']
        d.request('/v1/messages',d.envelope(pending[1],group),token=at)
        d.sync(db,bt,group,limit=1)
        events=db.call('history',group=group)['events']
        assert sum(e['id']==lost['id'] for e in events)==1
        file_event = next(e for e in events if e['id']==file_id)
        assert file_event['attachment']['blobId'] == staged['blobId'] and 'key' not in file_event['attachment']
        received = blob(route, bt, 'GET', 200)
        opened = db.call('attachment_open',group=group,id=file_id,ciphertext=base64.b64encode(received).decode())
        assert base64.b64decode(opened['data']) == plaintext
        copies=[e for e in events if e['id']==queued['id']]
        assert len(copies)==1 and copies[0]['text']=='offline before update'
        assert copies[0]['replyTo']=={'id':lost['id'],'sender':da.identity}
        d.sync(da,at,group)
        assert not da.call('outbox',dispatch=True)['messages']
        # During catch-up the UI can already compose in the new epoch while
        # an offline envelope still needs re-encryption. Cross the MLS
        # out-of-order window and decrypt in the relay's actual arrival order.
        expected = {}
        for n in range(7):
            text = f'older queued text {n}'
            old = da.call('queue', group=group, id=str(uuid.uuid4()), text=text)
            expected[old['id']] = text
        rotate = db.call('stage_rekey', group=group, id=str(uuid.uuid4()))
        accepted = d.request('/v1/messages', d.envelope(rotate, group), token=bt)
        db.call('commit_saved', group=group, id=rotate['id'], seq=accepted['serverSequence'])
        d.sync(da, at, group)
        for n in range(8):
            text = f'new epoch message {n}'
            message = da.call('queue', group=group, id=str(uuid.uuid4()), text=text)
            expected[message['id']] = text
        preparation_windows = 0
        for _ in range(len(expected) + 1):
            dispatch = da.call('outbox', dispatch=True)
            batch = dispatch['messages']
            if dispatch['preparing']:
                assert not batch
                preparation_windows += 1
                continue
            if not batch:
                break
            for message in batch:
                assert da.call('dispatch_current', **message)['current']
                ack = d.request('/v1/messages', d.envelope(message, group), token=at)
                da.call('saved', group=group, id=message['id'], seq=ack['serverSequence'])
        # A stale outbox selection may survive until after a concurrent ACK.
        assert da.call('dispatch_current', **message) == {'current': False, 'alreadySaved': True}
        da.call('dispatch_current', reject=True, **(message | {'ciphertext': ''}))
        assert preparation_windows > 0
        assert not da.call('outbox')['messages']
        d.sync(db, bt, group, limit=1)
        received = [(row['id'], row['text']) for row in db.call('history', group=group)['events'] if row['id'] in expected]
        assert sorted(received) == sorted(expected.items())
        print(f'PASS mixed epochs: {len(received)} distinct queued texts decrypted, {preparation_windows} bounded preparation window(s).')
        print('PASS native offline text, reply and decryptable attachment preserved at epoch 4, accepted old message reconciled once.')
        print('PASS: two real MLS commits race at epoch 1; exactly one accepted; lost ACK retry preserves commit; winner merges only after durable save; loser discards confirmed-rejected pending commit, processes winner, rebases at epoch 2; both clients resume encrypted text at epoch 3 with contiguous cursors. Group membership workflow remains separate.')

if __name__=='__main__':main()
