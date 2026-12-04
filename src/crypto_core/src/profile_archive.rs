//! A closed SQLCipher snapshot is opened separately from the live MLS store.
use super::{history_page, meta, s, Connection, Result, Value};
use anyhow::ensure;
use rusqlite::OpenFlags;
use serde_json::json;

// SQLite application ID for a standalone SecureMesh history document ("SMHR").
pub(super) const TEXT_ARCHIVE_ID: i32 = 0x534d4852;

pub(super) fn read(path: &str, request: &Value) -> Result<String> {
    let pass = s(request, "passphrase")?;
    ensure!(pass.len() >= 16, "passphrase too short");
    let mut db = Connection::open_with_flags(
        path,
        OpenFlags::SQLITE_OPEN_READ_ONLY | OpenFlags::SQLITE_OPEN_NO_MUTEX,
    )?;
    db.pragma_update(None, "key", pass)?;
    db.execute_batch("PRAGMA trusted_schema=OFF; PRAGMA query_only=ON; PRAGMA temp_store=MEMORY;")?;
    let version: String = db.query_row("PRAGMA cipher_version", [], |r| r.get(0))?;
    ensure!(!version.is_empty(), "SQLCipher required");
    // Bind the policy check and history projection to the same SQLCipher snapshot.
    let snapshot = db.transaction()?;
    let profile: Value = serde_json::from_str(&meta(&snapshot, "local_profile")?)?;
    ensure!(
        profile.is_object()
            && profile
                .get("securityProfile")
                .is_none_or(|mode| mode == "standard"),
        "unsupported archive security profile"
    );
    let application_id: i32 = snapshot.query_row("PRAGMA application_id", [], |r| r.get(0))?;
    let recovery = application_id == TEXT_ARCHIVE_ID;
    let version = profile.get("textRecoveryVersion");
    ensure!(
        (recovery && version.is_some_and(|v| v == 1)) || (application_id == 0 && version.is_none()),
        "unsupported recovery archive"
    );
    if recovery {
        let page_size: i64 = snapshot
            .query_row("PRAGMA cipher_page_size", [], |r| r.get::<_, String>(0))?
            .parse()?;
        let pages: i64 = snapshot.query_row("PRAGMA page_count", [], |r| r.get(0))?;
        ensure!(
            pages.checked_mul(page_size) == Some(i64::try_from(std::fs::metadata(path)?.len())?),
            "incomplete recovery archive"
        );
        if request.get("cursor").is_none() {
            // Verify even data pages that are outside the first visible history
            // page before claiming that this standalone backup opened successfully.
            let mut check = snapshot.prepare("PRAGMA cipher_integrity_check")?;
            ensure!(
                check.query([])?.next()?.is_none(),
                "damaged recovery archive"
            );
        }
    }
    if request.get("cursor").is_some() {
        return Ok(history_page::read(&snapshot, request)?.to_string());
    }
    let mut chats = Vec::new();
    let mut query = snapshot.prepare(
        "SELECT group_id, max(own), max(incoming) FROM (
        SELECT group_id,max(rowid) AS own,0 AS incoming FROM authored GROUP BY group_id
        UNION ALL SELECT group_id,0,max(rowid) FROM incoming GROUP BY group_id
        ) GROUP BY group_id ORDER BY group_id",
    )?;
    let mut rows = query.query([])?;
    while let Some(row) = rows.next()? {
        let group: String = row.get(0)?;
        let name = profile["verifiedChats"][&group]["name"]
            .as_str()
            .or_else(|| {
                (profile["group"].as_str() == Some(&group))
                    .then(|| profile["peerName"].as_str())
                    .flatten()
            });
        chats.push(json!({"name":name, "cursor":{"group":group, "ownThrough":row.get::<_,i64>(1)?, "incomingThrough":row.get::<_,i64>(2)?}}));
    }
    Ok(json!({"username": profile["username"].as_str(), "chats":chats}).to_string())
}
