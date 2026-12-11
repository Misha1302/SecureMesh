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
    cmd(&a, json!({"op":"create","group":"AB"}));
    let kp = cmd(&b, json!({"op":"keypackage"}));
    let welcome = cmd(
        &a,
        json!({"op":"add","group":"AB","keypackage":kp["keypackage"]}),
    );
    cmd(
        &b,
        json!({"op":"join","group":"AB","welcome":welcome["welcome"]}),
    );
    (a, b)
}
fn deliver(c: &NativeClient, e: &Value) -> Value {
    cmd(
        c,
        json!({"op":"process","group":"AB","ciphertext":e["ciphertext"]}),
    )
}
fn summary(c: &NativeClient, t: &Value) -> Value {
    cmd(c, json!({"op":"reaction_summary","group":"AB","target":t}))["reactions"].clone()
}
fn react(c: &NativeClient, t: &Value, emoji: &str) -> (Value, Value) {
    let r = json!({"op":"reaction_queue","group":"AB","id":Uuid::new_v4().to_string(),"target":t,"emoji":emoji});
    (cmd(c, r.clone()), r)
}

#[test]
fn reactions_are_encrypted_persistent_idempotent_and_not_timeline_messages() {
    let root = std::env::temp_dir().join(Uuid::new_v4().to_string());
    fs::create_dir(&root).unwrap();
    let (a, b) = setup(&root);
    let original = cmd(
        &a,
        json!({"op":"queue","group":"AB","id":Uuid::new_v4().to_string(),"text":"original"}),
    );
    deliver(&b, &original);
    let target = json!({"id":original["id"],"sender":"alice"});
    let (reaction, request) = react(&b, &target, "❤️");
    assert!(reaction.get("target").is_none());
    assert!(reaction.get("emoji").is_none());
    assert_eq!(cmd(&b, request.clone()), reaction);
    let mut changed = request.clone();
    changed["emoji"] = json!("👍");
    assert!(b.execute(changed.to_string()).is_err());
    assert_eq!(
        summary(&b, &target),
        json!([{"emoji":"❤️","count":1,"own":true}])
    );
    assert_eq!(
        cmd(
            &b,
            json!({"op":"reaction_summary","group":"AB","target":target})
        )["reactionsPending"],
        true
    );
    deliver(&a, &reaction);
    assert_eq!(
        summary(&a, &target),
        json!([{"emoji":"❤️","count":1,"own":false}])
    );
    assert_eq!(
        cmd(
            &a,
            json!({"op":"reaction_summary","group":"AB","target":target})
        )["reactionsPending"],
        false
    );
    let (own, _) = react(&a, &target, "❤️");
    deliver(&b, &own);
    for c in [&a, &b] {
        let t = cmd(c, json!({"op":"timeline","group":"AB","limit":1}));
        assert_eq!(t["messages"].as_array().unwrap().len(), 1);
        assert_eq!(t["messages"][0]["id"], original["id"]);
        assert_eq!(
            t["messages"][0]["reactions"],
            json!([{"emoji":"❤️","count":2,"own":true}])
        );
    }
    let mut wrong = request.clone();
    wrong["id"] = json!(Uuid::new_v4().to_string());
    wrong["target"]["sender"] = json!("bob");
    assert!(b.execute(wrong.to_string()).is_err());
    wrong = request.clone();
    wrong["target"]["id"] = json!(Uuid::new_v4().to_string());
    assert!(b.execute(wrong.to_string()).is_err());
    wrong = request.clone();
    wrong["group"] = json!("other");
    assert!(b.execute(wrong.to_string()).is_err());
    wrong = request.clone();
    wrong["emoji"] = json!("not-an-emoji");
    assert!(b.execute(wrong.to_string()).is_err());
    wrong = json!({"op":"queue","group":"AB","id":reaction["id"],"text":"collision"});
    assert!(b.execute(wrong.to_string()).is_err());
    drop(b);
    let b = open(&root, "b");
    assert_eq!(cmd(&b, request), reaction);
    assert_eq!(
        summary(&b, &target),
        json!([{"emoji":"❤️","count":2,"own":true}])
    );
    let pending = cmd(&b, json!({"op":"outbox","dispatch":true}));
    assert!(pending["messages"].as_array().unwrap().contains(&reaction));
    drop(a);
    drop(b);
    let raw = fs::read(root.join("b")).unwrap();
    assert!(!raw
        .windows(b"message_reaction".len())
        .any(|x| x == b"message_reaction"));
    fs::remove_dir_all(root).unwrap();
}

