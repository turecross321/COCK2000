//! `SUPER.PC` channel `0x00` VCI system commands, `.68K` descriptor helpers, and `.pro`
//! binary TLV protocol descriptor builder for ACTIA Evolution XS / Lexia-3 VCIs.

use crate::traits::{CanPinPair, HalError, KLineInit};
use std::time::Duration;

use super::framing::ActiaHeader;

/// `SUPER.PC` VCI system channel ID.
pub const CHANNEL_SYSTEM: u8 = 0x00;
/// Default diagnostic CAN/ISO-TP channel (matches `C_CANTOY.68K` / `CANTOY.pc`).
pub const CHANNEL_CAN: u8 = 0xFF;
/// Default diagnostic K-Line / PSA2 channel (matches `C_Conf.68K`).
pub const CHANNEL_KLINE: u8 = 0xDD;

// `SUPER.PC` command codes (Channel 0x00)
pub const CMD_ECHO: u8 = 0x01;
pub const CMD_LOAD_68K_PROTOCOL: u8 = 0x04;
pub const CMD_LOAD_68K_CONFIG: u8 = 0x05;
pub const CMD_RESET_BOOTLOADER: u8 = 0x07;
pub const CMD_VOLTMETER_LEGACY: u8 = 0x0B;
pub const CMD_SET_SPEED: u8 = 0x11;
pub const CMD_LAUNCH_APPLI: u8 = 0x12;
pub const CMD_LOAD_PRO_BINARY: u8 = 0x16;
pub const CMD_CAN_BUS_CTRL: u8 = 0x40;
pub const CMD_PIC_READ_BANNER: u8 = 0x58;
pub const CMD_PIC_VOLTMETER: u8 = 0x59;
pub const CMD_PIC_RELAY: u8 = 0x60;
pub const CMD_SPECIAL_RESET: u8 = 0x77;
pub const CMD_GET_BOOT_VERSION: u8 = 0xFC;
pub const CMD_GET_COMM_STATUS: u8 = 0xFE;
pub const CMD_GET_FIRMWARE_VERSION: u8 = 0xFF;

// `.pro` binary TLV tags
pub const TLV_TAG_TIMER: u8 = b'T'; // 0x54: ['T', id, val_lo, val_hi]
pub const TLV_TAG_FLAG: u8 = b'f'; // 0x66: ['f', id, val_lo, val_hi]
pub const TLV_TAG_CAN_ID_11: u8 = b'P'; // 0x50: ['P', id, can_id_lo, can_id_hi]
pub const TLV_TAG_CAN_ID_29: u8 = b'Q'; // 0x51: ['Q', id, b0, b1, b2, b3]
pub const TLV_TAG_BAUD_SPEED: u8 = b'V'; // 0x56: ['V', id, kbps_lo, kbps_hi]
pub const TLV_TAG_FILTER_MASK: u8 = b'R'; // 0x52: ['R', id, b0, b1, b2, b3]

// `.pro` timer IDs
pub const TIMER_P2_MAX_MS: u8 = 0x00;
pub const TIMER_ST_MIN_MS: u8 = 0x01;
pub const TIMER_P2_STAR_MS: u8 = 0x05;
pub const TIMER_S3_TESTER_PRESENT_MS: u8 = 0x0A;

// `.pro` feature flag IDs
pub const FLAG_PADDING_ENABLE: u8 = 0x00;
pub const FLAG_FLOW_CONTROL: u8 = 0x01;
pub const FLAG_EXTENDED_ID: u8 = 0x02;
/// PSA CAN sample point in hundredths of a percent (`8125` = 81.25%).
pub const FLAG_SAMPLE_POINT_PCT_X100: u8 = 0x03;

// `.pro` CAN arbitration ID slots
pub const CAN_SLOT_TX: u8 = 0x00;
pub const CAN_SLOT_RX: u8 = 0x01;

/// PSA standard CAN sample point (81.25%, encoded as 8125).
pub const PSA_CAN_SAMPLE_POINT_X100: u16 = 8125;

/// A prepared `SUPER.PC` command (header + payload + recommended timeout).
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct SuperPcCommand {
    pub header: ActiaHeader,
    pub payload: Vec<u8>,
    pub timeout: Duration,
}

