//! Pure-Rust 3-phase USB bulk framing protocol for ACTIA Evolution XS / Lexia-3 VCIs.
//!
//! Decoded from `VCommUsb.dll` (`0x180003C58` -> `0x180003A74` -> `0x180003260`):
//! - Every command is wrapped in a 20-byte (`0x14`) [`ActiaHeader`] followed by up to
//!   [`MAX_PAYLOAD_SIZE`] (8012) payload bytes (total <= 8032 bytes).
//! - Each transaction executes a 3-phase synchronous exchange over USB bulk pipes:
//!   1. **Phase 1 (`0x40`, `'@'`)**: Fragment the `20 + payload_len` buffer into chunks of at most
//!      [`USB_CHUNK_SIZE`] (251 = `0xFB`) bytes and transmit them via bulk-OUT.
//!   2. **Phase 2 (`0x41`, `'A'`)**: Poll the VCI until it replies with opcode `0x42` (`'B'`)
//!      and status byte `[3] == 0x00` (response ready), or until timeout expires.
//!   3. **Phase 3 (`0x43`, `'C'`)**: Fetch and reassemble the multi-packet response containing
//!      a 20-byte [`ActiaHeader`] (with `RL_StatusFirm` at offset `0x0E`) plus payload.

use crate::traits::HalError;
use async_trait::async_trait;
use std::collections::VecDeque;
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant};

use super::{ACTIA_HEADER_SIZE, MAX_PAYLOAD_SIZE, USB_CHUNK_SIZE};

/// Phase 1 opcode: send chunked command (`'@'`).
pub const OPCODE_SEND: u8 = 0x40;
/// Phase 2 opcode: poll VCI status (`'A'`).
pub const OPCODE_POLL: u8 = 0x41;
/// Phase 2 reply opcode: VCI status response (`'B'`).
pub const OPCODE_POLL_REPLY: u8 = 0x42;
/// Phase 3 opcode: fetch response payload (`'C'`).
pub const OPCODE_FETCH: u8 = 0x43;
/// Phase 3 reply opcode: response payload chunk (`'D'`).
pub const OPCODE_FETCH_REPLY: u8 = 0x44;

/// Framing overhead per bulk packet:
/// `[opcode, dev_type, chunk_len + 1, seq_flags, ...chunk..., checksum]` -> 5 + 251 = 256 bytes max.
pub const BULK_FRAME_OVERHEAD: usize = 5;

/// ACTIA USB ACK / NAK bytes returned after Phase 1 chunks.
pub const BYTE_ACK: u8 = 0x06;
pub const BYTE_NAK: u8 = 0x15;

/// Compute the VCommUsb one's-complement checksum (`!sum(bytes) & 0xFF`).
pub fn actia_checksum(bytes: &[u8]) -> u8 {
    let sum = bytes.iter().fold(0u8, |acc, &b| acc.wrapping_add(b));
    !sum
}

/// Build a single VCommUsb wire packet:
/// `[opcode, dev_type, chunk_len + 1, seq_flags, ...data..., !sum]`.
pub fn encode_wire_packet(
    opcode: u8,
    dev_type: u8,
    seq_flags: u8,
    data: &[u8],
) -> Vec<u8> {
    let mut pkt = Vec::with_capacity(BULK_FRAME_OVERHEAD + data.len());
    pkt.push(opcode);
    pkt.push(dev_type);
    pkt.push((data.len() + 1) as u8);
    pkt.push(seq_flags);
    pkt.extend_from_slice(data);
    let cksum = actia_checksum(&pkt);
    pkt.push(cksum);
    pkt
}

/// Default poll interval during Phase 2 status polling.
pub const DEFAULT_POLL_INTERVAL: Duration = Duration::from_millis(2);

