use securemesh_crypto::api::NativeClient;
use serde_json::{json, Value};
use std::{fs, path::Path};
use uuid::Uuid;

fn open(root: &Path, name: &str) -> NativeClient {
    NativeClient::open(
        root.join(name).to_str().unwrap().into(),
        "reaction-test-store-passphrase".into(),
    )
    .unwrap()
}
fn cmd(c: &NativeClient, v: Value) -> Value {
    serde_json::from_str(&c.execute(v.to_string()).unwrap()).unwrap()
}
fn setup(root: &Path) -> (NativeClient, NativeClient) {
    let a = open(root, "a");
    let b = open(root, "b");
    let ak = cmd(&a, json!({"op":"init","identity":"alice"}));
    let bk = cmd(&b, json!({"op":"init","identity":"bob"}));
    cmd(
        &a,
        json!({"op":"pin","identity":"bob","public_key":bk["public_key"],"confirmed":true}),
    );
    cmd(
        &b,
        json!({"op":"pin","identity":"alice","public_key":ak["public_key"],"confirmed":true}),
    );
    cmd(
        &a,
        json!({"op":"create","group":"85f6e88c-9218-4496-90cd-db8ceec4dc15"}),
    );
    let kp = cmd(&b, json!({"op":"keypackage"}));
    let welcome = cmd(
        &a,
        json!({"op":"add","group":"85f6e88c-9218-4496-90cd-db8ceec4dc15","keypackage":kp["keypackage"]}),
    );
    cmd(
        &b,
        json!({"op":"join","group":"85f6e88c-9218-4496-90cd-db8ceec4dc15","welcome":welcome["welcome"]}),
    );
    (a, b)
}
fn deliver(c: &NativeClient, e: &Value) -> Value {
    cmd(
        c,
        json!({"op":"process","group":"85f6e88c-9218-4496-90cd-db8ceec4dc15","ciphertext":e["ciphertext"]}),
    )
}

