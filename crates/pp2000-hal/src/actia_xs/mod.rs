//! Native **Actia Evolution XS / Lexia-3** USB driver & protocol backend.
//!
//! Implements the reversed `VCommUsb.dll` WinUSB bulk wire protocol (20-byte [`ActiaHeader`],
//! 3-phase `@`/`A`/`B`/`C` framing), `SUPER.PC` channel `0x00` VCI system commands,
//! `.pro` binary TLV & `.68K` protocol descriptors, and [`DiagnosticChannel`] for PSA vehicles.

pub mod framing;
pub mod super_pc;
pub mod usb;

pub use framing::{ActiaBulkTransport, ActiaHeader, MockActiaTransport};
pub use usb::{discover_actia_devices, ActiaUsbDeviceInfo, NusbBulkTransport};

use crate::traits::{AdapterCapabilities, BusConfig, DiagnosticChannel, HalError, KLineInit};
use async_trait::async_trait;
use std::time::Duration;

/// ACTIA Group / ACTIA Automotive USB Vendor ID.
pub const ACTIA_VID: u16 = 0x103A;

/// Supported ACTIA 1st-generation VCI USB Product IDs:
/// - `0xF000`: PSA XS (1st-gen Lexia-3 / PP2000)
/// - `0xF001`: CMES USB
/// - `0xF002`: BBP USB
/// - `0xF007`: PassThru+ XS
/// - `0xF008`: PSA XS Evolution (9780.Z5 / 921815C)
/// - `0xFF08`: PSA XS Evolution Test
/// - `0x0003`: PassThru+ XS USB
pub const ACTIA_PIDS: &[u16] = &[0xF000, 0xF001, 0xF002, 0xF007, 0xF008, 0xFF08, 0x0003];

/// Maximum ACTIA application payload size (`0x1F4C` = 8012 bytes; max total frame = 8032 bytes).
pub const MAX_PAYLOAD_SIZE: usize = 8012;

/// Maximum USB bulk framing chunk payload size (`0xFB` = 251 bytes).
pub const USB_CHUNK_SIZE: usize = 251;

/// Fixed size of [`ActiaHeader`] in bytes (`0x14`).
pub const ACTIA_HEADER_SIZE: usize = 20;

/// Diagnostic command opcode used for generic ECU request/response on an active bus channel.
const CMD_ECU_TRANSCEIVE: u8 = 0x01;

/// High-level ACTIA Evolution XS / Lexia-3 diagnostic channel over any [`ActiaBulkTransport`].
pub struct ActiaXsChannel<T: ActiaBulkTransport> {
    transport: T,
    capabilities: AdapterCapabilities,
    active_channel: Option<u8>,
    active_bus: Option<BusConfig>,
    kline_addrs: Option<(u8, u8)>,
}

impl ActiaXsChannel<NusbBulkTransport> {
    /// Discover and open the first connected ACTIA USB VCI via `nusb`, querying its firmware version.
    pub async fn open_first_usb() -> Result<Self, HalError> {
        let transport = NusbBulkTransport::open_first()?;
        Self::new(transport).await
    }
}

impl<T: ActiaBulkTransport> ActiaXsChannel<T> {
    /// Construct an [`ActiaXsChannel`] over any [`ActiaBulkTransport`] and query the VCI firmware version.
    pub async fn new(transport: T) -> Result<Self, HalError> {
        let mut channel = Self {
            transport,
            capabilities: AdapterCapabilities {
                name: "ACTIA PSA XS Evolution".to_string(),
                firmware_version: String::new(),
                supports_hs_can: true,
                supports_ls_can_pins_3_8: true,
                supports_kline_pin7: true,
                supports_kline_mux: true,
                supports_psa2: true,
                supports_doip: false,
                supports_stn_extensions: false,
                max_isotp_payload: MAX_PAYLOAD_SIZE,
            },
            active_channel: None,
            active_bus: None,
            kline_addrs: None,
        };

        let mut ver = channel.query_firmware_version().await?;
        // Real ACTIA XS Evolution boots into BOOT1_PSA_XS__ (reported as "ACTIA/V1.0/...")
        // until SUPER.PC 0x12 launches APPLI_XS_Fuji_ ("ACTIA/V4.4/...").
        if ver.starts_with("ACTIA/V1.") || ver.to_ascii_uppercase().contains("BOOT") {
            let _ = channel.send_super_pc(&super_pc::cmd_launch_appli()).await;
            tokio::time::sleep(Duration::from_millis(200)).await;
            if let Ok(appli_ver) = channel.query_firmware_version().await {
                if !appli_ver.is_empty() {
                    ver = appli_ver;
                }
            }
        }
        if !ver.is_empty() {
            channel.capabilities.firmware_version = ver;
        }
        Ok(channel)
    }

