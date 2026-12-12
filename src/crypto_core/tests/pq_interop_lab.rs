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

const CLASSICAL: Ciphersuite = Ciphersuite::MLS_128_DHKEMX25519_AES128GCM_SHA256_Ed25519;
const DRAFT_ED25519: Ciphersuite = Ciphersuite::MLS_128_MLKEM768X25519_AES256GCM_SHA384_Ed25519;

const DRAFT_MLDSA44: Ciphersuite =
    Ciphersuite::MLS_128_MLKEM768X25519_CHACHA20POLY1305_SHA384_MLDSA44;

fn identity(name: &str, suite: Ciphersuite) -> Result<(SignatureKeyPair, CredentialWithKey)> {
    let signer = SignatureKeyPair::new(suite.signature_algorithm())?;
    let credential = CredentialWithKey {
        credential: BasicCredential::new(name.as_bytes().to_vec()).into(),
        signature_key: signer.public().into(),
    };
    Ok((signer, credential))
}

fn protocol(wire: &[u8]) -> Result<ProtocolMessage> {
    Ok(MlsMessageIn::tls_deserialize_exact(wire)?.try_into_protocol_message()?)
}

fn measure_exchange(suite: Ciphersuite, run_link: bool) -> Result<serde_json::Value> {
    let alice = OpenMlsRustCrypto::default();
    let bob = OpenMlsRustCrypto::default();
    let (a_key, a_cred) = identity("00000000-0000-4000-8000-000000000001", suite)?;
    let bob_id = "00000000-0000-4000-8000-000000000002";
    let (b_key, b_cred) = identity(bob_id, suite)?;
    let config = MlsGroupCreateConfig::builder()
        .use_ratchet_tree_extension(true)
        .ciphersuite(suite)
        .wire_format_policy(PURE_CIPHERTEXT_WIRE_FORMAT_POLICY)
        .build();
    let group_id = GroupId::from_slice(b"00000000-0000-4000-8000-000000000003");
    let mut a_group = MlsGroup::new_with_group_id(&alice, &a_key, &config, group_id, a_cred)?;
    let bundle = KeyPackage::builder().build(suite, &bob, &b_key, b_cred)?;
    let wire = bundle.key_package().tls_serialize_detached()?;
    let package_bytes = wire.len();
    let reference_bytes = bundle
        .key_package()
        .hash_ref(bob.crypto())?
        .as_slice()
        .len();
    let request = json!({"identity":bob_id,"public_key":B64.encode(b_key.public()),"keypackage":B64.encode(&wire)});
    assert_eq!(
        validate_keypackage(&request.to_string()).is_ok(),
        suite == CLASSICAL
    );
    let package = KeyPackageIn::tls_deserialize_exact(&wire)?
        .validate(alice.crypto(), ProtocolVersion::Mls10)?;
    let (add, welcome, _) = a_group.add_members(&alice, &a_key, &[package])?;
    a_group.merge_pending_commit(&alice)?;
    let wire = welcome.tls_serialize_detached()?;
    let welcome_bytes = wire.len();
    let MlsMessageBodyIn::Welcome(welcome) = MlsMessageIn::tls_deserialize_exact(&wire)?.extract()
    else {
        bail!("expected a Welcome");
    };
    assert_eq!(welcome.ciphersuite(), suite);
    let mut b_group =
        StagedWelcome::new_from_welcome(&bob, &MlsGroupJoinConfig::default(), welcome, None)?
            .into_group(&bob)?;
    assert_eq!(b_group.ciphersuite(), suite);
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
    let update_bytes = wire.len();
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
    if run_link {
        let result = link_trial::run((&mut a_group, &alice, &a_key), (&mut b_group, &bob, &b_key))?;
        println!("LINK_RESULT {result}");
    }
    if !run_link {
        let charlie = OpenMlsRustCrypto::default();
        let (c_key, c_cred) = identity("00000000-0000-4000-8000-000000000004", suite)?;
        let c_bundle = KeyPackage::builder().build(suite, &charlie, &c_key, c_cred)?;
        let (addition, welcome, _) =
            a_group.add_members(&alice, &a_key, std::slice::from_ref(c_bundle.key_package()))?;
        let apply =
            |group: &mut MlsGroup, provider: &OpenMlsRustCrypto, wire: &[u8]| -> Result<()> {
                let processed = group.process_message(provider, protocol(wire)?)?;
                let ProcessedMessageContent::StagedCommitMessage(commit) = processed.into_content()
                else {
                    bail!("expected a membership commit");
                };
                group.merge_staged_commit(provider, *commit)?;
                Ok(())
            };
        apply(&mut b_group, &bob, &addition.tls_serialize_detached()?)?;
        a_group.merge_pending_commit(&alice)?;
        let MlsMessageBodyIn::Welcome(welcome) =
            MlsMessageIn::tls_deserialize_exact(welcome.tls_serialize_detached()?)?.extract()
        else {
            bail!("expected third member Welcome");
        };
        let mut c_group = StagedWelcome::new_from_welcome(
            &charlie,
            &MlsGroupJoinConfig::default(),
            welcome,
            None,
        )?
        .into_group(&charlie)?;
        let (removal, _, _) =
            a_group.remove_members(&alice, &a_key, &[c_group.own_leaf_index()])?;
        let remove_wire = removal.tls_serialize_detached()?;
        apply(&mut b_group, &bob, &remove_wire)?;
        a_group.merge_pending_commit(&alice)?;
        let after = a_group
            .create_message(&alice, &a_key, b"after device removal")?
            .tls_serialize_detached()?;
        // A removed device may keep its old state and skip the Remove entirely.
        assert!(c_group
            .process_message(&charlie, protocol(&after)?)
            .is_err());
        apply(&mut c_group, &charlie, &remove_wire)?;
        assert!(!c_group.is_active());
        assert!(c_group
            .process_message(&charlie, protocol(&after)?)
            .is_err());
        let mut damaged = after.clone();
        *damaged.last_mut().expect("nonempty encrypted message") ^= 1;
        assert!(b_group.process_message(&bob, protocol(&damaged)?).is_err());
        let processed = b_group.process_message(&bob, protocol(&after)?)?;
        let ProcessedMessageContent::ApplicationMessage(payload) = processed.into_content() else {
            bail!("expected surviving group to receive the new text");
        };
        assert_eq!(payload.into_bytes(), b"after device removal");
        assert_eq!(b_group.epoch(), a_group.epoch());
    }
    Ok(json!({
        "reference_bytes": reference_bytes,
        "device_public_key_bytes": b_key.public().len(),
        "suite_id": suite as u16,
        "keypackage": package_bytes,
        "welcome": welcome_bytes,
        "add_commit": add.tls_serialize_detached()?.len(),
        "update_commit": update_bytes,
    }))
}

