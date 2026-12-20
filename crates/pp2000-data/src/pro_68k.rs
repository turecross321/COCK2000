//! Parsers for ACTIA VCI protocol and configuration descriptors (`.68K` and `.pro`).
//!
//! - `C_*.68K` / `C_*.pro`: 28-byte ASCII VCI channel/bus config descriptors (`SUPER.PC` cmd `0x05`).
//! - `P_*.68K`: N × 45-byte fixed-width ASCII timing/init tables for K-Line/PSA2/KWP2000 (`SUPER.PC` cmd `0x04`).
//! - `P_*.pro`: Compact binary TLV descriptors for CAN/ISO-TP/UDS (`SUPER.PC` cmd `0x16`).

use crate::DataError;
use serde::{Deserialize, Serialize};

/// Fixed record width of `P_*.68K` ASCII timing tables.
pub const RECORD_68K_LEN: usize = 45;

/// Fixed width of `C_*.68K` ASCII config descriptors.
pub const CONFIG_68K_LEN: usize = 28;

/// Parsed 28-byte ASCII config descriptor (`C_Conf.68K`, `C_CANTOY.68K`).
#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
pub struct Config68k {
    /// 2-char hex channel code (e.g., `"FF"` for CAN, `"DD"` for K-Line).
    pub channel: String,
    /// 2-char revision (e.g., `"01"`).
    pub revision: String,
    /// 2-char mode (e.g., `"02"`, `"04"`).
    pub mode: String,
    /// 3-char bus code (e.g., `"C02"` = CAN 500k/250k, `"K--"` = K-Line).
    pub bus_code: String,
    /// Remaining electrical/multiplexer flags.
    pub flags: String,
    /// Full raw 28-char ASCII string.
    pub raw: String,
}

impl Config68k {
    /// Parses a 28-byte ASCII `C_*.68K` config descriptor.
    pub fn parse(bytes: &[u8]) -> Result<Self, DataError> {
        let trimmed = trim_ascii_whitespace(bytes);
        if trimmed.len() < CONFIG_68K_LEN {
            return Err(DataError::TruncatedData {
                needed: CONFIG_68K_LEN,
                actual: trimmed.len(),
            });
        }
        let s = std::str::from_utf8(&trimmed[..CONFIG_68K_LEN]).map_err(|source| {
            DataError::InvalidUtf8 { offset: 0, source }
        })?;
        Ok(Self {
            channel: s[0..2].to_owned(),
            revision: s[2..4].to_owned(),
            mode: s[4..6].to_owned(),
            bus_code: s[6..9].to_owned(),
            flags: s[9..28].to_owned(),
            raw: s.to_owned(),
        })
    }
}

/// A single 45-byte ASCII record inside a `P_*.68K` protocol descriptor.
#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
pub struct Record68k {
    pub index: usize,
    pub raw: String,
    /// Detected baud rate if this record configures UART framing (e.g., `181N10400` -> `Some(10400)`).
    pub baud_rate: Option<u32>,
    /// Timing label if present (e.g. `"W1"`, `"W5"`, `"P1"`, `"P2"`, `"P3"`, `"P4"`).
    pub timing_label: Option<String>,
    /// Numeric value extracted from timing records, if any.
    pub timing_value: Option<u32>,
    /// Timing unit (`'M'` = milliseconds, `'S'` = seconds) if present.
    pub timing_unit: Option<char>,
}

/// Parsed `P_*.68K` K-Line/PSA2/KWP2000 protocol descriptor.
#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
pub struct Protocol68k {
    pub records: Vec<Record68k>,
}

impl Protocol68k {
    /// Parses a `P_*.68K` buffer consisting of N × 45-byte ASCII records.
    /// Trailing CR/LF or NUL padding after the last complete 45-byte record is ignored.
    pub fn parse(bytes: &[u8]) -> Result<Self, DataError> {
        if bytes.len() < RECORD_68K_LEN {
            return Err(DataError::TruncatedData {
                needed: RECORD_68K_LEN,
                actual: bytes.len(),
            });
        }
        let usable_len = (bytes.len() / RECORD_68K_LEN) * RECORD_68K_LEN;
        let remainder = &bytes[usable_len..];
        if !remainder.iter().all(|&b| b == 0 || b == b'\r' || b == b'\n' || b == b' ') {
            return Err(DataError::InvalidFormat(format!(
                "P_*.68K length {} is not a multiple of {RECORD_68K_LEN}",
                bytes.len()
            )));
        }

        let mut records = Vec::with_capacity(usable_len / RECORD_68K_LEN);
        for (idx, chunk) in bytes[..usable_len].chunks_exact(RECORD_68K_LEN).enumerate() {
            let raw = String::from_utf8_lossy(chunk).into_owned();
            let baud_rate = extract_68k_baud(&raw);
            let (timing_label, timing_value, timing_unit) = extract_68k_timing(&raw);
            records.push(Record68k {
                index: idx,
                raw,
                baud_rate,
                timing_label,
                timing_value,
                timing_unit,
            });
        }

        Ok(Self { records })
    }

