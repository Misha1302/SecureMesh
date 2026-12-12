//! Four real native profiles, three accounts, one actual epoch-1 batch Add.
use akd::{
    ecvrf::HardCodedAkdVRF,
    storage::{memory::AsyncInMemoryDatabase, StorageManager},
    AzksParallelismConfig, Directory, WhatsAppV1Configuration,
};
use anyhow::Result;
use base64::{engine::general_purpose::STANDARD as B64, Engine};
use ed25519_dalek::SigningKey;
use securemesh_crypto::api::NativeClient;
use securemesh_key_directory::{
    encode_lookup,
    group_invitation::{Audience, FoundingInvitation, Role},
    roster::{Device, Roster},
    store::{FoundingPackageEvidence, GroupRosterProof, Store},
    witness::{Policy, Witness},
    Checkpoint,
};
use serde_json::json;
const PASSWORD: &str = "founding consent component password";
fn id(n: usize) -> String {
    format!("00000000-0000-4000-8000-{n:012}")
}
fn cmd(native: &NativeClient, value: serde_json::Value) -> Result<serde_json::Value> {
    Ok(serde_json::from_str(
        &native
            .execute(value.to_string())
            .map_err(anyhow::Error::msg)?,
    )?)
}
fn audience(keys: &[[u8; 32]], case: &str) -> Result<Vec<Audience>> {
    Ok(vec![
        Audience::new(
            &id(100),
            Role::Owner,
            vec![(id(1), keys[0]), (id(2), keys[1])],
        )?,
        Audience::new(
            &id(101),
            if case == "role" {
                Role::Admin
            } else {
                Role::Member
            },
            vec![(id(3), keys[2])],
        )?,
        Audience::new(
            &id(102),
            Role::Member,
            vec![(id(4), keys[if case == "wrong_key" { 4 } else { 3 }])],
        )?,
    ])
}

