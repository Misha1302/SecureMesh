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
    contact::DeviceAddress,
    encode_consistency, encode_lookup,
    roster::{Device, Roster},
    store::{DeviceKeyPackageEvidence, Store, VerifiedPackageSet, WitnessedRosterUpdate},
    Checkpoint,
};
use std::path::Path;

// These independent fixtures assert exact authorization errors while sharing
// NativeClient's process-wide unlock registry. Registry contention deliberately
// returns WouldBlock before authorization. Serialize fixtures, not the explicit
// writer/contention exercises inside each fixture.
static FIXTURE_LOCK: std::sync::Mutex<()> = std::sync::Mutex::new(());

const ACCOUNT: &str = "00000000-0000-4000-8000-000000000001";
const D1: &str = "00000000-0000-4000-8000-000000000002";
const D2: &str = "00000000-0000-4000-8000-000000000003";
const D3: &str = "00000000-0000-4000-8000-000000000004";
const PASSWORD: &str = "package set integration password";

struct NativeDevice {
    id: &'static str,
    key: [u8; 32],
    package: Vec<u8>,
}

fn native_device(path: &Path, id: &'static str) -> Result<NativeDevice> {
    let native = NativeClient::open(path.to_string_lossy().into_owned(), PASSWORD.into())
        .map_err(anyhow::Error::msg)?;
    let init: serde_json::Value = serde_json::from_str(
        &native
            .execute(serde_json::json!({"op":"init","identity":id}).to_string())
            .map_err(anyhow::Error::msg)?,
    )?;
    let generated: serde_json::Value = serde_json::from_str(
        &native
            .execute(serde_json::json!({"op":"keypackage"}).to_string())
            .map_err(anyhow::Error::msg)?,
    )?;
    Ok(NativeDevice {
        id,
        key: B64
            .decode(init["public_key"].as_str().unwrap())?
            .try_into()
            .unwrap(),
        package: B64.decode(generated["keypackage"].as_str().unwrap())?,
    })
}

fn evidence(device: &NativeDevice, proof: Vec<u8>) -> DeviceKeyPackageEvidence {
    DeviceKeyPackageEvidence {
        device_id: device.id.to_owned(),
        keypackage: device.package.clone(),
        lookup_proof: proof,
    }
}

fn assert_set(set: &VerifiedPackageSet, checkpoint: Checkpoint, version: u64, ids: &[&str]) {
    assert_eq!(set.account_id().to_string(), ACCOUNT);
    assert_eq!(set.checkpoint(), checkpoint);
    assert_eq!(set.roster_version(), version);
    assert_eq!(
        set.packages()
            .iter()
            .map(|package| package.device_id().to_string())
            .collect::<Vec<_>>(),
        ids.iter().map(|id| id.to_string()).collect::<Vec<_>>()
    );
    assert!(set
        .packages()
        .iter()
        .all(|package| package.bytes().len() <= 16 * 1024));
}

