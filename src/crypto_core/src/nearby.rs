//! Unlock-scoped proof of peer key possession for a locally selected two-device
//! MLS group. A relay can forward a live exchange. Success implies neither
//! physical proximity, current server authorization, nor delivery.
use super::*;
use openmls_traits::{crypto::OpenMlsCrypto, random::OpenMlsRand};
use std::time::{Duration, Instant};

pub(super) const DOMAIN: &[u8] = b"SecureMesh/nearby-peer/v1\0";
const LIFETIME: Duration = Duration::from_secs(60);
type Nonce = [u8; 32];

enum Pending {
    Listening(Nonce),
    Receiving {
        hello: Nonce,
        nonce: Nonce,
    },
    Waiting {
        hello: Nonce,
        nonce: Nonce,
        envelope: Option<Value>,
    },
}

struct Attempt {
    started: Instant,
    group: String,
    epoch: u64,
    policy_revision: u64,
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
        text_transfer: bool,
        hello: &Nonce,
        nonce: &Nonce,
    ) -> Result<Vec<u8>> {
        let mut context = vec![u8::from(response)];
        context.extend(self.peer_context(initiator, hello, nonce));
        // OpenMLS scopes exported secrets to the group and current epoch.
        let secret = self.group.export_secret(
            self.provider.crypto(),
            if text_transfer {
                "SecureMesh nearby text v1"
            } else {
                "SecureMesh nearby peer v1"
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
    Ok(serde_json::from_str(&snapshot.envelope)?)
}

// Keep local intent even if the request to pause server delivery was interrupted.
fn policy(db: &Connection, group: &str) -> Result<Value> {
    let saved: Option<String> = db
        .query_row(
            "SELECT value FROM app_meta WHERE key=?",
            [format!("chat-delivery-policy:{group}")],
            |row| row.get(0),
        )
        .optional()?;
    match saved {
        Some(raw) => Ok(serde_json::from_str(&raw)?),
        None => Ok(json!({"localHold":false,"serverPaused":null})),
    }
}

pub(super) fn delivery_policy(db: &Connection, req: &Value) -> Result<Value> {
    let group = s(req, "group")?;
    let profile: Value = serde_json::from_str(&meta(db, "local_profile")?)?;
    ensure!(
        profile["verifiedChats"]
            .get(group)
            .is_some_and(Value::is_object),
        "unknown chat"
    );
    let mut state = policy(db, group)?;
    let previous = state.clone();
    match s(req, "action")? {
        "read" => return Ok(state),
        "begin" | "pause" => {
            state["ticket"] = json!(uuid::Uuid::new_v4().to_string());
            if req["action"] == "pause" {
                state["localHold"] = json!(true);
            }
        }
        "observe" | "resume" => {
            ensure!(
                s(req, "ticket")? == s(&state, "ticket")?,
                "stale delivery setting"
            );
            state
                .as_object_mut()
                .context("invalid policy")?
                .remove("ticket");
            let paused = req["paused"].as_bool().context("missing server state")?;
            state["serverPaused"] = json!(paused);
            if req["action"] == "resume" {
                state["localHold"] = json!(false);
            }
        }
        _ => bail!("unknown policy action"),
    }
    if previous["localHold"] != state["localHold"]
        || previous["serverPaused"] != state["serverPaused"]
    {
        state["revision"] = json!(previous["revision"]
            .as_u64()
            .unwrap_or(0)
            .checked_add(1)
            .context("policy revision exhausted")?);
    }
    set_meta(
        db,
        &format!("chat-delivery-policy:{group}"),
        &state.to_string(),
    )?;
    Ok(state)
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
        let identity = meta(db, "identity")?;
        let profile: Value = serde_json::from_str(&meta(db, "local_profile")?)?;
        if !supports_local_profile(&profile)
            || profile["deviceId"].as_str() != Some(identity.as_str())
            || profile["trustState"] != "DEVICE_TRUSTED"
            || !profile
                .get("requiresEnrollment")
                .is_none_or(|value| value == false)
        {
            self.cancel();
            bail!("trusted enrolled device required");
        }
        let provider = Provider {
            crypto: RustCrypto::default(),
            storage: SqliteStorageProvider::new(db),
        };
        let gid = s(req, "group")?;
        let state = policy(db, gid)?;
        let policy_revision = state["revision"].as_u64().unwrap_or(0);
        if matches!(
            s(req, "op")?,
            "nearby_request_text"
                | "nearby_verify_text"
                | "nearby_respond_text"
                | "nearby_receive_text"
        ) {
            if self
                .0
                .as_ref()
                .is_some_and(|attempt| attempt.policy_revision != policy_revision)
                && req["op"] != "nearby_request_text"
            {
                self.cancel();
                bail!("conversation policy changed");
            }
            if state["localHold"] != false
                || state["serverPaused"] != false
                || directory_provisioned(db)?
            {
                self.cancel();
                bail!("direct text unavailable");
            }
        }
        let group = load_group(&provider, gid)?;
        ensure!(
            group.is_active()
                && group.pending_commit().is_none()
                && group.pending_proposals().next().is_none()
                && !roster::reserved(db, gid)?
                && roster::pending_removal_notice(db, gid)?.is_none(),
            "membership changing"
        );
        check_group(db, &group)?;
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
            "nearby_request" | "nearby_request_text" => {
                let envelope = if req["op"] == "nearby_request_text" {
                    Some(queued_text(db, gid, s(req, "id")?)?)
                } else {
                    None
                };
                let hello = frame(req, "hello")?;
                let nonce = provider.rand().random_array()?;
                let signature = binding.sign(&binding.transcript(
                    true,
                    false,
                    envelope.is_some(),
                    &hello,
                    &nonce,
                )?)?;
                self.0 = attempt(Pending::Waiting {
                    hello,
                    nonce,
                    envelope,
                });
                Ok(json!({"request":B64.encode([nonce.as_slice(), &signature].concat())}))
            }
            "nearby_respond" | "nearby_respond_text" => {
                let text_transfer = req["op"] == "nearby_respond_text";
                let Pending::Listening(hello) = self.pending(gid, epoch)? else {
                    bail!("unexpected role")
                };
                let request = frame::<96>(req, "request")?;
                let nonce = request[..32].try_into()?;
                binding.verify(
                    &binding.transcript(false, false, text_transfer, hello, &nonce)?,
                    &request[32..],
                )?;
                let signature = binding.sign(&binding.transcript(
                    false,
                    true,
                    text_transfer,
                    hello,
                    &nonce,
                )?)?;
                if text_transfer {
                    self.0 = attempt(Pending::Receiving {
                        hello: *hello,
                        nonce,
                    });
                } else {
                    self.cancel();
                }
                Ok(json!({"response":B64.encode(signature)}))
            }
            "nearby_receive_text" => {
                let Pending::Receiving { hello, nonce } = self.pending(gid, epoch)? else {
                    bail!("unexpected role");
                };
                let envelope = &req["envelope"];
                binding.verify(
                    &binding.text_transcript(false, hello, nonce, envelope)?,
                    &frame::<64>(req, "proof")?,
                )?;
                let result =
                    direct_ingress::receive(db, &provider, gid, &peer_id, epoch, envelope)?;
                self.cancel();
                Ok(result)
            }
            "nearby_verify" | "nearby_verify_text" => {
                let Pending::Waiting {
                    hello,
                    nonce,
                    envelope,
                } = self.pending(gid, epoch)?
                else {
                    bail!("unexpected role")
                };
                binding.verify(
                    &binding.transcript(true, true, envelope.is_some(), hello, nonce)?,
                    &frame::<64>(req, "response")?,
                )?;
                let result = match (s(req, "op")?, envelope) {
                    ("nearby_verify", None) => json!({"verified":true}),
                    ("nearby_verify_text", Some(selected)) => {
                        let current = queued_text(db, gid, s(selected, "id")?)?;
                        ensure!(&current == selected, "queued envelope changed");
                        let proof = binding
                            .sign(&binding.text_transcript(true, hello, nonce, &current)?)?;
                        json!({"envelope":current,"proof":B64.encode(proof)})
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
            policy_revision: 0,
            pending: Pending::Listening([0; 32]),
        }));
        assert!(attempt.pending("local", 2).is_ok());
        assert!(attempt.pending("local", 3).is_err());
        assert!(attempt.pending("another", 2).is_err());
        attempt.0.as_mut().unwrap().started -= LIFETIME;
        assert!(attempt.pending("local", 2).is_err());
    }
}
