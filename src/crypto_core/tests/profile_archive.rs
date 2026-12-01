use rusqlite::{params, Connection};
use securemesh_crypto::api::NativeClient;
use securemesh_crypto::execute_json;
use serde_json::{json, Value};
use uuid::Uuid;

#[test]
fn closed_snapshot_projects_history_without_touching_identity_or_queue() {
    let root = std::env::temp_dir().join(Uuid::new_v4().to_string());
    std::fs::create_dir(&root).unwrap();
    let path = root.join("closed.db");
    let path = path.to_str().unwrap();
    let pass = "fixture-only-archive-password";
    let client = NativeClient::open(path.into(), pass.into()).unwrap();
    client
        .execute(json!({"op":"init","identity":"fixture-reader"}).to_string())
        .unwrap();
    client.execute(json!({"op":"profile_put","profile":{"username":"reader","peerName":"old-contact","group":"g","accessToken":"fixture-access-secret"}}).to_string()).unwrap();
    drop(client);
    let db = Connection::open(path).unwrap();
    db.pragma_update(None, "key", pass).unwrap();
    db.execute(
        "INSERT INTO incoming(group_id,id,event) VALUES('g','in',?)",
        params![json!({"text":"Привет","localTimeMs":500}).to_string()],
    )
    .unwrap();
    db.execute(
        "INSERT INTO authored(group_id,id,event) VALUES('g','out',?)",
        params![json!({"text":"Offline draft","localTimeMs":501}).to_string()],
    )
    .unwrap();
    db.execute(
        "INSERT INTO outgoing VALUES('g','out','queued-test-envelope','queued',NULL)",
        [],
    )
    .unwrap();
    drop(db);
    let before = std::fs::read(path).unwrap();
    let read = |args: Value| -> Value {
        serde_json::from_str(&execute_json(path, &args.to_string()).unwrap()).unwrap()
    };
    let index = read(json!({"op":"archive_read","passphrase":pass}));
    assert_eq!(index["username"], "reader");
    assert_eq!(index["chats"][0]["name"], "old-contact");
    assert!(!index.to_string().contains("fixture-access-secret"));
    let messages = read(
        json!({"op":"archive_read","passphrase":pass,"group":"g","cursor":index["chats"][0]["cursor"]}),
    );
    assert_eq!(messages["messages"][0]["text"], "Offline draft");
    assert_eq!(messages["messages"][1]["text"], "Привет");
    assert!(!messages.to_string().contains("queued-test-envelope"));
    assert!(execute_json(
        path,
        &json!({"op":"archive_read","passphrase":"wrong-archive-password"}).to_string()
    )
    .is_err());
    assert_eq!(std::fs::read(path).unwrap(), before);
    std::fs::remove_dir_all(root).unwrap();
}

