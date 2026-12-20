use crate::error::ProtoError;

/// Maximum classic ISO 15765-2 (12-bit length) payload size in bytes.
pub const MAX_ISOTP_PAYLOAD: usize = 4095;

/// Configuration for ISO 15765-2 (ISO-TP) CAN frame encoding.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct IsoTpConfig {
    /// `true` for standard 8-byte padded CAN frames (UDS / ISO 15765-2),
    /// `false` for PSA KWP2000-on-CAN variable DLC without filler padding.
    pub pad_frames: bool,
    /// Filler byte used when `pad_frames` is `true` (commonly `0xAA` or `0x00`).
    pub pad_byte: u8,
}

impl Default for IsoTpConfig {
    fn default() -> Self {
        Self::standard_padded()
    }
}

impl IsoTpConfig {
    /// Standard 8-byte padded ISO-TP frames (UDS / CAN 2010).
    pub const fn standard_padded() -> Self {
        Self {
            pad_frames: true,
            pad_byte: 0xAA,
        }
    }

    /// PSA KWP2000-on-CAN variable-DLC frames without padding (CAN 2004).
    pub const fn psa_unpadded() -> Self {
        Self {
            pad_frames: false,
            pad_byte: 0x00,
        }
    }
}

/// ISO 15765-2 Flow Control status (`FS`).
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
#[repr(u8)]
pub enum FlowStatus {
    ContinueToSend = 0x00,
    Wait = 0x01,
    Overflow = 0x02,
}

impl TryFrom<u8> for FlowStatus {
    type Error = ProtoError;

    fn try_from(value: u8) -> Result<Self, Self::Error> {
        match value {
            0x00 => Ok(Self::ContinueToSend),
            0x01 => Ok(Self::Wait),
            0x02 => Ok(Self::Overflow),
            other => Err(ProtoError::IsoTp(format!(
                "invalid flow control status: 0x{other:02X}"
            ))),
        }
    }
}

/// Decoded ISO 15765-2 Protocol Control Information (PCI) frame.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum IsoTpFrame {
    /// Single Frame (`0x0N`, N = 1..=7).
    SingleFrame { payload: Vec<u8> },
    /// First Frame (`0x1N NN`, 12-bit total length, up to 6 payload bytes).
    FirstFrame { total_len: usize, payload: Vec<u8> },
    /// Consecutive Frame (`0x2N`, sequence number 0..=15, up to 7 payload bytes).
    ConsecutiveFrame { seq: u8, payload: Vec<u8> },
    /// Flow Control (`0x3S BS STmin`).
    FlowControl {
        status: FlowStatus,
        block_size: u8,
        st_min: u8,
    },
}

/// Encode an ISO-TP payload into one (SF) or more (FF + CF...) CAN frames.
pub fn encode_payload(payload: &[u8], cfg: IsoTpConfig) -> Result<Vec<Vec<u8>>, ProtoError> {
    if payload.is_empty() {
        return Err(ProtoError::IsoTp("cannot encode empty ISO-TP payload".into()));
    }
    if payload.len() > MAX_ISOTP_PAYLOAD {
        return Err(ProtoError::IsoTp(format!(
            "payload length {} exceeds ISO-TP max ({MAX_ISOTP_PAYLOAD})",
            payload.len()
        )));
    }

    if payload.len() <= 7 {
        let mut frame = Vec::with_capacity(if cfg.pad_frames { 8 } else { 1 + payload.len() });
        frame.push(payload.len() as u8);
        frame.extend_from_slice(payload);
        if cfg.pad_frames {
            frame.resize(8, cfg.pad_byte);
        }
        return Ok(vec![frame]);
    }

    let total_len = payload.len();
    let mut frames = Vec::with_capacity(1 + (total_len - 6).div_ceil(7));

    // First Frame: 2-byte PCI + first 6 bytes of payload (always 8 bytes).
    let mut ff = Vec::with_capacity(8);
    ff.push(0x10 | ((total_len >> 8) as u8 & 0x0F));
    ff.push((total_len & 0xFF) as u8);
    ff.extend_from_slice(&payload[..6]);
    frames.push(ff);

    // Consecutive Frames: 1-byte PCI (seq 1..=15, 0..=15) + up to 7 bytes of payload.
    let mut seq: u8 = 1;
    for chunk in payload[6..].chunks(7) {
        let mut cf = Vec::with_capacity(if cfg.pad_frames { 8 } else { 1 + chunk.len() });
        cf.push(0x20 | (seq & 0x0F));
        cf.extend_from_slice(chunk);
        if cfg.pad_frames && cf.len() < 8 {
            cf.resize(8, cfg.pad_byte);
        }
        frames.push(cf);
        seq = (seq + 1) & 0x0F;
    }

    Ok(frames)
}

