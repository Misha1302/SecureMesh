//! Real authenticated server admission plus existing signed-consent/KT pipeline.
use akd::{
    ecvrf::HardCodedAkdVRF,
    storage::{memory::AsyncInMemoryDatabase, StorageManager},
    AzksParallelismConfig, Directory, WhatsAppV1Configuration,
};
use anyhow::Result;
use base64::{engine::general_purpose::STANDARD as B64, Engine};
use ed25519_dalek::{Signer, SigningKey};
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
async fn real_group_activation_and_guarded_text() -> Result<()> {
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
    let proposal = make(200, 201, now - 1, now + 180, "valid")?;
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
        if i == 1 {
            let info = cmd(&native[i], json!({"op":"dispatch_policy"}))?;
            let token = info["handle"].as_str().unwrap();
            securemesh_crypto::api::with_directory_profile(token, |db| {
                db.execute_batch("CREATE TRIGGER test_receipt_abort BEFORE INSERT ON app_meta WHEN NEW.key LIKE 'founding-receipt:%' BEGIN SELECT RAISE(ABORT,'injected receipt persistence failure'); END")?;
                Ok(())
            })?;
            assert!(stores[i]
                .join_founding_group_with_receipt(&id(200), &policy, &proofs, &received)
                .is_err());
            assert!(cmd(&native[i], json!({"op":"roster_state","group":id(200)})).is_err());
            securemesh_crypto::api::with_directory_profile(token, |db| {
                db.execute_batch("DROP TRIGGER test_receipt_abort")?;
                Ok(())
            })?;
        }
        let receipt =
            stores[i].join_founding_group_with_receipt(&id(200), &policy, &proofs, &received)?;
        assert_eq!(
            receipt,
            stores[i].join_founding_group_with_receipt(&id(200), &policy, &proofs, &received)?
        );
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
    let info = cmd(&native[0], json!({"op":"dispatch_policy"}))?;
    let handle = info["handle"].as_str().unwrap();
    assert!(Store::handoff_queued_group(handle, &queued, || panic!("pending wrote")).is_err());
    server(json!({"device":0,"path":format!("{route}/activate"),"body":{},"expected":409}))?;
    let mut receipts = Vec::new();
    for i in 0..4 {
        let receipt = stores[i].founding_join_receipt(&id(200), &policy, &proofs, &prepared)?;
        let mut bad = serde_json::to_value(&receipt)?;
        bad["signature"][0] = json!(receipt.signature[0] ^ 1);
        server(
            json!({"device":i,"path":format!("{route}/join-receipt"),"body":{"receipt":bad},"expected":400}),
        )?;
        server(
            json!({"device":(i+1)%4,"path":format!("{route}/join-receipt"),"body":{"receipt":receipt},"expected":403}),
        )?;
        server(
            json!({"device":i,"path":format!("{route}/join-receipt"),"body":{"receipt":receipt}}),
        )?;
        receipts.push(receipt);
        if i < 3 {
            server(
                json!({"device":0,"path":format!("{route}/activate"),"body":{},"expected":409}),
            )?;
        }
    }
    server(json!({"fault":"install_activation"}))?;
    assert_eq!(
        server(json!({"device":0,"path":format!("{route}/activate"),"body":{},"expected":503}))?
            ["code"],
        "STORAGE_UNAVAILABLE"
    );
    assert_eq!(server(json!({"fault":"no_delivery"}))?["result"], "0");
    server(json!({"device":0,"path":format!("{route}/activation"),"expected":404}))?;
    server(json!({"fault":"remove_activation"}))?;
    let one = json!({"device":0,"path":format!("{route}/activate"),"body":{}});
    let two = one.clone();
    let a = std::thread::spawn(move || server(one));
    let b = std::thread::spawn(move || server(two));
    let a = a.join().unwrap()?;
    let b = b.join().unwrap()?;
    assert_ne!(a["alreadyCommitted"], b["alreadyCommitted"]);
    assert_eq!(a["certificate"], b["certificate"]);
    let active = if a["alreadyCommitted"] == false { a } else { b };
    assert_eq!(active["active"], true);
    assert_eq!(active["alreadyCommitted"], false);
    let certificate: securemesh_key_directory::store::FoundingActivation =
        serde_json::from_value(active["certificate"].clone())?;
    for i in 0..4 {
        stores[i].accept_founding_activation(&certificate, &policy, &proofs)?;
        stores[i].accept_founding_activation(&certificate, &policy, &proofs)?;
    }
    let mut changed = certificate.clone();
    changed.receipts.pop();
    assert!(stores[0]
        .accept_founding_activation(&changed, &policy, &proofs)
        .is_err());
    server(json!({"fault":"restart"}))?;
    assert_eq!(
        server(json!({"device":0,"path":format!("{route}/activate"),"body":{}}))?
            ["alreadyCommitted"],
        true
    );
    server(json!({"device":4,"path":format!("{route}/activation"),"expected":403}))?;
    // Real ready socket handoff under the SQLCipher gate. This lab-only HTTP
    // listener carries synthetic credentials/ciphertext, not production TLS evidence.
    let message = cmd(
        &native[0],
        json!({"op":"queue","group":id(200),"id":id(501),"text":"activated encrypted three-account group"}),
    )?;
    let mut changed = message.clone();
    changed["ciphertext"] = json!("bad");
    assert!(Store::handoff_queued_group(handle, &changed, || panic!("changed wrote")).is_err());
    let mutation = cmd(
        &native[0],
        json!({"op":"edit_queue","group":id(200),"id":id(504),"target":{"id":message["id"],"sender":id(1)},"text":"unsupported group edit"}),
    )?;
    securemesh_crypto::api::with_directory_profile(handle, |db| {
        let tx =
            rusqlite::Transaction::new_unchecked(db, rusqlite::TransactionBehavior::Immediate)?;
        securemesh_crypto::api::queued_dispatch_in_transaction(
            &tx,
            &id(200),
            mutation["id"].as_str().unwrap(),
        )?;
        tx.commit()?;
        Ok(())
    })?;
    assert!(Store::handoff_queued_group(handle, &mutation, || panic!(
        "non-text group mutation wrote"
    ))
    .is_err());
    cmd(
        &native[0],
        json!({"op":"attachment_prepare","group":id(200),"id":id(505),"name":"lab.txt","media":"file","data":"QUJD"}),
    )?;
    let attachment = cmd(
        &native[0],
        json!({"op":"attachment_queue","group":id(200),"id":id(505)}),
    )?;
    securemesh_crypto::api::with_directory_profile(handle, |db| {
        let tx =
            rusqlite::Transaction::new_unchecked(db, rusqlite::TransactionBehavior::Immediate)?;
        securemesh_crypto::api::queued_dispatch_in_transaction(
            &tx,
            &id(200),
            attachment["id"].as_str().unwrap(),
        )?;
        tx.commit()?;
        Ok(())
    })?;
    assert!(
        Store::handoff_queued_group(handle, &attachment, || panic!("attachment wrote"))
            .unwrap_err()
            .to_string()
            .contains("unsupported group application payload")
    );
    Store::attached_accept_founding_activation(handle, &certificate)?;
    Store::handoff_queued_group(handle, &message, || Ok(()))?;
    // Controlled persisted historical evidence: real signatures at an expired
    // observation time, not a claim that the wall clock aged five minutes.
    let stale_at = std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)?
        .as_secs()
        - 301;
    let stale = witness_keys
        .iter()
        .take(3)
        .enumerate()
        .map(|(i, k)| {
            securemesh_key_directory::witness::Observation::from_signature(
                i as u8,
                head,
                stale_at,
                k.sign(&policy.observation_statement(head, stale_at))
                    .to_bytes(),
            )
        })
        .collect::<Vec<_>>();
    let stale_wire = securemesh_key_directory::witness::Observation::encode_set(&stale)?;
    securemesh_crypto::api::with_directory_profile(handle, |db| {
        db.execute(
            "UPDATE kt_checkpoint_freshness SET observations=?1,observed_at=?2,valid_until=?3",
            rusqlite::params![
                stale_wire,
                i64::try_from(stale_at)?,
                i64::try_from(stale_at + 300)?
            ],
        )?;
        Ok(())
    })?;
    assert!(Store::handoff_queued_group(handle, &message, || panic!(
        "expired witness evidence wrote"
    ))
    .is_err());
    let refreshed = witnesses
        .iter()
        .zip(&witness_keys)
        .map(|(w, k)| w.observe_current(k))
        .collect::<Result<Vec<_>>>()?;
    stores[0].accept_checkpoint_freshness(&policy, &refreshed)?;
    Store::handoff_queued_group(handle, &message, || Ok(()))?;
    // Contact blocking stops new invitations; existing conversations stay usable.
    server(json!({"fault":"block"}))?;
    let body = serde_json::to_string(
        &json!({"conversationId":id(200),"clientMessageId":message["id"],"mlsEpoch":message["epoch"],"envelopeKind":1,"ciphertext":message["ciphertext"]}),
    )?;
    let request=format!("POST /v1/messages HTTP/1.1\r\nHost: 127.0.0.1:5197\r\nAuthorization: Bearer {}\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{}",config["devices"][0]["token"].as_str().unwrap(),body.len(),body);
    use std::io::{Read, Write};
    let mut socket = std::net::TcpStream::connect("127.0.0.1:5197")?;
    socket.set_nonblocking(true)?;
    Store::handoff_queued_group(handle, &message, || {
        socket.write_all(request.as_bytes())?;
        Ok(())
    })?;
    socket.set_nonblocking(false)?;
    socket.set_read_timeout(Some(std::time::Duration::from_secs(10)))?;
    let mut response = String::new();
    socket.read_to_string(&mut response)?;
    assert!(
        response.starts_with("HTTP/1.1 200"),
        "unexpected delivery response: {}",
        response.lines().next().unwrap_or("empty")
    );
    server(json!({"fault":"unblock"}))?;
    for i in 1..4 {
        let page =
            server(json!({"device":i,"path":format!("/v1/sync?conversationId={}",id(200))}))?;
        let incoming = &page["messages"][0];
        assert_eq!(incoming["ciphertext"], message["ciphertext"]);
        assert_eq!(
            cmd(
                &native[i],
                json!({"op":"process","group":id(200),"ciphertext":incoming["ciphertext"]})
            )?["text"],
            "activated encrypted three-account group"
        );
    }
    assert!(server(json!({"fault":"barriers"}))?["result"]
        .as_str()
        .unwrap()
        .ends_with("1"));
    server(
        json!({"device":0,"path":"/v1/messages","body":{"conversationId":id(200),"clientMessageId":id(502),"mlsEpoch":1,"envelopeKind":3,"ciphertext":message["ciphertext"]},"expected":409}),
    )?;
    server(json!({"fault":"expire"}))?;
    let recovered = server(json!({"device":1,"path":format!("{route}/activation")}))?;
    assert_eq!(recovered["certificate"], active["certificate"]);
    // Actual signed expiry, not a DB-only fault: completed local receipt and
    // exact all-device certificate recover with current fresh trust afterward.
    while std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)?
        .as_secs()
        <= prepared.context.expires
    {
        std::thread::sleep(std::time::Duration::from_secs(1));
    }
    let renewed = witnesses
        .iter()
        .zip(&witness_keys)
        .map(|(w, k)| w.observe_current(k))
        .collect::<Result<Vec<_>>>()?;
    stores[0].accept_checkpoint_freshness(&policy, &renewed)?;
    stores[0].accept_founding_activation(&certificate, &policy, &proofs)?;
    Store::handoff_queued_group(handle, &message, || Ok(()))?;
    assert!(stores[0]
        .founding_join_receipt(&id(200), &policy, &proofs, &prepared)
        .is_err());
    assert_eq!(
        server(json!({"device":1,"path":format!("{route}/activation")}))?["certificate"],
        active["certificate"]
    );

    // Optional synthetic-only transport fixture, exported after genuine fresh
    // witness renewal and signed-expiry recovery, before membership revocation.
    // The full test continues; export is never substituted for its assertions.
    #[cfg(unix)]
    if let Some(directory) = std::env::var_os("SECUREMESH_GROUP_TRIAL_DIR") {
        use std::{fs, os::unix::fs::PermissionsExt};
        let directory = std::path::Path::new(&directory);
        anyhow::ensure!(
            directory.symlink_metadata()?.file_type().is_dir()
                && directory.metadata()?.permissions().mode() & 0o077 == 0
                && fs::read_dir(directory)?.next().is_none(),
            "private empty group trial directory required"
        );
        const EXPORT_PASSWORD: &str = "synthetic-group-transport-export-passphrase";
        let profile = directory.join("profile.db");
        securemesh_crypto::api::with_directory_profile(handle, |db| {
            db.execute(
                "ATTACH DATABASE ? AS group_trial KEY ?",
                rusqlite::params![profile.to_str().unwrap(), EXPORT_PASSWORD],
            )?;
            let copied = db.query_row("SELECT sqlcipher_export('group_trial')", [], |_| Ok(()));
            db.execute_batch("DETACH DATABASE group_trial")?;
            copied?;
            Ok(())
        })?;
        fs::set_permissions(&profile, fs::Permissions::from_mode(0o600))?;
        let fresh = securemesh_key_directory::witness::Observation::encode_set(&renewed)?;
        let fixture = serde_json::to_vec(
            &json!({"passphrase":EXPORT_PASSWORD,"owner":id(1),"vrf":B64.encode(vrf),"attempt":message,"activation":certificate,"freshness":"current"}),
        )?;
        for (name, bytes) in [
            ("fixture.json", fixture),
            ("fresh.bundle", fresh),
            ("stale.bundle", stale_wire.clone()),
        ] {
            use std::{io::Write, os::unix::fs::OpenOptionsExt};
            let mut file = fs::OpenOptions::new()
                .write(true)
                .create_new(true)
                .mode(0o600)
                .open(directory.join(name))?;
            file.write_all(&bytes)?;
            file.sync_all()?;
        }
        // Reopening must reconstruct a fresh handle from only exported state.
        let exported = NativeClient::open(
            profile.to_string_lossy().into_owned(),
            EXPORT_PASSWORD.into(),
        )
        .map_err(anyhow::Error::msg)?;
        let exported_policy = cmd(&exported, json!({"op":"dispatch_policy"}))?;
        let exported_handle = exported_policy["handle"].as_str().unwrap();
        assert_ne!(exported_handle, handle);
        Store::attached_accept_founding_activation(exported_handle, &certificate)?;
        Store::handoff_queued_group(exported_handle, &message, || Ok(()))?;
        drop(exported);
    }

    server(
        json!({"device":0,"path":format!("/v1/devices/{}",id(2)),"method":"DELETE","expected":204}),
    )?;
    server(
        json!({"device":0,"path":"/v1/messages","body":{"conversationId":id(200),"clientMessageId":id(503),"mlsEpoch":1,"envelopeKind":1,"ciphertext":message["ciphertext"]},"expected":409}),
    )?;
    let revoked_devices = own_indices
        .iter()
        .map(|i| Device::new(&id(i + 1), keys[*i], *i == 1))
        .collect::<Result<Vec<_>>>()?;
    let revoked = Roster::new(&id(100), 2, rosters[0].digest(), revoked_devices)?;
    let published = tree.publish(vec![revoked.publication(&roots[0])?]).await?;
    let next = Checkpoint {
        epoch: published.epoch(),
        root: published.hash(),
    };
    let consistency =
        securemesh_key_directory::encode_consistency(&tree.audit(head.epoch, next.epoch).await?)?;
    let mut votes = Vec::new();
    for (w, k) in witnesses.iter_mut().zip(&witness_keys) {
        votes.push(w.cosign(k, head, next, &consistency).await?);
    }
    stores[0]
        .advance_witnessed(head, next, &consistency, &policy, &votes)
        .await?;
    let observations = witnesses
        .iter()
        .zip(&witness_keys)
        .map(|(w, k)| w.observe_current(k))
        .collect::<Result<Vec<_>>>()?;
    stores[0].accept_checkpoint_freshness(&policy, &observations)?;
    let mut next_proofs = Vec::new();
    for i in 0..3 {
        let proof = encode_lookup(&tree.lookup(labels[i].clone()).await?.0)?;
        stores[0].accept_roster(&id(100 + i), &[], &proof)?;
        next_proofs.push(GroupRosterProof {
            account: id(100 + i),
            proof,
        });
    }
    assert!(stores[0]
        .accept_founding_activation(&certificate, &policy, &next_proofs)
        .is_err());
    assert!(
        Store::handoff_queued_group(handle, &message, || panic!("revoked group wrote")).is_err()
    );
    Ok(())
}
