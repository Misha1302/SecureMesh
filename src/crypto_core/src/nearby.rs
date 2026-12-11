//! Unlock-scoped proof of peer key possession for a locally selected two-device
//! MLS group. A relay can forward a live exchange. Success implies neither
//! physical proximity, current server authorization, nor delivery.
use super::*;
use openmls::group::{ExportedSecret, GroupExport};
use openmls_traits::{crypto::OpenMlsCrypto, random::OpenMlsRand, types::AeadType};
use std::time::{Duration, Instant};

pub(super) const DOMAIN: &[u8] = b"SecureMesh/nearby-peer/v1\0";
const LIFETIME: Duration = Duration::from_secs(60);
const WIRE_VERSION: u8 = 1;
const WIRE_BUCKETS: [usize; 4] = [512, 1024, 2048, 4096];
const WIRE_LIMIT: usize = WIRE_BUCKETS[WIRE_BUCKETS.len() - 1];
const WIRE_NONCE: usize = 12;
const WIRE_TAG: usize = 16;
const WIRE_HEADER: usize = 1 + WIRE_NONCE;
const WIRE_LENGTH: usize = 2;
const WIRE_AAD: &[u8] = b"SecureMesh/nearby-wire/v1\0";
type Nonce = [u8; 32];

#[derive(Clone, Copy, PartialEq, Eq)]
enum Transfer {
    Diagnostic,
    Text,
    Wire,
}

enum Pending {
    Listening(Nonce),
    Receiving {
        hello: Nonce,
        nonce: Nonce,
        transfer: Transfer,
    },
    Waiting {
        hello: Nonce,
        nonce: Nonce,
        envelope: Option<Value>,
        transfer: Transfer,
    },
}

struct Attempt {
    started: Instant,
    group: String,
    epoch: u64,
    policy_revision: Option<u64>,
    pending: Pending,
}

#[derive(Default)]
pub(super) struct Session(Option<Attempt>);

fn frame<const N: usize>(req: &Value, field: &str) -> Result<[u8; N]> {
    ensure!(s(req, field)?.len() == N.div_ceil(3) * 4, "bad frame");
    bytes(req, field)?
        .try_into()
        .map_err(|_| anyhow!("bad frame"))
}

struct Binding<'a, 'b> {
    provider: &'a Provider<'b>,
    group: MlsGroup,
    local: SignatureKeyPair,
    peer: Vec<u8>,
}

impl Binding<'_, '_> {
    fn peer_context(&self, initiator: bool, hello: &Nonce, nonce: &Nonce) -> Vec<u8> {
        let local = self.local.public();
        let peer = self.peer.as_slice();
        let (first, second) = if initiator {
            (local, peer)
        } else {
            (peer, local)
        };
        [first, second, hello, nonce].concat()
    }

    fn transcript(
        &self,
        initiator: bool,
        response: bool,
        transfer: Transfer,
        hello: &Nonce,
        nonce: &Nonce,
    ) -> Result<Vec<u8>> {
        let mut context = vec![u8::from(response)];
        context.extend(self.peer_context(initiator, hello, nonce));
        // OpenMLS scopes exported secrets to the group and current epoch.
        let secret = self.group.export_secret(
            self.provider.crypto(),
            match transfer {
                Transfer::Diagnostic => "SecureMesh nearby peer v1",
                Transfer::Text => "SecureMesh nearby text v1",
                Transfer::Wire => "SecureMesh nearby sealed text v1",
            },
            &context,
            32,
        )?;
        Ok([DOMAIN, secret.as_slice()].concat())
    }

    fn text_transcript(
        &self,
        initiator: bool,
        hello: &Nonce,
        nonce: &Nonce,
        envelope: &Value,
    ) -> Result<Vec<u8>> {
        let id = s(envelope, "id")?;
        uuid::Uuid::parse_str(id)?;
        let ciphertext = suite_policy::CIPHERTEXT.decode(envelope)?;
        let mut context = self.peer_context(initiator, hello, nonce);
        context.extend(id.as_bytes());
        context.extend(Sha256::digest(&ciphertext));
        // The exporter binds the group and current epoch. The only permitted
        // envelope kind on this path is an application text message.
        let secret = self.group.export_secret(
            self.provider.crypto(),
            "SecureMesh nearby text envelope v1",
            &context,
            32,
        )?;
        Ok([DOMAIN, secret.as_slice()].concat())
    }

