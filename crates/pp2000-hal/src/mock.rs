use crate::traits::{AdapterCapabilities, BusConfig, ByteStream, DiagnosticChannel, HalError};
use async_trait::async_trait;
use std::collections::{HashMap, VecDeque};
use std::time::Duration;

const MOCK_VIN: &[u8; 17] = b"VF34C5FW09S123456";

#[derive(Debug, Clone)]
struct MockDtc {
    /// 3-byte UDS DTC (high byte, mid byte, failure type byte).
    /// KWP2000 uses the first 2 bytes (`code[0..2]`).
    code: [u8; 3],
    status: u8,
}

#[derive(Debug, Clone)]
struct MockEcu {
    name: &'static str,
    tx_id: u32,
    rx_id: u32,
    boot_sw_id: &'static [u8],
    serial_number: &'static [u8],
    psa_hw_ref: &'static [u8],
    session: u8,
    dtcs: Vec<MockDtc>,
}

/// Simulated Peugeot 308 T7 / 206 CAN vehicle implementing [`DiagnosticChannel`].
///
/// Includes 5 realistic PSA ECUs:
/// - **BSI** (`0x752` / `0x652`)
/// - **Engine MEV17.4** (`0x7E0` / `0x7E8`) — seeded with 2 sample DTCs (`P0118`, `P0301`)
/// - **ABS/ESP MK60** (`0x760` / `0x660`)
/// - **Airbag** (`0x772` / `0x672`)
/// - **Instrument Cluster** (`0x75F` / `0x65F`)
pub struct MockPsaVehicleChannel {
    caps: AdapterCapabilities,
    ecus: Vec<MockEcu>,
    active_bus: Option<BusConfig>,
    battery_voltage: f32,
}

impl Default for MockPsaVehicleChannel {
    fn default() -> Self {
        Self::new()
    }
}

impl MockPsaVehicleChannel {
    pub fn new() -> Self {
        let ecus = vec![
            MockEcu {
                name: "BSI",
                tx_id: 0x752,
                rx_id: 0x652,
                boot_sw_id: b"9664058780",
                serial_number: b"BSI2004EV001928",
                psa_hw_ref: b"9664058780\x00\x01\x02\x03\x04\x05",
                session: 0x01,
                dtcs: Vec::new(),
            },
            MockEcu {
                name: "Engine MEV17.4",
                tx_id: 0x7E0,
                rx_id: 0x7E8,
                boot_sw_id: b"9666319180",
                serial_number: b"MEV174EP6004512",
                psa_hw_ref: b"9666319180\x00\x02\x01\x00\x01\x04",
                session: 0x01,
                dtcs: vec![
                    // P0118: Engine Coolant Temperature Circuit High Input
                    MockDtc {
                        code: [0x01, 0x18, 0x00],
                        status: 0x09,
                    },
                    // P0301: Cylinder 1 Misfire Detected
                    MockDtc {
                        code: [0x03, 0x01, 0x00],
                        status: 0x08,
                    },
                ],
            },
            MockEcu {
                name: "ABS/ESP MK60",
                tx_id: 0x760,
                rx_id: 0x660,
                boot_sw_id: b"9665344180",
                serial_number: b"MK60ESP30800771",
                psa_hw_ref: b"9665344180\x00\x03\x00\x01\x00\x02",
                session: 0x01,
                dtcs: Vec::new(),
            },
            MockEcu {
                name: "Airbag",
                tx_id: 0x772,
                rx_id: 0x672,
                boot_sw_id: b"9665100380",
                serial_number: b"AUTOLIV60900321",
                psa_hw_ref: b"9665100380\x00\x04\x00\x00\x01\x01",
                session: 0x01,
                dtcs: Vec::new(),
            },
            MockEcu {
                name: "Instrument Cluster",
                tx_id: 0x75F,
                rx_id: 0x65F,
                boot_sw_id: b"9664642180",
                serial_number: b"CMB308T70008812",
                psa_hw_ref: b"9664642180\x00\x05\x00\x01\x00\x00",
                session: 0x01,
                dtcs: Vec::new(),
            },
        ];

        Self {
            caps: AdapterCapabilities {
                name: "Mock PSA Vehicle (Peugeot 308 T7)".to_string(),
                firmware_version: "mock-1.0".to_string(),
                supports_hs_can: true,
                supports_ls_can_pins_3_8: true,
                supports_kline_pin7: true,
                supports_kline_mux: true,
                supports_psa2: false,
                supports_doip: false,
                supports_stn_extensions: true,
                max_isotp_payload: 4095,
            },
            ecus,
            active_bus: None,
            battery_voltage: 12.6,
        }
    }

