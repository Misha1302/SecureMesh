mod frb_generated;
mod initial_publication; /* AUTO INJECTED BY flutter_rust_bridge. This line may not be accurate, and you can change it according to your needs. */
// Local client process. No server keys, no plaintext fallback, no crypto primitives.
pub mod api;
mod attachments;
mod calls;
mod conversation_media;
mod conversation_previews;
mod delivery_receipts;
mod direct_ingress;
mod direct_receipts;
mod directory;
mod directory_handoff;
pub use directory_handoff::securemesh_establish_handoff_v1;
mod enrollment;
mod favorites;
mod founding_admission;
mod history_page;
mod history_search;
mod history_transfer;
mod journal_bundle;
mod local_pending;
mod message_actions;
mod message_mutations;
mod nearby;
mod onboarding;
#[cfg(all(test, feature = "pq-interop-lab"))]
mod pq_store_lab;
mod profile_archive;
mod queued_epoch;
mod relay_custody;
mod roster;
pub use roster::securemesh_roster_handoff_v1;
mod runtime_profile_policy;
mod server_credential;
mod session;
mod suite_policy;

mod profile_schema {
    // OpenMLS 0.10 adds two migrations for the experimental virtual-clients
    // extension, which SecureMesh does not enable. Pin the shared profile schema
    // so previous clients keep validating the same migration ledger on rollback.
    refinery::embed_migrations!("profile_migrations");

    pub(super) fn migrate(db: &mut rusqlite::Connection) -> Result<(), refinery::Error> {
        let mut runner = migrations::runner();
        runner.set_migration_table_name("openmls_sqlite_storage_migrations");
        runner.run(db)?;
        Ok(())
    }

    #[cfg(test)]
    mod tests {
        use super::super::{open_store, JsonCodec, SqliteStorageProvider};

        #[test]
        fn encrypted_profile_uses_fixed_sqlite_and_compatible_migrations() {
            let mut db = open_store(":memory:", "test-only-profile-passphrase").unwrap();
            assert!(rusqlite::version_number() >= 3_054_000);
            let cipher: String = db
                .query_row("PRAGMA cipher_version", [], |r| r.get(0))
                .unwrap();
            assert_eq!(cipher.split_whitespace().next(), Some("4.20.0"));
            let version = |db: &rusqlite::Connection| {
                db.query_row(
                    "SELECT MAX(version) FROM openmls_sqlite_storage_migrations",
                    [],
                    |r| r.get::<_, i32>(0),
                )
                .unwrap()
            };
            assert_eq!(version(&db), 6);

            // Refinery checks the six embedded migration names/checksums when
            // the upstream runner advances this disposable database to V8.
            SqliteStorageProvider::<JsonCodec, _>::new(&mut db)
                .run_migrations()
                .unwrap();
            assert_eq!(version(&db), 8);
            assert!(super::migrate(&mut db).is_err());
            assert_eq!(version(&db), 8);
        }
    }
}
use ::tls_codec::{Deserialize as TlsDeserialize, Serialize as TlsSerialize};
use anyhow::{anyhow, bail, ensure, Context, Result};
use base64::{engine::general_purpose::STANDARD as B64, Engine};
use openmls::prelude::*;
use openmls_basic_credential::SignatureKeyPair;
use openmls_rust_crypto::RustCrypto;
use openmls_sqlite_storage::{Codec, SqliteStorageProvider};
use openmls_traits::{signatures::Signer, OpenMlsProvider};
use rusqlite::{params, Connection, OptionalExtension};
use serde::{de::DeserializeOwned, Serialize};
use serde_json::{json, Value};
use sha2::{Digest, Sha256};

use suite_policy::SUITE;
const OUTBOX_DISPATCH_QUERY: &str = "SELECT o.rowid,o.group_id,o.id,o.envelope,c.id IS NOT NULL
    FROM outgoing o LEFT JOIN call_signal_ids c
      ON c.g=o.group_id AND c.id=o.id AND c.outbound=1
    WHERE o.status='queued' AND NOT EXISTS (SELECT 1 FROM roster_transitions t
      WHERE t.group_id=o.group_id AND t.status='pending') AND (c.id IS NULL OR (c.until>unixepoch() AND EXISTS(
      SELECT 1 FROM call_sessions s WHERE s.g=c.g AND s.call=c.call AND s.until>unixepoch())
      AND NOT EXISTS(SELECT 1 FROM outgoing earlier JOIN call_signal_ids prior
        ON prior.g=earlier.group_id AND prior.id=earlier.id
        WHERE prior.g=c.g AND prior.call=c.call AND prior.outbound=1 AND prior.until>unixepoch()
          AND earlier.status='queued' AND earlier.rowid<o.rowid)))
    ORDER BY o.rowid LIMIT 100";

// A directory pin is created only by explicit provisioning. Its presence must
// survive retries and restarts, including partially enrolled witness policies.
fn directory_provisioned(db: &Connection) -> Result<bool> {
    Ok(db.query_row(
        "SELECT EXISTS(SELECT 1 FROM sqlite_schema WHERE name='kt_checkpoint')",
        [],
        |row| row.get(0),
    )?)
}

fn dispatch_window_allows(
    first_pending: &mut std::collections::HashMap<String, i64>,
    group_id: String,
    rowid: i64,
) -> bool {
    let window = i64::from(SenderRatchetConfiguration::default().out_of_order_tolerance()).max(1);
    let first = first_pending.entry(group_id).or_insert(rowid);
    rowid - *first < window
}

#[derive(Default)]
struct JsonCodec;
impl Codec for JsonCodec {
    type Error = serde_json::Error;
    fn to_vec<T: Serialize>(v: &T) -> std::result::Result<Vec<u8>, Self::Error> {
        serde_json::to_vec(v)
    }
    fn from_slice<T: DeserializeOwned>(v: &[u8]) -> std::result::Result<T, Self::Error> {
        serde_json::from_slice(v)
    }
}
struct Provider<'a> {
    crypto: RustCrypto,
    storage: SqliteStorageProvider<JsonCodec, &'a Connection>,
}
impl<'a> OpenMlsProvider for Provider<'a> {
    type CryptoProvider = RustCrypto;
    type RandProvider = RustCrypto;
    type StorageProvider = SqliteStorageProvider<JsonCodec, &'a Connection>;
    fn crypto(&self) -> &RustCrypto {
        &self.crypto
    }
    fn rand(&self) -> &RustCrypto {
        &self.crypto
    }
    fn storage(&self) -> &Self::StorageProvider {
        &self.storage
    }
}

// Profiles created before mode selection use Standard. A present unknown,
// null or stronger mode requires a reader qualified for that profile.
fn supports_local_profile(profile: &Value) -> bool {
    profile.is_object()
        && profile
            .get("securityProfile")
            .is_none_or(|mode| mode == "standard")
}

fn s<'a>(v: &'a Value, key: &str) -> Result<&'a str> {
    v[key].as_str().ok_or_else(|| anyhow!("missing field"))
}
fn bytes(v: &Value, key: &str) -> Result<Vec<u8>> {
    Ok(B64.decode(s(v, key)?)?)
}
fn meta(db: &Connection, key: &str) -> Result<String> {
    Ok(
        db.query_row("SELECT value FROM app_meta WHERE key=?", [key], |r| {
            r.get(0)
        })?,
    )
}
fn set_meta(db: &Connection, key: &str, val: &str) -> Result<()> {
    db.execute(
        "INSERT INTO app_meta VALUES(?,?) ON CONFLICT(key) DO UPDATE SET value=excluded.value",
        params![key, val],
    )?;
    Ok(())
}
fn credential(id: &str, signer: &SignatureKeyPair) -> CredentialWithKey {
    CredentialWithKey {
        credential: BasicCredential::new(id.as_bytes().to_vec()).into(),
        signature_key: signer.public().into(),
    }
}
fn load_group(p: &Provider, id: &str) -> Result<MlsGroup> {
    let group = MlsGroup::load(p.storage(), &GroupId::from_slice(id.as_bytes()))?
        .context("missing group")?;
    suite_policy::check(group.ciphersuite())?;
    Ok(group)
}
fn pinned_key(db: &Connection, identity: &str) -> Result<Option<Vec<u8>>> {
    Ok(db
        .query_row(
            "SELECT p.public_key FROM pins p WHERE p.identity=? AND NOT EXISTS (
                 SELECT 1 FROM pins other WHERE other.public_key=p.public_key AND other.identity<>p.identity)",
            [identity],
            |r| r.get(0),
        )
        .optional()?)
}

fn pin_status(db: &Connection, identity: &str, key: &[u8]) -> Result<&'static str> {
    let (existing, claimed): (Option<Vec<u8>>, bool) = db.query_row(
        "SELECT (SELECT public_key FROM pins WHERE identity=?1),
                EXISTS(SELECT 1 FROM pins WHERE public_key=?2 AND identity<>?1) OR
                EXISTS(SELECT 1 FROM app_meta WHERE key='revoked-device:' || ?1)",
        params![identity, key],
        |r| Ok((r.get(0)?, r.get(1)?)),
    )?;
    Ok(match (claimed, existing.as_deref()) {
        (false, None) => "unknown",
        (false, Some(old)) if old == key => "matches",
        _ => "changed",
    })
}

fn check_member(db: &Connection, cred: &Credential, key: &[u8]) -> Result<()> {
    let identity = BasicCredential::try_from(cred.clone())?;
    let id = std::str::from_utf8(identity.identity())?;
    let pin = pinned_key(db, id)?;
    ensure!(pin.as_deref() == Some(key), "KEY_VERIFICATION_REQUIRED");
    Ok(())
}
fn check_group(db: &Connection, group: &MlsGroup) -> Result<()> {
    for m in group.members() {
        check_member(db, &m.credential, &m.signature_key)?;
    }
    Ok(())
}

