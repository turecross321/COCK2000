//! Single-owner async [`VciCoordinator`] actor.
//!
//! Owns the active [`DiagnosticChannel`] exclusively on a background Tokio task so that
//! UI/FFI callers never block on OBD/VCI I/O and bus access is strictly serialized.
//!
//! Supported connection URIs:
//! - `"mock"` / `"mock://..."` -> [`MockPsaVehicleChannel`]
//! - `"stn-tcp://<host>:<port>"` -> [`StnElmChannel`] over [`TcpByteStream`]
//! - `"socketcan://<iface>"` -> [`SocketCanChannel`]
//! - `"actia-usb"` -> [`ActiaXsChannel::open_first_usb`]

use crate::correlator::{correlate_global_test, CorrelatedDiagnosticReport};
use crate::error::CoreError;
use pp2000_hal::actia_xs::{discover_actia_devices, ActiaXsChannel};
use pp2000_hal::mock::MockPsaVehicleChannel;
use pp2000_hal::socketcan::{list_socketcan_interfaces, SocketCanChannel};
use pp2000_hal::stn_elm::StnElmChannel;
use pp2000_hal::tcp_stream::TcpByteStream;
use pp2000_hal::traits::{AdapterCapabilities, DiagnosticChannel};
use pp2000_proto::psa_catalog::{
    psa_can_catalog, psa_kline_catalog, run_global_test, EcuProtocol, GlobalTestResult,
    PsaEcuTarget,
};
use pp2000_proto::session::EcuSession;
use pp2000_proto::uds::DtcRecord;
use serde::{Deserialize, Serialize};
use std::collections::VecDeque;
use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};
use tokio::sync::{mpsc, oneshot};
use tracing::{debug, info, warn};

const BUS_LOG_CAPACITY: usize = 512;
const TCP_CONNECT_TIMEOUT: Duration = Duration::from_secs(5);
const RAW_TRANSCEIVE_TIMEOUT: Duration = Duration::from_secs(3);

/// Adapter discovered on the local host (mock, SocketCAN, ACTIA USB).
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct DiscoveredAdapter {
    pub uri: String,
    pub name: String,
    pub transport: String,
    pub description: String,
}

/// Snapshot of the coordinator's current VCI connection state.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct ConnectionStatus {
    pub connected: bool,
    pub uri: Option<String>,
    pub capabilities: Option<AdapterCapabilities>,
    pub battery_voltage: Option<f32>,
}

/// Incremental event emitted during a streaming Global Test.
#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(tag = "type", rename_all = "snake_case")]
pub enum ScanEvent {
    Started {
        total_ecus: usize,
    },
    Probing {
        index: usize,
        total: usize,
        ecu_id: String,
        ecu_name: String,
    },
    EcuResult {
        index: usize,
        total: usize,
        result: GlobalTestResult,
    },
    Completed {
        results: Vec<GlobalTestResult>,
        report: CorrelatedDiagnosticReport,
    },
    Error {
        message: String,
    },
}

/// Request parameters for starting a live PID/DID polling stream.
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct LiveDataRequest {
    pub ecu_id: String,
    pub dids: Vec<u16>,
    pub interval_ms: u64,
    /// Optional cap on the number of batches emitted (handy for bounded captures & tests).
    pub max_samples: Option<usize>,
}

/// Single DID/LID reading inside a [`LiveSampleBatch`].
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct LiveSampleValue {
    pub did: u16,
    pub raw_hex: Option<String>,
    pub error: Option<String>,
}

/// Timestamped batch of live readings emitted by the coordinator.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct LiveSampleBatch {
    pub seq: u64,
    pub timestamp_ms: u64,
    pub ecu_id: String,
    pub values: Vec<LiveSampleValue>,
}

/// Result of a raw UDS/KWP hex pass-through transaction.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct RawHexResponse {
    pub ecu_id: String,
    pub request_hex: String,
    pub response_hex: String,
    pub elapsed_ms: u64,
}

/// Direction tag for a [`BusLogEntry`].
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "UPPERCASE")]
pub enum BusDirection {
    Tx,
    Rx,
    Info,
    Error,
}

/// Entry stored in the coordinator's bounded bus traffic ring buffer.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct BusLogEntry {
    pub seq: u64,
    pub timestamp_ms: u64,
    pub direction: BusDirection,
    pub ecu_id: Option<String>,
    pub can_id: Option<u32>,
    pub hex_data: String,
    pub note: Option<String>,
}

/// Discover locally available VCI adapters (built-in simulator, Linux SocketCAN, ACTIA USB).
pub fn discover_adapters() -> Vec<DiscoveredAdapter> {
    let mut adapters = vec![DiscoveredAdapter {
        uri: "mock".into(),
        name: "Simulated Peugeot 308 T7 (Demo)".into(),
        transport: "mock".into(),
        description: "Built-in offline PSA vehicle simulator (BSI, MEV17.4, ABS, Airbag, Cluster)"
            .into(),
    }];

    for iface in list_socketcan_interfaces() {
        adapters.push(DiscoveredAdapter {
            uri: format!("socketcan://{iface}"),
            name: format!("SocketCAN ({iface})"),
            transport: "socketcan".into(),
            description: format!("Linux CAN_RAW interface {iface}"),
        });
    }

    for dev in discover_actia_devices() {
        let serial = dev
            .serial
            .clone()
            .unwrap_or_else(|| format!("bus{}-addr{}", dev.bus, dev.address));
        adapters.push(DiscoveredAdapter {
            uri: "actia-usb".into(),
            name: format!("ACTIA XS Evolution ({:04X}:{:04X})", dev.vid, dev.pid),
            transport: "actia-usb".into(),
            description: format!("Native USB VCI (serial {serial})"),
        });
    }

    adapters
}

/// A single real-time sensor reading decoded directly from an ECU or adapter voltmeter.
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct LivePidReading {
    pub id: String,
    pub ecu_id: String,
    pub name: String,
    pub did_hex: String,
    pub unit: String,
    pub value: f64,
    pub min_nominal: f64,
    pub max_nominal: f64,
    pub raw_hex: String,
}

