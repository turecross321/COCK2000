//! **My Garage** local SQLite store (`rusqlite`).
//!
//! Persists saved vehicles (VIN, make, model, project, DAM, image path, mileage),
//! timestamped Global Test scan history with automatic DTC delta calculation
//! (`added_dtcs`, `resolved_dtcs`), and Telecoding Time Machine snapshots.

use crate::error::CoreError;
use crate::telecoding::TelecodingSnapshot;
use pp2000_proto::psa_catalog::GlobalTestResult;
use rusqlite::{params, Connection, OptionalExtension};
use serde::{Deserialize, Serialize};
use std::collections::BTreeSet;
use std::path::Path;
use std::time::{SystemTime, UNIX_EPOCH};

/// A saved vehicle profile in My Garage.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct VehicleRecord {
    pub vin: String,
    pub make: String,
    pub model: String,
    pub project: String,
    pub dam: Option<String>,
    pub image_path: Option<String>,
    pub mileage_km: Option<u32>,
    #[serde(default)]
    pub created_at_ms: u64,
    #[serde(default)]
    pub updated_at_ms: u64,
}

/// Compact `(ecu_id, code)` reference used in scan-to-scan DTC deltas.
#[derive(Debug, Clone, PartialEq, Eq, PartialOrd, Ord, Serialize, Deserialize)]
pub struct DtcRef {
    pub ecu_id: String,
    pub code: String,
}

/// Timestamped Global Test snapshot with automatic DTC delta vs. the previous scan.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct ScanHistoryEntry {
    pub id: i64,
    pub vin: String,
    pub timestamp_ms: u64,
    pub mileage_km: Option<u32>,
    pub battery_voltage: Option<f32>,
    pub ecu_count: usize,
    pub total_dtcs: usize,
    pub results: Vec<GlobalTestResult>,
    pub added_dtcs: Vec<DtcRef>,
    pub resolved_dtcs: Vec<DtcRef>,
}

/// SQLite-backed My Garage repository.
pub struct GarageStore {
    conn: Connection,
}

impl GarageStore {
    /// Open or create a persistent My Garage SQLite database at `path`.
    pub fn open(path: impl AsRef<Path>) -> Result<Self, CoreError> {
        let conn = Connection::open(path)?;
        let store = Self { conn };
        store.init_schema()?;
        Ok(store)
    }

    /// Create an in-memory My Garage SQLite database (ideal for tests or ephemeral sessions).
    pub fn open_in_memory() -> Result<Self, CoreError> {
        let conn = Connection::open_in_memory()?;
        let store = Self { conn };
        store.init_schema()?;
        Ok(store)
    }

    fn init_schema(&self) -> Result<(), CoreError> {
        self.conn.execute_batch(
            "PRAGMA foreign_keys = ON;

            CREATE TABLE IF NOT EXISTS vehicles (
                vin TEXT PRIMARY KEY,
                make TEXT NOT NULL,
                model TEXT NOT NULL,
                project TEXT NOT NULL DEFAULT '',
                dam TEXT,
                image_path TEXT,
                mileage_km INTEGER,
                created_at_ms INTEGER NOT NULL,
                updated_at_ms INTEGER NOT NULL
            );

            CREATE TABLE IF NOT EXISTS scan_history (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                vin TEXT NOT NULL REFERENCES vehicles(vin) ON DELETE CASCADE,
                timestamp_ms INTEGER NOT NULL,
                mileage_km INTEGER,
                battery_voltage REAL,
                ecu_count INTEGER NOT NULL,
                total_dtcs INTEGER NOT NULL,
                results_json TEXT NOT NULL,
                added_dtcs_json TEXT NOT NULL,
                resolved_dtcs_json TEXT NOT NULL
            );

            CREATE INDEX IF NOT EXISTS idx_scan_history_vin_ts
                ON scan_history (vin, timestamp_ms DESC, id DESC);

            CREATE TABLE IF NOT EXISTS telecoding_snapshots (
                id TEXT PRIMARY KEY,
                vin TEXT NOT NULL REFERENCES vehicles(vin) ON DELETE CASCADE,
                ecu_id TEXT NOT NULL,
                timestamp_ms INTEGER NOT NULL,
                label TEXT,
                snapshot_json TEXT NOT NULL,
                checksum_sha256 TEXT NOT NULL
            );

            CREATE INDEX IF NOT EXISTS idx_telecoding_vin_ecu
                ON telecoding_snapshots (vin, ecu_id, timestamp_ms DESC);",
        )?;
        Ok(())
    }

