//! PP2000 / Lexia `.DBZ` CP1252 binary dictionary parser.
//!
//! Format (uncompressed indexed string table, 100-byte header):
//! - `0x00..0x03`: Magic `0x13421342` (LE)
//! - `0x04..0x07`: `table_offset` (`uint32` LE, `100` / `0x64`)
//! - `0x08..0x0B`: `pool_offset` (`uint32` LE, `100 + count * 4`)
//! - `0x0C..0x0F`: `count` (`uint32` LE)
//! - `0x10..0x63`: 84 reserved zero bytes
//! - `table_offset..pool_offset`: `count` × `uint32` LE file offsets (1-based: `<phrase code="N">` -> index `N - 1`; `0` = empty)
//! - `pool_offset..EOF`: null-terminated CP1252 strings decoded via [`encoding_rs::WINDOWS_1252`]

use crate::DataError;
use encoding_rs::WINDOWS_1252;
use serde::{Deserialize, Serialize};

/// Magic signature for PP2000 / Lexia `.DBZ` binary dictionaries (`42 13 42 13` LE).
pub const DBZ_MAGIC: u32 = 0x1342_1342;

/// Standard header size in bytes.
pub const DBZ_HEADER_SIZE: usize = 100;

/// Parsed PP2000 / Lexia `.DBZ` CP1252 dictionary.
#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
pub struct DbzDictionary {
    /// 1-based entry storage (`entries[id - 1]`).
    entries: Vec<Option<String>>,
}

impl DbzDictionary {
    /// Parses a `.DBZ` binary buffer using Windows-1252 decoding.
    pub fn parse(bytes: &[u8]) -> Result<Self, DataError> {
        if bytes.len() < DBZ_HEADER_SIZE {
            return Err(DataError::TruncatedData {
                needed: DBZ_HEADER_SIZE,
                actual: bytes.len(),
            });
        }

        let magic = read_u32_le(bytes, 0);
        if magic != DBZ_MAGIC {
            return Err(DataError::InvalidMagic {
                expected: DBZ_MAGIC,
                actual: magic,
            });
        }

        let table_offset = read_u32_le(bytes, 4) as usize;
        let pool_offset = read_u32_le(bytes, 8) as usize;
        let count = read_u32_le(bytes, 12) as usize;

        if table_offset < 16 || table_offset > bytes.len() {
            return Err(DataError::InvalidFormat(format!(
                "invalid DBZ table_offset: {table_offset}"
            )));
        }

        let table_end = table_offset
            .checked_add(
                count
                    .checked_mul(4)
                    .ok_or_else(|| DataError::InvalidFormat("DBZ count overflow".into()))?,
            )
            .ok_or_else(|| DataError::InvalidFormat("DBZ table_end overflow".into()))?;

        if table_end > bytes.len() {
            return Err(DataError::TruncatedData {
                needed: table_end,
                actual: bytes.len(),
            });
        }

        if pool_offset < table_end || pool_offset > bytes.len() {
            return Err(DataError::InvalidFormat(format!(
                "invalid DBZ pool_offset {pool_offset} (table_end={table_end}, len={})",
                bytes.len()
            )));
        }

        let mut entries = Vec::with_capacity(count);
        for i in 0..count {
            let start = read_u32_le(bytes, table_offset + i * 4) as usize;
            if start == 0 || start < pool_offset || start >= bytes.len() {
                entries.push(None);
                continue;
            }
            let tail = &bytes[start..];
            let end = tail.iter().position(|&b| b == 0).unwrap_or(tail.len());
            let (decoded, _, _) = WINDOWS_1252.decode(&tail[..end]);
            entries.push(Some(decoded.into_owned()));
        }

        Ok(Self { entries })
    }

    /// Look up a phrase by its 1-based `<phrase code="N">` ID.
    pub fn get(&self, id: u32) -> Option<&str> {
        if id == 0 {
            return None;
        }
        self.entries
            .get((id - 1) as usize)
            .and_then(|opt| opt.as_deref())
    }

    /// Iterate over all populated `(id, text)` entries (1-based IDs).
    pub fn entries(&self) -> impl Iterator<Item = (u32, &str)> {
        self.entries
            .iter()
            .enumerate()
            .filter_map(|(idx, opt)| opt.as_deref().map(|s| ((idx + 1) as u32, s)))
    }

    /// Total number of slots in the offset table.
    pub fn capacity_slots(&self) -> usize {
        self.entries.len()
    }

    /// Number of populated entries.
    pub fn len(&self) -> usize {
        self.entries.iter().filter(|e| e.is_some()).count()
    }

    /// Returns `true` if no entries are populated.
    pub fn is_empty(&self) -> bool {
        self.len() == 0
    }

    /// Encodes `(id, text)` pairs into a `.DBZ` binary buffer (CP1252, null-terminated).
    pub fn encode(entries: &[(u32, &str)]) -> Vec<u8> {
        let max_id = entries.iter().map(|&(id, _)| id).max().unwrap_or(0) as usize;
        let table_offset = DBZ_HEADER_SIZE as u32;
        let pool_offset = table_offset + (max_id as u32) * 4;

        let mut offsets = vec![0u32; max_id];
        let mut pool = Vec::new();

        for &(id, text) in entries {
            if id == 0 {
                continue;
            }
            let pos = pool_offset + pool.len() as u32;
            offsets[(id - 1) as usize] = pos;
            let (encoded, _, _) = WINDOWS_1252.encode(text);
            pool.extend_from_slice(&encoded);
            pool.push(0);
        }

        let mut out = Vec::with_capacity(pool_offset as usize + pool.len());
        out.extend_from_slice(&DBZ_MAGIC.to_le_bytes());
        out.extend_from_slice(&table_offset.to_le_bytes());
        out.extend_from_slice(&pool_offset.to_le_bytes());
        out.extend_from_slice(&(max_id as u32).to_le_bytes());
        out.resize(DBZ_HEADER_SIZE, 0);
        for off in offsets {
            out.extend_from_slice(&off.to_le_bytes());
        }
        out.extend_from_slice(&pool);
        out
    }
}

#[inline]
fn read_u32_le(bytes: &[u8], offset: usize) -> u32 {
    u32::from_le_bytes([
        bytes[offset],
        bytes[offset + 1],
        bytes[offset + 2],
        bytes[offset + 3],
    ])
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn parse_dbz_cp1252_entries() {
        let sample = vec![
            (3052, "information *"),
            (4522, "mesure paramètres"),
            (8925, "lecture des défauts — €"),
        ];

        let raw = DbzDictionary::encode(&sample);
        let dict = DbzDictionary::parse(&raw).expect("parse should succeed");
        assert_eq!(dict.capacity_slots(), 8925);
        assert_eq!(dict.len(), 3);
        assert_eq!(dict.get(0), None);
        assert_eq!(dict.get(1), None);
        assert_eq!(dict.get(3052), Some("information *"));
        assert_eq!(dict.get(4522), Some("mesure paramètres"));
        assert_eq!(dict.get(8925), Some("lecture des défauts — €"));

        let all: Vec<(u32, &str)> = dict.entries().collect();
        assert_eq!(all, sample);
    }

    #[test]
    fn reject_wrong_magic() {
        let mut raw = vec![0u8; 100];
        raw[0..4].copy_from_slice(&0x2314_2314u32.to_le_bytes());
        assert!(matches!(
            DbzDictionary::parse(&raw),
            Err(DataError::InvalidMagic {
                expected: DBZ_MAGIC,
                actual: 0x2314_2314
            })
        ));
    }
}
