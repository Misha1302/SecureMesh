use base64::{engine::general_purpose::STANDARD as B64, Engine};
use securemesh_crypto::{
    api::{HandoffBuffer, NativeClient},
    securemesh_roster_handoff_v1, validate_keypackage,
};
use serde_json::{json, Value};
use std::fs;
use uuid::Uuid;

fn call(client: &NativeClient, req: &Value) -> Value {
    serde_json::from_str(&client.execute(req.to_string()).unwrap()).unwrap()
}

#[test]
fn directory_checks_package_and_persists_the_accepted_context() {
    let dir = std::env::temp_dir().join(Uuid::new_v4().to_string());
    fs::create_dir(&dir).unwrap();
    let open = |name| {
        NativeClient::open(
            dir.join(name).to_str().unwrap().into(),
            "test-only-passphrase".into(),
        )
        .unwrap()
    };
    let sender = open("sender");
    let recipient = open("recipient");
    let init = |c| {
        call(
            c,
            &json!({"op":"init","identity":Uuid::new_v4().to_string()}),
        )
    };
    let a = init(&sender);
    let b = init(&recipient);
    for (client, peer) in [(&sender, &b), (&recipient, &a)] {
        call(
            client,
            &json!({"op":"pin","identity":peer["identity"],"public_key":peer["public_key"],"confirmed":true}),
        );
    }
    let package = || {
        let kp = call(&recipient, &json!({"op":"keypackage"}))["keypackage"].clone();
        let validation =
            json!({"keypackage":kp,"identity":b["identity"],"public_key":b["public_key"]});
        let validated: Value =
            serde_json::from_str(&validate_keypackage(&validation.to_string()).unwrap()).unwrap();
        (kp, validated["reference"].clone())
    };
    let (kp, reference) = package();
    let (other_kp, other_reference) = package();
    let prepared = call(
        &sender,
        &json!({"op":"directory_prepare","invitation":Uuid::new_v4().to_string(),"lease":Uuid::new_v4().to_string(),"recipient":b["identity"],"keypackage":kp,"reference":reference}),
    );
    let mut binding = prepared["binding"].clone();
    binding["reference"] = other_reference.clone();
    assert!(sender.execute(binding.to_string()).is_err());

    let mut join = prepared["binding"].clone();
    join["op"] = json!("directory_join");
    join["signature"] = prepared["signature"].clone();
    assert!(recipient.execute(join.to_string()).is_err());
    let approval = json!({"op":"directory_consent","confirmed":true,"invitation":join["invitation"],"sender":a["identity"],"senderKey":a["public_key"],"username":"alice"});
    let mut wrong = approval.clone();
    wrong["senderKey"] = b["public_key"].clone();
    assert!(recipient.execute(wrong.to_string()).is_err());
    let mut denied = approval.clone();
    denied["confirmed"] = json!(false);
    assert!(recipient.execute(denied.to_string()).is_err());
    assert_eq!(call(&recipient, &approval)["accepted"], true);
    call(
        &recipient,
        &json!({"op":"directory_withdraw_consent","invitation":join["invitation"]}),
    );
    assert!(recipient.execute(join.to_string()).is_err());
    call(&recipient, &approval);
    let publish = json!({"op":"directory_consent_package","invitation":join["invitation"]});
    let package = call(&recipient, &publish);
    drop(recipient);
    let recipient = open("recipient");
    assert_eq!(call(&recipient, &publish), package);
    let mut replacement = publish.clone();
    replacement["replace"] = package["keypackage"].clone();
    let new_package = call(&recipient, &replacement);
    assert_ne!(new_package, package);
    assert_eq!(call(&recipient, &replacement), new_package);
    assert_eq!(call(&recipient, &publish), new_package);
    // A rejected MLS envelope must leave the one-time KeyPackage usable.
    let wire = B64.decode(prepared["welcome"].as_str().unwrap()).unwrap();
    assert_eq!(&wire[..6], &[0, 1, 0, 3, 0, 1]); // MLS 1.0, Welcome, suite 1
    for (offset, value) in [(0, 2u16), (4, 3u16)] {
        let mut changed = wire.clone();
        changed[offset..offset + 2].copy_from_slice(&value.to_be_bytes());
        let request = json!({"op":"join","group":prepared["id"],"welcome":B64.encode(changed)});
        assert!(recipient.execute(request.to_string()).is_err());
    }
    assert_eq!(call(&recipient, &join)["epoch"], 1);
    drop(recipient);
    let recipient = open("recipient");
    assert_eq!(call(&recipient, &join)["already_joined"], true);
    let mut changed = prepared["binding"].clone();
    changed["invitation"] = json!(Uuid::new_v4().to_string());
    changed["signature"] = call(&sender, &changed)["signature"].clone();
    changed["op"] = json!("directory_join");
    assert!(recipient.execute(changed.to_string()).is_err());
    assert_eq!(call(&recipient, &join)["already_joined"], true);
    // A group joined through an older path has no record of the signed context.
    let older = call(
        &sender,
        &json!({"op":"directory_prepare","invitation":Uuid::new_v4().to_string(),"lease":Uuid::new_v4().to_string(),"recipient":b["identity"],"keypackage":other_kp,"reference":other_reference}),
    );
    let mut second = older["binding"].clone();
    second["invitation"] = join["invitation"].clone();
    second["signature"] = call(&sender, &second)["signature"].clone();
    second["op"] = json!("directory_join");
    assert!(recipient.execute(second.to_string()).is_err());
    call(
        &recipient,
        &json!({"op":"join","group":older["id"],"welcome":older["welcome"]}),
    );
    let mut legacy = approval.clone();
    legacy["invitation"] = older["binding"]["invitation"].clone();
    call(&recipient, &legacy);
    let mut unrecorded = older["binding"].clone();
    unrecorded["op"] = json!("directory_join");
    unrecorded["signature"] = older["signature"].clone();
    assert!(recipient.execute(unrecorded.to_string()).is_err());
    let cached = json!({"op":"directory_pending","invitation":join["invitation"]});
    let retry = json!({"op":"directory_prepare","invitation":join["invitation"],"lease":join["lease"],
        "recipient":b["identity"],"reference":reference,"keypackage":kp});
    let inspect = |request: &Value| json!({"op":"directory_validate_prepared", "request":request});
    assert_eq!(call(&sender, &cached)["request"], prepared);
    assert_eq!(call(&sender, &retry), prepared);
    assert_eq!(call(&sender, &inspect(&prepared))["current"], true);
    assert_eq!(call(&sender, &inspect(&older))["current"], true);
    call(
        &sender,
        &json!({"op":"stage_rekey","group":older["id"],"id":Uuid::new_v4().to_string()}),
    );
    assert!(sender.execute(inspect(&older).to_string()).is_err());
    assert_eq!(call(&sender, &inspect(&prepared))["current"], true);
    let mut altered = prepared.clone();
    altered["welcome"] = older["welcome"].clone();
    assert!(sender.execute(inspect(&altered).to_string()).is_err());
    for (client, own, peer) in [(&sender, &a, &b), (&recipient, &b, &a)] {
        call(
            client,
            &json!({"op":"profile_put","profile":{"deviceId":own["identity"],"trustState":"DEVICE_TRUSTED"}}),
        );
        call(
            client,
            &json!({"op":"remember_device_revocations","actor":own["identity"],"devices":[peer["identity"]]}),
        );
    }
    drop((sender, recipient));
    let sender = open("sender");
    let recipient = open("recipient");
    for attempt in [
        cached,
        retry.clone(),
        inspect(&prepared),
        prepared["binding"].clone(),
    ] {
        assert!(sender.execute(attempt.to_string()).is_err());
    }
    let mut fresh = retry;
    fresh["invitation"] = json!(Uuid::new_v4().to_string());
    assert!(sender.execute(fresh.to_string()).is_err());
    assert!(recipient.execute(approval.to_string()).is_err());
    assert!(recipient.execute(join.to_string()).is_err());
    drop((sender, recipient));
    fs::remove_dir_all(dir).unwrap();
}

