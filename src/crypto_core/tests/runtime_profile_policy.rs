//! Live handles must honor the same persisted mode as a newly opened store.
//! This exercises rejection only, not a PQ implementation or migration.
use securemesh_crypto::api::NativeClient;
use serde_json::{json, Value};
use uuid::Uuid;

const PASS: &str = "runtime profile policy fixture passphrase";
fn call(client: &NativeClient, request: Value) -> Value {
    serde_json::from_str(&client.execute(request.to_string()).unwrap()).unwrap()
}

#[test]
fn live_handle_rechecks_mode_before_crypto_and_rolls_back_rejections() {
    let dir = std::env::temp_dir().join(format!("securemesh-mode-{}", Uuid::new_v4()));
    std::fs::create_dir(&dir).unwrap();
    let path = dir.join("profile.db").to_string_lossy().into_owned();
    let client = NativeClient::open(path.clone(), PASS.into()).unwrap();
    call(&client, json!({"op":"init","identity":"mode-fixture"}));
    call(&client, json!({"op":"create","group":"existing"}));
    let writer = NativeClient::open(path.clone(), PASS.into()).unwrap();
    let original = call(&client, json!({"op":"outbox"}));
    for mode in [
        json!("high"),
        json!("maximum"),
        json!("future"),
        Value::Null,
        json!(7),
    ] {
        call(
            &writer,
            json!({"op":"profile_put","profile":{"securityProfile":mode}}),
        );
        assert!(NativeClient::open(path.clone(), PASS.into()).is_err());
        for request in [
            json!({"op":"keypackage"}),
            json!({"op":"outbox","dispatch":true,"protectedHandoff":true}),
            json!({"op":"create","group":"must-not-exist"}),
            json!({"op":"queue","group":"existing","id":Uuid::new_v4().to_string(),"text":"must not encrypt"}),
            json!({"op":"sign","payload":"YWJj"}),
        ] {
            assert!(
                client.execute(request.to_string()).is_err(),
                "accepted {request} under {mode}"
            );
        }
        // Metadata inspection and the existing explicit repair path survive.
        assert_eq!(
            call(&client, json!({"op":"profile"}))["securityProfile"],
            mode
        );
        assert_eq!(call(&client, json!({"op":"outbox"})), original);
    }
    call(
        &writer,
        json!({"op":"profile_put","profile":{"securityProfile":"standard"}}),
    );
    call(&client, json!({"op":"create","group":"must-not-exist"}));
    call(
        &client,
        json!({"op":"queue","group":"existing","id":Uuid::new_v4().to_string(),"text":"classical fixture"}),
    );
    drop((client, writer));
    let reopened = NativeClient::open(path, PASS.into()).unwrap();
    assert_eq!(
        call(&reopened, json!({"op":"outbox"}))["messages"]
            .as_array()
            .unwrap()
            .len(),
        1
    );
    drop(reopened);
    std::fs::remove_dir_all(dir).unwrap();
}
