//! PSA **DAM / OPR / RPO** build-date and factory plant decoder.
//!
//! Every Peugeot, Citroën, and DS vehicle carries an OPR (*Organisation Pièces de Rechange*)
//! or DAM (*Date d'Application de Modification*) code on the tire-pressure / door-jamb sticker:
//! - **5-digit OPR** (e.g. `11320`): day counter where `00001` = **1976-11-09**.
//! - **7-character DAM** (e.g. `1132089` or `11320CJ`): 5-digit OPR followed by a 2-character
//!   PSA factory assembly plant code.

use crate::error::CoreError;
use serde::{Deserialize, Serialize};

/// Days from Unix epoch (`1970-01-01`) to PSA OPR day 0 (`1976-11-08`).
///
/// Day 1 (`OPR 00001`) is `1976-11-09` = `OPR_EPOCH_DAY_ZERO + 1`.
const OPR_EPOCH_DAY_ZERO: i64 = days_from_civil(1976, 11, 8);

/// Metadata for a PSA / Stellantis assembly plant.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub struct FactoryInfo {
    pub code: &'static str,
    pub name: &'static str,
    pub country: &'static str,
}

/// Decoded PSA DAM / OPR manufacturing information.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct DamInfo {
    pub raw_input: String,
    pub opr: u32,
    pub opr_formatted: String,
    pub year: i32,
    pub month: u8,
    pub day: u8,
    /// ISO-8601 date string (`YYYY-MM-DD`).
    pub manufacture_date: String,
    pub factory_code: Option<String>,
    pub factory_name: Option<String>,
    pub factory_country: Option<String>,
    /// Approximate PSA electrical architecture era for this build date.
    pub estimated_architecture: String,
}

/// Complete PSA / Stellantis factory plant table.
pub const PSA_FACTORIES: &[FactoryInfo] = &[
    FactoryInfo { code: "81", name: "Poissy", country: "France" },
    FactoryInfo { code: "82", name: "Villaverde (Madrid)", country: "Spain" },
    FactoryInfo { code: "83", name: "Ryton", country: "United Kingdom" },
    FactoryInfo { code: "84", name: "Mangualde", country: "Portugal" },
    FactoryInfo { code: "85", name: "Vesoul", country: "France" },
    FactoryInfo { code: "88", name: "Mulhouse", country: "France" },
    FactoryInfo { code: "89", name: "Sochaux", country: "France" },
    FactoryInfo { code: "76", name: "Trnava", country: "Slovakia" },
    FactoryInfo { code: "FV", name: "Trnava", country: "Slovakia" },
    FactoryInfo { code: "77", name: "El Palomar (Buenos Aires)", country: "Argentina" },
    FactoryInfo { code: "78", name: "Porto Real", country: "Brazil" },
    FactoryInfo { code: "79", name: "Wuhan", country: "China" },
    FactoryInfo { code: "80", name: "Vigo", country: "Spain" },
    FactoryInfo { code: "CA", name: "Aulnay-sous-Bois", country: "France" },
    FactoryInfo { code: "CJ", name: "Rennes-la-Janais", country: "France" },
    FactoryInfo { code: "FL", name: "Mangualde", country: "Portugal" },
    FactoryInfo { code: "U4", name: "Sevelsud (Val di Sangro)", country: "Italy" },
    FactoryInfo { code: "U5", name: "Vigo", country: "Spain" },
    FactoryInfo { code: "U6", name: "Sevel (Atessa)", country: "Italy" },
    FactoryInfo { code: "U7", name: "Heuliez (Cerizay)", country: "France" },
    FactoryInfo { code: "U8", name: "Sevelnord (Hordain)", country: "France" },
    FactoryInfo { code: "U9", name: "Mangualde", country: "Portugal" },
    FactoryInfo { code: "61", name: "Kolin (TPCA)", country: "Czech Republic" },
    FactoryInfo { code: "8A", name: "Kaluga", country: "Russia" },
    FactoryInfo { code: "8C", name: "Kolin (TPCA)", country: "Czech Republic" },
    FactoryInfo { code: "8E", name: "Bursa (Tofas)", country: "Turkey" },
    FactoryInfo { code: "75", name: "Kenitra", country: "Morocco" },
    FactoryInfo { code: "UW", name: "Luton / Ellesmere Port", country: "United Kingdom" },
    FactoryInfo { code: "UX", name: "Rüsselsheim", country: "Germany" },
    FactoryInfo { code: "UZ", name: "Zaragoza", country: "Spain" },
];

/// Look up a 2-character PSA factory code (case-insensitive).
pub fn lookup_factory(code: &str) -> Option<FactoryInfo> {
    let norm = code.trim().to_ascii_uppercase();
    PSA_FACTORIES.iter().copied().find(|f| f.code == norm)
}