    /// Returns all distinct baud rates configured across the descriptor (e.g., `[5, 10400]`).
    pub fn baud_rates(&self) -> Vec<u32> {
        let mut out = Vec::new();
        for rec in &self.records {
            if let Some(b) = rec.baud_rate {
                if !out.contains(&b) {
                    out.push(b);
                }
            }
        }
        out
    }
}

/// Extracts UART framing baud rate from tokens like `181N    5`, `181N10400`, `181N 9600`, `181N19200`.
fn extract_68k_baud(raw: &str) -> Option<u32> {
    let bytes = raw.as_bytes();
    for i in 0..bytes.len().saturating_sub(4) {
        if bytes[i].is_ascii_digit()
            && bytes[i + 1] == b'8'
            && bytes[i + 2].is_ascii_digit()
            && matches!(bytes[i + 3], b'N' | b'E' | b'O')
        {
            let rest = raw[i + 4..].trim_start();
            let digits: String = rest.chars().take_while(|c| c.is_ascii_digit()).collect();
            if let Ok(baud) = digits.parse::<u32>() {
                return Some(baud);
            }
        }
    }
    None
}

/// Extracts timing records such as `W1 ... 20M`, `P2 ... 50M`, `P3 ... 5S`.
fn extract_68k_timing(raw: &str) -> (Option<String>, Option<u32>, Option<char>) {
    let tokens: Vec<&str> = raw.split_whitespace().collect();
    let mut label = None;
    let mut value = None;
    let mut unit = None;

    for &tok in &tokens {
        if label.is_none()
            && tok.len() == 2
            && (tok.starts_with('W') || tok.starts_with('P'))
            && tok.as_bytes()[1].is_ascii_digit()
        {
            label = Some(tok.to_owned());
            continue;
        }
        if value.is_none() && tok.len() >= 2 {
            let last = tok.as_bytes()[tok.len() - 1] as char;
            if last == 'M' || last == 'S' {
                if let Ok(v) = tok[..tok.len() - 1].parse::<u32>() {
                    value = Some(v);
                    unit = Some(last);
                }
            }
        }
    }

    (label, value, unit)
}

/// Binary TLV record inside an ACTIA `P_*.pro` CAN/UDS protocol descriptor.
#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
pub enum ProRecord {
    /// `'T'` (`0x54`, 4 bytes): Protocol timer in milliseconds.
    Timer { id: u8, value_ms: u16 },
    /// `'f'` (`0x66`, 4 bytes): Feature flags (padding, flow control, extended addressing).
    Flag { id: u8, value: u16 },
    /// `'P'` (`0x50`, 4 bytes): 11-bit CAN arbitration ID.
    CanId11 { id: u8, can_id: u16 },
    /// `'Q'` (`0x51`, 6 bytes): 29-bit extended CAN arbitration ID.
    CanId29 { id: u8, can_id: u32 },
    /// `"CU"` (`0x43 0x55`, 4 bytes): CAN UDS / channel unit descriptor.
    ChannelCu { param1: u8, param2: u8 },
    /// `"CT"` (`0x43 0x54`, 4 bytes): CAN transport / timing channel descriptor.
    ChannelCt { param1: u8, param2: u8 },
    /// `'V'` (`0x56`, 4 bytes): Value / version / filter parameter.
    Value { id: u8, value: u16 },
    /// `'R'` (`0x52`, 4 bytes): Range / mask / receive parameter.
    Range { id: u8, value: u16 },
    /// Unrecognized tag byte preserved for forward compatibility.
    Unknown { tag: u8, payload: Vec<u8> },
}

/// Parsed ACTIA binary `P_*.pro` protocol descriptor.
#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
pub struct ProtocolPro {
    pub records: Vec<ProRecord>,
}

