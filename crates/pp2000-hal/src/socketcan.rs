use crate::traits::{AdapterCapabilities, BusConfig, DiagnosticChannel, HalError};
use async_trait::async_trait;
use std::time::Duration;

/// List available Linux SocketCAN network interfaces by inspecting `/sys/class/net/*/type`
/// for `ARPHRD_CAN` (`280`). Returns an empty `Vec` on non-Linux platforms.
pub fn list_socketcan_interfaces() -> Vec<String> {
    #[cfg(target_os = "linux")]
    {
        let mut ifaces = Vec::new();
        if let Ok(entries) = std::fs::read_dir("/sys/class/net") {
            for entry in entries.flatten() {
                let path = entry.path().join("type");
                if let Ok(contents) = std::fs::read_to_string(&path) {
                    if contents.trim() == "280" {
                        if let Some(name) = entry.file_name().to_str() {
                            ifaces.push(name.to_string());
                        }
                    }
                }
            }
        }
        ifaces.sort();
        ifaces
    }
    #[cfg(not(target_os = "linux"))]
    {
        Vec::new()
    }
}

/// ISO-TP padding byte used when `pad_frames` is enabled.
const ISOTP_PAD_BYTE: u8 = 0x55;

/// Build a single-frame ISO-TP CAN payload (for `payload.len() <= 7`).
pub(crate) fn encode_single_frame(payload: &[u8], pad_frames: bool) -> Result<([u8; 8], u8), HalError> {
    if payload.len() > 7 {
        return Err(HalError::Protocol(format!(
            "single frame payload too large: {} bytes",
            payload.len()
        )));
    }
    let mut data = [if pad_frames { ISOTP_PAD_BYTE } else { 0x00 }; 8];
    data[0] = payload.len() as u8;
    data[1..1 + payload.len()].copy_from_slice(payload);
    let dlc = if pad_frames {
        8
    } else {
        (1 + payload.len()) as u8
    };
    Ok((data, dlc))
}

/// Build an ISO-TP First Frame (for `payload.len() > 7 && payload.len() <= 4095`).
pub(crate) fn encode_first_frame(payload: &[u8]) -> Result<([u8; 8], u8), HalError> {
    let len = payload.len();
    if len <= 7 || len > 4095 {
        return Err(HalError::Protocol(format!(
            "invalid multi-frame ISO-TP length: {len}"
        )));
    }
    let mut data = [0u8; 8];
    data[0] = 0x10 | ((len >> 8) as u8 & 0x0F);
    data[1] = (len & 0xFF) as u8;
    data[2..8].copy_from_slice(&payload[..6]);
    Ok((data, 8))
}

/// Build an ISO-TP Consecutive Frame for the given sequence number (`0..=15`) and chunk (`1..=7` bytes).
pub(crate) fn encode_consecutive_frame(
    sn: u8,
    chunk: &[u8],
    pad_frames: bool,
) -> Result<([u8; 8], u8), HalError> {
    if chunk.is_empty() || chunk.len() > 7 {
        return Err(HalError::Protocol(format!(
            "invalid consecutive frame chunk size: {}",
            chunk.len()
        )));
    }
    let mut data = [if pad_frames { ISOTP_PAD_BYTE } else { 0x00 }; 8];
    data[0] = 0x20 | (sn & 0x0F);
    data[1..1 + chunk.len()].copy_from_slice(chunk);
    let dlc = if pad_frames {
        8
    } else {
        (1 + chunk.len()) as u8
    };
    Ok((data, dlc))
}

/// Build an ISO-TP Flow Control (CTS, BS=0, STmin=0) frame.
pub(crate) fn encode_flow_control_cts(pad_frames: bool) -> ([u8; 8], u8) {
    let mut data = [if pad_frames { ISOTP_PAD_BYTE } else { 0x00 }; 8];
    data[0] = 0x30; // CTS
    data[1] = 0x00; // Block size = 0 (unlimited)
    data[2] = 0x00; // STmin = 0ms
    let dlc = if pad_frames { 8 } else { 3 };
    (data, dlc)
}

/// Decode ISO-TP STmin byte into a `Duration`.
pub(crate) fn decode_stmin(stmin: u8) -> Duration {
    match stmin {
        0x00..=0x7F => Duration::from_millis(stmin as u64),
        0xF1..=0xF9 => Duration::from_micros(((stmin - 0xF0) as u64) * 100),
        _ => Duration::from_millis(127),
    }
}

