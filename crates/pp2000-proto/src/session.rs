use crate::error::ProtoError;
use crate::kwp2000;
use crate::psa_catalog::{EcuProtocol, PsaEcuTarget};
use crate::uds::{self, DtcRecord};
use pp2000_hal::traits::DiagnosticChannel;

/// Protocol-aware diagnostic session wrapping a `DiagnosticChannel`.
pub struct EcuSession<'a> {
    channel: &'a mut dyn DiagnosticChannel,
    protocol: EcuProtocol,
}

impl<'a> EcuSession<'a> {
    /// Wrap an already-opened diagnostic channel with the given protocol.
    pub fn new(channel: &'a mut dyn DiagnosticChannel, protocol: EcuProtocol) -> Self {
        Self { channel, protocol }
    }

    /// Open the bus for `target` and return a connected `EcuSession`.
    pub async fn connect(
        channel: &'a mut dyn DiagnosticChannel,
        target: &PsaEcuTarget,
    ) -> Result<Self, ProtoError> {
        channel.open_bus(target.bus_config()).await?;
        Ok(Self {
            channel,
            protocol: target.protocol,
        })
    }

    pub fn protocol(&self) -> EcuProtocol {
        self.protocol
    }

    /// Read the Vehicle Identification Number (VIN) using UDS `0x22 F190` or PSA KWP `0x21 81`.
    pub async fn read_vin(&mut self) -> Result<String, ProtoError> {
        match self.protocol {
            EcuProtocol::Uds => uds::read_vin(self.channel).await,
            EcuProtocol::Kwp2000Can | EcuProtocol::Kwp2000KLine => {
                let raw = kwp2000::read_data_by_local_id(self.channel, 0x81).await?;
                let vin = String::from_utf8_lossy(&raw)
                    .trim_matches(|c: char| c == '\0' || c.is_whitespace())
                    .to_string();
                if vin.is_empty() {
                    return Err(ProtoError::InvalidPayload(
                        "ECU returned empty KWP2000 VIN".into(),
                    ));
                }
                Ok(vin)
            }
        }
    }

    /// Read all active/stored DTCs using UDS `0x19 0x02 0xFF` or KWP2000 `0x17`/`0x18 0xFF00`.
    pub async fn read_dtcs(&mut self) -> Result<Vec<DtcRecord>, ProtoError> {
        match self.protocol {
            EcuProtocol::Uds => uds::read_dtc_by_status_mask(self.channel, 0xFF).await,
            EcuProtocol::Kwp2000Can | EcuProtocol::Kwp2000KLine => {
                kwp2000::read_dtc_by_status(self.channel, 0xFF00).await
            }
        }
    }

    /// Clear all DTCs using UDS `0x14 FFFFFF` or KWP2000 `0x14 FF00`.
    pub async fn clear_dtcs(&mut self) -> Result<(), ProtoError> {
        match self.protocol {
            EcuProtocol::Uds => uds::clear_diagnostic_information(self.channel, 0xFFFFFF).await,
            EcuProtocol::Kwp2000Can | EcuProtocol::Kwp2000KLine => {
                kwp2000::clear_dtc(self.channel, 0xFF00).await
            }
        }
    }

    /// Read a 16-bit DID (UDS `0x22`) or 8-bit LID (KWP2000 `0x21`).
    pub async fn read_did_or_lid(&mut self, id: u16) -> Result<Vec<u8>, ProtoError> {
        match self.protocol {
            EcuProtocol::Uds => uds::read_data_by_id(self.channel, id).await,
            EcuProtocol::Kwp2000Can | EcuProtocol::Kwp2000KLine => {
                if id > 0xFF {
                    return Err(ProtoError::InvalidPayload(format!(
                        "KWP2000 local identifier must fit in u8, got 0x{id:04X}"
                    )));
                }
                kwp2000::read_data_by_local_id(self.channel, id as u8).await
            }
        }
    }

    /// Send a protocol-appropriate TesterPresent keepalive (`0x3E`).
    pub async fn keepalive(&mut self) -> Result<(), ProtoError> {
        match self.protocol {
            EcuProtocol::Uds => uds::tester_present(self.channel, false).await,
            EcuProtocol::Kwp2000Can | EcuProtocol::Kwp2000KLine => {
                kwp2000::tester_present(self.channel).await
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use async_trait::async_trait;
    use pp2000_hal::traits::{AdapterCapabilities, BusConfig, HalError};
    use std::collections::VecDeque;
    use std::time::Duration;

    struct SessionMockChannel {
        caps: AdapterCapabilities,
        responses: VecDeque<Vec<u8>>,
    }

    impl SessionMockChannel {
        fn new(responses: Vec<Vec<u8>>) -> Self {
            Self {
                caps: AdapterCapabilities::default(),
                responses: responses.into(),
            }
        }
    }

    #[async_trait]
    impl DiagnosticChannel for SessionMockChannel {
        fn capabilities(&self) -> &AdapterCapabilities {
            &self.caps
        }
        async fn open_bus(&mut self, _cfg: BusConfig) -> Result<(), HalError> {
            Ok(())
        }
        async fn transceive(
            &mut self,
            _request: &[u8],
            _timeout: Duration,
        ) -> Result<Vec<u8>, HalError> {
            self.responses
                .pop_front()
                .ok_or_else(|| HalError::Timeout(Duration::from_millis(100)))
        }
        async fn read_battery_voltage(&mut self) -> Result<Option<f32>, HalError> {
            Ok(Some(12.6))
        }
        async fn close_bus(&mut self) -> Result<(), HalError> {
            Ok(())
        }
    }

    #[tokio::test]
    async fn kwp_session_operations() {
        let mut ch = SessionMockChannel::new(vec![
            [&[0x61, 0x81][..], b"VF7UD9HZH9J123456"].concat(),
            vec![0x57, 0x01, 0x01, 0x23, 0x40],
            vec![0x61, 0x80, 0xAA, 0xBB],
            vec![0x54, 0xFF, 0x00],
            vec![0x7E],
        ]);

        let mut sess = EcuSession::new(&mut ch, EcuProtocol::Kwp2000Can);
        assert_eq!(sess.read_vin().await.unwrap(), "VF7UD9HZH9J123456");
        let dtcs = sess.read_dtcs().await.unwrap();
        assert_eq!(dtcs.len(), 1);
        assert_eq!(dtcs[0].code, "P0123");
        assert_eq!(sess.read_did_or_lid(0x80).await.unwrap(), vec![0xAA, 0xBB]);
        assert!(sess.read_did_or_lid(0xF190).await.is_err());
        sess.clear_dtcs().await.unwrap();
        sess.keepalive().await.unwrap();
    }
}