fn request(op: &str, target: &Value, text: &str) -> Value {
    json!({"op":op,"group":"85f6e88c-9218-4496-90cd-db8ceec4dc15","id":Uuid::new_v4().to_string(),"target":target,"text":text})
}
fn timeline(c: &NativeClient) -> Value {
    cmd(
        c,
        json!({"op":"timeline","group":"85f6e88c-9218-4496-90cd-db8ceec4dc15"}),
    )
}
fn ingest(c: &NativeClient, e: &Value, seq: i64, sender: &str) -> Value {
    let mut packet = e.clone();
    packet["op"] = json!("ingest");
    packet["seq"] = json!(seq);
    packet["sender"] = json!(sender);
    cmd(c, packet)
}
#[test]
fn edits_and_deletes_project_every_local_reader_and_survive_restart() {
    let root = std::env::temp_dir().join(Uuid::new_v4().to_string());
    fs::create_dir(&root).unwrap();
    let (a, b) = setup(&root);
    let source = cmd(
        &a,
        json!({"op":"queue","group":"85f6e88c-9218-4496-90cd-db8ceec4dc15","id":Uuid::new_v4().to_string(),"text":"original https://old.example"}),
    );
    ingest(&a, &source, 1, "alice");
    ingest(&b, &source, 1, "alice");
    let target = json!({"id":source["id"],"sender":"alice"});
    for (c, own) in [(&a, true), (&b, false)] {
        cmd(
            c,
            json!({"op":"favorites_set","group":"85f6e88c-9218-4496-90cd-db8ceec4dc15","saved":true,"items":[{"id":source["id"],"own":own}]}),
        );
        cmd(
            c,
            json!({"op":"pin_message_local","group":"85f6e88c-9218-4496-90cd-db8ceec4dc15","id":source["id"],"own":own,"pinned":true}),
        );
    }
    let edit = request("edit_queue", &target, "changed https://new.example");
    let envelope = cmd(&a, edit.clone());
    assert_eq!(cmd(&a, edit.clone()), envelope);
    assert!(envelope.get("text").is_none());
    let mut changed = edit.clone();
    changed["text"] = json!("retry changed");
    assert!(a.execute(changed.to_string()).is_err());
    assert_eq!(timeline(&a)["messages"][0]["mutationPending"], true);
    ingest(&b, &envelope, 2, "alice");
    ingest(&a, &envelope, 2, "alice");
    for c in [&a, &b] {
        let t = timeline(c);
        assert_eq!(t["messages"].as_array().unwrap().len(), 1);
        assert_eq!(t["messages"][0]["text"], "changed https://new.example");
        assert_eq!(t["messages"][0]["edited"], true);
        assert_eq!(t["messages"][0]["mutationPending"], false);
        assert_eq!(t["pinned"]["text"], "changed https://new.example");
        assert_eq!(
            cmd(c, json!({"op":"favorites_list"}))["messages"][0]["text"],
            "changed https://new.example"
        );
        assert_eq!(
            cmd(
                c,
                json!({"op":"search_history","group":"85f6e88c-9218-4496-90cd-db8ceec4dc15","query":"original"})
            )["messages"],
            json!([])
        );
        assert_eq!(
            cmd(c, json!({"op":"conversation_previews"}))["previews"]
                ["85f6e88c-9218-4496-90cd-db8ceec4dc15"]["text"],
            "changed https://new.example"
        );
        assert_eq!(
            cmd(
                c,
                json!({"op":"conversation_media","group":"85f6e88c-9218-4496-90cd-db8ceec4dc15","category":"links"})
            )["items"][0]["body"],
            "changed https://new.example"
        );
    }
    let delete = request("delete_queue", &target, "");
    let removal = cmd(&a, delete.clone());
    assert_eq!(cmd(&a, delete.clone()), removal);
    ingest(&b, &removal, 3, "alice");
    assert_eq!(ingest(&b, &removal, 3, "alice")["duplicate"], true);
    ingest(&a, &removal, 3, "alice");
    assert!(a
        .execute(request("edit_queue", &target, "resurrect").to_string())
        .is_err());
    for (c, own) in [(&a, true), (&b, false)] {
        let t = timeline(c);
        assert_eq!(t["messages"][0]["deleted"], true);
        assert_eq!(t["messages"][0]["text"], "");
        assert!(t["pinned"].is_null());
        assert_eq!(
            cmd(c, json!({"op":"favorites_list"}))["messages"],
            json!([])
        );
        assert_eq!(
            cmd(
                c,
                json!({"op":"search_history","group":"85f6e88c-9218-4496-90cd-db8ceec4dc15","query":"changed"})
            )["messages"],
            json!([])
        );
        assert_eq!(
            cmd(c, json!({"op":"conversation_previews"}))["previews"]
                ["85f6e88c-9218-4496-90cd-db8ceec4dc15"]["text"],
            ""
        );
        assert_eq!(
            cmd(
                c,
                json!({"op":"conversation_media","group":"85f6e88c-9218-4496-90cd-db8ceec4dc15","category":"links"})
            )["items"],
            json!([])
        );
        let page = cmd(
            c,
            json!({"op":"history_page","group":"85f6e88c-9218-4496-90cd-db8ceec4dc15","cursor":{"group":"85f6e88c-9218-4496-90cd-db8ceec4dc15","ownThrough":if own{1}else{0},"incomingThrough":if own{0}else{1}}}),
        );
        assert_eq!(page["messages"][0]["text"], "");
        assert_eq!(page["messages"][0]["deleted"], true);
        assert!(c.execute(json!({"op":"reaction_queue","group":"85f6e88c-9218-4496-90cd-db8ceec4dc15","id":Uuid::new_v4().to_string(),"target":target,"emoji":"👍"}).to_string()).is_err());
        assert!(c.execute(json!({"op":"queue","group":"85f6e88c-9218-4496-90cd-db8ceec4dc15","id":Uuid::new_v4().to_string(),"text":"reply","replyTo":target}).to_string()).is_err());
    }
    assert_eq!(
        cmd(
            &b,
            json!({"op":"history","group":"85f6e88c-9218-4496-90cd-db8ceec4dc15"})
        )["events"][0]["text"],
        ""
    );
    drop(a);
    drop(b);
    let a = open(&root, "a");
    let b = open(&root, "b");
    assert_eq!(timeline(&a)["messages"][0]["deleted"], true);
    assert_eq!(timeline(&b)["messages"][0]["deleted"], true);
    assert_eq!(cmd(&a, delete), removal);
    drop(a);
    drop(b);
    fs::remove_dir_all(root).unwrap();
}

