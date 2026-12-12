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
    // A real pre-mutation snapshot has no projection schema and is read-only.
    db.execute_batch(
        "DROP VIEW authored_display; DROP VIEW incoming_display; DROP TABLE message_mutations;",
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
        json!({"op":"queue","group":group,"id":Uuid::new_v4().to_string().to_string(),"text":"pending archive fixture"}),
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
        json!({"securityProfile":"standard","textRecoveryVersion":2}),
        json!({"securityProfile":"standard","textRecoveryVersion":1}),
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
    set_profile(json!({"securityProfile":"standard"}));
    let db = Connection::open(file).unwrap();
    db.pragma_update(None, "key", pass).unwrap();
    db.pragma_update(None, "application_id", 9).unwrap();
    drop(db);
    assert!(read(index).is_err());
    assert!(read(page).is_err());
    drop(client);
    std::fs::remove_file(path).unwrap();
}

#[test]
fn separate_key_opens_only_the_saved_text_after_the_source_profile_is_lost() {
    let dir = std::env::temp_dir().join(Uuid::new_v4().to_string());
    std::fs::create_dir(&dir).unwrap();
    let source = dir.join("source.db");
    let backup = dir.join("recovery.db");
    let second = dir.join("another.db");
    let pass = "test-local-vault-password";
    let client = NativeClient::open(source.to_str().unwrap().into(), pass.into()).unwrap();
    let call = |request: Value| -> Value {
        serde_json::from_str(&client.execute(request.to_string()).unwrap()).unwrap()
    };
    call(json!({"op":"init","identity":"alice"}));
    call(json!({"op":"create","group":"chat"}));
    let profile = json!({"userId":"a","deviceId":"alice","trustState":"DEVICE_TRUSTED",
        "securityProfile":"standard","endpoint":"https://example.test","username":"Alice",
        "group":"chat","peerName":"Bob","refreshToken":"fixture-session"});
    call(json!({"op":"profile_put","profile":profile}));
    let mut echo = call(
        json!({"op":"queue","group":"chat","id":Uuid::new_v4().to_string(),"text":"saved text"}),
    );
    echo["op"] = json!("ingest");
    echo["sender"] = json!("alice");
    echo["seq"] = json!(1);
    call(echo);
    call(json!({"op":"queue","group":"chat","id":Uuid::new_v4().to_string(),"text":"unsent"}));
    let request = json!({"op":"history_transfer_backup","group":"chat","activeDevices":["alice"],"path":backup});
    let mut denied = request.clone();
    denied["activeDevices"] = json!([]);
    assert!(client.execute(denied.to_string()).is_err());
    let mut strict = profile.clone();
    strict["securityProfile"] = json!("high");
    call(json!({"op":"profile_put","profile":strict}));
    assert!(client.execute(request.to_string()).is_err());
    assert!(!backup.exists());
    call(json!({"op":"profile_put","profile":profile}));
    let first = call(request.clone());
    assert_eq!(first["count"], 1);
    let sealed = std::fs::read(&backup).unwrap();
    assert!(client.execute(request.to_string()).is_err());
    assert_eq!(std::fs::read(&backup).unwrap(), sealed);
    let mut another = request;
    another["path"] = json!(second);
    let other_key = call(another)["recoveryKey"].as_str().unwrap().to_string();
    let key = first["recoveryKey"].as_str().unwrap();
    assert_ne!(key, other_key);
    assert_eq!(key.len(), 43);
    drop(client);
    std::fs::remove_file(source).unwrap();

    let read = |key: &str, cursor: Option<&Value>| {
        let mut req = json!({"op":"archive_read","passphrase":key});
        if let Some(cursor) = cursor {
            req["group"] = json!("chat");
            req["cursor"] = cursor.clone();
        }
        execute_json(backup.to_str().unwrap(), &req.to_string())
    };
    assert!(read(pass, None).is_err());
    assert!(read(&other_key, None).is_err());
    // A copy interrupted after one full page must not open even with its own key.
    std::fs::write(&backup, &sealed[..4096]).unwrap();
    assert!(read(key, None).is_err());
    std::fs::write(&backup, &sealed).unwrap();
    let index: Value = serde_json::from_str(&read(key, None).unwrap()).unwrap();
    assert_eq!(index["chats"][0]["name"], "Bob");
    let page: Value =
        serde_json::from_str(&read(key, Some(&index["chats"][0]["cursor"])).unwrap()).unwrap();
    assert_eq!(page["messages"].as_array().unwrap().len(), 1);
    assert_eq!(page["messages"][0]["text"], "saved text");
    assert_eq!(page["messages"][0]["own"], true);
    assert!(NativeClient::open(backup.to_str().unwrap().into(), key.into()).is_err());
    assert_eq!(std::fs::read(&backup).unwrap(), sealed);
    let projection = Connection::open(&backup).unwrap();
    projection.pragma_update(None, "key", key).unwrap();
    let tables: String = projection.query_row(
        "SELECT group_concat(name,',') FROM (SELECT name FROM sqlite_master WHERE type='table' ORDER BY name)",
        [], |r| r.get(0)).unwrap();
    assert_eq!(tables, "app_meta,authored,incoming");
    let meta: String = projection
        .query_row("SELECT value FROM app_meta", [], |r| r.get(0))
        .unwrap();
    assert!(!meta.contains("fixture-session"));
    drop(projection);
    assert_eq!(std::fs::read(&backup).unwrap(), sealed);
    let altered = Connection::open(&backup).unwrap();
    altered.pragma_update(None, "key", key).unwrap();
    altered.execute(
        "UPDATE app_meta SET value=json_remove(value,'$.textRecoveryVersion') WHERE key='local_profile'",
        [],
    ).unwrap();
    drop(altered);
    assert!(read(key, None).is_err());
    assert!(read(key, Some(&index["chats"][0]["cursor"])).is_err());
    let mut damaged = sealed;
    let last = damaged.len() - 150;
    damaged[last] ^= 0x80;
    std::fs::write(&backup, &damaged).unwrap();
    assert!(read(key, None).is_err());
    std::fs::remove_dir_all(dir).unwrap();
}