#[test]
fn interrupted_archive_copy_retries_without_changing_original_or_pending_message() {
    let root = std::env::temp_dir().join(Uuid::new_v4().to_string());
    std::fs::create_dir(&root).unwrap();
    let source = root.join("source.db");
    let staged = root.join("snapshot.db");
    let pass = "interrupted-archive-fixture";
    let group = Uuid::new_v4().to_string();
    let call = |client: &NativeClient, request: Value| -> Value {
        serde_json::from_str(&client.execute(request.to_string()).unwrap()).unwrap()
    };

    let client = NativeClient::open(source.to_str().unwrap().into(), pass.into()).unwrap();
    let original_identity = call(&client, json!({"op":"init","identity":"fixture-source"}));
    call(
        &client,
        json!({"op":"profile_put","profile":{"username":"source"}}),
    );
    call(&client, json!({"op":"create","group":group}));
    call(
        &client,
        json!({"op":"queue","group":group,"id":Uuid::new_v4().to_string(),"text":"pending archive fixture"}),
    );
    let outbox = call(&client, json!({"op":"outbox"}));
    assert_eq!(outbox["messages"].as_array().unwrap().len(), 1);
    drop(client);

    let original = std::fs::read(&source).unwrap();
    assert!(original.len() > 4096);
    let read = |request: Value| execute_json(staged.to_str().unwrap(), &request.to_string());
    let index_request = json!({"op":"archive_read","passphrase":pass});
    // A transfer can stop after one complete SQLCipher page, above the picker's lower limit.
    std::fs::write(&staged, &original[..4096]).unwrap();
    assert!(read(index_request.clone()).is_err());
    assert_eq!(std::fs::read(&staged).unwrap(), &original[..4096]);
    assert_eq!(std::fs::read(&source).unwrap(), original);

    std::fs::copy(&source, &staged).unwrap();
    let index: Value = serde_json::from_str(&read(index_request).unwrap()).unwrap();
    assert_eq!(index["username"], "source");
    let page_request = json!({"op":"archive_read","passphrase":pass,"group":group,
        "cursor":index["chats"][0]["cursor"]});
    for _ in 0..2 {
        let page: Value = serde_json::from_str(&read(page_request.clone()).unwrap()).unwrap();
        let messages = page["messages"].as_array().unwrap();
        assert_eq!(messages.len(), 1);
        assert_eq!(messages[0]["text"], "pending archive fixture");
    }
    assert_eq!(std::fs::read(&source).unwrap(), original);
    assert_eq!(std::fs::read(&staged).unwrap(), original);
    let reopened = NativeClient::open(source.to_str().unwrap().into(), pass.into()).unwrap();
    assert_eq!(call(&reopened, json!({"op":"identity"})), original_identity);
    assert_eq!(call(&reopened, json!({"op":"outbox"})), outbox);
    drop(reopened);
    std::fs::remove_dir_all(root).unwrap();
}

#[test]
fn archive_index_and_saved_page_cursor_require_a_supported_profile() {
    let path = std::env::temp_dir().join(format!("securemesh-policy-{}.db", Uuid::new_v4()));
    let file = path.to_str().unwrap();
    let pass = "fixture-only-policy-passphrase";
    let read = |request: Value| securemesh_crypto::api::command(file.into(), request.to_string());
    let index = json!({"op":"archive_read","passphrase":pass});

    let client = NativeClient::open(file.into(), pass.into()).unwrap();
    client
        .execute(json!({"op":"init","identity":"policy-fixture"}).to_string())
        .unwrap();
    let set_profile = |profile: Value| {
        client
            .execute(json!({"op":"profile_put","profile":profile}).to_string())
            .unwrap();
    };
    set_profile(json!({"username":"archive-fixture","securityProfile":"standard"}));
    let db = Connection::open(file).unwrap();
    db.pragma_update(None, "key", pass).unwrap();
    db.execute(
        "INSERT INTO authored(group_id,id,event) VALUES('g','one',?)",
        [json!({"text":"fixture body","localTimeMs":501}).to_string()],
    )
    .unwrap();
    drop(db);
    let list: Value = serde_json::from_str(&read(index.clone()).unwrap()).unwrap();
    let page = json!({"op":"archive_read","passphrase":pass,"group":"g","cursor":list["chats"][0]["cursor"]});
    let history: Value = serde_json::from_str(&read(page.clone()).unwrap()).unwrap();
    assert_eq!(history["messages"][0]["text"], "fixture body");

    // Model snapshots supplied by other versions. Reuse an already issued
    // cursor so each independent read must apply the current file's policy.
    for profile in [
        json!({"securityProfile":"high"}),
        json!({"securityProfile":"maximum"}),
        json!({"securityProfile":"future"}),
        json!({"securityProfile":null}),
        json!([]),
    ] {
        set_profile(profile);
        let before = std::fs::read(&path).unwrap();
        let outcomes = [read(index.clone()).err(), read(page.clone()).err()];
        assert_eq!(
            outcomes,
            [
                Some("CRYPTO_OR_STORE_REJECTED".into()),
                Some("CRYPTO_OR_STORE_REJECTED".into())
            ]
        );
        assert_eq!(std::fs::read(&path).unwrap(), before);
    }
    drop(client);
    std::fs::remove_file(path).unwrap();
}
