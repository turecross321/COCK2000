//! Core diagnostic orchestration, PSA domain intelligence, Telecoding Time Machine,
//! and My Garage persistence for the cross-platform PP2000 / DiagBox replacement.

pub mod coordinator;
pub mod correlator;
pub mod dam;
pub mod error;
pub mod garage;
pub mod telecoding;

pub use coordinator::{
    discover_adapters, BusDirection, BusLogEntry, ConnectionStatus, DiscoveredAdapter,
    LiveDataRequest, LiveSampleBatch, LiveSampleValue, RawHexResponse, ScanEvent, VciCoordinator,
};
pub use correlator::{
    correlate_ecu_dtcs, correlate_global_test, CascadedSymptom, CorrelatedDiagnosticReport,
    CorrelationConfidence, FaultCategory, FaultSeverity, RootCauseFinding,
};
pub use dam::{decode_dam, encode_opr, lookup_factory, DamInfo, FactoryInfo, PSA_FACTORIES};
pub use error::CoreError;
pub use garage::{DtcRef, GarageStore, ScanHistoryEntry, VehicleRecord};
pub use telecoding::{
    diff_snapshots, rollback_zones, sha256, sha256_hex, ByteChange, ParameterDiff,
    TelecodingDiff, TelecodingSnapshot, ZoneDiff,
};
