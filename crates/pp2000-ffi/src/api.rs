//! Clean, `serde`-serializable, `flutter_rust_bridge`-ready API surface for `pp2000-core`.
//!
//! All functions return plain owned Rust types or JSON strings so they can be bound
//! directly via `flutter_rust_bridge` v2 OR dispatched through the C-ABI JSON bridge
//! in [`crate::pp2000_ffi_call_json`].

use pp2000_core::coordinator::{
    discover_adapters as core_discover_adapters, ConnectionStatus, DiscoveredAdapter,
    RawHexResponse, VciCoordinator,
};
use pp2000_core::correlator::correlate_global_test;
use pp2000_core::dam::{decode_dam, DamInfo};
use pp2000_core::garage::{GarageStore, VehicleRecord};
use pp2000_core::telecoding::{diff_snapshots, TelecodingSnapshot};
use pp2000_hal::AdapterCapabilities;
use pp2000_proto::psa_catalog::GlobalTestResult;
use serde::{Deserialize, Serialize};
use std::collections::BTreeMap;
use std::sync::{Mutex, OnceLock};
use tokio::runtime::Runtime;

struct FfiState {
    runtime: Runtime,
    coordinator: VciCoordinator,
    garage: Mutex<GarageStore>,
}

static FFI_STATE: OnceLock<FfiState> = OnceLock::new();

fn state() -> &'static FfiState {
    FFI_STATE.get_or_init(|| {
        let runtime = tokio::runtime::Builder::new_multi_thread()
            .enable_all()
            .worker_threads(2)
            .thread_name("pp2000-ffi-rt")
            .build()
            .expect("failed to initialize Tokio runtime for pp2000-ffi");

        let coordinator = runtime.block_on(async { VciCoordinator::spawn() });
        let garage = GarageStore::open_in_memory()
            .expect("failed to initialize in-memory GarageStore");

        FfiState {
            runtime,
            coordinator,
            garage: Mutex::new(garage),
        }
    })
}

/// Discover locally available VCI adapters (`mock`, `socketcan://`, `actia-usb`).
pub fn discover_adapters() -> Vec<DiscoveredAdapter> {
    core_discover_adapters()
}

/// Connect the global VCI coordinator to an adapter URI.
pub fn connect_adapter(uri: String) -> Result<AdapterCapabilities, String> {
    let st = state();
    st.runtime
        .block_on(st.coordinator.connect(&uri))
        .map_err(|e| e.to_string())
}

/// Disconnect the currently connected VCI adapter.
pub fn disconnect_adapter() -> Result<(), String> {
    let st = state();
    st.runtime
        .block_on(st.coordinator.disconnect())
        .map_err(|e| e.to_string())
}

/// Return current connection status, capabilities, and battery voltage.
pub fn connection_status() -> Result<ConnectionStatus, String> {
    let st = state();
    st.runtime
        .block_on(st.coordinator.status())
        .map_err(|e| e.to_string())
}

/// Read the vehicle VIN from the connected adapter.
pub fn read_vin() -> Result<String, String> {
    let st = state();
    st.runtime
        .block_on(st.coordinator.read_vin())
        .map_err(|e| e.to_string())
}

/// Decode a PSA 4/5-digit OPR or 7-character DAM build code.
pub fn decode_dam_code(input: String) -> Result<DamInfo, String> {
    decode_dam(&input).map_err(|e| e.to_string())
}

/// Payload returned by [`run_global_test_json`].
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct GlobalTestBundle {
    pub results: Vec<GlobalTestResult>,
    pub report: pp2000_core::CorrelatedDiagnosticReport,
}

/// Run a full PSA Global Test and return `{ results, report }` serialized as JSON.
pub fn run_global_test_json() -> Result<String, String> {
    run_global_test_with_mode_json(None)
}

/// Run a PSA Global Test filtered by `bus_mode` (`"kline"`, `"can"`, or `None` for auto).
pub fn run_global_test_with_mode_json(bus_mode: Option<String>) -> Result<String, String> {
    let st = state();
    let targets = match bus_mode.as_deref().map(|s| s.to_ascii_lowercase()).as_deref() {
        Some("kline") => Some(pp2000_proto::psa_catalog::psa_kline_catalog()),
        Some("can") => Some(pp2000_proto::psa_catalog::psa_can_catalog()),
        _ => None,
    };
    let (results, report) = st
        .runtime
        .block_on(st.coordinator.run_global_test(targets))
        .map_err(|e| e.to_string())?;
    serde_json::to_string(&GlobalTestBundle { results, report }).map_err(|e| e.to_string())
}