fn save_outgoing(
    db: &Connection,
    p: &Provider,
    gid: &str,
    id: &str,
    seq: i64,
    commit_only: bool,
) -> Result<Value> {
    ensure!(seq > 0, "invalid sequence");
    let (kind, status, old_seq): (i64, String, Option<i64>) = db.query_row(
        "SELECT json_extract(envelope,'$.kind'),status,seq FROM outgoing WHERE group_id=? AND id=?",
        params![gid, id],
        |row| Ok((row.get(0)?, row.get(1)?, row.get(2)?)),
    )?;
    ensure!(!commit_only || kind == 3, "expected MLS commit");
    let already_saved = status == "saved";
    ensure!(
        status == "queued" || already_saved,
        "unexpected outbox state"
    );
    ensure!(!already_saved || old_seq == Some(seq), "sequence changed");
    let mut result = json!({"saved":true,"already_saved":already_saved});
    if kind == 3 {
        // Older clients could persist the ACK before merging the pending commit.
        let pending_key = format!("pending:{gid}");
        if meta(db, &pending_key)? == id {
            // A durable ACK can overtake older incoming ciphertext. Merge only
            // when the local cursor already covers everything before this commit.
            let cursor: i64 = db.query_row(
                "SELECT coalesce((SELECT seq FROM local_cursors WHERE group_id=?),0)",
                [gid],
                |row| row.get(0),
            )?;
            if cursor >= seq - 1 {
                let mut group = load_group(p, gid)?;
                let old_epoch = group.epoch().as_u64();
                group.merge_pending_commit(p)?;
                calls::reset(db, gid)?;
                set_meta(db, &pending_key, "")?;
                // stage_rekey creates only a local self-update.
                queued_epoch::record_update(db, gid, old_epoch, group.epoch().as_u64())?;
                result["epoch"] = json!(group.epoch().as_u64());
            }
        } else {
            ensure!(already_saved, "pending commit mismatch");
        }
    }
    if !already_saved {
        db.execute(
            "UPDATE outgoing SET status='saved',seq=? WHERE group_id=? AND id=?",
            params![seq, gid, id],
        )?;
    }
    Ok(result)
}

// Reply references carry only authenticated message coordinates. Text for previews is
// always resolved from the recipient's own conversation, never from a supplied quote.
fn local_reply(db: &Connection, group: &str, req: &Value) -> Result<Option<Value>> {
    validated_reply(db, group, req, false)
}

// A forward names the author of the original, not its conversation. Copying the
// source group would leak one conversation's identifier to a different audience,
// and trusting a supplied body would let the forwarder rewrite history: the core
// reads the text from its own store, and the marker only attributes it.
fn local_forward(db: &Connection, req: &Value) -> Result<Option<(Value, String)>> {
    let reference = &req["forwardFrom"];
    if reference.is_null() {
        return Ok(None);
    }
    let id = s(reference, "id")?;
    let sender = s(reference, "sender")?;
    uuid::Uuid::parse_str(id)?;
    ensure!(
        !sender.is_empty() && sender.len() <= 128,
        "invalid forward sender"
    );
    // The source may live in another conversation, so it is looked up across every
    // store this profile holds rather than inside the destination group. The three
    // stores disagree on shape: authored/incoming keep a signed envelope as JSON,
    // restored history keeps plain text in its body column. Both are normalised to
    // (group, text, deleted) here so the caller never depends on which one answered.
    //
    // Display views, when present, are the same projection the timeline renders:
    // forwarding an edited message must carry the text the user actually sees, and a
    // later deletion must win over the body still stored in the envelope.
    let projections: bool = db.query_row(
        "SELECT EXISTS(SELECT 1 FROM sqlite_schema WHERE name='authored_display' AND type='view')",
        [],
        |r| r.get(0),
    )?;
    let mut candidates: Vec<(String, String, bool)> = Vec::new();
    for table in ["authored", "incoming"] {
        // Fixed table names only: this string never carries user input.
        let name = if projections {
            format!("{table}_display")
        } else {
            (*table).to_owned()
        };
        let row: Option<(String, String)> = db
            .query_row(
                &format!(
                    "SELECT group_id,event FROM {name} WHERE id=?1
                     AND json_extract(event,'$.sender')=?2 LIMIT 1"
                ),
                params![id, sender],
                |r| Ok((r.get(0)?, r.get(1)?)),
            )
            .optional()?;
        if let Some((group, event)) = row {
            let event: Value = serde_json::from_str(&event)?;
            candidates.push((
                group,
                event["text"].as_str().unwrap_or_default().to_owned(),
                event["deleted"] == true,
            ));
        }
    }
    let restored: Option<(String, String)> = db
        .query_row(
            "SELECT group_id,body FROM restored_history WHERE id=?1 AND sender=?2 LIMIT 1",
            params![id, sender],
            |r| Ok((r.get(0)?, r.get(1)?)),
        )
        .optional()?;
    if let Some((group, body)) = restored {
        // Restored history predates mutation projections, so a deletion recorded
        // after the transfer is checked separately instead of assumed absent.
        let deleted = message_mutations::deleted(db, &group, id, sender)?;
        candidates.push((group, body, deleted));
    }
    // A live copy wins over a deleted one; rejecting the whole request because some
    // stale duplicate was tombstoned would block a legitimate forward.
    let mut reason = "forward source is not on this device";
    for (_, text, deleted) in candidates {
        if deleted {
            reason = "forward source was deleted for participants";
            continue;
        }
        if text.is_empty() {
            reason = "forward source has no text";
            continue;
        }
        return Ok(Some((json!({"id":id,"sender":sender}), text)));
    }
    bail!(reason)
}

fn validated_reply(
    db: &Connection,
    group: &str,
    req: &Value,
    drop_deleted: bool,
) -> Result<Option<Value>> {
    if req["replyTo"].is_null() {
        return Ok(None);
    }
    let id = s(&req["replyTo"], "id")?;
    let sender = s(&req["replyTo"], "sender")?;
    uuid::Uuid::parse_str(id)?;
    let found: bool = db.query_row(
        "SELECT EXISTS(SELECT 1 FROM authored a JOIN outgoing o ON o.group_id=a.group_id AND o.id=a.id WHERE a.group_id=?1 AND a.id=?2 AND o.status NOT IN ('held','local_pending') AND json_extract(a.event,'$.sender')=?3
         UNION ALL SELECT 1 FROM incoming WHERE group_id=?1 AND id=?2 AND json_extract(event,'$.sender')=?3)",
        params![group, id, sender], |r| r.get(0),
    )?;
    ensure!(found, "reply target not in this conversation");
    if message_mutations::deleted(db, group, id, sender)? {
        ensure!(drop_deleted, "reply target deleted");
        return Ok(None);
    }
    Ok(Some(json!({"id":id,"sender":sender})))
}

// Keep the wire cursor readable by older clients. If an older writer later
// moves it, the saved sequence/token pair stops matching automatically.
fn save_delivery_cursor(db: &Connection, group: &str, seq: i64, cursor: &str) -> Result<()> {
    db.execute(
        "INSERT INTO local_cursors VALUES(?,?,?) ON CONFLICT(group_id)
         DO UPDATE SET seq=excluded.seq,cursor=excluded.cursor",
        params![group, seq, cursor],
    )?;
    if !cursor.is_empty() {
        set_meta(
            db,
            &format!("verified-delivery-cursor:{group}"),
            &format!("{seq}:{cursor}"),
        )?;
    }
    Ok(())
}

fn open_mls_message(
    p: &Provider,
    g: &mut MlsGroup,
    req: &Value,
) -> Result<(ProcessedMessage, String)> {
    let raw = suite_policy::CIPHERTEXT.decode(req)?;
    let msg = MlsMessageIn::tls_deserialize_exact(&raw)?.try_into_protocol_message()?;
    if let Some(epoch) = req["epoch"].as_u64() {
        ensure!(msg.epoch().as_u64() == epoch, "MLS envelope epoch mismatch");
    }
    let processed = g.process_message(p, msg)?;
    let sender = BasicCredential::try_from(processed.credential().clone())?;
    let sender_id = std::str::from_utf8(sender.identity())?.to_string();
    // The native delivery path supplies both sender and kind from the envelope.
    if let Some(expected) = req["sender"].as_str() {
        ensure!(expected == sender_id, "sender mismatch");
    }
    Ok((processed, sender_id))
}

fn standard_dispatch_current(
    db: &Connection,
    p: &Provider,
    req: &Value,
    exact: bool,
) -> Result<Value> {
    let group_id = s(req, "group")?;
    let (raw, status): (String, String) = db.query_row(
        "SELECT envelope,status FROM outgoing WHERE group_id=? AND id=?",
        params![group_id, s(req, "id")?],
        |row| Ok((row.get(0)?, row.get(1)?)),
    )?;
    let queued: Value = serde_json::from_str(&raw)?;
    ensure!(
        queued["kind"] == req["kind"]
            && queued["epoch"] == req["epoch"]
            && queued["ciphertext"] == req["ciphertext"]
            && (!exact || queued == *req),
        "queued envelope changed"
    );
    // Sync or a previous ACK may have settled this exact envelope
    // after candidate selection and before the socket write.
    if status == "saved" {
        return Ok(json!({"current":false,"alreadySaved":true}));
    }
    ensure!(status == "queued", "outbox entry is not dispatchable");
    // The ordinary transport currently supplies no signed directory
    // evidence. Recheck even if this envelope was selected before
    // provisioning or by a previous connection.
    ensure!(!directory_provisioned(db)?, "directory proof required");
    let group = load_group(p, group_id)?;
    ensure!(
        group.is_active()
            && !roster::reserved(db, group_id)?
            && req["epoch"].as_u64() == Some(group.epoch().as_u64()),
        "outdated send attempt"
    );
    roster::check_change_members(db, &group, None)?;
    if exact {
        let (selected, _) = selected_dispatch_row(db, group_id, s(req, "id")?)?;
        ensure!(selected == raw, "dispatch candidate changed");
        ensure!(
            matches!(req["kind"].as_i64(), Some(1 | 3)),
            "invalid envelope kind"
        );
    }
    Ok(json!({"current":true}))
}

fn trusted_handoff_owner(db: &Connection) -> Result<(String, Value)> {
    let identity = meta(db, "identity")?;
    let profile: Value = serde_json::from_str(&meta(db, "local_profile")?)?;
    let enrollment_current = match profile.get("requiresEnrollment") {
        None | Some(Value::Bool(false)) => true,
        Some(Value::Bool(true)) => profile["enrollmentVerified"] == true,
        _ => false,
    };
    ensure!(
        supports_local_profile(&profile)
            && profile["deviceId"] == identity
            && profile["trustState"] == "DEVICE_TRUSTED"
            && enrollment_current,
        "trusted handoff owner required"
    );
    Ok((identity, profile))
}

/// Return the trusted local device key only after proving the stored signer matches it.
fn trusted_device_signing_public(db: &Connection, expected: &str) -> Result<[u8; 32]> {
    let (owner, _) = trusted_handoff_owner(db)?;
    ensure!(owner == expected, "trusted device changed");
    let public = B64.decode(meta(db, "public")?)?;
    ensure!(
        pinned_key(db, expected)?.as_deref() == Some(public.as_slice()),
        "KEY_CHANGED_REJECTED"
    );
    let p = Provider {
        crypto: RustCrypto::default(),
        storage: SqliteStorageProvider::new(db),
    };
    let signer = SignatureKeyPair::read(p.storage(), &public, SUITE.signature_algorithm())
        .context("missing device signer")?;
    let challenge = b"SecureMesh/local-root/device-possession/v1\0";
    let proof = signer
        .sign(challenge)
        .map_err(|_| anyhow!("device signer unavailable"))?;
    p.crypto()
        .verify_signature(SUITE.signature_algorithm(), challenge, &public, &proof)?;
    public
        .try_into()
        .map_err(|_| anyhow!("invalid device public key"))
}

