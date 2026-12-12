//! Resumable account setup lives in the same SQLCipher transaction as the keys.
//! Account and store passwords are never journaled.
use super::*;

const DRAFT: &str = "onboarding_draft";

fn optional_meta(db: &Connection, key: &str) -> Result<Option<Value>> {
    let raw: Option<String> = db
        .query_row("SELECT value FROM app_meta WHERE key=?", [key], |r| {
            r.get(0)
        })
        .optional()?;
    raw.map(|value| Ok(serde_json::from_str(&value)?))
        .transpose()
}

fn principal(input: &Value) -> Result<(&str, &str)> {
    let endpoint = s(input, "endpoint")?;
    let username = s(input, "username")?;
    server_credential::validate_principal(endpoint, username)?;
    Ok((endpoint, username))
}

pub(super) fn server_credential(req: &Value) -> Result<String> {
    let credential = server_credential::derive_server_credential(
        s(req, "endpoint")?,
        s(req, "username")?,
        s(req, "password")?,
    )?;
    Ok(json!({"credential": credential}).to_string())
}

pub(super) fn prepare(db: &Connection, input: &Value, identity: &str) -> Result<()> {
    let (endpoint, username) = principal(input)?;
    let version = input
        .get("credentialVersion")
        .map_or(Some(1), Value::as_u64);
    ensure!(matches!(version, Some(1 | 2)), "invalid credential version");
    let registered = input["registeredHere"]
        .as_bool()
        .context("registration state")?;
    let mut draft = json!({
        "version": 1, "credentialVersion": version, "deviceId": identity,
        "endpoint": endpoint, "username": username, "registeredHere": registered,
        "loginUncertain": false,
    });
    if let Some(registration) = input.get("passkeyRegistration") {
        ensure!(version == Some(2) && !registered, "invalid passkey setup");
        let email = s(registration, "email")?;
        let name = s(registration, "displayName")?;
        let credential = s(registration, "credential")?;
        ensure!(
            !email.is_empty()
                && email.len() <= 1024
                && !name.is_empty()
                && name.len() <= 1024
                && credential.len() == 44
                && B64.decode(credential)?.len() == 32,
            "invalid passkey setup"
        );
        draft["passkeyRegistration"] = json!({
            "email": email, "displayName": name, "credential": credential, "stage": "register"
        });
    }
    set_meta(db, DRAFT, &draft.to_string())
}

