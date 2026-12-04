//! Two independent OpenMLS providers exchange wire messages under the upstream
//! draft hybrid KEM. The application's v1 profile must still reject this suite.
use ::tls_codec::{Deserialize, Serialize};
use anyhow::{bail, Result};
use base64::{engine::general_purpose::STANDARD as B64, Engine};
use openmls::prelude::*;
use openmls_basic_credential::SignatureKeyPair;
use openmls_rust_crypto::OpenMlsRustCrypto;
use openmls_traits::OpenMlsProvider;
use securemesh_crypto::validate_keypackage;
use serde_json::json;

const DRAFT: Ciphersuite = Ciphersuite::MLS_128_MLKEM768X25519_AES256GCM_SHA384_Ed25519;

fn identity(name: &[u8]) -> Result<(SignatureKeyPair, CredentialWithKey)> {
    let signer = SignatureKeyPair::new(DRAFT.signature_algorithm())?;
    let credential = CredentialWithKey {
        credential: BasicCredential::new(name.to_vec()).into(),
        signature_key: signer.public().into(),
    };
    Ok((signer, credential))
}

fn protocol(wire: &[u8]) -> Result<ProtocolMessage> {
    Ok(MlsMessageIn::tls_deserialize_exact(wire)?.try_into_protocol_message()?)
}

#[test]
fn draft_hybrid_bootstrap_delivery_and_epoch_update() -> Result<()> {
    let alice = OpenMlsRustCrypto::default();
    let bob = OpenMlsRustCrypto::default();
    let (a_key, a_cred) = identity(b"alice")?;
    let (b_key, b_cred) = identity(b"bob")?;
    let config = MlsGroupCreateConfig::builder()
        .use_ratchet_tree_extension(true)
        .ciphersuite(DRAFT)
        .build();
    let mut a_group = MlsGroup::new(&alice, &a_key, &config, a_cred)?;
    let bundle = KeyPackage::builder().build(DRAFT, &bob, &b_key, b_cred)?;
    let wire = bundle.key_package().tls_serialize_detached()?;
    let request = json!({"identity":"bob","public_key":B64.encode(b_key.public()),"keypackage":B64.encode(&wire)});
    assert!(validate_keypackage(&request.to_string()).is_err());
    let package = KeyPackageIn::tls_deserialize_exact(&wire)?
        .validate(alice.crypto(), ProtocolVersion::Mls10)?;
    let (_, welcome, _) = a_group.add_members(&alice, &a_key, &[package])?;
    a_group.merge_pending_commit(&alice)?;
    let wire = welcome.tls_serialize_detached()?;
    let MlsMessageBodyIn::Welcome(welcome) = MlsMessageIn::tls_deserialize_exact(&wire)?.extract()
    else {
        bail!("expected a Welcome");
    };
    assert_eq!(welcome.ciphersuite(), DRAFT);
    let mut b_group =
        StagedWelcome::new_from_welcome(&bob, &MlsGroupJoinConfig::default(), welcome, None)?
            .into_group(&bob)?;
    assert_eq!(b_group.ciphersuite(), DRAFT);
    assert_eq!(b_group.group_id(), a_group.group_id());
    let wire = a_group
        .create_message(&alice, &a_key, b"hybrid delivery")?
        .tls_serialize_detached()?;
    let received = b_group.process_message(&bob, protocol(&wire)?)?;
    let ProcessedMessageContent::ApplicationMessage(payload) = received.into_content() else {
        bail!("expected an application message");
    };
    assert_eq!(payload.into_bytes(), b"hybrid delivery");
    assert!(b_group.process_message(&bob, protocol(&wire)?).is_err());

    let update = b_group.self_update(&bob, &b_key, LeafNodeParameters::default())?;
    let wire = update.commit().tls_serialize_detached()?;
    let update = a_group.process_message(&alice, protocol(&wire)?)?;
    let ProcessedMessageContent::StagedCommitMessage(commit) = update.into_content() else {
        bail!("expected an update commit");
    };
    a_group.merge_staged_commit(&alice, *commit)?;
    b_group.merge_pending_commit(&bob)?;
    assert_eq!(a_group.epoch(), b_group.epoch());
    assert_eq!(b_group.epoch().as_u64(), 2);

    let wire = b_group
        .create_message(&bob, &b_key, b"reply after rekey")?
        .tls_serialize_detached()?;
    let received = a_group.process_message(&alice, protocol(&wire)?)?;
    let ProcessedMessageContent::ApplicationMessage(payload) = received.into_content() else {
        bail!("expected an application message after rekey");
    };
    assert_eq!(payload.into_bytes(), b"reply after rekey");
    Ok(())
}