#[cfg(target_os = "linux")]
mod linux_impl {
    use super::*;
    use std::ffi::CString;
    use std::os::unix::io::RawFd;
    use std::sync::Arc;
    use std::time::Instant;

    const CAN_EFF_FLAG: u32 = 0x8000_0000;
    const CAN_SFF_MASK: u32 = 0x0000_07FF;
    const CAN_EFF_MASK: u32 = 0x1FFF_FFFF;
    const SOL_CAN_RAW: libc::c_int = 101;
    const CAN_RAW_FILTER: libc::c_int = 1;

    #[repr(C)]
    #[derive(Clone, Copy)]
    struct RawCanFrame {
        can_id: u32,
        can_dlc: u8,
        _pad: u8,
        _res0: u8,
        _res1: u8,
        data: [u8; 8],
    }

    #[repr(C)]
    #[derive(Clone, Copy)]
    struct RawCanFilter {
        can_id: u32,
        can_mask: u32,
    }

    struct OwnedCanSocket {
        fd: RawFd,
    }

    impl Drop for OwnedCanSocket {
        fn drop(&mut self) {
            unsafe {
                libc::close(self.fd);
            }
        }
    }

    #[derive(Clone, Copy)]
    struct ActiveCanConfig {
        tx_id: u32,
        extended_id: bool,
        pad_frames: bool,
    }

    /// Linux SocketCAN diagnostic channel with built-in ISO 15765-2 (ISO-TP) framing
    /// supporting both standard padded frames and PSA unpadded variable-DLC frames.
    pub struct SocketCanChannel {
        socket: Arc<OwnedCanSocket>,
        caps: AdapterCapabilities,
        active: Option<ActiveCanConfig>,
    }

    impl SocketCanChannel {
        /// Open a raw SocketCAN interface (e.g., `"can0"`, `"vcan0"`).
        pub fn open(interface: &str) -> Result<Self, HalError> {
            let c_iface = CString::new(interface).map_err(|_| {
                HalError::Adapter(format!("invalid SocketCAN interface name: {interface}"))
            })?;

            let fd = unsafe { libc::socket(libc::AF_CAN, libc::SOCK_RAW, libc::CAN_RAW) };
            if fd < 0 {
                return Err(HalError::Io(std::io::Error::last_os_error()));
            }
            let socket = OwnedCanSocket { fd };

            let ifindex = unsafe { libc::if_nametoindex(c_iface.as_ptr()) };
            if ifindex == 0 {
                return Err(HalError::Io(std::io::Error::last_os_error()));
            }

            let mut addr: libc::sockaddr_can = unsafe { std::mem::zeroed() };
            addr.can_family = libc::AF_CAN as libc::sa_family_t;
            addr.can_ifindex = ifindex as libc::c_int;

            let ret = unsafe {
                libc::bind(
                    socket.fd,
                    (&addr as *const libc::sockaddr_can).cast::<libc::sockaddr>(),
                    std::mem::size_of::<libc::sockaddr_can>() as libc::socklen_t,
                )
            };
            if ret < 0 {
                return Err(HalError::Io(std::io::Error::last_os_error()));
            }

            Ok(Self {
                socket: Arc::new(socket),
                caps: AdapterCapabilities {
                    name: format!("SocketCAN ({interface})"),
                    firmware_version: "Linux CAN_RAW".to_string(),
                    supports_hs_can: true,
                    supports_ls_can_pins_3_8: true,
                    supports_kline_pin7: false,
                    supports_kline_mux: false,
                    supports_psa2: false,
                    supports_doip: false,
                    supports_stn_extensions: false,
                    max_isotp_payload: 4095,
                },
                active: None,
            })
        }

        fn apply_filter(&self, rx_id: u32, extended_id: bool) -> Result<(), HalError> {
            let filter = if extended_id {
                RawCanFilter {
                    can_id: (rx_id & CAN_EFF_MASK) | CAN_EFF_FLAG,
                    can_mask: CAN_EFF_MASK | CAN_EFF_FLAG,
                }
            } else {
                RawCanFilter {
                    can_id: rx_id & CAN_SFF_MASK,
                    can_mask: CAN_SFF_MASK | CAN_EFF_FLAG,
                }
            };

            let ret = unsafe {
                libc::setsockopt(
                    self.socket.fd,
                    SOL_CAN_RAW,
                    CAN_RAW_FILTER,
                    (&filter as *const RawCanFilter).cast::<libc::c_void>(),
                    std::mem::size_of::<RawCanFilter>() as libc::socklen_t,
                )
            };
            if ret < 0 {
                return Err(HalError::Io(std::io::Error::last_os_error()));
            }
            Ok(())
        }
    }