#[test]
fn classical_and_draft_hybrid_bootstrap_delivery_and_epoch_update() -> Result<()> {
    for suite in [CLASSICAL, DRAFT_ED25519, DRAFT_MLDSA44] {
        let wire_bytes = measure_exchange(suite, false)?;
        println!("MLS wire bytes {wire_bytes}");
    }
    Ok(())
}

#[path = "support/pq_link_trial.rs"]
mod link_trial;

#[test]
#[ignore = "requires two ports of a disposable shaped TCP route"]
fn scheduled_hybrid_wire_delivery() -> Result<()> {
    let suite = match std::env::var("SM_PQ_SUITE")?.as_str() {
        "1" => CLASSICAL,
        "78" => DRAFT_ED25519,
        "82" => DRAFT_MLDSA44,
        _ => bail!("unsupported lab suite"),
    };
    measure_exchange(suite, true)?;
    Ok(())
}

#[test]
fn pq_hpke_opens_between_rustcrypto_and_libcrux_in_both_roles() {
    use hpke_rs::{
        hpke_types::{AeadAlgorithm, KdfAlgorithm, KemAlgorithm},
        libcrux::HpkeLibcrux,
        rustcrypto::HpkeRustCrypto,
        Hpke, Mode,
    };

    let info = b"provider interoperability fixture";
    let aad = b"test context";
    let plaintext = b"synthetic text";
    for (kem, aead) in [
        (KemAlgorithm::XWingDraft06, AeadAlgorithm::Aes256Gcm),
        (KemAlgorithm::XWingDraft06, AeadAlgorithm::ChaCha20Poly1305),
        (KemAlgorithm::MlKem1024, AeadAlgorithm::Aes256Gcm),
    ] {
        let kdf = KdfAlgorithm::HkdfSha384;
        let mut rust = Hpke::<HpkeRustCrypto>::new(Mode::Base, kem, kdf, aead);
        let mut crux = Hpke::<HpkeLibcrux>::new(Mode::Base, kem, kdf, aead);
        let (crux_secret, crux_public) = crux.generate_key_pair().unwrap().into_keys();
        let (rust_secret, rust_public) = rust.generate_key_pair().unwrap().into_keys();

        let (enc, ct) = rust
            .seal(&crux_public, info, aad, plaintext, None, None, None)
            .unwrap();
        assert!(crux
            .open(
                &enc,
                &crux_secret,
                info,
                b"wrong context",
                &ct,
                None,
                None,
                None
            )
            .is_err());
        assert_eq!(
            crux.open(&enc, &crux_secret, info, aad, &ct, None, None, None)
                .unwrap(),
            plaintext
        );
        let (enc, ct) = crux
            .seal(&rust_public, info, aad, plaintext, None, None, None)
            .unwrap();
        assert!(rust
            .open(&enc, &crux_secret, info, aad, &ct, None, None, None)
            .is_err());
        assert_eq!(
            rust.open(&enc, &rust_secret, info, aad, &ct, None, None, None)
                .unwrap(),
            plaintext
        );
        println!("HPKE KEM=0x{:04x} KDF=0x{:04x} AEAD=0x{:04x} encapsulation bytes={} ciphertext bytes={} both directions",
            kem as u16, kdf as u16, aead as u16, enc.len(), ct.len());
    }
}

