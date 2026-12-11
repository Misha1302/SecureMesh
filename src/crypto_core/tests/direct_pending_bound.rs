//! Real MLS generations and encrypted SQLCipher profiles. No relay/radio claim.
use securemesh_crypto::api::NativeClient;
use serde_json::{json, Value};
use std::{fs, path::Path};
use uuid::Uuid;

const PASSWORD: &str = "disposable-direct-backpressure-passphrase";
#[track_caller]
fn command(client: &NativeClient, request: Value) -> Value {
    let result = client
        .execute(request.to_string())
        .unwrap_or_else(|error| panic!("{} rejected: {error}", request["op"]));
    serde_json::from_str(&result).unwrap()
}
fn open(root: &Path, name: &str) -> NativeClient {
    NativeClient::open(root.join(name).display().to_string(), PASSWORD.into()).unwrap()
}
fn counts(root: &Path) -> (i64, i64) {
    let db = rusqlite::Connection::open(root.join("bob")).unwrap();
    db.pragma_update(None, "key", PASSWORD).unwrap();
    db.query_row(
        "SELECT (SELECT count(*) FROM direct_pending),(SELECT count(*) FROM incoming)",
        [],
        |row| Ok((row.get(0)?, row.get(1)?)),
    )
    .unwrap()
}
fn rejected_backpressure(client: &NativeClient, request: Value) {
    let error = client.execute(request.to_string()).unwrap_err().to_string();
    // NativeClient deliberately exposes a stable generic error, not SQL/crypto details.
    assert_eq!(error, "CRYPTO_OR_STORE_REJECTED");
}
fn wire(a: &NativeClient, b: &NativeClient, group: &str, id: &Value) -> Value {
    let hello = command(b, json!({"op":"nearby_hello","group":group}));
    let request = command(
        a,
        json!({"op":"nearby_request_wire","group":group,"id":id,"hello":hello["hello"]}),
    );
    let response = command(
        b,
        json!({"op":"nearby_respond_wire","group":group,"request":request["request"]}),
    );
    command(
        a,
        json!({"op":"nearby_verify_wire","group":group,"response":response["response"]}),
    )["wire"]
        .clone()
}
fn receive(group: &str, packet: Value) -> Value {
    json!({"op":"nearby_receive_wire","group":group,"wire":packet})
}

fn pair(
    root: &Path,
    name: &str,
    b: &NativeClient,
    bi: &Value,
    verified: &mut serde_json::Map<String, Value>,
) -> (NativeClient, String, Value) {
    let a = open(root, name);
    let ai = command(
        &a,
        json!({"op":"init","identity":Uuid::new_v4().to_string()}),
    );
    let group = Uuid::new_v4().to_string();
    for (own, own_id, peer) in [(&a, &ai, bi), (b, bi, &ai)] {
        command(
            own,
            json!({"op":"pin","identity":peer["identity"],"public_key":peer["public_key"],"confirmed":true}),
        );
        let contact = json!({"device":peer["identity"],"key":peer["public_key"]});
        let chats = if own_id == bi {
            verified.insert(group.clone(), contact);
            Value::Object(verified.clone())
        } else {
            json!({&group:contact})
        };
        command(
            own,
            json!({"op":"profile_put","profile":{"deviceId":own_id["identity"],"trustState":"DEVICE_TRUSTED","verifiedChats":chats}}),
        );
        command(
            own,
            json!({"op":"observe_message_blocks","conversations":[{"id":group,"mode":"E2EE_PRIVATE","peerDevice":peer["identity"],"peerKey":peer["public_key"],"messageBlock":{"revision":0,"blocked":false}}]}),
        );
    }
    command(&a, json!({"op":"create","group":group}));
    let kp = command(&b, json!({"op":"keypackage"}));
    let welcome = command(
        &a,
        json!({"op":"add","group":group,"keypackage":kp["keypackage"]}),
    );
    command(
        &b,
        json!({"op":"join","group":group,"welcome":welcome["welcome"]}),
    );
    (a, group, ai)
}

