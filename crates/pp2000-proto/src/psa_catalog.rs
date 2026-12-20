use crate::error::NRC_SERVICE_NOT_SUPPORTED;
use crate::kwp2000;
use crate::uds::{self, DtcRecord};
use pp2000_hal::traits::{BusConfig, CanPinPair, DiagnosticChannel, HalError, KLineInit};
use serde::{Deserialize, Serialize};
use tracing::{debug, warn};

/// Diagnostic application protocol spoken by a PSA ECU.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub enum EcuProtocol {
    /// ISO 14229 UDS over ISO 15765-2 CAN (PSA CAN 2010 / EMP2 / CMP).
    Uds,
    /// PSA KWP2000 over ISO 15765-2 CAN (PSA CAN 2004, typically unpadded variable DLC).
    Kwp2000Can,
    /// ISO 14230 KWP2000 over K-Line (pre-2005 / VAN-CAN PSA vehicles).
    Kwp2000KLine,
}

/// Addressing and bus metadata for a Peugeot/Citroën ECU.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct PsaEcuTarget {
    pub id: String,
    pub name: String,
    pub family: String,
    pub protocol: EcuProtocol,
    pub tx_id: u32,
    pub rx_id: u32,
    pub pins: CanPinPair,
    pub baud: u32,
    pub pad_frames: bool,
}

impl PsaEcuTarget {
    /// Convert this target into a `BusConfig` (`CanIsoTp` for CAN ECUs, `KLineKwp` for K-Line ECUs).
    pub fn bus_config(&self) -> BusConfig {
        match self.protocol {
            EcuProtocol::Kwp2000KLine => {
                let (pin, l_pin) = match self.pins {
                    CanPinPair::Custom(k, 0) => (k, None),
                    CanPinPair::Custom(k, l) => (k, Some(l)),
                    _ => (7, Some(15)),
                };
                let target_addr = (self.tx_id & 0xFF) as u8;
                let init = if self.pad_frames {
                    KLineInit::FastInit
                } else {
                    KLineInit::Slow5Baud {
                        address: target_addr,
                    }
                };
                BusConfig::KLineKwp {
                    pin,
                    l_pin,
                    init,
                    baud: self.baud,
                    target_addr,
                    source_addr: 0xF1,
                }
            }
            EcuProtocol::Uds | EcuProtocol::Kwp2000Can => BusConfig::CanIsoTp {
                baud: self.baud,
                pins: self.pins,
                tx_id: self.tx_id,
                rx_id: self.rx_id,
                extended_id: false,
                pad_frames: self.pad_frames,
            },
        }
    }
}

/// Built-in catalog of multiplexed K-Line PSA ECUs (Peugeot 206 MUX, 307 VAN, 406, Partner, etc.).
pub fn psa_kline_catalog() -> Vec<PsaEcuTarget> {
    vec![
        PsaEcuTarget {
            id: "ECM_KLINE".into(),
            name: "Engine ECU (K-Line Pin 7 · 5-Baud KWP2000)".into(),
            family: "Powertrain".into(),
            protocol: EcuProtocol::Kwp2000KLine,
            tx_id: 0x10,
            rx_id: 0xF1,
            pins: CanPinPair::Custom(7, 15),
            baud: 10_400,
            pad_frames: false, // Slow5Baud
        },
        PsaEcuTarget {
            id: "BSI_KLINE".into(),
            name: "BSI Multiplexed (K-Line Pin 11 · Fast Init)".into(),
            family: "Body / Gateway".into(),
            protocol: EcuProtocol::Kwp2000KLine,
            tx_id: 0xD0,
            rx_id: 0xF1,
            pins: CanPinPair::Custom(11, 0),
            baud: 10_400,
            pad_frames: true, // FastInit (25ms/25ms)
        },
        PsaEcuTarget {
            id: "ABS_KLINE".into(),
            name: "ABS / ESP (K-Line Pin 12 · Fast Init)".into(),
            family: "Chassis".into(),
            protocol: EcuProtocol::Kwp2000KLine,
            tx_id: 0x20,
            rx_id: 0xF1,
            pins: CanPinPair::Custom(12, 0),
            baud: 10_400,
            pad_frames: true, // FastInit (25ms/25ms)
        },
        PsaEcuTarget {
            id: "AIRBAG_KLINE".into(),
            name: "Airbag / Pretensioners (K-Line Pin 13)".into(),
            family: "Safety".into(),
            protocol: EcuProtocol::Kwp2000KLine,
            tx_id: 0x58,
            rx_id: 0xF1,
            pins: CanPinPair::Custom(13, 0),
            baud: 10_400,
            pad_frames: false,
        },
        PsaEcuTarget {
            id: "BVA_KLINE".into(),
            name: "Automatic Gearbox AL4 (K-Line Pin 3)".into(),
            family: "Powertrain".into(),
            protocol: EcuProtocol::Kwp2000KLine,
            tx_id: 0x18,
            rx_id: 0xF1,
            pins: CanPinPair::Custom(3, 0),
            baud: 10_400,
            pad_frames: false,
        },
    ]
}

