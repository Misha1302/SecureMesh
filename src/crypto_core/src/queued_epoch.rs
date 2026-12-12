//! Rebuild eligible application envelopes only after contiguous sync has
//! processed the old epoch (including every accepted own echo).
use super::*;
use std::collections::HashMap;

pub(super) fn span(db: &Connection, gid: &str) -> Result<Option<(u64, u64)>> {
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

// A contiguous verified Remove narrows the audience. Crossing an Add or a
// manual membership change breaks this interval. A durable HTTP ACK alone
// cannot establish which earlier outgoing messages already have journal echoes.
pub(super) fn record_recovery_remove(db: &Connection, gid: &str, old: u64, new: u64) -> Result<()> {
    record_update(db, gid, old, new)?;
    let (start, _) = span(db, gid)?.context("missing recovery interval")?;
    db.execute(
        "UPDATE outgoing SET status='queued' WHERE group_id=?1 AND status='held' AND seq IS NULL
         AND json_extract(envelope,'$.epoch') BETWEEN ?2 AND ?3
         AND json_extract(envelope,'$.kind')=1 AND EXISTS (
             SELECT 1 FROM authored a WHERE a.group_id=?1 AND a.id=outgoing.id UNION ALL SELECT 1 FROM message_reactions r WHERE r.group_id=?1 AND r.id=outgoing.id AND r.own=1 UNION ALL SELECT 1 FROM message_mutations m WHERE m.group_id=?1 AND m.id=outgoing.id AND m.own=1)",
        params![gid, i64::try_from(start)?, i64::try_from(old)?],
    )?;
    Ok(())
}

pub(super) fn refresh(
    db: &Connection,
    p: &Provider,
    signer: &SignatureKeyPair,
    envelopes: &mut Vec<Value>,
) -> Result<(std::collections::BTreeSet<String>, bool)> {
    let mut groups = HashMap::new();
    let mut held = std::collections::BTreeSet::new();
    let mut reordered = false;
    for mut envelope in std::mem::take(envelopes) {
        let gid = s(&envelope, "group")?.to_owned();
        let entry = groups.entry(gid.clone());
        let (group, span, quarantined) = match entry {
            std::collections::hash_map::Entry::Occupied(e) => e.into_mut(),
            std::collections::hash_map::Entry::Vacant(e) => {
                let group = load_group(p, &gid)?;
                let quarantined = roster::group_quarantined(db, &group)?;
                e.insert((group, span(db, &gid)?, quarantined))
            }
        };
        if *quarantined {
            held.insert(gid);
            continue;
        }
        if envelope["kind"] != 1 {
            envelopes.push(envelope);
            continue;
        }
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
        // Rebuild only locally authored content, including authenticated reaction events.
        let raw: Option<String> = db
            .query_row(
                "SELECT event FROM authored WHERE group_id=?1 AND id=?2 UNION ALL SELECT event FROM message_reactions WHERE group_id=?1 AND id=?2 AND own=1 UNION ALL SELECT event FROM message_mutations WHERE group_id=?1 AND id=?2 AND own=1",
                params![gid, id],
                |r| r.get(0),
            )
            .optional()?;
        let Some(raw) = raw else {
            held.insert(gid);
            continue;
        };
        let original: Value = serde_json::from_str(&raw)?;
        let mut payload = if message_actions::is_action(&original)
            || message_mutations::is_action(&original)
        {
            original.clone()
        } else {
            json!({"group":gid,"id":id,"sender":s(&original,"sender")?,"text":s(&original,"text")?})
        };
        ensure!(
            original["group"] == gid
                && original["id"] == id
                && original["sender"] == meta(db, "identity")?,
            "authored message mismatch"
        );
        if let Some(reply) = original.get("replyTo") {
            payload["replyTo"] = reply.clone();
        }
        if let Some(reference) = original.get("forwardFrom") {
            payload["forwardFrom"] = reference.clone();
        }
        if original.get("attachment").is_some() {
            payload["attachment"] = attachments::descriptor(db, &gid, &id)?;
        }
        let msg = group.create_message(p, signer, &serde_json::to_vec(&payload)?)?;
        envelope["ciphertext"] =
            json!(suite_policy::CIPHERTEXT.encode(&msg.tls_serialize_detached()?)?);
        envelope["epoch"] = json!(current);
        // A fresh epoch can already contain user-composed ciphertext. Its MLS
        // generations precede this replacement, even if its authored rows are
        // newer. Reposition only the dispatch row, preserving chat history.
        let serialized = serde_json::to_string(&envelope)?;
        let moved = db.execute(
            "UPDATE outgoing SET rowid=(SELECT max(rowid)+1 FROM outgoing), envelope=?1
             WHERE group_id=?2 AND id=?3 AND status='queued' AND EXISTS (
               SELECT 1 FROM outgoing later WHERE later.group_id=?2 AND later.status='queued'
                 AND later.rowid>outgoing.rowid AND json_extract(later.envelope,'$.epoch')=?4)",
            params![serialized, gid, id, i64::try_from(current)?],
        )?;
        if moved != 0 {
            // The caller selected its ratchet window before the move.
            reordered = true;
            continue;
        }
        db.execute(
            "UPDATE outgoing SET envelope=? WHERE group_id=? AND id=? AND status='queued'",
            params![serialized, gid, id],
        )?;
        envelopes.push(envelope);
    }
    Ok((held, reordered))
}