#[test]
fn later_remove_wins_even_when_received_before_add_and_target() {
    let root = std::env::temp_dir().join(Uuid::new_v4().to_string());
    fs::create_dir(&root).unwrap();
    let (a, b) = setup(&root);
    let original = cmd(
        &a,
        json!({"op":"queue","group":"AB","id":Uuid::new_v4().to_string(),"text":"delayed source"}),
    );
    let target = json!({"id":original["id"],"sender":"alice"});
    let (first, _) = react(&a, &target, "👍");
    let (remove, _) = react(&a, &target, "");
    assert_eq!(
        cmd(
            &a,
            json!({"op":"reaction_summary","group":"AB","target":target})
        )["reactionsPending"],
        true
    );
    assert_eq!(summary(&a, &target), json!([]));
    deliver(&b, &remove);
    deliver(&b, &first);
    assert_eq!(
        cmd(&b, json!({"op":"timeline","group":"AB"}))["messages"],
        json!([])
    );
    assert!(b
        .execute(json!({"op":"reaction_summary","group":"AB","target":target}).to_string())
        .is_err());
    deliver(&b, &original);
    assert_eq!(summary(&b, &target), json!([]));
    assert!(b
        .execute(json!({"op":"process","group":"AB","ciphertext":first["ciphertext"]}).to_string())
        .is_err());
    drop(b);
    let b = open(&root, "b");
    assert_eq!(summary(&b, &target), json!([]));
    let (latest, _) = react(&a, &target, "🔥");
    deliver(&b, &latest);
    assert_eq!(
        summary(&b, &target),
        json!([{"emoji":"🔥","count":1,"own":false}])
    );
    drop(a);
    drop(b);
    fs::remove_dir_all(root).unwrap();
}

#[test]
fn queued_reaction_survives_self_update_and_journal_duplicate() {
    let root = std::env::temp_dir().join(Uuid::new_v4().to_string());
    fs::create_dir(&root).unwrap();
    let (a, b) = setup(&root);
    let original = cmd(
        &a,
        json!({"op":"queue","group":"AB","id":Uuid::new_v4().to_string(),"text":"source"}),
    );
    let ingest = |c: &NativeClient, e: &Value, seq: i64, sender: &str| {
        let mut r = e.clone();
        r["op"] = json!("ingest");
        r["sender"] = json!(sender);
        r["seq"] = json!(seq);
        cmd(c, r)
    };
    ingest(&a, &original, 1, "alice");
    ingest(&b, &original, 1, "alice");
    let target = json!({"id":original["id"],"sender":"alice"});
    let (queued, _) = react(&a, &target, "🎉");
    let rekey = cmd(
        &b,
        json!({"op":"stage_rekey","group":"AB","id":Uuid::new_v4().to_string()}),
    );
    ingest(&b, &rekey, 2, "bob");
    ingest(&a, &rekey, 2, "bob");
    let out = cmd(&a, json!({"op":"outbox","dispatch":true}));
    let refreshed = &out["messages"][0];
    assert_eq!(refreshed["id"], queued["id"]);
    assert_ne!(refreshed["ciphertext"], queued["ciphertext"]);
    assert_eq!(
        refreshed["epoch"].as_u64().unwrap(),
        queued["epoch"].as_u64().unwrap() + 1
    );
    assert_eq!(
        ingest(&b, refreshed, 3, "alice")["event"]["type"],
        "message_reaction"
    );
    assert_eq!(ingest(&b, refreshed, 3, "alice")["duplicate"], true);
    ingest(&a, refreshed, 3, "alice");
    assert_eq!(cmd(&a, json!({"op":"outbox_pending"}))["pending"], false);
    assert_eq!(
        summary(&b, &target),
        json!([{"emoji":"🎉","count":1,"own":false}])
    );
    assert_eq!(
        cmd(
            &a,
            json!({"op":"reaction_summary","group":"AB","target":target})
        )["reactionsPending"],
        false
    );

    drop(a);
    drop(b);
    fs::remove_dir_all(root).unwrap();
}
