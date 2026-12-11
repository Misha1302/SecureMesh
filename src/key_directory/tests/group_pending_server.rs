//! Real authenticated server admission plus existing signed-consent/KT pipeline.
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
use sha2::{Digest, Sha256};
static CONFIG: std::sync::OnceLock<serde_json::Value> = std::sync::OnceLock::new();
fn id(n: usize) -> String {
    CONFIG.get().unwrap()["ids"][n.to_string()]
        .as_str()
        .unwrap()
        .into()
}
fn server(request: serde_json::Value) -> Result<serde_json::Value> {
    use std::io::Write;
    let cfg = CONFIG.get().unwrap();
    let mut child = std::process::Command::new(cfg["python"].as_str().unwrap())
        .arg(cfg["bridge"].as_str().unwrap())
        .arg("--request")
        .arg(std::env::var("SECUREMESH_FOUNDING_FIXTURE")?)
        .stdin(std::process::Stdio::piped())
        .stdout(std::process::Stdio::piped())
        .stderr(std::process::Stdio::piped())
        .spawn()?;
    child
        .stdin
        .take()
        .unwrap()
        .write_all(serde_json::to_string(&request)?.as_bytes())?;
    let out = child.wait_with_output()?;
    anyhow::ensure!(
        out.status.success(),
        "server bridge failed: {}",
        String::from_utf8_lossy(&out.stderr)
    );
    Ok(serde_json::from_slice(&out.stdout)?)
}
fn cmd(native: &NativeClient, value: serde_json::Value) -> Result<serde_json::Value> {
    Ok(serde_json::from_str(
        &native
            .execute(value.to_string())
            .map_err(anyhow::Error::msg)?,
    )?)
}
fn audience(keys: &[[u8; 32]], owner_account: usize) -> Result<Vec<Audience>> {
    let mut owner = vec![(id(1), keys[0]), (id(2), keys[1])];
    owner.sort_by(|a, b| a.0.cmp(&b.0));
    let mut accounts = vec![
        (
            id(100),
            if owner_account == 0 {
                Role::Owner
            } else {
                Role::Member
            },
            owner,
        ),
        (
            id(101),
            if owner_account == 1 {
                Role::Owner
            } else {
                Role::Member
            },
            vec![(id(3), keys[2])],
        ),
        (id(102), Role::Member, vec![(id(4), keys[3])]),
    ];
    accounts.sort_by(|a, b| a.0.cmp(&b.0));
    accounts
        .into_iter()
        .map(|(id, role, devices)| Audience::new(&id, role, devices))
        .collect()
}

