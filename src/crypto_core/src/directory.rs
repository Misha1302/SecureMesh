use super::*;
use openmls_traits::crypto::OpenMlsCrypto;

/// Public-only AS validation. It never opens a store or accepts a private key.
pub(crate) fn validate(req: &Value) -> Result<Value> {
    let raw = suite_policy::KEY_PACKAGE.decode(req)?;
    let crypto = RustCrypto::default();
    let kp = suite_policy::keypackage(&raw, &crypto)?;
    let identity = BasicCredential::try_from(kp.leaf_node().credential().clone())?;
    ensure!(
        identity.identity() == s(req, "identity")?.as_bytes(),
        "identity binding mismatch"
    );
    ensure!(
        kp.leaf_node().signature_key().as_slice() == bytes(req, "public_key")?,
        "key binding mismatch"
    );
    Ok(json!({"reference":B64.encode(kp.hash_ref(&crypto)?.as_slice())}))
}

fn transcript(req: &Value, welcome: &[u8]) -> Result<Vec<u8>> {
    for field in ["group", "invitation", "lease", "sender", "recipient"] {
        let value = s(req, field)?;
        ensure!(
            uuid::Uuid::parse_str(value)?.to_string() == value,
            "invalid binding"
        );
    }
    let reference = bytes(req, "reference")?;
    ensure!(reference.len() == 32, "invalid welcome binding");
    ensure!(
        s(req, "sender")? != s(req, "recipient")?,
        "distinct devices required"
    );
    let parsed = suite_policy::welcome(welcome)?;
    let [secret] = parsed.secrets() else {
        bail!("expected one Welcome recipient");
    };
    ensure!(
        secret.new_member().as_slice() == reference,
        "Welcome KeyPackage reference mismatch"
    );
    Ok(format!(
        "SecureMesh/conversation-establish/v1\n{}\n{}\n{}\n{}\n{}\n{}\n{}\n1",
        s(req, "group")?,
        s(req, "invitation")?,
        s(req, "lease")?,
        s(req, "sender")?,
        s(req, "recipient")?,
        B64.encode(reference),
        B64.encode(Sha256::digest(welcome))
    )
    .into_bytes())
}

fn check_initial_group(
    db: &Connection,
    group: &MlsGroup,
    sender: &str,
    recipient: &str,
) -> Result<()> {
    let members = roster::members(group)?;
    ensure!(
        group.is_active()
            && group.epoch().as_u64() == 1
            && group.pending_commit().is_none()
            && group.pending_proposals().next().is_none()
            && !roster::reserved(db, std::str::from_utf8(group.group_id().as_slice())?)?
            && members.len() == 2
            && members.contains_key(sender)
            && members.contains_key(recipient),
        "invalid initial group"
    );
    for (device, key) in &members {
        ensure!(
            pin_status(db, device, key)? == "matches",
            "KEY_CHANGED_REJECTED"
        );
    }
    Ok(())
}

fn prepared_group(db: &Connection, p: &Provider, identity: &str, prepared: &Value) -> Result<()> {
    let binding = &prepared["binding"];
    ensure!(s(binding, "sender")? == identity, "sender mismatch");
    check_initial_group(
        db,
        &load_group(p, s(binding, "group")?)?,
        identity,
        s(binding, "recipient")?,
    )
}

pub(crate) fn validate_prepared(
    db: &Connection,
    p: &Provider,
    identity: &str,
    prepared: &Value,
) -> Result<()> {
    let saved: Value = serde_json::from_str(&meta(
        db,
        &format!("bootstrap:{}", s(prepared, "invitationId")?),
    )?)?;
    ensure!(&saved == prepared, "bootstrap input changed");
    prepared_group(db, p, identity, prepared)
}

