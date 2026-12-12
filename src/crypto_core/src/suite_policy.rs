//! SecureMesh v1: the existing classical MLS profile. Broad capabilities in
//! older signed leaves are compatible, but never authorize suite negotiation.
use super::*;

pub(super) const SUITE: Ciphersuite = Ciphersuite::MLS_128_DHKEMX25519_AES128GCM_SHA256_Ed25519;
// These are the v1 directory and delivery contracts shared with the relay.
pub(super) struct WireField {
    name: &'static str,
    limit: usize,
}

pub(super) const KEY_PACKAGE: WireField = WireField {
    name: "keypackage",
    limit: 16_384,
};
pub(super) const WELCOME: WireField = WireField {
    name: "welcome",
    limit: 32_768,
};
pub(super) const CIPHERTEXT: WireField = WireField {
    name: "ciphertext",
    limit: 32_768,
};
pub(super) const COMMIT: WireField = WireField {
    name: "commit",
    limit: 32_768,
};

impl WireField {
    fn check(&self, len: usize) -> Result<()> {
        ensure!(len <= self.limit, "MLS {} too large", self.name);
        Ok(())
    }

    pub(super) fn decode(&self, req: &Value) -> Result<Vec<u8>> {
        let encoded = s(req, self.name)?;
        ensure!(
            encoded.len() <= self.limit.div_ceil(3) * 4,
            "MLS {} too large",
            self.name
        );
        let raw = B64.decode(encoded)?;
        // Up to three decoded sizes can have the same encoded length.
        self.check(raw.len())?;
        Ok(raw)
    }

    pub(super) fn encode(&self, raw: &[u8]) -> Result<String> {
        self.check(raw.len())?;
        Ok(B64.encode(raw))
    }
}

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
    fn v1_objects_have_the_same_publish_and_receive_limits() {
        for field in [KEY_PACKAGE, WELCOME, COMMIT, CIPHERTEXT] {
            let at_limit = vec![0; field.limit];
            let encoded = field.encode(&at_limit).unwrap();
            assert_eq!(
                field.decode(&json!({(field.name):encoded})).unwrap(),
                at_limit
            );
            for len in [field.limit + 1, field.limit + 4] {
                let over = vec![0; len];
                assert!(field.encode(&over).is_err());
                assert!(field
                    .decode(&json!({(field.name):B64.encode(over)}))
                    .is_err());
            }
        }
    }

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
