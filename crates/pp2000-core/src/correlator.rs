//! Cross-ECU DTC Root-Cause Correlator.
//!
//! On multiplexed PSA vehicles (CAN 2004 / CAN 2010 / EMP2), a single physical fault—such as
//! a failed ABS wheel speed sensor (`C1335`) or engine sensor (`P0118`)—frequently cascades
//! into `U`-code communication/invalid-data faults (`U1213`, `U1118`, `U2000`, `U0121`) across
//! the BSI, Engine ECU, Gearbox, and Power Steering.
//!
//! This module classifies network `U`-codes vs. primary physical `P`/`C`/`B` faults and
//! collapses downstream symptoms under their most likely root cause.

use pp2000_proto::psa_catalog::GlobalTestResult;
use pp2000_proto::uds::DtcRecord;
use serde::{Deserialize, Serialize};
use std::collections::{BTreeSet, HashMap};

/// High-level functional domain of a fault.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub enum FaultCategory {
    Powertrain,
    Chassis,
    Body,
    Network,
    PowerSupply,
}

/// Severity level for UI presentation and prioritization.
#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord, Serialize, Deserialize)]
pub enum FaultSeverity {
    Info,
    Warning,
    Critical,
}

/// Confidence that a `U`-code symptom was caused by a particular primary fault.
#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord, Serialize, Deserialize)]
pub enum CorrelationConfidence {
    Low,
    Medium,
    High,
}

/// Primary fault identified as an independent root cause.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct RootCauseFinding {
    pub ecu_id: String,
    pub dtc: DtcRecord,
    pub category: FaultCategory,
    pub severity: FaultSeverity,
    pub cascaded_count: usize,
    pub cascaded_ecus: Vec<String>,
    pub explanation: String,
}

/// Downstream `U`-code (or sympathy fault) correlated to a [`RootCauseFinding`].
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct CascadedSymptom {
    pub ecu_id: String,
    pub dtc: DtcRecord,
    pub root_cause_ecu_id: String,
    pub root_cause_code: String,
    pub confidence: CorrelationConfidence,
    pub reason: String,
}

/// Complete cross-ECU diagnostic correlation report.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct CorrelatedDiagnosticReport {
    pub root_causes: Vec<RootCauseFinding>,
    pub cascaded_symptoms: Vec<CascadedSymptom>,
    pub total_dtcs: usize,
    pub ecus_with_faults: usize,
    pub summary: String,
}

/// Correlate DTCs directly from a `pp2000-proto` Global Test result slice.
pub fn correlate_global_test(results: &[GlobalTestResult]) -> CorrelatedDiagnosticReport {
    let pairs: Vec<(String, Vec<DtcRecord>)> = results
        .iter()
        .filter(|r| r.responded && !r.dtcs.is_empty())
        .map(|r| (r.target.id.clone(), r.dtcs.clone()))
        .collect();
    correlate_ecu_dtcs(&pairs)
}

