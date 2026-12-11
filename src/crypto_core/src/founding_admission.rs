//! Rust-only batch MLS mechanism. The trusted directory caller must verify the
//! saved signed consent and current KT evidence in this same writer transaction.
//! No JSON operation, server lease authorization, or transport capability is added.
use super::*;
use serde::Deserialize;
use std::collections::{BTreeMap, BTreeSet};

pub(crate) const DOMAIN: &[u8] = b"SecureMesh/group-founding/prepared/v1\0";
#[derive(Clone, Debug, Serialize, Deserialize, Eq, PartialEq)]
#[serde(deny_unknown_fields)]
pub struct FoundingMember {
    pub device: String,
    pub key: [u8; 32],
}
#[derive(Clone, Debug, Serialize, Deserialize, Eq, PartialEq)]
#[serde(deny_unknown_fields)]
pub struct FoundingContext {
    pub group: String,
    pub invitation: String,
    pub digest: [u8; 32],
    pub creator: String,
    pub expires: u64,
    pub members: Vec<FoundingMember>,
}
#[derive(Clone, Debug, Serialize, Deserialize, Eq, PartialEq)]
#[serde(deny_unknown_fields)]
pub struct FoundingLease {
    pub device: String,
    pub lease: String,
    pub reference: [u8; 32],
}
#[derive(Clone, Debug, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct FoundingPackage {
    pub binding: FoundingLease,
    pub keypackage: Vec<u8>,
}
#[derive(Clone, Debug, Serialize, Deserialize, Eq, PartialEq)]
#[serde(deny_unknown_fields)]
pub struct FoundingPrepared {
    pub context: FoundingContext,
    pub leases: Vec<FoundingLease>,
    pub commit: Vec<u8>,
    pub welcome: Vec<u8>,
    pub signature: Vec<u8>,
}
fn canonical(id: &str) -> Result<()> {
    let parsed = uuid::Uuid::parse_str(id)?;
    ensure!(
        !parsed.is_nil() && parsed.to_string() == id,
        "noncanonical founding identifier"
    );
    Ok(())
}
fn context(db: &Connection, c: &FoundingContext) -> Result<String> {
    canonical(&c.group)?;
    canonical(&c.invitation)?;
    canonical(&c.creator)?;
    ensure!(
        (3..=64).contains(&c.members.len())
            && c.members.windows(2).all(|p| p[0].device < p[1].device),
        "invalid founding members"
    );
    let mut keys = BTreeSet::new();
    for m in &c.members {
        canonical(&m.device)?;
        ensure!(keys.insert(m.key), "duplicate founding signing key");
    }
    let (own, _) = trusted_handoff_owner(db)?;
    let own_key = B64.decode(meta(db, "public")?)?;
    ensure!(
        pinned_key(db, &own)?.as_deref() == Some(own_key.as_slice()),
        "KEY_CHANGED_REJECTED"
    );
    ensure!(
        c.members
            .iter()
            .any(|m| m.device == own && m.key.as_slice() == own_key)
            && c.members.iter().any(|m| m.device == c.creator),
        "local/creator founding key missing"
    );
    let now = std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)?
        .as_secs();
    ensure!(
        now <= c.expires && c.expires.saturating_sub(now) <= 86400,
        "founding admission expired"
    );
    Ok(own)
}
fn leases(c: &FoundingContext, items: &[FoundingLease]) -> Result<()> {
    ensure!(
        items.len() + 1 == c.members.len() && items.windows(2).all(|p| p[0].device < p[1].device),
        "incomplete founding leases"
    );
    let expected: BTreeSet<_> = c
        .members
        .iter()
        .filter(|m| m.device != c.creator)
        .map(|m| m.device.as_str())
        .collect();
    let mut refs = BTreeSet::new();
    let mut ids = BTreeSet::new();
    let mut devices = BTreeSet::new();
    for item in items {
        canonical(&item.device)?;
        canonical(&item.lease)?;
        ensure!(
            ids.insert(&item.lease)
                && refs.insert(item.reference)
                && devices.insert(item.device.as_str()),
            "duplicate founding lease/package"
        );
    }
    ensure!(devices == expected, "wrong founding lease audience");
    Ok(())
}
fn statement(prepared: &FoundingPrepared) -> Result<Vec<u8>> {
    let body = serde_json::to_vec(&(
        &prepared.context,
        &prepared.leases,
        Sha256::digest(&prepared.commit).as_slice(),
        Sha256::digest(&prepared.welcome).as_slice(),
        1u64,
    ))?;
    Ok([DOMAIN, Sha256::digest(body).as_slice()].concat())
}
fn pin_members(db: &Connection, c: &FoundingContext) -> Result<()> {
    for m in &c.members {
        enrollment::execute_pin(db, &m.device, &m.key)?;
    }
    Ok(())
}
fn exact_group(db: &Connection, g: &MlsGroup, c: &FoundingContext) -> Result<()> {
    ensure!(
        g.is_active()
            && g.epoch().as_u64() == 1
            && g.pending_commit().is_none()
            && g.pending_proposals().next().is_none()
            && g.group_id().as_slice() == c.group.as_bytes(),
        "wrong founding MLS state"
    );
    suite_policy::check(g.ciphersuite())?;
    let expected: BTreeMap<_, _> = c
        .members
        .iter()
        .map(|m| (m.device.clone(), m.key.to_vec()))
        .collect();
    ensure!(
        roster::members(g)? == expected,
        "founding MLS audience mismatch"
    );
    check_group(db, g)
}
fn reserve(db: &Connection, c: &FoundingContext, items: &[FoundingLease]) -> Result<()> {
    db.execute_batch("CREATE TABLE IF NOT EXISTS founding_package_reservations(reference BLOB PRIMARY KEY,lease TEXT NOT NULL UNIQUE,group_id TEXT NOT NULL,invitation TEXT NOT NULL,device TEXT NOT NULL,expires INTEGER NOT NULL) STRICT;")?;
    for item in items {
        let count=db.execute("INSERT INTO founding_package_reservations VALUES(?1,?2,?3,?4,?5,?6)
            ON CONFLICT(reference) DO UPDATE SET reference=excluded.reference
            WHERE lease=excluded.lease AND group_id=excluded.group_id AND invitation=excluded.invitation AND device=excluded.device AND expires=excluded.expires",
            params![item.reference,item.lease,c.group,c.invitation,item.device,i64::try_from(c.expires)?])?;
        ensure!(count == 1, "founding KeyPackage already reserved");
    }
    let count: i64 = db.query_row(
        "SELECT count(*) FROM founding_package_reservations",
        [],
        |r| r.get(0),
    )?;
    ensure!(count <= 4096, "founding reservation capacity reached");
    Ok(())
}
fn provider(db: &Connection) -> Provider<'_> {
    Provider {
        crypto: RustCrypto::default(),
        storage: SqliteStorageProvider::new(db),
    }
}

