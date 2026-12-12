//! Reconcile an MLS application message received off-server with the server journal.
//! Store only its authenticated metadata alongside the existing encrypted history.
use super::*;

// Bound unreconciled off-server delivery, independently of total chat history.
// Accepted messages are retained until authenticated journal reconciliation.
const MAX_PENDING_MESSAGES: i64 = 256;

// A contiguous MLS self-update can legitimately replace queued ciphertext after
// another transport delivered it. Authenticate the replacement before consuming
// the new sender generation and retain the original local history and timestamp.
fn match_envelope(
    db: &Connection,
    provider: &Provider,
    group: &str,
    packet: &Value,
    prior: &Value,
    current: &Value,
) -> Result<()> {
    if prior == current {
        return Ok(());
    }
    let old = prior["epoch"].as_u64().context("missing earlier epoch")?;
    let new = current["epoch"].as_u64().context("missing current epoch")?;
    ensure!(
        prior["id"] == current["id"]
            && prior["sender"] == current["sender"]
            && prior["kind"] == 1
            && current["kind"] == 1
            && queued_epoch::span(db, group)?
                .is_some_and(|(start, end)| end == new && (start..end).contains(&old)),
        "conflicting envelope"
    );
    let mut mls = load_group(provider, group)?;
    ensure!(
        mls.is_active() && mls.epoch().as_u64() == new,
        "wrong current epoch"
    );
    check_group(db, &mls)?;
    let (processed, sender) = open_mls_message(provider, &mut mls, packet)?;
    ensure!(current["sender"] == sender, "sender changed");
    let ProcessedMessageContent::ApplicationMessage(app) = processed.into_content() else {
        bail!("expected text");
    };
    let event: Value = serde_json::from_slice(&app.into_bytes())?;
    let saved: String = db.query_row(
        "SELECT event FROM incoming WHERE group_id=? AND id=?",
        params![group, s(current, "id")?],
        |row| row.get(0),
    )?;
    let mut expected: Value = serde_json::from_str(&saved)?;
    expected
        .as_object_mut()
        .context("invalid stored text")?
        .remove("localTimeMs");
    ensure!(event == expected, "changed logical message");
    Ok(())
}

pub(super) fn reconcile(
    db: &Connection,
    provider: &Provider,
    packet: &Value,
    envelope: &Value,
) -> Result<bool> {
    let group = s(packet, "group")?;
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
    let mls = load_group(provider, group)?;
    ensure!(
        mls.is_active() && envelope["epoch"].as_u64() == Some(mls.epoch().as_u64()),
        "journal epoch mismatch"
    );
    check_group(db, &mls)?;
    match_envelope(
        db,
        provider,
        group,
        packet,
        &serde_json::from_str(&prior)?,
        envelope,
    )?;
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
    let prior: Option<(String, bool)> = db.query_row(
        "SELECT envelope,1 FROM direct_pending WHERE group_id=?1 AND id=?2 UNION ALL
         SELECT envelope,0 FROM received WHERE group_id=?1 AND json_extract(envelope,'$.id')=?2 LIMIT 1",
        params![group,id], |row| Ok((row.get(0)?,row.get(1)?)),
    ).optional()?;
    if let Some((prior, pending)) = prior {
        let prior: Value = serde_json::from_str(&prior)?;
        if prior != metadata {
            ensure!(pending, "conflicting journaled envelope");
            match_envelope(db, provider, group, packet, &prior, &metadata)?;
            db.execute(
                "UPDATE direct_pending SET envelope=? WHERE group_id=? AND id=?",
                params![metadata.to_string(), group, id],
            )?;
        }
        let text: bool = db.query_row(
            "SELECT EXISTS(SELECT 1 FROM incoming WHERE group_id=? AND id=?
             AND json_extract(event,'$.sender')=? AND json_type(event,'$.text')='text'
             AND json_type(event,'$.attachment') IS NULL)",
            params![group, id, peer],
            |row| row.get(0),
        )?;
        ensure!(text, "expected stored text");
        let receipt = direct_receipts::issue(db, provider, group, peer, epoch, id, &raw)?;
        return Ok(json!({"duplicate":true,"deviceReceipt":receipt}));
    }
    // Backpressure before consuming an MLS generation. Exact authenticated
    // duplicates above remain ACK-able at capacity, including after restart.
    let pending: i64 = db.query_row("SELECT count(*) FROM direct_pending", [], |r| r.get(0))?;
    ensure!(
        pending < MAX_PENDING_MESSAGES,
        "direct reconciliation backlog full"
    );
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
            && event.get("type").is_none(),
        "expected text"
    );
    db.execute(
        "INSERT INTO direct_pending(group_id,id,envelope) VALUES(?,?,?)",
        params![group, id, metadata.to_string()],
    )?;
    let receipt = direct_receipts::issue(db, provider, group, peer, epoch, id, &raw)?;
    Ok(json!({"received":true,"deviceReceipt":receipt}))
}
