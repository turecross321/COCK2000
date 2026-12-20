use anyhow::{bail, Context, Result};
use clap::{Parser, Subcommand};
use pp2000_data::formula::extract_bits;
use pp2000_data::pack::{DataPack, VinPrefixRecord};
use pp2000_hal::actia_xs::{discover_actia_devices, ActiaXsChannel, ACTIA_VID};
use pp2000_hal::mock::MockPsaVehicleChannel;
use pp2000_hal::socketcan::list_socketcan_interfaces;
#[cfg(target_os = "linux")]
use pp2000_hal::socketcan::SocketCanChannel;
use pp2000_hal::stn_elm::StnElmChannel;
use pp2000_hal::tcp_stream::TcpByteStream;
use pp2000_hal::traits::{AdapterCapabilities, CanPinPair, DiagnosticChannel};
use pp2000_proto::psa_catalog::{
    psa_can_catalog, run_global_test, EcuProtocol, GlobalTestResult, PsaEcuTarget,
};
use pp2000_proto::session::EcuSession;
use pp2000_proto::uds::DtcRecord;
use serde::Serialize;
use std::path::{Path, PathBuf};
use std::time::Duration;

#[derive(Parser, Debug)]
#[command(
    name = "pp2000",
    version,
    about = "COCK2000 (CAN & OBD Communication Kit 2000) — Cross-platform native diagnostic CLI for Peugeot / Citroën / DS"
)]
struct Cli {
    /// Diagnostic adapter URI: mock | stn-tcp://host:port | socketcan://can0 | actia-usb
    #[arg(long, global = true, default_value = "mock")]
    adapter: String,

    /// Optional path to a compiled pp2000.pack SQLite database (defaults to built-in PSA defaults)
    #[arg(long, global = true)]
    pack: Option<PathBuf>,

    /// Emit machine-readable JSON output
    #[arg(long, global = true)]
    json: bool,

    /// Control a live COCK2000 GUI launched with `--cli-control`
    #[arg(long, global = true)]
    ui: bool,

    /// Address of the live COCK2000 GUI control server (used with `--ui`)
    #[arg(long, global = true, default_value = "127.0.0.1:7338")]
    ui_addr: String,

    #[command(subcommand)]
    command: Commands,
}

#[derive(Subcommand, Debug)]
enum Commands {
    /// List discovered SocketCAN interfaces, USB Actia Evolution XS devices, and supported adapter URIs
    Adapters,
    /// Connect to the adapter and display firmware version, capability matrix, and battery voltage
    Info,
    /// Read Vehicle Identification Number (VIN) and resolve WMI / model / architecture
    Vin,
    /// Run a PSA Global Test across all catalog ECUs (identification & DTC counts)
    Scan,
    /// Read or clear Diagnostic Trouble Codes (DTCs) on a specific ECU
    Dtc {
        #[command(subcommand)]
        action: DtcAction,
    },
    /// Read live data DIDs (UDS 0x22) or LIDs (KWP2000 0x21) from a specific ECU
    Live {
        /// Target ECU ID/name from catalog (e.g. ECM_UDS, BSI, ABS_CAN2004) or TX:RX hex (e.g. 7E0:7E8)
        #[arg(long)]
        ecu: String,
        /// Optional hex DIDs/LIDs to read (e.g. --did F40C --did F405). Uses defaults if omitted.
        #[arg(long = "did")]
        dids: Vec<String>,
    },
    /// Decode a PSA DAM / OPR / RPO production date & factory code (e.g. 1132089)
    Dam {
        /// 5-digit OPR or 7-character DAM code (e.g. 11320 or 1132089)
        code: String,
    },
    /// Run a Global Test and correlate cross-ECU DTCs to identify root-cause failures
    Correlate,
    /// Send a raw UDS / KWP2000 hex request to an ECU and print the response
    Raw {
        /// Target ECU ID/name (e.g. ECM_UDS, BSI) or TX:RX hex (e.g. 7E0:7E8)
        #[arg(long)]
        ecu: String,
        /// Request bytes in hex (e.g. "22F190" or "22 F1 90")
        #[arg(long)]
        hex: String,
    },
    /// Run a complete end-to-end diagnostic walkthrough against the built-in Mock PSA Vehicle
    Demo,
}

#[derive(Subcommand, Debug)]
enum DtcAction {
    /// Read and decode stored/active DTCs from an ECU
    Read {
        /// Target ECU ID/name (e.g. ECM_UDS, BSI) or TX:RX hex (e.g. 7E0:7E8)
        #[arg(long)]
        ecu: String,
    },
    /// Clear all stored DTCs on an ECU
    Clear {
        /// Target ECU ID/name (e.g. ECM_UDS, BSI) or TX:RX hex (e.g. 7E0:7E8)
        #[arg(long)]
        ecu: String,
    },
}

#[derive(Debug, Serialize)]
struct AdapterInfoOutput {
    adapter_spec: String,
    capabilities: AdapterCapabilities,
    battery_voltage: Option<f32>,
}

#[derive(Debug, Serialize)]
struct VinOutput {
    vin: String,
    source_ecu: String,
    protocol: String,
    vehicle: Option<VinPrefixRecord>,
}

