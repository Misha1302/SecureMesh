//! Bounded opaque custody only. A successful write grants no endpoint trust,
//! transport authority, delivery confirmation, or right to advance a journal.
use super::*;

pub(crate) mod handoff;

const MAX_FRAME: usize = 4096;
const MAX_ROWS: i64 = 256;
const MAX_BYTES: i64 = 1024 * 1024;
const MAX_TTL: i64 = 60;
const MAX_ATTEMPTS: i64 = 4;

pub(super) fn schema(db: &Connection) -> Result<()> {
    db.execute_batch("CREATE TABLE IF NOT EXISTS relay_custody_policy(
        singleton INTEGER PRIMARY KEY CHECK(singleton=1),enabled INTEGER NOT NULL CHECK(enabled IN(0,1)),
        clock_floor INTEGER NOT NULL CHECK(clock_floor>=0));
        INSERT OR IGNORE INTO relay_custody_policy VALUES(1,0,0);
        CREATE TABLE IF NOT EXISTS relay_custody(
        id TEXT PRIMARY KEY,packet BLOB,expires INTEGER NOT NULL,forget_after INTEGER NOT NULL,
        attempts INTEGER NOT NULL CHECK(attempts>=0 AND attempts<=4));")?;
    Ok(())
}

fn clock_ms() -> Result<i64> {
    Ok(i64::try_from(
        std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)?
            .as_millis(),
    )?)
}

// A rejected packet must not roll back an observed forward clock jump. This
// short independent transaction only advances time and removes expired bytes;
// it cannot accept a packet, consume forwarding budget or acknowledge delivery.
pub(super) fn observe_clock(db: &Connection, req: &Value) -> Result<()> {
    if !matches!(
        req["op"].as_str(),
        Some(
            "relay_custody_config"
                | "relay_custody_accept"
                | "relay_custody_list"
                | "relay_custody_forward"
                | "relay_custody_forget"
        )
    ) {
        return Ok(());
    }
    let tx = rusqlite::Transaction::new_unchecked(db, rusqlite::TransactionBehavior::Immediate)?;
    runtime_profile_policy::check(&tx, req)?;
    trusted_handoff_owner(&tx)?;
    maintain(&tx, clock_ms()?)?;
    tx.commit()?;
    Ok(())
}

fn maintain(db: &Connection, current: i64) -> Result<()> {
    let floor: i64 = db.query_row(
        "SELECT clock_floor FROM relay_custody_policy WHERE singleton=1",
        [],
        |row| row.get(0),
    )?;
    ensure!(
        current >= floor && current >= 0,
        "relay clock moved backward"
    );
    db.execute(
        "UPDATE relay_custody_policy SET clock_floor=? WHERE singleton=1",
        [current],
    )?;
    db.execute(
        "UPDATE relay_custody SET packet=NULL WHERE expires<=?",
        [current],
    )?;
    db.execute("DELETE FROM relay_custody WHERE forget_after<=?", [current])?;
    Ok(())
}

pub(super) fn execute(db: &Connection, req: &Value) -> Result<Value> {
    // Opt-in is a local profile decision, never inferred from receiving a frame.
    trusted_handoff_owner(db)?;
    execute_at(db, req, clock_ms()?)
}

