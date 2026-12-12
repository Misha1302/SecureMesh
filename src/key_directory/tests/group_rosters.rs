//! Component fixture: real MLS leaves and AKD proofs, not a production group admission flow.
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
    roster::{Device, Roster},
    store::{GroupRosterProof, Store},
    witness::{Policy, Witness},
    Checkpoint, Client,
};
use serde_json::json;
const PASSWORD: &str = "group roster component password";
fn id(n: usize) -> String {
    format!("00000000-0000-4000-8000-{n:012}")
}
fn command(native: &NativeClient, value: serde_json::Value) -> Result<serde_json::Value> {
    Ok(serde_json::from_str(
        &native
            .execute(value.to_string())
            .map_err(anyhow::Error::msg)?,
    )?)
}

async fn trial(mode: &str) -> Result<()> {
    let temp = tempfile::tempdir()?;
    let accounts = [id(100), id(101), id(102)];
    let group = id(200);
    let message = id(201);
    let mut devices = Vec::new();
    let mut keys = Vec::new();
    let mut packages = Vec::new();
    for i in 0..5 {
        let native = NativeClient::open(
            temp.path()
                .join(format!("d{i}"))
                .to_string_lossy()
                .into_owned(),
            PASSWORD.into(),
        )
        .map_err(anyhow::Error::msg)?;
        let init = command(&native, json!({"op":"init","identity":id(i+1)}))?;
        keys.push(<[u8; 32]>::try_from(B64.decode(init["public_key"].as_str().unwrap())?).unwrap());
        packages.push(
            command(&native, json!({"op":"keypackage"}))?["keypackage"]
                .as_str()
                .unwrap()
                .to_owned(),
        );
        devices.push(native);
    }
    let native = &devices[0];
    command(native, json!({"op":"create","group":group}))?;
    let count = if mode == "missing" {
        3
    } else if mode == "extra" {
        5
    } else {
        4
    };
    for i in 1..count {
        command(
            native,
            json!({"op":"pin","identity":id(i+1),"public_key":B64.encode(keys[i]),"confirmed":true}),
        )?;
        command(
            native,
            json!({"op":"add","group":group,"keypackage":packages[i]}),
        )?;
    }
    let attempt = command(
        native,
        json!({"op":"queue","group":group,"id":message,"text":"group proof fixture"}),
    )?;
    command(
        native,
        json!({"op":"profile_put","profile":{"userId":accounts[0],"deviceId":id(1),"trustState":"DEVICE_TRUSTED"}}),
    )?;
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
    let roster_devices = [
        vec![
            Device::new(&id(1), keys[0], false)?,
            Device::new(&id(2), keys[1], mode == "revoked")?,
        ],
        vec![Device::new(&id(3), keys[2], false)?],
        vec![Device::new(
            &id(if mode == "duplicate" { 3 } else { 4 }),
            keys[if mode == "duplicate" || mode == "duplicate_key" {
                2
            } else if mode == "wrong_key" {
                4
            } else {
                3
            }],
            false,
        )?],
    ];
    let mut rows = Vec::new();
    let mut labels = Vec::new();
    for i in 0..3 {
        let row = Roster::new(&accounts[i], 1, [0; 32], roster_devices[i].clone())?
            .publication(&roots[i])?;
        labels.push(row.0.clone());
        rows.push(row);
    }
    let fourth_account = id(103);
    let fourth_root = SigningKey::from_bytes(&[44; 32]);
    let fourth_row = Roster::new(
        &fourth_account,
        1,
        [0; 32],
        vec![Device::new(&id(5), keys[4], false)?],
    )?
    .publication(&fourth_root)?;
    let fourth_label = fourth_row.0.clone();
    rows.push(fourth_row);
    let published = tree.publish(rows).await?;
    let head = Checkpoint {
        epoch: published.epoch(),
        root: published.hash(),
    };
    let mut proofs = Vec::new();
    for i in 0..3 {
        proofs.push(GroupRosterProof {
            account: accounts[i].clone(),
            proof: encode_lookup(&tree.lookup(labels[i].clone()).await?.0)?,
        });
    }
    let path = temp.path().join("d0");
    let mut store = Store::provision(&path, PASSWORD, &id(1), vrf, head)?;
    for i in 0..3 {
        store.pin_account_root(&accounts[i], roots[i].verifying_key().to_bytes())?;
        store.accept_roster(&accounts[i], &[], &proofs[i].proof)?;
    }
    let fourth_proof = encode_lookup(&tree.lookup(fourth_label).await?.0)?;
    store.pin_account_root(&fourth_account, fourth_root.verifying_key().to_bytes())?;
    store.accept_roster(&fourth_account, &[], &fourth_proof)?;
    let witness_keys = [
        SigningKey::from_bytes(&[51; 32]),
        SigningKey::from_bytes(&[52; 32]),
        SigningKey::from_bytes(&[53; 32]),
        SigningKey::from_bytes(&[54; 32]),
    ];
    let policy = Policy::new(
        [8; 32],
        vrf,
        witness_keys
            .each_ref()
            .map(|k| k.verifying_key().to_bytes()),
    )?;
    let client = Client::from_pin(vrf, head);
    assert!(client
        .check_consented_group_rosters(native, &policy, &group, &message, &proofs)
        .is_err());
    store.enroll_witnesses(head, &policy)?;
    let mut observations = Vec::new();
    for slot in 0..3u8 {
        let witness = Witness::provision(
            &temp.path().join(format!("w{slot}")),
            policy.clone(),
            slot,
            head,
        )?;
        observations.push(witness.observe_current(&witness_keys[slot as usize])?);
    }
    assert!(store
        .accept_checkpoint_freshness(&policy, &observations[..2])
        .is_err());
    // Genuine quorum signatures with an expired timestamp are still rejected.
    use ed25519_dalek::Signer;
    use securemesh_key_directory::witness::{Observation, MAX_CHECKPOINT_AGE_SECS};
    let old_time = std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)?
        .as_secs()
        - MAX_CHECKPOINT_AGE_SECS
        - 20;
    let statement = policy.observation_statement(head, old_time);
    let old: Vec<_> = (0..3u8)
        .map(|slot| {
            Observation::from_signature(
                slot,
                head,
                old_time,
                witness_keys[slot as usize].sign(&statement).to_bytes(),
            )
        })
        .collect();
    assert!(store.accept_checkpoint_freshness(&policy, &old).is_err());
    assert!(client
        .check_consented_group_rosters(native, &policy, &group, &message, &proofs)
        .is_err());
    store.accept_checkpoint_freshness(&policy, &observations)?;
    assert!(
        client
            .check_consented_group_rosters(native, &policy, &group, &message, &proofs)
            .is_err(),
        "fresh proofs without local consent accepted"
    );
    let account_refs: Vec<_> = accounts.iter().map(String::as_str).collect();
    store.consent_group_accounts(&group, &account_refs)?;
    store.consent_group_accounts(&group, &[&accounts[2], &accounts[0], &accounts[1]])?;
    assert!(store
        .consent_group_accounts(&group, &[&accounts[0], &accounts[1], &accounts[1]])
        .is_err());
    assert!(store
        .consent_group_accounts(&group, &[&accounts[0], &accounts[1], &id(999)])
        .is_err());
    assert!(
        store
            .consent_group_accounts(
                &group,
                &[&accounts[0], &accounts[1], &accounts[2], &fourth_account]
            )
            .is_err(),
        "fully pinned extra account changed immutable consent"
    );

    let verdict = client.check_consented_group_rosters(native, &policy, &group, &message, &proofs);
    if mode != "valid" {
        let error = verdict.expect_err(&format!("{mode} accepted")).to_string();
        let expected = match mode {
            "duplicate" | "duplicate_key" => "ambiguous device ownership",
            "missing" => "MLS group is missing approved devices",
            _ => "MLS device differs from consented rosters",
        };
        assert!(
            error.contains(expected),
            "{mode}: unexpected rejection: {error}"
        );
        return Ok(());
    }
    verdict?;
    let original_first = std::mem::replace(&mut proofs[0].proof, vec![0; 256 * 1024 + 1]);
    let too_large = client
        .check_consented_group_rosters(native, &policy, &group, &message, &proofs)
        .unwrap_err();
    assert!(too_large
        .to_string()
        .contains("oversized group proof bundle"));
    proofs[0].proof = original_first;
    let too_many: Vec<_> = (0..17)
        .map(|_| GroupRosterProof {
            account: accounts[0].clone(),
            proof: vec![],
        })
        .collect();
    assert!(client
        .check_consented_group_rosters(native, &policy, &group, &message, &too_many)
        .is_err());

    proofs.push(GroupRosterProof {
        account: fourth_account,
        proof: fourth_proof,
    });
    assert!(client
        .check_consented_group_rosters(native, &policy, &group, &message, &proofs)
        .is_err());
    proofs.pop();

    for fields in [
        json!({"securityProfile":"high"}),
        json!({"securityProfile":null}),
        json!({"requiresEnrollment":null}),
        json!({"requiresEnrollment":true}),
        json!({"trustState":"UNTRUSTED"}),
    ] {
        let mut profile =
            json!({"userId":accounts[0],"deviceId":id(1),"trustState":"DEVICE_TRUSTED"});
        profile
            .as_object_mut()
            .unwrap()
            .extend(fields.as_object().unwrap().clone());
        command(native, json!({"op":"profile_put","profile":profile}))?;
        assert!(client
            .check_consented_group_rosters(native, &policy, &group, &message, &proofs)
            .is_err());
    }

    command(
        native,
        json!({"op":"profile_put","profile":{"userId":accounts[1],"deviceId":id(1),"trustState":"DEVICE_TRUSTED"}}),
    )?;
    assert!(
        store.consent_group_accounts(&group, &account_refs).is_err(),
        "consent was rebound to another local account"
    );
    assert!(client
        .check_consented_group_rosters(native, &policy, &group, &message, &proofs)
        .is_err());
    command(
        native,
        json!({"op":"profile_put","profile":{"userId":accounts[0],"deviceId":id(1),"trustState":"DEVICE_TRUSTED"}}),
    )?;
    client.check_consented_group_rosters(native, &policy, &group, &message, &proofs)?;
    assert!(client
        .check_consented_group_rosters(native, &policy, &group, &message, &proofs[..2])
        .is_err());
    proofs[2].account = accounts[1].clone();
    assert!(client
        .check_consented_group_rosters(native, &policy, &group, &message, &proofs)
        .is_err());
    proofs[2].account = accounts[2].clone();
    let original = proofs[2].proof.clone();
    proofs[2].proof[0] ^= 1;
    assert!(client
        .check_consented_group_rosters(native, &policy, &group, &message, &proofs)
        .is_err());
    proofs[2].proof = original;
    let mut wrong = head;
    wrong.root[0] ^= 1;
    assert!(Client::from_pin(vrf, wrong)
        .check_consented_group_rosters(native, &policy, &group, &message, &proofs)
        .is_err());
    drop(store);
    drop(devices);
    let reopened = NativeClient::open(path.to_string_lossy().into_owned(), PASSWORD.into())
        .map_err(anyhow::Error::msg)?;
    client.check_consented_group_rosters(&reopened, &policy, &group, &message, &proofs)?;
    // Simulate elapsed freshness lifetime with authentic, now-expired signatures.
    reopened
        .with_queued_dispatch_snapshot(&group, &message, |db, _| {
            db.execute(
                "UPDATE kt_checkpoint_freshness SET observations=?,observed_at=?,valid_until=?",
                rusqlite::params![
                    Observation::encode_set(&old)?,
                    i64::try_from(old_time)?,
                    i64::try_from(old_time + MAX_CHECKPOINT_AGE_SECS)?
                ],
            )?;
            Ok(())
        })
        .map_err(anyhow::Error::msg)?;
    assert!(client
        .check_consented_group_rosters(&reopened, &policy, &group, &message, &proofs)
        .is_err());
    let mut dispatch = attempt;
    dispatch["op"] = json!("dispatch_current");
    assert!(
        command(&reopened, dispatch).is_err(),
        "component verifier enabled dispatch"
    );
    Ok(())
}
#[tokio::test]
async fn four_real_leaves_three_accounts_and_restart() -> Result<()> {
    trial("valid").await
}
#[tokio::test]
async fn revoked_leaf_rejected() -> Result<()> {
    trial("revoked").await
}
#[tokio::test]
async fn duplicate_device_owner_rejected() -> Result<()> {
    trial("duplicate").await
}
#[tokio::test]
async fn missing_leaf_rejected() -> Result<()> {
    trial("missing").await
}
#[tokio::test]
async fn extra_leaf_rejected() -> Result<()> {
    trial("extra").await
}

#[tokio::test]
async fn duplicate_signing_key_owner_rejected() -> Result<()> {
    trial("duplicate_key").await
}

#[tokio::test]
async fn valid_account_proof_with_wrong_mls_key_rejected() -> Result<()> {
    trial("wrong_key").await
}