#[derive(Debug, Serialize)]
struct EnrichedDtc {
    code: String,
    status_hex: String,
    flags: Vec<String>,
    label: String,
    description: Option<String>,
    raw_hex: String,
}

#[derive(Debug, Serialize)]
struct LiveReading {
    did: String,
    raw_hex: String,
    decoded: String,
}

#[tokio::main]
async fn main() -> Result<()> {
    tracing_subscriber::fmt()
        .with_env_filter(
            tracing_subscriber::EnvFilter::try_from_default_env()
                .unwrap_or_else(|_| tracing_subscriber::EnvFilter::new("warn")),
        )
        .with_writer(std::io::stderr)
        .init();

    let cli = Cli::parse();

    if cli.ui {
        return dispatch_to_ui(&cli.ui_addr, &cli.command, cli.json).await;
    }

    match cli.command {
        Commands::Adapters => cmd_adapters(cli.json),
        Commands::Info => {
            let mut ch = open_adapter(&cli.adapter).await?;
            cmd_info(&cli.adapter, &mut *ch, cli.json).await
        }
        Commands::Vin => {
            let pack = load_data_pack(cli.pack.as_deref())?;
            let mut ch = open_adapter(&cli.adapter).await?;
            cmd_vin(&mut *ch, &pack, cli.json).await
        }
        Commands::Scan => {
            let mut ch = open_adapter(&cli.adapter).await?;
            cmd_scan(&mut *ch, cli.json).await
        }
        Commands::Dtc { action } => {
            let pack = load_data_pack(cli.pack.as_deref())?;
            let mut ch = open_adapter(&cli.adapter).await?;
            match action {
                DtcAction::Read { ecu } => cmd_dtc_read(&mut *ch, &pack, &ecu, cli.json).await,
                DtcAction::Clear { ecu } => cmd_dtc_clear(&mut *ch, &ecu, cli.json).await,
            }
        }
        Commands::Live { ecu, dids } => {
            let pack = load_data_pack(cli.pack.as_deref())?;
            let mut ch = open_adapter(&cli.adapter).await?;
            cmd_live(&mut *ch, &pack, &ecu, &dids, cli.json).await
        }
        Commands::Dam { code } => cmd_dam(&code, cli.json),
        Commands::Correlate => {
            let mut ch = open_adapter(&cli.adapter).await?;
            cmd_correlate(&mut *ch, cli.json).await
        }
        Commands::Raw { ecu, hex } => {
            let mut ch = open_adapter(&cli.adapter).await?;
            cmd_raw(&mut *ch, &ecu, &hex, cli.json).await
        }
        Commands::Demo => {
            let pack = load_data_pack(cli.pack.as_deref())?;
            cmd_demo(&pack, cli.json).await
        }
    }
}

fn load_data_pack(path: Option<&Path>) -> Result<DataPack> {
    match path {
        Some(p) => DataPack::open(p)
            .with_context(|| format!("failed to open diagnostic pack at {}", p.display())),
        None => {
            let mut pack = DataPack::create_in_memory()?;
            pack.seed_builtin_psa_defaults()?;
            Ok(pack)
        }
    }
}

async fn open_adapter(spec: &str) -> Result<Box<dyn DiagnosticChannel>> {
    let trimmed = spec.trim();
    if trimmed.eq_ignore_ascii_case("mock") {
        return Ok(Box::new(MockPsaVehicleChannel::new()));
    }
    if let Some(addr) = trimmed.strip_prefix("stn-tcp://") {
        let stream = TcpByteStream::connect(addr, Duration::from_secs(5))
            .await
            .with_context(|| format!("failed to connect TCP stream to {addr}"))?;
        let ch = StnElmChannel::connect(stream)
            .await
            .with_context(|| format!("failed to initialize STN/ELM adapter at {addr}"))?;
        return Ok(Box::new(ch));
    }
    if let Some(iface) = trimmed.strip_prefix("socketcan://") {
        #[cfg(target_os = "linux")]
        {
            let ch = SocketCanChannel::open(iface)
                .with_context(|| format!("failed to open SocketCAN interface '{iface}'"))?;
            return Ok(Box::new(ch));
        }
        #[cfg(not(target_os = "linux"))]
        {
            let _ = iface;
            bail!("socketcan:// is only supported on Linux");
        }
    }
    if trimmed.eq_ignore_ascii_case("actia-usb") {
        let ch = ActiaXsChannel::open_first_usb()
            .await
            .context("failed to open ACTIA Evolution XS / Lexia-3 USB VCI (VID 0x103A)")?;
        return Ok(Box::new(ch));
    }

    bail!(
        "unsupported adapter URI '{spec}'. Supported formats: mock, stn-tcp://host:port, socketcan://can0, actia-usb"
    );
}

