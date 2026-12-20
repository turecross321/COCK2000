//! Telecoding Backup, Diff & Rollback ("Time Machine").
//!
//! Before any ECU configuration write (`0x2E` / `0x3B`), `pp2000-core` captures a
//! SHA-256-verified [`TelecodingSnapshot`] of all readable coding zones and decoded
//! parameters. Snapshots can be diffed semantically and byte-for-byte via
//! [`diff_snapshots`], and restored safely via [`rollback_zones`].

use crate::error::CoreError;
use serde::{Deserialize, Serialize};
use std::collections::{BTreeMap, BTreeSet};
use std::time::{SystemTime, UNIX_EPOCH};

/// Immutable, integrity-checked backup of an ECU's telecoding zones and decoded parameters.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct TelecodingSnapshot {
    pub id: String,
    pub vin: String,
    pub ecu_id: String,
    pub timestamp_unix_ms: u64,
    pub label: Option<String>,
    /// Map of zone identifier (e.g. `"2100"` or `"C0"`) -> uppercase hex bytes.
    pub zones: BTreeMap<String, String>,
    /// Optional human-readable parameter values (e.g. `"Auto-folding mirrors" -> "Present"`).
    pub parameters: BTreeMap<String, String>,
    /// SHA-256 hex digest over canonical `(vin, ecu_id, sorted zones)`.
    pub checksum_sha256: String,
}

/// Single-byte change inside a telecoding zone.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct ByteChange {
    pub offset: usize,
    pub before: Option<u8>,
    pub after: Option<u8>,
}

/// Raw hex and byte-level diff for a single coding zone.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct ZoneDiff {
    pub zone_id: String,
    pub before_hex: Option<String>,
    pub after_hex: Option<String>,
    pub byte_changes: Vec<ByteChange>,
}

/// Semantic parameter-level diff between two snapshots.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct ParameterDiff {
    pub name: String,
    pub before: Option<String>,
    pub after: Option<String>,
}

/// Complete before/after comparison between two [`TelecodingSnapshot`]s.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct TelecodingDiff {
    pub before_snapshot_id: String,
    pub after_snapshot_id: String,
    pub ecu_id: String,
    pub zone_diffs: Vec<ZoneDiff>,
    pub parameter_diffs: Vec<ParameterDiff>,
    pub has_changes: bool,
}

impl TelecodingSnapshot {
    /// Create a new timestamped snapshot and compute its SHA-256 integrity checksum.
    pub fn new(
        vin: impl Into<String>,
        ecu_id: impl Into<String>,
        zones: BTreeMap<String, String>,
        parameters: BTreeMap<String, String>,
        label: Option<String>,
    ) -> Result<Self, CoreError> {
        let vin = vin.into().trim().to_ascii_uppercase();
        let ecu_id = ecu_id.into().trim().to_string();
        if ecu_id.is_empty() {
            return Err(CoreError::Telecoding("ecu_id must not be empty".into()));
        }

        let mut normalized_zones = BTreeMap::new();
        for (k, v) in zones {
            let clean_hex: String = v
                .chars()
                .filter(|c| !c.is_whitespace())
                .collect::<String>()
                .to_ascii_uppercase();
            // Validate hex bytes eagerly.
            hex::decode(&clean_hex).map_err(|e| {
                CoreError::InvalidHex(format!("invalid hex in zone '{k}': {e}"))
            })?;
            normalized_zones.insert(k.trim().to_ascii_uppercase(), clean_hex);
        }

        let timestamp_unix_ms = now_unix_ms();
        let id = format!("{vin}_{ecu_id}_{timestamp_unix_ms}");
        let checksum_sha256 = compute_snapshot_checksum(&vin, &ecu_id, &normalized_zones);

        Ok(Self {
            id,
            vin,
            ecu_id,
            timestamp_unix_ms,
            label,
            zones: normalized_zones,
            parameters,
            checksum_sha256,
        })
    }

    /// Recompute the canonical SHA-256 digest and verify it matches `checksum_sha256`.
    pub fn verify_checksum(&self) -> bool {
        let expected = compute_snapshot_checksum(&self.vin, &self.ecu_id, &self.zones);
        expected.eq_ignore_ascii_case(&self.checksum_sha256)
    }