/// Correlate DTCs from a slice of `(ecu_id, dtcs)` pairs.
pub fn correlate_ecu_dtcs(ecu_dtcs: &[(String, Vec<DtcRecord>)]) -> CorrelatedDiagnosticReport {
    let mut total_dtcs = 0usize;
    let mut ecus_with_faults = 0usize;

    // Step 1: Partition all DTCs into primary physical candidates vs. network U-codes.
    let mut primary_candidates: Vec<(String, DtcRecord)> = Vec::new();
    let mut network_candidates: Vec<(String, DtcRecord)> = Vec::new();

    for (ecu_id, dtcs) in ecu_dtcs {
        if dtcs.is_empty() {
            continue;
        }
        ecus_with_faults += 1;
        for dtc in dtcs {
            total_dtcs += 1;
            if is_cascadable_network_code(&dtc.code) {
                network_candidates.push((ecu_id.clone(), dtc.clone()));
            } else {
                primary_candidates.push((ecu_id.clone(), dtc.clone()));
            }
        }
    }

    // Step 2: Build initial RootCauseFinding list from all primary physical faults.
    let mut root_causes: Vec<RootCauseFinding> = primary_candidates
        .iter()
        .map(|(ecu_id, dtc)| RootCauseFinding {
            ecu_id: ecu_id.clone(),
            dtc: dtc.clone(),
            category: classify_category(&dtc.code),
            severity: classify_severity(dtc),
            cascaded_count: 0,
            cascaded_ecus: Vec::new(),
            explanation: default_root_cause_explanation(ecu_id, dtc),
        })
        .collect();

    // Map root cause index -> set of cascaded ECU IDs for clean deduplication.
    let mut cascaded_ecu_sets: HashMap<usize, BTreeSet<String>> = HashMap::new();
    let mut cascaded_symptoms: Vec<CascadedSymptom> = Vec::new();
    let mut uncorrelated_network: Vec<(String, DtcRecord)> = Vec::new();

    // Step 3: Try to correlate each network U-code against the best matching primary fault.
    for (sym_ecu, sym_dtc) in network_candidates {
        if let Some((rc_idx, confidence, reason)) =
            find_best_root_cause(&sym_ecu, &sym_dtc, &root_causes)
        {
            let rc = &mut root_causes[rc_idx];
            rc.cascaded_count += 1;
            cascaded_ecu_sets
                .entry(rc_idx)
                .or_default()
                .insert(sym_ecu.clone());

            cascaded_symptoms.push(CascadedSymptom {
                ecu_id: sym_ecu,
                dtc: sym_dtc,
                root_cause_ecu_id: rc.ecu_id.clone(),
                root_cause_code: rc.dtc.code.clone(),
                confidence,
                reason,
            });
        } else {
            uncorrelated_network.push((sym_ecu, sym_dtc));
        }
    }

    // Step 4: Finalize cascaded ECU lists & explanations on primary root causes.
    for (idx, rc) in root_causes.iter_mut().enumerate() {
        if let Some(ecus) = cascaded_ecu_sets.remove(&idx) {
            rc.cascaded_ecus = ecus.into_iter().collect();
            rc.explanation = format!(
                "Primary {} fault {} in {} likely triggered {} downstream network fault(s) in [{}]",
                category_label(rc.category),
                rc.dtc.code,
                rc.ecu_id,
                rc.cascaded_count,
                rc.cascaded_ecus.join(", ")
            );
        }
    }

    // Step 5: Any network U-code with no physical root cause stands on its own
    // (e.g., broken CAN wire, blown fuse, or completely unpowered module).
    for (ecu_id, dtc) in uncorrelated_network {
        root_causes.push(RootCauseFinding {
            ecu_id: ecu_id.clone(),
            dtc: dtc.clone(),
            category: FaultCategory::Network,
            severity: classify_severity(&dtc),
            cascaded_count: 0,
            cascaded_ecus: Vec::new(),
            explanation: format!(
                "Standalone network/communication fault {} in {} (no upstream physical fault detected)",
                dtc.code, ecu_id
            ),
        });
    }

    // Sort root causes: most cascaded symptoms first, then highest severity, then ECU/code.
    root_causes.sort_by(|a, b| {
        b.cascaded_count
            .cmp(&a.cascaded_count)
            .then_with(|| b.severity.cmp(&a.severity))
            .then_with(|| a.ecu_id.cmp(&b.ecu_id))
            .then_with(|| a.dtc.code.cmp(&b.dtc.code))
    });

    let summary = build_summary(
        total_dtcs,
        ecus_with_faults,
        root_causes.len(),
        cascaded_symptoms.len(),
    );

    CorrelatedDiagnosticReport {
        root_causes,
        cascaded_symptoms,
        total_dtcs,
        ecus_with_faults,
        summary,
    }
}

/// Returns true if `code` is a PSA/OBD network communication or invalid-data `U`-code
/// (`U01xx`, `U11xx`, `U12xx`, `U13xx`, `U20xx`).
pub fn is_cascadable_network_code(code: &str) -> bool {
    let base = base_dtc_code(code);
    base.starts_with("U01")
        || base.starts_with("U11")
        || base.starts_with("U12")
        || base.starts_with("U13")
        || base.starts_with("U20")
}

