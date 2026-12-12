use base64::{engine::general_purpose::STANDARD as B64, Engine};
use securemesh_crypto::api::NativeClient;
use serde_json::{json, Value};
use std::path::PathBuf;
use uuid::Uuid;

const PASS: &str = "test-only journal pair passphrase";
fn id() -> String {
    Uuid::new_v4().to_string()
}
fn call(c: &NativeClient, req: Value) -> Value {
    serde_json::from_str(
        &c.execute(req.to_string())
            .unwrap_or_else(|error| panic!("{} rejected: {error}", req["op"])),
    )
    .unwrap()
}
fn reject(c: &NativeClient, req: &Value) {
    assert!(c.execute(req.to_string()).is_err());
}
struct Pair {
    dir: PathBuf,
    a: NativeClient,
    b: NativeClient,
    aid: Value,
    bid: Value,
    group: String,
}
impl Pair {
    fn new() -> Self {
        let dir = std::env::temp_dir().join(format!("smesh-journal-{}", id()));
        std::fs::create_dir(&dir).unwrap();
        let open = |name| {
            NativeClient::open(dir.join(name).to_string_lossy().into_owned(), PASS.into()).unwrap()
        };
        let (a, b) = (open("a.db"), open("b.db"));
        let aid = call(&a, json!({"op":"init","identity":id()}));
        let bid = call(&b, json!({"op":"init","identity":id()}));
        for (client, actor, peer) in [(&a, &aid, &bid), (&b, &bid, &aid)] {
            call(
                client,
                json!({"op":"profile_put","profile":{"deviceId":actor["identity"],"trustState":"DEVICE_TRUSTED"}}),
            );
            call(
                client,
                json!({"op":"pin","identity":peer["identity"],"public_key":peer["public_key"],"confirmed":true}),
            );
        }
        let group = id();
        call(&a, json!({"op":"create","group":group}));
        let kp = call(&b, json!({"op":"keypackage"}));
        let welcome = call(
            &a,
            json!({"op":"add","group":group,"keypackage":kp["keypackage"]}),
        );
        call(
            &b,
            json!({"op":"join","group":group,"welcome":welcome["welcome"]}),
        );
        Self {
            dir,
            a,
            b,
            aid: aid["identity"].clone(),
            bid: bid["identity"].clone(),
            group,
        }
    }
    fn packet(&self, owner: &NativeClient, sender: &Value, text: &str, seq: i64) -> Value {
        let mut e = call(
            owner,
            json!({"op":"queue","group":self.group,"id":id(),"text":text}),
        );
        e["seq"] = json!(seq);
        e["sender"] = sender.clone();
        e.as_object_mut().unwrap().remove("group");
        e
    }
    fn ingest(&self, c: &NativeClient, e: &Value) {
        let mut r = e.clone();
        r["op"] = json!("ingest");
        r["group"] = json!(self.group);
        r["cursor"] = json!("real-test-server-cursor");
        call(c, r);
    }
    fn proof(&self) -> Value {
        call(
            &self.b,
            json!({"op":"cursor","group":self.group,"receiptAfter":0}),
        )["deliveryReceipt"]["proof"]
            .clone()
    }
    fn bundle(&self, events: Vec<Value>, proof: Value) -> Value {
        json!({"op":"journal_bundle_import","actor":self.aid,"group":self.group,"events":events,"deviceProof":proof})
    }
    fn empty(&self) {
        assert_eq!(
            call(&self.a, json!({"op":"cursor","group":self.group}))["seq"],
            0
        );
        assert_eq!(
            call(&self.a, json!({"op":"history","group":self.group}))["events"],
            json!([])
        );
    }
}
impl Drop for Pair {
    fn drop(&mut self) {
        let _ = std::fs::remove_dir_all(&self.dir);
    }
}

