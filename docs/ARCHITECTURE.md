# PP2000 / DiagBox Native Cross-Platform Architecture Blueprint

This document synthesizes the reverse engineering of the **DiagBox 9.91 + Peugeot Planet 2000 (PP2000) + Lexia** stack from the Windows VM (`HDD_9.91-cl1.vmdk`) into a concrete engineering blueprint for a native, cross-platform replacement targeting **Linux, Windows, Android, and iOS**, with support for **both standard OBD-II adapters and native Actia Evolution XS / Lexia-3 hardware**.

---

## 1. Reverse Engineering Reports

All findings in this blueprint are grounded in five detailed RE reports produced from the VM:

1. **[01-vci-drivers-protocols.md](re/01-vci-drivers-protocols.md)** — Actia USB drivers (`VCommUSB.sys`, UMDF `VCommUsb.dll` + WinUSB), USB VID/PIDs (`0x103A`), 3-phase USB framing (`@`/`A`/`B`/`C`), host DLL stack (`VCIAccess`, `GestComm`, `GestProt`, `PCManager`, `PCMToJ2534`, `PDUXMLnt`, `pt4xsev`), `SUPER.PC`, `.68K`/`.pro` formats, and VCI firmware (`Fujitsu` + `PIC16F` + `LPC2468` BT).
2. **[02-diagbox-runtime.md](re/02-diagbox-runtime.md)** — Multi-process runtime (`LctPOLUX.exe`, `AWRSrv.exe`, `MCComm.exe`, `AWFInterpreter_vc80.exe`), `PocoOSP` bundles, IPSA `.s` flowchart engine, `WebSocketSrv` (`127.0.0.1:62010`) + `FirefoxPortable` UI, and legacy PP2000/Lexia handoff.
3. **[03-diagbox-data-databases.md](re/03-diagbox-data-databases.md)** — All 16 Firebird 2.5 ODS 11.2 `.FDB` databases (`DSD.FDB` 385 MB, `GPC.FDB` 491 MB, `PORTAL.FDB`, `REF_FAM_VEH.FDB`, `RTODX.FDB`, `EOBD.FDB`, etc.), `.DU8` UTF-8 translation format (`0x23142314`), IPSA `.s` trees, `XMLTLCD`, and `532` `Cal*.dll` plugins.
4. **[04-pp2000-lexia-legacy.md](re/04-pp2000-lexia-legacy.md)** — `WINCAD.EXE` (PP2000) & `winlex.exe` (Lexia) Borland/OWL apps, reversed `Decode32.DLL` obfuscation (`MDTEP/*.s`, `LIGNE*.COD`), `.DBZ` dictionary format (`0x13421342`), ODS 10.1 Firebird DBs (`GPC_PP2000.FDB`, `DSD.FDB`, `PP2000V1.FDB`, `BASEMOTR.FDB`), `729` `CAL*.dll` plugins, and legacy K-Line/VAN/BSI protocols.
5. **[05-obd-adapter-and-crossplatform-feasibility.md](re/05-obd-adapter-and-crossplatform-feasibility.md)** — Standard OBD-II adapter compatibility matrix (ELM327 vs STN2120/2255 vs J2534-2 vs SocketCAN vs Actia XS vs DoIP), PSA OBD-16 pinout & electrical realities, OS transport constraints (especially iOS), and cross-platform stack design.

---

## 2. Key Architectural Discoveries

Four findings from the VM dramatically simplify building a modern native replacement:

1. **85–90% of DiagBox & PP2000 is purely data-driven.**
   - `DSD.FDB` (37,129 ECU variants, 11,760 services, 221,942 parameters, 576,253 states, 48,510 scaling formulas, 35,604 hex recognition frames) and `GPC.FDB` (217,290 DTCs, 46,130 screens, 33,044 actuator tests, 11,222 telecoding screens) contain almost all diagnostic knowledge declaratively.
   - The `532` DiagBox `Cal*.dll` + `729` PP2000 `CAL*.dll` binaries are mostly thin generated dispatchers over `DLL_PGP.dll` / `CommCAL.dll`. A single generic protocol & formula engine eliminates >90% of them.
