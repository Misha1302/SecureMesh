//! Component-only founding admission. Local reservation IDs are NOT server grants.
use super::{GroupRosterProof, Store};
use crate::{contact::DeviceAddress, group_invitation::FoundingInvitation, witness::Policy};
use anyhow::{ensure, Result};
use rusqlite::{params, Transaction, TransactionBehavior};
use securemesh_crypto::api::{self, FoundingContext, FoundingMember};
pub use securemesh_crypto::api::{
    FoundingActivation, FoundingPackage, FoundingPrepared, FoundingReceipt,
};

pub struct FoundingPackageEvidence {
    pub account: String,
    pub package: FoundingPackage,
    pub proof: Vec<u8>,
}
impl Store {
    fn live_founding_on(
        &self,
        tx: &Transaction<'_>,
        group: &str,
        policy: &Policy,
        proofs: &[GroupRosterProof],
    ) -> Result<(FoundingInvitation, FoundingContext)> {
        crate::contact::canonical_id(group)?;
        let (raw, accepted, digest): (Vec<u8>,Vec<u8>,Vec<u8>) = tx.query_row("SELECT transcript,acceptances,digest FROM kt_group_foundation WHERE owner=? AND vrf=? AND chat=?", params![self.owner,self.vrf_key,group],|r| Ok((r.get(0)?,r.get(1)?,r.get(2)?)))?;
        let parsed = FoundingInvitation::parse(&raw)?;
        ensure!(
            parsed.group.to_string() == group && parsed.digest().as_slice() == digest,
            "saved founding binding differs"
        );
        let count = parsed.audience.len();
        ensure!(
            !accepted.is_empty() && accepted.len() % count == 0 && accepted.len() / count <= 256,
            "invalid saved acceptances"
        );
        let acceptances: Vec<_> = accepted
            .chunks_exact(accepted.len() / count)
            .map(|p| p.to_vec())
            .collect();
        let (invite, local) = self.check_founding_on(tx, &raw, &acceptances, policy, proofs)?;
        let accounts: String = tx.query_row(
            "SELECT accounts FROM kt_group_accounts WHERE owner=? AND vrf=? AND chat=? AND local=?",
            params![self.owner, self.vrf_key, group, local.to_string()],
            |r| r.get(0),
        )?;
        let expected: std::collections::BTreeSet<_> = invite
            .audience
            .iter()
            .map(|a| a.account.to_string())
            .collect();
        ensure!(
            serde_json::from_str::<std::collections::BTreeSet<String>>(&accounts)? == expected,
            "saved account consent differs"
        );
        let mut members: Vec<_> = invite
            .audience
            .iter()
            .flat_map(|a| {
                a.devices.iter().map(|(id, key)| FoundingMember {
                    device: id.to_string(),
                    key: *key,
                })
            })
            .collect();
        members.sort_by(|a, b| a.device.cmp(&b.device));
        let context = FoundingContext {
            group: group.into(),
            invitation: invite.invitation.to_string(),
            digest: invite.digest(),
            creator: invite.inviter_device.to_string(),
            expires: invite.expires,
            members,
        };
        Ok((invite, context))
    }
    fn founding_operation<T>(
        &self,
        group: &str,
        policy: &Policy,
        proofs: &[GroupRosterProof],
        action: impl FnOnce(&Transaction<'_>, &FoundingInvitation, &FoundingContext) -> Result<T>,
    ) -> Result<T> {
        let tx = Transaction::new_unchecked(&self.db, TransactionBehavior::Immediate)?;
        let live = self.live_founding_on(&tx, group, policy, proofs);
        let (invite, context) = match live {
            Ok(value) => value,
            Err(error) => {
                tx.commit()?;
                return Err(error);
            }
        };
        tx.execute_batch("SAVEPOINT founding_admission")?;
        let result = action(&tx, &invite, &context);
        if result.is_err() {
            tx.execute_batch("ROLLBACK TO founding_admission")?;
        }
        tx.execute_batch("RELEASE founding_admission")?;
        tx.commit()?;
        result
    }
    /// A locally reserved one-use KeyPackage; no server authorization is asserted.
    pub fn offer_founding_group(
        &self,
        group: &str,
        lease: &str,
        policy: &Policy,
        proofs: &[GroupRosterProof],
    ) -> Result<FoundingPackage> {
        self.founding_operation(group, policy, proofs, |tx, _, context| {
            api::offer_founding_in_transaction(tx, context, lease)
        })
    }
    /// One actual batch Add produces epoch 1. No transport authority is granted.
    pub fn prepare_founding_group(
        &self,
        group: &str,
        policy: &Policy,
        proofs: &[GroupRosterProof],
        packages: &[FoundingPackageEvidence],
    ) -> Result<FoundingPrepared> {
        ensure!(
            packages.len() <= 63
                && packages
                    .iter()
                    .map(|p| p.proof.len())
                    .chain(proofs.iter().map(|p| p.proof.len()))
                    .try_fold(0usize, usize::checked_add)
                    .is_some_and(|n| n <= crate::MAX_PROOF_BYTES),
            "oversized founding evidence"
        );
        self.founding_operation(group, policy, proofs, |tx, invite, context| {
            for evidence in packages {
                let address =
                    DeviceAddress::parse(&evidence.account, &evidence.package.binding.device)?;
                let audience = invite
                    .audience
                    .iter()
                    .find(|a| a.account.to_string() == evidence.account)
                    .ok_or_else(|| anyhow::anyhow!("unknown package account"))?;
                let member = audience
                    .devices
                    .iter()
                    .find(|d| d.0.to_string() == evidence.package.binding.device)
                    .ok_or_else(|| anyhow::anyhow!("wrong package account/device"))?;
                let (head, key) = self.lookup_device_signing_key(&address, &evidence.proof)?;
                ensure!(
                    head == invite.checkpoint && key.to_bytes() == member.1,
                    "package proof differs from founding roster"
                );
            }
            let mut raw: Vec<_> = packages.iter().map(|p| p.package.clone()).collect();
            raw.sort_by(|a, b| a.binding.device.cmp(&b.binding.device));
            let prepared = api::prepare_founding_in_transaction(tx, context, &raw)?;
            api::founding_receipt_in_transaction(tx, context, &prepared)?;
            Ok(prepared)
        })
    }
    /// Current consent/proofs are rechecked on every call, including exact retries.
    pub fn join_founding_group(
        &self,
        group: &str,
        policy: &Policy,
        proofs: &[GroupRosterProof],
        prepared: &FoundingPrepared,
    ) -> Result<()> {
        self.join_founding_group_with_receipt(group, policy, proofs, prepared)
            .map(|_| ())
    }
    pub fn join_founding_group_with_receipt(
        &self,
        group: &str,
        policy: &Policy,
        proofs: &[GroupRosterProof],
        prepared: &FoundingPrepared,
    ) -> Result<FoundingReceipt> {
        self.founding_operation(group, policy, proofs, |tx, _, context| {
            api::join_founding_in_transaction(tx, context, prepared)?;
            api::founding_receipt_in_transaction(tx, context, prepared)
        })
    }
    pub fn founding_join_receipt(
        &self,
        group: &str,
        policy: &Policy,
        proofs: &[GroupRosterProof],
        prepared: &FoundingPrepared,
    ) -> Result<FoundingReceipt> {
        self.founding_operation(group, policy, proofs, |tx, _, context| {
            api::founding_receipt_in_transaction(tx, context, prepared)
        })
    }
}
