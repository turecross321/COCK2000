# DiagBox 9.91 Application Runtime, Workflow Engine & UI Architecture

> **Source**: Read-only reverse engineering of DiagBox 9.91 (`/AWRoot/bin`, `/AWRoot/dtwr`, `/AWRoot/dtrd/tree`, `/APP/COMMON`, `/oud/traceActia`) on Windows NT (IA32).
> **Scope**: Process architecture, PocoOSP plugin framework, SGML flowchart engine, diagnostic/VCI service layer, HTML5/WebSocket MMI, legacy PP2000/Lexia bridge, and runtime execution traces.

---

## 1. Executive Overview & Process Architecture

DiagBox 9.91 (codenamed **PoLuX** / Actia Workshop Framework **AWF**) is a multi-process, plugin-driven diagnostic runtime composed of five cooperating OS processes plus an optional legacy-app subprocess (PP2000 or Lexia):

1. **Launcher (`LctPOLUX.exe`)** — Qt5 bootstrapper that configures `PATH`, verifies Firebird SQL (`fbserver`/`fbguard`), cleans stale processes, starts background daemons in order, and launches the workflow engine.
2. **Shared Context Server (`AWRSrv.exe`)** — *Actia Workshop Registry Server*, a central hierarchical key-value & XML-tree state store with pub/sub notifications (`AWRCli.dll`, controlled via `AWRCmd.exe`).
3. **Multi-Channel Communication Daemon (`MCComm.exe`)** — High-priority vehicle communication server exposing ECU/VCI operations over gSOAP/HTTP (`MCCClientInterface.dll`), backed by `CommVEH32.dll`, `VCIManager_vc80.dll`, and Firebird database `GPC.FDB`.
4. **Workflow / Flowchart Engine (`AWFInterpreter_vc80.exe`)** — The core C++ (MSVC 8.0 / VC80) runtime hosting **POCO Open Service Platform (`PocoOSP.dll`)**. It loads 15 versioned `.bndl` plugins, executes 2D-grid SGML flowcharts (`.s`), coordinates concurrent diagnostic sessions, listens on TCP `55300` for `MCComm` callbacks, and hosts the embedded HTTP + WebSocket UI server on `127.0.0.1:62010`.
5. **HTML5 UI Shell (`FirefoxPortableESR_52_2_0` + `KillerMMI.exe`)** — A kiosk-mode Firefox ESR 52.2.0 browser rendering `/AWRoot/bin/guimmi/HTML5` (Bootstrap 4.4.1 + KendoUI 2018.2.620 + jQuery) over `ws://127.0.0.1:62010/rc`. `KillerMMI.exe` monitors the `AWFInterpreter` PID and terminates the browser when the engine exits.

```mermaid
flowchart TB
    LCT["LctPOLUX.exe (Qt5 Launcher)"]
    FB["Firebird 2.5 (fbserver / fbguard)<br/>GPC.FDB, CAMPAIGN.FDB"]
    AWR["AWRSrv.exe<br/>(Shared Context Registry)"]
    MCC["MCComm.exe<br/>(High-Priority ECU/VCI Server)"]
    PT["PartialTrace.exe (-b)<br/>(Background Trace Collector)"]

    subgraph FI ["AWFInterpreter_vc80.exe (PocoOSP Host + Workflow Engine)"]
        CORE["AWCore + AWCtxt + ExpressionInterpreter<br/>+ FncXML + AWNotif + AWSssPrx"]
        TM["TagManagerService (TCP :55300)"]
        BNDL["13 Domain Tag Bundles<br/>ECUComm, DiagScreen, MMI, GuiPSA,<br/>PortailPSA, Supervisor, Xpert, Measure, ..."]
        WS["WebSocketSrv Bundle<br/>(HTTP + WS :62010)"]
        MMIM["AWMMIMngr + AWMMIStub"]
        CORE --- TM --- BNDL
        BNDL --- MMIM --- WS
    end

    UI["FirefoxPortable ESR 52.2.0<br/>(HTML5 / Bootstrap / KendoUI)"]
    KILL["KillerMMI.exe<br/>(Watchdog)"]
    VCI["VCI Hardware / PassThru / D-PDU API<br/>(CommVEH32 + VCIManager)"]
    LEG["Legacy PP2000 (wincad.exe)<br/>or Lexia (winlex.exe)"]
    EDIAG["Local eDiag Servlet<br/>(HTTP :3739)"]

    LCT -->|1. Check| FB
    LCT -->|2. Spawn + AWRCmd -ping| AWR
    LCT -->|3. Spawn| MCC
    LCT -->|4. Spawn| PT
    LCT -->|5. Spawn| FI

    WS -->|Launch| UI
    WS -->|Spawn watchdog| KILL
    UI <-->|"HTTP /accueil & ws://127.0.0.1:62010/rc (JSON)"| WS

    BNDL <-->|"gSOAP/HTTP (MCCClientInterface)"| MCC
    MCC <-->|"TCP :55300 (AWFIClient)"| TM
    MCC <--> VCI
    MCC --> FB

    CORE <-->|"AWRCli.dll (Shared Context)"| AWR
    MCC <-->|"AWRCli.dll"| AWR
    WS <-->|"AWRCli.dll"| AWR

    BNDL -->|"C_Tag_LaunchPSAData (CLI args)"| LEG
    BNDL <-->|"SoapServerPPO (:8101)"| LEG
    BNDL <-->|"EDiagServices.dll"| EDIAG
```

### Local IPC Port Map