2. **Actia Evolution XS / Lexia-3 uses WinUSB (UMDF) — no custom kernel driver required.**
   - The 64-bit driver (`/Windows/System32/drivers/UMDF/VCommUsb.dll`) sits on top of standard Microsoft WinUSB (`VID 0x103A`, `PID 0xF000/0xF007/0xF008`).
   - Its wire framing is a clean 20-byte ACTIA header + 3-phase bulk exchange (`0x40` `@` send in 251-byte chunks -> `0x41` `A` poll -> `0x42` `B` ready -> `0x43` `C` fetch response), plus plain `SUPER.PC` commands and ASCII/TLV `.68K`/`.pro` protocol configs.
   - This means we can talk to an Actia XS VCI **natively on Linux, Windows, and Android** via `libusb`/`rusb` and Android USB Host API with **zero Windows VM**.
3. **Standard OBD-II adapters work well for modern Peugeots — with critical caveats.**
   - **2005–2024 HS-CAN (500 kbps, pins 6 & 14 — ~90% of modern ECUs)**: Genuine **STN2120/STN2255** adapters (Vgate vLinker MC+/FD+/FS, OBDLink EX/MX+/CX) work across **all 4 platforms including iOS** using `STPX`, `STCSEGR/T 1`, and explicit Flow Control (`ATFCSH`/`ATFCSD`/`ATFCSM 1`) + variable DLC (`ATV1`).
   - **Cheap ELM327 clones fail** on PSA because they lack custom Flow Control (`ATFCSH`/`ATFCSM 1`) required for PSA's asymmetric `0x6xx`/`0x7xx` CAN IDs and overflow on multi-frame ISO-TP dumps.
   - **Body/LS-CAN (125 kbps, pins 3 & 8)** and **pre-2005 multiplexed K-Line (pins 1, 3, 7, 8, 9, 11, 12, 13, 15) & PSA2**: Standard single-bus OBD adapters only wire CAN `6/14` and K-Line `7`. Full legacy coverage requires either native Actia XS USB, a J2534-2 pin-switched adapter, or a passive pin-switching cable.
   - **VAN bus (2001–2005 206/307/406 mux)**: Never reaches the OBD-II connector — the BSI gateways it over K-Line/CAN, so no adapter VAN hardware is needed.
4. **DiagBox's 6-process Windows sprawl collapses into 1 native app.**
   - `LctPOLUX.exe` + `AWRSrv.exe` + `MCComm.exe` + `AWFInterpreter_vc80.exe` + `WebSocketSrv` + `FirefoxPortable` + `fbserver.exe` + `wincad.exe`/`winlex.exe` (15 GB VM) can be replaced by a single in-process **Rust core + cross-platform UI** backed by a ~100 MB compressed SQLite diagnostic pack.

---

## 3. Target System Architecture

