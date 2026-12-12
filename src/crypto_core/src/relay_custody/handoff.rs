//! One conservative forwarding reservation, followed by a guarded ready enqueue.
//! This grants no endpoint trust and never turns custody into a delivery receipt.
use super::*;
use rusqlite::{Transaction, TransactionBehavior};

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
enum Stage {
    BeforeReservationCommit,
    AfterReservationCommit,
    BeforeEnqueue,
}

pub(crate) fn send(
    db: &Connection,
    id: &str,
    enqueue: impl FnOnce(&[u8]) -> Result<()>,
) -> Result<()> {
    send_with(db, id, clock_ms, |_, _| Ok(()), enqueue)
}

fn current_frame(db: &Connection, id: &str, now: i64) -> Result<(Vec<u8>, i64, i64)> {
    trusted_handoff_owner(db)?;
    let enabled: bool = db.query_row(
        "SELECT enabled FROM relay_custody_policy WHERE singleton=1",
        [],
        |r| r.get(0),
    )?;
    ensure!(enabled, "relay custody disabled");
    let (packet, expires, attempts): (Vec<u8>, i64, i64) = db.query_row(
        "SELECT packet,expires,attempts FROM relay_custody WHERE id=? AND packet IS NOT NULL AND expires>?",
        params![id, now], |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?)),
    )?;
    ensure!(
        !packet.is_empty() && packet.len() <= MAX_FRAME,
        "invalid relay frame"
    );
    let digest: String = Sha256::digest(&packet)
        .iter()
        .map(|b| format!("{b:02x}"))
        .collect();
    ensure!(digest == id, "relay frame digest changed");
    Ok((packet, expires, attempts))
}