/// 20-byte (`0x14`) ACTIA application-layer header prepended to every VCI command and response.
///
/// Layout:
/// - `0x00`: `channel` / `ECU_Code` (`0x00` = `SUPER.PC` VCI system commands)
/// - `0x01`: `cmd_code` (e.g. `0xFF` = version, `0x01` = echo, `0x04` = load `.68K`)
/// - `0x02..0x04`: `payload_len` (`u16` little-endian, `0..=8012`)
/// - `0x04`: `flags` / subcommand
/// - `0x05..0x14`: reserved (zeroed on TX; on RX, byte `0x0E` = `firm_status` / `RL_StatusFirm`)
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ActiaHeader {
    /// Logical channel / ECU code (`0x00` = `SUPER.PC` system channel).
    pub channel: u8,
    /// Command opcode on the target channel.
    pub cmd_code: u8,
    /// Length of the following payload in bytes (`0..=8012`).
    pub payload_len: u16,
    /// Flags or subcommand byte (offset `0x04`).
    pub flags: u8,
    /// Firmware status byte (`RL_StatusFirm`, offset `0x0E` in RX header).
    pub firm_status: u8,
    /// Raw reserved bytes `0x05..0x14` (excluding `0x0E` which mirrors `firm_status`).
    pub reserved: [u8; 15],
}

impl Default for ActiaHeader {
    fn default() -> Self {
        Self {
            channel: 0,
            cmd_code: 0,
            payload_len: 0,
            flags: 0,
            firm_status: 0,
            reserved: [0u8; 15],
        }
    }
}

impl ActiaHeader {
    /// Create a new TX header with zeroed reserved bytes.
    pub fn new(channel: u8, cmd_code: u8, payload_len: u16, flags: u8) -> Self {
        Self {
            channel,
            cmd_code,
            payload_len,
            flags,
            firm_status: 0,
            reserved: [0u8; 15],
        }
    }

    /// Create a new RX header with an explicit `firm_status` (`RL_StatusFirm` at offset `0x0E`).
    pub fn new_response(
        channel: u8,
        cmd_code: u8,
        payload_len: u16,
        flags: u8,
        firm_status: u8,
    ) -> Self {
        let mut hdr = Self::new(channel, cmd_code, payload_len, flags);
        hdr.firm_status = firm_status;
        hdr.reserved[0x0E - 0x05] = firm_status;
        hdr
    }

    /// Serialize into the exact 20-byte wire representation.
    pub fn to_bytes(&self) -> [u8; ACTIA_HEADER_SIZE] {
        let mut buf = [0u8; ACTIA_HEADER_SIZE];
        buf[0x00] = self.channel;
        buf[0x01] = self.cmd_code;
        let len_le = self.payload_len.to_le_bytes();
        buf[0x02] = len_le[0];
        buf[0x03] = len_le[1];
        buf[0x04] = self.flags;
        buf[0x05..0x14].copy_from_slice(&self.reserved);
        // Ensure offset 0x0E always reflects firm_status.
        buf[0x0E] = self.firm_status;
        buf
    }

    /// Deserialize from a 20-byte (or longer) buffer.
    pub fn from_bytes(buf: &[u8]) -> Result<Self, HalError> {
        if buf.len() < ACTIA_HEADER_SIZE {
            return Err(HalError::Protocol(format!(
                "ACTIA header truncated: expected {} bytes, got {}",
                ACTIA_HEADER_SIZE,
                buf.len()
            )));
        }
        let payload_len = u16::from_le_bytes([buf[0x02], buf[0x03]]);
        if usize::from(payload_len) > MAX_PAYLOAD_SIZE {
            return Err(HalError::Protocol(format!(
                "ACTIA payload_len {} exceeds max {}",
                payload_len, MAX_PAYLOAD_SIZE
            )));
        }
        let mut reserved = [0u8; 15];
        reserved.copy_from_slice(&buf[0x05..0x14]);
        let firm_status = buf[0x0E];
        Ok(Self {
            channel: buf[0x00],
            cmd_code: buf[0x01],
            payload_len,
            flags: buf[0x04],
            firm_status,
            reserved,
        })
    }

    /// Encode this header together with `payload` into a single contiguous application frame.
    pub fn encode_frame(&self, payload: &[u8]) -> Result<Vec<u8>, HalError> {
        if payload.len() > MAX_PAYLOAD_SIZE {
            return Err(HalError::Protocol(format!(
                "ACTIA payload size {} exceeds max {} (error 0x39)",
                payload.len(),
                MAX_PAYLOAD_SIZE
            )));
        }
        let mut hdr = self.clone();
        hdr.payload_len = payload.len() as u16;
        let mut frame = Vec::with_capacity(ACTIA_HEADER_SIZE + payload.len());
        frame.extend_from_slice(&hdr.to_bytes());
        frame.extend_from_slice(payload);
        Ok(frame)
    }

