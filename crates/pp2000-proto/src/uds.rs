use crate::error::{ProtoError, NRC_RESPONSE_PENDING};
use crate::kwp2000::format_sae_dtc;
use pp2000_hal::traits::{DiagnosticChannel, HalError};
use serde::{Deserialize, Serialize};
use std::time::Duration;
use tracing::{debug, trace};

/// Default P2 timeout for UDS requests.
pub const DEFAULT_TIMEOUT: Duration = Duration::from_secs(2);
/// Extended P2* timeout after receiving NRC 0x78 (ResponsePending).
pub const P2_STAR_TIMEOUT: Duration = Duration::from_secs(5);
/// Maximum number of consecutive NRC 0x78 retries before aborting.
pub const MAX_RESPONSE_PENDING_RETRIES: usize = 10;

/// Parsed Diagnostic Trouble Code (supports both 3-byte UDS and 2-byte KWP2000 DTCs).
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct DtcRecord {
    /// Standard SAE J2012 code (e.g. `"P0123"`, `"U1218"`, `"B1003"`, `"C1380"`, or `"P0123-1C"`).
    pub code: String,
    /// Raw DTC bytes (3 bytes for UDS, 2 bytes for KWP2000).
    pub raw: Vec<u8>,
    /// Raw ECU DTC status byte.
    pub status: u8,
    /// ISO 14229 bit 3 (`0x08`) — confirmed DTC.
    pub confirmed: bool,
    /// ISO 14229 bit 2 (`0x04`) — pending DTC.
    pub pending: bool,
    /// ISO 14229 bit 0 (`0x01`) — test failed (currently active).
    pub test_failed: bool,
    /// ISO 14229 bit 7 (`0x80`) — warning indicator / MIL requested.
    pub mil_on: bool,
}

impl DtcRecord {
    /// Construct a `DtcRecord` from a 3-byte UDS DTC and its ISO 14229 status byte.
    pub fn from_uds_bytes(b0: u8, b1: u8, b2: u8, status: u8) -> Self {
        Self {
            code: format_sae_dtc(b0, b1, Some(b2)),
            raw: vec![b0, b1, b2],
            status,
            test_failed: (status & 0x01) != 0,
            pending: (status & 0x04) != 0,
            confirmed: (status & 0x08) != 0,
            mil_on: (status & 0x80) != 0,
        }
    }

    /// Construct a `DtcRecord` from a 2-byte KWP2000 DTC and its status byte.
    pub fn from_kwp_bytes(b0: u8, b1: u8, status: u8) -> Self {
        // KWP2000 status bytes vary by ECU, but commonly bit 5/6/7 indicate active/stored/MIL;
        // we also mirror the standard bit semantics for consistent display.
        Self {
            code: format_sae_dtc(b0, b1, None),
            raw: vec![b0, b1],
            status,
            test_failed: (status & 0x01) != 0 || (status & 0x20) != 0,
            pending: (status & 0x04) != 0,
            confirmed: (status & 0x08) != 0 || (status & 0x40) != 0,
            mil_on: (status & 0x80) != 0,
        }
    }
}

