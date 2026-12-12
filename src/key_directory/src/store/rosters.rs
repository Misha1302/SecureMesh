use super::Store;
use crate::{
    contact::{canonical_id, public_key, DeviceAddress},
    roster::{label, Roster, MAX_SIGNED_BYTES},
    Checkpoint,
};
use anyhow::{ensure, Context, Result};
use base64::{engine::general_purpose::STANDARD as B64, Engine};
use ed25519_dalek::VerifyingKey;
use rusqlite::{params, Connection, Transaction, TransactionBehavior};
use std::collections::{BTreeMap, BTreeSet};
use uuid::Uuid;

const MAX_INTERMEDIATE: usize = 32;
const MAX_KEYPACKAGE_BYTES: usize = 16 * 1024;

/// Detached evidence for one roster at the immediate successor of a witnessed checkpoint.
#[derive(Clone, Copy)]
pub struct WitnessedRosterUpdate<'a> {
    pub account: &'a str,
    pub previous: Checkpoint,
    pub checkpoint: Checkpoint,
    pub consistency: &'a [u8],
    pub votes: &'a [crate::witness::Vote],
    pub intermediates: &'a [Vec<u8>],
    pub proof: &'a [u8],
}

struct VerifiedRoster {
    account: Uuid,
    root: VerifyingKey,
    saved: Option<Vec<u8>>,
    signed: Vec<u8>,
    roster: Roster,
}

/// Untrusted package and inclusion evidence supplied for one active roster device.
#[derive(Clone)]
pub struct DeviceKeyPackageEvidence {
    pub device_id: String,
    pub keypackage: Vec<u8>,
    pub lookup_proof: Vec<u8>,
}

/// An MLS KeyPackage validated against one active account-roster credential.
pub struct VerifiedKeyPackage {
    device_id: Uuid,
    reference: [u8; 32],
    bytes: Vec<u8>,
}

impl VerifiedKeyPackage {
    pub fn device_id(&self) -> Uuid {
        self.device_id
    }

    pub fn reference(&self) -> &[u8; 32] {
        &self.reference
    }

    pub fn bytes(&self) -> &[u8] {
        &self.bytes
    }
}

/// Exact package set proven for one account and one locally pinned AKD checkpoint.
/// This is a detached verification result, not a send authorization or freshness token.
pub struct VerifiedPackageSet {
    account: Uuid,
    checkpoint: Checkpoint,
    roster_version: u64,
    packages: Vec<VerifiedKeyPackage>,
}

impl VerifiedPackageSet {
    pub fn account_id(&self) -> Uuid {
        self.account
    }

    pub fn checkpoint(&self) -> Checkpoint {
        self.checkpoint
    }

    pub fn roster_version(&self) -> u64 {
        self.roster_version
    }

    pub fn packages(&self) -> &[VerifiedKeyPackage] {
        &self.packages
    }
}

