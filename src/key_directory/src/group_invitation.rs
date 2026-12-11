//! Founding-group consent wire format only: no MLS admission or transport authority.
use crate::{
    contact::{canonical_id, public_key},
    Checkpoint,
};
use anyhow::{ensure, Context, Result};
use ed25519_dalek::{Signature, Signer, SigningKey, VerifyingKey};
use sha2::{Digest, Sha256};
use std::collections::BTreeSet;
use uuid::Uuid;

const INVITE: &[u8] = b"SecureMesh/group-founding/invitation/v1\0";
const ACCEPT: &[u8] = b"SecureMesh/group-founding/acceptance/v1\0";
pub const MAX_INVITATION_BYTES: usize = 8192;
pub const MAX_LIFETIME_SECONDS: u64 = 24 * 60 * 60;

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum Role {
    Owner,
    Admin,
    Member,
}
impl Role {
    fn byte(self) -> u8 {
        match self {
            Self::Owner => 1,
            Self::Admin => 2,
            Self::Member => 3,
        }
    }
    fn parse(value: u8) -> Result<Self> {
        match value {
            1 => Ok(Self::Owner),
            2 => Ok(Self::Admin),
            3 => Ok(Self::Member),
            _ => anyhow::bail!("unknown founding role"),
        }
    }
}

#[derive(Clone, Debug)]
pub struct Audience {
    pub(crate) account: Uuid,
    pub(crate) role: Role,
    pub(crate) devices: Vec<(Uuid, [u8; 32])>,
}
impl Audience {
    pub fn new(account: &str, role: Role, devices: Vec<(String, [u8; 32])>) -> Result<Self> {
        Ok(Self {
            account: canonical_id(account)?,
            role,
            devices: devices
                .into_iter()
                .map(|(id, key)| Ok((canonical_id(&id)?, key)))
                .collect::<Result<_>>()?,
        })
    }
}