#[test]
fn one_device_key_cannot_pin_two_device_ids_including_legacy_records() {
    let dir = std::env::temp_dir().join(Uuid::new_v4().to_string());
    fs::create_dir(&dir).unwrap();
    let path = dir.join("profile.db");
    let pass = "fixture-native-pin-ownership";
    let open = || NativeClient::open(path.to_str().unwrap().into(), pass.into()).unwrap();
    let client = open();
    let owner = call(&client, &json!({"op":"init","identity":"fixture-owner"}));
    let key = owner["public_key"].as_str().unwrap();
    let status = |client: &NativeClient, id: &str| {
        call(
            client,
            &json!({"op":"peer_key_status","identity":id,"public_key":key}),
        )["status"]
            .clone()
    };
    assert_eq!(status(&client, "fixture-owner"), "matches");
    assert_eq!(status(&client, "fixture-other"), "changed");
    assert!(client
        .execute(
            json!({"op":"pin","identity":"fixture-other","public_key":key,"confirmed":true})
                .to_string()
        )
        .is_err());
    call(&client, &json!({"op":"create","group":"existing"}));
    let queued = call(
        &client,
        &json!({"op":"queue","id":Uuid::new_v4().to_string(),"group":"existing","text":"old pending message"}),
    );
    let profile = json!({"deviceId":"fixture-owner","endpoint":"https://example.test","refreshToken":"a".repeat(64)});
    call(&client, &json!({"op":"profile_put","profile":profile}));
    let refresh = json!({"op":"refresh_prepare","endpoint":"https://example.test"});
    let pending = call(&client, &refresh);
    drop(client);

    // Prior releases could persist the same public key under two names.
    let old = rusqlite::Connection::open(&path).unwrap();
    old.pragma_update(None, "key", pass).unwrap();
    old.execute_batch("DROP TRIGGER IF EXISTS pins_no_new_alias")
        .unwrap();
    old.execute("INSERT INTO pins SELECT 'fixture-other',public_key FROM pins WHERE identity='fixture-owner'",[]).unwrap();
    drop(old);
    let reopened = open();
    assert!(reopened.execute(refresh.to_string()).is_err());
    assert!(reopened
        .execute(json!({"op":"refresh_status"}).to_string())
        .is_err());
    let previous_writer = rusqlite::Connection::open(&path).unwrap();
    previous_writer.pragma_update(None, "key", pass).unwrap();
    let insert =
        "INSERT OR IGNORE INTO pins SELECT ?1,public_key FROM pins WHERE identity='fixture-owner'";
    assert!(previous_writer.execute(insert, ["third-owner"]).is_err());
    assert_eq!(
        previous_writer.execute(insert, ["fixture-owner"]).unwrap(),
        0
    );
    previous_writer
        .execute("DELETE FROM app_meta WHERE key='refresh_pending'", [])
        .unwrap();
    assert!(reopened.execute(refresh.to_string()).is_err());
    // An ambiguous signer cannot issue a new proof but can retire an already-accepted rotation.
    previous_writer
        .execute(
            "INSERT INTO app_meta(key,value) VALUES('refresh_pending',?1)",
            [json!({"endpoint":"https://example.test","request":pending["request"]}).to_string()],
        )
        .unwrap();
    call(
        &reopened,
        &json!({"op":"refresh_complete","response":{"deviceId":"fixture-owner",
        "requestId":pending["request"]["requestId"],"refreshToken":"b".repeat(64),"accessToken":"c".repeat(64),
        "expiresIn":300,"trustState":"DEVICE_TRUSTED","refreshBinding":"device-signature-v1"}}),
    );
    assert!(call(&reopened, &json!({"op":"refresh_status"}))["pending"].is_null());
    drop(previous_writer);
    assert_eq!(status(&reopened, "fixture-owner"), "changed");
    assert_eq!(status(&reopened, "fixture-other"), "changed");
    assert!(reopened.execute(json!({"op":"queue","id":Uuid::new_v4().to_string(),"group":"existing","text":"fixture"}).to_string()).is_err());
    assert_eq!(
        call(&reopened, &json!({"op":"outbox"}))["messages"],
        json!([queued])
    );
    assert!(reopened
        .execute(json!({"op":"keypackage"}).to_string())
        .is_err());
    assert!(reopened
        .execute(json!({"op":"sign","payload":"dGVzdA=="}).to_string())
        .is_err());
    let mut attempt = queued;
    attempt["op"] = json!("dispatch_current");
    assert!(reopened.execute(attempt.to_string()).is_err());
    drop(reopened);
    fs::remove_dir_all(dir).unwrap();
}

fn add_fixture(owner: &NativeClient, candidate: &NativeClient) -> (String, String, String, Value) {
    add_fixture_with_observer(owner, candidate, None)
}

fn add_fixture_with_observer(
    owner: &NativeClient,
    candidate: &NativeClient,
    observer: Option<&NativeClient>,
) -> (String, String, String, Value) {
    let uid = || Uuid::new_v4().to_string();
    let a = call(owner, &json!({"op":"init","identity":uid()}));
    let b = call(candidate, &json!({"op":"init","identity":uid()}));
    let owner_id = a["identity"].as_str().unwrap().to_owned();
    let target = b["identity"].as_str().unwrap().to_owned();
    let sign_key = b["public_key"].as_str().unwrap();
    call(
        candidate,
        &json!({"op":"pin","identity":owner_id,"public_key":a["public_key"],"confirmed":true}),
    );
    let group = uid();
    let account = uid();
    call(owner, &json!({"op":"create","group":group}));
    let epoch = if let Some(observer) = observer {
        let c = call(observer, &json!({"op":"init","identity":uid()}));
        call(
            owner,
            &json!({"op":"pin","identity":c["identity"],"public_key":c["public_key"],"confirmed":true}),
        );
        call(
            observer,
            &json!({"op":"pin","identity":owner_id,"public_key":a["public_key"],"confirmed":true}),
        );
        let package = call(observer, &json!({"op":"keypackage"}));
        let add = call(
            owner,
            &json!({"op":"add","group":group,"keypackage":package["keypackage"]}),
        );
        call(
            observer,
            &json!({"op":"join","group":group,"welcome":add["welcome"]}),
        );
        add["epoch"].as_u64().unwrap()
    } else {
        0
    };
    let now = std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .unwrap()
        .as_secs();
    let payload = B64.encode(format!(
        "SecureMesh/enrollment-request/v1\n{account}\n{target}\n{sign_key}\n{}\n{}\n{now}\n{}",
        uid(),
        "01".repeat(32),
        now + 300
    ));
    let mut approval = json!({"op":"enrollment_proof","payload":payload,"account":account});
    approval["candidate_signature"] = call(candidate, &approval)["signature"].clone();
    approval["op"] = json!("enrollment_approve");
    approval["confirmed"] = json!(true);
    approval["grant_signature"] = call(owner, &approval)["signature"].clone();
    approval["op"] = json!("enrollment_accept");
    approval["approver"] = json!(owner_id);
    approval["activation_signature"] = call(candidate, &approval)["activation_signature"].clone();
    approval["op"] = json!("roster_approve");
    approval["group"] = json!(group);
    approval["epoch"] = json!(epoch);
    approval["device"] = json!(target);
    approval["action"] = json!("add");
    call(owner, &approval);
    if let Some(observer) = observer {
        call(observer, &approval);
    }

    let stage = json!({"op":"roster_stage","group":group,"id":uid(),"epoch":epoch,"device":target,"action":"add",
                       "keypackage":call(candidate,&json!({"op":"keypackage"}))["keypackage"]});
    (owner_id, target, group, stage)
}

#[test]
fn roster_handoff_checks_exact_pending_bytes_again_at_every_enqueue() {
    use std::sync::atomic::{AtomicUsize, Ordering::Relaxed};

    static ENTERED: AtomicUsize = AtomicUsize::new(0);
    extern "C" fn enqueue() -> i32 {
        ENTERED.fetch_add(1, Relaxed);
        1
    }
    extern "C" fn failed_enqueue() -> i32 {
        ENTERED.fetch_add(1, Relaxed);
        0
    }

    fn buffer(text: &str) -> HandoffBuffer {
        HandoffBuffer {
            data: text.as_ptr(),
            len: text.len(),
        }
    }

    let dir = std::env::temp_dir().join(Uuid::new_v4().to_string());
    fs::create_dir(&dir).unwrap();
    let open = |name: &str| {
        NativeClient::open(
            dir.join(name).display().to_string(),
            "roster-handoff-test".into(),
        )
        .unwrap()
    };
    let owner = open("owner");
    let other_handle = open("owner");
    let candidate = open("candidate");
    let (actor, target, group, stage) = add_fixture(&owner, &candidate);
    let mut profile = json!({"op":"profile_put","profile":{
        "deviceId":actor,"trustState":"DEVICE_TRUSTED"
    }});
    call(&owner, &profile);
    let staged = call(&owner, &stage);
    let unlock = call(&owner, &json!({"op":"dispatch_policy"}));
    let token = unlock["handle"].as_str().unwrap();
    let run = |body: &Value, callback| unsafe {
        securemesh_roster_handoff_v1(buffer(token), buffer(&body.to_string()), Some(callback))
    };

    let mut wrong = staged.clone();
    wrong["welcome"] = json!("");
    assert_eq!(run(&wrong, enqueue), 0);
    assert_eq!(ENTERED.load(Relaxed), 0);
    assert_eq!(run(&staged, failed_enqueue), 0);
    assert_eq!(run(&staged, enqueue), 1);
    // Loss of the server ACK cannot change the pending row or permit a
    // different packet to use the same local authorization.
    assert_eq!(run(&staged, enqueue), 1);
    assert_eq!(ENTERED.load(Relaxed), 3);
    securemesh_crypto::api::with_directory_profile(token, |_| {
        assert_eq!(
            run(&staged, enqueue),
            -1,
            "same-profile mutex contention is retryable"
        );
        assert_eq!(ENTERED.load(Relaxed), 3);
        Ok(())
    })
    .unwrap();
    let writer = rusqlite::Connection::open(dir.join("owner")).unwrap();
    writer
        .pragma_update(None, "key", "roster-handoff-test")
        .unwrap();
    writer.execute_batch("BEGIN IMMEDIATE").unwrap();
    assert_eq!(
        run(&staged, enqueue),
        -1,
        "writer contention is retryable, not an authorization failure"
    );
    assert_eq!(ENTERED.load(Relaxed), 3);
    writer.execute_batch("ROLLBACK").unwrap();
    drop(writer);
    profile["profile"]["requiresEnrollment"] = json!(true);
    call(&other_handle, &profile);
    assert_eq!(run(&staged, enqueue), 0);
    profile["profile"]["requiresEnrollment"] = json!(false);
    call(&other_handle, &profile);

    call(
        &other_handle,
        &json!({"op":"remember_device_revocations","actor":actor,"devices":[target]}),
    );
    assert_eq!(run(&staged, enqueue), 0);
    assert_eq!(ENTERED.load(Relaxed), 3);
    let pending = call(&owner, &json!({"op":"roster_pending","group":group}));
    assert!(pending["transition"].is_null());
    assert_eq!(pending["reconciliation"]["id"], staged["id"]);

    drop((owner, other_handle, candidate));
    fs::remove_dir_all(dir).unwrap();
}