/// Encode an ISO 15765-2 Flow Control frame (`0x3S BS STmin`).
pub fn encode_flow_control(
    status: FlowStatus,
    block_size: u8,
    st_min: u8,
    cfg: IsoTpConfig,
) -> Vec<u8> {
    let mut frame = Vec::with_capacity(if cfg.pad_frames { 8 } else { 3 });
    frame.push(0x30 | (status as u8));
    frame.push(block_size);
    frame.push(st_min);
    if cfg.pad_frames {
        frame.resize(8, cfg.pad_byte);
    }
    frame
}

/// Decode a single raw CAN frame (1..=8 bytes) into an `IsoTpFrame`.
pub fn decode_frame(raw: &[u8]) -> Result<IsoTpFrame, ProtoError> {
    if raw.is_empty() || raw.len() > 8 {
        return Err(ProtoError::IsoTp(format!(
            "invalid CAN frame length: {} (expected 1..=8)",
            raw.len()
        )));
    }

    let pci_type = raw[0] >> 4;
    let low_nibble = raw[0] & 0x0F;

    match pci_type {
        0x0 => {
            let len = low_nibble as usize;
            if len == 0 || len > 7 {
                return Err(ProtoError::IsoTp(format!(
                    "invalid single-frame length: {len}"
                )));
            }
            if raw.len() < 1 + len {
                return Err(ProtoError::IsoTp(format!(
                    "truncated single frame: declared {len} bytes, frame has {} bytes",
                    raw.len() - 1
                )));
            }
            Ok(IsoTpFrame::SingleFrame {
                payload: raw[1..1 + len].to_vec(),
            })
        }
        0x1 => {
            if raw.len() < 8 {
                return Err(ProtoError::IsoTp(format!(
                    "truncated first frame: expected 8 bytes, got {}",
                    raw.len()
                )));
            }
            let total_len = ((low_nibble as usize) << 8) | (raw[1] as usize);
            if total_len < 8 {
                return Err(ProtoError::IsoTp(format!(
                    "invalid first-frame total length: {total_len} (must be >= 8)"
                )));
            }
            Ok(IsoTpFrame::FirstFrame {
                total_len,
                payload: raw[2..8].to_vec(),
            })
        }
        0x2 => Ok(IsoTpFrame::ConsecutiveFrame {
            seq: low_nibble,
            payload: raw[1..].to_vec(),
        }),
        0x3 => {
            if raw.len() < 3 {
                return Err(ProtoError::IsoTp(format!(
                    "truncated flow control frame: expected >= 3 bytes, got {}",
                    raw.len()
                )));
            }
            let status = FlowStatus::try_from(low_nibble)?;
            Ok(IsoTpFrame::FlowControl {
                status,
                block_size: raw[1],
                st_min: raw[2],
            })
        }
        other => Err(ProtoError::IsoTp(format!(
            "unknown ISO-TP PCI type: 0x{other:X}"
        ))),
    }
}

/// Result of feeding a raw CAN frame into `IsoTpReassembler`.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum ReassemblyState {
    /// Full ISO-TP payload has been reassembled.
    Complete(Vec<u8>),
    /// First Frame received; caller should transmit a Flow Control frame.
    NeedFlowControl { total_len: usize },
    /// Consecutive Frame accepted, more frames still expected.
    InProgress { received: usize, total_len: usize },
    /// A Flow Control frame was received (typically handled by the TX side).
    FlowControl {
        status: FlowStatus,
        block_size: u8,
        st_min: u8,
    },
}

