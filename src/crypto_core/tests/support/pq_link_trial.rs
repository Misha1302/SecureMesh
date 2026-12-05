//! Two OpenMLS endpoints, using the shaped proxy for every measured ciphertext.
//! Setup and framing are deliberately separate from product transport acceptance.
use super::*;
use std::io::{Read, Write};
use std::net::{SocketAddrV4, TcpListener, TcpStream};
use std::thread;
use std::time::{Duration, Instant};

type Endpoint<'a> = (
    &'a mut MlsGroup,
    &'a OpenMlsRustCrypto,
    &'a SignatureKeyPair,
);

fn payload(direction: u8, id: u32) -> Vec<u8> {
    let mut body = vec![direction; BODY_BYTES];
    body[..4].copy_from_slice(&id.to_be_bytes());
    body
}

const BODY_BYTES: usize = 128;
// Trial records carry the existing 128-byte authenticated logical values.
// A singleton has exactly the original wire encoding for a matched baseline.
const MAX_RECORDS: u32 = 2;
const FLUSH_LIMIT: Duration = Duration::from_millis(1600);

struct Frame {
    release: Duration,
    wire: Vec<u8>,
}

fn schedule(count: u32, step: Duration, batch: bool) -> Vec<(std::ops::Range<u32>, Duration)> {
    let mut frames = vec![];
    let mut first = 0;
    while first < count {
        let arrived = step * first;
        // Send the first message of an idle conversation immediately. For
        // subsequent fixed-rate arrivals, wait only while a burst continues.
        let burst = batch && first > 0 && step <= FLUSH_LIMIT;
        let mut end = first + 1;
        let mut release = arrived;
        if burst {
            let deadline = arrived + FLUSH_LIMIT;
            while end < count && end - first < MAX_RECORDS && step * end <= deadline {
                end += 1;
            }
            release = if end - first == MAX_RECORDS {
                step * (end - 1)
            } else {
                deadline
            };
        }
        frames.push((first..end, release));
        first = end;
    }
    frames
}

fn verify_records(
    body: &[u8],
    direction: u8,
    next: u32,
    remaining: u32,
    batch: bool,
) -> Result<u32> {
    let limit = if batch { MAX_RECORDS } else { 1 };
    let n = u32::try_from(body.len() / BODY_BYTES)?;
    anyhow::ensure!(
        body.len().is_multiple_of(BODY_BYTES) && (1..=limit.min(remaining)).contains(&n),
        "invalid record length or count"
    );
    for (offset, record) in body.chunks_exact(BODY_BYTES).enumerate() {
        anyhow::ensure!(
            record == payload(direction, next + offset as u32),
            "wrong message or order"
        );
    }
    Ok(n)
}

fn prepare(
    endpoint: &mut Endpoint<'_>,
    direction: u8,
    count: u32,
    step: Duration,
    batch: bool,
) -> Result<Vec<Frame>> {
    let (group, provider, key) = endpoint;
    schedule(count, step, batch)
        .into_iter()
        .map(|(ids, release)| {
            let body: Vec<u8> = ids.flat_map(|id| payload(direction, id)).collect();
            let wire = group
                .create_message(*provider, *key, &body)?
                .tls_serialize_detached()?;
            Ok(Frame { release, wire })
        })
        .collect()
}

fn write_frames(mut socket: TcpStream, frames: &[Frame], start: Instant) -> Result<()> {
    for frame in frames {
        thread::sleep((start + frame.release).saturating_duration_since(Instant::now()));
        let frame = &frame.wire;
        let mut record = Vec::with_capacity(4 + frame.len());
        record.extend_from_slice(&u32::try_from(frame.len())?.to_be_bytes());
        record.extend_from_slice(frame);
        socket.write_all(&record)?;
    }
    Ok(())
}

fn read_frames(
    mut socket: TcpStream,
    endpoint: Endpoint<'_>,
    direction: u8,
    count: u32,
    start: Instant,
    step: Duration,
    batch: bool,
) -> Result<Vec<u64>> {
    let (group, provider, _) = endpoint;
    let mut samples = Vec::new();
    let mut next = 0;
    while next < count {
        let mut length = [0; 4];
        socket.read_exact(&mut length)?;
        let n = u32::from_be_bytes(length) as usize;
        anyhow::ensure!((1..=16_384).contains(&n), "invalid MLS frame length");
        let mut wire = vec![0; n];
        socket.read_exact(&mut wire)?;
        let received = group.process_message(provider, protocol(&wire)?)?;
        let ProcessedMessageContent::ApplicationMessage(message) = received.into_content() else {
            bail!("expected application content");
        };
        let n = verify_records(&message.into_bytes(), direction, next, count - next, batch)?;
        let verified = Instant::now();
        for id in next..next + n {
            samples.push((verified - (start + step * id)).as_millis() as u64);
        }
        next += n;
    }
    Ok(samples)
}

