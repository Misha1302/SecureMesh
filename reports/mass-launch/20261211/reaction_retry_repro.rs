use securemesh_crypto::api::NativeClient;
use serde_json::{json, Value};
use std::{fs, path::Path};
use uuid::Uuid;

fn open(root: &Path, name: &str) -> NativeClient {
    NativeClient::open(
        root.join(name).to_str().unwrap().into(),
        "reaction-test-store-passphrase".into(),
    )
    .unwrap()
}
fn cmd(c: &NativeClient, v: Value) -> Value {
    serde_json::from_str(&c.execute(v.to_string()).unwrap()).unwrap()
}
fn setup(root: &Path) -> (NativeClient, NativeClient) {
    let a = open(root, "a");
    let b = open(root, "b");
    let ak = cmd(&a, json!({"op":"init","identity":"alice"}));
    let bk = cmd(&b, json!({"op":"init","identity":"bob"}));
    cmd(
        &a,
        json!({"op":"pin","identity":"bob","public_key":bk["public_key"],"confirmed":true}),
    );
    cmd(
        &b,
        json!({"op":"pin","identity":"alice","public_key":ak["public_key"],"confirmed":true}),
    );
    cmd(
        &a,
        json!({"op":"create","group":"85f6e88c-9218-4496-90cd-db8ceec4dc15"}),
    );
    let kp = cmd(&b, json!({"op":"keypackage"}));
    let welcome = cmd(
        &a,
        json!({"op":"add","group":"85f6e88c-9218-4496-90cd-db8ceec4dc15","keypackage":kp["keypackage"]}),
    );
    cmd(
        &b,
        json!({"op":"join","group":"85f6e88c-9218-4496-90cd-db8ceec4dc15","welcome":welcome["welcome"]}),
    );
    (a, b)
}
fn deliver(c: &NativeClient, e: &Value) -> Value {
    cmd(
        c,
        json!({"op":"process","group":"85f6e88c-9218-4496-90cd-db8ceec4dc15","ciphertext":e["ciphertext"]}),
    )
}

#[test]
fn exact_reaction_retry_survives_remote_terminal_delete() {
    let root = std::env::temp_dir().join(Uuid::new_v4().to_string());
    fs::create_dir(&root).unwrap();
    let (a, b) = setup(&root);
    let group = "85f6e88c-9218-4496-90cd-db8ceec4dc15";
    let source = cmd(
        &a,
        json!({"op":"queue","group":group,"id":Uuid::new_v4().to_string(),"text":"source"}),
    );
    deliver(&b, &source);
    let target = json!({"id":source["id"],"sender":"alice"});
    let reaction = json!({"op":"reaction_queue","group":group,"id":Uuid::new_v4().to_string(),"target":target,"emoji":"👍"});
    let original = cmd(&b, reaction.clone());
    let deletion = cmd(
        &a,
        json!({"op":"delete_queue","group":group,"id":Uuid::new_v4().to_string(),"target":target}),
    );
    deliver(&b, &deletion);
    assert_eq!(
        cmd(&b, reaction),
        original,
        "an exact persisted retry must not become a new action"
    );
    drop(a);
    drop(b);
    fs::remove_dir_all(root).unwrap();
}