#[test]
fn legacy_ambiguous_candidate_blocks_add_retry_and_allows_explicit_removal() {
    let dir = std::env::temp_dir().join(Uuid::new_v4().to_string());
    fs::create_dir(&dir).unwrap();
    let pass = "roster-key-ownership-fixture";
    let open =
        |name| NativeClient::open(dir.join(name).display().to_string(), pass.into()).unwrap();
    let owner = open("owner");
    let candidate = open("candidate");
    let uid = || Uuid::new_v4().to_string();
    let (owner_id, target, group, stage) = add_fixture(&owner, &candidate);
    let pending = json!({"op":"roster_pending","group":group});
    let legacy = rusqlite::Connection::open(dir.join("owner")).unwrap();
    legacy.pragma_update(None, "key", pass).unwrap();
    let alias = || {
        legacy
            .execute_batch("DROP TRIGGER IF EXISTS pins_no_new_alias")
            .unwrap();
        legacy
            .execute(
                "INSERT INTO pins SELECT 'old-alias',public_key FROM pins WHERE identity=?1",
                [&target],
            )
            .unwrap();
        drop(open("owner")); // migrate this populated previous schema
    };
    alias();
    assert!(owner.execute(stage.to_string()).is_err());
    legacy
        .execute("DELETE FROM pins WHERE identity='old-alias'", [])
        .unwrap();
    let transition = call(&owner, &stage);
    assert_eq!(call(&owner, &pending)["transition"], transition);
    alias();
    assert!(owner.execute(stage.to_string()).is_err());
    assert!(owner.execute(pending.to_string()).is_err());
    let saved = json!({"op":"roster_saved","group":group,"id":stage["id"],"digest":transition["digest"],"seq":1,"durable":true});
    assert_eq!(call(&owner, &saved)["epoch"], 1);
    assert_eq!(call(&owner, &saved)["already_saved"], true);
    let welcome = json!({"op":"roster_join","transition":transition,"expected_members":[owner_id,target],"confirmed":true});
    call(&candidate, &welcome);
    assert_eq!(call(&candidate, &welcome)["already_joined"], true);
    let message = call(
        &candidate,
        &json!({"op":"queue","group":group,"id":uid(),"text":"ambiguous incoming device"}),
    );
    let mut incoming = message;
    incoming["op"] = json!("process");
    incoming["sender"] = json!(target);
    assert!(owner.execute(incoming.to_string()).is_err());

    let candidate_db = rusqlite::Connection::open(dir.join("candidate")).unwrap();
    candidate_db.pragma_update(None, "key", pass).unwrap();
    candidate_db
        .execute_batch("DROP TRIGGER pins_no_new_alias")
        .unwrap();
    candidate_db
        .execute(
            "INSERT INTO pins SELECT 'old-local-alias',public_key FROM pins WHERE identity=?1",
            [&target],
        )
        .unwrap();
    drop(open("candidate"));
    assert!(candidate.execute(welcome.to_string()).is_err());

    let roster = json!({"op":"roster_state","group":group});
    assert!(owner.execute(roster.to_string()).is_err());
    let selection = call(
        &owner,
        &json!({"op":"roster_state","group":group,"forRemoval":true}),
    );
    assert_eq!(selection["members"].as_array().unwrap().len(), 2);
    let mut remove = json!({"op":"roster_approve","group":group,"id":uid(),"epoch":1,"approver":owner_id,
                            "device":target,"action":"remove","confirmed":true});
    call(&owner, &remove);
    remove["op"] = json!("roster_stage");
    let removal = call(&owner, &remove);
    assert_eq!(removal["welcome"], "");
    assert_eq!(call(&owner, &pending)["transition"], removal);
    call(
        &owner,
        &json!({"op":"roster_saved","group":group,"id":remove["id"],"digest":removal["digest"],"seq":1,"durable":true}),
    );
    assert_eq!(
        call(&owner, &roster)["members"].as_array().unwrap().len(),
        1
    );
    drop((owner, candidate, legacy));
    fs::remove_dir_all(dir).unwrap();
}

#[test]
fn observed_device_revocations_survive_restart_and_reject_repin() {
    let dir = std::env::temp_dir().join(Uuid::new_v4().to_string());
    fs::create_dir(&dir).unwrap();
    let open = || {
        NativeClient::open(
            dir.join("owner").display().to_string(),
            "device-observation-fixture".into(),
        )
        .unwrap()
    };
    let client = open();
    let actor = Uuid::new_v4().to_string();
    let device = Uuid::new_v4().to_string();
    call(&client, &json!({"op":"init","identity":actor}));
    call(
        &client,
        &json!({"op":"profile_put","profile":{"deviceId":actor,"trustState":"DEVICE_TRUSTED"}}),
    );
    let key = B64.encode([21u8; 32]);
    let pin = json!({"op":"pin","identity":device,"public_key":key,"confirmed":true});
    call(&client, &pin);
    let status = json!({"op":"peer_key_status","identity":device,"public_key":key});
    let observe = |actor: &str, devices: Value| json!({"op":"remember_device_revocations","actor":actor,"devices":devices});
    assert!(client
        .execute(observe(&device, json!([device])).to_string())
        .is_err());
    assert!(client
        .execute(observe(&actor, json!([device, actor])).to_string())
        .is_err());
    assert_eq!(call(&client, &status)["status"], "matches");
    call(&client, &observe(&actor, json!([device, device])));
    drop(client);
    let reopened = open();
    assert_eq!(call(&reopened, &status)["status"], "changed");
    assert!(reopened.execute(pin.to_string()).is_err());
    drop(reopened);
    fs::remove_dir_all(dir).unwrap();
}

fn permutations<T: Copy, const N: usize>(mut events: [T; N]) -> Vec<[T; N]> {
    fn visit<T: Copy, const N: usize>(events: &mut [T; N], at: usize, out: &mut Vec<[T; N]>) {
        if at == N {
            out.push(*events);
            return;
        }
        for i in at..N {
            events.swap(i, at);
            visit(events, at + 1, out);
            events.swap(i, at);
        }
    }
    let mut result = Vec::new();
    visit(&mut events, 0, &mut result);
    result
}

