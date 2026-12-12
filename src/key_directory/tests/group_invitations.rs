//! Pre-establishment consent only. Four real native keys; no sequential Add is
//! represented as a founding epoch1 group, and no transport is authorized.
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
    store::{GroupRosterProof, Store},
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
async fn exact_full_consent_real_native_devices_tamper_replay_expiry_and_restart() -> Result<()> {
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
    let rows = (0..3)
        .map(|i| rosters[i].publication(&roots[i]))
        .collect::<Result<Vec<_>>>()?;
    let labels: Vec<_> = rows.iter().map(|r| r.0.clone()).collect();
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
    let prefix = b"SecureMesh/group-founding/invitation/v1\0".len();
    let mut wrong_epoch = wire.clone();
    wrong_epoch[prefix + 32 + 32 + 8 + 32 + 2 + 7] = 2;
    assert!(FoundingInvitation::inspect_unverified(&wrong_epoch).is_err());
    let mut wrong_role = wire.clone();
    wrong_role[prefix + 164 + 16] = 9;
    assert!(FoundingInvitation::inspect_unverified(&wrong_role).is_err());
    let display = FoundingInvitation::inspect_unverified(&wire)?;
    assert_eq!(display["verified"], false);
    assert_eq!(display["epoch"], 1);
    assert_eq!(display["accounts"].as_array().unwrap().len(), 3);

    let accept = |p: &FoundingInvitation| {
        (0..3)
            .map(|i| p.acceptance(&id(100 + i), &roots[i]))
            .collect::<Result<Vec<_>>>()
    };
    let accepts = accept(&proposal)?;
    let store = &stores[0];
    let mut foreign_head = head;
    foreign_head.root[0] ^= 1;
    let foreign = FoundingInvitation::new(
        &id(200),
        &id(201),
        vrf,
        foreign_head,
        now - 1,
        now + 600,
        &id(100),
        &id(1),
        audience(&keys, "valid")?,
    )?;
    assert!(store
        .consent_founding_group(
            &foreign.sign(&roots[0]),
            &accept(&foreign)?,
            &policy,
            &proofs
        )
        .is_err());
    cmd(
        &native[0],
        json!({"op":"profile_put","profile":{"userId":id(101),"deviceId":id(1),"trustState":"DEVICE_TRUSTED"}}),
    )?;
    assert!(store
        .consent_founding_group(&wire, &accepts, &policy, &proofs)
        .is_err());
    cmd(
        &native[0],
        json!({"op":"profile_put","profile":{"userId":id(100),"deviceId":id(1),"trustState":"DEVICE_TRUSTED"}}),
    )?;

    assert!(store
        .consent_founding_group(&wire, &accepts[..2], &policy, &proofs)
        .is_err());
    assert!(store
        .consent_founding_group(&wire, &accepts, &policy, &proofs[..2])
        .is_err());
    assert!(store
        .consent_founding_group(&proposal.sign(&roots[1]), &accepts, &policy, &proofs)
        .is_err());
    let mut bad_accepts = accepts.clone();
    bad_accepts[1] = proposal.acceptance(&id(101), &roots[0])?;
    assert!(store
        .consent_founding_group(&wire, &bad_accepts, &policy, &proofs)
        .is_err());
    bad_accepts = accepts.clone();
    bad_accepts.swap(0, 1);
    assert!(store
        .consent_founding_group(&wire, &bad_accepts, &policy, &proofs)
        .is_err());
    for offset in [0, 45, wire.len() - 1] {
        let mut changed = wire.clone();
        changed[offset] ^= 1;
        assert!(store
            .consent_founding_group(&changed, &accepts, &policy, &proofs)
            .is_err());
    }
    let mut truncated = wire.clone();
    truncated.pop();
    assert!(store
        .consent_founding_group(&truncated, &accepts, &policy, &proofs)
        .is_err());
    let mut trailing = wire.clone();
    trailing.push(0);
    assert!(store
        .consent_founding_group(&trailing, &accepts, &policy, &proofs)
        .is_err());
    assert!(store
        .consent_founding_group(&vec![0; 8193], &accepts, &policy, &proofs)
        .is_err());
    let wrong_key = make(200, 201, now - 1, now + 600, "wrong_key")?;
    assert!(store
        .consent_founding_group(
            &wrong_key.sign(&roots[0]),
            &accept(&wrong_key)?,
            &policy,
            &proofs
        )
        .is_err());
    let expired = make(200, 201, now - 100, now - 10, "valid")?;
    assert!(store
        .consent_founding_group(
            &expired.sign(&roots[0]),
            &accept(&expired)?,
            &policy,
            &proofs
        )
        .is_err());
    let future = make(200, 201, now + 100, now + 200, "valid")?;
    assert!(store
        .consent_founding_group(&future.sign(&roots[0]), &accept(&future)?, &policy, &proofs)
        .is_err());
    let swapped = vec![
        Audience::new(&id(100), Role::Owner, vec![(id(1), keys[0])])?,
        Audience::new(
            &id(101),
            Role::Member,
            vec![(id(2), keys[1]), (id(3), keys[2])],
        )?,
        Audience::new(&id(102), Role::Member, vec![(id(4), keys[3])])?,
    ];
    let wrong_owner = FoundingInvitation::new(
        &id(200),
        &id(201),
        vrf,
        head,
        now - 1,
        now + 600,
        &id(100),
        &id(1),
        swapped,
    )?;
    assert!(store
        .consent_founding_group(
            &wrong_owner.sign(&roots[0]),
            &accept(&wrong_owner)?,
            &policy,
            &proofs
        )
        .is_err());
    // All four devices independently authorize exactly the same account/role/audience proposal.
    for s in &stores {
        s.consent_founding_group(&wire, &accepts, &policy, &proofs)?;
        s.consent_founding_group(&wire, &accepts, &policy, &proofs)?;
    }
    // Even new valid signatures from every root cannot silently revise accepted roles.
    let roles = make(200, 202, now - 1, now + 600, "role")?;
    assert!(store
        .consent_founding_group(&roles.sign(&roots[0]), &accept(&roles)?, &policy, &proofs)
        .is_err());
    // An invitation nonce is one-use across groups, including fully re-signed proposals.
    let nonce_reuse = make(202, 201, now - 1, now + 600, "valid")?;
    assert!(store
        .consent_founding_group(
            &nonce_reuse.sign(&roots[0]),
            &accept(&nonce_reuse)?,
            &policy,
            &proofs
        )
        .is_err());
    let another = make(202, 203, now - 1, now + 600, "valid")?;
    assert!(store
        .consent_founding_group(&another.sign(&roots[0]), &accepts, &policy, &proofs)
        .is_err());
    store.consent_founding_group(
        &another.sign(&roots[0]),
        &accept(&another)?,
        &policy,
        &proofs,
    )?;
    // A once-saved valid acceptance must not bypass expiry on an exact replay.
    let clock = std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)?
        .as_secs();
    let short = make(204, 205, clock, clock + 2, "valid")?;
    let short_wire = short.sign(&roots[0]);
    let short_accept = accept(&short)?;
    store.consent_founding_group(&short_wire, &short_accept, &policy, &proofs)?;
    std::thread::sleep(std::time::Duration::from_secs(3));
    let error = store
        .consent_founding_group(&short_wire, &short_accept, &policy, &proofs)
        .unwrap_err();
    assert!(error.to_string().contains("not currently valid"));
    // No implicit MLS creation, Add, queue or transport authority.
    assert!(native[0]
        .execute(
            json!({"op":"queue","group":id(200),"id":id(250),"text":"must not leave"}).to_string()
        )
        .is_err());
    drop(stores);
    let reopened = Store::open(&temp.path().join("d0"), PASSWORD, &id(1), vrf)?;
    reopened.consent_founding_group(&wire, &accepts, &policy, &proofs)?;
    assert!(reopened
        .consent_founding_group(&roles.sign(&roots[0]), &accept(&roles)?, &policy, &proofs)
        .is_err());
    // Persisted consent is not a cache bypass: re-open rejects a stale/mismatched proof too.
    let saved = proofs[2].proof.clone();
    proofs[2].proof = proofs[1].proof.clone();
    assert!(reopened
        .consent_founding_group(&wire, &accepts, &policy, &proofs)
        .is_err());
    proofs[2].proof = saved;
    // A real directory successor revokes device2. Saved consent at the old
    // checkpoint cannot become a revocation/freshness bypass.
    let revoked = Roster::new(
        &id(100),
        2,
        rosters[0].digest(),
        vec![
            Device::new(&id(1), keys[0], false)?,
            Device::new(&id(2), keys[1], true)?,
        ],
    )?;
    let published = tree.publish(vec![revoked.publication(&roots[0])?]).await?;
    let next = Checkpoint {
        epoch: published.epoch(),
        root: published.hash(),
    };
    let consistency =
        securemesh_key_directory::encode_consistency(&tree.audit(head.epoch, next.epoch).await?)?;
    drop(reopened);
    let mut reopened = Store::open(&temp.path().join("d0"), PASSWORD, &id(1), vrf)?;
    let mut votes = Vec::new();
    for (w, k) in witnesses.iter_mut().zip(&witness_keys) {
        votes.push(w.cosign(k, head, next, &consistency).await?);
    }
    reopened
        .advance_witnessed(head, next, &consistency, &policy, &votes)
        .await?;
    let observations = witnesses
        .iter()
        .zip(&witness_keys)
        .map(|(w, k)| w.observe_current(k))
        .collect::<Result<Vec<_>>>()?;
    reopened.accept_checkpoint_freshness(&policy, &observations)?;
    let proof = encode_lookup(&tree.lookup(labels[0].clone()).await?.0)?;
    reopened.accept_roster(&id(100), &[], &proof)?;
    let mut current_proofs = Vec::new();
    for i in 0..3 {
        current_proofs.push(GroupRosterProof {
            account: id(100 + i),
            proof: encode_lookup(&tree.lookup(labels[i].clone()).await?.0)?,
        });
    }
    let revoked_inviter = FoundingInvitation::new(
        &id(206),
        &id(207),
        vrf,
        next,
        now - 1,
        now + 600,
        &id(100),
        &id(2),
        audience(&keys, "valid")?,
    )?;
    let error = reopened
        .consent_founding_group(
            &revoked_inviter.sign(&roots[0]),
            &accept(&revoked_inviter)?,
            &policy,
            &current_proofs,
        )
        .unwrap_err();
    assert!(error.to_string().contains("differs from active roster"));

    assert!(reopened
        .consent_founding_group(&wire, &accepts, &policy, &proofs)
        .is_err());
    Ok(())
}