impl SuperPcCommand {
    /// Create a `SUPER.PC` command on channel `0x00`.
    pub fn new(cmd_code: u8, flags: u8, payload: Vec<u8>, timeout: Duration) -> Self {
        let header = ActiaHeader::new(CHANNEL_SYSTEM, cmd_code, payload.len() as u16, flags);
        Self {
            header,
            payload,
            timeout,
        }
    }
}

/// Build `SUPER.PC` `0xFF` — query running VCI application firmware version (e.g. `APPLI_XS_Fuji_P106138A V4.4.0`).
pub fn cmd_get_firmware_version() -> SuperPcCommand {
    SuperPcCommand::new(
        CMD_GET_FIRMWARE_VERSION,
        0x00,
        Vec::new(),
        Duration::from_millis(4000),
    )
}

/// Build `SUPER.PC` `0x01` — echo / link ping command.
pub fn cmd_echo(data: &[u8]) -> SuperPcCommand {
    SuperPcCommand::new(
        CMD_ECHO,
        0x00,
        data.to_vec(),
        Duration::from_millis(4000),
    )
}

/// Build `SUPER.PC` `0x04` — load ASCII `.68K` protocol descriptor table (`N * 45`-byte records).
pub fn cmd_load_68k_protocol(table: &[u8]) -> SuperPcCommand {
    SuperPcCommand::new(
        CMD_LOAD_68K_PROTOCOL,
        0xAA,
        table.to_vec(),
        Duration::from_millis(5000),
    )
}

/// Build `SUPER.PC` `0x05` — load ASCII `.68K` config descriptor (e.g. 28-byte `C_Conf.68K`).
pub fn cmd_load_68k_config(table: &[u8]) -> SuperPcCommand {
    SuperPcCommand::new(
        CMD_LOAD_68K_CONFIG,
        0xAA,
        table.to_vec(),
        Duration::from_millis(5000),
    )
}

/// Build `SUPER.PC` `0x12` — launch `APPLI_XS_Fuji_` application firmware from `BOOT1_PSA_XS__`.
pub fn cmd_launch_appli() -> SuperPcCommand {
    SuperPcCommand::new(
        CMD_LAUNCH_APPLI,
        0xAA,
        Vec::new(),
        Duration::from_millis(2000),
    )
}

/// Build `SUPER.PC` `0x40` — engage/release CAN bus relays (`C02` pins 6/14 or `C01` pins 3/8),
/// matching `VCIAccess.dll` `0x10005b60` / `appli.com` `0xFC1326`.
pub fn cmd_can_bus_ctrl(pins: CanPinPair, enable: bool) -> SuperPcCommand {
    let state = if enable { 0x03 } else { 0x01 };
    let payload = match pins {
        CanPinPair::Pins3And8 => vec![0x01, 0x68, 0x02, 0x06, 0x03, state],
        _ => vec![0x01, 0xA8, 0x02, 0x02, 0x03, state],
    };
    SuperPcCommand::new(CMD_CAN_BUS_CTRL, 0xAA, payload, Duration::from_millis(4000))
}

/// Build `SUPER.PC` `0x16` — load binary `.pro` TLV protocol descriptor.
pub fn cmd_load_pro_binary(tlv: &[u8]) -> SuperPcCommand {
    SuperPcCommand::new(
        CMD_LOAD_PRO_BINARY,
        0xAA,
        tlv.to_vec(),
        Duration::from_millis(5000),
    )
}

/// Build `SUPER.PC` `0x0B` — read VCI voltmeter (legacy / main MCU ADC).
pub fn cmd_read_voltmeter() -> SuperPcCommand {
    SuperPcCommand::new(
        CMD_VOLTMETER_LEGACY,
        0x00,
        Vec::new(),
        Duration::from_millis(40),
    )
}

/// Build `SUPER.PC` `0x59` — read PIC16F voltmeter (channel `0x00` = +VBAT on OBD pin 16).
pub fn cmd_pic_voltmeter() -> SuperPcCommand {
    SuperPcCommand::new(
        CMD_PIC_VOLTMETER,
        0xAA,
        vec![0x00],
        Duration::from_millis(300),
    )
}

