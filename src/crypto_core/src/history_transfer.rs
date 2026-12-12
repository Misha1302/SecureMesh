//! One conversation's pre-admission text, sealed to a linked device's one-use HPKE key.
use super::*;
use openmls_traits::{crypto::OpenMlsCrypto, random::OpenMlsRand, types::HpkeCiphertext};
use serde::Deserialize;
use std::time::{SystemTime, UNIX_EPOCH};

const DOMAIN: &[u8] = b"SecureMesh/linked-history/v1";
const LIMIT: usize = 128 * 1024;

#[derive(Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
struct Intent {
    account: String,
    endpoint: String,
    group: String,
    epoch: u64,
    source: String,
    target: String,
    enrollment: String,
    public_key: String,
    admission_seq: i64,
    welcome_digest: String,
    id: String,
    expires: u64,
}

#[derive(Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
struct Text {
    seq: i64,
    id: String,
    sender: String,
    text: String,
    time: i64,
}

fn signed(label: &str, data: &[u8]) -> Vec<u8> {
    [DOMAIN, b"/", label.as_bytes(), b"/", &Sha256::digest(data)].concat()
}

fn now() -> Result<u64> {
    Ok(SystemTime::now().duration_since(UNIX_EPOCH)?.as_secs())
}

fn bounded_bytes(v: &Value, key: &str, max: usize) -> Result<Vec<u8>> {
    let encoded = s(v, key)?;
    ensure!(
        encoded.len() <= max.div_ceil(3) * 4,
        "encoded field too large"
    );
    let raw = B64.decode(encoded)?;
    ensure!(raw.len() <= max, "field too large");
    Ok(raw)
}

// roster_join starts the cursor at the signed Add sequence. ingest accepts
// contiguous sequences only and retains every received row, including commits.
fn admission_seq(db: &Connection, group: &str) -> Result<i64> {
    let floor = db.query_row(
        "SELECT coalesce((SELECT min(seq)-1 FROM received WHERE group_id=?1),seq)
         FROM local_cursors WHERE group_id=?1",
        [group],
        |r| r.get::<_, i64>(0),
    )?;
    ensure!(floor > 0, "missing admission sequence");
    Ok(floor)
}

fn visit_text(
    db: &Connection,
    group: &str,
    floor: i64,
    mut visit: impl FnMut(Text) -> Result<()>,
) -> Result<usize> {
    // A newer client may store a separate deletion or retention event that
    // targets an older, otherwise ordinary message. Its scope is unknown here.
    let unknown: bool = db.query_row(
        "SELECT EXISTS(SELECT 1 FROM (SELECT event FROM incoming WHERE group_id=?1
         UNION ALL SELECT event FROM authored WHERE group_id=?1) e, json_each(e.event) f
         WHERE f.key NOT IN ('group','id','sender','text','localTimeMs','attachment','replyTo','forwardFrom'))",
        [group],
        |r| r.get(0),
    )?;
    ensure!(!unknown, "unsupported history event");
    let mut statement = db.prepare(
        "SELECT r.seq,v.id,v.event FROM received r JOIN (
         SELECT group_id,id,event FROM incoming UNION ALL
         SELECT a.group_id,a.id,a.event FROM authored a JOIN outgoing o
           ON o.group_id=a.group_id AND o.id=a.id AND o.status='saved'
         ) v ON v.group_id=r.group_id AND v.id=json_extract(r.envelope,'$.id')
         AND json_extract(v.event,'$.sender')=json_extract(r.envelope,'$.sender')
         WHERE r.group_id=? AND r.seq<? AND json_extract(r.envelope,'$.kind')=1 ORDER BY r.seq",
    )?;
    let mut rows = statement.query(params![group, floor])?;
    let mut count = 0;
    while let Some(row) = rows.next()? {
        let v: Value = serde_json::from_str(&row.get::<_, String>(2)?)?;
        // Unknown retention, view-once, attachment, or mutation fields are excluded.
        // forwardFrom is admitted so its text still copies, but the reference to a
        // message in another conversation is deliberately not carried across devices.
        if !v.as_object().is_some_and(|o| {
            o.keys().all(|k| {
                matches!(
                    k.as_str(),
                    "id" | "sender" | "group" | "text" | "localTimeMs" | "forwardFrom"
                )
            })
        }) || v["group"] != group
            || v["text"].as_str().is_none_or(str::is_empty)
            || v["id"].as_str() != Some(&row.get::<_, String>(1)?)
        {
            continue;
        }
        let mutated: bool = db.query_row("SELECT EXISTS(SELECT 1 FROM message_mutations WHERE group_id=? AND target=? AND actor=?)",params![group,s(&v,"id")?,s(&v,"sender")?],|r|r.get(0))?;
        if mutated {
            continue;
        }
        let text = Text {
            seq: row.get(0)?,
            id: row.get(1)?,
            sender: s(&v, "sender")?.to_owned(),
            text: s(&v, "text")?.to_owned(),
            time: v["localTimeMs"].as_i64().unwrap_or(0),
        };
        visit(text)?;
        count += 1;
    }
    ensure!(count > 0, "no eligible text");
    Ok(count)
}

