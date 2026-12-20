//! 3-Tier Automotive Safety Policy & Human-in-the-Loop Approval Gate for `pp2000-mcp`.
//!
//! Safety tiers:
//! - **Tier 0 (`ReadOnly`)**: Auto-approved diagnostic reads (VIN, DAM, Global Test, DTCs, PIDs, bus log).
//! - **Tier 1 (`ReversibleState`)**: Requires session consent or explicit `confirm: true` plus an automatic
//!   pre-action snapshot (e.g., clearing DTCs, UI focus navigation).
//! - **Tier 2 (`PhysicalOrWrite`)**: NEVER executes directly from an AI tool call. Always creates a
//!   [`PendingApproval`] proposal with an explicit diff/preconditions and a battery voltage interlock
//!   (`>= 12.0 V`) that must be physically approved by a human operator.

use serde::{Deserialize, Serialize};
use serde_json::Value;
use std::collections::HashMap;
use std::time::{SystemTime, UNIX_EPOCH};

/// Minimum vehicle battery voltage (`+BAT`) required for Tier 2 actuator tests and telecoding writes.
pub const MIN_BATTERY_VOLTAGE_V: f32 = 12.0;

/// 3-Tier automotive safety classification for MCP tools.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum SafetyTier {
    /// Tier 0: Pure read-only diagnostics. Always auto-approved.
    ReadOnly,
    /// Tier 1: Reversible state changes (e.g. clear DTCs, UI focus). Requires consent/confirm + snapshot.
    ReversibleState,
    /// Tier 2: Physical actuation or ECU EEPROM/flash write. Never auto-executed; requires human approval.
    PhysicalOrWrite,
}

/// Workshop operator safety mode controlling what the AI assistant is permitted to do.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Default, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum SafetyMode {
    /// Only Tier 0 read-only tools are allowed; Tier 1 and Tier 2 are blocked.
    ReadOnlyStrict,
    /// Tier 0 auto-approved; Tier 1 requires `confirm: true` (or session consent); Tier 2 creates proposals.
    #[default]
    StandardWithApproval,
    /// Tier 0 & Tier 1 auto-approved (still snapshots before clearing DTCs); Tier 2 still requires human approval.
    WorkshopExpert,
}