| Port | Bind Address | Listener | Protocol | Purpose |
|---:|---|---|---|---|
| **62010** | `127.0.0.1` | `AWFInterpreter_vc80.exe` (`WebSocketSrv` bundle) | HTTP + WebSocket (`/rc`) | Serves `/AWRoot/bin/guimmi/HTML5` and bi-directional JSON UI commands/events |
| **55300** | `127.0.0.1` | `AWFInterpreter_vc80.exe` (`TagManagerService`) | TCP (`AWFIServer`) | `MCComm.exe` (`AWFIClient.dll`) callbacks into workflow engine |
| **8101** | `127.0.0.1` | `SoapServerPPO.dll` (hosted by `Supervisor` bundle) | gSOAP / HTTP | Inter-process RPC with legacy PP2000/Lexia & PPO tools (`SoapClientPPO.dll`) |
| **8089** | `127.0.0.1` | `AWFInterpreter_vc80.exe` (`[RemoteDebug]`) | TCP | Optional step-by-step (`PAS_A_PAS`) / page-by-page remote flowchart debugger (off by default) |
| **8085 / 8090** | `127.0.0.1` | Legacy `AWMMIStub.ini` (`ServerPort`/`ClientPort`) | Legacy SOAP/HTTP | Superseded in DiagBox 9.x by WebSocket `:62010` (config retained for backward compatibility) |
| **3739** | `localhost` | PSA eDiag local servlet | HTTP | `http://localhost:3739/ResourceServlet/db/html/ibmdiag.html` (closed via `EDiagServices.dll`) |
| **9999** | `127.0.0.1` | `MCComm.exe` (`MCCOMM.ini` `[SOAP]` default) | gSOAP / HTTP | `MCCClientInterface.dll` -> `MCComm.exe` RPC (`ns__MCC*` methods) |

---

## 2. Startup & Process Orchestration (`LctPOLUX.exe`)

Entrypoint: `/AWRoot/bin/launcher/LctPOLUX.exe` (Qt5 MinGW build: `Qt5Core.dll`, `Qt5Gui.dll`, `Qt5Widgets.dll`, `libstdc++-6.dll`). Configured by `/AWRoot/bin/launcher/ap.ini`, `prereq.ini`, and `lctreq.ini`.

Observed exact boot sequence from `/AWRoot/dtwr/trace/traceLauncher/TraceLauncher_2026-07-19.log`:

1. **Environment Setup**: Prepends `/AWRoot/bin/lib/`, `/AWRoot/bin/common/`, `/AWRoot/bin/lib/firebird250/` to `PATH`.
2. **Firebird Check**: Verifies `fbserver.exe` and `fbguard.exe` are running (waits up to `WAIT_FIREBIRD=5`s).
3. **Update Check (`MAJ@`)**: Checks `/AWRoot/dtwr/updt/majdist.tmp`; if present, runs `AWRCmd.exe -stop` (`[CLOSE_BEFORE_MAJ@]`) and applies pending updates via `FileManager.dll`.
4. **Consistency Check (`[TEST_APPLI_FONCTIONNELLE]`)**: Checks the 4 core processes (`AWFInterpreter_vc80.exe`, `AWRSrv.exe`, `MCComm.exe`, `diagnostic.exe`). If partially running ("Appli inconsistent"), kills all four before proceeding.
5. **Pre-Launch Sequence (`[PRE_LCT]`)**:
   1. `/AWRoot/usr/SPS/ManageSPS.bat` (blocking, invisible)
   2. `/AWRoot/bin/common/rsvr/AWRSrv.exe` (non-blocking, `HIGH_PRIORITY_CLASS`)
   3. `/APP/ddc/bin/DdcAppCleaner.exe` (blocking)
   4. `/AWRoot/bin/common/rcmd/AWRCmd.exe -ping 2 200` (blocking readiness probe until `AWRSrv` responds)
   5. `/AWRoot/bin/common/mcc/MCComm.exe` (non-blocking, `HIGH_PRIORITY_CLASS`)
   6. `/AWRoot/usr/PartialTrace/PartialTrace.exe -p` (blocking purge/prepare)
   7. `/AWRoot/usr/PartialTrace/PartialTrace.exe -b` (non-blocking background collector)
6. **Final Launch**: Starts `/AWRoot/bin/fi/AWFInterpreter_vc80.exe` (`NORMAL_PRIORITY_CLASS`) and exits after splash duration (`SPLASH_DURATION=2`s).

---

## 3. Service & Plugin Framework (`PocoOSP.dll`, Bundles & Addons)

### 3.1 POCO Open Service Platform (`PocoOSP.dll`)

`AWFInterpreter_vc80.exe` embeds **POCO OSP** (a C++ OSGi-inspired modular service container). In `AWFInterpreter_vc80.ini`:

```ini
[osp]
codeCache        = ${application.dir}cache
bundleRepository = ${application.dir}bndl
data             = ${application.dir}data
```

- **Bundle Format (`.bndl`)**: Standard ZIP archives containing:
  - `META-INF/manifest.mf` (`Bundle-SymbolicName`, `Bundle-Version`, `Bundle-Activator`, `Bundle-RunLevel: 400`, `Bundle-LazyStart: false`, `Require-Bundle` semver ranges)
  - `bin/Windows_NT/IA32/*.dll` (extracted on demand to `/AWRoot/bin/fi/cache/`)
  - Optional `bundle.properties`
- **Version Resolution**: `/AWRoot/bin/fi/bndl/` contains **115 `.bndl` files** across multiple historical versions accumulated by incremental updates. At startup, `com.osp.BundleRepository` scans all `.bndl` files and selects the **highest semantic version** for each `Bundle-SymbolicName`.
- **Lifecycle**: `Load` → `Resolve` (extract DLLs to `cache/` if newer) → `Start` (`LoadLibrary` + `BundleActivator::start()`).

### 3.2 Active Bundle Inventory & Dependency Graph (DiagBox 9.91)

