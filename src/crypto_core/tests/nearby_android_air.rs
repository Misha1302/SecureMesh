//! The Android instruments transport the opaque packet between the two native profiles.
use base64::{engine::general_purpose::STANDARD, Engine};
use securemesh_crypto::api::NativeClient;
use serde_json::{json, Value};
use std::io::Write;
use std::path::PathBuf;
use std::process::{Command, Stdio};
use std::time::{Duration, Instant};
use uuid::Uuid;

const APP: &str = "com.example.securemesh_client";
const FIXTURE: &str = "cache/nearby-wire-test";

fn cmd(client: &NativeClient, request: Value) -> Value {
    serde_json::from_str(&client.execute(request.to_string()).unwrap()).unwrap()
}

fn adb(serial: &str) -> Command {
    let mut command = Command::new(std::env::var_os("SECUREMESH_TEST_ADB").unwrap_or("adb".into()));
    command.args(["-s", serial]);
    command
}

fn wait_for(serial: &str, file: &str) -> Vec<u8> {
    let path = format!("{FIXTURE}/{file}");
    let deadline = Instant::now() + Duration::from_secs(if file == "ready" { 100 } else { 40 });
    loop {
        let output = adb(serial)
            .args(["shell", "-T", "run-as", APP, "cat", &path])
            .output()
            .unwrap();
        if output.status.success() {
            return output.stdout;
        }
        assert!(
            Instant::now() < deadline,
            "Android fixture did not produce {file}"
        );
        std::thread::sleep(Duration::from_millis(150));
    }
}

fn send_to_android(serial: &str, file: &str, packet: &[u8]) {
    let remote = format!(
        "run-as {APP} sh -c 'cat > {FIXTURE}/{file}.tmp && mv {FIXTURE}/{file}.tmp {FIXTURE}/{file}'"
    );
    let mut process = adb(serial)
        .args(["shell", "-T", &remote])
        .stdin(Stdio::piped())
        .spawn()
        .unwrap();
    process.stdin.take().unwrap().write_all(packet).unwrap();
    assert!(process.wait().unwrap().success());
}

struct Scratch(PathBuf);
impl Drop for Scratch {
    fn drop(&mut self) {
        let _ = std::fs::remove_dir_all(&self.0);
    }
}

#[test]
#[ignore = "requires the connected two-guest Android instrument in bridge mode"]
fn authenticated_nearby_text_crosses_android_gatt() {
    let client = std::env::var("SECUREMESH_TEST_ANDROID_AIR_CLIENT").unwrap();
    let server = std::env::var("SECUREMESH_TEST_ANDROID_AIR_SERVER").unwrap();
    assert_ne!(client, server);
    let scratch = Scratch(std::env::temp_dir().join(Uuid::new_v4().to_string()));
    std::fs::create_dir(&scratch.0).unwrap();
    let open = |name| {
        NativeClient::open(
            scratch.0.join(name).display().to_string(),
            "disposable-nearby-wire-fixture".into(),
        )
        .unwrap()
    };
    let alice = open("alice");
    let bob = open("bob");
    let a = cmd(&alice, json!({"op":"init","identity":"alice"}));
    let b = cmd(&bob, json!({"op":"init","identity":"bob"}));
    let group = Uuid::new_v4().to_string();
    for (device, own, peer) in [(&alice, &a, &b), (&bob, &b, &a)] {
        cmd(
            device,
            json!({"op":"pin","identity":peer["identity"],"public_key":peer["public_key"],"confirmed":true}),
        );
        cmd(
            device,
            json!({"op":"profile_put","profile":{"deviceId":own["identity"],"trustState":"DEVICE_TRUSTED",
            "verifiedChats":{&group:{"device":peer["identity"],"key":peer["public_key"]}}}}),
        );
        cmd(
            device,
            json!({"op":"observe_message_blocks","conversations":[{"id":group,"mode":"E2EE_PRIVATE",
            "peerDevice":peer["identity"],"peerKey":peer["public_key"],"messageBlock":{"revision":0,"blocked":false}}]}),
        );
    }
    cmd(&alice, json!({"op":"create","group":group}));
    let key_package = cmd(&bob, json!({"op":"keypackage"}));
    let welcome = cmd(
        &alice,
        json!({"op":"add","group":group,"keypackage":key_package["keypackage"]}),
    );
    cmd(
        &bob,
        json!({"op":"join","group":group,"welcome":welcome["welcome"]}),
    );
    let id = Uuid::new_v4().to_string();
    let text = "Authenticated Android GATT fixture";
    let queued = cmd(
        &alice,
        json!({"op":"queue","group":group,"id":id,"text":text}),
    );

    assert!(wait_for(&client, "ready").is_empty());
    // ADB connects each profile to its own Android instrument. The handshake
    // and sealed frame cross the connected GATT link between the two guests.
    let hello = cmd(&bob, json!({"op":"nearby_hello","group":group}));
    send_to_android(
        &server,
        "hello",
        &STANDARD.decode(hello["hello"].as_str().unwrap()).unwrap(),
    );
    send_to_android(&client, "read-hello", &[]);
    let remote_hello = STANDARD.encode(wait_for(&client, "hello"));
    assert_eq!(hello["hello"], remote_hello);
    let request = cmd(
        &alice,
        json!({"op":"nearby_request_wire","group":group,"id":id,"hello":remote_hello}),
    );
    send_to_android(
        &client,
        "challenge",
        &STANDARD
            .decode(request["request"].as_str().unwrap())
            .unwrap(),
    );
    let remote_challenge = STANDARD.encode(wait_for(&server, "challenge"));
    assert_eq!(request["request"], remote_challenge);
    let response = cmd(
        &bob,
        json!({"op":"nearby_respond_wire","group":group,"request":remote_challenge}),
    );
    send_to_android(
        &server,
        "response",
        &STANDARD
            .decode(response["response"].as_str().unwrap())
            .unwrap(),
    );
    send_to_android(&client, "read-response", &[]);
    let remote_response = STANDARD.encode(wait_for(&client, "response"));
    assert_eq!(response["response"], remote_response);
    let handoff = cmd(
        &alice,
        json!({"op":"nearby_verify_wire","group":group,"response":remote_response}),
    );
    let packet = STANDARD.decode(handoff["wire"].as_str().unwrap()).unwrap();
    send_to_android(&client, "outgoing", &packet);
    let received = wait_for(&server, "incoming");
    assert_eq!(received, packet);
    let mut invalid = received.clone();
    *invalid.last_mut().unwrap() ^= 1;
    assert!(bob
        .execute(
            json!({"op":"nearby_receive_wire","group":group,"wire":STANDARD.encode(invalid)})
                .to_string()
        )
        .is_err());
    let receive =
        json!({"op":"nearby_receive_wire","group":group,"wire":STANDARD.encode(received)});
    assert_eq!(cmd(&bob, receive.clone())["received"], true);
    assert!(bob.execute(receive.to_string()).is_err());
    let history = cmd(&bob, json!({"op":"history","group":group}));
    let events = history["events"].as_array().unwrap();
    assert_eq!(events.len(), 1);
    assert_eq!(events[0]["text"], text);
    assert_eq!(events[0]["id"], id);
    assert_eq!(cmd(&bob, json!({"op":"cursor","group":group}))["seq"], 0);
    assert_eq!(
        cmd(&alice, json!({"op":"outbox"}))["messages"],
        json!([queued])
    );
    println!(
        "GATT hello, challenge, peer signature and {}-byte sealed packet verified through MLS ingress",
        packet.len()
    );
}