enum CoordinatorCommand {
    Connect {
        uri: String,
        reply: oneshot::Sender<Result<AdapterCapabilities, CoreError>>,
    },
    Disconnect {
        reply: oneshot::Sender<Result<(), CoreError>>,
    },
    Status {
        reply: oneshot::Sender<Result<ConnectionStatus, CoreError>>,
    },
    ReadBatteryVoltage {
        reply: oneshot::Sender<Result<Option<f32>, CoreError>>,
    },
    ReadVin {
        reply: oneshot::Sender<Result<String, CoreError>>,
    },
    ReadLivePids {
        ecu_id: Option<String>,
        bus_mode: Option<String>,
        reply: oneshot::Sender<Result<Vec<LivePidReading>, CoreError>>,
    },
    StartGlobalTest {
        targets: Option<Vec<PsaEcuTarget>>,
        event_tx: mpsc::Sender<ScanEvent>,
        reply: oneshot::Sender<Result<(), CoreError>>,
    },
    ReadEcuDtcs {
        ecu_id: String,
        reply: oneshot::Sender<Result<Vec<DtcRecord>, CoreError>>,
    },
    ClearEcuDtcs {
        ecu_id: String,
        reply: oneshot::Sender<Result<(), CoreError>>,
    },
    StartLiveData {
        request: LiveDataRequest,
        sample_tx: mpsc::Sender<LiveSampleBatch>,
        reply: oneshot::Sender<Result<(), CoreError>>,
    },
    StopLiveData {
        reply: oneshot::Sender<Result<(), CoreError>>,
    },
    SendRawHex {
        ecu_id: Option<String>,
        hex_payload: String,
        reply: oneshot::Sender<Result<RawHexResponse, CoreError>>,
    },
    BusLog {
        limit: Option<usize>,
        reply: oneshot::Sender<Vec<BusLogEntry>>,
    },
    ClearBusLog {
        reply: oneshot::Sender<()>,
    },
}

/// Cloneable async handle to the single-owner VCI Coordinator actor.
#[derive(Clone)]
pub struct VciCoordinator {
    cmd_tx: mpsc::Sender<CoordinatorCommand>,
}

impl VciCoordinator {
    /// Spawn a new VCI Coordinator actor task on the current Tokio runtime.
    pub fn spawn() -> Self {
        let (cmd_tx, cmd_rx) = mpsc::channel(64);
        let actor = VciActor::new(cmd_rx);
        tokio::spawn(actor.run());
        Self { cmd_tx }
    }

    /// Connect to a VCI adapter by URI (`"mock"`, `"stn-tcp://host:port"`, `"socketcan://can0"`, `"actia-usb"`).
    pub async fn connect(&self, uri: &str) -> Result<AdapterCapabilities, CoreError> {
        let (tx, rx) = oneshot::channel();
        self.cmd_tx
            .send(CoordinatorCommand::Connect {
                uri: uri.to_string(),
                reply: tx,
            })
            .await
            .map_err(|_| CoreError::ChannelClosed)?;
        rx.await.map_err(|_| CoreError::ChannelClosed)?
    }

    /// Disconnect the active VCI adapter (if any) and stop any active live-data stream.
    pub async fn disconnect(&self) -> Result<(), CoreError> {
        let (tx, rx) = oneshot::channel();
        self.cmd_tx
            .send(CoordinatorCommand::Disconnect { reply: tx })
            .await
            .map_err(|_| CoreError::ChannelClosed)?;
        rx.await.map_err(|_| CoreError::ChannelClosed)?
    }

    /// Query current connection status, capabilities, and battery voltage.
    pub async fn status(&self) -> Result<ConnectionStatus, CoreError> {
        let (tx, rx) = oneshot::channel();
        self.cmd_tx
            .send(CoordinatorCommand::Status { reply: tx })
            .await
            .map_err(|_| CoreError::ChannelClosed)?;
        rx.await.map_err(|_| CoreError::ChannelClosed)?
    }

    /// Read adapter battery voltage (`+BAT`).
    pub async fn read_battery_voltage(&self) -> Result<Option<f32>, CoreError> {
        let (tx, rx) = oneshot::channel();
        self.cmd_tx
            .send(CoordinatorCommand::ReadBatteryVoltage { reply: tx })
            .await
            .map_err(|_| CoreError::ChannelClosed)?;
        rx.await.map_err(|_| CoreError::ChannelClosed)?
    }

    /// Auto-read the vehicle VIN (tries Engine UDS `0x22 F190`, then BSI KWP `0x21 81`).
    pub async fn read_vin(&self) -> Result<String, CoreError> {
        let (tx, rx) = oneshot::channel();
        self.cmd_tx
            .send(CoordinatorCommand::ReadVin { reply: tx })
            .await
            .map_err(|_| CoreError::ChannelClosed)?;
        rx.await.map_err(|_| CoreError::ChannelClosed)?
    }

    pub async fn read_live_pids(
        &self,
        ecu_id: Option<String>,
        bus_mode: Option<String>,
    ) -> Result<Vec<LivePidReading>, CoreError> {
        let (tx, rx) = oneshot::channel();
        self.cmd_tx
            .send(CoordinatorCommand::ReadLivePids {
                ecu_id,
                bus_mode,
                reply: tx,
            })
            .await
            .map_err(|_| CoreError::ChannelClosed)?;
        rx.await.map_err(|_| CoreError::ChannelClosed)?
    }

    /// Start a streaming Global Test across the PSA ECU catalog (or custom `targets`).
    pub async fn start_global_test(
        &self,
        targets: Option<Vec<PsaEcuTarget>>,
    ) -> Result<mpsc::Receiver<ScanEvent>, CoreError> {
        let (event_tx, event_rx) = mpsc::channel(32);
        let (tx, rx) = oneshot::channel();
        self.cmd_tx
            .send(CoordinatorCommand::StartGlobalTest {
                targets,
                event_tx,
                reply: tx,
            })
            .await
            .map_err(|_| CoreError::ChannelClosed)?;
        rx.await.map_err(|_| CoreError::ChannelClosed)??;
        Ok(event_rx)
    }

    /// Convenience helper that runs a Global Test to completion and returns results + correlated report.
    pub async fn run_global_test(
        &self,
        targets: Option<Vec<PsaEcuTarget>>,
    ) -> Result<(Vec<GlobalTestResult>, CorrelatedDiagnosticReport), CoreError> {
        let mut rx = self.start_global_test(targets).await?;
        while let Some(ev) = rx.recv().await {
            match ev {
                ScanEvent::Completed { results, report } => return Ok((results, report)),
                ScanEvent::Error { message } => {
                    return Err(CoreError::Hal(pp2000_hal::HalError::Adapter(message)));
                }
                _ => {}
            }
        }
        Err(CoreError::ChannelClosed)
    }

