//! Device-local list metadata. The MLS payload never includes local activity times.
use super::*;

pub(super) fn record(db: &Connection, event: &mut Value, own: bool) -> Result<()> {
    let group = s(event, "group")?;
    let id = s(event, "id")?;
    let time: i64 = db.query_row(
        "SELECT CAST(unixepoch('subsec') * 1000 AS INTEGER)",
        [],
        |r| r.get(0),
    )?;
    // An untrusted event can omit optional display text. Do not block its receipt.
    let text = event["text"].as_str().unwrap_or("");
    let preview: String = if text.contains("||") {
        "||".into()
    } else {
        text.chars().take(160).collect()
    };
    db.execute(
        "INSERT INTO conversation_previews(group_id,preview,own,local_ms,unread,last_incoming)
         VALUES(?1,?2,?3,?4,NOT ?3,CASE WHEN NOT ?3 THEN ?5 END)
         ON CONFLICT(group_id) DO UPDATE SET preview=excluded.preview,own=excluded.own,
         local_ms=excluded.local_ms,unread=unread+excluded.unread,
         last_incoming=coalesce(excluded.last_incoming,last_incoming)",
        params![group, preview, own, time, id],
    )?;
    event["localTimeMs"] = json!(time);
    Ok(())
}

pub(super) fn list(db: &Connection) -> Result<Value> {
    let mut q =
        db.prepare("SELECT group_id,preview,own,local_ms,unread FROM conversation_previews")?;
    let mut rows = q.query([])?;
    let mut previews = serde_json::Map::new();
    while let Some(r) = rows.next()? {
        let group: String = r.get(0)?;
        let own: bool = r.get(2)?;
        let time: i64 = r.get(3)?;
        let table = if own {
            "authored_display"
        } else {
            "incoming_display"
        };
        let effective: Option<String> = db.query_row(&format!("SELECT event FROM {table} WHERE group_id=? AND json_extract(event,'$.localTimeMs')=? ORDER BY rowid DESC LIMIT 1"), params![group,time], |row|row.get(0)).optional()?;
        let mut text: String = r.get(1)?;
        if let Some(raw) = effective {
            let event: Value = serde_json::from_str(&raw)?;
            let body = event["text"].as_str().unwrap_or_default();
            text = if event["deleted"] == true {
                String::new()
            } else if body.contains("||") {
                "||".into()
            } else {
                body.chars().take(160).collect()
            };
        }
        previews.insert(
            group,
            json!({"text":text, "own":own, "localTimeMs":time, "unread":r.get::<_,i64>(4)?}),
        );
    }
    Ok(json!({"previews":previews}))
}