| Bundle Symbolic Name | Active Version | Primary DLL(s) | Dependencies (`Require-Bundle`) | Registered OSP Services / Role |
|---|---:|---|---|---|
| `fr.actia.AWF.TagManagerService` | `9.12.0` | `fr.actia.AWF.TagMngr_vc80.dll` | *(core)* | `fr.actia.AWF.TagManagerService`; TCP server on `:55300`; central tag registry |
| `fr.actia.AWF.tags.MMI` | `6.5.0` | `fr.actia.AWF.tags.MMI_vc80.dll` | `TagManagerService` | Generic screen, menu, input, jump-to-panel & back-jump flowchart tags |
| `fr.actia.AWF.services.POLUX_FAC` | `3.20.0` | `fr.actia.AWF.services.FAC_vc80.dll`, `POLUX_OA.dll` | `TagManagerService`, `MMI` | `fr.actia.AWF.FACService`; PoLuX feature/access control service |
| `fr.actia.AWF.tags.ECUComm` | `8.4.0` | `fr.actia.AWF.tags.ECUComm_vc80.dll`, `FncCom_vc80.dll`, `FncMPM_vc80.dll`, `DTCProcessor_vc80.dll`, `ATProcessor_vc80.dll`, `AWECUFrames_vc80.dll`, `IdentificationDataLibU_vc80.dll` | `TagManagerService` | `fr.actia.AWF.ECUCommService`, `fr.actia.AWF.DTCService`; ECU session/DTC/parameter/actuator tags |
| `fr.actia.AWF.tags.MathAndLogic` | `5.6.0` | `fr.actia.AWF.tags.MathAndLogic_vc80.dll`, `wkhtmltox.dll` (45 MB) | `TagManagerService` | `<LogicalTest>`, `<Clear>`, arithmetic/buffer manipulation, HTML-to-PDF export |
| `fr.actia.AWF.tags.DiagObjECUComm` | `6.5.5` | `fr.actia.AWF.tags.DiagObjECUComm_vc80.dll` | `TagManagerService`, `MMI`, `ECUComm`, `MathAndLogic` | Object-oriented ECU communication tags |
| `fr.actia.AWF.tags.DiagScreen` | `7.5.0` | `fr.actia.AWF.tags.DiagScreen_vc80.dll`, `AWVehDataLibU_vc80.dll`, `GreenLibLibU_vc80.dll`, `MpmXmlLogger_vc80.dll` | `TagManagerService`, `ECUComm`, `MMI` | `fr.actia.AWF.TSMethod`; Global Test, Read/Clear DTC, Live Parameters (MPM), ECU Data Write screens |
| `fr.actia.AWF.tags.GuiPSA` | `6.37.1` | `fr.actia.AWF.tags.GuiPSA_vc80.dll` | `TagManagerService`, `MMI` | PSA-specific GUI screens, DDC integration, XSL report rendering, eDiag bridge |
| `fr.actia.AWF.tags.Measure` | `6.37.2` | `fr.actia.AWF.tags.Measure_vc80.dll` | `TagManagerService`, `GuiPSA` | Oscilloscope / breakout-box / physical measurement tags & reference curves (`/AWRoot/dtrd/asc`) |
| `fr.actia.AWF.tags.Modernisation` | `1.0.6` | `fr.actia.AWF.tags.Modernisation_vc80.dll` | `TagManagerService`, `MMI` | Recall / service campaign execution (`CAMPAIGN.FDB`, `/AWRoot/dtrd/xml/campaign`) |
| `fr.actia.AWF.tags.PortailPSA` | `6.38.1` | `fr.actia.AWF.tags.PortailPSA_vc80.dll` | `TagManagerService`, `GuiPSA`, `ECUComm`, `DiagScreen`, `MMI` | `fr.actia.AWF.AOBT_SignalStrength`; Portal UI, VIN detection, Telediag, eDiag, **Legacy PP2000/Lexia launcher** |
| `fr.actia.AWF.tags.Supervisor` | `6.37.1` | `fr.actia.AWF.tags.Supervisor_vc80.dll` | `TagManagerService`, `GuiPSA`, `ECUComm`, `DiagScreen`, `MMI` | `fr.actia.AWF.GTNavigationService`; Top-level supervisor session, `SoapServerPPO`, screenshots, software updates |
| `fr.actia.AWF.tags.VehMaintenance` | `4.4.0` | `fr.actia.AWF.tags.VehMaintenance.dll`, `ACReportLibU_vc80.dll` | `TagManagerService`, `MMI` | Maintenance & AC CheckUp (`CheckUpClim`) workflows and XML reports |
| `fr.actia.AWF.tags.WebSocketSrv` | `1.26.1` | `fr.actia.AWF.tags.WebSocketSrv_vc80.dll` | `TagManagerService`, `GuiPSA` | Embedded HTTP + WebSocket server (`127.0.0.1:62010`), launches FirefoxPortable & `KillerMMI.exe` |
| `fr.actia.AWF.tags.Xpert` | `6.37.2` | `fr.actia.AWF.tags.Xpert_vc80.dll` (5.8 MB) | `TagManagerService`, `GuiPSA`, `ECUComm` | `GTGroupSpecificities`, `OutputFiles`, `EcuOpen`, `GTPropertiesService`, `Menu`, `LectDef`, `MPM`; Expert/Repair/Telecoding (`stcapi_v9.dll`, `SeravAccess.dll`), Battery test, PVN/DCU/Tlcd reports |

### 3.3 Addons (`/AWRoot/bin/fi/adn`)

`/AWRoot/bin/fi/adn/` contains `libadn.dll` (Qt5: `Qt5Core`, `Qt5Network`, `Qt5Xml`), configured by `libadn.xml`. It is the **Actia Download Network (ADN)** online update client (`initUpdInter`, `downloadUntil`, `getVersionInfo`, `sendInstallStatus`), communicating with `actiaadn.com:443/client/v1/api`, extracting packages via `7z.dll` + `FileManager.dll` into `/AWRoot/dtwr/updt/Appli/MAJDIST`, and writing `/AWRoot/dtwr/updt/majdist.tmp` for the launcher to apply on next restart.

---

## 4. Workflow / Flowchart Engine

### 4.1 Core Engine Modules (`/AWRoot/bin/fi/`)

