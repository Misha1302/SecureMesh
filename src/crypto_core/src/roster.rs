//! Group-scoped authorization for the native transport ingest path.
//! Raw add/remove/process operations are offline MLS fixtures, not delivery authorizations.
use super::*;
use openmls_traits::crypto::OpenMlsCrypto;
use std::collections::{BTreeMap, BTreeSet};

use std::time::{SystemTime, UNIX_EPOCH};

pub(super) const RECOVERY_DOMAIN: &str = "SecureMesh/roster-recovery-remove/v1";

fn now() -> Result<u64> {
    Ok(SystemTime::now().duration_since(UNIX_EPOCH)?.as_secs())
}

type Members = BTreeMap<String, Vec<u8>>;

pub(super) fn members(g: &MlsGroup) -> Result<Members> {
    let mut result = Members::new();
    for m in g.members() {
        let cred = BasicCredential::try_from(m.credential)?;
        let device = std::str::from_utf8(cred.identity())?.to_owned();
        ensure!(
            result.insert(device, m.signature_key).is_none(),
            "duplicate device leaf"
        );
    }
    Ok(result)
}

fn recorded_key(db: &Connection, device: &str) -> Result<Vec<u8>> {
    Ok(db.query_row(
        "SELECT public_key FROM pins WHERE identity=?",
        [device],
        |row| row.get(0),
    )?)
}

fn quarantine_slot(group: &str, device: &str) -> String {
    format!("roster-quarantined:{group}:{device}")
}

fn remember_quarantine(db: &Connection, group: &str, device: &str, key: &[u8]) -> Result<()> {
    db.execute(
        "INSERT INTO app_meta(key,value) VALUES(?,?) ON CONFLICT(key) DO NOTHING",
        params![quarantine_slot(group, device), B64.encode(key)],
    )?;
    Ok(())
}

fn current_link_authorized(
    db: &Connection,
    group: &str,
    device: &str,
    approver: &str,
    sequence: i64,
) -> Result<bool> {
    let link: Option<(String, i64)> = db
        .query_row(
            "SELECT approver,floor FROM receipt_links WHERE group_id=? AND device=?
         ORDER BY floor DESC LIMIT 1",
            params![group, device],
            |row| Ok((row.get(0)?, row.get(1)?)),
        )
        .optional()?;
    Ok(link.is_some_and(|(linked_by, floor)| linked_by == approver && floor < sequence))
}

/// Older clients kept verified recovery evidence in the ordinary approval
/// slot. Preserve its group-scoped quarantine before any profile commands.
pub(super) fn migrate_legacy_quarantines(db: &Connection) -> Result<()> {
    let approvals = db
        .prepare("SELECT key,value FROM app_meta WHERE key GLOB 'roster-approval:*'")?
        .query_map([], |row| {
            Ok((row.get::<_, String>(0)?, row.get::<_, String>(1)?))
        })?
        .collect::<rusqlite::Result<Vec<_>>>()?;
    for (slot, raw) in approvals {
        let grant: Value = serde_json::from_str(&raw)?;
        // Manual Remove grants never carried the verified recovery envelope.
        let Some(sequence) = grant["recoverySeq"].as_i64().filter(|seq| *seq > 0) else {
            continue;
        };
        if grant["action"] != "remove"
            || grant["recoveryId"]
                .as_str()
                .is_none_or(|id| uuid::Uuid::parse_str(id).is_err())
            || !grant["recoveryCommit"]
                .as_str()
                .is_some_and(|commit| !commit.is_empty())
        {
            continue;
        }
        let group = slot
            .strip_prefix("roster-approval:")
            .context("approval slot")?;
        let target = s(&grant, "device")?;
        let approver = s(&grant, "approver")?;
        let key = bytes(&grant, "key")?;
        // A previous grant can outlive its short application window. That
        // does not erase the verified observation or extend the old approval.
        if target != approver
            && target != meta(db, "identity")?
            && pinned_key(db, target)?.as_deref() == Some(key.as_slice())
            && current_link_authorized(db, group, target, approver, sequence)?
        {
            remember_quarantine(db, group, target, &key)?;
        }
    }
    Ok(())
}

pub(super) fn quarantined(db: &Connection, group: &str, device: &str) -> Result<bool> {
    Ok(db.query_row(
        "SELECT EXISTS(SELECT 1 FROM app_meta WHERE key=?)",
        [quarantine_slot(group, device)],
        |row| row.get(0),
    )?)
}

pub(super) fn group_quarantined(db: &Connection, group: &MlsGroup) -> Result<bool> {
    let gid = std::str::from_utf8(group.group_id().as_slice())?;
    for member in group.members() {
        let credential = BasicCredential::try_from(member.credential)?;
        if quarantined(db, gid, std::str::from_utf8(credential.identity())?)? {
            return Ok(true);
        }
    }
    Ok(false)
}

fn recovery_slot(group: &str, id: &str) -> String {
    format!("roster-recovery:{group}:{id}")
}

fn recovery_grant(db: &Connection, group: &str, id: &str) -> Result<Option<Value>> {
    let raw: Option<String> = db
        .query_row(
            "SELECT value FROM app_meta WHERE key=?",
            [recovery_slot(group, id)],
            |row| row.get(0),
        )
        .optional()?;
    raw.map(|raw| serde_json::from_str(&raw).map_err(Into::into))
        .transpose()
}

fn matches_recovery_envelope(grant: &Value, packet: &Value) -> bool {
    grant["recoveryId"] == packet["id"]
        && grant["recoverySeq"] == packet["seq"]
        && grant["epoch"] == packet["epoch"]
        && grant["approver"] == packet["sender"]
        && grant
            .get("recoveryCommit")
            .unwrap_or(&grant["signedTransition"]["commit"])
            == &packet["ciphertext"]
}

