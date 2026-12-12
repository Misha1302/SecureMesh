//! Laboratory RFC 9420 ReInit using the pinned upstream protocol/provider.
//! Fresh ML-DSA keys retain BasicCredential names only. This is NOT independent
//! PQ identity continuity, H1 qualification, native migration, or release approval.
use ::tls_codec::{Deserialize, Serialize};
use anyhow::{anyhow, bail, Context, Result};
use openmls::prelude::*;
use openmls_basic_credential::SignatureKeyPair;
use openmls_rust_crypto::RustCrypto;
use openmls_sqlite_storage::{Codec, SqliteStorageProvider};
use openmls_traits::OpenMlsProvider;
use rusqlite::{params, Connection};
use securemesh_crypto::api::NativeClient;
use serde::{de::DeserializeOwned, Serialize as SerdeSerialize};
use std::path::PathBuf;

const OLD: Ciphersuite = Ciphersuite::MLS_128_DHKEMX25519_AES128GCM_SHA256_Ed25519;
const NEW: Ciphersuite = Ciphersuite::MLS_128_MLKEM768X25519_CHACHA20POLY1305_SHA384_MLDSA44;
const PASS: &str = "isolated-reinit-lab-profile-secret";
const OLD_ID: &[u8] = b"reinit-lab-predecessor";
const NEW_ID: &[u8] = b"reinit-lab-successor";

// Match the native SQLCipher/OpenMLS storage codec; no cryptographic adapter.
#[derive(Default)]
struct JsonCodec;
impl Codec for JsonCodec {
    type Error = serde_json::Error;
    fn to_vec<T: SerdeSerialize>(value: &T) -> std::result::Result<Vec<u8>, Self::Error> {
        serde_json::to_vec(value)
    }
    fn from_slice<T: DeserializeOwned>(value: &[u8]) -> std::result::Result<T, Self::Error> {
        serde_json::from_slice(value)
    }
}
struct Provider<'a> {
    crypto: RustCrypto,
    storage: SqliteStorageProvider<JsonCodec, &'a Connection>,
}
impl<'a> OpenMlsProvider for Provider<'a> {
    type CryptoProvider = RustCrypto;
    type RandProvider = RustCrypto;
    type StorageProvider = SqliteStorageProvider<JsonCodec, &'a Connection>;
    fn crypto(&self) -> &RustCrypto {
        &self.crypto
    }
    fn rand(&self) -> &RustCrypto {
        &self.crypto
    }
    fn storage(&self) -> &Self::StorageProvider {
        &self.storage
    }
}
fn provider(db: &Connection) -> Provider<'_> {
    Provider {
        crypto: RustCrypto::default(),
        storage: SqliteStorageProvider::new(db),
    }
}
struct Lab(PathBuf);
impl Lab {
    fn new() -> Result<Self> {
        let root = std::env::temp_dir().join(format!("securemesh-reinit-{}", uuid::Uuid::new_v4()));
        std::fs::create_dir(&root)?;
        Ok(Self(root))
    }
    fn open(&self, name: &str) -> Result<Connection> {
        let path = self.0.join(name);
        // Use the real native profile initialization/migration and reopen checks.
        drop(
            NativeClient::open(path.to_str().context("path")?.into(), PASS.into())
                .map_err(|error| anyhow!(error))?,
        );
        let db = Connection::open(path)?;
        db.pragma_update(None, "key", PASS)?;
        db.pragma_update(None, "synchronous", "FULL")?;
        let cipher: String = db.query_row("PRAGMA cipher_version", [], |row| row.get(0))?;
        assert!(!cipher.is_empty());
        db.execute_batch(
            "CREATE TABLE IF NOT EXISTS reinit_lab(key TEXT PRIMARY KEY,value BLOB NOT NULL)",
        )?;
        Ok(db)
    }
}
impl Drop for Lab {
    fn drop(&mut self) {
        if let Err(error) = std::fs::remove_dir_all(&self.0) {
            eprintln!("could not remove synthetic reinit fixture: {error}");
        }
    }
}
fn save<T: SerdeSerialize>(db: &Connection, key: &str, value: &T) -> Result<()> {
    db.execute(
        "INSERT INTO reinit_lab VALUES(?,?)",
        params![key, serde_json::to_vec(value)?],
    )?;
    Ok(())
}
fn read<T: DeserializeOwned>(db: &Connection, key: &str) -> Result<T> {
    let raw: Vec<u8> = db.query_row("SELECT value FROM reinit_lab WHERE key=?", [key], |r| {
        r.get(0)
    })?;
    Ok(serde_json::from_slice(&raw)?)
}
fn credential(name: &str, signer: &SignatureKeyPair) -> CredentialWithKey {
    CredentialWithKey {
        credential: BasicCredential::new(name.as_bytes().to_vec()).into(),
        signature_key: signer.public().into(),
    }
}
fn protocol(wire: &[u8]) -> Result<ProtocolMessage> {
    Ok(MlsMessageIn::tls_deserialize_exact(wire)?.try_into_protocol_message()?)
}
fn welcome(wire: &[u8]) -> Result<Welcome> {
    let MlsMessageBodyIn::Welcome(welcome) = MlsMessageIn::tls_deserialize_exact(wire)?.extract()
    else {
        bail!("expected Welcome");
    };
    Ok(welcome)
}
fn load(p: &Provider<'_>, id: &[u8]) -> Result<MlsGroup> {
    MlsGroup::load(p.storage(), &GroupId::from_slice(id))?.context("stored group")
}
fn roster(group: &MlsGroup) -> Vec<Vec<u8>> {
    let mut names: Vec<_> = group
        .members()
        .map(|member| {
            BasicCredential::try_from(member.credential)
                .unwrap()
                .identity()
                .to_vec()
        })
        .collect();
    names.sort();
    names
}