#[tokio::test]
async fn exact_active_package_set_is_verified_at_one_pinned_checkpoint() -> Result<()> {
    let _fixture = FIXTURE_LOCK.lock().expect("package fixture lock poisoned");
    let root = SigningKey::from_bytes(&[21; 32]);
    let tree = Directory::<WhatsAppV1Configuration, _, _>::new(
        StorageManager::new_no_cache(AsyncInMemoryDatabase::new()),
        HardCodedAkdVRF,
        AzksParallelismConfig::disabled(),
    )
    .await?;
    let vrf = *tree.get_public_key().await?.as_bytes();
    let temp = tempfile::tempdir()?;
    let d1 = native_device(&temp.path().join("d1"), D1)?;
    let d2 = native_device(&temp.path().join("d2"), D2)?;
    let _d3 = native_device(&temp.path().join("d3"), D3)?;
    let first = Roster::new(
        ACCOUNT,
        1,
        [0; 32],
        vec![
            Device::new(D1, d1.key, false)?,
            Device::new(D2, d2.key, false)?,
        ],
    )?;
    let (roster_label, roster_value) = first.publication(&root)?;
    let addr1 = DeviceAddress::parse(ACCOUNT, D1)?;
    let addr2 = DeviceAddress::parse(ACCOUNT, D2)?;
    let (device_label1, device_value1) = addr1.publication(D1.as_bytes(), &d1.key)?;
    let (device_label2, device_value2) = addr2.publication(D2.as_bytes(), &d2.key)?;
    let head = tree
        .publish(vec![
            (roster_label.clone(), roster_value),
            (device_label1.clone(), device_value1),
            (device_label2.clone(), device_value2),
        ])
        .await?;
    let checkpoint = Checkpoint {
        epoch: head.epoch(),
        root: head.hash(),
    };
    let roster_proof = encode_lookup(&tree.lookup(roster_label.clone()).await?.0)?;
    let d1_proof = encode_lookup(&tree.lookup(device_label1.clone()).await?.0)?;
    let d2_proof = encode_lookup(&tree.lookup(device_label2.clone()).await?.0)?;
    let path = temp.path().join("reader");
    let owner_native = NativeClient::open(path.to_string_lossy().into_owned(), PASSWORD.into())
        .map_err(anyhow::Error::msg)?;
    owner_native
        .execute(serde_json::json!({"op":"init","identity":D1}).to_string())
        .map_err(anyhow::Error::msg)?;
    drop(owner_native);
    let mut store = Store::provision(&path, PASSWORD, D1, vrf, checkpoint)?;
    store.pin_account_root(ACCOUNT, root.verifying_key().to_bytes())?;

    let all = vec![
        evidence(&d1, d1_proof.clone()),
        evidence(&d2, d2_proof.clone()),
    ];
    // Race first accepted-state initialization against the snapshot reader. The
    // reader either sees no accepted roster and rejects, or sees the whole commit.
    let peer = Store::open(&path, PASSWORD, D1, vrf)?;
    let accept_store = Store::open(&path, PASSWORD, D1, vrf)?;
    let barrier = std::sync::Barrier::new(2);
    let proof_ref = &roster_proof;
    let all_ref = &all;
    let initialization = std::thread::scope(|scope| {
        let gate = &barrier;
        let proof = proof_ref;
        let accepted = scope.spawn(move || {
            gate.wait();
            accept_store.accept_roster(ACCOUNT, &[], proof)
        });
        let gate = &barrier;
        let package_evidence = all_ref;
        let proof = proof_ref;
        let read = scope.spawn(move || {
            gate.wait();
            peer.verify_package_set(ACCOUNT, checkpoint, proof, package_evidence)
        });
        (accepted.join().unwrap(), read.join().unwrap())
    });
    assert_eq!(initialization.0?.1.version(), 1);
    match initialization.1 {
        Ok(set) => assert_set(&set, checkpoint, 1, &[D1, D2]),
        Err(_) => {
            let retry = store.verify_package_set(ACCOUNT, checkpoint, &roster_proof, &all)?;
            assert_set(&retry, checkpoint, 1, &[D1, D2]);
        }
    }
    let accepted = store.verify_package_set(ACCOUNT, checkpoint, &roster_proof, &all)?;
    assert_set(&accepted, checkpoint, 1, &[D1, D2]);

    assert!(store
        .verify_package_set(ACCOUNT, checkpoint, &roster_proof, &all[..1])
        .is_err()); // missing
    let duplicate = vec![all[0].clone(), all[0].clone()];
    assert!(store
        .verify_package_set(ACCOUNT, checkpoint, &roster_proof, &duplicate)
        .is_err()); // duplicate
    let extra = vec![
        all[0].clone(),
        DeviceKeyPackageEvidence {
            device_id: D3.into(),
            keypackage: _d3.package.clone(),
            lookup_proof: vec![],
        },
    ];
    assert!(store
        .verify_package_set(ACCOUNT, checkpoint, &roster_proof, &extra)
        .is_err()); // extra
    let wrong_identity = vec![
        all[0].clone(),
        DeviceKeyPackageEvidence {
            device_id: D2.into(),
            keypackage: d1.package.clone(),
            lookup_proof: d2_proof.clone(),
        },
    ];
    assert!(store
        .verify_package_set(ACCOUNT, checkpoint, &roster_proof, &wrong_identity)
        .is_err()); // package is not the advertised native identity
    let missing_record = vec![
        all[0].clone(),
        DeviceKeyPackageEvidence {
            device_id: D2.into(),
            keypackage: d2.package.clone(),
            lookup_proof: vec![],
        },
    ];
    assert!(store
        .verify_package_set(ACCOUNT, checkpoint, &roster_proof, &missing_record)
        .is_err()); // missing AKD device record proof

    // The owner revokes D2. The old checkpoint cannot be used, and the new
    // checkpoint accepts only D1's exact active package set.
    let second = Roster::new(
        ACCOUNT,
        2,
        first.digest(),
        vec![
            Device::new(D1, d1.key, false)?,
            Device::new(D2, d2.key, true)?,
        ],
    )?;
    let (_, second_value) = second.publication(&root)?;
    let next = tree
        .publish(vec![(roster_label.clone(), second_value)])
        .await?;
    let next_checkpoint = Checkpoint {
        epoch: next.epoch(),
        root: next.hash(),
    };
    store
        .advance(
            checkpoint,
            next_checkpoint,
            &encode_consistency(&tree.audit(checkpoint.epoch, next_checkpoint.epoch).await?)?,
        )
        .await?;
    let second_proof = encode_lookup(&tree.lookup(roster_label.clone()).await?.0)?;
    let d1_proof_next = encode_lookup(&tree.lookup(device_label1.clone()).await?.0)?;
    let d2_proof_next = encode_lookup(&tree.lookup(device_label2.clone()).await?.0)?;
    assert!(store
        .verify_package_set(ACCOUNT, checkpoint, &roster_proof, &all)
        .is_err()); // stale local checkpoint
    assert!(store
        .verify_package_set(ACCOUNT, next_checkpoint, &roster_proof, &all[..1])
        .is_err()); // stale roster proof
    store.accept_roster(ACCOUNT, &[], &second_proof)?;
    let current = vec![evidence(&d1, d1_proof_next.clone())];
    let set = store.verify_package_set(ACCOUNT, next_checkpoint, &second_proof, &current)?;
    assert_set(&set, next_checkpoint, 2, &[D1]);
    let stale_device = vec![evidence(&d1, d1_proof)];
    assert!(store
        .verify_package_set(ACCOUNT, next_checkpoint, &second_proof, &stale_device)
        .is_err()); // old device-key lookup proof
    assert!(store
        .verify_package_set(ACCOUNT, next_checkpoint, &second_proof, &all)
        .is_err()); // revoked D2 is extra
    let revoked_only = vec![evidence(&d2, d2_proof_next)];
    assert!(store
        .verify_package_set(ACCOUNT, next_checkpoint, &second_proof, &revoked_only)
        .is_err()); // revoked D2 cannot substitute for active D1

    let third = Roster::new(
        ACCOUNT,
        3,
        second.digest(),
        vec![
            Device::new(D1, d1.key, true)?,
            Device::new(D2, d2.key, true)?,
        ],
    )?;
    let (_, third_value) = third.publication(&root)?;
    let last_head = tree
        .publish(vec![(roster_label.clone(), third_value)])
        .await?;
    let last_checkpoint = Checkpoint {
        epoch: last_head.epoch(),
        root: last_head.hash(),
    };
    store
        .advance(
            next_checkpoint,
            last_checkpoint,
            &encode_consistency(
                &tree
                    .audit(next_checkpoint.epoch, last_checkpoint.epoch)
                    .await?,
            )?,
        )
        .await?;
    let third_proof = encode_lookup(&tree.lookup(roster_label).await?.0)?;
    store.accept_roster(ACCOUNT, &[], &third_proof)?;
    assert!(store
        .verify_package_set(ACCOUNT, last_checkpoint, &third_proof, &[])
        .is_err()); // valid zero-active roster is not a verified send package set

    Ok(())
}