    /// Read active/stored DTCs from a specific ECU by catalog ID (e.g. `"ECM_UDS"`, `"BSI"`).
    pub async fn read_ecu_dtcs(&self, ecu_id: &str) -> Result<Vec<DtcRecord>, CoreError> {
        let (tx, rx) = oneshot::channel();
        self.cmd_tx
            .send(CoordinatorCommand::ReadEcuDtcs {
                ecu_id: ecu_id.to_string(),
                reply: tx,
            })
            .await
            .map_err(|_| CoreError::ChannelClosed)?;
        rx.await.map_err(|_| CoreError::ChannelClosed)?
    }

    /// Clear DTCs on a specific ECU by catalog ID.
    pub async fn clear_ecu_dtcs(&self, ecu_id: &str) -> Result<(), CoreError> {
        let (tx, rx) = oneshot::channel();
        self.cmd_tx
            .send(CoordinatorCommand::ClearEcuDtcs {
                ecu_id: ecu_id.to_string(),
                reply: tx,
            })
            .await
            .map_err(|_| CoreError::ChannelClosed)?;
        rx.await.map_err(|_| CoreError::ChannelClosed)?
    }

    /// Start streaming periodic live DID/LID batches from an ECU.
    pub async fn start_live_data(
        &self,
        request: LiveDataRequest,
    ) -> Result<mpsc::Receiver<LiveSampleBatch>, CoreError> {
        let (sample_tx, sample_rx) = mpsc::channel(32);
        let (tx, rx) = oneshot::channel();
        self.cmd_tx
            .send(CoordinatorCommand::StartLiveData {
                request,
                sample_tx,
                reply: tx,
            })
            .await
            .map_err(|_| CoreError::ChannelClosed)?;
        rx.await.map_err(|_| CoreError::ChannelClosed)??;
        Ok(sample_rx)
    }

    /// Stop any active live-data polling stream.
    pub async fn stop_live_data(&self) -> Result<(), CoreError> {
        let (tx, rx) = oneshot::channel();
        self.cmd_tx
            .send(CoordinatorCommand::StopLiveData { reply: tx })
            .await
            .map_err(|_| CoreError::ChannelClosed)?;
        rx.await.map_err(|_| CoreError::ChannelClosed)?
    }

    /// Raw UDS/KWP console pass-through (`hex_payload`, e.g. `"22 F1 90"`).
    pub async fn send_raw_hex(
        &self,
        ecu_id: Option<&str>,
        hex_payload: &str,
    ) -> Result<RawHexResponse, CoreError> {
        let (tx, rx) = oneshot::channel();
        self.cmd_tx
            .send(CoordinatorCommand::SendRawHex {
                ecu_id: ecu_id.map(str::to_string),
                hex_payload: hex_payload.to_string(),
                reply: tx,
            })
            .await
            .map_err(|_| CoreError::ChannelClosed)?;
        rx.await.map_err(|_| CoreError::ChannelClosed)?
    }

    /// Retrieve recent bus traffic entries from the ring buffer.
    pub async fn bus_log(&self, limit: Option<usize>) -> Result<Vec<BusLogEntry>, CoreError> {
        let (tx, rx) = oneshot::channel();
        self.cmd_tx
            .send(CoordinatorCommand::BusLog { limit, reply: tx })
            .await
            .map_err(|_| CoreError::ChannelClosed)?;
        rx.await.map_err(|_| CoreError::ChannelClosed)
    }

    /// Clear the bus traffic ring buffer.
    pub async fn clear_bus_log(&self) -> Result<(), CoreError> {
        let (tx, rx) = oneshot::channel();
        self.cmd_tx
            .send(CoordinatorCommand::ClearBusLog { reply: tx })
            .await
            .map_err(|_| CoreError::ChannelClosed)?;
        rx.await.map_err(|_| CoreError::ChannelClosed)
    }
}

struct ActiveLiveSession {
    target: PsaEcuTarget,
    dids: Vec<u16>,
    interval: Duration,
    max_samples: Option<usize>,
    emitted: usize,
    seq: u64,
    tx: mpsc::Sender<LiveSampleBatch>,
    next_tick: tokio::time::Instant,
}

struct VciActor {
    cmd_rx: mpsc::Receiver<CoordinatorCommand>,
    channel: Option<Box<dyn DiagnosticChannel>>,
    uri: Option<String>,
    active_ecu_id: Option<String>,
    live_session: Option<ActiveLiveSession>,
    bus_log: VecDeque<BusLogEntry>,
    log_seq: u64,
}

impl VciActor {
    fn new(cmd_rx: mpsc::Receiver<CoordinatorCommand>) -> Self {
        Self {
            cmd_rx,
            channel: None,
            uri: None,
            active_ecu_id: None,
            live_session: None,
            bus_log: VecDeque::with_capacity(BUS_LOG_CAPACITY),
            log_seq: 0,
        }
    }

    async fn run(mut self) {
        loop {
            if let Some(next_tick) = self.live_session.as_ref().map(|s| s.next_tick) {
                tokio::select! {
                    cmd = self.cmd_rx.recv() => {
                        match cmd {
                            Some(cmd) => self.handle_command(cmd).await,
                            None => break,
                        }
                    }
                    _ = tokio::time::sleep_until(next_tick) => {
                        self.poll_live_data_tick().await;
                    }
                }
            } else {
                match self.cmd_rx.recv().await {
                    Some(cmd) => self.handle_command(cmd).await,
                    None => break,
                }
            }
        }
    }

    fn push_log(
        &mut self,
        direction: BusDirection,
        ecu_id: Option<String>,
        can_id: Option<u32>,
        hex_data: String,
        note: Option<String>,
    ) {
        self.log_seq += 1;
        if self.bus_log.len() >= BUS_LOG_CAPACITY {
            self.bus_log.pop_front();
        }
        self.bus_log.push_back(BusLogEntry {
            seq: self.log_seq,
            timestamp_ms: now_unix_ms(),
            direction,
            ecu_id,
            can_id,
            hex_data,
            note,
        });
    }

