//! Durable explicit founding consent. Never establishes MLS or grants transport.
use super::{GroupRosterProof, Store};
use crate::{contact::canonical_id, group_invitation::FoundingInvitation, Client};
use anyhow::{ensure, Context, Result};
use rusqlite::{params, Transaction, TransactionBehavior};
use std::collections::{BTreeMap, BTreeSet};

impl Store {
    /// Explicit local consent after presenting the exact full invitation to the
    /// owner. Requires acceptance by every invited account root, not merely the
    /// inviter. Exact repeats remain subject to expiry, revocation and freshness.
    /// No local account-root secret is read or created here.
    pub fn consent_founding_group(
        &self,
        signed_invitation: &[u8],
        acceptances: &[Vec<u8>],
        policy: &crate::witness::Policy,
        proofs: &[GroupRosterProof],
    ) -> Result<()> {
        let tx = Transaction::new_unchecked(&self.db, TransactionBehavior::Immediate)?;
        let checked = self.check_founding_on(&tx, signed_invitation, acceptances, policy, proofs);
        let (invite, local) = match checked {
            Ok(value) => value,
            Err(error) => {
                tx.commit()?;
                return Err(error);
            }
        };
        tx.execute_batch("SAVEPOINT founding_consent")?;
        let saved = (|| -> Result<()> {
            tx.execute_batch(
                "CREATE TABLE IF NOT EXISTS kt_group_foundation(
                owner TEXT NOT NULL,vrf BLOB NOT NULL,chat TEXT NOT NULL,invitation TEXT NOT NULL,
                local TEXT NOT NULL,digest BLOB NOT NULL,transcript BLOB NOT NULL,acceptances BLOB NOT NULL,
                PRIMARY KEY(owner,vrf,chat),UNIQUE(owner,vrf,invitation)) STRICT;
                CREATE TABLE IF NOT EXISTS kt_group_accounts(
                owner TEXT NOT NULL,vrf BLOB NOT NULL,chat TEXT NOT NULL,local TEXT NOT NULL,
                accounts TEXT NOT NULL,PRIMARY KEY(owner,vrf,chat)) STRICT;",
            )?;
            let accounts: BTreeSet<_> = invite
                .audience
                .iter()
                .map(|a| a.account.to_string())
                .collect();
            let changed = tx.execute(
                "INSERT INTO kt_group_accounts VALUES(?1,?2,?3,?4,?5)
                ON CONFLICT(owner,vrf,chat) DO UPDATE SET accounts=excluded.accounts
                WHERE local=excluded.local AND accounts=excluded.accounts",
                params![
                    self.owner,
                    self.vrf_key,
                    invite.group.to_string(),
                    local.to_string(),
                    serde_json::to_string(&accounts)?
                ],
            )?;
            ensure!(changed == 1, "founding account consent changed");
            let changed=tx.execute("INSERT INTO kt_group_foundation VALUES(?1,?2,?3,?4,?5,?6,?7,?8)
                ON CONFLICT(owner,vrf,chat) DO UPDATE SET digest=excluded.digest
                WHERE invitation=excluded.invitation AND local=excluded.local AND digest=excluded.digest
                AND transcript=excluded.transcript AND acceptances=excluded.acceptances",params![self.owner,self.vrf_key,invite.group.to_string(),invite.invitation.to_string(),local.to_string(),invite.digest(),signed_invitation,acceptances.concat()])?;
            ensure!(changed == 1, "immutable founding transcript changed");
            Ok(())
        })();
        if saved.is_err() {
            tx.execute_batch("ROLLBACK TO founding_consent")?;
        }
        tx.execute_batch("RELEASE founding_consent")?;
        tx.commit()?;
        saved
    }
}

impl Store {
    pub(super) fn check_founding_on(
        &self,
        tx: &Transaction<'_>,
        signed_invitation: &[u8],
        acceptances: &[Vec<u8>],
        policy: &crate::witness::Policy,
        proofs: &[GroupRosterProof],
    ) -> Result<(FoundingInvitation, uuid::Uuid)> {
        self.check_founding_proposal_on(tx, signed_invitation, Some(acceptances), policy, proofs)
    }