fn cmd_adapters(json_out: bool) -> Result<()> {
    let socketcan = list_socketcan_interfaces();
    let actia = discover_actia_devices();

    let supported_uris = vec![
        ("mock", "Built-in simulated Peugeot 308 / CAN vehicle (no hardware required)"),
        ("stn-tcp://<host>:<port>", "Wi-Fi STN2120/2255 or ELM327 adapter (e.g. stn-tcp://192.168.0.10:35000)"),
        ("socketcan://<iface>", "Linux SocketCAN interface (e.g. socketcan://can0, socketcan://vcan0)"),
        ("actia-usb", "Native USB Actia Evolution XS / Lexia-3 VCI (VID 0x103A via nusb)"),
    ];

    if json_out {
        println!(
            "{}",
            serde_json::to_string_pretty(&serde_json::json!({
                "socketcan_interfaces": socketcan,
                "actia_usb_devices": actia,
                "supported_uris": supported_uris.iter().map(|(u, d)| serde_json::json!({"uri": u, "description": d})).collect::<Vec<_>>(),
            }))?
        );
        return Ok(());
    }

    println!("=== Discovered Diagnostic Adapters ===");
    println!();
    println!("Linux SocketCAN Interfaces:");
    if socketcan.is_empty() {
        println!("  (none detected)");
    } else {
        for iface in &socketcan {
            println!("  - socketcan://{iface}");
        }
    }

    println!();
    println!("USB Actia Evolution XS / Lexia-3 Devices (VID 0x{ACTIA_VID:04X}):");
    if actia.is_empty() {
        println!("  (none detected)");
    } else {
        for dev in &actia {
            println!(
                "  - VID:PID={:04X}:{:04X} bus={} addr={} product={} serial={}",
                dev.vid,
                dev.pid,
                dev.bus,
                dev.address,
                dev.product.as_deref().unwrap_or("unknown"),
                dev.serial.as_deref().unwrap_or("-")
            );
        }
    }

    println!();
    println!("Supported Adapter URI Formats:");
    for (uri, desc) in supported_uris {
        println!("  {:<26} {}", uri, desc);
    }

    Ok(())
}

async fn cmd_info(spec: &str, ch: &mut dyn DiagnosticChannel, json_out: bool) -> Result<()> {
    let caps = ch.capabilities().clone();
    let vbat = ch.read_battery_voltage().await.ok().flatten();

    if json_out {
        let out = AdapterInfoOutput {
            adapter_spec: spec.to_string(),
            capabilities: caps,
            battery_voltage: vbat,
        };
        println!("{}", serde_json::to_string_pretty(&out)?);
        return Ok(());
    }

    print_adapter_info(spec, &caps, vbat);
    Ok(())
}

fn print_adapter_info(spec: &str, caps: &AdapterCapabilities, vbat: Option<f32>) {
    let yn = |b: bool| if b { "YES" } else { "no" };
    println!("=== Adapter Info ({spec}) ===");
    println!("Name:                 {}", caps.name);
    println!(
        "Firmware:             {}",
        if caps.firmware_version.is_empty() {
            "-"
        } else {
            &caps.firmware_version
        }
    );
    match vbat {
        Some(v) => println!("Battery Voltage:      {v:.2} V"),
        None => println!("Battery Voltage:      N/A"),
    }
    println!();
    println!("Capabilities Matrix:");
    println!("  HS-CAN (pins 6/14)     : {}", yn(caps.supports_hs_can));
    println!("  LS-CAN (pins 3/8)      : {}", yn(caps.supports_ls_can_pins_3_8));
    println!("  K-Line (pin 7)         : {}", yn(caps.supports_kline_pin7));
    println!("  K-Line Relay Mux       : {}", yn(caps.supports_kline_mux));
    println!("  Legacy PSA2 (9600)     : {}", yn(caps.supports_psa2));
    println!("  DoIP Ethernet          : {}", yn(caps.supports_doip));
    println!("  STN Extensions (STPX)  : {}", yn(caps.supports_stn_extensions));
    println!("  Max ISO-TP Payload     : {} bytes", caps.max_isotp_payload);
}

async fn read_vin_any(ch: &mut dyn DiagnosticChannel) -> Result<(String, String, EcuProtocol)> {
    let catalog = psa_can_catalog();
    // Try UDS Engine ECU first (0x22 F190), then BSI KWP2000 (0x21 81), then KWP Engine ECU
    let preferred_ids = ["ECM_UDS", "BSI", "ECM_KWP"];
    let mut last_err = None;

    for id in preferred_ids {
        if let Some(target) = catalog.iter().find(|t| t.id == id) {
            match EcuSession::connect(ch, target).await {
                Ok(mut sess) => {
                    let res = sess.read_vin().await;
                    let _ = ch.close_bus().await;
                    match res {
                        Ok(vin) => return Ok((vin, target.id.clone(), target.protocol)),
                        Err(err) => last_err = Some(err.to_string()),
                    }
                }
                Err(err) => last_err = Some(err.to_string()),
            }
        }
    }

    bail!(
        "failed to read VIN from ECM/BSI ({})",
        last_err.unwrap_or_else(|| "no response".to_string())
    )
}

async fn cmd_vin(ch: &mut dyn DiagnosticChannel, pack: &DataPack, json_out: bool) -> Result<()> {
    let (vin, source_ecu, proto) = read_vin_any(ch).await?;
    let vehicle = pack.lookup_vin_prefix(&vin)?;

    if json_out {
        let out = VinOutput {
            vin,
            source_ecu,
            protocol: format!("{proto:?}"),
            vehicle,
        };
        println!("{}", serde_json::to_string_pretty(&out)?);
        return Ok(());
    }

    print_vin_info(&vin, &source_ecu, proto, vehicle.as_ref());
    Ok(())
}

