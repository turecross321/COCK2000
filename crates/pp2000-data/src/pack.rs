//! Unified `pp2000.pack` SQLite diagnostic database (`DataPack`).
//!
//! Stores normalized vehicle catalogs, VIN prefix mappings, ECU variants, DTC definitions,
//! live parameters, `CONVFORM` scaling formulas, `STATES` enums, localized `i18n` strings,
//! parsed flowchart ASTs (`procedures`), bus `protocols`, and VAN BSI `van_gateways`.

use crate::tree_parser::DiagnosticTree;
use crate::DataError;
use rusqlite::{params, Connection, OptionalExtension};
use serde::{Deserialize, Serialize};
use std::path::Path;

/// Schema version stored in the `meta` table.
pub const PACK_SCHEMA_VERSION: &str = "1";

/// Unified SQLite-backed diagnostic data pack (`pp2000.pack`).
pub struct DataPack {
    conn: Connection,
}

/// Vehicle catalog row.
#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
pub struct VehicleRecord {
    pub code: String,
    pub make: String,
    pub commercial_name: String,
    pub project_code: Option<String>,
    pub architecture: Option<String>,
    pub protocol: Option<String>,
}

/// VIN prefix lookup match.
#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
pub struct VinPrefixRecord {
    pub prefix: String,
    pub make: String,
    pub vehicle_code: String,
    pub project_code: Option<String>,
    pub architecture: Option<String>,
    pub notes: Option<String>,
}

/// ECU variant row.
#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
pub struct EcuVariantRecord {
    pub ecu_name: String,
    pub variant_name: String,
    pub family: String,
    pub protocol: Option<String>,
    pub tx_id: Option<String>,
    pub rx_id: Option<String>,
    pub init_frame: Option<String>,
    pub reco_frame: Option<String>,
}

/// DTC catalog entry.
#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
pub struct DtcRecord {
    pub ecu_family: String,
    pub code: String,
    pub label: String,
    pub description: Option<String>,
    pub severity: Option<String>,
}

/// Live parameter definition row.
#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
pub struct ParamRecord {
    pub ecu_family: String,
    pub name: String,
    pub label: String,
    pub service_id: Option<u8>,
    pub did: Option<u16>,
    pub bit_offset: usize,
    pub bit_len: usize,
    pub big_endian: bool,
    pub signed: bool,
    pub encoding: String,
    pub factor: f64,
    pub offset: f64,
    pub unit: Option<String>,
}

/// Bus protocol entry.
#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
pub struct ProtocolRecord {
    pub name: String,
    pub bus_type: String,
    pub baudrate: Option<u32>,
    pub sample_point: Option<f64>,
    pub pin_high: Option<u8>,
    pub pin_low: Option<u8>,
    pub descriptor_json: Option<String>,
}

/// Row counts across all tables in a [`DataPack`].
#[derive(Debug, Clone, Default, Serialize, Deserialize, PartialEq, Eq)]
pub struct PackStats {
    pub vehicles: usize,
    pub vin_prefixes: usize,
    pub ecu_variants: usize,
    pub dtcs: usize,
    pub params: usize,
    pub conv_forms: usize,
    pub states: usize,
    pub i18n: usize,
    pub procedures: usize,
    pub protocols: usize,
    pub van_gateways: usize,
}

const SCHEMA_SQL: &str = r#"
PRAGMA journal_mode = WAL;
PRAGMA synchronous = NORMAL;
PRAGMA foreign_keys = ON;

CREATE TABLE IF NOT EXISTS meta (
    key TEXT PRIMARY KEY,
    value TEXT NOT NULL
);

CREATE TABLE IF NOT EXISTS vehicles (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    code TEXT NOT NULL UNIQUE,
    make TEXT NOT NULL,
    commercial_name TEXT NOT NULL,
    project_code TEXT,
    architecture TEXT,
    protocol TEXT
);

CREATE TABLE IF NOT EXISTS vin_prefixes (
    prefix TEXT PRIMARY KEY,
    make TEXT NOT NULL,
    vehicle_code TEXT NOT NULL,
    project_code TEXT,
    architecture TEXT,
    notes TEXT
);

CREATE TABLE IF NOT EXISTS ecu_variants (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    ecu_name TEXT NOT NULL,
    variant_name TEXT NOT NULL UNIQUE,
    family TEXT NOT NULL,
    protocol TEXT,
    tx_id TEXT,
    rx_id TEXT,
    init_frame TEXT,
    reco_frame TEXT
);
CREATE INDEX IF NOT EXISTS idx_ecu_variants_family ON ecu_variants(family);

CREATE TABLE IF NOT EXISTS dtcs (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    ecu_family TEXT NOT NULL,
    code TEXT NOT NULL,
    label TEXT NOT NULL,
    description TEXT,
    severity TEXT,
    UNIQUE(ecu_family, code)
);
CREATE INDEX IF NOT EXISTS idx_dtcs_code ON dtcs(code);