    fn wire_key(
        &self,
        initiator: bool,
        hello: &Nonce,
        nonce: &Nonce,
    ) -> Result<ExportedSecret<GroupExport>> {
        Ok(self.group.export_secret(
            self.provider.crypto(),
            "SecureMesh nearby wire key v1",
            &self.peer_context(initiator, hello, nonce),
            32,
        )?)
    }

    fn seal_wire(&self, hello: &Nonce, nonce: &Nonce, payload: &Value) -> Result<String> {
        let body = serde_json::to_vec(payload)?;
        let packet_size = WIRE_BUCKETS
            .into_iter()
            .find(|&size| body.len() <= size - WIRE_HEADER - WIRE_TAG - WIRE_LENGTH)
            .context("nearby payload too large")?;
        let mut padded = u16::try_from(body.len())?.to_be_bytes().to_vec();
        padded.extend(body);
        padded.resize(packet_size - WIRE_HEADER - WIRE_TAG, 0);
        let iv = self.provider.rand().random_array::<WIRE_NONCE>()?;
        let sealed = self.provider.crypto().aead_encrypt(
            AeadType::Aes256Gcm,
            self.wire_key(true, hello, nonce)?.as_slice(),
            &padded,
            &iv,
            WIRE_AAD,
        )?;
        Ok(B64.encode([&[WIRE_VERSION], iv.as_slice(), sealed.as_slice()].concat()))
    }

    fn open_wire(&self, hello: &Nonce, nonce: &Nonce, req: &Value) -> Result<Value> {
        let encoded = s(req, "wire")?;
        ensure!(
            encoded.len() <= WIRE_LIMIT.div_ceil(3) * 4,
            "nearby frame too large"
        );
        let wire = B64.decode(encoded)?;
        ensure!(
            WIRE_BUCKETS.contains(&wire.len()) && wire[0] == WIRE_VERSION,
            "invalid nearby wire frame"
        );
        let plaintext = self.provider.crypto().aead_decrypt(
            AeadType::Aes256Gcm,
            self.wire_key(false, hello, nonce)?.as_slice(),
            &wire[WIRE_HEADER..],
            &wire[1..WIRE_HEADER],
            WIRE_AAD,
        )?;
        let body_size = usize::from(u16::from_be_bytes(plaintext[..WIRE_LENGTH].try_into()?));
        let body = plaintext
            .get(WIRE_LENGTH..WIRE_LENGTH + body_size)
            .context("invalid nearby payload length")?;
        ensure!(
            plaintext[WIRE_LENGTH + body_size..].iter().all(|&b| b == 0),
            "invalid nearby padding"
        );
        Ok(serde_json::from_slice(body)?)
    }

    fn sign(&self, payload: &[u8]) -> Result<Vec<u8>> {
        self.local
            .sign(payload)
            .map_err(|_| anyhow!("nearby proof failed"))
    }

    fn verify(&self, payload: &[u8], signature: &[u8]) -> Result<()> {
        self.provider.crypto().verify_signature(
            SignatureScheme::ED25519,
            payload,
            &self.peer,
            signature,
        )?;
        Ok(())
    }
}

