//! Explicit owner action; no new root, independent pin, publication or dispatch is implied.
use super::Store;
use crate::initial_publication::{checked_updates, InitialRosterPublication};
use anyhow::{ensure, Result};
use rusqlite::{Transaction, TransactionBehavior};
impl Store {
    pub fn prepare_initial_directory_publication(
        &self,
        operation: &str,
    ) -> Result<InitialRosterPublication> {
        // Saving a candidate alone has no authority. The intent/endorsement and
        // immutable operation binding are committed together below.
        let candidate = self.initial_local_root_roster()?;
        let tx = Transaction::new_unchecked(&self.db, TransactionBehavior::Immediate)?;
        let account = super::root_authority::binding(&tx, &self.owner)?;
        let root = super::root_authority::load(&tx, &account, &self.owner, &self.vrf_key)?;
        let publication =
            securemesh_crypto::api::initial_publication_in_transaction(&tx, operation)?;
        ensure!(
            publication.root == root.verifying_key().to_bytes()
                && publication.signed_roster == candidate,
            "initial publication differs from actual local root"
        );
        checked_updates(&publication)?;
        tx.commit()?;
        Ok(publication)
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use base64::{engine::general_purpose::STANDARD as B64, Engine};
    use securemesh_crypto::api::NativeClient;
    use serde_json::{json, Value};
    fn command(native: &NativeClient, value: Value) -> Result<Value> {
        Ok(serde_json::from_str(
            &native
                .execute(value.to_string())
                .map_err(anyhow::Error::msg)?,
        )?)
    }
    #[tokio::test]
    async fn actual_owner_intent_is_atomic_immutable_and_not_generic_signing() -> Result<()> {
        let temp = tempfile::tempdir()?;
        let path = temp.path().join("profile");
        let password = "synthetic initial native intent password";
        let owner = "00000000-0000-4000-8000-000000000201";
        let account = "00000000-0000-4000-8000-000000000101";
        let operation = "00000000-0000-4000-8000-000000000301";
        let native = NativeClient::open(path.to_string_lossy().into(), password.into())
            .map_err(anyhow::Error::msg)?;
        command(&native, json!({"op":"init","identity":owner}))?;
        command(
            &native,
            json!({"op":"profile_put","profile":{"userId":account,"deviceId":owner,"trustState":"DEVICE_TRUSTED"}}),
        )?;
        use akd::{
            ecvrf::{HardCodedAkdVRF, VRFKeyStorage},
            AkdLabel, AkdValue,
        };
        let writer =
            crate::writer::Writer::create(&temp.path().join("writer"), password, HardCodedAkdVRF)
                .await?;
        let vrf = *HardCodedAkdVRF
            .get_vrf_public_key()
            .await
            .map_err(|_| anyhow::anyhow!("fixture VRF unavailable"))?
            .as_bytes();
        let genesis = writer.checkpoint().await?;
        let prior = writer
            .publish(
                [81; 16],
                genesis,
                vec![(AkdLabel::from("fixture-bootstrap"), AkdValue(vec![1]))],
            )
            .await?;
        let store = Store::provision(&path, password, owner, vrf, prior)?;
        assert!(store
            .prepare_initial_directory_publication(operation)
            .is_err());
        assert_eq!(store.local_root_public()?, None);
        let root = store.create_local_root_authority()?;
        store.db.execute_batch("CREATE TABLE kt_initial_publication_intent(slot INTEGER PRIMARY KEY CHECK(slot=1),artifact TEXT NOT NULL) STRICT; CREATE TRIGGER initial_intent_failure BEFORE INSERT ON kt_initial_publication_intent BEGIN SELECT RAISE(ABORT,'injected initial intent storage failure'); END;")?;
        assert!(store
            .prepare_initial_directory_publication(operation)
            .is_err());
        assert_eq!(
            store.db.query_row(
                "SELECT count(*) FROM kt_initial_publication_intent",
                [],
                |r| r.get::<_, i64>(0)
            )?,
            0
        );
        store
            .db
            .execute_batch("DROP TRIGGER initial_intent_failure")?;
        let p = store.prepare_initial_directory_publication(operation)?;
        assert_eq!(p.root, root);
        checked_updates(&p)?;
        let actual = command(&native, json!({"op":"identity"}))?;
        let actual_key: [u8; 32] = B64
            .decode(actual["public_key"].as_str().unwrap())?
            .try_into()
            .unwrap();
        let snapshot = crate::initial_publication::InitialAccountSnapshot {
            account: account.into(),
            active_devices: vec![(owner.into(), actual_key)],
        };
        let receipt = writer.publish_initial_roster(prior, &p, &snapshot).await?;
        let mut reader = crate::Client::from_pin(vrf, prior);
        reader
            .advance(
                receipt.published,
                &writer
                    .consistency(prior.epoch, receipt.published.epoch)
                    .await?,
            )
            .await?;
        for (label, value) in checked_updates(&p)? {
            assert_eq!(
                reader
                    .lookup(label.clone(), &writer.lookup(label).await?.1)?
                    .value,
                value
            );
        }

        assert_eq!(store.prepare_initial_directory_publication(operation)?, p);
        assert!(store
            .prepare_initial_directory_publication("00000000-0000-4000-8000-000000000302")
            .is_err());
        assert!(command(&native,json!({"op":"sign","payload":B64.encode(securemesh_crypto::api::initial_publication_statement(&p)?)})).is_err());
        // A bearer-only adversary cannot replace this endorsement with another
        // device's signature over the same root candidate.
        let mut wrong = p.clone();
        wrong.endorsement[0] ^= 1;
        assert!(checked_updates(&wrong).is_err());
        drop(store);
        let reopened = Store::open(&path, password, owner, vrf)?;
        assert_eq!(
            reopened.prepare_initial_directory_publication(operation)?,
            p
        );
        // Quarantining the actual self pin must block even an exact cached retry.
        reopened
            .db
            .execute("DELETE FROM pins WHERE identity=?", [owner])?;
        assert!(reopened
            .prepare_initial_directory_publication(operation)
            .is_err());
        Ok(())
    }
}
