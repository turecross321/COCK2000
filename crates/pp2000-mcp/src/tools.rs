//! MCP Tool & Resource implementations for `pp2000-mcp`.
//!
//! Wires every tool through [`PolicyEngine`] (3-tier automotive safety gate) and executes
//! live/simulated VCI operations through [`VciCoordinator`], [`GarageStore`], and [`DataPack`].

use crate::policy::{
    classify_raw_uds_hex, classify_tool, PendingApproval, PolicyEngine, PolicyError, ProposalKind,
    RawUdsClassification, SafetyMode, SafetyTier, MIN_BATTERY_VOLTAGE_V,
};
use pp2000_core::{
    correlate_ecu_dtcs, correlate_global_test, decode_dam, discover_adapters, GarageStore,
    LiveDataRequest, VciCoordinator,
};
use pp2000_data::pack::DataPack;
use pp2000_proto::psa_catalog::{psa_can_catalog, GlobalTestResult};
use pp2000_proto::uds::DtcRecord;
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};
use std::path::Path;
use std::sync::Mutex;

/// UI focus request recorded by `pp2000_ui_focus` so a companion Flutter UI can navigate.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct UiFocusEvent {
    pub destination: String,
    pub ecu_id: Option<String>,
    pub dtc_code: Option<String>,
}

/// Result returned by [`call_tool`].
#[derive(Debug, Clone)]
pub struct ToolExecutionResult {
    pub payload: Value,
    pub is_error: bool,
}

impl ToolExecutionResult {
    pub fn ok(payload: Value) -> Self {
        Self {
            payload,
            is_error: false,
        }
    }

    pub fn err(payload: Value) -> Self {
        Self {
            payload,
            is_error: true,
        }
    }
}

/// Shared application state for the MCP server.
pub struct McpAppState {
    pub coordinator: VciCoordinator,
    pub policy: Mutex<PolicyEngine>,
    pub garage: Mutex<GarageStore>,
    pub pack: Option<Mutex<DataPack>>,
    pub last_global_test: Mutex<Option<Vec<GlobalTestResult>>>,
    pub ui_focus: Mutex<Option<UiFocusEvent>>,
    pub adapter_uri: String,
}

impl McpAppState {
    /// Create a new [`McpAppState`] connected to `adapter_uri`.
    pub async fn new(
        adapter_uri: &str,
        pack_path: Option<&Path>,
        garage_path: Option<&Path>,
        safety_mode: SafetyMode,
    ) -> anyhow::Result<Self> {
        let coordinator = VciCoordinator::spawn();
        coordinator.connect(adapter_uri).await?;

        let garage = match garage_path {
            Some(path) => GarageStore::open(path)?,
            None => GarageStore::open_in_memory()?,
        };

        let pack = match pack_path {
            Some(path) => Some(Mutex::new(DataPack::open(path)?)),
            None => None,
        };

        Ok(Self {
            coordinator,
            policy: Mutex::new(PolicyEngine::new(safety_mode)),
            garage: Mutex::new(garage),
            pack,
            last_global_test: Mutex::new(None),
            ui_focus: Mutex::new(None),
            adapter_uri: adapter_uri.to_string(),
        })
    }

    /// Physical human approval entrypoint (NOT exposed as an AI-callable MCP tool).
    ///
    /// Reads live battery voltage from the VCI coordinator and enforces the `>= 12.0 V` interlock.
    #[allow(dead_code)]
    pub async fn approve_proposal(&self, proposal_id: &str) -> Result<PendingApproval, PolicyError> {
        let voltage = self
            .coordinator
            .read_battery_voltage()
            .await
            .ok()
            .flatten();
        let mut policy = self.policy.lock().expect("policy mutex poisoned");
        policy.approve_proposal(proposal_id, voltage)
    }

    /// Physical human rejection entrypoint.
    #[allow(dead_code)]
    pub fn reject_proposal(
        &self,
        proposal_id: &str,
        reason: Option<String>,
    ) -> Result<PendingApproval, PolicyError> {
        let mut policy = self.policy.lock().expect("policy mutex poisoned");
        policy.reject_proposal(proposal_id, reason)
    }
}