#[derive(Clone, Debug)]
pub struct FoundingInvitation {
    pub(crate) group: Uuid,
    pub(crate) invitation: Uuid,
    pub(crate) vrf: [u8; 32],
    pub(crate) checkpoint: Checkpoint,
    pub(crate) issued: u64,
    pub(crate) expires: u64,
    pub(crate) inviter_account: Uuid,
    pub(crate) inviter_device: Uuid,
    pub(crate) audience: Vec<Audience>,
}
impl FoundingInvitation {
    /// A proposal for one batch Add from epoch0 to epoch1. Sorted full active
    /// audiences only; no existing-group role changes or admissions are represented.
    #[allow(clippy::too_many_arguments)]
    pub fn new(
        group: &str,
        invitation: &str,
        vrf: [u8; 32],
        checkpoint: Checkpoint,
        issued: u64,
        expires: u64,
        inviter_account: &str,
        inviter_device: &str,
        audience: Vec<Audience>,
    ) -> Result<Self> {
        let value = Self {
            group: canonical_id(group)?,
            invitation: canonical_id(invitation)?,
            vrf,
            checkpoint,
            issued,
            expires,
            inviter_account: canonical_id(inviter_account)?,
            inviter_device: canonical_id(inviter_device)?,
            audience,
        };
        value.validate()?;
        Ok(value)
    }
    fn validate(&self) -> Result<()> {
        ensure!(
            !self.group.is_nil() && !self.invitation.is_nil() && self.checkpoint.epoch > 0,
            "invalid founding coordinates"
        );
        ensure!(
            self.issued > 0
                && self
                    .expires
                    .checked_sub(self.issued)
                    .is_some_and(|n| n > 0 && n <= MAX_LIFETIME_SECONDS),
            "invalid invitation lifetime"
        );
        ensure!(
            (3..=16).contains(&self.audience.len())
                && self
                    .audience
                    .windows(2)
                    .all(|a| a[0].account < a[1].account),
            "invalid founding account set"
        );
        let mut ids = BTreeSet::new();
        let mut keys = BTreeSet::new();
        let mut owners = 0;
        for account in &self.audience {
            ensure!(
                !account.account.is_nil()
                    && (1..=20).contains(&account.devices.len())
                    && account.devices.windows(2).all(|d| d[0].0 < d[1].0),
                "invalid founding device set"
            );
            if account.role == Role::Owner {
                owners += 1;
                ensure!(
                    account.account == self.inviter_account
                        && account.devices.iter().any(|d| d.0 == self.inviter_device),
                    "inviter must be founding owner and active device"
                );
            }
            for (id, key) in &account.devices {
                public_key(key)?;
                ensure!(
                    !id.is_nil() && ids.insert(*id) && keys.insert(*key),
                    "ambiguous founding device ownership"
                );
            }
        }
        ensure!(
            owners == 1 && ids.len() <= 64,
            "invalid founding owner or device count"
        );
        Ok(())
    }
    pub(crate) fn body(&self) -> Vec<u8> {
        let mut out = INVITE.to_vec();
        out.extend(self.group.as_bytes());
        out.extend(self.invitation.as_bytes());
        out.extend(self.vrf);
        out.extend(self.checkpoint.epoch.to_be_bytes());
        out.extend(self.checkpoint.root);
        out.extend(1u16.to_be_bytes()); // Existing classical MLS suite only; no PQ qualification.
        out.extend(1u64.to_be_bytes()); // Founding batch Add terminal epoch.
        out.extend(self.issued.to_be_bytes());
        out.extend(self.expires.to_be_bytes());
        out.extend(self.inviter_account.as_bytes());
        out.extend(self.inviter_device.as_bytes());
        out.extend((self.audience.len() as u16).to_be_bytes());
        for a in &self.audience {
            out.extend(a.account.as_bytes());
            out.push(a.role.byte());
            out.extend((a.devices.len() as u16).to_be_bytes());
            for (id, key) in &a.devices {
                out.extend(id.as_bytes());
                out.extend(key);
            }
        }
        out
    }
    pub fn digest(&self) -> [u8; 32] {
        Sha256::digest(self.body()).into()
    }
    /// Caller supplies the separately managed account root, as for roster publication.
    /// This does not implement an account-root UI or native key lifecycle.
    pub fn sign(&self, root: &SigningKey) -> Vec<u8> {
        let mut body = self.body();
        body.extend(root.sign(&body).to_bytes());
        body
    }
    pub fn acceptance(&self, account: &str, root: &SigningKey) -> Result<Vec<u8>> {
        let account = canonical_id(account)?;
        ensure!(
            self.audience.iter().any(|a| a.account == account),
            "account not invited"
        );
        let mut body = ACCEPT.to_vec();
        body.extend(self.digest());
        body.extend(account.as_bytes());
        body.extend(root.sign(&body).to_bytes());
        Ok(body)
    }
    /// Display only: bounded parsing is not signature, KT, or inviter verification.
    /// A UI must not mark this proposal verified until the Store verifier succeeds.
    pub fn inspect_unverified(raw: &[u8]) -> Result<serde_json::Value> {
        let value = Self::parse(raw)?;
        Ok(
            serde_json::json!({"verified":false,"version":1,"group":value.group.to_string(),
            "invitation":value.invitation.to_string(),"suite":1,"epoch":1,
            "directoryVrf":hex::encode(value.vrf),"checkpointEpoch":value.checkpoint.epoch,
            "checkpointRoot":hex::encode(value.checkpoint.root),"issued":value.issued,"expires":value.expires,
            "inviterAccount":value.inviter_account.to_string(),"inviterDevice":value.inviter_device.to_string(),
            "accounts":value.audience.iter().map(|a|serde_json::json!({"account":a.account.to_string(),
                "role":match a.role {Role::Owner=>"owner",Role::Admin=>"admin",Role::Member=>"member"},
                "devices":a.devices.iter().map(|(id,key)|serde_json::json!({"device":id.to_string(),"signingKey":hex::encode(key)})).collect::<Vec<_>>()
            })).collect::<Vec<_>>() }),
        )
    }
    pub(crate) fn parse(raw: &[u8]) -> Result<Self> {
        ensure!(
            raw.len() <= MAX_INVITATION_BYTES && raw.len() >= 64,
            "invalid invitation size"
        );
        let mut fields = raw[..raw.len() - 64]
            .strip_prefix(INVITE)
            .context("wrong invitation context/version")?;
        let group = Uuid::from_bytes(take(&mut fields)?);
        let invitation = Uuid::from_bytes(take(&mut fields)?);
        let vrf = take(&mut fields)?;
        let checkpoint = Checkpoint {
            epoch: u64::from_be_bytes(take(&mut fields)?),
            root: take(&mut fields)?,
        };
        ensure!(
            u16::from_be_bytes(take(&mut fields)?) == 1
                && u64::from_be_bytes(take(&mut fields)?) == 1,
            "unsupported founding suite or epoch"
        );
        let issued = u64::from_be_bytes(take(&mut fields)?);
        let expires = u64::from_be_bytes(take(&mut fields)?);
        let inviter_account = Uuid::from_bytes(take(&mut fields)?);
        let inviter_device = Uuid::from_bytes(take(&mut fields)?);
        let count = usize::from(u16::from_be_bytes(take(&mut fields)?));
        ensure!((3..=16).contains(&count), "invalid account count");
        let mut audience = Vec::with_capacity(count);
        for _ in 0..count {
            let account = Uuid::from_bytes(take(&mut fields)?);
            let [role] = take(&mut fields)?;
            let role = Role::parse(role)?;
            let count = usize::from(u16::from_be_bytes(take(&mut fields)?));
            ensure!((1..=20).contains(&count), "invalid device count");
            let mut devices = Vec::with_capacity(count);
            for _ in 0..count {
                devices.push((Uuid::from_bytes(take(&mut fields)?), take(&mut fields)?));
            }
            audience.push(Audience {
                account,
                role,
                devices,
            });
        }
        ensure!(fields.is_empty(), "trailing invitation bytes");
        let value = Self {
            group,
            invitation,
            vrf,
            checkpoint,
            issued,
            expires,
            inviter_account,
            inviter_device,
            audience,
        };
        value.validate()?;
        Ok(value)
    }
    pub(crate) fn verify_signature(&self, raw: &[u8], root: &VerifyingKey) -> Result<()> {
        root.verify_strict(
            &self.body(),
            &Signature::from_slice(&raw[raw.len() - 64..])?,
        )?;
        Ok(())
    }
    pub(crate) fn verify_acceptance(
        &self,
        raw: &[u8],
        account: Uuid,
        root: &VerifyingKey,
    ) -> Result<()> {
        ensure!(
            raw.len() == ACCEPT.len() + 32 + 16 + 64,
            "invalid acceptance size"
        );
        let (body, signature) = raw.split_at(raw.len() - 64);
        let mut expected = ACCEPT.to_vec();
        expected.extend(self.digest());
        expected.extend(account.as_bytes());
        ensure!(body == expected, "acceptance transcript/account mismatch");
        root.verify_strict(body, &Signature::from_slice(signature)?)?;
        Ok(())
    }
}
fn take<const N: usize>(input: &mut &[u8]) -> Result<[u8; N]> {
    let (a, b) = input
        .split_at_checked(N)
        .context("truncated founding invitation")?;
    *input = b;
    Ok(a.try_into()?)
}
