//! Field-by-field binding audit for `journal_bundle_import` (v1 subset).
//!
//! Each test mutates one outer field or one proof coordinate of an otherwise
//! valid page and asserts that the page is rejected *and* that no observable
//! state (cursor, MLS epoch, trust/quarantine, outbox, receipt tables) moves.
//! The production code is the source of truth; locators are cited per test.

use base64::{engine::general_purpose::STANDARD as B64, Engine};
use rusqlite::{params, Connection};
use securemesh_crypto::api::NativeClient;
use serde_json::{json, Value};
use std::path::PathBuf;
use uuid::Uuid;

const PASS: &str = "test-only journal binding passphrase";

fn id() -> String {
    Uuid::new_v4().to_string()
}

fn call(c: &NativeClient, req: Value) -> Value {
    serde_json::from_str(&c.execute(req.to_string()).unwrap()).unwrap()
}

#[track_caller]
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
        let dir = std::env::temp_dir().join(format!("smesh-binding-audit-{}", id()));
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

    fn cursor(&self) -> Value {
        call(&self.a, json!({"op":"cursor","group":self.group}))
    }

    fn epoch(&self) -> u64 {
        call(&self.a, json!({"op":"roster_state","group":self.group}))["epoch"]
            .as_u64()
            .unwrap()
    }

    fn snapshot(&self) -> Value {
        json!({
            "cursor": self.cursor(),
            "epoch": self.epoch(),
            "history": call(&self.a, json!({"op":"history","group":self.group}))["events"].clone(),
            "outbox": call(&self.a, json!({"op":"outbox"})),
        })
    }

    /// Read-only handle to the local SQLCipher profile (same passphrase).
    fn db(&self, name: &str) -> Connection {
        let c = Connection::open(self.dir.join(name)).unwrap();
        c.pragma_update(None, "key", PASS).unwrap();
        c.busy_timeout(std::time::Duration::from_secs(5)).unwrap();
        c
    }

    fn count(&self, sql: &str) -> i64 {
        self.db("a.db")
            .query_row(sql, params![self.group], |r| r.get(0))
            .unwrap()
    }

    fn meta_exists(&self, meta_key: &str) -> bool {
        self.db("a.db")
            .query_row(
                "SELECT EXISTS(SELECT 1 FROM app_meta WHERE key=?)",
                [meta_key],
                |r| r.get(0),
            )
            .unwrap()
    }

    /// No receipt or cursor evidence left behind by a rejected page on a fresh
    /// profile (rejection must roll the whole page back).
    fn assert_clean(&self, context: &str) {
        assert_eq!(
            self.count("SELECT count(*) FROM receipt_prefix WHERE group_id=?"),
            0,
            "{context}: receipt_prefix leaked"
        );
        assert_eq!(
            self.count("SELECT count(*) FROM receipt_suffix WHERE group_id=?"),
            0,
            "{context}: receipt_suffix leaked"
        );
        assert_eq!(
            self.count("SELECT count(*) FROM device_confirmations WHERE group_id=?"),
            0,
            "{context}: device_confirmations leaked"
        );
        assert_eq!(
            self.count("SELECT count(*) FROM local_cursors WHERE group_id=?"),
            0,
            "{context}: local_cursors advanced"
        );
        assert_eq!(
            self.count("SELECT count(*) FROM received WHERE group_id=?"),
            0,
            "{context}: received rows leaked"
        );
    }
}

impl Drop for Pair {
    fn drop(&mut self) {
        let _ = std::fs::remove_dir_all(&self.dir);
    }
}

