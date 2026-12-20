//! DiagBox `.DU8` UTF-8 binary dictionary parser.
//!
//! Format (100-byte header + `uint32` LE offset table + UTF-8 string pool):
//! - `0x00..0x03`: Magic `0x23142314` (LE)
//! - `0x04..0x07`: `table_offset` (`uint32` LE, standard = `100` / `0x64`)
//! - `0x08..0x0B`: `pool_offset` (`uint32` LE, `table_offset + count * 4`)
//! - `0x0C..0x0F`: `count` (`uint32` LE)
//! - `0x10..0x63`: 84 reserved zero bytes
//! - `table_offset..pool_offset`: `count` × `uint32` LE byte offsets (1-indexed IDs)
//! - `pool_offset..EOF`: UTF-8 string pool (handles both tight offset-bounded and null-terminated pools)

use crate::DataError;
use serde::{Deserialize, Serialize};

/// Magic signature for DiagBox `.DU8` binary dictionaries (`14 23 14 23` LE).
pub const DU8_MAGIC: u32 = 0x2314_2314;

/// Standard header size in bytes.
pub const DU8_HEADER_SIZE: usize = 100;

/// Parsed DiagBox `.DU8` UTF-8 dictionary.
#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
pub struct Du8Dictionary {
    /// 1-based entry storage (`entries[id - 1]`). `None` indicates an empty/unassigned slot.
    entries: Vec<Option<String>>,
}

impl Du8Dictionary {
    /// Parses a `.DU8` binary buffer.
    pub fn parse(bytes: &[u8]) -> Result<Self, DataError> {
        if bytes.len() < DU8_HEADER_SIZE {
            return Err(DataError::TruncatedData {
                needed: DU8_HEADER_SIZE,
                actual: bytes.len(),
            });
        }

        let magic = read_u32_le(bytes, 0);
        if magic != DU8_MAGIC {
            return Err(DataError::InvalidMagic {
                expected: DU8_MAGIC,
                actual: magic,
            });
        }

        let table_offset = read_u32_le(bytes, 4) as usize;
        let pool_offset = read_u32_le(bytes, 8) as usize;
        let count = read_u32_le(bytes, 12) as usize;

        if table_offset < 16 || table_offset > bytes.len() {
            return Err(DataError::InvalidFormat(format!(
                "invalid DU8 table_offset: {table_offset}"
            )));
        }

        let table_end = table_offset
            .checked_add(
                count
                    .checked_mul(4)
                    .ok_or_else(|| DataError::InvalidFormat("DU8 count overflow".into()))?,
            )
            .ok_or_else(|| DataError::InvalidFormat("DU8 table_end overflow".into()))?;

        if table_end > bytes.len() {
            return Err(DataError::TruncatedData {
                needed: table_end,
                actual: bytes.len(),
            });
        }

        if pool_offset < table_end || pool_offset > bytes.len() {
            return Err(DataError::InvalidFormat(format!(
                "invalid DU8 pool_offset {pool_offset} (table_end={table_end}, len={})",
                bytes.len()
            )));
        }

        let mut offsets = Vec::with_capacity(count);
        for i in 0..count {
            offsets.push(read_u32_le(bytes, table_offset + i * 4) as usize);
        }

        // Build sorted unique valid offsets so we can determine end bounds even when
        // offset table entries are sparse or non-monotonic.
        let mut sorted_offsets: Vec<usize> = offsets
            .iter()
            .copied()
            .filter(|&o| o >= pool_offset && o < bytes.len())
            .collect();
        sorted_offsets.sort_unstable();
        sorted_offsets.dedup();

        let mut entries = Vec::with_capacity(count);
        for &start in &offsets {
            if start == 0 || start < pool_offset || start >= bytes.len() {
                entries.push(None);
                continue;
            }

            // Next offset strictly greater than `start`, or EOF.
            let next_bound = match sorted_offsets.binary_search(&start) {
                Ok(idx) if idx + 1 < sorted_offsets.len() => sorted_offsets[idx + 1],
                _ => bytes.len(),
            };

            let slice = &bytes[start..next_bound];
            // Support both null-terminated pools and tight offset-bounded pools.
            let trimmed = match slice.iter().position(|&b| b == 0) {
                Some(nul) => &slice[..nul],
                None => slice,
            };

            let s = std::str::from_utf8(trimmed).map_err(|source| DataError::InvalidUtf8 {
                offset: start,
                source,
            })?;
            entries.push(Some(s.to_owned()));
        }

        Ok(Self { entries })
    }

    /// Look up a string by its 1-based DiagBox phrase ID (e.g., `31801` from `@P31801-POLUXDATA`).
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