/// Built-in catalog of well-known Peugeot/Citroën CAN 2004 (KWP2000-on-CAN) & CAN 2010 (UDS) ECUs.
pub fn psa_can_catalog() -> Vec<PsaEcuTarget> {
    vec![
        PsaEcuTarget {
            id: "BSI".into(),
            name: "Built-in Systems Interface (BSI)".into(),
            family: "Body / Gateway".into(),
            protocol: EcuProtocol::Kwp2000Can,
            tx_id: 0x752,
            rx_id: 0x652,
            pins: CanPinPair::Pins6And14,
            baud: 500_000,
            pad_frames: false,
        },
        PsaEcuTarget {
            id: "ECM_UDS".into(),
            name: "Engine ECU (UDS / CAN 2010)".into(),
            family: "Powertrain".into(),
            protocol: EcuProtocol::Uds,
            tx_id: 0x7E0,
            rx_id: 0x7E8,
            pins: CanPinPair::Pins6And14,
            baud: 500_000,
            pad_frames: true,
        },
        PsaEcuTarget {
            id: "ECM_KWP".into(),
            name: "Engine ECU (PSA KWP2000 / CAN 2004)".into(),
            family: "Powertrain".into(),
            protocol: EcuProtocol::Kwp2000Can,
            tx_id: 0x6A8,
            rx_id: 0x688,
            pins: CanPinPair::Pins6And14,
            baud: 500_000,
            pad_frames: false,
        },
        PsaEcuTarget {
            id: "TCM".into(),
            name: "Automatic Gearbox / EGS".into(),
            family: "Powertrain".into(),
            protocol: EcuProtocol::Uds,
            tx_id: 0x7E1,
            rx_id: 0x7E9,
            pins: CanPinPair::Pins6And14,
            baud: 500_000,
            pad_frames: true,
        },
        PsaEcuTarget {
            id: "ABS_CAN2004".into(),
            name: "ABS / ESP (CAN 2004)".into(),
            family: "Chassis".into(),
            protocol: EcuProtocol::Kwp2000Can,
            tx_id: 0x760,
            rx_id: 0x660,
            pins: CanPinPair::Pins6And14,
            baud: 500_000,
            pad_frames: false,
        },
        PsaEcuTarget {
            id: "ABS_CAN2010".into(),
            name: "ABS / ESP (CAN 2010)".into(),
            family: "Chassis".into(),
            protocol: EcuProtocol::Uds,
            tx_id: 0x76D,
            rx_id: 0x66D,
            pins: CanPinPair::Pins6And14,
            baud: 500_000,
            pad_frames: true,
        },
        PsaEcuTarget {
            id: "AIRBAG".into(),
            name: "Airbag / Pretensioners (RBG)".into(),
            family: "Safety".into(),
            protocol: EcuProtocol::Kwp2000Can,
            tx_id: 0x772,
            rx_id: 0x672,
            pins: CanPinPair::Pins6And14,
            baud: 500_000,
            pad_frames: false,
        },
        PsaEcuTarget {
            id: "DAE".into(),
            name: "Electric Power Steering (DAE / GEP)".into(),
            family: "Chassis".into(),
            protocol: EcuProtocol::Kwp2000Can,
            tx_id: 0x762,
            rx_id: 0x662,
            pins: CanPinPair::Pins6And14,
            baud: 500_000,
            pad_frames: false,
        },
        PsaEcuTarget {
            id: "COMBINE".into(),
            name: "Instrument Cluster (Combiné)".into(),
            family: "Cabin / Comfort".into(),
            protocol: EcuProtocol::Kwp2000Can,
            tx_id: 0x75F,
            rx_id: 0x65F,
            pins: CanPinPair::Pins3And8,
            baud: 125_000,
            pad_frames: false,
        },
        PsaEcuTarget {
            id: "CLIM".into(),
            name: "Climate Control / AC (CLIM)".into(),
            family: "Cabin / Comfort".into(),
            protocol: EcuProtocol::Kwp2000Can,
            tx_id: 0x766,
            rx_id: 0x666,
            pins: CanPinPair::Pins3And8,
            baud: 125_000,
            pad_frames: false,
        },
        PsaEcuTarget {
            id: "RADIO".into(),
            name: "Radio / Telematics (RD4 / RTx / SMEG / NAC)".into(),
            family: "Infotainment".into(),
            protocol: EcuProtocol::Kwp2000Can,
            tx_id: 0x764,
            rx_id: 0x664,
            pins: CanPinPair::Pins3And8,
            baud: 125_000,
            pad_frames: false,
        },
        PsaEcuTarget {
            id: "AAS".into(),
            name: "Parking Aid (AAS)".into(),
            family: "Driver Assistance".into(),
            protocol: EcuProtocol::Kwp2000Can,
            tx_id: 0x769,
            rx_id: 0x669,
            pins: CanPinPair::Pins3And8,
            baud: 125_000,
            pad_frames: false,
        },
        PsaEcuTarget {
            id: "BSR".into(),
            name: "Trailer Relay Unit (BSR)".into(),
            family: "Body / Accessories".into(),
            protocol: EcuProtocol::Kwp2000Can,
            tx_id: 0x75A,
            rx_id: 0x65A,
            pins: CanPinPair::Pins3And8,
            baud: 125_000,
            pad_frames: false,
        },
    ]
}

