//! A forward moves one message's text into a different conversation without
//! leaking the source conversation identifier and without letting the forwarder
//! rewrite the body. The reference must survive real MLS encryption, a restart
//! and history transfer of the target conversation.
use securemesh_crypto::api::NativeClient;
use serde_json::{json, Value};
use std::{fs, path::Path};
use uuid::Uuid;

fn open(root: &Path, name: &str) -> NativeClient {
    NativeClient::open(
        root.join(name).to_str().unwrap().into(),
        "forward-test-store-passphrase".into(),
    )
    .unwrap()
}

fn command(client: &NativeClient, request: Value) -> Value {
    serde_json::from_str(&client.execute(request.to_string()).unwrap()).unwrap()
}

/// Adds `joiner` to a group `owner` already holds.
fn add(owner: &NativeClient, joiner: &NativeClient, group: &str) {
    let package = command(joiner, json!({"op":"keypackage"}));
    let welcome = command(
        owner,
        json!({"op":"add","group":group,"keypackage":package["keypackage"]}),
    );
    command(
        joiner,
        json!({"op":"join","group":group,"welcome":welcome["welcome"]}),
    );
}

fn pin_both(a: &NativeClient, ak: &Value, b: &NativeClient, bk: &Value) {
    command(
        a,
        json!({"op":"pin","identity":"bob","public_key":bk["public_key"],"confirmed":true}),
    );
    command(
        b,
        json!({"op":"pin","identity":"alice","public_key":ak["public_key"],"confirmed":true}),
    );
}

#[test]
fn forward_carries_text_and_author_across_conversations() {
    let root = std::env::temp_dir().join(Uuid::new_v4().to_string());
    fs::create_dir(&root).unwrap();
    let alice = open(&root, "alice");
    let bob = open(&root, "bob");
    let ak = command(&alice, json!({"op":"init","identity":"alice"}));
    let bk = command(&bob, json!({"op":"init","identity":"bob"}));
    pin_both(&alice, &ak, &bob, &bk);

    // Source conversation: alice and bob.
    command(&alice, json!({"op":"create","group":"AB"}));
    add(&alice, &bob, "AB");
    let origin_id = Uuid::new_v4().to_string();
    let origin = command(
        &alice,
        json!({"op":"queue","group":"AB","id":origin_id,"text":"shared article"}),
    );
    let seen = command(
        &bob,
        json!({"op":"process","group":"AB","ciphertext":origin["ciphertext"]}),
    );
    assert_eq!(seen["text"], "shared article");
    assert!(seen.get("forwardFrom").is_none());

    // Bob forwards it into a second conversation that alice is not in: forwarding
    // must not require the source group to match the destination group.
    command(&bob, json!({"op":"create","group":"BC"}));
    let carol = open(&root, "carol");
    let ck = command(&carol, json!({"op":"init","identity":"carol"}));
    command(
        &bob,
        json!({"op":"pin","identity":"carol","public_key":ck["public_key"],"confirmed":true}),
    );
    command(
        &carol,
        json!({"op":"pin","identity":"bob","public_key":bk["public_key"],"confirmed":true}),
    );
    add(&bob, &carol, "BC");

    let reference = json!({"id":origin_id,"sender":"alice"});
    let forward_id = Uuid::new_v4().to_string();
    let forward = command(
        &bob,
        json!({"op":"queue","group":"BC","id":forward_id,
               "text":"","forwardFrom":reference}),
    );
    let delivered = command(
        &carol,
        json!({"op":"process","group":"BC","ciphertext":forward["ciphertext"]}),
    );
    assert_eq!(delivered["text"], "shared article");
    assert_eq!(delivered["sender"], "bob");
    assert_eq!(delivered["forwardFrom"], reference);
    // The destination conversation never learns the source conversation.
    assert_eq!(delivered["group"], "BC");

    // The receiver's own timeline keeps the attribution, so the UI can render
    // "forwarded from alice" instead of presenting it as the author's own text.
    let timeline = command(&carol, json!({"op":"timeline","group":"BC"}));
    let row = timeline["messages"]
        .as_array()
        .unwrap()
        .iter()
        .find(|m| m["id"] == forward_id)
        .unwrap();
    assert_eq!(row["forwardFrom"], reference);

    // Attribution survives a restart: it is stored with the message, not only
    // kept in memory for the first render.
    drop(carol);
    let carol = open(&root, "carol");
    let timeline = command(&carol, json!({"op":"timeline","group":"BC"}));
    let row = timeline["messages"]
        .as_array()
        .unwrap()
        .iter()
        .find(|m| m["id"] == forward_id)
        .unwrap();
    assert_eq!(row["forwardFrom"], reference);
    drop((alice, bob, carol));
}