#[tokio::test]
async fn queued_dm_checks_both_account_rosters_in_the_encrypted_sender_profile() -> Result<()> {
    queued_dm_trial(false).await
}

#[tokio::test]
async fn detached_revocation_applies_before_protected_handoff_and_survives_reopen() -> Result<()> {
    queued_dm_trial(true).await
}

async fn queued_dm_trial(revoke: bool) -> Result<()> {
    let _fixture = FIXTURE_LOCK.lock().expect("package fixture lock poisoned");
    use serde_json::json;
    const PEER: &str = "00000000-0000-4000-8000-000000000099";
    const MSG: &str = "00000000-0000-4000-8000-000000000010";
    const GROUP: &str = "00000000-0000-4000-8000-000000000033";
    let temp = tempfile::tempdir()?;
    let path = temp.path().join("sender");
    let sender = native_device(&path, D1)?;
    let receiver = native_device(&temp.path().join("receiver"), D2)?;
    let native = NativeClient::open(path.to_string_lossy().into_owned(), PASSWORD.into())
        .map_err(anyhow::Error::msg)?;
    let command = |value: serde_json::Value| {
        native
            .execute(value.to_string())
            .map_err(anyhow::Error::msg)
    };
    command(
        json!({"op":"pin","identity":D2,"public_key":B64.encode(receiver.key),"confirmed":true}),
    )?;
    command(json!({"op":"create","group":GROUP}))?;
    command(json!({"op":"add","group":GROUP,"keypackage":B64.encode(&receiver.package)}))?;
    let attempt: serde_json::Value = serde_json::from_str(&command(
        json!({"op":"queue","group":GROUP,"id":MSG,"text":"local roster check"}),
    )?)?;
    let mut dispatch = attempt.clone();
    dispatch["op"] = json!("dispatch_current");
    assert_eq!(
        serde_json::from_str::<serde_json::Value>(&command(dispatch.clone())?)?["current"],
        true
    );
    use akd::ecvrf::VRFKeyStorage;
    use securemesh_key_directory::writer::{DmRosterProofs, Writer};
    let writer_path = temp.path().join("writer");
    let writer = Writer::create(&writer_path, PASSWORD, HardCodedAkdVRF).await?;
    let roots = [41, 42].map(|seed| SigningKey::from_bytes(&[seed; 32]));
    let local = Roster::new(
        ACCOUNT,
        1,
        [0; 32],
        vec![Device::new(D1, sender.key, false)?],
    )?;
    let remote = Roster::new(
        PEER,
        1,
        [0; 32],
        vec![Device::new(D2, receiver.key, false)?],
    )?;
    let (a, av) = local.publication(&roots[0])?;
    let (b, bv) = remote.publication(&roots[1])?;
    let vrf = *HardCodedAkdVRF
        .get_vrf_public_key()
        .await
        .unwrap()
        .as_bytes();
    use securemesh_key_directory::witness::{Policy, Witness};
    let keys = [1, 2, 3, 4].map(|i| SigningKey::from_bytes(&[i; 32]));
    let public_keys = keys.each_ref().map(|k| k.verifying_key().to_bytes());
    let policy = Policy::new([8; 32], vrf, public_keys)?;
    use securemesh_key_directory::names;
    let mut rows = vec![(a.clone(), av), (b.clone(), bv)];
    rows.extend(names::publication(&policy, "bob", PEER, &roots[1], 1, 1)?);
    let initial = writer.checkpoint().await?;
    let head = writer.publish([1; 16], initial, rows).await?;
    drop(writer);
    let writer = Writer::open(&writer_path, PASSWORD, HardCodedAkdVRF).await?;
    let name = writer.name_evidence(&policy, "bob", false).await?;
    let (forward, reverse) = (name.forward, name.reverse);
    assert!(writer
        .dm_roster_proofs(initial, ACCOUNT, PEER)
        .await
        .is_err());
    assert!(writer
        .dm_roster_proofs(head, ACCOUNT, ACCOUNT)
        .await
        .is_err());
    let response = writer
        .dm_roster_proofs(head, ACCOUNT, PEER)
        .await?
        .encode_wire()?;
    assert!(DmRosterProofs::decode_wire(&response, initial).is_err());
    let evidence = DmRosterProofs::decode_wire(&response, head)?;
    let p1 = evidence.local.clone();
    let p2 = evidence.peer.clone();
    let mut store = Store::provision(&path, PASSWORD, D1, vrf, head)?;
    // A real pin made after queue selection blocks the generic transport
    // check, including a retry after reopening the encrypted profile.
    for client in [
        &native,
        &NativeClient::open(path.to_string_lossy().into_owned(), PASSWORD.into())
            .map_err(anyhow::Error::msg)?,
    ] {
        assert!(client.execute(dispatch.to_string()).is_err());
        let outbox = |request: serde_json::Value| -> Result<serde_json::Value> {
            Ok(serde_json::from_str(
                &client
                    .execute(request.to_string())
                    .map_err(anyhow::Error::msg)?,
            )?)
        };
        let held = outbox(json!({"op":"outbox","dispatch":true}))?;
        assert_eq!(held["messages"], json!([]));
        assert_eq!(held["heldGroups"], json!([GROUP]));
        assert_eq!(
            outbox(json!({"op":"outbox"}))?["messages"],
            json!([attempt.clone()])
        );
    }
    for (account, key, proof) in [(ACCOUNT, &roots[0], &p1), (PEER, &roots[1], &p2)] {
        store.pin_account_root(account, key.verifying_key().to_bytes())?;
        store.accept_roster(account, &[], proof)?;
    }
    let check = |group, msg, head, local, peer| {
        securemesh_key_directory::Client::from_pin(vrf, head)
            .check_queued_dm_rosters(&native, group, msg, local, peer)
    };
    check(GROUP, MSG, head, (ACCOUNT, &p1), (PEER, &p2))?;
    assert!(check(GROUP, MSG, head, (PEER, &p2), (ACCOUNT, &p1)).is_err());
    assert!(check(GROUP, MSG, head, (ACCOUNT, &p1), (ACCOUNT, &p1)).is_err());
    assert!(check(GROUP, MSG, head, (ACCOUNT, &p2), (PEER, &p1)).is_err());
    assert!(check("wrong-group", MSG, head, (ACCOUNT, &p1), (PEER, &p2)).is_err());

    let other_policy = Policy::new([9; 32], vrf, public_keys)?;
    let fresh = |policy: &Policy, head, peer_proof: &[u8]| {
        securemesh_key_directory::Client::from_pin(vrf, head).check_fresh_queued_dm_rosters(
            &native,
            policy,
            GROUP,
            MSG,
            (ACCOUNT, &p1),
            (PEER, peer_proof),
        )
    };
    assert!(fresh(&policy, head, &p2).is_err());
    store.enroll_witnesses(head, &policy)?;
    let mut witnesses = Vec::new();
    let mut observations = Vec::new();
    for slot in 0..3u8 {
        let w = Witness::provision(
            &temp.path().join(format!("w{slot}")),
            policy.clone(),
            slot,
            head,
        )?;
        observations.push(w.observe_current(&keys[usize::from(slot)])?);
        witnesses.push(w);
    }
    assert!(store
        .accept_checkpoint_freshness(&policy, &observations[..2])
        .is_err());
    assert!(fresh(&policy, head, &p2).is_err());
    store.accept_checkpoint_freshness(&policy, &observations)?;
    assert!(fresh(&policy, head, &p2).is_err());
    let owner_profile = |user: &str| {
        json!({
            "userId":user, "deviceId":D1, "trustState":"DEVICE_TRUSTED",
            "verifiedChats":{(GROUP):{"device":D2,"key":B64.encode(receiver.key),"name":"bob"}}
        })
    };
    let profile = |user: &str| command(json!({"op":"profile_put","profile":owner_profile(user)}));
    profile(ACCOUNT)?;
    assert!(store
        .bind_verified_dm(GROUP, &policy, PEER, &reverse, &forward, &p2)
        .is_err());
    assert!(store
        .bind_verified_dm(GROUP, &policy, PEER, &forward, &reverse, &p1)
        .is_err());
    for _ in 0..2 {
        store.bind_verified_dm(GROUP, &policy, PEER, &forward, &reverse, &p2)?;
    }
    profile(PEER)?;
    assert!(fresh(&policy, head, &p2).is_err());
    profile(ACCOUNT)?;
    fresh(&policy, head, &p2)?;
    let client = securemesh_key_directory::Client::from_pin(vrf, head);
    let cached = store.bound_dm_proofs(GROUP)?;
    assert_eq!((&cached.local, &cached.peer), (&p1, &p2));
    client.check_bound_queued_dm_attempt(
        &native,
        &store.enrolled_witness_policy()?,
        &attempt,
        &cached,
    )?;
    client.check_bound_queued_dm_attempt(&native, &policy, &attempt, &evidence)?;
    // A successful detached proof check cannot unlock a later proofless send.
    assert!(command(dispatch).is_err());
    let policy_info: serde_json::Value =
        serde_json::from_str(&command(json!({"op":"dispatch_policy"}))?)?;
    assert_eq!(policy_info["required"], true);
    let handle = policy_info["handle"].as_str().unwrap();
    // A second unlock of the same encrypted file cannot acquire the first
    // unlock's connection-local state or retain authority after its lock.
    let other_unlock = NativeClient::open(path.to_string_lossy().into_owned(), PASSWORD.into())
        .map_err(anyhow::Error::msg)?;
    let other: serde_json::Value = serde_json::from_str(
        &other_unlock
            .execute(json!({"op":"dispatch_policy"}).to_string())
            .map_err(anyhow::Error::msg)?,
    )?;
    let other_handle = other["handle"].as_str().unwrap();
    assert_ne!(other_handle, handle);
    securemesh_crypto::api::with_directory_profile(handle, |db| {
        db.execute_batch("CREATE TEMP TABLE kt_connection_control(value INTEGER)")?;
        Ok(())
    })?;
    securemesh_crypto::api::with_directory_profile(other_handle, |db| {
        let present: bool = db.query_row(
            "SELECT EXISTS(SELECT 1 FROM sqlite_temp_schema WHERE name='kt_connection_control')",
            [],
            |r| r.get(0),
        )?;
        assert!(!present);
        Ok(())
    })?;
    for (field, value) in [
        ("trustState", json!("DEVICE_PENDING_TRUST")),
        ("deviceId", json!(D2)),
        ("requiresEnrollment", json!(true)),
    ] {
        let mut blocked = owner_profile(ACCOUNT);
        blocked[field] = value;
        other_unlock
            .execute(json!({"op":"profile_put","profile":blocked}).to_string())
            .map_err(anyhow::Error::msg)?;
        let denial = Store::handoff_queued_dm(handle, &attempt, || {
            panic!("unauthorized witnessed owner reached transport")
        })
        .unwrap_err();
        assert_eq!(denial.to_string(), "trusted handoff owner required");
    }
    let mut enrolled = owner_profile(ACCOUNT);
    enrolled["requiresEnrollment"] = json!(true);
    enrolled["enrollmentVerified"] = json!(true);
    command(json!({"op":"profile_put","profile":enrolled}))?;
    other_unlock
        .execute(json!({"op":"lock"}).to_string())
        .map_err(anyhow::Error::msg)?;
    assert!(
        Store::handoff_queued_dm(other_handle, &attempt, || panic!("locked client wrote")).is_err()
    );
    drop(other_unlock);
    assert!(securemesh_crypto::api::with_directory_profile(other_handle, |_| Ok(())).is_err());
    let mut handed_off = false;
    Store::handoff_queued_dm(handle, &attempt, || {
        let writer = rusqlite::Connection::open(&path)?;
        writer.pragma_update(None, "key", PASSWORD)?;
        writer.busy_timeout(std::time::Duration::ZERO)?;
        let blocked = writer.execute_batch("BEGIN IMMEDIATE").unwrap_err();
        assert_eq!(
            blocked.sqlite_error_code(),
            Some(rusqlite::ErrorCode::DatabaseBusy)
        );
        handed_off = true;
        Ok(())
    })?;
    assert!(handed_off);
    profile(ACCOUNT)?;
    #[cfg(unix)]
    if let Some(dir) = std::env::var_os("SECUREMESH_KT_TRIAL_DIR") {
        use std::{fs, os::unix::fs::PermissionsExt};
        let dir = Path::new(&dir);
        anyhow::ensure!(
            dir.is_dir()
                && dir.metadata()?.permissions().mode() & 0o077 == 0
                && fs::read_dir(dir)?.next().is_none(),
            "private empty trial directory required"
        );
        let copy = rusqlite::Connection::open(&path)?;
        copy.pragma_update(None, "key", PASSWORD)?;
        copy.execute(
            "ATTACH DATABASE ? AS trial KEY ?",
            rusqlite::params![dir.join("profile.db").to_str().unwrap(), PASSWORD],
        )?;
        copy.query_row("SELECT sqlcipher_export('trial')", [], |_| Ok(()))?;
        // A previously valid, properly signed quorum has aged out while the
        // ciphertext was queued. Only the exported test profile is aged.
        use ed25519_dalek::Signer;
        use securemesh_key_directory::witness::{Observation, MAX_CHECKPOINT_AGE_SECS};
        let observed_at = std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)?
            .as_secs()
            - MAX_CHECKPOINT_AGE_SECS
            - 20;
        let old_statement = policy.observation_statement(head, observed_at);
        let old: Vec<_> = (0..3u8)
            .map(|slot| {
                Observation::from_signature(
                    slot,
                    head,
                    observed_at,
                    keys[usize::from(slot)].sign(&old_statement).to_bytes(),
                )
            })
            .collect();
        let stale_bundle = Observation::encode_set(&old)?;
        let fresh_bundle = Observation::encode_set(&observations)?;
        copy.execute(
            "UPDATE trial.kt_checkpoint_freshness SET observations=?,
            observed_at=?,valid_until=?",
            rusqlite::params![
                stale_bundle,
                i64::try_from(observed_at)?,
                i64::try_from(observed_at + MAX_CHECKPOINT_AGE_SECS)?
            ],
        )?;
        fs::write(dir.join("stale.bundle"), stale_bundle)?;
        fs::write(dir.join("fresh.bundle"), fresh_bundle)?;
        copy.execute_batch("DETACH DATABASE trial")?;
        fs::write(
            dir.join("fixture.json"),
            serde_json::to_vec(&json!({
                "passphrase":PASSWORD,"owner":D1,"vrf":B64.encode(vrf),"attempt":attempt,
            }))?,
        )?;
    }
    let mut damaged = response.clone();
    // Framing and anchor survive, but the embedded local AKD proof does not.
    let first_proof = response.len() - evidence.local.len() - evidence.peer.len();
    damaged[first_proof] = 0;
    let damaged = DmRosterProofs::decode_wire(&damaged, head)?;
    assert!(client
        .check_bound_queued_dm_attempt(&native, &policy, &attempt, &damaged)
        .is_err());
    let mut changed_attempt = attempt.clone();
    changed_attempt["ciphertext"] = json!("AA==");
    assert!(client
        .check_bound_queued_dm_attempt(&native, &policy, &changed_attempt, &evidence)
        .is_err());
    assert!(
        Store::handoff_queued_dm(handle, &changed_attempt, || panic!(
            "stale attempt was dispatched"
        ))
        .is_err()
    );
    let swapped = writer
        .dm_roster_proofs(head, PEER, ACCOUNT)
        .await?
        .encode_wire()?;
    let swapped = DmRosterProofs::decode_wire(&swapped, head)?;
    assert!(client
        .check_bound_queued_dm_attempt(&native, &policy, &attempt, &swapped)
        .is_err());
    assert!(fresh(&other_policy, head, &p2).is_err());
    let inspector = rusqlite::Connection::open(&path)?;
    inspector.pragma_update(None, "key", PASSWORD)?;
    let foreign_vrf = SigningKey::from_bytes(&[55; 32]).verifying_key().to_bytes();
    let foreign_policy = Policy::new([8; 32], foreign_vrf, public_keys)?;
    assert!(
        securemesh_key_directory::Client::from_pin(foreign_vrf, head)
            .check_fresh_queued_dm_rosters(
                &native,
                &foreign_policy,
                GROUP,
                MSG,
                (ACCOUNT, &p1),
                (PEER, &p2)
            )
            .is_err()
    );
    let clocks: i64 =
        inspector.query_row("SELECT COUNT(*) FROM kt_checkpoint_clock", [], |row| {
            row.get(0)
        })?;
    assert_eq!(clocks, 1);

    // Reset only the disposable profile's local bookkeeping to make the failed
    // roster check the sole operation capable of advancing its clock floor.
    inspector.execute("UPDATE kt_checkpoint_clock SET local_time=1", [])?;
    inspector.execute("UPDATE kt_checkpoint_freshness SET local_time=1", [])?;
    assert!(fresh(&policy, head, &p1).is_err());
    let floor: i64 =
        inspector.query_row("SELECT local_time FROM kt_checkpoint_clock", [], |row| {
            row.get(0)
        })?;
    assert!(floor > 1);
    fresh(&policy, head, &p2)?;

    let third_key = SigningKey::from_bytes(&[43; 32]).verifying_key().to_bytes();
    let updated = Roster::new(
        PEER,
        2,
        remote.digest(),
        if revoke {
            vec![Device::new(D2, receiver.key, true)?]
        } else {
            vec![
                Device::new(D2, receiver.key, false)?,
                Device::new(D3, third_key, false)?,
            ]
        },
    )?;
    let next_head = writer
        .publish([2; 16], head, vec![updated.publication(&roots[1])?])
        .await?;
    let consistency = writer.consistency(head.epoch, next_head.epoch).await?;
    let mut votes = Vec::new();
    for (w, key) in witnesses.iter_mut().zip(&keys) {
        votes.push(w.cosign(key, head, next_head, &consistency).await?);
    }
    let next = writer.dm_roster_proofs(next_head, ACCOUNT, PEER).await?;
    let (local_next, peer_next) = (next.local, next.peer);
    let update = WitnessedRosterUpdate {
        account: PEER,
        previous: head,
        checkpoint: next_head,
        consistency: &consistency,
        votes: &votes,
        intermediates: &[],
        proof: &peer_next,
    };
    let next_observations = witnesses
        .iter()
        .zip(&keys)
        .map(|(w, k)| w.observe_current(k))
        .collect::<Result<Vec<_>>>()?;
    if revoke {
        let later = Roster::new(
            PEER,
            3,
            updated.digest(),
            vec![Device::new(D2, receiver.key, true)?],
        )?;
        let later_head = writer
            .publish([3; 16], next_head, vec![later.publication(&roots[1])?])
            .await?;
        let later_proofs = writer.dm_roster_proofs(later_head, ACCOUNT, PEER).await?;
        let later_consistency = writer
            .consistency(next_head.epoch, later_head.epoch)
            .await?;
        let mut later_votes = Vec::new();
        for (w, key) in witnesses.iter_mut().zip(&keys) {
            later_votes.push(
                w.cosign(key, next_head, later_head, &later_consistency)
                    .await?,
            );
        }
        let future = WitnessedRosterUpdate {
            previous: next_head,
            checkpoint: later_head,
            consistency: &later_consistency,
            votes: &later_votes,
            proof: &later_proofs.peer,
            ..update
        };
        assert!(Store::receive_witnessed_roster(handle, future)
            .await
            .is_err());
        assert!(Store::receive_witnessed_roster(other_handle, update)
            .await
            .is_err());
        for invalid in [
            WitnessedRosterUpdate {
                votes: &votes[..2],
                ..update
            },
            WitnessedRosterUpdate {
                proof: &local_next,
                ..update
            },
            WitnessedRosterUpdate {
                proof: &p2,
                ..update
            },
        ] {
            assert!(Store::receive_witnessed_roster(handle, invalid)
                .await
                .is_err());
        }
        assert_eq!(store.checkpoint()?, head);
        Store::handoff_queued_dm(handle, &attempt, || Ok(()))?;
        for _ in 0..2 {
            let (observed, roster) = Store::receive_witnessed_roster(handle, update).await?;
            assert_eq!(observed, next_head);
            assert_eq!(roster.digest(), updated.digest());
            assert!(!roster.contains_active_key(D2, &receiver.key)?);
        }
        assert!(store.current_checkpoint_freshness(&policy).is_err());
        store.accept_roster(ACCOUNT, &[], &local_next)?;
        store.accept_checkpoint_freshness(&policy, &next_observations)?;
        assert!(
            Store::handoff_queued_dm(handle, &attempt, || panic!("revoked device wrote"))
                .unwrap_err()
                .to_string()
                .contains("peer has no active devices")
        );

        let reopened = NativeClient::open(path.to_string_lossy().into_owned(), PASSWORD.into())
            .map_err(anyhow::Error::msg)?;
        let policy_info: serde_json::Value = serde_json::from_str(
            &reopened
                .execute(json!({"op":"dispatch_policy"}).to_string())
                .map_err(anyhow::Error::msg)?,
        )?;
        let reopened_handle = policy_info["handle"].as_str().unwrap();
        assert_ne!(reopened_handle, handle);
        assert!(
            Store::handoff_queued_dm(reopened_handle, &attempt, || panic!(
                "reopened profile wrote"
            ))
            .unwrap_err()
            .to_string()
            .contains("peer has no active devices")
        );
        let reopened_store = Store::open(&path, PASSWORD, D1, vrf)?;
        assert_eq!(
            reopened_store.saved_roster(PEER)?.unwrap().digest(),
            updated.digest()
        );
        assert_eq!(
            serde_json::from_str::<serde_json::Value>(&command(
                json!({"op":"cursor","group":GROUP})
            )?)?["seq"],
            0
        );
        assert_eq!(
            serde_json::from_str::<serde_json::Value>(&command(
                json!({"op":"roster_state","group":GROUP})
            )?)?["members"]
                .as_array()
                .unwrap()
                .len(),
            2
        );
        assert_eq!(
            serde_json::from_str::<serde_json::Value>(&command(json!({"op":"outbox"}))?)?
                ["messages"],
            json!([attempt])
        );

        let (head, received) = Store::receive_witnessed_roster(reopened_handle, future).await?;
        assert_eq!(head, later_head);
        assert_eq!(received.digest(), later.digest());
        assert!(Store::receive_witnessed_roster(reopened_handle, update)
            .await
            .is_err());
        assert_eq!(
            reopened_store.saved_roster(PEER)?.unwrap().digest(),
            later.digest()
        );
        return Ok(());
    }
    store
        .advance_witnessed(head, next_head, &consistency, &policy, &votes)
        .await?;
    assert!(fresh(&policy, head, &p2).is_err());
    assert!(client
        .check_bound_queued_dm_attempt(&native, &policy, &attempt, &evidence)
        .is_err());
    assert!(Store::handoff_queued_dm(handle, &attempt, || panic!(
        "stale checkpoint was dispatched"
    ))
    .is_err());
    assert!(check(
        GROUP,
        MSG,
        next_head,
        (ACCOUNT, &local_next),
        (PEER, &peer_next)
    )
    .is_err());
    assert!(store.bound_dm_proofs(GROUP).is_err());
    store.accept_roster(PEER, &[], &peer_next)?;
    assert!(store.bound_dm_proofs(GROUP).is_err()); // local proof is still from the old head
    store.accept_roster(ACCOUNT, &[], &local_next)?;
    let cached = store.bound_dm_proofs(GROUP)?;
    assert_eq!(cached.checkpoint, next_head);
    assert_eq!((&cached.local, &cached.peer), (&local_next, &peer_next));
    assert!(check(
        GROUP,
        MSG,
        next_head,
        (ACCOUNT, &local_next),
        (PEER, &peer_next)
    )
    .is_err());
    assert!(check(GROUP, MSG, head, (ACCOUNT, &p1), (PEER, &p2)).is_err());
    // A denied protected write can race an earlier ACK. A read-only check on
    // this same unlocked profile recognizes only its complete saved envelope.
    let settled = |wire: &serde_json::Value| -> Result<bool> {
        let reply: serde_json::Value =
            serde_json::from_str(&command(json!({"op":"dispatch_settled","attempt":wire}))?)?;
        Ok(reply["alreadySaved"] == true)
    };
    assert!(!settled(&attempt)?);
    command(json!({"op":"saved","group":GROUP,"id":MSG,"seq":1}))?;
    assert!(settled(&attempt)?);
    for (field, value) in [
        ("ciphertext", json!("AA==")),
        ("epoch", json!(99)),
        ("kind", json!(3)),
        ("group", json!(D3)),
        ("id", json!(D3)),
        ("unexpected", json!(true)),
    ] {
        let mut changed = attempt.clone();
        changed[field] = value;
        assert!(!settled(&changed)?);
    }
    assert!(Store::handoff_queued_dm(handle, &attempt, || panic!("saved envelope wrote")).is_err());
    Ok(())
}
