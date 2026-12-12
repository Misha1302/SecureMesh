//! Group trust prerequisite only. This module neither establishes a group nor authorizes transport.
use super::Store;
use crate::{contact::canonical_id, Client};
use anyhow::{ensure, Context, Result};
use rusqlite::{params, Transaction, TransactionBehavior};
use std::collections::{BTreeMap, BTreeSet};

const MAX_ACCOUNTS: usize = 16;
const MAX_DEVICES: usize = 64;
const MAX_PROOF_BYTES: usize = 256 * 1024;

/// One real AKD account-roster lookup; accounts must exactly match saved consent.
pub struct GroupRosterProof {
    pub account: String,
    pub proof: Vec<u8>,
}

impl Store {
    /// Record explicit local consent to an immutable account set. Call only after
    /// presenting this exact set to the owner. Roots must already be independently
    /// pinned. This is not an invitation, role grant, or group establishment API.
    pub fn consent_group_accounts(&self, group: &str, accounts: &[&str]) -> Result<()> {
        canonical_id(group)?;
        ensure!(
            (3..=MAX_ACCOUNTS).contains(&accounts.len()),
            "unsupported account count"
        );
        let mut ids = BTreeSet::new();
        for account in accounts {
            ensure!(
                ids.insert(canonical_id(account)?.to_string()),
                "duplicate account consent"
            );
        }
        let tx = Transaction::new_unchecked(&self.db, TransactionBehavior::Immediate)?;
        securemesh_crypto::api::require_trusted_handoff_owner(&tx, &self.owner)?;
        let local: String = tx.query_row(
            "SELECT json_extract(value,'$.userId') FROM app_meta WHERE key='local_profile'",
            [],
            |r| r.get(0),
        )?;
        canonical_id(&local)?;
        ensure!(ids.contains(&local), "local account absent from consent");
        for id in &ids {
            let (_, accepted) =
                Self::pinned_roster_on(&tx, &self.owner, &self.vrf_key, canonical_id(id)?)?;
            ensure!(accepted.is_some(), "account roster has not been accepted");
        }
        let encoded = serde_json::to_string(&ids)?;
        tx.execute_batch(
            "CREATE TABLE IF NOT EXISTS kt_group_accounts(
            owner TEXT NOT NULL,vrf BLOB NOT NULL,chat TEXT NOT NULL,local TEXT NOT NULL,
            accounts TEXT NOT NULL,PRIMARY KEY(owner,vrf,chat)) STRICT;",
        )?;
        let changed = tx.execute(
            "INSERT INTO kt_group_accounts VALUES(?1,?2,?3,?4,?5)
            ON CONFLICT(owner,vrf,chat) DO UPDATE SET accounts=excluded.accounts
            WHERE local=excluded.local AND accounts=excluded.accounts",
            params![self.owner, self.vrf_key, group, local, encoded],
        )?;
        ensure!(changed == 1, "immutable group consent changed");
        tx.commit()?;
        Ok(())
    }
}

impl Client {
    /// Check an actual queued MLS snapshot against current witnessed AKD rosters
    /// and immutable local consent. Returns no dispatch token; group dispatch and
    /// establishment remain unsupported. A subsequent state change invalidates this check.
    pub fn check_consented_group_rosters(
        &self,
        native: &securemesh_crypto::api::NativeClient,
        policy: &crate::witness::Policy,
        group: &str,
        message: &str,
        proofs: &[GroupRosterProof],
    ) -> Result<()> {
        ensure!(
            (3..=MAX_ACCOUNTS).contains(&proofs.len()),
            "unsupported proof count"
        );
        ensure!(
            proofs
                .iter()
                .map(|p| p.proof.len())
                .try_fold(0usize, usize::checked_add)
                .is_some_and(|n| n <= MAX_PROOF_BYTES),
            "oversized group proof bundle"
        );
        native
            .with_queued_dispatch_snapshot(group, message, |db, snapshot| {
                Ok(
                    self.check_consented_group_members(
                        db,
                        &snapshot.members,
                        policy,
                        group,
                        proofs,
                    ),
                )
            })
            .map_err(anyhow::Error::msg)?
    }