fn action_packet(p: &Pair, op: &str, target: &Value, text: &str, seq: i64) -> Value {
    let mut packet = call(
        &p.b,
        json!({"op":op,"group":p.group,"id":id(),"target":target,"emoji":text,"text":text}),
    );
    packet["seq"] = json!(seq);
    packet["sender"] = p.bid.clone();
    packet.as_object_mut().unwrap().remove("group");
    packet
}
fn local_count(p: &Pair, table: &str) -> i64 {
    assert!([
        "message_reactions",
        "message_reaction_ids",
        "message_mutations"
    ]
    .contains(&table));
    let db = rusqlite::Connection::open(p.dir.join("a.db")).unwrap();
    db.pragma_update(None, "key", PASS).unwrap();
    db.query_row(&format!("SELECT count(*) FROM {table}"), [], |r| r.get(0))
        .unwrap()
}
fn reject_forged_proof_then_import(p: &Pair, page: &Value) {
    let mut bad = page.clone();
    let mut proof = B64.decode(bad["deviceProof"].as_str().unwrap()).unwrap();
    *proof.last_mut().unwrap() ^= 1;
    bad["deviceProof"] = json!(B64.encode(proof));
    reject(&p.a, &bad);
    p.empty();
    assert_eq!(local_count(p, "message_reaction_ids"), 0);
    assert_eq!(local_count(p, "message_reactions"), 0);
    assert_eq!(local_count(p, "message_mutations"), 0);
    // Success with the same ciphertext proves MLS sender generations rolled back.
    assert_eq!(call(&p.a, page.clone())["duplicate"], false);
    assert_eq!(call(&p.a, page.clone())["duplicate"], true);
}

fn replay_after_reopen(p: &Pair, page: Value) {
    call(&p.a, json!({"op":"lock"}));
    let reopened = NativeClient::open(
        p.dir.join("a.db").to_string_lossy().into_owned(),
        PASS.into(),
    )
    .unwrap();
    assert_eq!(call(&reopened, page)["duplicate"], true);
}

#[test]
fn reordered_compacted_reactions_do_not_block_attested_text_recovery() {
    let p = Pair::new();
    let original = p.packet(&p.b, &p.bid, "original", 4);
    let target = json!({"id":original["id"],"sender":p.bid});
    let first = action_packet(&p, "reaction_queue", &target, "👍", 2);
    let latest = action_packet(&p, "reaction_queue", &target, "❤️", 1);
    let removed = action_packet(&p, "reaction_queue", &target, "", 3);
    let after = p.packet(&p.b, &p.bid, "text after controls", 5);
    let events = vec![latest, first, removed, original, after];
    for event in &events {
        p.ingest(&p.b, event);
    }
    let page = p.bundle(events, p.proof());
    reject_forged_proof_then_import(&p, &page);
    assert_eq!(local_count(&p, "message_reactions"), 1);
    assert_eq!(local_count(&p, "message_reaction_ids"), 3);
    let history = call(&p.a, json!({"op":"history","group":p.group}));
    assert_eq!(history["events"].as_array().unwrap().len(), 2);
    assert_eq!(history["events"][1]["text"], "text after controls");
    let timeline = call(&p.a, json!({"op":"timeline","group":p.group}));
    assert_eq!(timeline["messages"][0]["reactions"], json!([]));
    replay_after_reopen(&p, page);
}