#[test]
fn roles_canonical_sets_and_lifetime_are_bounded() -> Result<()> {
    let keys = (1..=5)
        .map(|n| SigningKey::from_bytes(&[n; 32]).verifying_key().to_bytes())
        .collect::<Vec<_>>();
    let base = |a, inviter: &str, device: &str, expires| {
        FoundingInvitation::new(
            &id(200),
            &id(201),
            [8; 32],
            Checkpoint {
                epoch: 1,
                root: [9; 32],
            },
            10,
            expires,
            inviter,
            device,
            a,
        )
    };
    assert!(base(audience(&keys, "valid")?, &id(101), &id(3), 20).is_err());
    assert!(base(audience(&keys, "valid")?, &id(100), &id(4), 20).is_err());
    assert!(base(audience(&keys, "valid")?, &id(100), &id(1), 10 + 86401).is_err());
    let mut a = audience(&keys, "valid")?;
    a.swap(0, 1);
    assert!(base(a, &id(100), &id(1), 20).is_err());
    let mut a = audience(&keys, "valid")?;
    a[1] = Audience::new(&id(101), Role::Owner, vec![(id(3), keys[2])])?;
    assert!(base(a, &id(100), &id(1), 20).is_err());
    let mut a = audience(&keys, "valid")?;
    a[2] = Audience::new(&id(102), Role::Member, vec![(id(3), keys[3])])?;
    assert!(base(a, &id(100), &id(1), 20).is_err());
    Ok(())
}