// --- v2 proof cannot stand in for a full v1 prefix -----------------------
//
// delivery_receipts::full_prefix_coordinates (src/delivery_receipts.rs:263-277)
// requires proof[0] == 1. accept() reads a v2 byte (line 292) only in the
// linked three-leaf suffix flow, never as a seq=1 full-prefix proof.
#[test]
fn v2_suffix_proof_cannot_prove_full_prefix_and_moves_nothing() {
    let p = Pair::new();
    let e1 = p.packet(&p.b, &p.bid, "first", 1);
    let e2 = p.packet(&p.b, &p.bid, "second", 2);
    p.ingest(&p.b, &e1);
    p.ingest(&p.b, &e2);
    let proof = p.proof();
    assert!(proof.is_string());

    let mut suffix = B64.decode(proof.as_str().unwrap()).unwrap();
    assert_eq!(suffix[0], 1, "fixture expects a v1 proof");
    suffix[0] = 2;
    let before = p.snapshot();
    reject(&p.a, &p.bundle(vec![e1, e2], json!(B64.encode(&suffix))));
    assert_eq!(p.snapshot(), before, "v2 proof changed state");
    p.assert_clean("v2 proof");
}

// --- outer epoch field --------------------------------------------------
//
// The page field is shape-checked (journal_bundle.rs:86), must equal the current
// group epoch (lib.rs:1083-1086) and is cross-checked against the epoch
// authenticated inside MLS (lib.rs:335-337). Mutating it, ciphertext unchanged,
// must reject.
#[test]
fn mutated_epoch_field_is_rejected_and_cannot_move_state() {
    let p = Pair::new();
    let e1 = p.packet(&p.b, &p.bid, "first", 1);
    let e2 = p.packet(&p.b, &p.bid, "second", 2);
    p.ingest(&p.b, &e1);
    p.ingest(&p.b, &e2);
    let proof = p.proof();
    let before = p.snapshot();
    assert_eq!(before["epoch"], json!(1));

    for wrong in [0_u64, 2, 99] {
        let mut bad = e1.clone();
        bad["epoch"] = json!(wrong);
        reject(&p.a, &p.bundle(vec![bad, e2.clone()], proof.clone()));
        assert_eq!(p.snapshot(), before, "epoch={wrong} changed state");
        p.assert_clean("epoch mutation");
    }

    // The same page with the true epoch still imports: the rejection is the
    // mutated field, not a broken fixture.
    assert_eq!(
        call(&p.a, p.bundle(vec![e1, e2], proof)),
        json!({"seq":2,"duplicate":false})
    );
}

// --- kind 1 -> 3 --------------------------------------------------------
//
// kind participates in shape validation (journal_bundle.rs:89-98), the ingest
// kind gate (lib.rs:1046), the persisted own envelope match (lib.rs:1059-1063)
// and the MLS content type in process (lib.rs:920, 946). A text cannot become a
// Commit and therefore cannot move the MLS epoch.
#[test]
fn text_cannot_be_upgraded_to_commit_kind() {
    let p = Pair::new();
    let text = p.packet(&p.b, &p.bid, "plain text", 1);
    p.ingest(&p.b, &text);
    let proof = p.proof();
    let before = p.snapshot();

    // Peer text relabelled as a commit: sender != actor, so shape validation
    // refuses any kind 3 that the peer "committed".
    let mut as_commit = text.clone();
    as_commit["kind"] = json!(3);
    reject(&p.a, &p.bundle(vec![as_commit], proof.clone()));
    assert_eq!(p.snapshot(), before, "text->commit changed state");

    // Forged self-update: kind 3 + sender = actor, but there is no persisted
    // outgoing row with this id, so the own-envelope branch fails (lib.rs:1053).
    let mut forged = text.clone();
    forged["kind"] = json!(3);
    forged["sender"] = p.aid.clone();
    forged["id"] = json!(id());
    reject(&p.a, &p.bundle(vec![forged], proof));
    assert_eq!(p.snapshot(), before, "forged self-update changed state");
    assert!(!p.meta_exists(&format!("queued-epochs:{}", p.group)));
    p.assert_clean("forged self-update");
}