/// Probe a single ECU from the built-in PSA K-Line or CAN catalog by its catalog ID
/// (e.g. `"ECM_KLINE"`, `"BSI_KLINE"`, `"ABS_KLINE"`, `"BSI"`, `"ECM_UDS"`) and return its
/// [`GlobalTestResult`] JSON so the UI can drive a live step-by-step Global Test.
pub fn probe_single_ecu_json(ecu_id: String) -> Result<String, String> {
    let target = pp2000_proto::psa_catalog::psa_kline_catalog()
        .into_iter()
        .chain(pp2000_proto::psa_catalog::psa_can_catalog())
        .find(|t| t.id.eq_ignore_ascii_case(&ecu_id))
        .ok_or_else(|| format!("unknown ECU catalog id '{ecu_id}'"))?;

    let st = state();
    let (results, _report) = st
        .runtime
        .block_on(st.coordinator.run_global_test(Some(vec![target])))
        .map_err(|e| e.to_string())?;

    let first = results
        .into_iter()
        .next()
        .ok_or_else(|| "probe returned no result".to_string())?;
    serde_json::to_string(&first).map_err(|e| e.to_string())
}

/// Read DTCs from a specific ECU (e.g. `"ECM_UDS"`, `"BSI"`) as a JSON array of `DtcRecord`.
pub fn read_dtcs_json(ecu_id: String) -> Result<String, String> {
    let st = state();
    let dtcs = st
        .runtime
        .block_on(st.coordinator.read_ecu_dtcs(&ecu_id))
        .map_err(|e| e.to_string())?;
    serde_json::to_string(&dtcs).map_err(|e| e.to_string())
}

/// Clear DTCs on a specific ECU.
pub fn clear_dtcs(ecu_id: String) -> Result<(), String> {
    let st = state();
    st.runtime
        .block_on(st.coordinator.clear_ecu_dtcs(&ecu_id))
        .map_err(|e| e.to_string())
}

/// Correlate DTCs from a JSON array of [`GlobalTestResult`] and return a JSON
/// [`CorrelatedDiagnosticReport`](pp2000_core::CorrelatedDiagnosticReport).
pub fn correlate_dtcs_json(global_test_json: String) -> Result<String, String> {
    let results: Vec<GlobalTestResult> =
        serde_json::from_str(&global_test_json).map_err(|e| format!("invalid global test JSON: {e}"))?;
    let report = correlate_global_test(&results);
    serde_json::to_string(&report).map_err(|e| e.to_string())
}

/// Poll real-time live sensor readings (OBD-II Mode 01 + adapter battery voltage) as JSON.
pub fn read_live_pids_json(
    ecu_id: Option<String>,
    bus_mode: Option<String>,
) -> Result<String, String> {
    let st = state();
    let readings = st
        .runtime
        .block_on(st.coordinator.read_live_pids(ecu_id, bus_mode))
        .map_err(|e| e.to_string())?;
    serde_json::to_string(&readings).map_err(|e| e.to_string())
}

/// Send raw UDS/KWP hex bytes to an ECU (e.g. `ecu_id = Some("ECM_UDS")`, `hex_payload = "22 F1 90"`).
pub fn send_raw_uds_hex(
    ecu_id: Option<String>,
    hex_payload: String,
) -> Result<RawHexResponse, String> {
    let st = state();
    st.runtime
        .block_on(st.coordinator.send_raw_hex(ecu_id.as_deref(), &hex_payload))
        .map_err(|e| e.to_string())
}

/// Retrieve recent bus traffic log entries as JSON.
pub fn get_bus_log_json(limit: Option<usize>) -> Result<String, String> {
    let st = state();
    let entries = st
        .runtime
        .block_on(st.coordinator.bus_log(limit))
        .map_err(|e| e.to_string())?;
    serde_json::to_string(&entries).map_err(|e| e.to_string())
}

