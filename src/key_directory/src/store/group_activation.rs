//! Complete epoch-one text gate. No existing two-account handoff is broadened.
use super::{FoundingActivation, GroupRosterProof, Store};
use crate::{contact::canonical_id, witness::Policy, Client};
use anyhow::{ensure, Context, Result};
use rusqlite::{params, Transaction, TransactionBehavior};
use securemesh_crypto::api;
use serde_json::Value;

impl Store {
    pub fn accept_founding_activation(
        &self,
        activation: &FoundingActivation,
        policy: &Policy,
        proofs: &[GroupRosterProof],
    ) -> Result<()> {
        Self::accept_founding_activation_on(
            &self.db,
            &self.owner,
            self.vrf_key,
            activation,
            policy,
            proofs,
        )
    }

    /// Adoption through the exact unlocked native handle. No password or path
    /// is exported, and all evidence comes from this profile's current cache.
    pub fn attached_accept_founding_activation(
        token: &str,
        activation: &FoundingActivation,
    ) -> Result<()> {
        api::with_directory_profile(token, |db| {
            let (owner, vrf) = Self::enrolled_identity_on(db)?;
            let policy = Self::read_enrolled_policy(db, &owner, vrf)?;
            let proofs =
                Self::group_proofs_on(db, &owner, vrf, &activation.prepared.context.group)?;
            Self::accept_founding_activation_on(db, &owner, vrf, activation, &policy, &proofs)
        })
    }

    fn accept_founding_activation_on(
        db: &rusqlite::Connection,
        owner: &str,
        vrf: [u8; 32],
        activation: &FoundingActivation,
        policy: &Policy,
        proofs: &[GroupRosterProof],
    ) -> Result<()> {
        let encoded = serde_json::to_string(activation)?;
        ensure!(
            encoded.len() <= 512 * 1024,
            "oversized activation certificate"
        );
        let group = &activation.prepared.context.group;
        let tx = Transaction::new_unchecked(db, TransactionBehavior::Immediate)?;
        let members = api::local_founding_activation_members(&tx, activation)?;
        let head = Self::checkpoint_on(&tx, owner, &vrf)?;
        let client = Client::from_pin(vrf, head);
        let verdict = client.check_consented_group_members(&tx, &members, policy, group, proofs);
        if let Err(error) = verdict {
            tx.commit()?;
            return Err(error);
        }
        tx.execute_batch("SAVEPOINT activation_write")?;
        let persisted = (|| -> Result<()> {
            tx.execute_batch("CREATE TABLE IF NOT EXISTS kt_group_activation(owner TEXT NOT NULL,vrf BLOB NOT NULL,chat TEXT NOT NULL,certificate TEXT NOT NULL CHECK(length(certificate)<=524288),PRIMARY KEY(owner,vrf,chat)) STRICT;")?;
            let changed=tx.execute("INSERT INTO kt_group_activation VALUES(?1,?2,?3,?4) ON CONFLICT(owner,vrf,chat) DO UPDATE SET certificate=excluded.certificate WHERE certificate=excluded.certificate",
                params![owner,vrf,group,encoded])?;
            ensure!(changed == 1, "immutable activation certificate changed");
            Ok(())
        })();
        if persisted.is_err() {
            tx.execute_batch("ROLLBACK TO activation_write")?;
        }
        tx.execute_batch("RELEASE activation_write")?;
        tx.commit()?;
        persisted
    }