impl Store {
    /// Explicit independent provisioning. Repeating the same pin never resets its history.
    pub fn pin_account_root(&mut self, account: &str, root: [u8; 32]) -> Result<()> {
        let account = canonical_id(account)?;
        public_key(&root)?;
        let tx = self
            .db
            .transaction_with_behavior(TransactionBehavior::Immediate)?;
        tx.execute_batch(
            "CREATE TABLE IF NOT EXISTS kt_account_roster(
            owner TEXT NOT NULL, vrf BLOB NOT NULL CHECK(length(vrf)=32),
            account BLOB NOT NULL CHECK(length(account)=16),
            root BLOB NOT NULL CHECK(length(root)=32), signed_roster BLOB,
            PRIMARY KEY(owner,vrf,account)
        ) STRICT;",
        )?;
        tx.execute(
            "INSERT INTO kt_account_roster(owner,vrf,account,root) VALUES(?,?,?,?)
          ON CONFLICT(owner,vrf,account) DO NOTHING",
            params![self.owner, self.vrf_key, account.as_bytes(), root],
        )?;
        let actual: [u8; 32] = tx.query_row(
            "SELECT root FROM kt_account_roster WHERE owner=? AND vrf=? AND account=?",
            params![self.owner, self.vrf_key, account.as_bytes()],
            |r| r.get(0),
        )?;
        ensure!(actual == root, "account root differs from stored pin");
        tx.commit()?;
        Ok(())
    }

    pub(super) fn pinned_roster(&self, account: Uuid) -> Result<(VerifyingKey, Option<Vec<u8>>)> {
        Self::pinned_roster_on(&self.db, &self.owner, &self.vrf_key, account)
    }

    pub(super) fn pinned_roster_on(
        db: &Connection,
        owner: &str,
        vrf: &[u8; 32],
        account: Uuid,
    ) -> Result<(VerifyingKey, Option<Vec<u8>>)> {
        let (root, bytes): ([u8;32],Option<Vec<u8>>) = db.query_row(
          "SELECT root,signed_roster FROM kt_account_roster WHERE owner=? AND vrf=? AND account=?",
          params![owner,vrf,account.as_bytes()],|r|Ok((r.get(0)?,r.get(1)?)))
          .context("missing account root pin")?;
        Ok((public_key(&root)?, bytes))
    }

    /// Bind an existing native DM to the locally signed-in account and a pinned
    /// peer account. Read the contact name, device and key from the encrypted
    /// verified-chat entry; none of those fields comes from the directory reply.
    pub fn bind_verified_dm(
        &self,
        group: &str,
        policy: &crate::witness::Policy,
        peer_account: &str,
        forward: &[u8],
        reverse: &[u8],
        roster_proof: &[u8],
    ) -> Result<()> {
        canonical_id(group)?;
        let peer = canonical_id(peer_account)?;
        let tx = Transaction::new_unchecked(&self.db, TransactionBehavior::Immediate)?;
        // Persist the clock floor on expiration or rollback even when no binding is made.
        if let Err(error) = Self::current_freshness_on(
            &tx,
            &self.owner,
            &self.vrf_key,
            policy,
            crate::witness::unix_time_seconds()?,
        ) {
            tx.commit()?;
            return Err(error);
        }
        let verdict = (|| -> Result<()> {
            let raw: String = tx.query_row(
                "SELECT value FROM app_meta WHERE key='local_profile'",
                [],
                |r| r.get(0),
            )?;
            let profile: serde_json::Value = serde_json::from_str(&raw)?;
            ensure!(
                profile["deviceId"].as_str() == Some(self.owner.as_str()),
                "profile device mismatch"
            );
            let local = canonical_id(
                profile["userId"]
                    .as_str()
                    .context("missing local account")?,
            )?;
            ensure!(local != peer, "distinct DM accounts required");
            let chat = &profile["verifiedChats"][group];
            let name = chat["name"]
                .as_str()
                .context("missing verified contact name")?;
            self.verify_pinned_name(policy, peer_account, name, forward, reverse)?;
            let device = canonical_id(
                chat["device"]
                    .as_str()
                    .context("missing verified contact device")?,
            )?;
            let key = B64.decode(
                chat["key"]
                    .as_str()
                    .context("missing verified contact key")?,
            )?;
            let client = crate::Client::from_pin(self.vrf_key, self.checkpoint()?);
            let roster = Self::roster_at(&tx, &self.owner, &client, peer, roster_proof)?;
            ensure!(
                roster
                    .active_devices()
                    .any(|(id, signing)| id == device && signing.as_slice() == key),
                "verified contact device differs from account roster"
            );
            // Roots are immutable in this profile. Store the account pair independently of
            // mutable display names and of future directory responses.
            self.pinned_roster(local)?;
            tx.execute_batch(
                "CREATE TABLE IF NOT EXISTS kt_dm_accounts(
                owner TEXT NOT NULL, vrf BLOB NOT NULL, chat TEXT NOT NULL, local TEXT NOT NULL,
                peer TEXT NOT NULL, PRIMARY KEY(owner,vrf,chat)
            ) STRICT;",
            )?;
            let count = tx.execute(
                "INSERT INTO kt_dm_accounts(owner,vrf,chat,local,peer) VALUES(?1,?2,?3,?4,?5)
                ON CONFLICT(owner,vrf,chat) DO UPDATE SET peer=excluded.peer
                WHERE local=excluded.local AND peer=excluded.peer",
                params![
                    self.owner,
                    self.vrf_key,
                    group,
                    local.to_string(),
                    peer_account
                ],
            )?;
            ensure!(count == 1, "conversation account binding changed");
            Ok(())
        })();
        tx.commit()?;
        verdict
    }

    /// Historical local authorization; this read alone makes no freshness or dispatch decision.
    pub fn saved_roster(&self, account: &str) -> Result<Option<Roster>> {
        let account = canonical_id(account)?;
        let (root, saved) = self.pinned_roster(account)?;
        saved
            .map(|b| Roster::verify(&b, account, &root))
            .transpose()
    }

    /// Verify a bounded signature chain ending in an AKD lookup at the durable head,
    /// and commit only if both the directory head and local account history still match.
    ///
    /// Success means that this owner-authorized roster state was accepted and saved.
    /// It does not authorize sending. A roster with zero active devices is valid state
    /// and represents an account for which device sends must remain blocked.
    pub fn accept_roster(
        &self,
        account: &str,
        intermediates: &[Vec<u8>],
        proof: &[u8],
    ) -> Result<(Checkpoint, Roster)> {
        let head = self.checkpoint()?;
        let verified = Self::verify_roster_at(
            &self.db,
            &self.owner,
            self.vrf_key,
            head,
            account,
            intermediates,
            proof,
        )?;
        let tx = Transaction::new_unchecked(&self.db, TransactionBehavior::Immediate)?;
        Self::save_verified_roster(&tx, &self.owner, self.vrf_key, head, &verified, proof)?;
        tx.commit()?;
        Ok((head, verified.roster))
    }

    /// Atomically accept detached evidence using the pins of one unlocked
    /// profile. An out-of-order successor must be retried after its predecessor.
    /// The receipt does not change witness freshness, the MLS group, or its journal.
    pub async fn receive_witnessed_roster(
        token: &str,
        update: WitnessedRosterUpdate<'_>,
    ) -> Result<(Checkpoint, Roster)> {
        let (owner, vrf, policy) = securemesh_crypto::api::with_directory_profile(token, |db| {
            let (owner, vrf) = Self::enrolled_identity_on(db)?;
            let current = Self::checkpoint_on(db, &owner, &vrf)?;
            ensure!(
                current == update.previous || current == update.checkpoint,
                "directory evidence is out of order"
            );
            let policy = Self::read_enrolled_policy(db, &owner, vrf)?;
            Ok((owner, vrf, policy))
        })?;
        policy
            .verify_advance(
                update.previous,
                update.checkpoint,
                update.consistency,
                update.votes,
            )
            .await?;
        securemesh_crypto::api::with_directory_profile(token, |db| {
            let verified = Self::verify_roster_at(
                db,
                &owner,
                vrf,
                update.checkpoint,
                update.account,
                update.intermediates,
                update.proof,
            )?;
            let tx = Transaction::new_unchecked(db, TransactionBehavior::Immediate)?;
            super::check_policy(&tx, Some(policy.fingerprint()))?;
            super::record(&tx, &owner, &vrf, update.previous, update.checkpoint)?;
            Self::save_verified_roster(
                &tx,
                &owner,
                vrf,
                update.checkpoint,
                &verified,
                update.proof,
            )?;
            tx.commit()?;
            Ok((update.checkpoint, verified.roster))
        })
    }

    fn verify_roster_at(
        db: &Connection,
        owner: &str,
        vrf: [u8; 32],
        head: Checkpoint,
        account: &str,
        intermediates: &[Vec<u8>],
        proof: &[u8],
    ) -> Result<VerifiedRoster> {
        ensure!(
            intermediates.len() <= MAX_INTERMEDIATE
                && intermediates.iter().all(|b| b.len() <= MAX_SIGNED_BYTES),
            "roster chain exceeds limits"
        );
        let account = canonical_id(account)?;
        let (root, saved) = Self::pinned_roster_on(db, owner, &vrf, account)?;
        let signed = crate::Client::from_pin(vrf, head)
            .lookup(label(account), proof)?
            .value
            .0;
        let roster = Roster::verify(&signed, account, &root)?;
        let replay = saved.as_deref() == Some(signed.as_slice());
        let mut prior = if replay {
            None
        } else {
            saved
                .as_ref()
                .map(|raw| Roster::verify(raw, account, &root))
                .transpose()?
        };
        for (i, raw) in intermediates.iter().enumerate() {
            let entry = Roster::verify(raw, account, &root)?;
            if !replay || i != 0 {
                entry.follows(prior.as_ref())?;
            }
            prior = Some(entry);
        }
        if !replay || !intermediates.is_empty() {
            roster.follows(prior.as_ref())?;
        }
        Ok(VerifiedRoster {
            account,
            root,
            saved,
            signed,
            roster,
        })
    }

    fn save_verified_roster(
        tx: &Transaction<'_>,
        owner: &str,
        vrf: [u8; 32],
        head: Checkpoint,
        verified: &VerifiedRoster,
        proof: &[u8],
    ) -> Result<()> {
        ensure!(
            Self::checkpoint_on(tx, owner, &vrf)? == head,
            "directory checkpoint advanced concurrently"
        );
        let (root, current) = Self::pinned_roster_on(tx, owner, &vrf, verified.account)?;
        ensure!(root == verified.root, "account root changed concurrently");
        if current.as_deref() != Some(verified.signed.as_slice()) {
            ensure!(current == verified.saved, "roster advanced concurrently");
            let rows = tx.execute("UPDATE kt_account_roster SET signed_roster=? WHERE owner=? AND vrf=? AND account=? AND root=?",
              params![verified.signed,owner,vrf,verified.account.as_bytes(),root.to_bytes()])?;
            ensure!(rows == 1, "missing account pin");
        }
        // A replay at a later checkpoint can keep the signed roster unchanged
        // while producing a new lookup proof. Retain one proof per pinned account.
        tx.execute_batch(
            "CREATE TABLE IF NOT EXISTS kt_roster_proof(
                owner TEXT NOT NULL, vrf BLOB NOT NULL, account TEXT NOT NULL,
                epoch INTEGER NOT NULL, root BLOB NOT NULL, proof BLOB NOT NULL,
                PRIMARY KEY(owner,vrf,account)
            ) STRICT;",
        )?;
        tx.execute(
            "INSERT INTO kt_roster_proof(owner,vrf,account,epoch,root,proof) VALUES(?,?,?,?,?,?)
             ON CONFLICT(owner,vrf,account) DO UPDATE SET
                 epoch=excluded.epoch,root=excluded.root,proof=excluded.proof
             WHERE epoch<>excluded.epoch OR root<>excluded.root OR proof<>excluded.proof",
            params![
                owner,
                vrf,
                verified.account.to_string(),
                i64::try_from(head.epoch)?,
                head.root,
                proof
            ],
        )?;
        Ok(())
    }

    /// Return both detached proofs for the locally bound accounts in one SQL snapshot.
    /// The caller must reverify them with the current witness quorum at dispatch.
    pub fn bound_dm_proofs(&self, group: &str) -> Result<crate::writer::DmRosterProofs> {
        Self::bound_proofs_on(&self.db, &self.owner, self.vrf_key, group)
    }

    fn bound_proofs_on(
        db: &Connection,
        owner: &str,
        vrf: [u8; 32],
        group: &str,
    ) -> Result<crate::writer::DmRosterProofs> {
        canonical_id(group)?;
        db.query_row(
                "SELECT c.epoch,c.root,l.proof,p.proof
             FROM kt_checkpoint c
             JOIN kt_dm_accounts b ON b.owner=c.owner AND b.vrf=c.vrf
             JOIN kt_roster_proof l ON l.owner=c.owner AND l.vrf=c.vrf AND l.account=b.local
                 AND l.epoch=c.epoch AND l.root=c.root
             JOIN kt_roster_proof p ON p.owner=c.owner AND p.vrf=c.vrf AND p.account=b.peer
                 AND p.epoch=c.epoch AND p.root=c.root
             WHERE c.slot=1 AND c.schema_version=2 AND c.epoch>=0 AND c.owner=? AND c.vrf=? AND b.chat=?
                 AND length(l.proof) BETWEEN 1 AND ?4 AND length(p.proof) BETWEEN 1 AND ?4",
                params![owner, vrf, group, i64::try_from(crate::MAX_PROOF_BYTES)?],
                |r| {
                    Ok(crate::writer::DmRosterProofs {
                        checkpoint: Checkpoint {
                            epoch: r.get::<_, i64>(0)? as u64,
                            root: r.get(1)?,
                        },
                        local: r.get(2)?,
                        peer: r.get(3)?,
                    })
                },
            )
            .context("both bound roster proofs required at current checkpoint")
    }

    pub(super) fn roster_at(
        db: &Connection,
        owner: &str,
        client: &crate::Client,
        account: Uuid,
        roster_proof: &[u8],
    ) -> Result<Roster> {
        let (root, accepted) = Self::pinned_roster_on(db, owner, &client.vrf_key, account)?;
        let accepted = accepted.context("account roster has not been accepted")?;
        let found = client.lookup(label(account), roster_proof)?;
        ensure!(
            found.value.0 == accepted,
            "roster proof is not the currently accepted roster"
        );
        Roster::verify(&found.value.0, account, &root)
    }

    /// Hand off the exact queued ciphertext synchronously to a ready transport.
    /// No receipt or callable permission escapes. Do not wait for a network ACK
    /// in the callback, reenter the store, or retry a write inside the callback.
    pub fn handoff_queued_dm(
        token: &str,
        attempt: &serde_json::Value,
        write: impl FnOnce() -> Result<()>,
    ) -> Result<()> {
        securemesh_crypto::api::with_directory_profile(token, |db| {
            Self::handoff_on(db, attempt, write)
        })
    }

    fn handoff_on(
        db: &Connection,
        attempt: &serde_json::Value,
        write: impl FnOnce() -> Result<()>,
    ) -> Result<()> {
        let group = attempt["group"].as_str().context("missing conversation")?;
        let message = attempt["id"].as_str().context("missing message")?;
        let (owner, vrf) = Self::enrolled_identity_on(db)?;
        let policy = Self::read_enrolled_policy(db, &owner, vrf)?;
        let proofs = Self::bound_proofs_on(db, &owner, vrf, group)?;
        let client = crate::Client::from_pin(vrf, proofs.checkpoint);
        // A transport side effect must follow the durable clock commit. Take
        // a new write lock and check SQLite's connection-local data_version:
        // any intervening commit by another connection invalidates the entire
        // verified snapshot, including the outbox, policy and roster proofs.
        for _ in 0..3 {
            let tx = Transaction::new_unchecked(db, TransactionBehavior::Immediate)?;
            let version: i64 = tx.pragma_query_value(None, "data_version", |r| r.get(0))?;
            securemesh_crypto::api::require_trusted_handoff_owner(&tx, &owner)?;
            let snapshot =
                securemesh_crypto::api::queued_dispatch_in_transaction(&tx, group, message)?;
            let verdict = client.check_bound_snapshot(
                &tx,
                &snapshot,
                &policy,
                group,
                [&proofs.local, &proofs.peer],
                None,
                Some(attempt),
            );
            if let Err(error) = verdict {
                tx.commit()?;
                return Err(error);
            }
            let floor: i64 = tx.query_row(
                "SELECT local_time FROM kt_checkpoint_clock WHERE owner=? AND vrf=?",
                params![owner, vrf],
                |r| r.get(0),
            )?;
            tx.commit()?;
            let locked = Transaction::new_unchecked(db, TransactionBehavior::Immediate)?;
            let current: i64 = locked.pragma_query_value(None, "data_version", |r| r.get(0))?;
            if version != current || u64::try_from(floor)? != crate::witness::unix_time_seconds()? {
                locked.commit()?;
                continue;
            }
            let result = write();
            locked.commit()?;
            return result;
        }
        anyhow::bail!("directory clock changed during transport handoff")
    }

    /// Verify the exact non-empty active KeyPackage set under one SQLCipher snapshot.
    ///
    /// The current directory roster must exactly equal the already accepted owner-signed
    /// roster. Every active device must have exactly one supplied package and a distinct
    /// fresh AKD device-key inclusion proof. Each package is decoded and validated by the
    /// same OpenMLS validator used by the native API, with its identity and signing key
    /// bound to the roster. Any missing, extra, duplicate, revoked, stale, or malformed
    /// evidence rejects the entire set.
    ///
    /// The returned object identifies the account and checkpoint for the verified bytes.
    /// It is not authorization to send: callers must separately enforce checkpoint
    /// freshness, witness policy, and serialization with the transport handoff.
    pub fn verify_package_set(
        &self,
        account: &str,
        expected_checkpoint: Checkpoint,
        roster_proof: &[u8],
        evidence: &[DeviceKeyPackageEvidence],
    ) -> Result<VerifiedPackageSet> {
        let account = canonical_id(account)?;
        // Serialize with checkpoint/roster writers and keep every subsequent read on
        // this connection until all proofs and KeyPackages have been validated.
        let tx = Transaction::new_unchecked(&self.db, TransactionBehavior::Immediate)?;
        let checkpoint = self.checkpoint()?;
        ensure!(
            checkpoint == expected_checkpoint,
            "stale directory checkpoint"
        );

        let client = crate::Client::from_pin(self.vrf_key, checkpoint);
        let roster = Self::roster_at(&tx, &self.owner, &client, account, roster_proof)?;
        let active: Vec<(Uuid, [u8; 32])> = roster
            .active_devices()
            .map(|(device, key)| (device, *key))
            .collect();
        ensure!(!active.is_empty(), "account has no active devices");
        ensure!(
            evidence.len() == active.len(),
            "package set does not exactly cover active devices"
        );

        let mut supplied = BTreeMap::new();
        for item in evidence {
            let device = canonical_id(&item.device_id)?;
            ensure!(
                supplied.insert(device, item).is_none(),
                "duplicate device package"
            );
        }
        ensure!(
            supplied.len() == active.len(),
            "package set does not exactly cover active devices"
        );

        let account_text = account.hyphenated().to_string();
        let mut references = BTreeSet::new();
        let mut packages = Vec::with_capacity(active.len());
        for (device, roster_key) in active {
            let item = supplied
                .remove(&device)
                .context("missing active-device package")?;
            ensure!(
                (1..=MAX_KEYPACKAGE_BYTES).contains(&item.keypackage.len()),
                "invalid KeyPackage length"
            );
            let address = DeviceAddress::parse(&account_text, &device.hyphenated().to_string())?;
            let (proof_checkpoint, key) =
                self.lookup_device_signing_key(&address, &item.lookup_proof)?;
            ensure!(
                proof_checkpoint == checkpoint && key.to_bytes() == roster_key,
                "device record is stale or differs from accepted roster"
            );
            let request = serde_json::json!({
                "identity": device.hyphenated().to_string(),
                "public_key": B64.encode(roster_key),
                "keypackage": B64.encode(&item.keypackage),
            });
            let validated: serde_json::Value = serde_json::from_str(
                &securemesh_crypto::validate_keypackage(&request.to_string())?,
            )?;
            let reference: [u8; 32] = B64
                .decode(
                    validated["reference"]
                        .as_str()
                        .context("missing package reference")?,
                )?
                .try_into()
                .map_err(|_| anyhow::anyhow!("invalid package reference length"))?;
            ensure!(
                references.insert(reference),
                "duplicate KeyPackage reference"
            );
            packages.push(VerifiedKeyPackage {
                device_id: device,
                reference,
                bytes: item.keypackage.clone(),
            });
        }
        ensure!(supplied.is_empty(), "extra device package");
        tx.commit()?;
        Ok(VerifiedPackageSet {
            account,
            checkpoint,
            roster_version: roster.version(),
            packages,
        })
    }
}

