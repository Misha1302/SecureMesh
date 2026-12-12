//! Public server-side inspection is not client root/KT verification. Server
//! authorization additionally requires every named device's authenticated session.
use crate::group_invitation::FoundingInvitation;
use anyhow::{ensure, Context, Result};
use base64::{engine::general_purpose::STANDARD as B64, Engine};
use securemesh_crypto::api::{
    verify_founding_activation_public, verify_founding_public, verify_founding_receipt_public,
    FoundingActivation, FoundingContext, FoundingMember, FoundingPrepared, FoundingReceipt,
};
use serde_json::{json, Value};
use sha2::{Digest, Sha256};

pub fn inspect(input: &str) -> Result<Value> {
    ensure!(input.len() <= 512 * 1024, "oversized founding request");
    let request: Value = serde_json::from_str(input)?;
    let encoded = request["invitation"]
        .as_str()
        .context("missing invitation")?;
    ensure!(encoded.len() <= 12000, "oversized invitation");
    let raw = B64.decode(encoded)?;
    let invite = FoundingInvitation::parse(&raw)?;
    let now = crate::witness::unix_time_seconds()?;
    ensure!(
        invite.issued <= now && now <= invite.expires,
        "expired invitation"
    );
    let mut display = FoundingInvitation::inspect_unverified(&raw)?;
    display["digest"] = json!(B64.encode(invite.digest()));
    display["transcriptHash"] = json!(B64.encode(Sha256::digest(&raw)));
    if !request["prepared"].is_null() {
        let prepared: FoundingPrepared = serde_json::from_value(request["prepared"].clone())?;
        let mut members: Vec<_> = invite
            .audience
            .iter()
            .flat_map(|a| {
                a.devices.iter().map(|(id, key)| FoundingMember {
                    device: id.to_string(),
                    key: *key,
                })
            })
            .collect();
        members.sort_by(|a, b| a.device.cmp(&b.device));
        let expected = FoundingContext {
            group: invite.group.to_string(),
            invitation: invite.invitation.to_string(),
            digest: invite.digest(),
            creator: invite.inviter_device.to_string(),
            expires: invite.expires,
            members,
        };
        verify_founding_public(&expected, &prepared)?;
        let canonical = serde_json::to_string(&prepared)?;
        display["preparedHash"] = json!(B64.encode(Sha256::digest(canonical.as_bytes())));
        display["leases"] = json!(prepared
            .leases
            .iter()
            .map(|l| json!({"device":l.device,"lease":l.lease,"reference":B64.encode(l.reference)}))
            .collect::<Vec<_>>());
        display["preparedCanonical"] = json!(canonical);
        display["creatorSignatureValid"] = json!(true);
        if !request["receipts"].is_null() {
            let receipts: Vec<FoundingReceipt> =
                serde_json::from_value(request["receipts"].clone())?;
            ensure!(
                receipts.len() <= prepared.context.members.len()
                    && receipts.windows(2).all(|p| p[0].device < p[1].device),
                "invalid receipt set"
            );
            for receipt in &receipts {
                verify_founding_receipt_public(&prepared, receipt)?;
            }
            display["receipts"] = json!(receipts
                .iter()
                .map(|r| Ok(json!({"device":r.device,
                "canonical":serde_json::to_string(r)?})))
                .collect::<Result<Vec<Value>>>()?);
            if receipts.len() == prepared.context.members.len() {
                let activation = FoundingActivation { prepared, receipts };
                verify_founding_activation_public(&activation)?;
                display["activationCanonical"] = json!(serde_json::to_string(&activation)?);
            }
        }
    }
    Ok(display)
}