/// Low-level UDS/KWP request-response helper with automatic retry on NRC `0x78` (ResponsePending).
///
/// When an ECU responds with `[0x7F, sid, 0x78]`, the tester waits for the follow-up response
/// by calling `ch.transceive(&[], P2_STAR_TIMEOUT)` up to `MAX_RESPONSE_PENDING_RETRIES` times.
pub(crate) async fn transceive_with_nrc78(
    ch: &mut dyn DiagnosticChannel,
    request: &[u8],
    timeout: Duration,
) -> Result<Vec<u8>, ProtoError> {
    if request.is_empty() {
        return Err(ProtoError::InvalidPayload("empty request".into()));
    }
    let sid = request[0];
    let expected_pos_sid = sid.wrapping_add(0x40);

    trace!(sid = format_args!("0x{sid:02X}"), len = request.len(), "sending diagnostic request");
    let mut resp = ch.transceive(request, timeout).await?;

    let mut retries = 0usize;
    loop {
        if resp.is_empty() {
            return Err(ProtoError::UnexpectedResponse(
                "empty response from ECU".into(),
            ));
        }

        if resp[0] == 0x7F {
            if resp.len() < 3 {
                return Err(ProtoError::UnexpectedResponse(format!(
                    "truncated negative response: {}",
                    hex::encode_upper(&resp)
                )));
            }
            let neg_sid = resp[1];
            let nrc = resp[2];
            if neg_sid == sid && nrc == NRC_RESPONSE_PENDING {
                retries += 1;
                if retries > MAX_RESPONSE_PENDING_RETRIES {
                    return Err(ProtoError::negative_response(neg_sid, nrc));
                }
                debug!(
                    sid = format_args!("0x{sid:02X}"),
                    attempt = retries,
                    "received NRC 0x78 ResponsePending; waiting for follow-up"
                );
                resp = ch.transceive(&[], P2_STAR_TIMEOUT).await?;
                continue;
            }
            return Err(ProtoError::negative_response(neg_sid, nrc));
        }

        if resp[0] != expected_pos_sid {
            return Err(ProtoError::UnexpectedResponse(format!(
                "expected positive SID 0x{expected_pos_sid:02X}, got 0x{:02X} ({})",
                resp[0],
                hex::encode_upper(&resp)
            )));
        }

        return Ok(resp);
    }
}

/// UDS `0x10` DiagnosticSessionControl (e.g. `0x01` Default, `0x02` Programming, `0x03` Extended).
pub async fn diagnostic_session_control(
    ch: &mut dyn DiagnosticChannel,
    session: u8,
) -> Result<Vec<u8>, ProtoError> {
    let resp = transceive_with_nrc78(ch, &[0x10, session], DEFAULT_TIMEOUT).await?;
    if resp.len() < 2 || resp[1] != session {
        return Err(ProtoError::UnexpectedResponse(format!(
            "unexpected 0x50 session response: {}",
            hex::encode_upper(&resp)
        )));
    }
    Ok(resp[2..].to_vec())
}

/// UDS `0x11` ECUReset (e.g. `0x01` HardReset, `0x02` KeyOffOnReset, `0x03` SoftReset).
pub async fn ecu_reset(
    ch: &mut dyn DiagnosticChannel,
    reset_type: u8,
) -> Result<Vec<u8>, ProtoError> {
    let resp = transceive_with_nrc78(ch, &[0x11, reset_type], DEFAULT_TIMEOUT).await?;
    if resp.len() < 2 || resp[1] != reset_type {
        return Err(ProtoError::UnexpectedResponse(format!(
            "unexpected 0x51 reset response: {}",
            hex::encode_upper(&resp)
        )));
    }
    Ok(resp[2..].to_vec())
}

/// UDS `0x14` ClearDiagnosticInformation (3-byte `group`, e.g. `0xFFFFFF` for all DTCs).
pub async fn clear_diagnostic_information(
    ch: &mut dyn DiagnosticChannel,
    group: u32,
) -> Result<(), ProtoError> {
    let req = [
        0x14,
        ((group >> 16) & 0xFF) as u8,
        ((group >> 8) & 0xFF) as u8,
        (group & 0xFF) as u8,
    ];
    let _resp = transceive_with_nrc78(ch, &req, DEFAULT_TIMEOUT).await?;
    Ok(())
}

