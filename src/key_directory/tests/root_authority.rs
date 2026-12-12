//! Real SQLCipher custody and existing Ed25519/AKD formats, not production provisioning.
use akd::{
    ecvrf::HardCodedAkdVRF,
    storage::{memory::AsyncInMemoryDatabase, StorageManager},
    AkdLabel, AkdValue, AzksParallelismConfig, Directory, WhatsAppV1Configuration,
};
use anyhow::Result;
use base64::{engine::general_purpose::STANDARD as B64, Engine};
use ed25519_dalek::SigningKey;
use securemesh_crypto::api::NativeClient;
use securemesh_key_directory::{
    encode_consistency, encode_lookup,
    group_invitation::{Audience, FoundingInvitation, Role},
    roster::{Device, Roster},
    store::{GroupRosterProof, Store},
    witness::{Policy, Witness},
    Checkpoint,
};
use serde_json::json;
const PASSWORD: &str = "root authority test passphrase";
fn id(n: usize) -> String {
    format!("00000000-0000-4000-8000-{n:012}")
}
fn cmd(c: &NativeClient, v: serde_json::Value) -> Result<serde_json::Value> {
    Ok(serde_json::from_str(
        &c.execute(v.to_string()).map_err(anyhow::Error::msg)?,
    )?)
}
fn profile(c: &NativeClient, device: usize, account: usize) -> Result<()> {
    cmd(
        c,
        json!({"op":"profile_put","profile":{"userId":id(account),"deviceId":id(device),"trustState":"DEVICE_TRUSTED"}}),
    )?;
    Ok(())
}
#[tokio::test]
async fn local_root_bootstrap_reopen_exact_signing_and_fail_closed() -> Result<()> {
    let temp = tempfile::tempdir()?;
    let tree = Directory::<WhatsAppV1Configuration, _, _>::new(
        StorageManager::new_no_cache(AsyncInMemoryDatabase::new()),
        HardCodedAkdVRF,
        AzksParallelismConfig::disabled(),
    )
    .await?;
    let vrf = *tree.get_public_key().await?.as_bytes();
    let first = tree
        .publish(vec![(
            AkdLabel::from("fixture/bootstrap"),
            AkdValue::from("v1"),
        )])
        .await?;
    let first = Checkpoint {
        epoch: first.epoch(),
        root: first.hash(),
    };
    let mut stores = Vec::new();
    let mut natives = Vec::new();
    let mut keys = Vec::new();
    let mut roots = Vec::new();
    let mut rows = Vec::new();
    let mut labels = Vec::new();
    for i in 0..3 {
        let path = temp.path().join(format!("d{i}"));
        let c = NativeClient::open(path.to_string_lossy().into(), PASSWORD.into())
            .map_err(anyhow::Error::msg)?;
        let init = cmd(&c, json!({"op":"init","identity":id(i+1)}))?;
        let key: [u8; 32] = B64
            .decode(init["public_key"].as_str().unwrap())?
            .try_into()
            .unwrap();
        profile(&c, i + 1, i + 100)?;
        let store = Store::provision(&path, PASSWORD, &id(i + 1), vrf, first)?;
        assert_eq!(store.local_root_public()?, None);
        let root = store.create_local_root_authority()?;
        assert_eq!(store.create_local_root_authority()?, root);
        let wire = store.initial_local_root_roster()?;
        assert_eq!(store.initial_local_root_roster()?, wire);
        // Obtain the existing canonical label without access to the locally held root secret.
        let (label, _) = Roster::new(
            &id(i + 100),
            1,
            [0; 32],
            vec![Device::new(&id(i + 1), key, false)?],
        )?
        .publication(&SigningKey::from_bytes(&[99; 32]))?;
        labels.push(label.clone());
        rows.push((label, AkdValue(wire)));
        drop(store);
        let store = Store::open(&path, PASSWORD, &id(i + 1), vrf)?;
        assert_eq!(store.local_root_public()?, Some(root));
        assert!(Store::open(&path, "incorrect profile password", &id(i + 1), vrf).is_err());
        profile(&c, i + 1, 999)?;
        assert!(store.create_local_root_authority().is_err());
        assert!(store.initial_local_root_roster().is_err());
        profile(&c, i + 1, i + 100)?;
        assert_eq!(store.local_root_public()?, Some(root));
        stores.push(store);
        natives.push(c);
        keys.push(key);
        roots.push(root);
    }
    let next = tree.publish(rows).await?;
    let head = Checkpoint {
        epoch: next.epoch(),
        root: next.hash(),
    };
    let audit = encode_consistency(&tree.audit(first.epoch, head.epoch).await?)?;
    let mut proofs = Vec::new();
    for i in 0..3 {
        proofs.push(GroupRosterProof {
            account: id(100 + i),
            proof: encode_lookup(&tree.lookup(labels[i].clone()).await?.0)?,
        });
    }
    let witness_keys = [51, 52, 53, 54].map(|s| SigningKey::from_bytes(&[s; 32]));
    let policy = Policy::new(
        [8; 32],
        vrf,
        witness_keys
            .each_ref()
            .map(|k| k.verifying_key().to_bytes()),
    )?;
    let mut observations = Vec::new();
    for i in 0..3 {
        let witness = Witness::provision(
            &temp.path().join(format!("w{i}")),
            policy.clone(),
            i as u8,
            head,
        )?;
        observations.push(witness.observe_current(&witness_keys[i])?);
    }
    let now = std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)?
        .as_secs();
    let make = |group, invitation, expires| {
        FoundingInvitation::new(
            &id(group),
            &id(invitation),
            vrf,
            head,
            now - 3,
            expires,
            &id(100),
            &id(1),
            (0..3)
                .map(|i| {
                    Audience::new(
                        &id(100 + i),
                        if i == 0 { Role::Owner } else { Role::Member },
                        vec![(id(i + 1), keys[i])],
                    )
                })
                .collect::<Result<Vec<_>>>()?,
        )
    };
    let invitation = make(200, 201, now + 600)?;
    assert!(stores[0]
        .sign_local_founding_invitation(&invitation, &policy, &proofs)
        .is_err());
    for store in &mut stores {
        store.advance(first, head, &audit).await?;
        for i in 0..3 {
            store.pin_account_root(&id(100 + i), roots[i])?;
            store.accept_roster(&id(100 + i), &[], &proofs[i].proof)?;
        }
        store.enroll_witnesses(head, &policy)?;
        store.accept_checkpoint_freshness(&policy, &observations)?;
    }
    let fault = rusqlite::Connection::open(temp.path().join("d0"))?;
    fault.pragma_update(None, "key", PASSWORD)?;
    fault.execute(
        "UPDATE pins SET public_key=? WHERE identity=?",
        rusqlite::params![keys[1], id(1)],
    )?;
    assert!(stores[0]
        .sign_local_founding_invitation(&invitation, &policy, &proofs)
        .is_err());
    fault.execute(
        "UPDATE pins SET public_key=? WHERE identity=?",
        rusqlite::params![keys[0], id(1)],
    )?;
    let signed = stores[0].sign_local_founding_invitation(&invitation, &policy, &proofs)?;
    assert_eq!(
        stores[0].sign_local_founding_invitation(&invitation, &policy, &proofs)?,
        signed
    );
    assert!(stores[1]
        .sign_local_founding_invitation(&invitation, &policy, &proofs)
        .is_err());
    let mut acceptances = Vec::new();
    for store in &stores {
        let acceptance = store.sign_local_founding_acceptance(&signed, &policy, &proofs)?;
        assert_eq!(
            store.sign_local_founding_acceptance(&signed, &policy, &proofs)?,
            acceptance
        );
        acceptances.push(acceptance);
    }
    stores[0].consent_founding_group(&signed, &acceptances, &policy, &proofs)?;
    drop(stores.remove(0));
    stores.insert(
        0,
        Store::open(&temp.path().join("d0"), PASSWORD, &id(1), vrf)?,
    );
    assert_eq!(
        stores[0].sign_local_founding_invitation(&invitation, &policy, &proofs)?,
        signed
    );

    assert!(stores[0]
        .sign_local_founding_invitation(&make(202, 203, now - 1)?, &policy, &proofs)
        .is_err());
    // Seed occupied immutable slots to exercise the bound without inventing approvals.
    let bound_db = rusqlite::Connection::open(temp.path().join("d0"))?;
    bound_db.pragma_update(None, "key", PASSWORD)?;
    for i in 0..63 {
        bound_db.execute(
            "INSERT INTO kt_local_root_intents VALUES(?,?,?,'fixture',X'00')",
            rusqlite::params![id(500 + i), id(600 + i), [0u8; 32]],
        )?;
    }
    assert!(stores[0]
        .sign_local_founding_invitation(&make(900, 901, now + 600)?, &policy, &proofs)
        .is_err());
    assert_eq!(
        stores[0].sign_local_founding_invitation(&invitation, &policy, &proofs)?,
        signed
    );

    assert!(stores[0]
        .sign_local_founding_invitation(&make(200, 201, now + 601)?, &policy, &proofs)
        .is_err());
    let mut tampered = signed.clone();
    *tampered.last_mut().unwrap() ^= 1;
    assert!(stores[1]
        .sign_local_founding_acceptance(&tampered, &policy, &proofs)
        .is_err());
    assert!(stores[0]
        .sign_local_founding_invitation(&invitation, &policy, &proofs[..2])
        .is_err());
    // A linked device with an existing independent account pin cannot mint replacement authority.
    let path = temp.path().join("linked");
    let linked = NativeClient::open(path.to_string_lossy().into(), PASSWORD.into())
        .map_err(anyhow::Error::msg)?;
    cmd(&linked, json!({"op":"init","identity":id(9)}))?;
    profile(&linked, 9, 100)?;
    let mut linked_store = Store::provision(&path, PASSWORD, &id(9), vrf, head)?;
    linked_store.pin_account_root(&id(100), roots[0])?;
    assert!(linked_store.create_local_root_authority().is_err());
    assert_eq!(linked_store.local_root_public()?, None); // failed DDL/creation rolls back too
    Ok(())
}

