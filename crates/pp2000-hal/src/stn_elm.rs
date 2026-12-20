use crate::traits::{
    AdapterCapabilities, BusConfig, ByteStream, CanPinPair, DiagnosticChannel, HalError, KLineInit,
};
use async_trait::async_trait;
use std::time::{Duration, Instant};
use tracing::{debug, trace, warn};

const AT_INIT_TIMEOUT: Duration = Duration::from_secs(3);
const AT_CMD_TIMEOUT: Duration = Duration::from_secs(2);
const MAX_NRC78_RETRIES: usize = 10;

/// Diagnostic channel for ELM327 and STN11xx/STN21xx/STN22xx adapters
/// (OBDLink MX+/EX/SX/LX, vLinker FS/MC+, Wi-Fi/BT/USB ELM327) over any [`ByteStream`].
pub struct StnElmChannel<S: ByteStream> {
    stream: S,
    caps: AdapterCapabilities,
    active_bus: Option<BusConfig>,
    allow_pins_3_8_remapped: bool,
    rx_buf: Vec<u8>,
}

impl<S: ByteStream> StnElmChannel<S> {
    /// Connect to and initialize an ELM327 or STN-series adapter over `stream`.
    pub async fn connect(stream: S) -> Result<Self, HalError> {
        let mut ch = Self {
            stream,
            caps: AdapterCapabilities {
                name: "ELM327".to_string(),
                firmware_version: String::new(),
                supports_hs_can: true,
                supports_ls_can_pins_3_8: false,
                supports_kline_pin7: true,
                supports_kline_mux: false,
                supports_psa2: false,
                supports_doip: false,
                supports_stn_extensions: false,
                max_isotp_payload: 7,
            },
            active_bus: None,
            allow_pins_3_8_remapped: false,
            rx_buf: Vec::with_capacity(512),
        };

        // Reset adapter
        let _ = ch.send_at_raw("ATZ", AT_INIT_TIMEOUT).await?;

        // Core ELM327 configuration
        ch.send_at_ok("ATE0").await?;
        ch.send_at_ok("ATL0").await?;
        ch.send_at_ok("ATS0").await?;
        ch.send_at_ok("ATH0").await?;
        ch.send_at_ok("ATAL").await?;
        ch.send_at_ok("ATCAF1").await?;

        // Probe ELM firmware version
        let ati_resp = ch.send_at_raw("ATI", AT_CMD_TIMEOUT).await?;
        let ati_clean = first_meaningful_line(&ati_resp).unwrap_or_default();
        if !ati_clean.is_empty() {
            ch.caps.firmware_version = ati_clean.clone();
            ch.caps.name = ati_clean;
        }

        // Probe STN chipset (STN1110 / STN2120 / STN2255)
        if let Ok(sti_resp) = ch.send_at_raw("STI", AT_CMD_TIMEOUT).await {
            let sti_clean = first_meaningful_line(&sti_resp).unwrap_or_default();
            if !sti_clean.is_empty()
                && !sti_clean.contains('?')
                && !sti_clean.to_ascii_uppercase().contains("ERROR")
            {
                debug!(stn_id = %sti_clean, "Detected STN chipset");
                ch.caps.supports_stn_extensions = true;
                ch.caps.max_isotp_payload = 4095;
                ch.caps.name = sti_clean;

                // Enable STN ISO-TP segmentation for RX and TX
                let _ = ch.send_at_ok("STCSEGR 1").await;
                let _ = ch.send_at_ok("STCSEGT 1").await;
            }
        }

        Ok(ch)
    }

    /// Allow `CanPinPair::Pins3And8` on this adapter (for use with a physical pin-remapping
    /// cable that bridges OBD pins 3 & 8 to pins 6 & 14).
    pub fn with_remapped_pins_3_8(mut self, allow: bool) -> Self {
        self.allow_pins_3_8_remapped = allow;
        self.caps.supports_ls_can_pins_3_8 = allow;
        self
    }

    /// Access the underlying [`ByteStream`].
    pub fn stream(&self) -> &S {
        &self.stream
    }

    /// Access the underlying [`ByteStream`] mutably.
    pub fn stream_mut(&mut self) -> &mut S {
        &mut self.stream
    }