/// Parse a 2-byte big-endian PIC16F ADC response from `SUPER.PC` `0x59` (`V = raw / 45.0`).
pub fn parse_pic_voltmeter_response(payload: &[u8]) -> Result<f32, HalError> {
    if payload.len() >= 2 {
        let raw = u16::from_be_bytes([payload[0], payload[1]]);
        return Ok(f32::from(raw) / 45.0);
    }
    Err(HalError::Protocol("empty PIC voltmeter response".into()))
}

/// Build `SUPER.PC` `0x60` — switch PIC16F OBD-II relay multiplexer for K-Line and optional L-Line.
///
/// Payload layout:
/// - `[0]`: mode (`0x01` = K/L-Line mux)
/// - `[1]`: K-Line OBD pin (e.g. `1, 3, 7, 8, 11, 12, 13, 15`)
/// - `[2]`: L-Line OBD pin (`0x00` if unused, e.g. `15` for ISO 9141-2 L-Line)
pub fn cmd_set_relays(k_pin: u8, l_pin: Option<u8>) -> SuperPcCommand {
    let payload = vec![0x01, k_pin, l_pin.unwrap_or(0x00)];
    SuperPcCommand::new(CMD_PIC_RELAY, 0x00, payload, Duration::from_millis(300))
}

/// Build `SUPER.PC` `0x60` — switch PIC16F OBD-II relay multiplexer for a CAN pin pair.
///
/// Payload layout:
/// - `[0]`: mode (`0x02` = Dual-wire CAN mux)
/// - `[1]`: CAN_H OBD pin (`6` for HS-CAN, `3` for PSA LS/Comfort CAN)
/// - `[2]`: CAN_L OBD pin (`14` for HS-CAN, `8` for PSA LS/Comfort CAN)
pub fn cmd_set_can_relays(pins: CanPinPair) -> SuperPcCommand {
    let (can_h, can_l) = match pins {
        CanPinPair::Pins6And14 => (6, 14),
        CanPinPair::Pins3And8 => (3, 8),
        CanPinPair::Custom(h, l) => (h, l),
    };
    let payload = vec![0x02, can_h, can_l];
    SuperPcCommand::new(CMD_PIC_RELAY, 0x00, payload, Duration::from_millis(300))
}

/// Parse a firmware version response from `SUPER.PC` `0xFF`.
pub fn parse_firmware_version(payload: &[u8]) -> String {
    let end = payload
        .iter()
        .position(|&b| b == 0)
        .unwrap_or(payload.len());
    String::from_utf8_lossy(&payload[..end]).trim().to_string()
}

/// Parse a voltmeter response from `SUPER.PC` `0x0B` or `0x59`.
///
/// Supports both:
/// - 2-byte little-endian millivolts (`u16`, e.g. `12650` -> `12.65 V`), and
/// - ASCII decimal voltage strings (e.g. `b"12.65"` or `b"12.65V"`).
pub fn parse_voltmeter_response(payload: &[u8]) -> Result<f32, HalError> {
    if payload.len() == 2 {
        let mv = u16::from_le_bytes([payload[0], payload[1]]);
        return Ok(f32::from(mv) / 1000.0);
    }
    if payload.is_empty() {
        return Err(HalError::Protocol("empty voltmeter response".into()));
    }
    let text = String::from_utf8_lossy(payload);
    let trimmed = text.trim().trim_end_matches(['V', 'v', '\0']).trim();
    trimmed
        .parse::<f32>()
        .map_err(|e| HalError::Protocol(format!("invalid voltmeter payload {:?}: {}", trimmed, e)))
}

/// Build a 28-byte ASCII `C_*.68K` config descriptor for CAN (`C02`=pins 6/14, `C01`=pins 3/8,
/// `C04`=pins 1/9; `C2`=500k, `C1`=250k, `C0`=125k, `C3`=1000k, `C4`=50k).
pub fn build_68k_config_can_with_pins(channel: u8, baud: u32, pins: CanPinPair) -> Vec<u8> {
    let pin_code = match pins {
        CanPinPair::Pins6And14 => "C02",
        CanPinPair::Pins3And8 => "C01",
        CanPinPair::Custom(1, 9) => "C04",
        CanPinPair::Custom(3, 11) => "C03",
        CanPinPair::Custom(_, _) => "C02",
    };
    let baud_code = match baud {
        1_000_000 => "C3",
        500_000 => "C2",
        250_000 => "C1",
        125_000 => "C0",
        50_000 => "C4",
        _ => "C2",
    };
    format!("{:02X}0104{}+1KL{}NXX0000000000", channel, pin_code, baud_code).into_bytes()
}

