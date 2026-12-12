#!/usr/bin/env python3
"""Disposable PostgreSQL/HTTPS + actual enrollment + typed native founding test.
No fixture inserts into devices, members, conversations, or trust state.
"""
import json
import os
import subprocess
import sys
import tempfile
import time
import uuid
from pathlib import Path
import delivery as d
import enrollment


def bridge(fixture):
    cfg=json.loads(Path(fixture).read_text())
    d.BASE=cfg['endpoint']
    if not d.BASE.startswith('https://127.0.0.1:'):
        raise RuntimeError('LOCAL_ENDPOINT_REQUIRED')
    request=json.load(sys.stdin)
    if request.get('fault') == 'restart':
        requested=Path(fixture).with_suffix('.restart')
        completed=Path(fixture).with_suffix('.restarted')
        requested.touch(mode=0o600)
        deadline=time.monotonic()+60
        while not completed.exists():
            if time.monotonic()>deadline:raise RuntimeError('TEST_API_RESTART_TIMEOUT')
            time.sleep(.05)
        completed.unlink()
        print(json.dumps({'restarted':True}));return
    if request.get('fault') in ('block','unblock'):
        d.request('/v1/contact-blocks/'+cfg['devices'][0]['accountUsername'],token=cfg['devices'][2]['token'],method='PUT' if request['fault']=='block' else 'DELETE',expected=204)
        print(json.dumps({'updated':True}));return
    if request.get('fault') == 'remove_account':
        who=cfg['devices'][request['device']]
        d.request('/v1/users/me/removal',dict(requestId=str(uuid.uuid4()),password=who['accountPassword']),token=who['token'],expected=204)
        print(json.dumps({'removed':True}));return
    if 'fault' in request:
        # Only the named disposable test DB and one test-owned trigger are touched.
        database=cfg['database']
        if not database.startswith('sm_group_pending_') or not database.replace('_','').isalnum():
            raise RuntimeError('DISPOSABLE_DATABASE_REQUIRED')
        statements={
            'install':"CREATE FUNCTION test_fail_founding() RETURNS trigger LANGUAGE plpgsql AS $$ BEGIN RAISE EXCEPTION 'injected pending persistence failure'; END $$; CREATE TRIGGER test_fail_founding BEFORE UPDATE ON group_foundings FOR EACH ROW WHEN(NEW.prepared IS NOT NULL) EXECUTE FUNCTION test_fail_founding();",
            'remove':"DROP TRIGGER test_fail_founding ON group_foundings; DROP FUNCTION test_fail_founding();",
            'age_proposals':"UPDATE group_foundings SET created_at=statement_timestamp()-interval '2 days';",
            'expire_unaccepted':f"UPDATE group_foundings SET expires_at=statement_timestamp()-interval '1 second' WHERE prepared IS NULL AND creator IN(SELECT id FROM devices WHERE user_id='{uuid.UUID(cfg['ids']['100'])}');",
            'expire':f"UPDATE group_foundings SET expires_at=statement_timestamp()-interval '1 second'; UPDATE group_foundings SET expires_at=statement_timestamp()-interval '2 seconds' WHERE invitation='{uuid.UUID(cfg['ids']['201'])}';",
            'reserved_after_cleanup':"SELECT count(*) FROM key_packages WHERE lease_id IS NOT NULL AND invitation_id IS NULL AND consumed_by IS NULL;",
            'prepared_after_cleanup':"SELECT count(*) FROM group_foundings WHERE prepared IS NOT NULL;",
            'expire_leases':"UPDATE key_packages SET lease_expires_at=statement_timestamp()-interval '1 second';",
            'pending_count':"SELECT count(*) FROM group_foundings;",
            'install_activation':"CREATE FUNCTION test_fail_activation() RETURNS trigger LANGUAGE plpgsql AS $$ BEGIN RAISE EXCEPTION 'injected activation persistence failure'; END $$; CREATE TRIGGER test_fail_activation BEFORE INSERT ON group_activations FOR EACH ROW EXECUTE FUNCTION test_fail_activation();",
            'remove_activation':"DROP TRIGGER test_fail_activation ON group_activations; DROP FUNCTION test_fail_activation();",
            'barriers': """DO $$ DECLARE r messages%ROWTYPE; BEGIN
              SELECT * INTO STRICT r FROM messages LIMIT 1;
              r.id=gen_random_uuid();r.client_id=gen_random_uuid();r.seq=r.seq+1;
              BEGIN INSERT INTO messages SELECT r.*; RAISE EXCEPTION 'old binary message accepted'; EXCEPTION WHEN check_violation THEN NULL; END;
              BEGIN UPDATE conversations SET epoch=2 WHERE id=r.conversation_id; RAISE EXCEPTION 'legacy epoch accepted'; EXCEPTION WHEN check_violation THEN NULL; END;
              BEGIN INSERT INTO members(conversation_id,device_id) VALUES(r.conversation_id,r.device_id); RAISE EXCEPTION 'legacy membership accepted'; EXCEPTION WHEN check_violation THEN NULL; END;
            END $$; SELECT count(*) FROM messages;""",
            'no_delivery':"SELECT (SELECT count(*) FROM conversations)+(SELECT count(*) FROM members);",
        }
        raw=subprocess.check_output(['docker','compose','exec','-T','db','psql','-U','securemesh','-d',database,'-v','ON_ERROR_STOP=1','-Atc',statements[request['fault']]],cwd=d.ROOT,text=True)
        print(json.dumps({'result':raw.strip()}));return
    expected=request.get('expected',200)
    if isinstance(expected,list):expected=tuple(expected)
    result=d.request(request['path'],request.get('body'),token=cfg['devices'][request['device']]['token'],expected=expected,method=request.get('method'))
    print(json.dumps(result))


