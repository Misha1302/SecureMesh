use base64::{engine::general_purpose::STANDARD as B64, Engine};
use securemesh_crypto::{api::NativeClient, validate_keypackage};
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
    drop(client);

    // Prior releases could persist the same public key under two names.
    let old = rusqlite::Connection::open(&path).unwrap();
    old.pragma_update(None, "key", pass).unwrap();
    old.execute("INSERT INTO pins SELECT 'fixture-other',public_key FROM pins WHERE identity='fixture-owner'",[]).unwrap();
    drop(old);
    let reopened = open();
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