    /// Insert or update a vehicle record keyed by normalized uppercase VIN.
    pub fn upsert_vehicle(&self, vehicle: &VehicleRecord) -> Result<(), CoreError> {
        let now = now_unix_ms();
        let vin = vehicle.vin.trim().to_ascii_uppercase();
        let created = if vehicle.created_at_ms > 0 {
            vehicle.created_at_ms
        } else {
            now
        };
        self.conn.execute(
            "INSERT INTO vehicles (
                vin, make, model, project, dam, image_path, mileage_km, created_at_ms, updated_at_ms
            ) VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9)
            ON CONFLICT(vin) DO UPDATE SET
                make = excluded.make,
                model = excluded.model,
                project = excluded.project,
                dam = excluded.dam,
                image_path = excluded.image_path,
                mileage_km = excluded.mileage_km,
                updated_at_ms = excluded.updated_at_ms",
            params![
                vin,
                vehicle.make,
                vehicle.model,
                vehicle.project,
                vehicle.dam,
                vehicle.image_path,
                vehicle.mileage_km.map(i64::from),
                created as i64,
                now as i64,
            ],
        )?;
        Ok(())
    }

    /// Fetch a single vehicle by VIN.
    pub fn get_vehicle(&self, vin: &str) -> Result<Option<VehicleRecord>, CoreError> {
        let norm_vin = vin.trim().to_ascii_uppercase();
        self.conn
            .query_row(
                "SELECT vin, make, model, project, dam, image_path, mileage_km, created_at_ms, updated_at_ms
                 FROM vehicles WHERE vin = ?1",
                params![norm_vin],
                row_to_vehicle,
            )
            .optional()
            .map_err(CoreError::from)
    }

    /// List all saved vehicles, most recently updated first.
    pub fn list_vehicles(&self) -> Result<Vec<VehicleRecord>, CoreError> {
        let mut stmt = self.conn.prepare(
            "SELECT vin, make, model, project, dam, image_path, mileage_km, created_at_ms, updated_at_ms
             FROM vehicles ORDER BY updated_at_ms DESC, vin ASC",
        )?;
        let rows = stmt.query_map([], row_to_vehicle)?;
        let mut out = Vec::new();
        for row in rows {
            out.push(row?);
        }
        Ok(out)
    }

    /// Delete a vehicle and (via `ON DELETE CASCADE`) its scan history and telecoding backups.
    pub fn delete_vehicle(&self, vin: &str) -> Result<bool, CoreError> {
        let norm_vin = vin.trim().to_ascii_uppercase();
        let affected = self
            .conn
            .execute("DELETE FROM vehicles WHERE vin = ?1", params![norm_vin])?;
        Ok(affected > 0)
    }

    /// Record a Global Test scan snapshot for `vin` and automatically calculate
    /// `added_dtcs` and `resolved_dtcs` relative to the immediately preceding scan.
    ///
    /// If the vehicle does not yet exist in `vehicles`, a placeholder vehicle row is inserted
    /// automatically so foreign-key integrity is preserved.
    pub fn record_scan(
        &self,
        vin: &str,
        mileage_km: Option<u32>,
        battery_voltage: Option<f32>,
        results: &[GlobalTestResult],
    ) -> Result<ScanHistoryEntry, CoreError> {
        let norm_vin = vin.trim().to_ascii_uppercase();
        if self.get_vehicle(&norm_vin)?.is_none() {
            self.upsert_vehicle(&VehicleRecord {
                vin: norm_vin.clone(),
                make: "PSA".into(),
                model: "Unknown".into(),
                project: String::new(),
                dam: None,
                image_path: None,
                mileage_km,
                created_at_ms: 0,
                updated_at_ms: 0,
            })?;
        } else if let Some(km) = mileage_km {
            let _ = self.conn.execute(
                "UPDATE vehicles SET mileage_km = ?1, updated_at_ms = ?2 WHERE vin = ?3",
                params![i64::from(km), now_unix_ms() as i64, norm_vin],
            );
        }

        // Load previous scan's DTC set for delta computation.
        let prev_results_json: Option<String> = self
            .conn
            .query_row(
                "SELECT results_json FROM scan_history
                 WHERE vin = ?1
                 ORDER BY timestamp_ms DESC, id DESC
                 LIMIT 1",
                params![norm_vin],
                |r| r.get(0),
            )
            .optional()?;

        let prev_set: BTreeSet<DtcRef> = match prev_results_json {
            Some(json) => {
                let prev_results: Vec<GlobalTestResult> = serde_json::from_str(&json)?;
                extract_dtc_set(&prev_results)
            }
            None => BTreeSet::new(),
        };

        let curr_set = extract_dtc_set(results);
        let added_dtcs: Vec<DtcRef> = curr_set.difference(&prev_set).cloned().collect();
        let resolved_dtcs: Vec<DtcRef> = prev_set.difference(&curr_set).cloned().collect();

        let timestamp_ms = now_unix_ms();
        let ecu_count = results.iter().filter(|r| r.responded).count();
        let total_dtcs: usize = results.iter().map(|r| r.dtcs.len()).sum();

        let results_json = serde_json::to_string(results)?;
        let added_json = serde_json::to_string(&added_dtcs)?;
        let resolved_json = serde_json::to_string(&resolved_dtcs)?;

        self.conn.execute(
            "INSERT INTO scan_history (
                vin, timestamp_ms, mileage_km, battery_voltage,
                ecu_count, total_dtcs, results_json, added_dtcs_json, resolved_dtcs_json
            ) VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9)",
            params![
                norm_vin,
                timestamp_ms as i64,
                mileage_km.map(i64::from),
                battery_voltage.map(f64::from),
                ecu_count as i64,
                total_dtcs as i64,
                results_json,
                added_json,
                resolved_json,
            ],
        )?;

        let id = self.conn.last_insert_rowid();
        Ok(ScanHistoryEntry {
            id,
            vin: norm_vin,
            timestamp_ms,
            mileage_km,
            battery_voltage,
            ecu_count,
            total_dtcs,
            results: results.to_vec(),
            added_dtcs,
            resolved_dtcs,
        })
    }

    /// List all scan history entries for `vin`, newest first.
    pub fn list_scans(&self, vin: &str) -> Result<Vec<ScanHistoryEntry>, CoreError> {
        let norm_vin = vin.trim().to_ascii_uppercase();
        let mut stmt = self.conn.prepare(
            "SELECT id, vin, timestamp_ms, mileage_km, battery_voltage,
                    ecu_count, total_dtcs, results_json, added_dtcs_json, resolved_dtcs_json
             FROM scan_history
             WHERE vin = ?1
             ORDER BY timestamp_ms DESC, id DESC",
        )?;

        let mut out = Vec::new();
        let mut rows = stmt.query(params![norm_vin])?;
        while let Some(row) = rows.next()? {
            let results_json: String = row.get(7)?;
            let added_json: String = row.get(8)?;
            let resolved_json: String = row.get(9)?;

            out.push(ScanHistoryEntry {
                id: row.get(0)?,
                vin: row.get(1)?,
                timestamp_ms: row.get::<_, i64>(2)? as u64,
                mileage_km: row.get::<_, Option<i64>>(3)?.map(|v| v as u32),
                battery_voltage: row.get::<_, Option<f64>>(4)?.map(|v| v as f32),
                ecu_count: row.get::<_, i64>(5)? as usize,
                total_dtcs: row.get::<_, i64>(6)? as usize,
                results: serde_json::from_str(&results_json)?,
                added_dtcs: serde_json::from_str(&added_json)?,
                resolved_dtcs: serde_json::from_str(&resolved_json)?,
            });
        }
        Ok(out)
    }

    /// Persist a verified [`TelecodingSnapshot`] in My Garage.
    pub fn save_telecoding_snapshot(
        &self,
        snapshot: &TelecodingSnapshot,
    ) -> Result<(), CoreError> {
        if !snapshot.verify_checksum() {
            return Err(CoreError::Telecoding(format!(
                "refusing to save corrupted telecoding snapshot '{}'",
                snapshot.id
            )));
        }
        let norm_vin = snapshot.vin.trim().to_ascii_uppercase();
        if self.get_vehicle(&norm_vin)?.is_none() {
            self.upsert_vehicle(&VehicleRecord {
                vin: norm_vin.clone(),
                make: "PSA".into(),
                model: "Unknown".into(),
                project: String::new(),
                dam: None,
                image_path: None,
                mileage_km: None,
                created_at_ms: 0,
                updated_at_ms: 0,
            })?;
        }
        let json = serde_json::to_string(snapshot)?;
        self.conn.execute(
            "INSERT OR REPLACE INTO telecoding_snapshots (
                id, vin, ecu_id, timestamp_ms, label, snapshot_json, checksum_sha256
            ) VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7)",
            params![
                snapshot.id,
                norm_vin,
                snapshot.ecu_id,
                snapshot.timestamp_unix_ms as i64,
                snapshot.label,
                json,
                snapshot.checksum_sha256,
            ],
        )?;
        Ok(())
    }

    /// List stored telecoding snapshots for a vehicle, optionally filtered by `ecu_id`.
    pub fn list_telecoding_snapshots(
        &self,
        vin: &str,
        ecu_id: Option<&str>,
    ) -> Result<Vec<TelecodingSnapshot>, CoreError> {
        let norm_vin = vin.trim().to_ascii_uppercase();
        let mut out = Vec::new();
        if let Some(ecu) = ecu_id {
            let mut stmt = self.conn.prepare(
                "SELECT snapshot_json FROM telecoding_snapshots
                 WHERE vin = ?1 AND ecu_id = ?2
                 ORDER BY timestamp_ms DESC",
            )?;
            let mut rows = stmt.query(params![norm_vin, ecu])?;
            while let Some(row) = rows.next()? {
                let json: String = row.get(0)?;
                out.push(serde_json::from_str(&json)?);
            }
        } else {
            let mut stmt = self.conn.prepare(
                "SELECT snapshot_json FROM telecoding_snapshots
                 WHERE vin = ?1
                 ORDER BY timestamp_ms DESC",
            )?;
            let mut rows = stmt.query(params![norm_vin])?;
            while let Some(row) = rows.next()? {
                let json: String = row.get(0)?;
                out.push(serde_json::from_str(&json)?);
            }
        }
        Ok(out)
    }
}