CREATE TABLE IF NOT EXISTS conv_forms (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    name TEXT UNIQUE,
    factor REAL NOT NULL DEFAULT 1.0,
    offset REAL NOT NULL DEFAULT 0.0,
    formula TEXT,
    unit TEXT
);

CREATE TABLE IF NOT EXISTS params (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    ecu_family TEXT NOT NULL,
    name TEXT NOT NULL,
    label TEXT NOT NULL,
    service_id INTEGER,
    did INTEGER,
    bit_offset INTEGER NOT NULL,
    bit_len INTEGER NOT NULL,
    big_endian INTEGER NOT NULL DEFAULT 1,
    signed INTEGER NOT NULL DEFAULT 0,
    encoding TEXT NOT NULL DEFAULT 'UNM',
    conv_form_id INTEGER REFERENCES conv_forms(id),
    unit TEXT,
    UNIQUE(ecu_family, name)
);
CREATE INDEX IF NOT EXISTS idx_params_family ON params(ecu_family);

CREATE TABLE IF NOT EXISTS states (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    param_id INTEGER NOT NULL REFERENCES params(id) ON DELETE CASCADE,
    raw_value INTEGER,
    min_value INTEGER,
    max_value INTEGER,
    label TEXT NOT NULL
);
CREATE INDEX IF NOT EXISTS idx_states_param ON states(param_id);

CREATE TABLE IF NOT EXISTS i18n (
    dict TEXT NOT NULL,
    lang TEXT NOT NULL,
    phrase_id INTEGER NOT NULL,
    text TEXT NOT NULL,
    PRIMARY KEY (dict, lang, phrase_id)
);

CREATE TABLE IF NOT EXISTS procedures (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    path TEXT NOT NULL UNIQUE,
    format TEXT NOT NULL,
    title TEXT,
    role TEXT,
    ast_json TEXT NOT NULL
);

CREATE TABLE IF NOT EXISTS protocols (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    name TEXT NOT NULL UNIQUE,
    bus_type TEXT NOT NULL,
    baudrate INTEGER,
    sample_point REAL,
    pin_high INTEGER,
    pin_low INTEGER,
    descriptor_json TEXT
);

CREATE TABLE IF NOT EXISTS van_gateways (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    protocol_type TEXT NOT NULL,
    ecu_family TEXT NOT NULL,
    byte_index INTEGER NOT NULL,
    bit_index INTEGER NOT NULL,
    UNIQUE(protocol_type, ecu_family)
);
"#;

impl DataPack {
    /// Creates (or initializes) a `pp2000.pack` SQLite database at `path`.
    pub fn create(path: impl AsRef<Path>) -> Result<Self, DataError> {
        let conn = Connection::open(path)?;
        let pack = Self { conn };
        pack.init_schema()?;
        Ok(pack)
    }

    /// Creates an in-memory `DataPack` (useful for tests or ephemeral sessions).
    pub fn create_in_memory() -> Result<Self, DataError> {
        let conn = Connection::open_in_memory()?;
        let pack = Self { conn };
        pack.init_schema()?;
        Ok(pack)
    }

    /// Opens an existing `pp2000.pack` SQLite database.
    pub fn open(path: impl AsRef<Path>) -> Result<Self, DataError> {
        let conn = Connection::open(path)?;
        Ok(Self { conn })
    }

    /// Exposes the underlying `rusqlite::Connection` for advanced queries.
    pub fn connection(&self) -> &Connection {
        &self.conn
    }

    fn init_schema(&self) -> Result<(), DataError> {
        self.conn.execute_batch(SCHEMA_SQL)?;
        self.set_meta("schema_version", PACK_SCHEMA_VERSION)?;
        Ok(())
    }

    /// Sets a key-value pair in the `meta` table.
    pub fn set_meta(&self, key: &str, value: &str) -> Result<(), DataError> {
        self.conn.execute(
            "INSERT INTO meta (key, value) VALUES (?1, ?2)
             ON CONFLICT(key) DO UPDATE SET value = excluded.value",
            params![key, value],
        )?;
        Ok(())
    }

    /// Retrieves a value from the `meta` table.
    pub fn get_meta(&self, key: &str) -> Result<Option<String>, DataError> {
        let val = self
            .conn
            .query_row("SELECT value FROM meta WHERE key = ?1", params![key], |r| {
                r.get(0)
            })
            .optional()?;
        Ok(val)
    }

    /// Bulk-inserts localization strings into `i18n` inside a single transaction.
    pub fn insert_i18n_batch(
        &mut self,
        dict: &str,
        lang: &str,
        entries: &[(u32, &str)],
    ) -> Result<usize, DataError> {
        let tx = self.conn.transaction()?;
        {
            let mut stmt = tx.prepare(
                "INSERT INTO i18n (dict, lang, phrase_id, text) VALUES (?1, ?2, ?3, ?4)
                 ON CONFLICT(dict, lang, phrase_id) DO UPDATE SET text = excluded.text",
            )?;
            for &(id, text) in entries {
                stmt.execute(params![dict, lang, id as i64, text])?;
            }
        }
        tx.commit()?;
        Ok(entries.len())
    }

