//! Four actual SQLCipher/native stores, existing MLS and Nearby signatures.
//! No radio/platform adapter is claimed: contacts are sequential API transfers.
use base64::{engine::general_purpose::STANDARD as B64, Engine};
use securemesh_crypto::api::NativeClient;
use serde_json::{json, Value};
use std::{fs, path::Path};
use uuid::Uuid;

fn command(client: &NativeClient, request: Value) -> Value {
    serde_json::from_str(&client.execute(request.to_string()).unwrap()).unwrap()
}
fn rejects(client: &NativeClient, request: Value) {
    assert!(client.execute(request.to_string()).is_err());
}
fn open(root: &Path, name: &str) -> NativeClient {
    NativeClient::open(
        root.join(name).display().to_string(),
        "custody-synthetic-passphrase".into(),
    )
    .unwrap()
}
fn initialize(client: &NativeClient) -> Value {
    let identity = command(
        client,
        json!({"op":"init","identity":Uuid::new_v4().to_string()}),
    );
    command(
        client,
        json!({"op":"profile_put","profile":{"deviceId":identity["identity"],"trustState":"DEVICE_TRUSTED"}}),
    );
    identity
}
fn accept(client: &NativeClient, packet: &Value) -> Value {
    command(
        client,
        json!({"op":"relay_custody_accept","packet":packet,"ttlSeconds":60}),
    )
}
fn forward(client: &NativeClient, id: &Value) -> Value {
    command(client, json!({"op":"relay_custody_forward","id":id}))["packet"].clone()
}