    async fn handle_command(&mut self, cmd: CoordinatorCommand) {
        match cmd {
            CoordinatorCommand::Connect { uri, reply } => {
                self.live_session = None;
                let res = self.connect_uri(&uri).await;
                let _ = reply.send(res);
            }
            CoordinatorCommand::Disconnect { reply } => {
                self.live_session = None;
                if let Some(mut ch) = self.channel.take() {
                    let _ = ch.close_bus().await;
                }
                let prev_uri = self.uri.take();
                self.active_ecu_id = None;
                self.push_log(
                    BusDirection::Info,
                    None,
                    None,
                    String::new(),
                    Some(format!(
                        "Disconnected {}",
                        prev_uri.unwrap_or_else(|| "adapter".into())
                    )),
                );
                let _ = reply.send(Ok(()));
            }
            CoordinatorCommand::Status { reply } => {
                let res = match self.channel.as_mut() {
                    Some(ch) => {
                        let caps = ch.capabilities().clone();
                        let voltage = ch.read_battery_voltage().await.ok().flatten();
                        Ok(ConnectionStatus {
                            connected: true,
                            uri: self.uri.clone(),
                            capabilities: Some(caps),
                            battery_voltage: voltage,
                        })
                    }
                    None => Ok(ConnectionStatus {
                        connected: false,
                        uri: None,
                        capabilities: None,
                        battery_voltage: None,
                    }),
                };
                let _ = reply.send(res);
            }
            CoordinatorCommand::ReadBatteryVoltage { reply } => {
                let res = match self.channel.as_mut() {
                    Some(ch) => ch.read_battery_voltage().await.map_err(CoreError::from),
                    None => Err(CoreError::NotConnected),
                };
                let _ = reply.send(res);
            }
            CoordinatorCommand::ReadVin { reply } => {
                self.live_session = None;
                if self.active_ecu_id.take().as_deref() == Some("LIVE_ECM") {
                    if let Some(ch) = self.channel.as_mut() {
                        let _ = ch.close_bus().await;
                    }
                }
                let res = self.read_vin_impl().await;
                let _ = reply.send(res);
            }
            CoordinatorCommand::ReadLivePids {
                ecu_id,
                bus_mode,
                reply,
            } => {
                self.live_session = None;
                let res = self.read_live_pids_impl(ecu_id, bus_mode).await;
                let _ = reply.send(res);
            }
            CoordinatorCommand::StartGlobalTest {
                targets,
                event_tx,
                reply,
            } => {
                self.live_session = None;
                if self.active_ecu_id.take().as_deref() == Some("LIVE_ECM") {
                    if let Some(ch) = self.channel.as_mut() {
                        let _ = ch.close_bus().await;
                    }
                }
                if self.channel.is_none() {
                    let _ = reply.send(Err(CoreError::NotConnected));
                    return;
                }
                let _ = reply.send(Ok(()));
                self.run_streaming_global_test(targets, event_tx).await;
            }
            CoordinatorCommand::ReadEcuDtcs { ecu_id, reply } => {
                self.live_session = None;
                if self.active_ecu_id.take().as_deref() == Some("LIVE_ECM") {
                    if let Some(ch) = self.channel.as_mut() {
                        let _ = ch.close_bus().await;
                    }
                }
                let res = self.read_ecu_dtcs_impl(&ecu_id).await;
                let _ = reply.send(res);
            }
            CoordinatorCommand::ClearEcuDtcs { ecu_id, reply } => {
                self.live_session = None;
                if self.active_ecu_id.take().as_deref() == Some("LIVE_ECM") {
                    if let Some(ch) = self.channel.as_mut() {
                        let _ = ch.close_bus().await;
                    }
                }
                let res = self.clear_ecu_dtcs_impl(&ecu_id).await;
                let _ = reply.send(res);
            }
            CoordinatorCommand::StartLiveData {
                request,
                sample_tx,
                reply,
            } => {
                let res = self.start_live_data_impl(request, sample_tx).await;
                let _ = reply.send(res);
            }
            CoordinatorCommand::StopLiveData { reply } => {
                self.live_session = None;
                let _ = reply.send(Ok(()));
            }
            CoordinatorCommand::SendRawHex {
                ecu_id,
                hex_payload,
                reply,
            } => {
                self.live_session = None;
                let res = self.send_raw_hex_impl(ecu_id.as_deref(), &hex_payload).await;
                let _ = reply.send(res);
            }
            CoordinatorCommand::BusLog { limit, reply } => {
                let entries = match limit {
                    Some(n) if n < self.bus_log.len() => self
                        .bus_log
                        .iter()
                        .skip(self.bus_log.len() - n)
                        .cloned()
                        .collect(),
                    _ => self.bus_log.iter().cloned().collect(),
                };
                let _ = reply.send(entries);
            }
            CoordinatorCommand::ClearBusLog { reply } => {
                self.bus_log.clear();
                let _ = reply.send(());
            }
        }
    }

    async fn connect_uri(&mut self, uri: &str) -> Result<AdapterCapabilities, CoreError> {
        let trimmed = uri.trim();
        let ch: Box<dyn DiagnosticChannel> = if trimmed == "mock" || trimmed.starts_with("mock://")
        {
            Box::new(MockPsaVehicleChannel::new())
        } else if let Some(addr) = trimmed.strip_prefix("stn-tcp://") {
            if addr.is_empty() {
                return Err(CoreError::InvalidUri("missing host:port in stn-tcp://".into()));
            }
            let stream = TcpByteStream::connect(addr, TCP_CONNECT_TIMEOUT).await?;
            let stn = StnElmChannel::connect(stream).await?;
            Box::new(stn)
        } else if let Some(iface) = trimmed.strip_prefix("socketcan://") {
            if iface.is_empty() {
                return Err(CoreError::InvalidUri(
                    "missing interface name in socketcan://".into(),
                ));
            }
            let can = SocketCanChannel::open(iface)?;
            Box::new(can)
        } else if trimmed == "actia-usb" || trimmed.starts_with("actia-usb://") {
            let actia = ActiaXsChannel::open_first_usb().await?;
            Box::new(actia)
        } else {
            return Err(CoreError::InvalidUri(format!(
                "unsupported adapter URI '{trimmed}' (expected mock, stn-tcp://, socketcan://, or actia-usb)"
            )));
        };

        let caps = ch.capabilities().clone();
        info!(uri = %trimmed, adapter = %caps.name, "VCI adapter connected");
        self.channel = Some(ch);
        self.uri = Some(trimmed.to_string());
        self.active_ecu_id = None;
        self.push_log(
            BusDirection::Info,
            None,
            None,
            String::new(),
            Some(format!("Connected {} ({})", caps.name, trimmed)),
        );
        Ok(caps)
    }

