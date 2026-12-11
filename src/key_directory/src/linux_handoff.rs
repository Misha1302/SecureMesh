//! Private Linux/Android Flutter ABI. Handles are owned by one Dart isolate. Input
//! buffers live for a single call, and the callback runs on that same stack.
use crate::store::Store;
use anyhow::{ensure, Result};
use std::panic::{catch_unwind, AssertUnwindSafe};

#[repr(C)]
pub struct Buffer {
    data: *const u8,
    len: usize,
}

impl Buffer {
    // All callers allocate exactly len initialized bytes and keep them alive
    // through this call. Bounds defend the parser and precede slice creation.
    unsafe fn text(&self, max: usize) -> Result<&str> {
        ensure!(
            !self.data.is_null() && (1..=max).contains(&self.len),
            "invalid buffer"
        );
        Ok(std::str::from_utf8(std::slice::from_raw_parts(
            self.data, self.len,
        ))?)
    }
}

#[no_mangle]
pub unsafe extern "C" fn securemesh_kt_freshness_v1(token: Buffer, bundle: Buffer) -> i32 {
    catch_unwind(|| -> Result<bool> {
        let wire = if bundle.len == 0 {
            None
        } else {
            ensure!(
                !bundle.data.is_null() && bundle.len <= 453,
                "invalid witness bundle"
            );
            Some(std::slice::from_raw_parts(bundle.data, bundle.len))
        };
        Store::attached_freshness(token.text(36)?, wire)
    })
    .ok()
    .and_then(Result::ok)
    .map_or(-1, i32::from)
}

#[no_mangle]
pub unsafe extern "C" fn securemesh_kt_attached_v1(token: Buffer) -> i32 {
    catch_unwind(|| -> Result<()> {
        securemesh_crypto::api::with_directory_profile(token.text(36)?, |_| Ok(()))
    })
    .ok()
    .is_some_and(|r| r.is_ok()) as i32
}

#[no_mangle]
pub unsafe extern "C" fn securemesh_kt_handoff_v1(
    token: Buffer,
    attempt: Buffer,
    write: extern "C" fn() -> i32,
) -> i32 {
    catch_unwind(AssertUnwindSafe(|| -> Result<()> {
        let envelope = serde_json::from_str(attempt.text(256 * 1024)?)?;
        Store::handoff_queued_dm(token.text(36)?, &envelope, || {
            ensure!(write() == 1, "transport rejected write");
            Ok(())
        })
    }))
    .ok()
    .is_some_and(|r| r.is_ok()) as i32
}

/// Separate epoch-one text gate; the existing DM ABI retains its two-leaf policy.
#[no_mangle]
pub unsafe extern "C" fn securemesh_kt_group_handoff_v1(
    token: Buffer,
    attempt: Buffer,
    write: extern "C" fn() -> i32,
) -> i32 {
    catch_unwind(AssertUnwindSafe(|| -> Result<()> {
        let envelope = serde_json::from_str(attempt.text(256 * 1024)?)?;
        Store::handoff_queued_group(token.text(36)?, &envelope, || {
            ensure!(write() == 1, "transport rejected write");
            Ok(())
        })
    }))
    .ok()
    .is_some_and(|r| r.is_ok()) as i32
}

/// Adopt an immutable all-device certificate against already persisted local
/// receipt/admission and fresh current cached root/KT evidence.
#[no_mangle]
pub unsafe extern "C" fn securemesh_kt_group_activate_v1(
    token: Buffer,
    certificate: Buffer,
) -> i32 {
    catch_unwind(|| -> Result<()> {
        let activation = serde_json::from_str(certificate.text(512 * 1024)?)?;
        Store::attached_accept_founding_activation(token.text(36)?, &activation)
    })
    .ok()
    .is_some_and(|r| r.is_ok()) as i32
}
