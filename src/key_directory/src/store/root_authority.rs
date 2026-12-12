//! Explicit local account authority. Bootstrap never creates a trust pin or transport grant.
use super::{GroupRosterProof, Store};
use crate::{
    contact::canonical_id,
    group_invitation::FoundingInvitation,
    roster::{Device, Roster},
    witness::Policy,
};
use anyhow::{ensure, Context, Result};
use ed25519_dalek::SigningKey;
use rusqlite::{params, OptionalExtension, Transaction, TransactionBehavior};
use zeroize::Zeroizing;

fn schema(tx: &Transaction<'_>) -> Result<()> {
    tx.execute_batch(
        "CREATE TABLE IF NOT EXISTS kt_local_root(
      slot INTEGER PRIMARY KEY CHECK(slot=1),account TEXT NOT NULL,owner TEXT NOT NULL,
      vrf BLOB NOT NULL CHECK(length(vrf)=32),secret BLOB NOT NULL CHECK(length(secret)=32),
      public BLOB NOT NULL CHECK(length(public)=32),initial_roster BLOB
    ) STRICT;
    CREATE TABLE IF NOT EXISTS kt_local_root_intents(
      invitation TEXT PRIMARY KEY,group_id TEXT NOT NULL UNIQUE,digest BLOB NOT NULL,
      kind TEXT NOT NULL,artifact BLOB NOT NULL
    ) STRICT;",
    )?;
    Ok(())
}
pub(super) fn binding(tx: &Transaction<'_>, owner: &str) -> Result<String> {
    securemesh_crypto::api::trusted_device_signing_public(tx, owner)?;
    let profile: String = tx.query_row(
        "SELECT value FROM app_meta WHERE key='local_profile'",
        [],
        |r| r.get(0),
    )?;
    let profile: serde_json::Value = serde_json::from_str(&profile)?;
    ensure!(
        profile["deviceId"].as_str() == Some(owner),
        "root profile device mismatch"
    );
    Ok(canonical_id(profile["userId"].as_str().context("missing root account")?)?.to_string())
}
fn pin(
    tx: &Transaction<'_>,
    account: &str,
    owner: &str,
    vrf: &[u8; 32],
) -> Result<Option<[u8; 32]>> {
    let exists: bool = tx.query_row("SELECT EXISTS(SELECT 1 FROM sqlite_master WHERE type='table' AND name='kt_account_roster')", [], |r|r.get(0))?;
    if !exists {
        return Ok(None);
    }
    Ok(tx
        .query_row(
            "SELECT root FROM kt_account_roster WHERE owner=? AND vrf=? AND account=?",
            params![owner, vrf, canonical_id(account)?.as_bytes()],
            |r| r.get(0),
        )
        .optional()?)
}
pub(super) fn load(
    tx: &Transaction<'_>,
    account: &str,
    owner: &str,
    vrf: &[u8; 32],
) -> Result<SigningKey> {
    let (saved_account, saved_owner, saved_vrf, seed, public): (
        String,
        String,
        Vec<u8>,
        Zeroizing<Vec<u8>>,
        [u8; 32],
    ) = tx.query_row(
        "SELECT account,owner,vrf,secret,public FROM kt_local_root WHERE slot=1",
        [],
        |r| {
            Ok((
                r.get(0)?,
                r.get(1)?,
                r.get(2)?,
                Zeroizing::new(r.get(3)?),
                r.get(4)?,
            ))
        },
    )?;
    ensure!(
        saved_account == account && saved_owner == owner && saved_vrf == vrf,
        "immutable root binding mismatch"
    );
    let seed: &[u8; 32] = seed
        .as_slice()
        .try_into()
        .map_err(|_| anyhow::anyhow!("invalid root secret length"))?;
    let key = SigningKey::from_bytes(seed);
    ensure!(
        key.verifying_key().to_bytes() == public,
        "root public mismatch"
    );
    if let Some(expected) = pin(tx, account, owner, vrf)? {
        ensure!(expected == public, "root differs from independent pin");
    }
    Ok(key)
}
impl Store {
    /// Call only for an explicit owner action. No pin, publication, rotation or import.
    pub fn create_local_root_authority(&self) -> Result<[u8; 32]> {
        self.create_root_with_entropy(|seed| {
            getrandom::fill(seed).map_err(|_| anyhow::anyhow!("root entropy unavailable"))
        })
    }
    fn create_root_with_entropy(
        &self,
        entropy: impl FnOnce(&mut [u8]) -> Result<()>,
    ) -> Result<[u8; 32]> {
        let tx = Transaction::new_unchecked(&self.db, TransactionBehavior::Immediate)?;
        let account = binding(&tx, &self.owner)?;
        schema(&tx)?;
        let exists: bool = tx.query_row("SELECT EXISTS(SELECT 1 FROM kt_local_root)", [], |r| {
            r.get(0)
        })?;
        let public = if exists {
            load(&tx, &account, &self.owner, &self.vrf_key)?
                .verifying_key()
                .to_bytes()
        } else {
            ensure!(
                pin(&tx, &account, &self.owner, &self.vrf_key)?.is_none(),
                "existing root pin requires existing local authority"
            );
            let mut seed = Zeroizing::new([0u8; 32]);
            entropy(seed.as_mut())?;
            let key = SigningKey::from_bytes(&seed);
            let public = key.verifying_key().to_bytes();
            tx.execute("INSERT INTO kt_local_root(slot,account,owner,vrf,secret,public) VALUES(1,?,?,?,?,?)",params![account,self.owner,self.vrf_key,seed.as_slice(),public])?;
            public
        };
        tx.commit()?;
        Ok(public)
    }
    /// Public status only; absent authority is never silently generated.
    pub fn local_root_public(&self) -> Result<Option<[u8; 32]>> {
        let tx = Transaction::new_unchecked(&self.db, TransactionBehavior::Immediate)?;
        let account = binding(&tx, &self.owner)?;
        let exists:bool=tx.query_row("SELECT EXISTS(SELECT 1 FROM sqlite_master WHERE type='table' AND name='kt_local_root')",[],|r|r.get(0))?;
        if !exists {
            return Ok(None);
        }
        let count: i64 = tx.query_row("SELECT count(*) FROM kt_local_root", [], |r| r.get(0))?;
        if count == 0 {
            return Ok(None);
        }
        Ok(Some(
            load(&tx, &account, &self.owner, &self.vrf_key)?
                .verifying_key()
                .to_bytes(),
        ))
    }
    /// Publication candidate only. Exactly the actual local device; no arbitrary roster input.
    pub fn initial_local_root_roster(&self) -> Result<Vec<u8>> {
        let tx = Transaction::new_unchecked(&self.db, TransactionBehavior::Immediate)?;
        let account = binding(&tx, &self.owner)?;
        let key = load(&tx, &account, &self.owner, &self.vrf_key)?;
        let public = securemesh_crypto::api::trusted_device_signing_public(&tx, &self.owner)?;
        let (_, candidate) = Roster::new(
            &account,
            1,
            [0; 32],
            vec![Device::new(&self.owner, public, false)?],
        )?
        .publication(&key)?;
        let saved: Option<Vec<u8>> = tx.query_row(
            "SELECT initial_roster FROM kt_local_root WHERE slot=1",
            [],
            |r| r.get(0),
        )?;
        if let Some(saved) = saved {
            ensure!(saved == candidate.0, "initial root roster changed");
        } else {
            tx.execute(
                "UPDATE kt_local_root SET initial_roster=? WHERE slot=1",
                params![candidate.0],
            )?;
        }
        tx.commit()?;
        Ok(candidate.0)
    }
    /// Explicit approval of the exact proposal; no arbitrary-message root signer exists.
    pub fn sign_local_founding_invitation(
        &self,
        invitation: &FoundingInvitation,
        policy: &Policy,
        proofs: &[GroupRosterProof],
    ) -> Result<Vec<u8>> {
        self.sign_root_founding(invitation, None, policy, proofs)
    }
    /// Explicit acceptance of a verified inviter-signed proposal by this account.
    pub fn sign_local_founding_acceptance(
        &self,
        signed: &[u8],
        policy: &Policy,
        proofs: &[GroupRosterProof],
    ) -> Result<Vec<u8>> {
        let invitation = FoundingInvitation::parse(signed)?;
        self.sign_root_founding(&invitation, Some(signed), policy, proofs)
    }
    fn sign_root_founding(
        &self,
        invitation: &FoundingInvitation,
        signed: Option<&[u8]>,
        policy: &Policy,
        proofs: &[GroupRosterProof],
    ) -> Result<Vec<u8>> {
        let tx = Transaction::new_unchecked(&self.db, TransactionBehavior::Immediate)?;
        let account = binding(&tx, &self.owner)?;
        let key = load(&tx, &account, &self.owner, &self.vrf_key)?;
        ensure!(
            pin(&tx, &account, &self.owner, &self.vrf_key)? == Some(key.verifying_key().to_bytes()),
            "independent self root pin required"
        );
        let proposal = if let Some(signed) = signed {
            signed.to_vec()
        } else {
            ensure!(
                invitation.inviter_account == canonical_id(&account)?
                    && invitation.inviter_device == canonical_id(&self.owner)?,
                "wrong local inviter"
            );
            invitation.sign(&key)
        };
        if let Err(error) = self.check_founding_proposal_on(&tx, &proposal, None, policy, proofs) {
            // Preserve observed clock rollback/quarantine even when signing is denied.
            tx.commit()?;
            return Err(error);
        }
        let (kind, artifact) = if signed.is_some() {
            ("acceptance", invitation.acceptance(&account, &key)?)
        } else {
            ("invitation", proposal)
        };
        let id = invitation.invitation.to_string();
        let digest = invitation.digest();
        // Inviter also accepts its own proposal. Separate typed artifacts share immutable intent.
        tx.execute_batch("SAVEPOINT root_intent")?;
        let saved = (|| -> Result<()> {
            let known: bool = tx.query_row(
                "SELECT EXISTS(SELECT 1 FROM kt_local_root_intents WHERE invitation=?)",
                [&id],
                |r| r.get(0),
            )?;
            let count: i64 =
                tx.query_row("SELECT count(*) FROM kt_local_root_intents", [], |r| {
                    r.get(0)
                })?;
            ensure!(known || count < 64, "local root intent limit reached");
            // No silent expiry or nonce reuse. Explicit reviewed cleanup is future work.

            tx.execute_batch("CREATE TABLE IF NOT EXISTS kt_local_root_signatures(invitation TEXT NOT NULL,kind TEXT NOT NULL,artifact BLOB NOT NULL,PRIMARY KEY(invitation,kind)) STRICT;")?;
            let changed=tx.execute("INSERT INTO kt_local_root_intents VALUES(?1,?2,?3,?4,?5) ON CONFLICT(invitation) DO UPDATE SET digest=excluded.digest WHERE group_id=excluded.group_id AND digest=excluded.digest",params![id,invitation.group.to_string(),digest,kind,artifact])?;
            ensure!(changed == 1, "immutable root founding intent changed");
            let changed=tx.execute("INSERT INTO kt_local_root_signatures VALUES(?1,?2,?3) ON CONFLICT(invitation,kind) DO UPDATE SET artifact=excluded.artifact WHERE artifact=excluded.artifact",params![id,kind,artifact])?;
            ensure!(changed == 1, "root signed artifact changed");
            Ok(())
        })();
        if saved.is_err() {
            tx.execute_batch("ROLLBACK TO root_intent")?;
        }
        tx.execute_batch("RELEASE root_intent")?;
        tx.commit()?;
        saved?;
        Ok(artifact)
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[tokio::test]
    async fn entropy_and_storage_failures_do_not_leave_authority() -> Result<()> {
        use akd::{
            ecvrf::HardCodedAkdVRF,
            storage::{memory::AsyncInMemoryDatabase, StorageManager},
            AzksParallelismConfig, Directory, WhatsAppV1Configuration,
        };
        let temp = tempfile::tempdir()?;
        let path = temp.path().join("profile");
        let password = "root rollback component password";
        let owner = "00000000-0000-4000-8000-000000000001";
        let account = "00000000-0000-4000-8000-000000000100";
        let native = securemesh_crypto::api::NativeClient::open(
            path.to_string_lossy().into(),
            password.into(),
        )
        .map_err(anyhow::Error::msg)?;
        native
            .execute(serde_json::json!({"op":"init","identity":owner}).to_string())
            .map_err(anyhow::Error::msg)?;
        native.execute(serde_json::json!({"op":"profile_put","profile":{"userId":account,"deviceId":owner,"trustState":"DEVICE_TRUSTED"}}).to_string()).map_err(anyhow::Error::msg)?;
        let tree = Directory::<WhatsAppV1Configuration, _, _>::new(
            StorageManager::new_no_cache(AsyncInMemoryDatabase::new()),
            HardCodedAkdVRF,
            AzksParallelismConfig::disabled(),
        )
        .await?;
        let vrf = *tree.get_public_key().await?.as_bytes();
        let store = Store::provision(
            &path,
            password,
            owner,
            vrf,
            crate::Checkpoint {
                epoch: 1,
                root: [7; 32],
            },
        )?;
        assert!(store
            .create_root_with_entropy(|_| anyhow::bail!("injected entropy failure"))
            .is_err());
        assert_eq!(store.local_root_public()?, None);
        let tx = Transaction::new_unchecked(&store.db, TransactionBehavior::Immediate)?;
        schema(&tx)?;
        tx.execute_batch("CREATE TRIGGER reject_root BEFORE INSERT ON kt_local_root BEGIN SELECT RAISE(ABORT,'injected storage failure'); END;")?;
        tx.commit()?;
        assert!(store.create_local_root_authority().is_err());
        let count: i64 = store
            .db
            .query_row("SELECT count(*) FROM kt_local_root", [], |r| r.get(0))?;
        assert_eq!(count, 0);
        store.db.execute_batch("DROP TRIGGER reject_root")?;
        let root = store.create_local_root_authority()?;
        // Retry never consults entropy and cannot rotate authority.
        assert_eq!(
            store.create_root_with_entropy(|_| anyhow::bail!("must not call entropy"))?,
            root
        );
        Ok(())
    }
}
