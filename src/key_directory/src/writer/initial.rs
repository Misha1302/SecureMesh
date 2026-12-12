//! One initial account root, roster and device record committed with the AKD receipt.
use super::*;
use crate::contact::canonical_id;
use crate::initial_publication::{
    checked_updates, validate_initial_for_snapshot, InitialAccountSnapshot,
    InitialRosterPublication,
};
#[derive(Clone, Debug, Eq, PartialEq)]
pub struct InitialPublicationReceipt {
    pub account: String,
    pub operation: String,
    pub request_hash: [u8; 32],
    pub prior: Checkpoint,
    pub published: Checkpoint,
}
fn schema(db: &Connection) -> Result<()> {
    db.execute_batch("CREATE TABLE IF NOT EXISTS akd_initial_root(
      account BLOB PRIMARY KEY CHECK(length(account)=16),root BLOB NOT NULL CHECK(length(root)=32),
      operation BLOB NOT NULL UNIQUE CHECK(length(operation)=16),canonical BLOB NOT NULL CHECK(length(canonical)<=32768),
      prior_epoch INTEGER NOT NULL,prior_root BLOB NOT NULL CHECK(length(prior_root)=32),
      epoch INTEGER NOT NULL,checkpoint BLOB NOT NULL CHECK(length(checkpoint)=32)) STRICT;
      CREATE TABLE IF NOT EXISTS akd_initial_label(label BLOB PRIMARY KEY,account BLOB NOT NULL CHECK(length(account)=16)) STRICT;")?;
    Ok(())
}
pub(super) fn reject_managed_updates(
    db: &Connection,
    updates: &[(AkdLabel, AkdValue)],
) -> Result<()> {
    let exists:bool=db.query_row("SELECT EXISTS(SELECT 1 FROM sqlite_master WHERE name='akd_initial_label' AND type='table')",[],|r|r.get(0))?;
    if exists {
        for (label, _) in updates {
            let managed: bool = db.query_row(
                "SELECT EXISTS(SELECT 1 FROM akd_initial_label WHERE label=?)",
                [&label.0],
                |r| r.get(0),
            )?;
            ensure!(
                !managed,
                "registered directory labels require typed roster evolution"
            );
        }
    }
    Ok(())
}
fn load_receipt(
    db: &Connection,
    prior: Checkpoint,
    p: &InitialRosterPublication,
) -> Result<Option<InitialPublicationReceipt>> {
    let exists: bool = db.query_row(
        "SELECT EXISTS(SELECT 1 FROM sqlite_master WHERE name='akd_initial_root' AND type='table')",
        [],
        |r| r.get(0),
    )?;
    if !exists {
        return Ok(None);
    }
    let operation = *canonical_id(&p.operation)?.as_bytes();
    let account = *canonical_id(&p.account)?.as_bytes();
    let updates = checked_updates(p)?;
    let canonical = serde_json::to_vec(p)?;
    let request_hash = Sha256::digest(&canonical).into();
    let existing:Option<(Vec<u8>,[u8;16],Vec<u8>,i64,[u8;32],i64,[u8;32])>=db.query_row("SELECT root,operation,canonical,prior_epoch,prior_root,epoch,checkpoint FROM akd_initial_root WHERE account=?",[account],|r|Ok((r.get(0)?,r.get(1)?,r.get(2)?,r.get(3)?,r.get(4)?,r.get(5)?,r.get(6)?))).optional()?;
    if let Some((root, op, wire, old_epoch, old_root, epoch, root_hash)) = existing {
        ensure!(
            root == p.root
                && op == operation
                && wire == canonical
                && checkpoint(old_epoch, old_root)? == prior,
            "immutable initial publication changed"
        );
        let expected_hash: [u8; 32] = Sha256::digest(serde_json::to_vec(&updates)?).into();
        let receipt: (i64, [u8; 32], [u8; 32], i64, [u8; 32]) = db.query_row(
            "SELECT prior_epoch,prior_root,batch_hash,epoch,root FROM akd_publication WHERE id=?",
            [operation],
            |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?, r.get(3)?, r.get(4)?)),
        )?;
        ensure!(
            checkpoint(receipt.0, receipt.1)? == prior
                && receipt.2 == expected_hash
                && receipt.3 == epoch
                && receipt.4 == root_hash,
            "initial publication receipt inconsistent"
        );
        return Ok(Some(InitialPublicationReceipt {
            account: p.account.clone(),
            operation: p.operation.clone(),
            request_hash,
            prior,
            published: checkpoint(epoch, root_hash)?,
        }));
    }
    Ok(None)
}
impl<V: VRFKeyStorage> Writer<V> {
    /// Side-effect-free crash reconciliation. None must never be treated as
    /// permission to publish after the caller's device-generation fence drifted.
    pub async fn historical_initial_receipt(
        &self,
        prior: Checkpoint,
        p: &InitialRosterPublication,
    ) -> Result<Option<InitialPublicationReceipt>> {
        checked_updates(p)?;
        let session = self.session(false)?;
        let (tree, _) = self.checked(&session).await?;
        ensure!(
            *tree.get_public_key().await?.as_bytes() == p.directory_vrf,
            "wrong publication directory"
        );
        let result = load_receipt(&*session.0.connection()?, prior, p);
        result
    }