/// Strip optional UDS FTB suffix (`"P0123-1C"` -> `"P0123"`).
fn base_dtc_code(code: &str) -> String {
    code.split('-')
        .next()
        .unwrap_or(code)
        .trim()
        .to_ascii_uppercase()
}

fn classify_category(code: &str) -> FaultCategory {
    let base = base_dtc_code(code);
    if matches!(
        base.as_str(),
        "P0562" | "P0563" | "B1624" | "B162C" | "C1387" | "U2000" | "U2003"
    ) {
        return FaultCategory::PowerSupply;
    }
    match base.chars().next() {
        Some('P') => FaultCategory::Powertrain,
        Some('C') => FaultCategory::Chassis,
        Some('B') => FaultCategory::Body,
        Some('U') => FaultCategory::Network,
        _ => FaultCategory::Body,
    }
}

fn classify_severity(dtc: &DtcRecord) -> FaultSeverity {
    if dtc.mil_on || (dtc.confirmed && dtc.test_failed) {
        FaultSeverity::Critical
    } else if dtc.confirmed || dtc.test_failed || dtc.pending {
        FaultSeverity::Warning
    } else {
        FaultSeverity::Info
    }
}

fn category_label(cat: FaultCategory) -> &'static str {
    match cat {
        FaultCategory::Powertrain => "powertrain",
        FaultCategory::Chassis => "chassis/ABS",
        FaultCategory::Body => "body/BSI",
        FaultCategory::Network => "network",
        FaultCategory::PowerSupply => "power supply",
    }
}

