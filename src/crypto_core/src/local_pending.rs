//! Durable composition while a verified group revocation prevents encryption.
//! Payloads remain in authored/SQLCipher; no MLS generation is allocated until
//! a canonical, audience-nonexpanding epoch transition has been journaled.
use super::*;
use std::collections::{BTreeMap, BTreeSet};

fn revoked(db: &Connection, gid: &str, device: &str) -> Result<bool> {
    Ok(roster::quarantined(db, gid, device)?
        || db.query_row(
            "SELECT EXISTS(SELECT 1 FROM app_meta WHERE key='revoked-device:' || ?)",
            [device],
            |r| r.get::<_, bool>(0),
        )?)
}

pub(super) fn blocked(db: &Connection, group: &MlsGroup) -> Result<bool> {
    let gid = std::str::from_utf8(group.group_id().as_slice())?;
    for device in roster::members(group)?.keys() {
        if revoked(db, gid, device)? {
            return Ok(true);
        }
    }
    Ok(false)
}

pub(super) fn park(db: &Connection, group: &MlsGroup, payload: &Value) -> Result<Value> {
    let gid = s(payload, "group")?;
    let id = s(payload, "id")?;
    let identity = s(payload, "sender")?;
    ensure!(
        group.is_active() && !revoked(db, gid, identity)?,
        "local device unavailable"
    );
    roster::check_recorded_members(db, group)?;
    let mut audience = roster::members(group)?;
    // Quarantined recipients are not part of the intended audience.
    for device in audience.keys().cloned().collect::<Vec<_>>() {
        if revoked(db, gid, &device)? {
            audience.remove(&device);
        }
    }
    let placeholder = json!({"group":gid,"id":id,"localPending":true});
    db.execute(
        "INSERT INTO outgoing(group_id,id,envelope,status) VALUES(?,?,?,'local_pending')",
        params![gid, id, placeholder.to_string()],
    )?;
    db.execute(
        "INSERT INTO local_pending_text(group_id,id,source_epoch,audience) VALUES(?,?,?,?)",
        params![
            gid,
            id,
            i64::try_from(group.epoch().as_u64())?,
            serde_json::to_string(&audience)?
        ],
    )?;
    Ok(placeholder)
}

pub(super) fn groups(db: &Connection) -> Result<BTreeSet<String>> {
    let mut query =
        db.prepare("SELECT DISTINCT group_id FROM outgoing WHERE status='local_pending'")?;
    let groups = query
        .query_map([], |r| r.get(0))?
        .collect::<rusqlite::Result<_>>()?;
    Ok(groups)
}

pub(super) fn count(db: &Connection) -> Result<i64> {
    Ok(db.query_row(
        "SELECT count(*) FROM outgoing WHERE status='local_pending'",
        [],
        |r| r.get(0),
    )?)
}

pub(super) fn prepare(db: &Connection, p: &Provider, signer: &SignatureKeyPair) -> Result<()> {
    // Do not fetch authored plaintext for blocked groups. The canonical span
    // lookup identifies candidates without walking their entire parked queue.
    let groups = db
        .prepare(
            "SELECT substr(m.key,length('queued-epochs:')+1) FROM app_meta m
         WHERE m.key GLOB 'queued-epochs:*' AND EXISTS(
           SELECT 1 FROM local_pending_text t
           WHERE t.group_id=substr(m.key,length('queued-epochs:')+1)
             AND t.source_epoch>=json_extract(m.value,'$[0]')
             AND t.source_epoch<json_extract(m.value,'$[1]'))
         ORDER BY m.key",
        )?
        .query_map([], |r| r.get::<_, String>(0))?
        .collect::<rusqlite::Result<Vec<_>>>()?;
    let mut budget = 32_i64;
    for gid in groups {
        if budget == 0 {
            break;
        }
        let mut group = load_group(p, &gid)?;
        let current = group.epoch().as_u64();
        let Some((start, end)) = queued_epoch::span(db, &gid)? else {
            continue;
        };
        if !group.is_active()
            || group.pending_commit().is_some()
            || roster::reserved(db, &gid)?
            || blocked(db, &group)?
            || end != current
        {
            continue;
        }
        let audience = roster::members(&group)?;
        if audience.len() < 2 {
            continue;
        }
        // Older ciphertext eligible for rebuilding must obtain its fresh MLS
        // generations first, otherwise this new composition reverses send order.
        let older: bool = db.query_row(
            "SELECT EXISTS(SELECT 1 FROM outgoing WHERE group_id=?1 AND status='queued'
             AND json_extract(envelope,'$.epoch')>=?2 AND json_extract(envelope,'$.epoch')<?3)",
            params![gid, i64::try_from(start)?, i64::try_from(end)?],
            |r| r.get(0),
        )?;
        if older {
            continue;
        }
        roster::check_change_members(db, &group, None)?;
        let mut query = db.prepare(
            "SELECT t.id,t.audience FROM local_pending_text t JOIN outgoing o USING(group_id,id)
             WHERE t.group_id=? AND t.source_epoch>=? AND t.source_epoch<? AND o.status='local_pending'
             ORDER BY o.rowid LIMIT ?",
        )?;
        let rows = query
            .query_map(
                params![gid, i64::try_from(start)?, i64::try_from(end)?, budget],
                |r| Ok((r.get::<_, String>(0)?, r.get::<_, String>(1)?)),
            )?
            .collect::<rusqlite::Result<Vec<_>>>()?;
        for (id, intended) in rows {
            budget -= 1;
            let intended: BTreeMap<String, Vec<u8>> = serde_json::from_str(&intended)?;
            if !audience
                .iter()
                .all(|(device, key)| intended.get(device) == Some(key))
            {
                // A mismatched audience is not eligible for automatic replay.
                db.execute("UPDATE outgoing SET status='held' WHERE group_id=? AND id=? AND status='local_pending'",params![gid,id])?;
                db.execute(
                    "DELETE FROM local_pending_text WHERE group_id=? AND id=?",
                    params![gid, id],
                )?;
                continue;
            }
            let original: String = db.query_row(
                "SELECT event FROM authored WHERE group_id=? AND id=?",
                params![gid, id],
                |r| r.get(0),
            )?;
            let original: Value = serde_json::from_str(&original)?;
            ensure!(
                original["group"] == gid
                    && original["id"] == id
                    && original["sender"] == meta(db, "identity")?
                    && original.get("attachment").is_none(),
                "local pending text mismatch"
            );
            let mut payload = json!({"id":id,"group":gid,"sender":s(&original,"sender")?,"text":s(&original,"text")?});
            if let Some(reply) = original.get("replyTo") {
                payload["replyTo"] = reply.clone();
            }
            if let Some(reference) = original.get("forwardFrom") {
                payload["forwardFrom"] = reference.clone();
            }
            let message = group.create_message(p, signer, &serde_json::to_vec(&payload)?)?;
            let envelope = json!({"group":gid,"id":id,"epoch":current,"kind":1,"ciphertext":suite_policy::CIPHERTEXT.encode(&message.tls_serialize_detached()?)?});
            // Allocate dispatch order at the end of existing MLS generations.
            ensure!(db.execute("UPDATE outgoing SET envelope=?,status='queued',rowid=(SELECT max(rowid)+1 FROM outgoing) WHERE group_id=? AND id=? AND status='local_pending'",params![envelope.to_string(),gid,id])? == 1,"local pending text changed");
            db.execute(
                "DELETE FROM local_pending_text WHERE group_id=? AND id=?",
                params![gid, id],
            )?;
        }
    }
    Ok(())
}