// A verified MLS Commit can supersede an exact losing recovery position.
// The caller rolls back this change unless merge and roster validation succeed.
pub(super) fn release_reservation_for_recovery(
    db: &Connection,
    p: &Provider,
    group: &mut MlsGroup,
    packet: &Value,
    journal: bool,
) -> Result<bool> {
    let gid = s(packet, "group")?;
    let pending: Option<String> = db
        .query_row(
            "SELECT transition FROM roster_transitions WHERE group_id=? AND status='pending'",
            [gid],
            |row| row.get(0),
        )
        .optional()?;
    let Some(pending) = pending else {
        return Ok(false);
    };
    let pending: Value = serde_json::from_str(&pending)?;
    let id = s(packet, "id")?;
    let incoming_recovery =
        recovery_grant(db, gid, id)?.is_some_and(|grant| matches_recovery_envelope(&grant, packet));
    let competing_update = pending["recovery"] == true
        && pending["seq"] == packet["seq"]
        && pending["epoch"] == packet["epoch"]
        && packet["rosterTransition"].is_null();
    ensure!(
        journal && (incoming_recovery || competing_update) && group.is_active(),
        "resolve outstanding roster transition"
    );
    group.clear_pending_commit(p.storage())?;
    ensure!(
        db.execute(
            "UPDATE roster_transitions SET status='rejected'
             WHERE group_id=? AND id=? AND status='pending'",
            params![gid, s(&pending, "id")?],
        )? == 1,
        "conflicting roster reservation changed"
    );
    Ok(competing_update && !incoming_recovery)
}

// The local removal picker and durable ACK reconciliation consume existing state.
// Neither path signs a transition or authorizes transmission.
pub(super) fn check_recorded_members(db: &Connection, group: &MlsGroup) -> Result<()> {
    for (device, key) in members(group)? {
        ensure!(recorded_key(db, &device)? == key, "member key changed");
    }
    Ok(())
}

pub(super) fn check_change_members(
    db: &Connection,
    group: &MlsGroup,
    removed: Option<&str>,
) -> Result<()> {
    let gid = std::str::from_utf8(group.group_id().as_slice())?;
    for (device, key) in members(group)? {
        if removed == Some(device.as_str()) {
            // The removed leaf receives no Welcome. Verify its stored device/key pair.
            ensure!(recorded_key(db, &device)? == key, "removal key changed");
        } else if removed.is_some() {
            // Other revoked leaves may still need removal. Preserve their unique
            // key bindings while creating this control commit.
            ensure!(
                pinned_key(db, &device)?.as_ref() == Some(&key),
                "member key changed"
            );
        } else {
            ensure!(
                pin_status(db, &device, &key)? == "matches" && !quarantined(db, gid, &device)?,
                "KEY_CHANGED_REJECTED"
            );
        }
    }
    Ok(())
}

fn check_retry(db: &Connection, p: &Provider, transition: &Value) -> Result<()> {
    let group = load_group(p, s(transition, "group")?)?;
    check_retry_members(db, &group, transition)
}

fn check_retry_members(db: &Connection, group: &MlsGroup, transition: &Value) -> Result<()> {
    let target = s(transition, "device")?;
    let removing = s(transition, "action")? == "remove";
    ensure!(
        group.is_active()
            && target != s(transition, "committer")?
            && !quarantined(db, s(transition, "group")?, s(transition, "committer")?)?,
        "invalid transition"
    );
    check_change_members(db, group, removing.then_some(target))?;
    let key = if removing {
        recorded_key(db, target)?
    } else {
        let key = recorded_key(db, target)?;
        ensure!(
            pin_status(db, target, &key)? == "matches"
                && !quarantined(db, s(transition, "group")?, target)?,
            "candidate unavailable"
        );
        key
    };
    ensure!(
        s(transition, "digest")? == digest(transcript(transition, &key)?.as_bytes()),
        "transition key changed"
    );
    Ok(())
}

/// Enqueue exactly one pending, locally authored roster transition. The caller
/// must keep the profile write transaction through the synchronous enqueue.
fn check_handoff(db: &Connection, transition: &Value) -> Result<()> {
    let gid = s(transition, "group")?;
    let id = s(transition, "id")?;
    let stored: String = db.query_row(
        "SELECT transition FROM roster_transitions WHERE group_id=? AND id=? AND status='pending'",
        params![gid, id],
        |row| row.get(0),
    )?;
    ensure!(
        serde_json::from_str::<Value>(&stored)? == *transition && !revoked_add(db, transition)?,
        "roster handoff no longer authorized"
    );

    let p = Provider {
        crypto: RustCrypto::default(),
        storage: SqliteStorageProvider::new(db),
    };
    let group = load_group(&p, gid)?;
    let (owner, profile) = trusted_handoff_owner(db)?;
    let public = B64.decode(meta(db, "public")?)?;
    ensure!(
        profile["requiresEnrollment"] != true,
        "trusted enrolled roster owner required"
    );
    // A pin check does not consume detached KT revocations. Until the KT
    // policy can authorize this control path, never release an Add's Welcome.
    ensure!(
        transition["action"] != "add" || !directory_provisioned(db)?,
        "directory proof required for roster Add"
    );
    ensure!(
        s(transition, "committer")? == owner
            && transition["epoch"].as_u64() == Some(group.epoch().as_u64())
            && group.pending_commit().is_some()
            && members(&group)?.get(&owner) == Some(&public)
            && pin_status(db, &owner, &public)? == "matches",
        "roster handoff owner or epoch changed"
    );
    check_retry_members(db, &group, transition)
}

/// # Safety
/// Both buffers must remain readable for this call. The trusted callback may
/// only synchronously enqueue the exact supplied HTTP body, without reentry.
#[no_mangle]
pub unsafe extern "C" fn securemesh_roster_handoff_v1(
    token: api::HandoffBuffer,
    attempt: api::HandoffBuffer,
    write: Option<extern "C" fn() -> i32>,
) -> i32 {
    // At most two 32 KiB MLS fields plus their base64 and JSON overhead.
    let result = std::panic::catch_unwind(|| -> Result<()> {
        let token = unsafe { token.text(36)? };
        let attempt: Value = serde_json::from_str(unsafe { attempt.text(96 * 1024)? })?;
        let write = write.context("missing synchronous enqueue callback")?;
        api::with_profile_write(token, |tx| {
            check_handoff(tx, &attempt)?;
            ensure!(write() == 1, "roster enqueue failed");
            Ok(())
        })
    });
    match result {
        Ok(Ok(())) => 1,
        Ok(Err(error)) if api::profile_writer_busy(&error) => -1,
        _ => 0,
    }
}