#[test]
fn durable_add_converges_for_every_order_of_ack_echo_revocation_and_restart() {
    let dir = std::env::temp_dir().join(Uuid::new_v4().to_string());
    fs::create_dir(&dir).unwrap();
    let open = |name: &str| {
        NativeClient::open(
            dir.join(name).display().to_string(),
            "roster-event-order-fixture".into(),
        )
        .unwrap()
    };
    let owner = open("template");
    let candidate = open("candidate");
    let (actor, target, group, stage) = add_fixture(&owner, &candidate);
    call(
        &owner,
        &json!({"op":"profile_put","profile":{"deviceId":actor,"trustState":"DEVICE_TRUSTED"}}),
    );
    for domain in [
        "SecureMesh/roster-transition/v2",
        "SecureMesh/roster-recovery-remove/v1",
        "SecureMesh/enrollment-grant/v1",
        "SecureMesh/linked-history/v1",
    ] {
        let request = json!({"op":"sign","payload":B64.encode(format!("{domain}\nfixture"))});
        assert!(owner.execute(request.to_string()).is_err());
    }
    let t = call(&owner, &stage);
    drop(owner);
    let echo = json!({"op":"ingest","id":t["id"],"group":group,"sender":actor,"seq":1,"kind":3,"epoch":0,"ciphertext":t["commit"]});
    let ack = json!({"op":"roster_saved","id":t["id"],"group":group,"digest":t["digest"],"seq":1,"durable":true});
    let revoke = json!({"op":"remember_device_revocations","actor":actor,"devices":[target]});
    let key = call(&candidate, &json!({"op":"identity"}))["public_key"].clone();
    let trust = json!({"op":"peer_key_status","identity":target,"public_key":key});
    let cursor = json!({"op":"cursor","group":group});
    // Abort the journal insert after OpenMLS has merged the pending commit.
    // Reopen before retry to check both stores rolled back together.
    fs::copy(dir.join("template"), dir.join("fault")).unwrap();
    let fail = rusqlite::Connection::open(dir.join("fault")).unwrap();
    fail.pragma_update(None, "key", "roster-event-order-fixture")
        .unwrap();
    fail.execute_batch(
        "CREATE TRIGGER fail_received BEFORE INSERT ON received
                         BEGIN SELECT RAISE(ABORT,'injected journal write failure'); END;",
    )
    .unwrap();
    let fault = open("fault");
    call(&fault, &revoke);
    assert!(fault.execute(echo.to_string()).is_err());
    drop(fault);
    fail.execute_batch("DROP TRIGGER fail_received").unwrap();
    drop(fail);
    let fault = open("fault");
    assert_eq!(call(&fault, &cursor)["seq"], 0);
    assert_eq!(
        call(
            &fault,
            &json!({"op":"roster_state","group":group,"forRemoval":true})
        )["epoch"],
        0
    );
    assert_eq!(
        call(&fault, &json!({"op":"roster_pending","group":group}))["reconciliation"]["id"],
        t["id"]
    );
    call(&fault, &echo);
    assert_eq!(call(&fault, &trust)["status"], "changed");
    drop(fault);
    // A deferred constraint instead fails COMMIT itself. The same unlocked
    // connection must release the transaction before processing the next command.
    fs::copy(dir.join("template"), dir.join("deferred")).unwrap();
    let control = rusqlite::Connection::open(dir.join("deferred")).unwrap();
    control
        .pragma_update(None, "key", "roster-event-order-fixture")
        .unwrap();
    control.execute_batch("CREATE TABLE fk_parent(id INTEGER PRIMARY KEY);
        CREATE TABLE fk_child(id INTEGER REFERENCES fk_parent(id) DEFERRABLE INITIALLY DEFERRED);
        CREATE TRIGGER fail_commit AFTER INSERT ON received BEGIN INSERT INTO fk_child VALUES(1); END;").unwrap();
    let live = open("deferred");
    call(&live, &revoke);
    assert!(live.execute(echo.to_string()).is_err());
    assert_eq!(call(&live, &cursor)["seq"], 0);
    assert_eq!(
        call(
            &live,
            &json!({"op":"roster_state","group":group,"forRemoval":true})
        )["epoch"],
        0
    );
    control.execute_batch("DROP TRIGGER fail_commit").unwrap();
    call(&live, &echo);
    assert_eq!(call(&live, &trust)["status"], "changed");
    drop((live, control));
    #[derive(Copy, Clone)]
    enum Event {
        Ack,
        Echo,
        Revoke,
        Reopen,
    }
    use Event::*;
    for (index, schedule) in permutations([Ack, Echo, Revoke, Reopen])
        .into_iter()
        .enumerate()
    {
        let name = format!("committed-{index}");
        fs::copy(dir.join("template"), dir.join(&name)).unwrap();
        let mut client = open(&name);
        let mut revoked = false;
        let mut delivered = false;
        let mut settled = false;
        for action in schedule {
            match action {
                Ack => {
                    call(&client, &ack);
                    settled = true;
                }
                Echo => {
                    let mut corrupt = echo.clone();
                    corrupt["ciphertext"] = json!(B64.encode(b"wrong commit"));
                    assert!(client.execute(corrupt.to_string()).is_err());
                    call(&client, &echo);
                    delivered = true;
                    settled = true;
                }
                Revoke => {
                    call(&client, &revoke);
                    revoked = true;
                }
                Reopen => {
                    drop(client);
                    client = open(&name);
                }
            }
            assert_eq!(call(&client, &cursor)["seq"], i64::from(delivered));
            assert_eq!(
                call(&client, &trust)["status"],
                if revoked { "changed" } else { "matches" }
            );
            let state = call(
                &client,
                &json!({"op":"roster_state","group":group,"forRemoval":true}),
            );
            assert_eq!(state["epoch"], u64::from(settled));
        }
        assert_eq!(call(&client, &echo)["duplicate"], true);
        assert_eq!(call(&client, &ack)["already_saved"], true);
        assert!(client.execute(stage.to_string()).is_err());
    }
    // When the journal never accepted the Add, a terminal negative response
    // can clear the reservation only after local receipt of the revocation.
    let absent = json!({"op":"roster_rejected","group":group,"id":t["id"],"seq":1,
                      "digest":t["digest"],"revokedUncommitted":true});
    for (index, schedule) in permutations([Ack, Revoke, Reopen]).into_iter().enumerate() {
        let name = format!("absent-{index}");
        fs::copy(dir.join("template"), dir.join(&name)).unwrap();
        let mut client = open(&name);
        let mut revoked = false;
        for action in schedule {
            match action {
                Ack => assert_eq!(client.execute(absent.to_string()).is_ok(), revoked),
                Revoke => {
                    call(&client, &revoke);
                    revoked = true;
                }
                Reopen => {
                    drop(client);
                    client = open(&name);
                }
                Echo => unreachable!(),
            }
        }
        call(&client, &absent);
        assert!(client.execute(ack.to_string()).is_err());
        assert!(client.execute(echo.to_string()).is_err());
        assert_eq!(call(&client, &cursor)["seq"], 0);
        assert_eq!(
            call(&client, &json!({"op":"roster_state","group":group}))["epoch"],
            0
        );
        assert_eq!(call(&client, &trust)["status"], "changed");
    }
    drop(candidate);
    fs::remove_dir_all(dir).unwrap();
}

#[test]
fn multiple_revoked_leaves_allow_only_removal_and_hold_private_writes() {
    let dir = std::env::temp_dir().join(Uuid::new_v4().to_string());
    fs::create_dir(&dir).unwrap();
    let open = |name| {
        NativeClient::open(
            dir.join(name).display().to_string(),
            "multiple-observed-revocations".into(),
        )
        .unwrap()
    };
    let owner = open("owner");
    let actor = call(
        &owner,
        &json!({"op":"init","identity":Uuid::new_v4().to_string()}),
    )["identity"]
        .clone();
    call(
        &owner,
        &json!({"op":"profile_put","profile":{"deviceId":actor,"trustState":"DEVICE_TRUSTED"}}),
    );
    let group = Uuid::new_v4().to_string();
    call(&owner, &json!({"op":"create","group":group}));
    let mut peers = Vec::new();
    for name in ["first", "second", "remaining"] {
        let peer = open(name);
        let id = call(
            &peer,
            &json!({"op":"init","identity":Uuid::new_v4().to_string()}),
        );
        call(
            &owner,
            &json!({"op":"pin","identity":id["identity"],"public_key":id["public_key"],"confirmed":true}),
        );
        call(
            &owner,
            &json!({"op":"add","group":group,"keypackage":call(&peer,&json!({"op":"keypackage"}))["keypackage"]}),
        );
        peers.push(id["identity"].clone());
    }
    call(
        &owner,
        &json!({"op":"remember_device_revocations","actor":actor,"devices":peers[..2]}),
    );
    for (index, target) in peers[..2].iter().enumerate() {
        let epoch = 3 + index;
        let mut attempt = call(
            &owner,
            &json!({"op":"queue","group":group,"text":"queued during removal","id":Uuid::new_v4().to_string()}),
        );
        attempt["op"] = json!("dispatch_current");
        assert!(owner.execute(attempt.to_string()).is_err());
        let mut remove = json!({"op":"roster_approve","group":group,"id":Uuid::new_v4().to_string(),"epoch":epoch,"approver":actor,
                              "device":target,"action":"remove","confirmed":true});
        call(&owner, &remove);
        remove["op"] = json!("roster_stage");
        let commit = call(&owner, &remove);
        assert_eq!(commit["welcome"], "");
        call(
            &owner,
            &json!({"op":"roster_saved","group":group,"id":commit["id"],"digest":commit["digest"],"seq":commit["seq"],"durable":true}),
        );
        call(
            &owner,
            &json!({"op":"ingest","id":commit["id"],"group":group,"sender":actor,"seq":commit["seq"],"kind":3,"epoch":epoch,"ciphertext":commit["commit"]}),
        );
    }
    let mut allowed = call(
        &owner,
        &json!({"op":"queue","group":group,"id":Uuid::new_v4().to_string(),"text":"after removal"}),
    );
    allowed["op"] = json!("dispatch_current");
    assert_eq!(call(&owner, &allowed)["current"], true);
    let roster = call(&owner, &json!({"op":"roster_state","group":group}));
    assert_eq!(roster["epoch"], 5);
    assert_eq!(roster["members"].as_array().unwrap().len(), 2);
    drop(owner);
    fs::remove_dir_all(dir).unwrap();
}

#[test]
fn signed_recovery_quarantines_only_its_group_before_ordered_ingest() {
    use securemesh_crypto::api::with_standard_dispatch;

    let dir = std::env::temp_dir().join(Uuid::new_v4().to_string().to_string());
    fs::create_dir(&dir).unwrap();
    let open = |name| {
        NativeClient::open(
            dir.join(name).display().to_string(),
            "group-recovery-quarantine".into(),
        )
        .unwrap()
    };
    let owner = open("owner");
    let candidate = open("candidate");
    let mut observer = open("observer");
    let (actor, target, group, stage) =
        add_fixture_with_observer(&owner, &candidate, Some(&observer));
    for client in [&owner, &observer] {
        let identity = call(client, &json!({"op":"identity"}));
        call(
            client,
            &json!({"op":"profile_put","profile":{
                "deviceId":identity["identity"],"trustState":"DEVICE_TRUSTED"
            }}),
        );
    }
    let packet = |t: &Value| {
        json!({"op":"ingest","group":group,"id":t["id"],
        "seq":t["seq"],"epoch":t["epoch"],"sender":t["committer"],"kind":3,
        "ciphertext":t["commit"],"rosterTransition":t})
    };
    let add = call(&owner, &stage);
    call(&owner, &packet(&add));
    call(&observer, &packet(&add));
    let mut manual = json!({"op":"roster_approve","group":group,"id":Uuid::new_v4().to_string(),"epoch":2,
        "approver":actor,"device":target,"action":"remove","confirmed":true});
    call(&owner, &manual);
    manual["op"] = json!("roster_stage");
    let manual = call(&owner, &manual);
    let authorize = |t: &Value| json!({"op":"roster_authorize_recovery","transition":t});
    assert!(observer.execute(authorize(&manual).to_string()).is_err());
    let mut fake_recovery = manual.clone();
    fake_recovery["recovery"] = json!(true);
    assert!(observer
        .execute(authorize(&fake_recovery).to_string())
        .is_err());
    call(
        &owner,
        &json!({"op":"roster_rejected","group":group,"id":manual["id"],
        "digest":manual["digest"],"epoch_conflict_confirmed":true}),
    );

    let other = Uuid::new_v4().to_string();
    call(&observer, &json!({"op":"create","group":other}));
    let package = || call(&candidate, &json!({"op":"keypackage"}))["keypackage"].clone();
    call(
        &observer,
        &json!({"op":"add","group":other,"keypackage":package()}),
    );
    let queued = call(
        &observer,
        &json!({"op":"queue","group":group,
        "id":Uuid::new_v4().to_string(),"text":"keep local while quarantined"}),
    );
    let media_id = Uuid::new_v4().to_string();
    let staged_media_id = Uuid::new_v4().to_string();
    let plaintext = b"synthetic attachment known only to local authenticated history";
    let prepare_media = |id: &str| {
        json!({"op":"attachment_prepare","group":group,"id":id,
        "name":"private.bin","media":"file","data":B64.encode(plaintext)})
    };
    let read_blob = |id: &str| json!({"op":"attachment_ciphertext","group":group,"id":id});
    let queue_media = |id: &str| json!({"op":"attachment_queue","group":group,"id":id});
    let descriptor = call(&observer, &prepare_media(&media_id));
    let staged_descriptor = call(&observer, &prepare_media(&staged_media_id));
    assert_ne!(descriptor["blobId"], staged_descriptor["blobId"]);
    assert_eq!(
        descriptor.as_object().unwrap().keys().collect::<Vec<_>>(),
        ["blobId", "ciphertextBytes", "id"]
    );
    let cached_blob = call(&observer, &read_blob(&media_id));
    let staged_blob = call(&observer, &read_blob(&staged_media_id));
    let raw = B64
        .decode(cached_blob["ciphertext"].as_str().unwrap())
        .unwrap();
    assert_eq!(raw.len(), plaintext.len() + 16);
    assert!(!raw.windows(plaintext.len()).any(|part| part == plaintext));
    assert_ne!(cached_blob, staged_blob);
    let media_envelope = call(&observer, &queue_media(&media_id));
    let policy = call(&observer, &json!({"op":"dispatch_policy"}));
    let token = policy["handle"].as_str().unwrap();
    with_standard_dispatch(token, &queued, || Ok(())).unwrap();
    with_standard_dispatch(token, &media_envelope, || Ok(())).unwrap();

    let mut history = call(
        &owner,
        &json!({"op":"queue","group":group,
        "id":Uuid::new_v4().to_string(),"text":"ordered history before removal"}),
    );
    history["op"] = json!("ingest");
    history["seq"] = json!(2);
    history["sender"] = json!(actor);
    call(
        &owner,
        &json!({"op":"record_device_revocation_intent","actor":actor,"devices":[target]}),
    );
    call(
        &owner,
        &json!({"op":"remember_device_revocations","actor":actor,"devices":[target]}),
    );
    let missed =
        call(&owner, &json!({"op":"roster_stage_recovery","group":group}))["transition"].clone();
    assert_eq!(missed["seq"], 2);
    call(&owner, &history);
    call(
        &owner,
        &json!({"op":"roster_rejected","group":group,"id":missed["id"],
        "digest":missed["digest"],"epoch_conflict_confirmed":true}),
    );
    let recovery =
        call(&owner, &json!({"op":"roster_stage_recovery","group":group}))["transition"].clone();
    assert_eq!(recovery["seq"], 3);
    let mut tampered = recovery.clone();
    tampered["group"] = json!(other);
    assert!(observer.execute(authorize(&tampered).to_string()).is_err());
    tampered = recovery.clone();
    tampered["seq"] = json!(4);
    assert!(observer.execute(authorize(&tampered).to_string()).is_err());
    with_standard_dispatch(token, &queued, || Ok(())).unwrap();

    // Preserve a separate old-format profile and have the old authorizer
    // verify the actual signed Commit when its executable is supplied.
    let observer_id = call(&observer, &json!({"op":"identity"}))["identity"].clone();
    call(
        &observer,
        &json!({"op":"roster_approve","group":other,"epoch":1,"approver":observer_id,
                "device":target,"action":"remove","confirmed":true}),
    );
    drop(observer);
    let legacy_path = dir.join("legacy-observer");
    fs::copy(dir.join("observer"), &legacy_path).unwrap();
    let approval_slot = format!("roster-approval:{group}");
    let target_key = call(&candidate, &json!({"op":"identity"}))["public_key"].clone();
    let raw_open = |path: &std::path::Path| {
        let db = rusqlite::Connection::open(path).unwrap();
        db.pragma_update(None, "key", "group-recovery-quarantine")
            .unwrap();
        db
    };
    if let Some(executable) = std::env::var_os("SECUREMESH_TEST_LEGACY_RECOVERY_CLI") {
        use std::{
            io::Write,
            process::{Command, Stdio},
        };

        let run_old = |mut request: Value| {
            let mut old = Command::new(&executable)
                .arg(&legacy_path)
                .stdin(Stdio::piped())
                .stdout(Stdio::piped())
                .spawn()
                .unwrap();
            request["passphrase"] = json!("group-recovery-quarantine");
            old.stdin
                .take()
                .unwrap()
                .write_all(request.to_string().as_bytes())
                .unwrap();
            let result = old.wait_with_output().unwrap();
            assert!(result.status.success());
            serde_json::from_slice::<Value>(&result.stdout).unwrap()
        };
        assert_eq!(run_old(authorize(&recovery)), json!({"approved":true}));
        let mut dispatch = queued.clone();
        dispatch["op"] = json!("dispatch_current");
        assert_eq!(run_old(dispatch)["current"], true);
    } else {
        // Start from the exact layout emitted by the old authorizer so this
        // regression can also run without an external legacy build.
        let raw = raw_open(&legacy_path);
        let grant = json!({"epoch":recovery["epoch"],"approver":recovery["committer"],
            "device":target,"key":target_key,"action":"remove","expires":1,
            "recoveryId":recovery["id"],"recoverySeq":recovery["seq"],"recoveryCommit":recovery["commit"]});
        raw.execute(
            "INSERT INTO app_meta(key,value) VALUES(?,?)",
            rusqlite::params![approval_slot, grant.to_string()],
        )
        .unwrap();
    }
    let unbound = dir.join("legacy-unbound");
    fs::copy(&legacy_path, &unbound).unwrap();
    raw_open(&unbound)
        .execute(
            "UPDATE app_meta SET value=json_set(value,'$.key',?) WHERE key=?",
            rusqlite::params![B64.encode([0; 32]), approval_slot],
        )
        .unwrap();
    drop(open("legacy-unbound"));
    let unbound_quarantines: i64 = raw_open(&unbound)
        .query_row(
            "SELECT count(*) FROM app_meta WHERE key GLOB 'roster-quarantined:*'",
            [],
            |row| row.get(0),
        )
        .unwrap();
    assert_eq!(unbound_quarantines, 0);

    let readmitted = dir.join("legacy-readmitted");
    fs::copy(&legacy_path, &readmitted).unwrap();
    let raw = raw_open(&readmitted);
    raw.execute(
        "UPDATE receipt_links SET floor=? WHERE group_id=? AND device=?",
        rusqlite::params![recovery["seq"].as_i64().unwrap(), group, target],
    )
    .unwrap();
    drop(raw);
    let readmitted_client = open("legacy-readmitted");
    let policy = call(&readmitted_client, &json!({"op":"dispatch_policy"}));
    with_standard_dispatch(policy["handle"].as_str().unwrap(), &queued, || Ok(())).unwrap();
    drop(readmitted_client);

    let raw = raw_open(&legacy_path);
    let count_quarantines = || {
        raw.query_row(
            "SELECT count(*) FROM app_meta WHERE key GLOB 'roster-quarantined:*'",
            [],
            |row| row.get::<_, i64>(0),
        )
        .unwrap()
    };
    assert_eq!(count_quarantines(), 0);
    // Expiring the old grant must not forget the observed revocation.
    raw.execute(
        "UPDATE app_meta SET value=json_set(value,'$.expires',1) WHERE key=?",
        [&approval_slot],
    )
    .unwrap();
    let legacy = open("legacy-observer");
    assert_eq!(count_quarantines(), 1);
    let binding: String = raw
        .query_row(
            "SELECT value FROM app_meta WHERE key=?",
            [format!("roster-quarantined:{group}:{target}")],
            |row| row.get(0),
        )
        .unwrap();
    assert_eq!(binding, target_key.as_str().unwrap());
    let policy = call(&legacy, &json!({"op":"dispatch_policy"}));
    let legacy_token = policy["handle"].as_str().unwrap();
    assert!(
        with_standard_dispatch(legacy_token, &queued, || -> anyhow::Result<()> {
            panic!("expired legacy quarantine reached enqueue")
        })
        .is_err()
    );
    let other_message = call(
        &legacy,
        &json!({"op":"queue","group":other,"id":Uuid::new_v4().to_string(),"text":"manual approval only"}),
    );
    with_standard_dispatch(legacy_token, &other_message, || Ok(())).unwrap();
    call(&legacy, &history);
    assert!(legacy.execute(packet(&recovery).to_string()).is_err());
    call(&legacy, &authorize(&recovery));
    assert_eq!(call(&legacy, &packet(&recovery))["event"]["epoch"], 3);
    drop(legacy);
    drop(open("legacy-observer"));
    assert_eq!(count_quarantines(), 1);
    drop(raw);

    observer = open("observer");
    let policy = call(&observer, &json!({"op":"dispatch_policy"}));
    let token = policy["handle"].as_str().unwrap();
    call(&observer, &authorize(&recovery));
    assert_eq!(
        call(&observer, &json!({"op":"cursor","group":group}))["seq"],
        1
    );
    assert_eq!(
        call(
            &observer,
            &json!({"op":"roster_state","group":group,"forRemoval":true})
        )["epoch"],
        2
    );
    assert!(observer.execute(packet(&recovery).to_string()).is_err());
    let blocked = |token| {
        assert!(
            with_standard_dispatch(token, &queued, || -> anyhow::Result<()> {
                panic!("quarantined member reached enqueue")
            })
            .is_err()
        );
    };
    blocked(token);
    assert!(
        with_standard_dispatch(token, &media_envelope, || -> anyhow::Result<()> {
            panic!("private attachment descriptor reached enqueue");
        })
        .is_err()
    );
    assert!(observer
        .execute(read_blob(&staged_media_id).to_string())
        .is_err());
    assert!(observer
        .execute(queue_media(&staged_media_id).to_string())
        .is_err());
    let opened = call(
        &observer,
        &json!({"op":"attachment_open","group":group,"id":media_id,
        "ciphertext":cached_blob["ciphertext"]}),
    );
    assert_eq!(opened["data"], B64.encode(plaintext));
    drop(observer);
    observer = open("observer");
    call(&observer, &authorize(&recovery));
    let policy = call(&observer, &json!({"op":"dispatch_policy"}));
    let token = policy["handle"].as_str().unwrap();
    blocked(token);
    let other_message = call(
        &observer,
        &json!({"op":"queue","group":other,
        "id":Uuid::new_v4().to_string(),"text":"same key in a different group"}),
    );
    with_standard_dispatch(token, &other_message, || Ok(())).unwrap();
    let outbox = call(
        &observer,
        &json!({"op":"outbox","dispatch":true,"protectedHandoff":true}),
    );
    assert_eq!(outbox["messages"], json!([other_message]));
    assert_eq!(outbox["heldGroups"], json!([group]));
    assert_eq!(
        call(&observer, &history)["event"]["text"],
        "ordered history before removal"
    );
    assert_eq!(
        call(&observer, &authorize(&missed)),
        json!({"approved":false,"quarantined":true})
    );
    assert!(observer.execute(packet(&missed).to_string()).is_err());
    blocked(token);
    let observer_id = call(&observer, &json!({"op":"identity"}))["identity"].clone();
    let mut local = json!({"op":"roster_approve","group":group,"id":Uuid::new_v4().to_string(),
        "epoch":2,"approver":observer_id,"device":target,"action":"remove","confirmed":true});
    call(&observer, &local);
    local["op"] = json!("roster_stage");
    let local = call(&observer, &local);
    let pending = json!({"op":"roster_pending","group":group});
    assert_eq!(call(&observer, &pending)["transition"], local);
    let mut recovery_packet = packet(&recovery);
    recovery_packet["op"] = json!("process");
    assert!(observer.execute(recovery_packet.to_string()).is_err());
    recovery_packet["op"] = json!("ingest");
    recovery_packet["id"] = json!(Uuid::new_v4().to_string());
    assert!(observer.execute(recovery_packet.to_string()).is_err());
    assert_eq!(call(&observer, &pending)["transition"], local);
    assert_eq!(call(&observer, &packet(&recovery))["event"]["epoch"], 3);
    assert!(call(&observer, &pending)["transition"].is_null());
    call(&observer, &authorize(&recovery));
    assert!(observer
        .execute(json!({"op":"add","group":group,"keypackage":package()}).to_string())
        .is_err());
    let remaining = call(
        &observer,
        &json!({"op":"queue","group":group,"id":Uuid::new_v4().to_string(),"text":"after removal"}),
    );
    with_standard_dispatch(token, &remaining, || Ok(())).unwrap();
    assert_eq!(
        call(&observer, &json!({"op":"history","group":group}))["events"][0]["text"],
        "ordered history before removal"
    );
    drop((owner, observer, candidate));
    fs::remove_dir_all(dir).unwrap();
}

#[test]
fn linked_target_quarantines_its_own_sends_on_verified_detached_recovery() {
    use securemesh_crypto::api::with_standard_dispatch;

    let dir = std::env::temp_dir().join(Uuid::new_v4().to_string());
    fs::create_dir(&dir).unwrap();
    let open = |name: &str| {
        NativeClient::open(
            dir.join(name).display().to_string(),
            "self-target-recovery-quarantine".into(),
        )
        .unwrap()
    };
    let owner = open("owner");
    let target_client = open("target");
    let (actor, target, group, stage) = add_fixture(&owner, &target_client);
    for (client, id) in [(&owner, &actor), (&target_client, &target)] {
        call(
            client,
            &json!({"op":"profile_put","profile":{
                "deviceId":id,"trustState":"DEVICE_TRUSTED"
            }}),
        );
    }
    let packet = |t: &Value| {
        json!({"op":"ingest","group":group,"id":t["id"],
        "seq":t["seq"],"epoch":t["epoch"],"sender":t["committer"],"kind":3,
        "ciphertext":t["commit"],"rosterTransition":t})
    };
    let add = call(&owner, &stage);
    call(&owner, &packet(&add));
    let welcome = json!({"op":"roster_join","transition":add,
        "expected_members":[actor,target],"confirmed":true});
    call(&target_client, &welcome);

    let authorize = |t: &Value| json!({"op":"roster_authorize_recovery","transition":t});
    let mut approve = json!({"op":"roster_approve","group":group,"id":Uuid::new_v4().to_string(),
        "epoch":1,"approver":actor,"device":target,"action":"remove","confirmed":true});
    call(&owner, &approve);
    approve["op"] = json!("roster_stage");
    let manual = call(&owner, &approve);
    assert!(target_client
        .execute(authorize(&manual).to_string())
        .is_err());
    let mut relabeled = manual.clone();
    relabeled["recovery"] = json!(true);
    assert!(target_client
        .execute(authorize(&relabeled).to_string())
        .is_err());
    call(
        &owner,
        &json!({"op":"roster_rejected","group":group,"id":manual["id"],
        "digest":manual["digest"],"epoch_conflict_confirmed":true}),
    );

    let queued = call(
        &target_client,
        &json!({"op":"queue","group":group,
        "id":Uuid::new_v4().to_string(),"text":"keep the outgoing draft"}),
    );
    let policy = call(&target_client, &json!({"op":"dispatch_policy"}));
    let token = policy["handle"].as_str().unwrap();
    with_standard_dispatch(token, &queued, || Ok(())).unwrap();

    let mut before_remove = call(
        &owner,
        &json!({"op":"queue","group":group,
        "id":Uuid::new_v4().to_string(),"text":"legitimate earlier history"}),
    );
    before_remove["op"] = json!("ingest");
    before_remove["sender"] = json!(actor);
    before_remove["seq"] = json!(2);
    call(&owner, &before_remove);
    for op in [
        "record_device_revocation_intent",
        "remember_device_revocations",
    ] {
        call(&owner, &json!({"op":op,"actor":actor,"devices":[target]}));
    }
    let recovery =
        call(&owner, &json!({"op":"roster_stage_recovery","group":group}))["transition"].clone();
    assert_eq!(recovery["seq"], 3);
    let mut forged = recovery.clone();
    forged["signature"] = json!(B64.encode([0; 64]));
    assert!(target_client
        .execute(authorize(&forged).to_string())
        .is_err());
    with_standard_dispatch(token, &queued, || Ok(())).unwrap();

    let own = call(&target_client, &json!({"op":"identity"}));
    let pin = json!({"op":"peer_key_status","identity":target,"public_key":own["public_key"]});
    let cursor = json!({"op":"cursor","group":group});
    let roster = json!({"op":"roster_state","group":group,"forRemoval":true});
    let history = json!({"op":"history","group":group});
    let journal = packet(&recovery);
    let signed = authorize(&recovery);
    drop((owner, target_client));

    #[derive(Debug, Clone, Copy, PartialEq, Eq)]
    enum Event {
        Observe,
        Send,
        Reopen,
        Journal,
        Replay,
    }
    use Event::*;

    let handle = |client: &NativeClient| {
        call(client, &json!({"op":"dispatch_policy"}))["handle"]
            .as_str()
            .unwrap()
            .to_owned()
    };
    // Every schedule starts with exactly the same queued MLS envelope in a
    // closed SQLCipher snapshot. Observation precedes both ordered Remove and
    // replay in the early-notice case. Send and reopen can occur anywhere.
    let mut cases = 0;
    for order in permutations([Observe, Send, Reopen, Journal, Replay]) {
        let position = |event| order.iter().position(|&item| item == event).unwrap();
        if position(Observe) > position(Journal) || position(Observe) > position(Replay) {
            continue;
        }
        cases += 1;
        let name = format!("order-{cases}");
        fs::copy(dir.join("target"), dir.join(&name)).unwrap();
        let mut client = open(&name);
        let queued_handle = handle(&client);
        let mut current_handle = queued_handle.clone();
        let mut observed = false;
        let mut journaled = false;
        let check_send = |token: &str, allowed: bool| {
            let mut callbacks = 0;
            let result = with_standard_dispatch(token, &queued, || {
                callbacks += 1;
                Ok(())
            });
            assert_eq!(result.is_ok(), allowed, "enqueue decision in {order:?}");
            assert_eq!(callbacks, usize::from(allowed), "callback in {order:?}");
        };
        for event in order {
            match event {
                Observe | Replay => {
                    assert_eq!(call(&client, &signed)["approved"], true, "{order:?}");
                    observed = true;
                }
                Send => {
                    if current_handle != queued_handle {
                        check_send(&queued_handle, false);
                    }
                    check_send(&current_handle, !observed);
                }
                Reopen => {
                    drop(client);
                    client = open(&name);
                    current_handle = handle(&client);
                    assert_ne!(queued_handle, current_handle, "{order:?}");
                }
                Journal => {
                    assert!(client.execute(journal.to_string()).is_err(), "{order:?}");
                    assert_eq!(
                        call(&client, &before_remove)["event"]["text"],
                        "legitimate earlier history",
                        "{order:?}"
                    );
                    assert_eq!(
                        call(&client, &journal)["event"]["active"],
                        false,
                        "{order:?}"
                    );
                    journaled = true;
                }
            }
            // Detached replay, reopening, and a send request cannot consume the
            // journal. Removal preserves previously authenticated history.
            assert_eq!(
                call(&client, &cursor)["seq"],
                if journaled { 3 } else { 1 },
                "{order:?} after {event:?}"
            );
            if journaled {
                assert!(client.execute(roster.to_string()).is_err(), "{order:?}");
                assert_eq!(
                    call(&client, &history)["events"][0]["text"],
                    "legitimate earlier history",
                    "{order:?}"
                );
            } else {
                assert_eq!(call(&client, &roster)["epoch"], 1, "{order:?}");
            }
        }
        check_send(&current_handle, false);
        assert_eq!(call(&client, &pin)["status"], "matches", "{order:?}");
        assert_eq!(call(&client, &journal)["duplicate"], true, "{order:?}");
        assert_eq!(
            call(&client, &history)["events"].as_array().unwrap().len(),
            1,
            "{order:?}"
        );
    }
    assert_eq!(cases, 40);
    fs::remove_dir_all(dir).unwrap();
}

#[test]
fn detached_recovery_quarantine_survives_competing_commit_and_epoch_catchup() {
    competing_recovery_quarantine(true);
}

#[test]
fn past_epoch_recovery_quarantines_only_the_current_admission() {
    competing_recovery_quarantine(false);
}

fn competing_recovery_quarantine(observe_future: bool) {
    use securemesh_crypto::api::with_standard_dispatch;

    let dir = std::env::temp_dir().join(Uuid::new_v4().to_string());
    fs::create_dir(&dir).unwrap();
    let open = |name| {
        NativeClient::open(
            dir.join(name).display().to_string(),
            "competing-recovery".into(),
        )
        .unwrap()
    };
    let owner = open("owner");
    let candidate = open("candidate");
    let observer = open("observer");
    let (actor, target, group, stage) =
        add_fixture_with_observer(&owner, &candidate, Some(&observer));
    call(
        &owner,
        &json!({"op":"profile_put","profile":{
            "deviceId":actor,"trustState":"DEVICE_TRUSTED"
        }}),
    );
    let packet = |t: &Value| {
        json!({"op":"ingest","group":group,"id":t["id"],
        "seq":t["seq"],"epoch":t["epoch"],"sender":t["committer"],"kind":3,
        "ciphertext":t["commit"],"rosterTransition":t})
    };
    let add = call(&owner, &stage);
    call(&owner, &packet(&add));
    call(&observer, &packet(&add));
    let observer_id = call(&observer, &json!({"op":"identity"}))["identity"].clone();
    call(
        &observer,
        &json!({"op":"profile_put","profile":{
            "deviceId":observer_id,"trustState":"DEVICE_TRUSTED"
        }}),
    );
    let queued = call(
        &observer,
        &json!({"op":"queue","group":group,"id":Uuid::new_v4().to_string(),"text":"local only"}),
    );
    let policy = call(&observer, &json!({"op":"dispatch_policy"}));
    let token = policy["handle"].as_str().unwrap();
    with_standard_dispatch(token, &queued, || Ok(())).unwrap();
    let blocked = |message: &Value| {
        assert!(
            with_standard_dispatch(token, message, || -> anyhow::Result<()> {
                panic!("quarantined content reached enqueue")
            })
            .is_err()
        );
    };
    let mut update = call(
        &observer,
        &json!({"op":"stage_rekey","group":group,"id":Uuid::new_v4().to_string()}),
    );
    update["op"] = json!("ingest");
    update["sender"] = observer_id;
    update["seq"] = json!(2);

    call(
        &owner,
        &json!({"op":"record_device_revocation_intent","actor":actor,"devices":[target]}),
    );
    call(
        &owner,
        &json!({"op":"remember_device_revocations","actor":actor,"devices":[target]}),
    );
    let stage = json!({"op":"roster_stage_recovery","group":group});
    let loser = call(&owner, &stage)["transition"].clone();
    assert_eq!(loser["seq"], 2);
    let pending = json!({"op":"roster_pending","group":group});
    let mut forged = update.clone();
    forged["sender"] = json!(target);
    assert!(owner.execute(forged.to_string()).is_err());
    forged = update.clone();
    forged["op"] = json!("process");
    assert!(owner.execute(forged.to_string()).is_err());
    assert_eq!(call(&owner, &pending)["transition"], loser);
    assert_eq!(call(&owner, &update)["event"]["epoch"], 3);
    assert!(call(&owner, &pending)["transition"].is_null());
    let recovery = call(&owner, &stage)["transition"].clone();
    assert_eq!(recovery["epoch"], 3);
    assert_eq!(recovery["seq"], 3);

    let authorize = |t: &Value| json!({"op":"roster_authorize_recovery","transition":t});
    let mut tampered = recovery.clone();
    tampered["seq"] = json!(4);
    assert!(observer.execute(authorize(&tampered).to_string()).is_err());
    if observe_future {
        assert_eq!(
            call(&observer, &authorize(&recovery)),
            json!({"approved":false,"quarantined":true})
        );
        blocked(&queued);
        assert!(observer.execute(packet(&recovery).to_string()).is_err());
    }
    assert_eq!(call(&observer, &update)["seq"], 2);
    if !observe_future {
        let fresh = call(
            &observer,
            &json!({"op":"queue","group":group,"id":Uuid::new_v4().to_string(),"text":"current epoch"}),
        );
        with_standard_dispatch(token, &fresh, || Ok(())).unwrap();

        // Simulate the receipt-link replacement that a later journaled Add
        // performs. Keep the signer and target keys unchanged to isolate admission.
        let db = rusqlite::Connection::open(dir.join("observer")).unwrap();
        db.pragma_update(None, "key", "competing-recovery").unwrap();
        let change_floor = |floor| {
            assert_eq!(
                db.execute(
                    "UPDATE receipt_links SET floor=? WHERE group_id=? AND device=?",
                    rusqlite::params![floor, group, target],
                )
                .unwrap(),
                1
            );
        };
        change_floor(2);
        assert!(observer.execute(authorize(&loser).to_string()).is_err());
        with_standard_dispatch(token, &fresh, || Ok(())).unwrap();
        change_floor(1);
        assert_eq!(
            call(&observer, &authorize(&loser)),
            json!({"approved":false,"quarantined":true})
        );
        blocked(&fresh);
        assert!(observer.execute(packet(&loser).to_string()).is_err());
    }
    assert!(observer.execute(packet(&recovery).to_string()).is_err());
    assert_eq!(call(&observer, &authorize(&recovery))["approved"], true);
    assert_eq!(call(&observer, &packet(&recovery))["event"]["epoch"], 4);
    call(&owner, &packet(&recovery));
    let candidate_package = call(&candidate, &json!({"op":"keypackage"}))["keypackage"].clone();
    assert!(observer
        .execute(json!({"op":"add","group":group,"keypackage":candidate_package}).to_string())
        .is_err());
    let fresh = call(
        &observer,
        &json!({"op":"queue","group":group,"id":Uuid::new_v4().to_string(),"text":"after removal"}),
    );
    with_standard_dispatch(token, &fresh, || Ok(())).unwrap();
    drop((owner, observer, candidate));
    fs::remove_dir_all(dir).unwrap();
}

#[test]
fn text_composed_under_verified_revocation_is_local_until_canonical_remove() {
    let dir = std::env::temp_dir().join(Uuid::new_v4().to_string());
    fs::create_dir(&dir).unwrap();
    let open = |name| {
        NativeClient::open(
            dir.join(name).display().to_string(),
            "local-pending-text-test".into(),
        )
        .unwrap()
    };
    let owner = open("owner");
    let candidate = open("candidate");
    let observer = open("observer");
    let (actor, target, group, stage) =
        add_fixture_with_observer(&owner, &candidate, Some(&observer));
    let observer_id = call(&observer, &json!({"op":"identity"}))["identity"].clone();
    for (client, id) in [(&owner, json!(actor)), (&observer, observer_id.clone())] {
        call(
            client,
            &json!({"op":"profile_put","profile":{"deviceId":id,"trustState":"DEVICE_TRUSTED"}}),
        );
    }
    let packet = |t: &Value| json!({"op":"ingest","group":group,"id":t["id"],"seq":t["seq"],"epoch":t["epoch"],"sender":t["committer"],"kind":3,"ciphertext":t["commit"],"rosterTransition":t});
    let add = call(&owner, &stage);
    call(&owner, &packet(&add));
    call(&observer, &packet(&add));
    let mut history = call(
        &owner,
        &json!({"op":"queue","group":group,"id":Uuid::new_v4().to_string(),"text":"reply target"}),
    );
    history["op"] = json!("ingest");
    history["sender"] = json!(actor);
    history["seq"] = json!(2);
    call(&owner, &history);
    call(&observer, &history);

    call(
        &owner,
        &json!({"op":"record_device_revocation_intent","actor":actor,"devices":[target]}),
    );
    call(
        &owner,
        &json!({"op":"remember_device_revocations","actor":actor,"devices":[target]}),
    );
    let owner_request = json!({"op":"queue","group":group,"id":Uuid::new_v4().to_string(),"text":"owner composition before removal"});
    let owner_parked = call(&owner, &owner_request);
    assert_eq!(owner_parked["localPending"], true);
    let recovery =
        call(&owner, &json!({"op":"roster_stage_recovery","group":group}))["transition"].clone();
    call(
        &observer,
        &json!({"op":"roster_authorize_recovery","transition":recovery}),
    );
    let text = "durable unsent private text while revoked";
    let reply = json!({"sender":actor,"id":history["id"]});
    let draft = json!({"op":"draft_put","group":group,"text":text,"replyTo":reply});
    call(&observer, &draft);
    let request = json!({"op":"queue","group":group,"id":Uuid::new_v4().to_string(),"text":text,"replyTo":reply,"submittedDraft":text});
    let parked = call(&observer, &request);
    assert_eq!(
        parked,
        json!({"group":group,"id":request["id"],"localPending":true})
    );
    assert_eq!(
        call(&observer, &json!({"op":"draft_get","group":group}))["text"],
        ""
    );
    call(
        &observer,
        &json!({"op":"draft_put","group":group,"text":"new draft"}),
    );
    assert_eq!(call(&observer, &request), parked);
    assert_eq!(
        call(&observer, &json!({"op":"draft_get","group":group}))["text"],
        "new draft"
    );
    let outbox = || json!({"op":"outbox","dispatch":true,"protectedHandoff":true});
    assert_eq!(call(&observer, &outbox())["messages"], json!([]));
    assert_eq!(call(&observer, &outbox())["heldGroups"], json!([group]));
    assert_eq!(
        call(&observer, &json!({"op":"outbox"}))["localPendingCount"],
        1
    );
    let mut invalid = parked.clone();
    invalid["op"] = json!("dispatch_current");
    assert!(observer.execute(invalid.to_string()).is_err());
    drop(observer);
    for name in ["observer", "observer-wal"] {
        let path = dir.join(name);
        if path.exists() {
            assert!(!fs::read(path)
                .unwrap()
                .windows(text.len())
                .any(|bytes| bytes == text.as_bytes()));
        }
    }
    let observer = open("observer");
    assert_eq!(call(&observer, &request), parked);
    let timeline = call(&observer, &json!({"op":"timeline","group":group}));
    assert_eq!(timeline["queuedCount"], 1);
    let item = timeline["messages"]
        .as_array()
        .unwrap()
        .iter()
        .find(|item| item["id"] == request["id"])
        .unwrap();
    assert_eq!(item["text"], text);
    assert_eq!(item["replyTo"], reply);
    assert_eq!(item["status"], "local_pending");
    assert_eq!(call(&observer, &outbox())["messages"], json!([]));

    // The committer's ACK is not the observer's canonical removal.
    call(
        &owner,
        &json!({"op":"roster_saved","group":group,"id":recovery["id"],"digest":recovery["digest"],"seq":recovery["seq"],"durable":true}),
    );
    assert_eq!(call(&observer, &outbox())["messages"], json!([]));
    assert_eq!(call(&owner, &outbox())["messages"], json!([]));
    assert_eq!(call(&owner, &owner_request), owner_parked);
    call(&owner, &packet(&recovery));
    call(&observer, &packet(&recovery));
    // Fork real closed SQLCipher stores to exercise an alternate journal
    // branch where a new approved device arrives before local text is released.
    drop((owner, observer));
    fs::copy(dir.join("owner"), dir.join("expanded-owner")).unwrap();
    fs::copy(dir.join("observer"), dir.join("expanded-observer")).unwrap();
    let owner = open("owner");
    let observer = open("observer");
    let messages = call(&observer, &outbox())["messages"].clone();
    let envelope = messages
        .as_array()
        .unwrap()
        .iter()
        .find(|m| m["id"] == request["id"])
        .expect("canonical Remove releases durable local text");
    assert_eq!(envelope["epoch"], 3);
    let mut incoming = envelope.clone();
    incoming["op"] = json!("ingest");
    incoming["sender"] = observer_id;
    incoming["seq"] = json!(4);
    let event = call(&owner, &incoming)["event"].clone();
    assert_eq!(event["text"], text);
    assert_eq!(event["replyTo"], reply);
    call(&observer, &incoming);
    assert_eq!(call(&observer, &outbox())["messages"], json!([]));
    assert_eq!(
        call(&observer, &json!({"op":"outbox"}))["localPendingCount"],
        0
    );
    let owner_queue = call(&owner, &outbox());
    let mut owner_incoming = owner_queue["messages"]
        .as_array()
        .unwrap()
        .iter()
        .find(|m| m["id"] == owner_request["id"])
        .expect("committer's journal echo releases local text")
        .clone();
    assert_eq!(owner_incoming["epoch"], 3);
    owner_incoming["op"] = json!("ingest");
    owner_incoming["sender"] = json!(actor);
    owner_incoming["seq"] = json!(5);
    assert_eq!(
        call(&observer, &owner_incoming)["event"]["text"],
        "owner composition before removal"
    );
    call(&owner, &owner_incoming);
    drop((owner, observer, candidate));
    let owner = open("expanded-owner");
    let observer = open("expanded-observer");
    let newcomer = open("newcomer");
    let uid = || Uuid::new_v4().to_string();
    let key = call(&newcomer, &json!({"op":"init","identity":uid()}));
    let owner_identity = call(&owner, &json!({"op":"identity"}));
    call(
        &newcomer,
        &json!({"op":"pin","identity":actor,"public_key":owner_identity["public_key"],"confirmed":true}),
    );
    let target = key["identity"].as_str().unwrap();
    let signing_key = key["public_key"].as_str().unwrap();
    let account = uid();
    let now = std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .unwrap()
        .as_secs();
    let payload = B64.encode(format!(
        "SecureMesh/enrollment-request/v1\n{account}\n{target}\n{signing_key}\n{}\n{}\n{now}\n{}",
        uid(),
        "01".repeat(32),
        now + 300
    ));
    let mut approval = json!({"op":"enrollment_proof","payload":payload,"account":account});
    approval["candidate_signature"] = call(&newcomer, &approval)["signature"].clone();
    approval["op"] = json!("enrollment_approve");
    approval["confirmed"] = json!(true);
    approval["grant_signature"] = call(&owner, &approval)["signature"].clone();
    approval["op"] = json!("enrollment_accept");
    approval["approver"] = json!(actor);
    approval["activation_signature"] = call(&newcomer, &approval)["activation_signature"].clone();
    approval["op"] = json!("roster_approve");
    approval["group"] = json!(group);
    approval["epoch"] = json!(3);
    approval["device"] = json!(target);
    approval["action"] = json!("add");
    call(&owner, &approval);
    call(&observer, &approval);
    let add = call(
        &owner,
        &json!({"op":"roster_stage","group":group,"id":uid(),"epoch":3,"device":target,"action":"add","keypackage":call(&newcomer,&json!({"op":"keypackage"}))["keypackage"]}),
    );
    assert_eq!(add["seq"], 4);
    call(&owner, &packet(&add));
    call(&observer, &packet(&add));
    for (client, pending) in [(&owner, owner_request), (&observer, request)] {
        assert_eq!(call(client, &outbox())["messages"], json!([]));
        assert_eq!(
            call(client, &json!({"op":"outbox"}))["localPendingCount"],
            1
        );
        assert_eq!(call(client, &pending)["localPending"], true);
    }
    drop((owner, observer, newcomer));
    fs::remove_dir_all(dir).unwrap();
}

#[test]
fn queued_reaction_does_not_deadlock_verified_revocation_recovery() {
    let dir = std::env::temp_dir().join(Uuid::new_v4().to_string());
    fs::create_dir(&dir).unwrap();
    let open = |name| {
        NativeClient::open(
            dir.join(name).to_str().unwrap().into(),
            "reaction-recovery-test-passphrase".into(),
        )
        .unwrap()
    };
    let owner = open("owner");
    let candidate = open("candidate");
    let observer = open("observer");
    let (actor, target, group, stage) =
        add_fixture_with_observer(&owner, &candidate, Some(&observer));
    for client in [&owner, &observer] {
        let identity = call(client, &json!({"op":"identity"}));
        call(
            client,
            &json!({"op":"profile_put","profile":{"deviceId":identity["identity"],"trustState":"DEVICE_TRUSTED"}}),
        );
    }

    let packet = |t: &Value| json!({"op":"ingest","group":group,"id":t["id"],"seq":t["seq"],"epoch":t["epoch"],"sender":t["committer"],"kind":3,"ciphertext":t["commit"],"rosterTransition":t});
    let add = call(&owner, &stage);
    call(&owner, &packet(&add));
    call(&observer, &packet(&add));
    let source = call(
        &owner,
        &json!({"op":"queue","group":group,"id":Uuid::new_v4().to_string(),"text":"reaction source"}),
    );
    let mut source_packet = source.clone();
    source_packet["op"] = json!("ingest");
    source_packet["sender"] = json!(actor);
    source_packet["seq"] = json!(2);
    call(&owner, &source_packet);
    call(&observer, &source_packet);
    let message_target = json!({"id":source["id"],"sender":actor});
    let pending = call(
        &owner,
        &json!({"op":"reaction_queue","group":group,"id":Uuid::new_v4().to_string(),"target":message_target,"emoji":"👍"}),
    );
    call(
        &owner,
        &json!({"op":"record_device_revocation_intent","actor":actor,"devices":[target]}),
    );
    call(
        &owner,
        &json!({"op":"remember_device_revocations","actor":actor,"devices":[target]}),
    );
    let recovery =
        call(&owner, &json!({"op":"roster_stage_recovery","group":group}))["transition"].clone();
    assert!(
        recovery.is_object(),
        "pending reaction stranded Remove behind an empty control list"
    );
    assert_eq!(recovery["seq"], 3);
    call(
        &observer,
        &json!({"op":"roster_authorize_recovery","transition":recovery}),
    );
    call(&owner, &packet(&recovery));
    call(&observer, &packet(&recovery));
    let out = call(&owner, &json!({"op":"outbox","dispatch":true}));
    let resumed = out["messages"]
        .as_array()
        .unwrap()
        .iter()
        .find(|e| e["id"] == pending["id"])
        .unwrap();
    assert!(resumed["epoch"].as_u64().unwrap() > pending["epoch"].as_u64().unwrap());
    let mut received = resumed.clone();
    received["op"] = json!("ingest");
    received["sender"] = json!(actor);
    received["seq"] = json!(4);
    call(&observer, &received);
    assert_eq!(
        call(
            &observer,
            &json!({"op":"reaction_summary","group":group,"target":message_target})
        )["reactions"],
        json!([{"emoji":"👍","count":1,"own":false}])
    );
    drop(owner);
    drop(observer);
    drop(candidate);
    fs::remove_dir_all(dir).unwrap();
}

#[test]
fn queued_mutation_does_not_deadlock_verified_revocation_recovery() {
    let dir = std::env::temp_dir().join(Uuid::new_v4().to_string());
    fs::create_dir(&dir).unwrap();
    let open = |name| {
        NativeClient::open(
            dir.join(name).to_str().unwrap().into(),
            "reaction-recovery-test-passphrase".into(),
        )
        .unwrap()
    };
    let owner = open("owner");
    let candidate = open("candidate");
    let observer = open("observer");
    let (actor, target, group, stage) =
        add_fixture_with_observer(&owner, &candidate, Some(&observer));
    for client in [&owner, &observer] {
        let identity = call(client, &json!({"op":"identity"}));
        call(
            client,
            &json!({"op":"profile_put","profile":{"deviceId":identity["identity"],"trustState":"DEVICE_TRUSTED"}}),
        );
    }

    let packet = |t: &Value| json!({"op":"ingest","group":group,"id":t["id"],"seq":t["seq"],"epoch":t["epoch"],"sender":t["committer"],"kind":3,"ciphertext":t["commit"],"rosterTransition":t});
    let add = call(&owner, &stage);
    call(&owner, &packet(&add));
    call(&observer, &packet(&add));
    let source = call(
        &owner,
        &json!({"op":"queue","group":group,"id":Uuid::new_v4().to_string(),"text":"reaction source"}),
    );
    let mut source_packet = source.clone();
    source_packet["op"] = json!("ingest");
    source_packet["sender"] = json!(actor);
    source_packet["seq"] = json!(2);
    call(&owner, &source_packet);
    call(&observer, &source_packet);
    let message_target = json!({"id":source["id"],"sender":actor});
    let pending = call(
        &owner,
        &json!({"op":"edit_queue","group":group,"id":Uuid::new_v4().to_string(),"target":message_target,"text":"recovered edit"}),
    );
    call(
        &owner,
        &json!({"op":"record_device_revocation_intent","actor":actor,"devices":[target]}),
    );
    call(
        &owner,
        &json!({"op":"remember_device_revocations","actor":actor,"devices":[target]}),
    );
    let recovery =
        call(&owner, &json!({"op":"roster_stage_recovery","group":group}))["transition"].clone();
    assert!(
        recovery.is_object(),
        "pending reaction stranded Remove behind an empty control list"
    );
    assert_eq!(recovery["seq"], 3);
    call(
        &observer,
        &json!({"op":"roster_authorize_recovery","transition":recovery}),
    );
    call(&owner, &packet(&recovery));
    call(&observer, &packet(&recovery));
    let out = call(&owner, &json!({"op":"outbox","dispatch":true}));
    let resumed = out["messages"]
        .as_array()
        .unwrap()
        .iter()
        .find(|e| e["id"] == pending["id"])
        .unwrap();
    assert!(resumed["epoch"].as_u64().unwrap() > pending["epoch"].as_u64().unwrap());
    let mut received = resumed.clone();
    received["op"] = json!("ingest");
    received["sender"] = json!(actor);
    received["seq"] = json!(4);
    call(&observer, &received);
    assert_eq!(
        call(&observer, &json!({"op":"timeline","group":group}))["messages"][0]["text"],
        "recovered edit"
    );
    drop(owner);
    drop(observer);
    drop(candidate);
    fs::remove_dir_all(dir).unwrap();
}