```mermaid
flowchart TD
    subgraph UI["Cross-Platform Native UI (Flutter / Dart)"]
        Home["Vehicle / VIN / DAM Selector"]
        GlobalTest["Global Test (ECU Scan)"]
        EcuView["ECU View: DTCs, Live Data, Graphs, Actuators, Telecoding"]
        Guided["Guided Procedure / Tree Runner"]
        Settings["Adapter Manager & Bus Diagnostics"]
    end

    subgraph Core["pp2000-core (Rust Workspace via flutter_rust_bridge)"]
        Session["Session & Context Store (replaces AWRSrv)"]
        TreeEngine["IPSA / SGML Tree Runner (replaces AWFInterpreter)"]
        DiagEngine["DSD / GPC Data-Driven Engine (replaces Cal*.dll)"]
        ProtoStack["Protocol Stack: UDS, KWP2000-CAN (0x6xx/0x7xx), ISO-TP, K-Line, PSA2, DoIP"]
        DataStore["Unified Data Pack Loader (SQLite + zstd + i18n)"]
    end

    subgraph HAL["VCI / OBD Hardware Abstraction Layer (Rust Traits)"]
        StnElm["stn-elm (STN2120/2255 & ELM327 v1.4b+)"]
        ActiaXS["actia-xs (Native USB/BT Actia Evolution XS)"]
        J2534["j2534 (Windows PassThru J2534-1/2 _PS)"]
        SockCAN["socketcan (Linux SocketCAN + can-isotp)"]
        DoIP["doip (ISO 13400 TCP/UDP 13400)"]
    end

    subgraph OS["OS Native Transports"]
        iOS["iOS: CoreBluetooth BLE, Wi-Fi TCP, Ethernet DoIP"]
        Android["Android: USB Host API (Actia/Serial), BT SPP, BLE, Wi-Fi, DoIP"]
        Linux["Linux: libusb (Actia), SocketCAN, /dev/ttyUSB*, BlueZ, Wi-Fi, DoIP"]
        Windows["Windows: WinUSB/libusb (Actia), J2534 DLL, COM, BT/BLE, Wi-Fi, DoIP"]
    end

    UI <--> Core
    Session <--> DiagEngine
    TreeEngine <--> DiagEngine
    DiagEngine <--> DataStore
    DiagEngine <--> ProtoStack
    ProtoStack <--> HAL
    HAL <--> OS
```

### Recommended Tech Stack

| Layer | Choice | Rationale |
|---|---|---|
| **Core Engine & Protocols** | **Rust** (`pp2000-core` workspace) | Memory-safe binary protocol parsing, zero-GC real-time timing (ISO-TP `STmin`, KWP2000 `P2`/`P3`, TesterPresent keepalives), compiles cleanly to Linux, Windows, Android (`NDK`), and iOS (`aarch64-apple-ios`). |
| **UI Framework** | **Flutter** + `flutter_rust_bridge` | True native 60/120fps rendering on Linux, Windows, Android, and iOS from one codebase; rich real-time charting for live data/oscilloscope curves; mature BLE/USB/Wi-Fi platform plugins. *(Alternative: Tauri v2 if web-tech UI is preferred.)* |
| **Diagnostic Storage** | **SQLite** (`rusqlite` / `sqlite3`) + `zstd` | Replaces Firebird 2.5 (ODS 10.1 & 11.2), Borland BDE, `.DU8`/`.DBZ` files, and thousands of loose XML/SGML files with a single zero-daemon, indexed, read-only mobile-friendly database (~80–120 MB). |
| **Offline Data Importer** | **Rust CLI (`pp2000-importer`)** | Clean-room ETL tool that reads a user's own DiagBox/PP2000 installation (or mounted VMDK) and compiles it into a `pp2000.pack` SQLite database + locale bundles. |

---

## 4. Adapter & Platform Support Matrix

### 4.1 Vehicle Generation vs. Adapter Capability

