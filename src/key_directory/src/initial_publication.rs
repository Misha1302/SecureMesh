//! Public validation of an initial publication; never independent client pinning.
use crate::{
    contact::{canonical_id, public_key, DeviceAddress},
    roster::Roster,
};
use akd::{AkdLabel, AkdValue};
use anyhow::{ensure, Result};
use ed25519_dalek::Signature;
pub use securemesh_crypto::api::InitialRosterPublication;

pub(crate) fn checked_updates(p: &InitialRosterPublication) -> Result<Vec<(AkdLabel, AkdValue)>> {
    let statement = securemesh_crypto::api::initial_publication_statement(p)?;
    ensure!(
        p.endorsement.len() == 64,
        "invalid device endorsement length"
    );
    public_key(&p.device_key)?
        .verify_strict(&statement, &Signature::from_slice(&p.endorsement)?)?;
    let account = canonical_id(&p.account)?;
    let roster = Roster::verify(&p.signed_roster, account, &public_key(&p.root)?)?;
    ensure!(
        roster.version() == 1
            && roster.device_count() == 1
            && roster.active_device_count() == 1
            && roster.contains_active_key(&p.device, &p.device_key)?,
        "initial publication must contain exactly the actual device"
    );
    let address = DeviceAddress::parse(&p.account, &p.device)?;
    Ok(vec![
        (
            crate::roster::label(account),
            AkdValue(p.signed_roster.clone()),
        ),
        address.publication(p.device.as_bytes(), &p.device_key)?,
    ])
}

/// Authenticated complete device-set snapshot supplied by the fenced caller.
/// Constructing this value does not authenticate an account or establish freshness.
#[derive(Clone, Debug)]
pub struct InitialAccountSnapshot {
    pub account: String,
    pub active_devices: Vec<(String, [u8; 32])>,
}
pub fn validate_initial_for_snapshot(
    p: &InitialRosterPublication,
    snapshot: &InitialAccountSnapshot,
) -> Result<()> {
    canonical_id(&snapshot.account)?;
    ensure!(
        p.account == snapshot.account && snapshot.active_devices.len() == 1,
        "initial publication requires the complete single-device account"
    );
    let (device, key) = &snapshot.active_devices[0];
    ensure!(
        &p.device == device && &p.device_key == key,
        "publication endorsement is not from the authenticated current device"
    );
    checked_updates(p)?;
    Ok(())
}