/// Decode a PSA OPR (4 or 5 digits, e.g. `"11320"`) or 7-character DAM (`"1132089"`, `"11320CJ"`).
pub fn decode_dam(input: &str) -> Result<DamInfo, CoreError> {
    let cleaned: String = input
        .chars()
        .filter(|c| !c.is_whitespace() && *c != '-' && *c != '_')
        .collect::<String>()
        .to_ascii_uppercase();

    if cleaned.is_empty() {
        return Err(CoreError::InvalidDam("empty input".into()));
    }

    let (opr_str, factory_code) = match cleaned.len() {
        4 | 5 => {
            if !cleaned.chars().all(|c| c.is_ascii_digit()) {
                return Err(CoreError::InvalidDam(format!(
                    "expected 4 or 5 numeric OPR digits, got '{input}'"
                )));
            }
            (cleaned.as_str(), None)
        }
        7 => {
            let (left, right) = cleaned.split_at(5);
            if !left.chars().all(|c| c.is_ascii_digit()) {
                return Err(CoreError::InvalidDam(format!(
                    "first 5 characters of DAM must be numeric OPR digits, got '{input}'"
                )));
            }
            if !right.chars().all(|c| c.is_ascii_alphanumeric()) {
                return Err(CoreError::InvalidDam(format!(
                    "factory code must be 2 alphanumeric characters, got '{right}'"
                )));
            }
            (left, Some(right.to_string()))
        }
        _ => {
            return Err(CoreError::InvalidDam(format!(
                "expected 4-5 digit OPR or 7-char DAM, got {} chars ('{input}')",
                cleaned.len()
            )));
        }
    };

    let opr: u32 = opr_str
        .parse()
        .map_err(|_| CoreError::InvalidDam(format!("invalid OPR number '{opr_str}'")))?;

    if opr == 0 {
        return Err(CoreError::InvalidDam(
            "OPR must be >= 00001 (1976-11-09)".into(),
        ));
    }

    let unix_days = OPR_EPOCH_DAY_ZERO + i64::from(opr);
    let (year, month, day) = civil_from_days(unix_days);
    let manufacture_date = format!("{year:04}-{month:02}-{day:02}");

    let factory_info = factory_code.as_deref().and_then(lookup_factory);
    let estimated_architecture = estimate_psa_architecture(year).to_string();

    Ok(DamInfo {
        raw_input: input.trim().to_string(),
        opr,
        opr_formatted: format!("{opr:05}"),
        year,
        month,
        day,
        manufacture_date,
        factory_code,
        factory_name: factory_info.map(|f| f.name.to_string()),
        factory_country: factory_info.map(|f| f.country.to_string()),
        estimated_architecture,
    })
}

/// Encode a calendar date (`year`, `month`, `day`) back into a PSA OPR day number.
pub fn encode_opr(year: i32, month: u8, day: u8) -> Result<u32, CoreError> {
    if !(1..=12).contains(&month) || !(1..=31).contains(&day) {
        return Err(CoreError::InvalidDate(format!(
            "{year:04}-{month:02}-{day:02}"
        )));
    }
    let days = days_from_civil(year, month, day);
    // Round-trip validate calendar day (catches e.g. Feb 30).
    let (ry, rm, rd) = civil_from_days(days);
    if ry != year || rm != month || rd != day {
        return Err(CoreError::InvalidDate(format!(
            "{year:04}-{month:02}-{day:02}"
        )));
    }
    let opr = days - OPR_EPOCH_DAY_ZERO;
    if !(1..=99999).contains(&opr) {
        return Err(CoreError::InvalidDate(format!(
            "date {year:04}-{month:02}-{day:02} is outside PSA OPR range (1976-11-09..)"
        )));
    }
    Ok(opr as u32)
}

fn estimate_psa_architecture(year: i32) -> &'static str {
    match year {
        ..=1999 => "Legacy K-Line / PSA2",
        2000..=2004 => "VAN / CAN (K-Line Mux)",
        2005..=2010 => "Full CAN 2004 (AEE2004)",
        2011..=2019 => "CAN 2010 / EMP2 (AEE2010 / UDS)",
        2020.. => "EMP2 / CMP / STLA (UDS + SGW / DoIP)",
    }
}

/// Howard Hinnant's proleptic Gregorian algorithm: civil date -> days since 1970-01-01.
const fn days_from_civil(year: i32, month: u8, day: u8) -> i64 {
    let y = (year as i64) - if month <= 2 { 1 } else { 0 };
    let era = if y >= 0 { y } else { y - 399 } / 400;
    let yoe = (y - era * 400) as u64; // [0, 399]
    let m = month as u64;
    let d = day as u64;
    let doy = (153 * (if m > 2 { m - 3 } else { m + 9 }) + 2) / 5 + d - 1; // [0, 365]
    let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy; // [0, 146096]
    era * 146_097 + (doe as i64) - 719_468
}