    /// Inserts or replaces a parsed [`DiagnosticTree`] procedure AST.
    pub fn insert_procedure(&self, path: &str, tree: &DiagnosticTree) -> Result<(), DataError> {
        let format = format!("{:?}", tree.format);
        let ast_json = serde_json::to_string(tree)?;
        self.conn.execute(
            "INSERT INTO procedures (path, format, title, role, ast_json)
             VALUES (?1, ?2, ?3, ?4, ?5)
             ON CONFLICT(path) DO UPDATE SET
               format = excluded.format,
               title = excluded.title,
               role = excluded.role,
               ast_json = excluded.ast_json",
            params![path, format, tree.title, tree.role, ast_json],
        )?;
        Ok(())
    }

    /// Inserts or updates a DTC definition.
    pub fn insert_dtc(&self, dtc: &DtcRecord) -> Result<(), DataError> {
        self.conn.execute(
            "INSERT INTO dtcs (ecu_family, code, label, description, severity)
             VALUES (?1, ?2, ?3, ?4, ?5)
             ON CONFLICT(ecu_family, code) DO UPDATE SET
               label = excluded.label,
               description = excluded.description,
               severity = excluded.severity",
            params![
                dtc.ecu_family,
                dtc.code,
                dtc.label,
                dtc.description,
                dtc.severity
            ],
        )?;
        Ok(())
    }

    /// Inserts or updates a vehicle entry.
    pub fn insert_vehicle(&self, v: &VehicleRecord) -> Result<(), DataError> {
        self.conn.execute(
            "INSERT INTO vehicles (code, make, commercial_name, project_code, architecture, protocol)
             VALUES (?1, ?2, ?3, ?4, ?5, ?6)
             ON CONFLICT(code) DO UPDATE SET
               make = excluded.make,
               commercial_name = excluded.commercial_name,
               project_code = excluded.project_code,
               architecture = excluded.architecture,
               protocol = excluded.protocol",
            params![
                v.code,
                v.make,
                v.commercial_name,
                v.project_code,
                v.architecture,
                v.protocol
            ],
        )?;
        Ok(())
    }

    /// Inserts or updates a VIN prefix mapping.
    pub fn insert_vin_prefix(&self, vp: &VinPrefixRecord) -> Result<(), DataError> {
        self.conn.execute(
            "INSERT INTO vin_prefixes (prefix, make, vehicle_code, project_code, architecture, notes)
             VALUES (?1, ?2, ?3, ?4, ?5, ?6)
             ON CONFLICT(prefix) DO UPDATE SET
               make = excluded.make,
               vehicle_code = excluded.vehicle_code,
               project_code = excluded.project_code,
               architecture = excluded.architecture,
               notes = excluded.notes",
            params![
                vp.prefix,
                vp.make,
                vp.vehicle_code,
                vp.project_code,
                vp.architecture,
                vp.notes
            ],
        )?;
        Ok(())
    }

