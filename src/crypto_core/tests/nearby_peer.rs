use base64::{engine::general_purpose::STANDARD, Engine};
use securemesh_crypto::api::NativeClient;
use serde_json::{json, Value};
use std::fs;
use uuid::Uuid;

fn cmd(client: &NativeClient, request: Value) -> Value {
    serde_json::from_str(&client.execute(request.to_string()).unwrap()).unwrap()
}

fn rejected(client: &NativeClient, request: &Value) {
    assert!(client.execute(request.to_string()).is_err());
}

#[test]
fn live_peer_signs_only_current_one_time_challenge_in_selected_group() {
    let dir = std::env::temp_dir().join(Uuid::new_v4().to_string());
    fs::create_dir(&dir).unwrap();
    let open = |name| {
        NativeClient::open(
            dir.join(name).display().to_string(),
            "nearby-disposable-passphrase".into(),
        )
        .unwrap()
    };
    let alice = open("alice");
    let bob = open("bob");
    let a = cmd(&alice, json!({"op":"init","identity":"alice"}));
    let b = cmd(&bob, json!({"op":"init","identity":"bob"}));
    for (client, remote) in [(&alice, &b), (&bob, &a)] {
        cmd(
            client,
            json!({"op":"pin","identity":remote["identity"],"public_key":remote["public_key"],"confirmed":true}),
        );
    }
    for gid in ["first", "second"] {
        cmd(&alice, json!({"op":"create","group":gid}));
        rejected(&alice, &json!({"op":"nearby_hello","group":gid}));
        let kp = cmd(&bob, json!({"op":"keypackage"}));
        let welcome = cmd(
            &alice,
            json!({"op":"add","group":gid,"keypackage":kp["keypackage"]}),
        );
        cmd(
            &bob,
            json!({"op":"join","group":gid,"welcome":welcome["welcome"]}),
        );
    }

    for (client, local, remote) in [(&alice, &a, &b), (&bob, &b, &a)] {
        let hello = json!({"op":"nearby_hello","group":"first"});
        rejected(client, &hello);
        let contact = json!({"device":remote["identity"],"key":remote["public_key"]});
        let mut profile = json!({"deviceId":local["identity"],"trustState":"DEVICE_TRUSTED","verifiedChats":{"first":contact,"second":contact}});
        profile["verifiedChats"]["first"]["key"] = local["public_key"].clone();
        cmd(client, json!({"op":"profile_put","profile":profile}));
        rejected(client, &hello);
        profile["verifiedChats"]["first"] = contact;
        cmd(client, json!({"op":"profile_put","profile":profile}));
    }
    let hello_cmd = json!({"op":"nearby_hello","group":"first"});
    let request = |group, hello: &Value| {
        cmd(
            &alice,
            json!({"op":"nearby_request","group":group,"hello":hello["hello"]}),
        )
    };
    let respond = |request: &Value| json!({"op":"nearby_respond","group":"first","request":request["request"]});
    let verify = |response: &Value| json!({"op":"nearby_verify","group":"first","response":response["response"]});
    let hello = cmd(&bob, hello_cmd.clone());
    let wrong = request("second", &hello);
    rejected(&bob, &respond(&wrong));

    let old = request("first", &hello);
    let next = cmd(&bob, hello_cmd.clone());
    assert_ne!(hello, next);
    rejected(&bob, &respond(&old));
    let valid = request("first", &next);
    let mut corrupted = STANDARD.decode(valid["request"].as_str().unwrap()).unwrap();
    assert_eq!(corrupted.len(), 96);
    corrupted[0] ^= 1;
    rejected(
        &bob,
        &respond(&json!({"request":STANDARD.encode(corrupted)})),
    );
    rejected(&bob, &respond(&json!({"request":"AA=="})));
    rejected(&alice, &respond(&valid));
    let response = cmd(&bob, respond(&valid));
    rejected(&bob, &respond(&valid));
    let mut signature = STANDARD
        .decode(response["response"].as_str().unwrap())
        .unwrap();
    assert_eq!(signature.len(), 64);
    signature[0] ^= 1;
    rejected(
        &alice,
        &verify(&json!({"response":STANDARD.encode(signature)})),
    );
    assert_eq!(cmd(&alice, verify(&response)), json!({"verified":true}));
    rejected(&alice, &verify(&response));

    for (client, field, value, responder) in [
        (&bob, "trustState", json!("DEVICE_PENDING_TRUST"), true),
        (&alice, "trustState", json!("DEVICE_REVOKED"), false),
        (&bob, "securityProfile", json!("high"), true),
        (&alice, "securityProfile", json!("maximum"), false),
        (&bob, "securityProfile", Value::Null, true),
        (&bob, "requiresEnrollment", json!(true), true),
        (&alice, "requiresEnrollment", json!(true), false),
    ] {
        let hello = cmd(&bob, hello_cmd.clone());
        let next = respond(&request("first", &hello));
        let finish = if responder {
            next
        } else {
            verify(&cmd(&bob, next))
        };
        let saved = cmd(client, json!({"op":"profile"}));
        let mut restricted = saved.clone();
        restricted[field] = value;
        cmd(client, json!({"op":"profile_put","profile":restricted}));
        rejected(client, &finish);
        rejected(client, &hello_cmd);
        rejected(
            client,
            &json!({"op":"nearby_request","group":"first","hello":hello["hello"]}),
        );
        cmd(client, json!({"op":"profile_put","profile":saved}));
        rejected(client, &finish);
    }

    // A verified discovery alone cannot select a text. Bind selection before
    // sending the challenge and release exactly the persisted MLS envelope.
    let id = Uuid::new_v4().to_string();
    let queued = cmd(
        &alice,
        json!({"op":"queue","group":"first","id":id,"text":"offline"}),
    );
    let prepare = |id: &str| {
        let hello = cmd(&bob, hello_cmd.clone());
        json!({"op":"nearby_request_text","group":"first","id":id,"hello":hello["hello"]})
    };
    rejected(&alice, &prepare(&id)); // No confirmed server state in a legacy profile.
    let row = |peer: &Value, message_block: Value| {
        json!({"id":"first","mode":"E2EE_PRIVATE","peerDevice":peer["identity"],
            "peerKey":peer["public_key"],"messageBlock":message_block})
    };
    let observe = |client: &NativeClient, row: Value| {
        cmd(
            client,
            json!({"op":"observe_message_blocks","conversations":[row]}),
        );
    };
    let snapshot =
        |peer: &Value, revision, blocked| row(peer, json!({"revision":revision,"blocked":blocked}));
    let mut legacy_row = row(&b, Value::Null);
    legacy_row.as_object_mut().unwrap().remove("messageBlock");
    observe(&alice, legacy_row.clone());
    observe(&alice, row(&b, json!({"revision":"0","blocked":false})));
    let mut wrong_peer = b.clone();
    wrong_peer["public_key"] = a["public_key"].clone();
    observe(&alice, snapshot(&wrong_peer, 10, false));
    rejected(&alice, &prepare(&id));
    observe(&alice, snapshot(&b, 0, false));
    observe(&bob, snapshot(&a, 0, false));
    rejected(&alice, &prepare("absent"));
    let exchange = |id: &str| {
        let challenge = cmd(&alice, prepare(id));
        assert_eq!(
            STANDARD
                .decode(challenge["request"].as_str().unwrap())
                .unwrap()
                .len(),
            96
        );
        rejected(&bob, &respond(&challenge));
        let answer = cmd(
            &bob,
            json!({"op":"nearby_respond_text","group":"first","request":challenge["request"]}),
        );
        json!({"op":"nearby_verify_text","group":"first","response":answer["response"]})
    };
    let interrupted = exchange(&id);
    observe(&alice, snapshot(&b, 1, true));
    observe(&alice, snapshot(&b, 0, false)); // An older concurrent response arrives last.
    observe(&alice, legacy_row);
    observe(&alice, row(&b, json!({"revision":2,"blocked":"false"})));
    observe(&alice, snapshot(&b, 1, false)); // Conflicting claim cannot clear a block.
    rejected(&alice, &interrupted);
    rejected(&alice, &prepare(&id));
    let reopened = open("alice");
    rejected(&reopened, &prepare(&id));
    drop(reopened);
    observe(&alice, snapshot(&b, 2, false));
    observe(&bob, snapshot(&a, 2, false));
    rejected(&alice, &interrupted);
    let receive = |handoff: &Value| {
        json!({"op":"nearby_receive_text","group":"first",
            "envelope":handoff["envelope"],"proof":handoff["proof"]})
    };
    let ordinary = request("first", &cmd(&bob, hello_cmd.clone()));
    let answer = cmd(&bob, respond(&ordinary));
    rejected(
        &alice,
        &json!({"op":"nearby_verify_text","group":"first","response":answer["response"]}),
    );
    let finish = exchange(&id);
    observe(&alice, snapshot(&b, 2, false)); // Unchanged refresh preserves this attempt.
    observe(&bob, snapshot(&a, 2, false));
    let handoff = cmd(&alice, finish.clone());
    assert_eq!(handoff["envelope"], queued);
    rejected(&alice, &finish);
    let second_id = Uuid::new_v4().to_string();
    let second = cmd(
        &alice,
        json!({"op":"queue","group":"first","id":second_id,"text":"second"}),
    );
    let mut mismatch = receive(&handoff);
    mismatch["envelope"]["id"] = json!(Uuid::new_v4().to_string());
    rejected(&bob, &mismatch);
    mismatch["envelope"] = second.clone();
    // Both envelopes are valid MLS text from Alice in this epoch. Only the
    // selected one carries her signature for Bob's current challenge.
    rejected(&bob, &mismatch);
    let mut unsigned = receive(&handoff);
    unsigned.as_object_mut().unwrap().remove("proof");
    rejected(&bob, &unsigned);
    assert_eq!(cmd(&bob, receive(&handoff)), json!({"received":true}));
    rejected(&bob, &receive(&handoff));
    let cursor = json!({"op":"cursor","group":"first"});
    assert_eq!(cmd(&bob, cursor.clone())["seq"], 0);
    let replay = exchange(&id);
    let fresh_handoff = cmd(&alice, replay);
    rejected(&bob, &receive(&handoff));
    assert_eq!(
        cmd(&bob, receive(&fresh_handoff)),
        json!({"duplicate":true})
    );
    let mut journal = queued.clone();
    journal["op"] = json!("ingest");
    journal["sender"] = json!("alice");
    journal["seq"] = json!(1);
    let mut conflict = journal.clone();
    conflict["sender"] = json!("another");
    rejected(&bob, &conflict);
    assert_eq!(cmd(&bob, cursor.clone())["seq"], 0);
    // A reopened SQLCipher handle can reconcile without the radio session or the consumed MLS key.
    let reopened = open("bob");
    assert_eq!(cmd(&reopened, journal.clone())["event"]["duplicate"], true);
    drop(reopened);
    assert_eq!(cmd(&bob, journal)["duplicate"], true);
    assert_eq!(cmd(&bob, cursor)["seq"], 1);
    let replay = exchange(&id);
    assert_eq!(
        cmd(&bob, receive(&cmd(&alice, replay))),
        json!({"duplicate":true})
    );
    assert_eq!(
        cmd(&bob, json!({"op":"history","group":"first"}))["events"]
            .as_array()
            .unwrap()
            .len(),
        1
    );
    let finish = exchange(&id);
    cmd(
        &alice,
        json!({"op":"saved","group":"first","id":id,"seq":1}),
    );
    rejected(&alice, &finish);
    rejected(&alice, &prepare(&id));

    // The opposite arrival order also consumes MLS only once.
    let proof = exchange(&second_id);
    let handoff = cmd(&alice, proof);
    let envelope = handoff["envelope"].clone();
    assert_eq!(envelope, second);
    let mut server_first = second;
    server_first["op"] = json!("ingest");
    server_first["sender"] = json!("alice");
    server_first["seq"] = json!(2);
    assert_eq!(cmd(&bob, server_first)["event"]["text"], "second");
    assert_eq!(cmd(&bob, receive(&handoff)), json!({"duplicate":true}));
    cmd(
        &alice,
        json!({"op":"saved","group":"first","id":second_id,"seq":2}),
    );

    let ingest = |client: &NativeClient, packet: &Value, seq| {
        let mut frame = packet.clone();
        frame["op"] = json!("ingest");
        frame["sender"] = json!("alice");
        frame["seq"] = json!(seq);
        cmd(client, frame)
    };
    ingest(&alice, &queued, 1);
    ingest(&alice, &envelope, 2);
    let id = Uuid::new_v4().to_string();
    let original = cmd(
        &alice,
        json!({"op":"queue","group":"first","id":id,"text":"before key update"}),
    );
    let proof = exchange(&id);
    let handoff = cmd(&alice, proof);
    assert_eq!(handoff["envelope"], original);
    cmd(&bob, receive(&handoff));
    let other_id = Uuid::new_v4().to_string();
    cmd(
        &alice,
        json!({"op":"queue","group":"first","id":other_id,"text":"also offline"}),
    );
    let proof = exchange(&other_id);
    cmd(&bob, receive(&cmd(&alice, proof)));
    let update_id = Uuid::new_v4().to_string();
    let update = cmd(
        &alice,
        json!({"op":"stage_rekey","group":"first","id":update_id}),
    );
    ingest(&alice, &update, 3);
    ingest(&bob, &update, 3);
    let mut stale = original.clone();
    stale["op"] = json!("ingest");
    stale["sender"] = json!("alice");
    stale["seq"] = json!(4);
    rejected(&bob, &stale);
    let batch = cmd(&alice, json!({"op":"outbox","dispatch":true}));
    let refreshed = batch["messages"][0].clone();
    let other = &batch["messages"][1];
    assert_eq!(other["id"], other_id);
    assert_eq!(refreshed["id"], id);
    assert_ne!(refreshed["ciphertext"], original["ciphertext"]);
    let mut conflict = other.clone();
    conflict["id"] = json!(id);
    conflict["op"] = json!("ingest");
    conflict["sender"] = json!("alice");
    conflict["seq"] = json!(4);
    rejected(&bob, &conflict);
    assert_eq!(cmd(&bob, json!({"op":"cursor","group":"first"}))["seq"], 3);
    let proof = exchange(&other_id);
    let handoff = cmd(&alice, proof);
    assert_eq!(&handoff["envelope"], other);
    assert_eq!(cmd(&bob, receive(&handoff)), json!({"duplicate":true}));
    assert_eq!(ingest(&bob, &refreshed, 4)["event"]["duplicate"], true);
    assert_eq!(
        cmd(&bob, json!({"op":"history","group":"first"}))["events"]
            .as_array()
            .unwrap()
            .len(),
        4
    );
    ingest(&alice, &refreshed, 4);
    assert_eq!(ingest(&bob, other, 5)["event"]["duplicate"], true);
    ingest(&alice, other, 5);

    let wire_id = Uuid::new_v4().to_string();
    let wire_text = "Private text sent through the opaque adapter";
    let wire_envelope = cmd(
        &alice,
        json!({"op":"queue","group":"first","id":wire_id,"text":wire_text}),
    );
    let wire_exchange = |id: &str| {
        let hello = cmd(&bob, hello_cmd.clone());
        let challenge = cmd(
            &alice,
            json!({"op":"nearby_request_wire","group":"first","id":id,"hello":hello["hello"]}),
        );
        rejected(
            &bob,
            &json!({"op":"nearby_respond_text","group":"first","request":challenge["request"]}),
        );
        let response = cmd(
            &bob,
            json!({"op":"nearby_respond_wire","group":"first","request":challenge["request"]}),
        );
        rejected(
            &alice,
            &json!({"op":"nearby_verify_text","group":"first","response":response["response"]}),
        );
        json!({"op":"nearby_verify_wire","group":"first","response":response["response"]})
    };
    let wire_receive =
        |wire: &Value| json!({"op":"nearby_receive_wire","group":"first","wire":wire["wire"]});
    let finish = wire_exchange(&wire_id);
    let sealed = cmd(&alice, finish.clone());
    rejected(&alice, &finish);
    assert_eq!(sealed.as_object().unwrap().len(), 1);
    let raw = STANDARD.decode(sealed["wire"].as_str().unwrap()).unwrap();
    assert_eq!(raw[0], 1);
    assert!([512, 1024, 2048, 4096].contains(&raw.len()));
    for metadata in [
        wire_id.as_str(),
        wire_text,
        "first",
        wire_envelope["ciphertext"].as_str().unwrap(),
    ] {
        assert!(!raw
            .windows(metadata.len())
            .any(|window| window == metadata.as_bytes()));
    }
    let mut corrupted = raw.clone();
    *corrupted.last_mut().unwrap() ^= 1;
    rejected(
        &bob,
        &wire_receive(&json!({"wire":STANDARD.encode(corrupted)})),
    );
    rejected(
        &bob,
        &wire_receive(&json!({"wire":STANDARD.encode(vec![0;4097])})),
    );
    rejected(
        &bob,
        &json!({"op":"nearby_receive_text","group":"first","envelope":wire_envelope,"proof":handoff["proof"]}),
    );
    let fresh = cmd(&alice, wire_exchange(&wire_id));
    assert_ne!(sealed, fresh);
    rejected(&bob, &wire_receive(&sealed));
    assert_eq!(cmd(&bob, wire_receive(&fresh)), json!({"received":true}));
    rejected(&bob, &wire_receive(&fresh));
    assert_eq!(
        cmd(&bob, json!({"op":"history","group":"first"}))["events"]
            .as_array()
            .unwrap()
            .last()
            .unwrap()["text"],
        wire_text
    );
    ingest(&alice, &wire_envelope, 6);
    assert_eq!(ingest(&bob, &wire_envelope, 6)["event"]["duplicate"], true);
    let large_id = Uuid::new_v4().to_string();
    let large = cmd(
        &alice,
        json!({"op":"queue","group":"first","id":large_id,"text":"🙂".repeat(3000)}),
    );
    rejected(&alice, &wire_exchange(&large_id));
    assert_eq!(
        cmd(&alice, json!({"op":"outbox"}))["messages"],
        json!([large])
    );
    ingest(&alice, &large, 7);

    let pending = request("first", &cmd(&bob, hello_cmd.clone()));
    cmd(&bob, json!({"op":"lock"}));
    rejected(&bob, &respond(&pending));
    drop(bob);
    let bob = open("bob");
    rejected(&bob, &respond(&pending));
    let pending = request("first", &cmd(&bob, hello_cmd.clone()));
    cmd(&bob, json!({"op":"nearby_cancel"}));
    rejected(&bob, &respond(&pending));
    let pending = request("first", &cmd(&bob, hello_cmd));
    let answer = cmd(&bob, respond(&pending));
    cmd(
        &alice,
        json!({"op":"remove","group":"first","identity":"bob"}),
    );
    rejected(&alice, &verify(&answer));
    rejected(
        &alice,
        &json!({"op":"sign","payload":STANDARD.encode(b"SecureMesh/nearby-peer/v1\0opaque")}),
    );
    let hello = cmd(&bob, json!({"op":"nearby_hello","group":"second"}));
    let proof = request("second", &hello);
    let response = cmd(
        &bob,
        json!({"op":"nearby_respond","group":"second","request":proof["request"]}),
    );
    let finish = json!({"op":"nearby_verify","group":"second","response":response["response"]});
    let id = Uuid::new_v4().to_string();
    let update = cmd(&alice, json!({"op":"stage_rekey","group":"second","id":id}));
    rejected(&alice, &finish);
    let merged = cmd(
        &alice,
        json!({"op":"commit_saved","group":"second","id":id,"seq":1}),
    );
    assert!(merged["epoch"].as_u64().unwrap() > update["epoch"].as_u64().unwrap());
    rejected(&alice, &finish);
    for client in [&alice, &bob] {
        assert_eq!(cmd(client, json!({"op":"outbox"}))["messages"], json!([]));
    }
    drop((alice, bob));
    fs::remove_dir_all(dir).unwrap();
}