#[test]
#[ignore = "requires .NET 10 with platform ML-DSA support"]
fn openmls_signatures_interoperate_with_platform_mldsa() -> Result<()> {
    use openmls_traits::{crypto::OpenMlsCrypto, signatures::Signer, types::SignatureScheme};
    use std::{
        io::Write,
        path::Path,
        process::{Command, Stdio},
    };

    let from_rust = b"SecureMesh lab ML-DSA / Rust sender";
    let from_platform = b"SecureMesh lab ML-DSA / platform sender";
    let schemes = [
        (44, SignatureScheme::MLDSA44),
        (65, SignatureScheme::MLDSA65),
        (87, SignatureScheme::MLDSA87),
    ];
    let mut requests = Vec::new();
    for (level, scheme) in schemes {
        let own = SignatureKeyPair::new(scheme)?;
        let signature = own
            .sign(from_rust)
            .map_err(|_| anyhow::anyhow!("OpenMLS signing failed"))?;
        requests.push(json!({"Level": level, "Public": B64.encode(own.public()),
                            "Signature": B64.encode(signature)}));
    }
    let peer = Path::new(env!("CARGO_MANIFEST_DIR")).join("../../tests/crypto/PqSignaturePeer.cs");
    let mut child = Command::new("dotnet")
        .args(["run", "--verbosity", "quiet", "--file"])
        .arg(peer)
        .stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .stderr(Stdio::piped())
        .spawn()?;
    child
        .stdin
        .take()
        .unwrap()
        .write_all(&serde_json::to_vec(&requests)?)?;
    let result = child.wait_with_output()?;
    anyhow::ensure!(
        result.status.success(),
        "platform signature peer failed: {} {}",
        String::from_utf8_lossy(&result.stdout),
        String::from_utf8_lossy(&result.stderr)
    );
    let stdout = std::str::from_utf8(&result.stdout)?;
    let replies: Vec<serde_json::Value> = serde_json::from_str(
        stdout
            .lines()
            .find_map(|line| line.strip_prefix("SIGNATURE_RESULT "))
            .ok_or_else(|| anyhow::anyhow!("missing platform response"))?,
    )?;
    anyhow::ensure!(replies.len() == schemes.len(), "missing reply");
    let crypto = OpenMlsRustCrypto::default();
    for ((level, scheme), reply) in schemes.into_iter().zip(replies) {
        anyhow::ensure!(reply["Level"] == level, "wrong parameter set");
        let public = B64.decode(reply["Public"].as_str().unwrap())?;
        let signature = B64.decode(reply["Signature"].as_str().unwrap())?;
        crypto
            .crypto()
            .verify_signature(scheme, from_platform, &public, &signature)?;
        assert!(crypto
            .crypto()
            .verify_signature(scheme, from_rust, &public, &signature)
            .is_err());
        println!(
            "ML-DSA-{level}: public={} signature={} cross-verified in both directions",
            public.len(),
            signature.len()
        );
    }
    Ok(())
}