#[test]
fn label_survives_reopen_in_vault_and_stale_import_cannot_replace_user_edit() {
    let dir = std::env::temp_dir().join(Uuid::new_v4().to_string());
    std::fs::create_dir(&dir).unwrap();
    let path = dir.join("profile.db");
    let open = || {
        NativeClient::open(
            path.to_str().unwrap().into(),
            "fixture-label-store-pass".into(),
        )
        .unwrap()
    };
    let run = |client: &NativeClient, request: Value| -> Value {
        serde_json::from_str(&client.execute(request.to_string()).unwrap()).unwrap()
    };
    let client = open();
    run(&client, json!({"op":"init","identity":"fixture-device"}));
    assert_eq!(run(&client, json!({"op":"profile_label"}))["label"], "");
    run(
        &client,
        json!({"op":"profile_label_import","label":"legacy-private-label"}),
    );
    drop(client);
    let client = open();
    assert_eq!(
        run(&client, json!({"op":"profile_label"}))["label"],
        "legacy-private-label"
    );
    run(&client, json!({"op":"profile_label_set","label":""}));
    run(
        &client,
        json!({"op":"profile_label_import","label":"legacy-private-label"}),
    );
    assert_eq!(run(&client, json!({"op":"profile_label"}))["label"], "");
    assert!(client
        .execute(json!({"op":"profile_label_set","label":"x".repeat(385)}).to_string())
        .is_err());
    for file in std::fs::read_dir(&dir).unwrap() {
        let data = std::fs::read(file.unwrap().path()).unwrap();
        assert!(!data
            .windows(b"legacy-private-label".len())
            .any(|s| s == b"legacy-private-label"));
    }
    drop(client);
    std::fs::remove_dir_all(dir).unwrap();
}

#[test]
fn live_open_rejects_stronger_profile_before_running_schema_migrations() {
    let path = std::env::temp_dir().join(format!("{}.db", Uuid::new_v4()));
    let pass = "fixture-protected-policy";
    let db = Connection::open(&path).unwrap();
    db.pragma_update(None, "key", pass).unwrap();
    db.execute_batch("CREATE TABLE app_meta(key TEXT PRIMARY KEY, value TEXT NOT NULL)")
        .unwrap();
    db.execute(
        "INSERT INTO app_meta VALUES('local_profile',?)",
        [r#"{"securityProfile":"maximum"}"#],
    )
    .unwrap();
    drop(db);
    let before = std::fs::read(&path).unwrap();
    let open =
        |password: &str| NativeClient::open(path.to_str().unwrap().into(), password.into()).err();
    assert_eq!(open(pass).as_deref(), Some("PROFILE_POLICY_UNAVAILABLE"));
    assert_eq!(
        open("fixture-wrong-password").as_deref(),
        Some("STORE_UNLOCK_FAILED")
    );
    assert_eq!(std::fs::read(&path).unwrap(), before);
    std::fs::remove_file(path).unwrap();
}