    fn find_active_ecu_mut(&mut self) -> Option<&mut MockEcu> {
        let (tx, rx) = match self.active_bus {
            Some(BusConfig::CanIsoTp { tx_id, rx_id, .. }) => (tx_id, rx_id),
            _ => return None,
        };
        self.ecus
            .iter_mut()
            .find(|e| e.tx_id == tx && e.rx_id == rx)
    }

    fn handle_ecu_request(ecu: &mut MockEcu, req: &[u8]) -> Vec<u8> {
        let sid = req[0];
        match sid {
            // DiagnosticSessionControl (UDS 0x10 0x01/0x02/0x03 or PSA KWP2000 0x10 0xC0)
            0x10 if req.len() >= 2 => {
                let sub = req[1];
                ecu.session = sub;
                if sub == 0xC0 {
                    // PSA KWP2000 diagnostic session
                    vec![0x50, 0xC0]
                } else {
                    // UDS session response with P2=50ms, P2*=5000ms
                    vec![0x50, sub, 0x00, 0x32, 0x01, 0xF4]
                }
            }
            // TesterPresent (0x3E)
            0x3E => {
                let sub = req.get(1).copied().unwrap_or(0x00) & 0x7F;
                vec![0x7E, sub]
            }
            // UDS ReadDTCInformation (0x19 0x02 <mask>)
            0x19 if req.len() >= 3 && req[1] == 0x02 => {
                let mask = req[2];
                let mut out = vec![0x59, 0x02, 0xFF];
                for dtc in &ecu.dtcs {
                    if (dtc.status & mask) != 0 || mask == 0xFF {
                        out.extend_from_slice(&dtc.code);
                        out.push(dtc.status);
                    }
                }
                out
            }
            // PSA KWP2000 ReadDTCByStatus (0x17 0xFF 0x00)
            0x17 if req.len() >= 3 => {
                let mut out = vec![0x57, ecu.dtcs.len() as u8];
                for dtc in &ecu.dtcs {
                    out.push(dtc.code[0]);
                    out.push(dtc.code[1]);
                    out.push(dtc.status);
                }
                out
            }
            // ClearDiagnosticInformation: UDS (0x14 XX XX XX) or PSA KWP2000 (0x14 FF 00)
            0x14 => {
                ecu.dtcs.clear();
                if req.len() == 3 && req[1] == 0xFF && req[2] == 0x00 {
                    vec![0x54, 0xFF, 0x00]
                } else {
                    vec![0x54]
                }
            }
            // UDS ReadDataByIdentifier (0x22 <hi> <lo>)
            0x22 if req.len() >= 3 => {
                let did = u16::from_be_bytes([req[1], req[2]]);
                let mut out = vec![0x62, req[1], req[2]];
                match did {
                    0xF190 => {
                        out.extend_from_slice(MOCK_VIN);
                        out
                    }
                    0xF180 => {
                        out.extend_from_slice(ecu.boot_sw_id);
                        out
                    }
                    0xF18C => {
                        out.extend_from_slice(ecu.serial_number);
                        out
                    }
                    // Live data DIDs (OBD-II mapped to 0xF4xx)
                    // 0xF40C: Engine RPM (850 RPM -> 850 * 4 = 3400 = 0x0D48)
                    0xF40C => {
                        out.extend_from_slice(&[0x0D, 0x48]);
                        out
                    }
                    // 0xF405: Coolant Temperature (88 °C -> 88 + 40 = 128 = 0x80)
                    0xF405 => {
                        out.push(0x80);
                        out
                    }
                    // 0xF442: Battery Voltage (12.6V -> 12600 mV = 0x3138)
                    0xF442 => {
                        out.extend_from_slice(&[0x31, 0x38]);
                        out
                    }
                    _ => vec![0x7F, 0x22, 0x31], // RequestOutOfRange
                }
            }
            // PSA KWP2000 ReadDataByLocalIdentifier (0x21 <lid>)
            0x21 if req.len() >= 2 => {
                let lid = req[1];
                let mut out = vec![0x61, lid];
                match lid {
                    // 0x80: ECU Identification block
                    0x80 => {
                        out.extend_from_slice(ecu.psa_hw_ref);
                        out
                    }
                    // 0x81: VIN block
                    0x81 => {
                        out.extend_from_slice(MOCK_VIN);
                        out
                    }
                    // 0x01 / 0xC0: Live data block (RPM=850, Coolant=88°C, Battery=12.6V)
                    0x01 | 0xC0 => {
                        // RPM (u16 BE: 850), Coolant (u8: 88+40=128), Battery (u8: 126 = 12.6V)
                        out.extend_from_slice(&[0x03, 0x52, 0x80, 0x7E]);
                        out
                    }
                    _ => vec![0x7F, 0x21, 0x12], // SubFunctionNotSupported
                }
            }
            // OBD-II Mode 01 Live Data PIDs
            0x01 if req.len() >= 2 => match req[1] {
                0x0C => vec![0x41, 0x0C, 0x0D, 0x48], // 850 RPM
                0x05 => vec![0x41, 0x05, 0x80],       // 88 °C
                0x42 => vec![0x41, 0x42, 0x31, 0x38], // 12.6V
                _ => vec![0x7F, 0x01, 0x12],
            },
            _ => {
                let _ = ecu.name;
                vec![0x7F, sid, 0x11] // ServiceNotSupported
            }
        }
    }
}