    /// Access the underlying bulk transport (useful in tests for inspecting [`MockActiaTransport`]).
    pub fn transport(&self) -> &T {
        &self.transport
    }

    /// Execute a prepared `SUPER.PC` channel `0x00` system command.
    pub async fn send_super_pc(
        &mut self,
        cmd: &super_pc::SuperPcCommand,
    ) -> Result<(ActiaHeader, Vec<u8>), HalError> {
        let (hdr, payload) =
            framing::transceive_frame(&mut self.transport, &cmd.header, &cmd.payload, cmd.timeout)
                .await?;
        // Per appli.com & GestComm.dll: 0x00/0x01 = OK with data, 0x03 = OK with 0 data bytes.
        if !matches!(hdr.firm_status, 0x00 | 0x01 | 0x03) {
            return Err(HalError::Adapter(format!(
                "VCI firmware error RL_StatusFirm=0x{:02X} for SUPER.PC cmd 0x{:02X}",
                hdr.firm_status, cmd.header.cmd_code
            )));
        }
        Ok((hdr, payload))
    }

    /// Query running application firmware version via `SUPER.PC` `0xFF`.
    pub async fn query_firmware_version(&mut self) -> Result<String, HalError> {
        let cmd = super_pc::cmd_get_firmware_version();
        let (_hdr, payload) = self.send_super_pc(&cmd).await?;
        Ok(super_pc::parse_firmware_version(&payload))
    }
}