    /// Send a command terminated with `\r` and read until the `>` prompt.
    async fn send_at_raw(&mut self, cmd: &str, timeout: Duration) -> Result<String, HalError> {
        trace!(cmd = %cmd, "TX ELM/STN");
        let mut wire = Vec::with_capacity(cmd.len() + 1);
        wire.extend_from_slice(cmd.as_bytes());
        wire.push(b'\r');

        self.stream.write_all(&wire).await?;
        self.stream.flush().await?;

        self.read_until_prompt(timeout).await
    }

    /// Send an AT/ST configuration command and verify it is not rejected.
    async fn send_at_ok(&mut self, cmd: &str) -> Result<String, HalError> {
        let resp = self.send_at_raw(cmd, AT_CMD_TIMEOUT).await?;
        let upper = resp.to_ascii_uppercase();
        if upper.contains('?') || upper.contains("ERROR") {
            return Err(HalError::Adapter(format!(
                "command `{cmd}` failed: {}",
                resp.trim()
            )));
        }
        Ok(resp)
    }

    /// Read bytes from the stream until the ELM327 `>` prompt is encountered.
    async fn read_until_prompt(&mut self, timeout: Duration) -> Result<String, HalError> {
        let deadline = Instant::now() + timeout;
        let mut tmp = [0u8; 256];

        loop {
            if let Some(pos) = self.rx_buf.iter().position(|&b| b == b'>') {
                let raw: Vec<u8> = self.rx_buf.drain(..=pos).collect();
                // Strip trailing '>'
                let text = String::from_utf8_lossy(&raw[..raw.len().saturating_sub(1)]).into_owned();
                trace!(resp = %text.trim(), "RX ELM/STN");
                return Ok(text);
            }

            let remaining = deadline
                .checked_duration_since(Instant::now())
                .unwrap_or(Duration::ZERO);
            if remaining.is_zero() {
                return Err(HalError::Timeout(timeout));
            }

            let n = self.stream.read_some(&mut tmp, remaining).await?;
            if n == 0 {
                return Err(HalError::Disconnected);
            }
            self.rx_buf.extend_from_slice(&tmp[..n]);
        }
    }
}

#[async_trait]
impl<S: ByteStream> DiagnosticChannel for StnElmChannel<S> {
    fn capabilities(&self) -> &AdapterCapabilities {
        &self.caps
    }

