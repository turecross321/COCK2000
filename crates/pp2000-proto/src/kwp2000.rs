use crate::error::{ProtoError, NRC_SERVICE_NOT_SUPPORTED};
use crate::uds::{transceive_with_nrc78, DEFAULT_TIMEOUT};
use pp2000_hal::traits::DiagnosticChannel;

pub use crate::uds::DtcRecord;

/// Format a 2-byte KWP2000 or 3-byte UDS DTC into a standard SAE J2012 string.
///
/// - `b0` bits 7..6 select the system letter: `00`=`P`, `01`=`C`, `10`=`B`, `11`=`U`.
/// - `b0` bits 5..4 and 3..0 + `b1` form the 4 hex digits (e.g. `P0123`, `U1218`, `B1003`, `C1380`).
/// - If `b2` (UDS Failure Type Byte) is `Some(ftb)` and `ftb != 0x00`, appends `"-XX"`.
pub fn format_sae_dtc(b0: u8, b1: u8, b2: Option<u8>) -> String {
    let prefix = match (b0 >> 6) & 0x03 {
        0 => 'P',
        1 => 'C',
        2 => 'B',
        _ => 'U',
    };
    let d1 = (b0 >> 4) & 0x03;
    let d2 = b0 & 0x0F;
    match b2 {
        Some(ftb) if ftb != 0x00 => format!("{prefix}{d1:01X}{d2:01X}{b1:02X}-{ftb:02X}"),
        _ => format!("{prefix}{d1:01X}{d2:01X}{b1:02X}"),
    }
}

/// KWP2000 `0x10` StartDiagnosticSession (e.g. `0xC0` PSA diagnostic session, `0x81` default).
pub async fn start_diagnostic_session(
    ch: &mut dyn DiagnosticChannel,
    session: u8,
) -> Result<Vec<u8>, ProtoError> {
    let resp = transceive_with_nrc78(ch, &[0x10, session], DEFAULT_TIMEOUT).await?;
    if resp.len() < 2 {
        return Ok(Vec::new());
    }
    Ok(resp[2..].to_vec())
}

/// KWP2000 `0x21 <lid>` ReadDataByLocalIdentifier (e.g. `0x21 0x80` ECU ID, `0x21 0x81` VIN).
pub async fn read_data_by_local_id(
    ch: &mut dyn DiagnosticChannel,
    lid: u8,
) -> Result<Vec<u8>, ProtoError> {
    let resp = transceive_with_nrc78(ch, &[0x21, lid], DEFAULT_TIMEOUT).await?;
    if resp.len() < 2 || resp[1] != lid {
        return Err(ProtoError::UnexpectedResponse(format!(
            "unexpected 0x61 LID response for 0x{lid:02X}: {}",
            hex::encode_upper(&resp)
        )));
    }
    Ok(resp[2..].to_vec())
}

/// PSA KWP2000 ReadEcuIdentification.
///
/// Tries PSA-standard `0x21 <option>` first (e.g. `0x21 0x80`), and falls back to ISO 14230
/// `0x1A <option>` if the ECU responds with NRC `0x11` (Service Not Supported).
pub async fn read_ecu_identification(
    ch: &mut dyn DiagnosticChannel,
    option: u8,
) -> Result<Vec<u8>, ProtoError> {
    match read_data_by_local_id(ch, option).await {
        Ok(data) => Ok(data),
        Err(err) if err.is_nrc(NRC_SERVICE_NOT_SUPPORTED) => {
            let resp = transceive_with_nrc78(ch, &[0x1A, option], DEFAULT_TIMEOUT).await?;
            if resp.len() < 2 || resp[1] != option {
                return Err(ProtoError::UnexpectedResponse(format!(
                    "unexpected 0x5A ECU ID response for 0x{option:02X}: {}",
                    hex::encode_upper(&resp)
                )));
            }
            Ok(resp[2..].to_vec())
        }
        Err(err) => Err(err),
    }
}

/// Parse a KWP2000 `0x57` (ReadStatusOfDTCs) or `0x58` (ReadDTCsByStatus) response.
///
/// Format: `[0x57 | 0x58, count, (b0, b1, status) * count]`.
pub fn parse_kwp_dtc_response(resp: &[u8]) -> Result<Vec<DtcRecord>, ProtoError> {
    if resp.len() < 2 || (resp[0] != 0x57 && resp[0] != 0x58) {
        return Err(ProtoError::UnexpectedResponse(format!(
            "invalid KWP2000 DTC response: {}",
            hex::encode_upper(resp)
        )));
    }

    let count = resp[1] as usize;
    let body = &resp[2..];
    if body.len() < count * 3 {
        return Err(ProtoError::InvalidPayload(format!(
            "KWP2000 DTC response declared {count} DTCs ({} bytes), but only {} bytes present",
            count * 3,
            body.len()
        )));
    }

    let mut records = Vec::with_capacity(count);
    for i in 0..count {
        let base = i * 3;
        records.push(DtcRecord::from_kwp_bytes(
            body[base],
            body[base + 1],
            body[base + 2],
        ));
    }
    Ok(records)
}