/// Classification of a raw UDS/KWP hex payload for `pp2000_raw_uds_read`.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum RawUdsClassification {
    /// Safe read-only service ID.
    AllowedRead { sid: u8, service_name: &'static str },
    /// Write, actuator, reset, or security service ID — blocked from direct AI execution (Tier 2).
    BlockedWrite { sid: u8, service_name: &'static str },
    /// Unrecognized service ID — blocked by default allowlist.
    UnknownService { sid: u8 },
}

/// Classify a tool name into its [`SafetyTier`].
pub fn classify_tool(name: &str) -> Option<SafetyTier> {
    match name {
        // Tier 0: Read-only
        "pp2000_adapter_info"
        | "pp2000_read_vin"
        | "pp2000_decode_dam"
        | "pp2000_global_test"
        | "pp2000_read_dtcs"
        | "pp2000_correlate_dtcs"
        | "pp2000_read_live_pids"
        | "pp2000_lookup_dtc"
        | "pp2000_bus_log"
        | "pp2000_garage_list"
        | "pp2000_list_proposals"
        | "pp2000_raw_uds_read" => Some(SafetyTier::ReadOnly),

        // Tier 1: Reversible state
        "pp2000_clear_dtcs" | "pp2000_ui_focus" => Some(SafetyTier::ReversibleState),

        // Tier 2: Physical actuation / ECU write (proposal-only from AI)
        "pp2000_propose_actuator_test" | "pp2000_propose_telecoding" => {
            Some(SafetyTier::PhysicalOrWrite)
        }

        _ => None,
    }
}

/// Inspect a raw UDS/KWP hex request string and verify whether its Service ID (SID) is read-only.
///
/// Write / actuation / reset services (`0x2E`, `0x2F`, `0x31`, `0x11`, `0x3B`, `0x3D`, `0x14`,
/// `0x27`, `0x34`..=`0x37`) are strictly blocked into Tier 2.
pub fn classify_raw_uds_hex(hex_payload: &str) -> Result<RawUdsClassification, String> {
    let cleaned: String = hex_payload
        .chars()
        .filter(|c| !c.is_whitespace() && *c != ':' && *c != '-')
        .collect();
    if cleaned.len() < 2 || !cleaned.len().is_multiple_of(2) {
        return Err(format!(
            "invalid hex payload '{hex_payload}': expected even number of hex digits (at least 1 byte)"
        ));
    }
    let sid = u8::from_str_radix(&cleaned[..2], 16)
        .map_err(|_| format!("invalid hex byte '{}' in payload", &cleaned[..2]))?;

    let classification = match sid {
        // Explicit Tier 2 write / physical / reset / security services
        0x11 => RawUdsClassification::BlockedWrite {
            sid,
            service_name: "ECUReset (0x11)",
        },
        0x14 => RawUdsClassification::BlockedWrite {
            sid,
            service_name: "ClearDiagnosticInformation (0x14)",
        },
        0x27 => RawUdsClassification::BlockedWrite {
            sid,
            service_name: "SecurityAccess (0x27)",
        },
        0x2E => RawUdsClassification::BlockedWrite {
            sid,
            service_name: "WriteDataByIdentifier (0x2E)",
        },
        0x2F => RawUdsClassification::BlockedWrite {
            sid,
            service_name: "InputOutputControlByIdentifier (0x2F)",
        },
        0x31 => RawUdsClassification::BlockedWrite {
            sid,
            service_name: "RoutineControl (0x31)",
        },
        0x34 => RawUdsClassification::BlockedWrite {
            sid,
            service_name: "RequestDownload (0x34)",
        },
        0x35 => RawUdsClassification::BlockedWrite {
            sid,
            service_name: "RequestUpload (0x35)",
        },
        0x36 => RawUdsClassification::BlockedWrite {
            sid,
            service_name: "TransferData (0x36)",
        },
        0x37 => RawUdsClassification::BlockedWrite {
            sid,
            service_name: "RequestTransferExit (0x37)",
        },
        0x3B => RawUdsClassification::BlockedWrite {
            sid,
            service_name: "KWP WriteDataByLocalIdentifier (0x3B)",
        },
        0x3D => RawUdsClassification::BlockedWrite {
            sid,
            service_name: "WriteMemoryByAddress (0x3D)",
        },

        // Allowed read-only diagnostic services
        0x01 => RawUdsClassification::AllowedRead {
            sid,
            service_name: "OBD-II ShowCurrentData (0x01)",
        },
        0x02 => RawUdsClassification::AllowedRead {
            sid,
            service_name: "OBD-II ShowFreezeFrame (0x02)",
        },
        0x03 => RawUdsClassification::AllowedRead {
            sid,
            service_name: "OBD-II ReadStoredDTCs (0x03)",
        },
        0x09 => RawUdsClassification::AllowedRead {
            sid,
            service_name: "OBD-II RequestVehicleInfo (0x09)",
        },
        0x10 => RawUdsClassification::AllowedRead {
            sid,
            service_name: "DiagnosticSessionControl (0x10)",
        },
        0x17 => RawUdsClassification::AllowedRead {
            sid,
            service_name: "KWP ReadStatusOfDTC (0x17)",
        },
        0x18 => RawUdsClassification::AllowedRead {
            sid,
            service_name: "KWP ReadDTCByStatus (0x18)",
        },
        0x19 => RawUdsClassification::AllowedRead {
            sid,
            service_name: "UDS ReadDTCInformation (0x19)",
        },
        0x1A => RawUdsClassification::AllowedRead {
            sid,
            service_name: "KWP ReadEcuIdentification (0x1A)",
        },
        0x21 => RawUdsClassification::AllowedRead {
            sid,
            service_name: "KWP ReadDataByLocalIdentifier (0x21)",
        },
        0x22 => RawUdsClassification::AllowedRead {
            sid,
            service_name: "UDS ReadDataByIdentifier (0x22)",
        },
        0x23 => RawUdsClassification::AllowedRead {
            sid,
            service_name: "ReadMemoryByAddress (0x23)",
        },
        0x3E => RawUdsClassification::AllowedRead {
            sid,
            service_name: "TesterPresent (0x3E)",
        },

        _ => RawUdsClassification::UnknownService { sid },
    };

    Ok(classification)
}

/// Category of a Tier 2 proposal waiting for human approval.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum ProposalKind {
    ActuatorTest,
    Telecoding,
}