    async fn read_vin_impl(&mut self) -> Result<String, CoreError> {
        let ch = self.channel.as_deref_mut().ok_or(CoreError::NotConnected)?;
        let catalog = psa_can_catalog();

        // 1. Try ECM_UDS (HS-CAN 500k pins 6/14), then BSI (HS-CAN 500k pins 6/14).
        for candidate_id in ["ECM_UDS", "BSI"] {
            if let Some(target) = catalog.iter().find(|t| t.id == candidate_id) {
                if let Ok(mut session) = EcuSession::connect(ch, target).await {
                    let vin_res = session.read_vin().await;
                    let _ = ch.close_bus().await;
                    if let Ok(vin) = vin_res {
                        self.push_log(
                            BusDirection::Info,
                            Some(target.id.clone()),
                            Some(target.rx_id),
                            hex::encode_upper(vin.as_bytes()),
                            Some(format!("VIN read: {vin}")),
                        );
                        return Ok(vin);
                    }
                }
            }
        }

        // 2. Try PSA DIAG-CAN pins 3/8 (AEE2004 / CAN 2004 BSI at 500k and 250k).
        if ch.capabilities().supports_ls_can_pins_3_8 {
            if let Some(bsi_base) = catalog.iter().find(|t| t.id == "BSI") {
                for baud in [500_000u32, 250_000] {
                    let mut target = bsi_base.clone();
                    target.pins = pp2000_hal::CanPinPair::Pins3And8;
                    target.baud = baud;
                    if let Ok(mut session) = EcuSession::connect(ch, &target).await {
                        let vin_res = session.read_vin().await;
                        let _ = ch.close_bus().await;
                        if let Ok(vin) = vin_res {
                            self.push_log(
                                BusDirection::Info,
                                Some(format!("BSI_3_8_{baud}")),
                                Some(target.rx_id),
                                hex::encode_upper(vin.as_bytes()),
                                Some(format!("VIN read (pins 3/8 {baud}): {vin}")),
                            );
                            return Ok(vin);
                        }
                    }
                }
            }
        }

        // 3. Fallback: standard OBD-II Mode 09 PID 02 on HS-CAN 500k (0x7DF -> 0x7E8).
        let obd_cfg = pp2000_hal::BusConfig::CanIsoTp {
            baud: 500_000,
            pins: pp2000_hal::CanPinPair::Pins6And14,
            tx_id: 0x7DF,
            rx_id: 0x7E8,
            extended_id: false,
            pad_frames: true,
        };
        if ch.open_bus(obd_cfg).await.is_ok() {
            let resp = ch.transceive(&[0x09, 0x02], Duration::from_millis(1200)).await;
            let _ = ch.close_bus().await;
            if let Ok(bytes) = resp {
                // Positive response: 49 02 01 <17 ASCII VIN bytes>
                if bytes.len() >= 20 && bytes[0] == 0x49 && bytes[1] == 0x02 {
                    let vin_bytes = &bytes[3..20];
                    if vin_bytes.iter().all(|b| b.is_ascii_alphanumeric()) {
                        let vin = String::from_utf8_lossy(vin_bytes).to_string();
                        self.push_log(
                            BusDirection::Info,
                            Some("OBD2".into()),
                            Some(0x7E8),
                            hex::encode_upper(vin.as_bytes()),
                            Some(format!("VIN read (OBD2 Mode 09): {vin}")),
                        );
                        return Ok(vin);
                    }
                }
            }
        }

        // 4. Fallback: K-Line Pin 11 BSI (Peugeot 206 MUX / 206+ / 307 VAN / Partner M59).
        // Verified from PP2000 `DbgOut.txt` L2308: Fast Init 0xD0 on K16 (Pin 11), KWP2000 `21 B0`
        // returns the real 17-character ASCII VIN (`61 B0 56 46 33 ...`).
        if ch.capabilities().supports_kline_mux {
            if let Some(bsi_kline) = psa_kline_catalog().into_iter().find(|t| t.id == "BSI_KLINE") {
                if let Ok(mut session) = EcuSession::connect(ch, &bsi_kline).await {
                    if let Ok(vin_bytes) = session.read_did_or_lid(0xB0).await {
                        let _ = ch.close_bus().await;
                        if vin_bytes.len() >= 17
                            && vin_bytes[..17].iter().all(|b| b.is_ascii_alphanumeric())
                        {
                            let vin = String::from_utf8_lossy(&vin_bytes[..17]).to_string();
                            self.push_log(
                                BusDirection::Info,
                                Some("BSI_KLINE".into()),
                                Some(bsi_kline.rx_id),
                                hex::encode_upper(vin.as_bytes()),
                                Some(format!("VIN read (BSI K-Line 21 B0): {vin}")),
                            );
                            return Ok(vin);
                        }
                    } else {
                        let _ = ch.close_bus().await;
                    }
                }
            }
        }

        // 5. Fallback: K-Line Pin 7 Engine ECU (Peugeot 206 MUX / 307 VAN / 406 / Partner).
        // Tries KWP2000 21 81 (VIN) first; if unsupported, reads 21 80 PSA Hardware Ref
        // (e.g. 9644955480 -> "PSA_KLINE_HW:9644955480") so the UI can still auto-select the car.
        if ch.capabilities().supports_kline_pin7 {
            if let Some(ecm_kline) = psa_kline_catalog().into_iter().find(|t| t.id == "ECM_KLINE") {
                if let Ok(mut session) = EcuSession::connect(ch, &ecm_kline).await {
                    if let Ok(vin) = session.read_vin().await {
                        let _ = ch.close_bus().await;
                        self.push_log(
                            BusDirection::Info,
                            Some("ECM_KLINE".into()),
                            Some(ecm_kline.rx_id),
                            hex::encode_upper(vin.as_bytes()),
                            Some(format!("VIN read (K-Line): {vin}")),
                        );
                        return Ok(vin);
                    }
                    if let Ok(ident) = session.read_did_or_lid(0x80).await {
                        let _ = ch.close_bus().await;
                        if ident.len() >= 5 {
                            let hw = hex::encode_upper(&ident[..5]);
                            let tag = format!("PSA_KLINE_HW:{hw}");
                            self.push_log(
                                BusDirection::Info,
                                Some("ECM_KLINE".into()),
                                Some(ecm_kline.rx_id),
                                hex::encode_upper(&ident),
                                Some(format!("K-Line ECU identified: {tag}")),
                            );
                            return Ok(tag);
                        }
                    }
                    let _ = ch.close_bus().await;
                }
            }
        }

        Err(CoreError::Proto(
            pp2000_proto::ProtoError::UnexpectedResponse("unable to read VIN from ECM or BSI".into()),
        ))
    }

