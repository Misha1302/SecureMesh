use std::collections::HashMap;
use std::sync::{Arc, LazyLock, Mutex, Weak};

type Profile = Mutex<Option<rusqlite::Connection>>;
static DIRECTORY_CLIENTS: LazyLock<Mutex<HashMap<uuid::Uuid, Weak<Profile>>>> =
    LazyLock::new(|| Mutex::new(HashMap::new()));

/// Executes one atomic local crypto/store operation. Errors never contain input or key material.
pub fn command(path: String, request: String) -> Result<String, String> {
    crate::execute_json(&path, &request).map_err(|_| "CRYPTO_OR_STORE_REJECTED".to_owned())
}

/// One unlocked store per client. Database access is serialized; keys never leave the client.
#[flutter_rust_bridge::frb(opaque)]
pub struct NativeClient {
    db: Arc<Profile>,
    handle: uuid::Uuid,
    nearby: Mutex<crate::nearby::Session>,
}

/// Live local MLS membership bound to exactly one encrypted queued envelope.
/// It is not a standalone send authorization.
#[flutter_rust_bridge::frb(ignore)]
pub struct QueuedDispatchSnapshot {
    pub group_id: String,
    pub message_id: String,
    /// Canonical JSON envelope bytes as stored in the encrypted outbox.
    pub envelope: String,
    pub current_epoch: u64,
    pub envelope_epoch: u64,
    pub members: Vec<DispatchMember>,
}

#[flutter_rust_bridge::frb(ignore)]
pub struct DispatchMember {
    pub device_id: String,
    pub signing_key: Vec<u8>,
}

/// Read the live MLS membership and dispatch window under the caller's profile
/// transaction. The caller owns serialization through its synchronous handoff.
#[flutter_rust_bridge::frb(ignore)]
pub fn queued_dispatch_in_transaction(
    tx: &rusqlite::Transaction<'_>,
    group: &str,
    message: &str,
) -> anyhow::Result<QueuedDispatchSnapshot> {
    crate::queued_dispatch_snapshot(tx, group, message)
}

impl Drop for NativeClient {
    fn drop(&mut self) {
        if let Ok(mut clients) = DIRECTORY_CLIENTS.lock() {
            clients.remove(&self.handle);
        }
    }
}

fn profile_lock_error<T>(error: std::sync::TryLockError<T>) -> anyhow::Error {
    match error {
        std::sync::TryLockError::WouldBlock => {
            std::io::Error::from(std::io::ErrorKind::WouldBlock).into()
        }
        std::sync::TryLockError::Poisoned(_) => anyhow::anyhow!("profile lock unavailable"),
    }
}

/// Check the authenticated account device in the same writer transaction as
/// the witnessed policy and transport enqueue.
#[flutter_rust_bridge::frb(ignore)]
pub fn require_trusted_handoff_owner(
    tx: &rusqlite::Transaction<'_>,
    expected: &str,
) -> anyhow::Result<()> {
    let (owner, _) = crate::trusted_handoff_owner(tx)?;
    anyhow::ensure!(owner == expected, "handoff owner changed");
    Ok(())
}

/// Borrow the exact unlocked native connection for synchronous directory
/// transport verification. Tokens are local to this process and unlock.
#[flutter_rust_bridge::frb(ignore)]
pub fn with_directory_profile<T>(
    token: &str,
    action: impl FnOnce(&rusqlite::Connection) -> anyhow::Result<T>,
) -> anyhow::Result<T> {
    // The registry lock only protects the handle map and is held for a few
    // instructions. Treating contention on it as "profile busy" was wrong: any
    // parallel test made an unrelated profile report a retryable write conflict.
    // Contention that means anything must come from the profile lock below.
    let owner = DIRECTORY_CLIENTS
        .lock()
        .map_err(|_| anyhow::anyhow!("profile lock unavailable"))?
        .get(&uuid::Uuid::parse_str(token)?)
        .and_then(Weak::upgrade)
        .ok_or_else(|| anyhow::anyhow!("unknown unlock"))?;
    let guard = owner.try_lock().map_err(profile_lock_error)?;
    let db = guard.as_ref().ok_or_else(|| anyhow::anyhow!("locked"))?;
    struct RestoreTimeout<'a>(&'a rusqlite::Connection, std::time::Duration);
    impl Drop for RestoreTimeout<'_> {
        fn drop(&mut self) {
            let _ = self.0.busy_timeout(self.1);
        }
    }
    let previous: u32 = db.pragma_query_value(None, "busy_timeout", |r| r.get(0))?;
    let _restore = RestoreTimeout(db, std::time::Duration::from_millis(u64::from(previous)));
    db.busy_timeout(std::time::Duration::ZERO)?;
    action(db)
}