/// KWP2000 Read DTCs (`0x17 <group_hi> <group_lo>`, falling back to `0x18 0x00 <group_hi> <group_lo>`
/// if the ECU returns NRC `0x11`).
pub async fn read_dtc_by_status(
    ch: &mut dyn DiagnosticChannel,
    group: u16,
) -> Result<Vec<DtcRecord>, ProtoError> {
    let hi = (group >> 8) as u8;
    let lo = (group & 0xFF) as u8;

    match transceive_with_nrc78(ch, &[0x17, hi, lo], DEFAULT_TIMEOUT).await {
        Ok(resp) => parse_kwp_dtc_response(&resp),
        Err(err) if err.is_nrc(NRC_SERVICE_NOT_SUPPORTED) => {
            let resp = transceive_with_nrc78(ch, &[0x18, 0x00, hi, lo], DEFAULT_TIMEOUT).await?;
            parse_kwp_dtc_response(&resp)
        }
        Err(err) => Err(err),
    }
}

/// KWP2000 `0x14 <group_hi> <group_lo>` ClearDiagnosticInformation (e.g. `0xFF00`).
pub async fn clear_dtc(ch: &mut dyn DiagnosticChannel, group: u16) -> Result<(), ProtoError> {
    let hi = (group >> 8) as u8;
    let lo = (group & 0xFF) as u8;
    let _resp = transceive_with_nrc78(ch, &[0x14, hi, lo], DEFAULT_TIMEOUT).await?;
    Ok(())
}

/// KWP2000 `0x3E` TesterPresent.
pub async fn tester_present(ch: &mut dyn DiagnosticChannel) -> Result<(), ProtoError> {
    let _resp = transceive_with_nrc78(ch, &[0x3E], DEFAULT_TIMEOUT).await?;
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;
    use async_trait::async_trait;
    use pp2000_hal::traits::{AdapterCapabilities, BusConfig, HalError};
    use std::collections::VecDeque;
    use std::time::Duration;

    struct MockKwpChannel {
        caps: AdapterCapabilities,
        responses: VecDeque<Vec<u8>>,
        sent: Vec<Vec<u8>>,
    }

    impl MockKwpChannel {
        fn new(responses: Vec<Vec<u8>>) -> Self {
            Self {
                caps: AdapterCapabilities::default(),
                responses: responses.into(),
                sent: Vec::new(),
            }
        }
    }

    #[async_trait]
    impl DiagnosticChannel for MockKwpChannel {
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
                .ok_or_else(|| HalError::Timeout(Duration::from_millis(100)))
        }
        async fn read_battery_voltage(&mut self) -> Result<Option<f32>, HalError> {
            Ok(Some(12.4))
        }
        async fn close_bus(&mut self) -> Result<(), HalError> {
            Ok(())
        }
    }

    #[test]
    fn format_sae_dtc_handles_2_byte_and_3_byte() {
        assert_eq!(format_sae_dtc(0x01, 0x23, None), "P0123");
        assert_eq!(format_sae_dtc(0x01, 0x23, Some(0x00)), "P0123");
        assert_eq!(format_sae_dtc(0x01, 0x23, Some(0x1C)), "P0123-1C");
        assert_eq!(format_sae_dtc(0x53, 0x80, None), "C1380");
        assert_eq!(format_sae_dtc(0x90, 0x03, None), "B1003");
        assert_eq!(format_sae_dtc(0xD2, 0x18, None), "U1218");
    }

    #[test]
    fn parse_kwp_dtc_frames_57_and_58() {
        let resp_57 = vec![0x57, 0x02, 0x01, 0x23, 0x60, 0xD2, 0x18, 0x40];
        let dtcs = parse_kwp_dtc_response(&resp_57).unwrap();
        assert_eq!(dtcs.len(), 2);
        assert_eq!(dtcs[0].code, "P0123");
        assert!(dtcs[0].test_failed && dtcs[0].confirmed);
        assert_eq!(dtcs[1].code, "U1218");
        assert!(dtcs[1].confirmed);

        let resp_58_empty = vec![0x58, 0x00];
        assert!(parse_kwp_dtc_response(&resp_58_empty).unwrap().is_empty());
    }

    #[tokio::test]
    async fn kwp2000_identification_and_dtc_fallback() {
        let mut ch = MockKwpChannel::new(vec![
            vec![0x50, 0xC0],
            // 0x21 0x80 unsupported -> falls back to 0x1A 0x80
            vec![0x7F, 0x21, 0x11],
            vec![0x5A, 0x80, 0x96, 0x55, 0x44, 0x33],
            // 0x17 unsupported -> falls back to 0x18 0x00
            vec![0x7F, 0x17, 0x11],
            vec![0x58, 0x01, 0x90, 0x03, 0x40],
            vec![0x54, 0xFF, 0x00],
            vec![0x7E],
        ]);

        start_diagnostic_session(&mut ch, 0xC0).await.unwrap();
        let id = read_ecu_identification(&mut ch, 0x80).await.unwrap();
        assert_eq!(id, vec![0x96, 0x55, 0x44, 0x33]);

        let dtcs = read_dtc_by_status(&mut ch, 0xFF00).await.unwrap();
        assert_eq!(dtcs.len(), 1);
        assert_eq!(dtcs[0].code, "B1003");

        clear_dtc(&mut ch, 0xFF00).await.unwrap();
        tester_present(&mut ch).await.unwrap();

        assert_eq!(ch.sent[1], vec![0x21, 0x80]);
        assert_eq!(ch.sent[2], vec![0x1A, 0x80]);
        assert_eq!(ch.sent[3], vec![0x17, 0xFF, 0x00]);
        assert_eq!(ch.sent[4], vec![0x18, 0x00, 0xFF, 0x00]);
    }
}
