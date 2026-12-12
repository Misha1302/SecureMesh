//! Author-device authenticated text edits and terminal, best-effort deletions.
//! Original MLS payloads stay immutable for ratchet/retry verification. All local
//! display readers use projections; deletion is not erasure of another copy.
use super::*;

pub(super) fn schema(db: &Connection) -> Result<()> {
    db.execute_batch("CREATE TABLE IF NOT EXISTS message_mutations(
        group_id TEXT NOT NULL,id TEXT NOT NULL,target TEXT NOT NULL,actor TEXT NOT NULL,
        revision INTEGER NOT NULL,deleted INTEGER NOT NULL,text TEXT NOT NULL,event TEXT NOT NULL,
        own INTEGER NOT NULL,PRIMARY KEY(group_id,id),UNIQUE(group_id,target,actor,revision));
        CREATE INDEX IF NOT EXISTS mutation_target ON message_mutations(group_id,target,actor,deleted DESC,revision DESC);")?;
    // Fixed table names only. Explicit rowid preserves existing history cursors.
    for table in ["authored", "incoming"] {
        db.execute_batch(&format!(
            "CREATE VIEW IF NOT EXISTS {table}_display AS
            SELECT a.rowid AS rowid,a.group_id,a.id,
            CASE WHEN m.id IS NULL THEN a.event ELSE
              json_set(a.event,'$.text',CASE WHEN m.deleted THEN '' ELSE m.text END,
                '$.edited',json(CASE WHEN m.deleted THEN 'false' ELSE 'true' END),
                '$.deleted',json(CASE WHEN m.deleted THEN 'true' ELSE 'false' END)) END AS event
            FROM {table} a LEFT JOIN message_mutations m ON m.group_id=a.group_id
              AND m.id=(SELECT n.id FROM message_mutations n WHERE n.group_id=a.group_id
                AND n.target=a.id AND n.actor=json_extract(a.event,'$.sender')
                AND json_type(a.event,'$.attachment') IS NULL
                ORDER BY n.deleted DESC,n.revision DESC LIMIT 1);"
        ))?;
    }
    Ok(())
}

pub(super) fn is_action(event: &Value) -> bool {
    event["type"] == "message_edit" || event["type"] == "message_delete"
}
fn validate(event: &Value) -> Result<()> {
    ensure!(
        is_action(event) && event["version"] == 1,
        "unsupported mutation"
    );
    uuid::Uuid::parse_str(s(event, "id")?)?;
    uuid::Uuid::parse_str(s(&event["target"], "id")?)?;
    ensure!(event["id"] != event["target"]["id"], "self mutation");
    ensure!(
        event["sender"] == event["target"]["sender"],
        "only original author may mutate text"
    );
    ensure!(
        event["revision"].as_i64().is_some_and(|r| r > 0),
        "invalid mutation revision"
    );
    let text = s(event, "text")?;
    ensure!(
        text.chars().count() <= 4000 && (event["type"] != "message_delete" || text.is_empty()),
        "invalid mutation text"
    );
    ensure!(
        event
            .as_object()
            .context("mutation object")?
            .keys()
            .all(|k| matches!(
                k.as_str(),
                "type" | "version" | "group" | "id" | "sender" | "target" | "revision" | "text"
            )),
        "unexpected mutation fields"
    );
    ensure!(
        event["target"]
            .as_object()
            .context("mutation target")?
            .len()
            == 2,
        "unexpected target fields"
    );
    Ok(())
}

pub(super) fn deleted(db: &Connection, group: &str, id: &str, sender: &str) -> Result<bool> {
    Ok(db.query_row("SELECT EXISTS(SELECT 1 FROM message_mutations WHERE group_id=? AND target=? AND actor=? AND deleted=1)",params![group,id,sender],|r|r.get(0))?)
}
fn ignored(event: &Value) -> Value {
    let mut e = event.clone();
    e["ignored"] = json!(true);
    e
}