    /// Decode a specific zone's raw bytes.
    pub fn zone_bytes(&self, zone_id: &str) -> Result<Vec<u8>, CoreError> {
        let key = zone_id.trim().to_ascii_uppercase();
        let hex_str = self
            .zones
            .get(&key)
            .ok_or_else(|| CoreError::Telecoding(format!("zone '{key}' not found in snapshot")))?;
        hex::decode(hex_str)
            .map_err(|e| CoreError::InvalidHex(format!("corrupt hex in zone '{key}': {e}")))
    }

    /// Serialize this snapshot to pretty JSON for archival/export.
    pub fn to_json(&self) -> Result<String, CoreError> {
        Ok(serde_json::to_string_pretty(self)?)
    }

    /// Deserialize a snapshot from JSON and verify its SHA-256 checksum.
    pub fn from_json(json: &str) -> Result<Self, CoreError> {
        let snap: Self = serde_json::from_str(json)?;
        if !snap.verify_checksum() {
            return Err(CoreError::Telecoding(format!(
                "snapshot '{}' failed SHA-256 integrity verification",
                snap.id
            )));
        }
        Ok(snap)
    }
}

/// Compare two snapshots and produce both semantic parameter diffs and raw zone byte diffs.
pub fn diff_snapshots(
    before: &TelecodingSnapshot,
    after: &TelecodingSnapshot,
) -> TelecodingDiff {
    let mut zone_keys: BTreeSet<&str> = BTreeSet::new();
    for k in before.zones.keys() {
        zone_keys.insert(k.as_str());
    }
    for k in after.zones.keys() {
        zone_keys.insert(k.as_str());
    }

    let mut zone_diffs = Vec::new();
    for key in zone_keys {
        let b_hex = before.zones.get(key);
        let a_hex = after.zones.get(key);
        if b_hex == a_hex {
            continue;
        }
        let b_bytes = b_hex
            .and_then(|s| hex::decode(s).ok())
            .unwrap_or_default();
        let a_bytes = a_hex
            .and_then(|s| hex::decode(s).ok())
            .unwrap_or_default();
        let max_len = b_bytes.len().max(a_bytes.len());
        let mut byte_changes = Vec::new();
        for offset in 0..max_len {
            let bb = b_bytes.get(offset).copied();
            let ab = a_bytes.get(offset).copied();
            if bb != ab {
                byte_changes.push(ByteChange {
                    offset,
                    before: bb,
                    after: ab,
                });
            }
        }
        zone_diffs.push(ZoneDiff {
            zone_id: key.to_string(),
            before_hex: b_hex.cloned(),
            after_hex: a_hex.cloned(),
            byte_changes,
        });
    }

    let mut param_keys: BTreeSet<&str> = BTreeSet::new();
    for k in before.parameters.keys() {
        param_keys.insert(k.as_str());
    }
    for k in after.parameters.keys() {
        param_keys.insert(k.as_str());
    }

    let mut parameter_diffs = Vec::new();
    for key in param_keys {
        let bv = before.parameters.get(key);
        let av = after.parameters.get(key);
        if bv != av {
            parameter_diffs.push(ParameterDiff {
                name: key.to_string(),
                before: bv.cloned(),
                after: av.cloned(),
            });
        }
    }

    let has_changes = !zone_diffs.is_empty() || !parameter_diffs.is_empty();
    TelecodingDiff {
        before_snapshot_id: before.id.clone(),
        after_snapshot_id: after.id.clone(),
        ecu_id: after.ecu_id.clone(),
        zone_diffs,
        parameter_diffs,
        has_changes,
    }
}

