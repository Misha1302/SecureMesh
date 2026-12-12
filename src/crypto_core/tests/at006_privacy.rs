//! Operator-surface verifier for the disposable client created by private_blobs.py.
use base64::{engine::general_purpose, Engine};
use openmls_rust_crypto::RustCrypto;
use openmls_traits::{crypto::OpenMlsCrypto, types::AeadType};
use rusqlite::{params, Connection, OpenFlags};
use serde::Deserialize;
use std::{env, fs, path::Path};

#[derive(Deserialize)]
struct Witness {
    sender: String,
    password: String,
    group: String,
    message_id: String,
    blob_id: String,
    private_text: String,
    filename: String,
    content_marker: String,
}

fn forms(value: &[u8]) -> Vec<Vec<u8>> {
    let hex: String = value.iter().map(|b| format!("{b:02x}")).collect();
    let mut encodings = vec![
        value.to_vec(),
        hex.as_bytes().to_vec(),
        hex.to_ascii_uppercase().into_bytes(),
        general_purpose::STANDARD.encode(value).into_bytes(),
        general_purpose::STANDARD_NO_PAD.encode(value).into_bytes(),
        general_purpose::URL_SAFE.encode(value).into_bytes(),
        general_purpose::URL_SAFE_NO_PAD.encode(value).into_bytes(),
    ];
    encodings.sort();
    encodings.dedup();
    encodings
}

fn contains(bytes: &[u8], needle: &[u8]) -> bool {
    bytes.windows(needle.len()).any(|part| part == needle)
}

fn decoded_log_records(bytes: &[u8]) -> Vec<u8> {
    let mut normalized = Vec::new();
    for line in bytes.split(|byte| *byte == b'\n') {
        if let Ok(value) = serde_json::from_slice::<serde_json::Value>(line) {
            serde_json::to_writer(&mut normalized, &value).unwrap();
            normalized.push(b'\n');
        }
    }
    normalized
}

#[test]
#[ignore = "private_blobs.py supplies two real MLS clients and an isolated operator snapshot"]
fn inspect_disposable_operator_snapshot() {
    let root = env::var_os("SECUREMESH_AT006_FIXTURE").expect("isolated AT-006 fixture required");
    let root = Path::new(&root);
    let witness: Witness =
        serde_json::from_slice(&fs::read(root.join("witness.json")).unwrap()).unwrap();
    // Only the owning client's fixture key is used. It stays in this process.
    let db =
        Connection::open_with_flags(&witness.sender, OpenFlags::SQLITE_OPEN_READ_ONLY).unwrap();
    db.pragma_update(None, "key", &witness.password).unwrap();
    let descriptor: String = db
        .query_row(
            "SELECT descriptor FROM private_files WHERE group_id=? AND id=?",
            params![witness.group, witness.message_id],
            |r| r.get(0),
        )
        .unwrap();
    let info: serde_json::Value = serde_json::from_str(&descriptor).unwrap();
    assert!(info["blobId"].as_str() == Some(&witness.blob_id));
    let key = general_purpose::STANDARD
        .decode(info["key"].as_str().unwrap())
        .unwrap();
    assert_eq!(key.len(), 32);
    let nonce = general_purpose::STANDARD
        .decode(info["nonce"].as_str().unwrap())
        .unwrap();
    let aad = serde_json::to_vec(&serde_json::json!([
        "SecureMesh/attachment/v1",
        witness.group,
        witness.message_id,
        info["blobId"],
        info["name"],
        info["media"],
        info["size"]
    ]))
    .unwrap();
    let relay = fs::read(root.join("relay-object")).unwrap();
    let clear = RustCrypto::default()
        .aead_decrypt(AeadType::Aes256Gcm, &key, &relay, &nonce, &aad)
        .expect("client witness must authenticate the observed relay object");
    assert!(clear.starts_with(witness.content_marker.as_bytes()));

    let probes = [
        ("sender media key", key.as_slice()),
        ("message text", witness.private_text.as_bytes()),
        ("attachment name", witness.filename.as_bytes()),
        ("attachment content", witness.content_marker.as_bytes()),
    ];
    for surface in ["operator.sql", "relay-object", "staged-prefix", "api.log"] {
        let mut captured = fs::read(root.join(surface)).expect("operator surface must be readable");
        assert!(!captured.is_empty(), "empty {surface}");
        if surface == "api.log" {
            let decoded = decoded_log_records(&captured);
            assert!(!decoded.is_empty(), "expected structured API log records");
            captured.extend(decoded);
        }
        for (label, marker) in probes {
            for needle in forms(marker) {
                assert!(
                    !contains(&captured, &needle),
                    "{label} present in {surface}"
                );
            }
        }
    }
}

#[test]
fn detects_canaries_inside_larger_buffers() {
    // Includes non-ASCII bytes so standard and URL-safe representations differ.
    let canary = [0xfb, 0xff, 0xfe, 0xba];
    let encoded = forms(&canary);
    for known in [
        "fbfffeba", "FBFFFEBA", "+//+ug==", "+//+ug", "-__-ug==", "-__-ug",
    ] {
        let sample = format!("before:{known}:after");
        assert!(encoded
            .iter()
            .any(|needle| contains(sample.as_bytes(), needle)));
    }
    assert!(contains(&[1, 0xfb, 0xff, 0xfe, 0xba, 2], &canary));
}

#[test]
fn detects_base64_inside_escaped_json_log() {
    let line = br#"{"Message":"fixture=\u002B//\u002Bug=="}"#;
    assert!(!contains(line, b"+//+ug=="));
    assert!(contains(&decoded_log_records(line), b"+//+ug=="));
}