/// Build a 28-byte ASCII `C_*.68K` config descriptor for CAN (`C02`=500k, `C01`=250k, `C03`=125k).
pub fn build_68k_config_can(channel: u8, baud: u32) -> Vec<u8> {
    let pins = match baud {
        250_000 | 125_000 => CanPinPair::Pins3And8,
        _ => CanPinPair::Pins6And14,
    };
    build_68k_config_can_with_pins(channel, baud, pins)
}

/// Build a 28-byte ASCII `C_*.68K` config descriptor for K-Line / PSA2 with exact OBD pin routing,
/// K/L drive mode (`KL` = K+L Pin 15, `K-` = K-Line only), and 3× firmware retries (`+3`).
///
/// Pin codes verified directly against `appli.com` (`0xFEB8B4`) and `GPC.FDB`:
/// `K10` = Pin 7, `K16` = Pin 11, `K11` = Pin 12, `K07` = Pin 13, `K41` = Pin 3.
pub fn build_68k_config_kline_full(
    channel: u8,
    k_pin: u8,
    drive_l_line: bool,
    proto_code: &str,
) -> Vec<u8> {
    let pin_code = match k_pin {
        7 => "K10",
        1 => "K40",
        2 => "K02",
        3 => "K41",
        6 => "K08",
        8 => "K42",
        9 => "K43",
        10 => "K14",
        11 => "K16",
        12 => "K11",
        13 => "K07",
        14 => "K19",
        _ => "K10",
    };
    let kl_mode = if drive_l_line { "KL" } else { "K-" };
    let proto = if proto_code.len() == 2 {
        proto_code
    } else {
        "K1"
    };
    format!("{:02X}0104{}+3{}{}NXX0000000000", channel, pin_code, kl_mode, proto).into_bytes()
}

/// Build a 28-byte ASCII `C_*.68K` config descriptor for K-Line / PSA2 with exact OBD pin routing.
pub fn build_68k_config_kline_with_pin(channel: u8, k_pin: u8, proto_code: &str) -> Vec<u8> {
    build_68k_config_kline_full(channel, k_pin, k_pin == 7, proto_code)
}

/// Build a 28-byte ASCII `C_*.68K` config descriptor for K-Line / PSA2.
pub fn build_68k_config_kline(channel: u8) -> Vec<u8> {
    build_68k_config_kline_with_pin(channel, 7, "K1")
}

