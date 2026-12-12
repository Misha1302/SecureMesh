//! Transport-independent journal recovery; not an alternative ordering authority.
//! Only the independently pinned other leaf can attest the full ciphertext prefix.
//! Caller executes this operation inside the existing SQLCipher/OpenMLS transaction.
use super::*;

const MAX_EVENTS: usize = 32;
const MAX_CIPHERTEXT_BYTES: usize = 256 * 1024;

fn canonical_uuid(value: &str) -> Result<()> {
    ensure!(
        uuid::Uuid::parse_str(value)?.to_string() == value,
        "noncanonical journal identifier"
    );
    Ok(())
}

pub(super) fn import(db: &Connection, p: &Provider, req: &Value) -> Result<Value> {
    let (identity, _) = trusted_handoff_owner(db)?;
    let actor = s(req, "actor")?;
    ensure!(identity == actor, "wrong journal actor");
    canonical_uuid(actor)?;
    let gid = s(req, "group")?;
    canonical_uuid(gid)?;
    // The file-based local API also supplies the passphrase to open SQLCipher.
    ensure!(
        req.as_object()
            .context("invalid page")?
            .keys()
            .all(|k| matches!(
                k.as_str(),
                "op" | "actor" | "group" | "events" | "deviceProof" | "passphrase"
            )),
        "unsupported journal page field"
    );
    let events = req["events"].as_array().context("missing journal events")?;
    ensure!(
        (1..=MAX_EVENTS).contains(&events.len()),
        "invalid journal page length"
    );
    let proof = s(req, "deviceProof")?;
    let (peer, terminal) = delivery_receipts::full_prefix_coordinates(proof)?;
    ensure!(
        peer != identity && terminal > 0,
        "invalid journal receipt coordinates"
    );

    let group = load_group(p, gid)?;
    let initial = roster::members(&group)?;
    ensure!(
        group.is_active()
            && initial.len() == 2
            && initial.contains_key(actor)
            && initial.contains_key(&peer),
        "existing two-leaf journal group required"
    );
    roster::check_change_members(db, &group, None)?;
    ensure!(!roster::reserved(db, gid)?, "roster transition pending");

    let last: i64 = db.query_row(
        "SELECT coalesce((SELECT seq FROM local_cursors WHERE group_id=?),0)",
        [gid],
        |row| row.get(0),
    )?;
    let start = events[0]["seq"].as_i64().context("missing sequence")?;
    ensure!(
        start > 0
            && (last.checked_add(1) == Some(start) || terminal == last)
            && start.checked_add(events.len() as i64 - 1) == Some(terminal),
        "journal page must continue or replay the local terminal prefix"
    );

    // Validate the page shape and resource budget before consuming MLS secrets.
    let mut total = 0;
    for (i, e) in events.iter().enumerate() {
        ensure!(
            e.as_object().context("invalid journal event")?.len() == 6
                && ["seq", "id", "sender", "epoch", "kind", "ciphertext"]
                    .iter()
                    .all(|k| e.get(k).is_some()),
            "unsupported journal event field"
        );
        ensure!(e["seq"].as_i64() == start.checked_add(i as i64), "SYNC_GAP");
        canonical_uuid(s(e, "id")?)?;
        let sender = s(e, "sender")?;
        ensure!(sender == actor || sender == peer, "unknown journal sender");
        ensure!(e["epoch"].is_u64(), "missing epoch");
        // Remote Commit IDs aren't authenticated inside MLS. Only existing
        // local self-update echoes have an exact locally persisted envelope.
        match e["kind"].as_i64() {
            Some(1) => (),
            Some(3) if sender == actor => {
                ensure!(
                    !roster::has_id(db, gid, s(e, "id")?)?,
                    "unsupported roster echo"
                );
            }
            _ => bail!("unsupported journal kind"),
        }
        let raw = suite_policy::CIPHERTEXT.decode(e)?;
        ensure!(!raw.is_empty(), "journal requires full ciphertext");
        total += raw.len();
        ensure!(total <= MAX_CIPHERTEXT_BYTES, "journal page too large");
    }

    for e in events {
        let mut packet = e.clone();
        packet["group"] = json!(gid);
        packet["op"] = json!("ingest");
        // A receipt proves a journal prefix, not a server cursor token. Leave
        // token empty on advance; normal transport can reconcile later.
        let result = execute(db, p, &packet)?;
        if e["kind"] == 1 {
            ensure!(
                result["event"]["type"] != "call_control",
                "unsupported journal control"
            );
            // Ingest authenticated the MLS sender/body and exact journal digest.
            // Durable action IDs also cover compacted or ignored revisions,
            // which must not block recovery of later text in the same prefix.
            // Never infer action support from untrusted outer fields.
            let supported: bool = db.query_row(
                "SELECT (EXISTS(SELECT 1 FROM incoming WHERE group_id=?1 AND id=?2
                    AND json_extract(event,'$.sender')=?3 AND json_type(event,'$.text')='text'
                    AND json_type(event,'$.attachment') IS NULL
                    UNION ALL SELECT 1 FROM authored WHERE group_id=?1 AND id=?2
                    AND json_extract(event,'$.sender')=?3 AND json_type(event,'$.text')='text'
                    AND json_type(event,'$.attachment') IS NULL)
                    OR EXISTS(SELECT 1 FROM message_reaction_ids WHERE group_id=?1 AND id=?2))
                    AND NOT EXISTS(SELECT 1 FROM private_files WHERE group_id=?1 AND id=?2)
                    AND NOT EXISTS(SELECT 1 FROM call_signal_ids WHERE g=?1 AND id=?2)",
                params![gid, s(e, "id")?, s(e, "sender")?],
                |row| row.get(0),
            )?;
            ensure!(supported, "unsupported journal application");
        }
    }
    let final_group = load_group(p, gid)?;
    ensure!(
        final_group.is_active() && roster::members(&final_group)? == initial,
        "journal membership changed"
    );
    roster::check_change_members(db, &final_group, None)?;
    ensure!(
        delivery_receipts::accept(db, p, gid, actor, proof)? == Some(terminal),
        "journal terminal receipt rejected"
    );
    Ok(json!({"seq":terminal,"duplicate":terminal == last}))
}