def main():
    if len(sys.argv)==3 and sys.argv[1]=='--request':
        bridge(sys.argv[2]);return
    d.BASE='https://127.0.0.1:5196'
    os.environ['SECUREMESH_TEST_URLS']=d.BASE+';http://127.0.0.1:5197'
    os.environ['EnableLabAccountRemoval']='true'
    database='sm_group_pending_'+uuid.uuid4().hex[:12]
    subprocess.run(['docker','compose','exec','-T','db','createdb','-U','securemesh',database],cwd=d.ROOT,check=True)
    try:
        with d.Server(database=database,legacy_bootstrap=False) as api, tempfile.TemporaryDirectory(prefix='group-pending-',dir=d.ROOT/'.local') as tmp:
            root=Path(tmp)
            accounts=[d.account(root) for _ in range(4)]
            owner=accounts[0]; candidate=d.Device(root)
            session,request,account,proof=enrollment.start(owner,candidate)
            grant=owner['device'].call('enrollment_approve',payload=request['payload'],account=account,candidate_signature=proof,confirmed=True)['signature']
            candidate.pin(owner['device'])
            accepted=candidate.call('enrollment_accept',payload=request['payload'],account=account,candidate_signature=proof,approver=owner['device'].identity,grant_signature=grant)
            path='/v1/devices/enrollment/'+request['id']
            d.request(path+'/approve',dict(signature=grant),token=owner['session']['accessToken'],expected=204)
            d.request(path+'/activate',dict(signature=accepted['activation_signature']),token=session['accessToken'],expected=204)
            actors=[(owner['device'],owner['session']),(candidate,session)]+[(a['device'],a['session']) for a in accounts[1:]]
            devices=[]
            for index,(device,session) in enumerate(actors):
                me=d.request('/v1/users/me',token=session['accessToken'])
                assert me['trustState']=='DEVICE_TRUSTED'
                device.call('profile_put',profile=dict(me,deviceId=device.identity,enrollmentVerified=(device is candidate),requiresEnrollment=(device is candidate)))
                devices.append(dict(path=str(device.path),password=device.password,id=device.identity,key=device.public,account=me['userId'],token=session['accessToken'],accountPassword=accounts[0 if index<2 else index-1]['password'],accountUsername=accounts[0 if index<2 else index-1]['username']))
            ids={str(i):str(uuid.uuid4()) for i in range(1000)}
            for i,device in enumerate(devices):ids[str(i+1)]=device['id']
            for n,i in enumerate([0,2,3,4]):ids[str(100+n)]=devices[i]['account']
            fixture=root/'fixture.json';fixture.touch(mode=0o600)
            fixture.write_text(json.dumps(dict(devices=devices,ids=ids,endpoint=d.BASE,database=database,bridge=str(Path(__file__).resolve()),python=sys.executable)))
            env=dict(os.environ,SECUREMESH_FOUNDING_FIXTURE=str(fixture))
            command=['cargo','test','--locked','--offline','--manifest-path','src/key_directory/Cargo.toml','--test','group_activation_server','--','--ignored','--test-threads=1']
            child=subprocess.Popen(command,cwd=d.ROOT,env=env)
            try:
                while child.poll() is None:
                    requested=fixture.with_suffix('.restart')
                    if requested.exists():
                        requested.unlink()
                        api.restart()
                        fixture.with_suffix('.restarted').touch(mode=0o600)
                    time.sleep(.05)
                if child.returncode:raise subprocess.CalledProcessError(child.returncode,command)
            finally:
                if child.poll() is None:
                    child.terminate();child.wait(timeout=20)
    finally:
        subprocess.run(['docker','compose','exec','-T','db','dropdb','-U','securemesh',database],cwd=d.ROOT,check=True)


if __name__=='__main__':main()