/// Lifecycle state of a Tier 2 [`PendingApproval`] proposal.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum ProposalStatus {
    Pending,
    Approved,
    Rejected,
    Executed,
    BlockedLowVoltage,
}

/// Result of the `>= 12.0 V` battery voltage safety interlock check.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct VoltageInterlock {
    pub measured_v: Option<f32>,
    pub min_required_v: f32,
    pub passed: bool,
    pub note: String,
}

impl VoltageInterlock {
    /// Evaluate the `>= 12.0 V` battery voltage safety interlock.
    pub fn evaluate(measured_v: Option<f32>) -> Self {
        match measured_v {
            Some(v) if v >= MIN_BATTERY_VOLTAGE_V => Self {
                measured_v: Some(v),
                min_required_v: MIN_BATTERY_VOLTAGE_V,
                passed: true,
                note: format!(
                    "Battery voltage {v:.2} V meets minimum {MIN_BATTERY_VOLTAGE_V:.1} V interlock"
                ),
            },
            Some(v) => Self {
                measured_v: Some(v),
                min_required_v: MIN_BATTERY_VOLTAGE_V,
                passed: false,
                note: format!(
                    "BLOCKED: Battery voltage {v:.2} V is below {MIN_BATTERY_VOLTAGE_V:.1} V minimum; connect battery maintainer before approving"
                ),
            },
            None => Self {
                measured_v: None,
                min_required_v: MIN_BATTERY_VOLTAGE_V,
                passed: false,
                note: format!(
                    "BLOCKED: Battery voltage unavailable; verify +BAT >= {MIN_BATTERY_VOLTAGE_V:.1} V before approving"
                ),
            },
        }
    }
}

/// A Tier 2 physical actuation or ECU write proposal awaiting explicit human confirmation.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct PendingApproval {
    pub id: String,
    pub kind: ProposalKind,
    pub ecu_id: String,
    pub title: String,
    pub summary: String,
    pub diff: Value,
    pub preconditions: Vec<String>,
    pub voltage_interlock: VoltageInterlock,
    pub status: ProposalStatus,
    pub created_at_ms: u64,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub decision_note: Option<String>,
}

/// Pre-action snapshot recorded automatically before Tier 1 reversible actions (e.g. clearing DTCs).
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct PreActionSnapshot {
    pub id: String,
    pub action: String,
    pub ecu_id: String,
    pub created_at_ms: u64,
    pub data: Value,
}

/// Errors returned by [`PolicyEngine`].
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum PolicyError {
    ReadOnlyModeBlocked(String),
    ConfirmationRequired(String),
    ProposalNotFound(String),
    ProposalNotPending(String),
    LowBatteryVoltage(String),
}

impl std::fmt::Display for PolicyError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            Self::ReadOnlyModeBlocked(msg)
            | Self::ConfirmationRequired(msg)
            | Self::ProposalNotFound(msg)
            | Self::ProposalNotPending(msg)
            | Self::LowBatteryVoltage(msg) => f.write_str(msg),
        }
    }
}

impl std::error::Error for PolicyError {}

/// Stateful safety policy enforcer, pre-action snapshot store, and Tier 2 proposal queue.
pub struct PolicyEngine {
    mode: SafetyMode,
    session_consent_tier1: bool,
    next_proposal_seq: u64,
    next_snapshot_seq: u64,
    proposals: HashMap<String, PendingApproval>,
    snapshots: Vec<PreActionSnapshot>,
}

impl PolicyEngine {
    pub fn new(mode: SafetyMode) -> Self {
        Self {
            mode,
            session_consent_tier1: false,
            next_proposal_seq: 1,
            next_snapshot_seq: 1,
            proposals: HashMap::new(),
            snapshots: Vec::new(),
        }
    }

    pub fn mode(&self) -> SafetyMode {
        self.mode
    }

    #[allow(dead_code)]
    pub fn set_mode(&mut self, mode: SafetyMode) {
        self.mode = mode;
    }