fn consent(db: &Connection, req: &Value, identity: &str) -> Result<Value> {
    let invitation = s(req, "invitation")?;
    ensure!(
        uuid::Uuid::parse_str(invitation)?.to_string() == invitation,
        "invalid invitation"
    );
    match s(req, "op")? {
        "directory_consent" => {
            let sender = s(req, "sender")?;
            let key = bytes(req, "senderKey")?;
            let name = s(req, "username")?;
            ensure!(
                req["confirmed"] == true
                    && uuid::Uuid::parse_str(sender)?.to_string() == sender
                    && sender != identity
                    && (name.is_empty()
                        || ((3..=32).contains(&name.len())
                            && name.bytes().all(|b| b.is_ascii_lowercase()
                                || b.is_ascii_digit()
                                || b == b'_')))
                    && pin_status(db, sender, &key)? == "matches",
                "explicit consent for pinned sender required"
            );
            db.execute("INSERT INTO directory_consents(invitation,sender,sender_key,recipient,username) VALUES(?,?,?,?,?) ON CONFLICT(invitation) DO NOTHING",
                params![invitation,sender,key,identity,name])?;
            let matches: bool = db.query_row("SELECT sender=? AND sender_key=? AND recipient=? FROM directory_consents WHERE invitation=?",
                params![sender,key,identity,invitation], |r|r.get(0))?;
            ensure!(matches, "invitation sender changed");
        }
        "directory_withdraw_consent" => {
            db.execute("DELETE FROM directory_consents WHERE invitation=? AND recipient=? AND joined_group IS NULL",params![invitation,identity])?;
        }
        "directory_consent_status" => {}
        _ => bail!("unsupported consent operation"),
    }
    Ok(db.query_row("SELECT sender,sender_key,username,joined_group FROM directory_consents WHERE invitation=? AND recipient=?",
        params![invitation,identity], |r|Ok(json!({"accepted":true, "sender":r.get::<_,String>(0)?,
            "senderKey": B64.encode(r.get::<_,Vec<u8>>(1)?), "username":r.get::<_,String>(2)?, "group":r.get::<_,Option<String>>(3)?})))
        .optional()?.unwrap_or_else(||json!({"accepted":false})))
}