    fn write_can_frame(fd: RawFd, can_id: u32, extended: bool, data: [u8; 8], dlc: u8) -> Result<(), HalError> {
        let frame = RawCanFrame {
            can_id: if extended {
                (can_id & CAN_EFF_MASK) | CAN_EFF_FLAG
            } else {
                can_id & CAN_SFF_MASK
            },
            can_dlc: dlc,
            _pad: 0,
            _res0: 0,
            _res1: 0,
            data,
        };
        let n = unsafe {
            libc::write(
                fd,
                (&frame as *const RawCanFrame).cast::<libc::c_void>(),
                std::mem::size_of::<RawCanFrame>(),
            )
        };
        if n < 0 {
            return Err(HalError::Io(std::io::Error::last_os_error()));
        }
        if (n as usize) != std::mem::size_of::<RawCanFrame>() {
            return Err(HalError::Protocol("short write on CAN socket".to_string()));
        }
        Ok(())
    }

    fn read_can_frame(fd: RawFd, deadline: Instant, orig_timeout: Duration) -> Result<RawCanFrame, HalError> {
        let remaining = deadline
            .checked_duration_since(Instant::now())
            .unwrap_or(Duration::ZERO);
        if remaining.is_zero() {
            return Err(HalError::Timeout(orig_timeout));
        }

        let mut pfd = libc::pollfd {
            fd,
            events: libc::POLLIN,
            revents: 0,
        };
        let timeout_ms = remaining.as_millis().min(i32::MAX as u128) as libc::c_int;
        let poll_ret = unsafe { libc::poll(&mut pfd, 1, timeout_ms) };
        if poll_ret < 0 {
            return Err(HalError::Io(std::io::Error::last_os_error()));
        }
        if poll_ret == 0 {
            return Err(HalError::Timeout(orig_timeout));
        }

        let mut frame: RawCanFrame = unsafe { std::mem::zeroed() };
        let n = unsafe {
            libc::read(
                fd,
                (&mut frame as *mut RawCanFrame).cast::<libc::c_void>(),
                std::mem::size_of::<RawCanFrame>(),
            )
        };
        if n < 0 {
            return Err(HalError::Io(std::io::Error::last_os_error()));
        }
        if (n as usize) != std::mem::size_of::<RawCanFrame>() {
            return Err(HalError::Protocol("short read on CAN socket".to_string()));
        }
        Ok(frame)
    }