    #[allow(dead_code)]
    pub fn set_session_consent_tier1(&mut self, consent: bool) {
        self.session_consent_tier1 = consent;
    }

    /// Check whether a Tier 1 tool call is allowed to proceed.
    pub fn check_tier1(&self, tool_name: &str, explicit_confirm: bool) -> Result<(), PolicyError> {
        match self.mode {
            SafetyMode::ReadOnlyStrict => Err(PolicyError::ReadOnlyModeBlocked(format!(
                "Tool '{tool_name}' (Tier 1 ReversibleState) is blocked in Read-Only Strict mode"
            ))),
            SafetyMode::StandardWithApproval => {
                if explicit_confirm || self.session_consent_tier1 {
                    Ok(())
                } else {
                    Err(PolicyError::ConfirmationRequired(format!(
                        "Tool '{tool_name}' (Tier 1 ReversibleState) requires explicit `confirm: true` or active session consent"
                    )))
                }
            }
            SafetyMode::WorkshopExpert => Ok(()),
        }
    }

    /// Record an automatic pre-action snapshot before executing a Tier 1 reversible change.
    pub fn record_snapshot(
        &mut self,
        action: impl Into<String>,
        ecu_id: impl Into<String>,
        data: Value,
    ) -> PreActionSnapshot {
        let id = format!("snap-{}", self.next_snapshot_seq);
        self.next_snapshot_seq += 1;
        let snap = PreActionSnapshot {
            id,
            action: action.into(),
            ecu_id: ecu_id.into(),
            created_at_ms: now_unix_ms(),
            data,
        };
        self.snapshots.push(snap.clone());
        snap
    }

    #[allow(dead_code)]
    pub fn snapshots(&self) -> &[PreActionSnapshot] {
        &self.snapshots
    }

    /// Create a Tier 2 [`PendingApproval`] proposal (never executes directly).
    pub fn create_proposal(
        &mut self,
        kind: ProposalKind,
        ecu_id: impl Into<String>,
        title: impl Into<String>,
        summary: impl Into<String>,
        diff: Value,
        preconditions: Vec<String>,
        battery_voltage_v: Option<f32>,
    ) -> Result<PendingApproval, PolicyError> {
        if self.mode == SafetyMode::ReadOnlyStrict {
            return Err(PolicyError::ReadOnlyModeBlocked(
                "Tier 2 proposals are disabled in Read-Only Strict mode".into(),
            ));
        }

        let id = format!("prop-{}", self.next_proposal_seq);
        self.next_proposal_seq += 1;

        let interlock = VoltageInterlock::evaluate(battery_voltage_v);
        let status = if interlock.passed {
            ProposalStatus::Pending
        } else {
            ProposalStatus::BlockedLowVoltage
        };

        let proposal = PendingApproval {
            id: id.clone(),
            kind,
            ecu_id: ecu_id.into(),
            title: title.into(),
            summary: summary.into(),
            diff,
            preconditions,
            voltage_interlock: interlock,
            status,
            created_at_ms: now_unix_ms(),
            decision_note: None,
        };

        self.proposals.insert(id, proposal.clone());
        Ok(proposal)
    }

    pub fn list_proposals(&self) -> Vec<PendingApproval> {
        let mut items: Vec<PendingApproval> = self.proposals.values().cloned().collect();
        items.sort_by_key(|p| p.created_at_ms);
        items
    }

    #[allow(dead_code)]
    pub fn get_proposal(&self, id: &str) -> Option<&PendingApproval> {
        self.proposals.get(id)
    }