/// Generate exactly one locally reserved recipient KeyPackage for this consent.
#[flutter_rust_bridge::frb(ignore)]
pub fn offer_founding_in_transaction(
    tx: &rusqlite::Transaction<'_>,
    c: &FoundingContext,
    lease: &str,
) -> Result<FoundingPackage> {
    let own = context(tx, c)?;
    ensure!(own != c.creator, "creator needs no founding KeyPackage");
    canonical(lease)?;
    let state_key = format!("founding-offer:{}", c.group);
    if let Some(raw) = tx
        .query_row(
            "SELECT value FROM app_meta WHERE key=?",
            [&state_key],
            |r| r.get::<_, String>(0),
        )
        .optional()?
    {
        let (prior, package): (FoundingContext, FoundingPackage) = serde_json::from_str(&raw)?;
        ensure!(
            prior == *c && package.binding.lease == lease,
            "founding offer retry changed"
        );
        return Ok(package);
    }
    let count: i64 = tx.query_row(
        "SELECT count(*) FROM app_meta WHERE key LIKE 'founding-offer:%'",
        [],
        |r| r.get(0),
    )?;
    ensure!(count < 64, "founding offer capacity reached");
    let p = provider(tx);
    ensure!(
        MlsGroup::load(p.storage(), &GroupId::from_slice(c.group.as_bytes()))?.is_none(),
        "founding offer group already exists"
    );
    let signer = SignatureKeyPair::read(
        p.storage(),
        &B64.decode(meta(tx, "public")?)?,
        SUITE.signature_algorithm(),
    )
    .context("founding signer missing")?;
    let bundle = KeyPackage::builder()
        .leaf_node_capabilities(suite_policy::capabilities())
        .key_package_lifetime(Lifetime::new(86400))
        .build(SUITE, &p, &signer, credential(&own, &signer))?;
    let kp = bundle.key_package();
    let package = FoundingPackage {
        binding: FoundingLease {
            device: own,
            lease: lease.into(),
            reference: kp.hash_ref(p.crypto())?.as_slice().try_into()?,
        },
        keypackage: kp.tls_serialize_detached()?,
    };
    reserve(tx, c, std::slice::from_ref(&package.binding))?;
    set_meta(tx, &state_key, &serde_json::to_string(&(c, &package))?)?;
    Ok(package)
}

