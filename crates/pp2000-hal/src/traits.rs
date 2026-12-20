use async_trait::async_trait;
use serde::{Deserialize, Serialize};
use std::net::IpAddr;
use std::time::Duration;
use thiserror::Error;

#[derive(Debug, Error)]
pub enum HalError {
    #[error("I/O error: {0}")]
    Io(#[from] std::io::Error),
    #[error("timeout waiting for response after {0:?}")]
    Timeout(Duration),
    #[error("adapter error: {0}")]
    Adapter(String),
    #[error("unsupported feature or bus: {0}")]
    Unsupported(String),
    #[error("protocol framing error: {0}")]
    Protocol(String),
    #[error("device not connected")]
    Disconnected,
}

#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize, Deserialize)]
pub struct AdapterCapabilities {
    pub name: String,
    pub firmware_version: String,
    pub supports_hs_can: bool,
    pub supports_ls_can_pins_3_8: bool,
    pub supports_kline_pin7: bool,
    pub supports_kline_mux: bool,
    pub supports_psa2: bool,
    pub supports_doip: bool,
    pub supports_stn_extensions: bool,
    pub max_isotp_payload: usize,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub enum CanPinPair {
    /// Standard OBD-II HS-CAN (pins 6 & 14)
    Pins6And14,
    /// PSA LS-CAN / DIAG-CAN / Body CAN (pins 3 & 8)
    Pins3And8,
    /// Secondary CAN (pins 1 & 9 or custom)
    Custom(u8, u8),
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub enum KLineInit {
    /// ISO 14230-2 Fast Init (25ms low / 25ms high)
    FastInit,
    /// ISO 9141-2 / ISO 14230-2 5-baud slow init
    Slow5Baud { address: u8 },
    /// No init pulse (already awake)
    None,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub enum BusConfig {
    /// ISO 15765-2 over CAN (UDS or PSA KWP2000-on-CAN)
    CanIsoTp {
        baud: u32,
        pins: CanPinPair,
        tx_id: u32,
        rx_id: u32,
        extended_id: bool,
        /// false for PSA KWP2000-on-CAN (variable DLC, no filler bytes)
        pad_frames: bool,
    },
    /// K-Line KWP2000 / ISO 9141-2
    KLineKwp {
        pin: u8,
        l_pin: Option<u8>,
        init: KLineInit,
        baud: u32,
        target_addr: u8,
        source_addr: u8,
    },
    /// Legacy PSA2 (9600 baud)
    Psa2 {
        pin: u8,
        baud: u32,
        target_addr: u8,
    },
    /// ISO 13400 DoIP Ethernet
    DoIp {
        target_addr: u16,
        gateway_ip: IpAddr,
        port: u16,
    },
}

/// Raw OS byte stream (BLE GATT, BT SPP, Wi-Fi TCP, USB Serial, or Mock).
#[async_trait]
pub trait ByteStream: Send + Sync {
    async fn write_all(&mut self, data: &[u8]) -> Result<(), HalError>;
    async fn read_some(&mut self, buf: &mut [u8], timeout: Duration) -> Result<usize, HalError>;
    async fn flush(&mut self) -> Result<(), HalError>;
}

/// High-level diagnostic transport channel implemented by all VCI backends
/// (`stn-elm`, `actia-xs`, `socketcan`, `j2534`, `doip`, `mock`).
#[async_trait]
pub trait DiagnosticChannel: Send + Sync {
    fn capabilities(&self) -> &AdapterCapabilities;
    async fn open_bus(&mut self, cfg: BusConfig) -> Result<(), HalError>;
    async fn transceive(&mut self, request: &[u8], timeout: Duration) -> Result<Vec<u8>, HalError>;
    async fn read_battery_voltage(&mut self) -> Result<Option<f32>, HalError>;
    async fn close_bus(&mut self) -> Result<(), HalError>;
}