// --- kind 3 -> 1 --------------------------------------------------------
//
// A genuine self-update echo downgraded to application text is rejected: the
// retained `received` envelope and the outgoing record both pin kind 3
// (lib.rs:1017-1036 replay equality, lib.rs:1059-1063 own envelope). The epoch
// must not move on the rejected page.
#[test]
fn commit_echo_cannot_be_downgraded_to_text_kind() {
    let p = Pair::new();
    let update = {
        let mut u = call(&p.a, json!({"op":"stage_rekey","group":p.group,"id":id()}));
        u["seq"] = json!(2);
        u["sender"] = p.aid.clone();
        u.as_object_mut().unwrap().remove("group");
        u
    };
    // Both devices advance through seq 1 (peer text) and seq 2 (a's genuine
    // self-update), so a's retained `received` rows and outgoing echo cover 2.
    let text = p.packet(&p.b, &p.bid, "filler", 1);
    p.ingest(&p.a, &text);
    p.ingest(&p.b, &text);
    p.ingest(&p.b, &update);
    p.ingest(&p.a, &update);
    assert_eq!(p.epoch(), 2, "a must have merged its own self-update");
    let proof = p.proof();
    assert_eq!(
        proof.as_str().map(str::len),
        Some(120),
        "expected a v1 proof"
    );
    let epoch_before = p.epoch();
    let before = p.snapshot();

    let mut as_text = update.clone();
    as_text["kind"] = json!(1);
    reject(&p.a, &p.bundle(vec![as_text], proof.clone()));
    assert_eq!(p.epoch(), epoch_before, "commit->text moved epoch");
    assert_eq!(p.snapshot(), before, "commit->text changed other state");

    // A foreign committer on a kind-3 echo is *not* refused by the page-shape
    // guard: `a` already ingested this exact commit as its own echo at seq 2, so
    // the retained `received` row pins `sender`, and the re-labelled packet is
    // rejected by replay equality (lib.rs:1017-1036, "sequence payload
    // changed"), not by `journal_bundle.rs:91-95`. Verified experimentally by
    // removing that guard: this case still fails on replay equality. The
    // genuinely shape-bound case — a peer commit on a clean profile — is covered
    // by `peer_commit_page_is_rejected_by_shape_guard` below.
    let mut foreign = update.clone();
    foreign["sender"] = p.bid.clone();
    reject(&p.a, &p.bundle(vec![foreign], proof));
    assert_eq!(p.epoch(), epoch_before, "foreign committer moved epoch");
}

// --- kind 3 from the peer is refused by the page-shape guard -----------
//
// On a *clean* local profile the only thing standing between a genuine peer
// self-update and acceptance is `journal_bundle.rs:89-98` (`Some(3) if
// sender == actor`). Removing that condition (widening to `Some(3)`) makes this
// page import and advance the MLS epoch — verified experimentally. This is the
// test that fails when the shape guard is removed; the re-labelled `foreign`
// case above does not, because replay equality catches it first.
#[test]
fn peer_commit_page_is_rejected_by_shape_guard() {
    let p = Pair::new();
    let text = p.packet(&p.b, &p.bid, "before peer update", 1);
    let mut commit = call(&p.b, json!({"op":"stage_rekey","group":p.group,"id":id()}));
    commit["seq"] = json!(2);
    commit["sender"] = p.bid.clone();
    commit.as_object_mut().unwrap().remove("group");
    p.ingest(&p.b, &text);
    p.ingest(&p.b, &commit);
    let proof = p.proof();
    assert!(proof.is_string());
    assert_eq!(
        call(&p.b, json!({"op":"roster_state","group":p.group}))["epoch"],
        json!(2),
        "peer must have merged its genuine self-update"
    );

    let before = p.snapshot();
    reject(&p.a, &p.bundle(vec![text, commit], proof));
    assert_eq!(p.snapshot(), before, "peer commit page changed state");
    assert_eq!(p.epoch(), 1, "peer commit advanced local MLS epoch");
    p.assert_clean("peer commit page");
}