#[tokio::test]
async fn generation_never_repins_and_authority_survives_failed_binding_changes() -> Result<()> {
    let temp = tempfile::tempdir()?;
    let tree = Directory::<WhatsAppV1Configuration, _, _>::new(
        StorageManager::new_no_cache(AsyncInMemoryDatabase::new()),
        HardCodedAkdVRF,
        AzksParallelismConfig::disabled(),
    )
    .await?;
    let vrf = *tree.get_public_key().await?.as_bytes();
    let head = Checkpoint {
        epoch: 1,
        root: [7; 32],
    }; // No trust or signing is asserted by bootstrap.
    let path = temp.path().join("profile");
    let native = NativeClient::open(path.to_string_lossy().into(), PASSWORD.into())
        .map_err(anyhow::Error::msg)?;
    cmd(&native, json!({"op":"init","identity":id(1)}))?;
    profile(&native, 1, 100)?;
    let mut store = Store::provision(&path, PASSWORD, &id(1), vrf, head)?;
    let workers: Vec<_> = (0..2)
        .map(|_| {
            let path = path.clone();
            std::thread::spawn(move || -> Result<[u8; 32]> {
                Store::open(&path, PASSWORD, &id(1), vrf)?.create_local_root_authority()
            })
        })
        .collect();
    let mut created = Vec::new();
    for worker in workers {
        created.push(worker.join().expect("root worker panicked")?);
    }
    assert_eq!(created[0], created[1]);
    let root = created[0];
    let connection = rusqlite::Connection::open(&path)?;
    connection.pragma_update(None, "key", PASSWORD)?;
    let pins: bool = connection.query_row(
        "SELECT EXISTS(SELECT 1 FROM sqlite_master WHERE name='kt_account_roster')",
        [],
        |r| r.get(0),
    )?;
    assert!(!pins, "generation must not create even a public trust pin");
    let original = store.initial_local_root_roster()?;
    let actual: String =
        connection.query_row("SELECT value FROM app_meta WHERE key='public'", [], |r| {
            r.get(0)
        })?;
    connection.execute(
        "UPDATE app_meta SET value=? WHERE key='public'",
        [B64.encode(SigningKey::from_bytes(&[82; 32]).verifying_key().to_bytes())],
    )?;
    assert!(
        store.initial_local_root_roster().is_err(),
        "cached public without native signer must fail"
    );
    connection.execute("UPDATE app_meta SET value=? WHERE key='public'", [actual])?;

    profile(&native, 2, 100)?;
    assert!(store.local_root_public().is_err());
    profile(&native, 1, 100)?;
    assert_eq!(store.initial_local_root_roster()?, original);
    // A genuine independent pin disagreeing with local custody must cause denial.
    store.pin_account_root(
        &id(100),
        SigningKey::from_bytes(&[83; 32]).verifying_key().to_bytes(),
    )?;
    assert!(store.create_local_root_authority().is_err());
    assert!(store.local_root_public().is_err());
    assert!(store.initial_local_root_roster().is_err());
    let saved: [u8; 32] =
        connection.query_row("SELECT public FROM kt_local_root", [], |r| r.get(0))?;
    assert_eq!(saved, root);
    let integrity: String = connection.query_row("PRAGMA integrity_check", [], |r| r.get(0))?;
    assert_eq!(integrity, "ok");
    Ok(())
}