fn print_vin_info(
    vin: &str,
    source_ecu: &str,
    proto: EcuProtocol,
    vehicle: Option<&VinPrefixRecord>,
) {
    println!("=== Vehicle Identification (VIN) ===");
    println!("VIN:           {vin}");
    println!("Source ECU:    {source_ecu} ({proto:?})");
    if let Some(vp) = vehicle {
        println!("WMI / Prefix:  {}", vp.prefix);
        println!("Make:          {}", vp.make);
        println!("Model / Code:  {}", vp.vehicle_code);
        println!(
            "Project Code:  {}",
            vp.project_code.as_deref().unwrap_or("-")
        );
        println!(
            "Architecture:  {}",
            vp.architecture.as_deref().unwrap_or("-")
        );
        if let Some(notes) = &vp.notes {
            println!("Notes:         {notes}");
        }
    } else {
        println!("Vehicle Info:  (unrecognized WMI prefix in DataPack)");
    }
}

async fn cmd_scan(ch: &mut dyn DiagnosticChannel, json_out: bool) -> Result<()> {
    let catalog = psa_can_catalog();
    let results = run_global_test(ch, &catalog).await;

    if json_out {
        println!("{}", serde_json::to_string_pretty(&results)?);
        return Ok(());
    }

    print_scan_table(&results);
    Ok(())
}

fn print_scan_table(results: &[GlobalTestResult]) {
    println!("=== PSA Global Test (ECU Scan) ===");
    println!(
        "{:<12} {:<36} {:<11} {:<12} {:<18} {:>5}",
        "ECU", "Name", "TX / RX", "Protocol", "Identification", "DTCs"
    );
    println!("{}", "-".repeat(98));

    let mut responding = 0usize;
    let mut total_dtcs = 0usize;

    for r in results {
        let ids = format!("{:03X}/{:03X}", r.target.tx_id, r.target.rx_id);
        let proto = r
            .detected_protocol
            .map(|p| format!("{p:?}"))
            .unwrap_or_else(|| "-".to_string());
        let ident = match &r.identification {
            Some(bytes) => format_ident_bytes(bytes),
            None if r.responded => "(present)".to_string(),
            None => r
                .error
                .as_deref()
                .map(|_| "(error)".to_string())
                .unwrap_or_else(|| "(no response)".to_string()),
        };
        let dtc_str = match r.dtc_count {
            Some(n) => {
                total_dtcs += n;
                n.to_string()
            }
            None => "-".to_string(),
        };
        if r.responded {
            responding += 1;
        }
        println!(
            "{:<12} {:<36} {:<11} {:<12} {:<18} {:>5}",
            r.target.id,
            truncate(&r.target.name, 36),
            ids,
            proto,
            truncate(&ident, 18),
            dtc_str
        );
    }

    println!("{}", "-".repeat(98));
    println!(
        "Summary: {responding}/{} ECUs responded, {total_dtcs} total DTC(s) detected.",
        results.len()
    );
}

fn format_ident_bytes(bytes: &[u8]) -> String {
    let printable: String = bytes
        .iter()
        .take_while(|&&b| b != 0)
        .filter(|b| b.is_ascii_graphic() || **b == b' ')
        .map(|&b| b as char)
        .collect();
    if printable.len() >= 4 {
        printable
    } else {
        hex::encode_upper(bytes)
    }
}

fn truncate(s: &str, max_chars: usize) -> String {
    if s.chars().count() <= max_chars {
        s.to_string()
    } else {
        let cut: String = s.chars().take(max_chars.saturating_sub(1)).collect();
        format!("{cut}…")
    }
}

/// Resolve an ECU specification (`ECM_UDS`, `BSI`, `"Engine"`, or `"7E0:7E8"` / `"0x752:0x652"`).
fn resolve_ecu_target(spec: &str) -> Result<PsaEcuTarget> {
    let trimmed = spec.trim();
    let catalog = psa_can_catalog();

    // Exact ID match (case-insensitive)
    if let Some(t) = catalog.iter().find(|t| t.id.eq_ignore_ascii_case(trimmed)) {
        return Ok(t.clone());
    }

    // Substring match on ID or name
    let lower = trimmed.to_ascii_lowercase();
    if let Some(t) = catalog
        .iter()
        .find(|t| t.name.to_ascii_lowercase().contains(&lower))
    {
        return Ok(t.clone());
    }

    // Parse TX:RX hex format (e.g. 7E0:7E8 or 0x752:0x652)
    if let Some((tx_s, rx_s)) = trimmed.split_once(':') {
        let tx_id = parse_hex_u32(tx_s)?;
        let rx_id = parse_hex_u32(rx_s)?;
        if let Some(t) = catalog
            .iter()
            .find(|t| t.tx_id == tx_id && t.rx_id == rx_id)
        {
            return Ok(t.clone());
        }
        let is_uds = (0x7E0..=0x7E7).contains(&tx_id);
        return Ok(PsaEcuTarget {
            id: format!("ECU_{tx_id:03X}"),
            name: format!("Custom ECU (0x{tx_id:03X}/0x{rx_id:03X})"),
            family: "CUSTOM".to_string(),
            protocol: if is_uds {
                EcuProtocol::Uds
            } else {
                EcuProtocol::Kwp2000Can
            },
            tx_id,
            rx_id,
            pins: CanPinPair::Pins6And14,
            baud: 500_000,
            pad_frames: is_uds,
        });
    }

    let known: Vec<&str> = catalog.iter().map(|t| t.id.as_str()).collect();
    bail!(
        "unknown ECU '{spec}'. Use a catalog ID ({}) or TX:RX hex (e.g. 7E0:7E8)",
        known.join(", ")
    );
}