| Peugeot / PSA Era | Vehicle Buses & Protocols | STN2120/2255 (vLinker / OBDLink) | Cheap ELM327 Clone | Native Actia XS (`libusb`) | J2534-2 (`_PS`) | ENET DoIP |
|---|---|---|---|---|---|---|
| **Pre-2001** (106, 206 non-mux, 306, 406 D8) | Multiplexed K-Line (pins 1,3,7,8,9,11–13,15), ISO 9141-2, KWP2000, PSA2 | Pin 7 Engine only (no PSA2, no pin mux) | Unreliable | **Full** | **Full** (if PSA2 supported) | No |
| **2001–2005** (206 mux, 307 T5, 406 D9, 607) | K-Line (Engine/BSI) + VAN (via BSI gateway) + early CAN | Engine/BSI on Pin 7; needs pin-switch for ABS/Airbag | No | **Full** | **Full** | No |
| **2005–2013** (207, 307 T6, 308 T7, 407, 3008 T84) | Full CAN 2004: HS-CAN 500k (6/14) + LS-CAN 125k (3/8), KWP2000-on-CAN (`0x6xx`/`0x7xx`) | **HS-CAN Full** (~90% ECUs); LS-CAN needs 3/8->6/14 cable | **Fails** (no `ATFCSH` / buffer overflow) | **Full** (auto relay mux) | **Full** | No |
| **2013–2020** (208, 308 T9, 3008 P84, 508, EMP2) | CAN 2010: HS-CAN 500k (6/14) + UDS (ISO 14229) | **Full** (all HS-CAN UDS ECUs) | Fails multi-frame | **Full** | **Full** | Partial |
| **2020+** (208 II, 2008 II, 308 III, Stellantis) | HS-CAN + **DoIP** (Ethernet pins 3/11/12/13 + pin 8) + SGW | Read-only HS-CAN (SGW blocks writes) | No | Partial | **Full** | **Full** (SGW for writes) |

### 4.2 OS Transport Capabilities

| Platform | BLE (`STN` / `ELM`) | Wi-Fi TCP (`STN` / `ELM`) | BT Classic SPP | USB Serial (`STN` / `FTDI`) | Native Actia XS USB | J2534-2 | SocketCAN | DoIP Ethernet |
|---|:---:|:---:|:---:|:---:|:---:|:---:|:---:|:---:|
| **Linux** | Yes (BlueZ) | Yes | Yes (`rfcomm`) | Yes (`/dev/ttyUSB*`) | **Yes (`rusb`/`libusb`)** | No | **Yes (native)** | Yes |
| **Windows** | Yes (WinRT) | Yes | Yes (COM) | Yes (COM) | **Yes (`rusb`/WinUSB)** | **Yes (DLL)** | No | Yes |
| **Android** | Yes (BLE) | Yes | Yes (RFCOMM) | Yes (USB Host) | **Yes (USB Host FD -> `rusb`)** | No | No | Yes |
| **iOS** | **Yes (CoreBluetooth)** | **Yes (TCP)** | No (MFi blocked) | No (MFi blocked) | No (MFi blocked) | No | No | **Yes (USB-C Eth)** |

> **Recommended "Normal OBD Adapter" for users across all 4 OSes (including iOS):**
> **Vgate vLinker MC+ / FD+ (BLE)** or **OBDLink CX / MX+** (STN2120/2255 chipsets). They support 4 KB ISO-TP (`STPX`), custom Flow Control headers (`ATFCSH`/`ATFCSM 1`), variable DLC (`ATV1`), and work over BLE on iOS, Android, Linux, and Windows.

---

## 5. Rust HAL & Protocol Engine Design

### 5.1 Two-Tier Hardware Abstraction (`pp2000-hal`)

1. **Tier 1 — `ByteStream` (OS-provided raw link)**:
   - Async read/write over BLE GATT characteristics, Bluetooth SPP, Wi-Fi TCP socket, USB Serial, or USB Bulk endpoints (`libusb` / Android `UsbDeviceConnection` FD).
2. **Tier 2 — `DiagnosticChannel` (Protocol-aware VCI trait)**:
   ```rust
   pub struct AdapterCapabilities {
       pub supports_hs_can: bool,
       pub supports_ls_can_pins_3_8: bool,
       pub supports_kline_mux: bool,
       pub supports_psa2: bool,
       pub supports_doip: bool,
       pub max_isotp_payload: usize,
   }

   pub enum BusConfig {
       CanIsoTp { baud: u32, pins: CanPinPair, tx_id: u32, rx_id: u32, pad_frames: bool },
       KLineKwp { pin: u8, l_pin: Option<u8>, init: KLineInit, baud: u32, target_addr: u8 },
       Psa2 { pin: u8, baud: u32, target_addr: u8 },
       DoIp { target_addr: u16, gateway_ip: std::net::IpAddr },
   }

   #[async_trait]
   pub trait DiagnosticChannel: Send + Sync {
       fn capabilities(&self) -> AdapterCapabilities;
       async fn open_bus(&mut self, cfg: BusConfig) -> Result<(), HalError>;
       async fn transceive(&mut self, request: &[u8], timeout: Duration) -> Result<Vec<u8>, HalError>;
       async fn read_battery_voltage(&mut self) -> Result<Option<f32>, HalError>;
       async fn close_bus(&mut self) -> Result<(), HalError>;
   }
   ```