// Clock and checkpoint injection stay private to this module's test harness.
// Production always samples the real clock and supplies a no-op checkpoint.
fn send_with(
    db: &Connection,
    id: &str,
    mut clock: impl FnMut() -> Result<i64>,
    mut checkpoint: impl FnMut(Stage, &Connection) -> Result<()>,
    enqueue: impl FnOnce(&[u8]) -> Result<()>,
) -> Result<()> {
    ensure!(
        id.len() == 64
            && id
                .bytes()
                .all(|b| b.is_ascii_digit() || (b'a'..=b'f').contains(&b)),
        "invalid custody id"
    );
    let reserve = Transaction::new_unchecked(db, TransactionBehavior::Immediate)?;
    trusted_handoff_owner(&reserve)?;
    let now = clock()?;
    maintain(&reserve, now)?;
    let reservation = (|| -> Result<(Vec<u8>, i64, i64)> {
        let frame = current_frame(&reserve, id, now)?;
        ensure!(
            frame.2 < MAX_ATTEMPTS,
            "relay local forwarding budget exhausted"
        );
        reserve.execute(
            "UPDATE relay_custody SET attempts=attempts+1 WHERE id=?",
            [id],
        )?;
        Ok(frame)
    })();
    // Even rejection persists observed time/expiry cleanup. No external effect
    // is possible until a successful reservation has committed.
    if reservation.is_ok() {
        checkpoint(Stage::BeforeReservationCommit, &reserve)?;
    }
    reserve.commit()?;
    let (reserved, expires, attempts) = reservation?;
    checkpoint(Stage::AfterReservationCommit, db)?;

    let guarded = Transaction::new_unchecked(db, TransactionBehavior::Immediate)?;
    let current = clock()?;
    maintain(&guarded, current)?;
    let verdict = (|| -> Result<()> {
        let (packet, expiry, count) = current_frame(&guarded, id, current)?;
        ensure!(
            packet == reserved && expiry == expires && count == attempts + 1,
            "custody reservation changed"
        );
        checkpoint(Stage::BeforeEnqueue, &guarded)?;
        // Profile mutex and SQLCipher writer lock remain held. Never block or
        // reenter here; the transport callback receives only the checked bytes.
        // Re-sample after SQL/hash work: a pause there must not authorize an
        // already expired frame. No application work intervenes before enqueue.
        let dispatch_time = clock()?;
        if dispatch_time < current || dispatch_time >= expiry {
            maintain(&guarded, dispatch_time)?;
            bail!("relay frame expired before enqueue");
        }
        let outcome = enqueue(&packet);
        maintain(&guarded, dispatch_time)?;
        outcome
    })();
    // Callback failure may mean a partial write. The durable reservation is
    // never refunded; retain final clock maintenance on ordinary errors too.
    guarded.commit()?;
    verdict
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::api::{handoff_relay_custody, with_directory_profile, NativeClient};
    use std::{
        cell::Cell,
        io::{Read, Write},
        path::PathBuf,
    };

    const PASSWORD: &str = "synthetic-custody-handoff-passphrase";
    struct Fixture {
        root: PathBuf,
        native: NativeClient,
        token: String,
        id: String,
        identity: String,
    }
    impl Drop for Fixture {
        fn drop(&mut self) {
            let _ = std::fs::remove_dir_all(&self.root);
        }
    }
    fn cmd(native: &NativeClient, request: Value) -> Value {
        serde_json::from_str(&native.execute(request.to_string()).unwrap()).unwrap()
    }
    fn attach(native: &NativeClient) -> String {
        cmd(native, json!({"op":"dispatch_policy"}))["handle"]
            .as_str()
            .unwrap()
            .into()
    }
    fn fixture() -> Fixture {
        let root = std::env::temp_dir().join(format!("custody-handoff-{}", uuid::Uuid::new_v4()));
        std::fs::create_dir(&root).unwrap();
        let native =
            NativeClient::open(root.join("profile").display().to_string(), PASSWORD.into())
                .unwrap();
        let identity = uuid::Uuid::new_v4().to_string();
        cmd(&native, json!({"op":"init","identity":identity}));
        cmd(
            &native,
            json!({"op":"profile_put","profile":{"deviceId":identity,"trustState":"DEVICE_TRUSTED"}}),
        );
        cmd(&native, json!({"op":"relay_custody_config","enabled":true}));
        let id = cmd(&native, json!({"op":"relay_custody_accept","packet":B64.encode(b"opaque cached ciphertext"),"ttlSeconds":60}))["id"].as_str().unwrap().to_owned();
        let token = attach(&native);
        Fixture {
            root,
            native,
            token,
            id,
            identity,
        }
    }
    fn attempts(f: &Fixture) -> i64 {
        with_directory_profile(&f.token, |db| {
            Ok(db.query_row(
                "SELECT attempts FROM relay_custody WHERE id=?",
                [&f.id],
                |r| r.get(0),
            )?)
        })
        .unwrap()
    }

    #[test]
    fn ready_socket_failure_reentry_and_reopen_keep_conservative_budget() {
        use std::os::unix::net::UnixStream;
        let mut f = fixture();
        let (mut writer, mut reader) = UnixStream::pair().unwrap();
        writer.set_nonblocking(true).unwrap();
        handoff_relay_custody(&f.token, &f.id, |bytes| {
            assert_eq!(bytes, b"opaque cached ciphertext");
            // A typed reentry must reject, not deadlock or grant a second write.
            assert!(handoff_relay_custody(&f.token, &f.id, |_| panic!("reentered")).is_err());
            writer.write_all(bytes)?;
            Ok(())
        })
        .unwrap();
        let mut received = [0; 24];
        reader.read_exact(&mut received).unwrap();
        assert_eq!(&received, b"opaque cached ciphertext");
        assert!(handoff_relay_custody(&f.token, &f.id, |bytes| {
            writer.write_all(&bytes[..2])?;
            anyhow::bail!("uncertain partial write")
        })
        .is_err());
        let mut partial = [0; 2];
        reader.read_exact(&mut partial).unwrap();
        assert_eq!(&partial, b"op");
        assert_eq!(attempts(&f), 2);
        cmd(&f.native, json!({"op":"lock"}));
        assert!(handoff_relay_custody(&f.token, &f.id, |_| panic!("locked wrote")).is_err());
        f.native = NativeClient::open(
            f.root.join("profile").display().to_string(),
            PASSWORD.into(),
        )
        .unwrap();
        f.token = attach(&f.native);
        assert_eq!(attempts(&f), 2);
        for _ in 0..2 {
            handoff_relay_custody(&f.token, &f.id, |_| Ok(())).unwrap();
        }
        assert_eq!(attempts(&f), 4);
        assert!(handoff_relay_custody(&f.token, &f.id, |_| panic!("quota wrote")).is_err());
        assert_eq!(attempts(&f), 4);
        assert_eq!(
            cmd(&f.native, json!({"op":"outbox"}))["messages"],
            json!([])
        );
    }

    #[test]
    fn current_policy_and_corrupted_packet_never_invoke_callback() {
        let f = fixture();
        for profile in [
            json!({"deviceId":f.identity,"trustState":"DEVICE_PENDING"}),
            json!({"deviceId":f.identity,"trustState":"DEVICE_TRUSTED","securityProfile":"future"}),
            json!({"deviceId":f.identity,"trustState":"DEVICE_TRUSTED","requiresEnrollment":true,"enrollmentVerified":false}),
        ] {
            cmd(&f.native, json!({"op":"profile_put","profile":profile}));
            assert!(
                handoff_relay_custody(&f.token, &f.id, |_| panic!("invalid profile wrote"))
                    .is_err()
            );
            assert_eq!(attempts(&f), 0);
        }
        cmd(
            &f.native,
            json!({"op":"profile_put","profile":{"deviceId":f.identity,"trustState":"DEVICE_TRUSTED"}}),
        );
        with_directory_profile(&f.token, |db| {
            db.execute(
                "UPDATE relay_custody SET packet=? WHERE id=?",
                params![b"changed ciphertext".as_slice(), f.id],
            )?;
            Ok(())
        })
        .unwrap();
        assert!(handoff_relay_custody(&f.token, &f.id, |_| panic!("corruption wrote")).is_err());
        assert_eq!(attempts(&f), 0);
        assert!(
            handoff_relay_custody(&f.token, "not-a-hash", |_| panic!("invalid id wrote")).is_err()
        );
        assert!(
            handoff_relay_custody(&uuid::Uuid::new_v4().to_string(), &f.id, |_| panic!(
                "unknown unlock wrote"
            ))
            .is_err()
        );
    }

    #[test]
    fn post_reservation_policy_bytes_and_expiry_races_consume_attempt_without_write() {
        for case in [
            "disable",
            "revoke",
            "bytes",
            "expiry",
            "rollback",
            "enqueue_expiry",
            "enqueue_rollback",
        ] {
            let f = fixture();
            let callbacks = Cell::new(0);
            let result = with_directory_profile(&f.token, |db| {
                let expires: i64 = db.query_row(
                    "SELECT expires FROM relay_custody WHERE id=?",
                    [&f.id],
                    |r| r.get(0),
                )?;
                let first = clock_ms()?;
                let samples = Cell::new(0);
                send_with(
                    db,
                    &f.id,
                    || {
                        let n = samples.get();
                        samples.set(n + 1);
                        Ok(if n == 0 {
                            first
                        } else {
                            match case {
                                "expiry" => expires,
                                "enqueue_expiry" if n >= 2 => expires,
                                "enqueue_rollback" if n >= 2 => first - 1,
                                "rollback" => first - 1,
                                _ => first,
                            }
                        })
                    },
                    |stage, db| {
                        if stage == Stage::AfterReservationCommit {
                            match case {
                                "disable" => {
                                    db.execute("UPDATE relay_custody_policy SET enabled=0", [])?;
                                }
                                "revoke" => {
                                    db.execute("UPDATE app_meta SET value=json_set(value,'$.trustState','DEVICE_REVOKED') WHERE key='local_profile'",[])?;
                                }
                                "bytes" => {
                                    db.execute(
                                        "UPDATE relay_custody SET packet=? WHERE id=?",
                                        params![b"other".as_slice(), f.id],
                                    )?;
                                }
                                _ => {}
                            }
                        }
                        Ok(())
                    },
                    |_| {
                        callbacks.set(callbacks.get() + 1);
                        Ok(())
                    },
                )
            });
            assert!(result.is_err(), "{case}");
            assert_eq!(callbacks.get(), 0, "{case}");
            assert_eq!(attempts(&f), 1, "{case}");
            if case == "expiry" || case == "enqueue_expiry" {
                with_directory_profile(&f.token, |db| {
                    let retired: bool = db.query_row(
                        "SELECT packet IS NULL FROM relay_custody WHERE id=?",
                        [&f.id],
                        |r| r.get(0),
                    )?;
                    assert!(retired);
                    assert!(send_with(
                        db,
                        &f.id,
                        clock_ms,
                        |_, _| Ok(()),
                        |_| panic!("rolled back expiry wrote")
                    )
                    .is_err());
                    Ok(())
                })
                .unwrap();
            }
        }
    }

    #[test]
    fn writer_guard_excludes_another_profile_connection() {
        let f = fixture();
        let other = NativeClient::open(
            f.root.join("profile").display().to_string(),
            PASSWORD.into(),
        )
        .unwrap();
        let token = attach(&other);
        handoff_relay_custody(&f.token, &f.id, |_| {
            with_directory_profile(&token, |db| {
                assert!(db
                    .execute("UPDATE relay_custody_policy SET enabled=0", [])
                    .is_err());
                Ok(())
            })?;
            Ok(())
        })
        .unwrap();
        assert_eq!(attempts(&f), 1);
    }

    #[test]
    fn crash_child() {
        let Ok(path) = std::env::var("SECUREMESH_CUSTODY_HANDOFF_CHILD") else {
            return;
        };
        let stage = std::env::var("SECUREMESH_CUSTODY_HANDOFF_STAGE").unwrap();
        let native = NativeClient::open(path, PASSWORD.into()).unwrap();
        let token = attach(&native);
        let id = std::env::var("SECUREMESH_CUSTODY_HANDOFF_ID").unwrap();
        with_directory_profile(&token, |db| {
            send_with(
                db,
                &id,
                clock_ms,
                |at, _| {
                    if format!("{at:?}") == stage {
                        std::process::abort()
                    };
                    Ok(())
                },
                |_| {
                    if stage == "Callback" {
                        std::process::abort()
                    };
                    Ok(())
                },
            )
        })
        .unwrap();
        panic!("crash stage was not reached");
    }

    #[test]
    fn actual_process_abort_preserves_only_committed_reservations() {
        use std::os::unix::process::ExitStatusExt;
        for (stage, expected) in [
            ("BeforeReservationCommit", 0),
            ("AfterReservationCommit", 1),
            ("BeforeEnqueue", 1),
            ("Callback", 1),
        ] {
            let f = fixture();
            let out = std::process::Command::new("/usr/bin/prlimit")
                .arg("--core=0")
                .arg("--")
                .arg(std::env::current_exe().unwrap())
                .args([
                    "--exact",
                    "relay_custody::handoff::tests::crash_child",
                    "--nocapture",
                ])
                .env("SECUREMESH_CUSTODY_HANDOFF_CHILD", f.root.join("profile"))
                .env("SECUREMESH_CUSTODY_HANDOFF_STAGE", stage)
                .env("SECUREMESH_CUSTODY_HANDOFF_ID", &f.id)
                .output()
                .unwrap();
            assert_eq!(
                out.status.signal(),
                Some(6),
                "{stage}: {}",
                String::from_utf8_lossy(&out.stdout)
            );
            assert_eq!(attempts(&f), expected, "{stage}");
            handoff_relay_custody(&f.token, &f.id, |_| Ok(())).unwrap();
            assert_eq!(attempts(&f), expected + 1);
        }
    }
}