fn row_to_vehicle(row: &rusqlite::Row<'_>) -> rusqlite::Result<VehicleRecord> {
    Ok(VehicleRecord {
        vin: row.get(0)?,
        make: row.get(1)?,
        model: row.get(2)?,
        project: row.get(3)?,
        dam: row.get(4)?,
        image_path: row.get(5)?,
        mileage_km: row.get::<_, Option<i64>>(6)?.map(|v| v as u32),
        created_at_ms: row.get::<_, i64>(7)? as u64,
        updated_at_ms: row.get::<_, i64>(8)? as u64,
    })
}

fn extract_dtc_set(results: &[GlobalTestResult]) -> BTreeSet<DtcRef> {
    let mut set = BTreeSet::new();
    for res in results {
        for dtc in &res.dtcs {
            set.insert(DtcRef {
                ecu_id: res.target.id.clone(),
                code: dtc.code.clone(),
            });
        }
    }
    set
}

fn now_unix_ms() -> u64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_millis() as u64)
        .unwrap_or(0)
}

#[cfg(test)]
mod tests {
    use super::*;
    use pp2000_hal::CanPinPair;
    use pp2000_proto::psa_catalog::{EcuProtocol, PsaEcuTarget};
    use pp2000_proto::uds::DtcRecord;
    use std::collections::BTreeMap;