pub(crate) fn check_standard_handoff(db: &Connection, attempt: &Value) -> Result<()> {
    trusted_handoff_owner(db)?;
    let p = Provider {
        crypto: RustCrypto::default(),
        storage: SqliteStorageProvider::new(db),
    };
    ensure!(
        standard_dispatch_current(db, &p, attempt, true)?["current"] == true,
        "message already settled"
    );
    Ok(())
}

fn execute(db: &Connection, p: &Provider, req: &Value) -> Result<Value> {
    execute_with_journal(db, p, req, false)
}

fn execute_with_journal(
    db: &Connection,
    p: &Provider,
    req: &Value,
    journal: bool,
) -> Result<Value> {
    let op = s(req, "op")?;
    if op == "init" {
        ensure!(
            db.query_row("SELECT count(*) FROM app_meta", [], |r| r.get::<_, i64>(0))? == 0,
            "already initialized"
        );
        let id = s(req, "identity")?;
        let signer = SignatureKeyPair::new(SUITE.signature_algorithm())?;
        signer.store(p.storage())?;
        set_meta(db, "identity", id)?;
        set_meta(db, "public", &B64.encode(signer.public()))?;
        db.execute("INSERT INTO pins VALUES(?,?)", params![id, signer.public()])?;
        if let Some(draft) = req.get("onboarding") {
            onboarding::prepare(db, draft, id)?;
        }
        return Ok(json!({"identity":id,"public_key":B64.encode(signer.public())}));
    }
    let identity = meta(db, "identity")?;
    let public = B64.decode(meta(db, "public")?)?;
    let signer = SignatureKeyPair::read(p.storage(), &public, SUITE.signature_algorithm())
        .context("missing signer")?;
    if matches!(op, "sign" | "keypackage" | "create" | "refresh_prepare")
        || op.starts_with("enrollment_")
        || op.starts_with("directory_") && op != "directory_withdraw_consent"
    {
        ensure!(
            pinned_key(db, &identity)?.as_deref() == Some(public.as_slice()),
            "KEY_CHANGED_REJECTED"
        );
    }
    if op == "roster_join" {
        return roster::join(db, p, req, &identity, &public);
    }
    if op == "roster_state" {
        let group = load_group(p, s(req, "group")?)?;
        ensure!(group.is_active(), "inactive group");
        if req["forRemoval"] == true {
            roster::check_recorded_members(db, &group)?;
        } else {
            check_group(db, &group)?;
        }
        let members = roster::members(&group)?
            .into_iter()
            .map(|(id, key)| json!({"device":id,"key":B64.encode(key)}))
            .collect::<Vec<_>>();
        return Ok(json!({"epoch":group.epoch().as_u64(),"members":members}));
    }
    if op == "roster_notice_seen" {
        let changed = db.execute(
            "DELETE FROM pending_device_removals WHERE group_id=? AND source_epoch=?",
            params![
                s(req, "group")?,
                req["sourceEpoch"]
                    .as_i64()
                    .context("missing notice version")?
            ],
        )?;
        return Ok(json!({"acknowledged":changed==1}));
    }
    if op == "roster_pending" {
        return roster::pending(db, p, s(req, "group")?);
    }
    if op == "roster_stage" {
        return roster::stage(db, p, req, &identity, &signer);
    }
    if op == "roster_stage_recovery" {
        return roster::stage_recovery(db, p, req, &identity, &signer);
    }
    if op == "roster_retire_recovery_control" {
        return roster::retire_recovery_control(db, p, req, &identity);
    }
    if op == "roster_authorize_recovery" {
        return roster::authorize_recovery(db, p, req);
    }
    if matches!(op, "roster_saved" | "roster_rejected") {
        return roster::resolve(db, p, req);
    }
    if op == "roster_approve" {
        return roster::approve(db, p, req);
    }
    if op == "roster_is_revoked_add" {
        return Ok(json!({"revoked":roster::revoked_add(db, &req["transition"])?}));
    }
    if matches!(op, "call_queue" | "call_events") {
        return calls::execute(db, p, req, &identity, &signer);
    }
    if op.starts_with("history_transfer_") {
        return history_transfer::execute(db, p, req, &identity, &signer);
    }
    if op.starts_with("enrollment_") {
        return enrollment::execute(db, p, req, &identity, &signer);
    }
    if op.starts_with("directory_") {
        return directory::execute(db, p, req, &identity, &signer);
    }
    if op.starts_with("refresh_") {
        return session::execute(db, req, &identity, &signer);
    }
    if op.starts_with("onboarding_") {
        return onboarding::execute(db, req, &identity);
    }
    if op.starts_with("attachment_") && op != "attachment_queue" {
        return attachments::execute(db, p, req);
    }
    match op {
        "identity" => Ok(json!({"identity":identity,"public_key":B64.encode(public)})),
        "sign" => {
            let payload = bytes(req, "payload")?;
            ensure!(
                !delivery_receipts::reserved(&payload)
                    && !payload.starts_with(nearby::DOMAIN)
                    && !payload.starts_with(direct_receipts::DOMAIN)
                    && !payload.starts_with(b"SecureMesh/roster-")
                    && !payload.starts_with(b"SecureMesh/enrollment-")
                    && !payload.starts_with(b"SecureMesh/linked-history/")
                    && !payload.starts_with(b"SecureMesh/group-founding/")
                    && !payload.starts_with(b"SecureMesh/directory-initial/"),
                "reserved signature context"
            );
            Ok(
                json!({"signature":B64.encode(signer.sign(&payload).map_err(|_|anyhow!("signature failed"))?)}),
            )
        }
        "remember_device_revocations" | "record_device_revocation_intent" => {
            let profile: Value = serde_json::from_str(&meta(db, "local_profile")?)?;
            ensure!(
                profile["deviceId"] == identity
                    && profile["trustState"] == "DEVICE_TRUSTED"
                    && s(req, "actor")? == identity,
                "wrong local device"
            );
            for target in req["devices"].as_array().context("missing devices")? {
                let id = target.as_str().context("invalid device")?;
                ensure!(
                    uuid::Uuid::parse_str(id)?.to_string() == id && id != identity,
                    "invalid target"
                );
                let intent = format!("revoke-intent:{id}");
                if op == "record_device_revocation_intent" {
                    db.execute("INSERT OR IGNORE INTO app_meta VALUES(?,'1')", [&intent])?;
                } else {
                    db.execute(
                        "INSERT INTO app_meta(key,value)
                         SELECT ?1,CASE WHEN EXISTS(SELECT 1 FROM app_meta WHERE key=?2)
                             THEN 'owner' ELSE '1' END
                         ON CONFLICT(key) DO UPDATE SET value=excluded.value
                         WHERE excluded.value='owner'",
                        params![format!("revoked-device:{id}"), intent],
                    )?;
                }
            }
            Ok(json!({}))
        }
        "peer_key_status" => {
            let key = bytes(req, "public_key")?;
            ensure!(key.len() == 32, "bad key");
            let status = pin_status(db, s(req, "identity")?, &key)?;
            Ok(json!({"status":status}))
        }
        "pin" => {
            // Only invoked after the human compares an out-of-band public fingerprint.
            ensure!(
                req["confirmed"].as_bool() == Some(true),
                "verification required"
            );
            let id = s(req, "identity")?;
            let key = bytes(req, "public_key")?;
            ensure!(key.len() == 32, "bad key");
            enrollment::execute_pin(db, id, &key)?;
            Ok(json!({"verified":true}))
        }
        "keypackage" => {
            let kp = KeyPackage::builder()
                .leaf_node_capabilities(suite_policy::capabilities())
                .key_package_lifetime(Lifetime::new(7 * 24 * 3600))
                .build(SUITE, p, &signer, credential(&identity, &signer))?;
            Ok(
                json!({"keypackage":suite_policy::KEY_PACKAGE.encode(&kp.key_package().tls_serialize_detached()?)?}),
            )
        }
        "create" => {
            let gid = s(req, "group")?;
            ensure!(
                MlsGroup::load(p.storage(), &GroupId::from_slice(gid.as_bytes()))?.is_none(),
                "group exists"
            );
            let config = MlsGroupCreateConfig::builder()
                .ciphersuite(SUITE)
                .capabilities(suite_policy::capabilities())
                .use_ratchet_tree_extension(true)
                .wire_format_policy(PURE_CIPHERTEXT_WIRE_FORMAT_POLICY)
                .build();
            let g = MlsGroup::new_with_group_id(
                p,
                &signer,
                &config,
                GroupId::from_slice(gid.as_bytes()),
                credential(&identity, &signer),
            )?;
            Ok(json!({"epoch":g.epoch().as_u64()}))
        }
        "add" => {
            let mut g = load_group(p, s(req, "group")?)?;
            let kp = suite_policy::keypackage(&suite_policy::KEY_PACKAGE.decode(req)?, p.crypto())?;
            check_member(
                db,
                kp.leaf_node().credential(),
                kp.leaf_node().signature_key().as_slice(),
            )?;
            let (commit, welcome, _) = g.add_members(p, &signer, &[kp])?;
            g.merge_pending_commit(p)?;
            calls::reset(db, s(req, "group")?)?;
            roster::check_change_members(db, &g, None)?;
            Ok(
                json!({"commit":suite_policy::COMMIT.encode(&commit.tls_serialize_detached()?)?,"welcome":suite_policy::WELCOME.encode(&welcome.tls_serialize_detached()?)?,"epoch":g.epoch().as_u64()}),
            )
        }
        "join" => {
            let gid = s(req, "group")?;
            let raw = suite_policy::WELCOME.decode(req)?;
            let digest = B64.encode(Sha256::digest(&raw));
            if let Some(group) = MlsGroup::load(p.storage(), &GroupId::from_slice(gid.as_bytes()))?
            {
                suite_policy::check(group.ciphersuite())?;
                ensure!(
                    meta(db, &format!("welcome:{gid}"))? == digest,
                    "group already exists"
                );
                roster::check_change_members(db, &group, None)?;
                return Ok(json!({"already_joined":true}));
            }
            let welcome = suite_policy::welcome(&raw)?;
            let config = MlsGroupJoinConfig::builder()
                .wire_format_policy(PURE_CIPHERTEXT_WIRE_FORMAT_POLICY)
                .build();
            let g = StagedWelcome::new_from_welcome(p, &config, welcome, None)?.into_group(p)?;
            ensure!(
                g.group_id().as_slice() == s(req, "group")?.as_bytes(),
                "wrong group"
            );
            roster::check_change_members(db, &g, None)?;
            if let Some(expected) = req["expected_members"].as_array() {
                let actual: std::collections::BTreeSet<_> = g
                    .members()
                    .map(|m| BasicCredential::try_from(m.credential).map(|c| c.identity().to_vec()))
                    .collect::<std::result::Result<_, _>>()?;
                let expected = expected
                    .iter()
                    .map(|v| {
                        v.as_str()
                            .map(|v| v.as_bytes().to_vec())
                            .context("invalid member")
                    })
                    .collect::<Result<std::collections::BTreeSet<_>>>()?;
                ensure!(actual == expected, "unexpected MLS participant");
            }
            set_meta(db, &format!("welcome:{gid}"), &digest)?;
            Ok(json!({"epoch":g.epoch().as_u64()}))
        }
        "remove" => {
            let gid = s(req, "group")?;
            roster::require_journal_removal(db, gid)?;
            let mut g = load_group(p, gid)?;
            ensure!(
                !roster::group_quarantined(db, &g)?,
                "journal Remove required"
            );
            let target = s(req, "identity")?.as_bytes();
            let member = g
                .members()
                .find(|m| {
                    BasicCredential::try_from(m.credential.clone())
                        .is_ok_and(|c| c.identity() == target)
                })
                .context("no member")?;
            ensure!(member.index != g.own_leaf_index(), "use explicit leave");
            let (commit, _, _) = g.remove_members(p, &signer, &[member.index])?;
            g.merge_pending_commit(p)?;
            calls::reset(db, s(req, "group")?)?;
            Ok(
                json!({"commit":suite_policy::COMMIT.encode(&commit.tls_serialize_detached()?)?,"epoch":g.epoch().as_u64()}),
            )
        }
        "stage_rekey" => {
            let gid = s(req, "group")?;
            let id = s(req, "id")?;
            uuid::Uuid::parse_str(id)?;
            let mut group = load_group(p, gid)?;
            ensure!(
                !roster::group_quarantined(db, &group)?,
                "group member quarantined"
            );
            ensure!(
                !roster::has_id(db, gid, id)?,
                "id reserved for a roster change"
            );
            let old: Option<String> = db
                .query_row(
                    "SELECT envelope FROM outgoing WHERE group_id=? AND id=?",
                    params![gid, id],
                    |r| r.get(0),
                )
                .optional()?;
            if let Some(old) = old {
                return Ok(serde_json::from_str(&old)?);
            }
            check_group(db, &group)?;
            let epoch = group.epoch().as_u64();
            let update = group.self_update(p, &signer, LeafNodeParameters::default())?;
            let envelope = json!({"group":gid,"id":id,"epoch":epoch,"kind":3,"ciphertext":suite_policy::CIPHERTEXT.encode(&update.commit().tls_serialize_detached()?)?});
            db.execute(
                "INSERT INTO outgoing(group_id,id,envelope,status) VALUES(?,?,?,'queued')",
                params![gid, id, serde_json::to_string(&envelope)?],
            )?;
            set_meta(db, &format!("pending:{gid}"), id)?;
            Ok(envelope)
        }
        "saved" | "commit_saved" => save_outgoing(
            db,
            p,
            s(req, "group")?,
            s(req, "id")?,
            req["seq"].as_i64().context("sequence")?,
            op == "commit_saved",
        ),
        "commit_rejected" => {
            let gid = s(req, "group")?;
            let id = s(req, "id")?;
            ensure!(
                req["epoch_conflict_confirmed"].as_bool() == Some(true),
                "explicit conflict required"
            );
            ensure!(
                meta(db, &format!("pending:{gid}"))? == id,
                "pending commit mismatch"
            );
            let mut group = load_group(p, gid)?;
            group.clear_pending_commit(p.storage())?;
            ensure!(db.execute(
                "UPDATE outgoing SET status='rejected' WHERE group_id=? AND id=? AND status='queued'",
                params![gid, id],
            )? == 1, "cannot reject an accepted commit");
            set_meta(db, &format!("pending:{gid}"), "")?;
            Ok(json!({"epoch":group.epoch().as_u64()}))
        }
        "draft_get" => {
            let group = s(req, "group")?;
            let draft = db
                .query_row(
                    "SELECT body,reply_ref FROM conversation_drafts WHERE group_id=?",
                    [group],
                    |r| Ok((r.get::<_, String>(0)?, r.get::<_, Option<String>>(1)?)),
                )
                .optional()?
                .unwrap_or_default();
            let mut result = json!({"text":draft.0});
            if let Some(reply) = draft.1 {
                let reference: Value = serde_json::from_str(&reply)?;
                if message_mutations::deleted(
                    db,
                    group,
                    s(&reference, "id")?,
                    s(&reference, "sender")?,
                )? {
                    db.execute(
                        "UPDATE conversation_drafts SET reply_ref=NULL WHERE group_id=?",
                        [group],
                    )?;
                } else {
                    result["replyTo"] = reference;
                }
            }
            Ok(result)
        }
        "draft_put" => {
            let group = s(req, "group")?;
            let text = s(req, "text")?;
            ensure!(text.len() <= 64000, "draft too large");
            let reply = validated_reply(db, group, req, true)?.map(|r| r.to_string());
            let reply_dropped = !req["replyTo"].is_null() && reply.is_none();
            if text.is_empty() && reply.is_none() {
                db.execute("DELETE FROM conversation_drafts WHERE group_id=?", [group])?;
            } else {
                db.execute(
                    "INSERT INTO conversation_drafts(group_id,body,reply_ref) VALUES(?,?,?) ON CONFLICT(group_id) DO UPDATE SET body=excluded.body,reply_ref=excluded.reply_ref",
                    params![group, text, reply],
                )?;
            }
            Ok(json!({"replyDropped":reply_dropped}))
        }
        "edit_queue" | "delete_queue" => message_mutations::queue(db, p, &signer, &identity, req),
        "relay_custody_config"
        | "relay_custody_accept"
        | "relay_custody_list"
        | "relay_custody_forward"
        | "relay_custody_forget" => relay_custody::execute(db, req),
        "reaction_queue" => message_actions::queue(db, p, &signer, &identity, req),
        "reaction_summary" => message_actions::summary(db, s(req, "group")?, &req["target"]),
        "queue" | "attachment_queue" => {
            let gid = s(req, "group")?;
            let id = s(req, "id")?;
            uuid::Uuid::parse_str(id)?;
            ensure!(
                !roster::has_id(db, gid, id)?,
                "id reserved for a roster change"
            );
            let old: Option<String> = db
                .query_row(
                    "SELECT envelope FROM outgoing WHERE group_id=? AND id=?",
                    params![gid, id],
                    |r| r.get(0),
                )
                .optional()?;
            let reaction_id: bool = db.query_row(
                "SELECT EXISTS(SELECT 1 FROM message_reaction_ids WHERE group_id=? AND id=?)",
                params![gid, id],
                |r| r.get(0),
            )?;
            ensure!(!reaction_id, "id belongs to a reaction");
            let attachment = if op == "attachment_queue" {
                let info = attachments::descriptor(db, gid, id)?;
                let owned: bool = db.query_row(
                    "SELECT source_digest IS NOT NULL FROM private_files WHERE group_id=? AND id=?",
                    params![gid, id],
                    |r| r.get(0),
                )?;
                ensure!(owned, "not a staged attachment");
                Some(info)
            } else {
                let staged: bool = db.query_row(
                    "SELECT EXISTS(SELECT 1 FROM private_files WHERE group_id=? AND id=?)",
                    params![gid, id],
                    |r| r.get(0),
                )?;
                ensure!(!staged, "attachment id conflict");
                None
            };
            if let Some(old) = old {
                let call_id: bool = db.query_row(
                    "SELECT EXISTS(SELECT 1 FROM call_signal_ids WHERE g=? AND id=? AND outbound=1)",
                    params![gid,id], |r|r.get(0),
                )?;
                ensure!(!call_id, "id belongs to a control signal");
                let reaction: bool = db.query_row(
                    "SELECT EXISTS(SELECT 1 FROM message_reaction_ids WHERE group_id=? AND id=?)",
                    params![gid, id],
                    |r| r.get(0),
                )?;
                ensure!(!reaction, "id belongs to a reaction");
                return Ok(serde_json::from_str(&old)?);
            }
            let mut g = load_group(p, gid)?;
            let quarantined = local_pending::blocked(db, &g)?;
            let park = quarantined && attachment.is_none();
            if !park {
                ensure!(!roster::reserved(db, gid)?, "roster transition pending");
                ensure!(!quarantined, "group member quarantined");
                check_group(db, &g)?;
            }
            let forward = local_forward(db, req)?;
            let text = match (&forward, &attachment) {
                // The stored original wins over any client-supplied body.
                (Some((_, stored)), _) => stored.clone(),
                (None, Some(info)) => match info["caption"].as_str() {
                    Some(caption) => format!("📎 {}\n{}", s(info, "name")?, caption),
                    None => format!("📎 {}", s(info, "name")?),
                },
                (None, None) => s(req, "text")?.to_owned(),
            };
            ensure!(text.chars().count() <= 4000, "text too large");
            let reply = local_reply(db, gid, req)?;
            let mut payload = json!({"id":id,"group":gid,"sender":identity,"text":text});
            if let Some(reference) = &reply {
                payload["replyTo"] = reference.clone();
            }
            if let Some((reference, _)) = &forward {
                payload["forwardFrom"] = reference.clone();
            }
            if let Some(info) = &attachment {
                payload["attachment"] = info.clone();
            }
            let result = if park {
                local_pending::park(db, &g, &payload)?
            } else {
                let epoch = g.epoch().as_u64();
                let msg = g.create_message(p, &signer, &serde_json::to_vec(&payload)?)?;
                let result = json!({"id":id,"group":gid,"epoch":epoch,"kind":1,"ciphertext":suite_policy::CIPHERTEXT.encode(&msg.tls_serialize_detached()?)?});
                db.execute(
                    "INSERT INTO outgoing(group_id,id,envelope,status) VALUES(?,?,?,'queued')",
                    params![gid, id, serde_json::to_string(&result)?],
                )?;
                result
            };
            if let Some(info) = &attachment {
                attachments::hide_key(&mut payload, info);
                db.execute(
                    "UPDATE private_files SET sealed=NULL WHERE group_id=? AND id=?",
                    params![gid, id],
                )?;
            }
            conversation_previews::record(db, &mut payload, true)?;
            db.execute(
                "INSERT INTO authored VALUES(?,?,?)",
                params![gid, id, serde_json::to_string(&payload)?],
            )?;
            // Clear only the exact draft submitted and only on the first successful
            // queue transaction. A retry with the same message id must preserve a new draft.
            if let Some(draft) = req["submittedDraft"].as_str() {
                db.execute("DELETE FROM conversation_drafts WHERE group_id=? AND body=? AND reply_ref IS ?", params![gid, draft, reply.map(|r| r.to_string())])?;
            }
            Ok(result)
        }
        "process" => {
            let gid = s(req, "group")?;
            let mut g = load_group(p, gid)?;
            if !journal {
                roster::check_change_members(db, &g, None)?;
            }
            let (processed, sender_id) = open_mls_message(p, &mut g, req)?;
            let sender_leaf = processed.sender().clone();
            match processed.into_content() {
                ProcessedMessageContent::ApplicationMessage(app) => {
                    check_group(db, &g)?;
                    ensure!(
                        req["kind"].is_null() || req["kind"].as_i64() == Some(1),
                        "wrong envelope kind"
                    );
                    let mut event: Value = serde_json::from_slice(&app.into_bytes())?;
                    ensure!(
                        s(&event, "group")? == gid && s(&event, "sender")? == sender_id,
                        "binding mismatch"
                    );
                    if calls::is_control(&event) {
                        return calls::receive(db, &g, gid, &identity, &sender_id, &event);
                    }
                    if message_mutations::is_action(&event) {
                        return message_mutations::receive(db, &event, false);
                    }
                    if message_actions::is_action(&event) {
                        return message_actions::receive(db, &event, false);
                    }
                    let reaction: bool = db.query_row(
                        "SELECT EXISTS(SELECT 1 FROM message_reaction_ids WHERE group_id=? AND id=?)",
                        params![gid, s(&event, "id")?],
                        |r| r.get(0),
                    )?;
                    ensure!(!reaction, "id belongs to a reaction");
                    attachments::receive(db, gid, &mut event)?;
                    conversation_previews::record(db, &mut event, false)?;
                    db.execute(
                        "INSERT INTO incoming(group_id,id,event) VALUES(?,?,?)",
                        params![gid, s(&event, "id")?, serde_json::to_string(&event)?],
                    )?;
                    Ok(event)
                }
                ProcessedMessageContent::StagedCommitMessage(commit) => {
                    let Sender::Member(index) = sender_leaf else {
                        bail!("commit requires a known member");
                    };
                    let member = g.member_at(index).context("unknown committer")?;
                    check_member(db, &member.credential, &member.signature_key)?;
                    ensure!(
                        req["kind"].is_null() || req["kind"].as_i64() == Some(3),
                        "wrong envelope kind"
                    );
                    let competing_update =
                        roster::release_reservation_for_recovery(db, p, &mut g, req, journal)?;
                    let authenticated_delivery = req["sender"].is_string();
                    let before = authenticated_delivery
                        .then(|| roster::members(&g))
                        .transpose()?;
                    let old_epoch = g.epoch().as_u64();
                    g.merge_staged_commit(p, *commit)?;
                    calls::reset(db, gid)?;
                    check_group(db, &g)?;
                    if journal && roster::revoked_add(db, &req["rosterTransition"])? {
                        ensure!(g.is_active(), "restricted Add cannot evict this device");
                    }
                    if !journal {
                        roster::check_change_members(db, &g, None)?;
                    }
                    let mut unchanged_members = false;
                    let mut recovery_remove = false;
                    let mut admitted_device = None;
                    if let Some(before) = before {
                        // A device removed from the group must not be able to veto its own removal.
                        // On all remaining devices, roster, cursor and consent commit atomically.
                        if g.is_active() {
                            let after = roster::members(&g)?;
                            unchanged_members = before == after;
                            (admitted_device, recovery_remove) = roster::validate_change(
                                db, p, old_epoch, &before, &after, req, journal,
                            )?;
                        }
                    }
                    ensure!(
                        !competing_update || unchanged_members,
                        "competing Commit must preserve membership"
                    );
                    Ok(
                        json!({"epoch":g.epoch().as_u64(),"active":g.is_active(),"unchangedMembers":unchanged_members,"recoveryRemove":recovery_remove,"admittedDevice":admitted_device}),
                    )
                }
                _ => bail!("unsupported event"),
            }
        }
        "journal_bundle_import" => journal_bundle::import(db, p, req),
        "ingest" => {
            let gid = s(req, "group")?;
            let seq = req["seq"].as_i64().context("sequence")?;
            let last: Option<i64> = db
                .query_row(
                    "SELECT seq FROM local_cursors WHERE group_id=?",
                    [gid],
                    |r| r.get(0),
                )
                .optional()?;
            let last = last.unwrap_or(0);
            let raw = suite_policy::CIPHERTEXT.decode(req)?;
            let digest = if raw.is_empty() {
                bytes(req, "digest")?
            } else {
                Sha256::digest(&raw).to_vec()
            };
            ensure!(digest.len() == 32, "invalid digest");
            if req["digest"]
                .as_str()
                .is_some_and(|value| !value.is_empty())
            {
                ensure!(bytes(req, "digest")? == digest, "digest mismatch");
            }
            let envelope = json!({"digest":B64.encode(&digest),"sender":s(req,"sender")?,"id":s(req,"id")?,"epoch":req["epoch"],"kind":req["kind"]});
            let canonical = serde_json::to_string(&envelope)?;
            if seq <= last {
                let old: String = db.query_row(
                    "SELECT envelope FROM received WHERE group_id=? AND seq=?",
                    params![gid, seq],
                    |r| r.get(0),
                )?;
                let mut old: Value = serde_json::from_str(&old)?;
                // Normalize records from the initial local storage format without consuming MLS again.
                if let Some(ciphertext) = old["ciphertext"].as_str() {
                    let previous = if ciphertext.is_empty() {
                        bytes(&old, "digest")?
                    } else {
                        Sha256::digest(B64.decode(ciphertext)?).to_vec()
                    };
                    old["digest"] = json!(B64.encode(previous));
                    old.as_object_mut()
                        .context("envelope")?
                        .remove("ciphertext");
                }
                ensure!(old == envelope, "sequence payload changed");
                if let Some(cursor) = req["cursor"].as_str().filter(|value| !value.is_empty()) {
                    if seq == last {
                        save_delivery_cursor(db, gid, seq, cursor)?;
                    }
                }
                return Ok(json!({"duplicate":true,"seq":last}));
            }
            ensure!(seq == last + 1, "SYNC_GAP");
            ensure!(
                matches!(req["kind"].as_i64(), Some(1 | 3)),
                "unsupported ingest kind"
            );
            let own_sender = s(req, "sender")? == identity;
            let result = if own_sender && roster::has_id(db, gid, s(req, "id")?)? {
                roster::reconcile_journal_echo(db, p, req, &digest, seq)?;
                json!({"own":true})
            } else if own_sender {
                let own: String = db.query_row(
                    "SELECT envelope FROM outgoing WHERE group_id=? AND id=?",
                    params![gid, s(req, "id")?],
                    |r| r.get(0),
                )?;
                let own: Value = serde_json::from_str(&own)?;
                ensure!(
                    own["epoch"] == req["epoch"] && own["kind"] == req["kind"],
                    "own envelope metadata mismatch"
                );
                if s(req, "ciphertext")?.is_empty() {
                    ensure!(
                        Sha256::digest(bytes(&own, "ciphertext")?).as_slice()
                            == bytes(req, "digest")?,
                        "own digest mismatch"
                    );
                } else {
                    ensure!(
                        s(&own, "ciphertext")? == s(req, "ciphertext")?,
                        "own ciphertext mismatch"
                    );
                }
                save_outgoing(db, p, gid, s(req, "id")?, seq, false)?;
                json!({"own":true})
            } else if direct_ingress::reconcile(db, p, req, &envelope)? {
                // Already decrypted locally. Only the server path advances its cursor.
                json!({"duplicate":true,"id":s(req,"id")?})
            } else {
                let group = load_group(p, gid)?;
                ensure!(
                    req["epoch"].as_u64() == Some(group.epoch().as_u64()),
                    "epoch mismatch"
                );
                let mut process = req.clone();
                process["op"] = json!("process");
                // Only this contiguous, digest-checked ingest path can enable
                // the restricted journal authorization in process.
                let event = execute_with_journal(db, p, &process, true)?;
                if req["kind"].as_i64() == Some(3) {
                    if let Some(device) = event["admittedDevice"].as_str() {
                        delivery_receipts::link(db, gid, device, s(req, "sender")?, seq, &digest)?;
                    }
                    if event["unchangedMembers"] == true {
                        queued_epoch::record_update(
                            db,
                            gid,
                            group.epoch().as_u64(),
                            event["epoch"].as_u64().context("missing new epoch")?,
                        )?;
                    } else {
                        // Contiguous sync has reconciled every own write accepted
                        // before this change. Preserve remaining texts locally.
                        roster::hold_authored(db, gid)?;
                        if event["recoveryRemove"] == true {
                            queued_epoch::record_recovery_remove(
                                db,
                                gid,
                                group.epoch().as_u64(),
                                event["epoch"].as_u64().context("missing recovery epoch")?,
                            )?;
                        }
                    }
                } else {
                    ensure!(s(&event, "id")? == s(req, "id")?, "message id mismatch");
                }
                event
            };
            db.execute(
                "INSERT INTO received VALUES(?,?,?)",
                params![gid, seq, canonical],
            )?;
            delivery_receipts::record(db, gid, seq, &digest)?;
            save_delivery_cursor(db, gid, seq, req["cursor"].as_str().unwrap_or(""))?;
            Ok(json!({"event":result,"seq":seq}))
        }
        "cursor" => {
            let value: Option<(i64, String, bool, bool)> = db
                .query_row(
                    "SELECT c.seq,c.cursor,EXISTS(
                        SELECT 1 FROM received r WHERE r.group_id=c.group_id AND r.seq=c.seq
                     ),EXISTS(
                        SELECT 1 FROM app_meta m WHERE m.key='verified-delivery-cursor:' || c.group_id
                        AND m.value=c.seq || ':' || c.cursor
                     ) FROM local_cursors c WHERE c.group_id=?",
                    [s(req, "group")?],
                    |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?, r.get(3)?)),
                )
                .optional()?;
            let (seq, cursor, has_received, verified) = value.unwrap_or_default();
            let mut result = json!({"seq":seq,"cursor":cursor,"hasReceived":has_received,"cursorVerified":verified});
            if has_received
                && req["receiptAfter"]
                    .as_i64()
                    .is_some_and(|after| seq > after)
            {
                result["deliveryReceipt"] =
                    delivery_receipts::issue(db, p, &signer, s(req, "group")?, &identity, seq)?;
            }
            Ok(result)
        }
        "direct_receipt_verify" => direct_receipts::accept(db, p, req),
        "device_receipt_verify" => {
            let seq = delivery_receipts::accept(
                db,
                p,
                s(req, "group")?,
                &identity,
                s(req, "deviceProof")?,
            )?;
            Ok(json!({"accepted":seq.is_some(),"seq":seq}))
        }
        "dispatch_current" => standard_dispatch_current(db, p, req, false),
        // A denied protected write may race a durable receipt. This read-only
        // answer cannot authorize, settle, acknowledge or modify any message.
        "dispatch_settled" => {
            let attempt = &req["attempt"];
            let raw: Option<String> = db
                .query_row(
                    "SELECT envelope FROM outgoing WHERE group_id=? AND id=? AND status='saved' AND seq>0",
                    params![s(attempt, "group")?, s(attempt, "id")?],
                    |row| row.get(0),
                )
                .optional()?;
            let saved = raw
                .map(|raw| serde_json::from_str::<Value>(&raw))
                .transpose()?;
            Ok(json!({"alreadySaved":saved.as_ref() == Some(attempt)}))
        }
        "outbox_pending" => {
            let pending: bool = db.query_row(
                "SELECT EXISTS(SELECT 1 FROM outgoing o WHERE status='queued' AND NOT EXISTS (
                    SELECT 1 FROM roster_transitions t WHERE t.group_id=o.group_id AND t.status='pending'))",
                [],
                |row| row.get(0),
            )?;
            Ok(json!({"pending": pending}))
        }
        "outbox" => {
            let dispatch = req["dispatch"].as_bool().unwrap_or(false);
            if dispatch && (req["protectedHandoff"] == true || !directory_provisioned(db)?) {
                local_pending::prepare(db, p, &signer)?;
            }
            let mut q = db.prepare(OUTBOX_DISPATCH_QUERY)?;
            // Candidate selection does not authorize network output. The
            // protected transport verifies the locked snapshot at every write.
            if dispatch && req["protectedHandoff"] != true && directory_provisioned(db)? {
                let mut held = q
                    .query_map([], |row| row.get::<_, String>(1))?
                    .collect::<rusqlite::Result<std::collections::BTreeSet<_>>>()?;
                held.extend(local_pending::groups(db)?);
                return Ok(json!({"messages":[],"heldGroups":held,"preparing":false}));
            }
            let mut first_pending = std::collections::HashMap::<String, i64>::new();
            let mut rows = q.query([])?;
            let mut values = Vec::new();
            while let Some(row) = rows.next()? {
                if dispatch {
                    // Count all locally authored rows, including writes already
                    // acknowledged while an older envelope is still retrying.
                    // Gaps from other groups only make this bound conservative.
                    let order = row.get::<_, i64>(0)?;
                    let group = row.get::<_, String>(1)?;
                    if !dispatch_window_allows(&mut first_pending, group, order) {
                        continue;
                    }
                }
                values.push(serde_json::from_str::<Value>(&row.get::<_, String>(3)?)?);
            }
            if dispatch {
                let (mut held, reordered) = queued_epoch::refresh(db, p, &signer, &mut values)?;
                held.extend(local_pending::groups(db)?);
                // Yield the write transaction between bounded MLS windows.
                let preparing = reordered && values.is_empty();
                return Ok(json!({"messages":values,"heldGroups":held,"preparing":preparing}));
            }
            Ok(json!({"messages":values,"localPendingCount":local_pending::count(db)?}))
        }
        "history" => {
            let mut q = db.prepare(
                "SELECT event FROM incoming_display WHERE group_id=? ORDER BY rowid LIMIT 1000",
            )?;
            let rows = q.query_map([s(req, "group")?], |r| r.get::<_, String>(0))?;
            let values = rows
                .map(|r| Ok(attachments::view(serde_json::from_str::<Value>(&r?)?)))
                .collect::<Result<Vec<_>>>()?;
            Ok(json!({"events":values}))
        }
        "observe_message_blocks" => nearby::observe_message_blocks(db, req),
        "profile_label" => {
            let label: Option<String> = db
                .query_row(
                    "SELECT value FROM app_meta WHERE key='profile_label'",
                    [],
                    |row| row.get(0),
                )
                .optional()?;
            Ok(json!({"label": label.unwrap_or_default()}))
        }
        "profile_label_set" | "profile_label_import" => {
            let label = s(req, "label")?;
            ensure!(
                label.len() <= 384
                    && !label.chars().any(|c| c.is_control()
                        || matches!(c, '\u{202a}'..='\u{202e}' | '\u{2066}'..='\u{2069}')),
                "invalid label"
            );
            if op == "profile_label_import" {
                db.execute("INSERT INTO app_meta(key,value) VALUES('profile_label',?) ON CONFLICT(key) DO NOTHING", [label])?;
            } else {
                set_meta(db, "profile_label", label)?;
            }
            Ok(json!({"saved":true}))
        }
        "profile_put" => {
            // A verified replacement invalidates the previous rotation journal.
            if let Some(old) = db
                .query_row(
                    "SELECT value FROM app_meta WHERE key='local_profile'",
                    [],
                    |row| row.get::<_, String>(0),
                )
                .optional()?
            {
                let profile: Value = serde_json::from_str(&old)?;
                if profile["refreshToken"] != req["profile"]["refreshToken"] {
                    db.execute("DELETE FROM app_meta WHERE key IN ('refresh_pending','refresh_completed_request')", [])?;
                }
            }
            set_meta(
                db,
                "local_profile",
                &serde_json::to_string(&req["profile"])?,
            )?;
            Ok(json!({"saved":true}))
        }
        "profile" => Ok(serde_json::from_str(&meta(db, "local_profile")?)?),
        "peer_processed" => {
            let gid = s(req, "group")?;
            let seq = req["seq"].as_i64().context("missing sequence")?;
            ensure!(seq > 0, "invalid sequence");
            db.execute(
                "INSERT INTO peer_receipts(group_id,seq) VALUES(?,?) ON CONFLICT(group_id) DO UPDATE SET seq=max(seq,excluded.seq)",
                params![gid, seq],
            )?;
            Ok(json!({"saved":true}))
        }
        "conversation_previews" => conversation_previews::list(db),
        "conversation_seen" => {
            let changed = db.execute("UPDATE conversation_previews SET unread=0 WHERE group_id=? AND last_incoming=? AND unread>0", params![s(req,"group")?,s(req,"id")?])?;
            Ok(json!({"updated":changed}))
        }
        "search_history" => history_search::search(
            db,
            s(req, "group")?,
            s(req, "query")?,
            match (&req["fromMs"], &req["untilMs"]) {
                (Value::Null, Value::Null) => None,
                (start, end) => Some((
                    start.as_i64().context("invalid start")?,
                    end.as_i64().context("invalid end")?,
                )),
            },
        ),
        "pin_message_local" => favorites::pin(db, req),
        "favorites_set" => favorites::set(db, req),
        "favorites_list" => favorites::list(db, req),
        "history_page" => history_page::read(db, req),
        "conversation_media" => conversation_media::list(db, req),
        "timeline" => {
            let gid = s(req, "group")?;
            let peer_seq = db
                .query_row(
                    "SELECT seq FROM peer_receipts WHERE group_id=?",
                    [gid],
                    |r| r.get::<_, i64>(0),
                )
                .optional()?
                .unwrap_or(0);
            let limit = req
                .get("limit")
                .map(|v| {
                    v.as_i64()
                        .filter(|n| (1..=1000).contains(n))
                        .context("invalid timeline limit")
                })
                .transpose()?
                .unwrap_or(1000);
            let (mut own_before, mut incoming_before) = (0_i64, 0_i64);
            let mut entries = Vec::new();
            let mut q=db.prepare("SELECT a.event,o.status,o.seq,a.rowid,EXISTS(SELECT 1 FROM direct_confirmations d WHERE d.group_id=o.group_id AND d.id=o.id),EXISTS(
                SELECT 1 FROM received r WHERE r.group_id=a.group_id AND r.seq=o.seq
                AND json_extract(r.envelope,'$.id')=o.id
                AND json_extract(r.envelope,'$.sender')=json_extract(a.event,'$.sender')
                AND (EXISTS (SELECT 1 FROM device_confirmations c WHERE c.group_id=r.group_id AND c.seq>=r.seq)
                    OR EXISTS (SELECT 1 FROM device_suffix_confirmations c WHERE c.group_id=r.group_id AND c.floor<r.seq AND c.seq>=r.seq))) FROM authored_display a JOIN outgoing o ON o.group_id=a.group_id AND o.id=a.id WHERE a.group_id=? ORDER BY a.rowid DESC LIMIT ?")?;
            let rows = q.query_map(params![gid, limit + 1], |r| {
                Ok((
                    r.get::<_, String>(0)?,
                    r.get::<_, String>(1)?,
                    r.get::<_, Option<i64>>(2)?,
                    r.get::<_, i64>(3)?,
                    r.get::<_, bool>(4)?,
                    r.get::<_, bool>(5)?,
                ))
            })?;
            for (index, row) in rows.enumerate() {
                let (event, status, seq, rowid, direct_confirmed, confirmed) = row?;
                if index == limit as usize {
                    own_before = rowid;
                    break;
                }
                let mut event = attachments::view(serde_json::from_str(&event)?);
                event["status"] = if direct_confirmed || (status == "saved" && confirmed) {
                    json!("device_confirmed")
                } else if status == "saved" && seq.is_some_and(|s| s <= peer_seq) {
                    json!("delivered")
                } else {
                    json!(status)
                };
                event["seq"] = json!(seq);
                event["own"] = json!(true);
                entries.push(event);
            }
            // The query limits to the newest authored rows. Keep creation order
            // among pending messages with no server sequence in the stable sort.
            entries.reverse();
            let first_incoming = entries.len();
            let mut q=db.prepare("SELECT i.event,(SELECT min(r.seq) FROM received r WHERE r.group_id=i.group_id AND json_extract(r.envelope,'$.id')=i.id),i.rowid FROM incoming_display i WHERE i.group_id=? ORDER BY i.rowid DESC LIMIT ?")?;
            let rows = q.query_map(params![gid, limit + 1], |r| {
                Ok((
                    r.get::<_, String>(0)?,
                    r.get::<_, Option<i64>>(1)?,
                    r.get::<_, i64>(2)?,
                ))
            })?;
            for (index, row) in rows.enumerate() {
                let (event, seq, rowid) = row?;
                if index == limit as usize {
                    incoming_before = rowid;
                    break;
                }
                let mut event = attachments::view(serde_json::from_str(&event)?);
                event["status"] = json!("received");
                event["seq"] = json!(seq);
                event["own"] = json!(false);
                entries.push(event);
            }
            entries[first_incoming..].reverse();
            message_actions::decorate(db, gid, &mut entries)?;
            message_mutations::decorate(db, gid, &mut entries)?;
            entries.sort_by_key(|event| {
                (
                    event["seq"].as_i64().unwrap_or(i64::MAX),
                    if event["seq"].is_null() {
                        event["localTimeMs"].as_i64().unwrap_or_default()
                    } else {
                        0
                    },
                )
            });
            let last_incoming: Option<String> = db
                .query_row(
                    "SELECT last_incoming FROM conversation_previews WHERE group_id=? AND unread>0",
                    [gid],
                    |r| r.get(0),
                )
                .optional()?
                .flatten();
            // The chat badge covers all queued user-visible messages, even
            // when only the newest authored rows are loaded. Control envelopes
            // without a timeline entry are never counted as outgoing messages.
            let queued_count = if own_before == 0 {
                entries
                    .iter()
                    .filter(|event| {
                        event["status"] == "queued" || event["status"] == "local_pending"
                    })
                    .count() as i64
            } else {
                db.query_row(
                    "SELECT count(*) FROM outgoing o
                     WHERE o.group_id=? AND o.status IN ('queued','local_pending') AND EXISTS (
                         SELECT 1 FROM authored a WHERE a.group_id=o.group_id AND a.id=o.id
                     ) AND NOT EXISTS (
                         SELECT 1 FROM direct_confirmations d WHERE d.group_id=o.group_id AND d.id=o.id
                     )",
                    [gid],
                    |row| row.get::<_, i64>(0),
                )?
            };
            let older = (own_before > 0 || incoming_before > 0).then(
                || json!({"group":gid,"ownThrough":own_before,"incomingThrough":incoming_before}),
            );
            Ok(
                json!({"messages":entries,"queuedCount":queued_count,"peerRevocation":roster::pending_removal_notice(db,gid)?,"hasRestoredHistory":db.query_row("SELECT EXISTS(SELECT 1 FROM restored_history WHERE group_id=?)", [gid], |r|r.get::<_,bool>(0))?,"unseenThrough":last_incoming,"older":older,"pinned":favorites::pinned(db,gid)?}),
            )
        }
        _ => bail!("unknown operation"),
    }
}