    async fn read_live_pids_impl(
        &mut self,
        ecu_id: Option<String>,
        bus_mode: Option<String>,
    ) -> Result<Vec<LivePidReading>, CoreError> {
        let ch = self.channel.as_mut().ok_or(CoreError::NotConnected)?;
        let mut readings = Vec::new();

        // Always include real adapter battery voltage if available.
        if let Ok(Some(vbat)) = ch.read_battery_voltage().await {
            let v = (vbat as f64 * 100.0).round() / 100.0;
            readings.push(LivePidReading {
                id: "battery_voltage".into(),
                ecu_id: "ECM".into(),
                name: "Battery Voltage (+BAT)".into(),
                did_hex: "0x59".into(),
                unit: "V".into(),
                value: v,
                min_nominal: 11.8,
                max_nominal: 14.8,
                raw_hex: format!("{v:.2} V"),
            });
        }

        let prefer_kline = matches!(bus_mode.as_deref(), Some("kline"))
            || ecu_id
                .as_deref()
                .map(|s| s.to_ascii_uppercase().contains("KLINE"))
                .unwrap_or(false);

        // Standard SAE J1979 Mode 01 PIDs supported over both KWP2000 K-Line & CAN ISO-TP.
        const PIDS: &[(u8, &str, &str, &str, f64, f64)] = &[
            (0x0C, "rpm", "Engine Speed", "rpm", 0.0, 6500.0),
            (0x05, "coolant_temp", "Coolant Temperature", "°C", -10.0, 105.0),
            (0x0F, "intake_air_temp", "Intake Air Temperature", "°C", -10.0, 70.0),
            (0x0B, "map_kpa", "Intake Manifold Pressure (MAP)", "kPa", 20.0, 110.0),
            (0x11, "throttle_pos", "Throttle Position", "%", 0.0, 100.0),
            (0x04, "engine_load", "Calculated Engine Load", "%", 0.0, 100.0),
            (0x0D, "vehicle_speed", "Vehicle Speed", "km/h", 0.0, 220.0),
            (0x0E, "timing_advance", "Ignition Timing Advance", "°", -20.0, 50.0),
            (0x14, "o2_b1s1", "O2 Sensor (Bank 1 Sensor 1)", "V", 0.0, 1.2),
        ];

        // Reuse an already-open live session if active so we don't re-run 2.5s 5-baud init
        // on every poll tick; if nothing answers, open (or re-open) the bus once and retry.
        let mut bus_already_open = self.active_ecu_id.as_deref() == Some("LIVE_ECM");
        for attempt in 0..2 {
            if !bus_already_open {
                let mut opened = false;
                if prefer_kline && ch.capabilities().supports_kline_pin7 {
                    if let Some(ecm) = psa_kline_catalog().into_iter().find(|t| t.id == "ECM_KLINE")
                    {
                        if ch.open_bus(ecm.bus_config()).await.is_ok() {
                            opened = true;
                        }
                    }
                }
                if !opened && !prefer_kline && ch.capabilities().supports_hs_can {
                    let obd_cfg = pp2000_hal::traits::BusConfig::CanIsoTp {
                        baud: 500_000,
                        pins: pp2000_hal::traits::CanPinPair::Pins6And14,
                        tx_id: 0x7DF,
                        rx_id: 0x7E8,
                        extended_id: false,
                        pad_frames: true,
                    };
                    if ch.open_bus(obd_cfg).await.is_ok() {
                        opened = true;
                    }
                }
                if !opened && ch.capabilities().supports_kline_pin7 {
                    if let Some(ecm) = psa_kline_catalog().into_iter().find(|t| t.id == "ECM_KLINE")
                    {
                        if ch.open_bus(ecm.bus_config()).await.is_ok() {
                            opened = true;
                        }
                    }
                }
                if !opened {
                    self.active_ecu_id = None;
                    return Ok(readings);
                }
                self.active_ecu_id = Some("LIVE_ECM".into());
            }

            let before_len = readings.len();
            for &(pid, id, name, unit, min_nom, max_nom) in PIDS {
                if let Ok(resp) = ch.transceive(&[0x01, pid], Duration::from_millis(700)).await {
                    if resp.len() >= 3 && resp[0] == 0x41 && resp[1] == pid {
                        let a = resp[2] as f64;
                        let b = resp.get(3).copied().unwrap_or(0) as f64;
                        let decoded = match pid {
                            0x0C if resp.len() >= 4 => ((a * 256.0) + b) / 4.0,
                            0x05 | 0x0F => a - 40.0,
                            0x0B | 0x0D => a,
                            0x11 | 0x04 => (a * 100.0 / 255.0 * 10.0).round() / 10.0,
                            0x0E => (a / 2.0) - 64.0,
                            0x14 => (a / 200.0 * 1000.0).round() / 1000.0,
                            _ => continue,
                        };
                        readings.push(LivePidReading {
                            id: id.into(),
                            ecu_id: "ECM".into(),
                            name: name.into(),
                            did_hex: format!("01 {pid:02X}"),
                            unit: unit.into(),
                            value: decoded,
                            min_nominal: min_nom,
                            max_nominal: max_nom,
                            raw_hex: resp[2..]
                                .iter()
                                .map(|byte| format!("{byte:02X}"))
                                .collect::<Vec<_>>()
                                .join(" "),
                        });
                    }
                }
            }

            if readings.len() > before_len {
                // Keep the session open for the next poll tick!
                break;
            }
            // Stale session: close and retry once with a fresh init.
            let _ = ch.close_bus().await;
            self.active_ecu_id = None;
            bus_already_open = false;
            if attempt == 1 {
                break;
            }
        }

        Ok(readings)
    }