fn parse_hex_u32(s: &str) -> Result<u32> {
    let clean = s.trim().trim_start_matches("0x").trim_start_matches("0X");
    u32::from_str_radix(clean, 16).with_context(|| format!("invalid hex value: '{s}'"))
}

fn parse_hex_u16(s: &str) -> Result<u16> {
    let clean = s.trim().trim_start_matches("0x").trim_start_matches("0X");
    u16::from_str_radix(clean, 16).with_context(|| format!("invalid hex DID/LID: '{s}'"))
}

fn dtc_family_hint(target: &PsaEcuTarget) -> Option<&'static str> {
    let id = target.id.to_ascii_uppercase();
    if id.contains("ECM") || id.contains("INJ") {
        Some("INJ")
    } else if id.contains("BSI") {
        Some("BMF")
    } else if id.contains("ABS") {
        Some("ABRASR")
    } else {
        None
    }
}

fn enrich_dtc(dtc: &DtcRecord, pack: &DataPack, family_hint: Option<&str>) -> EnrichedDtc {
    let base_code = dtc.code.split('-').next().unwrap_or(&dtc.code);
    let lookup = pack
        .lookup_dtc(&dtc.code, family_hint)
        .ok()
        .flatten()
        .or_else(|| pack.lookup_dtc(base_code, family_hint).ok().flatten());

    let (label, description) = match lookup {
        Some(rec) => (rec.label, rec.description),
        None => match fallback_sae_dtc_label(base_code) {
            Some(lbl) => (lbl.to_string(), None),
            None => ("Unknown / Manufacturer-Specific Fault Code".to_string(), None),
        },
    };

    let mut flags = Vec::new();
    if dtc.confirmed {
        flags.push("CONFIRMED".to_string());
    }
    if dtc.pending {
        flags.push("PENDING".to_string());
    }
    if dtc.test_failed {
        flags.push("ACTIVE".to_string());
    }
    if dtc.mil_on {
        flags.push("MIL".to_string());
    }

    EnrichedDtc {
        code: dtc.code.clone(),
        status_hex: format!("0x{:02X}", dtc.status),
        flags,
        label,
        description,
        raw_hex: hex::encode_upper(&dtc.raw),
    }
}

fn fallback_sae_dtc_label(code: &str) -> Option<&'static str> {
    match code {
        "P0118" => Some("Engine Coolant Temperature Sensor 1 Circuit High"),
        "P0300" => Some("Random/Multiple Cylinder Misfire Detected"),
        "P0301" => Some("Cylinder 1 Misfire Detected"),
        "P0302" => Some("Cylinder 2 Misfire Detected"),
        "P0303" => Some("Cylinder 3 Misfire Detected"),
        "P0304" => Some("Cylinder 4 Misfire Detected"),
        "P0171" => Some("System Too Lean (Bank 1)"),
        "P0172" => Some("System Too Rich (Bank 1)"),
        _ => None,
    }
}

async fn cmd_dtc_read(
    ch: &mut dyn DiagnosticChannel,
    pack: &DataPack,
    ecu_spec: &str,
    json_out: bool,
) -> Result<()> {
    let target = resolve_ecu_target(ecu_spec)?;
    let family_hint = dtc_family_hint(&target);

    let dtcs = {
        let mut sess = EcuSession::connect(ch, &target).await?;
        sess.read_dtcs().await?
    };
    let _ = ch.close_bus().await;

    let enriched: Vec<EnrichedDtc> = dtcs
        .iter()
        .map(|d| enrich_dtc(d, pack, family_hint))
        .collect();

    if json_out {
        println!(
            "{}",
            serde_json::to_string_pretty(&serde_json::json!({
                "ecu": target.id,
                "name": target.name,
                "tx_id": format!("0x{:03X}", target.tx_id),
                "rx_id": format!("0x{:03X}", target.rx_id),
                "count": enriched.len(),
                "dtcs": enriched,
            }))?
        );
        return Ok(());
    }

    print_dtc_list(&target, &enriched);
    Ok(())
}

fn print_dtc_list(target: &PsaEcuTarget, dtcs: &[EnrichedDtc]) {
    println!(
        "=== DTCs for {} ({} — {:03X}/{:03X}) ===",
        target.id, target.name, target.tx_id, target.rx_id
    );
    if dtcs.is_empty() {
        println!("  No fault codes stored.");
        return;
    }
    for d in dtcs {
        let flags_str = if d.flags.is_empty() {
            "-".to_string()
        } else {
            d.flags.join(",")
        };
        println!(
            "  {:<10} [{}] ({})  {}",
            d.code, flags_str, d.status_hex, d.label
        );
        if let Some(desc) = &d.description {
            println!("             {desc}");
        }
    }
}