    /// A historical publication receipt, never PG generation/currentness, owner
    /// authentication, an independent root pin, or a fresh witnessed checkpoint.
    pub async fn publish_initial_roster(
        &self,
        prior: Checkpoint,
        p: &InitialRosterPublication,
        snapshot: &InitialAccountSnapshot,
    ) -> Result<InitialPublicationReceipt> {
        validate_initial_for_snapshot(p, snapshot)?;
        self.publish_initial_with(prior, p, |_| Ok(())).await
    }
    async fn publish_initial_with(
        &self,
        prior: Checkpoint,
        p: &InitialRosterPublication,
        checkpoint_hook: impl Fn(bool) -> Result<()>,
    ) -> Result<InitialPublicationReceipt> {
        let updates = checked_updates(p)?;
        let operation = *canonical_id(&p.operation)?.as_bytes();
        let account = *canonical_id(&p.account)?.as_bytes();
        let canonical = serde_json::to_vec(p)?;
        ensure!(canonical.len() <= 32768, "oversized initial publication");
        let request_hash = Sha256::digest(&canonical).into();
        let session = self.session(true)?;
        let (tree, current) = self.checked(&session).await?;
        ensure!(
            *tree.get_public_key().await?.as_bytes() == p.directory_vrf,
            "wrong publication directory"
        );
        {
            let db = session.0.connection()?;
            schema(&db)?;
            if let Some(receipt) = load_receipt(&db, prior, p)? {
                return Ok(receipt);
            }
            let used: bool = db.query_row(
                "SELECT EXISTS(SELECT 1 FROM akd_publication WHERE id=?)",
                [operation],
                |r| r.get(0),
            )?;
            ensure!(!used, "publication operation already used");
            for (label, _) in &updates {
                let exists: bool = db.query_row(
                    "SELECT EXISTS(SELECT 1 FROM akd_record WHERE label=?)",
                    [&label.0],
                    |r| r.get(0),
                )?;
                ensure!(!exists, "initial publication label already exists");
            }
        }
        let result = self
            .publish_in_session(&session, &tree, current, operation, prior, updates.clone())
            .await?;
        {
            let db = session.0.connection()?;
            db.execute(
                "INSERT INTO akd_initial_root VALUES(?,?,?,?,?,?,?,?)",
                params![
                    account,
                    p.root,
                    operation,
                    canonical,
                    i64::try_from(prior.epoch)?,
                    prior.root,
                    i64::try_from(result.epoch)?,
                    result.root
                ],
            )?;
            for (label, _) in updates {
                db.execute(
                    "INSERT INTO akd_initial_label VALUES(?,?)",
                    params![label.0, account],
                )?;
            }
            checkpoint_hook(false)?;
            db.execute_batch("COMMIT")?;
        }
        checkpoint_hook(true)?;
        Ok(InitialPublicationReceipt {
            account: p.account.clone(),
            operation: p.operation.clone(),
            request_hash,
            prior,
            published: result,
        })
    }
}

#[cfg(test)]
mod tests;