/// Return MCP `tools/list` definitions with JSON Schemas and safety tier annotations.
pub fn tool_definitions() -> Vec<Value> {
    vec![
        json!({
            "name": "pp2000_adapter_info",
            "description": "[Tier 0 ReadOnly] Return active VCI adapter status, capabilities, live battery voltage (+BAT), and locally discovered adapters.",
            "inputSchema": {
                "type": "object",
                "properties": {},
                "additionalProperties": false
            }
        }),
        json!({
            "name": "pp2000_read_vin",
            "description": "[Tier 0 ReadOnly] Read the 17-character vehicle VIN from the Engine ECU (UDS 0x22 F190) or BSI (KWP 0x21 81).",
            "inputSchema": {
                "type": "object",
                "properties": {},
                "additionalProperties": false
            }
        }),
        json!({
            "name": "pp2000_decode_dam",
            "description": "[Tier 0 ReadOnly] Decode a Peugeot/Citroën DAM / OPR / RPO code (e.g. '1184289' or '11842 89') into exact production date and assembly factory.",
            "inputSchema": {
                "type": "object",
                "properties": {
                    "dam": {
                        "type": "string",
                        "description": "4- or 5-digit OPR number with optional 2-character factory suffix (e.g. '1184289')."
                    }
                },
                "required": ["dam"]
            }
        }),
        json!({
            "name": "pp2000_global_test",
            "description": "[Tier 0 ReadOnly] Run a full PSA Global Test scanning all ECUs in the catalog, reading ECU identification and DTCs, and computing cross-ECU root-cause correlation.",
            "inputSchema": {
                "type": "object",
                "properties": {
                    "ecu_ids": {
                        "type": "array",
                        "items": { "type": "string" },
                        "description": "Optional subset of catalog ECU IDs to scan (e.g. ['BSI', 'ECM_UDS']). Omit to scan all."
                    }
                }
            }
        }),
        json!({
            "name": "pp2000_read_dtcs",
            "description": "[Tier 0 ReadOnly] Read active and stored diagnostic trouble codes (DTCs) from a specific ECU by catalog ID (e.g. 'BSI', 'ECM_UDS', 'ABS_CAN2004').",
            "inputSchema": {
                "type": "object",
                "properties": {
                    "ecu_id": {
                        "type": "string",
                        "description": "Target ECU catalog ID (e.g. 'BSI', 'ECM_UDS', 'ABS_CAN2004')."
                    }
                },
                "required": ["ecu_id"]
            }
        }),
        json!({
            "name": "pp2000_correlate_dtcs",
            "description": "[Tier 0 ReadOnly] Run cross-ECU root-cause correlation to separate primary physical faults (P/C/B) from cascaded CAN/VAN network symptoms (U-codes). Uses the most recent Global Test or runs one automatically.",
            "inputSchema": {
                "type": "object",
                "properties": {
                    "refresh": {
                        "type": "boolean",
                        "description": "If true, runs a fresh Global Test before correlating."
                    }
                }
            }
        }),
        json!({
            "name": "pp2000_read_live_pids",
            "description": "[Tier 0 ReadOnly] Read a snapshot batch of live DID/LID parameters from an ECU.",
            "inputSchema": {
                "type": "object",
                "properties": {
                    "ecu_id": {
                        "type": "string",
                        "description": "ECU catalog ID (default: 'ECM_UDS')."
                    },
                    "dids": {
                        "type": "array",
                        "items": { "type": "string" },
                        "description": "Hex DIDs/LIDs to read (e.g. ['F190', 'F18C'])."
                    }
                }
            }
        }),
        json!({
            "name": "pp2000_lookup_dtc",
            "description": "[Tier 0 ReadOnly] Look up a PSA or OBD-II DTC code in the loaded pp2000.pack database and built-in PSA fault dictionary.",
            "inputSchema": {
                "type": "object",
                "properties": {
                    "code": {
                        "type": "string",
                        "description": "DTC code to look up (e.g. 'P0299', 'P1351', 'U1208', 'F40A')."
                    },
                    "ecu_family": {
                        "type": "string",
                        "description": "Optional ECU family filter (e.g. 'EDC16C34', 'BSI2004')."
                    }
                },
                "required": ["code"]
            }
        }),
        json!({
            "name": "pp2000_bus_log",
            "description": "[Tier 0 ReadOnly] Return recent CAN/K-Line/UDS/KWP bus traffic entries from the coordinator ring buffer.",
            "inputSchema": {
                "type": "object",
                "properties": {
                    "limit": {
                        "type": "integer",
                        "minimum": 1,
                        "maximum": 512,
                        "description": "Maximum number of most recent entries to return (default 50)."
                    }
                }
            }
        }),
        json!({
            "name": "pp2000_garage_list",
            "description": "[Tier 0 ReadOnly] List saved vehicles in My Garage SQLite store.",
            "inputSchema": {
                "type": "object",
                "properties": {},
                "additionalProperties": false
            }
        }),
        json!({
            "name": "pp2000_list_proposals",
            "description": "[Tier 0 ReadOnly] List pending and decided Tier 2 human-approval proposals.",
            "inputSchema": {
                "type": "object",
                "properties": {},
                "additionalProperties": false
            }
        }),
        json!({
            "name": "pp2000_raw_uds_read",
            "description": "[Tier 0 ReadOnly] Send a read-only raw UDS/KWP hex request to an ECU. Write/actuator/reset services (0x2E, 0x2F, 0x31, 0x11, 0x3B, 0x3D, 0x14, 0x27) are strictly blocked into Tier 2.",
            "inputSchema": {
                "type": "object",
                "properties": {
                    "ecu_id": {
                        "type": "string",
                        "description": "Optional ECU catalog ID (default: 'ECM_UDS')."
                    },
                    "hex": {
                        "type": "string",
                        "description": "Hex request bytes (e.g. '22 F1 90' or '3E 00')."
                    }
                },
                "required": ["hex"]
            }
        }),
        json!({
            "name": "pp2000_clear_dtcs",
            "description": "[Tier 1 ReversibleState] Clear DTCs on a specific ECU. Requires `confirm: true` (or active session consent) and automatically records a pre-clear DTC snapshot.",
            "inputSchema": {
                "type": "object",
                "properties": {
                    "ecu_id": {
                        "type": "string",
                        "description": "Target ECU catalog ID (e.g. 'BSI', 'ECM_UDS')."
                    },
                    "confirm": {
                        "type": "boolean",
                        "description": "Explicit confirmation required in Standard safety mode."
                    }
                },
                "required": ["ecu_id"]
            }
        }),
        json!({
            "name": "pp2000_ui_focus",
            "description": "[Tier 1 ReversibleState] Request the companion diagnostic UI to focus a specific screen, ECU, or DTC.",
            "inputSchema": {
                "type": "object",
                "properties": {
                    "destination": {
                        "type": "string",
                        "description": "Screen name (e.g. 'global_test', 'ecu_workspace', 'dpf_center', 'ai_copilot')."
                    },
                    "ecu_id": { "type": "string" },
                    "dtc_code": { "type": "string" },
                    "confirm": { "type": "boolean" }
                },
                "required": ["destination"]
            }
        }),
        json!({
            "name": "pp2000_propose_actuator_test",
            "description": "[Tier 2 PhysicalOrWrite — Proposal Only] NEVER executes directly! Creates a PendingApproval proposal with preconditions and >=12.0V battery voltage interlock for human approval.",
            "inputSchema": {
                "type": "object",
                "properties": {
                    "ecu_id": { "type": "string", "description": "Target ECU ID (e.g. 'ECM_UDS', 'BSI')." },
                    "actuator": { "type": "string", "description": "Actuator name (e.g. 'Turbo VGT Solenoid', 'Cooling Fan High Speed')." },
                    "command": { "type": "string", "description": "Requested actuation state or duty cycle (e.g. '50% duty for 5s')." },
                    "reason": { "type": "string", "description": "Diagnostic rationale for running this actuator test." },
                    "preconditions": {
                        "type": "array",
                        "items": { "type": "string" },
                        "description": "Safety preconditions (e.g. 'Ignition ON, Engine OFF', 'Handbrake engaged')."
                    }
                },
                "required": ["ecu_id", "actuator", "command"]
            }
        }),
        json!({
            "name": "pp2000_propose_telecoding",
            "description": "[Tier 2 PhysicalOrWrite — Proposal Only] NEVER writes directly! Creates a PendingApproval proposal with exact before/after diff and >=12.0V battery voltage interlock for human approval.",
            "inputSchema": {
                "type": "object",
                "properties": {
                    "ecu_id": { "type": "string", "description": "Target ECU ID (e.g. 'BSI')." },
                    "parameter": { "type": "string", "description": "Telecoding parameter key or label." },
                    "current_value": { "type": "string", "description": "Current parameter value." },
                    "proposed_value": { "type": "string", "description": "Proposed new value." },
                    "zone_hex": { "type": "string", "description": "Optional raw zone hex diff." },
                    "reason": { "type": "string", "description": "Reason for the configuration change." }
                },
                "required": ["ecu_id", "parameter", "current_value", "proposed_value"]
            }
        }),
    ]
}