/// Parse a UDS `0x59 0x02 <availability_mask> [b0 b1 b2 status]*` response payload.
pub fn parse_dtc_by_status_mask_response(resp: &[u8]) -> Result<Vec<DtcRecord>, ProtoError> {
    if resp.len() < 3 || resp[0] != 0x59 || resp[1] != 0x02 {
        return Err(ProtoError::UnexpectedResponse(format!(
            "invalid 0x59 0x02 DTC response: {}",
            hex::encode_upper(resp)
        )));
    }
    let dtc_bytes = &resp[3..];
    if dtc_bytes.len() % 4 != 0 {
        return Err(ProtoError::InvalidPayload(format!(
            "UDS DTC payload length {} is not a multiple of 4",
            dtc_bytes.len()
        )));
    }
    let mut records = Vec::with_capacity(dtc_bytes.len() / 4);
    for chunk in dtc_bytes.chunks_exact(4) {
        records.push(DtcRecord::from_uds_bytes(chunk[0], chunk[1], chunk[2], chunk[3]));
    }
    Ok(records)
}

/// UDS `0x19 0x02` ReadDTCInformation — reportDTCByStatusMask.
pub async fn read_dtc_by_status_mask(
    ch: &mut dyn DiagnosticChannel,
    mask: u8,
) -> Result<Vec<DtcRecord>, ProtoError> {
    let resp = transceive_with_nrc78(ch, &[0x19, 0x02, mask], DEFAULT_TIMEOUT).await?;
    parse_dtc_by_status_mask_response(&resp)
}

/// UDS `0x22` ReadDataByIdentifier. Returns the raw data bytes following `0x62 <hi> <lo>`.
pub async fn read_data_by_id(
    ch: &mut dyn DiagnosticChannel,
    did: u16,
) -> Result<Vec<u8>, ProtoError> {
    let hi = (did >> 8) as u8;
    let lo = (did & 0xFF) as u8;
    let resp = transceive_with_nrc78(ch, &[0x22, hi, lo], DEFAULT_TIMEOUT).await?;
    if resp.len() < 3 || resp[1] != hi || resp[2] != lo {
        return Err(ProtoError::UnexpectedResponse(format!(
            "unexpected 0x62 DID response for 0x{did:04X}: {}",
            hex::encode_upper(&resp)
        )));
    }
    Ok(resp[3..].to_vec())
}

/// UDS `0x22 0xF190` Read Vehicle Identification Number (VIN).
pub async fn read_vin(ch: &mut dyn DiagnosticChannel) -> Result<String, ProtoError> {
    let data = read_data_by_id(ch, 0xF190).await?;
    let vin = String::from_utf8_lossy(&data)
        .trim_matches(|c: char| c == '\0' || c.is_whitespace())
        .to_string();
    if vin.is_empty() {
        return Err(ProtoError::InvalidPayload("ECU returned empty VIN".into()));
    }
    Ok(vin)
}

