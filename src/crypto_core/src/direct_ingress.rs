//! Reconcile an MLS application message received off-server with the server journal.
//! Store only its authenticated metadata alongside the existing encrypted history.
use super::*;

pub(super) fn reconcile(db: &Connection, group: &str, envelope: &Value) -> Result<bool> {
    let id = s(envelope, "id")?;
    let prior: Option<String> = db
        .query_row(
            "SELECT envelope FROM direct_pending WHERE group_id=? AND id=?",
            params![group, id],
            |row| row.get(0),
        )
        .optional()?;
    let Some(prior) = prior else {
        return Ok(false);
    };
    ensure!(
        serde_json::from_str::<Value>(&prior)? == *envelope,
        "conflicting envelope"
    );
    db.execute(
        "DELETE FROM direct_pending WHERE group_id=? AND id=?",
        params![group, id],
    )?;
    Ok(true)
}

pub(super) fn receive(
    db: &Connection,
    provider: &Provider,
    group: &str,
    peer: &str,
    epoch: u64,
    packet: &Value,
) -> Result<Value> {
    ensure!(
        packet["group"] == group && packet["epoch"] == epoch && packet["kind"] == 1,
        "wrong envelope context"
    );
    let id = s(packet, "id")?;
    uuid::Uuid::parse_str(id)?;
    let raw = suite_policy::CIPHERTEXT.decode(packet)?;
    ensure!(!raw.is_empty(), "missing ciphertext");
    let metadata = json!({"digest":B64.encode(Sha256::digest(&raw)),"sender":peer,"id":id,"epoch":epoch,"kind":1});
    let prior: Option<String> = db.query_row(
        "SELECT envelope FROM direct_pending WHERE group_id=?1 AND id=?2 UNION ALL
         SELECT envelope FROM received WHERE group_id=?1 AND json_extract(envelope,'$.id')=?2 LIMIT 1",
        params![group,id], |row| row.get(0),
    ).optional()?;
    if let Some(prior) = prior {
        ensure!(
            serde_json::from_str::<Value>(&prior)? == metadata,
            "conflicting envelope"
        );
        return Ok(json!({"duplicate":true}));
    }
    let event = execute(
        db,
        provider,
        &json!({"op":"process","group":group,"sender":peer,
        "epoch":epoch,"kind":1,"ciphertext":s(packet,"ciphertext")?}),
    )?;
    ensure!(
        event["id"] == id
            && event["text"].is_string()
            && event.get("attachment").is_none()
            && event["type"] != "call_control",
        "expected text"
    );
    db.execute(
        "INSERT INTO direct_pending(group_id,id,envelope) VALUES(?,?,?)",
        params![group, id, metadata.to_string()],
    )?;
    Ok(json!({"received":true}))
}