/// Return MCP `resources/list` definitions.
pub fn resource_definitions() -> Vec<Value> {
    vec![
        json!({
            "uri": "pp2000://adapter/status",
            "name": "Active VCI Adapter Status",
            "description": "Current adapter connection state, capabilities, and battery voltage (+BAT).",
            "mimeType": "application/json"
        }),
        json!({
            "uri": "pp2000://vehicle/vin",
            "name": "Connected Vehicle VIN",
            "description": "17-character VIN read from the connected PSA vehicle.",
            "mimeType": "text/plain"
        }),
        json!({
            "uri": "pp2000://diagnostics/last-global-test",
            "name": "Last Global Test & Root-Cause Report",
            "description": "Most recent cached Global Test scan results and cross-ECU DTC correlation.",
            "mimeType": "application/json"
        }),
        json!({
            "uri": "pp2000://safety/proposals",
            "name": "Tier 2 Pending Approval Queue",
            "description": "All pending, approved, and rejected Tier 2 actuator/telecoding proposals.",
            "mimeType": "application/json"
        }),
        json!({
            "uri": "pp2000://bus/log",
            "name": "Recent Bus Traffic Log",
            "description": "Last 100 entries from the VCI coordinator bus ring buffer.",
            "mimeType": "application/json"
        }),
    ]
}

