use super::*;
use crate::{
    roster::{Device, Roster},
    Client,
};
use akd::ecvrf::HardCodedAkdVRF;
use ed25519_dalek::{Signer, SigningKey};
const PASSWORD: &str = "synthetic initial publisher password";
const ACCOUNT: &str = "00000000-0000-4000-8000-000000000101";
const DEVICE: &str = "00000000-0000-4000-8000-000000000201";
const OP: &str = "00000000-0000-4000-8000-000000000301";
async fn proposal() -> Result<InitialRosterPublication> {
    let root = SigningKey::from_bytes(&[71; 32]);
    let device = SigningKey::from_bytes(&[72; 32]);
    let roster = Roster::new(
        ACCOUNT,
        1,
        [0; 32],
        vec![Device::new(
            DEVICE,
            device.verifying_key().to_bytes(),
            false,
        )?],
    )?
    .publication(&root)?
    .1
     .0;
    let mut p = InitialRosterPublication {
        operation: OP.into(),
        account: ACCOUNT.into(),
        device: DEVICE.into(),
        device_key: device.verifying_key().to_bytes(),
        directory_vrf: *HardCodedAkdVRF
            .get_vrf_public_key()
            .await
            .map_err(|_| anyhow::anyhow!("fixture VRF unavailable"))?
            .as_bytes(),
        root: root.verifying_key().to_bytes(),
        signed_roster: roster,
        endorsement: vec![],
    };
    p.endorsement = device
        .sign(&securemesh_crypto::api::initial_publication_statement(&p)?)
        .to_bytes()
        .to_vec();
    Ok(p)
}
fn snapshot(p: &InitialRosterPublication) -> InitialAccountSnapshot {
    InitialAccountSnapshot {
        account: p.account.clone(),
        active_devices: vec![(p.device.clone(), p.device_key)],
    }
}
#[tokio::test]
async fn initial_receipt_restart_and_detached_proofs_preserve_immutable_root() -> Result<()> {
    let temp = tempfile::tempdir()?;
    let path = temp.path().join("writer");
    let writer = Writer::create(&path, PASSWORD, HardCodedAkdVRF).await?;
    let prior = writer.checkpoint().await?;
    let p = proposal().await?;
    assert_eq!(writer.historical_initial_receipt(prior, &p).await?, None);
    assert_eq!(writer.checkpoint().await?, prior);
    {
        let session = writer.session(false)?;
        let created: bool = session.0.connection()?.query_row(
            "SELECT EXISTS(SELECT 1 FROM sqlite_master WHERE name='akd_initial_root')",
            [],
            |r| r.get(0),
        )?;
        assert!(
            !created,
            "missing receipt lookup created registration schema"
        );
    }
    let mut multiple = snapshot(&p);
    multiple.active_devices.push((
        "00000000-0000-4000-8000-000000000202".into(),
        SigningKey::from_bytes(&[73; 32]).verifying_key().to_bytes(),
    ));
    assert!(writer
        .publish_initial_roster(prior, &p, &multiple)
        .await
        .is_err());
    let receipt = writer
        .publish_initial_roster(prior, &p, &snapshot(&p))
        .await?;
    assert_eq!(receipt.published.epoch, prior.epoch + 1);
    assert_eq!(
        writer.historical_initial_receipt(prior, &p).await?,
        Some(receipt.clone())
    );
    assert!(writer
        .publish_initial_roster(prior, &p, &multiple)
        .await
        .is_err());
    assert_eq!(
        writer.historical_initial_receipt(prior, &p).await?,
        Some(receipt.clone())
    );

    let writer = Writer::open(&path, PASSWORD, HardCodedAkdVRF).await?;
    assert_eq!(
        writer
            .publish_initial_roster(prior, &p, &snapshot(&p))
            .await?,
        receipt
    );
    let mut client = Client::from_pin(p.directory_vrf, prior);
    client
        .advance(
            receipt.published,
            &writer
                .consistency(prior.epoch, receipt.published.epoch)
                .await?,
        )
        .await?;
    for (label, value) in checked_updates(&p)? {
        let (head, proof) = writer.lookup(label.clone()).await?;
        assert_eq!(head, receipt.published);
        assert_eq!(client.lookup(label, &proof)?.value, value);
    }
    let mut rotated = p.clone();
    let replacement = SigningKey::from_bytes(&[99; 32]);
    rotated.root = replacement.verifying_key().to_bytes();
    rotated.signed_roster = Roster::new(
        ACCOUNT,
        1,
        [0; 32],
        vec![Device::new(DEVICE, p.device_key, false)?],
    )?
    .publication(&replacement)?
    .1
     .0;
    rotated.endorsement = SigningKey::from_bytes(&[72; 32])
        .sign(&securemesh_crypto::api::initial_publication_statement(
            &rotated,
        )?)
        .to_bytes()
        .to_vec();
    checked_updates(&rotated)?;
    assert!(writer
        .publish_initial_roster(prior, &rotated, &snapshot(&p))
        .await
        .is_err());
    assert!(writer
        .historical_initial_receipt(prior, &rotated)
        .await
        .is_err());
    let mut changed = p.clone();
    changed.operation = "00000000-0000-4000-8000-000000000302".into();
    changed.endorsement = SigningKey::from_bytes(&[72; 32])
        .sign(&securemesh_crypto::api::initial_publication_statement(
            &changed,
        )?)
        .to_bytes()
        .to_vec();
    assert!(writer
        .publish_initial_roster(prior, &changed, &snapshot(&p))
        .await
        .is_err());
    assert!(writer
        .publish_initial_roster(receipt.published, &p, &snapshot(&p))
        .await
        .is_err());
    assert!(writer
        .historical_initial_receipt(prior, &changed)
        .await
        .is_err());
    assert!(writer
        .historical_initial_receipt(receipt.published, &p)
        .await
        .is_err());
    assert!(writer
        .publish([9; 16], receipt.published, checked_updates(&p)?)
        .await
        .is_err());
    let later = writer
        .publish(
            [10; 16],
            receipt.published,
            vec![(AkdLabel::from("unrelated"), AkdValue(vec![1]))],
        )
        .await?;
    assert!(later.epoch > receipt.published.epoch);
    assert_eq!(
        writer
            .publish_initial_roster(prior, &p, &snapshot(&p))
            .await?,
        receipt
    );
    Ok(())
}
#[tokio::test]
async fn invalid_endorsements_nonself_rosters_and_preexisting_labels_do_not_publish() -> Result<()>
{
    let temp = tempfile::tempdir()?;
    let writer = Writer::create(&temp.path().join("writer"), PASSWORD, HardCodedAkdVRF).await?;
    let prior = writer.checkpoint().await?;
    let p = proposal().await?;
    // A stolen bearer can construct internally valid attacker-root material,
    // but cannot endorse it using the authenticated existing device's key.
    let mut rogue = p.clone();
    let attacker = SigningKey::from_bytes(&[98; 32]);
    let attacker_root = SigningKey::from_bytes(&[99; 32]);
    rogue.device_key = attacker.verifying_key().to_bytes();
    rogue.root = attacker_root.verifying_key().to_bytes();
    rogue.signed_roster = Roster::new(
        ACCOUNT,
        1,
        [0; 32],
        vec![Device::new(DEVICE, rogue.device_key, false)?],
    )?
    .publication(&attacker_root)?
    .1
     .0;
    rogue.endorsement = attacker
        .sign(&securemesh_crypto::api::initial_publication_statement(
            &rogue,
        )?)
        .to_bytes()
        .to_vec();
    checked_updates(&rogue)?;
    assert!(writer
        .publish_initial_roster(prior, &rogue, &snapshot(&p))
        .await
        .is_err());
    for case in 0..5 {
        let mut bad = p.clone();
        match case {
            0 => bad.endorsement[0] ^= 1,
            1 => bad.signed_roster[0] ^= 1,
            2 => bad.directory_vrf[0] ^= 1,
            3 => bad.device = "00000000-0000-4000-8000-000000000202".into(),
            _ => bad.root = SigningKey::from_bytes(&[99; 32]).verifying_key().to_bytes(),
        };
        assert!(writer
            .publish_initial_roster(prior, &bad, &snapshot(&p))
            .await
            .is_err());
        assert_eq!(writer.checkpoint().await?, prior);
    }
    let root = SigningKey::from_bytes(&[71; 32]);
    let device = SigningKey::from_bytes(&[72; 32]);
    let mut partial = p.clone();
    partial.signed_roster = Roster::new(
        ACCOUNT,
        1,
        [0; 32],
        vec![
            Device::new(DEVICE, p.device_key, false)?,
            Device::new(
                "00000000-0000-4000-8000-000000000202",
                SigningKey::from_bytes(&[73; 32]).verifying_key().to_bytes(),
                true,
            )?,
        ],
    )?
    .publication(&root)?
    .1
     .0;
    partial.endorsement = device
        .sign(&securemesh_crypto::api::initial_publication_statement(
            &partial,
        )?)
        .to_bytes()
        .to_vec();
    assert!(writer
        .publish_initial_roster(prior, &partial, &snapshot(&p))
        .await
        .is_err());
    let occupied = writer.publish([8; 16], prior, checked_updates(&p)?).await?;
    assert!(writer
        .publish_initial_roster(occupied, &p, &snapshot(&p))
        .await
        .is_err());
    assert_eq!(writer.checkpoint().await?, occupied);
    Ok(())
}
#[tokio::test]
async fn crash_child() -> Result<()> {
    let Ok(path) = std::env::var("SECUREMESH_INITIAL_WRITER_CRASH") else {
        return Ok(());
    };
    let stage = std::env::var("SECUREMESH_INITIAL_WRITER_STAGE")?;
    let writer = Writer::open(Path::new(&path), PASSWORD, HardCodedAkdVRF).await?;
    let prior = writer.checkpoint().await?;
    writer
        .publish_initial_with(prior, &proposal().await?, |committed| {
            if committed == (stage == "after") {
                std::process::abort()
            };
            Ok(())
        })
        .await?;
    anyhow::bail!("crash stage not reached")
}
#[tokio::test]
async fn process_abort_before_and_after_atomic_commit_recovers_exact_receipt() -> Result<()> {
    use std::os::unix::process::ExitStatusExt;
    for stage in ["before", "after"] {
        let temp = tempfile::tempdir()?;
        let path = temp.path().join("writer");
        let writer = Writer::create(&path, PASSWORD, HardCodedAkdVRF).await?;
        let prior = writer.checkpoint().await?;
        let out = std::process::Command::new("/usr/bin/prlimit")
            .args(["--core=0", "--"])
            .arg(std::env::current_exe()?)
            .args([
                "--exact",
                "writer::initial::tests::crash_child",
                "--nocapture",
            ])
            .env("SECUREMESH_INITIAL_WRITER_CRASH", &path)
            .env("SECUREMESH_INITIAL_WRITER_STAGE", stage)
            .output()?;
        assert_eq!(
            out.status.signal(),
            Some(6),
            "{stage}: {}",
            String::from_utf8_lossy(&out.stderr)
        );
        let writer = Writer::open(&path, PASSWORD, HardCodedAkdVRF).await?;
        assert_eq!(
            writer.checkpoint().await?.epoch,
            prior.epoch + u64::from(stage == "after")
        );
        assert_eq!(
            writer
                .historical_initial_receipt(prior, &proposal().await?)
                .await?
                .is_some(),
            stage == "after"
        );
        let receipt = writer
            .publish_initial_roster(prior, &proposal().await?, &snapshot(&proposal().await?))
            .await?;
        assert_eq!(receipt.published.epoch, prior.epoch + 1);
        assert_eq!(
            writer
                .publish_initial_roster(prior, &proposal().await?, &snapshot(&proposal().await?))
                .await?,
            receipt
        );
    }
    Ok(())
}