/// Outcome of probing a single ECU during a DiagBox/PP2000 Global Test.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct GlobalTestResult {
    pub target: PsaEcuTarget,
    pub responded: bool,
    pub detected_protocol: Option<EcuProtocol>,
    pub identification: Option<Vec<u8>>,
    pub dtc_count: Option<usize>,
    pub dtcs: Vec<DtcRecord>,
    pub error: Option<String>,
}

/// Probe a list of PSA ECUs (Global Test): open bus per target, read identification
/// (`0x22 F180` for UDS, `0x21 80` for KWP2000, with cross-protocol fallback on NRC `0x11`),
/// and read active/stored DTCs.
pub async fn run_global_test(
    ch: &mut dyn DiagnosticChannel,
    targets: &[PsaEcuTarget],
) -> Vec<GlobalTestResult> {
    let mut results = Vec::with_capacity(targets.len());

    for target in targets {
        debug!(ecu = %target.id, tx = format_args!("0x{:03X}", target.tx_id), "probing ECU");
        if let Err(err) = ch.open_bus(target.bus_config()).await {
            warn!(ecu = %target.id, error = %err, "failed to open bus for ECU");
            results.push(GlobalTestResult {
                target: target.clone(),
                responded: false,
                detected_protocol: None,
                identification: None,
                dtc_count: None,
                dtcs: Vec::new(),
                error: Some(err.to_string()),
            });
            continue;
        }

        let probe_res = probe_single_ecu(ch, target).await;
        let _ = ch.close_bus().await;
        results.push(probe_res);
    }

    results
}