async fn cmd_dtc_clear(
    ch: &mut dyn DiagnosticChannel,
    ecu_spec: &str,
    json_out: bool,
) -> Result<()> {
    let target = resolve_ecu_target(ecu_spec)?;
    {
        let mut sess = EcuSession::connect(ch, &target).await?;
        sess.clear_dtcs().await?;
    }
    let _ = ch.close_bus().await;

    if json_out {
        println!(
            "{}",
            serde_json::to_string_pretty(&serde_json::json!({
                "ecu": target.id,
                "cleared": true,
            }))?
        );
    } else {
        println!(
            "Cleared all DTCs on {} ({:03X}/{:03X}).",
            target.id, target.tx_id, target.rx_id
        );
    }
    Ok(())
}

async fn cmd_live(
    ch: &mut dyn DiagnosticChannel,
    pack: &DataPack,
    ecu_spec: &str,
    did_specs: &[String],
    json_out: bool,
) -> Result<()> {
    let target = resolve_ecu_target(ecu_spec)?;
    let dids: Vec<u16> = if did_specs.is_empty() {
        match target.protocol {
            EcuProtocol::Uds => vec![0xF40C, 0xF405, 0xF442],
            EcuProtocol::Kwp2000Can | EcuProtocol::Kwp2000KLine => vec![0x01, 0x80],
        }
    } else {
        did_specs
            .iter()
            .map(|s| parse_hex_u16(s))
            .collect::<Result<Vec<_>>>()?
    };

    let mut readings = Vec::with_capacity(dids.len());
    {
        let mut sess = EcuSession::connect(ch, &target).await?;
        for &did in &dids {
            match sess.read_did_or_lid(did).await {
                Ok(data) => {
                    let decoded = decode_live_did(did, target.protocol, &data, pack);
                    readings.push(LiveReading {
                        did: format!("0x{did:04X}"),
                        raw_hex: hex::encode_upper(&data),
                        decoded,
                    });
                }
                Err(err) => {
                    readings.push(LiveReading {
                        did: format!("0x{did:04X}"),
                        raw_hex: String::new(),
                        decoded: format!("ERROR: {err}"),
                    });
                }
            }
        }
    }
    let _ = ch.close_bus().await;

    if json_out {
        println!(
            "{}",
            serde_json::to_string_pretty(&serde_json::json!({
                "ecu": target.id,
                "protocol": format!("{:?}", target.protocol),
                "readings": readings,
            }))?
        );
        return Ok(());
    }

    print_live_readings(&target, &readings);
    Ok(())
}

fn print_live_readings(target: &PsaEcuTarget, readings: &[LiveReading]) {
    println!(
        "=== Live Data for {} ({:?} — {:03X}/{:03X}) ===",
        target.id, target.protocol, target.tx_id, target.rx_id
    );
    println!("{:<10} {:<24} {}", "DID/LID", "Raw Hex", "Decoded Value");
    println!("{}", "-".repeat(72));
    for r in readings {
        println!("{:<10} {:<24} {}", r.did, r.raw_hex, r.decoded);
    }
}

fn decode_live_did(did: u16, proto: EcuProtocol, data: &[u8], pack: &DataPack) -> String {
    // 1. Check DataPack live parameters (supports both 0x00xx OBD PIDs and 0xF4xx UDS DIDs)
    let obd_pid = if (0xF400..=0xF4FF).contains(&did) {
        did & 0x00FF
    } else {
        did
    };
    if let Ok(params) = pack.list_params(None) {
        if let Some(p) = params
            .iter()
            .find(|p| p.did == Some(did) || p.did == Some(obd_pid))
        {
            if let Ok(raw) = extract_bits(data, p.bit_offset, p.bit_len, p.big_endian, p.signed) {
                let val = (raw as f64) * p.factor + p.offset;
                return match &p.unit {
                    Some(u) if !u.is_empty() => format!("{}: {val:.2} {u}", p.label),
                    _ => format!("{}: {val:.2}", p.label),
                };
            }
        }
    }

    // 2. Well-known UDS identification DIDs & PSA KWP2000 live blocks
    match (proto, did) {
        (EcuProtocol::Uds, 0xF190) => format!("VIN: {}", String::from_utf8_lossy(data)),
        (EcuProtocol::Uds, 0xF180) => format!("Boot SW: {}", format_ident_bytes(data)),
        (EcuProtocol::Uds, 0xF18C) => format!("Serial: {}", format_ident_bytes(data)),
        (EcuProtocol::Kwp2000Can | EcuProtocol::Kwp2000KLine, 0x01 | 0xC0) if data.len() >= 4 => {
            let rpm = u16::from_be_bytes([data[0], data[1]]);
            let coolant = (data[2] as i32) - 40;
            let vbat = (data[3] as f32) / 10.0;
            format!("RPM: {rpm} rpm | Coolant: {coolant} °C | Battery: {vbat:.1} V")
        }
        (EcuProtocol::Kwp2000Can | EcuProtocol::Kwp2000KLine, 0x80) => {
            format!("ECU ID: {}", format_ident_bytes(data))
        }
        _ => {
            let ascii = format_ident_bytes(data);
            if ascii != hex::encode_upper(data) {
                format!("ASCII: \"{ascii}\"")
            } else {
                format!("{} byte(s)", data.len())
            }
        }
    }
}

