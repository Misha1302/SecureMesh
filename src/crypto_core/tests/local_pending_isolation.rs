//! A verified revocation parks only the affected group's outgoing text. Every
//! other group of the same client must keep sending and receiving, and the
//! parked text must never surface before a canonical, audience-narrowing epoch
//! transition is journaled.
use securemesh_crypto::api::NativeClient;
use serde_json::{json, Value};
use std::path::PathBuf;
use uuid::Uuid;

const PASS: &str = "test-only local pending isolation pass";
fn id() -> String {
    Uuid::new_v4().to_string()
}
fn call(c: &NativeClient, req: Value) -> Value {
    serde_json::from_str(&c.execute(req.to_string()).unwrap()).unwrap()
}

/// Three independent devices. `owner` shares G1 with `peer` and G2 with
/// `other`, so the two groups are disjoint in membership.
struct Mesh {
    dir: PathBuf,
    owner: NativeClient,
    other: NativeClient,
    oid: Value,
    pid: Value,
    cid: Value,
    g1: String,
    g2: String,
}
impl Mesh {
    fn new() -> Self {
        let dir = std::env::temp_dir().join(format!("smesh-local-pending-{}", id()));
        std::fs::create_dir(&dir).unwrap();
        let open = |name| {
            NativeClient::open(dir.join(name).to_string_lossy().into_owned(), PASS.into()).unwrap()
        };
        let (owner, peer, other) = (open("owner.db"), open("peer.db"), open("other.db"));
        let oid = call(&owner, json!({"op":"init","identity":id()}));
        let pid = call(&peer, json!({"op":"init","identity":id()}));
        let cid = call(&other, json!({"op":"init","identity":id()}));
        let pin_sets: [(&NativeClient, &Value, Vec<&Value>); 3] = [
            (&owner, &oid, vec![&pid, &cid]),
            (&peer, &pid, vec![&oid]),
            (&other, &cid, vec![&oid]),
        ];
        for (client, self_id, peers) in pin_sets {
            call(
                client,
                json!({"op":"profile_put","profile":{"deviceId":self_id["identity"],"trustState":"DEVICE_TRUSTED"}}),
            );
            for peer in peers {
                call(
                    client,
                    json!({"op":"pin","identity":peer["identity"],"public_key":peer["public_key"],"confirmed":true}),
                );
            }
        }
        let g1 = id();
        let g2 = id();
        for (group, member) in [(&g1, &peer), (&g2, &other)] {
            call(&owner, json!({"op":"create","group":group}));
            let kp = call(member, json!({"op":"keypackage"}));
            let welcome = call(
                &owner,
                json!({"op":"add","group":group,"keypackage":kp["keypackage"]}),
            );
            call(
                member,
                json!({"op":"join","group":group,"welcome":welcome["welcome"]}),
            );
        }
        Self {
            dir,
            owner,
            other,
            oid: oid["identity"].clone(),
            pid: pid["identity"].clone(),
            cid: cid["identity"].clone(),
            g1,
            g2,
        }
    }
    fn outbox(&self) -> Value {
        call(
            &self.owner,
            json!({"op":"outbox","dispatch":true,"protectedHandoff":true}),
        )
    }
}
impl Drop for Mesh {
    fn drop(&mut self) {
        let _ = std::fs::remove_dir_all(&self.dir);
    }
}