#[async_trait]
impl DiagnosticChannel for MockPsaVehicleChannel {
    fn capabilities(&self) -> &AdapterCapabilities {
        &self.caps
    }

    async fn open_bus(&mut self, cfg: BusConfig) -> Result<(), HalError> {
        self.active_bus = Some(cfg);
        Ok(())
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

        let ecu = self
            .find_active_ecu_mut()
            .ok_or(HalError::Timeout(timeout))?;

        Ok(Self::handle_ecu_request(ecu, request))
    }

    async fn read_battery_voltage(&mut self) -> Result<Option<f32>, HalError> {
        Ok(Some(self.battery_voltage))
    }

    async fn close_bus(&mut self) -> Result<(), HalError> {
        self.active_bus = None;
        Ok(())
    }
}

/// Mock [`ByteStream`] simulating an STN2120 (or plain ELM327) AT-command adapter
/// for unit testing [`crate::stn_elm::StnElmChannel`].
pub struct MockStnByteStream {
    is_stn: bool,
    tx_line_buf: Vec<u8>,
    rx_queue: VecDeque<u8>,
    sent_commands: Vec<String>,
    custom_responses: HashMap<String, String>,
}

impl MockStnByteStream {
    /// Create a mock STN2120 adapter stream.
    pub fn new_stn2120() -> Self {
        Self {
            is_stn: true,
            tx_line_buf: Vec::new(),
            rx_queue: VecDeque::new(),
            sent_commands: Vec::new(),
            custom_responses: HashMap::new(),
        }
    }

    /// Create a mock plain ELM327 v1.5 adapter stream (responds `?` to `STI`).
    pub fn new_plain_elm327() -> Self {
        Self {
            is_stn: false,
            tx_line_buf: Vec::new(),
            rx_queue: VecDeque::new(),
            sent_commands: Vec::new(),
            custom_responses: HashMap::new(),
        }
    }

    /// Override the raw response (including trailing `>`) for a specific command.
    pub fn set_response(&mut self, cmd: &str, raw_response: &str) {
        self.custom_responses
            .insert(cmd.trim().to_ascii_uppercase(), raw_response.to_string());
    }

    /// Return all commands received by the mock adapter so far (trimmed, without `\r`).
    pub fn sent_commands(&self) -> &[String] {
        &self.sent_commands
    }