#[tokio::test]
#[ignore = "requires disposable HTTPS/PG registration and enrolled-device fixture"]
async fn real_pending_server_establishment_without_delivery_authority() -> Result<()> {
    CONFIG
        .set(serde_json::from_slice(&std::fs::read(std::env::var(
            "SECUREMESH_FOUNDING_FIXTURE",
        )?)?)?)
        .map_err(|_| anyhow::anyhow!("duplicate config"))?;
    let config = CONFIG.get().unwrap();
    let temp = tempfile::tempdir()?;
    let mut native = Vec::new();
    let mut keys = Vec::new();
    for i in 0..5 {
        let d = &config["devices"][i];
        native.push(
            NativeClient::open(
                d["path"].as_str().unwrap().into(),
                d["password"].as_str().unwrap().into(),
            )
            .map_err(anyhow::Error::msg)?,
        );
        keys.push(<[u8; 32]>::try_from(B64.decode(d["key"].as_str().unwrap())?).unwrap());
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
    let mut own_indices = vec![0usize, 1];
    own_indices.sort_by_key(|i| id(i + 1));
    let devices = [
        own_indices
            .iter()
            .map(|i| Device::new(&id(i + 1), keys[*i], false))
            .collect::<Result<Vec<_>>>()?,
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
            std::path::Path::new(config["devices"][i]["path"].as_str().unwrap()),
            config["devices"][i]["password"].as_str().unwrap(),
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
    let make = |group: usize, invitation: usize, issued: u64, expires: u64, _case: &str| {
        FoundingInvitation::new(
            &id(group),
            &id(invitation),
            vrf,
            head,
            issued,
            expires,
            &id(100),
            &id(1),
            audience(&keys, 0)?,
        )
    };
    let proposal = make(200, 201, now - 1, now + 600, "valid")?;
    let wire = proposal.sign(&roots[0]);

    let mut account_indices = vec![0usize, 1, 2];
    account_indices.sort_by_key(|i| id(100 + i));
    let accepts = account_indices
        .into_iter()
        .map(|i| proposal.acceptance(&id(100 + i), &roots[i]))
        .collect::<Result<Vec<_>>>()?;
    for store in &stores {
        store.consent_founding_group(&wire, &accepts, &policy, &proofs)?;
    }
    let expired = make(806, 807, now - 120, now - 60, "expired signed invitation")?;
    assert_eq!(
        server(json!({"device":0,"path":"/v1/group-foundings",
        "body":{"invitation":B64.encode(expired.sign(&roots[0]))},"expected":400}))?["code"],
        "INVALID_FOUNDING_INPUT"
    );
    // Fill the creator's actual pending budget through HTTPS, without any
    // recipient consent. Age only the pair-rate counter to isolate storage
    // capacity; this is not a claim that the daily anti-spam limit is bypassed.
    for n in 0..64 {
        let spam = make(600 + n * 2, 601 + n * 2, now - 1, now + 600, "unaccepted")?;
        server(json!({"device":0,"path":"/v1/group-foundings",
            "body":{"invitation":B64.encode(spam.sign(&roots[0]))},"expected":201}))?;
        if (n + 1) % 4 == 0 {
            server(json!({"fault":"age_proposals"}))?;
        }
    }
    let over = make(800, 801, now - 1, now + 600, "over")?;
    assert_eq!(
        server(json!({"device":0,"path":"/v1/group-foundings",
        "body":{"invitation":B64.encode(over.sign(&roots[0]))},"expected":429}))?["code"],
        "FOUNDING_LIMIT"
    );
    let victim = FoundingInvitation::new(
        &id(802),
        &id(803),
        vrf,
        head,
        now - 1,
        now + 600,
        &id(101),
        &id(3),
        audience(&keys, 1)?,
    )?;
    server(json!({"device":2,"path":"/v1/group-foundings",
        "body":{"invitation":B64.encode(victim.sign(&roots[1]))},"expected":201}))?;
    // Expired proposal cleanup frees the owning creator's budget only.
    server(json!({"fault":"expire_unaccepted"}))?;
    let route = format!("/v1/group-foundings/{}", id(201));
    server(json!({"device":4,"path":route,"expected":404}))?;
    server(
        json!({"device":1,"path":"/v1/group-foundings","body":{"invitation":B64.encode(&wire)},"expected":403}),
    )?;
    server(
        json!({"device":0,"path":"/v1/group-foundings","body":{"invitation":B64.encode(&wire)},"expected":201}),
    )?;
    server(
        json!({"device":0,"path":"/v1/group-foundings","body":{"invitation":B64.encode(&wire)}}),
    )?;
    server(json!({"device":4,"path":route,"expected":404}))?;
    assert_eq!(
        server(
            json!({"device":0,"path":format!("{route}/establish-pending"),
        "body":{"prepared":{"oversizedUnknownField":"x".repeat(150000)}},"expected":400})
        )?["code"],
        "INVALID_FOUNDING_INPUT"
    );
    server(json!({"device":0,"path":format!("{route}/lease"),"body":{},"expected":409}))?;
    let mut packages = Vec::new();
    for i in 1..4 {
        let package = stores[i].offer_founding_group(&id(200), &id(300 + i), &policy, &proofs)?;
        let body = json!({"leaseId":package.binding.lease,"payload":B64.encode(&package.keypackage),"digest":B64.encode(proposal.digest()),"transcriptHash":B64.encode(Sha256::digest(&wire))});
        server(json!({"device":i,"path":format!("{route}/offer"),"body":body,"expected":201}))?;
        server(json!({"device":i,"path":format!("{route}/offer"),"body":body}))?;
        let mut changed = body.clone();
        changed["leaseId"] = json!(id(400 + i));
        server(json!({"device":i,"path":format!("{route}/offer"),"body":changed,"expected":409}))?;
        packages.push(FoundingPackageEvidence {
            account: id(if i < 2 { 100 } else { 99 + i }),
            package,
            proof: encode_lookup(&tree.lookup(device_labels[i].clone()).await?.0)?,
        });
    }
    let leased = server(json!({"device":0,"path":format!("{route}/lease"),"body":{}}))?;
    assert_eq!(leased["packages"].as_array().unwrap().len(), 3);
    for package in &mut packages {
        let remote = leased["packages"]
            .as_array()
            .unwrap()
            .iter()
            .find(|r| r["device"] == package.package.binding.device)
            .unwrap();
        assert_eq!(remote["lease"], package.package.binding.lease);
        assert_eq!(
            remote["reference"],
            B64.encode(package.package.binding.reference)
        );
        package.package.keypackage = B64.decode(remote["keypackage"].as_str().unwrap())?;
    }
    let prepared = stores[0].prepare_founding_group(&id(200), &policy, &proofs, &packages)?;
    let mut tampered = serde_json::to_value(&prepared)?;
    tampered["signature"][0] = json!(prepared.signature[0] ^ 1);
    server(
        json!({"device":0,"path":format!("{route}/establish-pending"),"body":{"prepared":tampered},"expected":400}),
    )?;
    server(
        json!({"device":1,"path":format!("{route}/establish-pending"),"body":{"prepared":prepared},"expected":403}),
    )?;
    server(json!({"fault":"install"}))?;
    assert_eq!(
        server(
            json!({"device":0,"path":format!("{route}/establish-pending"),"body":{"prepared":prepared},"expected":503}),
        )?["code"],
        "STORAGE_UNAVAILABLE"
    );
    assert!(server(json!({"device":0,"path":route}))?["prepared"].is_null());
    server(json!({"fault":"remove"}))?;
    let request = json!({"device":0,"path":format!("{route}/establish-pending"),"body":{"prepared":prepared},"expected":[200,201]});
    let one = request.clone();
    let two = request.clone();
    let a = std::thread::spawn(move || server(one));
    let b = std::thread::spawn(move || server(two));
    let a = a.join().unwrap()?;
    let b = b.join().unwrap()?;
    assert_ne!(a["alreadyCommitted"], b["alreadyCommitted"]);
    // Committed exact Welcome recovery must outlive the short allocation lease;
    // the invitation itself and every current account/device remain mandatory.
    server(json!({"fault":"expire_leases"}))?;
    server(json!({"fault":"restart"}))?;
    assert!(server(request)?["alreadyCommitted"].as_bool().unwrap());
    for i in 1..4 {
        let remote = server(json!({"device":i,"path":route}))?;
        let received: securemesh_key_directory::store::FoundingPrepared =
            serde_json::from_str(remote["prepared"].as_str().unwrap())?;
        assert_eq!(received, prepared);
        stores[i].join_founding_group(&id(200), &policy, &proofs, &received)?;
        let roster = cmd(&native[i], json!({"op":"roster_state","group":id(200)}))?;
        assert_eq!(roster["epoch"], 1);
        assert_eq!(roster["members"].as_array().unwrap().len(), 4);
    }
    let queued = cmd(
        &native[0],
        json!({"op":"queue","group":id(200),"id":id(500),"text":"pending is not dispatch authority"}),
    )?;
    server(
        json!({"device":0,"path":"/v1/messages","body":{"conversationId":id(200),"clientMessageId":queued["id"],"mlsEpoch":queued["epoch"],"envelopeKind":1,"ciphertext":queued["ciphertext"]},"expected":403}),
    )?;
    assert_eq!(server(json!({"fault":"no_delivery"}))?["result"], "0");
    for i in 1..4 {
        assert_eq!(
            cmd(
                &native[i],
                json!({"op":"process","group":id(200),"ciphertext":queued["ciphertext"]})
            )?["text"],
            "pending is not dispatch authority"
        );
    }
    server(json!({"fault":"expire"}))?;
    assert_eq!(
        server(json!({"device":0,"path":format!("{route}/lease"),"body":{},"expected":409}))?
            ["code"],
        "FOUNDING_CHANGED_OR_EXPIRED"
    );
    let after_expiry = make(804, 805, now - 1, now + 600, "after expiry")?;
    server(json!({"device":0,"path":"/v1/group-foundings",
        "body":{"invitation":B64.encode(after_expiry.sign(&roots[0]))},"expected":201}))?;
    assert_eq!(
        server(json!({"fault":"reserved_after_cleanup"}))?["result"],
        "3"
    );
    assert_eq!(
        server(json!({"fault":"prepared_after_cleanup"}))?["result"],
        "0"
    );
    let route = format!("/v1/group-foundings/{}", id(805));
    server(
        json!({"device":0,"path":format!("/v1/devices/{}",id(2)),"method":"DELETE","expected":204}),
    )?;
    assert_eq!(
        server(json!({"device":0,"path":route,"expected":409}))?["code"],
        "FOUNDING_ROSTER_CHANGED"
    );
    server(json!({"device":1,"path":route,"expected":401}))?;
    server(json!({"fault":"remove_account","device":2}))?;
    assert_eq!(server(json!({"fault":"pending_count"}))?["result"], "0");
    server(json!({"device":0,"path":route,"expected":404}))?;
    Ok(())
}