/// Build the exact 106-byte `P_CanUds.pro` binary descriptor accepted by `APPLI_XS_Fuji_ V4.4.0`
/// via `SUPER.PC 0x16`, patched with the target `tx_id`, `rx_id`, and `pad_frames` flag.
pub fn build_can_uds_pro(tx_id: u32, rx_id: u32, extended_id: bool, pad_frames: bool) -> Vec<u8> {
    let mut b = Vec::with_capacity(112);
    // Timers: T[0]=250, T[1]=10, T[2]=25, T[3]=250, T[4]=0, T[5]=250, T[9]=10, T[10]=5000, T[12]=0
    for (id, ms) in [
        (0u8, 250u16),
        (1, 10),
        (2, 25),
        (3, 250),
        (4, 0),
        (5, 250),
        (9, 10),
        (10, 5000),
        (12, 0),
    ] {
        b.push(TLV_TAG_TIMER);
        b.push(id);
        b.extend_from_slice(&ms.to_le_bytes());
    }
    if extended_id {
        // 29-bit extended CAN IDs (Q tags)
        b.push(TLV_TAG_CAN_ID_29);
        b.push(0);
        b.extend_from_slice(&0u32.to_le_bytes());
        b.push(TLV_TAG_CAN_ID_29);
        b.push(1);
        b.extend_from_slice(&(tx_id & 0x1FFF_FFFF).to_le_bytes());
        b.push(TLV_TAG_CAN_ID_29);
        b.push(2);
        b.extend_from_slice(&(rx_id & 0x1FFF_FFFF).to_le_bytes());
        b.push(TLV_TAG_FLAG);
        b.push(0);
        b.extend_from_slice(&1u16.to_le_bytes());
    } else {
        // 11-bit standard CAN IDs (P[0]=0, P[1]=TX, P[2]=RX)
        b.push(TLV_TAG_CAN_ID_11);
        b.push(0);
        b.extend_from_slice(&0u16.to_le_bytes());
        b.push(TLV_TAG_CAN_ID_11);
        b.push(1);
        b.extend_from_slice(&((tx_id as u16) & 0x07FF).to_le_bytes());
        b.push(TLV_TAG_CAN_ID_11);
        b.push(2);
        b.extend_from_slice(&((rx_id as u16) & 0x07FF).to_le_bytes());
    }
    // Feature flags: f[1]=0, f[3]=padding, f[4..6]=0x0048
    for (id, val) in [
        (1u8, 0u16),
        (3, u16::from(pad_frames)),
        (4, 0x0048),
        (5, 0x0048),
        (6, 0x0048),
    ] {
        b.push(TLV_TAG_FLAG);
        b.push(id);
        b.extend_from_slice(&val.to_le_bytes());
    }
    // Command definitions (exact P_CanUds.pro trailer):
    // CU cmd=0x01 [V 00 FF 00, R 00 FF 00]
    b.extend_from_slice(&[
        0x43, 0x55, 0x00, 0x00, 0x01, 0x00, 0x56, 0x00, 0xFF, 0x00, 0x52, 0x00, 0xFF, 0x00,
    ]);
    // CT cmd=0x03 [V 00 FF 00, R 00 FF 00]
    b.extend_from_slice(&[
        0x43, 0x54, 0x00, 0x00, 0x03, 0x00, 0x56, 0x00, 0xFF, 0x00, 0x52, 0x00, 0xFF, 0x00,
    ]);
    // CU cmd=0xFF [V 00 FF 00]
    b.extend_from_slice(&[0x43, 0x55, 0x00, 0x00, 0xFF, 0x00, 0x56, 0x00, 0xFF, 0x00]);
    b
}

/// Exact 40x45-byte (1800 B) `P_5B.68K` table for ISO 14230 / ISO 9141-2 5-baud slow init
/// (`0xDD 0x01 [addr]` -> key bytes, `0xDD 0x02 [addr, 0xF1, ...req]` -> KWP2000 response).
const P_5B_68K_TEMPLATE: &str = concat!(
    "WDD011   60Mm-N------------------------------",
    "WDD011  300MM-N------------------------------",
    "WDD012    5Mm-N------------------------------",
    "WDD012   20MM-N------------------------------",
    "WDD013    0Mm-N------------------------------",
    "WDD013   20MM-N------------------------------",
    "WDD014   25Mm-N------------------------------",
    "WDD014   50MM-N------------------------------",
    "WDD015  300Mm-N------------------------------",
    "WDD015    5SM-N------------------------------",
    "PDD011    0Mm-N------------------------------",
    "PDD011   10MM-N------------------------------",
    "PDD011    0Mm-E------------------------------",
    "PDD011   20MM-E------------------------------",
    "PDD012    1Mm-N------------------------------",
    "PDD012  250MM-N------------------------------",
    "PDD012    0Mm-E------------------------------",
    "PDD012    1SM-E------------------------------",
    "PDD013    0Mm-N------------------------------",
    "PDD013   10MM-N------------------------------",
    "PDD013    0Mm-E------------------------------",
    "PDD013    5SM-E------------------------------",
    "PDD014    5Mm-N------------------------------",
    "PDD014    5SM-N------------------------------",
    "PDD014    0Mm-E------------------------------",
    "PDD014   20MM-E------------------------------",
    "CDD01---------1-E--1  1 -181N    5-----------",
    "CDD01-----------R-------1181N10400--------1--",
    "CDD01-----------R---  2 -181N10400-----------",
    "HDD02-----------E80------181N10400-----------",
    "TDD02-----------E--1  1 -181N10400-----------",
    "SDD02-----------E--1  2 -181N10400-----------",
    "DDD02-----------E--1  3+-181N10400-----------",
    "-DD02---------1-R--------181N10400--------1--",
    "HDD03-----------E80------181N10400-----------",
    "TDD03-----------EXX------181N10400-----------",
    "SDD03-----------EF1------181N10400-----------",
    "DDD03-----------E--1-----181N10400-----------",
    "-DD03---------1-R--------181N10400--------1--",
    "-DDFF--------------1-------------------------",
);

