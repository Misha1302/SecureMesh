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
    serde_json::from_str(&c.execute(req.to_string()).unwrap()).unwrap()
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

#[test]
fn full_prefix_text_page_is_atomic_and_replayable() {
    let p = Pair::new();
    let e1 = p.packet(&p.b, &p.bid, "first", 1);
    let e2 = p.packet(&p.b, &p.bid, "second", 2);
    p.ingest(&p.b, &e1);
    p.ingest(&p.b, &e2);
    let proof = p.proof();
    assert!(proof.is_string());
    let page = p.bundle(vec![e1.clone(), e2.clone()], proof.clone());
    let mut bad = page.clone();
    let mut forged = B64.decode(proof.as_str().unwrap()).unwrap();
    *forged.last_mut().unwrap() ^= 1;
    bad["deviceProof"] = json!(B64.encode(&forged));
    reject(&p.a, &bad);
    p.empty();
    for (field, value) in [
        ("id", json!(id())),
        ("epoch", json!(99)),
        ("sender", p.aid.clone()),
        ("kind", json!(3)),
        ("ciphertext", json!("")),
        ("seq", json!(3)),
    ] {
        let mut bad = page.clone();
        bad["events"][1][field] = value;
        reject(&p.a, &bad);
        p.empty();
    }
    // Valid peer signatures over a different ordered prefix do not authorize
    // accepting these ciphertexts in another order.
    let mut swapped1 = e2;
    let mut swapped2 = e1;
    swapped1["seq"] = json!(1);
    swapped2["seq"] = json!(2);
    reject(&p.a, &p.bundle(vec![swapped1, swapped2], proof.clone()));
    p.empty();
    for (field, value) in [("group", json!(id())), ("actor", p.bid.clone())] {
        let mut bad = page.clone();
        bad[field] = value;
        reject(&p.a, &bad);
        p.empty();
    }
    let mut bad = page.clone();
    bad["events"][0]["cursor"] = json!("fake-token");
    reject(&p.a, &bad);
    p.empty();
    let mut bad = page.clone();
    bad["events"][0]["op"] = json!("profile_put");
    reject(&p.a, &bad);
    p.empty();
    let mut suffix = B64.decode(proof.as_str().unwrap()).unwrap();
    suffix[0] = 2;
    let mut bad = page.clone();
    bad["deviceProof"] = json!(B64.encode(suffix));
    reject(&p.a, &bad);
    p.empty();
    assert_eq!(call(&p.a, page.clone()), json!({"seq":2,"duplicate":false}));
    let cursor = call(&p.a, json!({"op":"cursor","group":p.group}));
    assert_eq!(cursor["cursor"], "");
    assert_eq!(cursor["cursorVerified"], false);
    assert_eq!(call(&p.a, page.clone()), json!({"seq":2,"duplicate":true}));
    let history = call(&p.a, json!({"op":"history","group":p.group}));
    assert_eq!(history["events"].as_array().unwrap().len(), 2);
    assert_eq!(history["events"][0]["text"], "first");
    assert_eq!(history["events"][1]["text"], "second");
}

#[test]
fn disagreement_cannot_release_pending_update_or_settle_own_messages() {
    let p = Pair::new();
    let one = p.packet(&p.a, &p.aid, "one", 1);
    let two = p.packet(&p.a, &p.aid, "two", 2);
    let mut update = call(&p.a, json!({"op":"stage_rekey","group":p.group,"id":id()}));
    update["seq"] = json!(3);
    update["sender"] = p.aid.clone();
    update.as_object_mut().unwrap().remove("group");
    p.ingest(&p.b, &one);
    p.ingest(&p.b, &two);
    p.ingest(&p.b, &update);
    let proof = p.proof();
    assert!(proof.is_string());
    let state = call(&p.a, json!({"op":"roster_state","group":p.group}));
    let outbox = call(&p.a, json!({"op":"outbox"}));
    let mut swapped1 = two.clone();
    let mut swapped2 = one.clone();
    swapped1["seq"] = json!(1);
    swapped2["seq"] = json!(2);
    reject(
        &p.a,
        &p.bundle(vec![swapped1, swapped2, update.clone()], proof.clone()),
    );
    p.empty();
    assert_eq!(
        call(&p.a, json!({"op":"roster_state","group":p.group})),
        state
    );
    assert_eq!(call(&p.a, json!({"op":"outbox"})), outbox);
    let page = p.bundle(vec![one, two, update], proof);
    assert_eq!(call(&p.a, page.clone())["seq"], 3);
    assert_eq!(
        call(&p.a, json!({"op":"roster_state","group":p.group})),
        call(&p.b, json!({"op":"roster_state","group":p.group}))
    );
    assert_eq!(call(&p.a, json!({"op":"outbox"}))["messages"], json!([]));
    assert_eq!(call(&p.a, page)["duplicate"], true);
}

