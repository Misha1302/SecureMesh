//! Binary response for the existing two-roster lookup. AKD proof bytes remain opaque here.
use super::DmRosterProofs;
use crate::{Checkpoint, MAX_PROOF_BYTES};
use anyhow::{ensure, Context, Result};

const PREFIX: &[u8; 5] = b"SMDR\x01";
const HEADER_BYTES: usize = PREFIX.len() + 8 + 32 + 4 + 4;

fn check_lengths(local: usize, peer: usize) -> Result<()> {
    ensure!(
        [local, peer]
            .into_iter()
            .all(|n| (1..=MAX_PROOF_BYTES).contains(&n)),
        "invalid DM roster proof length"
    );
    Ok(())
}

impl DmRosterProofs {
    /// An HTTP consumer must apply this limit while reading the response body.
    pub const MAX_WIRE_BYTES: usize = HEADER_BYTES + 2 * MAX_PROOF_BYTES;

    /// SMDR v1: prefix, epoch (u64 BE), root, two lengths (u32 BE), local then peer proof.
    pub fn encode_wire(&self) -> Result<Vec<u8>> {
        check_lengths(self.local.len(), self.peer.len())?;
        let mut bytes = Vec::with_capacity(HEADER_BYTES + self.local.len() + self.peer.len());
        bytes.extend_from_slice(PREFIX);
        bytes.extend_from_slice(&self.checkpoint.epoch.to_be_bytes());
        bytes.extend_from_slice(&self.checkpoint.root);
        bytes.extend_from_slice(&u32::try_from(self.local.len())?.to_be_bytes());
        bytes.extend_from_slice(&u32::try_from(self.peer.len())?.to_be_bytes());
        bytes.extend_from_slice(&self.local);
        bytes.extend_from_slice(&self.peer);
        Ok(bytes)
    }

    /// The caller supplies its independently pinned checkpoint. This validates framing only.
    /// Use the decoded proofs with the queued attempt's account and membership checks.
    pub fn decode_wire(bytes: &[u8], expected: Checkpoint) -> Result<Self> {
        ensure!(
            bytes.len() <= Self::MAX_WIRE_BYTES,
            "oversized DM roster response"
        );
        let (header, payload) = bytes
            .split_first_chunk::<HEADER_BYTES>()
            .context("short DM roster header")?;
        ensure!(header.starts_with(PREFIX), "unknown DM roster wire format");
        let epoch = u64::from_be_bytes(header[5..13].try_into()?);
        ensure!(
            epoch == expected.epoch && header[13..45] == expected.root,
            "DM roster checkpoint mismatch"
        );
        let local = u32::from_be_bytes(header[45..49].try_into()?) as usize;
        let peer = u32::from_be_bytes(header[49..53].try_into()?) as usize;
        check_lengths(local, peer)?;
        ensure!(
            payload.len() == local + peer,
            "DM roster payload length mismatch"
        );
        let (local, peer) = payload.split_at(local);
        Ok(Self {
            checkpoint: expected,
            local: local.to_vec(),
            peer: peer.to_vec(),
        })
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn wire_vector_and_frame_limits() -> Result<()> {
        let checkpoint = Checkpoint {
            epoch: 258,
            root: [7; 32],
        };
        let mut pair = DmRosterProofs {
            checkpoint,
            local: vec![1],
            peer: vec![2, 3],
        };
        let mut vector = b"SMDR\x01\x00\x00\x00\x00\x00\x00\x01\x02".to_vec();
        vector.extend_from_slice(&[7; 32]);
        vector.extend_from_slice(&[0, 0, 0, 1, 0, 0, 0, 2, 1, 2, 3]);
        assert_eq!(pair.encode_wire()?, vector);
        assert_eq!(
            DmRosterProofs::decode_wire(&vector, checkpoint)?.peer,
            pair.peer
        );
        for n in 0..vector.len() {
            assert!(DmRosterProofs::decode_wire(&vector[..n], checkpoint).is_err());
        }
        for (index, value) in [(0, 0), (4, 2), (12, 0), (44, 9), (48, 0), (49, 255)] {
            let mut changed = vector.clone();
            changed[index] = value;
            assert!(DmRosterProofs::decode_wire(&changed, checkpoint).is_err());
        }
        vector.push(0);
        assert!(DmRosterProofs::decode_wire(&vector, checkpoint).is_err());
        pair.local.clear();
        assert!(pair.encode_wire().is_err());
        pair.local.resize(MAX_PROOF_BYTES, 1);
        pair.peer.resize(MAX_PROOF_BYTES, 2);
        let mut max = pair.encode_wire()?;
        assert_eq!(max.len(), DmRosterProofs::MAX_WIRE_BYTES);
        assert_eq!(
            DmRosterProofs::decode_wire(&max, checkpoint)?.local,
            pair.local
        );
        max.push(0);
        assert!(DmRosterProofs::decode_wire(&max, checkpoint).is_err());
        pair.peer.push(1);
        assert!(pair.encode_wire().is_err());
        Ok(())
    }
}