/// Exact 35x45-byte (1575 B) `P_FAST.68K` table for ISO 14230-2 KWP2000 Fast Init (25ms/25ms).
const P_FAST_68K_TEMPLATE: &str = concat!(
    "WDD015  300Mm-N------------------------------",
    "PDD011    5Mm-N------------------------------",
    "PDD011   10MM-N------------------------------",
    "PDD011    2Mm-E------------------------------",
    "PDD011   20MM-E------------------------------",
    "PDD012    1Mm-N------------------------------",
    "PDD012  250MM-N------------------------------",
    "PDD012    0Mm-E------------------------------",
    "PDD012    1SM-E------------------------------",
    "PDD013    1Mm-N------------------------------",
    "PDD013    5SM-N------------------------------",
    "PDD013    0Mm-E------------------------------",
    "PDD013    5SM-E------------------------------",
    "PDD014    5Mm-N------------------------------",
    "PDD014   10MM-N------------------------------",
    "PDD014    0Mm-E------------------------------",
    "PDD014   20MM-E------------------------------",
    "CDD01-   47MW--------------------------------",
    "CDD01-   24M0--------------------------------",
    "HDD01-----------E81------181N10400-----------",
    "TDD01-----------E--1  1 -181N10400-----------",
    "SDD01-----------E--1  2 -181N10400-----------",
    "DDD01-----------E81------181N10400-----------",
    "-DD01---------1-R--------181N10400--------1--",
    "HDD02-----------E80------181N10400-----------",
    "TDD02-----------E--1  1 -181N10400-----------",
    "SDD02-----------E--1  2 -181N10400-----------",
    "DDD02-----------E--1  3+-181N10400-----------",
    "-DD02---------1-R--------181N10400--------1--",
    "HDD03-----------E80------181N10400-----------",
    "TDD03-----------EXX------181N10400-----------",
    "SDD03-----------EF1------181N10400-----------",
    "DDD03-----------E--1-----181N10400-----------",
    "-DD03---------1-R--------181N10400--------1--",
    "-DDFF--------------1-------------------------",
);

/// Build the exact verified `.68K` timing/init protocol table for K-Line / PSA2.
pub fn build_68k_kline_table(_baud: u32, init: KLineInit) -> Vec<u8> {
    match init {
        KLineInit::Slow5Baud { address } => {
            let hex_addr = format!("{:02X}", address);
            P_5B_68K_TEMPLATE.replace("XX", &hex_addr).into_bytes()
        }
        KLineInit::FastInit | KLineInit::None => {
            P_FAST_68K_TEMPLATE.replace("XX", "10").into_bytes()
        }
    }
}

/// Decoded entry in a `.pro` binary TLV protocol descriptor.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum ProTlvEntry {
    /// `'T'` (`0x54`): 4 bytes `['T', id, u16_le]` — protocol timer in milliseconds.
    Timer { id: u8, ms: u16 },
    /// `'f'` (`0x66`): 4 bytes `['f', id, u16_le]` — feature flag (padding, flow control, sample point).
    Flag { id: u8, value: u16 },
    /// `'P'` (`0x50`): 4 bytes `['P', id, u16_le]` — 11-bit standard CAN arbitration ID.
    CanId11 { id: u8, can_id: u16 },
    /// `'Q'` (`0x51`): 6 bytes `['Q', id, u32_le]` — 29-bit extended CAN arbitration ID.
    CanId29 { id: u8, can_id: u32 },
    /// `'V'` (`0x56`): 4 bytes `['V', id, u16_le]` — CAN bus speed in kbps (500, 250, 125).
    BaudKbps { id: u8, kbps: u16 },
    /// `'R'` (`0x52`): 6 bytes `['R', id, u32_le]` — CAN acceptance filter mask.
    FilterMask { id: u8, mask: u32 },
    /// `"CU"` / `"CT"`: 2-byte channel header tag.
    ChannelHeader([u8; 2]),
}

