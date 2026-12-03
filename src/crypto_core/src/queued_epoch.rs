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
    envelopes: &mut [Value],
) -> Result<()> {
    let mut spans = HashMap::new();
    for envelope in envelopes {
        if envelope["kind"] != 1 {
            continue;
        }
        let gid = s(envelope, "group")?.to_owned();
        if !spans.contains_key(&gid) {
            spans.insert(gid.clone(), span(db, &gid)?);
        }
        let Some((start, end)) = spans[&gid] else {
            continue;
        };
        let epoch = envelope["epoch"].as_u64().context("missing epoch")?;
        if !(start..end).contains(&epoch) {
            continue;
        }
        let mut group = load_group(p, &gid)?;
        if group.epoch().as_u64() != end
            || !group.is_active()
            || group.pending_commit().is_some()
            || roster::reserved(db, &gid)?
        {
            continue;
        }
        check_group(db, &group)?;
        let id = s(envelope, "id")?.to_owned();
        // Only ordinary locally authored messages have an authored record.
        let raw: Option<String> = db
            .query_row(
                "SELECT event FROM authored WHERE group_id=? AND id=?",
                params![gid, id],
                |r| r.get(0),
            )
            .optional()?;
        let Some(raw) = raw else {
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
        envelope["epoch"] = json!(end);
        db.execute(
            "UPDATE outgoing SET envelope=? WHERE group_id=? AND id=? AND status='queued'",
            params![serde_json::to_string(envelope)?, gid, id],
        )?;
    }
    Ok(())
}