pub(super) fn receive(db: &Connection, event: &Value, own: bool) -> Result<Value> {
    validate(event)?;
    let group = s(event, "group")?;
    let id = s(event, "id")?;
    let target = s(&event["target"], "id")?;
    let actor = s(event, "sender")?;
    let collision:bool=db.query_row("SELECT EXISTS(SELECT 1 FROM incoming WHERE group_id=?1 AND id=?2 UNION ALL SELECT 1 FROM authored WHERE group_id=?1 AND id=?2)",params![group,id],|r|r.get(0))?;
    ensure!(!collision, "mutation id belongs to a message");
    let inserted = db.execute(
        "INSERT OR IGNORE INTO message_reaction_ids VALUES(?,?)",
        params![group, id],
    )?;
    if inserted == 0 {
        ensure!(!own, "mutation id already used");
        let old: Option<String> = db
            .query_row(
                "SELECT event FROM message_mutations WHERE group_id=? AND id=?",
                params![group, id],
                |r| r.get(0),
            )
            .optional()?;
        if let Some(old) = old {
            ensure!(
                serde_json::from_str::<Value>(&old)? == *event,
                "mutation id changed"
            );
        }
        return Ok(ignored(event));
    }
    let known:Option<String>=db.query_row("SELECT event FROM incoming WHERE group_id=?1 AND id=?2 AND json_extract(event,'$.sender')=?3 UNION ALL SELECT event FROM authored WHERE group_id=?1 AND id=?2 AND json_extract(event,'$.sender')=?3",params![group,target,actor],|r|r.get(0)).optional()?;
    if let Some(raw) = known.as_ref() {
        let original: Value = serde_json::from_str(raw)?;
        if original.get("attachment").is_some() {
            return Ok(ignored(event));
        }
    }
    let latest:Option<(i64,bool)>=db.query_row("SELECT revision,deleted FROM message_mutations WHERE group_id=? AND target=? AND actor=? ORDER BY deleted DESC,revision DESC LIMIT 1",params![group,target,actor],|r|Ok((r.get(0)?,r.get(1)?))).optional()?;
    let is_delete = event["type"] == "message_delete";
    if !own {
        // Delete is terminal even when delivered before an earlier/later edit.
        if latest
            .is_some_and(|(r, d)| d || (!is_delete && r >= event["revision"].as_i64().unwrap()))
        {
            return Ok(ignored(event));
        }
        if known.is_none() && latest.is_none() {
            let orphans:i64=db.query_row("SELECT count(*) FROM (SELECT 1 FROM message_mutations m WHERE m.group_id=? AND m.own=0 AND NOT EXISTS(SELECT 1 FROM authored a WHERE a.group_id=m.group_id AND a.id=m.target AND json_extract(a.event,'$.sender')=m.actor UNION ALL SELECT 1 FROM incoming i WHERE i.group_id=m.group_id AND i.id=m.target AND json_extract(i.event,'$.sender')=m.actor) LIMIT 256)",[group],|r|r.get(0))?;
            if orphans >= 256 {
                return Ok(ignored(event));
            }
        }
        db.execute(
            "DELETE FROM message_mutations WHERE group_id=? AND target=? AND actor=? AND own=0",
            params![group, target, actor],
        )?;
    }
    db.execute(
        "INSERT INTO message_mutations VALUES(?,?,?,?,?,?,?,?,?)",
        params![
            group,
            id,
            target,
            actor,
            event["revision"].as_i64().unwrap(),
            is_delete,
            s(event, "text")?,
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
    let is_delete = req["op"] == "delete_queue";
    let text = if is_delete { "" } else { s(req, "text")? };
    // Exact retries work after a terminal local delete and after membership holds.
    let prior:Option<(String,String)>=db.query_row("SELECT o.envelope,m.event FROM outgoing o JOIN message_mutations m USING(group_id,id) WHERE o.group_id=? AND o.id=? AND m.own=1",params![group,id],|r|Ok((r.get(0)?,r.get(1)?))).optional()?;
    if let Some((envelope, raw)) = prior {
        let old: Value = serde_json::from_str(&raw)?;
        ensure!(
            old["target"] == req["target"]
                && old["text"] == text
                && (old["type"] == "message_delete") == is_delete,
            "mutation retry changed"
        );
        return Ok(serde_json::from_str(&envelope)?);
    }
    ensure!(
        !roster::has_id(db, group, id)?,
        "id reserved for roster change"
    );
    ensure!(
        req["target"]["sender"] == identity,
        "only original author may mutate text"
    );
    local_reply(db, group, &json!({"replyTo":req["target"]}))?;
    let target = s(&req["target"], "id")?;
    let raw: String = db.query_row(
        "SELECT event FROM authored WHERE group_id=? AND id=? AND json_extract(event,'$.sender')=?",
        params![group, target, identity],
        |r| r.get(0),
    )?;
    let original: Value = serde_json::from_str(&raw)?;
    ensure!(
        original.get("attachment").is_none(),
        "attachment mutations unsupported"
    );
    let mut mls = load_group(p, group)?;
    ensure!(
        !local_pending::blocked(db, &mls)? && !roster::reserved(db, group)?,
        "mutation trust transition pending"
    );
    check_group(db, &mls)?;
    let revision:i64=db.query_row("SELECT coalesce(max(revision),0) FROM message_mutations WHERE group_id=? AND target=? AND actor=?",params![group,target,identity],|r|r.get(0))?;
    let revision = revision
        .checked_add(1)
        .context("mutation revision exhausted")?;
    let event = json!({"type":if is_delete{"message_delete"}else{"message_edit"},"version":1,"group":group,"id":id,"sender":identity,"target":req["target"],"revision":revision,"text":text});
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

pub(super) fn decorate(db: &Connection, group: &str, events: &mut [Value]) -> Result<()> {
    let any: bool = db.query_row(
        "SELECT EXISTS(SELECT 1 FROM message_mutations WHERE group_id=?)",
        [group],
        |r| r.get(0),
    )?;
    for e in events {
        e["edited"] = json!(e["edited"].as_bool().unwrap_or(false));
        e["deleted"] = json!(e["deleted"].as_bool().unwrap_or(false));
        let pending = if any {
            match (e["id"].as_str(),e["sender"].as_str()) {
                (Some(id),Some(sender))=>db.query_row("SELECT EXISTS(SELECT 1 FROM message_mutations m JOIN outgoing o USING(group_id,id) WHERE m.group_id=? AND m.target=? AND m.actor=? AND m.own=1 AND o.status IN ('queued','held','local_pending'))",params![group,id,sender],|r|r.get::<_,bool>(0))?,
                _=>false, // Old imported display rows have no authenticated actor.
            }
        } else {
            false
        };
        e["mutationPending"] = json!(pending);
        if e["deleted"] == true {
            e["reactions"] = json!([]);
            e["reactionsPending"] = json!(false);
        }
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
        json!({"op":"process","group":"AB","id":event["id"],"sender":"alice","epoch":group.epoch().as_u64(),"kind":1,"ciphertext":ciphertext})
    }

    #[test]
    fn signed_wrong_author_reused_ids_and_direct_controls_are_rejected_atomically() {
        let a = open_store(":memory:", "mutation-negative-passphrase").unwrap();
        let b = open_store(":memory:", "mutation-negative-passphrase").unwrap();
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
        let source = command(
            &b,
            json!({"op":"queue","group":"AB","id":uuid::Uuid::new_v4().to_string(),"text":"bob source"}),
        );
        command(
            &a,
            json!({"op":"process","group":"AB","ciphertext":source["ciphertext"]}),
        );
        let forged = json!({"type":"message_delete","version":1,"id":uuid::Uuid::new_v4().to_string(),"group":"AB","sender":"alice","target":{"id":source["id"],"sender":"bob"},"revision":1,"text":""});
        assert!(transact(&b, &malicious_message(&a, &forged)).is_err());
        let source = command(
            &a,
            json!({"op":"queue","group":"AB","id":uuid::Uuid::new_v4().to_string(),"text":"alice source"}),
        );
        command(
            &b,
            json!({"op":"process","group":"AB","ciphertext":source["ciphertext"]}),
        );
        let base = json!({"type":"message_edit","version":1,"id":uuid::Uuid::new_v4().to_string(),"group":"AB","sender":"alice","target":{"id":source["id"],"sender":"alice"},"revision":1,"text":"first"});
        let mut spoof = base.clone();
        spoof["sender"] = json!("bob");
        spoof["target"]["sender"] = json!("bob");
        assert!(transact(&b, &malicious_message(&a, &spoof)).is_err());
        let first = malicious_message(&a, &base);
        command(&b, first);
        let mut equivocal = base.clone();
        equivocal["id"] = json!(uuid::Uuid::new_v4().to_string());
        equivocal["text"] = json!("equivocal");
        assert_eq!(
            command(&b, malicious_message(&a, &equivocal))["ignored"],
            true
        );
        let mut next = base.clone();
        next["revision"] = json!(2);
        next["id"] = json!(uuid::Uuid::new_v4().to_string());
        next["text"] = json!("next");
        let next_packet = malicious_message(&a, &next);
        // Direct text-only transport must roll back even a fully valid MLS mutation.
        {
            let tx = b.unchecked_transaction().unwrap();
            let p = Provider {
                crypto: RustCrypto::default(),
                storage: SqliteStorageProvider::new(&tx),
            };
            assert!(direct_ingress::receive(
                &tx,
                &p,
                "AB",
                "alice",
                next_packet["epoch"].as_u64().unwrap(),
                &next_packet
            )
            .is_err());
        }
        assert_eq!(command(&b, next_packet)["text"], "next");
        // Superseded control IDs remain reserved after payload compaction.
        let reused = json!({"id":base["id"],"group":"AB","sender":"alice","text":"not visible"});
        assert!(transact(&b, &malicious_message(&a, &reused)).is_err());
        let count: i64 = b
            .query_row(
                "SELECT count(*) FROM message_mutations WHERE group_id='AB'",
                [],
                |r| r.get(0),
            )
            .unwrap();
        assert_eq!(count, 1);
        let mut tomb = base.clone();
        tomb["type"] = json!("message_delete");
        tomb["text"] = json!("");
        tomb["id"] = json!(uuid::Uuid::new_v4().to_string());
        tomb["revision"] = json!(1);
        command(&b, malicious_message(&a, &tomb));
        assert_eq!(
            command(&b, json!({"op":"timeline","group":"AB"}))["messages"]
                .as_array()
                .unwrap()
                .iter()
                .find(|e| e["id"] == source["id"])
                .unwrap()["deleted"],
            true
        );
        // A failure to persist the action also rolls back outgoing ciphertext and MLS.
        a.execute_batch("CREATE TRIGGER fail_mutation BEFORE INSERT ON message_mutations BEGIN SELECT RAISE(FAIL,'fixture'); END;").unwrap();
        let req = json!({"op":"edit_queue","group":"AB","id":uuid::Uuid::new_v4().to_string(),"target":{"id":source["id"],"sender":"alice"},"text":"atomic"});
        assert!(transact(&a, &req).is_err());
        let count: i64 = a
            .query_row(
                "SELECT count(*) FROM outgoing WHERE id=?",
                [req["id"].as_str().unwrap()],
                |r| r.get(0),
            )
            .unwrap();
        assert_eq!(count, 0);
        a.execute_batch("DROP TRIGGER fail_mutation").unwrap();
        let retried = command(&a, req);
        command(
            &b,
            json!({"op":"process","group":"AB","ciphertext":retried["ciphertext"]}),
        );
    }
}