fn suspended_pair() -> Result<Lab> {
    let lab = Lab::new()?;
    let a_db = lab.open("alice")?;
    let b_db = lab.open("bob")?;
    let a_tx = a_db.unchecked_transaction()?;
    let b_tx = b_db.unchecked_transaction()?;
    let (a, b) = (provider(&a_tx), provider(&b_tx));
    let a_key = SignatureKeyPair::new(OLD.signature_algorithm())?;
    let b_key = SignatureKeyPair::new(OLD.signature_algorithm())?;
    a_key.store(a.storage())?;
    b_key.store(b.storage())?;
    save(&a_tx, "old_signer", &a_key.public().to_vec())?;
    save(&b_tx, "old_signer", &b_key.public().to_vec())?;
    let caps = Capabilities::builder()
        .ciphersuites(vec![OLD, NEW])
        .credentials(vec![CredentialType::Basic])
        .build();
    let config = MlsGroupCreateConfig::builder()
        .ciphersuite(OLD)
        .capabilities(caps.clone())
        .use_ratchet_tree_extension(true)
        .wire_format_policy(PURE_CIPHERTEXT_WIRE_FORMAT_POLICY)
        .number_of_resumption_psks(5)
        .build();
    let mut ag = MlsGroup::new_with_group_id(
        &a,
        &a_key,
        &config,
        GroupId::from_slice(OLD_ID),
        credential("alice", &a_key),
    )?;
    let kp = KeyPackage::builder().leaf_node_capabilities(caps).build(
        OLD,
        &b,
        &b_key,
        credential("bob", &b_key),
    )?;
    let (_, initial_welcome, _) = ag.add_members(&a, &a_key, &[kp.key_package().clone()])?;
    ag.merge_pending_commit(&a)?;
    let mut bg = StagedWelcome::new_from_welcome(
        &b,
        config.join_config(),
        welcome(&initial_welcome.tls_serialize_detached()?)?,
        None,
    )?
    .into_group(&b)?;
    assert_eq!(roster(&ag), vec![b"alice".to_vec(), b"bob".to_vec()]);
    let proposal = ReInitProposal::new(
        GroupId::from_slice(NEW_ID),
        ProtocolVersion::Mls10,
        NEW,
        Extensions::empty(),
    );
    let bundle = ag
        .commit_builder()
        .add_proposal(Proposal::ReInit(Box::new(proposal.clone())))
        .load_psks(a.storage())?
        .build(a.rand(), a.crypto(), &a_key, |_| true)?
        .stage_commit(&a)?;
    let wire = bundle.into_commit().tls_serialize_detached()?;
    ag.merge_pending_commit(&a)?;
    let message = bg.process_message(&b, protocol(&wire)?)?;
    let ProcessedMessageContent::StagedCommitMessage(commit) = message.into_content() else {
        bail!("expected ReInit commit");
    };
    let verified = commit.reinit_proposal().context("ReInit proposal")?.clone();
    assert_eq!(verified, proposal);
    bg.merge_staged_commit(&b, *commit)?;
    for (db, p, group, key) in [(&a_tx, &a, &mut ag, &a_key), (&b_tx, &b, &mut bg, &b_key)] {
        assert!(!group.is_active());
        assert!(group
            .create_message(p, key, b"must not leave predecessor")
            .is_err());
        save(
            db,
            "info",
            &group
                .reinit_info(proposal.clone())
                .context("suspended metadata")?,
        )?;
    }
    drop(a);
    drop(b);
    a_tx.commit()?;
    b_tx.commit()?;
    Ok(lab)
}