    /// Decode a contiguous application frame into `(ActiaHeader, payload)`.
    ///
    /// On real ACTIA Evolution XS hardware, RX headers echo the TX payload length at
    /// `0x02..0x04` and write the RX payload length at `0x0C..0x0E`, while Phase 3 USB
    /// framing already delimits the exact reassembled frame length.
    pub fn decode_frame(buf: &[u8]) -> Result<(Self, Vec<u8>), HalError> {
        let mut hdr = Self::from_bytes(buf)?;
        let avail = buf.len() - ACTIA_HEADER_SIZE;
        let rx_len_0c = usize::from(u16::from_le_bytes([buf[0x0C], buf[0x0D]]));
        let payload_len = if rx_len_0c > 0 && rx_len_0c <= avail {
            rx_len_0c
        } else {
            avail
        };
        hdr.payload_len = payload_len as u16;
        Ok((hdr, buf[ACTIA_HEADER_SIZE..ACTIA_HEADER_SIZE + payload_len].to_vec()))
    }
}

/// Abstract asynchronous USB bulk pipe transport.
///
/// Implemented by `NusbBulkTransport` (Linux/Windows/macOS/Android FD via `nusb`) and by
/// [`MockActiaTransport`] for deterministic unit tests.
#[async_trait]
pub trait ActiaBulkTransport: Send + Sync {
    /// Transmit a single USB bulk-OUT packet.
    async fn bulk_out(&mut self, data: &[u8], timeout: Duration) -> Result<usize, HalError>;

    /// Receive a single USB bulk-IN packet (up to `max_len` bytes).
    async fn bulk_in(&mut self, max_len: usize, timeout: Duration) -> Result<Vec<u8>, HalError>;

    /// Internal ACTIA device type ID (`0x05` = PSA XS, `0x09` = XS Evolution).
    fn device_type(&self) -> u8 {
        0x09
    }

    /// Optional poll interval override (defaults to [`DEFAULT_POLL_INTERVAL`]).
    fn poll_interval(&self) -> Duration {
        DEFAULT_POLL_INTERVAL
    }
}

/// Split an application frame (`20 + payload_len` bytes) into Phase 1 (`0x40`, `'@'`) USB bulk
/// packets of at most [`USB_CHUNK_SIZE`] (251) payload bytes each, matching `VCommUsb_UMDF.dll`.
pub fn encode_send_chunks(dev_type: u8, app_frame: &[u8]) -> Vec<Vec<u8>> {
    if app_frame.is_empty() {
        return vec![encode_wire_packet(OPCODE_SEND, dev_type, 0xC0, &[])];
    }
    let total_chunks = app_frame.len().div_ceil(USB_CHUNK_SIZE);
    let mut packets = Vec::with_capacity(total_chunks);
    for (idx, chunk) in app_frame.chunks(USB_CHUNK_SIZE).enumerate() {
        let mut flags: u8 = (idx as u8) & 0x3F;
        if idx == 0 {
            flags |= 0x80; // first chunk
        }
        if idx + 1 == total_chunks {
            flags |= 0x40; // last chunk
        }
        packets.push(encode_wire_packet(OPCODE_SEND, dev_type, flags, chunk));
    }
    packets
}