async fn probe_single_ecu(
    ch: &mut dyn DiagnosticChannel,
    target: &PsaEcuTarget,
) -> GlobalTestResult {
    let (detected_proto, ident, err_msg) = match target.protocol {
        EcuProtocol::Uds => match uds::read_data_by_id(ch, 0xF180).await {
            Ok(data) => (Some(EcuProtocol::Uds), Some(data), None),
            Err(err) if err.is_nrc(NRC_SERVICE_NOT_SUPPORTED) => {
                match kwp2000::read_ecu_identification(ch, 0x80).await {
                    Ok(data) => (Some(EcuProtocol::Kwp2000Can), Some(data), None),
                    Err(e2) => (None, None, Some(e2.to_string())),
                }
            }
            Err(crate::error::ProtoError::NegativeResponse { .. }) => {
                // ECU answered with a negative response (e.g. DID 0xF180 not supported, NRC 0x31),
                // so it is present and speaks UDS.
                (Some(EcuProtocol::Uds), None, None)
            }
            Err(crate::error::ProtoError::Hal(HalError::Timeout(_))) => (None, None, None),
            Err(err) => (None, None, Some(err.to_string())),
        },
        EcuProtocol::Kwp2000Can | EcuProtocol::Kwp2000KLine => {
            match kwp2000::read_ecu_identification(ch, 0x80).await {
                Ok(data) => (Some(target.protocol), Some(data), None),
                Err(err) if err.is_nrc(NRC_SERVICE_NOT_SUPPORTED) => {
                    match uds::read_data_by_id(ch, 0xF180).await {
                        Ok(data) => (Some(EcuProtocol::Uds), Some(data), None),
                        Err(e2) => (None, None, Some(e2.to_string())),
                    }
                }
                Err(crate::error::ProtoError::NegativeResponse { .. }) => {
                    (Some(target.protocol), None, None)
                }
                Err(crate::error::ProtoError::Hal(HalError::Timeout(_))) => (None, None, None),
                Err(err) => (None, None, Some(err.to_string())),
            }
        }
    };

    let Some(proto) = detected_proto else {
        return GlobalTestResult {
            target: target.clone(),
            responded: false,
            detected_protocol: None,
            identification: None,
            dtc_count: None,
            dtcs: Vec::new(),
            error: err_msg,
        };
    };

    let dtc_res = match proto {
        EcuProtocol::Uds => uds::read_dtc_by_status_mask(ch, 0xFF).await,
        EcuProtocol::Kwp2000Can | EcuProtocol::Kwp2000KLine => {
            kwp2000::read_dtc_by_status(ch, 0xFF00).await
        }
    };

    match dtc_res {
        Ok(dtcs) => GlobalTestResult {
            target: target.clone(),
            responded: true,
            detected_protocol: Some(proto),
            identification: ident,
            dtc_count: Some(dtcs.len()),
            dtcs,
            error: None,
        },
        Err(err) => GlobalTestResult {
            target: target.clone(),
            responded: true,
            detected_protocol: Some(proto),
            identification: ident,
            dtc_count: None,
            dtcs: Vec::new(),
            error: Some(err.to_string()),
        },
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use async_trait::async_trait;
    use pp2000_hal::traits::AdapterCapabilities;
    use std::time::Duration;

    struct GlobalTestMockChannel {
        caps: AdapterCapabilities,
        current_tx_id: Option<u32>,
    }

    impl GlobalTestMockChannel {
        fn new() -> Self {
            Self {
                caps: AdapterCapabilities::default(),
                current_tx_id: None,
            }
        }
    }

    #[async_trait]
    impl DiagnosticChannel for GlobalTestMockChannel {
        fn capabilities(&self) -> &AdapterCapabilities {
            &self.caps
        }

        async fn open_bus(&mut self, cfg: BusConfig) -> Result<(), HalError> {
            match cfg {
                BusConfig::CanIsoTp { tx_id, .. } => {
                    self.current_tx_id = Some(tx_id);
                    Ok(())
                }
                _ => Err(HalError::Unsupported("not CAN".into())),
            }
        }

        async fn transceive(
            &mut self,
            request: &[u8],
            timeout: Duration,
        ) -> Result<Vec<u8>, HalError> {
            match (self.current_tx_id, request) {
                // BSI (0x752): KWP2000 with 1 stored DTC (U1218)
                (Some(0x752), [0x21, 0x80]) => Ok(vec![0x61, 0x80, 0x96, 0x64, 0x05, 0x87]),
                (Some(0x752), [0x17, 0xFF, 0x00]) => Ok(vec![0x57, 0x01, 0xD2, 0x18, 0x40]),
                // Engine UDS (0x7E0): UDS with 2 DTCs (P0123, C1380)
                (Some(0x7E0), [0x22, 0xF1, 0x80]) => Ok(vec![0x62, 0xF1, 0x80, b'E', b'C', b'M']),
                (Some(0x7E0), [0x19, 0x02, 0xFF]) => Ok(vec![
                    0x59, 0x02, 0xFF, 0x01, 0x23, 0x00, 0x08, 0x53, 0x80, 0x00, 0x09,
                ]),
                // All other ECUs absent (timeout)
                _ => Err(HalError::Timeout(timeout)),
            }
        }

        async fn read_battery_voltage(&mut self) -> Result<Option<f32>, HalError> {
            Ok(Some(12.5))
        }

        async fn close_bus(&mut self) -> Result<(), HalError> {
            self.current_tx_id = None;
            Ok(())
        }
    }

    #[test]
    fn catalog_contains_expected_psa_ecus() {
        let cat = psa_can_catalog();
        assert!(cat.len() >= 13);
        assert!(cat.iter().any(|e| e.tx_id == 0x752 && e.rx_id == 0x652));
        assert!(cat.iter().any(|e| e.tx_id == 0x7E0 && e.rx_id == 0x7E8));
        assert!(cat.iter().any(|e| e.tx_id == 0x6A8 && e.rx_id == 0x688));
        assert!(cat.iter().any(|e| e.tx_id == 0x75A && e.rx_id == 0x65A));
    }

    #[tokio::test]
    async fn run_global_test_detects_present_ecus_and_counts_dtcs() {
        let mut ch = GlobalTestMockChannel::new();
        let targets = psa_can_catalog();
        let results = run_global_test(&mut ch, &targets).await;

        assert_eq!(results.len(), targets.len());

        let bsi = results.iter().find(|r| r.target.id == "BSI").unwrap();
        assert!(bsi.responded);
        assert_eq!(bsi.detected_protocol, Some(EcuProtocol::Kwp2000Can));
        assert_eq!(bsi.identification.as_deref(), Some(&[0x96, 0x64, 0x05, 0x87][..]));
        assert_eq!(bsi.dtc_count, Some(1));
        assert_eq!(bsi.dtcs[0].code, "U1218");

        let ecm = results.iter().find(|r| r.target.id == "ECM_UDS").unwrap();
        assert!(ecm.responded);
        assert_eq!(ecm.detected_protocol, Some(EcuProtocol::Uds));
        assert_eq!(ecm.identification.as_deref(), Some(&b"ECM"[..]));
        assert_eq!(ecm.dtc_count, Some(2));
        assert_eq!(ecm.dtcs[0].code, "P0123");
        assert_eq!(ecm.dtcs[1].code, "C1380");

        let airbag = results.iter().find(|r| r.target.id == "AIRBAG").unwrap();
        assert!(!airbag.responded);
        assert_eq!(airbag.dtc_count, None);
    }
}