// --- sender switch ------------------------------------------------------
//
// MLS authenticates the credential identity (lib.rs:339-344) and process
// enforces the message sender (lib.rs:925); the own path matches the persisted
// outgoing envelope by id/sender (lib.rs:1050-1073). Switching sender must
// reject in both directions.
#[test]
fn sender_switch_is_rejected_for_peer_and_own_text() {
    // Peer text re-labelled as the local actor: no outgoing row exists for it.
    let p = Pair::new();
    let peer_text = p.packet(&p.b, &p.bid, "from peer", 1);
    p.ingest(&p.b, &peer_text);
    let before = p.snapshot();
    let mut as_actor = peer_text.clone();
    as_actor["sender"] = p.aid.clone();
    reject(&p.a, &p.bundle(vec![as_actor], p.proof()));
    assert_eq!(p.snapshot(), before, "peer->actor sender changed state");
    p.assert_clean("peer sender mutation");

    // Own text re-labelled as the peer: MLS sender is the actor, so process
    // refuses the mismatch (lib.rs:342-344).
    let p = Pair::new();
    let own_text = p.packet(&p.a, &p.aid, "from actor", 1);
    p.ingest(&p.b, &own_text);
    let before = p.snapshot();
    let mut as_peer = own_text.clone();
    as_peer["sender"] = p.bid.clone();
    reject(&p.a, &p.bundle(vec![as_peer], p.proof()));
    assert_eq!(p.snapshot(), before, "actor->peer sender changed state");
    p.assert_clean("own sender mutation");
}

// --- whole page shifted by +1 ------------------------------------------
//
// Positions are checked against the local cursor and the signed terminal
// (journal_bundle.rs:59-70, 82). A uniform +1 shift cannot fake a continuation
// and must not advance the cursor.
#[test]
fn whole_page_shift_by_one_is_rejected_without_cursor_advance() {
    let p = Pair::new();
    let e1 = p.packet(&p.b, &p.bid, "first", 1);
    let e2 = p.packet(&p.b, &p.bid, "second", 2);
    p.ingest(&p.b, &e1);
    p.ingest(&p.b, &e2);
    let proof = p.proof();
    let before = p.snapshot();

    let mut shifted1 = e1.clone();
    shifted1["seq"] = json!(2);
    let mut shifted2 = e2.clone();
    shifted2["seq"] = json!(3);
    reject(&p.a, &p.bundle(vec![shifted1, shifted2], proof.clone()));
    assert_eq!(p.snapshot(), before, "shifted page changed state");
    assert_eq!(p.cursor()["seq"], json!(0));
    p.assert_clean("shifted page");

    assert_eq!(call(&p.a, p.bundle(vec![e1, e2], proof))["seq"], json!(2));
}

// --- page longer than the signed terminal ------------------------------
//
// The second half of the continuity guard, `start + len - 1 == terminal`
// (journal_bundle.rs:65-70), is load-bearing and has no duplicate layer: with it
// removed, a 2-event page carrying a *genuine* terminal-1 proof is accepted,
// imports both events and pushes local_cursors to 2 while the response claims
// seq 1 (verified experimentally). Without the mutation the page is rejected
// here and the cursor stays 0.
#[test]
fn page_longer_than_signed_terminal_is_rejected_without_cursor_advance() {
    let p = Pair::new();
    let e1 = p.packet(&p.b, &p.bid, "first", 1);
    let e2 = p.packet(&p.b, &p.bid, "second", 2);
    // The peer ingests only e1, so its signed terminal is 1.
    p.ingest(&p.b, &e1);
    let proof = p.proof();
    assert!(proof.is_string());
    let before = p.snapshot();

    // Both genuine events, but a proof that only covers the prefix up to 1.
    reject(&p.a, &p.bundle(vec![e1.clone(), e2], proof.clone()));
    assert_eq!(p.snapshot(), before, "over-long page changed state");
    assert_eq!(
        p.cursor()["seq"],
        json!(0),
        "cursor advanced on over-long page"
    );
    p.assert_clean("over-long page");

    // The exact terminal page still imports to 1.
    assert_eq!(call(&p.a, p.bundle(vec![e1], proof))["seq"], json!(1));
    assert_eq!(p.cursor()["seq"], json!(1));
}