pub(super) fn execute(db: &Connection, req: &Value, identity: &str) -> Result<Value> {
    let complete = optional_meta(db, "local_profile")?.is_some();
    let draft = optional_meta(db, DRAFT)?;
    if s(req, "op")? == "onboarding_state" {
        return if complete {
            Ok(json!({"stage": "complete"}))
        } else if let Some(draft) = draft {
            ensure!(s(&draft, "deviceId")? == identity, "draft device mismatch");
            Ok(
                json!({"stage": if draft.get("session").is_some() { "authenticated" } else { "prepared" }, "draft": draft}),
            )
        } else {
            Ok(json!({"stage": "missing"}))
        };
    }
    ensure!(!complete, "profile already complete");
    let mut draft = draft.context("missing onboarding draft")?;
    ensure!(s(&draft, "deviceId")? == identity, "draft device mismatch");
    match s(req, "op")? {
        "onboarding_passkey_register_attempt" => {
            let setup = &mut draft["passkeyRegistration"];
            ensure!(
                s(setup, "stage")? == "register",
                "registration already submitted"
            );
            let prior = setup["uncertain"].as_bool().unwrap_or(false);
            let email = s(req, "email")?;
            let display = s(req, "displayName")?;
            ensure!(
                !email.is_empty()
                    && email.len() <= 1024
                    && !display.is_empty()
                    && display.len() <= 1024,
                "invalid registration fields"
            );
            ensure!(
                !prior || (setup["email"] == email && setup["displayName"] == display),
                "registration already submitted"
            );
            setup["email"] = json!(email);
            setup["displayName"] = json!(display);
            setup["uncertain"] = json!(true);
            setup["firstAttempt"] = json!(!prior);
            set_meta(db, DRAFT, &draft.to_string())?;
            return Ok(json!({"priorUncertain":prior}));
        }
        "onboarding_passkey_register_rejected" => {
            let setup = &mut draft["passkeyRegistration"];
            ensure!(
                s(setup, "stage")? == "register",
                "registration already submitted"
            );
            ensure!(
                setup["firstAttempt"] == true,
                "registration outcome uncertain"
            );
            setup["uncertain"] = json!(false);
            setup["firstAttempt"] = json!(false);
        }
        "onboarding_passkey_stage" => {
            let from = s(&draft["passkeyRegistration"], "stage")?;
            let to = s(req, "stage")?;
            ensure!(
                matches!(
                    (from, to),
                    ("register", "verify")
                        | ("verify", "verifying")
                        | ("verifying", "verify")
                        | ("verifying", "enroll")
                ),
                "invalid passkey transition"
            );
            draft["passkeyRegistration"]["stage"] = json!(to);
            if to == "enroll" {
                draft["registeredHere"] = json!(true);
            }
        }
        "onboarding_passkey_pending" => {
            ensure!(
                s(&draft["passkeyRegistration"], "stage")? == "enroll"
                    && draft["session"]["trustState"] == "DEVICE_TRUSTED",
                "passkey enrollment not allowed"
            );
            let user = s(req, "userId")?;
            uuid::Uuid::parse_str(user)?;
            ensure!(
                draft["passkeyRegistration"]["pendingUserId"].is_null()
                    || draft["passkeyRegistration"]["pendingUserId"] == user,
                "account mismatch"
            );
            draft["passkeyRegistration"]["pendingUserId"] = json!(user);
        }
        "onboarding_attempt" => {
            ensure!(draft.get("session").is_none(), "session already saved");
            let prior = draft["loginUncertain"].as_bool().context("attempt state")?;
            draft["loginUncertain"] = json!(true);
            set_meta(db, DRAFT, &draft.to_string())?;
            return Ok(json!({"priorUncertain": prior}));
        }
        "onboarding_rejected" => {
            ensure!(draft.get("session").is_none(), "session already saved");
            // Called only for a conclusive first rejection, never an ambiguous
            // reply or a rejection after an earlier potentially accepted login.
            draft["loginUncertain"] = json!(false);
        }
        "onboarding_session" => {
            if let Some(registration) = draft.get("passkeyRegistration") {
                ensure!(
                    matches!(s(registration, "stage")?, "verifying" | "enroll"),
                    "email verification required"
                );
                // A successful bound login with the random registration credential
                // also proves a possibly lost email verification was committed.
                ensure!(
                    s(&req["session"], "trustState")? == "DEVICE_TRUSTED",
                    "device requires independent enrollment"
                );
                draft["registeredHere"] = json!(true);
                draft["passkeyRegistration"]["stage"] = json!("enroll");
            }
            draft["session"] = session::tokens(&req["session"], identity, false)?;
        }
        "onboarding_reauthenticate" => {
            draft
                .as_object_mut()
                .context("invalid draft")?
                .remove("session");
        }
        "onboarding_complete" => {
            let account = &req["account"];
            ensure!(
                s(account, "deviceId")? == identity,
                "account device mismatch"
            );
            uuid::Uuid::parse_str(s(account, "userId")?)?;
            let trust = s(account, "trustState")?;
            ensure!(
                matches!(trust, "DEVICE_TRUSTED" | "DEVICE_PENDING_TRUST"),
                "invalid account trust"
            );
            let mut profile = draft.get("session").context("missing session")?.clone();
            if let Some(registration) = draft.get("passkeyRegistration") {
                ensure!(
                    s(registration, "stage")? == "enroll"
                        && registration["pendingUserId"] == account["userId"]
                        && req["passkeyConfirmed"] == true
                        && trust == "DEVICE_TRUSTED"
                        && profile["trustState"] == "DEVICE_TRUSTED",
                    "passkey confirmation required"
                );
            }
            let registered = draft["registeredHere"]
                .as_bool()
                .context("registration state")?;
            profile["credentialVersion"] =
                draft.get("credentialVersion").cloned().unwrap_or(json!(1));
            profile["endpoint"] = draft["endpoint"].clone();
            profile["username"] = draft["username"].clone();
            profile["userId"] = account["userId"].clone();
            profile["requiresEnrollment"] = json!(
                !registered
                    || trust != "DEVICE_TRUSTED"
                    || profile["trustState"] != "DEVICE_TRUSTED"
            );
            profile["enrollmentVerified"] = json!(
                registered
                    && trust == "DEVICE_TRUSTED"
                    && profile["trustState"] == "DEVICE_TRUSTED"
            );
            set_meta(db, "local_profile", &profile.to_string())?;
            db.execute("DELETE FROM app_meta WHERE key=?", [DRAFT])?;
            return Ok(json!({"saved": true}));
        }
        _ => bail!("unknown onboarding operation"),
    }
    set_meta(db, DRAFT, &draft.to_string())?;
    Ok(json!({"saved": true}))
}