/// Enqueue exactly one cached opaque relay frame under live local policy.
/// The callback must be synchronous/nonblocking, cannot reenter the profile,
/// and receives the checked bytes directly. Any uncertain write consumes an
/// attempt durably; success means only enqueue, never endpoint delivery.
#[flutter_rust_bridge::frb(ignore)]
pub fn handoff_relay_custody(
    token: &str,
    id: &str,
    enqueue: impl FnOnce(&[u8]) -> anyhow::Result<()>,
) -> anyhow::Result<()> {
    with_directory_profile(token, |db| {
        crate::relay_custody::handoff::send(db, id, enqueue)
    })
}

/// Execute a checked local transport enqueue while holding the profile writer
/// lock. The callback must return synchronously, without reentering the store
/// or waiting for the transport.
#[flutter_rust_bridge::frb(ignore)]
pub(crate) fn with_profile_write<T>(
    token: &str,
    action: impl FnOnce(&rusqlite::Transaction<'_>) -> anyhow::Result<T>,
) -> anyhow::Result<T> {
    with_directory_profile(token, |db| {
        let tx =
            rusqlite::Transaction::new_unchecked(db, rusqlite::TransactionBehavior::Immediate)?;
        let result = action(&tx)?;
        tx.commit()?;
        Ok(result)
    })
}

/// A borrowed argument to a synchronous native handoff.
#[repr(C)]
#[flutter_rust_bridge::frb(ignore)]
pub struct HandoffBuffer {
    pub data: *const u8,
    pub len: usize,
}

impl HandoffBuffer {
    /// The caller must keep exactly len initialized bytes alive for this call.
    pub(crate) unsafe fn text(&self, max: usize) -> anyhow::Result<&str> {
        anyhow::ensure!(
            !self.data.is_null() && (1..=max).contains(&self.len),
            "invalid handoff buffer"
        );
        Ok(std::str::from_utf8(std::slice::from_raw_parts(
            self.data, self.len,
        ))?)
    }
}

#[flutter_rust_bridge::frb(ignore)]
pub fn with_standard_dispatch<T>(
    token: &str,
    attempt: &serde_json::Value,
    enqueue: impl FnOnce() -> anyhow::Result<T>,
) -> anyhow::Result<T> {
    with_profile_write(token, |tx| {
        crate::check_standard_handoff(tx, attempt)?;
        enqueue()
    })
}

/// # Safety
/// Both buffers must remain valid for this call. The trusted callback must
/// synchronously enqueue only the prepared envelope and must not wait or
/// reenter the profile.
#[no_mangle]
#[flutter_rust_bridge::frb(ignore)]
pub unsafe extern "C" fn securemesh_standard_handoff_v1(
    token: HandoffBuffer,
    attempt: HandoffBuffer,
    enqueue: Option<extern "C" fn() -> i32>,
) -> i32 {
    let result = std::panic::catch_unwind(|| -> anyhow::Result<()> {
        let callback = enqueue.ok_or_else(|| anyhow::anyhow!("missing enqueue callback"))?;
        let attempt = serde_json::from_str(attempt.text(256 * 1024)?)?;
        with_standard_dispatch(token.text(36)?, &attempt, || {
            anyhow::ensure!(callback() == 1, "transport rejected enqueue");
            Ok(())
        })
    });
    match result {
        Ok(Ok(())) => 1,
        Ok(Err(error)) if profile_writer_busy(&error) => -1,
        _ => 0,
    }
}

// A synchronous transport handoff must never wait for a profile writer.
// Distinguish retryable contention from failed authorization at every ABI.
pub(crate) fn profile_writer_busy(error: &anyhow::Error) -> bool {
    error
        .downcast_ref::<std::io::Error>()
        .is_some_and(|e| e.kind() == std::io::ErrorKind::WouldBlock)
        || matches!(
            error
                .downcast_ref::<rusqlite::Error>()
                .and_then(|e| e.sqlite_error_code()),
            Some(rusqlite::ErrorCode::DatabaseBusy | rusqlite::ErrorCode::DatabaseLocked)
        )
}

impl NativeClient {
    pub fn open(path: String, passphrase: String) -> Result<NativeClient, String> {
        crate::open_store(&path, &zeroize::Zeroizing::new(passphrase))
            .map(|db| NativeClient {
                db: Arc::new(Mutex::new(Some(db))),
                handle: uuid::Uuid::new_v4(),
                nearby: Mutex::default(),
            })
            .map_err(|error| {
                if error.is::<crate::UnsupportedProfileMode>() {
                    "PROFILE_POLICY_UNAVAILABLE"
                } else {
                    "STORE_UNLOCK_FAILED"
                }
                .to_owned()
            })
    }

    pub fn execute(&self, request: String) -> Result<String, String> {
        let action = || -> anyhow::Result<String> {
            let req = crate::attachments::parse_command(&zeroize::Zeroizing::new(request))?;
            let mut guard = self
                .db
                .lock()
                .map_err(|_| anyhow::anyhow!("store unavailable"))?;
            if req.get("op").and_then(serde_json::Value::as_str) == Some("lock") {
                guard.take();
                self.nearby
                    .lock()
                    .map_err(|_| anyhow::anyhow!("session unavailable"))?
                    .cancel();
                return Ok("{}".to_owned());
            }
            let db = guard
                .as_ref()
                .ok_or_else(|| anyhow::anyhow!("store locked"))?;
            if req["op"]
                .as_str()
                .is_some_and(|op| op.starts_with("nearby_"))
            {
                let mut session = self
                    .nearby
                    .lock()
                    .map_err(|_| anyhow::anyhow!("session unavailable"))?;
                if req["op"] == "nearby_cancel" {
                    session.cancel();
                    return Ok("{}".into());
                }
                let tx = db.unchecked_transaction()?;
                let result = session.exchange(&tx, &req)?;
                tx.commit()?;
                return Ok(result.to_string());
            }
            if req["op"] == "dispatch_policy" {
                let required = crate::directory_provisioned(db)?;
                DIRECTORY_CLIENTS
                    .lock()
                    .map_err(|_| anyhow::anyhow!("registry unavailable"))?
                    .insert(self.handle, Arc::downgrade(&self.db));
                return Ok(
                    serde_json::json!({"required":required,"handle":self.handle.to_string()})
                        .to_string(),
                );
            }
            crate::transact(db, &req)
        };
        action().map_err(|_| "CRYPTO_OR_STORE_REJECTED".to_owned())
    }

    /// Run a synchronous, transaction-local callback against one current queued
    /// message while all writes to this SQLCipher profile are serialized. This
    /// is a trusted Rust-only interface; the callback receives the raw profile
    /// connection. Until a typed KT gate is integrated, callbacks must not do
    /// network or other external side effects. Any callback error rolls back all
    /// local DB writes; monotonic safety evidence must be committed by a separate
    /// typed observation step before rejectable handoff staging.
    ///
    /// This method does not implement that gate and is intentionally not exposed
    /// to Flutter's ordinary delivery pump.
    #[flutter_rust_bridge::frb(ignore)]
    pub fn with_queued_dispatch_snapshot<T>(
        &self,
        group_id: &str,
        message_id: &str,
        enqueue: impl FnOnce(&rusqlite::Connection, &QueuedDispatchSnapshot) -> anyhow::Result<T>,
    ) -> Result<T, String> {
        let action = || -> anyhow::Result<T> {
            let guard = self
                .db
                .lock()
                .map_err(|_| anyhow::anyhow!("store unavailable"))?;
            let db = guard
                .as_ref()
                .ok_or_else(|| anyhow::anyhow!("store locked"))?;
            let tx =
                rusqlite::Transaction::new_unchecked(db, rusqlite::TransactionBehavior::Immediate)?;
            let snapshot = crate::queued_dispatch_snapshot(&tx, group_id, message_id)?;
            let result = enqueue(&tx, &snapshot)?;
            tx.commit()?;
            Ok(result)
        };
        action().map_err(|_| "PROTECTED_HANDOFF_REJECTED".to_owned())
    }
}

// Trusted Rust orchestration only; not exposed through Flutter JSON dispatch.
pub use crate::founding_admission::{
    founding_prepared_hash, founding_receipt_in_transaction, join_founding_in_transaction,
    local_founding_activation_members, offer_founding_in_transaction,
    prepare_founding_in_transaction, verify_founding_activation_public, verify_founding_public,
    verify_founding_receipt_public, FoundingActivation, FoundingContext, FoundingLease,
    FoundingMember, FoundingPackage, FoundingPrepared, FoundingReceipt,
};

/// Trusted native device-key possession, not an account-root authorization.
#[flutter_rust_bridge::frb(ignore)]
pub fn trusted_device_signing_public(
    tx: &rusqlite::Transaction<'_>,
    expected: &str,
) -> anyhow::Result<[u8; 32]> {
    crate::trusted_device_signing_public(tx, expected)
}

// Typed initial directory publication; never a generic device/root signer.
pub use crate::initial_publication::{
    initial_publication_in_transaction, initial_publication_statement, InitialRosterPublication,
};

#[cfg(test)]
mod registry_contention_proof {
    use super::*;
    #[test]
    fn registry_contention_must_not_look_like_a_busy_profile() {
        let held = std::thread::spawn(|| {
            let _guard = DIRECTORY_CLIENTS.lock().unwrap();
            std::thread::sleep(std::time::Duration::from_millis(150));
        });
        std::thread::sleep(std::time::Duration::from_millis(30));
        let error = with_directory_profile("not-a-uuid", |_| Ok(())).unwrap_err();
        held.join().unwrap();
        assert!(
            !profile_writer_busy(&error),
            "registry contention reported as a busy profile: {error}"
        );
    }
}