/// Compute the minimal list of `(zone_id, raw_bytes)` writes required to roll back an ECU
/// from `current_snapshot` to `target_snapshot`.
///
/// Verifies `target_snapshot`'s SHA-256 checksum and ECU identity before generating any writes.
pub fn rollback_zones(
    target_snapshot: &TelecodingSnapshot,
    current_snapshot: &TelecodingSnapshot,
) -> Result<Vec<(String, Vec<u8>)>, CoreError> {
    if !target_snapshot.verify_checksum() {
        return Err(CoreError::Telecoding(format!(
            "cannot roll back to corrupted snapshot '{}'",
            target_snapshot.id
        )));
    }
    if !target_snapshot
        .ecu_id
        .eq_ignore_ascii_case(&current_snapshot.ecu_id)
    {
        return Err(CoreError::Telecoding(format!(
            "ECU mismatch: target snapshot is for '{}', current is '{}'",
            target_snapshot.ecu_id, current_snapshot.ecu_id
        )));
    }

    let mut writes = Vec::new();
    for (zone_id, target_hex) in &target_snapshot.zones {
        if current_snapshot.zones.get(zone_id) != Some(target_hex) {
            let bytes = hex::decode(target_hex).map_err(|e| {
                CoreError::InvalidHex(format!("invalid hex in zone '{zone_id}': {e}"))
            })?;
            writes.push((zone_id.clone(), bytes));
        }
    }
    Ok(writes)
}

fn compute_snapshot_checksum(
    vin: &str,
    ecu_id: &str,
    zones: &BTreeMap<String, String>,
) -> String {
    let mut canonical = Vec::new();
    canonical.extend_from_slice(b"PP2000-TELECODING-V1\n");
    canonical.extend_from_slice(vin.as_bytes());
    canonical.push(b'\n');
    canonical.extend_from_slice(ecu_id.as_bytes());
    canonical.push(b'\n');
    for (k, v) in zones {
        canonical.extend_from_slice(k.as_bytes());
        canonical.push(b'=');
        canonical.extend_from_slice(v.as_bytes());
        canonical.push(b'\n');
    }
    sha256_hex(&canonical)
}

fn now_unix_ms() -> u64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_millis() as u64)
        .unwrap_or(0)
}

/// Pure-Rust FIPS 180-4 SHA-256 returning lowercase 64-character hex digest.
pub fn sha256_hex(data: &[u8]) -> String {
    hex::encode(sha256(data))
}

