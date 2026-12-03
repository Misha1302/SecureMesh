//! Rebuild eligible application envelopes only after contiguous sync has
//! processed the old epoch (including every accepted own echo).
use super::*;
use std::collections::HashMap;

fn span(db: &Connection, gid: &str) -> Result<Option<(u64, u64)>> {
    let raw: Option<String> = db
        .query_row(
            "SELECT value FROM app_meta WHERE key=?",
            [format!("queued-epochs:{gid}")],
            |r| r.get(0),
        )
        .optional()?;
    Ok(raw.map(|v| serde_json::from_str(&v)).transpose()?)
}

pub(super) fn record_update(db: &Connection, gid: &str, old: u64, new: u64) -> Result<()> {
    ensure!(old.checked_add(1) == Some(new), "unexpected MLS epoch");
    let start = span(db, gid)?
        .filter(|(_, end)| *end == old)
        .map_or(old, |(start, _)| start);
    set_meta(
        db,
        &format!("queued-epochs:{gid}"),
        &serde_json::to_string(&(start, new))?,
    )
}

pub(super) fn refresh(
    db: &Connection,
    p: &Provider,
    signer: &SignatureKeyPair,
    envelopes: &mut Vec<Value>,
) -> Result<std::collections::BTreeSet<String>> {
    let mut groups = HashMap::new();
    let mut held = std::collections::BTreeSet::new();
    for mut envelope in std::mem::take(envelopes) {
        if envelope["kind"] != 1 {
            envelopes.push(envelope);
            continue;
        }
        let gid = s(&envelope, "group")?.to_owned();
        let entry = groups.entry(gid.clone());
        let (group, span) = match entry {
            std::collections::hash_map::Entry::Occupied(e) => e.into_mut(),
            std::collections::hash_map::Entry::Vacant(e) => {
                e.insert((load_group(p, &gid)?, span(db, &gid)?))
            }
        };
        let epoch = envelope["epoch"].as_u64().context("missing epoch")?;
        let current = group.epoch().as_u64();
        if group.is_active() && epoch == current {
            envelopes.push(envelope);
            continue;
        }
        if !group.is_active()
            || !span.is_some_and(|(start, end)| end == current && (start..end).contains(&epoch))
            || group.pending_commit().is_some()
            || roster::reserved(db, &gid)?
        {
            held.insert(gid);
            continue;
        }
        check_group(db, group)?;
        let id = s(&envelope, "id")?.to_owned();
        // Only ordinary locally authored messages have an authored record.
        let raw: Option<String> = db
            .query_row(
                "SELECT event FROM authored WHERE group_id=? AND id=?",
                params![gid, id],
                |r| r.get(0),
            )
            .optional()?;
        let Some(raw) = raw else {
            held.insert(gid);
            continue;
        };
        let original: Value = serde_json::from_str(&raw)?;
        let mut payload = json!({"group":gid,"id":id,"sender":s(&original,"sender")?,"text":s(&original,"text")?});
        ensure!(
            original["group"] == gid
                && original["id"] == id
                && original["sender"] == meta(db, "identity")?,
            "authored message mismatch"
        );
        if let Some(reply) = original.get("replyTo") {
            payload["replyTo"] = reply.clone();
        }
        if original.get("attachment").is_some() {
            payload["attachment"] = attachments::descriptor(db, &gid, &id)?;
        }
        let msg = group.create_message(p, signer, &serde_json::to_vec(&payload)?)?;
        envelope["ciphertext"] = json!(B64.encode(msg.tls_serialize_detached()?));
        envelope["epoch"] = json!(current);
        db.execute(
            "UPDATE outgoing SET envelope=? WHERE group_id=? AND id=? AND status='queued'",
            params![serde_json::to_string(&envelope)?, gid, id],
        )?;
        envelopes.push(envelope);
    }
    Ok(held)
}