/// UDS `0x3E` TesterPresent.
///
/// When `suppress_response` is `true`, sends `[0x3E, 0x80]` and treats a timeout as success.
pub async fn tester_present(
    ch: &mut dyn DiagnosticChannel,
    suppress_response: bool,
) -> Result<(), ProtoError> {
    if suppress_response {
        match ch.transceive(&[0x3E, 0x80], Duration::from_millis(250)).await {
            Ok(_) | Err(HalError::Timeout(_)) => Ok(()),
            Err(e) => Err(ProtoError::Hal(e)),
        }
    } else {
        let _resp = transceive_with_nrc78(ch, &[0x3E, 0x00], DEFAULT_TIMEOUT).await?;
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use async_trait::async_trait;
    use pp2000_hal::traits::{AdapterCapabilities, BusConfig};
    use std::collections::VecDeque;

    struct MockChannel {
        caps: AdapterCapabilities,
        responses: VecDeque<Result<Vec<u8>, HalError>>,
        sent: Vec<Vec<u8>>,
    }

    impl MockChannel {
        fn new(responses: Vec<Result<Vec<u8>, HalError>>) -> Self {
            Self {
                caps: AdapterCapabilities::default(),
                responses: responses.into(),
                sent: Vec::new(),
            }
        }
    }

    #[async_trait]
    impl DiagnosticChannel for MockChannel {
        fn capabilities(&self) -> &AdapterCapabilities {
            &self.caps
        }
        async fn open_bus(&mut self, _cfg: BusConfig) -> Result<(), HalError> {
            Ok(())
        }
        async fn transceive(
            &mut self,
            request: &[u8],
            _timeout: Duration,
        ) -> Result<Vec<u8>, HalError> {
            self.sent.push(request.to_vec());
            self.responses
                .pop_front()
                .unwrap_or_else(|| Err(HalError::Timeout(Duration::from_millis(100))))
        }
        async fn read_battery_voltage(&mut self) -> Result<Option<f32>, HalError> {
            Ok(Some(12.6))
        }
        async fn close_bus(&mut self) -> Result<(), HalError> {
            Ok(())
        }
    }

    #[test]
    fn parse_uds_dtcs_all_systems_and_flags() {
        // P0123 (0x01, 0x23, 0x00), U1218 (0xD2, 0x18, 0x00), B1003 (0x90, 0x03, 0x1C), C1380 (0x53, 0x80, 0x00)
        let resp = vec![
            0x59, 0x02, 0xFF, // header
            0x01, 0x23, 0x00, 0x89, // P0123: test_failed + confirmed + mil_on
            0xD2, 0x18, 0x00, 0x04, // U1218: pending
            0x90, 0x03, 0x1C, 0x08, // B1003-1C: confirmed
            0x53, 0x80, 0x00, 0x01, // C1380: test_failed
        ];
        let dtcs = parse_dtc_by_status_mask_response(&resp).unwrap();
        assert_eq!(dtcs.len(), 4);

        assert_eq!(dtcs[0].code, "P0123");
        assert!(dtcs[0].test_failed && dtcs[0].confirmed && dtcs[0].mil_on && !dtcs[0].pending);

        assert_eq!(dtcs[1].code, "U1218");
        assert!(dtcs[1].pending && !dtcs[1].confirmed);

        assert_eq!(dtcs[2].code, "B1003-1C");
        assert!(dtcs[2].confirmed);

        assert_eq!(dtcs[3].code, "C1380");
        assert!(dtcs[3].test_failed);
    }

    #[tokio::test]
    async fn nrc78_response_pending_retries_automatically() {
        let mut ch = MockChannel::new(vec![
            Ok(vec![0x7F, 0x22, 0x78]),
            Ok(vec![0x7F, 0x22, 0x78]),
            Ok([&[0x62, 0xF1, 0x90][..], b"VF3LCYHZPJS123456"].concat()),
        ]);

        let vin = read_vin(&mut ch).await.unwrap();
        assert_eq!(vin, "VF3LCYHZPJS123456");
        assert_eq!(ch.sent.len(), 3);
        assert_eq!(ch.sent[0], vec![0x22, 0xF1, 0x90]);
        assert!(ch.sent[1].is_empty());
        assert!(ch.sent[2].is_empty());
    }

    #[tokio::test]
    async fn uds_session_reset_clear_and_tester_present() {
        let mut ch = MockChannel::new(vec![
            Ok(vec![0x50, 0x03, 0x00, 0x32, 0x01, 0xF4]),
            Ok(vec![0x51, 0x01]),
            Ok(vec![0x54]),
            Ok(vec![0x7E, 0x00]),
            Err(HalError::Timeout(Duration::from_millis(250))),
        ]);

        let timing = diagnostic_session_control(&mut ch, 0x03).await.unwrap();
        assert_eq!(timing, vec![0x00, 0x32, 0x01, 0xF4]);

        ecu_reset(&mut ch, 0x01).await.unwrap();
        clear_diagnostic_information(&mut ch, 0xFFFFFF).await.unwrap();
        tester_present(&mut ch, false).await.unwrap();
        tester_present(&mut ch, true).await.unwrap();

        assert_eq!(ch.sent[2], vec![0x14, 0xFF, 0xFF, 0xFF]);
        assert_eq!(ch.sent[4], vec![0x3E, 0x80]);
    }
}