    /// Number of populated (non-empty) entries.
    pub fn len(&self) -> usize {
        self.entries.iter().filter(|e| e.is_some()).count()
    }

    /// Returns `true` if no entries are populated.
    pub fn is_empty(&self) -> bool {
        self.len() == 0
    }

    /// Serializes a list of `(id, text)` pairs into a valid `.DU8` binary buffer.
    /// When `null_terminated` is true, each pool entry is terminated with `\0`.
    pub fn encode(entries: &[(u32, &str)], null_terminated: bool) -> Vec<u8> {
        let max_id = entries.iter().map(|&(id, _)| id).max().unwrap_or(0) as usize;
        let table_offset = DU8_HEADER_SIZE as u32;
        let pool_offset = table_offset + (max_id as u32) * 4;

        let mut offsets = vec![0u32; max_id];
        let mut pool = Vec::new();

        for &(id, text) in entries {
            if id == 0 {
                continue;
            }
            let pos = pool_offset + pool.len() as u32;
            offsets[(id - 1) as usize] = pos;
            pool.extend_from_slice(text.as_bytes());
            if null_terminated {
                pool.push(0);
            }
        }

        let mut out = Vec::with_capacity(pool_offset as usize + pool.len());
        out.extend_from_slice(&DU8_MAGIC.to_le_bytes());
        out.extend_from_slice(&table_offset.to_le_bytes());
        out.extend_from_slice(&pool_offset.to_le_bytes());
        out.extend_from_slice(&(max_id as u32).to_le_bytes());
        out.resize(DU8_HEADER_SIZE, 0);
        for off in offsets {
            out.extend_from_slice(&off.to_le_bytes());
        }
        out.extend_from_slice(&pool);
        out
    }
}

/// Parses a single DiagBox thesaurus token such as `@P31801-POLUXDATA` or `@F123-DBMMI`.
/// Returns `(prefix_char, id, dict_name)` if valid.
pub fn parse_thesau_token(token: &str) -> Option<(char, u32, &str)> {
    let rest = token.strip_prefix('@')?;
    let mut chars = rest.chars();
    let kind = chars.next()?;
    if kind != 'P' && kind != 'F' {
        return None;
    }
    let after_kind = chars.as_str();
    let (id_str, dict) = after_kind.split_once('-')?;
    let id = id_str.parse::<u32>().ok()?;
    if dict.is_empty() {
        return None;
    }
    Some((kind, id, dict))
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
    fn parse_du8_tight_and_null_terminated() {
        let sample = vec![
            (1, "Global Test"),
            (3, "Défaut permanent — température d'eau"),
            (5, "Lighting or signalling lamps remaining on"),
        ];

        for null_term in [false, true] {
            let raw = Du8Dictionary::encode(&sample, null_term);
            let dict = Du8Dictionary::parse(&raw).expect("parse should succeed");
            assert_eq!(dict.capacity_slots(), 5);
            assert_eq!(dict.len(), 3);
            assert_eq!(dict.get(0), None);
            assert_eq!(dict.get(1), Some("Global Test"));
            assert_eq!(dict.get(2), None);
            assert_eq!(dict.get(3), Some("Défaut permanent — température d'eau"));
            assert_eq!(dict.get(4), None);
            assert_eq!(
                dict.get(5),
                Some("Lighting or signalling lamps remaining on")
            );
            assert_eq!(dict.get(6), None);

            let collected: Vec<(u32, &str)> = dict.entries().collect();
            assert_eq!(collected, sample);
        }
    }

    #[test]
    fn reject_invalid_magic_and_truncated() {
        let mut bad = vec![0u8; 100];
        bad[0..4].copy_from_slice(&0x1342_1342u32.to_le_bytes());
        assert!(matches!(
            Du8Dictionary::parse(&bad),
            Err(DataError::InvalidMagic {
                expected: DU8_MAGIC,
                actual: 0x1342_1342
            })
        ));

        assert!(matches!(
            Du8Dictionary::parse(&[0u8; 20]),
            Err(DataError::TruncatedData { .. })
        ));
    }

    #[test]
    fn parse_thesau_tokens() {
        assert_eq!(
            parse_thesau_token("@P31801-POLUXDATA"),
            Some(('P', 31801, "POLUXDATA"))
        );
        assert_eq!(parse_thesau_token("@F42-DBMMI"), Some(('F', 42, "DBMMI")));
        assert_eq!(parse_thesau_token("@Tliteral"), None);
        assert_eq!(parse_thesau_token("plain"), None);
    }
}