// --- application text cannot move queued-epochs / epoch ----------------
//
// queued-epochs:* is written only on an authenticated kind=3 transition using
// the MLS group epochs (lib.rs:1092-1102, queued_epoch.rs:17-27), never from
// the page's outer `epoch` field. An application-only page cannot create it.
#[test]
fn application_only_page_cannot_create_or_move_queued_epochs() {
    let p = Pair::new();
    let span_key = format!("queued-epochs:{}", p.group);
    let e1 = p.packet(&p.b, &p.bid, "plain application", 1);
    p.ingest(&p.b, &e1);
    let proof = p.proof();

    assert!(!p.meta_exists(&span_key), "fixture already has a span");
    let epoch_before = p.epoch();
    let before = p.snapshot();

    let mut tampered = e1.clone();
    tampered["epoch"] = json!(99);
    reject(&p.a, &p.bundle(vec![tampered], proof.clone()));
    assert_eq!(p.snapshot(), before);
    assert!(!p.meta_exists(&span_key), "tampered page created a span");

    // A genuine application-only page advances the cursor but leaves the MLS
    // epoch, the queued span and the linked-suffix table untouched.
    assert_eq!(call(&p.a, p.bundle(vec![e1], proof))["seq"], json!(1));
    assert_eq!(p.epoch(), epoch_before, "application page moved epoch");
    assert!(!p.meta_exists(&span_key), "application page created a span");
    assert_eq!(
        p.count("SELECT count(*) FROM receipt_suffix WHERE group_id=?"),
        0,
        "two-leaf page created suffix rows"
    );
}

// --- verified revocation survives rejection ---------------------------
//
// remember_device_revocations is a separate trusted path (lib.rs:559-588); the
// import only reads revocation/pin state (journal_bundle.rs:56, lib.rs:1082).
// A rejected genuine page must not roll the revocation back.
#[test]
fn verified_revocation_survives_rejected_valid_page() {
    let p = Pair::new();
    let e1 = p.packet(&p.b, &p.bid, "before revocation", 1);
    p.ingest(&p.b, &e1);
    let page = p.bundle(vec![e1], p.proof());

    call(
        &p.a,
        json!({"op":"remember_device_revocations","actor":p.aid,"devices":[p.bid]}),
    );
    let revoked_key = format!("revoked-device:{}", p.bid.as_str().unwrap());
    assert!(p.meta_exists(&revoked_key));

    reject(&p.a, &page);
    assert!(
        p.meta_exists(&revoked_key),
        "revocation rolled back on reject"
    );
    assert_eq!(p.cursor()["seq"], json!(0), "cursor moved on reject");

    let key = call(&p.b, json!({"op":"identity"}))["public_key"].clone();
    assert_eq!(
        call(
            &p.a,
            json!({"op":"peer_key_status","identity":p.bid,"public_key":key})
        )["status"],
        "changed"
    );

    // A retry cannot launder the revocation either.
    reject(&p.a, &page);
    assert!(p.meta_exists(&revoked_key));
    p.assert_clean("post-revocation retry");
}

// --- rejection leaves no receipt or cursor residue --------------------
//
// The page is fully processed (receipt_prefix, local_cursors, received, incoming)
// and only then fails at the terminal receipt (journal_bundle.rs:140-143,
// delivery_receipts.rs:336-341). One SQLCipher transaction must roll it all back.
#[test]
fn rejected_page_leaves_no_receipt_rows_and_no_cursor() {
    let p = Pair::new();
    let e1 = p.packet(&p.b, &p.bid, "first", 1);
    let e2 = p.packet(&p.b, &p.bid, "second", 2);
    p.ingest(&p.b, &e1);
    p.ingest(&p.b, &e2);
    let proof = p.proof();

    let mut forged = B64.decode(proof.as_str().unwrap()).unwrap();
    *forged.last_mut().unwrap() ^= 1; // valid coordinates, bad Ed25519 signature
    let before = p.snapshot();
    reject(&p.a, &p.bundle(vec![e1, e2], json!(B64.encode(&forged))));
    assert_eq!(p.snapshot(), before, "bad receipt changed observable state");
    p.assert_clean("bad terminal receipt");
}

