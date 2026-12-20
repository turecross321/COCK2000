use pp2000_hal::traits::HalError;
use thiserror::Error;

/// Negative Response Code for "requestCorrectlyReceived-ResponsePending" (ISO 14229 / ISO 14230).
pub const NRC_RESPONSE_PENDING: u8 = 0x78;

/// Negative Response Code for "serviceNotSupported".
pub const NRC_SERVICE_NOT_SUPPORTED: u8 = 0x11;

#[derive(Debug, Error)]
pub enum ProtoError {
    #[error("HAL error: {0}")]
    Hal(#[from] HalError),

    #[error("negative response to service 0x{service:02X}: NRC 0x{nrc:02X} ({description})")]
    NegativeResponse {
        service: u8,
        nrc: u8,
        description: &'static str,
    },

    #[error("unexpected response: {0}")]
    UnexpectedResponse(String),

    #[error("ISO-TP error: {0}")]
    IsoTp(String),

    #[error("invalid payload: {0}")]
    InvalidPayload(String),
}

impl ProtoError {
    /// Construct a `ProtoError::NegativeResponse` with a human-readable UDS/KWP2000 description.
    pub fn negative_response(service: u8, nrc: u8) -> Self {
        Self::NegativeResponse {
            service,
            nrc,
            description: nrc_description(nrc),
        }
    }

    /// Returns `true` if this error is a negative response with the given NRC code.
    pub fn is_nrc(&self, expected_nrc: u8) -> bool {
        matches!(self, Self::NegativeResponse { nrc, .. } if *nrc == expected_nrc)
    }
}

/// Human-readable lookup for UDS (ISO 14229) and KWP2000 (ISO 14230) Negative Response Codes (`0x7F`).
pub fn nrc_description(nrc: u8) -> &'static str {
    match nrc {
        0x10 => "General Reject",
        0x11 => "Service Not Supported",
        0x12 => "Sub-Function Not Supported",
        0x13 => "Incorrect Message Length Or Invalid Format",
        0x14 => "Response Too Long",
        0x21 => "Busy Repeat Request",
        0x22 => "Conditions Not Correct",
        0x23 => "Routine Not Complete",
        0x24 => "Request Sequence Error",
        0x25 => "No Response From Subnet Component",
        0x26 => "Failure Prevents Execution Of Requested Action",
        0x31 => "Request Out Of Range",
        0x33 => "Security Access Denied",
        0x34 => "Authentication Required",
        0x35 => "Invalid Key",
        0x36 => "Exceeded Number Of Attempts",
        0x37 => "Required Time Delay Not Expired",
        0x38 => "Secure Data Transmission Required",
        0x39 => "Secure Data Transmission Not Allowed",
        0x3A => "Secure Data Verification Failed",
        0x40 => "Download Not Accepted",
        0x41 => "Improper Download Type",
        0x42 => "Can Not Download To Specified Address",
        0x43 => "Can Not Download Number Of Bytes Requested",
        0x50 => "Upload Not Accepted",
        0x51 => "Improper Upload Type",
        0x52 => "Can Not Upload From Specified Address",
        0x53 => "Can Not Upload Number Of Bytes Requested",
        0x70 => "Upload Download Not Accepted",
        0x71 => "Transfer Data Suspended",
        0x72 => "General Programming Failure",
        0x73 => "Wrong Block Sequence Counter",
        0x78 => "Request Correctly Received - Response Pending",
        0x7E => "Sub-Function Not Supported In Active Session",
        0x7F => "Service Not Supported In Active Session",
        0x81 => "RPM Too High",
        0x82 => "RPM Too Low",
        0x83 => "Engine Is Running",
        0x84 => "Engine Is Not Running",
        0x85 => "Engine Run Time Too Low",
        0x86 => "Temperature Too High",
        0x87 => "Temperature Too Low",
        0x88 => "Vehicle Speed Too High",
        0x89 => "Vehicle Speed Too Low",
        0x8A => "Throttle/Pedal Too High",
        0x8B => "Throttle/Pedal Too Low",
        0x8C => "Transmission Range Not In Neutral",
        0x8D => "Transmission Range Not In Gear",
        0x8F => "Brake Switch(es) Not Closed",
        0x90 => "Shifter Lever Not In Park",
        0x91 => "Torque Converter Clutch Locked",
        0x92 => "Voltage Too High",
        0x93 => "Voltage Too Low",
        _ => "Unknown Negative Response Code",
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn nrc_descriptions_cover_standard_codes() {
        assert_eq!(nrc_description(0x10), "General Reject");
        assert_eq!(nrc_description(0x11), "Service Not Supported");
        assert_eq!(nrc_description(0x22), "Conditions Not Correct");
        assert_eq!(nrc_description(0x31), "Request Out Of Range");
        assert_eq!(nrc_description(0x33), "Security Access Denied");
        assert_eq!(
            nrc_description(0x78),
            "Request Correctly Received - Response Pending"
        );
        assert_eq!(nrc_description(0x93), "Voltage Too Low");
        assert_eq!(nrc_description(0xFE), "Unknown Negative Response Code");
    }

    #[test]
    fn negative_response_error_formatting() {
        let err = ProtoError::negative_response(0x22, 0x31);
        assert!(err.is_nrc(0x31));
        assert!(!err.is_nrc(0x78));
        let msg = err.to_string();
        assert!(msg.contains("0x22"));
        assert!(msg.contains("0x31"));
        assert!(msg.contains("Request Out Of Range"));
    }
}
