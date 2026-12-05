//! Peer-device acknowledgements for a contiguous, locally committed direct chat.
//! The relay transports one fixed-size proof. Only roster members can sign or verify it.
use super::*;
use openmls_traits::crypto::OpenMlsCrypto;
use std::collections::BTreeMap;

const DOMAIN: &[u8] = b"SecureMesh/device-delivery/v1\0";
const PROOF_BYTES: usize = 89; // version + device UUID + sequence + Ed25519 signature

pub(super) fn schema(db: &Connection) -> Result<()> {
    db.execute_batch("CREATE TABLE IF NOT EXISTS receipt_prefix(group_id TEXT NOT NULL,seq INTEGER NOT NULL,hash BLOB NOT NULL,PRIMARY KEY(group_id,seq));
        CREATE TABLE IF NOT EXISTS device_confirmations(group_id TEXT PRIMARY KEY,seq INTEGER NOT NULL);
        CREATE TABLE IF NOT EXISTS receipt_links(group_id TEXT NOT NULL,device TEXT NOT NULL,approver TEXT NOT NULL,floor INTEGER NOT NULL,PRIMARY KEY(group_id,floor));
        CREATE TABLE IF NOT EXISTS receipt_suffix(group_id TEXT NOT NULL,floor INTEGER NOT NULL,seq INTEGER NOT NULL,hash BLOB NOT NULL,PRIMARY KEY(group_id,floor,seq));
        CREATE TABLE IF NOT EXISTS device_suffix_confirmations(group_id TEXT NOT NULL,floor INTEGER NOT NULL,seq INTEGER NOT NULL,PRIMARY KEY(group_id,floor));")?;
    Ok(())
}

fn hash_at(db: &Connection, gid: &str, seq: i64) -> Result<Option<Vec<u8>>> {
    Ok(db
        .query_row(
            "SELECT hash FROM receipt_prefix WHERE group_id=? AND seq=?",
            params![gid, seq],
            |r| r.get(0),
        )
        .optional()?)
}

fn extend(previous: &[u8], digest: &[u8]) -> Result<Vec<u8>> {
    ensure!(
        previous.len() == 32 && digest.len() == 32,
        "invalid receipt digest"
    );
    let mut hash = Sha256::new();
    hash.update(previous);
    hash.update(digest);
    Ok(hash.finalize().to_vec())
}

fn append(db: &Connection, gid: &str, seq: i64, previous: &[u8], digest: &[u8]) -> Result<Vec<u8>> {
    let next = extend(previous, digest)?;
    db.execute(
        "INSERT INTO receipt_prefix VALUES(?,?,?)",
        params![gid, seq, next],
    )?;
    Ok(next)
}

/// Persist the verified same-account relationship and seed its post-Welcome history.
pub(super) fn link(
    db: &Connection,
    gid: &str,
    device: &str,
    approver: &str,
    floor: i64,
    commit_digest: &[u8],
) -> Result<()> {
    ensure!(
        floor > 0 && device != approver && commit_digest.len() == 32,
        "invalid receipt admission"
    );
    db.execute(
        "INSERT INTO receipt_links VALUES(?,?,?,?)",
        params![gid, device, approver, floor],
    )?;
    db.execute(
        "INSERT INTO receipt_suffix VALUES(?,?,?,?)",
        params![gid, floor, floor, commit_digest],
    )?;
    Ok(())
}

pub(super) fn unlink(db: &Connection, gid: &str, device: &str) -> Result<()> {
    // Previously validated timeline ranges survive removal. Stop extending
    // this device's history once the remaining members commit Remove.
    db.execute(
        "DELETE FROM receipt_links WHERE group_id=? AND device=?",
        params![gid, device],
    )?;
    Ok(())
}

fn suffix_at(db: &Connection, gid: &str, floor: i64, seq: i64) -> Result<Option<Vec<u8>>> {
    Ok(db
        .query_row(
            "SELECT hash FROM receipt_suffix WHERE group_id=? AND floor=? AND seq=?",
            params![gid, floor, seq],
            |r| r.get(0),
        )
        .optional()?)
}

pub(super) fn record(db: &Connection, gid: &str, seq: i64, digest: &[u8]) -> Result<()> {
    let previous = if seq == 1 {
        Some(vec![0; 32])
    } else {
        hash_at(db, gid, seq - 1)?
    };
    if let Some(previous) = previous {
        append(db, gid, seq, &previous, digest)?;
    }
    let predecessor = db
        .query_row(
            "SELECT floor,hash FROM receipt_suffix WHERE group_id=?1 AND seq=?2
         AND floor=(SELECT max(floor) FROM receipt_links WHERE group_id=?1)",
            params![gid, seq - 1],
            |row| Ok((row.get::<_, i64>(0)?, row.get::<_, Vec<u8>>(1)?)),
        )
        .optional()?;
    if let Some((floor, previous)) = predecessor {
        let next = extend(&previous, digest)?;
        db.execute(
            "INSERT INTO receipt_suffix VALUES(?,?,?,?)",
            params![gid, floor, seq, next],
        )?;
    }
    Ok(())
}

// Upgrade old SQLCipher profiles in bounded windows. Never bridge a missing
// sequence, including the admission boundary of a late-joining device.
fn backfill(db: &Connection, gid: &str) -> Result<bool> {
    let (mut seq, mut hash) = db
        .query_row(
            "SELECT seq,hash FROM receipt_prefix WHERE group_id=? ORDER BY seq DESC LIMIT 1",
            [gid],
            |r| Ok((r.get::<_, i64>(0)?, r.get::<_, Vec<u8>>(1)?)),
        )
        .optional()?
        .unwrap_or((0, vec![0; 32]));
    let before = seq;
    let mut stmt = db.prepare(
        "SELECT seq,envelope FROM received WHERE group_id=? AND seq>? ORDER BY seq LIMIT 128",
    )?;
    let mut rows = stmt.query(params![gid, seq])?;
    while let Some(row) = rows.next()? {
        let n = row.get::<_, i64>(0)?;
        if n != seq + 1 {
            break;
        }
        let old: Value = serde_json::from_str(&row.get::<_, String>(1)?)?;
        let digest = if let Some(raw) = old["ciphertext"].as_str().filter(|v| !v.is_empty()) {
            Sha256::digest(B64.decode(raw)?).to_vec()
        } else {
            bytes(&old, "digest")?
        };
        hash = append(db, gid, n, &hash, &digest)?;
        seq = n;
    }
    Ok(seq > before)
}

struct Link {
    device: String,
    approver: String,
    floor: i64,
}

fn active_link(
    db: &Connection,
    gid: &str,
    members: &BTreeMap<String, Vec<u8>>,
) -> Result<Option<Link>> {
    // The native direct-chat enrollment flow supports two original leaves and
    // one linked leaf. A legacy or ambiguous roster cannot produce a suffix proof.
    if members.len() != 3 {
        return Ok(None);
    }
    let link = db.query_row(
        "SELECT device,approver,floor FROM receipt_links WHERE group_id=? ORDER BY floor DESC LIMIT 1",
        [gid],
        |row| Ok(Link { device:row.get(0)?, approver:row.get(1)?, floor:row.get(2)? }),
    ).optional()?;
    Ok(link
        .filter(|link| members.contains_key(&link.device) && members.contains_key(&link.approver)))
}

impl Link {
    fn same_account(&self, sender: &str, receiver: &str) -> bool {
        (sender == self.device && receiver == self.approver)
            || (sender == self.approver && receiver == self.device)
    }
}

fn transcript(
    p: &Provider,
    group: &MlsGroup,
    gid: uuid::Uuid,
    header: &[u8],
    hash: &[u8],
    floor: Option<i64>,
) -> Result<Vec<u8>> {
    let mut context = [gid.as_bytes().as_slice(), header, hash].concat();
    if let Some(floor) = floor {
        context.extend_from_slice(&floor.to_be_bytes());
    }
    // Only participants with this MLS epoch secret can reconstruct the input
    // to the device signature. The relay learns no exporter secret.
    let binding = group.export_secret(p.crypto(), "SecureMesh device delivery v1", &context, 32)?;
    Ok([DOMAIN, binding.as_slice()].concat())
}

pub(super) fn issue(
    db: &Connection,
    p: &Provider,
    signer: &SignatureKeyPair,
    gid: &str,
    identity: &str,
    seq: i64,
) -> Result<Value> {
    let (Ok(group_id), Ok(device)) = (uuid::Uuid::parse_str(gid), uuid::Uuid::parse_str(identity))
    else {
        return Ok(Value::Null);
    };
    let group = load_group(p, gid)?;
    if !group.is_active() || roster::group_quarantined(db, &group)? {
        return Ok(Value::Null);
    }
    check_group(db, &group)?;
    let members = roster::members(&group)?;
    for (device, key) in &members {
        if pin_status(db, device, key)? != "matches" {
            return Ok(Value::Null);
        }
    }
    let link = active_link(db, gid, &members)?;
    let floor = link.as_ref().map(|link| link.floor);
    let hash = if let Some(floor) = floor {
        let Some(hash) = suffix_at(db, gid, floor, seq)?.filter(|_| seq > floor) else {
            return Ok(Value::Null);
        };
        hash
    } else if members.len() != 2 {
        return Ok(Value::Null);
    } else {
        match hash_at(db, gid, seq)? {
            Some(h) => h,
            None => {
                let progressed = backfill(db, gid)?;
                let Some(h) = hash_at(db, gid, seq)? else {
                    return Ok(if progressed {
                        json!({"backfill":true})
                    } else {
                        Value::Null
                    });
                };
                h
            }
        }
    };
    let mut proof = vec![if floor.is_some() { 2 } else { 1 }];
    proof.extend_from_slice(device.as_bytes());
    proof.extend_from_slice(&seq.to_be_bytes());
    let sig = signer
        .sign(&transcript(p, &group, group_id, &proof, &hash, floor)?)
        .map_err(|_| anyhow!("delivery signature failed"))?;
    proof.extend(sig);
    Ok(json!({"proof":B64.encode(proof)}))
}

// Read only the fixed v1 coordinates before speculative journal processing.
// This is not authentication; accept() must still verify the terminal proof.
pub(super) fn full_prefix_coordinates(encoded: &str) -> Result<(String, i64)> {
    ensure!(
        encoded.len() == PROOF_BYTES.div_ceil(3) * 4,
        "invalid receipt size"
    );
    let proof = B64.decode(encoded)?;
    ensure!(
        proof.len() == PROOF_BYTES && proof[0] == 1,
        "full-prefix v1 receipt required"
    );
    Ok((
        uuid::Uuid::from_slice(&proof[1..17])?.to_string(),
        i64::from_be_bytes(proof[17..25].try_into()?),
    ))
}

pub(super) fn accept(
    db: &Connection,
    p: &Provider,
    gid: &str,
    identity: &str,
    encoded: &str,
) -> Result<Option<i64>> {
    if encoded.len() != PROOF_BYTES.div_ceil(3) * 4 {
        return Ok(None);
    }
    let Ok(proof) = B64.decode(encoded) else {
        return Ok(None);
    };
    if proof.len() != PROOF_BYTES || !matches!(proof[0], 1 | 2) {
        return Ok(None);
    }
    let signer = uuid::Uuid::from_slice(&proof[1..17])?.to_string();
    let seq = i64::from_be_bytes(proof[17..25].try_into()?);
    if seq <= 0 || signer == identity {
        return Ok(None);
    }
    let group = load_group(p, gid)?;
    let members = roster::members(&group)?;
    if !group.is_active() || !members.contains_key(identity) {
        return Ok(None);
    }
    let (floor, hash) = if proof[0] == 2 {
        let Some(link) = active_link(db, gid, &members)? else {
            return Ok(None);
        };
        if seq <= link.floor || link.same_account(&signer, identity) {
            return Ok(None);
        }
        (Some(link.floor), suffix_at(db, gid, link.floor, seq)?)
    } else {
        if members.len() != 2 {
            return Ok(None);
        }
        (None, hash_at(db, gid, seq)?)
    };
    let Some(hash) = hash else {
        return Ok(None);
    };
    let Some(key) = members.get(&signer) else {
        return Ok(None);
    };
    if pin_status(db, &signer, key)? != "matches" {
        return Ok(None);
    }
    let payload = transcript(
        p,
        &group,
        uuid::Uuid::parse_str(gid)?,
        &proof[..25],
        &hash,
        floor,
    )?;
    if p.crypto()
        .verify_signature(SignatureScheme::ED25519, &payload, key, &proof[25..])
        .is_err()
    {
        return Ok(None);
    }
    if let Some(floor) = floor {
        db.execute("INSERT INTO device_suffix_confirmations VALUES(?,?,?) ON CONFLICT(group_id,floor) DO UPDATE SET seq=max(seq,excluded.seq)", params![gid, floor, seq])?;
    } else {
        db.execute("INSERT INTO device_confirmations VALUES(?,?) ON CONFLICT(group_id) DO UPDATE SET seq=max(seq,excluded.seq)",params![gid,seq])?;
    }
    Ok(Some(seq))
}

pub(super) fn reserved(payload: &[u8]) -> bool {
    payload.starts_with(DOMAIN)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn old_prefix_backfill_is_bounded_and_stops_at_missing_sequences() {
        let db = Connection::open_in_memory().unwrap();
        schema(&db).unwrap();
        db.execute_batch("CREATE TABLE received(group_id TEXT,seq INTEGER,envelope TEXT,PRIMARY KEY(group_id,seq))").unwrap();
        let data = b"opaque legacy envelope";
        let digest = Sha256::digest(data).to_vec();
        let g = "legacy";
        for n in 1..=140 {
            let envelope = if n % 2 == 0 {
                json!({"digest":B64.encode(&digest)})
            } else {
                json!({"ciphertext":B64.encode(data)})
            };
            db.execute(
                "INSERT INTO received VALUES(?,?,?)",
                params![g, n, envelope.to_string()],
            )
            .unwrap();
        }
        assert!(backfill(&db, g).unwrap());
        assert!(hash_at(&db, g, 128).unwrap().is_some());
        assert!(hash_at(&db, g, 129).unwrap().is_none());
        assert!(backfill(&db, g).unwrap());
        for n in 1..=140 {
            record(&db, "fresh", n, &digest).unwrap();
        }
        assert_eq!(
            hash_at(&db, g, 140).unwrap(),
            hash_at(&db, "fresh", 140).unwrap()
        );
        db.execute(
            "INSERT INTO received VALUES(?,?,?)",
            params![g, 142, json!({"digest":B64.encode(&digest)}).to_string()],
        )
        .unwrap();
        assert!(!backfill(&db, g).unwrap());
        assert!(hash_at(&db, g, 142).unwrap().is_none());
    }
}