async fn cmd_demo(pack: &DataPack, json_out: bool) -> Result<()> {
    let mut ch = MockPsaVehicleChannel::new();

    // Step 1: Adapter Info
    let caps = ch.capabilities().clone();
    let vbat = ch.read_battery_voltage().await.ok().flatten();

    // Step 2: VIN Read
    let (vin, vin_ecu, vin_proto) = read_vin_any(&mut ch).await?;
    let vehicle = pack.lookup_vin_prefix(&vin)?;

    // Step 3: Global Test Scan
    let catalog = psa_can_catalog();
    let scan_results = run_global_test(&mut ch, &catalog).await;

    // Step 4: Read DTCs on Engine ECU (ECM_UDS)
    let ecm = resolve_ecu_target("ECM_UDS")?;
    let dtcs_before = {
        let mut sess = EcuSession::connect(&mut ch, &ecm).await?;
        sess.read_dtcs().await?
    };
    let _ = ch.close_bus().await;
    let enriched_before: Vec<EnrichedDtc> = dtcs_before
        .iter()
        .map(|d| enrich_dtc(d, pack, dtc_family_hint(&ecm)))
        .collect();

    // Step 5: Read Live Data on Engine ECU
    let demo_dids = [0xF40C_u16, 0xF405, 0xF442];
    let mut live_readings = Vec::new();
    {
        let mut sess = EcuSession::connect(&mut ch, &ecm).await?;
        for did in demo_dids {
            let data = sess.read_did_or_lid(did).await?;
            let decoded = decode_live_did(did, ecm.protocol, &data, pack);
            live_readings.push(LiveReading {
                did: format!("0x{did:04X}"),
                raw_hex: hex::encode_upper(&data),
                decoded,
            });
        }
    }
    let _ = ch.close_bus().await;

    // Step 6: Clear DTCs & Verify
    let dtcs_after = {
        let mut sess = EcuSession::connect(&mut ch, &ecm).await?;
        sess.clear_dtcs().await?;
        sess.read_dtcs().await?
    };
    let _ = ch.close_bus().await;

    if json_out {
        println!(
            "{}",
            serde_json::to_string_pretty(&serde_json::json!({
                "adapter": {
                    "spec": "mock",
                    "capabilities": caps,
                    "battery_voltage": vbat,
                },
                "vin": {
                    "vin": vin,
                    "source_ecu": vin_ecu,
                    "protocol": format!("{vin_proto:?}"),
                    "vehicle": vehicle,
                },
                "global_test": scan_results,
                "dtcs_before_clear": enriched_before,
                "live_data": live_readings,
                "dtcs_after_clear_count": dtcs_after.len(),
            }))?
        );
        return Ok(());
    }

    println!("==================================================================");
    println!("  COCK2000 (CAN & OBD Communication Kit 2000) — End-to-End Mock Demo");
    println!("==================================================================");
    println!();
    println!("[1/6] Adapter Info & Battery Voltage");
    print_adapter_info("mock", &caps, vbat);

    println!();
    println!("[2/6] VIN Read & DataPack Vehicle Resolution");
    print_vin_info(&vin, &vin_ecu, vin_proto, vehicle.as_ref());

    println!();
    println!("[3/6] Global Test ECU Scan");
    print_scan_table(&scan_results);

    println!();
    println!("[4/6] Read DTCs from Engine ECU (ECM_UDS)");
    print_dtc_list(&ecm, &enriched_before);

    println!();
    println!("[5/6] Read Live Data from Engine ECU (ECM_UDS)");
    print_live_readings(&ecm, &live_readings);

    println!();
    println!("[6/6] Clear DTCs & Verify");
    println!(
        "  Cleared DTCs on {} ({:03X}/{:03X}). Remaining DTCs: {}",
        ecm.id,
        ecm.tx_id,
        ecm.rx_id,
        dtcs_after.len()
    );
    println!();
    println!("Demo complete! All 6 diagnostic stages succeeded.");

    Ok(())
}

fn cmd_dam(code: &str, json_out: bool) -> Result<()> {
    let info = pp2000_core::decode_dam(code)
        .map_err(|e| anyhow::anyhow!("invalid DAM/OPR code '{code}': {e}"))?;
    if json_out {
        println!("{}", serde_json::to_string_pretty(&info)?);
    } else {
        println!("=== PSA DAM / OPR Decode ({code}) ===");
        println!("OPR Number:   {}", info.opr);
        println!("Build Date:   {:04}-{:02}-{:02}", info.year, info.month, info.day);
        if let Some(ref fc) = info.factory_code {
            println!(
                "Factory:      {} ({})",
                fc,
                info.factory_name.as_deref().unwrap_or("Unknown")
            );
        }
    }
    Ok(())
}

async fn cmd_correlate(ch: &mut dyn DiagnosticChannel, json_out: bool) -> Result<()> {
    let targets = psa_can_catalog();
    let results = run_global_test(ch, &targets).await;
    let report = pp2000_core::correlate_global_test(&results);
    if json_out {
        println!("{}", serde_json::to_string_pretty(&report)?);
    } else {
        println!("=== Cross-ECU DTC Correlation ===");
        println!("{}", report.summary);
        if !report.root_causes.is_empty() {
            println!("\nPrimary / Root-Cause Faults:");
            for rc in &report.root_causes {
                println!(
                    "  [{}] {} — {:?} ({} cascaded)",
                    rc.ecu_id, rc.dtc.code, rc.category, rc.cascaded_count
                );
            }
        }
        if !report.cascaded_symptoms.is_empty() {
            println!("\nCascaded Network Symptoms:");
            for cs in &report.cascaded_symptoms {
                println!(
                    "  [{}] {} -> likely caused by [{}] {} ({})",
                    cs.ecu_id, cs.dtc.code, cs.root_cause_ecu_id, cs.root_cause_code, cs.reason
                );
            }
        }
    }
    Ok(())
}