/// Execute a full 3-phase ACTIA USB bulk transaction (`@` -> `A`/`B` -> `C`).
pub async fn transceive_frame<T: ActiaBulkTransport>(
    transport: &mut T,
    header: &ActiaHeader,
    payload: &[u8],
    timeout: Duration,
) -> Result<(ActiaHeader, Vec<u8>), HalError> {
    let app_frame = header.encode_frame(payload)?;
    let dev_type = transport.device_type();
    let deadline = Instant::now() + timeout;

    let remaining = || -> Result<Duration, HalError> {
        let now = Instant::now();
        if now >= deadline {
            Err(HalError::Timeout(timeout))
        } else {
            Ok(deadline - now)
        }
    };

    // Phase 1: 0x40 ('@') chunked send in <= 251-byte chunks, reading ACK after each chunk.
    // Matches VCommUsb_UMDF.dll (0x18000348b..0x1800034c5): retry up to 3 times on 0x15 NAK.
    let chunks = encode_send_chunks(dev_type, &app_frame);
    for pkt in &chunks {
        let mut retries = 0u8;
        loop {
            let rem = remaining()?;
            let written = transport.bulk_out(pkt, rem).await?;
            if written != pkt.len() {
                return Err(HalError::Protocol(format!(
                    "short USB bulk-OUT write: wrote {} of {} bytes",
                    written,
                    pkt.len()
                )));
            }
            let rem = remaining()?;
            let ack = transport.bulk_in(64, rem).await?;
            if ack.first().copied() == Some(BYTE_NAK) {
                retries += 1;
                if retries <= 3 {
                    continue;
                }
                return Err(HalError::Protocol(format!(
                    "ACTIA VCI rejected Phase 1 chunk after {} retries (NAK): {:02X?}",
                    retries, ack
                )));
            }
            if ack.is_empty() {
                return Err(HalError::Protocol(
                    "ACTIA VCI returned empty Phase 1 ACK".into(),
                ));
            }
            break;
        }
    }

    // Phase 2: 0x41 ('A') poll until 0x42 ('B') with status byte [3] == 0x00.
    let poll_req = encode_wire_packet(OPCODE_POLL, dev_type, 0xC0, &[]);
    let poll_interval = transport.poll_interval();
    loop {
        let rem = remaining()?;
        transport.bulk_out(&poll_req, rem).await?;
        let rem = remaining()?;
        let reply = transport.bulk_in(64, rem).await?;
        if reply.len() < 4 || (reply[0] != OPCODE_POLL_REPLY && reply[0] != BYTE_ACK) {
            return Err(HalError::Protocol(format!(
                "unexpected Phase 2 poll reply: {:02X?}",
                reply
            )));
        }
        // Poll reply format: [0x42, dev_type, len, status, ...] or [0x06, 0x42, ...]
        let status_byte = if reply[0] == OPCODE_POLL_REPLY {
            reply[3]
        } else if reply.len() >= 5 && reply[1] == OPCODE_POLL_REPLY {
            reply[4]
        } else {
            0x00
        };
        if status_byte == 0x00 {
            break;
        }
        if !poll_interval.is_zero() {
            let sleep_for = poll_interval.min(remaining()?);
            tokio::time::sleep(sleep_for).await;
        }
    }

    // Phase 3: 0x43 ('C') fetch and reassemble response chunks.
    let max_total = ACTIA_HEADER_SIZE + MAX_PAYLOAD_SIZE;
    let mut assembled = Vec::new();
    let mut seq: u8 = 0;
    loop {
        let rem = remaining()?;
        let fetch_req = encode_wire_packet(OPCODE_FETCH, dev_type, 0xC0 | (seq & 0x3F), &[]);
        transport.bulk_out(&fetch_req, rem).await?;
        let rem = remaining()?;
        let pkt = transport
            .bulk_in(BULK_FRAME_OVERHEAD + USB_CHUNK_SIZE + 8, rem)
            .await?;
        if pkt.len() < BULK_FRAME_OVERHEAD {
            return Err(HalError::Protocol(format!(
                "truncated Phase 3 fetch reply: {:02X?}",
                pkt
            )));
        }
        let body = if pkt[0] == BYTE_ACK && pkt.len() >= BULK_FRAME_OVERHEAD + 1 {
            &pkt[1..]
        } else {
            &pkt[..]
        };
        if body[0] != OPCODE_FETCH_REPLY && body[0] != OPCODE_FETCH && body[0] != OPCODE_POLL_REPLY {
            return Err(HalError::Protocol(format!(
                "unexpected Phase 3 fetch reply: {:02X?}",
                pkt
            )));
        }
        let len_plus_one = usize::from(body[2]);
        let chunk_len = len_plus_one.saturating_sub(1);
        let seq_flags = body[3];
        let is_last = (seq_flags & 0x40) != 0;
        if chunk_len > USB_CHUNK_SIZE || body.len() < 4 + chunk_len {
            return Err(HalError::Protocol(format!(
                "invalid Phase 3 chunk length {} in {}-byte packet: {:02X?}",
                chunk_len,
                body.len(),
                pkt
            )));
        }
        if assembled.len() + chunk_len > max_total {
            return Err(HalError::Protocol(format!(
                "ACTIA response exceeded max size {} bytes",
                max_total
            )));
        }
        assembled.extend_from_slice(&body[4..4 + chunk_len]);
        if is_last {
            break;
        }
        seq = seq.wrapping_add(1);
    }

    ActiaHeader::decode_frame(&assembled)
}