pub(super) fn approve(db: &Connection, p: &Provider, req: &Value) -> Result<Value> {
    ensure!(
        req["confirmed"].as_bool() == Some(true),
        "explicit group confirmation required"
    );
    let gid = s(req, "group")?;
    let g = load_group(p, gid)?;
    ensure!(
        g.is_active() && req["epoch"].as_u64() == Some(g.epoch().as_u64()),
        "stale group epoch"
    );
    let current = members(&g)?;
    let approver = s(req, "approver")?;
    let target = s(req, "device")?;
    let action = s(req, "action")?;
    let approver_key = current
        .get(approver)
        .context("approver is not a group member")?;
    ensure!(target != approver, "self change");
    ensure!(
        pin_status(db, approver, approver_key)? == "matches" && !quarantined(db, gid, approver)?,
        "approver unavailable"
    );
    check_change_members(db, &g, (action == "remove").then_some(target))?;
    let (key, expires) = match action {
        "add" => {
            ensure!(
                !current.contains_key(target) && !quarantined(db, gid, target)?,
                "candidate unavailable"
            );
            let (key, expires) = enrollment::verify_roster_certificate(p, req, approver_key)?;
            enrollment::execute_pin(db, target, &key)?;
            (key, expires)
        }
        "remove" => (
            current
                .get(target)
                .context("device is not in group")?
                .clone(),
            now()? + 300,
        ),
        _ => bail!("unknown roster action"),
    };
    let mut grant = json!({"epoch":g.epoch().as_u64(),"approver":approver,"device":target,"key":B64.encode(&key),"action":action,"expires":expires});
    if let Some(add) = req.get("transition").filter(|_| action == "add") {
        grant["addDigest"] = json!(verify_approved_add(
            p,
            &grant,
            gid,
            add,
            &key,
            approver_key
        )?);
        grant["addSequence"] = add["seq"].clone();
    }
    set_meta(db, &format!("roster-approval:{gid}"), &grant.to_string())?;
    Ok(json!({"approved":true,"group":gid,"epoch":g.epoch().as_u64(),"mls_joined":false}))
}