#[test]
fn terminal_delete_before_original_and_later_edits_survives_prefix_recovery() {
    let p = Pair::new();
    let original = p.packet(&p.b, &p.bid, "original must remain hidden", 4);
    let target = json!({"id":original["id"],"sender":p.bid});
    let edit1 = action_packet(&p, "edit_queue", &target, "obsolete edit one", 2);
    let edit2 = action_packet(&p, "edit_queue", &target, "obsolete edit two", 3);
    let delete = action_packet(&p, "delete_queue", &target, "", 1);
    let another = p.packet(&p.b, &p.bid, "second original", 5);
    let another_target = json!({"id":another["id"],"sender":p.bid});
    let edit3 = action_packet(&p, "edit_queue", &another_target, "second updated", 6);
    let events = vec![delete, edit1, edit2, original, another, edit3];
    for event in &events {
        p.ingest(&p.b, event);
    }
    let page = p.bundle(events, p.proof());
    reject_forged_proof_then_import(&p, &page);
    assert_eq!(local_count(&p, "message_mutations"), 2);
    assert_eq!(local_count(&p, "message_reaction_ids"), 4);
    let history = call(&p.a, json!({"op":"history","group":p.group}));
    assert_eq!(history["events"].as_array().unwrap().len(), 2);
    assert_eq!(history["events"][0]["deleted"], true);
    assert_eq!(history["events"][0]["text"], "");
    assert_eq!(history["events"][1]["edited"], true);
    assert_eq!(history["events"][1]["text"], "second updated");
    replay_after_reopen(&p, page);
}

#[test]
fn own_action_echo_requires_peer_prefix_before_settling_outbox() {
    let p = Pair::new();
    let source = p.packet(&p.a, &p.aid, "own original", 1);
    let mut reaction = call(
        &p.a,
        json!({"op":"reaction_queue","group":p.group,"id":id(),
        "target":{"id":source["id"],"sender":p.aid},"emoji":"👍"}),
    );
    reaction["seq"] = json!(2);
    reaction["sender"] = p.aid.clone();
    reaction.as_object_mut().unwrap().remove("group");
    p.ingest(&p.b, &source);
    p.ingest(&p.b, &reaction);
    let page = p.bundle(vec![source, reaction], p.proof());
    let outbox = call(&p.a, json!({"op":"outbox"}));
    let mut bad = page.clone();
    let mut proof = B64.decode(bad["deviceProof"].as_str().unwrap()).unwrap();
    *proof.last_mut().unwrap() ^= 1;
    bad["deviceProof"] = json!(B64.encode(proof));
    reject(&p.a, &bad);
    assert_eq!(call(&p.a, json!({"op":"outbox"})), outbox);
    assert_eq!(call(&p.a, json!({"op":"cursor","group":p.group}))["seq"], 0);
    call(&p.a, page.clone());
    assert_eq!(call(&p.a, json!({"op":"outbox"}))["messages"], json!([]));
    assert_eq!(call(&p.a, page)["duplicate"], true);
}

#[test]
fn supported_action_does_not_authorize_ephemeral_call_control_in_same_prefix() {
    let p = Pair::new();
    let source = p.packet(&p.b, &p.bid, "before call", 1);
    let target = json!({"id":source["id"],"sender":p.bid});
    let reaction = action_packet(&p, "reaction_queue", &target, "👍", 2);
    let mut invite = call(
        &p.b,
        json!({"op":"call_queue","group":p.group,"id":id(),
        "call":id(),"peer":p.aid,"signal":{"kind":"invite","media":"audio"},"confirmed":true}),
    );
    invite["seq"] = json!(3);
    invite["sender"] = p.bid.clone();
    invite.as_object_mut().unwrap().remove("group");
    let events = vec![source, reaction, invite];
    for event in &events {
        p.ingest(&p.b, event);
    }
    let proof = p.proof();
    assert!(proof.is_string());
    reject(&p.a, &p.bundle(events.clone(), proof));
    p.empty();
    assert_eq!(local_count(&p, "message_reaction_ids"), 0);
    assert_eq!(
        call(&p.a, json!({"op":"call_events","group":p.group}))["events"],
        json!([])
    );
    // Normal authenticated journal ingestion still succeeds after rollback.
    for event in &events {
        p.ingest(&p.a, event);
    }
    assert_eq!(
        call(&p.a, json!({"op":"call_events","group":p.group}))["events"]
            .as_array()
            .unwrap()
            .len(),
        1
    );
}