#[test]
fn relay_custody_nonmembers_reopen_and_only_endpoint_receipt_confirms_delivery() {
    let root = std::env::temp_dir().join(Uuid::new_v4().to_string());
    fs::create_dir(&root).unwrap();
    let a = open(&root, "a");
    let b = open(&root, "b");
    let c = open(&root, "c");
    let d = open(&root, "d");
    let ai = initialize(&a);
    let bi = initialize(&b);
    initialize(&c);
    initialize(&d);
    let gid = Uuid::new_v4().to_string();
    for (own, own_id, peer) in [(&a, &ai, &bi), (&b, &bi, &ai)] {
        command(
            own,
            json!({"op":"pin","identity":peer["identity"],"public_key":peer["public_key"],"confirmed":true}),
        );
        command(
            own,
            json!({"op":"profile_put","profile":{"deviceId":own_id["identity"],"trustState":"DEVICE_TRUSTED","verifiedChats":{&gid:{"device":peer["identity"],"key":peer["public_key"]}}}}),
        );
        command(
            own,
            json!({"op":"observe_message_blocks","conversations":[{"id":gid,"mode":"E2EE_PRIVATE","peerDevice":peer["identity"],"peerKey":peer["public_key"],"messageBlock":{"revision":0,"blocked":false}}]}),
        );
    }
    command(&a, json!({"op":"create","group":gid}));
    let kp = command(&b, json!({"op":"keypackage"}));
    let welcome = command(
        &a,
        json!({"op":"add","group":gid,"keypackage":kp["keypackage"]}),
    );
    command(
        &b,
        json!({"op":"join","group":gid,"welcome":welcome["welcome"]}),
    );
    let source = command(
        &a,
        json!({"op":"queue","group":gid,"id":Uuid::new_v4().to_string(),"text":"private custody sentinel"}),
    );
    let hello = command(&b, json!({"op":"nearby_hello","group":gid}));
    let request = command(
        &a,
        json!({"op":"nearby_request_wire","group":gid,"id":source["id"],"hello":hello["hello"]}),
    );
    let response = command(
        &b,
        json!({"op":"nearby_respond_wire","group":gid,"request":request["request"]}),
    );
    let sealed = command(
        &a,
        json!({"op":"nearby_verify_wire","group":gid,"response":response["response"]}),
    )["wire"]
        .clone();
    for relay in [&c, &d] {
        rejects(
            relay,
            json!({"op":"relay_custody_accept","packet":sealed,"ttlSeconds":60}),
        );
        command(relay, json!({"op":"relay_custody_config","enabled":true}));
        rejects(
            relay,
            json!({"op":"process","group":gid,"ciphertext":source["ciphertext"]}),
        );
    }
    let custody = accept(&c, &sealed);
    assert_eq!(custody["custody"], true);
    assert!(custody.get("deviceReceipt").is_none());
    drop(c);
    let c = open(&root, "c");
    let packet = forward(&c, &custody["id"]);
    assert_eq!(packet, sealed);
    let next = accept(&d, &packet);
    drop(d);
    let d = open(&root, "d");
    assert_eq!(accept(&d, &packet)["duplicate"], true);
    // Relay acknowledgements and opaque queue IDs confer no delivery authority.
    rejects(
        &a,
        json!({"op":"direct_receipt_verify","group":gid,"deviceReceipt":custody["id"]}),
    );
    assert_ne!(
        command(&a, json!({"op":"timeline","group":gid}))["messages"][0]["status"],
        "device_confirmed"
    );
    let packet = forward(&d, &next["id"]);
    assert_eq!(packet, sealed);
    let mut tampered = B64.decode(packet.as_str().unwrap()).unwrap();
    *tampered.last_mut().unwrap() ^= 1;
    rejects(
        &b,
        json!({"op":"nearby_receive_wire","group":gid,"wire":B64.encode(tampered)}),
    );
    let result = command(
        &b,
        json!({"op":"nearby_receive_wire","group":gid,"wire":packet}),
    );
    assert_eq!(result["received"], true);
    let receipt = result["deviceReceipt"].clone();
    // Alternate custody path: B -> C -> D -> A, not reverse D -> C.
    let back = accept(&c, &receipt);
    let hop = accept(&d, &forward(&c, &back["id"]));
    let arrived = forward(&d, &hop["id"]);
    assert_eq!(arrived, receipt);
    let mut forged = B64.decode(arrived.as_str().unwrap()).unwrap();
    *forged.last_mut().unwrap() ^= 1;
    rejects(
        &a,
        json!({"op":"direct_receipt_verify","group":gid,"deviceReceipt":B64.encode(forged)}),
    );
    assert_eq!(
        command(
            &a,
            json!({"op":"direct_receipt_verify","group":gid,"deviceReceipt":arrived})
        )["accepted"],
        true
    );
    assert_eq!(
        command(&a, json!({"op":"timeline","group":gid}))["messages"][0]["status"],
        "device_confirmed"
    );
    drop(a);
    let a = open(&root, "a");
    assert_eq!(
        command(
            &a,
            json!({"op":"direct_receipt_verify","group":gid,"deviceReceipt":receipt})
        )["alreadyConfirmed"],
        true
    );
    assert_eq!(
        command(&b, json!({"op":"timeline","group":gid}))["messages"]
            .as_array()
            .unwrap()
            .len(),
        1
    );
    assert_eq!(command(&b, json!({"op":"cursor","group":gid}))["seq"], 0);
    assert_eq!(
        command(&a, json!({"op":"outbox"}))["messages"],
        json!([source])
    );
    command(&d, json!({"op":"relay_custody_config","enabled":false}));
    rejects(&d, json!({"op":"relay_custody_forward","id":next["id"]}));
    command(&d, json!({"op":"relay_custody_config","enabled":true}));
    rejects(&d, json!({"op":"relay_custody_forward","id":next["id"]}));
    command(&d, json!({"op":"relay_custody_forget","id":next["id"]}));
    rejects(
        &d,
        json!({"op":"relay_custody_accept","packet":sealed,"ttlSeconds":60}),
    );
    drop((a, b, c, d));
    for name in ["c", "d"] {
        let bytes = fs::read(root.join(name)).unwrap();
        assert!(!bytes
            .windows(b"private custody sentinel".len())
            .any(|w| w == b"private custody sentinel"));
    }
    fs::remove_dir_all(root).unwrap();
}