// Use the existing dispatch policy on both sides of the radio handshake.
fn queued_text(db: &Connection, group: &str, id: &str) -> Result<Value> {
    let snapshot = queued_dispatch_snapshot(db, group, id)?;
    let text: bool = db.query_row(
        "SELECT EXISTS(SELECT 1 FROM authored WHERE group_id=? AND id=?
         AND json_type(event,'$.text')='text' AND json_type(event,'$.attachment') IS NULL)",
        params![group, id],
        |row| row.get(0),
    )?;
    ensure!(text, "queued text required");
    // Nearby transports text only; it cannot carry the following mutation.
    // Check both selection and the final signed handoff, without changing the
    // immutable server outbox needed to deliver source + action in order.
    let mutated: bool = db.query_row(
        "SELECT EXISTS(SELECT 1 FROM message_mutations m JOIN authored a
         ON a.group_id=m.group_id AND a.id=m.target
         AND json_extract(a.event,'$.sender')=m.actor
         WHERE a.group_id=? AND a.id=?)",
        params![group, id],
        |row| row.get(0),
    )?;
    ensure!(!mutated, "mutated text requires server delivery");
    Ok(serde_json::from_str(&snapshot.envelope)?)
}

#[derive(serde::Deserialize, serde::Serialize)]
struct MessageBlock {
    revision: u64,
    blocked: bool,
    peer_device: String,
    peer_key: String,
}

fn message_block(db: &Connection, group: &str) -> Result<Option<MessageBlock>> {
    let saved: Option<String> = db
        .query_row(
            "SELECT value FROM app_meta WHERE key=?",
            [format!("nearby-message-block:{group}")],
            |row| row.get(0),
        )
        .optional()?;
    Ok(saved.map(|raw| serde_json::from_str(&raw)).transpose()?)
}

pub(super) fn direct_text_allowed(
    db: &Connection,
    gid: &str,
    peer: &str,
    key: &str,
) -> Result<bool> {
    Ok(!directory_provisioned(db)?
        && message_block(db, gid)?.is_some_and(|state| {
            !state.blocked && state.peer_device == peer && state.peer_key == key
        }))
}

// Called only for a received authenticated conversation-list response. An old
// server or malformed row supplies no replacement for the last known state.
pub(super) fn observe_message_blocks(db: &Connection, req: &Value) -> Result<Value> {
    let rows = req["conversations"]
        .as_array()
        .context("missing conversations")?;
    ensure!(rows.len() <= 100, "too many conversations");
    let Ok((_, profile)) = trusted_handoff_owner(db) else {
        return Ok(json!({}));
    };
    for row in rows {
        let (Some(group), Some(peer_device), Some(peer_key), Some(revision), Some(mut blocked)) = (
            row["id"].as_str(),
            row["peerDevice"].as_str(),
            row["peerKey"].as_str(),
            row["messageBlock"]["revision"]
                .as_i64()
                .and_then(|n| u64::try_from(n).ok()),
            row["messageBlock"]["blocked"].as_bool(),
        ) else {
            continue;
        };
        let verified = &profile["verifiedChats"][group];
        if row["mode"] != "E2EE_PRIVATE"
            || verified["device"] != peer_device
            || verified["key"] != peer_key
        {
            continue;
        }
        if let Some(previous) = message_block(db, group)? {
            if revision < previous.revision {
                continue;
            }
            if revision == previous.revision {
                // Conflicting claims at one revision cannot clear a block.
                blocked |= previous.blocked;
                if blocked == previous.blocked
                    && previous.peer_device == peer_device
                    && previous.peer_key == peer_key
                {
                    continue;
                }
            }
        }
        let state = MessageBlock {
            revision,
            blocked,
            peer_device: peer_device.to_owned(),
            peer_key: peer_key.to_owned(),
        };
        set_meta(
            db,
            &format!("nearby-message-block:{group}"),
            &serde_json::to_string(&state)?,
        )?;
    }
    Ok(json!({}))
}

impl Session {
    pub(super) fn cancel(&mut self) {
        self.0 = None;
    }

    fn pending(&self, group: &str, epoch: u64) -> Result<&Pending> {
        let attempt = self.0.as_ref().context("no nearby exchange")?;
        ensure!(
            attempt.started.elapsed() < LIFETIME
                && attempt.group == group
                && attempt.epoch == epoch,
            "stale nearby exchange"
        );
        Ok(&attempt.pending)
    }