impl ProtocolPro {
    /// Parses a compact binary TLV `P_*.pro` buffer.
    pub fn parse(bytes: &[u8]) -> Result<Self, DataError> {
        let mut records = Vec::new();
        let mut i = 0;

        while i < bytes.len() {
            match bytes[i] {
                b'T' => {
                    ensure_len(bytes, i, 4)?;
                    let id = bytes[i + 1];
                    let value_ms = u16::from_le_bytes([bytes[i + 2], bytes[i + 3]]);
                    records.push(ProRecord::Timer { id, value_ms });
                    i += 4;
                }
                b'f' => {
                    ensure_len(bytes, i, 4)?;
                    let id = bytes[i + 1];
                    let value = u16::from_le_bytes([bytes[i + 2], bytes[i + 3]]);
                    records.push(ProRecord::Flag { id, value });
                    i += 4;
                }
                b'P' => {
                    ensure_len(bytes, i, 4)?;
                    let id = bytes[i + 1];
                    let can_id = u16::from_le_bytes([bytes[i + 2], bytes[i + 3]]);
                    records.push(ProRecord::CanId11 { id, can_id });
                    i += 4;
                }
                b'Q' => {
                    ensure_len(bytes, i, 6)?;
                    let id = bytes[i + 1];
                    let can_id = u32::from_le_bytes([
                        bytes[i + 2],
                        bytes[i + 3],
                        bytes[i + 4],
                        bytes[i + 5],
                    ]);
                    records.push(ProRecord::CanId29 { id, can_id });
                    i += 6;
                }
                b'C' if i + 1 < bytes.len() && bytes[i + 1] == b'U' => {
                    ensure_len(bytes, i, 4)?;
                    records.push(ProRecord::ChannelCu {
                        param1: bytes[i + 2],
                        param2: bytes[i + 3],
                    });
                    i += 4;
                }
                b'C' if i + 1 < bytes.len() && bytes[i + 1] == b'T' => {
                    ensure_len(bytes, i, 4)?;
                    records.push(ProRecord::ChannelCt {
                        param1: bytes[i + 2],
                        param2: bytes[i + 3],
                    });
                    i += 4;
                }
                b'V' => {
                    ensure_len(bytes, i, 4)?;
                    let id = bytes[i + 1];
                    let value = u16::from_le_bytes([bytes[i + 2], bytes[i + 3]]);
                    records.push(ProRecord::Value { id, value });
                    i += 4;
                }
                b'R' => {
                    ensure_len(bytes, i, 4)?;
                    let id = bytes[i + 1];
                    let value = u16::from_le_bytes([bytes[i + 2], bytes[i + 3]]);
                    records.push(ProRecord::Range { id, value });
                    i += 4;
                }
                0x00 => {
                    // Trailing zero padding
                    i += 1;
                }
                other => {
                    let take = (bytes.len() - i - 1).min(3);
                    let payload = bytes[i + 1..i + 1 + take].to_vec();
                    records.push(ProRecord::Unknown {
                        tag: other,
                        payload,
                    });
                    i += 1 + take;
                }
            }
        }

        Ok(Self { records })
    }

    /// Look up a timer (`'T'`) value in milliseconds by ID.
    pub fn timer(&self, target_id: u8) -> Option<u16> {
        self.records.iter().find_map(|r| match *r {
            ProRecord::Timer { id, value_ms } if id == target_id => Some(value_ms),
            _ => None,
        })
    }

    /// Look up a feature flag (`'f'`) value by ID.
    pub fn flag(&self, target_id: u8) -> Option<u16> {
        self.records.iter().find_map(|r| match *r {
            ProRecord::Flag { id, value } if id == target_id => Some(value),
            _ => None,
        })
    }

    /// Returns all 11-bit CAN IDs (`'P'`) as `(id, can_id)`.
    pub fn can_ids_11(&self) -> Vec<(u8, u16)> {
        self.records
            .iter()
            .filter_map(|r| match *r {
                ProRecord::CanId11 { id, can_id } => Some((id, can_id)),
                _ => None,
            })
            .collect()
    }

    /// Returns all 29-bit extended CAN IDs (`'Q'`) as `(id, can_id)`.
    pub fn can_ids_29(&self) -> Vec<(u8, u32)> {
        self.records
            .iter()
            .filter_map(|r| match *r {
                ProRecord::CanId29 { id, can_id } => Some((id, can_id)),
                _ => None,
            })
            .collect()
    }
}