#[async_trait]
impl<T: ActiaBulkTransport> DiagnosticChannel for ActiaXsChannel<T> {
    fn capabilities(&self) -> &AdapterCapabilities {
        &self.capabilities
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
                // 1. Load 28-byte ASCII config descriptor (`SUPER.PC` 0x05 — configures CAN pin mux
                // & baud cleanly inside `appli.com` without extra relay clacking).
                let cfg_68k =
                    super_pc::build_68k_config_can_with_pins(super_pc::CHANNEL_CAN, *baud, *pins);
                self.send_super_pc(&super_pc::cmd_load_68k_config(&cfg_68k))
                    .await?;

                // 2. Load exact 106-byte `P_CanUds.pro` binary TLV protocol descriptor (`SUPER.PC` 0x16).
                let tlv =
                    super_pc::build_can_uds_pro(*tx_id, *rx_id, *extended_id, *pad_frames);
                self.send_super_pc(&super_pc::cmd_load_pro_binary(&tlv))
                    .await?;

                self.active_channel = Some(super_pc::CHANNEL_CAN);
                self.active_bus = Some(cfg);
                self.kline_addrs = None;
                Ok(())
            }
            BusConfig::KLineKwp {
                pin,
                l_pin,
                init,
                baud,
                target_addr,
                source_addr,
            } => {
                // BSI VAN-Gateway passthrough (`init: KLineInit::None` on Pin 11 / K16):
                // Verified from PP2000 `DbgOut.txt` & `GPC.FDB`: wake BSI (`0xD0`) via Fast Init
                // on Pin 11, then address any VAN ECU (`0xB3` Airbag, `0x5B` Cluster, `0xB5` Display,
                // `0x34` COM2000, `0x31` Clim, `0x45` CPL, `0x54` Radio, `0x38` Alarm, `0xD9` CD)
                // directly on the same K-Line without tearing down `0xD0`.
                let already_on_pin = matches!(
                    self.active_bus,
                    Some(BusConfig::KLineKwp { pin: active_pin, .. })
                        if active_pin == *pin && self.active_channel == Some(super_pc::CHANNEL_KLINE)
                );
                if matches!(init, KLineInit::None) && already_on_pin {
                    self.kline_addrs = Some((*target_addr, *source_addr));
                    self.active_bus = Some(cfg);
                    return Ok(());
                }

                // 1. Load 28-byte K-Line config descriptor (`SUPER.PC` 0x05 — automatically routes K/L relays).
                let cfg_68k = super_pc::build_68k_config_kline_full(
                    super_pc::CHANNEL_KLINE,
                    *pin,
                    l_pin.is_some(),
                    "K1",
                );
                self.send_super_pc(&super_pc::cmd_load_68k_config(&cfg_68k))
                    .await?;

                // 2. Load `.68K` timing/init protocol table (`SUPER.PC` 0x04).
                // For `KLineInit::None` (VAN gateway target), initialize the BSI (`0xD0`) via Fast Init first.
                let effective_init = match *init {
                    KLineInit::None => KLineInit::FastInit,
                    other => other,
                };
                let table = super_pc::build_68k_kline_table(*baud, effective_init);
                self.send_super_pc(&super_pc::cmd_load_68k_protocol(&table))
                    .await?;

                // 3. Perform K-Line wakeup/init (`0xDD 0x01`) for Slow5Baud, FastInit, or BSI Gateway (`0xD0`).
                // Real K-Line ECUs require W5 >= 300ms bus idle after relay switching before
                // accepting a 5-baud start bit; retry once on 0x81/0xCF if just switched pins.
                let is_real_hw = !self.transport.poll_interval().is_zero();
                match *init {
                    KLineInit::Slow5Baud { address } => {
                        if is_real_hw {
                            tokio::time::sleep(Duration::from_millis(350)).await;
                        }
                        let mut last_status = 0x81u8;
                        for attempt in 0..2 {
                            let init_hdr =
                                ActiaHeader::new(super_pc::CHANNEL_KLINE, 0x01, 1, 0xAA);
                            let (resp_hdr, _resp) = framing::transceive_frame(
                                &mut self.transport,
                                &init_hdr,
                                &[address],
                                Duration::from_millis(4000),
                            )
                            .await?;
                            last_status = resp_hdr.firm_status;
                            if matches!(last_status, 0x00 | 0x01 | 0x03) {
                                break;
                            }
                            if attempt == 0 && is_real_hw && last_status == 0x81 {
                                tokio::time::sleep(Duration::from_millis(350)).await;
                                continue;
                            }
                            break;
                        }
                        if matches!(
                            last_status,
                            0x04 | 0x65 | 0x81 | 0x82 | 0xD1 | 0xD4 | 0xD8 | 0xDA
                        ) {
                            return Err(HalError::Timeout(Duration::from_millis(4000)));
                        }
                        if !matches!(last_status, 0x00 | 0x01 | 0x03) {
                            return Err(HalError::Adapter(format!(
                                "K-Line 5-baud init failed with RL_StatusFirm=0x{:02X}",
                                last_status
                            )));
                        }
                    }
                    KLineInit::FastInit | KLineInit::None => {
                        let wakeup_target = if matches!(init, KLineInit::None) {
                            0xD0u8 // BSI VAN gateway root
                        } else {
                            *target_addr
                        };
                        let is_real_hw = !self.transport.poll_interval().is_zero();
                        if is_real_hw {
                            tokio::time::sleep(Duration::from_millis(350)).await;
                        }
                        let mut last_status = 0xCFu8;
                        for attempt in 0..2 {
                            let init_hdr =
                                ActiaHeader::new(super_pc::CHANNEL_KLINE, 0x01, 2, 0xAA);
                            let (resp_hdr, _resp) = framing::transceive_frame(
                                &mut self.transport,
                                &init_hdr,
                                &[wakeup_target, *source_addr],
                                Duration::from_millis(2000),
                            )
                            .await?;
                            last_status = resp_hdr.firm_status;
                            if matches!(last_status, 0x00 | 0x01 | 0x03) {
                                break;
                            }
                            if attempt == 0 && is_real_hw && matches!(last_status, 0xCF | 0x81) {
                                tokio::time::sleep(Duration::from_millis(350)).await;
                                continue;
                            }
                            break;
                        }
                        if matches!(
                            last_status,
                            0x04 | 0x65 | 0x81 | 0x82 | 0xCF | 0xD1 | 0xD4 | 0xD8 | 0xDA
                        ) {
                            return Err(HalError::Timeout(Duration::from_millis(2000)));
                        }
                        if !matches!(last_status, 0x00 | 0x01 | 0x03) {
                            return Err(HalError::Adapter(format!(
                                "K-Line Fast Init failed with RL_StatusFirm=0x{:02X}",
                                last_status
                            )));
                        }
                    }
                }

                self.kline_addrs = Some((*target_addr, *source_addr));
                self.active_channel = Some(super_pc::CHANNEL_KLINE);
                self.active_bus = Some(cfg);
                Ok(())
            }
            BusConfig::Psa2 {
                pin,
                baud,
                target_addr,
            } => {
                let cfg_68k =
                    super_pc::build_68k_config_kline_with_pin(super_pc::CHANNEL_KLINE, *pin, "PS");
                self.send_super_pc(&super_pc::cmd_load_68k_config(&cfg_68k))
                    .await?;

                let table = super_pc::build_68k_kline_table(
                    *baud,
                    KLineInit::Slow5Baud {
                        address: *target_addr,
                    },
                );
                self.send_super_pc(&super_pc::cmd_load_68k_protocol(&table))
                    .await?;

                self.active_channel = Some(super_pc::CHANNEL_KLINE);
                self.active_bus = Some(cfg);
                Ok(())
            }
            BusConfig::DoIp { .. } => Err(HalError::Unsupported(
                "ACTIA XS Evolution does not support DoIP Ethernet".into(),
            )),
        }
    }

    async fn transceive(&mut self, request: &[u8], timeout: Duration) -> Result<Vec<u8>, HalError> {
        let ch = self
            .active_channel
            .ok_or_else(|| HalError::Adapter("no active bus opened on ACTIA XS".into()))?;
        if request.len() > MAX_PAYLOAD_SIZE {
            return Err(HalError::Protocol(format!(
                "request length {} exceeds ACTIA max payload {}",
                request.len(),
                MAX_PAYLOAD_SIZE
            )));
        }
        let (cmd_code, wire_req): (u8, Vec<u8>) = if ch == super_pc::CHANNEL_KLINE {
            if let Some((target, source)) = self.kline_addrs {
                let mut buf = Vec::with_capacity(2 + request.len());
                buf.push(target);
                buf.push(source);
                buf.extend_from_slice(request);
                (0x02, buf)
            } else {
                (CMD_ECU_TRANSCEIVE, request.to_vec())
            }
        } else {
            (CMD_ECU_TRANSCEIVE, request.to_vec())
        };

        let header = ActiaHeader::new(ch, cmd_code, wire_req.len() as u16, 0xAA);
        let (resp_hdr, mut resp_payload) =
            framing::transceive_frame(&mut self.transport, &header, &wire_req, timeout).await?;
        if matches!(
            resp_hdr.firm_status,
            0x04 | 0x65 | 0x81 | 0x82 | 0xD1 | 0xD4 | 0xD8 | 0xDA
        ) {
            return Err(HalError::Timeout(timeout));
        }
        if !matches!(resp_hdr.firm_status, 0x00 | 0x01 | 0x03) {
            return Err(HalError::Adapter(format!(
                "ECU transceive failed with RL_StatusFirm=0x{:02X}",
                resp_hdr.firm_status
            )));
        }
        // Strip the 5-byte Actia K-Line RX wrapper `[0x01, addr, len_lo, len_hi, 0x05]`
        // observed on real APPLI_XS_Fuji_ V4.4.0 KWP2000 responses.
        if ch == super_pc::CHANNEL_KLINE
            && resp_payload.len() > 5
            && resp_payload[0] == 0x01
            && resp_payload[4] == 0x05
        {
            resp_payload = resp_payload[5..].to_vec();
        }
        Ok(resp_payload)
    }

    async fn read_battery_voltage(&mut self) -> Result<Option<f32>, HalError> {
        // Prefer calibrated PIC16F voltmeter (`SUPER.PC` 0x59 ch 0 -> raw_be / 45.0).
        if let Ok((_hdr, payload)) = self.send_super_pc(&super_pc::cmd_pic_voltmeter()).await {
            if let Ok(volts) = super_pc::parse_pic_voltmeter_response(&payload) {
                return Ok(Some(volts));
            }
        }
        let cmd = super_pc::cmd_read_voltmeter();
        let (_hdr, payload) = self.send_super_pc(&cmd).await?;
        let volts = super_pc::parse_voltmeter_response(&payload)?;
        Ok(Some(volts))
    }

    async fn close_bus(&mut self) -> Result<(), HalError> {
        // Send KWP2000 StopCommunication (0x82) when closing a K-Line session so the ECU
        // exits its active session immediately instead of ignoring 5-baud init for S3=5s.
        if self.active_channel == Some(super_pc::CHANNEL_KLINE) {
            if let Some((target, source)) = self.kline_addrs {
                let stop_hdr = ActiaHeader::new(super_pc::CHANNEL_KLINE, 0x02, 3, 0xAA);
                let _ = framing::transceive_frame(
                    &mut self.transport,
                    &stop_hdr,
                    &[target, source, 0x82],
                    Duration::from_millis(400),
                )
                .await;
                // For BSI VAN-gatewayed ECUs (`init: KLineInit::None`), also close the BSI (`0xD0`)
                // gateway session cleanly (`FIN_DIAG_PAS`), matching PP2000 `DbgOut.txt`.
                if target != 0xD0
                    && matches!(
                        self.active_bus,
                        Some(BusConfig::KLineKwp {
                            init: KLineInit::None,
                            ..
                        })
                    )
                {
                    let _ = framing::transceive_frame(
                        &mut self.transport,
                        &stop_hdr,
                        &[0xD0, source, 0x82],
                        Duration::from_millis(400),
                    )
                    .await;
                }
            }
        }
        self.active_channel = None;
        self.active_bus = None;
        self.kline_addrs = None;
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::traits::CanPinPair;

    #[test]
    fn actia_header_round_trip() {
        let mut hdr = ActiaHeader::new(0x00, 0x16, 0x0123, 0x04);
        hdr.firm_status = 0x5A;
        let raw = hdr.to_bytes();

        assert_eq!(raw.len(), 20);
        assert_eq!(raw[0x00], 0x00);
        assert_eq!(raw[0x01], 0x16);
        assert_eq!(u16::from_le_bytes([raw[0x02], raw[0x03]]), 0x0123);
        assert_eq!(raw[0x04], 0x04);
        assert_eq!(raw[0x0E], 0x5A);

        let decoded = ActiaHeader::from_bytes(&raw).expect("decode header");
        assert_eq!(decoded.channel, 0x00);
        assert_eq!(decoded.cmd_code, 0x16);
        assert_eq!(decoded.payload_len, 0x0123);
        assert_eq!(decoded.flags, 0x04);
        assert_eq!(decoded.firm_status, 0x5A);
    }

    #[test]
    fn actia_header_rejects_oversized_payload() {
        let hdr = ActiaHeader::new(0x00, 0x04, 0, 0);
        let oversized = vec![0xAA; MAX_PAYLOAD_SIZE + 1];
        assert!(hdr.encode_frame(&oversized).is_err());

        let mut bad_raw = [0u8; 20];
        let bad_len = (MAX_PAYLOAD_SIZE as u16 + 1).to_le_bytes();
        bad_raw[2] = bad_len[0];
        bad_raw[3] = bad_len[1];
        assert!(ActiaHeader::from_bytes(&bad_raw).is_err());
    }

    #[tokio::test]
    async fn framing_small_single_chunk_and_busy_polls() {
        let mut mock = MockActiaTransport::new(|req_hdr, req_payload| {
            let resp_hdr = ActiaHeader::new_response(
                req_hdr.channel,
                req_hdr.cmd_code,
                req_payload.len() as u16,
                0x00,
                0x00,
            );
            (resp_hdr, req_payload.to_vec())
        })
        .with_busy_polls(3);

        let payload = b"HELLO_ACTIA_XS";
        let req_hdr = ActiaHeader::new(0x00, super_pc::CMD_ECHO, payload.len() as u16, 0x00);
        let (resp_hdr, resp_payload) =
            framing::transceive_frame(&mut mock, &req_hdr, payload, Duration::from_secs(1))
                .await
                .expect("small transceive");

        assert_eq!(resp_hdr.firm_status, 0x00);
        assert_eq!(resp_payload, payload);

        let logs = mock.transaction_logs();
        assert_eq!(logs.len(), 1);
        assert_eq!(logs[0].tx_chunk_count, 1);
        assert_eq!(logs[0].tx_chunk_sizes, vec![20 + payload.len()]);
        assert_eq!(logs[0].poll_count, 4); // 3 busy + 1 ready
        assert_eq!(logs[0].rx_chunk_count, 1);
    }

    #[tokio::test]
    async fn framing_large_multi_chunk_tx_and_rx() {
        // 700-byte payload -> 720-byte frame -> 3 chunks (251 + 251 + 218).
        let payload: Vec<u8> = (0..700).map(|i| (i & 0xFF) as u8).collect();

        let mut mock = MockActiaTransport::new(|req_hdr, req_payload| {
            let mut echoed: Vec<u8> = req_payload.iter().map(|b| b ^ 0x55).collect();
            echoed.extend_from_slice(&[0xDE, 0xAD, 0xBE, 0xEF]);
            let resp_hdr = ActiaHeader::new_response(
                req_hdr.channel,
                req_hdr.cmd_code,
                echoed.len() as u16,
                0x00,
                0x00,
            );
            (resp_hdr, echoed)
        });

        let req_hdr = ActiaHeader::new(
            0x00,
            super_pc::CMD_LOAD_68K_PROTOCOL,
            payload.len() as u16,
            0x00,
        );
        let (resp_hdr, resp_payload) =
            framing::transceive_frame(&mut mock, &req_hdr, &payload, Duration::from_secs(1))
                .await
                .expect("multi-chunk transceive");

        assert_eq!(resp_hdr.firm_status, 0x00);
        assert_eq!(resp_payload.len(), 704);
        assert_eq!(&resp_payload[700..], &[0xDE, 0xAD, 0xBE, 0xEF]);
        for (i, &b) in payload.iter().enumerate() {
            assert_eq!(resp_payload[i], b ^ 0x55);
        }

        let logs = mock.transaction_logs();
        assert_eq!(logs.len(), 1);
        assert_eq!(logs[0].tx_chunk_count, 3);
        assert_eq!(logs[0].tx_chunk_sizes, vec![251, 251, 218]);
        assert_eq!(logs[0].rx_chunk_count, 3); // 20 + 704 = 724 -> 251 + 251 + 222
    }

    #[test]
    fn super_pc_command_encoding_and_parsers() {
        let ver = super_pc::cmd_get_firmware_version();
        assert_eq!(ver.header.channel, 0x00);
        assert_eq!(ver.header.cmd_code, 0xFF);
        assert!(ver.payload.is_empty());

        let p68k = super_pc::cmd_load_68k_protocol(&[b'A'; 45]);
        assert_eq!(p68k.header.cmd_code, 0x04);
        assert_eq!(p68k.header.payload_len, 45);

        let c68k = super_pc::cmd_load_68k_config(b"FF0102C02+3KLC2NXX0000000000");
        assert_eq!(c68k.header.cmd_code, 0x05);
        assert_eq!(c68k.header.payload_len, 28);

        let pro = super_pc::cmd_load_pro_binary(&[0x54, 0x00, 0xFA, 0x00]);
        assert_eq!(pro.header.cmd_code, 0x16);
        assert_eq!(pro.header.payload_len, 4);

        let vm = super_pc::cmd_read_voltmeter();
        assert_eq!(vm.header.cmd_code, 0x0B);

        let relays = super_pc::cmd_set_relays(7, Some(15));
        assert_eq!(relays.header.cmd_code, 0x60);
        assert_eq!(relays.payload, vec![0x01, 7, 15]);

        assert_eq!(
            super_pc::parse_firmware_version(b"APPLI_XS_Fuji_P106138A V4.4.0\0\0"),
            "APPLI_XS_Fuji_P106138A V4.4.0"
        );
        let mv_bytes = 12_650u16.to_le_bytes();
        let v_bin = super_pc::parse_voltmeter_response(&mv_bytes).unwrap();
        assert!((v_bin - 12.65).abs() < 0.001);
        let v_ascii = super_pc::parse_voltmeter_response(b"13.80V").unwrap();
        assert!((v_ascii - 13.80).abs() < 0.001);
    }

    #[test]
    fn pro_tlv_builder_can_11bit_and_29bit() {
        // 11-bit PSA KWP2000-on-CAN at 500k with variable DLC (pad_frames = false)
        let tlv_11 = super_pc::ProTlvBuilder::for_can(500_000, 0x752, 0x652, false, false)
            .expect("build 11-bit TLV")
            .build();
        let entries = super_pc::parse_pro_tlv(&tlv_11).expect("parse 11-bit TLV");

        assert!(entries.contains(&super_pc::ProTlvEntry::ChannelHeader(*b"CU")));
        assert!(entries.contains(&super_pc::ProTlvEntry::BaudKbps { id: 0, kbps: 500 }));
        assert!(entries.contains(&super_pc::ProTlvEntry::Flag {
            id: super_pc::FLAG_PADDING_ENABLE,
            value: 0,
        }));
        assert!(entries.contains(&super_pc::ProTlvEntry::Flag {
            id: super_pc::FLAG_SAMPLE_POINT_PCT_X100,
            value: 8125,
        }));
        assert!(entries.contains(&super_pc::ProTlvEntry::CanId11 {
            id: super_pc::CAN_SLOT_TX,
            can_id: 0x752,
        }));
        assert!(entries.contains(&super_pc::ProTlvEntry::CanId11 {
            id: super_pc::CAN_SLOT_RX,
            can_id: 0x652,
        }));

        // 29-bit extended UDS on CAN at 250k with padding enabled
        let tlv_29 =
            super_pc::ProTlvBuilder::for_can(250_000, 0x18DA06A0, 0x18DA0680, true, true)
                .expect("build 29-bit TLV")
                .build();
        let entries_29 = super_pc::parse_pro_tlv(&tlv_29).expect("parse 29-bit TLV");

        assert!(entries_29.contains(&super_pc::ProTlvEntry::BaudKbps { id: 0, kbps: 250 }));
        assert!(entries_29.contains(&super_pc::ProTlvEntry::Flag {
            id: super_pc::FLAG_PADDING_ENABLE,
            value: 1,
        }));
        assert!(entries_29.contains(&super_pc::ProTlvEntry::Flag {
            id: super_pc::FLAG_EXTENDED_ID,
            value: 1,
        }));
        assert!(entries_29.contains(&super_pc::ProTlvEntry::CanId29 {
            id: super_pc::CAN_SLOT_TX,
            can_id: 0x18DA06A0,
        }));
        assert!(entries_29.contains(&super_pc::ProTlvEntry::CanId29 {
            id: super_pc::CAN_SLOT_RX,
            can_id: 0x18DA0680,
        }));

        // 125k Comfort/Body CAN is supported; invalid baud is rejected
        assert!(super_pc::ProTlvBuilder::for_can(125_000, 0x6A7, 0x687, false, false).is_ok());
        assert!(super_pc::ProTlvBuilder::for_can(33_333, 0x6A7, 0x687, false, false).is_err());
    }

    #[tokio::test]
    async fn actia_xs_channel_implements_diagnostic_channel() {
        let mock = MockActiaTransport::new(|req_hdr, req_payload| {
            let resp_payload = match (req_hdr.channel, req_hdr.cmd_code) {
                (super_pc::CHANNEL_SYSTEM, super_pc::CMD_GET_FIRMWARE_VERSION) => {
                    b"APPLI_XS_Fuji_P106138A V4.4.0\0".to_vec()
                }
                (super_pc::CHANNEL_SYSTEM, super_pc::CMD_VOLTMETER_LEGACY) => {
                    12_840u16.to_le_bytes().to_vec()
                }
                (super_pc::CHANNEL_SYSTEM, _) => Vec::new(),
                (super_pc::CHANNEL_CAN, CMD_ECU_TRANSCEIVE) => {
                    // Simulate UDS ReadDataByIdentifier 22 F1 90 -> positive response 62 F1 90 + VIN
                    if req_payload == [0x22, 0xF1, 0x90] {
                        let mut r = vec![0x62, 0xF1, 0x90];
                        r.extend_from_slice(b"VF33CRHYB82345678");
                        r
                    } else {
                        vec![0x7F, req_payload.first().copied().unwrap_or(0), 0x11]
                    }
                }
                (super_pc::CHANNEL_KLINE, 0x01) => {
                    // Simulate K-Line Fast Init / 5-baud init key bytes
                    vec![0x01, 0x10, 0x02, 0x00, 0x05, 0xD0, 0x8F]
                }
                (super_pc::CHANNEL_KLINE, 0x02) => {
                    // Simulate KWP2000 StartDiagnosticSession 10 81 -> 5-byte Actia wrapper + 50 81
                    vec![0x01, 0x10, 0x02, 0x00, 0x05, 0x50, 0x81]
                }
                _ => Vec::new(),
            };
            let resp_hdr = ActiaHeader::new_response(
                req_hdr.channel,
                req_hdr.cmd_code,
                resp_payload.len() as u16,
                0x00,
                0x00,
            );
            (resp_hdr, resp_payload)
        });

        let mut ch = ActiaXsChannel::new(mock).await.expect("open ActiaXsChannel");
        assert_eq!(
            ch.capabilities().firmware_version,
            "APPLI_XS_Fuji_P106138A V4.4.0"
        );
        assert!(ch.capabilities().supports_ls_can_pins_3_8);
        assert!(ch.capabilities().supports_kline_mux);
        assert!(ch.capabilities().supports_psa2);

        // Read battery voltage via SUPER.PC 0x0B
        let vbatt = ch
            .read_battery_voltage()
            .await
            .expect("read_battery_voltage")
            .expect("voltage present");
        assert!((vbatt - 12.84).abs() < 0.001);

        // Open PSA LS-CAN on pins 3 & 8 (125k, variable DLC) and transceive UDS
        ch.open_bus(BusConfig::CanIsoTp {
            baud: 125_000,
            pins: CanPinPair::Pins3And8,
            tx_id: 0x752,
            rx_id: 0x652,
            extended_id: false,
            pad_frames: false,
        })
        .await
        .expect("open CAN bus");

        let vin_resp = ch
            .transceive(&[0x22, 0xF1, 0x90], Duration::from_secs(1))
            .await
            .expect("CAN transceive");
        assert_eq!(&vin_resp[..3], &[0x62, 0xF1, 0x90]);
        assert_eq!(&vin_resp[3..], b"VF33CRHYB82345678");

        // Switch to K-Line pin 11 with Fast Init and transceive
        ch.open_bus(BusConfig::KLineKwp {
            pin: 11,
            l_pin: None,
            init: KLineInit::FastInit,
            baud: 10_400,
            target_addr: 0x10,
            source_addr: 0xF1,
        })
        .await
        .expect("open K-Line bus");

        let kwp_resp = ch
            .transceive(&[0x10, 0x81], Duration::from_secs(1))
            .await
            .expect("K-Line transceive");
        assert_eq!(kwp_resp, vec![0x50, 0x81]);

        ch.close_bus().await.expect("close bus");
        assert!(ch
            .transceive(&[0x3E, 0x00], Duration::from_secs(1))
            .await
            .is_err());

        // Verify the full sequence of SUPER.PC commands observed by the mock
        let logs = ch.transport().transaction_logs();
        let cmds: Vec<(u8, u8)> = logs
            .iter()
            .map(|l| (l.request_header.channel, l.request_header.cmd_code))
            .collect();
        assert_eq!(
            cmds,
            vec![
                (0x00, 0xFF), // firmware version on init
                (0x00, 0x59), // PIC voltmeter (falls back to 0x0B on mock)
                (0x00, 0x0B), // legacy voltmeter fallback
                (0x00, 0x05), // load CAN .68K config
                (0x00, 0x16), // load CAN .pro TLV
                (0xFF, 0x01), // CAN ECU transceive
                (0x00, 0x05), // load K-Line .68K config (auto-routes pin 11)
                (0x00, 0x04), // load K-Line .68K protocol table
                (0xDD, 0x01), // K-Line Fast Init / 5-baud init
                (0xDD, 0x02), // K-Line ECU WriteAndRead transceive
                (0xDD, 0x02), // K-Line StopCommunication (0x82) on close_bus
            ]
        );
    }
}