#[test]
fn verified_revocation_persists_and_disallows_even_genuine_page() {
    let p = Pair::new();
    let e = p.packet(&p.b, &p.bid, "before revocation", 1);
    p.ingest(&p.b, &e);
    let page = p.bundle(vec![e], p.proof());
    call(
        &p.a,
        json!({"op":"remember_device_revocations","actor":p.aid,"devices":[p.bid]}),
    );
    reject(&p.a, &page);
    p.empty();
    let key = call(&p.b, json!({"op":"identity"}))["public_key"].clone();
    assert_eq!(
        call(
            &p.a,
            json!({"op":"peer_key_status","identity":p.bid,"public_key":key})
        )["status"],
        "changed"
    );
}

#[test]
fn continuation_proof_is_group_bound_and_keeps_prior_cursor_on_rejection() {
    let p = Pair::new();
    let e1 = p.packet(&p.b, &p.bid, "existing prefix", 1);
    let e2 = p.packet(&p.b, &p.bid, "continuation", 2);
    p.ingest(&p.a, &e1);
    p.ingest(&p.b, &e1);
    p.ingest(&p.b, &e2);
    let proof = p.proof();
    let prior = call(&p.a, json!({"op":"cursor","group":p.group}));
    assert_eq!(prior["cursorVerified"], true);
    let other = id();
    call(&p.a, json!({"op":"create","group":other}));
    let package = call(&p.b, json!({"op":"keypackage"}));
    let welcome = call(
        &p.a,
        json!({"op":"add","group":other,"keypackage":package["keypackage"]}),
    );
    call(
        &p.b,
        json!({"op":"join","group":other,"welcome":welcome["welcome"]}),
    );
    for seq in 1..=2 {
        let mut packet = call(
            &p.b,
            json!({"op":"queue","group":other,"id":id(),"text":"other group"}),
        );
        packet["op"] = json!("ingest");
        packet["seq"] = json!(seq);
        packet["sender"] = p.bid.clone();
        call(&p.b, packet);
    }
    let other_proof = call(&p.b, json!({"op":"cursor","group":other,"receiptAfter":0}))
        ["deliveryReceipt"]["proof"]
        .clone();
    assert!(other_proof.is_string());
    reject(&p.a, &p.bundle(vec![e2.clone()], other_proof));
    assert_eq!(call(&p.a, json!({"op":"cursor","group":p.group})), prior);
    let page = p.bundle(vec![e2], proof);
    call(
        &p.a,
        json!({"op":"profile_put","profile":{"deviceId":p.aid,"trustState":"DEVICE_TRUSTED","requiresEnrollment":true,"enrollmentVerified":false}}),
    );
    reject(&p.a, &page);
    assert_eq!(call(&p.a, json!({"op":"cursor","group":p.group})), prior);
    call(
        &p.a,
        json!({"op":"profile_put","profile":{"deviceId":p.aid,"trustState":"DEVICE_TRUSTED","requiresEnrollment":true,"enrollmentVerified":true}}),
    );
    let mut over = page.clone();
    over["events"] = json!(vec![page["events"][0].clone(); 33]);
    reject(&p.a, &over);
    assert_eq!(call(&p.a, page)["seq"], 2);
    assert_eq!(
        call(&p.a, json!({"op":"cursor","group":p.group}))["cursorVerified"],
        false
    );
}

#[test]
fn genuine_remote_commit_receipt_is_outside_recovery_subset() {
    let p = Pair::new();
    let text = p.packet(&p.b, &p.bid, "before remote update", 1);
    let mut commit = call(&p.b, json!({"op":"stage_rekey","group":p.group,"id":id()}));
    commit["seq"] = json!(2);
    commit["sender"] = p.bid.clone();
    commit.as_object_mut().unwrap().remove("group");
    p.ingest(&p.b, &text);
    p.ingest(&p.b, &commit);
    let proof = p.proof();
    assert!(proof.is_string());
    let before = call(&p.a, json!({"op":"roster_state","group":p.group}));
    reject(&p.a, &p.bundle(vec![text, commit], proof));
    p.empty();
    assert_eq!(
        call(&p.a, json!({"op":"roster_state","group":p.group})),
        before
    );
}

#[test]
fn genuine_attachment_receipt_does_not_expand_text_recovery_scope() {
    let p = Pair::new();
    let text = p.packet(&p.b, &p.bid, "before attachment", 1);
    let aid = id();
    call(
        &p.b,
        json!({"op":"attachment_prepare","group":p.group,"id":aid,"name":"memo.txt","media":"file","data":"QUJD","caption":"test attachment"}),
    );
    let mut file = call(
        &p.b,
        json!({"op":"attachment_queue","group":p.group,"id":aid}),
    );
    file["seq"] = json!(2);
    file["sender"] = p.bid.clone();
    file.as_object_mut().unwrap().remove("group");
    p.ingest(&p.b, &text);
    p.ingest(&p.b, &file);
    let proof = p.proof();
    assert!(proof.is_string());
    reject(&p.a, &p.bundle(vec![text, file], proof));
    p.empty();
    reject(
        &p.a,
        &json!({"op":"attachment_download_prefix","group":p.group,"id":aid}),
    );
}