fn default_root_cause_explanation(ecu_id: &str, dtc: &DtcRecord) -> String {
    format!(
        "Primary {} fault {} in {}",
        category_label(classify_category(&dtc.code)),
        dtc.code,
        ecu_id
    )
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum TargetDomain {
    AbsEsp,
    Engine,
    Gearbox,
    Bsi,
    PowerSteering,
    Airbag,
    PowerSupply,
}

/// PSA-specific and SAE J2012 `U`-code target ECU domain mapping.
fn psa_u_code_target_domain(code: &str) -> Option<(TargetDomain, &'static str)> {
    let base = base_dtc_code(code);
    match base.as_str() {
        // PSA ABS / ESP invalid data or lost communication
        "U1213" | "U1113" | "U1313" | "U0121" | "U0415" => {
            Some((TargetDomain::AbsEsp, "invalid data / lost comm with ABS/ESP"))
        }
        // PSA Engine ECU invalid data or lost communication
        "U1208" | "U1108" | "U1308" | "U0100" | "U0401" => {
            Some((TargetDomain::Engine, "invalid data / lost comm with Engine ECU"))
        }
        // PSA Automatic Gearbox (BVA / EGS / EAT)
        "U1209" | "U1109" | "U1309" | "U0101" | "U0402" => {
            Some((TargetDomain::Gearbox, "invalid data / lost comm with Gearbox ECU"))
        }
        // PSA BSI gateway
        "U1218" | "U1118" | "U1318" | "U0140" => {
            Some((TargetDomain::Bsi, "invalid data / lost comm with BSI"))
        }
        // PSA Steering Angle Sensor / Electric Power Steering (DAE)
        "U1205" | "U1105" | "U1121" | "U1221" | "U0126" | "U0131" => {
            Some((TargetDomain::PowerSteering, "invalid data / lost comm with Power Steering / SAS"))
        }
        // PSA Airbag (RBG)
        "U1110" | "U1210" | "U0151" => {
            Some((TargetDomain::Airbag, "invalid data / lost comm with Airbag ECU"))
        }
        // PSA RCD / Wake-up / Battery voltage cascade
        "U2000" | "U2003" | "U2005" => {
            Some((TargetDomain::PowerSupply, "CAN wake-up / RCD / power-supply cascade"))
        }
        _ => None,
    }
}

fn ecu_matches_domain(ecu_id: &str, dtc_code: &str, domain: TargetDomain) -> bool {
    let id = ecu_id.to_ascii_uppercase();
    let base = base_dtc_code(dtc_code);
    match domain {
        TargetDomain::AbsEsp => {
            id.contains("ABS") || id.contains("ESP") || base.starts_with('C')
        }
        TargetDomain::Engine => {
            id.contains("ECM") || id.contains("INJ") || id.contains("ENG") || base.starts_with('P')
        }
        TargetDomain::Gearbox => {
            id.contains("TCM") || id.contains("BVA") || id.contains("EGS") || id.contains("EAT")
        }
        TargetDomain::Bsi => id.contains("BSI") || base.starts_with('B'),
        TargetDomain::PowerSteering => {
            id.contains("DAE") || id.contains("GEP") || id.contains("EPS") || id.contains("CAV")
        }
        TargetDomain::Airbag => id.contains("AIRBAG") || id.contains("RBG") || id.contains("SRS"),
        TargetDomain::PowerSupply => {
            classify_category(&base) == FaultCategory::PowerSupply || id.contains("BSI")
        }
    }
}

fn find_best_root_cause(
    sym_ecu: &str,
    sym_dtc: &DtcRecord,
    root_causes: &[RootCauseFinding],
) -> Option<(usize, CorrelationConfidence, String)> {
    if root_causes.is_empty() {
        return None;
    }

    // 1. High-confidence match: PSA-specific U-code target matches an ECU with a physical fault.
    if let Some((target_domain, desc)) = psa_u_code_target_domain(&sym_dtc.code) {
        let mut best_high: Option<(usize, FaultSeverity)> = None;
        for (idx, rc) in root_causes.iter().enumerate() {
            if rc.ecu_id.eq_ignore_ascii_case(sym_ecu) {
                continue;
            }
            if ecu_matches_domain(&rc.ecu_id, &rc.dtc.code, target_domain) {
                let replace = match best_high {
                    None => true,
                    Some((_, best_sev)) => rc.severity > best_sev,
                };
                if replace {
                    best_high = Some((idx, rc.severity));
                }
            }
        }
        if let Some((idx, _)) = best_high {
            let rc = &root_causes[idx];
            return Some((
                idx,
                CorrelationConfidence::High,
                format!(
                    "{} ({}) correlates directly with primary fault {} in {}",
                    sym_dtc.code, desc, rc.dtc.code, rc.ecu_id
                ),
            ));
        }
    }

    // 2. Medium-confidence match: Power-supply fault in any ECU explains network U-codes.
    if let Some((idx, rc)) = root_causes
        .iter()
        .enumerate()
        .find(|(_, rc)| rc.category == FaultCategory::PowerSupply && !rc.ecu_id.eq_ignore_ascii_case(sym_ecu))
    {
        return Some((
            idx,
            CorrelationConfidence::Medium,
            format!(
                "Network fault {} in {} likely induced by power-supply fault {} in {}",
                sym_dtc.code, sym_ecu, rc.dtc.code, rc.ecu_id
            ),
        ));
    }

    // 3. Medium/Low fallback: Correlate a U-code against the highest-severity physical C/P/B fault
    // in a *different* ECU (common on PSA CAN 2004/2010 where BSI/ECM log generic U11xx/U12xx).
    let mut best_fallback: Option<(usize, FaultSeverity)> = None;
    for (idx, rc) in root_causes.iter().enumerate() {
        if rc.ecu_id.eq_ignore_ascii_case(sym_ecu) {
            continue;
        }
        if matches!(
            rc.category,
            FaultCategory::Chassis | FaultCategory::Powertrain | FaultCategory::Body
        ) {
            let replace = match best_fallback {
                None => true,
                Some((_, best_sev)) => rc.severity > best_sev,
            };
            if replace {
                best_fallback = Some((idx, rc.severity));
            }
        }
    }

    best_fallback.map(|(idx, _)| {
        let rc = &root_causes[idx];
        (
            idx,
            CorrelationConfidence::Low,
            format!(
                "Generic network fault {} in {} may be downstream of {} in {}",
                sym_dtc.code, sym_ecu, rc.dtc.code, rc.ecu_id
            ),
        )
    })
}

fn build_summary(
    total_dtcs: usize,
    ecus_with_faults: usize,
    root_cause_count: usize,
    cascaded_count: usize,
) -> String {
    if total_dtcs == 0 {
        return "No fault codes detected across scanned ECUs.".to_string();
    }
    if cascaded_count == 0 {
        return format!(
            "Found {total_dtcs} fault(s) across {ecus_with_faults} ECU(s): {root_cause_count} independent root cause(s), 0 cascaded network symptoms."
        );
    }
    format!(
        "Collapsed {total_dtcs} fault(s) across {ecus_with_faults} ECU(s) into {root_cause_count} root cause(s) and {cascaded_count} cascaded network symptom(s)."
    )
}

#[cfg(test)]
mod tests {
    use super::*;

    fn mk_dtc(code: &str, confirmed: bool, active: bool) -> DtcRecord {
        DtcRecord {
            code: code.to_string(),
            raw: vec![0, 0, 0],
            status: (if confirmed { 0x08 } else { 0 }) | (if active { 0x01 } else { 0 }),
            confirmed,
            pending: false,
            test_failed: active,
            mil_on: active,
        }
    }

    #[test]
    fn abs_wheel_sensor_correlates_downstream_u1213_cascade() {
        let input = vec![
            (
                "ABS_CAN2004".to_string(),
                vec![mk_dtc("C1335", true, true)],
            ),
            (
                "ECM_UDS".to_string(),
                vec![mk_dtc("U1213", true, false)],
            ),
            (
                "BSI".to_string(),
                vec![mk_dtc("U1113", true, false)],
            ),
            (
                "DAE".to_string(),
                vec![mk_dtc("U1213", false, true)],
            ),
        ];

        let report = correlate_ecu_dtcs(&input);
        assert_eq!(report.total_dtcs, 4);
        assert_eq!(report.ecus_with_faults, 4);
        assert_eq!(report.root_causes.len(), 1);
        assert_eq!(report.cascaded_symptoms.len(), 3);

        let rc = &report.root_causes[0];
        assert_eq!(rc.ecu_id, "ABS_CAN2004");
        assert_eq!(rc.dtc.code, "C1335");
        assert_eq!(rc.cascaded_count, 3);
        assert_eq!(rc.cascaded_ecus, vec!["BSI", "DAE", "ECM_UDS"]);
        assert!(report
            .cascaded_symptoms
            .iter()
            .all(|s| s.confidence == CorrelationConfidence::High));
    }

    #[test]
    fn engine_fault_correlates_u1208_and_u0100() {
        let input = vec![
            ("ECM_UDS".to_string(), vec![mk_dtc("P0118", true, true)]),
            ("TCM".to_string(), vec![mk_dtc("U1208", true, false)]),
            ("BSI".to_string(), vec![mk_dtc("U0100", true, false)]),
        ];

        let report = correlate_ecu_dtcs(&input);
        assert_eq!(report.root_causes.len(), 1);
        assert_eq!(report.root_causes[0].ecu_id, "ECM_UDS");
        assert_eq!(report.root_causes[0].cascaded_count, 2);
        assert_eq!(report.cascaded_symptoms.len(), 2);
    }

    #[test]
    fn standalone_u_code_without_physical_fault_remains_root_cause() {
        let input = vec![("BSI".to_string(), vec![mk_dtc("U1118", true, true)])];
        let report = correlate_ecu_dtcs(&input);
        assert_eq!(report.root_causes.len(), 1);
        assert_eq!(report.cascaded_symptoms.len(), 0);
        assert_eq!(report.root_causes[0].category, FaultCategory::Network);
    }

    #[test]
    fn empty_scan_produces_clean_summary() {
        let report = correlate_ecu_dtcs(&[]);
        assert_eq!(report.total_dtcs, 0);
        assert!(report.root_causes.is_empty());
        assert!(report.cascaded_symptoms.is_empty());
        assert!(report.summary.contains("No fault codes"));
    }
}
