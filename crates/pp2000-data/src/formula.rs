//! `CONVFORM` parameter scaling, bitfield extraction, formatting, and `STATES` enum lookup.
//!
//! Mirrors the `DSD.FDB` `PARAM` + `ADDDATA` + `CONVFORM` + `STATES` pipeline so raw ECU
//! response bytes are decoded into physical engineering values or discrete state labels.

use crate::DataError;
use serde::{Deserialize, Serialize};

/// Data encoding of a protocol parameter (`DSD.FDB` `PARAM.PARENCODING`).
#[derive(Debug, Clone, Copy, Serialize, Deserialize, PartialEq, Eq)]
pub enum ParamEncoding {
    /// Unsigned integer (`UNM`) with optional linear scaling.
    Unsigned,
    /// Two's-complement signed integer (`INT`) with optional linear scaling.
    Signed,
    /// ASCII text bytes (`ASCII`).
    Ascii,
    /// Packed Binary-Coded Decimal (`BCD`).
    Bcd,
    /// Raw hexadecimal string (`HEXA`).
    Hex,
}

/// Linear conversion formula (`y = raw * factor + offset`) and engineering unit.
#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
pub struct ConvForm {
    pub factor: f64,
    pub offset: f64,
    pub unit: Option<String>,
}

impl Default for ConvForm {
    fn default() -> Self {
        Self {
            factor: 1.0,
            offset: 0.0,
            unit: None,
        }
    }
}

/// Discrete state or range mapping (`DSD.FDB` `STATES`).
#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
pub struct StateEntry {
    pub exact_value: Option<i64>,
    pub min_value: Option<i64>,
    pub max_value: Option<i64>,
    pub label: String,
}

impl StateEntry {
    /// Convenience constructor for an exact discrete state.
    pub fn exact(value: i64, label: impl Into<String>) -> Self {
        Self {
            exact_value: Some(value),
            min_value: None,
            max_value: None,
            label: label.into(),
        }
    }

    /// Convenience constructor for an inclusive range state.
    pub fn range(min: i64, max: i64, label: impl Into<String>) -> Self {
        Self {
            exact_value: None,
            min_value: Some(min),
            max_value: Some(max),
            label: label.into(),
        }
    }

    /// Returns `true` if `raw` matches this state entry.
    pub fn matches(&self, raw: i64) -> bool {
        if let Some(exact) = self.exact_value {
            if raw == exact {
                return true;
            }
        }
        if let (Some(min), Some(max)) = (self.min_value, self.max_value) {
            if raw >= min && raw <= max {
                return true;
            }
        }
        false
    }
}

/// Complete parameter decoding specification.
#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
pub struct ParamSpec {
    pub name: String,
    /// Bit offset from start of the ECU response payload (0 = MSB of byte 0).
    pub bit_offset: usize,
    /// Length in bits (1..=64 for numeric; byte-aligned multiples of 8 for ASCII/BCD/Hex).
    pub bit_len: usize,
    /// `true` = Motorola / big-endian, `false` = Intel / little-endian.
    pub big_endian: bool,
    /// `true` = two's complement signed integer.
    pub signed: bool,
    pub encoding: ParamEncoding,
    pub conv_form: Option<ConvForm>,
    pub states: Vec<StateEntry>,
}

/// Decoded result from evaluating a [`ParamSpec`] against raw ECU bytes.
#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
pub enum DecodedValue {
    /// Scaled physical numeric value with optional engineering unit.
    Numeric {
        raw: i64,
        value: f64,
        unit: Option<String>,
    },
    /// Discrete state matched from `STATES`.
    State { raw: i64, label: String },
    /// Formatted text value (`ASCII`, `BCD`, or `HEX`).
    Text(String),
}

impl DecodedValue {
    /// Formats the decoded value for human display.
    pub fn display_string(&self) -> String {
        match self {
            DecodedValue::Numeric { value, unit, .. } => match unit {
                Some(u) if !u.is_empty() => format!("{value:.2} {u}"),
                _ => format!("{value:.2}"),
            },
            DecodedValue::State { label, .. } => label.clone(),
            DecodedValue::Text(s) => s.clone(),
        }
    }
}