#[test]
fn forward_reference_must_name_a_message_this_device_holds() {
    let root = std::env::temp_dir().join(Uuid::new_v4().to_string());
    fs::create_dir(&root).unwrap();
    let alice = open(&root, "alice");
    let bob = open(&root, "bob");
    let ak = command(&alice, json!({"op":"init","identity":"alice"}));
    let bk = command(&bob, json!({"op":"init","identity":"bob"}));
    pin_both(&alice, &ak, &bob, &bk);
    command(&alice, json!({"op":"create","group":"AB"}));
    add(&alice, &bob, "AB");

    // An invented id must not be accepted: otherwise a forward could claim any
    // attribution the forwarder likes.
    let invented = json!({"op":"queue","group":"AB","id":Uuid::new_v4().to_string(),
                          "text":"forged-but-ignored","forwardFrom":{"id":Uuid::new_v4().to_string(),"sender":"alice"}});
    assert!(
        bob.execute(invented.to_string()).is_err(),
        "forward must point at a message present on this device"
    );

    // A real id with the wrong author is equally forged.
    let origin_id = Uuid::new_v4().to_string();
    let origin = command(
        &alice,
        json!({"op":"queue","group":"AB","id":origin_id,"text":"real"}),
    );
    command(
        &bob,
        json!({"op":"process","group":"AB","ciphertext":origin["ciphertext"]}),
    );
    let wrong_author = json!({"op":"queue","group":"AB","id":Uuid::new_v4().to_string(),
                              "text":"","forwardFrom":{"id":origin_id,"sender":"bob"}});
    assert!(
        bob.execute(wrong_author.to_string()).is_err(),
        "forward must keep the original author"
    );

    // A malformed reference is rejected rather than silently dropped.
    let malformed = json!({"op":"queue","group":"AB","id":Uuid::new_v4().to_string(),
                           "text":"","forwardFrom":{"id":"not-a-uuid","sender":"alice"}});
    assert!(bob.execute(malformed.to_string()).is_err());

    // The genuine reference is accepted.
    let genuine = command(
        &bob,
        json!({"op":"queue","group":"AB","id":Uuid::new_v4().to_string(),
               "text":"","forwardFrom":{"id":origin_id,"sender":"alice"}}),
    );
    assert!(genuine["ciphertext"].is_string());
    drop((alice, bob));
}

/// A rejected forward must not consume the draft or leave a half-written row.
#[test]
fn rejected_forward_leaves_the_conversation_unchanged() {
    let root = std::env::temp_dir().join(Uuid::new_v4().to_string());
    fs::create_dir(&root).unwrap();
    let alice = open(&root, "alice");
    let bob = open(&root, "bob");
    let ak = command(&alice, json!({"op":"init","identity":"alice"}));
    let bk = command(&bob, json!({"op":"init","identity":"bob"}));
    pin_both(&alice, &ak, &bob, &bk);
    command(&alice, json!({"op":"create","group":"AB"}));
    add(&alice, &bob, "AB");
    assert!(bob
        .execute(
            json!({"op":"queue","group":"AB","id":Uuid::new_v4().to_string(),
                   "text":"forged-but-ignored","forwardFrom":{"id":Uuid::new_v4().to_string(),"sender":"alice"}})
            .to_string()
        )
        .is_err());
    let timeline = command(&bob, json!({"op":"timeline","group":"AB"}));
    assert!(timeline["messages"].as_array().unwrap().is_empty());
    assert_eq!(
        command(&bob, json!({"op":"draft_get","group":"AB"})),
        json!({"text":""})
    );
    drop((alice, bob));
}