pub(super) fn validate_change(
    db: &Connection,
    p: &Provider,
    epoch: u64,
    before: &Members,
    after: &Members,
    packet: &Value,
    journal: bool,
) -> Result<(Option<String>, bool)> {
    let gid = s(packet, "group")?;
    let committer = s(packet, "sender")?;
    let transition = &packet["rosterTransition"];
    let restricted_add = journal && revoked_add(db, transition)?;
    let recovery = if journal {
        recovery_grant(db, gid, s(packet, "id")?)?
    } else {
        None
    };
    if before == after {
        ensure!(
            !restricted_add && recovery.is_none(),
            "expected authorized membership change"
        );
        return Ok((None, false));
    }
    let slot = format!("roster-approval:{gid}");
    let grant: Value = match &recovery {
        Some(grant) => grant.clone(),
        None => serde_json::from_str(&meta(db, &slot).context("group roster approval required")?)?,
    };
    ensure!(
        (recovery.is_some() || grant["expires"].as_u64().unwrap_or(0) > now()?)
            && grant["epoch"].as_u64() == Some(epoch)
            && s(&grant, "approver")? == committer,
        "wrong roster approval epoch or committer"
    );
    let committer_key = before.get(committer).context("unknown committer")?;
    ensure!(
        pin_status(db, committer, committer_key)? == "matches",
        "committer unavailable"
    );
    if grant.get("recoveryId").is_some() {
        ensure!(
            journal && matches_recovery_envelope(&grant, packet),
            "recovery envelope mismatch"
        );
    }
    let target = s(&grant, "device")?;
    let key = bytes(&grant, "key")?;
    ensure!(
        !restricted_add || grant["action"] == "add",
        "Add approval required"
    );
    let mut expected = before.clone();
    match s(&grant, "action")? {
        "add" => {
            ensure!(
                restricted_add || !quarantined(db, gid, target)?,
                "candidate quarantined"
            );
            if restricted_add {
                ensure!(
                    pinned_key(db, target)?.as_deref() == Some(key.as_slice()),
                    "candidate binding changed"
                );
            } else {
                ensure!(
                    pin_status(db, target, &key)? == "matches",
                    "candidate unavailable"
                );
            }
            if restricted_add || grant.get("addDigest").is_some() {
                ensure!(
                    journal
                        && grant["action"] == "add"
                        && transition["id"] == packet["id"]
                        && transition["seq"] == packet["seq"]
                        && transition["commit"] == packet["ciphertext"],
                    "approved Add journal mismatch"
                );
                let approved =
                    verify_approved_add(p, &grant, gid, transition, &key, committer_key)?;
                ensure!(
                    grant["addDigest"] == approved,
                    "Add was not previously approved"
                );
            }
            ensure!(
                expected.insert(target.to_owned(), key).is_none(),
                "target present"
            );
        }
        "remove" => ensure!(
            expected.remove(target).as_deref() == Some(key.as_slice()),
            "target changed"
        ),
        _ => bail!("unknown roster change"),
    }
    ensure!(&expected == after, "unexpected roster transition");
    let restricted_slot = format!("roster-restricted-add:{gid}");
    if restricted_add {
        set_meta(db, &restricted_slot, target)?;
    }
    if grant["action"] == "remove" {
        if journal {
            db.execute(
                "DELETE FROM app_meta WHERE key=? AND value=?",
                params![restricted_slot, target],
            )?;
        }
        delivery_receipts::unlink(db, gid, target)?;
        // Only the signed MLS commit, matching this device's own grant, creates
        // a peer alert. Ratchet, membership, cursor and notice commit together.
        db.execute("INSERT INTO pending_device_removals VALUES(?,?,1)
            ON CONFLICT(group_id) DO UPDATE SET source_epoch=excluded.source_epoch,removals=removals+1
            WHERE excluded.source_epoch>source_epoch",params![gid,i64::try_from(epoch)?])?;
    }
    if recovery.is_none() {
        db.execute("DELETE FROM app_meta WHERE key=?", [slot])?;
    }
    Ok((
        (grant["action"] == "add").then(|| target.to_owned()),
        recovery.is_some() && grant["action"] == "remove",
    ))
}

pub(super) fn require_journal_removal(db: &Connection, gid: &str) -> Result<()> {
    let restricted: bool = db.query_row(
        "SELECT EXISTS(SELECT 1 FROM app_meta WHERE key=?)",
        [format!("roster-restricted-add:{gid}")],
        |row| row.get(0),
    )?;
    ensure!(!restricted, "restricted Add requires journal Remove");
    Ok(())
}

fn verify_approved_add(
    p: &Provider,
    grant: &Value,
    gid: &str,
    transition: &Value,
    key: &[u8],
    committer_key: &[u8],
) -> Result<String> {
    ensure!(
        transition["group"] == gid
            && transition["action"] == "add"
            && transition["device"] == grant["device"]
            && transition["epoch"] == grant["epoch"]
            && transition["committer"] == grant["approver"],
        "approved Add coordinates changed"
    );
    let payload = transcript(transition, key)?;
    let hash = digest(payload.as_bytes());
    ensure!(transition["digest"] == hash, "invalid Add digest");
    p.crypto().verify_signature(
        SignatureScheme::ED25519,
        payload.as_bytes(),
        committer_key,
        &bytes(transition, "signature")?,
    )?;
    Ok(hash)
}

pub(super) fn pending_removal_notice(db: &Connection, gid: &str) -> Result<Option<Value>> {
    Ok(db
        .query_row(
            "SELECT source_epoch,removals FROM pending_device_removals WHERE group_id=?",
            [gid],
            |r| {
                Ok(json!({"group":gid,"sourceEpoch":r.get::<_,i64>(0)?,"count":r.get::<_,i64>(1)?}))
            },
        )
        .optional()?)
}

pub(super) fn hold_authored(db: &Connection, gid: &str) -> Result<()> {
    db.execute(
        "UPDATE outgoing SET status='held' WHERE group_id=?1 AND status='queued'
         AND EXISTS (SELECT 1 FROM authored a WHERE a.group_id=?1 AND a.id=outgoing.id UNION ALL SELECT 1 FROM message_reactions r WHERE r.group_id=?1 AND r.id=outgoing.id AND r.own=1 UNION ALL SELECT 1 FROM message_mutations m WHERE m.group_id=?1 AND m.id=outgoing.id AND m.own=1)",
        [gid],
    )?;
    Ok(())
}

pub(super) fn reserved(db: &Connection, gid: &str) -> Result<bool> {
    Ok(db.query_row(
        "SELECT EXISTS(SELECT 1 FROM roster_transitions WHERE group_id=? AND status='pending')",
        [gid],
        |r| r.get(0),
    )?)
}

fn digest(value: &[u8]) -> String {
    B64.encode(Sha256::digest(value))
}

fn recovery_target(db: &Connection, gid: &str, identity: &str) -> Result<Option<String>> {
    Ok(db
        .query_row(
            "SELECT l.device FROM receipt_links l
         JOIN received r ON r.group_id=l.group_id AND r.seq=l.floor
         JOIN roster_transitions t ON t.group_id=l.group_id AND t.seq=l.floor AND t.status='saved'
         WHERE l.group_id=?1 AND l.approver=?2
           AND json_extract(t.transition,'$.action')='add'
           AND json_extract(t.transition,'$.device')=l.device
           AND json_extract(t.transition,'$.committer')=?2
           AND json_extract(r.envelope,'$.id')=t.id
           AND EXISTS(SELECT 1 FROM app_meta WHERE key='revoked-device:' || l.device AND value='owner')
         ORDER BY l.floor,l.device LIMIT 1",
            params![gid, identity],
            |row| row.get(0),
        )
        .optional()?)
}

fn check_recovery_owner(db: &Connection, identity: &str) -> Result<()> {
    let profile: Value = serde_json::from_str(&meta(db, "local_profile")?)?;
    ensure!(
        supports_local_profile(&profile)
            && profile["deviceId"] == identity
            && profile["trustState"] == "DEVICE_TRUSTED"
            && profile
                .get("requiresEnrollment")
                .is_none_or(|value| value == false),
        "trusted recovery owner required"
    );
    Ok(())
}

fn recovery_control_ids(db: &Connection, gid: &str) -> Result<Vec<String>> {
    let mut statement = db.prepare(
        "SELECT o.id FROM outgoing o WHERE group_id=?1 AND status='queued'
           AND NOT EXISTS(SELECT 1 FROM authored a WHERE a.group_id=o.group_id AND a.id=o.id UNION ALL SELECT 1 FROM message_reactions r WHERE r.group_id=o.group_id AND r.id=o.id AND r.own=1 UNION ALL SELECT 1 FROM message_mutations m WHERE m.group_id=o.group_id AND m.id=o.id AND m.own=1)
           AND ((json_extract(o.envelope,'$.kind')=3 AND EXISTS(
                     SELECT 1 FROM app_meta WHERE key='pending:' || ?1 AND value=o.id))
               OR (json_extract(o.envelope,'$.kind')=1 AND EXISTS(
                     SELECT 1 FROM call_signal_ids c WHERE c.g=?1 AND c.id=o.id AND c.outbound=1)))
         ORDER BY o.rowid LIMIT 8",
    )?;
    let ids = statement
        .query_map([gid], |row| row.get(0))?
        .collect::<rusqlite::Result<_>>()?;
    Ok(ids)
}

fn control_binding(db: &Connection, gid: &str, id: &str, target: &str) -> Result<Value> {
    let raw: String = db.query_row(
        "SELECT envelope FROM outgoing WHERE group_id=? AND id=?",
        params![gid, id],
        |row| row.get(0),
    )?;
    let envelope: Value = serde_json::from_str(&raw)?;
    let ciphertext = suite_policy::CIPHERTEXT.decode(&envelope)?;
    ensure!(
        envelope["group"] == gid && envelope["id"] == id && !ciphertext.is_empty(),
        "control envelope mismatch"
    );
    Ok(
        json!({"group":gid,"id":id,"device":target,"epoch":envelope["epoch"],
        "kind":envelope["kind"],"digest":digest(&ciphertext)}),
    )
}

pub(super) fn retire_recovery_control(
    db: &Connection,
    p: &Provider,
    req: &Value,
    identity: &str,
) -> Result<Value> {
    let gid = s(req, "group")?;
    let id = s(req, "id")?;
    let target = recovery_target(db, gid, identity)?.context("recovery target unavailable")?;
    check_recovery_owner(db, identity)?;
    ensure!(
        req["committed"] == false && req["serverSequence"].is_null(),
        "terminal absent control required"
    );
    let binding = control_binding(db, gid, id, &target)?;
    for field in ["group", "id", "device", "epoch", "kind", "digest"] {
        ensure!(req[field] == binding[field], "control status mismatch");
    }
    let (status, received): (String, bool) = db.query_row(
        "SELECT status, EXISTS(SELECT 1 FROM received r WHERE r.group_id=?1
           AND json_extract(r.envelope,'$.id')=?2 AND json_extract(r.envelope,'$.sender')=?3)
         FROM outgoing WHERE group_id=?1 AND id=?2",
        params![gid, id, identity],
        |row| Ok((row.get(0)?, row.get(1)?)),
    )?;
    if received || status != "queued" {
        return Ok(json!({"retired":false}));
    }
    ensure!(
        recovery_control_ids(db, gid)?
            .iter()
            .any(|candidate| candidate == id),
        "control is not eligible for recovery"
    );
    let cursor: i64 = db.query_row(
        "SELECT seq FROM local_cursors WHERE group_id=?",
        [gid],
        |row| row.get(0),
    )?;
    let head = req["head"]
        .as_i64()
        .filter(|head| *head >= 0)
        .context("missing journal head")?;
    if cursor < head {
        return Ok(json!({"retired":false}));
    }
    if binding["kind"] == 3 {
        let mut group = load_group(p, gid)?;
        group.clear_pending_commit(p.storage())?;
        set_meta(db, &format!("pending:{gid}"), "")?;
    } else {
        calls::reset(db, gid)?;
    }
    db.execute(
        "UPDATE outgoing SET status='rejected' WHERE group_id=? AND id=? AND status='queued'",
        params![gid, id],
    )?;
    Ok(json!({"retired":true}))
}

