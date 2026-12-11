//! Reactions are authenticated MLS application events, separate from message history.
//! The latest per-device revision wins; tombstones prevent reordered resurrection.
use super::*;

const TYPE: &str = "message_reaction";
const EMOJI: &[&str] = &[
    "", "🔥", "❤️", "👍", "😂", "👏", "🎉", "🤝", "🙏", "😮", "💯", "🙂", "😢",
];

pub(super) fn schema(db: &Connection) -> Result<()> {
    let migration = db.unchecked_transaction()?;
    let db = &migration;
    let has_ids: bool = db.query_row(
        "SELECT EXISTS(SELECT 1 FROM sqlite_schema WHERE name='message_reaction_ids')",
        [],
        |r| r.get(0),
    )?;
    db.execute_batch("CREATE TABLE IF NOT EXISTS message_reaction_ids(group_id TEXT NOT NULL,id TEXT NOT NULL,PRIMARY KEY(group_id,id));
        CREATE TABLE IF NOT EXISTS message_reactions(
        group_id TEXT NOT NULL,id TEXT NOT NULL,target TEXT NOT NULL,target_sender TEXT NOT NULL,
        actor TEXT NOT NULL,revision INTEGER NOT NULL,emoji TEXT NOT NULL,event TEXT NOT NULL,
        own INTEGER NOT NULL,PRIMARY KEY(group_id,id),
        UNIQUE(group_id,target,target_sender,actor,revision));
        CREATE INDEX IF NOT EXISTS reaction_target ON message_reactions(group_id,target,target_sender,actor,revision);")?;
    if !has_ids {
        db.execute(
            "INSERT OR IGNORE INTO message_reaction_ids SELECT group_id,id FROM message_reactions",
            [],
        )?;
    }
    migration.commit()?;
    Ok(())
}

pub(super) fn is_action(event: &Value) -> bool {
    event["type"] == TYPE
}

fn validate(event: &Value) -> Result<()> {
    ensure!(
        is_action(event) && event["version"] == 1,
        "unsupported reaction version"
    );
    uuid::Uuid::parse_str(s(event, "id")?)?;
    uuid::Uuid::parse_str(s(&event["target"], "id")?)?;
    ensure!(
        event["id"] != event["target"]["id"],
        "reaction targets itself"
    );
    ensure!(
        !s(&event["target"], "sender")?.is_empty() && s(&event["target"], "sender")?.len() <= 256,
        "invalid target sender"
    );
    ensure!(EMOJI.contains(&s(event, "emoji")?), "unsupported reaction");
    ensure!(
        event["revision"].as_i64().is_some_and(|r| r > 0),
        "invalid reaction revision"
    );
    ensure!(
        event
            .as_object()
            .context("reaction object")?
            .keys()
            .all(|k| matches!(
                k.as_str(),
                "type" | "version" | "group" | "id" | "sender" | "target" | "revision" | "emoji"
            )),
        "unexpected reaction fields"
    );
    ensure!(
        event["target"].as_object().context("target object")?.len() == 2,
        "unexpected target fields"
    );
    Ok(())
}

fn require_target(db: &Connection, group: &str, target: &Value) -> Result<()> {
    local_reply(db, group, &json!({"replyTo":target}))?;
    Ok(())
}

pub(super) fn receive(db: &Connection, event: &Value, own: bool) -> Result<Value> {
    validate(event)?;
    let group = s(event, "group")?;
    let id = s(event, "id")?;
    let collision: bool = db.query_row("SELECT EXISTS(SELECT 1 FROM incoming WHERE group_id=?1 AND id=?2 UNION ALL SELECT 1 FROM authored WHERE group_id=?1 AND id=?2)", params![group,id], |r|r.get(0))?;
    ensure!(!collision, "reaction id belongs to a message");
    // Payload compaction must not let a hostile sender reuse a control ID as
    // visible text. These ID-only tombstones follow the journal's retention.
    let inserted = db.execute(
        "INSERT OR IGNORE INTO message_reaction_ids VALUES(?,?)",
        params![group, id],
    )?;
    if inserted == 0 {
        ensure!(!own, "reaction id already used");
        let existing: Option<String> = db
            .query_row(
                "SELECT event FROM message_reactions WHERE group_id=? AND id=?",
                params![group, id],
                |r| r.get(0),
            )
            .optional()?;
        if let Some(raw) = existing {
            ensure!(
                serde_json::from_str::<Value>(&raw)? == *event,
                "reaction id content changed"
            );
        }
        let mut ignored = event.clone();
        ignored["ignored"] = json!(true);
        return Ok(ignored);
    }
    if !own {
        let latest: Option<i64> = db.query_row(
            "SELECT max(revision) FROM message_reactions WHERE group_id=? AND target=? AND target_sender=? AND actor=?",
            params![group,s(&event["target"],"id")?,s(&event["target"],"sender")?,s(event,"sender")?], |r|r.get(0))?;
        // Stale or equivocal revisions cannot change an accepted state. They
        // remain authenticated no-op controls so a hostile peer cannot wedge
        // the contiguous delivery cursor just by repeating an old revision.
        if latest.is_some_and(|r| r >= event["revision"].as_i64().unwrap()) {
            let mut ignored = event.clone();
            ignored["ignored"] = json!(true);
            return Ok(ignored);
        }
        let known: bool = db.query_row("SELECT EXISTS(SELECT 1 FROM incoming WHERE group_id=?1 AND id=?2 AND json_extract(event,'$.sender')=?3 UNION ALL SELECT 1 FROM authored WHERE group_id=?1 AND id=?2 AND json_extract(event,'$.sender')=?3)",params![group,s(&event["target"],"id")?,s(&event["target"],"sender")?],|r|r.get(0))?;
        if !known && latest.is_none() {
            let orphans: i64 = db.query_row("SELECT count(*) FROM (SELECT 1 FROM message_reactions r WHERE r.group_id=?1 AND r.own=0 AND NOT EXISTS (SELECT 1 FROM incoming i WHERE i.group_id=r.group_id AND i.id=r.target AND json_extract(i.event,'$.sender')=r.target_sender UNION ALL SELECT 1 FROM authored a WHERE a.group_id=r.group_id AND a.id=r.target AND json_extract(a.event,'$.sender')=r.target_sender) LIMIT 256)",[group],|r|r.get(0))?;
            if orphans >= 256 {
                let mut ignored = event.clone();
                ignored["ignored"] = json!(true);
                return Ok(ignored);
            }
        }
        // Keep one current state, including an empty-emoji tombstone, for each
        // remote actor and target. Outbound events remain for exact retry and
        // durable outbox re-encryption. MLS and received retain wire replay guards.
        db.execute("DELETE FROM message_reactions WHERE group_id=? AND target=? AND target_sender=? AND actor=? AND own=0", params![group,s(&event["target"],"id")?,s(&event["target"],"sender")?,s(event,"sender")?])?;
    }
    db.execute(
        "INSERT INTO message_reactions VALUES(?,?,?,?,?,?,?,?,?)",
        params![
            group,
            id,
            s(&event["target"], "id")?,
            s(&event["target"], "sender")?,
            s(event, "sender")?,
            event["revision"].as_i64().unwrap(),
            s(event, "emoji")?,
            event.to_string(),
            own
        ],
    )?;
    Ok(event.clone())
}

pub(super) fn queue(
    db: &Connection,
    p: &Provider,
    signer: &SignatureKeyPair,
    identity: &str,
    req: &Value,
) -> Result<Value> {
    let group = s(req, "group")?;
    let id = s(req, "id")?;
    uuid::Uuid::parse_str(id)?;
    ensure!(
        !roster::has_id(db, group, id)?,
        "id reserved for a roster change"
    );
    let prior: Option<(String,String)> = db.query_row("SELECT o.envelope,r.event FROM outgoing o JOIN message_reactions r USING(group_id,id) WHERE o.group_id=? AND o.id=? AND r.own=1", params![group,id], |r|Ok((r.get(0)?,r.get(1)?))).optional()?;
    if let Some((envelope, event)) = prior {
        let event: Value = serde_json::from_str(&event)?;
        ensure!(
            event["target"] == req["target"] && event["emoji"] == req["emoji"],
            "reaction retry changed"
        );
        return Ok(serde_json::from_str(&envelope)?);
    }
    require_target(db, group, &req["target"])?;
    ensure!(EMOJI.contains(&s(req, "emoji")?), "unsupported reaction");
    let mut mls = load_group(p, group)?;
    ensure!(
        !local_pending::blocked(db, &mls)? && !roster::reserved(db, group)?,
        "reaction trust transition pending"
    );
    check_group(db, &mls)?;
    let revision: i64 = db.query_row("SELECT coalesce(max(revision),0) FROM message_reactions WHERE group_id=? AND target=? AND target_sender=? AND actor=?", params![group,s(&req["target"],"id")?,s(&req["target"],"sender")?,identity], |r|r.get(0))?;
    let revision = revision
        .checked_add(1)
        .context("reaction revision exhausted")?;
    let event = json!({"type":TYPE,"version":1,"group":group,"id":id,"sender":identity,"target":req["target"],"revision":revision,"emoji":req["emoji"]});
    validate(&event)?;
    let message = mls.create_message(p, signer, &serde_json::to_vec(&event)?)?;
    let envelope = json!({"group":group,"id":id,"epoch":mls.epoch().as_u64(),"kind":1,"ciphertext":suite_policy::CIPHERTEXT.encode(&message.tls_serialize_detached()?)?});
    db.execute(
        "INSERT INTO outgoing(group_id,id,envelope,status) VALUES(?,?,?,'queued')",
        params![group, id, envelope.to_string()],
    )?;
    receive(db, &event, true)?;
    Ok(envelope)
}

pub(super) fn summary(db: &Connection, group: &str, target: &Value) -> Result<Value> {
    require_target(db, group, target)?;
    projection(db, group, target)
}

fn projection(db: &Connection, group: &str, target: &Value) -> Result<Value> {
    let mut query = db.prepare("SELECT r.emoji,count(*),max(r.actor=?4) FROM message_reactions r
        WHERE r.group_id=?1 AND r.target=?2 AND r.target_sender=?3 AND r.emoji<>''
        AND NOT EXISTS(SELECT 1 FROM message_reactions n WHERE n.group_id=r.group_id
            AND n.target=r.target AND n.target_sender=r.target_sender AND n.actor=r.actor AND n.revision>r.revision)
        GROUP BY r.emoji ORDER BY r.emoji")?;
    let reactions = query.query_map(params![group,s(target,"id")?,s(target,"sender")?,meta(db,"identity")?], |r|Ok(json!({"emoji":r.get::<_,String>(0)?,"count":r.get::<_,i64>(1)?,"own":r.get::<_,bool>(2)?})))?.collect::<rusqlite::Result<Vec<_>>>()?;
    let pending: bool = db.query_row("SELECT EXISTS(SELECT 1 FROM message_reactions r JOIN outgoing o USING(group_id,id) WHERE r.group_id=? AND r.target=? AND r.target_sender=? AND r.own=1 AND o.status IN ('queued','held','local_pending'))",params![group,s(target,"id")?,s(target,"sender")?],|r|r.get(0))?;
    Ok(json!({"reactions":reactions,"reactionsPending":pending}))
}

pub(super) fn decorate(db: &Connection, group: &str, entries: &mut [Value]) -> Result<()> {
    let any: bool = db.query_row(
        "SELECT EXISTS(SELECT 1 FROM message_reactions WHERE group_id=?)",
        [group],
        |r| r.get(0),
    )?;
    if !any {
        for event in entries {
            event["reactions"] = json!([]);
            event["reactionsPending"] = json!(false);
        }
        return Ok(());
    }
    for event in entries {
        let summary = projection(
            db,
            group,
            &json!({"id":event["id"],"sender":event["sender"]}),
        )?;
        event["reactions"] = summary["reactions"].clone();
        event["reactionsPending"] = summary["reactionsPending"].clone();
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    fn command(db: &Connection, req: Value) -> Value {
        serde_json::from_str(&transact(db, &req).unwrap()).unwrap()
    }

    // Deliberately hostile but legitimately enrolled sender: bypass only its
    // application serializer, never MLS authentication or the recipient path.
    fn malicious_message(db: &Connection, event: &Value) -> Value {
        let tx = db.unchecked_transaction().unwrap();
        let provider = Provider {
            crypto: RustCrypto::default(),
            storage: SqliteStorageProvider::new(&tx),
        };
        let public = B64.decode(meta(&tx, "public").unwrap()).unwrap();
        let signer =
            SignatureKeyPair::read(provider.storage(), &public, SUITE.signature_algorithm())
                .unwrap();
        let mut group = load_group(&provider, "AB").unwrap();
        let message = group
            .create_message(&provider, &signer, &serde_json::to_vec(event).unwrap())
            .unwrap();
        let ciphertext = suite_policy::CIPHERTEXT
            .encode(&message.tls_serialize_detached().unwrap())
            .unwrap();
        tx.commit().unwrap();
        json!({"op":"process","group":"AB","id":event["id"],"sender":"bob","epoch":group.epoch().as_u64(),"kind":1,"ciphertext":ciphertext})
    }

    #[test]
    fn authenticated_sender_cannot_spoof_actor_or_project_a_wrong_target_author() {
        let a = open_store(":memory:", "reaction-negative-test-passphrase").unwrap();
        let b = open_store(":memory:", "reaction-negative-test-passphrase").unwrap();
        let ak = command(&a, json!({"op":"init","identity":"alice"}));
        let bk = command(&b, json!({"op":"init","identity":"bob"}));
        command(
            &a,
            json!({"op":"pin","identity":"bob","public_key":bk["public_key"],"confirmed":true}),
        );
        command(
            &b,
            json!({"op":"pin","identity":"alice","public_key":ak["public_key"],"confirmed":true}),
        );
        command(&a, json!({"op":"create","group":"AB"}));
        let kp = command(&b, json!({"op":"keypackage"}));
        let welcome = command(
            &a,
            json!({"op":"add","group":"AB","keypackage":kp["keypackage"]}),
        );
        command(
            &b,
            json!({"op":"join","group":"AB","welcome":welcome["welcome"]}),
        );
        let original = command(
            &a,
            json!({"op":"queue","group":"AB","id":uuid::Uuid::new_v4().to_string(),"text":"source"}),
        );
        command(
            &b,
            json!({"op":"process","group":"AB","ciphertext":original["ciphertext"]}),
        );
        let target = json!({"id":original["id"],"sender":"alice"});
        let valid = json!({"type":TYPE,"version":1,"id":uuid::Uuid::new_v4().to_string(),"group":"AB","sender":"bob","target":target,"revision":1,"emoji":"👍"});
        for (field, value) in [
            ("sender", json!("alice")),
            ("version", json!(2)),
            ("revision", json!(0)),
            ("emoji", json!("invalid")),
            ("group", json!("other")),
        ] {
            let mut forged = valid.clone();
            forged[field] = value;
            let packet = malicious_message(&b, &forged);
            assert!(transact(&a, &packet).is_err(), "accepted forged {field}");
            assert_eq!(summary(&a, "AB", &target).unwrap()["reactions"], json!([]));
        }
        let mut wrong_author = valid.clone();
        wrong_author["target"]["sender"] = json!("bob");
        command(&a, malicious_message(&b, &wrong_author));
        assert_eq!(summary(&a, "AB", &target).unwrap()["reactions"], json!([]));
        let mut real = valid;
        real["id"] = json!(uuid::Uuid::new_v4().to_string());
        command(&a, malicious_message(&b, &real));
        assert_eq!(
            summary(&a, "AB", &target).unwrap()["reactions"],
            json!([{"emoji":"👍","count":1,"own":false}])
        );
        let mut equivocal = real.clone();
        equivocal["id"] = json!(uuid::Uuid::new_v4().to_string());
        equivocal["emoji"] = json!("🔥");
        assert_eq!(
            command(&a, malicious_message(&b, &equivocal))["ignored"],
            true
        );
        assert_eq!(
            summary(&a, "AB", &target).unwrap()["reactions"],
            json!([{"emoji":"👍","count":1,"own":false}])
        );
        let mut over_budget = Value::Null;
        for _ in 0..257 {
            let mut orphan = real.clone();
            orphan["id"] = json!(uuid::Uuid::new_v4().to_string());
            orphan["target"]["id"] = json!(uuid::Uuid::new_v4().to_string());
            let packet = malicious_message(&b, &orphan);
            // Keep the final over-budget event for the actual journal ingress.
            if over_budget.is_null()
                && a.query_row("SELECT count(*) FROM message_reactions", [], |r| {
                    r.get::<_, i64>(0)
                })
                .unwrap()
                    >= 257
            {
                over_budget = packet;
            } else {
                command(&a, packet);
            }
        }
        assert!(!over_budget.is_null());
        over_budget["op"] = json!("ingest");
        over_budget["seq"] = json!(1);
        assert_eq!(command(&a, over_budget)["event"]["ignored"], true);
        let mut replacement = real.clone();
        replacement["id"] = json!(uuid::Uuid::new_v4().to_string());
        replacement["revision"] = json!(2);
        replacement["emoji"] = json!("");
        let mut next = malicious_message(&b, &replacement);
        next["op"] = json!("ingest");
        next["seq"] = json!(2);
        command(&a, next);
        assert_eq!(command(&a, json!({"op":"cursor","group":"AB"}))["seq"], 2);
        assert_eq!(summary(&a, "AB", &target).unwrap()["reactions"], json!([]));
        assert_eq!(
            a.query_row("SELECT count(*) FROM message_reactions", [], |r| r
                .get::<_, i64>(0))
                .unwrap(),
            257
        );
        let reused = json!({"id":real["id"],"sender":"bob","group":"AB","text":"forged text reusing compacted control ID"});
        assert!(transact(&a, &malicious_message(&b, &reused)).is_err());
        assert_eq!(
            command(&a, json!({"op":"timeline","group":"AB"}))["messages"]
                .as_array()
                .unwrap()
                .len(),
            1
        );
        let request = json!({"op":"reaction_queue","group":"AB","id":uuid::Uuid::new_v4().to_string(),"target":target,"emoji":"🙏"});
        b.execute_batch("CREATE TEMP TRIGGER fail_reaction BEFORE INSERT ON message_reactions BEGIN SELECT RAISE(ABORT,'injected reaction persistence failure'); END;").unwrap();
        assert!(transact(&b, &request).is_err());
        assert_eq!(
            b.query_row("SELECT count(*) FROM outgoing", [], |r| r.get::<_, i64>(0))
                .unwrap(),
            0
        );
        b.execute_batch("DROP TRIGGER fail_reaction").unwrap();
        let queued = command(&b, request);
        command(
            &a,
            json!({"op":"process","group":"AB","ciphertext":queued["ciphertext"]}),
        );
    }
}