| Module | Dependencies | Responsibilities |
|---|---|---|
| **`AWFInterpreter_vc80.exe`** | `AWCore`, `AWCtxt`, `AWMMIMngr`, `AWTraceMngr`, `AWNotif`, `AWSssPrx`, `fr.actia.AWF.tags.core`, `VDA_vc80`, `PocoOSP` | Host process. Initializes `FlowchartInterpretor` and `Open Service Platform` subsystems, loads `Menu0000.s` as the root `Superviseur` session. |
| **`AWCore_vc80.dll`** | `AWCtxt`, `AWMMIMngr`, `AWNotif`, `AWSssPrx`, `AWTraceMngr`, `XMLTraceGenU`, `libxml2A`, `LtXmlLib5AU`, `PocoOSP` | Flowchart loader (`C_TreeLoader::LoadTree`), cell state machine (`C_TreeSession`), call stack (`SP=0..N`), multi-session scheduler, process manager (`ProcessManager::LaunchExe`). |
| **`AWCtxt_vc80.dll`** | `SharedContextLibU_vc80`, `AWNotif`, `AWSssPrx`, `XMLTraceGenU`, `LtXmlLib5AU` | Session variable & buffer store (`TextBuffer`, `GlobalTextBuffer`, typed containers). Operates in `DATA_STORAGE_MODE=MIRROR` (syncs local flowchart variables into `AWRSrv.exe` shared context with `PERSISTENT` lifetime). |
| **`fr.actia.AWF.tags.core_vc80.dll`** | `AWCore`, `AWCtxt`, `ExpressionInterpreter`, `VDA_vc80`, `AWMMIMngr`, `AWNotif` | Built-in structural flowchart tags (`<Start>`, `<End>`, `<Act>`, `<Test>`, `<Switch>`, `<SubTree>`, `<MsgScreen>`, `<DiagScreen>`, session spawning). |
| **`ExpressionInterpreter_vc80.dll`** | Standalone C++ | Lexer/parser/evaluator (`C_Expr_Interpreter`, `C_Expr_Syntaxer`, `C_Expr_Semanter`) with `CheckSyntax()` and `Evaluate()` for expressions inside flowchart conditions and assignments. |
| **`FncXML_vc80.dll`** | `libxml2A`, `libxsltA`, `libexsltA`, `libxmlsecA`, `libxmlsec-opensslA`, `Sm32.dll`, `UTF8Converter.dll` | XML decryption (`FNCXML_DecryptProjectXML`), dictionary translation (`@Pxxx-DICO` / `@T...` via `Sm32.dll`), XSLT projection (`FNCXML_ProjectBufferXML`), and XPath queries (`FNCXML_XPath_GetString`/`GetInt`). |
| **`VDA_vc80.dll` + `VDA.xml`** | — | Vehicle Data Access layer for reading vehicle/ECU metadata trees. |
| **`AWTraceMngr_vc80.dll` + `XMLTraceGenU_vc80.dll` + `fifo.xml`** | `log4cxx_AW`, `libxmlsec` | Structured XML session trace generator (`EngineLog_Header.xml`, `EngineLog_Content.xml` AES-256-CBC encrypted XML elements, rotated into `/AWRoot/dtwr/trace/traceTool/Trace_<date>.xml`). `fifo.xml` maintains a FIFO ring buffer of local trace files (`TRACE_NBFILES=10`, `MAXSIZE=15728640`). |

### 4.2 SGML Flowchart Format (`.s` Files)

All diagnostic workflows live in `/AWRoot/dtrd/tree/` as **plaintext SGML** files (`<!DOCTYPE Tree SYSTEM "IPSA.dtd">`), authored in Actia's `ime2` visual flowchart editor.

A flowchart is a **2D coordinate grid** of cells inside `<cel>...</cel>`:
- Each cell has grid coordinates `posc` (column), `posl` (line), and a unique `ident`.
- Control flow edges are encoded directly as destination coordinates:
  - Linear cells (`<Start>`, `<Act>`, `<SubTree>`, `<DiagScreen>`, `<MsgScreen>`): `destc`, `destl`.
  - Branch cells (`<Test>`): `destyesc`/`destyesl` and `destnoc`/`destnol`.
  - Multi-way branches (`<Switch>`): `<SwitchTest type="EQUAL">` with `<TargetCell destc=... destl=...>`.
- Cells embed **plugin tags** dispatched through `fr.actia.AWF.TagManagerService`:
  - `<Act><Supervisor><InitSupervisor/></Supervisor></Act>` → handled by `Supervisor` bundle.
  - `<Test><MathAndLogic><LogicalTest>...</LogicalTest></MathAndLogic></Test>` → handled by `MathAndLogic` bundle.
  - `<DiagScreen><PSAGenericScreen><DynaMenuScreen>...</DynaMenuScreen></PSAGenericScreen></DiagScreen>` → handled by `GuiPSA` / `PortailPSA` / `MMI` bundles.
- Translatable strings use thesaurus tokens: `@P928-POLUXPORT` (phrase ID 928 in dictionary `POLUXPORT`) or `@T...` / `@TTBT...` (inline literal text), resolved by `FncXML_vc80.dll` + `Sm32.dll`.
- **Sub-flowcharts & Concurrent Sessions**: `<SubTree FileName="..." IsCritical="NO">` pushes a frame onto the session call stack (`SP=0 → SP=1 → SP=2 → SP=3`). Independent tabs (`Superviseur`, `Portail`, `MP`, `xpert`, `diagnostic`, `TeleXXProgressThread`) run as concurrent `C_TreeSession` threads sharing state through `AWRSrv.exe`.

---

## 5. Diagnostic Service & Communication Layer

### 5.1 Vehicle Communication (`MCComm.exe` & `MCCClientInterface.dll`)

To isolate real-time ECU/VCI I/O from the UI and workflow interpreter, vehicle communication runs in a separate `HIGH_PRIORITY_CLASS` process (`/AWRoot/bin/common/mcc/MCComm.exe`):