impl crate::Client {
    /// Check membership only. The caller supplies independently bound local and peer
    /// accounts. A successful read does not authorize dispatch or prove freshness.
    pub fn check_queued_dm_rosters(
        &self,
        native: &securemesh_crypto::api::NativeClient,
        group_id: &str,
        message_id: &str,
        local: (&str, &[u8]),
        peer: (&str, &[u8]),
    ) -> Result<()> {
        native
            .with_queued_dispatch_snapshot(group_id, message_id, |db, snapshot| {
                let device: String =
                    db.query_row("SELECT value FROM app_meta WHERE key='identity'", [], |r| {
                        r.get(0)
                    })?;
                self.match_dm_members(db, snapshot, &device, local, peer)
            })
            .map_err(anyhow::Error::msg)
    }

    /// Revalidate the enrolled witness quorum and both rosters for this exact queued
    /// envelope. Returns no ciphertext or durable permission to send after the lock.
    pub fn check_fresh_queued_dm_rosters(
        &self,
        native: &securemesh_crypto::api::NativeClient,
        policy: &crate::witness::Policy,
        group_id: &str,
        message_id: &str,
        local: (&str, &[u8]),
        peer: (&str, &[u8]),
    ) -> Result<()> {
        self.check_bound_attempt(
            native,
            policy,
            group_id,
            message_id,
            [local.1, peer.1],
            Some([local.0, peer.0]),
            None,
        )
    }