/// Stateful ISO 15765-2 multi-frame reassembler.
#[derive(Debug, Default)]
pub struct IsoTpReassembler {
    expected_len: Option<usize>,
    next_seq: u8,
    buffer: Vec<u8>,
}

impl IsoTpReassembler {
    pub fn new() -> Self {
        Self::default()
    }

    pub fn reset(&mut self) {
        self.expected_len = None;
        self.next_seq = 0;
        self.buffer.clear();
    }

    /// Feed the next raw CAN frame into the reassembler.
    pub fn feed_frame(&mut self, raw: &[u8]) -> Result<ReassemblyState, ProtoError> {
        match decode_frame(raw)? {
            IsoTpFrame::SingleFrame { payload } => {
                self.reset();
                Ok(ReassemblyState::Complete(payload))
            }
            IsoTpFrame::FirstFrame { total_len, payload } => {
                self.buffer.clear();
                self.buffer.reserve(total_len);
                self.buffer.extend_from_slice(&payload);
                self.expected_len = Some(total_len);
                self.next_seq = 1;
                Ok(ReassemblyState::NeedFlowControl { total_len })
            }
            IsoTpFrame::ConsecutiveFrame { seq, payload } => {
                let total_len = self.expected_len.ok_or_else(|| {
                    ProtoError::IsoTp(
                        "received consecutive frame without preceding first frame".into(),
                    )
                })?;

                if seq != self.next_seq {
                    let expected = self.next_seq;
                    self.reset();
                    return Err(ProtoError::IsoTp(format!(
                        "consecutive frame sequence mismatch: expected {expected}, got {seq}"
                    )));
                }

                let remaining = total_len - self.buffer.len();
                let take = remaining.min(payload.len());
                self.buffer.extend_from_slice(&payload[..take]);
                self.next_seq = (self.next_seq + 1) & 0x0F;

                if self.buffer.len() >= total_len {
                    let completed = std::mem::take(&mut self.buffer);
                    self.reset();
                    Ok(ReassemblyState::Complete(completed))
                } else {
                    Ok(ReassemblyState::InProgress {
                        received: self.buffer.len(),
                        total_len,
                    })
                }
            }
            IsoTpFrame::FlowControl {
                status,
                block_size,
                st_min,
            } => Ok(ReassemblyState::FlowControl {
                status,
                block_size,
                st_min,
            }),
        }
    }
}