### 5.2 PSA Protocol Specifics (Directly from VM Findings)

- **PSA KWP2000-on-CAN (2004 architecture)**:
  - Uses asymmetric `0x6xx` / `0x7xx` 11-bit CAN IDs (e.g., `0x6A8` TX / `0x688` RX) with **variable DLC (no 0x00/0x55 filler byte padding)** (`CP_CanFillerByteHandling=0`).
  - Keepalive: `0x3E` (`TesterPresent`) every 3,000 ms; `P2Max = 100 ms`, `P2Star = 6000 ms` (on NRC `0x78`).
  - On STN/ELM adapters: send `ATSP6`, `ATV1`, `ATSH <tx>`, `ATCRA <rx>`, `ATFCSH <tx>`, `ATFCSD 30 00 00`, `ATFCSM 1`, and use `STPX` + `STCSEGR 1` + `STCSEGT 1` on STN chipsets.
- **PSA UDS (2010+ architecture)**:
  - Standard ISO 14229 over ISO 15765-2 (`500 kbps`, pins 6/14), `0x7xx` addressing, `0x10 0x03` Extended Session, `0x19` ReadDTCInformation, `0x22` ReadDataByIdentifier, `0x2E` WriteDataByIdentifier, `0x2F` IOControl, `0x31` RoutineControl, `0x27` SecurityAccess.
- **Native Actia XS Backend (`actia-xs`)**:
  - Opens USB device `VID 0x103A`, `PID 0xF008` / `0xF007` / `0xF000`.
  - Implements the 20-byte ACTIA header + `@` (251B chunked write) -> `A` (poll) -> `B` (ready) -> `C` (read) state machine.
  - Sends `SUPER.PC` channel `0x00` commands (`0xFF` version, `0x04`/`0x05` `.68K` timing load, `0x16` `.pro` binary TLV load, `0x58..0x62` PIC relay mux & voltmeter).

---

## 6. Clean-Room Data Pipeline (`pp2000-importer`)

Instead of shipping copyrighted OEM databases or running Firebird 2.5, our architecture separates the **open-source diagnostic engine** from an **offline ETL importer** (`pp2000-importer`) that users run against their own DiagBox/PP2000 installation:

| Source (in VM / Install) | Extraction Method | Target in `pp2000.pack` (SQLite) |
|---|---|---|
| `PORTAL.FDB`, `REF_FAM_VEH.FDB`, `BASEMOTR.FDB` | Firebird ODS 11.2 / 10.1 reader | `vehicles`, `vin_prefixes`, `vehicle_ecu_families` |
| `DSD.FDB` (DiagBox + PP2000) | Firebird reader | `ecu_variants`, `ecu_recognition`, `services`, `service_params`, `conv_formulas`, `states`, `comparams` |
| `GPC.FDB` + `GPC_PP2000.FDB` + `GPC_QUICKDEF_PP2000.FDB` | Firebird reader | `dtcs`, `screens`, `screen_params`, `actuator_tests`, `telecoding_screens`, `pin_mux` |
| `*.DU8` (magic `0x23142314`) + `*.DBZ` (magic `0x13421342`) + `LIGNE*.COD` | Binary decoder + `Decode32` inverse | `i18n_<lang>.sqlite` (per-locale packs) |
| `tree/**/*.s`, `MDTEP/*.s`, `menu/*`, `XMLTLCD/*.xml` | IPSA/SGML parser + `Decode32` inverse | `procedures` (zstd-compressed JSON/MessagePack ASTs) |
| `CodesDIAG.xml`, `BSI.ini`, `EURO5_MDF_Tool.xml` | XML/INI parser | `van_bsi_gateways`, `protocol_profiles` |