pub(super) fn stage_recovery(
    db: &Connection,
    p: &Provider,
    req: &Value,
    identity: &str,
    signer: &SignatureKeyPair,
) -> Result<Value> {
    let gid = s(req, "group")?;
    let target = recovery_target(db, gid, identity)?;
    let Some(target) = target else {
        return Ok(json!({"transition":null}));
    };
    check_recovery_owner(db, identity)?;
    let group = load_group(p, gid)?;
    let blocked: bool = db.query_row(
        "SELECT EXISTS(SELECT 1 FROM outgoing o WHERE group_id=? AND status='queued'
            AND NOT EXISTS(SELECT 1 FROM authored a WHERE a.group_id=o.group_id AND a.id=o.id UNION ALL SELECT 1 FROM message_reactions r WHERE r.group_id=o.group_id AND r.id=o.id AND r.own=1 UNION ALL SELECT 1 FROM message_mutations m WHERE m.group_id=o.group_id AND m.id=o.id AND m.own=1))",
        [gid],
        |row| row.get(0),
    )?;
    if reserved(db, gid)? || !group.is_active() {
        return Ok(json!({"transition":null}));
    }
    if blocked {
        let controls = recovery_control_ids(db, gid)?
            .iter()
            .map(|id| control_binding(db, gid, id, &target))
            .collect::<Result<Vec<_>>>()?;
        return Ok(json!({"transition":null,"controls":controls}));
    }
    if group.pending_commit().is_some() || group.pending_proposals().next().is_some() {
        return Ok(json!({"transition":null}));
    }
    let members = members(&group)?;
    let key = members
        .get(&target)
        .context("linked recovery leaf missing")?;
    let epoch = group.epoch().as_u64();
    let grant = json!({"epoch":epoch,"approver":identity,"device":target,"key":B64.encode(key),
        "action":"remove","expires":now()? + 300});
    let transition = stage_inner(
        db,
        p,
        &json!({"group":gid,"id":uuid::Uuid::new_v4().to_string(),"epoch":epoch,
                       "device":target,"action":"remove"}),
        identity,
        signer,
        Some(grant),
    )?;
    Ok(json!({"transition":transition}))
}

pub(super) fn authorize_recovery(db: &Connection, p: &Provider, req: &Value) -> Result<Value> {
    let t = &req["transition"];
    let gid = s(t, "group")?;
    let approver = s(t, "committer")?;
    let target = s(t, "device")?;
    let id = s(t, "id")?;
    let signed: Value = [
        "group",
        "id",
        "committer",
        "device",
        "action",
        "epoch",
        "seq",
        "commit",
        "welcome",
        "recovery",
        "digest",
        "signature",
    ]
    .into_iter()
    .map(|field| (field.to_owned(), t[field].clone()))
    .collect::<serde_json::Map<_, _>>()
    .into();
    if let Some(prior) = recovery_grant(db, gid, id)? {
        ensure!(
            prior["signedTransition"] == signed,
            "recovery transition changed"
        );
        return Ok(json!({"approved":true}));
    }
    let group = load_group(p, gid)?;
    let epoch = t["epoch"].as_u64().context("missing recovery epoch")?;
    let seq = t["seq"].as_i64().context("missing recovery sequence")?;
    ensure!(
        t["recovery"] == true && t["action"] == "remove" && target != approver && group.is_active(),
        "invalid recovery scope"
    );
    let cursor: i64 = db.query_row(
        "SELECT coalesce((SELECT seq FROM local_cursors WHERE group_id=?),0)",
        [gid],
        |row| row.get(0),
    )?;
    let members = members(&group)?;
    let signer_key = members.get(approver).context("recovery approver missing")?;
    let key = if let Some(key) = members.get(target) {
        ensure!(
            current_link_authorized(db, gid, target, approver, seq)?,
            "recovery requires the current approved linked leaf"
        );
        key.clone()
    } else {
        // A signed withdrawal may overtake the exact Add we approved. It can
        // deny use of that candidate but cannot establish membership or order.
        let approval: Value = serde_json::from_str(&meta(db, &format!("roster-approval:{gid}"))?)?;
        ensure!(
            epoch > group.epoch().as_u64()
                && approval["epoch"] == group.epoch().as_u64()
                && approval["action"] == "add"
                && approval["device"] == target
                && approval["approver"] == approver
                && approval["addDigest"].is_string()
                && approval["addSequence"]
                    .as_i64()
                    .is_some_and(|floor| floor > cursor && floor < seq),
            "recovery requires an exact pending admission"
        );
        let key = bytes(&approval, "key")?;
        ensure!(
            pinned_key(db, target)?.as_deref() == Some(key.as_slice()),
            "candidate binding changed"
        );
        key
    };
    check_change_members(db, &group, Some(target))?;
    ensure!(
        pin_status(db, approver, signer_key)? == "matches" && !quarantined(db, gid, approver)?,
        "recovery approver unavailable"
    );
    let payload = transcript(t, &key)?;
    ensure!(
        s(t, "digest")? == digest(payload.as_bytes()),
        "invalid recovery digest"
    );
    p.crypto().verify_signature(
        SignatureScheme::ED25519,
        payload.as_bytes(),
        signer_key,
        &bytes(t, "signature")?,
    )?;
    remember_quarantine(db, gid, target, &key)?;
    // An authenticated observation blocks release independently of position.
    // Only the current epoch and a still-open position can hold an ingest grant.
    if epoch != group.epoch().as_u64() || seq <= cursor {
        return Ok(json!({"approved":false,"quarantined":true}));
    }
    let grant = json!({"epoch":epoch,"approver":approver,"device":target,"key":B64.encode(key),
        "action":"remove","recoveryId":t["id"],"recoverySeq":t["seq"],"signedTransition":signed});
    set_meta(db, &recovery_slot(gid, id), &grant.to_string())?;
    Ok(json!({"approved":true}))
}