fn execute_at(db: &Connection, req: &Value, current: i64) -> Result<Value> {
    let (enabled, floor): (bool, i64) = db.query_row(
        "SELECT enabled,clock_floor FROM relay_custody_policy WHERE singleton=1",
        [],
        |row| Ok((row.get(0)?, row.get(1)?)),
    )?;
    ensure!(current >= floor, "relay clock moved backward");
    let op = s(req, "op")?;
    if op == "relay_custody_config" {
        let enable = req["enabled"].as_bool().context("missing relay consent")?;
        db.execute(
            "UPDATE relay_custody_policy SET enabled=? WHERE singleton=1",
            [enable],
        )?;
        if !enable {
            // Withdrawal of local relay consent retires cached payloads, never
            // sender outbox entries. Tombstones retain bounded duplicate denial.
            db.execute("UPDATE relay_custody SET packet=NULL", [])?;
        }
        return Ok(json!({"enabled":enable}));
    }
    ensure!(enabled, "relay custody disabled");
    match op {
        "relay_custody_accept" => {
            let encoded = s(req, "packet")?;
            // Bound before base64 allocation; opaque bytes are never parsed here.
            ensure!(
                !encoded.is_empty() && encoded.len() <= MAX_FRAME.div_ceil(3) * 4,
                "oversized relay frame"
            );
            let packet = B64.decode(encoded)?;
            ensure!(
                !packet.is_empty() && packet.len() <= MAX_FRAME,
                "invalid relay frame"
            );
            let ttl = req["ttlSeconds"]
                .as_i64()
                .filter(|n| (1..=MAX_TTL).contains(n))
                .context("invalid relay TTL")?;
            let id = Sha256::digest(&packet)
                .iter()
                .map(|b| format!("{b:02x}"))
                .collect::<String>();
            let prior: Option<(i64, bool)> = db
                .query_row(
                    "SELECT expires,packet IS NOT NULL FROM relay_custody WHERE id=?",
                    [&id],
                    |row| Ok((row.get(0)?, row.get(1)?)),
                )
                .optional()?;
            if let Some((expires, live)) = prior {
                ensure!(live && expires > current, "relay frame retired");
                return Ok(json!({"custody":true,"id":id,"duplicate":true,"expiresAtMs":expires}));
            }
            let (rows, bytes): (i64, i64) = db.query_row(
                "SELECT count(*),coalesce(sum(length(packet)),0) FROM relay_custody",
                [],
                |row| Ok((row.get(0)?, row.get(1)?)),
            )?;
            ensure!(
                rows < MAX_ROWS && bytes + i64::try_from(packet.len())? <= MAX_BYTES,
                "relay custody full"
            );
            let expires = current
                .checked_add(ttl * 1000)
                .context("relay time overflow")?;
            let forget_after = expires
                .checked_add(MAX_TTL * 1000)
                .context("relay time overflow")?;

            db.execute(
                "INSERT INTO relay_custody VALUES(?,?,?,?,0)",
                params![id, packet, expires, forget_after],
            )?;
            Ok(json!({"custody":true,"id":id,"duplicate":false,"expiresAtMs":expires}))
        }
        "relay_custody_list" => {
            let mut query=db.prepare("SELECT id,length(packet),expires,attempts FROM relay_custody WHERE packet IS NOT NULL AND expires>? ORDER BY expires,id")?;
            let rows=query.query_map([current],|row|Ok(json!({"id":row.get::<_,String>(0)?,"bytes":row.get::<_,i64>(1)?,"expiresAtMs":row.get::<_,i64>(2)?,"forwardAttempts":row.get::<_,i64>(3)?})))?.collect::<rusqlite::Result<Vec<_>>>()?;
            Ok(json!({"frames":rows}))
        }
        "relay_custody_forward" => {
            let id = s(req, "id")?;
            let (packet,expires,attempts):(Vec<u8>,i64,i64)=db.query_row("SELECT packet,expires,attempts FROM relay_custody WHERE id=? AND packet IS NOT NULL AND expires>?",params![id,current],|row|Ok((row.get(0)?,row.get(1)?,row.get(2)?)))?;
            ensure!(
                attempts < MAX_ATTEMPTS,
                "relay local forwarding budget exhausted"
            );
            db.execute(
                "UPDATE relay_custody SET attempts=attempts+1 WHERE id=?",
                [id],
            )?;
            Ok(
                json!({"id":id,"packet":B64.encode(packet),"expiresAtMs":expires,"forwardAttempts":attempts+1}),
            )
        }
        "relay_custody_forget" => {
            db.execute(
                "UPDATE relay_custody SET packet=NULL WHERE id=?",
                [s(req, "id")?],
            )?;
            Ok(json!({"retired":true}))
        }
        _ => bail!("unknown relay custody operation"),
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    fn command(db: &mut Connection, req: Value, time: i64) -> Result<Value> {
        let clock = db.transaction()?;
        maintain(&clock, time * 1000)?;
        clock.commit()?;
        let tx = db.transaction()?;
        let value = execute_at(&tx, &req, time * 1000)?;
        tx.commit()?;
        Ok(value)
    }
    fn setup() -> Connection {
        let mut db = Connection::open_in_memory().unwrap();
        schema(&db).unwrap();
        command(
            &mut db,
            json!({"op":"relay_custody_config","enabled":true}),
            100,
        )
        .unwrap();
        db
    }
    #[test]
    fn bounded_clock_dedup_quota_and_atomic_rollback() {
        let mut db = setup();
        let request =
            json!({"op":"relay_custody_accept","packet":B64.encode(b"opaque"),"ttlSeconds":60});
        let first = command(&mut db, request.clone(), 100).unwrap();
        let again = command(&mut db, request.clone(), 120).unwrap();
        assert_eq!(first["expiresAtMs"], again["expiresAtMs"]);
        assert_eq!(again["duplicate"], true);
        assert!(command(&mut db, request.clone(), 119).is_err());
        let forward = json!({"op":"relay_custody_forward","id":first["id"]});
        for count in 1..=4 {
            assert_eq!(
                command(&mut db, forward.clone(), 120).unwrap()["forwardAttempts"],
                count
            );
        }
        assert!(command(&mut db, forward, 120).is_err());
        assert!(command(
            &mut db,
            json!({"op":"relay_custody_accept","packet":"A".repeat(6000),"ttlSeconds":60}),
            120
        )
        .is_err());
        assert!(command(&mut db, request.clone(), 160).is_err());
        // Even a rejected expired packet commits the clock floor and pruning.
        assert!(command(&mut db, request.clone(), 150).is_err());
        assert_eq!(
            command(&mut db, json!({"op":"relay_custody_list"}), 180).unwrap()["frames"],
            json!([])
        );
        assert!(command(&mut db, request.clone(), 150).is_err());
        assert!(command(&mut db, request, 181).is_err());
        for n in 1..MAX_ROWS {
            command(&mut db,json!({"op":"relay_custody_accept","packet":B64.encode(n.to_be_bytes()),"ttlSeconds":60}),181).unwrap();
        }
        assert!(command(
            &mut db,
            json!({"op":"relay_custody_accept","packet":B64.encode(b"full"),"ttlSeconds":60}),
            181
        )
        .is_err());
        assert_eq!(
            db.query_row("SELECT count(*) FROM relay_custody", [], |r| r
                .get::<_, i64>(0))
                .unwrap(),
            MAX_ROWS
        );
        let tx = db.transaction().unwrap();
        execute_at(&tx, &json!({"op":"relay_custody_list"}), 400 * 1000).unwrap();
        tx.rollback().unwrap();
        assert_eq!(
            db.query_row("SELECT count(*) FROM relay_custody", [], |r| r
                .get::<_, i64>(0))
                .unwrap(),
            MAX_ROWS
        );
        assert_eq!(
            command(&mut db, json!({"op":"relay_custody_list"}), 400).unwrap()["frames"],
            json!([])
        );
        assert!(command(&mut db, json!({"op":"relay_custody_list"}), 399).is_err());
    }
}