    /// Check the exact native outbox envelope selected by the transport.
    /// Both account IDs come from the encrypted binding. The response carries
    /// only proofs. An old attempt with a reused stable message ID cannot pass.
    pub fn check_bound_queued_dm_attempt(
        &self,
        native: &securemesh_crypto::api::NativeClient,
        policy: &crate::witness::Policy,
        attempt: &serde_json::Value,
        proofs: &crate::writer::DmRosterProofs,
    ) -> Result<()> {
        ensure!(
            proofs.checkpoint == self.checkpoint,
            "different proof checkpoint"
        );
        self.check_bound_attempt(
            native,
            policy,
            attempt["group"].as_str().context("missing conversation")?,
            attempt["id"].as_str().context("missing message")?,
            [&proofs.local, &proofs.peer],
            None,
            Some(attempt),
        )
    }

    fn check_bound_attempt(
        &self,
        native: &securemesh_crypto::api::NativeClient,
        policy: &crate::witness::Policy,
        group_id: &str,
        message_id: &str,
        proofs: [&[u8]; 2],
        expected: Option<[&str; 2]>,
        attempt: Option<&serde_json::Value>,
    ) -> Result<()> {
        native
            .with_queued_dispatch_snapshot(group_id, message_id, |db, snapshot| {
                Ok(self.check_bound_snapshot(
                    db, snapshot, policy, group_id, proofs, expected, attempt,
                ))
            })
            .map_err(anyhow::Error::msg)?
    }

