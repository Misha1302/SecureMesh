use securemesh_crypto::{
    api::{HandoffBuffer, NativeClient},
    securemesh_establish_handoff_v1, validate_keypackage,
};
use serde_json::{json, Value};
use std::{cell::Cell, fs};
use uuid::Uuid;

thread_local! {
    static ENQUEUES: Cell<usize> = const { Cell::new(0) };
}

extern "C" fn enqueue() -> i32 {
    ENQUEUES.set(ENQUEUES.get() + 1);
    1
}

fn attempt(handle: &str, prepared: &Value) -> i32 {
    let buffer = |bytes: &str| HandoffBuffer {
        data: bytes.as_ptr(),
        len: bytes.len(),
    };
    unsafe {
        securemesh_establish_handoff_v1(
            buffer(handle),
            buffer(&prepared.to_string()),
            Some(enqueue),
        )
    }
}

fn call(client: &NativeClient, request: Value) -> Value {
    serde_json::from_str(&client.execute(request.to_string()).unwrap()).unwrap()
}

#[test]
fn establish_enqueues_only_exact_current_welcome_and_never_after_revoke_or_lock() {
    let folder = std::env::temp_dir().join(Uuid::new_v4().to_string());
    fs::create_dir(&folder).unwrap();
    let open = |name| {
        NativeClient::open(
            folder.join(name).display().to_string(),
            "disposable-established-test".into(),
        )
        .unwrap()
    };
    let alice = open("alice");
    let bob = open("bob");
    let a = call(
        &alice,
        json!({"op":"init","identity":Uuid::new_v4().to_string()}),
    );
    let b = call(
        &bob,
        json!({"op":"init","identity":Uuid::new_v4().to_string()}),
    );
    let profile = |client, trust| {
        call(
            client,
            json!({"op":"profile_put","profile":{"deviceId":a["identity"],"trustState":trust}}),
        );
    };
    profile(&alice, "DEVICE_TRUSTED");
    call(
        &alice,
        json!({"op":"pin","identity":b["identity"],"public_key":b["public_key"],"confirmed":true}),
    );
    let package = call(&bob, json!({"op":"keypackage"}))["keypackage"].clone();
    let validation =
        json!({"identity":b["identity"],"public_key":b["public_key"],"keypackage":package});
    let validation: Value =
        serde_json::from_str(&validate_keypackage(&validation.to_string()).unwrap()).unwrap();
    let prepared = call(
        &alice,
        json!({"op":"directory_prepare","invitation":Uuid::new_v4().to_string(),
        "lease":Uuid::new_v4().to_string(),"recipient":b["identity"],"keypackage":package,"reference":validation["reference"]}),
    );
    let info = call(&alice, json!({"op":"dispatch_policy"}));
    let handle = info["handle"].as_str().unwrap();
    assert_eq!(attempt(handle, &prepared), 1);
    assert_eq!(attempt(handle, &prepared), 1); // A durable-ACK retry is unchanged.
    let mut wrong = prepared.clone();
    wrong["signature"] = json!("AA==");
    assert_eq!(attempt(handle, &wrong), 0);
    wrong = prepared.clone();
    wrong["binding"]["recipient"] = a["identity"].clone();
    assert_eq!(attempt(handle, &wrong), 0);
    let db = rusqlite::Connection::open(folder.join("alice")).unwrap();
    db.pragma_update(None, "key", "disposable-established-test")
        .unwrap();
    db.execute_batch("CREATE TABLE kt_checkpoint(epoch INTEGER)")
        .unwrap();
    assert_eq!(attempt(handle, &prepared), 0);
    // Reset this test-only policy marker to exercise the Standard revocation path.
    db.execute_batch("DROP TABLE kt_checkpoint").unwrap();
    drop(db);
    profile(&alice, "DEVICE_PENDING_TRUST");
    assert_eq!(attempt(handle, &prepared), 0);
    profile(&alice, "DEVICE_TRUSTED");
    call(
        &alice,
        json!({"op":"remember_device_revocations","actor":a["identity"],"devices":[b["identity"]]}),
    );
    assert_eq!(attempt(handle, &prepared), 0);
    let reopened = open("alice");
    let reopened_info = call(&reopened, json!({"op":"dispatch_policy"}));
    assert_eq!(
        attempt(reopened_info["handle"].as_str().unwrap(), &prepared),
        0
    );
    call(&alice, json!({"op":"lock"}));
    assert_eq!(attempt(handle, &prepared), 0);
    assert_eq!(ENQUEUES.get(), 2);
    drop((alice, bob, reopened));
    fs::remove_dir_all(folder).unwrap();
}