pub(super) fn run(mut a: Endpoint<'_>, mut b: Endpoint<'_>) -> Result<serde_json::Value> {
    let bind: SocketAddrV4 = std::env::var("SM_PQ_BIND")?.parse()?;
    let connect: SocketAddrV4 = std::env::var("SM_PQ_CONNECT")?.parse()?;
    anyhow::ensure!(
        bind.ip().is_private() && connect.ip().is_private(),
        "expected isolated lab endpoints"
    );
    let count: u32 = std::env::var("SM_PQ_COUNT")?.parse()?;
    anyhow::ensure!((1..=200).contains(&count), "invalid trial size");
    let step = Duration::from_millis(std::env::var("SM_PQ_INTERVAL_MS")?.parse()?);
    let batch = match std::env::var("SM_PQ_BATCH").as_deref() {
        Err(std::env::VarError::NotPresent) | Ok("1") => false,
        Ok("2") => true,
        _ => bail!("invalid trial batch size"),
    };
    let listener = TcpListener::bind(bind)?;
    let left = TcpStream::connect_timeout(&connect.into(), Duration::from_secs(10))?;
    let (right, _) = listener.accept()?;
    for socket in [&left, &right] {
        socket.set_nodelay(true)?;
        socket.set_write_timeout(Some(Duration::from_secs(180)))?;
        socket.set_read_timeout(Some(Duration::from_secs(180)))?;
    }
    let suite_a = a.0.ciphersuite() as u16;
    let suite_b = b.0.ciphersuite() as u16;
    let frames_a = prepare(&mut a, 1, count, step, batch)?;
    let frames_b = prepare(&mut b, 2, count, step, batch)?;
    let bytes: usize = frames_a
        .iter()
        .chain(&frames_b)
        .map(|frame| frame.wire.len())
        .sum();
    let start = Instant::now() + Duration::from_millis(100);
    let (samples_a, samples_b) = thread::scope(|scope| -> Result<_> {
        let a_writer = left.try_clone()?;
        let b_writer = right.try_clone()?;
        let wa = scope.spawn(|| write_frames(a_writer, &frames_a, start));
        let wb = scope.spawn(|| write_frames(b_writer, &frames_b, start));
        let ra = scope.spawn(|| read_frames(left, a, 2, count, start, step, batch));
        let rb = read_frames(right, b, 1, count, start, step, batch)?;
        wa.join().expect("writer thread")?;
        wb.join().expect("writer thread")?;
        Ok((ra.join().expect("reader thread")?, rb))
    })?;
    Ok(json!({
        "received_a_ms": samples_a,
        "received_b_ms": samples_b,
        "group_suite_a": suite_a,
        "group_suite_b": suite_b,
        "mls_bytes": bytes,
        "frames_each_way": frames_a.len(),
        "max_batch": if batch { MAX_RECORDS } else { 1 },
    }))
}

#[test]
fn burst_schedule_and_receiving_bounds() {
    let step = Duration::from_secs(1);
    assert_eq!(schedule(1, step, true), vec![(0..1, Duration::ZERO)]);
    assert_eq!(
        schedule(4, step, true),
        vec![
            (0..1, Duration::ZERO),
            (1..3, step * 2),
            (3..4, step * 3 + FLUSH_LIMIT)
        ]
    );
    assert_eq!(schedule(6, step * 2, true), schedule(6, step * 2, false));
    let body = [payload(1, 0), payload(1, 1)].concat();
    assert_eq!(verify_records(&body, 1, 0, 2, true).unwrap(), 2);
    for invalid in [
        vec![],
        body[..255].to_vec(),
        [payload(1, 0), payload(1, 0)].concat(),
        [body.clone(), payload(1, 2)].concat(),
    ] {
        assert!(verify_records(&invalid, 1, 0, 3, true).is_err());
    }
    assert!(verify_records(&body, 1, 0, 1, true).is_err());
    assert!(verify_records(&body, 1, 0, 2, false).is_err());
    assert!(verify_records(&body, 2, 0, 2, true).is_err());
}