    fn check_bound_snapshot(
        &self,
        db: &Connection,
        snapshot: &securemesh_crypto::api::QueuedDispatchSnapshot,
        policy: &crate::witness::Policy,
        group_id: &str,
        proofs: [&[u8]; 2],
        expected: Option<[&str; 2]>,
        attempt: Option<&serde_json::Value>,
    ) -> Result<()> {
        let device: String =
            db.query_row("SELECT value FROM app_meta WHERE key='identity'", [], |r| {
                r.get(0)
            })?;
        // Return the verdict after commit to retain the observed clock floor.
        Store::check_while_fresh(
            db,
            &device,
            &self.vrf_key,
            policy,
            crate::witness::unix_time_seconds,
            || {
                let (local, peer): (String, String) = db
                    .query_row(
                        "SELECT local,peer FROM kt_dm_accounts
                         WHERE owner=? AND vrf=? AND chat=? AND EXISTS (
                           SELECT 1 FROM app_meta WHERE key='local_profile'
                           AND json_extract(value,'$.userId')=kt_dm_accounts.local
                           AND json_extract(value,'$.deviceId')=kt_dm_accounts.owner)",
                        params![device, self.vrf_key, group_id],
                        |r| Ok((r.get(0)?, r.get(1)?)),
                    )
                    .context("missing matching conversation account binding")?;
                if let Some(accounts) = expected {
                    ensure!(
                        accounts == [local.as_str(), peer.as_str()],
                        "conversation account mismatch"
                    );
                }
                if let Some(wire) = attempt {
                    let queued: serde_json::Value = serde_json::from_str(&snapshot.envelope)?;
                    ensure!(wire == &queued, "outdated transport attempt");
                }
                self.match_dm_members(
                    db,
                    snapshot,
                    &device,
                    (&local, proofs[0]),
                    (&peer, proofs[1]),
                )
            },
        )
    }