/// Read an MCP resource by URI.
pub async fn read_resource(state: &McpAppState, uri: &str) -> Result<(String, String), String> {
    match uri {
        "pp2000://adapter/status" => {
            let status = state
                .coordinator
                .status()
                .await
                .map_err(|e| e.to_string())?;
            let text = serde_json::to_string_pretty(&status).map_err(|e| e.to_string())?;
            Ok(("application/json".into(), text))
        }
        "pp2000://vehicle/vin" => {
            let vin = state
                .coordinator
                .read_vin()
                .await
                .map_err(|e| e.to_string())?;
            Ok(("text/plain".into(), vin))
        }
        "pp2000://diagnostics/last-global-test" => {
            let cached = state
                .last_global_test
                .lock()
                .expect("last_global_test mutex poisoned")
                .clone();
            let payload = match cached {
                Some(results) => {
                    let report = correlate_global_test(&results);
                    json!({ "results": results, "report": report })
                }
                None => json!({ "results": null, "note": "No Global Test has been run yet" }),
            };
            let text = serde_json::to_string_pretty(&payload).map_err(|e| e.to_string())?;
            Ok(("application/json".into(), text))
        }
        "pp2000://safety/proposals" => {
            let proposals = state
                .policy
                .lock()
                .expect("policy mutex poisoned")
                .list_proposals();
            let text = serde_json::to_string_pretty(&proposals).map_err(|e| e.to_string())?;
            Ok(("application/json".into(), text))
        }
        "pp2000://bus/log" => {
            let entries = state
                .coordinator
                .bus_log(Some(100))
                .await
                .map_err(|e| e.to_string())?;
            let text = serde_json::to_string_pretty(&entries).map_err(|e| e.to_string())?;
            Ok(("application/json".into(), text))
        }
        _ => Err(format!("unknown resource URI '{uri}'")),
    }
}

