//! An individual MLS application receipt with no server journal position.
use super::*;
use openmls_traits::crypto::OpenMlsCrypto;

pub(super) const DOMAIN: &[u8] = b"SecureMesh/direct-device-receipt/v1\0";
const VERSION: u8 = 1;
const SIGNATURE_BYTES: usize = 64;
const FIXED_HEADER_BYTES: usize = 9;
const MAX_ID_BYTES: usize = 45; // The longest UUID representation accepted by the outbox.

pub(super) fn schema(db: &Connection) -> Result<()> {
    db.execute_batch(
        "CREATE TABLE IF NOT EXISTS direct_confirmations(
            group_id TEXT NOT NULL,id TEXT NOT NULL,PRIMARY KEY(group_id,id));",
    )?;
    Ok(())
}

struct Binding {
    group: MlsGroup,
    own: Vec<u8>,
    peer: String,
    peer_key: Vec<u8>,
}

impl Binding {
    fn load(db: &Connection, p: &Provider, gid: &str, identity: &str, epoch: u64) -> Result<Self> {
        let group = load_group(p, gid)?;
        ensure!(
            group.is_active()
                && group.epoch().as_u64() == epoch
                && group.pending_commit().is_none()
                && group.pending_proposals().next().is_none()
                && !roster::reserved(db, gid)?
                && roster::pending_removal_notice(db, gid)?.is_none(),
            "receipt epoch or roster unavailable"
        );
        roster::check_change_members(db, &group, None)?;
        let mut members = roster::members(&group)?;
        ensure!(members.len() == 2, "direct receipt requires two devices");
        let own = members.remove(identity).context("local leaf missing")?;
        let (peer, peer_key) = members.into_iter().next().context("peer leaf missing")?;
        ensure!(
            own.len() == 32
                && peer_key.len() == 32
                && own != peer_key
                && own == B64.decode(meta(db, "public")?)?,
            "ambiguous receipt membership"
        );
        Ok(Self {
            group,
            own,
            peer,
            peer_key,
        })
    }

    fn payload(
        &self,
        p: &Provider,
        identity: &str,
        issuing: bool,
        header: &[u8],
        ciphertext: &[u8],
    ) -> Result<Vec<u8>> {
        let (sender, recipient, sender_key, recipient_key) = if issuing {
            (self.peer.as_str(), identity, &self.peer_key, &self.own)
        } else {
            (identity, self.peer.as_str(), &self.own, &self.peer_key)
        };
        let coordinates =
            serde_json::to_vec(&(self.group.group_id().as_slice(), sender, recipient))?;
        let digest = Sha256::digest(ciphertext);
        let header_size = [u8::try_from(header.len())?];
        let context = [
            header_size.as_slice(),
            header,
            digest.as_slice(),
            sender_key.as_slice(),
            recipient_key.as_slice(),
            coordinates.as_slice(),
        ]
        .concat();
        let exported = self.group.export_secret(
            p.crypto(),
            "SecureMesh direct device receipt v1",
            &context,
            32,
        )?;
        Ok([DOMAIN, exported.as_slice()].concat())
    }
}

pub(super) fn issue(
    db: &Connection,
    p: &Provider,
    gid: &str,
    sender: &str,
    epoch: u64,
    id: &str,
    ciphertext: &[u8],
) -> Result<String> {
    let identity = meta(db, "identity")?;
    let binding = Binding::load(db, p, gid, &identity, epoch)?;
    ensure!(binding.peer == sender, "wrong receipt sender");
    let signer = SignatureKeyPair::read(p.storage(), &binding.own, SignatureScheme::ED25519)
        .context("missing receipt signer")?;
    ensure!(id.len() <= MAX_ID_BYTES, "invalid receipt ID");
    let mut wire = vec![VERSION];
    wire.extend_from_slice(&epoch.to_be_bytes());
    wire.extend_from_slice(id.as_bytes());
    let signature = signer
        .sign(&binding.payload(p, &identity, true, &wire, ciphertext)?)
        .map_err(|_| anyhow!("direct receipt signature failed"))?;
    wire.extend_from_slice(&signature);
    Ok(B64.encode(wire))
}

pub(super) fn accept(db: &Connection, p: &Provider, req: &Value, identity: &str) -> Result<Value> {
    let gid = s(req, "group")?;
    let encoded = s(req, "deviceReceipt")?;
    let max = FIXED_HEADER_BYTES + MAX_ID_BYTES + SIGNATURE_BYTES;
    ensure!(
        encoded.len() <= max.div_ceil(3) * 4,
        "oversize direct receipt"
    );
    let wire = B64.decode(encoded)?;
    ensure!(
        (FIXED_HEADER_BYTES + 32 + SIGNATURE_BYTES..=max).contains(&wire.len())
            && wire[0] == VERSION,
        "invalid direct receipt"
    );
    let (header, signature) = wire.split_at(wire.len() - SIGNATURE_BYTES);
    let epoch = u64::from_be_bytes(header[1..9].try_into()?);
    let id = std::str::from_utf8(&header[FIXED_HEADER_BYTES..])?;
    uuid::Uuid::parse_str(id)?;
    if let Some(expected) = req.get("id") {
        ensure!(expected == id, "receipt message mismatch");
    }

    let profile: Value = serde_json::from_str(&meta(db, "local_profile")?)?;
    ensure!(
        supports_local_profile(&profile)
            && profile["deviceId"] == identity
            && profile["trustState"] == "DEVICE_TRUSTED"
            && profile
                .get("requiresEnrollment")
                .is_none_or(|value| value == false),
        "trusted enrolled device required"
    );
    let binding = Binding::load(db, p, gid, identity, epoch)?;
    let chat = &profile["verifiedChats"][gid];
    ensure!(
        chat["device"] == binding.peer
            && bytes(chat, "key")? == binding.peer_key
            && nearby::direct_text_allowed(db, gid, &binding.peer, s(chat, "key")?)?,
        "direct receipt peer unavailable"
    );
    let envelope: String = db.query_row(
        "SELECT o.envelope FROM outgoing o JOIN authored a ON a.group_id=o.group_id AND a.id=o.id
         WHERE o.group_id=? AND o.id=? AND o.status IN ('queued','saved')
         AND json_extract(a.event,'$.sender')=? AND json_type(a.event,'$.text')='text'
         AND json_type(a.event,'$.attachment') IS NULL",
        params![gid, id, identity],
        |row| row.get(0),
    )?;
    let envelope: Value = serde_json::from_str(&envelope)?;
    ensure!(
        envelope["group"] == gid
            && envelope["id"] == id
            && envelope["kind"] == 1
            && envelope["epoch"] == epoch,
        "outgoing receipt binding changed"
    );
    let ciphertext = suite_policy::CIPHERTEXT.decode(&envelope)?;
    let payload = binding.payload(p, identity, false, header, &ciphertext)?;
    p.crypto().verify_signature(
        SignatureScheme::ED25519,
        &payload,
        &binding.peer_key,
        signature,
    )?;
    let inserted = db.execute(
        "INSERT INTO direct_confirmations VALUES(?,?) ON CONFLICT(group_id,id) DO NOTHING",
        params![gid, id],
    )?;
    Ok(json!({"accepted":true,"id":id,"alreadyConfirmed":inserted==0}))
}