    async fn open_bus(&mut self, cfg: BusConfig) -> Result<(), HalError> {
        match &cfg {
            BusConfig::CanIsoTp {
                baud,
                pins,
                tx_id,
                rx_id,
                extended_id,
                pad_frames,
            } => {
                match pins {
                    CanPinPair::Pins6And14 => {}
                    CanPinPair::Pins3And8 => {
                        if !self.allow_pins_3_8_remapped {
                            return Err(HalError::Unsupported(
                                "Standard ELM/STN adapters only wire HS-CAN pins 6 & 14; PSA LS-CAN pins 3 & 8 require a pin-remapping cable, J2534-2, or Actia XS"
                                    .to_string(),
                            ));
                        }
                    }
                    CanPinPair::Custom(a, b) => {
                        return Err(HalError::Unsupported(format!(
                            "Custom CAN pins {a} & {b} are not supported by standard ELM/STN adapters"
                        )));
                    }
                }

                let sp_cmd = match (*baud, *extended_id) {
                    (500_000, false) => "ATSP6",
                    (500_000, true) => "ATSP7",
                    (250_000, false) => "ATSP8",
                    (250_000, true) => "ATSP9",
                    _ => {
                        return Err(HalError::Unsupported(format!(
                            "Unsupported CAN baud rate for ELM/STN: {baud} (extended={extended_id})"
                        )));
                    }
                };
                self.send_at_ok(sp_cmd).await?;

                // PSA KWP2000-on-CAN uses variable DLC (unpadded frames) via ATV1
                if !pad_frames {
                    self.send_at_ok("ATV1").await?;
                } else {
                    self.send_at_ok("ATV0").await?;
                }

                if *extended_id {
                    let cp = (tx_id >> 24) & 0x1F;
                    self.send_at_ok(&format!("ATCP {cp:02X}")).await?;
                    self.send_at_ok(&format!("ATSH {:06X}", tx_id & 0x00FF_FFFF))
                        .await?;
                    self.send_at_ok(&format!("ATCRA {rx_id:08X}")).await?;
                    self.send_at_ok(&format!("ATFCSH {tx_id:08X}")).await?;
                } else {
                    self.send_at_ok(&format!("ATSH {tx_id:03X}")).await?;
                    self.send_at_ok(&format!("ATCRA {rx_id:03X}")).await?;
                    self.send_at_ok(&format!("ATFCSH {tx_id:03X}")).await?;
                }

                // Flow control: CTS (30), Block Size 0 (00), STmin 0ms (00), user-defined FC mode 1
                self.send_at_ok("ATFCSD 300000").await?;
                self.send_at_ok("ATFCSM 1").await?;

                self.active_bus = Some(cfg);
                Ok(())
            }
            BusConfig::KLineKwp {
                pin,
                l_pin: _,
                init,
                baud: _,
                target_addr,
                source_addr,
            } => {
                if *pin != 7 {
                    return Err(HalError::Unsupported(format!(
                        "ELM/STN K-Line only supports OBD pin 7, requested pin {pin}"
                    )));
                }

                match init {
                    KLineInit::FastInit | KLineInit::None => {
                        self.send_at_ok("ATSP5").await?;
                    }
                    KLineInit::Slow5Baud { address } => {
                        self.send_at_ok(&format!("ATIIA {address:02X}")).await?;
                        self.send_at_ok("ATSP4").await?;
                    }
                }

                self.send_at_ok(&format!("ATSH 81 {target_addr:02X} {source_addr:02X}"))
                    .await?;

                self.active_bus = Some(cfg);
                Ok(())
            }
            BusConfig::Psa2 { .. } => Err(HalError::Unsupported(
                "Legacy PSA2 protocol is not supported by ELM/STN adapters".to_string(),
            )),
            BusConfig::DoIp { .. } => Err(HalError::Unsupported(
                "DoIP is not supported by ELM/STN adapters".to_string(),
            )),
        }
    }

    async fn transceive(&mut self, request: &[u8], timeout: Duration) -> Result<Vec<u8>, HalError> {
        if self.active_bus.is_none() {
            return Err(HalError::Adapter(
                "cannot transceive before open_bus is called".to_string(),
            ));
        }
        if request.is_empty() {
            return Err(HalError::Protocol("empty diagnostic request".to_string()));
        }

        let hex_payload = hex::encode_upper(request);
        let cmd = if request.len() > 7 {
            if self.caps.supports_stn_extensions {
                format!("STPX d:{hex_payload}")
            } else {
                return Err(HalError::Unsupported(format!(
                    "payload of {} bytes exceeds 7-byte ELM327 limit (STN adapter required)",
                    request.len()
                )));
            }
        } else {
            hex_payload
        };

        let req_sid = request[0];
        let deadline = Instant::now() + timeout;

        let mut raw_resp = self.send_at_raw(&cmd, timeout).await?;

        for attempt in 0..=MAX_NRC78_RETRIES {
            let parsed = parse_elm_response(&raw_resp, req_sid, timeout)?;
            if is_nrc78_pending(&parsed, req_sid) {
                if attempt == MAX_NRC78_RETRIES {
                    return Err(HalError::Timeout(timeout));
                }
                warn!(
                    sid = format_args!("{req_sid:02X}"),
                    attempt, "Received NRC 0x78 (ResponsePending), waiting for final response"
                );
                let remaining = deadline
                    .checked_duration_since(Instant::now())
                    .unwrap_or(Duration::ZERO);
                if remaining.is_zero() {
                    return Err(HalError::Timeout(timeout));
                }
                raw_resp = self.read_until_prompt(remaining).await?;
                continue;
            }
            return Ok(parsed);
        }

        Err(HalError::Timeout(timeout))
    }

    async fn read_battery_voltage(&mut self) -> Result<Option<f32>, HalError> {
        let resp = self.send_at_raw("ATRV", AT_CMD_TIMEOUT).await?;
        let line = match first_meaningful_line(&resp) {
            Some(l) => l,
            None => return Ok(None),
        };
        let trimmed = line.trim().trim_end_matches(['V', 'v']).trim();
        match trimmed.parse::<f32>() {
            Ok(v) if v.is_finite() => Ok(Some(v)),
            _ => Ok(None),
        }
    }