    /// Physically approve a pending Tier 2 proposal (called by human UI / host, NOT exposed to AI).
    ///
    /// Re-evaluates the `>= 12.0 V` battery voltage interlock with `current_voltage_v` at approval time.
    #[allow(dead_code)]
    pub fn approve_proposal(
        &mut self,
        id: &str,
        current_voltage_v: Option<f32>,
    ) -> Result<PendingApproval, PolicyError> {
        let proposal = self
            .proposals
            .get_mut(id)
            .ok_or_else(|| PolicyError::ProposalNotFound(format!("proposal '{id}' not found")))?;

        if !matches!(
            proposal.status,
            ProposalStatus::Pending | ProposalStatus::BlockedLowVoltage
        ) {
            return Err(PolicyError::ProposalNotPending(format!(
                "proposal '{id}' is already {:?}",
                proposal.status
            )));
        }

        let interlock = VoltageInterlock::evaluate(current_voltage_v);
        proposal.voltage_interlock = interlock.clone();
        if !interlock.passed {
            proposal.status = ProposalStatus::BlockedLowVoltage;
            return Err(PolicyError::LowBatteryVoltage(interlock.note));
        }

        proposal.status = ProposalStatus::Approved;
        proposal.decision_note = Some("Approved by human operator".into());
        Ok(proposal.clone())
    }

    /// Reject a pending Tier 2 proposal.
    #[allow(dead_code)]
    pub fn reject_proposal(
        &mut self,
        id: &str,
        reason: Option<String>,
    ) -> Result<PendingApproval, PolicyError> {
        let proposal = self
            .proposals
            .get_mut(id)
            .ok_or_else(|| PolicyError::ProposalNotFound(format!("proposal '{id}' not found")))?;

        proposal.status = ProposalStatus::Rejected;
        proposal.decision_note = Some(reason.unwrap_or_else(|| "Rejected by human operator".into()));
        Ok(proposal.clone())
    }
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
    use serde_json::json;

    #[test]
    fn classifies_all_tiers_accurately() {
        assert_eq!(classify_tool("pp2000_global_test"), Some(SafetyTier::ReadOnly));
        assert_eq!(classify_tool("pp2000_read_vin"), Some(SafetyTier::ReadOnly));
        assert_eq!(classify_tool("pp2000_raw_uds_read"), Some(SafetyTier::ReadOnly));
        assert_eq!(
            classify_tool("pp2000_clear_dtcs"),
            Some(SafetyTier::ReversibleState)
        );
        assert_eq!(
            classify_tool("pp2000_ui_focus"),
            Some(SafetyTier::ReversibleState)
        );
        assert_eq!(
            classify_tool("pp2000_propose_actuator_test"),
            Some(SafetyTier::PhysicalOrWrite)
        );
        assert_eq!(
            classify_tool("pp2000_propose_telecoding"),
            Some(SafetyTier::PhysicalOrWrite)
        );
    }

    #[test]
    fn raw_uds_blocks_write_services_and_allows_reads() {
        assert!(matches!(
            classify_raw_uds_hex("22 F1 90").unwrap(),
            RawUdsClassification::AllowedRead { sid: 0x22, .. }
        ));
        assert!(matches!(
            classify_raw_uds_hex("21 81").unwrap(),
            RawUdsClassification::AllowedRead { sid: 0x21, .. }
        ));
        for blocked in ["2E F1 90 00", "2F 01 02 03", "31 01 B4 01", "11 01", "3B C0 01"] {
            assert!(
                matches!(
                    classify_raw_uds_hex(blocked).unwrap(),
                    RawUdsClassification::BlockedWrite { .. }
                ),
                "expected {blocked} to be blocked as write service"
            );
        }
    }

    #[test]
    fn voltage_interlock_enforces_12v_minimum() {
        let mut engine = PolicyEngine::new(SafetyMode::StandardWithApproval);
        let low = engine
            .create_proposal(
                ProposalKind::Telecoding,
                "BSI",
                "Enable DRL",
                "Set DRL to Dedicated Bulbs",
                json!({"before": "Disabled", "after": "Dedicated"}),
                vec!["Ignition ON".into()],
                Some(11.4),
            )
            .unwrap();
        assert!(!low.voltage_interlock.passed);
        assert_eq!(low.status, ProposalStatus::BlockedLowVoltage);

        // Approval still fails if voltage remains low
        assert!(matches!(
            engine.approve_proposal(&low.id, Some(11.7)),
            Err(PolicyError::LowBatteryVoltage(_))
        ));

        // Approval succeeds once battery maintainer raises voltage >= 12.0 V
        let approved = engine.approve_proposal(&low.id, Some(13.2)).unwrap();
        assert_eq!(approved.status, ProposalStatus::Approved);
        assert!(approved.voltage_interlock.passed);
    }
}