pub const MAX_LOCAL_COMMAND_BYTES: usize = attachments::MAX_REQUEST;

pub fn execute_json(path: &str, input: &str) -> Result<String> {
    let req = attachments::parse_command(input)?;
    if req["op"] == "archive_read" {
        return profile_archive::read(path, &req);
    }
    if req["op"] == "derive_server_credential_v2" {
        return onboarding::server_credential(&req);
    }
    let pass = s(&req, "passphrase")?;
    let db = open_store(path, pass)?;
    transact(&db, &req)
}

pub fn validate_keypackage(input: &str) -> Result<String> {
    Ok(serde_json::to_string(&directory::validate(
        &serde_json::from_str(input)?,
    )?)?)
}

#[derive(Debug)]
struct UnsupportedProfileMode;

impl std::fmt::Display for UnsupportedProfileMode {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.write_str("unsupported local security profile")
    }
}

// Older stores and unfinished onboarding can lack the profile record. Once a
// record exists the reader must understand its mode before enabling WAL or
// applying even an otherwise compatible migration.
fn check_stored_mode(db: &Connection) -> Result<()> {
    let kind: Option<String> = db
        .query_row(
            "SELECT type FROM sqlite_schema WHERE name='app_meta'",
            [],
            |row| row.get(0),
        )
        .optional()?;
    match kind.as_deref() {
        None => return Ok(()),
        Some("table") => (),
        _ => bail!("invalid local metadata"),
    }
    let raw: Option<String> = db
        .query_row(
            "SELECT value FROM app_meta WHERE key='local_profile'",
            [],
            |row| row.get(0),
        )
        .optional()?;
    if let Some(raw) = raw {
        supports_local_profile(&serde_json::from_str(&raw)?)
            .then_some(())
            .context(UnsupportedProfileMode)?;
    }
    Ok(())
}