---

## 7. Phased Implementation Roadmap

### Phase 0 — Workspace & Offline ETL Importer
- Initialize Rust workspace (`crates/pp2000-hal`, `crates/pp2000-proto`, `crates/pp2000-data`, `crates/pp2000-core`, `crates/pp2000-importer`, `crates/pp2000-cli`).
- Build `pp2000-importer` to decode `.DU8`, `.DBZ`, `Decode32` (`MDTEP/*.s`), `XMLTLCD`, IPSA `.s` trees, and export Firebird `.FDB` tables into `pp2000.pack` (SQLite).
- Add unit tests against real decoded samples (e.g., Peugeot 206 BSI, 307/308 HS-CAN ECUs).

### Phase 1 — Core Protocol Engine & Standard OBD-II MVP (CLI)
- Implement `pp2000-proto` (ISO-TP, PSA KWP2000-on-CAN `0x6xx`/`0x7xx`, UDS ISO 14229, TesterPresent keepalive).
- Implement `stn-elm` (STN2120/2255 + ELM327 v1.4b+ over Serial/TCP) and `socketcan` (Linux) backends.
- Build `pp2000-cli` capable of: VIN read, Global Test (ECU scan + `DSD` recognition), Read/Clear DTCs, and Live Data decoding with `CONVFORM` scaling & `STATES` lookup on any 2005–2024 Peugeot over a standard STN/OBDLink/vLinker adapter.

### Phase 2 — Native Actia Evolution XS USB Backend
- Implement `actia-xs` backend in `pp2000-hal` using `rusb` (`VID 0x103A`, `PID 0xF008/0xF007/0xF000`, 20-byte header, `@`/`A`/`B`/`C` 3-phase framing, `SUPER.PC`, `.68K`/`.pro` protocol generation).
- Verify USB enumeration, firmware version query (`0xFF`), battery voltage read (`0x58..0x62`), CAN, and multiplexed K-Line relay switching on Linux and Windows without any VM.

### Phase 3 — Cross-Platform Native UI (Linux, Windows, Android, iOS)
- Scaffold Flutter app (`app/`) bound to `pp2000-core` via `flutter_rust_bridge`.
- Wire OS transports:
  - **iOS**: CoreBluetooth BLE (`vLinker MC+/FD+`, `OBDLink CX`) + Wi-Fi TCP.
  - **Android**: BLE + BT Classic SPP + USB Host API (both USB Serial STN and native Actia XS USB FD bridging).
  - **Linux / Windows**: USB Serial + Native Actia XS (`rusb`) + BLE + Wi-Fi TCP + SocketCAN (Linux).
- Implement Vehicle/VIN selector, Global Test dashboard, Fault Code viewer, Live Data tables + real-time charts.

### Phase 4 — Legacy PP2000 Support & Guided Procedures
- Add K-Line Fast Init, 5-Baud Init, `PSA2` 9600-baud, and BSI VAN-gateway (`CodesDIAG.xml`) support.
- Implement the IPSA `.s` / PP2000 `<arbdiag>` Tree Runner for guided diagnostic procedures, service resets, and DPF/FAP maintenance routines.

### Phase 5 — Advanced Diagnostics & Modern Stellantis
- Add Actuator Tests (`TAM`/`TAMSERV`), Standard Telecoding (`XMLTLCD` / `TPMSCREEN`), J2534-2 (`_PS`) Windows backend, and DoIP (ISO 13400) Ethernet backend for 2020+ vehicles.