/// Extracts a bitfield from `data` starting at `bit_offset` (0 = MSB of byte 0) with length `bit_len`.
///
/// - When `big_endian` is `true`, bits are read MSB-first across consecutive bytes.
/// - When `big_endian` is `false` and `bit_offset % 8 == 0` and `bit_len % 8 == 0`,
///   bytes are assembled in little-endian byte order; otherwise bits are extracted LSB-first.
/// - When `signed` is `true`, the extracted value is sign-extended from `bit_len` bits to `i64`.
pub fn extract_bits(
    data: &[u8],
    bit_offset: usize,
    bit_len: usize,
    big_endian: bool,
    signed: bool,
) -> Result<i64, DataError> {
    if bit_len == 0 || bit_len > 64 {
        return Err(DataError::InvalidFormat(format!(
            "bit_len must be 1..=64, got {bit_len}"
        )));
    }
    let total_bits = data.len() * 8;
    if bit_offset + bit_len > total_bits {
        return Err(DataError::TruncatedData {
            needed: (bit_offset + bit_len).div_ceil(8),
            actual: data.len(),
        });
    }

    let raw_u64: u64 = if big_endian {
        let mut acc = 0u64;
        for i in 0..bit_len {
            let abs_bit = bit_offset + i;
            let byte_idx = abs_bit / 8;
            let bit_in_byte = 7 - (abs_bit % 8);
            let bit = ((data[byte_idx] >> bit_in_byte) & 1) as u64;
            acc = (acc << 1) | bit;
        }
        acc
    } else if bit_offset % 8 == 0 && bit_len % 8 == 0 {
        let start_byte = bit_offset / 8;
        let num_bytes = bit_len / 8;
        let mut acc = 0u64;
        for b_idx in 0..num_bytes {
            acc |= (data[start_byte + b_idx] as u64) << (b_idx * 8);
        }
        acc
    } else {
        let mut acc = 0u64;
        for i in 0..bit_len {
            let abs_bit = bit_offset + i;
            let byte_idx = abs_bit / 8;
            let bit_in_byte = abs_bit % 8;
            let bit = ((data[byte_idx] >> bit_in_byte) & 1) as u64;
            acc |= bit << i;
        }
        acc
    };

    if signed && bit_len < 64 {
        let sign_bit = 1u64 << (bit_len - 1);
        if (raw_u64 & sign_bit) != 0 {
            let mask = !0u64 << bit_len;
            return Ok((raw_u64 | mask) as i64);
        }
    }

    Ok(raw_u64 as i64)
}

impl ParamSpec {
    /// Evaluates this parameter specification against raw ECU response bytes.
    pub fn evaluate(&self, data: &[u8]) -> Result<DecodedValue, DataError> {
        match self.encoding {
            ParamEncoding::Ascii => {
                let slice = extract_byte_slice(data, self.bit_offset, self.bit_len)?;
                let trimmed = match slice.iter().position(|&b| b == 0) {
                    Some(nul) => &slice[..nul],
                    None => slice,
                };
                Ok(DecodedValue::Text(
                    String::from_utf8_lossy(trimmed).trim_end().to_owned(),
                ))
            }
            ParamEncoding::Bcd => {
                let slice = extract_byte_slice(data, self.bit_offset, self.bit_len)?;
                let mut out = String::with_capacity(slice.len() * 2);
                for &b in slice {
                    let hi = (b >> 4) & 0x0F;
                    let lo = b & 0x0F;
                    out.push(nibble_to_char(hi));
                    out.push(nibble_to_char(lo));
                }
                Ok(DecodedValue::Text(out))
            }
            ParamEncoding::Hex => {
                let slice = extract_byte_slice(data, self.bit_offset, self.bit_len)?;
                Ok(DecodedValue::Text(hex::encode_upper(slice)))
            }
            ParamEncoding::Unsigned | ParamEncoding::Signed => {
                let is_signed = self.signed || self.encoding == ParamEncoding::Signed;
                let raw = extract_bits(
                    data,
                    self.bit_offset,
                    self.bit_len,
                    self.big_endian,
                    is_signed,
                )?;

                // Check discrete STATES first
                if let Some(state) = self.states.iter().find(|s| s.matches(raw)) {
                    return Ok(DecodedValue::State {
                        raw,
                        label: state.label.clone(),
                    });
                }

                let (factor, offset, unit) = match &self.conv_form {
                    Some(cf) => (cf.factor, cf.offset, cf.unit.clone()),
                    None => (1.0, 0.0, None),
                };

                let value = (raw as f64) * factor + offset;
                Ok(DecodedValue::Numeric { raw, value, unit })
            }
        }
    }
}

fn extract_byte_slice(data: &[u8], bit_offset: usize, bit_len: usize) -> Result<&[u8], DataError> {
    if bit_offset % 8 != 0 || bit_len % 8 != 0 {
        return Err(DataError::InvalidFormat(
            "ASCII/BCD/Hex parameters must be byte-aligned".into(),
        ));
    }
    let start = bit_offset / 8;
    let len = bit_len / 8;
    if start + len > data.len() {
        return Err(DataError::TruncatedData {
            needed: start + len,
            actual: data.len(),
        });
    }
    Ok(&data[start..start + len])
}