pub(super) fn execute(
    db: &Connection,
    p: &Provider,
    req: &Value,
    identity: &str,
    signer: &SignatureKeyPair,
) -> Result<Value> {
    if matches!(
        s(req, "op")?,
        "directory_consent" | "directory_consent_status" | "directory_withdraw_consent"
    ) {
        return consent(db, req, identity);
    }
    if s(req, "op")? == "directory_consent_package" {
        let invitation = s(req, "invitation")?;
        let (saved, sender, key): (Option<String>, String, Vec<u8>) = db.query_row(
            "SELECT keypackage,sender,sender_key FROM directory_consents WHERE invitation=? AND recipient=? AND joined_group IS NULL",
            params![invitation,identity], |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?)))?;
        ensure!(
            pin_status(db, &sender, &key)? == "matches",
            "KEY_CHANGED_REJECTED"
        );
        if let Some(package) = saved {
            // A parallel or repeated recovery can only replace the package it observed.
            if req["replace"] != package {
                return Ok(json!({"keypackage":package}));
            }
        }
        let package = super::execute(db, p, &json!({"op":"keypackage"}))?;
        db.execute(
            "UPDATE directory_consents SET keypackage=? WHERE invitation=? AND recipient=? AND joined_group IS NULL",
            params![s(&package, "keypackage")?, invitation, identity],
        )?;
        return Ok(package);
    }
    if s(req, "op")? == "directory_validate_prepared" {
        validate_prepared(db, p, identity, &req["request"])?;
        return Ok(json!({"current":true}));
    }
    if s(req, "op")? == "directory_pending" {
        let key = format!("bootstrap:{}", s(req, "invitation")?);
        let saved = db
            .query_row("SELECT value FROM app_meta WHERE key=?", [key], |r| {
                r.get::<_, String>(0)
            })
            .optional()?;
        return Ok(match saved {
            Some(saved) => {
                let request: Value = serde_json::from_str(&saved)?;
                prepared_group(db, p, identity, &request)?;
                json!({"prepared":true,"request":request})
            }
            None => json!({"prepared":false}),
        });
    }
    if s(req, "op")? == "directory_prepare" {
        let invitation = s(req, "invitation")?;
        let meta_key = format!("bootstrap:{invitation}");
        let old = db
            .query_row("SELECT value FROM app_meta WHERE key=?", [&meta_key], |r| {
                r.get::<_, String>(0)
            })
            .optional()?;
        if let Some(old) = old {
            let old: Value = serde_json::from_str(&old)?;
            ensure!(
                old["binding"]["lease"] == req["lease"]
                    && old["binding"]["reference"] == req["reference"]
                    && old["binding"]["recipient"] == req["recipient"],
                "bootstrap input changed"
            );
            prepared_group(db, p, identity, &old)?;
            return Ok(old);
        }
        let kp = suite_policy::keypackage(&suite_policy::KEY_PACKAGE.decode(req)?, p.crypto())?;
        ensure!(
            kp.hash_ref(p.crypto())?.as_slice() == bytes(req, "reference")?,
            "package reference mismatch"
        );
        let peer = BasicCredential::try_from(kp.leaf_node().credential().clone())?;
        ensure!(
            peer.identity() == s(req, "recipient")?.as_bytes(),
            "package recipient mismatch"
        );
        check_member(
            db,
            kp.leaf_node().credential(),
            kp.leaf_node().signature_key().as_slice(),
        )?;
        let group = uuid::Uuid::new_v4().to_string();
        super::execute(db, p, &json!({"op":"create","group":group}))?;
        let added = super::execute(
            db,
            p,
            &json!({"op":"add","group":group,"keypackage":s(req,"keypackage")?}),
        )?;
        let binding = json!({"op":"directory_sign","group":group,"invitation":invitation,"lease":s(req,"lease")?,"sender":identity,"recipient":s(req,"recipient")?,"reference":s(req,"reference")?,"welcome":added["welcome"]});
        let signed = execute(db, p, &binding, identity, signer)?;
        let result = json!({"id":group,"invitationId":invitation,"leaseId":s(req,"lease")?,"welcome":added["welcome"],"signature":signed["signature"],"binding":binding});
        set_meta(db, &meta_key, &serde_json::to_string(&result)?)?;
        return Ok(result);
    }
    let welcome = suite_policy::WELCOME.decode(req)?;
    let data = transcript(req, &welcome)?;
    match s(req, "op")? {
        "directory_sign" => {
            ensure!(s(req, "sender")? == identity, "sender mismatch");
            let group = load_group(p, s(req, "group")?)?;
            check_initial_group(db, &group, identity, s(req, "recipient")?)?;
            let signature = signer
                .sign(&data)
                .map_err(|_| anyhow!("signature rejected"))?;
            Ok(json!({"signature":B64.encode(signature)}))
        }
        "directory_join" => {
            ensure!(s(req, "recipient")? == identity, "recipient mismatch");
            let sender = s(req, "sender")?;
            let key = pinned_key(db, sender)?.context("sender key unavailable")?;
            ensure!(
                pin_status(db, sender, &key)? == "matches",
                "KEY_CHANGED_REJECTED"
            );
            p.crypto().verify_signature(
                SignatureScheme::ED25519,
                &data,
                &key,
                &bytes(req, "signature")?,
            )?;
            let gid = s(req, "group")?;
            let invitation = s(req, "invitation")?;
            let authorized = db.execute("UPDATE directory_consents SET joined_group=?1 WHERE invitation=?2 AND sender=?3 AND sender_key=?4 AND recipient=?5 AND (joined_group IS NULL OR joined_group=?1)",
                params![gid,invitation,sender,key,identity])?;
            ensure!(
                authorized == 1,
                "matching local invitation consent required"
            );
            let slot = format!("directory-join:{gid}");
            let binding = B64.encode(Sha256::digest(&data));
            if let Some(saved) = db
                .query_row("SELECT value FROM app_meta WHERE key=?", [&slot], |r| {
                    r.get::<_, String>(0)
                })
                .optional()?
            {
                ensure!(saved == binding, "directory join context changed");
                return Ok(json!({"already_joined":true}));
            }
            // Older stores only recorded the Welcome digest. It cannot prove which
            // invitation and lease were accepted for an already established group.
            ensure!(
                MlsGroup::load(p.storage(), &GroupId::from_slice(gid.as_bytes()))?.is_none(),
                "missing directory join context for existing group"
            );
            let mut join = req.clone();
            join["op"] = json!("join");
            join["expected_members"] = json!([sender, identity]);
            let result = super::execute(db, p, &join)?;
            check_initial_group(db, &load_group(p, gid)?, sender, identity)?;
            set_meta(db, &slot, &binding)?;
            Ok(result)
        }
        _ => bail!("unsupported directory operation"),
    }
}