    pub(super) fn check_consented_group_members(
        &self,
        db: &rusqlite::Connection,
        members: &[securemesh_crypto::api::DispatchMember],
        policy: &crate::witness::Policy,
        group: &str,
        proofs: &[GroupRosterProof],
    ) -> Result<()> {
        ensure!(
            (3..=MAX_ACCOUNTS).contains(&proofs.len()),
            "unsupported proof count"
        );
        ensure!(
            proofs
                .iter()
                .map(|p| p.proof.len())
                .try_fold(0usize, usize::checked_add)
                .is_some_and(|n| n <= MAX_PROOF_BYTES),
            "oversized group proof bundle"
        );
        let owner: String =
            db.query_row("SELECT value FROM app_meta WHERE key='identity'", [], |r| {
                r.get(0)
            })?;
        // Commit the observed clock floor even when the proof verdict rejects.
        Store::check_while_fresh(
            db,
            &owner,
            &self.vrf_key,
            policy,
            crate::witness::unix_time_seconds,
            || {
                ensure!(
                    Store::checkpoint_on(db, &owner, &self.vrf_key)? == self.checkpoint,
                    "stale directory checkpoint"
                );
                let (local, encoded): (String,String) = db.query_row(
                        "SELECT local,accounts FROM kt_group_accounts WHERE owner=? AND vrf=? AND chat=?
                        AND EXISTS(SELECT 1 FROM app_meta WHERE key='local_profile'
                        AND json_extract(value,'$.userId')=kt_group_accounts.local
                        AND json_extract(value,'$.deviceId')=kt_group_accounts.owner)",
                        params![owner,self.vrf_key,group], |r| Ok((r.get(0)?,r.get(1)?)))
                        .context("missing matching group consent")?;
                let raw: String = db.query_row(
                    "SELECT value FROM app_meta WHERE key='local_profile'",
                    [],
                    |r| r.get(0),
                )?;
                let profile: serde_json::Value = serde_json::from_str(&raw)?;
                let enrollment = match profile.get("requiresEnrollment") {
                    None | Some(serde_json::Value::Bool(false)) => true,
                    Some(serde_json::Value::Bool(true)) => profile["enrollmentVerified"] == true,
                    _ => false,
                };
                ensure!(
                    profile["trustState"] == "DEVICE_TRUSTED"
                        && enrollment
                        && profile
                            .get("securityProfile")
                            .is_none_or(|v| v == "standard"),
                    "trusted supported owner required"
                );
                let consent: BTreeSet<String> = serde_json::from_str(&encoded)?;
                ensure!(
                    (3..=MAX_ACCOUNTS).contains(&consent.len()),
                    "invalid stored consent"
                );
                let mut remaining = consent;
                let mut expected = BTreeMap::new();
                let mut keys = BTreeSet::new();
                let mut local_active = false;
                for evidence in proofs {
                    let account = canonical_id(&evidence.account)?;
                    ensure!(
                        remaining.remove(&evidence.account),
                        "unexpected or duplicate account proof"
                    );
                    let roster = Store::roster_at(db, &owner, self, account, &evidence.proof)?;
                    ensure!(
                        roster.active_device_count() > 0,
                        "account has no active devices"
                    );
                    for (id, key) in roster.active_devices() {
                        local_active |= evidence.account == local && id.to_string() == owner;
                        ensure!(
                            expected.insert(id, *key).is_none() && keys.insert(*key),
                            "ambiguous device ownership"
                        );
                        ensure!(expected.len() <= MAX_DEVICES, "too many group devices");
                    }
                }
                ensure!(remaining.is_empty(), "missing account proof");
                ensure!(local_active, "local device absent from roster");
                for member in members {
                    let id = canonical_id(&member.device_id)?;
                    ensure!(
                        expected
                            .remove(&id)
                            .is_some_and(|key| key.as_slice() == member.signing_key),
                        "MLS device differs from consented rosters"
                    );
                }
                ensure!(expected.is_empty(), "MLS group is missing approved devices");
                Ok(())
            },
        )
    }
}