#[inline]
fn nibble_to_char(n: u8) -> char {
    if n < 10 {
        (b'0' + n) as char
    } else {
        (b'A' + (n - 10)) as char
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn bitfield_extraction_be_le_and_signed() {
        let data = [0x12, 0x34, 0xFF, 0xF6];
        // Big-endian 16-bit unsigned at bit 0 -> 0x1234
        assert_eq!(extract_bits(&data, 0, 16, true, false).unwrap(), 0x1234);
        // Little-endian 16-bit unsigned at bit 0 -> 0x3412
        assert_eq!(extract_bits(&data, 0, 16, false, false).unwrap(), 0x3412);
        // Big-endian 16-bit signed at bit 16 -> 0xFFF6 = -10
        assert_eq!(extract_bits(&data, 16, 16, true, true).unwrap(), -10);
        // Non-byte-aligned 4-bit nibble at bit 4 -> 0x2
        assert_eq!(extract_bits(&data, 4, 4, true, false).unwrap(), 0x2);
    }

    #[test]
    fn linear_scaling_coolant_and_rpm() {
        // OBD/PSA coolant temp: y = raw * 1.0 - 40.0 °C
        let coolant = ParamSpec {
            name: "COOLANT_TEMP".into(),
            bit_offset: 0,
            bit_len: 8,
            big_endian: true,
            signed: false,
            encoding: ParamEncoding::Unsigned,
            conv_form: Some(ConvForm {
                factor: 1.0,
                offset: -40.0,
                unit: Some("°C".into()),
            }),
            states: vec![],
        };
        let res = coolant.evaluate(&[130]).unwrap();
        assert_eq!(
            res,
            DecodedValue::Numeric {
                raw: 130,
                value: 90.0,
                unit: Some("°C".into()),
            }
        );
        assert_eq!(res.display_string(), "90.00 °C");

        // Engine RPM: y = raw * 0.25 rpm (0x0C80 = 3200 -> 800 rpm)
        let rpm = ParamSpec {
            name: "ENGINE_RPM".into(),
            bit_offset: 0,
            bit_len: 16,
            big_endian: true,
            signed: false,
            encoding: ParamEncoding::Unsigned,
            conv_form: Some(ConvForm {
                factor: 0.25,
                offset: 0.0,
                unit: Some("rpm".into()),
            }),
            states: vec![],
        };
        assert_eq!(
            rpm.evaluate(&[0x0C, 0x80]).unwrap(),
            DecodedValue::Numeric {
                raw: 3200,
                value: 800.0,
                unit: Some("rpm".into()),
            }
        );
    }

    #[test]
    fn states_enum_and_text_formats() {
        let mode = ParamSpec {
            name: "WORKING_MODE".into(),
            bit_offset: 0,
            bit_len: 8,
            big_endian: true,
            signed: false,
            encoding: ParamEncoding::Unsigned,
            conv_form: None,
            states: vec![
                StateEntry::exact(0x00, "Normal"),
                StateEntry::exact(0x01, "Economy Mode"),
                StateEntry::range(0x02, 0x05, "Factory / Showroom"),
            ],
        };
        assert_eq!(
            mode.evaluate(&[0x01]).unwrap(),
            DecodedValue::State {
                raw: 1,
                label: "Economy Mode".into(),
            }
        );
        assert_eq!(
            mode.evaluate(&[0x04]).unwrap(),
            DecodedValue::State {
                raw: 4,
                label: "Factory / Showroom".into(),
            }
        );

        let vin = ParamSpec {
            name: "VIN".into(),
            bit_offset: 0,
            bit_len: 40,
            big_endian: true,
            signed: false,
            encoding: ParamEncoding::Ascii,
            conv_form: None,
            states: vec![],
        };
        assert_eq!(
            vin.evaluate(b"VF32D").unwrap(),
            DecodedValue::Text("VF32D".into())
        );

        let bcd = ParamSpec {
            name: "DATE".into(),
            bit_offset: 0,
            bit_len: 16,
            big_endian: true,
            signed: false,
            encoding: ParamEncoding::Bcd,
            conv_form: None,
            states: vec![],
        };
        assert_eq!(
            bcd.evaluate(&[0x20, 0x26]).unwrap(),
            DecodedValue::Text("2026".into())
        );

        let hex_param = ParamSpec {
            name: "SW_VER".into(),
            bit_offset: 0,
            bit_len: 16,
            big_endian: true,
            signed: false,
            encoding: ParamEncoding::Hex,
            conv_form: None,
            states: vec![],
        };
        assert_eq!(
            hex_param.evaluate(&[0xAB, 0xCD]).unwrap(),
            DecodedValue::Text("ABCD".into())
        );
    }
}