/// Trusted Rust-only mechanism; caller owns a writer transaction and live KT
/// authorization. Any error must roll back this operation (including MLS writes).
#[flutter_rust_bridge::frb(ignore)]
pub fn prepare_founding_in_transaction(
    tx: &rusqlite::Transaction<'_>,
    c: &FoundingContext,
    packages: &[FoundingPackage],
) -> Result<FoundingPrepared> {
    let own = context(tx, c)?;
    ensure!(own == c.creator, "only founding creator may prepare");
    ensure!(
        packages
            .iter()
            .map(|p| p.keypackage.len())
            .try_fold(0usize, usize::checked_add)
            .is_some_and(|n| n <= 256 * 1024),
        "oversized founding packages"
    );
    let bindings: Vec<_> = packages.iter().map(|p| p.binding.clone()).collect();
    leases(c, &bindings)?;
    let p = provider(tx);
    let mut validated = Vec::new();
    for package in packages {
        ensure!(
            (1..=16 * 1024).contains(&package.keypackage.len()),
            "invalid founding KeyPackage size"
        );
        let kp = suite_policy::keypackage(&package.keypackage, p.crypto())?;
        let credential = BasicCredential::try_from(kp.leaf_node().credential().clone())?;
        let expected = c
            .members
            .iter()
            .find(|m| m.device == package.binding.device)
            .context("unknown founding package")?;
        ensure!(
            credential.identity() == expected.device.as_bytes()
                && kp.leaf_node().signature_key().as_slice() == expected.key
                && kp.hash_ref(p.crypto())?.as_slice() == package.binding.reference,
            "founding KeyPackage binding mismatch"
        );
        validated.push(kp);
    }
    let state_key = format!("founding-prepared:{}", c.group);
    let prior: Option<String> = tx
        .query_row(
            "SELECT value FROM app_meta WHERE key=?",
            [&state_key],
            |r| r.get(0),
        )
        .optional()?;
    if let Some(raw) = prior {
        let old: FoundingPrepared = serde_json::from_str(&raw)?;
        ensure!(
            old.context == *c && old.leases == bindings,
            "founding prepare retry changed"
        );
        exact_group(tx, &load_group(&p, &c.group)?, c)?;
        return Ok(old);
    }
    ensure!(
        MlsGroup::load(p.storage(), &GroupId::from_slice(c.group.as_bytes()))?.is_none(),
        "founding group already exists"
    );
    reserve(tx, c, &bindings)?;
    pin_members(tx, c)?;
    let signer = SignatureKeyPair::read(
        p.storage(),
        &B64.decode(meta(tx, "public")?)?,
        SUITE.signature_algorithm(),
    )
    .context("founding signer missing")?;
    let config = MlsGroupCreateConfig::builder()
        .ciphersuite(SUITE)
        .capabilities(suite_policy::capabilities())
        .use_ratchet_tree_extension(true)
        .wire_format_policy(PURE_CIPHERTEXT_WIRE_FORMAT_POLICY)
        .build();
    let mut group = MlsGroup::new_with_group_id(
        &p,
        &signer,
        &config,
        GroupId::from_slice(c.group.as_bytes()),
        credential(&own, &signer),
    )?;
    let (commit, welcome, _) = group.add_members(&p, &signer, &validated)?;
    group.merge_pending_commit(&p)?;
    exact_group(tx, &group, c)?;
    let mut result = FoundingPrepared {
        context: c.clone(),
        leases: bindings,
        commit: commit.tls_serialize_detached()?,
        welcome: welcome.tls_serialize_detached()?,
        signature: vec![],
    };
    ensure!(
        result.commit.len() <= 32768 && result.welcome.len() <= 32768,
        "founding MLS output exceeds existing limits"
    );
    result.signature = signer
        .sign(&statement(&result)?)
        .map_err(|_| anyhow!("founding signature failed"))?;
    set_meta(tx, &state_key, &serde_json::to_string(&result)?)?;
    Ok(result)
}

