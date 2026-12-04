use super::*;

/// Enqueue exactly one previously prepared conversation establishment while
/// pin and profile mutations are excluded by the native writer transaction.
///
/// # Safety
/// Both buffers must remain readable for the call. The trusted callback may
/// only synchronously enqueue the exact supplied HTTP body, without reentry.
#[no_mangle]
pub unsafe extern "C" fn securemesh_establish_handoff_v1(
    token: api::HandoffBuffer,
    prepared: api::HandoffBuffer,
    write: Option<extern "C" fn() -> i32>,
) -> i32 {
    let result = std::panic::catch_unwind(|| -> Result<()> {
        let token = unsafe { token.text(36)? };
        // The persisted binding repeats the base64 Welcome in the request.
        let prepared: Value = serde_json::from_str(unsafe { prepared.text(96 * 1024)? })?;
        let write = write.context("missing synchronous establish callback")?;
        api::with_profile_write(token, |tx| {
            // A cached pin cannot attest current witnessed admission to a new group.
            ensure!(
                !directory_provisioned(tx)?,
                "directory proof required for establishment"
            );
            let identity = meta(tx, "identity")?;
            let profile: Value = serde_json::from_str(&meta(tx, "local_profile")?)?;
            ensure!(
                supports_local_profile(&profile)
                    && profile["deviceId"] == identity
                    && profile["trustState"] == "DEVICE_TRUSTED"
                    && (profile["requiresEnrollment"] != true
                        || profile["enrollmentVerified"] == true),
                "trusted establishment owner required"
            );
            let provider = Provider {
                crypto: RustCrypto::default(),
                storage: SqliteStorageProvider::new(tx),
            };
            directory::validate_prepared(tx, &provider, &identity, &prepared)?;
            ensure!(write() == 1, "establish enqueue failed");
            Ok(())
        })
    });
    i32::from(matches!(result, Ok(Ok(()))))
}