    fn process_command(&mut self, cmd: &str) {
        let trimmed = cmd.trim();
        if trimmed.is_empty() {
            return;
        }
        self.sent_commands.push(trimmed.to_string());
        let upper = trimmed.to_ascii_uppercase();

        if let Some(custom) = self.custom_responses.get(&upper) {
            self.rx_queue.extend(custom.as_bytes());
            return;
        }

        let resp: String = match upper.as_str() {
            "ATZ" => "ELM327 v1.4b\r\r>".to_string(),
            "ATI" => "ELM327 v1.4b\r\r>".to_string(),
            "STI" => {
                if self.is_stn {
                    "STN2120 v5.6.5\r\r>".to_string()
                } else {
                    "?\r\r>".to_string()
                }
            }
            "ATRV" => "12.6V\r\r>".to_string(),
            "ATE0" | "ATL0" | "ATS0" | "ATH0" | "ATAL" | "ATCAF1" | "ATV0" | "ATV1" | "ATPC" => {
                "OK\r\r>".to_string()
            }
            s if s.starts_with("ATSP")
                || s.starts_with("ATSH")
                || s.starts_with("ATCRA")
                || s.starts_with("ATFCSH")
                || s.starts_with("ATFCSD")
                || s.starts_with("ATFCSM")
                || s.starts_with("ATCP")
                || s.starts_with("ATIIA") =>
            {
                "OK\r\r>".to_string()
            }
            s if s.starts_with("STCSEGR") || s.starts_with("STCSEGT") => {
                if self.is_stn {
                    "OK\r\r>".to_string()
                } else {
                    "?\r\r>".to_string()
                }
            }
            s if s.starts_with("STPX D:") => {
                if !self.is_stn {
                    "?\r\r>".to_string()
                } else {
                    let payload_hex = &s["STPX D:".len()..];
                    if payload_hex.starts_with("2EF190") {
                        "6EF190\r\r>".to_string()
                    } else {
                        "7F2E11\r\r>".to_string()
                    }
                }
            }
            "1003" => "5003003201F4\r\r>".to_string(),
            "10C0" => "50C0\r\r>".to_string(),
            "3E00" => "7E00\r\r>".to_string(),
            "22F190" => {
                // Multi-frame ELM327 ISO-TP response for VIN "VF34C5FW09S123456" (20 bytes = 0x014)
                // 62 F1 90 56 46 33 34 43 35 46 57 30 39 53 31 32 33 34 35 36
                "014\r0:62F190564633\r1:344335465730\r2:395331323334\r3:3536\r\r>".to_string()
            }
            "1902FF" => "5902FF0118000903010008\r\r>".to_string(),
            _ => "NO DATA\r\r>".to_string(),
        };

        self.rx_queue.extend(resp.as_bytes());
    }
}

#[async_trait]
impl ByteStream for MockStnByteStream {
    async fn write_all(&mut self, data: &[u8]) -> Result<(), HalError> {
        for &b in data {
            if b == b'\r' || b == b'\n' {
                if !self.tx_line_buf.is_empty() {
                    let line = String::from_utf8_lossy(&self.tx_line_buf).into_owned();
                    self.tx_line_buf.clear();
                    self.process_command(&line);
                }
            } else {
                self.tx_line_buf.push(b);
            }
        }
        Ok(())
    }

    async fn read_some(&mut self, buf: &mut [u8], timeout: Duration) -> Result<usize, HalError> {
        if self.rx_queue.is_empty() {
            return Err(HalError::Timeout(timeout));
        }
        let n = buf.len().min(self.rx_queue.len());
        for slot in buf.iter_mut().take(n) {
            *slot = self.rx_queue.pop_front().unwrap();
        }
        Ok(n)
    }

