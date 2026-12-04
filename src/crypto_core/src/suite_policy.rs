//! SecureMesh v1: the existing classical MLS profile. Broad capabilities in
//! older signed leaves are compatible, but never authorize suite negotiation.
use super::*;

pub(super) const SUITE: Ciphersuite = Ciphersuite::MLS_128_DHKEMX25519_AES128GCM_SHA256_Ed25519;
const VERSION: ProtocolVersion = ProtocolVersion::Mls10;

pub(super) fn capabilities() -> Capabilities {
    Capabilities::builder()
        .versions(vec![VERSION])
        .credentials(vec![CredentialType::Basic])
        .ciphersuites(vec![SUITE])
        .build()
}

pub(super) fn check(suite: Ciphersuite) -> Result<()> {
    ensure!(suite == SUITE, "unsupported SecureMesh v1 MLS suite");
    Ok(())
}

pub(super) fn keypackage(raw: &[u8], crypto: &RustCrypto) -> Result<KeyPackage> {
    let package = KeyPackageIn::tls_deserialize_exact(raw)?.validate(crypto, VERSION)?;
    check(package.ciphersuite())?;
    let caps = package.leaf_node().capabilities();
    ensure!(
        caps.versions().contains(&VERSION) && caps.ciphersuites().contains(&SUITE.into()),
        "signed KeyPackage capabilities do not support the group policy"
    );
    Ok(package)
}

pub(super) fn welcome(raw: &[u8]) -> Result<Welcome> {
    // OpenMLS checks the MLSMessage protocol version during TLS decoding.
    let MlsMessageBodyIn::Welcome(welcome) = MlsMessageIn::tls_deserialize_exact(raw)?.extract()
    else {
        bail!("not welcome");
    };
    check(welcome.ciphersuite())?;
    Ok(welcome)
}

#[cfg(test)]
mod tests {
    use super::*;
    use openmls_rust_crypto::OpenMlsRustCrypto;

    #[test]
    fn stored_group_must_meet_current_policy() -> Result<()> {
        let db = open_store(":memory:", "test-only-passphrase")?;
        let provider = Provider {
            crypto: RustCrypto::default(),
            storage: SqliteStorageProvider::new(&db),
        };
        let other = Ciphersuite::MLS_128_DHKEMX25519_CHACHA20POLY1305_SHA256_Ed25519;
        let signer = SignatureKeyPair::new(other.signature_algorithm())?;
        let id = "alternate-group";
        MlsGroup::new_with_group_id(
            &provider,
            &signer,
            &MlsGroupCreateConfig::builder().ciphersuite(other).build(),
            GroupId::from_slice(id.as_bytes()),
            credential("peer", &signer),
        )?;
        let error = load_group(&provider, id).unwrap_err();
        assert_eq!(error.to_string(), "unsupported SecureMesh v1 MLS suite");
        Ok(())
    }

    #[test]
    fn signed_legacy_capabilities_cannot_enable_another_suite() -> Result<()> {
        let provider = OpenMlsRustCrypto::default();
        let other = Ciphersuite::MLS_128_DHKEMX25519_CHACHA20POLY1305_SHA256_Ed25519;
        let signer = SignatureKeyPair::new(SUITE.signature_algorithm())?;
        let broad = Capabilities::builder()
            .credentials(vec![CredentialType::Basic])
            .ciphersuites(vec![SUITE, other])
            .build();
        for selected in [SUITE, other] {
            let bundle = KeyPackage::builder()
                .leaf_node_capabilities(broad.clone())
                .build(selected, &provider, &signer, credential("peer", &signer))?;
            let wire = bundle.key_package().tls_serialize_detached()?;
            let checked = keypackage(&wire, provider.crypto());
            if selected == SUITE {
                assert_eq!(checked?.ciphersuite(), SUITE);
            } else {
                assert_eq!(
                    checked.unwrap_err().to_string(),
                    "unsupported SecureMesh v1 MLS suite"
                );
            }
        }
        Ok(())
    }
}