    /// Inserts or updates an ECU variant entry.
    pub fn insert_ecu_variant(&self, ecu: &EcuVariantRecord) -> Result<(), DataError> {
        self.conn.execute(
            "INSERT INTO ecu_variants (ecu_name, variant_name, family, protocol, tx_id, rx_id, init_frame, reco_frame)
             VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8)
             ON CONFLICT(variant_name) DO UPDATE SET
               ecu_name = excluded.ecu_name,
               family = excluded.family,
               protocol = excluded.protocol,
               tx_id = excluded.tx_id,
               rx_id = excluded.rx_id,
               init_frame = excluded.init_frame,
               reco_frame = excluded.reco_frame",
            params![
                ecu.ecu_name,
                ecu.variant_name,
                ecu.family,
                ecu.protocol,
                ecu.tx_id,
                ecu.rx_id,
                ecu.init_frame,
                ecu.reco_frame
            ],
        )?;
        Ok(())
    }

    /// Inserts or updates a protocol descriptor entry.
    pub fn insert_protocol(&self, proto: &ProtocolRecord) -> Result<(), DataError> {
        self.conn.execute(
            "INSERT INTO protocols (name, bus_type, baudrate, sample_point, pin_high, pin_low, descriptor_json)
             VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7)
             ON CONFLICT(name) DO UPDATE SET
               bus_type = excluded.bus_type,
               baudrate = excluded.baudrate,
               sample_point = excluded.sample_point,
               pin_high = excluded.pin_high,
               pin_low = excluded.pin_low,
               descriptor_json = excluded.descriptor_json",
            params![
                proto.name,
                proto.bus_type,
                proto.baudrate.map(|v| v as i64),
                proto.sample_point,
                proto.pin_high.map(|v| v as i64),
                proto.pin_low.map(|v| v as i64),
                proto.descriptor_json
            ],
        )?;
        Ok(())
    }

    /// Inserts a `CONVFORM` scaling formula and returns its row ID.
    pub fn insert_conv_form(
        &self,
        name: Option<&str>,
        factor: f64,
        offset: f64,
        formula: Option<&str>,
        unit: Option<&str>,
    ) -> Result<i64, DataError> {
        self.conn.execute(
            "INSERT INTO conv_forms (name, factor, offset, formula, unit)
             VALUES (?1, ?2, ?3, ?4, ?5)
             ON CONFLICT(name) DO UPDATE SET
               factor = excluded.factor,
               offset = excluded.offset,
               formula = excluded.formula,
               unit = excluded.unit",
            params![name, factor, offset, formula, unit],
        )?;
        if let Some(n) = name {
            let id: i64 = self.conn.query_row(
                "SELECT id FROM conv_forms WHERE name = ?1",
                params![n],
                |r| r.get(0),
            )?;
            Ok(id)
        } else {
            Ok(self.conn.last_insert_rowid())
        }
    }

    /// Inserts or updates a live parameter definition and returns its row ID.
    #[allow(clippy::too_many_arguments)]
    pub fn insert_param(
        &self,
        ecu_family: &str,
        name: &str,
        label: &str,
        service_id: Option<u8>,
        did: Option<u16>,
        bit_offset: usize,
        bit_len: usize,
        big_endian: bool,
        signed: bool,
        encoding: &str,
        conv_form_id: Option<i64>,
        unit: Option<&str>,
    ) -> Result<i64, DataError> {
        self.conn.execute(
            "INSERT INTO params (
                ecu_family, name, label, service_id, did, bit_offset, bit_len,
                big_endian, signed, encoding, conv_form_id, unit
             ) VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, ?11, ?12)
             ON CONFLICT(ecu_family, name) DO UPDATE SET
               label = excluded.label,
               service_id = excluded.service_id,
               did = excluded.did,
               bit_offset = excluded.bit_offset,
               bit_len = excluded.bit_len,
               big_endian = excluded.big_endian,
               signed = excluded.signed,
               encoding = excluded.encoding,
               conv_form_id = excluded.conv_form_id,
               unit = excluded.unit",
            params![
                ecu_family,
                name,
                label,
                service_id.map(|v| v as i64),
                did.map(|v| v as i64),
                bit_offset as i64,
                bit_len as i64,
                if big_endian { 1i64 } else { 0i64 },
                if signed { 1i64 } else { 0i64 },
                encoding,
                conv_form_id,
                unit
            ],
        )?;
        let id: i64 = self.conn.query_row(
            "SELECT id FROM params WHERE ecu_family = ?1 AND name = ?2",
            params![ecu_family, name],
            |r| r.get(0),
        )?;
        Ok(id)
    }

    /// Inserts a discrete state mapping for a parameter.
    pub fn insert_state(
        &self,
        param_id: i64,
        raw_value: Option<i64>,
        min_value: Option<i64>,
        max_value: Option<i64>,
        label: &str,
    ) -> Result<(), DataError> {
        self.conn.execute(
            "INSERT INTO states (param_id, raw_value, min_value, max_value, label)
             VALUES (?1, ?2, ?3, ?4, ?5)",
            params![param_id, raw_value, min_value, max_value, label],
        )?;
        Ok(())
    }

    /// Inserts or updates a VAN BSI gateway presence bitmask entry.
    pub fn insert_van_gateway(
        &self,
        protocol_type: &str,
        ecu_family: &str,
        byte_index: u8,
        bit_index: u8,
    ) -> Result<(), DataError> {
        self.conn.execute(
            "INSERT INTO van_gateways (protocol_type, ecu_family, byte_index, bit_index)
             VALUES (?1, ?2, ?3, ?4)
             ON CONFLICT(protocol_type, ecu_family) DO UPDATE SET
               byte_index = excluded.byte_index,
               bit_index = excluded.bit_index",
            params![protocol_type, ecu_family, byte_index as i64, bit_index as i64],
        )?;
        Ok(())
    }

    /// Looks up the longest matching VIN prefix for a full or partial VIN (case-insensitive).
    pub fn lookup_vin_prefix(&self, vin: &str) -> Result<Option<VinPrefixRecord>, DataError> {
        let upper = vin.trim().to_ascii_uppercase();
        let row = self
            .conn
            .query_row(
                "SELECT prefix, make, vehicle_code, project_code, architecture, notes
                 FROM vin_prefixes
                 WHERE ?1 LIKE prefix || '%'
                 ORDER BY LENGTH(prefix) DESC
                 LIMIT 1",
                params![upper],
                |r| {
                    Ok(VinPrefixRecord {
                        prefix: r.get(0)?,
                        make: r.get(1)?,
                        vehicle_code: r.get(2)?,
                        project_code: r.get(3)?,
                        architecture: r.get(4)?,
                        notes: r.get(5)?,
                    })
                },
            )
            .optional()?;
        Ok(row)
    }

    /// Looks up a DTC by code and optional `ecu_family`.
    /// When `ecu_family` is `Some`, prefers an exact family match and falls back to `"GENERIC"`.
    pub fn lookup_dtc(
        &self,
        code: &str,
        ecu_family: Option<&str>,
    ) -> Result<Option<DtcRecord>, DataError> {
        let upper = code.trim().to_ascii_uppercase();
        if let Some(fam) = ecu_family {
            let exact = self
                .conn
                .query_row(
                    "SELECT ecu_family, code, label, description, severity
                     FROM dtcs WHERE code = ?1 AND ecu_family = ?2 LIMIT 1",
                    params![upper, fam],
                    row_to_dtc,
                )
                .optional()?;
            if exact.is_some() {
                return Ok(exact);
            }
        }
        let fallback = self
            .conn
            .query_row(
                "SELECT ecu_family, code, label, description, severity
                 FROM dtcs WHERE code = ?1
                 ORDER BY CASE WHEN ecu_family = 'GENERIC' THEN 0 ELSE 1 END
                 LIMIT 1",
                params![upper],
                row_to_dtc,
            )
            .optional()?;
        Ok(fallback)
    }

    /// Looks up a localized string from `i18n`.
    pub fn lookup_i18n(
        &self,
        dict: &str,
        lang: &str,
        phrase_id: u32,
    ) -> Result<Option<String>, DataError> {
        let val = self
            .conn
            .query_row(
                "SELECT text FROM i18n WHERE dict = ?1 AND lang = ?2 AND phrase_id = ?3",
                params![dict, lang, phrase_id as i64],
                |r| r.get(0),
            )
            .optional()?;
        Ok(val)
    }

    /// Lists all vehicles ordered by make and commercial name.
    pub fn list_vehicles(&self) -> Result<Vec<VehicleRecord>, DataError> {
        let mut stmt = self.conn.prepare(
            "SELECT code, make, commercial_name, project_code, architecture, protocol
             FROM vehicles ORDER BY make, commercial_name",
        )?;
        let rows = stmt.query_map([], |r| {
            Ok(VehicleRecord {
                code: r.get(0)?,
                make: r.get(1)?,
                commercial_name: r.get(2)?,
                project_code: r.get(3)?,
                architecture: r.get(4)?,
                protocol: r.get(5)?,
            })
        })?;
        let mut out = Vec::new();
        for row in rows {
            out.push(row?);
        }
        Ok(out)
    }

    /// Lists live parameters for an ECU family (or all families if `None`).
    pub fn list_params(&self, ecu_family: Option<&str>) -> Result<Vec<ParamRecord>, DataError> {
        let sql = match ecu_family {
            Some(_) => {
                "SELECT p.ecu_family, p.name, p.label, p.service_id, p.did,
                        p.bit_offset, p.bit_len, p.big_endian, p.signed, p.encoding,
                        COALESCE(c.factor, 1.0), COALESCE(c.offset, 0.0), COALESCE(p.unit, c.unit)
                 FROM params p
                 LEFT JOIN conv_forms c ON p.conv_form_id = c.id
                 WHERE p.ecu_family = ?1
                 ORDER BY p.name"
            }
            None => {
                "SELECT p.ecu_family, p.name, p.label, p.service_id, p.did,
                        p.bit_offset, p.bit_len, p.big_endian, p.signed, p.encoding,
                        COALESCE(c.factor, 1.0), COALESCE(c.offset, 0.0), COALESCE(p.unit, c.unit)
                 FROM params p
                 LEFT JOIN conv_forms c ON p.conv_form_id = c.id
                 ORDER BY p.ecu_family, p.name"
            }
        };

        let mut stmt = self.conn.prepare(sql)?;
        let mapper = |r: &rusqlite::Row<'_>| -> rusqlite::Result<ParamRecord> {
            Ok(ParamRecord {
                ecu_family: r.get(0)?,
                name: r.get(1)?,
                label: r.get(2)?,
                service_id: r.get::<_, Option<i64>>(3)?.map(|v| v as u8),
                did: r.get::<_, Option<i64>>(4)?.map(|v| v as u16),
                bit_offset: r.get::<_, i64>(5)? as usize,
                bit_len: r.get::<_, i64>(6)? as usize,
                big_endian: r.get::<_, i64>(7)? != 0,
                signed: r.get::<_, i64>(8)? != 0,
                encoding: r.get(9)?,
                factor: r.get(10)?,
                offset: r.get(11)?,
                unit: r.get(12)?,
            })
        };

        let mut out = Vec::new();
        if let Some(fam) = ecu_family {
            for row in stmt.query_map(params![fam], mapper)? {
                out.push(row?);
            }
        } else {
            for row in stmt.query_map([], mapper)? {
                out.push(row?);
            }
        }
        Ok(out)
    }

    /// Loads and deserializes a stored procedure AST by path.
    pub fn get_procedure(&self, path: &str) -> Result<Option<DiagnosticTree>, DataError> {
        let json: Option<String> = self
            .conn
            .query_row(
                "SELECT ast_json FROM procedures WHERE path = ?1",
                params![path],
                |r| r.get(0),
            )
            .optional()?;
        match json {
            Some(s) => Ok(Some(serde_json::from_str(&s)?)),
            None => Ok(None),
        }
    }

    /// Returns row counts across all tables in the pack.
    pub fn get_stats(&self) -> Result<PackStats, DataError> {
        Ok(PackStats {
            vehicles: self.count_table("vehicles")?,
            vin_prefixes: self.count_table("vin_prefixes")?,
            ecu_variants: self.count_table("ecu_variants")?,
            dtcs: self.count_table("dtcs")?,
            params: self.count_table("params")?,
            conv_forms: self.count_table("conv_forms")?,
            states: self.count_table("states")?,
            i18n: self.count_table("i18n")?,
            procedures: self.count_table("procedures")?,
            protocols: self.count_table("protocols")?,
            van_gateways: self.count_table("van_gateways")?,
        })
    }

    fn count_table(&self, table: &str) -> Result<usize, DataError> {
        let sql = format!("SELECT COUNT(*) FROM {table}");
        let count: i64 = self.conn.query_row(&sql, [], |r| r.get(0))?;
        Ok(count as usize)
    }

    /// Populates built-in PSA/Peugeot defaults (VIN prefixes, vehicles, common PSA/OBD-II DTCs,
    /// standard live parameters, and core bus protocols) so the app works immediately out of the box.
    pub fn seed_builtin_psa_defaults(&mut self) -> Result<(), DataError> {
        self.set_meta("seeded_builtin_defaults", "true")?;

        // 1. Common PSA VIN prefixes
        let vin_prefixes = [
            ("VF3", "PEUGEOT", "PEUGEOT_GENERIC", None, Some("CAN_PSA"), Some("Peugeot France WMI")),
            ("VF32A", "PEUGEOT", "206", Some("T1"), Some("206_VAN"), Some("Peugeot 206 3/5-door")),
            ("VF32D", "PEUGEOT", "206", Some("T1"), Some("206_MUX"), Some("Peugeot 206 CC / MUX")),
            ("VF33C", "PEUGEOT", "307", Some("T5"), Some("307_VAN_CAN"), Some("Peugeot 307 5-door")),
            ("VF34C", "PEUGEOT", "308", Some("T7"), Some("CAN_PSA"), Some("Peugeot 308 I (T7)")),
            ("VF3WC", "PEUGEOT", "207", Some("A7"), Some("CAN_PSA"), Some("Peugeot 207")),
            ("VF3CC", "PEUGEOT", "208", Some("A9"), Some("UDS_PSA"), Some("Peugeot 208 I (A9)")),
            ("VF3LC", "PEUGEOT", "308_T9", Some("T9"), Some("UDS_PSA"), Some("Peugeot 308 II (T9)")),
            ("VF30U", "PEUGEOT", "3008", Some("T84"), Some("CAN_PSA"), Some("Peugeot 3008 I")),
            ("VF7", "CITROEN", "CITROEN_GENERIC", None, Some("CAN_PSA"), Some("Citroën France WMI")),
            ("VR3", "PEUGEOT", "PEUGEOT_EMP2", None, Some("UDS_PSA"), Some("Peugeot Stellantis/EMP2 WMI")),
            ("VR7", "CITROEN", "CITROEN_EMP2", None, Some("UDS_PSA"), Some("Citroën Stellantis/EMP2 WMI")),
        ];
        for (prefix, make, veh, proj, arch, notes) in vin_prefixes {
            self.insert_vin_prefix(&VinPrefixRecord {
                prefix: prefix.into(),
                make: make.into(),
                vehicle_code: veh.into(),
                project_code: proj.map(Into::into),
                architecture: arch.map(Into::into),
                notes: notes.map(Into::into),
            })?;
        }

        // 2. Common Peugeot vehicles
        let vehicles = [
            ("206", "PEUGEOT", "Peugeot 206", Some("T1"), Some("VAN_MUX"), Some("PSA2000")),
            ("207", "PEUGEOT", "Peugeot 207", Some("A7"), Some("CAN_2004"), Some("DIAGONCAN")),
            ("208", "PEUGEOT", "Peugeot 208", Some("A9"), Some("CAN_2010"), Some("UDS_PSA")),
            ("307", "PEUGEOT", "Peugeot 307", Some("T5"), Some("VAN_CAN"), Some("PSA2000")),
            ("308", "PEUGEOT", "Peugeot 308 (T7)", Some("T7"), Some("CAN_2004"), Some("DIAGONCAN")),
            ("308_T9", "PEUGEOT", "Peugeot 308 (T9)", Some("T9"), Some("EMP2"), Some("UDS_PSA")),
            ("406", "PEUGEOT", "Peugeot 406", Some("D8_D9"), Some("VAN_KLINE"), Some("PSA2000")),
            ("407", "PEUGEOT", "Peugeot 407", Some("D2"), Some("CAN_2004"), Some("DIAGONCAN")),
            ("3008", "PEUGEOT", "Peugeot 3008", Some("T84"), Some("CAN_2004"), Some("DIAGONCAN")),
        ];
        for (code, make, name, proj, arch, proto) in vehicles {
            self.insert_vehicle(&VehicleRecord {
                code: code.into(),
                make: make.into(),
                commercial_name: name.into(),
                project_code: proj.map(Into::into),
                architecture: arch.map(Into::into),
                protocol: proto.map(Into::into),
            })?;
        }

        // 3. Common PSA & OBD-II DTCs
        let dtcs = [
            ("INJ", "P0100", "Mass or Volume Air Flow Circuit Malfunction", "MAF sensor signal missing or out of range", "major"),
            ("INJ", "P0115", "Engine Coolant Temperature Circuit Malfunction", "ECT sensor open circuit, short to ground, or implausible", "major"),
            ("INJ", "P0299", "Turbocharger / Supercharger Underboost", "Measured boost pressure below reference value", "major"),
            ("INJ", "P0401", "Exhaust Gas Recirculation Flow Insufficient Detected", "EGR valve stuck closed or air flow higher than target", "major"),
            ("INJ", "P0420", "Catalyst System Efficiency Below Threshold (Bank 1)", "Downstream O2 sensor tracks upstream O2 sensor", "minor"),
            ("INJ", "P1351", "IDM Input Circuit Malfunction / Pre-Post Heating Relay", "PSA HDi glow plug relay controlled but plugs not supplied / open circuit", "minor"),
            ("INJ", "P1434", "Multiplexed Additive Pump Fault", "DPF/FAP Eolys additive pump open/short circuit or internal fault", "major"),
            ("INJ", "P1435", "Multiplexed Additive System / CAN Network Fault", "DPF/FAP additive pump communication or level fault", "major"),
            ("BMF", "U1218", "BSI Communication Fault / Invalid Data Received", "Invalid or missing CAN frame from Built-in Systems Interface (BSI)", "minor"),
            ("ABRASR", "C1380", "ABS/ESP Recirculation Pump Fault", "Hydraulic unit pump motor open circuit, short, or blocked", "critical"),
            ("BMF", "B1003", "ECU Configuration / Telecoding Fault", "BSI or ECU telecoding incomplete or checksum mismatch", "major"),
        ];
        for (fam, code, label, desc, sev) in dtcs {
            self.insert_dtc(&DtcRecord {
                ecu_family: fam.into(),
                code: code.into(),
                label: label.into(),
                description: Some(desc.into()),
                severity: Some(sev.into()),
            })?;
        }

        // 4. Standard live parameters & CONVFORM scaling formulas
        let cf_rpm = self.insert_conv_form(Some("RPM_0_25"), 0.25, 0.0, Some("x * 0.25"), Some("rpm"))?;
        let cf_temp = self.insert_conv_form(Some("TEMP_M40"), 1.0, -40.0, Some("x - 40"), Some("°C"))?;
        let cf_volt = self.insert_conv_form(Some("VOLT_0_001"), 0.001, 0.0, Some("x * 0.001"), Some("V"))?;
        let cf_speed = self.insert_conv_form(Some("SPEED_1"), 1.0, 0.0, Some("x"), Some("km/h"))?;
        let cf_pct = self.insert_conv_form(Some("PERCENT_100_255"), 100.0 / 255.0, 0.0, Some("x * 100 / 255"), Some("%"))?;
        let cf_mbar = self.insert_conv_form(Some("PRESSURE_MBAR"), 1.0, 0.0, Some("x"), Some("mbar"))?;

        self.insert_param("INJ", "ENGINE_RPM", "Engine Speed", Some(0x01), Some(0x000C), 0, 16, true, false, "UNM", Some(cf_rpm), Some("rpm"))?;
        self.insert_param("INJ", "COOLANT_TEMP", "Engine Coolant Temperature", Some(0x01), Some(0x0005), 0, 8, true, false, "UNM", Some(cf_temp), Some("°C"))?;
        self.insert_param("INJ", "INTAKE_AIR_TEMP", "Intake Air Temperature", Some(0x01), Some(0x000F), 0, 8, true, false, "UNM", Some(cf_temp), Some("°C"))?;
        self.insert_param("INJ", "VEHICLE_SPEED", "Vehicle Speed", Some(0x01), Some(0x000D), 0, 8, true, false, "UNM", Some(cf_speed), Some("km/h"))?;
        self.insert_param("INJ", "THROTTLE_POS", "Throttle Position", Some(0x01), Some(0x0011), 0, 8, true, false, "UNM", Some(cf_pct), Some("%"))?;
        self.insert_param("INJ", "BOOST_PRESSURE", "Turbo Boost Pressure", Some(0x01), Some(0x000B), 0, 16, true, false, "UNM", Some(cf_mbar), Some("mbar"))?;
        self.insert_param("BMF", "BATTERY_VOLTAGE", "Battery Voltage (+VBAT)", Some(0x01), Some(0x0042), 0, 16, true, false, "UNM", Some(cf_volt), Some("V"))?;

        // 5. Core PSA bus protocols
        let protocols = [
            ("ACTIA_PROT_C2", "ISO_11898_2_DWCAN", Some(500_000), Some(81.25), Some(6), Some(14)),
            ("ACTIA_PROT_C1", "ISO_11898_2_DWCAN", Some(250_000), Some(81.25), Some(6), Some(14)),
            ("ACTIA_PROT_LS_CAN", "ISO_11898_2_DWCAN", Some(125_000), Some(81.25), Some(3), Some(8)),
            ("ACTIA_PROT_K1", "ISO_14230_1_KLINE", Some(10_400), None, Some(7), None),
            ("ACTIA_PROT_PS", "PSA2_KLINE", Some(9_600), None, Some(7), None),
        ];
        for (name, bus, baud, sp, ph, pl) in protocols {
            self.insert_protocol(&ProtocolRecord {
                name: name.into(),
                bus_type: bus.into(),
                baudrate: baud,
                sample_point: sp,
                pin_high: ph,
                pin_low: pl,
                descriptor_json: None,
            })?;
        }

        Ok(())
    }
}