fn text_rows(db: &Connection, group: &str, floor: i64) -> Result<Vec<u8>> {
    let mut data = vec![b'['];
    visit_text(db, group, floor, |text| {
        if data.len() > 1 {
            data.push(b',');
        }
        serde_json::to_writer(&mut data, &text)?;
        ensure!(data.len() < LIMIT, "history exceeds transfer limit");
        Ok(())
    })?;
    data.push(b']');
    Ok(data)
}

/// Make a standalone document for the existing read-only archive viewer. Only
/// the display projection crosses into the new database. Its unique recovery
/// key cannot open the source database or authorize an MLS device.
fn write_recovery_archive(
    path: &str,
    key: &str,
    profile: &Value,
    group: &str,
    identity: &str,
    source: &Connection,
) -> Result<usize> {
    // The caller supplies an app-private temporary directory. Never replace a
    // file (in particular, a live database) if it already exists.
    let mut options = std::fs::OpenOptions::new();
    options.write(true).create_new(true);
    #[cfg(unix)]
    {
        use std::os::unix::fs::OpenOptionsExt;
        options.mode(0o600);
    }
    drop(options.open(path)?);
    let mut archive =
        Connection::open_with_flags(path, rusqlite::OpenFlags::SQLITE_OPEN_READ_WRITE)?;
    archive.pragma_update(None, "key", key)?;
    let cipher: String = archive.query_row("PRAGMA cipher_version", [], |row| row.get(0))?;
    ensure!(!cipher.is_empty(), "SQLCipher required");
    // Bound the file to the native mobile document export limit (4 MiB).
    archive.execute_batch(
        "PRAGMA cipher_page_size=4096; PRAGMA max_page_count=1024;
        PRAGMA journal_mode=DELETE; PRAGMA synchronous=FULL; PRAGMA temp_store=MEMORY;",
    )?;
    let tx = archive.transaction()?;
    tx.execute_batch(
        "CREATE TABLE app_meta(key TEXT PRIMARY KEY,value TEXT NOT NULL);
        CREATE TABLE authored(group_id TEXT,id TEXT,event TEXT);
        CREATE TABLE incoming(group_id TEXT,id TEXT,event TEXT);",
    )?;
    let name = profile["verifiedChats"][group]["name"]
        .as_str()
        .or_else(|| {
            (profile["group"] == group)
                .then(|| profile["peerName"].as_str())
                .flatten()
        });
    tx.pragma_update(None, "application_id", profile_archive::TEXT_ARCHIVE_ID)?;
    let display = json!({"username":profile["username"].as_str(), "group":group,
        "peerName":name, "securityProfile":"standard", "textRecoveryVersion":1});
    set_meta(&tx, "local_profile", &display.to_string())?;
    let count = visit_text(source, group, i64::MAX, |text| {
        let sql = if text.sender == identity {
            "INSERT INTO authored VALUES(?,?,?)"
        } else {
            "INSERT INTO incoming VALUES(?,?,?)"
        };
        tx.execute(
            sql,
            params![
                group,
                text.id,
                json!({"text":text.text,"localTimeMs":text.time}).to_string()
            ],
        )?;
        Ok(())
    })?;
    tx.commit()?;
    archive.close().map_err(|(_, e)| e)?;
    Ok(count)
}