/// Open or reinitialize the My Garage SQLite database (pass `None` for in-memory).
pub fn garage_init(db_path: Option<String>) -> Result<(), String> {
    let store = match db_path {
        Some(path) if !path.trim().is_empty() => {
            GarageStore::open(path).map_err(|e| e.to_string())?
        }
        _ => GarageStore::open_in_memory().map_err(|e| e.to_string())?,
    };
    let mut guard = state()
        .garage
        .lock()
        .map_err(|_| "garage mutex poisoned".to_string())?;
    *guard = store;
    Ok(())
}

/// Insert or update a vehicle in My Garage from a JSON [`VehicleRecord`].
pub fn garage_upsert_vehicle_json(vehicle_json: String) -> Result<(), String> {
    let vehicle: VehicleRecord =
        serde_json::from_str(&vehicle_json).map_err(|e| format!("invalid vehicle JSON: {e}"))?;
    let guard = state()
        .garage
        .lock()
        .map_err(|_| "garage mutex poisoned".to_string())?;
    guard.upsert_vehicle(&vehicle).map_err(|e| e.to_string())
}

/// List all saved vehicles in My Garage.
pub fn garage_list_vehicles() -> Result<Vec<VehicleRecord>, String> {
    let guard = state()
        .garage
        .lock()
        .map_err(|_| "garage mutex poisoned".to_string())?;
    guard.list_vehicles().map_err(|e| e.to_string())
}

/// Record a scan snapshot for `vin` and return the resulting [`ScanHistoryEntry`](pp2000_core::ScanHistoryEntry) as JSON.
pub fn garage_record_scan_json(
    vin: String,
    mileage_km: Option<u32>,
    battery_voltage: Option<f32>,
    results_json: String,
) -> Result<String, String> {
    let results: Vec<GlobalTestResult> =
        serde_json::from_str(&results_json).map_err(|e| format!("invalid results JSON: {e}"))?;
    let guard = state()
        .garage
        .lock()
        .map_err(|_| "garage mutex poisoned".to_string())?;
    let entry = guard
        .record_scan(&vin, mileage_km, battery_voltage, &results)
        .map_err(|e| e.to_string())?;
    serde_json::to_string(&entry).map_err(|e| e.to_string())
}

/// List scan history entries for `vin` as JSON.
pub fn garage_list_scans_json(vin: String) -> Result<String, String> {
    let guard = state()
        .garage
        .lock()
        .map_err(|_| "garage mutex poisoned".to_string())?;
    let scans = guard.list_scans(&vin).map_err(|e| e.to_string())?;
    serde_json::to_string(&scans).map_err(|e| e.to_string())
}

/// Request payload for [`telecoding_create_snapshot_json`].
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct CreateSnapshotRequest {
    pub vin: String,
    pub ecu_id: String,
    pub zones: BTreeMap<String, String>,
    #[serde(default)]
    pub parameters: BTreeMap<String, String>,
    pub label: Option<String>,
}

/// Create a SHA-256-verified [`TelecodingSnapshot`] and return it as JSON.
pub fn telecoding_create_snapshot_json(req_json: String) -> Result<String, String> {
    let req: CreateSnapshotRequest =
        serde_json::from_str(&req_json).map_err(|e| format!("invalid snapshot request JSON: {e}"))?;
    let snap = TelecodingSnapshot::new(req.vin, req.ecu_id, req.zones, req.parameters, req.label)
        .map_err(|e| e.to_string())?;
    serde_json::to_string(&snap).map_err(|e| e.to_string())
}

/// Compare two JSON-serialized [`TelecodingSnapshot`]s and return a JSON [`TelecodingDiff`](pp2000_core::TelecodingDiff).
pub fn telecoding_diff_snapshots_json(
    before_json: String,
    after_json: String,
) -> Result<String, String> {
    let before = TelecodingSnapshot::from_json(&before_json).map_err(|e| e.to_string())?;
    let after = TelecodingSnapshot::from_json(&after_json).map_err(|e| e.to_string())?;
    let diff = diff_snapshots(&before, &after);
    serde_json::to_string(&diff).map_err(|e| e.to_string())
}