    async fn flush(&mut self) -> Result<(), HalError> {
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::traits::CanPinPair;

    fn can_bus(tx_id: u32, rx_id: u32, pad_frames: bool) -> BusConfig {
        BusConfig::CanIsoTp {
            baud: 500_000,
            pins: CanPinPair::Pins6And14,
            tx_id,
            rx_id,
            extended_id: false,
            pad_frames,
        }
    }

    #[tokio::test]
    async fn mock_vehicle_uds_engine_session_vin_dtcs_and_clear() {
        let mut ch = MockPsaVehicleChannel::new();
        assert_eq!(ch.read_battery_voltage().await.unwrap(), Some(12.6));

        ch.open_bus(can_bus(0x7E0, 0x7E8, true)).await.unwrap();

        // Extended session
        let sess = ch
            .transceive(&[0x10, 0x03], Duration::from_secs(1))
            .await
            .unwrap();
        assert_eq!(sess, vec![0x50, 0x03, 0x00, 0x32, 0x01, 0xF4]);

        // TesterPresent
        let tp = ch
            .transceive(&[0x3E, 0x00], Duration::from_secs(1))
            .await
            .unwrap();
        assert_eq!(tp, vec![0x7E, 0x00]);

        // VIN (0x22 F1 90)
        let vin = ch
            .transceive(&[0x22, 0xF1, 0x90], Duration::from_secs(1))
            .await
            .unwrap();
        assert_eq!(&vin[..3], &[0x62, 0xF1, 0x90]);
        assert_eq!(&vin[3..], b"VF34C5FW09S123456");

        // Boot SW ID & Serial Number
        let boot = ch
            .transceive(&[0x22, 0xF1, 0x80], Duration::from_secs(1))
            .await
            .unwrap();
        assert_eq!(&boot[..3], &[0x62, 0xF1, 0x80]);
        let serial = ch
            .transceive(&[0x22, 0xF1, 0x8C], Duration::from_secs(1))
            .await
            .unwrap();
        assert_eq!(&serial[..3], &[0x62, 0xF1, 0x8C]);

        // Live data PIDs (RPM, Coolant, Battery)
        let rpm = ch
            .transceive(&[0x01, 0x0C], Duration::from_secs(1))
            .await
            .unwrap();
        assert_eq!(rpm, vec![0x41, 0x0C, 0x0D, 0x48]); // 850 RPM
        let coolant = ch
            .transceive(&[0x01, 0x05], Duration::from_secs(1))
            .await
            .unwrap();
        assert_eq!(coolant, vec![0x41, 0x05, 0x80]); // 88 °C

        // Read 2 DTCs via UDS 0x19 0x02 FF
        let dtcs = ch
            .transceive(&[0x19, 0x02, 0xFF], Duration::from_secs(1))
            .await
            .unwrap();
        assert_eq!(dtcs[0..3], [0x59, 0x02, 0xFF]);
        assert_eq!((dtcs.len() - 3) / 4, 2); // 2 DTCs (4 bytes each)

        // Clear DTCs via UDS 0x14 FF FF FF
        let clr = ch
            .transceive(&[0x14, 0xFF, 0xFF, 0xFF], Duration::from_secs(1))
            .await
            .unwrap();
        assert_eq!(clr, vec![0x54]);

        // Verify DTCs are now empty
        let dtcs_after = ch
            .transceive(&[0x19, 0x02, 0xFF], Duration::from_secs(1))
            .await
            .unwrap();
        assert_eq!(dtcs_after, vec![0x59, 0x02, 0xFF]);
    }

    #[tokio::test]
    async fn mock_vehicle_psa_kwp2000_bsi_and_all_ecus() {
        let mut ch = MockPsaVehicleChannel::new();

        // BSI (0x752 / 0x652) PSA KWP2000
        ch.open_bus(can_bus(0x752, 0x652, false)).await.unwrap();
        let sess = ch
            .transceive(&[0x10, 0xC0], Duration::from_secs(1))
            .await
            .unwrap();
        assert_eq!(sess, vec![0x50, 0xC0]);

        let id = ch
            .transceive(&[0x21, 0x80], Duration::from_secs(1))
            .await
            .unwrap();
        assert_eq!(&id[..2], &[0x61, 0x80]);

        let vin = ch
            .transceive(&[0x21, 0x81], Duration::from_secs(1))
            .await
            .unwrap();
        assert_eq!(&vin[..2], &[0x61, 0x81]);
        assert_eq!(&vin[2..], b"VF34C5FW09S123456");

        // KWP2000 DTC read & clear on Engine MEV17.4
        ch.open_bus(can_bus(0x7E0, 0x7E8, false)).await.unwrap();
        let kwp_dtcs = ch
            .transceive(&[0x17, 0xFF, 0x00], Duration::from_secs(1))
            .await
            .unwrap();
        assert_eq!(kwp_dtcs[0], 0x57);
        assert_eq!(kwp_dtcs[1], 2); // 2 DTCs
        assert_eq!(kwp_dtcs.len(), 2 + 2 * 3);

        let kwp_clr = ch
            .transceive(&[0x14, 0xFF, 0x00], Duration::from_secs(1))
            .await
            .unwrap();
        assert_eq!(kwp_clr, vec![0x54, 0xFF, 0x00]);

        // Verify ABS/ESP, Airbag, and Instrument Cluster all respond
        for (tx, rx) in [(0x760, 0x660), (0x772, 0x672), (0x75F, 0x65F)] {
            ch.open_bus(can_bus(tx, rx, false)).await.unwrap();
            let resp = ch
                .transceive(&[0x10, 0xC0], Duration::from_secs(1))
                .await
                .unwrap();
            assert_eq!(resp, vec![0x50, 0xC0]);
        }

        // Unknown ECU times out
        ch.open_bus(can_bus(0x799, 0x699, false)).await.unwrap();
        let err = ch
            .transceive(&[0x10, 0x03], Duration::from_millis(100))
            .await
            .unwrap_err();
        assert!(matches!(err, HalError::Timeout(_)));
    }
}