fn insert_records(
    db: &Connection,
    group: &str,
    source: &str,
    floor: i64,
    records: &[Text],
) -> Result<()> {
    let mut last = 0;
    for text in records {
        ensure!(
            text.seq > last && text.seq < floor && !text.text.is_empty(),
            "invalid record"
        );
        last = text.seq;
        let inserted=db.execute("INSERT INTO restored_history(group_id,seq,id,sender,source,body,local_ms) VALUES(?,?,?,?,?,?,?) ON CONFLICT(group_id,seq) DO NOTHING",
                    params![group,text.seq,text.id,text.sender,source,text.text,text.time])?;
        if inserted == 0 {
            let same:bool=db.query_row("SELECT id=? AND sender=? AND source=? AND body=? AND local_ms=? FROM restored_history WHERE group_id=? AND seq=?",
                        params![text.id,text.sender,source,text.text,text.time,group,text.seq],|r|r.get(0))?;
            ensure!(same, "history conflict");
        }
    }
    let maximum: i64 = db.query_row(
        "SELECT max(seq) FROM restored_history WHERE group_id=?",
        [group],
        |r| r.get(0),
    )?;
    ensure!(maximum == last, "older snapshot");
    Ok(())
}

pub(super) fn execute(
    db: &Connection,
    p: &Provider,
    req: &Value,
    identity: &str,
    signer: &SignatureKeyPair,
) -> Result<Value> {
    let group = s(req, "group")?;
    let profile: Value = serde_json::from_str(&meta(db, "local_profile")?)?;
    ensure!(
        profile["deviceId"] == identity
            && profile["trustState"] == "DEVICE_TRUSTED"
            && supports_local_profile(&profile),
        "unavailable profile"
    );
    let account = s(&profile, "userId")?;
    let endpoint = s(&profile, "endpoint")?;
    let g = load_group(p, group)?;
    ensure!(g.is_active(), "inactive chat");
    roster::check_change_members(db, &g, None)?;
    let members = roster::members(&g)?;
    let epoch = g.epoch().as_u64();
    let pending = format!("history-transfer:{group}");
    let cfg = SUITE.hpke_config();
    let active = |id: &str| {
        req["activeDevices"]
            .as_array()
            .is_some_and(|ids| ids.iter().any(|v| v == id))
    };
    match s(req, "op")? {
        "history_transfer_backup" => {
            ensure!(active(identity), "inactive device");
            let key = base64::engine::general_purpose::URL_SAFE_NO_PAD
                .encode(p.rand().random_array::<32>()?);
            let count =
                write_recovery_archive(s(req, "path")?, &key, &profile, group, identity, db)?;
            Ok(json!({"recoveryKey":key,"count":count}))
        }
        "history_transfer_list" => {
            let after = req["after"].as_i64().unwrap_or(0);
            let mut query=db.prepare("SELECT seq,sender,source,body,local_ms FROM restored_history WHERE group_id=? AND seq>? ORDER BY seq LIMIT 51")?;
            let mut items=query.query_map(params![group,after],|r| Ok(json!({"seq":r.get::<_,i64>(0)?,
                "own":r.get::<_,String>(1)?==r.get::<_,String>(2)?, "text":r.get::<_,String>(3)?,"time":r.get::<_,i64>(4)?})))?
                .collect::<rusqlite::Result<Vec<_>>>()?;
            let more = items.len() > 50;
            items.truncate(50);
            Ok(json!({"messages":items,"more":more}))
        }
        "history_transfer_request" => {
            let cert: Value = serde_json::from_str(&meta(db, "enrollment-certificate")?)?;
            let source = s(&cert, "approver")?;
            ensure!(
                cert["account"] == account
                    && active(source)
                    && active(identity)
                    && Some(&pinned_key(db, source)?.context("missing pin")?)
                        == members.get(source),
                "unverified source"
            );
            let seed = p.rand().random_array::<32>()?;
            let keys = p.crypto().derive_hpke_keypair(cfg, &seed)?;
            let intent = Intent {
                account: account.into(),
                endpoint: endpoint.into(),
                group: group.into(),
                epoch,
                source: source.into(),
                target: identity.into(),
                enrollment: s(&cert, "payload")?.into(),
                public_key: B64.encode(keys.public),
                admission_seq: admission_seq(db, group)?,
                welcome_digest: meta(db, &format!("roster-welcome:{group}"))?,
                id: uuid::Uuid::new_v4().to_string(),
                expires: now()? + 86400,
            };
            let body = serde_json::to_vec(&intent)?;
            let proof = signer
                .sign(&signed("request", &body))
                .map_err(|_| anyhow!("signature"))?;
            set_meta(
                db,
                &pending,
                &json!({"body":B64.encode(&body),"seed":B64.encode(seed)}).to_string(),
            )?;
            Ok(
                json!({"request":{"version":1,"body":B64.encode(body),"signature":B64.encode(proof)}}),
            )
        }
        "history_transfer_export" => {
            let request = &req["request"];
            ensure!(request["version"] == 1, "version");
            let body = bounded_bytes(request, "body", 8 * 1024)?;
            let intent: Intent = serde_json::from_slice(&body)?;
            ensure!(
                intent.source == identity
                    && active(identity)
                    && active(&intent.target)
                    && intent.target != identity
                    && intent.account == account
                    && intent.endpoint == endpoint
                    && intent.group == group
                    && intent.epoch == epoch
                    && intent.expires >= now()?
                    && intent.expires <= now()? + 86460,
                "wrong request"
            );
            let key = members.get(&intent.target).context("target not in chat")?;
            ensure!(
                pinned_key(db, &intent.target)?.as_ref() == Some(key),
                "unverified target"
            );
            p.crypto().verify_signature(
                SignatureScheme::ED25519,
                &signed("request", &body),
                key,
                &bounded_bytes(request, "signature", 64)?,
            )?;
            let raw = B64.decode(&intent.enrollment)?;
            let fields = std::str::from_utf8(&raw)?.split('\n').collect::<Vec<_>>();
            ensure!(
                fields.len() == 8
                    && fields[0] == "SecureMesh/enrollment-request/v1"
                    && fields[1] == account
                    && fields[2] == intent.target
                    && fields[3] == B64.encode(key),
                "wrong own-device certificate"
            );
            let grant: Value =
                serde_json::from_str(&meta(db, &format!("enrollment-approved:{}", fields[4]))?)?;
            ensure!(
                grant["account"] == account
                    && grant["approver"] == identity
                    && grant["fingerprint"] == B64.encode(Sha256::digest(&raw)),
                "wrong owner"
            );
            let (floor, marker): (i64, String) = db.query_row(
                "SELECT seq,json_extract(transition,'$.digest') FROM roster_transitions
                 WHERE group_id=? AND status='saved' AND json_extract(transition,'$.action')='add'
                 AND json_extract(transition,'$.device')=? ORDER BY seq LIMIT 1",
                params![group, intent.target],
                |r| Ok((r.get(0)?, r.get(1)?)),
            )?;
            ensure!(
                floor == intent.admission_seq && marker == intent.welcome_digest,
                "admission mismatch"
            );
            let plaintext = text_rows(db, group, floor)?;
            let sealed = p
                .crypto()
                .hpke_seal(
                    cfg,
                    &B64.decode(&intent.public_key)?,
                    DOMAIN,
                    &body,
                    &plaintext,
                )?
                .tls_serialize_detached()?;
            let proof = signer
                .sign(&signed("export", &sealed))
                .map_err(|_| anyhow!("signature"))?;
            Ok(
                json!({"package":{"version":1,"requestId":intent.id,"ciphertext":B64.encode(sealed),"signature":B64.encode(proof)}}),
            )
        }
        "history_transfer_import" => {
            let package = &req["package"];
            ensure!(package["version"] == 1, "version");
            ensure!(active(identity), "inactive device");
            let sealed = bounded_bytes(package, "ciphertext", LIMIT + 128)?;
            let signature = bounded_bytes(package, "signature", 64)?;
            ensure!(
                s(package, "requestId")?.len() == 36
                    && package.as_object().is_some_and(|o| o.len() == 4),
                "invalid package"
            );
            let digest = B64.encode(Sha256::digest(serde_json::to_vec(package)?));
            let finished = format!("history-transfer-complete:{group}");
            if db
                .query_row("SELECT value FROM app_meta WHERE key=?", [&finished], |r| {
                    r.get::<_, String>(0)
                })
                .optional()?
                .as_deref()
                == Some(&digest)
            {
                return Ok(json!({"alreadyImported":true}));
            }
            let saved: Value = serde_json::from_str(&meta(db, &pending)?)?;
            let body = bytes(&saved, "body")?;
            let intent: Intent = serde_json::from_slice(&body)?;
            ensure!(
                intent.account == account
                    && intent.endpoint == endpoint
                    && intent.group == group
                    && intent.target == identity
                    && active(&intent.source)
                    && intent.epoch == epoch
                    && intent.expires >= now()?
                    && package["requestId"] == intent.id,
                "stale request"
            );
            let key = members
                .get(&intent.source)
                .context("source no longer a member")?;
            ensure!(
                pinned_key(db, &intent.source)?.as_ref() == Some(key),
                "source key changed"
            );

            p.crypto().verify_signature(
                SignatureScheme::ED25519,
                &signed("export", &sealed),
                key,
                &signature,
            )?;
            let keys = p
                .crypto()
                .derive_hpke_keypair(SUITE.hpke_config(), &bytes(&saved, "seed")?)?;
            let cipher = HpkeCiphertext::tls_deserialize_exact(&sealed)?;
            let plaintext = p
                .crypto()
                .hpke_open(cfg, &cipher, &keys.private, DOMAIN, &body)?;
            ensure!(plaintext.len() <= LIMIT, "oversize");
            let records: Vec<Text> = serde_json::from_slice(&plaintext)?;
            ensure!(!records.is_empty(), "no records");
            let floor = admission_seq(db, group)?;
            ensure!(
                floor == intent.admission_seq
                    && intent.welcome_digest == meta(db, &format!("roster-welcome:{group}"))?,
                "admission changed"
            );
            insert_records(db, group, &intent.source, floor, &records)?;
            set_meta(db, &finished, &digest)?;
            db.execute("DELETE FROM app_meta WHERE key=?", [pending])?;
            Ok(json!({"count":records.len()}))
        }
        _ => bail!("unknown history transfer action"),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn import_rejects_an_authenticated_manifest_at_or_above_admission() -> Result<()> {
        let db = Connection::open_in_memory()?;
        db.execute_batch("CREATE TABLE restored_history(group_id,seq,id,sender,source,body,local_ms,PRIMARY KEY(group_id,seq))")?;
        for seq in [3, 4] {
            let item = Text {
                seq,
                id: "a".into(),
                sender: "s".into(),
                text: "message".into(),
                time: 0,
            };
            assert!(insert_records(&db, "g", "s", 3, &[item]).is_err());
        }
        let count: i64 = db.query_row("SELECT count(*) FROM restored_history", [], |r| r.get(0))?;
        assert_eq!(count, 0);
        Ok(())
    }

    #[test]
    fn forwarded_key_survives_history_transfer() -> Result<()> {
        let db = Connection::open_in_memory()?;
        db.execute_batch(
            "CREATE TABLE received(group_id,seq,envelope);
            CREATE TABLE incoming(group_id,id,event); CREATE TABLE authored(group_id,id,event);
            CREATE TABLE outgoing(group_id,id,status); CREATE TABLE local_cursors(group_id,seq);",
        )?;
        message_mutations::schema(&db)?;
        db.execute("INSERT INTO local_cursors VALUES('g',9)", [])?;
        // A forward carried into this conversation must not abort the pre-admission
        // copy: an unknown key used to make every event in the group ineligible.
        db.execute(
            "INSERT INTO incoming VALUES('g','fwd',?)",
            [
                json!({"id":"fwd","sender":"s","group":"g","text":"forwarded",
                    "forwardFrom":{"id":"origin","sender":"other"}})
                .to_string(),
            ],
        )?;
        db.execute(
            "INSERT INTO received VALUES('g',10,?)",
            [json!({"id":"fwd","sender":"s","kind":1}).to_string()],
        )?;
        // The reference itself is not copied: the target device only receives text.
        let texts: Vec<Text> = serde_json::from_slice(&text_rows(&db, "g", 11)?)?;
        assert_eq!(texts.len(), 1);
        assert_eq!(texts[0].id, "fwd");
        assert_eq!(texts[0].text, "forwarded");
        Ok(())
    }

    #[test]
    fn local_copy_excludes_attachments_replies_and_unknown_retention_semantics() -> Result<()> {
        let db = Connection::open_in_memory()?;
        db.execute_batch(
            "CREATE TABLE received(group_id,seq,envelope);
            CREATE TABLE incoming(group_id,id,event); CREATE TABLE authored(group_id,id,event);
            CREATE TABLE outgoing(group_id,id,status); CREATE TABLE local_cursors(group_id,seq);",
        )?;
        message_mutations::schema(&db)?;
        db.execute("INSERT INTO local_cursors VALUES('g',9)", [])?;
        assert_eq!(admission_seq(&db, "g")?, 9);
        for (seq, id, extra) in [
            (10, "one", None),
            (11, "reply", Some("replyTo")),
            (12, "file", Some("attachment")),
        ] {
            let mut event = json!({"id":id,"sender":"s","group":"g","text":id});
            if let Some(field) = extra {
                event[field] = json!({"id":"one"});
            }
            db.execute(
                "INSERT INTO incoming VALUES('g',?,?)",
                params![id, event.to_string()],
            )?;
            db.execute(
                "INSERT INTO received VALUES('g',?,?)",
                params![seq, json!({"id":id,"sender":"s","kind":1}).to_string()],
            )?;
        }
        let texts: Vec<Text> = serde_json::from_slice(&text_rows(&db, "g", 13)?)?;
        assert_eq!(texts.len(), 1);
        assert_eq!(texts[0].id, "one");
        assert_eq!(admission_seq(&db, "g")?, 9);
        for field in ["expiresAt", "viewOnce", "deleteForEveryone"] {
            db.execute(
                "INSERT INTO incoming VALUES('g','control',?)",
                [json!({"id":"control","sender":"s","group":"g",field:"one"}).to_string()],
            )?;
            assert!(text_rows(&db, "g", 13).is_err());
            db.execute("DELETE FROM incoming WHERE id='control'", [])?;
        }
        db.execute(
            "INSERT INTO message_mutations VALUES('g','action','one','s',1,0,'edited','{}',0)",
            [],
        )?;
        assert!(
            text_rows(&db, "g", 13).is_err(),
            "mutated original must not be copied without authenticated mutation history"
        );
        db.execute("UPDATE message_mutations SET deleted=1,text=''", [])?;
        assert!(
            text_rows(&db, "g", 13).is_err(),
            "deleted original must not be copied"
        );
        Ok(())
    }
}