fn build_successor(lab: &Lab, owner_name: &str) -> Result<Vec<u8>> {
    let (a_db, b_db) = (lab.open("alice")?, lab.open("bob")?);
    let (a_tx, b_tx) = (a_db.unchecked_transaction()?, b_db.unchecked_transaction()?);
    let (a, b) = (provider(&a_tx), provider(&b_tx));
    for p in [&a, &b] {
        assert!(!load(p, OLD_ID)?.is_active());
    }
    let a_info: ReInitInfo = read(&a_tx, "info")?;
    let a_key = SignatureKeyPair::new(NEW.signature_algorithm())?;
    let b_key = SignatureKeyPair::new(NEW.signature_algorithm())?;
    a_key.store(a.storage())?;
    b_key.store(b.storage())?;
    save(&a_tx, "new_signer", &a_key.public().to_vec())?;
    save(&b_tx, "new_signer", &b_key.public().to_vec())?;
    let kp = KeyPackage::builder().build(NEW, &b, &b_key, credential("bob", &b_key))?;
    let (mut group, bundle) = MlsGroup::builder()
        .use_ratchet_tree_extension(true)
        .with_wire_format_policy(PURE_CIPHERTEXT_WIRE_FORMAT_POLICY)
        .number_of_resumption_psks(5)
        .reinit(a_info)
        .build_reinit(
            &a,
            &a_key,
            credential(owner_name, &a_key),
            [kp.key_package().clone()],
        )?;
    let wire = bundle
        .into_welcome_msg()
        .context("successor Welcome")?
        .tls_serialize_detached()?;
    // The test represents acceptance by a synthetic delivery journal, not production authority.
    group.merge_pending_commit(&a)?;
    assert_eq!(group.ciphersuite(), NEW);
    assert_eq!(group.epoch().as_u64(), 1);
    drop(a);
    drop(b);
    a_tx.commit()?;
    b_tx.commit()?;
    Ok(wire)
}
fn join_successor(db: &Connection, wire: &[u8]) -> Result<MlsGroup> {
    let p = provider(db);
    let info: ReInitInfo = read(db, "info")?;
    // Keep the upstream predecessor/parameter/epoch/credential-multiset checks enabled.
    let staged =
        StagedWelcome::build_from_reinit(&p, &MlsGroupJoinConfig::default(), welcome(wire)?, info)?
            .build()?;
    Ok(staged.into_group(&p)?)
}
fn signer(db: &Connection, p: &Provider<'_>) -> Result<SignatureKeyPair> {
    let public: Vec<u8> = read(db, "new_signer")?;
    SignatureKeyPair::read(p.storage(), &public, NEW.signature_algorithm()).context("stored signer")
}
fn receive(group: &mut MlsGroup, p: &Provider<'_>, wire: &[u8], expected: &[u8]) -> Result<()> {
    let message = group.process_message(p, protocol(wire)?)?;
    let ProcessedMessageContent::ApplicationMessage(payload) = message.into_content() else {
        bail!("expected application message");
    };
    assert_eq!(payload.into_bytes(), expected);
    Ok(())
}

