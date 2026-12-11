//! Explicit initial-directory publication intent, not a root pin or trust grant.
use super::*;
use serde::{Deserialize, Serialize};
const DOMAIN: &[u8] = b"SecureMesh/directory-initial/publication/v1\0";
#[derive(Clone, Debug, Eq, PartialEq, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct InitialRosterPublication {
    pub operation: String,
    pub account: String,
    pub device: String,
    pub device_key: [u8; 32],
    pub directory_vrf: [u8; 32],
    pub root: [u8; 32],
    pub signed_roster: Vec<u8>,
    pub endorsement: Vec<u8>,
}
#[flutter_rust_bridge::frb(ignore)]
pub fn initial_publication_statement(p: &InitialRosterPublication) -> Result<Vec<u8>> {
    for id in [&p.operation, &p.account, &p.device] {
        let parsed = uuid::Uuid::parse_str(id)?;
        ensure!(
            !parsed.is_nil() && parsed.to_string() == *id,
            "invalid publication identifier"
        );
    }
    ensure!(
        !p.signed_roster.is_empty() && p.signed_roster.len() <= 8192,
        "invalid initial roster size"
    );
    let body = serde_json::to_vec(&json!([
        p.operation,
        p.account,
        p.device,
        p.device_key,
        p.directory_vrf,
        p.root,
        Sha256::digest(&p.signed_roster).to_vec()
    ]))?;
    Ok([DOMAIN, Sha256::digest(body).as_slice()].concat())
}
/// No caller-supplied root or roster can be endorsed. The directory layer first
/// validates the existing actual local root and its self-only signed candidate.
#[flutter_rust_bridge::frb(ignore)]
pub fn initial_publication_in_transaction(
    tx: &rusqlite::Transaction<'_>,
    operation: &str,
) -> Result<InitialRosterPublication> {
    let (own, profile) = trusted_handoff_owner(tx)?;
    let public = trusted_device_signing_public(tx, &own)?;
    let (account, owner, vrf, root, roster): (String, String, [u8; 32], [u8; 32], Vec<u8>) = tx
        .query_row(
            "SELECT account,owner,vrf,public,initial_roster FROM kt_local_root WHERE slot=1",
            [],
            |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?, r.get(3)?, r.get(4)?)),
        )?;
    ensure!(
        owner == own && profile["userId"] == account,
        "publication owner differs"
    );
    let mut publication = InitialRosterPublication {
        operation: operation.into(),
        account,
        device: own,
        device_key: public,
        directory_vrf: vrf,
        root,
        signed_roster: roster,
        endorsement: vec![],
    };
    let statement = initial_publication_statement(&publication)?;
    let p = Provider {
        crypto: RustCrypto::default(),
        storage: SqliteStorageProvider::new(tx),
    };
    let signer = SignatureKeyPair::read(p.storage(), &public, SUITE.signature_algorithm())
        .context("device signer unavailable")?;
    publication.endorsement = signer
        .sign(&statement)
        .map_err(|_| anyhow!("device endorsement failed"))?;
    p.crypto().verify_signature(
        SUITE.signature_algorithm(),
        &statement,
        &public,
        &publication.endorsement,
    )?;
    tx.execute_batch("CREATE TABLE IF NOT EXISTS kt_initial_publication_intent(slot INTEGER PRIMARY KEY CHECK(slot=1),artifact TEXT NOT NULL) STRICT;")?;
    let raw = serde_json::to_string(&publication)?;
    let changed=tx.execute("INSERT INTO kt_initial_publication_intent VALUES(1,?1) ON CONFLICT(slot) DO UPDATE SET artifact=excluded.artifact WHERE artifact=excluded.artifact",[raw])?;
    ensure!(changed == 1, "initial publication intent changed");
    Ok(publication)
}