fn row_to_dtc(r: &rusqlite::Row<'_>) -> rusqlite::Result<DtcRecord> {
    Ok(DtcRecord {
        ecu_family: r.get(0)?,
        code: r.get(1)?,
        label: r.get(2)?,
        description: r.get(3)?,
        severity: r.get(4)?,
    })
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::tree_parser::parse_diagnostic_tree;

    #[test]
    fn create_seed_and_query_datapack() {
        let mut pack = DataPack::create_in_memory().expect("create in-memory pack");
        pack.seed_builtin_psa_defaults().expect("seed defaults");

        assert_eq!(pack.get_meta("schema_version").unwrap().as_deref(), Some("1"));
        assert_eq!(
            pack.get_meta("seeded_builtin_defaults").unwrap().as_deref(),
            Some("true")
        );

        // Longest-prefix VIN lookup
        let vin206 = pack
            .lookup_vin_prefix("VF32DRFNF43343020")
            .unwrap()
            .expect("should match VF32D");
        assert_eq!(vin206.prefix, "VF32D");
        assert_eq!(vin206.vehicle_code, "206");

        let vin_generic = pack
            .lookup_vin_prefix("VF3ZZZZZZ12345678")
            .unwrap()
            .expect("should match VF3");
        assert_eq!(vin_generic.prefix, "VF3");
        assert_eq!(vin_generic.make, "PEUGEOT");

        // DTC lookup
        let dtc = pack
            .lookup_dtc("p1351", Some("INJ"))
            .unwrap()
            .expect("P1351 present");
        assert_eq!(dtc.code, "P1351");
        assert!(dtc.label.contains("Pre-Post Heating"));

        let bsi_dtc = pack.lookup_dtc("U1218", None).unwrap().expect("U1218 present");
        assert_eq!(bsi_dtc.ecu_family, "BMF");

        // i18n batch insert & lookup
        let count = pack
            .insert_i18n_batch(
                "POLUXDATA",
                "en_GB",
                &[(15579, "Fault reading"), (30526, "Global Test")],
            )
            .unwrap();
        assert_eq!(count, 2);
        assert_eq!(
            pack.lookup_i18n("POLUXDATA", "en_GB", 30526).unwrap().as_deref(),
            Some("Global Test")
        );

        // Procedure AST storage
        let tree = parse_diagnostic_tree(
            r#"<Tree name="test"><Start posc=1 posl=1 destc=1 destl=2 ident=1/></Tree>"#,
        )
        .unwrap();
        pack.insert_procedure("Vehicle/A51/test.s", &tree).unwrap();
        let loaded = pack
            .get_procedure("Vehicle/A51/test.s")
            .unwrap()
            .expect("procedure stored");
        assert_eq!(loaded, tree);

        // Vehicles, params, and stats
        let vehicles = pack.list_vehicles().unwrap();
        assert!(vehicles.len() >= 9);
        let inj_params = pack.list_params(Some("INJ")).unwrap();
        assert!(inj_params.len() >= 6);

        let stats = pack.get_stats().unwrap();
        assert!(stats.vin_prefixes >= 12);
        assert!(stats.dtcs >= 11);
        assert_eq!(stats.i18n, 2);
        assert_eq!(stats.procedures, 1);
        assert!(stats.protocols >= 5);
    }
}
