use base64::{engine::general_purpose::STANDARD, Engine};
use securemesh_crypto::api::NativeClient;
use serde_json::{json, Value};
use std::fs;
use uuid::Uuid;

fn cmd(client: &NativeClient, request: Value) -> Value {
    serde_json::from_str(&client.execute(request.to_string()).unwrap()).unwrap()
}

#[track_caller]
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
    let alice_other = open("alice");
    let bob = open("bob");
    let a = cmd(&alice, json!({"op":"init","identity":"alice"}));
    let b = cmd(&bob, json!({"op":"init","identity":"bob"}));
    for (client, remote) in [(&alice, &b), (&bob, &a)] {
        cmd(
            client,
            json!({"op":"pin","identity":remote["identity"],"public_key":remote["public_key"],"confirmed":true}),
        );
    }
    for gid in ["first", "second", "third"] {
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
        let mut profile = json!({"deviceId":local["identity"],"trustState":"DEVICE_TRUSTED","verifiedChats":{"first":contact,"second":contact,"third":contact}});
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
    let trusted_profile = cmd(&alice, json!({"op":"profile"}));
    let mut enrolling = trusted_profile.clone();
    enrolling["requiresEnrollment"] = json!(true);
    cmd(
        &alice_other,
        json!({"op":"profile_put","profile":enrolling}),
    );
    observe(&alice, snapshot(&b, 2, false));
    cmd(
        &alice_other,
        json!({"op":"profile_put","profile":trusted_profile}),
    );
    rejected(&alice, &prepare(&id));
    enrolling["enrollmentVerified"] = json!(true);
    cmd(
        &alice_other,
        json!({"op":"profile_put","profile":enrolling}),
    );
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

    // A deferred constraint lets ingress and signing finish, then fails the
    // real SQLCipher COMMIT. The bridge must return no receipt, and a fresh
    // handshake must be able to retry the same MLS ciphertext.
    let injector = rusqlite::Connection::open(dir.join("bob")).unwrap();
    injector
        .pragma_update(None, "key", "nearby-disposable-passphrase")
        .unwrap();
    injector.execute_batch(
        "CREATE TABLE receipt_test_parent(id INTEGER PRIMARY KEY);
         CREATE TABLE receipt_test_child(id INTEGER REFERENCES receipt_test_parent(id) DEFERRABLE INITIALLY DEFERRED);
         CREATE TRIGGER receipt_test_abort AFTER INSERT ON direct_pending BEGIN
             INSERT INTO receipt_test_child VALUES(1);
         END;"
    ).unwrap();
    rejected(&bob, &receive(&handoff));
    assert_eq!(
        cmd(&bob, json!({"op":"history","group":"first"}))["events"],
        json!([])
    );
    injector.execute_batch(
        "DROP TRIGGER receipt_test_abort; DROP TABLE receipt_test_child; DROP TABLE receipt_test_parent;"
    ).unwrap();
    drop(injector);
    let handoff = cmd(&alice, exchange(&id));
    let incoming = cmd(&bob, receive(&handoff));
    assert_eq!(incoming["received"], true);
    let receipt = &incoming["deviceReceipt"];
    let receipt_req = json!({"op":"direct_receipt_verify","group":"first","deviceReceipt":receipt});
    let enrolled_profile = cmd(&alice, json!({"op":"profile"}));
    let mut unverified_profile = enrolled_profile.clone();
    unverified_profile["enrollmentVerified"] = json!(false);
    cmd(
        &alice_other,
        json!({"op":"profile_put","profile":unverified_profile}),
    );
    rejected(&alice, &receipt_req);
    cmd(
        &alice_other,
        json!({"op":"profile_put","profile":enrolled_profile}),
    );
    let receipt_command =
        |value| json!({"op":"direct_receipt_verify","group":"first","deviceReceipt":value});
    let mut forged = STANDARD.decode(receipt.as_str().unwrap()).unwrap();
    let final_byte = forged.last_mut().unwrap();
    *final_byte ^= 1;
    rejected(&alice, &receipt_command(json!(STANDARD.encode(forged))));
    let mut swapped = STANDARD.decode(receipt.as_str().unwrap()).unwrap();
    swapped[9..9 + id.len()].copy_from_slice(second_id.as_bytes());
    rejected(&alice, &receipt_command(json!(STANDARD.encode(swapped))));
    let editor = rusqlite::Connection::open(dir.join("alice")).unwrap();
    editor
        .pragma_update(None, "key", "nearby-disposable-passphrase")
        .unwrap();
    let mut changed = queued.clone();
    changed["ciphertext"] = second["ciphertext"].clone();
    for envelope in [&changed, &queued] {
        assert_eq!(
            editor
                .execute(
                    "UPDATE outgoing SET envelope=? WHERE group_id='first' AND id=?",
                    rusqlite::params![envelope.to_string(), id]
                )
                .unwrap(),
            1
        );
        if envelope == &changed {
            rejected(&alice, &receipt_req);
        }
    }
    drop(editor);
    let mut expected = receipt_req.clone();
    expected["id"] = json!(second_id);
    rejected(&alice, &expected);
    rejected(&bob, &receipt_req);
    let mut other_group = receipt_req.clone();
    other_group["group"] = json!("second");
    let mut other_policy = snapshot(&b, 0, false);
    other_policy["id"] = json!("second");
    observe(&alice, other_policy);
    let mut other_packet = cmd(
        &alice,
        json!({"op":"queue","group":"second","id":id,"text":"same ID in another chat"}),
    );
    rejected(&alice, &other_group);
    other_packet["op"] = json!("ingest");
    other_packet["sender"] = json!("alice");
    other_packet["seq"] = json!(1);
    cmd(&alice, other_packet);
    rejected(
        &bob,
        &json!({"op":"sign","payload":STANDARD.encode(b"SecureMesh/direct-device-receipt/v1\0arbitrary")}),
    );
    let another_alice = open("alice");
    observe(&alice, snapshot(&b, 3, true));
    rejected(&alice, &receipt_req);
    observe(&alice, snapshot(&b, 4, false));
    let (a1, a2) = std::thread::scope(|scope| {
        let first = scope.spawn(|| cmd(&alice, receipt_req.clone()));
        let parallel = cmd(&another_alice, receipt_req.clone());
        (first.join().unwrap(), parallel)
    });
    assert_eq!(a1["accepted"], true);
    assert_eq!(a2["accepted"], true);
    assert_ne!(a1["alreadyConfirmed"], a2["alreadyConfirmed"]);
    let timeline = |client: &NativeClient, limit| {
        cmd(
            client,
            json!({"op":"timeline","group":"first","limit":limit}),
        )
    };
    let whole = timeline(&another_alice, 2);
    assert_eq!(whole["queuedCount"], 1);
    let paged = timeline(&another_alice, 1);
    assert_eq!(paged["queuedCount"], 1);
    assert_eq!(paged["messages"][0]["id"], second_id);
    let confirmed = whole["messages"]
        .as_array()
        .unwrap()
        .iter()
        .find(|row| row["id"] == id)
        .unwrap();
    assert_eq!(confirmed["status"], "device_confirmed");
    assert!(confirmed["seq"].is_null());
    let pending = cmd(&alice, json!({"op":"outbox"}));
    assert!(pending["messages"].as_array().unwrap().contains(&queued));
    drop(another_alice);
    rejected(&bob, &receive(&handoff));
    let cursor = json!({"op":"cursor","group":"first"});
    assert_eq!(cmd(&bob, cursor.clone())["seq"], 0);
    let replay = exchange(&id);
    let fresh_handoff = cmd(&alice, replay);
    rejected(&bob, &receive(&handoff));
    assert_eq!(
        cmd(&bob, receive(&fresh_handoff)),
        json!({"duplicate":true,"deviceReceipt":receipt})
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
        json!({"duplicate":true,"deviceReceipt":receipt})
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
    let journal_first = cmd(&bob, receive(&handoff));
    assert_eq!(journal_first["duplicate"], true);
    // A server save racing the direct proof may win first. The exact saved
    // envelope remains eligible, and verification never rewrites its seq.
    let saved = json!({"op":"saved","group":"first","id":second_id,"seq":2});
    let verify_second = receipt_command(journal_first["deviceReceipt"].clone());
    let concurrent = open("alice");
    std::thread::scope(|scope| {
        let verify = scope.spawn(|| cmd(&concurrent, verify_second));
        assert_eq!(cmd(&alice, saved)["saved"], true);
        assert_eq!(verify.join().unwrap()["accepted"], true);
    });
    assert_eq!(cmd(&alice, receipt_req.clone())["alreadyConfirmed"], true);
    assert_eq!(timeline(&alice, 2)["queuedCount"], 0);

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
    let late = cmd(&bob, receive(&handoff))["deviceReceipt"].clone();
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
    rejected(&alice, &receipt_req);
    rejected(&alice, &receipt_command(late));
    assert!(timeline(&alice, 10)["messages"]
        .as_array()
        .unwrap()
        .iter()
        .any(|entry| { entry["id"] == queued["id"] && entry["status"] == "device_confirmed" }));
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
    let updated = cmd(&bob, receive(&handoff));
    assert_eq!(updated["duplicate"], true);
    assert_eq!(
        cmd(&alice, receipt_command(updated["deviceReceipt"].clone()))["accepted"],
        true
    );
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
    let committed = cmd(&bob, wire_receive(&fresh));
    assert_eq!(committed["received"], true);
    let sealed_text_ack = json!({"op":"direct_receipt_verify","group":"first","id":wire_id,
                                "deviceReceipt":committed["deviceReceipt"]});
    assert_eq!(cmd(&alice, sealed_text_ack)["accepted"], true);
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
        json!({"op":"commit_saved","group":"second","id":id,"seq":2}),
    );
    assert!(merged["epoch"].as_u64().unwrap() > update["epoch"].as_u64().unwrap());
    rejected(&alice, &finish);
    for client in [&alice, &bob] {
        assert_eq!(cmd(client, json!({"op":"outbox"}))["messages"], json!([]));
    }
    // Provision after both peers established a valid diagnostic exchange.
    // Nearby must fail closed even when MLS, pins and the profile still agree.
    let hello = cmd(&bob, json!({"op":"nearby_hello","group":"third"}));
    let proof = request("third", &hello);
    let response = cmd(
        &bob,
        json!({"op":"nearby_respond","group":"third","request":proof["request"]}),
    );
    // The test only installs the same durable provisioning marker consumed
    // by the native exclusion. The directory suite covers witness acceptance.
    let checkpoint = rusqlite::Connection::open(dir.join("alice")).unwrap();
    checkpoint
        .pragma_update(None, "key", "nearby-disposable-passphrase")
        .unwrap();
    checkpoint
        .execute("CREATE TABLE kt_checkpoint(slot INTEGER PRIMARY KEY)", [])
        .unwrap();
    rejected(
        &alice,
        &json!({"op":"nearby_verify","group":"third","response":response["response"]}),
    );
    rejected(&alice, &json!({"op":"nearby_hello","group":"third"}));
    rejected(
        &alice,
        &json!({"op":"nearby_request","group":"third","hello":hello["hello"]}),
    );
    cmd(&alice, json!({"op":"nearby_cancel"}));

    drop((alice, alice_other, bob, checkpoint));
    fs::remove_dir_all(dir).unwrap();
}