#[cfg(test)]
mod credential_tests {
    use super::*;

    #[test]
    fn ambiguous_registration_preserves_fields_but_a_conclusive_rejection_allows_correction() {
        let db = Connection::open_in_memory().unwrap();
        db.execute_batch("CREATE TABLE app_meta(key TEXT PRIMARY KEY, value TEXT NOT NULL)")
            .unwrap();
        let device = "426d7703-84bc-4c8f-bcf6-177d3812223f";
        let registration = json!({
            "endpoint":"https://example.org", "username":"alice", "registeredHere":false,
            "credentialVersion":2, "passkeyRegistration":{
                "email":"first@example.org", "displayName":"Alice", "credential":B64.encode([7u8;32])
            }
        });
        prepare(&db, &registration, device).unwrap();
        let mut attempt = json!({"op":"onboarding_passkey_register_attempt","displayName":"Alice","email":"first@example.org"});
        assert_eq!(
            execute(&db, &attempt, device).unwrap()["priorUncertain"],
            false
        );
        let before = optional_meta(&db, DRAFT).unwrap().unwrap();
        execute(
            &db,
            &json!({"op":"onboarding_passkey_register_rejected"}),
            device,
        )
        .unwrap();
        attempt["email"] = json!("fixed@example.org");
        assert_eq!(
            execute(&db, &attempt, device).unwrap()["priorUncertain"],
            false
        );
        let after = optional_meta(&db, DRAFT).unwrap().unwrap();
        assert_eq!(after["deviceId"], before["deviceId"]);
        assert_eq!(
            after["passkeyRegistration"]["credential"],
            before["passkeyRegistration"]["credential"]
        );
        assert_eq!(after["passkeyRegistration"]["email"], "fixed@example.org");
        assert_eq!(
            execute(&db, &attempt, device).unwrap()["priorUncertain"],
            true
        );
        attempt["email"] = json!("another@example.org");
        assert!(execute(&db, &attempt, device).is_err());
        assert!(execute(
            &db,
            &json!({"op":"onboarding_passkey_register_rejected"}),
            device
        )
        .is_err());
        assert!(execute(
            &db,
            &json!({"op":"onboarding_passkey_stage","stage":"enroll"}),
            device
        )
        .is_err());
    }

    #[test]
    fn argon2id_v2_matches_reference_with_exact_utf8_and_spacing() {
        let mut request = json!({"endpoint":"https://example.org","username":"marina_24","password":"  Пароль-🔑 phrase  "});
        let body: Value = serde_json::from_str(&server_credential(&request).unwrap()).unwrap();
        // Generated independently with the Argon2 reference C library.
        assert_eq!(
            body["credential"],
            "6o6VxV36UehxRt6qSoL6b2PpP8FxoiHtEQ/oG8NHl4s="
        );
        request["password"] = json!("👨‍👩‍👧‍👦".repeat(15));
        assert!(server_credential(&request).is_err());
    }
}