#[test]
fn full_direct_backlog_preserves_duplicate_ack_and_rejected_generation_across_restart() {
    let root = std::env::temp_dir().join(Uuid::new_v4().to_string());
    fs::create_dir(&root).unwrap();
    let b = open(&root, "bob");
    let bi = command(
        &b,
        json!({"op":"init","identity":Uuid::new_v4().to_string()}),
    );
    let mut verified = serde_json::Map::new();
    // Four messages from each of64 genuine senders stay inside the existing
    // five-generation per-chat dispatch window, without fabricated server ACKs.
    // This exercises the receiver's global, multi-conversation cap.
    let pairs: Vec<_> = (0..64)
        .map(|i| pair(&root, &format!("sender{i}"), &b, &bi, &mut verified))
        .collect();
    let mut first = None;
    for ordinal in 0..256 {
        let (a, group, _) = &pairs[ordinal % pairs.len()];
        let source = command(
            &a,
            json!({"op":"queue","group":group,"id":Uuid::new_v4().to_string(),"text":format!("offline text {ordinal}")}),
        );
        let committed = command(&b, receive(&group, wire(&a, &b, &group, &source["id"])));
        assert_eq!(committed["received"], true);
        if first.is_none() {
            first = Some((source, committed["deviceReceipt"].clone()));
        }
    }
    assert_eq!(counts(&root), (256, 256));
    let (a, group, ai) = &pairs[0];
    let overflow = command(
        &a,
        json!({"op":"queue","group":group,"id":Uuid::new_v4().to_string(),"text":"retry this exact MLS generation after reconciliation"}),
    );
    rejected_backpressure(&b, receive(&group, wire(&a, &b, &group, &overflow["id"])));
    assert_eq!(counts(&root), (256, 256));
    assert!(command(&a, json!({"op":"outbox"}))["messages"]
        .as_array()
        .unwrap()
        .iter()
        .any(|message| message == &overflow));
    assert_eq!(command(&b, json!({"op":"cursor","group":group}))["seq"], 0);
    drop(b);
    let b = open(&root, "bob");
    rejected_backpressure(&b, receive(&group, wire(&a, &b, &group, &overflow["id"])));
    let (first, original_receipt) = first.unwrap();
    let duplicate = command(&b, receive(&group, wire(&a, &b, &group, &first["id"])));
    assert_eq!(duplicate["duplicate"], true);
    assert_eq!(duplicate["deviceReceipt"], original_receipt);
    assert_eq!(
        command(
            &a,
            json!({"op":"direct_receipt_verify","group":group,"deviceReceipt":duplicate["deviceReceipt"]})
        )["accepted"],
        true
    );
    assert_eq!(counts(&root), (256, 256));
    let mut journal = first.clone();
    journal["op"] = json!("ingest");
    journal["sender"] = ai["identity"].clone();
    journal["seq"] = json!(1);
    assert_eq!(command(&b, journal)["event"]["duplicate"], true);
    assert_eq!(counts(&root), (255, 256));
    assert_eq!(
        command(&b, receive(&group, wire(&a, &b, &group, &overflow["id"])))["received"],
        true
    );
    assert_eq!(counts(&root), (256, 257));
    assert_eq!(
        command(&b, receive(&group, wire(&a, &b, &group, &overflow["id"])))["duplicate"],
        true
    );
    assert_eq!(counts(&root), (256, 257));
    assert_eq!(command(&b, json!({"op":"cursor","group":group}))["seq"], 1);
    let db = rusqlite::Connection::open(root.join("bob")).unwrap();
    db.pragma_update(None, "key", PASSWORD).unwrap();
    let text: String = db
        .query_row(
            "SELECT json_extract(event,'$.text') FROM incoming WHERE id=?",
            [overflow["id"].as_str().unwrap()],
            |row| row.get(0),
        )
        .unwrap();
    assert_eq!(text, "retry this exact MLS generation after reconciliation");
    drop(db);
    drop(pairs);
    drop(b);
    fs::remove_dir_all(root).unwrap();
}