#[test]
fn parked_group_does_not_block_other_group_delivery() {
    let m = Mesh::new();

    // Property 1: two independent two-leaf MLS groups on the same client.
    for (group, mate) in [(&m.g1, &m.pid), (&m.g2, &m.cid)] {
        let state = call(&m.owner, json!({"op":"roster_state","group":group}));
        let devices = state["members"]
            .as_array()
            .unwrap()
            .iter()
            .map(|member| member["device"].clone())
            .collect::<Vec<_>>();
        assert_eq!(devices.len(), 2, "two-leaf group {group}");
        assert!(devices.contains(&m.oid));
        assert!(devices.contains(mate));
    }

    // G1: a verified revocation of the peer's device parks outgoing text.
    call(
        &m.owner,
        json!({"op":"record_device_revocation_intent","actor":m.oid,"devices":[m.pid]}),
    );
    call(
        &m.owner,
        json!({"op":"remember_device_revocations","actor":m.oid,"devices":[m.pid]}),
    );
    let parked_request = json!({"op":"queue","group":m.g1,"id":id(),"text":"parked G1 text"});
    let parked = call(&m.owner, parked_request.clone());
    // Property 2: the G1 composition is parked, not encrypted.
    assert_eq!(parked["localPending"], true);
    assert_eq!(parked["group"], m.g1);
    assert!(parked.get("ciphertext").is_none());
    let pending_before = call(&m.owner, json!({"op":"outbox"}))["localPendingCount"]
        .as_i64()
        .unwrap();
    assert!(pending_before >= 1);
    let dispatch = m.outbox();
    assert_eq!(dispatch["messages"], json!([]));
    assert_eq!(dispatch["heldGroups"], json!([m.g1]));

    // G2: the same client still composes an ordinary encrypted envelope.
    let g2_request = json!({"op":"queue","group":m.g2,"id":id(),"text":"G2 works while G1 parked"});
    let g2_queued = call(&m.owner, g2_request.clone());
    // Property 3: G2 gets a real ciphertext envelope, not a placeholder.
    assert!(g2_queued["localPending"].is_null());
    assert!(g2_queued["ciphertext"]
        .as_str()
        .is_some_and(|c| !c.is_empty()));
    assert_eq!(g2_queued["epoch"].as_u64(), Some(1));
    let dispatch = m.outbox();
    // Property 6: the parked G1 group is held in the same response that still
    // carries the G2 message.
    assert_eq!(dispatch["heldGroups"], json!([m.g1]));
    let messages = dispatch["messages"].as_array().unwrap();
    assert_eq!(messages.len(), 1);
    assert_eq!(messages[0]["id"], g2_queued["id"]);
    assert_eq!(messages[0]["group"], m.g2);
    assert!(!messages.iter().any(|msg| msg["group"] == m.g1));

    // G2: the peer's incoming message is ingested while G1 stays parked.
    let incoming = call(
        &m.other,
        json!({"op":"queue","group":m.g2,"id":id(),"text":"incoming G2 while G1 parked"}),
    );
    let mut packet = incoming.clone();
    packet["op"] = json!("ingest");
    packet["group"] = json!(m.g2);
    packet["sender"] = m.cid.clone();
    packet["seq"] = json!(1);
    packet["cursor"] = json!("real-test-server-cursor");
    let ingested = call(&m.owner, packet);
    // Property 4: the G2 event is decrypted into history and timeline.
    assert_eq!(ingested["event"]["id"], incoming["id"]);
    let history = call(&m.owner, json!({"op":"history","group":m.g2}));
    assert!(history["events"]
        .as_array()
        .unwrap()
        .iter()
        .any(
            |event| event["id"] == incoming["id"] && event["text"] == "incoming G2 while G1 parked"
        ));
    let timeline = call(&m.owner, json!({"op":"timeline","group":m.g2}));
    let entry = timeline["messages"]
        .as_array()
        .unwrap()
        .iter()
        .find(|event| event["id"] == incoming["id"])
        .expect("G2 incoming message appears in timeline");
    assert_eq!(entry["own"], false);
    assert_eq!(entry["status"], "received");

    // Property 5: repeated dispatch keeps the parked G1 queue byte-identical
    // in count and never emits its envelope, while G2 keeps flowing.
    for _ in 0..3 {
        let repeat = m.outbox();
        assert_eq!(repeat["heldGroups"], json!([m.g1]));
        assert!(!repeat["messages"]
            .as_array()
            .unwrap()
            .iter()
            .any(|msg| msg["group"] == m.g1));
        assert_eq!(
            call(&m.owner, json!({"op":"outbox"}))["localPendingCount"],
            json!(pending_before)
        );
    }
    // The parked placeholder is stable across retries (idempotent parking).
    assert_eq!(call(&m.owner, parked_request), parked);
}