    async fn run_streaming_global_test(
        &mut self,
        targets: Option<Vec<PsaEcuTarget>>,
        event_tx: mpsc::Sender<ScanEvent>,
    ) {
        let auto_kline_fallback = targets.is_none();
        let targets = targets.unwrap_or_else(psa_can_catalog);
        let total = targets.len();
        let _ = event_tx.send(ScanEvent::Started { total_ecus: total }).await;

        let mut all_results = Vec::with_capacity(total);

        for (index, target) in targets.iter().enumerate() {
            if event_tx.is_closed() {
                debug!("Global test cancelled by receiver drop");
                break;
            }
            let _ = event_tx
                .send(ScanEvent::Probing {
                    index,
                    total,
                    ecu_id: target.id.clone(),
                    ecu_name: target.name.clone(),
                })
                .await;

            let Some(ch) = self.channel.as_deref_mut() else {
                let _ = event_tx
                    .send(ScanEvent::Error {
                        message: "adapter disconnected during Global Test".into(),
                    })
                    .await;
                return;
            };

            let mut single = run_global_test(ch, std::slice::from_ref(target)).await;
            if let Some(res) = single.pop() {
                if res.responded {
                    self.push_log(
                        BusDirection::Rx,
                        Some(target.id.clone()),
                        Some(target.rx_id),
                        res.identification
                            .as_deref()
                            .map(hex::encode_upper)
                            .unwrap_or_default(),
                        Some(format!(
                            "Present ({:?}), {} DTC(s)",
                            res.detected_protocol,
                            res.dtcs.len()
                        )),
                    );
                }
                let _ = event_tx
                    .send(ScanEvent::EcuResult {
                        index,
                        total,
                        result: res.clone(),
                    })
                    .await;
                all_results.push(res);
            }
        }

        // If no CAN ECUs responded and the adapter supports K-Line (e.g. Peugeot 206 MUX,
        // 307 VAN, 406), automatically sweep the multiplexed K-Line ECU catalog!
        let any_can_responded = all_results.iter().any(|r| r.responded);
        let supports_kline = self
            .channel
            .as_deref()
            .map(|c| c.capabilities().supports_kline_pin7)
            .unwrap_or(false);
        if auto_kline_fallback && !any_can_responded && supports_kline && !event_tx.is_closed() {
            let kline_targets = psa_kline_catalog();
            let k_total = kline_targets.len();
            for (k_idx, target) in kline_targets.iter().enumerate() {
                if event_tx.is_closed() {
                    break;
                }
                let Some(ch) = self.channel.as_deref_mut() else {
                    break;
                };
                let mut single = run_global_test(ch, std::slice::from_ref(target)).await;
                if let Some(res) = single.pop() {
                    if res.responded {
                        self.push_log(
                            BusDirection::Rx,
                            Some(target.id.clone()),
                            Some(target.rx_id),
                            res.identification
                                .as_deref()
                                .map(hex::encode_upper)
                                .unwrap_or_default(),
                            Some(format!(
                                "Present (K-Line {:?}), {} DTC(s)",
                                res.detected_protocol,
                                res.dtcs.len()
                            )),
                        );
                    }
                    let _ = event_tx
                        .send(ScanEvent::EcuResult {
                            index: total + k_idx,
                            total: total + k_total,
                            result: res.clone(),
                        })
                        .await;
                    all_results.push(res);
                }
            }
        }

        let report = correlate_global_test(&all_results);
        let _ = event_tx
            .send(ScanEvent::Completed {
                results: all_results,
                report,
            })
            .await;
    }

    async fn read_ecu_dtcs_impl(&mut self, ecu_id: &str) -> Result<Vec<DtcRecord>, CoreError> {
        let target = find_ecu_target(ecu_id)?;
        let ch = self.channel.as_deref_mut().ok_or(CoreError::NotConnected)?;
        let mut session = EcuSession::connect(ch, &target).await?;
        let dtcs = session.read_dtcs().await;
        let _ = ch.close_bus().await;
        let dtcs = dtcs?;
        self.push_log(
            BusDirection::Rx,
            Some(target.id),
            Some(target.rx_id),
            String::new(),
            Some(format!("Read {} DTC(s)", dtcs.len())),
        );
        Ok(dtcs)
    }

    async fn clear_ecu_dtcs_impl(&mut self, ecu_id: &str) -> Result<(), CoreError> {
        let target = find_ecu_target(ecu_id)?;
        let ch = self.channel.as_deref_mut().ok_or(CoreError::NotConnected)?;
        let mut session = EcuSession::connect(ch, &target).await?;
        let res = session.clear_dtcs().await;
        let _ = ch.close_bus().await;
        res?;
        self.push_log(
            BusDirection::Info,
            Some(target.id),
            Some(target.tx_id),
            String::new(),
            Some("Cleared DTCs".into()),
        );
        Ok(())
    }

    async fn start_live_data_impl(
        &mut self,
        request: LiveDataRequest,
        sample_tx: mpsc::Sender<LiveSampleBatch>,
    ) -> Result<(), CoreError> {
        let target = find_ecu_target(&request.ecu_id)?;
        let ch = self.channel.as_deref_mut().ok_or(CoreError::NotConnected)?;
        ch.open_bus(target.bus_config()).await?;
        self.active_ecu_id = Some(target.id.clone());

        let interval = Duration::from_millis(request.interval_ms.max(20));
        self.live_session = Some(ActiveLiveSession {
            target,
            dids: request.dids,
            interval,
            max_samples: request.max_samples,
            emitted: 0,
            seq: 0,
            tx: sample_tx,
            next_tick: tokio::time::Instant::now(),
        });
        Ok(())
    }

    async fn poll_live_data_tick(&mut self) {
        let Some(mut session_state) = self.live_session.take() else {
            return;
        };
        if session_state.tx.is_closed() {
            if let Some(ch) = self.channel.as_deref_mut() {
                let _ = ch.close_bus().await;
            }
            return;
        }

        let Some(ch) = self.channel.as_deref_mut() else {
            return;
        };

        let mut ecu = EcuSession::new(ch, session_state.target.protocol);
        let mut values = Vec::with_capacity(session_state.dids.len());
        for &did in &session_state.dids {
            match ecu.read_did_or_lid(did).await {
                Ok(raw) => values.push(LiveSampleValue {
                    did,
                    raw_hex: Some(hex::encode_upper(&raw)),
                    error: None,
                }),
                Err(err) => values.push(LiveSampleValue {
                    did,
                    raw_hex: None,
                    error: Some(err.to_string()),
                }),
            }
        }

        session_state.seq += 1;
        session_state.emitted += 1;
        let batch = LiveSampleBatch {
            seq: session_state.seq,
            timestamp_ms: now_unix_ms(),
            ecu_id: session_state.target.id.clone(),
            values,
        };

        if session_state.tx.send(batch).await.is_err() {
            warn!("Live data receiver dropped; stopping poll loop");
            let _ = ch.close_bus().await;
            return;
        }

        if let Some(max) = session_state.max_samples {
            if session_state.emitted >= max {
                let _ = ch.close_bus().await;
                return;
            }
        }

        session_state.next_tick = tokio::time::Instant::now() + session_state.interval;
        self.live_session = Some(session_state);
    }