    fn isotp_transceive_blocking(
        fd: RawFd,
        cfg: ActiveCanConfig,
        request: &[u8],
        timeout: Duration,
    ) -> Result<Vec<u8>, HalError> {
        let deadline = Instant::now() + timeout;
        let req_sid = *request
            .first()
            .ok_or_else(|| HalError::Protocol("empty diagnostic request".to_string()))?;

        // --- TX ---
        if request.len() <= 7 {
            let (data, dlc) = encode_single_frame(request, cfg.pad_frames)?;
            write_can_frame(fd, cfg.tx_id, cfg.extended_id, data, dlc)?;
        } else {
            let (ff_data, ff_dlc) = encode_first_frame(request)?;
            write_can_frame(fd, cfg.tx_id, cfg.extended_id, ff_data, ff_dlc)?;

            let mut offset = 6usize;
            let mut sn = 1u8;

            while offset < request.len() {
                // Wait for Flow Control (FC)
                let (bs, stmin) = loop {
                    let frame = read_can_frame(fd, deadline, timeout)?;
                    if frame.can_dlc < 3 {
                        continue;
                    }
                    let pci = frame.data[0] & 0xF0;
                    if pci != 0x30 {
                        continue;
                    }
                    let fs = frame.data[0] & 0x0F;
                    match fs {
                        0 => break (frame.data[1], decode_stmin(frame.data[2])),
                        1 => continue, // WT (Wait)
                        2 => return Err(HalError::Protocol("ISO-TP receiver overflow".to_string())),
                        other => {
                            return Err(HalError::Protocol(format!(
                                "invalid ISO-TP flow status: {other}"
                            )));
                        }
                    }
                };

                let mut sent_in_block = 0u8;
                while offset < request.len() {
                    let end = (offset + 7).min(request.len());
                    let chunk = &request[offset..end];
                    let (cf_data, cf_dlc) = encode_consecutive_frame(sn, chunk, cfg.pad_frames)?;
                    write_can_frame(fd, cfg.tx_id, cfg.extended_id, cf_data, cf_dlc)?;

                    offset = end;
                    sn = (sn + 1) & 0x0F;
                    sent_in_block = sent_in_block.wrapping_add(1);

                    if offset < request.len() && !stmin.is_zero() {
                        std::thread::sleep(stmin);
                    }
                    if bs != 0 && sent_in_block >= bs {
                        break;
                    }
                }
            }
        }

        // --- RX ---
        loop {
            let frame = read_can_frame(fd, deadline, timeout)?;
            if frame.can_dlc == 0 {
                continue;
            }

            let pci_type = frame.data[0] & 0xF0;
            let payload = match pci_type {
                0x00 => {
                    // Single Frame
                    let len = (frame.data[0] & 0x0F) as usize;
                    if len == 0 || len > 7 || (1 + len) > frame.can_dlc as usize {
                        return Err(HalError::Protocol(format!(
                            "invalid ISO-TP single frame length {len} (dlc {})",
                            frame.can_dlc
                        )));
                    }
                    frame.data[1..1 + len].to_vec()
                }
                0x10 => {
                    // First Frame
                    if frame.can_dlc < 8 {
                        return Err(HalError::Protocol(
                            "ISO-TP first frame shorter than 8 bytes".to_string(),
                        ));
                    }
                    let total_len =
                        (((frame.data[0] & 0x0F) as usize) << 8) | (frame.data[1] as usize);
                    if total_len < 8 {
                        return Err(HalError::Protocol(format!(
                            "invalid ISO-TP first frame length: {total_len}"
                        )));
                    }

                    let mut buf = Vec::with_capacity(total_len);
                    buf.extend_from_slice(&frame.data[2..8]);

                    // Send Flow Control CTS
                    let (fc_data, fc_dlc) = encode_flow_control_cts(cfg.pad_frames);
                    write_can_frame(fd, cfg.tx_id, cfg.extended_id, fc_data, fc_dlc)?;

                    let mut expected_sn = 1u8;
                    while buf.len() < total_len {
                        let cf = read_can_frame(fd, deadline, timeout)?;
                        if cf.can_dlc < 2 || (cf.data[0] & 0xF0) != 0x20 {
                            continue;
                        }
                        let sn = cf.data[0] & 0x0F;
                        if sn != expected_sn {
                            return Err(HalError::Protocol(format!(
                                "ISO-TP sequence error: expected {expected_sn}, got {sn}"
                            )));
                        }
                        let remaining_bytes = total_len - buf.len();
                        let avail = (cf.can_dlc as usize).saturating_sub(1);
                        let take = remaining_bytes.min(avail).min(7);
                        buf.extend_from_slice(&cf.data[1..1 + take]);
                        expected_sn = (expected_sn + 1) & 0x0F;
                    }
                    buf
                }
                _ => continue,
            };

            // Handle NRC 0x78 (ResponsePending): keep waiting for the final response
            if payload.len() == 3 && payload[0] == 0x7F && payload[1] == req_sid && payload[2] == 0x78
            {
                continue;
            }

            return Ok(payload);
        }
    }

    #[async_trait]
    impl DiagnosticChannel for SocketCanChannel {
        fn capabilities(&self) -> &AdapterCapabilities {
            &self.caps
        }

        async fn open_bus(&mut self, cfg: BusConfig) -> Result<(), HalError> {
            match cfg {
                BusConfig::CanIsoTp {
                    tx_id,
                    rx_id,
                    extended_id,
                    pad_frames,
                    ..
                } => {
                    self.apply_filter(rx_id, extended_id)?;
                    self.active = Some(ActiveCanConfig {
                        tx_id,
                        extended_id,
                        pad_frames,
                    });
                    Ok(())
                }
                other => Err(HalError::Unsupported(format!(
                    "SocketCAN only supports CanIsoTp bus config, got {other:?}"
                ))),
            }
        }