/// Dispatch an MCP `tools/call` invocation with 3-Tier safety policy enforcement.
pub async fn call_tool(state: &McpAppState, name: &str, args: &Value) -> ToolExecutionResult {
    let Some(tier) = classify_tool(name) else {
        return ToolExecutionResult::err(json!({
            "error": format!("unknown tool '{name}'")
        }));
    };

    match name {
        // -------------------------------------------------------------------
        // Tier 0: Read-Only Tools (auto-approved)
        // -------------------------------------------------------------------
        "pp2000_adapter_info" => match state.coordinator.status().await {
            Ok(status) => {
                let discovered = discover_adapters();
                let safety_mode = state.policy.lock().expect("policy mutex poisoned").mode();
                ToolExecutionResult::ok(json!({
                    "tier": tier,
                    "safety_mode": safety_mode,
                    "status": status,
                    "discovered_adapters": discovered,
                }))
            }
            Err(e) => ToolExecutionResult::err(json!({ "error": e.to_string() })),
        },

        "pp2000_read_vin" => match state.coordinator.read_vin().await {
            Ok(vin) => ToolExecutionResult::ok(json!({
                "tier": tier,
                "vin": vin,
            })),
            Err(e) => ToolExecutionResult::err(json!({ "error": e.to_string() })),
        },

        "pp2000_decode_dam" => {
            let Some(dam_str) = args.get("dam").and_then(Value::as_str) else {
                return ToolExecutionResult::err(json!({
                    "error": "missing required string argument 'dam'"
                }));
            };
            match decode_dam(dam_str) {
                Ok(info) => ToolExecutionResult::ok(json!({
                    "tier": tier,
                    "input": dam_str,
                    "dam_info": info,
                })),
                Err(e) => ToolExecutionResult::err(json!({ "error": e.to_string() })),
            }
        }

        "pp2000_global_test" => {
            let targets = args
                .get("ecu_ids")
                .and_then(Value::as_array)
                .map(|arr| {
                    let wanted: Vec<String> = arr
                        .iter()
                        .filter_map(Value::as_str)
                        .map(|s| s.to_ascii_uppercase())
                        .collect();
                    psa_can_catalog()
                        .into_iter()
                        .filter(|t| wanted.iter().any(|w| w == &t.id.to_ascii_uppercase()))
                        .collect::<Vec<_>>()
                });

            match state.coordinator.run_global_test(targets).await {
                Ok((results, report)) => {
                    *state
                        .last_global_test
                        .lock()
                        .expect("last_global_test mutex poisoned") = Some(results.clone());

                    let present_count = results.iter().filter(|r| r.responded).count();
                    let total_dtcs: usize = results.iter().map(|r| r.dtcs.len()).sum();

                    ToolExecutionResult::ok(json!({
                        "tier": tier,
                        "ecus_scanned": results.len(),
                        "ecus_present": present_count,
                        "total_dtcs": total_dtcs,
                        "results": results,
                        "correlation": report,
                    }))
                }
                Err(e) => ToolExecutionResult::err(json!({ "error": e.to_string() })),
            }
        }

        "pp2000_read_dtcs" => {
            let Some(ecu_id) = args.get("ecu_id").and_then(Value::as_str) else {
                return ToolExecutionResult::err(json!({
                    "error": "missing required string argument 'ecu_id'"
                }));
            };
            match state.coordinator.read_ecu_dtcs(ecu_id).await {
                Ok(dtcs) => ToolExecutionResult::ok(json!({
                    "tier": tier,
                    "ecu_id": ecu_id,
                    "dtc_count": dtcs.len(),
                    "dtcs": dtcs,
                })),
                Err(e) => ToolExecutionResult::err(json!({ "error": e.to_string() })),
            }
        }

        "pp2000_correlate_dtcs" => {
            let refresh = args
                .get("refresh")
                .and_then(Value::as_bool)
                .unwrap_or(false);

            let cached = if refresh {
                None
            } else {
                state
                    .last_global_test
                    .lock()
                    .expect("last_global_test mutex poisoned")
                    .clone()
            };

            let results = match cached {
                Some(r) => r,
                None => match state.coordinator.run_global_test(None).await {
                    Ok((r, _)) => {
                        *state
                            .last_global_test
                            .lock()
                            .expect("last_global_test mutex poisoned") = Some(r.clone());
                        r
                    }
                    Err(e) => return ToolExecutionResult::err(json!({ "error": e.to_string() })),
                },
            };

            let report = correlate_global_test(&results);
            ToolExecutionResult::ok(json!({
                "tier": tier,
                "report": report,
            }))
        }

        "pp2000_read_live_pids" => {
            let ecu_id = args
                .get("ecu_id")
                .and_then(Value::as_str)
                .unwrap_or("ECM_UDS")
                .to_string();

            let dids: Vec<u16> = match args.get("dids").and_then(Value::as_array) {
                Some(arr) if !arr.is_empty() => {
                    let mut parsed = Vec::new();
                    for item in arr {
                        let Some(s) = item.as_str() else {
                            return ToolExecutionResult::err(json!({
                                "error": "each element of 'dids' must be a hex string (e.g. 'F190')"
                            }));
                        };
                        let trimmed = s.trim().trim_start_matches("0x").trim_start_matches("0X");
                        match u16::from_str_radix(trimmed, 16) {
                            Ok(v) => parsed.push(v),
                            Err(_) => {
                                return ToolExecutionResult::err(json!({
                                    "error": format!("invalid hex DID '{s}'")
                                }));
                            }
                        }
                    }
                    parsed
                }
                _ => vec![0xF190, 0xF18C],
            };

            let req = LiveDataRequest {
                ecu_id: ecu_id.clone(),
                dids,
                interval_ms: 50,
                max_samples: Some(1),
            };

            match state.coordinator.start_live_data(req).await {
                Ok(mut rx) => match rx.recv().await {
                    Some(batch) => {
                        let _ = state.coordinator.stop_live_data().await;
                        ToolExecutionResult::ok(json!({
                            "tier": tier,
                            "batch": batch,
                        }))
                    }
                    None => ToolExecutionResult::err(json!({
                        "error": format!("no live PID samples returned from '{ecu_id}'")
                    })),
                },
                Err(e) => ToolExecutionResult::err(json!({ "error": e.to_string() })),
            }
        }

        "pp2000_lookup_dtc" => {
            let Some(code) = args.get("code").and_then(Value::as_str) else {
                return ToolExecutionResult::err(json!({
                    "error": "missing required string argument 'code'"
                }));
            };
            let ecu_family = args.get("ecu_family").and_then(Value::as_str);
            let upper = code.trim().to_ascii_uppercase();

            // 1. Try loaded pp2000.pack SQLite database first.
            if let Some(pack_mutex) = &state.pack {
                let pack = pack_mutex.lock().expect("pack mutex poisoned");
                if let Ok(Some(rec)) = pack.lookup_dtc(&upper, ecu_family) {
                    return ToolExecutionResult::ok(json!({
                        "tier": tier,
                        "source": "pp2000.pack",
                        "dtc": rec,
                    }));
                }
            }

            // 2. Fall back to built-in PSA common DTC dictionary.
            if let Some((label, desc, category)) = builtin_psa_dtc(&upper) {
                ToolExecutionResult::ok(json!({
                    "tier": tier,
                    "source": "builtin_psa_dictionary",
                    "dtc": {
                        "code": upper,
                        "ecu_family": ecu_family.unwrap_or("PSA"),
                        "label": label,
                        "description": desc,
                        "category": category,
                    }
                }))
            } else {
                ToolExecutionResult::ok(json!({
                    "tier": tier,
                    "source": "not_found",
                    "code": upper,
                    "note": "DTC not found in built-in PSA dictionary; load a pp2000.pack with --pack for full DiagBox catalog."
                }))
            }
        }

        "pp2000_bus_log" => {
            let limit = args
                .get("limit")
                .and_then(Value::as_u64)
                .map(|v| v.min(512) as usize)
                .or(Some(50));
            match state.coordinator.bus_log(limit).await {
                Ok(entries) => ToolExecutionResult::ok(json!({
                    "tier": tier,
                    "count": entries.len(),
                    "entries": entries,
                })),
                Err(e) => ToolExecutionResult::err(json!({ "error": e.to_string() })),
            }
        }

        "pp2000_garage_list" => {
            let garage = state.garage.lock().expect("garage mutex poisoned");
            match garage.list_vehicles() {
                Ok(vehicles) => ToolExecutionResult::ok(json!({
                    "tier": tier,
                    "count": vehicles.len(),
                    "vehicles": vehicles,
                })),
                Err(e) => ToolExecutionResult::err(json!({ "error": e.to_string() })),
            }
        }

        "pp2000_list_proposals" => {
            let proposals = state
                .policy
                .lock()
                .expect("policy mutex poisoned")
                .list_proposals();
            ToolExecutionResult::ok(json!({
                "tier": tier,
                "count": proposals.len(),
                "proposals": proposals,
            }))
        }

        "pp2000_raw_uds_read" => {
            let Some(hex_payload) = args.get("hex").and_then(Value::as_str) else {
                return ToolExecutionResult::err(json!({
                    "error": "missing required string argument 'hex'"
                }));
            };
            let ecu_id = args.get("ecu_id").and_then(Value::as_str);

            match classify_raw_uds_hex(hex_payload) {
                Ok(RawUdsClassification::AllowedRead { sid, service_name }) => {
                    match state.coordinator.send_raw_hex(ecu_id, hex_payload).await {
                        Ok(resp) => ToolExecutionResult::ok(json!({
                            "tier": tier,
                            "service": service_name,
                            "sid": format!("0x{sid:02X}"),
                            "response": resp,
                        })),
                        Err(e) => ToolExecutionResult::err(json!({ "error": e.to_string() })),
                    }
                }
                Ok(RawUdsClassification::BlockedWrite { sid, service_name }) => {
                    ToolExecutionResult::err(json!({
                        "error": format!(
                            "SAFETY BLOCK: Service {service_name} is a write/actuation/reset service and is forbidden on pp2000_raw_uds_read"
                        ),
                        "blocked": true,
                        "required_tier": SafetyTier::PhysicalOrWrite,
                        "blocked_sid": format!("0x{sid:02X}"),
                        "blocked_service": service_name,
                        "hint": "Use pp2000_propose_telecoding or pp2000_propose_actuator_test to create a human-approved Tier 2 proposal."
                    }))
                }
                Ok(RawUdsClassification::UnknownService { sid }) => ToolExecutionResult::err(json!({
                    "error": format!(
                        "SAFETY BLOCK: Service 0x{sid:02X} is not on the read-only UDS/KWP allowlist"
                    ),
                    "blocked": true,
                    "required_tier": SafetyTier::PhysicalOrWrite,
                    "blocked_sid": format!("0x{sid:02X}"),
                })),
                Err(msg) => ToolExecutionResult::err(json!({ "error": msg })),
            }
        }

        // -------------------------------------------------------------------
        // Tier 1: Reversible State Tools (confirm + auto pre-action snapshot)
        // -------------------------------------------------------------------
        "pp2000_clear_dtcs" => {
            let Some(ecu_id) = args.get("ecu_id").and_then(Value::as_str) else {
                return ToolExecutionResult::err(json!({
                    "error": "missing required string argument 'ecu_id'"
                }));
            };
            let confirm = args
                .get("confirm")
                .and_then(Value::as_bool)
                .unwrap_or(false);

            {
                let policy = state.policy.lock().expect("policy mutex poisoned");
                if let Err(err) = policy.check_tier1(name, confirm) {
                    return ToolExecutionResult::err(json!({
                        "error": err.to_string(),
                        "tier": tier,
                        "requires_confirmation": true,
                    }));
                }
            }

            // Automatic pre-action snapshot of current DTCs before clearing!
            let pre_dtcs: Vec<DtcRecord> = state
                .coordinator
                .read_ecu_dtcs(ecu_id)
                .await
                .unwrap_or_default();
            let snapshot = {
                let mut policy = state.policy.lock().expect("policy mutex poisoned");
                policy.record_snapshot("clear_dtcs", ecu_id, json!({ "dtcs_before_clear": pre_dtcs }))
            };

            match state.coordinator.clear_ecu_dtcs(ecu_id).await {
                Ok(()) => ToolExecutionResult::ok(json!({
                    "tier": tier,
                    "ecu_id": ecu_id,
                    "cleared": true,
                    "pre_action_snapshot": snapshot,
                })),
                Err(e) => ToolExecutionResult::err(json!({
                    "error": e.to_string(),
                    "pre_action_snapshot": snapshot,
                })),
            }
        }

        "pp2000_ui_focus" => {
            let Some(destination) = args.get("destination").and_then(Value::as_str) else {
                return ToolExecutionResult::err(json!({
                    "error": "missing required string argument 'destination'"
                }));
            };
            let confirm = args
                .get("confirm")
                .and_then(Value::as_bool)
                .unwrap_or(false);

            {
                let policy = state.policy.lock().expect("policy mutex poisoned");
                if let Err(err) = policy.check_tier1(name, confirm) {
                    return ToolExecutionResult::err(json!({
                        "error": err.to_string(),
                        "tier": tier,
                        "requires_confirmation": true,
                    }));
                }
            }

            let event = UiFocusEvent {
                destination: destination.to_string(),
                ecu_id: args.get("ecu_id").and_then(Value::as_str).map(String::from),
                dtc_code: args
                    .get("dtc_code")
                    .and_then(Value::as_str)
                    .map(String::from),
            };
            *state.ui_focus.lock().expect("ui_focus mutex poisoned") = Some(event.clone());

            ToolExecutionResult::ok(json!({
                "tier": tier,
                "focused": event,
            }))
        }

        // -------------------------------------------------------------------
        // Tier 2: Physical Actuation / ECU Write (NEVER executes directly!)
        // -------------------------------------------------------------------
        "pp2000_propose_actuator_test" => {
            let Some(ecu_id) = args.get("ecu_id").and_then(Value::as_str) else {
                return ToolExecutionResult::err(json!({
                    "error": "missing required string argument 'ecu_id'"
                }));
            };
            let Some(actuator) = args.get("actuator").and_then(Value::as_str) else {
                return ToolExecutionResult::err(json!({
                    "error": "missing required string argument 'actuator'"
                }));
            };
            let Some(command) = args.get("command").and_then(Value::as_str) else {
                return ToolExecutionResult::err(json!({
                    "error": "missing required string argument 'command'"
                }));
            };
            let reason = args
                .get("reason")
                .and_then(Value::as_str)
                .unwrap_or("AI-proposed actuator diagnostic verification");
            let preconditions: Vec<String> = args
                .get("preconditions")
                .and_then(Value::as_array)
                .map(|arr| {
                    arr.iter()
                        .filter_map(Value::as_str)
                        .map(String::from)
                        .collect()
                })
                .filter(|v: &Vec<String>| !v.is_empty())
                .unwrap_or_else(|| {
                    vec![
                        "Ignition ON, Engine OFF (unless specified)".into(),
                        format!("Battery voltage >= {MIN_BATTERY_VOLTAGE_V:.1} V"),
                        "Vehicle stationary, parking brake engaged".into(),
                    ]
                });

            let battery_v = state
                .coordinator
                .read_battery_voltage()
                .await
                .ok()
                .flatten();

            let proposal_res = {
                let mut policy = state.policy.lock().expect("policy mutex poisoned");
                policy.create_proposal(
                    ProposalKind::ActuatorTest,
                    ecu_id,
                    format!("Actuator Test: {actuator} ({ecu_id})"),
                    reason,
                    json!({
                        "actuator": actuator,
                        "command": command,
                        "ecu_id": ecu_id,
                    }),
                    preconditions,
                    battery_v,
                )
            };

            match proposal_res {
                Ok(proposal) => ToolExecutionResult::ok(json!({
                    "status": "pending_approval",
                    "executed": false,
                    "tier": tier,
                    "message": "Actuator test NOT executed automatically. Waiting for physical human approval in the UI.",
                    "proposal": proposal,
                })),
                Err(e) => ToolExecutionResult::err(json!({
                    "error": e.to_string(),
                    "executed": false,
                    "tier": tier,
                })),
            }
        }

        "pp2000_propose_telecoding" => {
            let Some(ecu_id) = args.get("ecu_id").and_then(Value::as_str) else {
                return ToolExecutionResult::err(json!({
                    "error": "missing required string argument 'ecu_id'"
                }));
            };
            let Some(parameter) = args.get("parameter").and_then(Value::as_str) else {
                return ToolExecutionResult::err(json!({
                    "error": "missing required string argument 'parameter'"
                }));
            };
            let Some(current_value) = args.get("current_value").and_then(Value::as_str) else {
                return ToolExecutionResult::err(json!({
                    "error": "missing required string argument 'current_value'"
                }));
            };
            let Some(proposed_value) = args.get("proposed_value").and_then(Value::as_str) else {
                return ToolExecutionResult::err(json!({
                    "error": "missing required string argument 'proposed_value'"
                }));
            };
            let zone_hex = args.get("zone_hex").and_then(Value::as_str);
            let reason = args
                .get("reason")
                .and_then(Value::as_str)
                .unwrap_or("AI-proposed telecoding configuration update");

            let battery_v = state
                .coordinator
                .read_battery_voltage()
                .await
                .ok()
                .flatten();

            let preconditions = vec![
                format!("Battery voltage >= {MIN_BATTERY_VOLTAGE_V:.1} V (stabilizer recommended)"),
                "Automatic pre-write Telecoding Time Machine snapshot will be saved".into(),
                "Ignition ON, Engine OFF, do not disconnect VCI during write".into(),
            ];

            let proposal_res = {
                let mut policy = state.policy.lock().expect("policy mutex poisoned");
                policy.create_proposal(
                    ProposalKind::Telecoding,
                    ecu_id,
                    format!("Telecoding Diff: {parameter} ({ecu_id})"),
                    reason,
                    json!({
                        "ecu_id": ecu_id,
                        "parameter": parameter,
                        "before": current_value,
                        "after": proposed_value,
                        "zone_hex": zone_hex,
                    }),
                    preconditions,
                    battery_v,
                )
            };

            match proposal_res {
                Ok(proposal) => ToolExecutionResult::ok(json!({
                    "status": "pending_approval",
                    "executed": false,
                    "tier": tier,
                    "message": "Telecoding change NOT written automatically. Waiting for physical human approval in the UI.",
                    "proposal": proposal,
                })),
                Err(e) => ToolExecutionResult::err(json!({
                    "error": e.to_string(),
                    "executed": false,
                    "tier": tier,
                })),
            }
        }

        _ => ToolExecutionResult::err(json!({
            "error": format!("unhandled tool '{name}'")
        })),
    }
}