#[tokio::test]
async fn batch_add_four_devices_offer_binding_rollback_replay_and_restart() -> Result<()> {
    let temp = tempfile::tempdir()?;
    let mut native = Vec::new();
    let mut keys = Vec::new();
    for i in 0..5 {
        let c = NativeClient::open(
            temp.path()
                .join(format!("d{i}"))
                .to_string_lossy()
                .into_owned(),
            PASSWORD.into(),
        )
        .map_err(anyhow::Error::msg)?;
        let init = cmd(&c, json!({"op":"init","identity":id(i+1)}))?;
        keys.push(<[u8; 32]>::try_from(B64.decode(init["public_key"].as_str().unwrap())?).unwrap());
        // Real independent KeyPackages are generated but never consumed here.
        cmd(&c, json!({"op":"keypackage"}))?;
        let account = if i < 2 { 100 } else { 99 + i };
        cmd(
            &c,
            json!({"op":"profile_put","profile":{"userId":id(account),"deviceId":id(i+1),"trustState":"DEVICE_TRUSTED"}}),
        )?;
        native.push(c);
    }
    let tree = Directory::<WhatsAppV1Configuration, _, _>::new(
        StorageManager::new_no_cache(AsyncInMemoryDatabase::new()),
        HardCodedAkdVRF,
        AzksParallelismConfig::disabled(),
    )
    .await?;
    let vrf = *tree.get_public_key().await?.as_bytes();
    let roots = [
        SigningKey::from_bytes(&[41; 32]),
        SigningKey::from_bytes(&[42; 32]),
        SigningKey::from_bytes(&[43; 32]),
    ];
    let devices = [
        vec![
            Device::new(&id(1), keys[0], false)?,
            Device::new(&id(2), keys[1], false)?,
        ],
        vec![Device::new(&id(3), keys[2], false)?],
        vec![Device::new(&id(4), keys[3], false)?],
    ];
    let rosters = (0..3)
        .map(|i| Roster::new(&id(100 + i), 1, [0; 32], devices[i].clone()))
        .collect::<Result<Vec<_>>>()?;
    let mut rows = (0..3)
        .map(|i| rosters[i].publication(&roots[i]))
        .collect::<Result<Vec<_>>>()?;
    let labels: Vec<_> = rows.iter().map(|r| r.0.clone()).collect();
    let mut device_labels = Vec::new();
    for i in 0..4 {
        let account = if i < 2 { 100 } else { 99 + i };
        let address =
            securemesh_key_directory::contact::DeviceAddress::parse(&id(account), &id(i + 1))?;
        let row = address.publication(id(i + 1).as_bytes(), &keys[i])?;
        device_labels.push(row.0.clone());
        rows.push(row);
    }
    let published = tree.publish(rows).await?;
    let head = Checkpoint {
        epoch: published.epoch(),
        root: published.hash(),
    };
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
    let mut witnesses = Vec::new();
    for slot in 0..3u8 {
        let w = Witness::provision(
            &temp.path().join(format!("w{slot}")),
            policy.clone(),
            slot,
            head,
        )?;
        observations.push(w.observe_current(&witness_keys[slot as usize])?);
        witnesses.push(w);
    }
    let mut stores = Vec::new();
    for i in 0..4 {
        let mut store = Store::provision(
            &temp.path().join(format!("d{i}")),
            PASSWORD,
            &id(i + 1),
            vrf,
            head,
        )?;
        for a in 0..3 {
            store.pin_account_root(&id(100 + a), roots[a].verifying_key().to_bytes())?;
            store.accept_roster(&id(100 + a), &[], &proofs[a].proof)?;
        }
        store.enroll_witnesses(head, &policy)?;
        store.accept_checkpoint_freshness(&policy, &observations)?;
        stores.push(store);
    }
    let now = std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)?
        .as_secs();
    let make = |group: usize, invitation: usize, issued: u64, expires: u64, case: &str| {
        FoundingInvitation::new(
            &id(group),
            &id(invitation),
            vrf,
            head,
            issued,
            expires,
            &id(100),
            &id(1),
            audience(&keys, case)?,
        )
    };
    let proposal = make(200, 201, now - 1, now + 600, "valid")?;
    let wire = proposal.sign(&roots[0]);

    let accepts = (0..3)
        .map(|i| proposal.acceptance(&id(100 + i), &roots[i]))
        .collect::<Result<Vec<_>>>()?;
    assert!(stores[1]
        .offer_founding_group(&id(200), &id(301), &policy, &proofs)
        .is_err());
    assert!(native[0].execute(json!({"op":"sign","payload":B64.encode(b"SecureMesh/group-founding/prepared/v1\0untrusted")}).to_string()).is_err());
    for store in &stores {
        store.consent_founding_group(&wire, &accepts, &policy, &proofs)?;
    }
    let local = rusqlite::Connection::open(temp.path().join("d1"))?;
    local.pragma_update(None, "key", PASSWORD)?;
    local.execute(
        "UPDATE pins SET public_key=? WHERE identity=?",
        rusqlite::params![keys[4], id(2)],
    )?;
    assert!(stores[1]
        .offer_founding_group(&id(200), &id(301), &policy, &proofs)
        .is_err());
    local.execute(
        "UPDATE pins SET public_key=? WHERE identity=?",
        rusqlite::params![keys[1], id(2)],
    )?;
    let mut packages = Vec::new();
    for i in 1..4 {
        let package = stores[i].offer_founding_group(&id(200), &id(300 + i), &policy, &proofs)?;
        let retry = stores[i].offer_founding_group(&id(200), &id(300 + i), &policy, &proofs)?;
        assert_eq!(package.keypackage, retry.keypackage);
        assert!(stores[i]
            .offer_founding_group(&id(200), &id(400 + i), &policy, &proofs)
            .is_err());
        packages.push(FoundingPackageEvidence {
            account: id(if i < 2 { 100 } else { 99 + i }),
            package,
            proof: encode_lookup(&tree.lookup(device_labels[i].clone()).await?.0)?,
        });
    }
    assert!(stores[0]
        .prepare_founding_group(&id(200), &policy, &proofs, &packages[..2])
        .is_err());
    let account = packages[0].account.clone();
    packages[0].account = id(101);
    assert!(stores[0]
        .prepare_founding_group(&id(200), &policy, &proofs, &packages)
        .is_err());
    packages[0].account = account;
    let saved = packages[0].proof.clone();
    packages[0].proof = packages[1].proof.clone();
    assert!(stores[0]
        .prepare_founding_group(&id(200), &policy, &proofs, &packages)
        .is_err());
    packages[0].proof = saved;
    let original = packages[0].package.clone();
    packages[0].package = packages[1].package.clone();
    assert!(stores[0]
        .prepare_founding_group(&id(200), &policy, &proofs, &packages)
        .is_err());
    packages[0].package = original;
    let kp = packages[0].package.keypackage.clone();
    packages[0].package.keypackage = packages[1].package.keypackage.clone();
    assert!(stores[0]
        .prepare_founding_group(&id(200), &policy, &proofs, &packages)
        .is_err());
    packages[0].package.keypackage = kp;
    let lease = packages[0].package.binding.lease.clone();
    packages[0].package.binding.lease = packages[1].package.binding.lease.clone();
    assert!(stores[0]
        .prepare_founding_group(&id(200), &policy, &proofs, &packages)
        .is_err());
    packages[0].package.binding.lease = lease;
    let prepared = stores[0].prepare_founding_group(&id(200), &policy, &proofs, &packages)?;
    assert_eq!(
        prepared,
        stores[0].prepare_founding_group(&id(200), &policy, &proofs, &packages)?
    );
    let mut changed = prepared.clone();
    changed.welcome[0] ^= 1;
    assert!(stores[1]
        .join_founding_group(&id(200), &policy, &proofs, &changed)
        .is_err());
    changed = prepared.clone();
    changed.leases[0].lease = id(999);
    assert!(stores[1]
        .join_founding_group(&id(200), &policy, &proofs, &changed)
        .is_err());
    changed = prepared.clone();
    changed.context.digest[0] ^= 1;
    assert!(stores[1]
        .join_founding_group(&id(200), &policy, &proofs, &changed)
        .is_err());
    // Fail after successful MLS staging: the encompassing savepoint must restore
    // both the consumed KeyPackage and all group writes.
    let db = rusqlite::Connection::open(temp.path().join("d1"))?;
    db.pragma_update(None, "key", PASSWORD)?;
    db.execute_batch("CREATE TRIGGER reject_founding_finish BEFORE INSERT ON app_meta WHEN NEW.key LIKE 'founding-joined:%' BEGIN SELECT RAISE(ABORT,'injected final persistence failure'); END;")?;
    let failed = stores[1]
        .join_founding_group(&id(200), &policy, &proofs, &prepared)
        .unwrap_err();
    assert!(format!("{failed:#}").contains("injected final persistence failure"));
    assert!(cmd(&native[1], json!({"op":"roster_state","group":id(200)})).is_err());
    db.execute_batch("DROP TRIGGER reject_founding_finish")?;
    // Existing own reservation must count only once at the hard row limit.
    db.execute_batch("WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i+1 FROM n WHERE i<4093) INSERT INTO founding_package_reservations SELECT CAST(printf('%032d',i) AS BLOB),printf('capacity-%d',i),'fixture','fixture','fixture',0 FROM n;")?;
    let mut bad_proofs: Vec<_> = proofs
        .iter()
        .map(|p| GroupRosterProof {
            account: p.account.clone(),
            proof: p.proof.clone(),
        })
        .collect();
    bad_proofs[0].proof[0] ^= 1;
    assert!(stores[1]
        .join_founding_group(&id(200), &policy, &bad_proofs, &prepared)
        .is_err());
    for i in 1..4 {
        stores[i].join_founding_group(&id(200), &policy, &proofs, &prepared)?;
        let roster = cmd(&native[i], json!({"op":"roster_state","group":id(200)}))?;
        assert_eq!(roster["epoch"], 1);
        assert_eq!(roster["members"].as_array().unwrap().len(), 4);
        stores[i].join_founding_group(&id(200), &policy, &proofs, &prepared)?;
    }
    // Component transport uses genuine MLS ciphertext, without backend/dispatch.
    let queued = cmd(
        &native[0],
        json!({"op":"queue","group":id(200),"id":id(500),"text":"founding epoch one"}),
    )?;
    assert_eq!(queued["epoch"], 1);
    for i in 1..4 {
        let received = cmd(
            &native[i],
            json!({"op":"process","group":id(200),"ciphertext":queued["ciphertext"]}),
        )?;
        assert_eq!(received["text"], "founding epoch one");
    }
    drop(stores);
    drop(native);
    let reopened = NativeClient::open(
        temp.path().join("d1").to_string_lossy().into_owned(),
        PASSWORD.into(),
    )
    .map_err(anyhow::Error::msg)?;
    let store = Store::open(&temp.path().join("d1"), PASSWORD, &id(2), vrf)?;
    store.join_founding_group(&id(200), &policy, &proofs, &prepared)?;
    let reply = cmd(
        &reopened,
        json!({"op":"queue","group":id(200),"id":id(501),"text":"after restart"}),
    )?;
    assert_eq!(reply["epoch"], 1);
    let creator = NativeClient::open(
        temp.path().join("d0").to_string_lossy().into_owned(),
        PASSWORD.into(),
    )
    .map_err(anyhow::Error::msg)?;
    assert_eq!(
        cmd(
            &creator,
            json!({"op":"process","group":id(200),"ciphertext":reply["ciphertext"]})
        )?["text"],
        "after restart"
    );
    // Replayed success still checks the current independently pinned freshness.
    let db = rusqlite::Connection::open(temp.path().join("d1"))?;
    db.pragma_update(None, "key", PASSWORD)?;
    db.execute(
        "UPDATE kt_checkpoint_clock SET local_time=local_time+86400",
        [],
    )?;
    assert!(store
        .join_founding_group(&id(200), &policy, &proofs, &prepared)
        .is_err());
    Ok(())
}