pub(super) fn stage(
    db: &Connection,
    p: &Provider,
    req: &Value,
    identity: &str,
    signer: &SignatureKeyPair,
) -> Result<Value> {
    stage_inner(db, p, req, identity, signer, None)
}

fn stage_inner(
    db: &Connection,
    p: &Provider,
    req: &Value,
    identity: &str,
    signer: &SignatureKeyPair,
    recovery_grant: Option<Value>,
) -> Result<Value> {
    let gid = s(req, "group")?;
    let id = s(req, "id")?;
    let target = s(req, "device")?;
    let action = s(req, "action")?;
    let epoch = req["epoch"].as_u64().context("missing epoch")?;
    for coordinate in [gid, id, target, identity] {
        ensure!(
            uuid::Uuid::parse_str(coordinate)?.to_string() == coordinate,
            "invalid coordinate"
        );
    }
    let kp = match action {
        "add" => suite_policy::KEY_PACKAGE.decode(req)?,
        "remove" => Vec::new(),
        _ => bail!("unknown roster action"),
    };
    let binding = json!([gid, id, identity, target, action, epoch, digest(&kp)]).to_string();
    if let Some((old, receipt, status)) = db
        .query_row(
            "SELECT binding,transition,status FROM roster_transitions WHERE group_id=? AND id=?",
            params![gid, id],
            |r| {
                Ok((
                    r.get::<_, String>(0)?,
                    r.get::<_, String>(1)?,
                    r.get::<_, String>(2)?,
                ))
            },
        )
        .optional()?
    {
        ensure!(
            old == binding && status != "rejected",
            "reservation changed or rejected"
        );
        let transition: Value = serde_json::from_str(&receipt)?;
        check_retry(db, p, &transition)?;
        return Ok(transition);
    }
    let mut group = load_group(p, gid)?;
    ensure!(
        group.is_active() && group.epoch().as_u64() == epoch && group.pending_commit().is_none(),
        "MLS epoch unavailable"
    );
    // Revocation can prevent the server from accepting old-epoch traffic.
    // Locally authored messages can wait for Remove. Other operations still
    // require reconciliation, and Add must never broaden a queued audience.
    let busy: bool = db.query_row(
        "SELECT EXISTS(SELECT 1 FROM outgoing WHERE group_id=?1 AND (id=?2 OR
           (status='queued' AND (?3<>'remove' OR NOT EXISTS
              (SELECT 1 FROM authored a WHERE a.group_id=?1 AND a.id=outgoing.id UNION ALL SELECT 1 FROM message_reactions r WHERE r.group_id=?1 AND r.id=outgoing.id AND r.own=1 UNION ALL SELECT 1 FROM message_mutations m WHERE m.group_id=?1 AND m.id=outgoing.id AND m.own=1)))))",
        params![gid, id, action],
        |r| r.get(0),
    )?;
    ensure!(
        !busy && !reserved(db, gid)?,
        "conversation has pending deliveries"
    );
    let slot = format!("roster-approval:{gid}");
    let recovery = recovery_grant.is_some();
    let grant = match recovery_grant {
        Some(grant) => grant,
        None => serde_json::from_str(&meta(db, &slot)?)?,
    };
    ensure!(
        grant["epoch"].as_u64() == Some(epoch)
            && s(&grant, "approver")? == identity
            && s(&grant, "action")? == action
            && s(&grant, "device")? == target
            && grant["expires"].as_u64().unwrap_or(0) > now()?,
        "current explicit approval required"
    );
    check_change_members(db, &group, (action == "remove").then_some(target))?;
    ensure!(!quarantined(db, gid, identity)?, "committer quarantined");
    let key = bytes(&grant, "key")?;
    let (commit, welcome) = if action == "add" {
        ensure!(
            pin_status(db, target, &key)? == "matches" && !quarantined(db, gid, target)?,
            "KEY_CHANGED_REJECTED"
        );
        let package = suite_policy::keypackage(&kp, p.crypto())?;
        let leaf = package.leaf_node();
        ensure!(
            BasicCredential::try_from(leaf.credential().clone())?.identity() == target.as_bytes()
                && leaf.signature_key().as_slice() == key.as_slice(),
            "candidate package mismatch"
        );
        let (commit, welcome, _) = group.add_members(p, signer, &[package])?;
        (commit, welcome.tls_serialize_detached()?)
    } else {
        let member = group
            .members()
            .find(|m| {
                m.signature_key == key
                    && BasicCredential::try_from(m.credential.clone())
                        .is_ok_and(|c| c.identity() == target.as_bytes())
            })
            .context("invalid removal target")?;
        ensure!(
            member.index != group.own_leaf_index(),
            "cannot remove own leaf"
        );
        (
            group.remove_members(p, signer, &[member.index])?.0,
            Vec::new(),
        )
    };
    let commit = commit.tls_serialize_detached()?;
    let last: i64 = db.query_row(
        "SELECT COALESCE((SELECT seq FROM local_cursors WHERE group_id=?),0)",
        [gid],
        |r| r.get(0),
    )?;
    let floor = last.checked_add(1).context("sequence exhausted")?;
    let mut result = json!({"group":gid,"id":id,"device":target,"committer":identity,"action":action,"epoch":epoch,
        "seq":floor,"commit":suite_policy::COMMIT.encode(&commit)?,"welcome":suite_policy::WELCOME.encode(&welcome)?});
    if recovery {
        result["recovery"] = json!(true);
    }
    let transcript = transcript(&result, &key)?;
    let signature = signer
        .sign(transcript.as_bytes())
        .map_err(|_| anyhow!("signature failed"))?;
    result["signature"] = json!(B64.encode(signature));
    result["digest"] = json!(digest(transcript.as_bytes()));
    db.execute("INSERT INTO roster_transitions(group_id,id,binding,transition,status) VALUES(?,?,?,?,'pending')",
        params![gid,id,binding,result.to_string()])?;
    db.execute("DELETE FROM app_meta WHERE key=?", [slot])?;
    Ok(result)
}