#[tokio::test]
async fn self_pin_quarantine_blocks_root_authority_even_with_native_signer() -> Result<()> {
    let temp = tempfile::tempdir()?;
    let path = temp.path().join("profile");
    let native = NativeClient::open(path.to_string_lossy().into(), PASSWORD.into())
        .map_err(anyhow::Error::msg)?;
    let initialized = cmd(&native, json!({"op":"init","identity":id(1)}))?;
    profile(&native, 1, 100)?;
    let tree = Directory::<WhatsAppV1Configuration, _, _>::new(
        StorageManager::new_no_cache(AsyncInMemoryDatabase::new()),
        HardCodedAkdVRF,
        AzksParallelismConfig::disabled(),
    )
    .await?;
    let vrf = *tree.get_public_key().await?.as_bytes();
    let store = Store::provision(
        &path,
        PASSWORD,
        &id(1),
        vrf,
        Checkpoint {
            epoch: 1,
            root: [7; 32],
        },
    )?;
    let root = store.create_local_root_authority()?;
    let roster = store.initial_local_root_roster()?;
    let connection = rusqlite::Connection::open(&path)?;
    connection.pragma_update(None, "key", PASSWORD)?;
    let public = B64.decode(initialized["public_key"].as_str().unwrap())?;
    let alias_guard: String = connection.query_row(
        "SELECT sql FROM sqlite_master WHERE name='pins_no_new_alias'",
        [],
        |r| r.get(0),
    )?;
    for case in ["changed", "missing", "alias"] {
        connection.execute("DELETE FROM pins WHERE identity=?", [id(1)])?;
        if case == "changed" {
            connection.execute(
                "INSERT INTO pins VALUES(?,?)",
                rusqlite::params![
                    id(1),
                    SigningKey::from_bytes(&[72; 32]).verifying_key().to_bytes()
                ],
            )?;
        }
        if case == "alias" {
            // Simulate pre-guard/corrupted stored aliases; normal writes already reject these.
            connection.execute_batch("DROP TRIGGER pins_no_new_alias")?;
            connection.execute(
                "INSERT INTO pins VALUES(?,?)",
                rusqlite::params![id(1), public],
            )?;
            connection.execute(
                "INSERT INTO pins VALUES(?,?)",
                rusqlite::params![id(2), public],
            )?;
        }
        assert!(
            cmd(
                &native,
                json!({"op":"sign","payload":B64.encode(b"self pin test")})
            )
            .is_err(),
            "ordinary native sign must reject {case}"
        );
        assert!(
            store.create_local_root_authority().is_err(),
            "root creation bypassed {case} self pin"
        );
        assert!(
            store.initial_local_root_roster().is_err(),
            "root roster signing bypassed {case} self pin"
        );
        assert!(
            store.local_root_public().is_err(),
            "root status bypassed {case} self pin"
        );
        connection.execute("DELETE FROM pins WHERE identity=?", [id(2)])?;
        connection.execute("INSERT INTO pins VALUES(?,?) ON CONFLICT(identity) DO UPDATE SET public_key=excluded.public_key",rusqlite::params![id(1),public])?;
        if case == "alias" {
            connection.execute_batch(&alias_guard)?;
        }
        assert_eq!(store.create_local_root_authority()?, root);
        assert_eq!(store.initial_local_root_roster()?, roster);
    }
    Ok(())
}