    pub(super) fn check_founding_proposal_on(
        &self,
        tx: &Transaction<'_>,
        signed_invitation: &[u8],
        acceptances: Option<&[Vec<u8>]>,
        policy: &crate::witness::Policy,
        proofs: &[GroupRosterProof],
    ) -> Result<(FoundingInvitation, uuid::Uuid)> {
        let invite = FoundingInvitation::parse(signed_invitation)?;
        ensure!(
            acceptances.is_none_or(|a| a.len() == invite.audience.len())
                && proofs.len() == invite.audience.len(),
            "incomplete founding evidence"
        );
        ensure!(
            proofs
                .iter()
                .map(|p| p.proof.len())
                .try_fold(0usize, usize::checked_add)
                .is_some_and(|n| n <= crate::MAX_PROOF_BYTES),
            "oversized founding proofs"
        );
        ensure!(
            acceptances.is_none_or(|items| items.iter().all(|a| a.len() <= 256)),
            "oversized acceptance"
        );
        securemesh_crypto::api::require_trusted_handoff_owner(&tx, &self.owner)?;
        let local: String = tx.query_row(
            "SELECT json_extract(value,'$.userId') FROM app_meta WHERE key='local_profile'",
            [],
            |r| r.get(0),
        )?;
        let local = canonical_id(&local)?;
        let owner = canonical_id(&self.owner)?;
        let verdict = Self::check_while_fresh(
            &tx,
            &self.owner,
            &self.vrf_key,
            policy,
            crate::witness::unix_time_seconds,
            || {
                ensure!(
                    invite.vrf == self.vrf_key
                        && Self::checkpoint_on(&tx, &self.owner, &self.vrf_key)?
                            == invite.checkpoint,
                    "founding directory anchor mismatch"
                );
                let client = Client::from_pin(self.vrf_key, invite.checkpoint);
                let mut proof_map = BTreeMap::new();
                for proof in proofs {
                    ensure!(
                        proof_map
                            .insert(canonical_id(&proof.account)?, proof.proof.as_slice())
                            .is_none(),
                        "duplicate account proof"
                    );
                }
                let mut local_active = false;
                for (index, audience) in invite.audience.iter().enumerate() {
                    let proof = proof_map
                        .remove(&audience.account)
                        .context("missing invited account proof")?;
                    let roster =
                        Self::roster_at(&tx, &self.owner, &client, audience.account, proof)?;
                    let current: Vec<_> = roster
                        .active_devices()
                        .map(|(id, key)| (id, *key))
                        .collect();
                    ensure!(
                        current == audience.devices,
                        "founding audience differs from active roster"
                    );
                    if audience.account == local {
                        let actual =
                            securemesh_crypto::api::trusted_device_signing_public(tx, &self.owner)?;
                        local_active = current.iter().any(|d| d.0 == owner && d.1 == actual);
                    }
                    let (root, _) =
                        Self::pinned_roster_on(&tx, &self.owner, &self.vrf_key, audience.account)?;
                    if audience.account == invite.inviter_account {
                        invite.verify_signature(signed_invitation, &root)?;
                    }
                    if let Some(acceptances) = acceptances {
                        invite.verify_acceptance(&acceptances[index], audience.account, &root)?;
                    }
                }
                ensure!(
                    proof_map.is_empty() && local_active,
                    "wrong local founding account/device"
                );
                Ok(())
            },
        );
        verdict?;
        Self::check_founding_lifetime_on(
            tx,
            &self.owner,
            &self.vrf_key,
            policy,
            invite.issued,
            invite.expires,
            crate::witness::unix_time_seconds,
        )?;
        Ok((invite, local))
    }
    // Private clock seam for deterministic pause/rollback regression, never exposed by FFI.
    pub(super) fn check_founding_lifetime_on(
        tx: &Transaction<'_>,
        owner: &str,
        vrf: &[u8; 32],
        policy: &crate::witness::Policy,
        issued: u64,
        expires: u64,
        clock: impl FnOnce() -> Result<u64>,
    ) -> Result<()> {
        // A final sample can be later than check_while_fresh's end. Persist it
        // before any denial, and recheck freshness at that same observed time.
        Self::current_freshness_on(tx, owner, vrf, policy, clock()?)?;
        let floor: i64 = tx.query_row(
            "SELECT local_time FROM kt_checkpoint_clock WHERE owner=? AND vrf=?",
            params![owner, vrf],
            |r| r.get(0),
        )?;
        let now = u64::try_from(floor)?;
        ensure!(
            now >= issued && now <= expires,
            "founding invitation not currently valid"
        );
        Ok(())
    }
}