/// Howard Hinnant's proleptic Gregorian algorithm: days since 1970-01-01 -> (year, month, day).
const fn civil_from_days(z: i64) -> (i32, u8, u8) {
    let z = z + 719_468;
    let era = if z >= 0 { z } else { z - 146_096 } / 146_097;
    let doe = (z - era * 146_097) as u64; // [0, 146096]
    let yoe = (doe - doe / 1460 + doe / 36_524 - doe / 146_096) / 365; // [0, 399]
    let y = (yoe as i64) + era * 400;
    let doy = doe - (365 * yoe + yoe / 4 - yoe / 100); // [0, 365]
    let mp = (5 * doy + 2) / 153; // [0, 11]
    let d = doy - (153 * mp + 2) / 5 + 1; // [1, 31]
    let m = if mp < 10 { mp + 3 } else { mp - 9 }; // [1, 12]
    let year = (y + if m <= 2 { 1 } else { 0 }) as i32;
    (year, m as u8, d as u8)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn decode_opr_epoch_day_one() {
        let info = decode_dam("00001").unwrap();
        assert_eq!(info.opr, 1);
        assert_eq!(info.opr_formatted, "00001");
        assert_eq!(info.manufacture_date, "1976-11-09");
        assert_eq!(info.year, 1976);
        assert_eq!(info.month, 11);
        assert_eq!(info.day, 9);
        assert_eq!(info.factory_code, None);
    }

    #[test]
    fn decode_dam_1132089_sochaux_nov_2007() {
        let info = decode_dam("1132089").unwrap();
        assert_eq!(info.opr, 11320);
        assert_eq!(info.year, 2007);
        assert_eq!(info.month, 11);
        assert_eq!(info.day, 6);
        assert_eq!(info.manufacture_date, "2007-11-06");
        assert_eq!(info.factory_code.as_deref(), Some("89"));
        assert_eq!(info.factory_name.as_deref(), Some("Sochaux"));
        assert_eq!(info.factory_country.as_deref(), Some("France"));
    }

    #[test]
    fn decode_dam_with_alpha_factory_and_whitespace() {
        let info = decode_dam(" 12540 cj ").unwrap();
        assert_eq!(info.opr, 12540);
        assert_eq!(info.factory_code.as_deref(), Some("CJ"));
        assert_eq!(info.factory_name.as_deref(), Some("Rennes-la-Janais"));
        assert_eq!(info.factory_country.as_deref(), Some("France"));
    }

    #[test]
    fn decode_four_digit_opr() {
        let info = decode_dam("8000").unwrap();
        assert_eq!(info.opr, 8000);
        assert_eq!(info.opr_formatted, "08000");
        assert_eq!(info.year, 1998);
        assert_eq!(info.month, 10);
        assert_eq!(info.day, 4);
    }

    #[test]
    fn encode_decode_round_trip() {
        for (y, m, d) in [
            (1976, 11, 9),
            (1999, 12, 31),
            (2000, 2, 29),
            (2007, 11, 6),
            (2016, 2, 29),
            (2024, 6, 15),
        ] {
            let opr = encode_opr(y, m, d).unwrap();
            let decoded = decode_dam(&format!("{opr:05}")).unwrap();
            assert_eq!((decoded.year, decoded.month, decoded.day), (y, m, d));
        }
    }

    #[test]
    fn factory_table_covers_key_psa_plants() {
        let expected = [
            ("81", "Poissy"),
            ("82", "Villaverde (Madrid)"),
            ("83", "Ryton"),
            ("88", "Mulhouse"),
            ("89", "Sochaux"),
            ("CJ", "Rennes-la-Janais"),
            ("U5", "Vigo"),
            ("U8", "Sevelnord (Hordain)"),
            ("U9", "Mangualde"),
            ("78", "Porto Real"),
            ("FV", "Trnava"),
            ("76", "Trnava"),
            ("CA", "Aulnay-sous-Bois"),
        ];
        for (code, name) in expected {
            let f = lookup_factory(code).unwrap_or_else(|| panic!("missing factory {code}"));
            assert_eq!(f.name, name);
        }
    }

    #[test]
    fn invalid_dam_inputs_are_rejected() {
        assert!(decode_dam("").is_err());
        assert!(decode_dam("00000").is_err());
        assert!(decode_dam("123").is_err());
        assert!(decode_dam("123456").is_err());
        assert!(decode_dam("ABCDE89").is_err());
        assert!(encode_opr(2023, 2, 29).is_err());
    }
}