pub(super) fn revoked_add(db: &Connection, transition: &Value) -> Result<bool> {
    if transition["action"] != "add" {
        return Ok(false);
    }
    let target = s(transition, "device")?;
    Ok(quarantined(db, s(transition, "group")?, target)?
        || db.query_row(
            "SELECT EXISTS(SELECT 1 FROM app_meta WHERE key='revoked-device:' || ?)",
            [target],
            |row| row.get::<_, bool>(0),
        )?)
}

pub(super) fn resolve(db: &Connection, p: &Provider, req: &Value) -> Result<Value> {
    let gid = s(req, "group")?;
    let id = s(req, "id")?;
    let (raw, status, old_seq): (String, String, Option<i64>) = db.query_row(
        "SELECT transition,status,seq FROM roster_transitions WHERE group_id=? AND id=?",
        params![gid, id],
        |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?)),
    )?;
    let transition: Value = serde_json::from_str(&raw)?;
    ensure!(
        s(req, "digest")? == s(&transition, "digest")?,
        "acknowledgment binding mismatch"
    );
    let mut group = load_group(p, gid)?;
    if s(req, "op")? == "roster_rejected" {
        let revoked = req["revokedUncommitted"] == true;
        if revoked {
            ensure!(
                revoked_add(db, &transition)? && req["seq"] == transition["seq"],
                "revoked reservation mismatch"
            );
            if status == "rejected" {
                return Ok(json!({"rejected":true}));
            }
        }
        ensure!(
            (revoked || req["epoch_conflict_confirmed"] == true)
                && status == "pending"
                && transition["epoch"].as_u64() == Some(group.epoch().as_u64()),
            "confirmed reservation conflict required"
        );
        group.clear_pending_commit(p.storage())?;
        db.execute(
            "UPDATE roster_transitions SET status='rejected' WHERE group_id=? AND id=?",
            params![gid, id],
        )?;
        return Ok(json!({"rejected":true}));
    }
    let seq = req["seq"].as_i64().context("sequence")?;
    ensure!(
        seq > 0 && req["durable"].as_bool() == Some(true),
        "durable ACK required"
    );
    ensure!(
        transition["seq"].as_i64() == Some(seq),
        "signed sequence mismatch"
    );
    if status == "saved" {
        ensure!(old_seq == Some(seq), "acknowledgment sequence changed");
        return Ok(json!({"already_saved":true,"saved":true}));
    }
    ensure!(
        status == "pending" && transition["epoch"].as_u64() == Some(group.epoch().as_u64()),
        "wrong pending epoch"
    );
    group.merge_pending_commit(p)?;
    check_recorded_members(db, &group)?;
    if transition["action"] == "remove" {
        delivery_receipts::unlink(db, gid, s(&transition, "device")?)?;
        hold_authored(db, gid)?;
    } else {
        let commit = suite_policy::COMMIT.decode(&transition)?;
        delivery_receipts::link(
            db,
            gid,
            s(&transition, "device")?,
            s(&transition, "committer")?,
            seq,
            &Sha256::digest(commit),
        )?;
    }
    db.execute(
        "UPDATE roster_transitions SET status='saved',seq=? WHERE group_id=? AND id=?",
        params![seq, gid, id],
    )?;
    Ok(json!({"saved":true,"epoch":group.epoch().as_u64()}))
}

pub(super) fn pending(db: &Connection, p: &Provider, gid: &str) -> Result<Value> {
    let raw: Option<String> = db
        .query_row(
            "SELECT transition FROM roster_transitions WHERE group_id=? AND status='pending'",
            [gid],
            |r| r.get(0),
        )
        .optional()?;
    let transition = raw.map(|s| serde_json::from_str::<Value>(&s)).transpose()?;
    if let Some(value) = &transition {
        if revoked_add(db, value)? {
            // Recover only the exact existing reservation. The revoked leaf's
            // pending Commit and Welcome cannot leave the unlocked store.
            return Ok(json!({"transition":null,"reconciliation":{
                "id":value["id"],"device":value["device"],"seq":value["seq"],"digest":value["digest"]
            }}));
        }
        check_retry(db, p, value)?;
    }
    Ok(json!({"transition":transition}))
}

pub(super) fn has_id(db: &Connection, gid: &str, id: &str) -> Result<bool> {
    Ok(db.query_row(
        "SELECT EXISTS(SELECT 1 FROM roster_transitions WHERE group_id=? AND id=?)",
        params![gid, id],
        |r| r.get(0),
    )?)
}

// This entry point consumes only a contiguous row from authenticated journal sync.
pub(super) fn reconcile_journal_echo(
    db: &Connection,
    p: &Provider,
    req: &Value,
    digest: &[u8],
    seq: i64,
) -> Result<()> {
    let (raw, status, ack_seq): (String, String, Option<i64>) = db.query_row(
        "SELECT transition,status,seq FROM roster_transitions WHERE group_id=? AND id=?",
        params![s(req, "group")?, s(req, "id")?],
        |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?)),
    )?;
    let transition: Value = serde_json::from_str(&raw)?;
    ensure!(
        transition["seq"].as_i64() == Some(seq)
            && req["kind"].as_i64() == Some(3)
            && req["epoch"] == transition["epoch"]
            && req["sender"] == transition["committer"]
            && Sha256::digest(bytes(&transition, "commit")?).as_slice() == digest,
        "roster echo mismatch"
    );
    if status == "pending" {
        // Merge our persisted commit and consume the journal position in the
        // caller's SQLCipher transaction. No Welcome or application data leaves it.
        resolve(
            db,
            p,
            &json!({"op":"roster_saved","group":transition["group"],
                "id":transition["id"],"seq":seq,"digest":transition["digest"],"durable":true}),
        )?;
    } else {
        ensure!(
            status == "saved" && ack_seq == Some(seq),
            "unexpected roster status"
        );
    }
    if transition["recovery"] == true && transition["action"] == "remove" {
        let old = transition["epoch"].as_u64().context("missing epoch")?;
        let current = load_group(p, s(req, "group")?)?.epoch().as_u64();
        if old.checked_add(1) == Some(current) {
            queued_epoch::record_recovery_remove(db, s(req, "group")?, old, current)?;
        }
    }
    Ok(())
}