#[test]
fn reordered_delete_before_edits_and_source_is_terminal_and_late_reply_is_safe() {
    let root = std::env::temp_dir().join(Uuid::new_v4().to_string());
    fs::create_dir(&root).unwrap();
    let (a, b) = setup(&root);
    let source = cmd(
        &a,
        json!({"op":"queue","group":"85f6e88c-9218-4496-90cd-db8ceec4dc15","id":Uuid::new_v4().to_string(),"text":"source"}),
    );
    let target = json!({"id":source["id"],"sender":"alice"});
    let edit = cmd(&a, request("edit_queue", &target, "edit one"));
    let edit2 = cmd(&a, request("edit_queue", &target, "edit two"));
    let deleted = cmd(&a, request("delete_queue", &target, ""));
    deliver(&b, &deleted);
    assert_eq!(timeline(&b)["messages"], json!([]));
    deliver(&b, &edit2);
    deliver(&b, &edit);
    deliver(&b, &source);

    // Keep source reorder inside the MLS sender-ratchet window. Independently
    // queue peer controls/replies before deletion and deliver them afterwards.
    let second = cmd(
        &a,
        json!({"op":"queue","group":"85f6e88c-9218-4496-90cd-db8ceec4dc15","id":Uuid::new_v4().to_string(),"text":"second"}),
    );
    deliver(&b, &second);
    let second_target = json!({"id":second["id"],"sender":"alice"});
    let reaction = cmd(
        &b,
        json!({"op":"reaction_queue","group":"85f6e88c-9218-4496-90cd-db8ceec4dc15","id":Uuid::new_v4().to_string(),"target":second_target,"emoji":"👍"}),
    );
    let reply = cmd(
        &b,
        json!({"op":"queue","group":"85f6e88c-9218-4496-90cd-db8ceec4dc15","id":Uuid::new_v4().to_string(),"text":"late reply","replyTo":second_target}),
    );
    let removal = cmd(&a, request("delete_queue", &second_target, ""));
    deliver(&b, &removal);
    deliver(&a, &reaction);
    deliver(&a, &reply);
    let t = timeline(&b);
    let source = t["messages"]
        .as_array()
        .unwrap()
        .iter()
        .find(|e| e["id"] == target["id"])
        .unwrap();
    assert_eq!(source["deleted"], true);
    assert_eq!(source["text"], "");
    assert_eq!(source["reactions"], json!([]));
    assert!(b
        .execute(
            json!({"op":"process","group":"85f6e88c-9218-4496-90cd-db8ceec4dc15","ciphertext":deleted["ciphertext"]}).to_string()
        )
        .is_err());
    assert!(b
        .execute(request("delete_queue", &target, "").to_string())
        .is_err());
    let mut wrong = request("edit_queue", &target, "bad");
    wrong["group"] = json!("other");
    assert!(a.execute(wrong.to_string()).is_err());
    let unknown = json!({"id":Uuid::new_v4().to_string(),"sender":"alice"});
    assert!(a
        .execute(request("edit_queue", &unknown, "bad").to_string())
        .is_err());
    drop(a);
    drop(b);
    fs::remove_dir_all(root).unwrap();
}

#[test]
fn queued_mutation_rekeys_after_restart_and_drains_without_text_receipt() {
    let root = std::env::temp_dir().join(Uuid::new_v4().to_string());
    fs::create_dir(&root).unwrap();
    let (a, b) = setup(&root);
    let source = cmd(
        &a,
        json!({"op":"queue","group":"85f6e88c-9218-4496-90cd-db8ceec4dc15","id":Uuid::new_v4().to_string(),"text":"source"}),
    );
    ingest(&a, &source, 1, "alice");
    ingest(&b, &source, 1, "alice");
    let edit = cmd(
        &a,
        request(
            "edit_queue",
            &json!({"id":source["id"],"sender":"alice"}),
            "rekeyed edit",
        ),
    );
    drop(a);
    let a = open(&root, "a");
    let rekey = cmd(
        &b,
        json!({"op":"stage_rekey","group":"85f6e88c-9218-4496-90cd-db8ceec4dc15","id":Uuid::new_v4().to_string()}),
    );
    ingest(&a, &rekey, 2, "bob");
    ingest(&b, &rekey, 2, "bob");
    let out = cmd(&a, json!({"op":"outbox","dispatch":true}));
    let refreshed = &out["messages"][0];
    assert_eq!(refreshed["id"], edit["id"]);
    assert_ne!(refreshed["ciphertext"], edit["ciphertext"]);
    assert_eq!(
        ingest(&b, refreshed, 3, "alice")["event"]["type"],
        "message_edit"
    );
    ingest(&a, refreshed, 3, "alice");
    assert_eq!(cmd(&a, json!({"op":"outbox_pending"}))["pending"], false);
    assert_eq!(timeline(&b)["messages"][0]["text"], "rekeyed edit");
    drop(a);
    drop(b);
    fs::remove_dir_all(root).unwrap();
}

#[test]
fn edit_revisions_reorder_without_delete_and_media_is_not_mutable() {
    let root = std::env::temp_dir().join(Uuid::new_v4().to_string());
    fs::create_dir(&root).unwrap();
    let (a, b) = setup(&root);
    let source = cmd(
        &a,
        json!({"op":"queue","group":"85f6e88c-9218-4496-90cd-db8ceec4dc15","id":Uuid::new_v4().to_string(),"text":"source"}),
    );
    let target = json!({"id":source["id"],"sender":"alice"});
    let first = cmd(&a, request("edit_queue", &target, "first"));
    let second = cmd(&a, request("edit_queue", &target, "second"));
    deliver(&b, &second);
    deliver(&b, &source);
    deliver(&b, &first);
    assert_eq!(timeline(&b)["messages"][0]["text"], "second");
    let file = Uuid::new_v4().to_string();
    cmd(
        &a,
        json!({"op":"attachment_prepare","group":"85f6e88c-9218-4496-90cd-db8ceec4dc15","id":file,"name":"memo.txt","media":"file","data":"QUJD","caption":"caption"}),
    );
    cmd(
        &a,
        json!({"op":"attachment_queue","group":"85f6e88c-9218-4496-90cd-db8ceec4dc15","id":file}),
    );
    let file_target = json!({"id":file,"sender":"alice"});
    for op in ["edit_queue", "delete_queue"] {
        assert!(a
            .execute(request(op, &file_target, "changed").to_string())
            .is_err());
    }
    drop(a);
    drop(b);
    fs::remove_dir_all(root).unwrap();
}