    async fn send_raw_hex_impl(
        &mut self,
        ecu_id: Option<&str>,
        hex_payload: &str,
    ) -> Result<RawHexResponse, CoreError> {
        let clean: String = hex_payload
            .chars()
            .filter(|c| !c.is_whitespace())
            .collect();
        if clean.is_empty() {
            return Err(CoreError::InvalidHex("empty hex payload".into()));
        }
        let req_bytes = hex::decode(&clean)
            .map_err(|e| CoreError::InvalidHex(format!("invalid hex '{hex_payload}': {e}")))?;

        let target_id = ecu_id
            .or(self.active_ecu_id.as_deref())
            .unwrap_or("ECM_UDS");
        let target = find_ecu_target(target_id)?;

        {
            let ch = self.channel.as_deref_mut().ok_or(CoreError::NotConnected)?;
            ch.open_bus(target.bus_config()).await?;
        }
        self.active_ecu_id = Some(target.id.clone());

        let req_hex = hex::encode_upper(&req_bytes);
        self.push_log(
            BusDirection::Tx,
            Some(target.id.clone()),
            Some(target.tx_id),
            req_hex.clone(),
            None,
        );

        let started = Instant::now();
        let resp = {
            let ch = self.channel.as_deref_mut().ok_or(CoreError::NotConnected)?;
            ch.transceive(&req_bytes, RAW_TRANSCEIVE_TIMEOUT).await
        };
        let elapsed_ms = started.elapsed().as_millis() as u64;

        match resp {
            Ok(resp_bytes) => {
                let resp_hex = hex::encode_upper(&resp_bytes);
                self.push_log(
                    BusDirection::Rx,
                    Some(target.id.clone()),
                    Some(target.rx_id),
                    resp_hex.clone(),
                    Some(format!("{elapsed_ms} ms")),
                );
                Ok(RawHexResponse {
                    ecu_id: target.id,
                    request_hex: req_hex,
                    response_hex: resp_hex,
                    elapsed_ms,
                })
            }
            Err(err) => {
                self.push_log(
                    BusDirection::Error,
                    Some(target.id.clone()),
                    Some(target.rx_id),
                    String::new(),
                    Some(err.to_string()),
                );
                Err(CoreError::Hal(err))
            }
        }
    }
}

fn find_ecu_target(ecu_id: &str) -> Result<PsaEcuTarget, CoreError> {
    let norm = ecu_id.trim();
    psa_can_catalog()
        .into_iter()
        .chain(psa_kline_catalog())
        .find(|t| t.id.eq_ignore_ascii_case(norm))
        .ok_or_else(|| CoreError::EcuNotFound(norm.to_string()))
}

fn now_unix_ms() -> u64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_millis() as u64)
        .unwrap_or(0)
}

/// Helper to check whether a protocol uses 16-bit DIDs vs 8-bit LIDs.
pub fn protocol_uses_16bit_did(protocol: EcuProtocol) -> bool {
    matches!(protocol, EcuProtocol::Uds)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[tokio::test]
    async fn coordinator_mock_connect_global_test_and_raw_hex() {
        let coord = VciCoordinator::spawn();

        // Not connected yet
        assert!(!coord.status().await.unwrap().connected);

        // Connect to mock vehicle
        let caps = coord.connect("mock").await.unwrap();
        assert!(caps.supports_hs_can);

        let status = coord.status().await.unwrap();
        assert!(status.connected);
        assert!(status.battery_voltage.unwrap() > 11.0);

        // Read VIN
        let vin = coord.read_vin().await.unwrap();
        assert_eq!(vin, "VF34C5FW09S123456");

        // Stream Global Test
        let mut rx = coord.start_global_test(None).await.unwrap();
        let mut saw_started = false;
        let mut completed_count = 0usize;
        while let Some(ev) = rx.recv().await {
            match ev {
                ScanEvent::Started { total_ecus } => {
                    assert!(total_ecus >= 13);
                    saw_started = true;
                }
                ScanEvent::Completed { results, report } => {
                    let responding = results.iter().filter(|r| r.responded).count();
                    assert!(responding >= 5);
                    assert_eq!(report.total_dtcs, 2);
                    completed_count += 1;
                }
                _ => {}
            }
        }
        assert!(saw_started);
        assert_eq!(completed_count, 1);

        // Raw UDS hex pass-through: Read VIN 22 F1 90 on ECM_UDS
        let raw = coord
            .send_raw_hex(Some("ECM_UDS"), "22 F1 90")
            .await
            .unwrap();
        assert_eq!(raw.request_hex, "22F190");
        assert!(raw.response_hex.starts_with("62F190"));

        // Bus log should contain entries including TX & RX
        let log = coord.bus_log(Some(20)).await.unwrap();
        assert!(log.iter().any(|e| e.direction == BusDirection::Tx && e.hex_data == "22F190"));
        assert!(log
            .iter()
            .any(|e| e.direction == BusDirection::Rx && e.hex_data.starts_with("62F190")));

        // Live data streaming (bounded to 2 samples)
        let mut live_rx = coord
            .start_live_data(LiveDataRequest {
                ecu_id: "ECM_UDS".into(),
                dids: vec![0xF190, 0xF180],
                interval_ms: 25,
                max_samples: Some(2),
            })
            .await
            .unwrap();
        let mut batches = Vec::new();
        while let Some(batch) = live_rx.recv().await {
            batches.push(batch);
        }
        assert_eq!(batches.len(), 2);
        assert_eq!(batches[0].values.len(), 2);
        assert!(batches[0].values[0].raw_hex.is_some());

        // Clear DTCs on ECM_UDS and verify 0 remaining
        coord.clear_ecu_dtcs("ECM_UDS").await.unwrap();
        let remaining = coord.read_ecu_dtcs("ECM_UDS").await.unwrap();
        assert!(remaining.is_empty());

        coord.disconnect().await.unwrap();
        assert!(!coord.status().await.unwrap().connected);
    }

    #[test]
    fn discover_adapters_always_includes_mock() {
        let list = discover_adapters();
        assert!(list.iter().any(|a| a.uri == "mock"));
    }
}