/// Convenience helper to reassemble a complete sequence of raw CAN frames.
pub fn decode_frames<T: AsRef<[u8]>>(frames: &[T]) -> Result<Vec<u8>, ProtoError> {
    let mut reassembler = IsoTpReassembler::new();
    for frame in frames {
        if let ReassemblyState::Complete(payload) = reassembler.feed_frame(frame.as_ref())? {
            return Ok(payload);
        }
    }
    Err(ProtoError::IsoTp(
        "incomplete ISO-TP sequence: reached end of frames before completion".into(),
    ))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn single_frame_padded_and_unpadded() {
        let payload = vec![0x22, 0xF1, 0x90];

        let padded = encode_payload(&payload, IsoTpConfig::standard_padded()).unwrap();
        assert_eq!(padded.len(), 1);
        assert_eq!(padded[0], vec![0x03, 0x22, 0xF1, 0x90, 0xAA, 0xAA, 0xAA, 0xAA]);
        assert_eq!(decode_frames(&padded).unwrap(), payload);

        let unpadded = encode_payload(&payload, IsoTpConfig::psa_unpadded()).unwrap();
        assert_eq!(unpadded.len(), 1);
        assert_eq!(unpadded[0], vec![0x03, 0x22, 0xF1, 0x90]);
        assert_eq!(decode_frames(&unpadded).unwrap(), payload);
    }

    #[test]
    fn multi_frame_17_byte_vin_padded_and_unpadded() {
        // UDS 0x62 0xF1 0x90 + 17-byte PSA VIN = 20 bytes total
        let mut payload = vec![0x62, 0xF1, 0x90];
        payload.extend_from_slice(b"VF3LCYHZPJS123456");
        assert_eq!(payload.len(), 20);

        // Padded: FF (6 bytes) + CF1 (7 bytes) + CF2 (7 bytes) = 3 frames, all 8 bytes
        let padded = encode_payload(&payload, IsoTpConfig::standard_padded()).unwrap();
        assert_eq!(padded.len(), 3);
        assert!(padded.iter().all(|f| f.len() == 8));
        assert_eq!(padded[0][0], 0x10);
        assert_eq!(padded[0][1], 20);
        assert_eq!(padded[1][0], 0x21);
        assert_eq!(padded[2][0], 0x22);
        assert_eq!(decode_frames(&padded).unwrap(), payload);

        // Unpadded 17-byte raw VIN (no 3-byte header): FF(6) + CF1(7) + CF2(4 -> 5 bytes)
        let vin = b"VF3LCYHZPJS123456".to_vec();
        let unpadded = encode_payload(&vin, IsoTpConfig::psa_unpadded()).unwrap();
        assert_eq!(unpadded.len(), 3);
        assert_eq!(unpadded[0].len(), 8);
        assert_eq!(unpadded[1].len(), 8);
        assert_eq!(unpadded[2].len(), 5); // 1 PCI byte + 4 remaining VIN bytes
        assert_eq!(decode_frames(&unpadded).unwrap(), vin);
    }

    #[test]
    fn multi_frame_120_byte_dtc_dump_with_seq_wrap() {
        // 120 bytes -> FF (6) + 17 CFs (16 * 7 + 2 = 114), wraps sequence number past 0x0F -> 0x00!
        let payload: Vec<u8> = (0u8..120).collect();

        let padded = encode_payload(&payload, IsoTpConfig::standard_padded()).unwrap();
        assert_eq!(padded.len(), 18); // 1 FF + 17 CFs
        assert!(padded.iter().all(|f| f.len() == 8));
        // Frame 15 has seq 0x0F, frame 16 wraps to seq 0x00, frame 17 has seq 0x01
        assert_eq!(padded[15][0], 0x2F);
        assert_eq!(padded[16][0], 0x20);
        assert_eq!(padded[17][0], 0x21);
        assert_eq!(decode_frames(&padded).unwrap(), payload);

        let unpadded = encode_payload(&payload, IsoTpConfig::psa_unpadded()).unwrap();
        assert_eq!(unpadded.len(), 18);
        assert_eq!(unpadded.last().unwrap().len(), 3); // 1 PCI + 2 trailing bytes
        assert_eq!(decode_frames(&unpadded).unwrap(), payload);
    }

    #[test]
    fn flow_control_encode_decode() {
        let fc_padded = encode_flow_control(
            FlowStatus::ContinueToSend,
            0x00,
            0x0A,
            IsoTpConfig::standard_padded(),
        );
        assert_eq!(fc_padded, vec![0x30, 0x00, 0x0A, 0xAA, 0xAA, 0xAA, 0xAA, 0xAA]);
        assert_eq!(
            decode_frame(&fc_padded).unwrap(),
            IsoTpFrame::FlowControl {
                status: FlowStatus::ContinueToSend,
                block_size: 0x00,
                st_min: 0x0A,
            }
        );

        let fc_unpadded = encode_flow_control(
            FlowStatus::Wait,
            0x08,
            0x14,
            IsoTpConfig::psa_unpadded(),
        );
        assert_eq!(fc_unpadded, vec![0x31, 0x08, 0x14]);
        assert_eq!(
            decode_frame(&fc_unpadded).unwrap(),
            IsoTpFrame::FlowControl {
                status: FlowStatus::Wait,
                block_size: 0x08,
                st_min: 0x14,
            }
        );
    }

    #[test]
    fn reassembler_rejects_bad_sequence_and_orphan_cf() {
        let mut r = IsoTpReassembler::new();
        assert!(r.feed_frame(&[0x21, 0x01, 0x02]).is_err());

        let frames = encode_payload(&[1u8; 20], IsoTpConfig::psa_unpadded()).unwrap();
        assert!(matches!(
            r.feed_frame(&frames[0]).unwrap(),
            ReassemblyState::NeedFlowControl { total_len: 20 }
        ));
        // Feed CF2 instead of CF1
        assert!(r.feed_frame(&frames[2]).is_err());
    }
}