/// Builder for ACTIA `.pro` binary TLV protocol descriptors downloaded via `SUPER.PC` cmd `0x16`.
#[derive(Debug, Clone, Default)]
pub struct ProTlvBuilder {
    buf: Vec<u8>,
}

impl ProTlvBuilder {
    pub fn new() -> Self {
        Self { buf: Vec::new() }
    }

    /// Append a 2-byte CAN channel header (`"CU"` for CAN/UDS or `"CT"` for CAN/Toyota).
    pub fn channel_header(mut self, tag: [u8; 2]) -> Self {
        self.buf.extend_from_slice(&tag);
        self
    }

    /// Append a `'T'` (`0x54`) timer record (4 bytes: `'T'`, `id`, `ms` LE16).
    pub fn timer(mut self, id: u8, ms: u16) -> Self {
        self.buf.push(TLV_TAG_TIMER);
        self.buf.push(id);
        self.buf.extend_from_slice(&ms.to_le_bytes());
        self
    }

    /// Append a `'f'` (`0x66`) feature flag record (4 bytes: `'f'`, `id`, `value` LE16).
    pub fn flag(mut self, id: u8, value: u16) -> Self {
        self.buf.push(TLV_TAG_FLAG);
        self.buf.push(id);
        self.buf.extend_from_slice(&value.to_le_bytes());
        self
    }

    /// Append a `'P'` (`0x50`) 11-bit CAN arbitration ID record (4 bytes: `'P'`, `id`, `can_id` LE16).
    pub fn can_id_11(mut self, id: u8, can_id: u16) -> Self {
        self.buf.push(TLV_TAG_CAN_ID_11);
        self.buf.push(id);
        self.buf.extend_from_slice(&(can_id & 0x07FF).to_le_bytes());
        self
    }

    /// Append a `'Q'` (`0x51`) 29-bit extended CAN arbitration ID record (6 bytes: `'Q'`, `id`, `can_id` LE32).
    pub fn can_id_29(mut self, id: u8, can_id: u32) -> Self {
        self.buf.push(TLV_TAG_CAN_ID_29);
        self.buf.push(id);
        self.buf
            .extend_from_slice(&(can_id & 0x1FFF_FFFF).to_le_bytes());
        self
    }

    /// Append a `'V'` (`0x56`) CAN speed record (4 bytes: `'V'`, `id`, `kbps` LE16).
    pub fn baud_kbps(mut self, id: u8, kbps: u16) -> Self {
        self.buf.push(TLV_TAG_BAUD_SPEED);
        self.buf.push(id);
        self.buf.extend_from_slice(&kbps.to_le_bytes());
        self
    }

    /// Append a `'R'` (`0x52`) CAN acceptance filter mask record (6 bytes: `'R'`, `id`, `mask` LE32).
    pub fn filter_mask(mut self, id: u8, mask: u32) -> Self {
        self.buf.push(TLV_TAG_FILTER_MASK);
        self.buf.push(id);
        self.buf.extend_from_slice(&mask.to_le_bytes());
        self
    }

    /// Build a complete PSA CAN ISO-TP `.pro` TLV descriptor for 500k / 250k / 125k baud,
    /// enforcing PSA's 81.25% sample point and configurable variable DLC (`pad_frames = false`
    /// for PSA KWP2000-on-CAN).
    pub fn for_can(
        baud: u32,
        tx_id: u32,
        rx_id: u32,
        extended_id: bool,
        pad_frames: bool,
    ) -> Result<Self, HalError> {
        let kbps: u16 = match baud {
            500_000 => 500,
            250_000 => 250,
            125_000 => 125,
            other => {
                return Err(HalError::Unsupported(format!(
                    "unsupported CAN baud rate {} (supported: 500000, 250000, 125000)",
                    other
                )));
            }
        };

        let mut b = Self::new()
            .channel_header(*b"CU")
            .baud_kbps(0x00, kbps)
            // Standard PSA ISO-TP timers (ms)
            .timer(TIMER_P2_MAX_MS, 250)
            .timer(TIMER_ST_MIN_MS, 10)
            .timer(TIMER_P2_STAR_MS, 1000)
            .timer(TIMER_S3_TESTER_PRESENT_MS, 5000)
            // Feature flags: padding/variable-DLC, ISO-TP flow control, extended ID, 81.25% sample point
            .flag(FLAG_PADDING_ENABLE, u16::from(pad_frames))
            .flag(FLAG_FLOW_CONTROL, 1)
            .flag(FLAG_EXTENDED_ID, u16::from(extended_id))
            .flag(FLAG_SAMPLE_POINT_PCT_X100, PSA_CAN_SAMPLE_POINT_X100);

        if extended_id {
            b = b
                .can_id_29(CAN_SLOT_TX, tx_id)
                .can_id_29(CAN_SLOT_RX, rx_id)
                .filter_mask(0x00, 0x1FFF_FFFF);
        } else {
            b = b
                .can_id_11(CAN_SLOT_TX, tx_id as u16)
                .can_id_11(CAN_SLOT_RX, rx_id as u16)
                .filter_mask(0x00, 0x0000_07FF);
        }

        Ok(b)
    }