#[tokio::test]
async fn concurrent_initial_intents_cannot_replace_the_committed_account_root() -> Result<()> {
    let temp = tempfile::tempdir()?;
    let path = temp.path().join("writer");
    let writer = Writer::create(&path, PASSWORD, HardCodedAkdVRF).await?;
    let prior = writer.checkpoint().await?;
    let first = proposal().await?;
    let mut second = first.clone();
    second.operation = "00000000-0000-4000-8000-000000000302".into();
    let other_root = SigningKey::from_bytes(&[99; 32]);
    second.root = other_root.verifying_key().to_bytes();
    second.signed_roster = Roster::new(
        ACCOUNT,
        1,
        [0; 32],
        vec![Device::new(DEVICE, second.device_key, false)?],
    )?
    .publication(&other_root)?
    .1
     .0;
    second.endorsement = SigningKey::from_bytes(&[72; 32])
        .sign(&securemesh_crypto::api::initial_publication_statement(
            &second,
        )?)
        .to_bytes()
        .to_vec();
    let barrier = Arc::new(std::sync::Barrier::new(2));
    let mut tasks = Vec::new();
    for p in [first.clone(), second.clone()] {
        let path = path.clone();
        let barrier = barrier.clone();
        tasks.push(std::thread::spawn(
            move || -> Result<InitialPublicationReceipt> {
                tokio::runtime::Builder::new_current_thread()
                    .enable_all()
                    .build()?
                    .block_on(async {
                        let w = Writer::open(&path, PASSWORD, HardCodedAkdVRF).await?;
                        barrier.wait();
                        w.publish_initial_roster(prior, &p, &snapshot(&p)).await
                    })
            },
        ));
    }
    let a = tasks.remove(0).join().unwrap();
    let b = tasks.remove(0).join().unwrap();
    assert_ne!(a.is_ok(), b.is_ok());
    assert_eq!(writer.checkpoint().await?.epoch, prior.epoch + 1);
    let winner = if a.is_ok() { first } else { second };
    writer
        .publish_initial_roster(prior, &winner, &snapshot(&winner))
        .await?;
    Ok(())
}