/// Join only the exact independently approved audience. Failed staging must roll
/// back the enclosing operation so OpenMLS one-use KeyPackage state is preserved.
#[flutter_rust_bridge::frb(ignore)]
pub fn join_founding_in_transaction(
    tx: &rusqlite::Transaction<'_>,
    expected: &FoundingContext,
    prepared: &FoundingPrepared,
) -> Result<()> {
    let own = context(tx, expected)?;
    ensure!(
        own != expected.creator && prepared.context == *expected,
        "wrong founding recipient/context"
    );
    leases(expected, &prepared.leases)?;
    ensure!(
        prepared.welcome.len() <= 32768
            && prepared.commit.len() <= 32768
            && prepared.signature.len() == 64,
        "invalid founding wire size"
    );
    let offered: String = meta(tx, &format!("founding-offer:{}", expected.group))?;
    let (offered_context, offered_package): (FoundingContext, FoundingPackage) =
        serde_json::from_str(&offered)?;
    ensure!(
        offered_context == *expected
            && prepared
                .leases
                .iter()
                .any(|l| *l == offered_package.binding && l.device == own),
        "Welcome differs from local founding offer"
    );
    verify_founding_public(expected, prepared)?;
    let p = provider(tx);
    let welcome = suite_policy::welcome(&prepared.welcome)?;
    let state_key = format!("founding-joined:{}", expected.group);
    let encoded = serde_json::to_string(prepared)?;
    if let Some(old) = tx
        .query_row(
            "SELECT value FROM app_meta WHERE key=?",
            [&state_key],
            |r| r.get::<_, String>(0),
        )
        .optional()?
    {
        ensure!(old == encoded, "founding join retry changed");
        exact_group(tx, &load_group(&p, &expected.group)?, expected)?;
        return Ok(());
    }
    ensure!(
        MlsGroup::load(p.storage(), &GroupId::from_slice(expected.group.as_bytes()))?.is_none(),
        "founding recipient group exists"
    );
    reserve(tx, expected, &prepared.leases)?;
    pin_members(tx, expected)?;
    let config = MlsGroupJoinConfig::builder()
        .wire_format_policy(PURE_CIPHERTEXT_WIRE_FORMAT_POLICY)
        .build();
    let group = StagedWelcome::new_from_welcome(&p, &config, welcome, None)?.into_group(&p)?;
    exact_group(tx, &group, expected)?;
    set_meta(tx, &state_key, &encoded)?;
    Ok(())
}

/// Public structural/signature validation only. The caller must independently
/// authenticate the expected audience; this does not verify account-root/KT consent.
#[flutter_rust_bridge::frb(ignore)]
pub fn verify_founding_public(
    expected: &FoundingContext,
    prepared: &FoundingPrepared,
) -> Result<()> {
    ensure!(prepared.context == *expected, "founding context differs");
    leases(expected, &prepared.leases)?;
    ensure!(
        prepared.welcome.len() <= 32768
            && prepared.commit.len() <= 32768
            && prepared.signature.len() == 64,
        "invalid founding wire size"
    );
    let crypto = RustCrypto::default();
    let creator = expected
        .members
        .iter()
        .find(|m| m.device == expected.creator)
        .context("missing creator")?;
    use openmls_traits::crypto::OpenMlsCrypto;
    crypto.verify_signature(
        SignatureScheme::ED25519,
        &statement(prepared)?,
        &creator.key,
        &prepared.signature,
    )?;
    let welcome = suite_policy::welcome(&prepared.welcome)?;
    let actual: BTreeSet<_> = welcome
        .secrets()
        .iter()
        .map(|s| s.new_member().as_slice().to_vec())
        .collect();
    let refs: BTreeSet<_> = prepared
        .leases
        .iter()
        .map(|l| l.reference.to_vec())
        .collect();
    ensure!(
        welcome.secrets().len() == refs.len() && actual == refs,
        "Welcome recipient references differ"
    );
    Ok(())
}