    /// Consume the builder and return the raw `.pro` binary TLV bytes.
    pub fn build(self) -> Vec<u8> {
        self.buf
    }
}

/// Parse a `.pro` binary TLV buffer back into structured [`ProTlvEntry`] records.
pub fn parse_pro_tlv(bytes: &[u8]) -> Result<Vec<ProTlvEntry>, HalError> {
    let mut entries = Vec::new();
    let mut i = 0;
    while i < bytes.len() {
        match bytes[i] {
            b'C' if i + 1 < bytes.len() && (bytes[i + 1] == b'U' || bytes[i + 1] == b'T') => {
                entries.push(ProTlvEntry::ChannelHeader([bytes[i], bytes[i + 1]]));
                i += 2;
            }
            TLV_TAG_TIMER => {
                if i + 4 > bytes.len() {
                    return Err(HalError::Protocol("truncated 'T' TLV record".into()));
                }
                entries.push(ProTlvEntry::Timer {
                    id: bytes[i + 1],
                    ms: u16::from_le_bytes([bytes[i + 2], bytes[i + 3]]),
                });
                i += 4;
            }
            TLV_TAG_FLAG => {
                if i + 4 > bytes.len() {
                    return Err(HalError::Protocol("truncated 'f' TLV record".into()));
                }
                entries.push(ProTlvEntry::Flag {
                    id: bytes[i + 1],
                    value: u16::from_le_bytes([bytes[i + 2], bytes[i + 3]]),
                });
                i += 4;
            }
            TLV_TAG_CAN_ID_11 => {
                if i + 4 > bytes.len() {
                    return Err(HalError::Protocol("truncated 'P' TLV record".into()));
                }
                entries.push(ProTlvEntry::CanId11 {
                    id: bytes[i + 1],
                    can_id: u16::from_le_bytes([bytes[i + 2], bytes[i + 3]]),
                });
                i += 4;
            }
            TLV_TAG_CAN_ID_29 => {
                if i + 6 > bytes.len() {
                    return Err(HalError::Protocol("truncated 'Q' TLV record".into()));
                }
                entries.push(ProTlvEntry::CanId29 {
                    id: bytes[i + 1],
                    can_id: u32::from_le_bytes([
                        bytes[i + 2],
                        bytes[i + 3],
                        bytes[i + 4],
                        bytes[i + 5],
                    ]),
                });
                i += 6;
            }
            TLV_TAG_BAUD_SPEED => {
                if i + 4 > bytes.len() {
                    return Err(HalError::Protocol("truncated 'V' TLV record".into()));
                }
                entries.push(ProTlvEntry::BaudKbps {
                    id: bytes[i + 1],
                    kbps: u16::from_le_bytes([bytes[i + 2], bytes[i + 3]]),
                });
                i += 4;
            }
            TLV_TAG_FILTER_MASK => {
                if i + 6 > bytes.len() {
                    return Err(HalError::Protocol("truncated 'R' TLV record".into()));
                }
                entries.push(ProTlvEntry::FilterMask {
                    id: bytes[i + 1],
                    mask: u32::from_le_bytes([
                        bytes[i + 2],
                        bytes[i + 3],
                        bytes[i + 4],
                        bytes[i + 5],
                    ]),
                });
                i += 6;
            }
            other => {
                return Err(HalError::Protocol(format!(
                    "unknown .pro TLV tag 0x{:02X} at offset {}",
                    other, i
                )));
            }
        }
    }
    Ok(entries)
}