    pub(super) fn exchange(&mut self, db: &Connection, req: &Value) -> Result<Value> {
        // A provisioned vault requires witnessed current membership. The
        // Nearby transcript has no directory proof, including diagnostic mode.
        if directory_provisioned(db)? {
            self.cancel();
            bail!("directory proof required for nearby");
        }
        let (identity, profile) = trusted_handoff_owner(db).inspect_err(|_| self.cancel())?;
        let provider = Provider {
            crypto: RustCrypto::default(),
            storage: SqliteStorageProvider::new(db),
        };
        let gid = s(req, "group")?;
        let group = load_group(&provider, gid)?;
        ensure!(
            group.is_active()
                && group.pending_commit().is_none()
                && group.pending_proposals().next().is_none()
                && !roster::reserved(db, gid)?
                && roster::pending_removal_notice(db, gid)?.is_none(),
            "membership changing"
        );
        roster::check_change_members(db, &group, None)?;
        let mut members = roster::members(&group)?;
        ensure!(members.len() == 2, "two devices required");
        let own = members.remove(&identity).context("local identity absent")?;
        let (peer_id, peer) = members.into_iter().next().context("peer absent")?;
        // A two-leaf group alone need not represent the user's verified DM.
        let chat = &profile["verifiedChats"][gid];
        ensure!(
            chat["device"].as_str() == Some(peer_id.as_str()) && bytes(chat, "key")? == peer,
            "verified conversation required"
        );
        ensure!(
            own.len() == 32
                && peer.len() == 32
                && own != peer
                && own == B64.decode(meta(db, "public")?)?,
            "ambiguous membership"
        );
        let state = message_block(db, gid)?
            .filter(|state| state.peer_device == peer_id && chat["key"] == state.peer_key);
        let policy_revision = state.as_ref().map(|state| state.revision);
        if matches!(
            s(req, "op")?,
            "nearby_request_text"
                | "nearby_request_wire"
                | "nearby_verify_text"
                | "nearby_verify_wire"
                | "nearby_respond_text"
                | "nearby_respond_wire"
                | "nearby_receive_text"
                | "nearby_receive_wire"
        ) {
            if self
                .0
                .as_ref()
                .is_some_and(|attempt| attempt.policy_revision != policy_revision)
                && !matches!(s(req, "op")?, "nearby_request_text" | "nearby_request_wire")
            {
                self.cancel();
                bail!("conversation policy changed");
            }
            if !state.is_some_and(|state| !state.blocked) {
                self.cancel();
                bail!("direct text unavailable");
            }
        }
        let local = SignatureKeyPair::read(provider.storage(), &own, SignatureScheme::ED25519)
            .context("missing local signer")?;
        let epoch = group.epoch().as_u64();
        let binding = Binding {
            provider: &provider,
            group,
            local,
            peer,
        };
        let attempt = |pending| {
            Some(Attempt {
                started: Instant::now(),
                group: gid.to_owned(),
                epoch,
                policy_revision,
                pending,
            })
        };
        match s(req, "op")? {
            "nearby_hello" => {
                let hello = provider.rand().random_array()?;
                self.0 = attempt(Pending::Listening(hello));
                Ok(json!({"hello":B64.encode(hello)}))
            }
            "nearby_request" | "nearby_request_text" | "nearby_request_wire" => {
                let transfer = match s(req, "op")? {
                    "nearby_request_wire" => Transfer::Wire,
                    "nearby_request_text" => Transfer::Text,
                    _ => Transfer::Diagnostic,
                };
                let envelope = if transfer != Transfer::Diagnostic {
                    Some(queued_text(db, gid, s(req, "id")?)?)
                } else {
                    None
                };
                let hello = frame(req, "hello")?;
                let nonce = provider.rand().random_array()?;
                let signature =
                    binding.sign(&binding.transcript(true, false, transfer, &hello, &nonce)?)?;
                self.0 = attempt(Pending::Waiting {
                    hello,
                    nonce,
                    envelope,
                    transfer,
                });
                Ok(json!({"request":B64.encode([nonce.as_slice(), &signature].concat())}))
            }
            "nearby_respond" | "nearby_respond_text" | "nearby_respond_wire" => {
                let transfer = match s(req, "op")? {
                    "nearby_respond_wire" => Transfer::Wire,
                    "nearby_respond_text" => Transfer::Text,
                    _ => Transfer::Diagnostic,
                };
                let Pending::Listening(hello) = self.pending(gid, epoch)? else {
                    bail!("unexpected role")
                };
                let request = frame::<96>(req, "request")?;
                let nonce = request[..32].try_into()?;
                binding.verify(
                    &binding.transcript(false, false, transfer, hello, &nonce)?,
                    &request[32..],
                )?;
                let signature =
                    binding.sign(&binding.transcript(false, true, transfer, hello, &nonce)?)?;
                if transfer != Transfer::Diagnostic {
                    self.0 = attempt(Pending::Receiving {
                        hello: *hello,
                        nonce,
                        transfer,
                    });
                } else {
                    self.cancel();
                }
                Ok(json!({"response":B64.encode(signature)}))
            }
            "nearby_receive_text" | "nearby_receive_wire" => {
                let Pending::Receiving {
                    hello,
                    nonce,
                    transfer,
                } = self.pending(gid, epoch)?
                else {
                    bail!("unexpected role");
                };
                let wire = req["op"] == "nearby_receive_wire";
                ensure!(
                    (*transfer == Transfer::Wire) == wire,
                    "wrong nearby transfer mode"
                );
                let opened;
                let payload = if wire {
                    opened = binding.open_wire(hello, nonce, req)?;
                    &opened
                } else {
                    req
                };
                let envelope = &payload["envelope"];
                binding.verify(
                    &binding.text_transcript(false, hello, nonce, envelope)?,
                    &frame::<64>(payload, "proof")?,
                )?;
                let result =
                    direct_ingress::receive(db, &provider, gid, &peer_id, epoch, envelope)?;
                self.cancel();
                Ok(result)
            }
            "nearby_verify" | "nearby_verify_text" | "nearby_verify_wire" => {
                let Pending::Waiting {
                    hello,
                    nonce,
                    envelope,
                    transfer,
                } = self.pending(gid, epoch)?
                else {
                    bail!("unexpected role")
                };
                binding.verify(
                    &binding.transcript(true, true, *transfer, hello, nonce)?,
                    &frame::<64>(req, "response")?,
                )?;
                let result = match (s(req, "op")?, transfer, envelope) {
                    ("nearby_verify", Transfer::Diagnostic, None) => json!({"verified":true}),
                    ("nearby_verify_text", Transfer::Text, Some(selected))
                    | ("nearby_verify_wire", Transfer::Wire, Some(selected)) => {
                        let current = queued_text(db, gid, s(selected, "id")?)?;
                        ensure!(&current == selected, "queued envelope changed");
                        let proof = binding
                            .sign(&binding.text_transcript(true, hello, nonce, &current)?)?;
                        let payload = json!({"envelope":current,"proof":B64.encode(proof)});
                        if req["op"] == "nearby_verify_wire" {
                            json!({"wire":binding.seal_wire(hello, nonce, &payload)?})
                        } else {
                            payload
                        }
                    }
                    _ => bail!("unexpected nearby operation"),
                };
                self.cancel();
                Ok(result)
            }
            _ => bail!("unknown nearby operation"),
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn monotonic_deadline_and_epoch_bound_each_attempt() {
        let mut attempt = Session(Some(Attempt {
            started: Instant::now(),
            group: "local".into(),
            epoch: 2,
            policy_revision: None,
            pending: Pending::Listening([0; 32]),
        }));
        assert!(attempt.pending("local", 2).is_ok());
        assert!(attempt.pending("local", 3).is_err());
        assert!(attempt.pending("another", 2).is_err());
        attempt.0.as_mut().unwrap().started -= LIFETIME;
        assert!(attempt.pending("local", 2).is_err());
    }
}