/// Helper to correlate an arbitrary `(ecu_id, dtcs)` list (also re-exported for callers/tests).
#[allow(dead_code)]
pub fn correlate_raw_pairs(pairs: &[(String, Vec<DtcRecord>)]) -> Value {
    let report = correlate_ecu_dtcs(pairs);
    serde_json::to_value(report).unwrap_or_else(|_| json!({}))
}

/// Built-in PSA / OBD-II DTC fallback dictionary when no `pp2000.pack` is loaded.
fn builtin_psa_dtc(code: &str) -> Option<(&'static str, &'static str, &'static str)> {
    match code {
        "P0299" => Some((
            "Turbocharger Pressure Regulation: Underboost",
            "Measured boost pressure is lower than ECU target. Common causes on DV6TED4/HDi: split intercooler hose, stuck VGT vanes, faulty turbo vacuum solenoid (electrovalve), or vacuum pump leak.",
            "Powertrain",
        )),
        "P1351" => Some((
            "Pre-Heating Relay Circuit: Glow Plugs Not Fed",
            "Classic PSA HDi fault: pre-heating relay is commanded by the ECU but one or more glow plugs are open-circuit or relay output is open.",
            "Powertrain",
        )),
        "P0118" => Some((
            "Engine Coolant Temperature Sensor Circuit High",
            "Coolant temperature sensor signal open-circuit or shorted to +5V. Can trigger radiator fan failsafe high-speed mode and cascaded U-codes.",
            "Powertrain",
        )),
        "C1335" => Some((
            "Right Rear Wheel Speed Sensor Signal Fault",
            "ABS/ESP wheel speed sensor open/short or damaged magnetic target ring. Frequently triggers cascaded U1213/U1118 faults in BSI and Engine ECU.",
            "Chassis",
        )),
        "U1208" => Some((
            "Invalid Engine Torque Data on CAN",
            "ABS/ESP or Gearbox received invalid torque frame from Engine Management ECU. Almost always a cascaded symptom of an active Engine ECU fault (e.g. P0299).",
            "Network",
        )),
        "U1213" => Some((
            "Invalid Vehicle Speed Data from ABS/ESP",
            "BSI or Engine ECU received invalid speed data from ABS/ESP. Typically cascaded from a wheel speed sensor fault (e.g. C1335).",
            "Network",
        )),
        "F40A" => Some((
            "Oil Level Gauge Sensor Fault (BSI)",
            "Invalid oil level measurement received on engine bus or open-circuit oil level sensor.",
            "Body",
        )),
        "F99C" => Some((
            "Left Front Sidelamp Output Fault (BSI)",
            "Open circuit or blown bulb on left front parking/sidelamp output controlled by BSI.",
            "Body",
        )),
        "P1445" => Some((
            "FAP / DPF Additive (Eolys) Threshold Reached",
            "Calculated cerine additive deposited in the particulate filter has reached the maximum threshold. DPF cleaning/replacement + counter reset required.",
            "Powertrain",
        )),
        "P242F" => Some((
            "Diesel Particulate Filter Restriction — Ash Accumulation",
            "Differential pressure across the FAP/DPF indicates excessive ash/soot blockage.",
            "Powertrain",
        )),
        _ => None,
    }
}