#[test]
fn reinit_changes_suite_preserves_roster_and_survives_encrypted_reopen() -> Result<()> {
    let lab = suspended_pair()?;
    let wire = build_successor(&lab, "alice")?;
    {
        let db = lab.open("bob")?;
        // Failed Welcome parsing/verification cannot consume the valid KeyPackage.
        let tx = db.unchecked_transaction()?;
        let mut damaged = wire.clone();
        *damaged.last_mut().unwrap() ^= 1;
        assert!(join_successor(&tx, &damaged).is_err());
        tx.rollback()?;
        let tx = db.unchecked_transaction()?;
        let group = join_successor(&tx, &wire)?;
        assert_eq!(group.ciphersuite(), NEW);
        assert_eq!(roster(&group), vec![b"alice".to_vec(), b"bob".to_vec()]);
        tx.commit()?;
    }
    let seen = {
        let (a_db, b_db) = (lab.open("alice")?, lab.open("bob")?);
        let (a, b) = (provider(&a_db), provider(&b_db));
        let (mut ag, mut bg) = (load(&a, NEW_ID)?, load(&b, NEW_ID)?);
        assert_eq!(ag.confirmation_tag(), bg.confirmation_tag());
        assert_eq!(roster(&ag), roster(&bg));
        for p in [&a, &b] {
            assert!(!load(p, OLD_ID)?.is_active());
        }
        let wire = ag
            .create_message(&a, &signer(&a_db, &a)?, b"post-reinit text")?
            .tls_serialize_detached()?;
        let mut damaged = wire.clone();
        *damaged.last_mut().unwrap() ^= 1;
        assert!(bg.process_message(&b, protocol(&damaged)?).is_err());
        receive(&mut bg, &b, &wire, b"post-reinit text")?;
        let reply = bg
            .create_message(&b, &signer(&b_db, &b)?, b"post-reinit reply")?
            .tls_serialize_detached()?;
        receive(&mut ag, &a, &reply, b"post-reinit reply")?;
        wire
    };
    {
        let db = lab.open("bob")?;
        let p = provider(&db);
        let mut group = load(&p, NEW_ID)?;
        assert!(group.process_message(&p, protocol(&seen)?).is_err());
        assert_eq!(group.ciphersuite(), NEW);
    }
    for name in ["alice", "bob"] {
        let raw = std::fs::read(lab.0.join(name))?;
        assert!(!raw.starts_with(b"SQLite format 3"));
        assert!(!raw
            .windows(b"post-reinit text".len())
            .any(|x| x == b"post-reinit text"));
    }
    Ok(())
}

#[test]
fn reinit_rejects_successor_with_replaced_member_without_consuming_join_state() -> Result<()> {
    let lab = suspended_pair()?;
    let wire = build_successor(&lab, "mallory")?;
    let db = lab.open("bob")?;
    let tx = db.unchecked_transaction()?;
    let error = join_successor(&tx, &wire)
        .err()
        .context("wrong roster accepted")?;
    assert!(
        error.to_string() == "Members of the successor group do not match those of the old group.",
        "{error}"
    );
    tx.rollback()?;
    let p = provider(&db);
    assert!(!load(&p, OLD_ID)?.is_active());
    assert!(MlsGroup::load(p.storage(), &GroupId::from_slice(NEW_ID))?.is_none());
    Ok(())
}