fn ensure_len(bytes: &[u8], offset: usize, needed: usize) -> Result<(), DataError> {
    if offset + needed > bytes.len() {
        return Err(DataError::TruncatedData {
            needed: offset + needed,
            actual: bytes.len(),
        });
    }
    Ok(())
}

fn trim_ascii_whitespace(bytes: &[u8]) -> &[u8] {
    let mut start = 0;
    let mut end = bytes.len();
    while start < end && bytes[start].is_ascii_whitespace() {
        start += 1;
    }
    while end > start && (bytes[end - 1].is_ascii_whitespace() || bytes[end - 1] == 0) {
        end -= 1;
    }
    &bytes[start..end]
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn parse_config_68k_can_and_kline() {
        let can = Config68k::parse(b"FF0102C02+3KLC2NXX0000000000").unwrap();
        assert_eq!(can.channel, "FF");
        assert_eq!(can.revision, "01");
        assert_eq!(can.mode, "02");
        assert_eq!(can.bus_code, "C02");

        let kline = Config68k::parse(b"DD0104K--+1KL--NXX0000000000").unwrap();
        assert_eq!(kline.channel, "DD");
        assert_eq!(kline.bus_code, "K--");
    }

    #[test]
    fn parse_protocol_68k_45_byte_records() {
        let mut buf = Vec::new();
        let rec1 = format!("{:<45}", "INIT 181N    5 SLOW_INIT");
        let rec2 = format!("{:<45}", "COMM 181N10400 KWP2000");
        let rec3 = format!("{:<45}", "TIME W1 300M P2 50M");
        assert_eq!(rec1.len(), 45);
        assert_eq!(rec2.len(), 45);
        assert_eq!(rec3.len(), 45);
        buf.extend_from_slice(rec1.as_bytes());
        buf.extend_from_slice(rec2.as_bytes());
        buf.extend_from_slice(rec3.as_bytes());

        let proto = Protocol68k::parse(&buf).expect("parse 68K");
        assert_eq!(proto.records.len(), 3);
        assert_eq!(proto.baud_rates(), vec![5, 10400]);
        assert_eq!(proto.records[2].timing_label.as_deref(), Some("W1"));
        assert_eq!(proto.records[2].timing_value, Some(300));
        assert_eq!(proto.records[2].timing_unit, Some('M'));
    }

    #[test]
    fn parse_protocol_pro_binary_tlv() {
        let mut raw = Vec::new();
        // 'T' id=0 val=250ms
        raw.extend_from_slice(&[b'T', 0x00, 0xFA, 0x00]);
        // 'f' id=1 val=0x0001
        raw.extend_from_slice(&[b'f', 0x01, 0x01, 0x00]);
        // 'P' id=1 can_id=0x06A7 (TX)
        raw.extend_from_slice(&[b'P', 0x01, 0xA7, 0x06]);
        // 'P' id=2 can_id=0x0687 (RX)
        raw.extend_from_slice(&[b'P', 0x02, 0x87, 0x06]);
        // 'Q' id=1 can_id=0x18DA06A0
        raw.push(b'Q');
        raw.push(0x01);
        raw.extend_from_slice(&0x18DA_06A0u32.to_le_bytes());
        // "CU", "CT", 'V', 'R'
        raw.extend_from_slice(&[b'C', b'U', 0x01, 0x02]);
        raw.extend_from_slice(&[b'C', b'T', 0x03, 0x04]);
        raw.extend_from_slice(&[b'V', 0x02, 0x10, 0x00]);
        raw.extend_from_slice(&[b'R', 0x03, 0xFF, 0x07]);

        let pro = ProtocolPro::parse(&raw).expect("parse .pro");
        assert_eq!(pro.records.len(), 9);
        assert_eq!(pro.timer(0), Some(250));
        assert_eq!(pro.flag(1), Some(1));
        assert_eq!(pro.can_ids_11(), vec![(1, 0x06A7), (2, 0x0687)]);
        assert_eq!(pro.can_ids_29(), vec![(1, 0x18DA_06A0)]);
        assert_eq!(
            pro.records[5],
            ProRecord::ChannelCu {
                param1: 1,
                param2: 2
            }
        );
        assert_eq!(
            pro.records[6],
            ProRecord::ChannelCt {
                param1: 3,
                param2: 4
            }
        );
        assert_eq!(pro.records[7], ProRecord::Value { id: 2, value: 0x0010 });
        assert_eq!(pro.records[8], ProRecord::Range { id: 3, value: 0x07FF });
    }
}