- **Client Proxy (`MCCClientInterface.dll`)**: Loaded by the `ECUComm` bundle (`WorkPath = ..\common\`, `CommDllName = MCCClientInterface.dll`). Exposes a C API (`_COM_Init`, `_COM_OpenSession`, `_COM_CalcOpen`, `_COM_CalcExecFunc`, `_COM_PerformEcuFunc`, `_COM_GetValParam`, `_COM_ReadVoltage`, `_COM_FamilyGetList`, `_COM_FamilyGetCalc`, `_COM_GetMvciList`, `_COM_DoMvciPairing`, `_COM_DoMvciUpdate`, `_COM_ECUFrm_*`) that marshals calls over **gSOAP/HTTP** (`ns__MCC*` functions, confirmed in `TraceComm_*.log`) to `MCComm.exe`.
- **VCI Token Arbitration**: Inside `AWFInterpreter`, `CVCISessionManager::OpenSession` enforces a **reference-counted per-thread VCI token lock** (`FI token LOCK: ref count=1`, `ref count=2`) so concurrent sessions (`Portail`, `xpert`, `MP`) cannot interleave VCI commands.
- **Communication Stack inside `MCComm.exe`**:
  - `CommVEH32.dll` / `CommCAL.dll` — PSA vehicle & ECU protocol stack.
  - `VCIManager_vc80.dll` (`VCIManager.xml`) — Scans for PassThru J2534 (`enablePthruScan=1`, filter `ACTIA Tlse`) and ISO 22900-2 D-PDU API (`enablePDUAPIScan=1`) interfaces, plus Bluetooth VCI pairing (`BtPair.dll`) and firmware updates (`MajDevice.dll`).
  - `GPC.FDB` (`/AWRoot/dtrd/comm/data/GPC.FDB`) — Firebird 2.5 database containing ECU communication descriptors, diagnostic jobs (`EFFDEF`, `LECTDEF`, `TA_GEN`, `TELECODAGE_GEN`, `TAGENSIHM`), and parameter decoding metadata.
  - `FncCom_vc80.dll`, `FncMPM_vc80.dll`, `DTCProcessor_vc80.dll`, `ATProcessor_vc80.dll`, `AWECUFrames_vc80.dll` — Protocol job execution, live parameter measurement (MPM), DTC parsing, actuator tests (AT), and raw frame capture (filtered by `InitECUFrames.Filter = R50|RC1|RC2|R01`).
  - `DBXFormattingAPI.dll` — Loaded dynamically by `APIFormatManager` inside `ECUComm` to provide 12 specialized parameter formatters (e.g., `API_CODE_INJECTEUR`, `API_DATE_from_AAAAMMJJ_BCD`, `API_MIN_SEC_2OCTETS`, `API_TEMPS_ECOULE_7OCTETS`).
  - `AWFIClient.dll` — Connects back to `AWFInterpreter`'s `TagManagerService` on TCP `55300` to push progress/status callbacks.
  - `SimVehicle.dll` — Supports `CommunicationMode = Simulated` for offline testing (`DiagPR`).

### 5.2 Shared Context (`AWRSrv.exe` & `AWRCli.dll`)

`AWRSrv.exe` (`/AWRoot/bin/common/rsvr/`) is a multi-client registry server (configured by AES-256-CBC encrypted `AWRSrv.xml`, templated by `Template.xml`). Clients link `AWRCli.dll` (and `SharedContextLibU_vc80.dll`):
- Directory/value CRUD: `AWRC_CreateDirectory`, `AWRC_CreateValue`, `AWRC_GetStringValueByName_utf8`, `AWRC_SetBoolValue`, etc.
- Bulk XML tree exchange: `AWRC_GetXMLDataTree` (default 1 MB buffer in `WebSocketSrv`), `AWRC_AddXMLDataTree`.
- Reactive pub/sub: `AWRC_AddNotificationRequestEx` notifies subscribers when paths like `/MISC/ApplicationData` or ECU/VIN nodes change.

### 5.3 Auxiliary Diagnostic Services

| Module | Exports / Config | Role |
|---|---|---|
| **`EDiagServices.dll`** | `EDiagServices_API_closeEdiag`; `EDiagServices.ini` (`TIMEOUT=10`) | Controls the local PSA eDiag web service (`http://localhost:3739/ResourceServlet/db/html/ibmdiag.html`); invoked by `PortailPSA` when switching operations or closing a vehicle session. |
| **`FaultLogReportLibU_vc80.dll`** | Uses `LtXmlLib5AU_vc80.dll` | Serializes ECU fault logs (JDD / *Journal Des Défauts*) into structured XML for XSLT report generation. |
| **`Drv_BB32.dll` + `GestBBP.dll`** | `_BBP32_EnumDevices`, `_BBP32_InitialiseBoard`, `_BBP32_ActivateRelay`, `_BBP32_ActivateLED`, `_BBP32_ProbePointRodding`, `_BBP32_CableDetection`, `_BBP32_FaultDetection`, `_BBP32_ReadEEPROM_ACTIA` | Hardware driver for Actia's physical **Breakout Box / Measurement Board** (used by `fr.actia.AWF.tags.Measure` alongside `GestMes.dll` / `Mesure32.dll`). |
| **`AWNotif_vc80.dll`** | `C_NotificationCenter`, `C_ContainerNotification`, `C_SessionNotification`, `C_NavigationNotification`, `C_FileNotification` | In-process synchronous/asynchronous event bus inside `AWFInterpreter_vc80.exe` (built on `PocoFoundation`). |
| **`AWSssPrx_vc80.dll`** | `C_SessionManagerMediator` | Thin mediator decoupling `AWCore`, `AWCtxt`, and `AWMMIMngr` from the concrete session manager. |
| **`DDCServices.dll` + `psalance.exe`** | `/APP/DDC/bin/psalance.exe -start/-stop DDC_ACTIDIAG` | PSA **DiagBox Data Center (DDC)** service for online connectivity checks, authentication, and EDDA notifications (`psaRefreshPPO.exe`). |
| **`TelediagServer.dll` / `TelediagServicesClient.dll`** | `TelediagServices_API_GetTicketInfos`, `SubmitSessionStatus` | Remote guided diagnostic (Telediag) session coordination with virtual PassThru VCI (`DUNASYS-Device1`). |

---

## 6. UI / MMI Layer (`guimmi` & WebSocket Pipeline)

DiagBox 9.91 replaced its older native/XUL/SOAP `diagnostic.exe` UI with a **decoupled HTML5 single-page-per-tab web frontend** served directly by `AWFInterpreter_vc80.exe`:

### 6.1 Backend-to-Frontend Pipeline

1. **Screen Construction**: A flowchart tag (`DiagScreen`, `MMI`, `GuiPSA`) constructs an abstract XML UI screen description using `GUI_DescrLibU_vc80.dll` and submits it via **`AWMMIMngr_vc80.dll`**.
2. **MMI Stub (`AWMMIStub_vc80.dll`)**: Exposes the unified C API (`ClientCreateApplication`, `ClientCreateWindow`, `ClientBuildScreen`, `ClientAddScreenItems`, `ClientUpdateScreenItems`, `ClientShowMsg`, `ServerWaitForUserAction`, `ServerWaitForEvent`). Built on `PocoNet` + `PocoJSON` + `PocoXML`, it forwards calls to the `WebSocketSrv` bundle on `127.0.0.1:62010` (with `NotificationTimeout=180`s).
3. **XML → Translation → JSON Projection (`fr.actia.AWF.tags.WebSocketSrv`)**:
   - Uses `FncXML_vc80.dll` to translate thesaurus tokens (`\AWRoot\dtrd\trans\Language.ini`) and transform XML screen/curve payloads into JSON via XSLT stylesheets:
     - `/AWRoot/bin/guimmi/HTML5/toolkit/Json/XSL/xmltojson.xsl`
     - `/AWRoot/bin/guimmi/HTML5/toolkit/Json/XSL/curves.xsl`
   - Pushes JSON RPC-style frames (`{"method": {"name": "UPDATESCREENITEM", ...}}`) over WebSocket to connected browser tabs.
4. **Browser Lifecycle**: On `WebSocketSrv` bundle startup, it launches:
   - `/AWRoot/bin/guimmi/browser/FirefoxPortableESR_52_2_0/FirefoxPortable.exe` → `http://127.0.0.1:62010/accueil`
   - `/AWRoot/usr/KillerMMI/KillerMMI.exe <FI_PID> <MMI_PID>` — watches `<FI_PID>` and kills `<MMI_PID>` immediately when `AWFInterpreter_vc80.exe` terminates.

### 6.2 HTML5 Frontend Architecture (`/AWRoot/bin/guimmi/HTML5/`)

- **Stack** (`guimmi.ini` v1.23.2.0): Bootstrap `v4.4.1`, KendoUI `v2018.2.620`, jQuery, Font-Awesome `4.5.0`.
- **Application Tabs (`onglets/`)**: `accueil` (Portal), `diagnostic`, `documentation`, `mesures`, `traces`, `xpert`.
- **WebSocket Client (`toolkit/awtoolkit/js/serverController.js`)**:
  - Opens `ws://127.0.0.1:62010/rc` per `ClientId`.
  - Handshake on `onopen`: sends `{"ClientId": "<id>", "Status": ""}`.
  - Heartbeat: 10-second `MMIPingPongInterval`, 90-second `MMIWebSocketReceiveTimeout`, auto-reconnect up to `RETRY_MAX_NUMBER = 5` (1s backoff).
  - Sends `"ACK"` on `UPDATESCREENITEM` and serializes user button clicks / selections back to `ServerWaitForUserAction`.
- **Declarative Layout Controllers (`toolkit/awtoolkit/js/`)**: `layoutsFactory.js` maps screen `PatternName` values from `.s` flowcharts (e.g., `LIST_LAYOUT`, `ECUDATA_2_LAYOUT`, `RICH_ECUDATA_LAYOUT`) to dedicated JS controllers:
  - `dtcLayoutController.js` (DTC list), `FFLayoutController.js` (Freeze Frames), `jddLayoutController.js` (Fault Log)
  - `ecudataLayoutController.js` / `ecudata2` / `ecudata3` / `richecudata` (Live parameters & telecoding)
  - `machineLayoutController.js` (Oscilloscope / measurement), `telexxindicatorLayoutController.js` (Telecoding/flashing progress), `visutraceLayoutController.js` (Trace viewer), `simpleLayoutController.js`, `genericLayoutController.js`, `listGridLayoutController.js`.

---

## 7. Legacy PP2000 (`/APP/OUTILREP`) & Lexia (`/APP/LEXIA`) Integration

For older Peugeot/Citroën vehicles (VAN/CAN-VAN or pre-PoLuX architectures), DiagBox acts as a launcher and context broker for legacy 32-bit **PP2000** (`/APP/OUTILREP/EXE/wincad.exe`) and **Lexia** (`/APP/LEXIA/EXE/winlex.exe`).

### 7.1 Routing Decision (`/AWRoot/dtrd/tree/script_choiceappli.s`)

1. After vehicle selection and VIN/architecture detection (`script_choicearchi.s` → `script_vinandprotocol.s` → `Vehicle/gen/script_detectVINauto.s`), `tree_startPortal.s` invokes `script_choiceappli.s` (*"Routage ancienne/nouvelle application"*).
2. `<PortalNavigation><SetApplication/></PortalNavigation>` checks the vehicle catalog and sets `TextBuffer("OLD_APP") = "YES"` for legacy vehicles.
3. If `OLD_APP != "YES"` → collects remaining vehicle info (`<GetLastInfo/>`) and enters native DiagBox via `<SubTree FileName="tree_loadingpolux.s"/>`.
4. If `OLD_APP == "YES"`:
   - Rejects if Telediag is active (`TDIAG_STARTED == "YES"`).
   - Displays `<MenuApplicationQuery/>` (PP2000 / Lexia / Scantool / Diagtool).
   - Prompts for RPO/DAM (`<GetLastInfo/>`) and gathers context (`Vehicle/gen/script_vehicle_context_information.s`).
   - Executes `<DiagScreen><PSAGenericScreen><DynaLaunchApp><LaunchData><LaunchPSAData/></LaunchData></DynaLaunchApp></PSAGenericScreen></DiagScreen>`.

### 7.2 Launch & IPC Mechanism (`C_Tag_LaunchPSAData` in `PortailPSA`)

- **32-bit vs 16-bit Switch**: Reads `LegacySoftWare.SwitchFile = \APP\COMMON\CommonInfo.ini` (`[GENERAL] Version=2.0, Generation=32BITS`).
- **Window Matching**: Uses `Title.PP2000 = Peugeot Planet 2000 (8` and `Title.LEXIA = Lexia v7` (from `AWFInterpreter_vc80.ini`) to track/focus the legacy window.
- **Context Handoff via Command-Line Parameters**: `C_Tag_LaunchPSAData` builds structured key-value launch arguments for `wincad.exe` / `winlex.exe` including:
  - `shtNoVehicule=` (vehicle ID, or `DIAGTOOL` for generic OBD)
  - `shtNoVin=` (17-char VIN)
  - `ppsVehArchi=` (electrical architecture, or `DIAGTOOL`)
  - `ppsDAM=` (RPO / DAM build number)
  - `ppsMot=` (engine code), `ppsSil=` (silhouette/body), `ppsNch=` (chassis)
- **Shared Config & RPC**:
  - `/APP/COMMON/common_desk.properties` shares proxy and PSA server URLs (`DIAG_SERVER_URL`, `SCHEMA_URL`).
  - `SoapServerPPO.dll` (started by `Supervisor` on `127.0.0.1:8101`) and `SoapClientPpo.dll` provide bidirectional SOAP RPC between DiagBox and legacy PPO/PP2000/Lexia processes.
  - Before handing off, DiagBox releases its VCI token (`CVCISessionManager::CloseSession`) so the legacy app can claim the VCI exclusively.

---

## 8. End-to-End Diagnostic Session Execution Trace

Reconstructed directly from real VM logs (`TraceLauncher_2026-07-19.log`, `AWFInterpreter_vc80.log`, `DbgOut.txt`, `TraceComm_2021-03-01-21.59.47.log`, `WebSocketSrv_2026-07-19.log`, `KillerMMI_2021-03-01.log`):

1. **Boot (`0.0s – 21.0s`)**: `LctPOLUX.exe` verifies `fbserver`/`fbguard`, starts `AWRSrv.exe`, polls `AWRCmd.exe -ping 2 200`, starts `MCComm.exe` and `PartialTrace.exe -b`, then spawns `AWFInterpreter_vc80.exe`.
2. **OSP & Plugin Init (`+0.0s – +18.9s`)**:
   - `AWFInterpreter` initializes `FlowchartInterpretor` and `Open Service Platform`.
   - Scans 115 `.bndl` files in `bndl/`, selects the 15 highest-version bundles, verifies DLLs in `cache/`, and starts them in dependency order.
   - `TagManagerService` opens TCP listener on `:55300`.
   - `ECUComm` loads `DBXFormattingAPI.dll` (12 formatting functions) and connects to `MCComm.exe`.
   - `WebSocketSrv` starts HTTP/WS server on `:62010`, spawns `FirefoxPortable.exe http://127.0.0.1:62010/accueil` and `KillerMMI.exe`.
   - Browser connects to `ws://127.0.0.1:62010/rc` (`Client request event received`); `Xpert` finishes registering services (`Startup complete`, total ~18.9s).
3. **Supervisor & Parallel Session Spawn**:
   - `C_TreeLoader::LoadTree` parses `Menu0000.s` (`Session=Superviseur, SP=0`).
   - Calls `script_commonStartup.s` (`SP=1`), which spawns parallel sessions:
     - `Session=Portail` (`tree_startPortal.s`)
     - `Session=MP` (`tree_startmesure.s` → `script_cmpdetection.s`)
   - Launches `\APP\DDC\bin\psalance.exe -start DDC_ACTIDIAG` and enters `script_startSupervisor.s`.
4. **VCI Detection & VIN Auto-Read**:
   - `Portail` runs `script_detectorcheck.s` → `script_vcistate.s`.
   - `CVCISessionManager::OpenSession` acquires VCI token (`ref count=1`) and polls `MCComm.exe` via gSOAP (`ns__MCCGetMvciList` → `COM_GetMvciList` + `ns__MCCGetStatusMvciMger`, ~0.6 ms/call).
   - User selects brand/model → `script_choicearchi.s` → `script_vinandprotocol.s` → `Vehicle/gen/script_detectVINauto.s` reads VIN via VCI.
5. **Application Routing & Diagnostic Execution**:
   - `script_choiceappli.s` routes either to **Legacy PP2000/Lexia** (`C_Tag_LaunchPSAData`) or to **Native PoLuX** (`tree_loadingpolux.s` → `script_openvehicle.s` → `OperationChoice` switch: `ITEM_DIAG`, `ITEM_MECA`, `ITEM_PVN`).
   - Native operations execute ECU Global Test (`OPTIMTG_REQUEST`), DTC Read/Clear (`LECTDEF`/`EFFDEF`), Live Parameters (`MPM` with `DBXFormattingAPI`), Actuator Tests (`TAGENSIHM`), or Telecoding (`TELECODAGE_GEN`), streaming XML→JSON screen updates to Firefox over `:62010` and logging encrypted XML traces to `traceTool/`.
6. **Shutdown**: When `AWFInterpreter_vc80.exe` exits, `KillerMMI.exe` detects `FI process is Terminated` and kills FirefoxPortable within ~100 ms.

---

## 9. Key Binary, INI & Bundle Inventory

| Path | Type | Role |
|---|---|---|
| `/AWRoot/bin/launcher/LctPOLUX.exe` + `ap.ini` | Qt5 EXE / INI | Process orchestrator, Firebird check, PATH & daemon launcher |
| `/AWRoot/bin/fi/AWFInterpreter_vc80.exe` + `.ini` | VC80 EXE / INI | Core PocoOSP host & flowchart runtime engine |
| `/AWRoot/bin/fi/AWCore_vc80.dll` | VC80 DLL | SGML tree loader, cell execution engine, session/process manager |
| `/AWRoot/bin/fi/AWCtxt_vc80.dll` | VC80 DLL | Flowchart variable/buffer context + `AWRSrv` mirror |
| `/AWRoot/bin/fi/fr.actia.AWF.tags.core_vc80.dll` | VC80 DLL | Core structural flowchart tags (`Start`, `End`, `Test`, `Switch`, `SubTree`) |
| `/AWRoot/bin/fi/ExpressionInterpreter_vc80.dll` | VC80 DLL | Expression syntax checker & evaluator |
| `/AWRoot/bin/fi/FncXML_vc80.dll` + `FncXML.ini` | VC80 DLL / INI | XML decrypt, `Sm32` dictionary translation, XSLT projection, XPath |
| `/AWRoot/bin/fi/AWMMIMngr_vc80.dll` + `AWMMIMngr.ini` | VC80 DLL / INI | Screen manager bridging flowchart tags to `AWMMIStub` |
| `/AWRoot/bin/fi/AWNotif_vc80.dll` / `AWSssPrx_vc80.dll` | VC80 DLLs | In-process notification center & session manager mediator |
| `/AWRoot/bin/fi/EDiagServices.dll` / `FaultLogReportLibU_vc80.dll` / `Drv_BB32.dll` | VC80 DLLs | eDiag control, JDD fault report XML, Breakout Box hardware driver |
| `/AWRoot/bin/fi/bndl/*.bndl` (15 active / 115 total) | ZIP Bundles | PocoOSP plugins (`TagManagerService`, `ECUComm`, `DiagScreen`, `MMI`, `GuiPSA`, `PortailPSA`, `Supervisor`, `Xpert`, `WebSocketSrv`, `Measure`, `MathAndLogic`, `Modernisation`, `VehMaintenance`, `DiagObjECUComm`, `POLUX_FAC`) |
| `/AWRoot/bin/fi/adn/libadn.dll` + `libadn.xml` | Qt5 DLL / XML | Online update client (Actia Download Network) |
| `/AWRoot/bin/common/mcc/MCComm.exe` + `MCCOMM.ini` | VC80 EXE / INI | Isolated high-priority vehicle/ECU communication gSOAP server |
| `/AWRoot/bin/common/MCCClientInterface.dll` | VC80 DLL | gSOAP client proxy (`_COM_*` API) for `MCComm.exe` |
| `/AWRoot/bin/common/CommVEH32.dll` + `VCIManager_vc80.dll` | VC80 DLLs | Vehicle protocol stack & PassThru/D-PDU/BT VCI discovery |
| `/AWRoot/bin/common/AWMMIStub_vc80.dll` + `AWMMIStub.ini` | VC80 DLL / INI | MMI transport client (PocoNet/PocoJSON → WebSocket `:62010`) |
| `/AWRoot/bin/common/rsvr/AWRSrv.exe` + `AWRCli.dll` + `rcmd/AWRCmd.exe` | VC80 EXE/DLL | Shared Context Registry Server, client library & ping/stop CLI |
| `/AWRoot/bin/common/SoapServerPPO.dll` / `SoapClientPpo.dll` | VC80 DLLs | Port `8101` SOAP RPC bridge for legacy PP2000/Lexia |
| `/AWRoot/bin/guimmi/HTML5/` + `browser/FirefoxPortableESR_52_2_0/` | Web / Browser | HTML5 UI (`onglets/`, `toolkit/awtoolkit/js/`) + kiosk Firefox ESR |
| `/AWRoot/bin/lib/Poco*.dll` + `firebird250/` + `stcapi_v9.dll` | Shared Libs | POCO C++/OSP runtime, Firebird 2.5 client, STCAPI telecoding |

---

## 10. Concrete Takeaways for Designing a Modern Cross-Platform Runtime

Reverse engineering DiagBox 9.91 reveals several **excellent architectural patterns** worth preserving, alongside **legacy pain points** to eliminate in a modern native cross-platform (Linux/macOS/Windows) diagnostic runtime:

### Patterns Worth Keeping
1. **Strict Process/Actor Isolation for Vehicle I/O (`MCComm` pattern)**: Keeping VCI/ECU communication in a dedicated high-priority worker (or async actor/service) with a **single-owner ref-counted VCI token lock** prevents UI stalls from breaking ISO-TP/KWP2000/UDS timing and prevents concurrent tabs from colliding on the bus.
2. **Data-Driven Declarative Workflows (`.s` flowcharts)**: Separating vehicle diagnostic logic into declarative state-machine/graph definitions (with `Start`, `Act`, `Test`, `Switch`, `SubTree` + pluggable domain actions) allows supporting hundreds of ECUs without hardcoding UI flows. A modern runtime can directly parse/compile DiagBox `.s` SGML trees into a typed AST/bytecode or JSON state machine.
3. **Pattern-Based Declarative UI over WebSocket**: DiagBox's migration to a local HTTP+WebSocket server (`127.0.0.1:62010`) driving typed screen archetypes (`LIST_LAYOUT`, `DTC`, `FF`, `ECUDATA`, `OSCILLO`) is fundamentally sound — it decouples the diagnostic engine from rendering and enables native desktop (Tauri/WebView/Qt), browser, or tablet clients over the exact same protocol.
4. **Pluggable Formatting & Simulation Modes**: Dynamic parameter formatters (`DBXFormattingAPI` for BCD dates, injector codes, etc.) and first-class `CommunicationMode = Simulated` (`SimVehicle`) make offline development and automated regression testing feasible without a physical car.

### Legacy Complexity to Eliminate
1. **Collapse 5 Daemons + 3 RPC Protocols into 1–2 Clean Boundaries**: DiagBox juggles `AWRSrv` (custom TCP), `MCComm` (gSOAP/HTTP), `AWFIServer` (TCP `:55300`), `WebSocketSrv` (WS `:62010`), `SoapServerPPO` (SOAP `:8101`), Firebird 2.5 (`fbserver`/`fbguard`), and `KillerMMI`. A modern runtime should consolidate the workflow engine, in-memory reactive state store (replacing `AWRSrv`), and embedded SQLite/DuckDB (replacing Firebird `GPC.FDB`) into a **single native backend binary** exposing one typed WebSocket/gRPC API, with only the VCI driver boundary optionally isolated.
2. **Replace XML → XSLT → JSON Projection & `Sm32` Dictionaries**: Transforming XML screen trees through `libxml2`/`libxslt` (`xmltojson.xsl`) on every screen update adds unnecessary latency and fragility. Emit structured JSON/typed view models directly from the workflow engine and resolve localized strings from a pre-indexed in-memory dictionary map.
3. **Eliminate Bundled Firefox ESR 52 & Process Watchdogs**: Use the OS native WebView (e.g., Tauri/Wry) or a standard browser tab with clean WebSocket lifecycle management instead of shipping a 2017 portable Firefox + `KillerMMI.exe`.
4. **Native Support for Legacy Vehicle Protocols**: Instead of shelling out to 32-bit Windows `wincad.exe` (PP2000) and `winlex.exe` (Lexia) via `C_Tag_LaunchPSAData`, a modern cross-platform runtime can unify both PoLuX (`.s` + `GPC.FDB`) and legacy VAN/K-Line/KWP2000 ECU definitions under one protocol engine and one UI.