async fn cmd_raw(
    ch: &mut dyn DiagnosticChannel,
    ecu_spec: &str,
    hex_req: &str,
    json_out: bool,
) -> Result<()> {
    let target = resolve_ecu_target(ecu_spec)?;
    let clean_hex: String = hex_req.chars().filter(|c| !c.is_whitespace()).collect();
    let req_bytes = hex::decode(&clean_hex)
        .with_context(|| format!("invalid hex payload: '{hex_req}'"))?;
    if req_bytes.is_empty() {
        return Err(anyhow::anyhow!("request hex payload cannot be empty"));
    }

    ch.open_bus(target.bus_config()).await?;
    let resp = ch.transceive(&req_bytes, Duration::from_secs(3)).await?;
    let _ = ch.close_bus().await;

    let req_hex = hex::encode_upper(&req_bytes);
    let resp_hex = hex::encode_upper(&resp);
    let ascii: String = resp
        .iter()
        .map(|&b| if (0x20..=0x7E).contains(&b) { b as char } else { '.' })
        .collect();

    if json_out {
        let out = serde_json::json!({
            "ecu": target.id,
            "tx_id": format!("0x{:03X}", target.tx_id),
            "rx_id": format!("0x{:03X}", target.rx_id),
            "request_hex": req_hex,
            "response_hex": resp_hex,
            "response_ascii": ascii,
        });
        println!("{}", serde_json::to_string_pretty(&out)?);
    } else {
        println!(
            "ECU: {} ({:03X}/{:03X})",
            target.id, target.tx_id, target.rx_id
        );
        println!("TX:  {req_hex}");
        println!("RX:  {resp_hex}");
        println!("ASC: {ascii}");
    }
    Ok(())
}

async fn ui_http_request(
    addr: &str,
    method: &str,
    path: &str,
    body: Option<&serde_json::Value>,
) -> Result<serde_json::Value> {
    use tokio::io::{AsyncReadExt, AsyncWriteExt};

    let host_port = addr
        .trim()
        .trim_start_matches("http://")
        .trim_start_matches("https://")
        .trim_end_matches('/');

    let mut stream = tokio::net::TcpStream::connect(host_port)
        .await
        .with_context(|| {
            format!(
                "could not connect to COCK2000 UI at {host_port} (launch GUI with --cli-control)"
            )
        })?;

    let payload = body.map(|b| b.to_string()).unwrap_or_default();
    let req = format!(
        "{method} {path} HTTP/1.0\r\nHost: {host_port}\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{payload}",
        payload.len()
    );
    stream.write_all(req.as_bytes()).await?;

    let mut raw = Vec::new();
    stream.read_to_end(&mut raw).await?;
    let text = String::from_utf8_lossy(&raw);
    let body_part = text
        .split_once("\r\n\r\n")
        .map(|(_, b)| b)
        .unwrap_or(&text)
        .trim();
    // Handle chunked transfer encoding cleanly if server still chunks
    let json_slice = if let (Some(start), Some(end)) = (body_part.find('{'), body_part.rfind('}')) {
        &body_part[start..=end]
    } else {
        body_part
    };
    let parsed: serde_json::Value = serde_json::from_str(json_slice)
        .with_context(|| format!("invalid JSON from UI control server: {body_part}"))?;
    Ok(parsed)
}

async fn dispatch_to_ui(addr: &str, command: &Commands, _json_out: bool) -> Result<()> {
    let resp = match command {
        Commands::Info | Commands::Adapters => ui_http_request(addr, "GET", "/status", None).await?,
        Commands::Vin => ui_http_request(addr, "GET", "/vin", None).await?,
        Commands::Scan | Commands::Correlate => {
            ui_http_request(addr, "POST", "/scan", Some(&serde_json::json!({}))).await?
        }
        Commands::Dtc { action } => match action {
            DtcAction::Read { ecu } => {
                ui_http_request(addr, "POST", "/dtc/read", Some(&serde_json::json!({ "ecu": ecu })))
                    .await?
            }
            DtcAction::Clear { ecu } => {
                ui_http_request(
                    addr,
                    "POST",
                    "/dtc/clear",
                    Some(&serde_json::json!({ "ecu": ecu })),
                )
                .await?
            }
        },
        Commands::Live { ecu, .. } => {
            ui_http_request(addr, "POST", "/live", Some(&serde_json::json!({ "ecu": ecu }))).await?
        }
        Commands::Raw { ecu, hex } => {
            ui_http_request(
                addr,
                "POST",
                "/raw",
                Some(&serde_json::json!({ "ecu": ecu, "hex": hex })),
            )
            .await?
        }
        Commands::Dam { code } => return cmd_dam(code, true),
        Commands::Demo => {
            ui_http_request(addr, "POST", "/scan", Some(&serde_json::json!({}))).await?
        }
    };

    println!("{}", serde_json::to_string_pretty(&resp)?);
    Ok(())
}