    fn group_proofs_on(
        db: &rusqlite::Connection,
        owner: &str,
        vrf: [u8; 32],
        group: &str,
    ) -> Result<Vec<GroupRosterProof>> {
        canonical_id(group)?;
        let encoded: String = db.query_row(
            "SELECT accounts FROM kt_group_accounts WHERE owner=? AND vrf=? AND chat=?",
            params![owner, vrf, group],
            |r| r.get(0),
        )?;
        let accounts: std::collections::BTreeSet<String> = serde_json::from_str(&encoded)?;
        ensure!(
            (3..=16).contains(&accounts.len()),
            "invalid group account set"
        );
        accounts.into_iter().map(|account| {
            let proof:Vec<u8>=db.query_row("SELECT p.proof FROM kt_roster_proof p JOIN kt_checkpoint c ON c.owner=p.owner AND c.vrf=p.vrf AND c.epoch=p.epoch AND c.root=p.root WHERE c.slot=1 AND p.owner=? AND p.vrf=? AND p.account=?",params![owner,vrf,account],|r|r.get(0))?;
            Ok(GroupRosterProof{account,proof})
        }).collect()
    }

    /// Exactly one synchronous ready-transport enqueue. No permission escapes
    /// the verified SQLCipher writer snapshot; never wait for an ACK here.
    pub fn handoff_queued_group(
        token: &str,
        attempt: &Value,
        write: impl FnOnce() -> Result<()>,
    ) -> Result<()> {
        api::with_directory_profile(token, |db| {
            let group = attempt["group"].as_str().context("missing conversation")?;
            let message = attempt["id"].as_str().context("missing message")?;
            let (owner, vrf) = Self::enrolled_identity_on(db)?;
            let policy = Self::read_enrolled_policy(db, &owner, vrf)?;
            for _ in 0..3 {
                let tx = Transaction::new_unchecked(db, TransactionBehavior::Immediate)?;
                let version: i64 = tx.pragma_query_value(None, "data_version", |r| r.get(0))?;
                api::require_trusted_handoff_owner(&tx, &owner)?;
                let snapshot = api::queued_dispatch_in_transaction(&tx, group, message)?;
                // MLS application kind 1 also carries attachments and mutations.
                // Only the immutable authored text payload from the same atomic
                // queue transaction is admitted by this initial group slice.
                let authored: String = tx.query_row(
                    "SELECT event FROM authored WHERE group_id=? AND id=?",
                    params![group, message],
                    |r| r.get(0),
                )?;
                let event: Value = serde_json::from_str(&authored)?;
                ensure!(
                    event["group"] == group
                        && event["id"] == message
                        && event["sender"] == owner
                        && event["text"].is_string()
                        && event.as_object().is_some_and(|o| o.keys().all(|k| matches!(
                            k.as_str(),
                            "group" | "id" | "sender" | "text" | "replyTo" | "localTimeMs"
                        ))),
                    "unsupported group application payload"
                );
                ensure!(
                    snapshot.current_epoch == 1
                        && snapshot.envelope_epoch == 1
                        && attempt["kind"] == 1
                        && serde_json::from_str::<Value>(&snapshot.envelope)? == *attempt,
                    "unsupported group control/epoch or changed queued envelope"
                );
                let raw:String=tx.query_row("SELECT certificate FROM kt_group_activation WHERE owner=? AND vrf=? AND chat=?",params![owner,vrf,group],|r|r.get(0))?;
                ensure!(raw.len() <= 512 * 1024, "oversized saved activation");
                let certificate: FoundingActivation = serde_json::from_str(&raw)?;
                ensure!(
                    certificate.prepared.context.group == group,
                    "activation group differs"
                );
                api::local_founding_activation_members(&tx, &certificate)?;
                let proofs = Self::group_proofs_on(&tx, &owner, vrf, group)?;
                let client = Client::from_pin(vrf, Self::checkpoint_on(&tx, &owner, &vrf)?);
                let verdict = client.check_consented_group_members(
                    &tx,
                    &snapshot.members,
                    &policy,
                    group,
                    &proofs,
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
                if current != version
                    || u64::try_from(floor)? != crate::witness::unix_time_seconds()?
                {
                    locked.commit()?;
                    continue;
                }
                let result = write();
                locked.commit()?;
                return result;
            }
            anyhow::bail!("directory clock changed during group handoff")
        })
    }
}