fn transcript(transition: &Value, key: &[u8]) -> Result<String> {
    let coordinates = ["group", "id", "committer", "device"]
        .into_iter()
        .map(|field| {
            let value = s(transition, field)?;
            ensure!(
                uuid::Uuid::parse_str(value)?.to_string() == value,
                "invalid transition coordinate"
            );
            Ok(value)
        })
        .collect::<Result<Vec<_>>>()?
        .join("\n");
    let action = s(transition, "action")?;
    ensure!(
        matches!(action, "add" | "remove"),
        "invalid transition action"
    );
    let epoch = transition["epoch"].as_u64().context("missing epoch")?;
    let floor = transition["seq"].as_i64().context("missing sequence")?;
    ensure!(floor > 0, "invalid sequence");
    let commit = suite_policy::COMMIT.decode(transition)?;
    let welcome = suite_policy::WELCOME.decode(transition)?;
    ensure!(
        !commit.is_empty() && (action == "remove") == welcome.is_empty(),
        "invalid roster control data"
    );
    let domain = if transition["recovery"] == true {
        ensure!(action == "remove", "only Remove can be a recovery");
        RECOVERY_DOMAIN
    } else {
        "SecureMesh/roster-transition/v2"
    };
    Ok(format!(
        "{domain}\n{coordinates}\n{action}\n{epoch}\n{floor}\n{}\n{}\n{}",
        digest(key),
        digest(&commit),
        digest(&welcome)
    ))
}

pub(super) fn join(
    db: &Connection,
    p: &Provider,
    req: &Value,
    identity: &str,
    public: &[u8],
) -> Result<Value> {
    let transition = &req["transition"];
    let gid = s(transition, "group")?;
    let approver = s(transition, "committer")?;
    ensure!(
        s(transition, "action")? == "add"
            && s(transition, "device")? == identity
            && !quarantined(db, gid, identity)?
            && req["confirmed"].as_bool() == Some(true),
        "expected confirmed enrollment"
    );
    let accepted: Value = serde_json::from_str(&meta(db, "enrollment-accepted")?)?;
    ensure!(
        accepted["result"]["verified"].as_bool() == Some(true)
            && accepted["request"]["approver"].as_str() == Some(approver),
        "unexpected enrollment approver"
    );
    let key = pinned_key(db, approver)?.context("unknown approver")?;
    ensure!(
        pin_status(db, approver, &key)? == "matches",
        "approver unavailable"
    );
    let payload = transcript(transition, public)?;
    let hash = digest(payload.as_bytes());
    ensure!(
        s(transition, "digest")? == hash,
        "transition digest mismatch"
    );
    p.crypto().verify_signature(
        SignatureScheme::ED25519,
        payload.as_bytes(),
        &key,
        &bytes(transition, "signature")?,
    )?;
    let expected = req["expected_members"]
        .as_array()
        .context("explicit expected devices required")?;
    ensure!((2..=64).contains(&expected.len()), "invalid roster size");
    let ids = expected
        .iter()
        .map(|v| v.as_str().context("invalid member"))
        .collect::<Result<BTreeSet<_>>>()?;
    ensure!(
        ids.len() == expected.len() && ids.contains(identity) && ids.contains(approver),
        "invalid expected devices"
    );
    let marker = format!("roster-welcome:{gid}");
    if let Some(group) = MlsGroup::load(p.storage(), &GroupId::from_slice(gid.as_bytes()))? {
        suite_policy::check(group.ciphersuite())?;
        ensure!(
            group.is_active() && meta(db, &marker)? == hash,
            "group already exists"
        );
        check_change_members(db, &group, None)?;
        return Ok(json!({"already_joined":true}));
    }
    let result = execute(
        db,
        p,
        &json!({"op":"join","group":gid,"welcome":transition["welcome"],"expected_members":expected}),
    )?;
    let group = load_group(p, gid)?;
    ensure!(
        members(&group)?.len() == ids.len()
            && transition["epoch"].as_u64().and_then(|e| e.checked_add(1))
                == Some(group.epoch().as_u64()),
        "unexpected Welcome epoch or roster"
    );
    let seq = transition["seq"].as_i64().context("missing sequence")?;
    db.execute(
        "INSERT INTO local_cursors(group_id,seq,cursor) VALUES(?,?,'')",
        params![gid, seq],
    )?;
    let commit = suite_policy::COMMIT.decode(transition)?;
    delivery_receipts::link(db, gid, identity, approver, seq, &Sha256::digest(commit))?;
    set_meta(db, &marker, &hash)?;
    Ok(result)
}

#[cfg(test)]
mod wire_tests {
    use super::*;

    #[test]
    fn signs_only_control_lengths_the_relay_can_accept() {
        let id = uuid::Uuid::new_v4().to_string();
        let limit = vec![0; 32768];
        let mut transition = json!({"group":id,"id":id,"committer":id,"device":id,
            "action":"add","epoch":0,"seq":1,"commit":B64.encode(&limit),"welcome":B64.encode(&limit)});
        assert!(transcript(&transition, &[0; 32]).is_ok());
        let oversized = B64.encode(vec![0; 32769]);
        for field in ["welcome", "commit"] {
            let mut invalid = transition.clone();
            invalid[field] = json!(oversized);
            assert!(transcript(&invalid, &[0; 32]).is_err());
        }
        transition["action"] = json!("remove");
        assert!(transcript(&transition, &[0; 32]).is_err());
        transition["welcome"] = json!("");
        assert!(transcript(&transition, &[0; 32]).is_ok());
        transition["commit"] = json!("");
        assert!(transcript(&transition, &[0; 32]).is_err());
    }
}