    fn match_dm_members(
        &self,
        db: &Connection,
        snapshot: &securemesh_crypto::api::QueuedDispatchSnapshot,
        device: &str,
        local: (&str, &[u8]),
        peer: (&str, &[u8]),
    ) -> Result<()> {
        let local_account = canonical_id(local.0)?;
        let peer_account = canonical_id(peer.0)?;
        ensure!(
            local_account != peer_account,
            "distinct DM accounts required"
        );
        let owner = canonical_id(device)?;
        ensure!(
            Store::checkpoint_on(db, device, &self.vrf_key)? == self.checkpoint,
            "stale directory checkpoint"
        );
        let local_roster = Store::roster_at(db, device, self, local_account, local.1)?;
        let peer_roster = Store::roster_at(db, device, self, peer_account, peer.1)?;
        ensure!(
            local_roster.active_devices().any(|(id, _)| id == owner),
            "local device absent from roster"
        );
        ensure!(
            peer_roster.active_device_count() > 0,
            "peer has no active devices"
        );
        let mut expected = BTreeMap::new();
        let mut keys = BTreeSet::new();
        for (id, key) in local_roster
            .active_devices()
            .chain(peer_roster.active_devices())
        {
            ensure!(
                expected.insert(id, *key).is_none() && keys.insert(*key),
                "ambiguous device ownership"
            );
        }
        for member in &snapshot.members {
            let id = canonical_id(&member.device_id)?;
            ensure!(
                expected
                    .remove(&id)
                    .is_some_and(|key| key.as_slice() == member.signing_key),
                "MLS device differs from approved rosters"
            );
        }
        ensure!(expected.is_empty(), "MLS group is missing approved devices");
        Ok(())
    }
}