    fn mock_result(ecu_id: &str, codes: &[&str]) -> GlobalTestResult {
        GlobalTestResult {
            target: PsaEcuTarget {
                id: ecu_id.into(),
                name: ecu_id.into(),
                family: "Test".into(),
                protocol: EcuProtocol::Uds,
                tx_id: 0x7E0,
                rx_id: 0x7E8,
                pins: CanPinPair::Pins6And14,
                baud: 500_000,
                pad_frames: true,
            },
            responded: true,
            detected_protocol: Some(EcuProtocol::Uds),
            identification: None,
            dtc_count: Some(codes.len()),
            dtcs: codes
                .iter()
                .map(|c| DtcRecord {
                    code: (*c).into(),
                    raw: vec![0, 0, 0],
                    status: 0x09,
                    confirmed: true,
                    pending: false,
                    test_failed: true,
                    mil_on: false,
                })
                .collect(),
            error: None,
        }
    }

    #[test]
    fn vehicle_crud_and_scan_dtc_delta() {
        let store = GarageStore::open_in_memory().unwrap();
        let vin = "VF34C5FW09S123456";

        store
            .upsert_vehicle(&VehicleRecord {
                vin: vin.into(),
                make: "Peugeot".into(),
                model: "308 T7".into(),
                project: "T7".into(),
                dam: Some("1184289".into()),
                image_path: Some("assets/308_t7.png".into()),
                mileage_km: Some(142_500),
                created_at_ms: 0,
                updated_at_ms: 0,
            })
            .unwrap();

        let vehicles = store.list_vehicles().unwrap();
        assert_eq!(vehicles.len(), 1);
        assert_eq!(vehicles[0].model, "308 T7");

        // First scan: P0118 and P0301 in ECM_UDS
        let scan1 = store
            .record_scan(
                vin,
                Some(142_500),
                Some(12.6),
                &[mock_result("ECM_UDS", &["P0118", "P0301"])],
            )
            .unwrap();
        assert_eq!(scan1.total_dtcs, 2);
        assert_eq!(scan1.added_dtcs.len(), 2);
        assert!(scan1.resolved_dtcs.is_empty());

        // Second scan: P0301 resolved, C1335 added in ABS_CAN2004
        let scan2 = store
            .record_scan(
                vin,
                Some(142_900),
                Some(12.4),
                &[
                    mock_result("ECM_UDS", &["P0118"]),
                    mock_result("ABS_CAN2004", &["C1335"]),
                ],
            )
            .unwrap();
        assert_eq!(
            scan2.added_dtcs,
            vec![DtcRef {
                ecu_id: "ABS_CAN2004".into(),
                code: "C1335".into(),
            }]
        );
        assert_eq!(
            scan2.resolved_dtcs,
            vec![DtcRef {
                ecu_id: "ECM_UDS".into(),
                code: "P0301".into(),
            }]
        );

        let history = store.list_scans(vin).unwrap();
        assert_eq!(history.len(), 2);
        assert_eq!(history[0].id, scan2.id);

        // Telecoding backup persistence
        let snap = TelecodingSnapshot::new(
            vin,
            "BSI",
            BTreeMap::from([("C0".into(), "010203".into())]),
            BTreeMap::new(),
            Some("Before retrofit".into()),
        )
        .unwrap();
        store.save_telecoding_snapshot(&snap).unwrap();
        let snaps = store.list_telecoding_snapshots(vin, Some("BSI")).unwrap();
        assert_eq!(snaps.len(), 1);
        assert_eq!(snaps[0].checksum_sha256, snap.checksum_sha256);

        // Cascade delete
        assert!(store.delete_vehicle(vin).unwrap());
        assert!(store.list_scans(vin).unwrap().is_empty());
    }
}