// --- positive control: what a valid page actually commits -------------
//
// Documents the covered side effects: local_cursors equals the signed terminal,
// receipt_prefix chains one row per event, receipt_suffix stays empty in the
// two-leaf subset, and no queued-epochs span is created.
#[test]
fn accepted_page_commits_only_terminal_bound_evidence() {
    let p = Pair::new();
    let e1 = p.packet(&p.b, &p.bid, "first", 1);
    let e2 = p.packet(&p.b, &p.bid, "second", 2);
    p.ingest(&p.b, &e1);
    p.ingest(&p.b, &e2);
    let proof = p.proof();

    assert_eq!(
        call(&p.a, p.bundle(vec![e1.clone(), e2.clone()], proof.clone())),
        json!({"seq":2,"duplicate":false})
    );
    assert_eq!(p.cursor()["seq"], json!(2));
    assert_eq!(p.cursor()["cursor"], json!(""));
    assert_eq!(p.cursor()["cursorVerified"], json!(false));
    assert_eq!(
        p.count("SELECT count(*) FROM receipt_prefix WHERE group_id=?"),
        2
    );
    assert_eq!(
        p.count("SELECT seq FROM device_confirmations WHERE group_id=?"),
        2
    );
    assert_eq!(
        p.count("SELECT count(*) FROM receipt_suffix WHERE group_id=?"),
        0
    );
    assert_eq!(
        p.count("SELECT count(*) FROM local_cursors WHERE group_id=?"),
        1
    );
    assert!(!p.meta_exists(&format!("queued-epochs:{}", p.group)));

    // Exact replay ending at the terminal is idempotent.
    assert_eq!(
        call(&p.a, p.bundle(vec![e1, e2], proof)),
        json!({"seq":2,"duplicate":true})
    );
}

// --- accepted imports never change membership --------------------------
//
// Invariant: for every *accepted* page, roster membership equals the initial
// set. A genuine kind=3 self-update page legitimately advances the MLS epoch
// (experiment: epoch 1 -> 2, members unchanged), so this test asserts the
// stable set, not the epoch.
//
// NOTE (audit finding): removing the final guard
// `final_group.is_active() && roster::members(&final_group)? == initial`
// (journal_bundle.rs:134-138) does *not* make this test fail, because no page
// that changes membership is reachable in the two-leaf subset:
//   * a genuine Remove commit deactivates its recipient, which then cannot
//     produce a v1 proof (`delivery_receipts::issue` returns Null for an
//     inactive group, delivery_receipts.rs:216), and
//   * a roster transition is blocked earlier by `!roster::reserved`
//     (journal_bundle.rs:57) and, once saved, by the shape guard
//     `!roster::has_id` (journal_bundle.rs:92-96).
// The only accepted kind=3 page is a persisted self-update, which preserves
// membership. This guard is therefore defense-in-depth; the test still pins the
// observable invariant (members stay stable across a self-update advance).
#[test]
fn accepted_self_update_page_preserves_membership() {
    let p = Pair::new();
    let update = {
        let mut u = call(&p.a, json!({"op":"stage_rekey","group":p.group,"id":id()}));
        u["seq"] = json!(2);
        u["sender"] = p.aid.clone();
        u.as_object_mut().unwrap().remove("group");
        u
    };
    let text = p.packet(&p.b, &p.bid, "filler", 1);
    p.ingest(&p.b, &text);
    p.ingest(&p.b, &update);
    let proof = p.proof();
    let initial = call(&p.a, json!({"op":"roster_state","group":p.group}))["members"].clone();
    assert_eq!(initial.as_array().map(Vec::len), Some(2));

    call(&p.a, p.bundle(vec![text, update], proof));
    let after = call(&p.a, json!({"op":"roster_state","group":p.group}))["members"].clone();
    assert_eq!(after, initial, "accepted import changed membership");
    assert_eq!(p.epoch(), 2, "self-update should advance the MLS epoch");
}
