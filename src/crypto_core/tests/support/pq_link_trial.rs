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
    let mut body = vec![direction; 128];
    body[..4].copy_from_slice(&id.to_be_bytes());
    body
}

fn prepare(endpoint: &mut Endpoint<'_>, direction: u8, count: u32) -> Result<Vec<Vec<u8>>> {
    let (group, provider, key) = endpoint;
    (0..count)
        .map(|id| {
            Ok(group
                .create_message(*provider, *key, &payload(direction, id))?
                .tls_serialize_detached()?)
        })
        .collect()
}

fn write_frames(
    mut socket: TcpStream,
    frames: &[Vec<u8>],
    start: Instant,
    step: Duration,
) -> Result<()> {
    for (id, frame) in frames.iter().enumerate() {
        thread::sleep((start + step * id as u32).saturating_duration_since(Instant::now()));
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
) -> Result<Vec<u64>> {
    let (group, provider, _) = endpoint;
    let mut samples = Vec::new();
    for id in 0..count {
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
        anyhow::ensure!(
            message.into_bytes() == payload(direction, id),
            "wrong message or order"
        );
        samples.push((Instant::now() - (start + step * id)).as_millis() as u64);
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
    let listener = TcpListener::bind(bind)?;
    let left = TcpStream::connect_timeout(&connect.into(), Duration::from_secs(10))?;
    let (right, _) = listener.accept()?;
    for socket in [&left, &right] {
        socket.set_nodelay(true)?;
        socket.set_write_timeout(Some(Duration::from_secs(180)))?;
        socket.set_read_timeout(Some(Duration::from_secs(180)))?;
    }
    let frames_a = prepare(&mut a, 1, count)?;
    let frames_b = prepare(&mut b, 2, count)?;
    let bytes: usize = frames_a.iter().chain(&frames_b).map(Vec::len).sum();
    let start = Instant::now() + Duration::from_millis(100);
    let (samples_a, samples_b) = thread::scope(|scope| -> Result<_> {
        let a_writer = left.try_clone()?;
        let b_writer = right.try_clone()?;
        let wa = scope.spawn(|| write_frames(a_writer, &frames_a, start, step));
        let wb = scope.spawn(|| write_frames(b_writer, &frames_b, start, step));
        let ra = scope.spawn(|| read_frames(left, a, 2, count, start, step));
        let rb = read_frames(right, b, 1, count, start, step)?;
        wa.join().expect("writer thread")?;
        wb.join().expect("writer thread")?;
        Ok((ra.join().expect("reader thread")?, rb))
    })?;
    Ok(json!({"received_a_ms":samples_a,"received_b_ms":samples_b,"mls_bytes":bytes}))
}
