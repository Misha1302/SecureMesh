//! Draft suites are constructed only by this laboratory module. The encrypted
//! database schema, connection setup, crypto provider and signer storage are
//! the same ones used by the native client.
use super::*;
use std::path::Path;

fn provider(db: &Connection) -> Provider<'_> {
    Provider {
        crypto: RustCrypto::default(),
        storage: SqliteStorageProvider::new(db),
    }
}

fn protocol(wire: &[u8]) -> Result<ProtocolMessage> {
    Ok(MlsMessageIn::tls_deserialize_exact(wire)?.try_into_protocol_message()?)
}

fn receive(group: &mut MlsGroup, provider: &Provider, wire: &[u8], expected: &[u8]) -> Result<()> {
    let message = group.process_message(provider, protocol(wire)?)?;
    let ProcessedMessageContent::ApplicationMessage(payload) = message.into_content() else {
        bail!("expected an application message");
    };
    assert_eq!(payload.into_bytes(), expected);
    Ok(())
}

fn exercise_reopen(suite: Ciphersuite, root: &Path) -> Result<()> {
    let a_path = root.join("alice.db");
    let b_path = root.join("bob.db");
    let a_path = a_path.to_str().context("test path")?;
    let b_path = b_path.to_str().context("test path")?;
    let a_pass = "first lab profile password";
    let b_pass = "second lab profile password";
    let gid = GroupId::from_slice(b"lab-persistent-group");
    let (a_public, b_public, seen, pending) = {
        let a_db = open_store(a_path, a_pass)?;
        let b_db = open_store(b_path, b_pass)?;
        let alice = provider(&a_db);
        let bob = provider(&b_db);
        let a_key = SignatureKeyPair::new(suite.signature_algorithm())?;
        let b_key = SignatureKeyPair::new(suite.signature_algorithm())?;
        a_key.store(alice.storage())?;
        b_key.store(bob.storage())?;
        let config = MlsGroupCreateConfig::builder()
            .use_ratchet_tree_extension(true)
            .wire_format_policy(PURE_CIPHERTEXT_WIRE_FORMAT_POLICY)
            .ciphersuite(suite)
            .build();
        let mut a = MlsGroup::new_with_group_id(
            &alice,
            &a_key,
            &config,
            gid.clone(),
            credential("alice", &a_key),
        )?;
        let bundle = KeyPackage::builder().build(suite, &bob, &b_key, credential("bob", &b_key))?;
        let (_, welcome, _) =
            a.add_members(&alice, &a_key, std::slice::from_ref(bundle.key_package()))?;
        a.merge_pending_commit(&alice)?;
        let MlsMessageBodyIn::Welcome(welcome) =
            MlsMessageIn::tls_deserialize_exact(welcome.tls_serialize_detached()?)?.extract()
        else {
            bail!("expected Welcome");
        };
        let mut b =
            StagedWelcome::new_from_welcome(&bob, &MlsGroupJoinConfig::default(), welcome, None)?
                .into_group(&bob)?;
        let update = a.self_update(&alice, &a_key, LeafNodeParameters::default())?;
        let wire = update.commit().tls_serialize_detached()?;
        let update = b.process_message(&bob, protocol(&wire)?)?;
        let ProcessedMessageContent::StagedCommitMessage(commit) = update.into_content() else {
            bail!("expected a rekey commit");
        };
        b.merge_staged_commit(&bob, *commit)?;
        a.merge_pending_commit(&alice)?;
        let seen = a
            .create_message(&alice, &a_key, b"seen before close")?
            .tls_serialize_detached()?;
        receive(&mut b, &bob, &seen, b"seen before close")?;
        let pending = a
            .create_message(&alice, &a_key, b"in transit")?
            .tls_serialize_detached()?;
        (
            a_key.public().to_vec(),
            b_key.public().to_vec(),
            seen,
            pending,
        )
    };

    // The other profile's valid password must not open either file.
    assert!(open_store(a_path, b_pass).is_err());
    assert!(open_store(b_path, a_pass).is_err());
    let a_db = open_store(a_path, a_pass)?;
    let b_db = open_store(b_path, b_pass)?;
    let alice = provider(&a_db);
    let bob = provider(&b_db);
    let mut a = MlsGroup::load(alice.storage(), &gid)?.context("missing sender group")?;
    let mut b = MlsGroup::load(bob.storage(), &gid)?.context("missing recipient group")?;
    for group in [&a, &b] {
        assert_eq!(group.ciphersuite(), suite);
        assert_eq!(group.epoch().as_u64(), 2);
    }
    assert!(b.process_message(&bob, protocol(&seen)?).is_err());
    receive(&mut b, &bob, &pending, b"in transit")?;

    let a_key = SignatureKeyPair::read(alice.storage(), &a_public, suite.signature_algorithm())
        .context("missing sender signer")?;
    let b_key = SignatureKeyPair::read(bob.storage(), &b_public, suite.signature_algorithm())
        .context("missing recipient signer")?;
    let reply = b
        .create_message(&bob, &b_key, b"reply after reopen")?
        .tls_serialize_detached()?;
    receive(&mut a, &alice, &reply, b"reply after reopen")?;
    let next = a
        .create_message(&alice, &a_key, b"next generation")?
        .tls_serialize_detached()?;
    receive(&mut b, &bob, &next, b"next generation")?;
    Ok(())
}

fn run(suite: Ciphersuite) -> Result<()> {
    let root = std::env::temp_dir().join(uuid::Uuid::new_v4().to_string());
    std::fs::create_dir(&root)?;
    let result = exercise_reopen(suite, &root);
    std::fs::remove_dir_all(root)?;
    result
}

#[test]
fn encrypted_reopen_restores_hybrid_ed25519_epoch_signers_and_replay_state() -> Result<()> {
    run(Ciphersuite::MLS_128_MLKEM768X25519_AES256GCM_SHA384_Ed25519)
}

#[test]
fn encrypted_reopen_restores_hybrid_mldsa44_epoch_signers_and_replay_state() -> Result<()> {
    run(Ciphersuite::MLS_128_MLKEM768X25519_CHACHA20POLY1305_SHA384_MLDSA44)
}