        async fn transceive(&mut self, request: &[u8], timeout: Duration) -> Result<Vec<u8>, HalError> {
            let cfg = self.active.ok_or_else(|| {
                HalError::Adapter("cannot transceive before open_bus is called".to_string())
            })?;
            let sock = Arc::clone(&self.socket);
            let req = request.to_vec();

            tokio::task::spawn_blocking(move || {
                isotp_transceive_blocking(sock.fd, cfg, &req, timeout)
            })
            .await
            .map_err(|e| HalError::Adapter(format!("SocketCAN worker task failed: {e}")))?
        }

        async fn read_battery_voltage(&mut self) -> Result<Option<f32>, HalError> {
            Ok(None)
        }

        async fn close_bus(&mut self) -> Result<(), HalError> {
            self.active = None;
            Ok(())
        }
    }
}

#[cfg(target_os = "linux")]
pub use linux_impl::SocketCanChannel;

#[cfg(not(target_os = "linux"))]
pub struct SocketCanChannel {
    caps: AdapterCapabilities,
}

#[cfg(not(target_os = "linux"))]
impl SocketCanChannel {
    pub fn open(_interface: &str) -> Result<Self, HalError> {
        Err(HalError::Unsupported(
            "SocketCAN is only supported on Linux".to_string(),
        ))
    }
}

#[cfg(not(target_os = "linux"))]
#[async_trait]
impl DiagnosticChannel for SocketCanChannel {
    fn capabilities(&self) -> &AdapterCapabilities {
        &self.caps
    }

    async fn open_bus(&mut self, _cfg: BusConfig) -> Result<(), HalError> {
        Err(HalError::Unsupported(
            "SocketCAN is only supported on Linux".to_string(),
        ))
    }

    async fn transceive(&mut self, _request: &[u8], _timeout: Duration) -> Result<Vec<u8>, HalError> {
        Err(HalError::Unsupported(
            "SocketCAN is only supported on Linux".to_string(),
        ))
    }

    async fn read_battery_voltage(&mut self) -> Result<Option<f32>, HalError> {
        Ok(None)
    }

    async fn close_bus(&mut self) -> Result<(), HalError> {
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn isotp_single_frame_padded_and_unpadded() {
        let (padded, dlc_p) = encode_single_frame(&[0x10, 0xC0], true).unwrap();
        assert_eq!(dlc_p, 8);
        assert_eq!(padded, [0x02, 0x10, 0xC0, 0x55, 0x55, 0x55, 0x55, 0x55]);

        let (unpadded, dlc_u) = encode_single_frame(&[0x10, 0xC0], false).unwrap();
        assert_eq!(dlc_u, 3);
        assert_eq!(&unpadded[..3], &[0x02, 0x10, 0xC0]);
    }

    #[test]
    fn isotp_first_and_consecutive_frames() {
        let payload = b"0123456789ABCDEF"; // 16 bytes
        let (ff, ff_dlc) = encode_first_frame(payload).unwrap();
        assert_eq!(ff_dlc, 8);
        assert_eq!(ff[0], 0x10);
        assert_eq!(ff[1], 16);
        assert_eq!(&ff[2..8], b"012345");

        let (cf1, cf1_dlc) = encode_consecutive_frame(1, &payload[6..13], false).unwrap();
        assert_eq!(cf1_dlc, 8);
        assert_eq!(cf1[0], 0x21);
        assert_eq!(&cf1[1..8], b"6789ABC");

        let (cf2, cf2_dlc) = encode_consecutive_frame(2, &payload[13..16], false).unwrap();
        assert_eq!(cf2_dlc, 4);
        assert_eq!(cf2[0], 0x22);
        assert_eq!(&cf2[1..4], b"DEF");
    }

    #[test]
    fn isotp_flow_control_and_stmin() {
        let (fc_pad, dlc_pad) = encode_flow_control_cts(true);
        assert_eq!(dlc_pad, 8);
        assert_eq!(&fc_pad[..3], &[0x30, 0x00, 0x00]);

        let (fc_unpad, dlc_unpad) = encode_flow_control_cts(false);
        assert_eq!(dlc_unpad, 3);
        assert_eq!(&fc_unpad[..3], &[0x30, 0x00, 0x00]);

        assert_eq!(decode_stmin(0x0A), Duration::from_millis(10));
        assert_eq!(decode_stmin(0xF5), Duration::from_micros(500));
    }
}