/// Callback type for [`MockActiaTransport`] to synthesize a VCI response for a decoded command.
pub type MockCommandHandler =
    Arc<dyn Fn(&ActiaHeader, &[u8]) -> (ActiaHeader, Vec<u8>) + Send + Sync>;

/// Recorded transaction metadata inside [`MockActiaTransport`] for unit test assertions.
#[derive(Debug, Clone)]
pub struct MockTransactionLog {
    /// Number of Phase 1 (`0x40`) chunks received for the transaction.
    pub tx_chunk_count: usize,
    /// Individual Phase 1 chunk payload sizes.
    pub tx_chunk_sizes: Vec<usize>,
    /// Number of Phase 2 (`0x41`) polls received before returning ready.
    pub poll_count: usize,
    /// Number of Phase 3 (`0x43`) fetch packets sent back to host.
    pub rx_chunk_count: usize,
    /// Decoded request header.
    pub request_header: ActiaHeader,
    /// Decoded request payload.
    pub request_payload: Vec<u8>,
}

/// In-memory mock implementation of [`ActiaBulkTransport`] speaking the exact 3-phase
/// `@` / `A` / `B` / `C` ACTIA USB wire protocol.
pub struct MockActiaTransport {
    dev_type: u8,
    busy_polls_before_ready: usize,
    handler: MockCommandHandler,
    // Internal state machine for the active transaction:
    rx_assembly: Vec<u8>,
    cur_tx_chunks: Vec<usize>,
    cur_poll_count: usize,
    remaining_busy_polls: usize,
    pending_rx_chunks: VecDeque<Vec<u8>>,
    next_bulk_in: VecDeque<Vec<u8>>,
    last_req: Option<(ActiaHeader, Vec<u8>)>,
    cur_rx_chunk_count: usize,
    logs: Arc<Mutex<Vec<MockTransactionLog>>>,
}

impl MockActiaTransport {
    /// Create a mock transport with a custom command handler.
    pub fn new<F>(handler: F) -> Self
    where
        F: Fn(&ActiaHeader, &[u8]) -> (ActiaHeader, Vec<u8>) + Send + Sync + 'static,
    {
        Self {
            dev_type: 0x09,
            busy_polls_before_ready: 0,
            handler: Arc::new(handler),
            rx_assembly: Vec::new(),
            cur_tx_chunks: Vec::new(),
            cur_poll_count: 0,
            remaining_busy_polls: 0,
            pending_rx_chunks: VecDeque::new(),
            next_bulk_in: VecDeque::new(),
            last_req: None,
            cur_rx_chunk_count: 0,
            logs: Arc::new(Mutex::new(Vec::new())),
        }
    }

    /// Configure how many Phase 2 `0x41` polls return busy (`status = 0x01`) before ready (`0x00`).
    pub fn with_busy_polls(mut self, count: usize) -> Self {
        self.busy_polls_before_ready = count;
        self
    }

    /// Override the simulated ACTIA device type ID.
    pub fn with_device_type(mut self, dev_type: u8) -> Self {
        self.dev_type = dev_type;
        self
    }

    /// Return a snapshot of all completed transactions observed by the mock.
    pub fn transaction_logs(&self) -> Vec<MockTransactionLog> {
        self.logs.lock().unwrap().clone()
    }
}