/// Pure-Rust FIPS 180-4 SHA-256 digest.
pub fn sha256(data: &[u8]) -> [u8; 32] {
    const K: [u32; 64] = [
        0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1, 0x923f82a4,
        0xab1c5ed5, 0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3, 0x72be5d74, 0x80deb1fe,
        0x9bdc06a7, 0xc19bf174, 0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc, 0x2de92c6f,
        0x4a7484aa, 0x5cb0a9dc, 0x76f988da, 0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7,
        0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967, 0x27b70a85, 0x2e1b2138, 0x4d2c6dfc,
        0x53380d13, 0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85, 0xa2bfe8a1, 0xa81a664b,
        0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070, 0x19a4c116,
        0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3,
        0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208, 0x90befffa, 0xa4506ceb, 0xbef9a3f7,
        0xc67178f2,
    ];

    let mut h: [u32; 8] = [
        0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a, 0x510e527f, 0x9b05688c, 0x1f83d9ab,
        0x5be0cd19,
    ];

    let bit_len = (data.len() as u64) * 8;
    let mut padded = Vec::with_capacity(data.len() + 72);
    padded.extend_from_slice(data);
    padded.push(0x80);
    while (padded.len() % 64) != 56 {
        padded.push(0x00);
    }
    padded.extend_from_slice(&bit_len.to_be_bytes());

    for chunk in padded.chunks_exact(64) {
        let mut w = [0u32; 64];
        for (i, word) in chunk.chunks_exact(4).enumerate() {
            w[i] = u32::from_be_bytes([word[0], word[1], word[2], word[3]]);
        }
        for i in 16..64 {
            let s0 = w[i - 15].rotate_right(7) ^ w[i - 15].rotate_right(18) ^ (w[i - 15] >> 3);
            let s1 = w[i - 2].rotate_right(17) ^ w[i - 2].rotate_right(19) ^ (w[i - 2] >> 10);
            w[i] = w[i - 16]
                .wrapping_add(s0)
                .wrapping_add(w[i - 7])
                .wrapping_add(s1);
        }

        let [mut a, mut b, mut c, mut d, mut e, mut f, mut g, mut hh] = h;
        for i in 0..64 {
            let s1 = e.rotate_right(6) ^ e.rotate_right(11) ^ e.rotate_right(25);
            let ch = (e & f) ^ ((!e) & g);
            let temp1 = hh
                .wrapping_add(s1)
                .wrapping_add(ch)
                .wrapping_add(K[i])
                .wrapping_add(w[i]);
            let s0 = a.rotate_right(2) ^ a.rotate_right(13) ^ a.rotate_right(22);
            let maj = (a & b) ^ (a & c) ^ (b & c);
            let temp2 = s0.wrapping_add(maj);

            hh = g;
            g = f;
            f = e;
            e = d.wrapping_add(temp1);
            d = c;
            c = b;
            b = a;
            a = temp1.wrapping_add(temp2);
        }

        h[0] = h[0].wrapping_add(a);
        h[1] = h[1].wrapping_add(b);
        h[2] = h[2].wrapping_add(c);
        h[3] = h[3].wrapping_add(d);
        h[4] = h[4].wrapping_add(e);
        h[5] = h[5].wrapping_add(f);
        h[6] = h[6].wrapping_add(g);
        h[7] = h[7].wrapping_add(hh);
    }

    let mut out = [0u8; 32];
    for (i, word) in h.iter().enumerate() {
        out[i * 4..i * 4 + 4].copy_from_slice(&word.to_be_bytes());
    }
    out
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn sha256_matches_nist_vectors() {
        assert_eq!(
            sha256_hex(b""),
            "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"
        );
        assert_eq!(
            sha256_hex(b"abc"),
            "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
        );
    }

    #[test]
    fn snapshot_checksum_and_tamper_detection() {
        let mut zones = BTreeMap::new();
        zones.insert("C0".into(), "01 02 03 04".into());
        zones.insert("B0".into(), "AA BB".into());

        let mut params = BTreeMap::new();
        params.insert("Auto-folding mirrors".into(), "Absent".into());

        let snap = TelecodingSnapshot::new(
            "VF34C5FW09S123456",
            "BSI",
            zones,
            params,
            Some("Pre-write backup".into()),
        )
        .unwrap();

        assert!(snap.verify_checksum());
        assert_eq!(snap.zone_bytes("C0").unwrap(), vec![0x01, 0x02, 0x03, 0x04]);

        let json = snap.to_json().unwrap();
        let restored = TelecodingSnapshot::from_json(&json).unwrap();
        assert_eq!(restored, snap);

        // Tamper with a zone byte in JSON
        let tampered_json = json.replace("01020304", "010203FF");
        assert!(TelecodingSnapshot::from_json(&tampered_json).is_err());
    }

    #[test]
    fn diff_and_rollback_snapshots() {
        let before = TelecodingSnapshot::new(
            "VF34C5FW09S123456",
            "BSI",
            BTreeMap::from([
                ("C0".into(), "01020304".into()),
                ("B0".into(), "AABB".into()),
            ]),
            BTreeMap::from([
                ("Auto-folding mirrors".into(), "Absent".into()),
                ("Cruise control".into(), "Present".into()),
            ]),
            Some("Before".into()),
        )
        .unwrap();

        let after = TelecodingSnapshot::new(
            "VF34C5FW09S123456",
            "BSI",
            BTreeMap::from([
                ("C0".into(), "01FF0304".into()),
                ("B0".into(), "AABB".into()),
            ]),
            BTreeMap::from([
                ("Auto-folding mirrors".into(), "Present".into()),
                ("Cruise control".into(), "Present".into()),
            ]),
            Some("After".into()),
        )
        .unwrap();

        let diff = diff_snapshots(&before, &after);
        assert!(diff.has_changes);
        assert_eq!(diff.zone_diffs.len(), 1);
        assert_eq!(diff.zone_diffs[0].zone_id, "C0");
        assert_eq!(
            diff.zone_diffs[0].byte_changes,
            vec![ByteChange {
                offset: 1,
                before: Some(0x02),
                after: Some(0xFF),
            }]
        );
        assert_eq!(diff.parameter_diffs.len(), 1);
        assert_eq!(diff.parameter_diffs[0].name, "Auto-folding mirrors");
        assert_eq!(diff.parameter_diffs[0].before.as_deref(), Some("Absent"));
        assert_eq!(diff.parameter_diffs[0].after.as_deref(), Some("Present"));

        let writes = rollback_zones(&before, &after).unwrap();
        assert_eq!(writes, vec![("C0".to_string(), vec![0x01, 0x02, 0x03, 0x04])]);
    }
}