    async fn close_bus(&mut self) -> Result<(), HalError> {
        if self.active_bus.take().is_some() {
            let _ = self.send_at_raw("ATPC", AT_CMD_TIMEOUT).await;
        }
        Ok(())
    }
}

fn first_meaningful_line(resp: &str) -> Option<String> {
    resp.split(['\r', '\n'])
        .map(str::trim)
        .find(|line| !line.is_empty())
        .map(ToOwned::to_owned)
}

fn is_nrc78_pending(payload: &[u8], req_sid: u8) -> bool {
    payload.len() == 3 && payload[0] == 0x7F && payload[1] == req_sid && payload[2] == 0x78
}

/// Parse an ELM327 / STN response (single-frame, multi-frame `0:`/`1:` numbered lines,
/// or STN reassembled hex), stripping status messages like `SEARCHING...` and
/// intermediate `7F <sid> 78` lines.
fn parse_elm_response(
    raw: &str,
    req_sid: u8,
    timeout: Duration,
) -> Result<Vec<u8>, HalError> {
    let mut lines: Vec<String> = Vec::new();

    for line in raw.split(['\r', '\n']) {
        let trimmed = line.trim();
        if trimmed.is_empty() {
            continue;
        }
        let upper = trimmed.to_ascii_uppercase();

        // Ignore transient status messages
        if upper.starts_with("SEARCHING") || upper.starts_with("BUS INIT") {
            continue;
        }

        // Check for adapter / bus errors
        if upper == "NO DATA" {
            return Err(HalError::Timeout(timeout));
        }
        if upper.contains("CAN ERROR")
            || upper.contains("UNABLE TO CONNECT")
            || upper.contains("BUS ERROR")
            || upper.contains("DATA ERROR")
            || upper.contains("BUFFER FULL")
            || upper.contains("STOPPED")
            || upper == "?"
            || upper == "ERROR"
        {
            return Err(HalError::Adapter(trimmed.to_string()));
        }

        lines.push(trimmed.to_string());
    }

    if lines.is_empty() {
        return Err(HalError::Timeout(timeout));
    }

    // Filter out intermediate `7F <req_sid> 78` lines when followed by an actual response.
    let pending_hex = format!("7F{req_sid:02X}78");
    let non_pending: Vec<String> = lines
        .iter()
        .filter(|l| {
            let compact: String = l.chars().filter(|c| !c.is_whitespace()).collect();
            !compact.eq_ignore_ascii_case(&pending_hex)
        })
        .cloned()
        .collect();

    if non_pending.is_empty() {
        // Every line was `7F <sid> 78` -> signal caller to wait for the next response
        return Ok(vec![0x7F, req_sid, 0x78]);
    }
    let lines = non_pending;

    // Multi-frame ELM327 format: optional 3-hex-digit length line followed by `0:<hex>`, `1:<hex>`, ...
    let has_numbered_frames = lines.iter().any(|l| l.contains(':'));
    if has_numbered_frames {
        let mut expected_len: Option<usize> = None;
        let mut hex_data = String::new();

        for line in &lines {
            if let Some((_, rest)) = line.split_once(':') {
                for ch in rest.chars() {
                    if !ch.is_whitespace() {
                        hex_data.push(ch);
                    }
                }
            } else {
                let compact: String = line.chars().filter(|c| !c.is_whitespace()).collect();
                if compact.len() <= 4 && compact.chars().all(|c| c.is_ascii_hexdigit()) {
                    if let Ok(len) = usize::from_str_radix(&compact, 16) {
                        expected_len = Some(len);
                    }
                }
            }
        }

        let mut bytes = hex::decode(&hex_data).map_err(|e| {
            HalError::Protocol(format!("invalid hex in multi-frame response `{hex_data}`: {e}"))
        })?;
        if let Some(len) = expected_len {
            if bytes.len() > len {
                bytes.truncate(len);
            }
        }
        return Ok(bytes);
    }

    // Single-line (or concatenated STN reassembled) hex response
    let mut hex_data = String::new();
    for line in &lines {
        for ch in line.chars() {
            if !ch.is_whitespace() {
                hex_data.push(ch);
            }
        }
    }

    hex::decode(&hex_data).map_err(|e| {
        HalError::Protocol(format!("invalid hex response `{hex_data}`: {e}"))
    })
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::mock::MockStnByteStream;

    #[tokio::test]
    async fn stn_connect_and_capabilities() {
        let mock = MockStnByteStream::new_stn2120();
        let ch = StnElmChannel::connect(mock).await.unwrap();

        let caps = ch.capabilities();
        assert!(caps.supports_stn_extensions);
        assert_eq!(caps.max_isotp_payload, 4095);
        assert!(caps.supports_hs_can);
        assert!(!caps.supports_ls_can_pins_3_8);
        assert!(caps.supports_kline_pin7);
        assert!(caps.name.contains("STN2120"));

        let sent = ch.stream().sent_commands();
        assert!(sent.contains(&"ATZ".to_string()));
        assert!(sent.contains(&"ATE0".to_string()));
        assert!(sent.contains(&"ATL0".to_string()));
        assert!(sent.contains(&"ATS0".to_string()));
        assert!(sent.contains(&"ATH0".to_string()));
        assert!(sent.contains(&"ATAL".to_string()));
        assert!(sent.contains(&"ATCAF1".to_string()));
        assert!(sent.contains(&"ATI".to_string()));
        assert!(sent.contains(&"STI".to_string()));
        assert!(sent.contains(&"STCSEGR 1".to_string()));
        assert!(sent.contains(&"STCSEGT 1".to_string()));
    }

    #[tokio::test]
    async fn plain_elm327_fallback() {
        let mock = MockStnByteStream::new_plain_elm327();
        let ch = StnElmChannel::connect(mock).await.unwrap();

        let caps = ch.capabilities();
        assert!(!caps.supports_stn_extensions);
        assert_eq!(caps.max_isotp_payload, 7);
    }

    #[tokio::test]
    async fn open_bus_rejects_pins_3_and_8_by_default() {
        let mock = MockStnByteStream::new_stn2120();
        let mut ch = StnElmChannel::connect(mock).await.unwrap();

        let err = ch
            .open_bus(BusConfig::CanIsoTp {
                baud: 500_000,
                pins: CanPinPair::Pins3And8,
                tx_id: 0x752,
                rx_id: 0x652,
                extended_id: false,
                pad_frames: false,
            })
            .await
            .unwrap_err();

        match err {
            HalError::Unsupported(msg) => assert!(msg.contains("pins 3 & 8")),
            other => panic!("expected Unsupported, got {other:?}"),
        }
    }

    #[tokio::test]
    async fn open_bus_psa_kwp_on_can_sends_atv1_and_flow_control() {
        let mock = MockStnByteStream::new_stn2120();
        let mut ch = StnElmChannel::connect(mock).await.unwrap();

        ch.open_bus(BusConfig::CanIsoTp {
            baud: 500_000,
            pins: CanPinPair::Pins6And14,
            tx_id: 0x752,
            rx_id: 0x652,
            extended_id: false,
            pad_frames: false,
        })
        .await
        .unwrap();

        let sent = ch.stream().sent_commands();
        assert!(sent.contains(&"ATSP6".to_string()));
        assert!(sent.contains(&"ATV1".to_string()));
        assert!(sent.contains(&"ATSH 752".to_string()));
        assert!(sent.contains(&"ATCRA 652".to_string()));
        assert!(sent.contains(&"ATFCSH 752".to_string()));
        assert!(sent.contains(&"ATFCSD 300000".to_string()));
        assert!(sent.contains(&"ATFCSM 1".to_string()));
    }

    #[tokio::test]
    async fn open_bus_kline_pin7_and_rejects_other_pins() {
        let mock = MockStnByteStream::new_stn2120();
        let mut ch = StnElmChannel::connect(mock).await.unwrap();

        // Reject pin 11
        let err = ch
            .open_bus(BusConfig::KLineKwp {
                pin: 11,
                l_pin: None,
                init: KLineInit::FastInit,
                baud: 10_400,
                target_addr: 0x11,
                source_addr: 0xF1,
            })
            .await
            .unwrap_err();
        assert!(matches!(err, HalError::Unsupported(_)));

        // Accept pin 7
        ch.open_bus(BusConfig::KLineKwp {
            pin: 7,
            l_pin: None,
            init: KLineInit::FastInit,
            baud: 10_400,
            target_addr: 0x11,
            source_addr: 0xF1,
        })
        .await
        .unwrap();

        let sent = ch.stream().sent_commands();
        assert!(sent.contains(&"ATSP5".to_string()));
        assert!(sent.contains(&"ATSH 81 11 F1".to_string()));
    }

    #[tokio::test]
    async fn transceive_single_frame_multi_frame_and_stpx() {
        let mock = MockStnByteStream::new_stn2120();
        let mut ch = StnElmChannel::connect(mock).await.unwrap();
        ch.open_bus(BusConfig::CanIsoTp {
            baud: 500_000,
            pins: CanPinPair::Pins6And14,
            tx_id: 0x7E0,
            rx_id: 0x7E8,
            extended_id: false,
            pad_frames: true,
        })
        .await
        .unwrap();

        // Single-frame UDS DiagnosticSessionControl
        let resp = ch
            .transceive(&[0x10, 0x03], Duration::from_secs(1))
            .await
            .unwrap();
        assert_eq!(resp, vec![0x50, 0x03, 0x00, 0x32, 0x01, 0xF4]);

        // Multi-frame VIN read (0x22 F1 90)
        let vin_resp = ch
            .transceive(&[0x22, 0xF1, 0x90], Duration::from_secs(1))
            .await
            .unwrap();
        assert_eq!(&vin_resp[..3], &[0x62, 0xF1, 0x90]);
        assert_eq!(&vin_resp[3..], b"VF34C5FW09S123456");

        // Long payload (> 7 bytes) uses STPX on STN adapter
        let long_req = vec![0x2E, 0xF1, 0x90, 0x31, 0x32, 0x33, 0x34, 0x35, 0x36];
        let long_resp = ch
            .transceive(&long_req, Duration::from_secs(1))
            .await
            .unwrap();
        assert_eq!(long_resp, vec![0x6E, 0xF1, 0x90]);
        assert!(ch
            .stream()
            .sent_commands()
            .iter()
            .any(|c| c.starts_with("STPX d:2EF190")));
    }

    #[tokio::test]
    async fn transceive_handles_searching_nrc78_and_errors() {
        let mut mock = MockStnByteStream::new_stn2120();
        mock.set_response(
            "3101FF00",
            "SEARCHING...\r7F3178\r7101FF0001\r\r>",
        );
        mock.set_response("22AAAA", "NO DATA\r\r>");
        mock.set_response("22BBBB", "CAN ERROR\r\r>");

        let mut ch = StnElmChannel::connect(mock).await.unwrap();
        ch.open_bus(BusConfig::CanIsoTp {
            baud: 500_000,
            pins: CanPinPair::Pins6And14,
            tx_id: 0x7E0,
            rx_id: 0x7E8,
            extended_id: false,
            pad_frames: true,
        })
        .await
        .unwrap();

        let resp = ch
            .transceive(&[0x31, 0x01, 0xFF, 0x00], Duration::from_secs(1))
            .await
            .unwrap();
        assert_eq!(resp, vec![0x71, 0x01, 0xFF, 0x00, 0x01]);

        let err_nodata = ch
            .transceive(&[0x22, 0xAA, 0xAA], Duration::from_secs(1))
            .await
            .unwrap_err();
        assert!(matches!(err_nodata, HalError::Timeout(_)));

        let err_can = ch
            .transceive(&[0x22, 0xBB, 0xBB], Duration::from_secs(1))
            .await
            .unwrap_err();
        assert!(matches!(err_can, HalError::Adapter(ref s) if s.contains("CAN ERROR")));
    }

    #[tokio::test]
    async fn read_battery_voltage_parses_atrv() {
        let mock = MockStnByteStream::new_stn2120();
        let mut ch = StnElmChannel::connect(mock).await.unwrap();

        let v = ch.read_battery_voltage().await.unwrap();
        assert_eq!(v, Some(12.6));
    }
}