#[async_trait]
impl ActiaBulkTransport for MockActiaTransport {
    async fn bulk_out(&mut self, data: &[u8], _timeout: Duration) -> Result<usize, HalError> {
        if data.is_empty() {
            return Err(HalError::Protocol("empty bulk_out packet".into()));
        }
        match data[0] {
            OPCODE_SEND => {
                if data.len() < BULK_FRAME_OVERHEAD {
                    return Err(HalError::Protocol("truncated Phase 1 packet".into()));
                }
                let chunk_len = usize::from(data[2]).saturating_sub(1);
                let seq_flags = data[3];
                let is_last = (seq_flags & 0x40) != 0;
                if chunk_len > USB_CHUNK_SIZE || data.len() != BULK_FRAME_OVERHEAD + chunk_len {
                    return Err(HalError::Protocol(format!(
                        "invalid Phase 1 chunk length {} (packet len {})",
                        chunk_len,
                        data.len()
                    )));
                }
                self.cur_tx_chunks.push(chunk_len);
                self.rx_assembly.extend_from_slice(&data[4..4 + chunk_len]);
                self.next_bulk_in
                    .push_back(vec![BYTE_ACK, OPCODE_SEND, self.dev_type, 0x00]);

                if is_last {
                    // Complete command received; decode and prepare response.
                    let (req_hdr, req_payload) = ActiaHeader::decode_frame(&self.rx_assembly)?;
                    self.rx_assembly.clear();
                    let (resp_hdr, resp_payload) = (self.handler)(&req_hdr, &req_payload);
                    let resp_frame = resp_hdr.encode_frame(&resp_payload)?;

                    // Fragment response frame into <= 251-byte Phase 3 chunks.
                    self.pending_rx_chunks.clear();
                    let total = resp_frame.len().div_ceil(USB_CHUNK_SIZE).max(1);
                    for (idx, chunk) in resp_frame.chunks(USB_CHUNK_SIZE).enumerate() {
                        let mut flags = (idx as u8) & 0x3F;
                        if idx == 0 {
                            flags |= 0x80;
                        }
                        if idx + 1 == total {
                            flags |= 0x40;
                        }
                        self.pending_rx_chunks.push_back(encode_wire_packet(
                            OPCODE_FETCH,
                            self.dev_type,
                            flags,
                            chunk,
                        ));
                    }
                    self.cur_rx_chunk_count = self.pending_rx_chunks.len();
                    self.remaining_busy_polls = self.busy_polls_before_ready;
                    self.cur_poll_count = 0;
                    self.last_req = Some((req_hdr, req_payload));
                }
            }
            OPCODE_POLL => {
                self.cur_poll_count += 1;
                let status = if self.remaining_busy_polls > 0 {
                    self.remaining_busy_polls -= 1;
                    0x01 // busy
                } else {
                    0x00 // ready
                };
                self.next_bulk_in.push_back(encode_wire_packet(
                    OPCODE_POLL_REPLY,
                    self.dev_type,
                    status,
                    &[],
                ));
            }
            OPCODE_FETCH => {
                if let Some(pkt) = self.pending_rx_chunks.pop_front() {
                    let is_last = (pkt[3] & 0x40) != 0;
                    self.next_bulk_in.push_back(pkt);
                    if is_last {
                        if let Some((request_header, request_payload)) = self.last_req.take() {
                            self.logs.lock().unwrap().push(MockTransactionLog {
                                tx_chunk_count: self.cur_tx_chunks.len(),
                                tx_chunk_sizes: std::mem::take(&mut self.cur_tx_chunks),
                                poll_count: self.cur_poll_count,
                                rx_chunk_count: self.cur_rx_chunk_count,
                                request_header,
                                request_payload,
                            });
                        }
                    }
                } else {
                    return Err(HalError::Protocol(
                        "Phase 3 fetch with no response queued".into(),
                    ));
                }
            }
            other => {
                return Err(HalError::Protocol(format!(
                    "unknown ACTIA framing opcode 0x{:02X}",
                    other
                )));
            }
        }
        Ok(data.len())
    }

    async fn bulk_in(&mut self, max_len: usize, _timeout: Duration) -> Result<Vec<u8>, HalError> {
        let mut pkt = self
            .next_bulk_in
            .pop_front()
            .ok_or_else(|| HalError::Protocol("bulk_in called with no queued reply".into()))?;
        if pkt.len() > max_len {
            pkt.truncate(max_len);
        }
        Ok(pkt)
    }

    fn device_type(&self) -> u8 {
        self.dev_type
    }

    fn poll_interval(&self) -> Duration {
        Duration::ZERO
    }
}