pub(crate) fn open_store(path: &str, pass: &str) -> Result<Connection> {
    ensure!(pass.len() >= 16, "passphrase too short");
    let mut db = Connection::open(path)?;
    db.pragma_update(None, "key", pass)?;
    db.execute_batch("PRAGMA trusted_schema=OFF; PRAGMA temp_store=MEMORY;")?;
    // Refuse a build where encryption support was accidentally omitted.
    let cipher: String = db.query_row("PRAGMA cipher_version", [], |r| r.get(0))?;
    ensure!(!cipher.is_empty(), "SQLCipher required");
    let application_id: i32 = db.query_row("PRAGMA application_id", [], |r| r.get(0))?;
    ensure!(
        application_id != profile_archive::TEXT_ARCHIVE_ID,
        "recovery archive must be opened read-only"
    );
    check_stored_mode(&db)?;
    db.pragma_update(None, "journal_mode", "WAL")?;
    db.pragma_update(None, "synchronous", "FULL")?;
    db.busy_timeout(std::time::Duration::from_secs(5))?;
    profile_schema::migrate(&mut db)?;
    calls::schema(&db)?;
    delivery_receipts::schema(&db)?;
    direct_receipts::schema(&db)?;
    db.execute_batch("CREATE TABLE IF NOT EXISTS conversation_previews(
        group_id TEXT PRIMARY KEY,preview TEXT NOT NULL,own INTEGER NOT NULL,local_ms INTEGER NOT NULL,
        unread INTEGER NOT NULL,last_incoming TEXT)")?;
    db.execute_batch("CREATE TABLE IF NOT EXISTS app_meta(key TEXT PRIMARY KEY,value TEXT NOT NULL);
      CREATE TABLE IF NOT EXISTS directory_consents(
        invitation TEXT PRIMARY KEY,sender TEXT NOT NULL,sender_key BLOB NOT NULL,
        recipient TEXT NOT NULL,username TEXT NOT NULL,joined_group TEXT UNIQUE,keypackage TEXT
      );
      CREATE TABLE IF NOT EXISTS pins(identity TEXT PRIMARY KEY,public_key BLOB NOT NULL);
      CREATE INDEX IF NOT EXISTS pins_key_identity ON pins(public_key,identity);
      CREATE TRIGGER IF NOT EXISTS pins_no_new_alias BEFORE INSERT ON pins
        WHEN EXISTS (SELECT 1 FROM pins WHERE public_key=NEW.public_key AND identity<>NEW.identity)
         AND NOT EXISTS (SELECT 1 FROM pins WHERE identity=NEW.identity AND public_key=NEW.public_key)
        BEGIN SELECT RAISE(ABORT,'device key already pinned'); END;
      CREATE TABLE IF NOT EXISTS outgoing(group_id TEXT,id TEXT,envelope TEXT NOT NULL,status TEXT NOT NULL,seq INTEGER,PRIMARY KEY(group_id,id));
      CREATE INDEX IF NOT EXISTS outbox_queued ON outgoing(status) WHERE status='queued';
      CREATE INDEX IF NOT EXISTS outbox_queued_group ON outgoing(group_id) WHERE status='queued';
      CREATE TABLE IF NOT EXISTS local_pending_text(group_id TEXT NOT NULL,id TEXT NOT NULL,source_epoch INTEGER NOT NULL,audience TEXT NOT NULL,PRIMARY KEY(group_id,id));
      CREATE INDEX IF NOT EXISTS local_pending_epoch ON local_pending_text(group_id,source_epoch);
      CREATE INDEX IF NOT EXISTS outbox_local_pending ON outgoing(group_id) WHERE status='local_pending';
      CREATE TABLE IF NOT EXISTS direct_pending(group_id TEXT NOT NULL,id TEXT NOT NULL,envelope TEXT NOT NULL,PRIMARY KEY(group_id,id));
      CREATE TABLE IF NOT EXISTS incoming(group_id TEXT,id TEXT,event TEXT NOT NULL,PRIMARY KEY(group_id,id));
      CREATE TABLE IF NOT EXISTS received(group_id TEXT,seq INTEGER,envelope TEXT NOT NULL,PRIMARY KEY(group_id,seq));
      CREATE TABLE IF NOT EXISTS local_cursors(group_id TEXT PRIMARY KEY,seq INTEGER NOT NULL,cursor TEXT NOT NULL);")?;
    db.execute_batch("CREATE TABLE IF NOT EXISTS roster_transitions(group_id TEXT NOT NULL,id TEXT NOT NULL,binding TEXT NOT NULL,transition TEXT NOT NULL,status TEXT NOT NULL,seq INTEGER,PRIMARY KEY(group_id,id));
      CREATE TABLE IF NOT EXISTS pending_device_removals(group_id TEXT PRIMARY KEY,source_epoch INTEGER NOT NULL,removals INTEGER NOT NULL);
      CREATE UNIQUE INDEX IF NOT EXISTS pending_roster_per_group ON roster_transitions(group_id) WHERE status='pending';")?;
    db.execute_batch("CREATE TABLE IF NOT EXISTS peer_receipts(group_id TEXT PRIMARY KEY,seq INTEGER NOT NULL);
      CREATE TABLE IF NOT EXISTS authored(group_id TEXT,id TEXT,event TEXT NOT NULL,PRIMARY KEY(group_id,id));")?;
    db.execute_batch(
        "CREATE TABLE IF NOT EXISTS private_downloads(
        group_id TEXT NOT NULL,id TEXT NOT NULL,size INTEGER NOT NULL,prefix BLOB NOT NULL,
        updated INTEGER NOT NULL,PRIMARY KEY(group_id,id));",
    )?;
    db.execute_batch("CREATE TABLE IF NOT EXISTS private_files(group_id TEXT NOT NULL,id TEXT NOT NULL,descriptor TEXT NOT NULL,sealed BLOB,source_digest BLOB,PRIMARY KEY(group_id,id));")?;
    db.execute_batch("CREATE TABLE IF NOT EXISTS conversation_drafts(group_id TEXT PRIMARY KEY,body TEXT NOT NULL);")?;
    // Each lookup walks the selected conversation in reverse insertion order.
    db.execute_batch(
        "CREATE INDEX IF NOT EXISTS authored_search_group ON authored(group_id);
                      CREATE INDEX IF NOT EXISTS incoming_search_group ON incoming(group_id);",
    )?;
    history_page::create_indices(&db)?;
    message_actions::schema(&db)?;
    message_mutations::schema(&db)?;
    relay_custody::schema(&db)?;
    db.execute_batch(
        "CREATE TABLE IF NOT EXISTS restored_history(
        group_id TEXT NOT NULL, seq INTEGER NOT NULL, id TEXT NOT NULL, sender TEXT NOT NULL,
        source TEXT NOT NULL, body TEXT NOT NULL, local_ms INTEGER NOT NULL,
        PRIMARY KEY(group_id,seq), UNIQUE(group_id,id))",
    )?;
    db.execute_batch("CREATE TABLE IF NOT EXISTS message_favorites(
        position INTEGER PRIMARY KEY AUTOINCREMENT,group_id TEXT NOT NULL,own INTEGER NOT NULL,
        message_id TEXT NOT NULL,UNIQUE(group_id,own,message_id));
        CREATE TABLE IF NOT EXISTS chat_message_pin(group_id TEXT PRIMARY KEY,message_id TEXT NOT NULL,own INTEGER NOT NULL)")?;
    let migration = db.transaction_with_behavior(rusqlite::TransactionBehavior::Immediate)?;
    let has_reply: bool = migration.query_row(
        "SELECT EXISTS(SELECT 1 FROM pragma_table_info('conversation_drafts') WHERE name='reply_ref')",
        [], |r| r.get(0),
    )?;
    if !has_reply {
        migration.execute_batch("ALTER TABLE conversation_drafts ADD COLUMN reply_ref TEXT")?;
    }
    roster::migrate_legacy_quarantines(&migration)?;
    migration.commit()?;
    Ok(db)
}

pub(crate) fn transact(db: &Connection, req: &Value) -> Result<String> {
    relay_custody::observe_clock(db, req)?;
    let behavior = if matches!(
        req["op"].as_str(),
        Some(
            "search_history"
                | "dispatch_settled"
                | "timeline"
                | "history_transfer_list"
                | "history_page"
                | "conversation_media"
                | "favorites_list"
        )
    ) {
        rusqlite::TransactionBehavior::Deferred
    } else {
        rusqlite::TransactionBehavior::Immediate
    };
    let tx = rusqlite::Transaction::new_unchecked(db, behavior)?;
    runtime_profile_policy::check(&tx, req)?;
    let p = Provider {
        crypto: RustCrypto::default(),
        storage: SqliteStorageProvider::new(&tx),
    };
    let result = execute(&tx, &p, req)?;
    if req["crash_before_commit"].as_bool() == Some(true) {
        std::process::abort();
    }
    tx.commit()?;
    Ok(serde_json::to_string(&result)?)
}

/// Read-only context for one queued MLS application message while its profile
/// database remains under `BEGIN IMMEDIATE`. This is evidence for a caller's
/// additional gates, not transport authorization by itself.
pub(crate) fn queued_dispatch_snapshot(
    db: &Connection,
    group_id: &str,
    message_id: &str,
) -> Result<api::QueuedDispatchSnapshot> {
    ensure!(
        uuid::Uuid::parse_str(message_id).is_ok(),
        "invalid message id"
    );
    let p = Provider {
        crypto: RustCrypto::default(),
        storage: SqliteStorageProvider::new(db),
    };
    let group = load_group(&p, group_id)?;
    ensure!(
        group.is_active() && group.pending_commit().is_none(),
        "MLS group unavailable"
    );
    roster::check_change_members(db, &group, None)?;
    let (envelope_raw, call_control) = selected_dispatch_row(db, group_id, message_id)?;
    ensure!(!call_control, "control messages use the call path");
    let envelope: Value = serde_json::from_str(&envelope_raw)?;
    ensure!(
        envelope["group"].as_str() == Some(group_id)
            && envelope["id"].as_str() == Some(message_id)
            && envelope["kind"].as_i64() == Some(1),
        "queued message binding mismatch"
    );
    let envelope_epoch = envelope["epoch"]
        .as_u64()
        .context("missing envelope epoch")?;
    let ciphertext = B64.decode(s(&envelope, "ciphertext")?)?;
    let mls = MlsMessageIn::tls_deserialize_exact(&ciphertext)?.try_into_protocol_message()?;
    let current_epoch = group.epoch().as_u64();
    ensure!(
        envelope_epoch == current_epoch
            && mls.epoch().as_u64() == current_epoch
            && mls.group_id() == &GroupId::from_slice(group_id.as_bytes())
            && mls.content_type() == ContentType::Application
            && mls.wire_format() == WireFormat::PrivateMessage,
        "queued message epoch is stale"
    );
    let members = roster::members(&group)?
        .into_iter()
        .map(|(device_id, signing_key)| api::DispatchMember {
            device_id,
            signing_key,
        })
        .collect();
    Ok(api::QueuedDispatchSnapshot {
        group_id: group_id.to_owned(),
        message_id: message_id.to_owned(),
        envelope: envelope_raw,
        current_epoch,
        envelope_epoch,
        members,
    })
}

fn selected_dispatch_row(db: &Connection, group: &str, message: &str) -> Result<(String, bool)> {
    let mut query = db.prepare(OUTBOX_DISPATCH_QUERY)?;
    let mut rows = query.query([])?;
    let mut first_pending = std::collections::HashMap::<String, i64>::new();
    while let Some(row) = rows.next()? {
        let order = row.get::<_, i64>(0)?;
        let queued_group = row.get::<_, String>(1)?;
        let queued_id = row.get::<_, String>(2)?;
        if dispatch_window_allows(&mut first_pending, queued_group.clone(), order)
            && queued_group == group
            && queued_id == message
        {
            return Ok((row.get(3)?, row.get(4)?));
        }
    }
    bail!("message is outside the dispatch window")
}

// Forwarding reads from three stores that disagree on shape and on whether a
// deletion has been applied. These tests pin the behaviour that made that
// divergence a real defect: a restored-history row used to be read as JSON (it is
// plain text in the body column), and a tombstoned copy used to be forwarded
// because only the immutable envelope was consulted.
#[cfg(test)]
mod forward_tests {
    use super::*;

    fn store(with_projections: bool) -> Connection {
        let db = Connection::open_in_memory().unwrap();
        db.execute_batch(
            "CREATE TABLE authored(group_id TEXT,id TEXT,event TEXT);
             CREATE TABLE incoming(group_id TEXT,id TEXT,event TEXT);
             CREATE TABLE restored_history(group_id TEXT,seq INTEGER,id TEXT,sender TEXT,
               source TEXT,body TEXT,local_ms INTEGER);",
        )
        .unwrap();
        message_mutations::schema(&db).unwrap();
        if !with_projections {
            // A legacy store predates the projection views; the reader must fall
            // back to the raw envelopes instead of failing.
            db.execute_batch("DROP VIEW authored_display; DROP VIEW incoming_display;")
                .unwrap();
        }
        db
    }

    fn origin(id: &str) -> String {
        format!(r#"{{"id":"{id}","sender":"alice","group":"AB","text":"shared","localTimeMs":7}}"#)
    }

    #[test]
    fn restored_history_body_is_text_not_json() {
        let db = store(true);
        db.execute(
            "INSERT INTO restored_history VALUES('AB',3,'8f1c2f6e-0a1b-4c2d-9e3f-111111111111','alice','device','restored text',7)",
            [],
        )
        .unwrap();
        let forward = local_forward(
            &db,
            &json!({"forwardFrom":{"id":"8f1c2f6e-0a1b-4c2d-9e3f-111111111111","sender":"alice"}}),
        )
        .unwrap()
        .expect("restored copy must be forwardable");
        assert_eq!(forward.1, "restored text");
    }

    #[test]
    fn tombstoned_copy_is_not_forwarded() {
        let db = store(true);
        db.execute(
            "INSERT INTO incoming VALUES('AB','8f1c2f6e-0a1b-4c2d-9e3f-222222222222',?)",
            [origin("8f1c2f6e-0a1b-4c2d-9e3f-222222222222")],
        )
        .unwrap();
        db.execute(
            "INSERT INTO message_mutations VALUES('AB','a1','8f1c2f6e-0a1b-4c2d-9e3f-222222222222','alice',1,1,'','{}',0)",
            [],
        )
        .unwrap();
        // The envelope still holds the original text; the projection is what the
        // user sees, and it says the message is gone.
        let error = local_forward(
            &db,
            &json!({"forwardFrom":{"id":"8f1c2f6e-0a1b-4c2d-9e3f-222222222222","sender":"alice"}}),
        )
        .unwrap_err()
        .to_string();
        assert!(error.contains("deleted"), "got: {error}");
    }

    #[test]
    fn edited_copy_forwards_what_the_user_sees() {
        let db = store(true);
        db.execute(
            "INSERT INTO incoming VALUES('AB','8f1c2f6e-0a1b-4c2d-9e3f-222222222222',?)",
            [origin("8f1c2f6e-0a1b-4c2d-9e3f-222222222222")],
        )
        .unwrap();
        db.execute(
            "INSERT INTO message_mutations VALUES('AB','a1','8f1c2f6e-0a1b-4c2d-9e3f-222222222222','alice',2,0,'corrected','{}',0)",
            [],
        )
        .unwrap();
        let forward = local_forward(
            &db,
            &json!({"forwardFrom":{"id":"8f1c2f6e-0a1b-4c2d-9e3f-222222222222","sender":"alice"}}),
        )
        .unwrap()
        .unwrap();
        assert_eq!(forward.1, "corrected");
    }

    #[test]
    fn legacy_store_without_projections_still_forwards_live_text() {
        let db = store(false);
        db.execute(
            "INSERT INTO incoming VALUES('AB','8f1c2f6e-0a1b-4c2d-9e3f-222222222222',?)",
            [origin("8f1c2f6e-0a1b-4c2d-9e3f-222222222222")],
        )
        .unwrap();
        let forward = local_forward(
            &db,
            &json!({"forwardFrom":{"id":"8f1c2f6e-0a1b-4c2d-9e3f-222222222222","sender":"alice"}}),
        )
        .unwrap()
        .unwrap();
        assert_eq!(forward.1, "shared");
    }

    #[test]
    fn a_live_duplicate_wins_over_a_tombstoned_one() {
        let db = store(true);
        // The same id in two conversations: one deleted, one still readable.
        db.execute(
            "INSERT INTO incoming VALUES('AB','8f1c2f6e-0a1b-4c2d-9e3f-222222222222',?)",
            [origin("8f1c2f6e-0a1b-4c2d-9e3f-222222222222")],
        )
        .unwrap();
        db.execute("INSERT INTO restored_history VALUES('CD',3,'8f1c2f6e-0a1b-4c2d-9e3f-222222222222','alice','d','alive',7)", [])
            .unwrap();
        db.execute(
            "INSERT INTO message_mutations VALUES('AB','a1','8f1c2f6e-0a1b-4c2d-9e3f-222222222222','alice',1,1,'','{}',0)",
            [],
        )
        .unwrap();
        let forward = local_forward(
            &db,
            &json!({"forwardFrom":{"id":"8f1c2f6e-0a1b-4c2d-9e3f-222222222222","sender":"alice"}}),
        )
        .unwrap()
        .unwrap();
        assert_eq!(forward.1, "alive");
    }

    #[test]
    fn wrong_author_is_rejected_even_when_the_id_exists() {
        let db = store(true);
        db.execute(
            "INSERT INTO incoming VALUES('AB','8f1c2f6e-0a1b-4c2d-9e3f-222222222222',?)",
            [origin("8f1c2f6e-0a1b-4c2d-9e3f-222222222222")],
        )
        .unwrap();
        let error = local_forward(
            &db,
            &json!({"forwardFrom":{"id":"8f1c2f6e-0a1b-4c2d-9e3f-222222222222","sender":"bob"}}),
        )
        .unwrap_err()
        .to_string();
        assert!(error.contains("not on this device"), "got: {error}");
    }
}
