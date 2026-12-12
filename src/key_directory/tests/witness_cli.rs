use akd::{
    ecvrf::HardCodedAkdVRF,
    storage::{memory::AsyncInMemoryDatabase, StorageManager},
    AkdLabel, AkdValue, AzksParallelismConfig, Directory, WhatsAppV1Configuration,
};
use anyhow::Result;
use ed25519_dalek::SigningKey;
use securemesh_crypto::api::NativeClient;
use securemesh_key_directory::{encode_consistency, store::Store, witness::Policy, Checkpoint};
use std::{
    fs,
    io::Write,
    path::Path,
    process::{Command, Output, Stdio},
};

fn cli(at: &Path, args: &[&str], input: &[u8]) -> Result<Output> {
    let mut proc = Command::new(env!("CARGO_BIN_EXE_kt-witness"))
        .current_dir(at)
        .args(args)
        .stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .stderr(Stdio::piped())
        .spawn()?;
    proc.stdin.take().unwrap().write_all(input)?;
    Ok(proc.wait_with_output()?)
}

#[tokio::test]
async fn operator_and_client_reopen_separate_ledgers_and_exchange_public_votes() -> Result<()> {
    let root = tempfile::tempdir()?;
    let at = root.path();
    let dir = Directory::<WhatsAppV1Configuration, _, _>::new(
        StorageManager::new_no_cache(AsyncInMemoryDatabase::new()),
        HardCodedAkdVRF,
        AzksParallelismConfig::disabled(),
    )
    .await?;
    let label = AkdLabel::from("fixture");
    let old = dir
        .publish(vec![(label.clone(), AkdValue(vec![1]))])
        .await?;
    let next = dir.publish(vec![(label, AkdValue(vec![2]))]).await?;
    let vrf = *dir.get_public_key().await?.as_bytes();
    let keys = [1, 2, 3, 4].map(|i| SigningKey::from_bytes(&[i; 32]));
    let cfg = format!(
        "{} {} {}",
        hex::encode([7; 32]),
        hex::encode(vrf),
        keys.iter()
            .map(|k| hex::encode(k.verifying_key().as_bytes()))
            .collect::<Vec<_>>()
            .join(" ")
    );
    fs::write(at.join("cfg"), cfg)?;
    for (name, p) in [("old", &old), ("next", &next)] {
        fs::write(
            at.join(name),
            format!("{} {}\n", p.epoch(), hex::encode(p.hash())),
        )?;
    }
    fs::write(
        at.join("proof"),
        encode_consistency(&dir.audit(old.epoch(), next.epoch()).await?)?,
    )?;
    fs::write(at.join("oversized-config"), vec![b' '; 1025])?;
    assert!(!cli(
        at,
        &["provision", "oversized-config", "unused-ledger", "0", "old"],
        &[]
    )?
    .status
    .success());
    assert!(!at.join("unused-ledger").exists());
    fs::write(
        at.join("oversized-proof"),
        vec![0; securemesh_key_directory::MAX_PROOF_BYTES + 1],
    )?;
    for (i, k) in keys.iter().enumerate() {
        let slot = i.to_string();
        let ledger = format!("ledger{i}");
        assert!(cli(at, &["provision", "cfg", &ledger, &slot, "old"], &[])?
            .status
            .success());
        let observe = ["observe", "cfg", &ledger, &slot];
        let old_observation = cli(at, &observe, &k.to_bytes())?;
        assert!(old_observation.status.success());
        fs::write(
            at.join(format!("old-observation{i}")),
            old_observation.stdout,
        )?;
        let args = ["vote", "cfg", &ledger, &slot, "old", "next", "proof"];
        let short = cli(at, &args, &[0x78; 33])?;
        assert!(!short.status.success() && short.stdout.is_empty());
        assert!(!String::from_utf8_lossy(&short.stderr).contains("xxxxxxxx"));
        assert!(!cli(at, &args, &keys[(i + 1) % keys.len()].to_bytes())?
            .status
            .success());
        assert!(!cli(
            at,
            &[
                "vote",
                "cfg",
                &ledger,
                &slot,
                "old",
                "next",
                "oversized-proof"
            ],
            &k.to_bytes()
        )?
        .status
        .success());
        let vote = cli(at, &args, &k.to_bytes())?;
        assert!(vote.status.success());
        assert_eq!(vote.stdout, cli(at, &args, &k.to_bytes())?.stdout);
        let wrong_key = cli(at, &observe, &keys[(i + 1) % keys.len()].to_bytes())?;
        assert!(!wrong_key.status.success() && wrong_key.stdout.is_empty());
        let observation = cli(at, &observe, &k.to_bytes())?;
        assert!(observation.status.success());
        fs::write(at.join(format!("obs{i}")), observation.stdout)?;
        fs::write(at.join(format!("v{i}")), vote.stdout)?;
    }
    // Public outputs from the released AKD crate and the previous Dalek versions.
    let previous: std::collections::BTreeMap<String, String> =
        serde_json::from_str(include_str!("fixtures/witness-8b404d0.json"))?;
    for name in ["cfg", "old", "next", "v0", "v1", "v2"] {
        assert_eq!(fs::read_to_string(at.join(name))?, previous[name], "{name}");
    }
    fs::write(
        at.join("previous-proof"),
        hex::decode(&previous["proof_hex"])?,
    )?;
    let path = at.join("profile");
    let owner = "fixture-device";
    let pw = "test cli profile credential\n";
    let native = NativeClient::open(path.to_str().unwrap().into(), pw.into()).unwrap();
    native
        .execute(format!(r#"{{"op":"init","identity":"{owner}"}}"#))
        .unwrap();
    drop(native);
    Store::provision(
        &path,
        pw,
        owner,
        vrf,
        Checkpoint {
            epoch: old.epoch(),
            root: old.hash(),
        },
    )?;
    let enroll = ["enroll", "cfg", "profile", owner, "old"];
    assert!(!cli(at, &enroll, pw.trim_end().as_bytes())?.status.success());
    assert!(cli(at, &enroll, pw.as_bytes())?.status.success());
    let mut args = vec![
        "advance",
        "cfg",
        "profile",
        owner,
        "old",
        "next",
        "previous-proof",
        "v0",
        "v1",
    ];
    assert!(!cli(at, &args, pw.as_bytes())?.status.success());
    args.push("v1");
    assert!(!cli(at, &args, pw.as_bytes())?.status.success());
    *args.last_mut().unwrap() = "v2";
    assert_eq!(cli(at, &args, pw.as_bytes())?.stdout, b"Committed\n");
    assert_eq!(cli(at, &args, pw.as_bytes())?.stdout, b"AlreadyCommitted\n");

    let policy = Policy::new(
        [7; 32],
        vrf,
        keys.each_ref().map(|key| key.verifying_key().to_bytes()),
    )?;
    let checkpoint = Checkpoint {
        epoch: next.epoch(),
        root: next.hash(),
    };
    let check = ["check-freshness", "cfg", "profile", owner];
    assert!(!cli(at, &check, pw.as_bytes())?.status.success());
    for inputs in [
        ["old-observation0", "old-observation1", "old-observation2"],
        ["obs0", "obs1", "obs1"],
    ] {
        let mut accept = vec!["accept-freshness", "cfg", "profile", owner];
        accept.extend(inputs);
        let rejected = cli(at, &accept, pw.as_bytes())?;
        assert!(!rejected.status.success() && rejected.stdout.is_empty());
    }
    assert!(!cli(at, &check, pw.as_bytes())?.status.success());
    let accept = [
        "accept-freshness",
        "cfg",
        "profile",
        owner,
        "obs0",
        "obs1",
        "obs2",
    ];
    let bundle = |pin, last| {
        cli(
            at,
            &["bundle-observations", "cfg", pin, "obs0", "obs1", last],
            &[],
        )
    };
    let encoded = bundle("next", "obs2")?;
    assert!(encoded.status.success());
    assert_eq!(encoded.stdout.len(), 340);
    assert_eq!(encoded.stdout[0], 3);
    for failure in [bundle("old", "obs2")?, bundle("next", "obs1")?] {
        assert!(!failure.status.success() && failure.stdout.is_empty());
    }
    let full = cli(
        at,
        &[
            "bundle-observations",
            "cfg",
            "next",
            "obs0",
            "obs1",
            "obs2",
            "obs3",
        ],
        &[],
    )?;
    assert!(full.status.success() && full.stderr.is_empty());
    assert_eq!(full.stdout.len(), 453);
    assert_eq!(full.stdout[0], 4);
    // A witness still observing the old head cannot veto the current quorum.
    for i in 0..4 {
        let mut files = vec!["obs0", "obs1", "obs2"];
        files.insert(i, "old-observation3");
        let mut args = vec!["bundle-observations", "cfg", "next"];
        args.extend(files);
        let reduced = cli(at, &args, &[])?;
        assert!(reduced.status.success());
        assert_eq!(reduced.stdout, encoded.stdout);
        assert!(!reduced.stderr.is_empty());
    }
    for absent in ["missing-file", "oversized-proof"] {
        let reduced = cli(
            at,
            &[
                "bundle-observations",
                "cfg",
                "next",
                absent,
                "obs0",
                "obs1",
                "obs2",
            ],
            &[],
        )?;
        assert!(reduced.status.success());
        assert_eq!(reduced.stdout, encoded.stdout);
        assert!(!reduced.stderr.is_empty());
    }
    #[cfg(unix)]
    {
        use std::time::{Duration, Instant};
        assert!(Command::new("mkfifo")
            .arg(at.join("fifo"))
            .status()?
            .success());
        let mut process = Command::new(env!("CARGO_BIN_EXE_kt-witness"))
            .current_dir(at)
            .args([
                "bundle-observations",
                "cfg",
                "next",
                "fifo",
                "obs0",
                "obs1",
                "obs2",
            ])
            .stdout(Stdio::piped())
            .stderr(Stdio::piped())
            .spawn()?;
        let deadline = Instant::now() + Duration::from_secs(10);
        while process.try_wait()?.is_none() {
            if Instant::now() >= deadline {
                process.kill()?;
                process.wait()?;
                anyhow::bail!("publisher blocked on an observation FIFO without a writer");
            }
            std::thread::sleep(Duration::from_millis(10));
        }
        let reduced = process.wait_with_output()?;
        assert!(reduced.status.success());
        assert_eq!(reduced.stdout, encoded.stdout);
        assert!(!reduced.stderr.is_empty());
    }
    let short = cli(
        at,
        &[
            "bundle-observations",
            "cfg",
            "next",
            "obs0",
            "obs1",
            "old-observation0",
            "old-observation2",
        ],
        &[],
    )?;
    assert!(!short.status.success() && short.stdout.is_empty());
    let receipt = cli(at, &accept, pw.as_bytes())?;
    assert!(receipt.status.success());
    let checked = cli(at, &check, pw.as_bytes())?;
    assert!(checked.status.success());
    assert_eq!(checked.stdout, receipt.stdout);
    let reopened = Store::open(&path, pw, owner, vrf)?;
    let saved = reopened.current_checkpoint_freshness(&policy)?;
    assert_eq!(saved.checkpoint(), checkpoint);
    assert_eq!(
        String::from_utf8(receipt.stdout)?,
        format!(
            "{} {} {} {}\n",
            checkpoint.epoch,
            hex::encode(checkpoint.root),
            saved.observed_at_unix_secs(),
            saved.valid_until_unix_secs()
        )
    );
    Ok(())
}
