# PP2000 Next-Generation Feature Roadmap

> **Vision:** Go far beyond replicating legacy DiagBox 9.91 and Peugeot Planet 2000 in a Windows VM. Leverage our native cross-platform Rust core (`pp2000-core`), unified SQLite diagnostic pack (`pp2000.pack`), and universal adapter HAL (STN2120/2255 BLE/USB, native Actia Evolution XS, SocketCAN, J2534-2, DoIP) to build the **fastest, smartest, and safest Peugeot / Citroën / DS diagnostic platform ever created**.

Legacy DiagBox was built for dealership bay laptops in 2008: slow 6-process Windows startup, opaque fault lists, zero coding backups, no mobile/in-car telemetry, and no intelligence connecting the dots across ECUs. Our native architecture unlocks capabilities that were technically impossible in the VM stack.

---

## Executive Summary & Effort Tiers

Features are classified into three strategic tiers:

| Tier | Label | Criteria |
|---|---|---|
| **Tier 1** | **Quick Wins (MVP+)** | High immediate user delight; low-to-moderate engineering effort; directly powered by data already in `pp2000.pack` and existing `pp2000-core` primitives. |
| **Tier 2** | **High-Impact Differentiators** | Flagship capabilities that make enthusiasts, DIYers, and independent PSA specialists permanently switch from DiagBox. |
| **Tier 3** | **Ambitious / Moonshot** | Ecosystem-defining features: community profiles, remote diagnostic teleportation, reverse-engineering workbench, and in-car companion alerts. |

---

## Pillar 1: Smart Diagnostics & Root-Cause Intelligence

### 1.1 Cross-ECU DTC Correlation & Root-Cause Graph
*Turn 14 terrifying dashboard faults into 1 clear, actionable root cause.*

On multiplexed PSA vehicles (CAN 2004 / CAN 2010 / EMP2), a single failed component—such as a rear-left ABS wheel speed sensor or a weak battery dropping below 10.5 V during cranking—triggers a cascade of `U`-codes (`U1213`, `U1118`, `U2000`) and sympathy faults across ABS/ESP, Hill Start Assist, Electric Parking Brake (EPB), Cruise Control, Power Steering, and Automatic Gearbox (`BVA`/`EAT6`/`EAT8`). Legacy DiagBox lists all 14 faults flatly per ECU, leaving owners and junior techs chasing phantom CAN bus errors.

- **How It Works:**
  - After a Global Test, `pp2000-core` builds a directed dependency graph across all discovered ECUs using:
    1. **ECU topology & gateway hierarchy** (`PORTAL.FDB` architectures + `CodesDIAG.xml` / BSI gateway maps).
    2. **DTC classification** (`GPC.FDB` fault categories: `P`/`C`/`B` local sensor/actuator faults vs. `U`-code communication/invalid-data faults, plus permanent vs. intermittent status).
    3. **Freeze-frame & `JDD` timestamp/mileage alignment** (`JDD.FDB` *Journal des Défauts* records exact mileage + battery voltage + working mode at fault onset).
  - The UI collapses cascading `U`-codes underneath the **Primary Root Cause** card (e.g., *"Root Cause: Rear-Left Wheel Speed Sensor (`C1335` in ABS/ESP) → caused 6 downstream faults in BSI, Engine, EPB, and Gearbox"*).
- **User Value:** Eliminates misdiagnosis, saves hours of troubleshooting, and prevents unnecessary parts swapping.
- **Technical Feasibility:** High. Powered by `pp2000-core` (post-scan analyzer module), `pp2000-data` (`GPC.FDB` DTC metadata + `JDD.FDB` freeze-frame schema), and a curated PSA causal-rule table (YAML/JSON) bundled with the app.
- **Adapter Requirement:** Standard STN2120/2255 OBD-II (2005–2024 HS-CAN); Native Actia XS or J2534-2 for pre-2005 K-Line / LS-CAN modules.
- **Effort Tier:** **High-Impact Differentiator (Tier 2)**

---

### 1.2 Automated Pre-Purchase Inspection (PPI) & Tamper Audit Report
*One-tap used-Peugeot buyer's shield — generates a shareable, tamper-aware PDF/HTML report in under 90 seconds.*

Buying a used Peugeot/Citroën carries well-known risks: rolled-back instrument clusters, cleared warning lights before a viewing, nearly-full DPF/FAP filters, depleted Eolys additive pouches, dying AdBlue pumps, or worn HDi injectors.

- **How It Works:** Runs an automated, read-only diagnostic sweep and compiles a scored report:
  1. **Odometer Tamper Cross-Check:** Reads mileage independently from the **Instrument Cluster (`COMBINE`)**, **BSI**, **Engine ECU (`INJ`)**, **ABS/ESP**, **Airbag**, and **Gearbox**, plus the maximum recorded mileage inside the **BSI Fault Log (`JDD`)** (which persists even after DTCs are cleared!). Flags any discrepancy > 2%.
  2. **VIN & Configuration Consistency:** Verifies VIN across BSI, Engine ECU, and Radio/NAC/SMEG+ (detecting swapped junkyard modules).
  3. **BSI `JDD` Forensic History:** Summarizes recurring historical faults, recent fault-clear events, and low-voltage episodes.
  4. **Powertrain & Emissions Health:** Captures DPF/FAP soot/ash load, average distance between last 5 regens, Eolys/AdBlue remaining life, HDi injector flow corrections (cylinder balance), and turbo boost deviation.
  5. **Electrical Health:** Battery resting voltage, alternator charging voltage, and Economy Mode status.
  6. **Export:** Generates a clean, printable/shareable **PDF or self-contained HTML report** with pass/warn/fail badges and raw evidence appendix.
- **User Value:** Massive real-world ROI for buyers, sellers (proof of clean bill of health), and independent workshops offering paid pre-purchase inspections.
- **Technical Feasibility:** High. Orchestrates existing read-only `pp2000-core` services (`DSD.FDB` parameter reads + `JDD.FDB` parser + `Recherche_Data.xml` FAP metrics) with a Rust/Flutter PDF/HTML report renderer.
- **Adapter Requirement:** Standard STN2120/2255 BLE/USB adapter covers 95% of 2005–2024 vehicles (including iOS/Android phones on a dealership lot!). Native Actia XS for pre-2005 vehicles.
- **Effort Tier:** **High-Impact Differentiator (Tier 2)**

---

### 1.3 Offline Symptom & Anomaly Assistant (ADEE + Live Data Intelligence)
*Ask "Why does my 308 HDi hesitate at 2,000 RPM?" — even with zero internet in an underground garage.*

- **How It Works:**
  - **Rule-Based Offline Engine (Core):** Ingests DiagBox's own `ADEE.xml` symptom thesaurus (mapping complaint codes to structured fault-finding paths) and combines it with live-data anomaly detection (comparing live `DSD.FDB` parameters against expected idle/load bands, e.g., rail pressure target vs. measured, MAF vs. calculated airflow, coolant temp plausibility).
  - **Optional Local / BYOK AI Layer:** Users can optionally connect a local LLM (Ollama / llama.cpp) or their own API key; `pp2000-core` feeds it a structured, anonymized JSON context (vehicle model/OPR, active + correlated DTCs, freeze frames, and out-of-spec live PIDs) to generate plain-language diagnostic hypotheses and prioritized physical checks (wiring, vacuum leaks, known PSA TSBs).
- **User Value:** Bridges the gap between raw hex/DTC codes and actual mechanical troubleshooting for DIYers and apprentices.
- **Technical Feasibility:** Medium-High. `ADEE.xml` is already identified in `pp2000-importer`; the deterministic anomaly engine lives in `pp2000-core`, and the optional LLM adapter is a clean JSON prompt interface.
- **Adapter Requirement:** Any supported adapter (STN2120/2255, Actia XS, SocketCAN, J2534-2, DoIP).
- **Effort Tier:** **Quick Win (MVP+)** for `ADEE.xml` + anomaly highlighting; **High-Impact Differentiator (Tier 2)** for full interactive Symptom Assistant + optional LLM.

---

### 1.4 Instant VIN / DAM (OPR) Decoder & OBD Port Locator
*Zero guesswork before plugging in or starting a session.*

- **How It Works:**
  - Automatically decodes VIN (`PORTAL.FDB` `MOTR` WMI prefixes `VF3`/`VF7`/`VR3`) and **DAM / OPR / RPO** build codes (`ARCHASOPR`) into exact manufacturing date, factory plant (Sochaux, Mulhouse, Poissy, Vigo, etc.), electrical architecture (`VAN`, `CAN 2004`, `CAN 2010`, `EMP2`, `CMP`), and required adapter capabilities.
  - Displays the exact **OBD-II socket location diagram** extracted from `PORTAL.FDB` (`OBD` table)—invaluable on Peugeots where the port hides behind the ashtray, fusebox cover, or glovebox—plus pinout warnings if the vehicle needs a pin-switched adapter or Actia XS.
- **User Value:** Instant polish and frictionless onboarding; eliminates the #1 beginner question ("Where is the OBD port and what is my DAM/OPR number?").
- **Technical Feasibility:** Very High. All metadata already exists in `PORTAL.FDB` and `REF_FAM_VEH.FDB` extracted by `pp2000-importer`.
- **Adapter Requirement:** None (works offline before connecting) + auto-VIN read on any adapter.
- **Effort Tier:** **Quick Win (MVP+) (Tier 1)**

---

## Pillar 2: PSA/Peugeot-Specific Enthusiast & Mechanic Superpowers

### 2.1 DPF / FAP, Eolys & AdBlue (SCR) Command Center
*A dedicated cockpit for PSA's most notorious diesel maintenance systems.*

PSA diesels (1.4/1.5/1.6/2.0/2.2 HDi / BlueHDi) are famous for their unique **wet-FAP (Eolys cerine additive)** and **AdBlue/UREA SCR** systems (e.g., `P20E8` urea pressure too low, additive pouch replacement counters, clogged differential pressure pipes). In DiagBox, checking FAP health requires digging through 4 separate submenus across the Engine ECU and Additive Pump ECU (`ADDGO`).

- **How It Works:**
  - Powered directly by **`xml/Recherche_Data.xml`** (13,141 lines of exact per-vehicle/OPR/engine/gearbox `SID`/`LID`, byte offsets, scaling, `VolumeAdditifInitial`, `DensiteMatiereActive`, and `ConsommationNominale`) combined with `DSD.FDB` live parameters and `GPC.FDB` routines.
  - **Unified Visual Dashboard:**
    - Soot mass (%) & Ash/Cerine accumulation (g) with estimated remaining DPF life (km).
    - Differential pressure gauge (idle vs. 3,000 RPM health band).
    - Last 5 regenerations average distance & completion status.
    - Eolys additive tank/pouch estimated remaining volume (mL) & pump status.
    - BlueHDi AdBlue/SCR tank level, urea injector pressure (target vs. actual), and NOx sensor readiness.
  - **Guided Maintenance Routines (with Safety Interlocks):**
    - Forced Stationary Regeneration (verifies coolant temp, fuel level, handbrake, hood closed, and zero blocking DTCs before starting; shows live EGT & progress bar).
    - Eolys Additive Pouch / Tank Replacement Counter Reset (in both Engine ECU and BSI/Additive Pump).
    - DPF Replacement / Ash Counter Reset & Differential Pressure Sensor Re-learn.
    - AdBlue / DeNOx Fault Reset & Urea Injector Priming.
- **User Value:** #1 reason Peugeot/Citroën diesel owners buy diagnostic tools; pays for the adapter on the very first use.
- **Technical Feasibility:** High. `Recherche_Data.xml`, `DSD.FDB`, `GPC.FDB` (`TAM`/`TAMSERV`), and IPSA `.s` trees already contain the exact protocol formulas and routines.
- **Adapter Requirement:** Standard STN2120/2255 OBD-II (2005–2020 HS-CAN); Native Actia XS for pre-2005 FAP vehicles; DoIP + SGW unlock for 2020+ write routines.
- **Effort Tier:** **High-Impact Differentiator (Tier 2)**

---

### 2.2 BSI & ECU Telecoding "Time Machine" (Backup, Diff & One-Click Restore)
*Never brick a BSI or lose track of a coding change again.*

Telecoding in DiagBox/PP2000 is famously nerve-wracking: changing one wrong byte in the BSI can disable wipers, central locking, or immobilizer pairing, and DiagBox provides **zero** backup, diff, or undo capability.

- **How It Works:**
  - **Automatic Pre-Write Snapshot:** Before any telecoding write (`WriteDataByIdentifier` `0x2E` / KWP2000 `0x3B`), `pp2000-core` automatically reads and saves a timestamped, SHA-256-verified snapshot of every readable coding zone (`XMLTLCD` screens, `TPMSCREEN`/`PARAMTPM`, and legacy `BSI.ini` LIDs `C0`/`B0`/`D0`/`A0`/`83`).
  - **Visual Semantic Diff:** Compares any two snapshots—or pending changes vs. current ECU state—showing both human-readable option names (`"Auto-folding mirrors: Absent → Present"`) and raw hex byte/bit diffs.
  - **One-Click Safe Restore:** Replays the exact previous coding blocks back to the ECU (with automatic security access / PIN prompt if required and battery voltage pre-check > 12.2 V).
  - **Full Vehicle Coding Archive:** Export/import encrypted JSON backups of all ECUs in the car (ideal before replacing a failed BSI or upgrading a head unit).
- **User Value:** Unmatched peace of mind; turns scary hex/BSI coding into a safe, version-controlled workflow.
- **Technical Feasibility:** High. Directly builds on `XMLTLCD`, `TPMSCREEN`, `BSI.ini`/`LISTEINI.INI`, and `pp2000-proto` read/write primitives.
- **Adapter Requirement:** Standard STN2120/2255 OBD-II for HS-CAN ECUs (2005–2020); Native Actia XS / J2534-2 for LS-CAN & pre-2005 K-Line/VAN BSIs; SGW-gated on 2020+.
- **Effort Tier:** **High-Impact Differentiator (Tier 2)**

---

### 2.3 Curated Retrofit & Hidden Feature Presets ("PSA Recipes")
*One-click, verified multi-ECU retrofits instead of hunting through 15-year-old forum threads.*

Enabling a retrofit on a Peugeot (e.g., adding a cruise control stalk or factory towbar) typically requires changing matching parameters across **2 to 4 different ECUs** (BSI + Engine ECU + Instrument Cluster + Parking Aid). Missing one causes faults or silent failure.

- **How It Works:**
  - Ships curated, vehicle-and-architecture-verified **Recipe Manifests** (declarative YAML/JSON) for popular PSA retrofits:
    - **Cruise Control & Speed Limiter** (BSI + Engine ECU + Cluster)
    - **Power Folding Mirrors & Puddle Lights** (BSI + Door Modules)
    - **Towbar / Trailer Relay Unit (`BSR`)** (BSI + Parking Aid auto-mute + ESP trailer stability)
    - **Infotainment & Audio** (RD4/RD45 Aux/Bluetooth activation, SMEG+/NAC CarPlay/Android Auto/Reverse Camera enable, Focal/JBL amp mode)
    - **Lighting & Comfort** (DRL behavior, cornering fog lights, follow-me-home timing, auto-lock over 10 km/h, TPMS indirect/direct mode)
  - **Safety Pipeline:** Each recipe runs automatic **pre-checks** (verifies ECU software variant, hardware presence, and battery voltage), automatically triggers a **Time Machine Backup**, applies the coordinated multi-ECU changes, and verifies post-write DTCs.
- **User Value:** Massive appeal to Peugeot enthusiasts and retrofitters; turns hours of risky manual coding into a guided 2-minute workflow.
- **Technical Feasibility:** High. Declarative recipe engine in `pp2000-core` sitting on top of the Telecoding engine + Time Machine.
- **Adapter Requirement:** STN2120/2255 for HS-CAN recipes; Actia XS / pin-switched adapter if a recipe touches LS-CAN comfort modules (2005–2013) or K-Line/VAN (pre-2005).
- **Effort Tier:** **High-Impact Differentiator (Tier 2)**

---

### 2.4 Battery, Alternator & Cranking Oscilloscope Health Test
*Catch dying batteries before PSA's infamous "Economy Mode" and phantom BSI faults strike.*

PSA vehicles are notoriously sensitive to weak batteries—a marginal AGM/EFB battery causes Stop/Start failure, phantom ABS/Airbag faults on startup, and premature Economy Mode lockouts.

- **How It Works:**
  - Uses high-rate voltage sampling from the adapter's internal voltmeter (`DiagnosticChannel::read_battery_voltage()` via `ATRV`/`STVR` on STN adapters or PIC voltmeter `0x58..0x62` on Actia XS) + BSI/BSM battery charge state (`BECB` / battery charge status unit) PIDs.
  - Guides the user through a 15-second **Key-On → Crank → Idle → High-Load (headlights + blower)** sequence.
  - Plots a live **cranking voltage waveform** and automatically computes:
    - Resting State-of-Charge (SoC) & parasitic drop.
    - Minimum cranking voltage dip (flags < 9.6 V weak battery / high internal resistance).
    - Starter recovery slope & alternator regulation / ripple check (flags over/under-charging).
    - Stop/Start readiness inhibit reasons (reads exact BSI/Engine inhibit bitmask!).
- **User Value:** Solves one of the most common, frustrating PSA electrical gremlins in 15 seconds with zero extra hardware.
- **Technical Feasibility:** Very High. `read_battery_voltage()` is already a first-class method on `DiagnosticChannel` in `pp2000-hal`, and Flutter handles 60/120fps live waveform charts natively.
- **Adapter Requirement:** Any supported adapter (STN2120/2255, Actia XS, J2534-2).
- **Effort Tier:** **Quick Win (MVP+) (Tier 1)**

---

### 2.5 Everyday Service & Calibration Quick-Actions
*One-tap access to the top 10 workshop jobs without navigating 6 nested menus.*

- **How It Works:** Surfaces high-frequency routines from `GPC.FDB` / IPSA `.s` trees on a clean **Maintenance Hub**:
  - Oil & Service Interval Reset (with custom km/month interval where supported).
  - **EPB (Electric Parking Brake)** Pad-Change Retract & Re-Calibration.
  - **Battery Replacement (BMS / BECB)** registration (capacity + AGM/EFB type).
  - **Injector Coding** (IMA/C2I hex codes read/backup/write).
  - **Steering Angle Sensor (`CAV`)** & **Throttle Body / EGR** zero-point re-learn.
  - **Air / Hydractive Suspension** depressurize & ride-height calibration (C5/C6/3008/508/Boxer).
- **User Value:** Turns the app into a daily-driver workshop tool for DIY servicing and independent garages.
- **Technical Feasibility:** High. Directly executes `pp2000-core` Tree Runner / `TAMSERV` routines with simplified modern UI wrappers.
- **Adapter Requirement:** STN2120/2255 for 2005–2020 HS-CAN; Actia XS for pre-2005 / LS-CAN.
- **Effort Tier:** **Quick Win (MVP+) (Tier 1)** (rolling out progressively alongside Phase 4/5).

---

## Pillar 3: Live Telemetry, Recording & Reverse-Engineering Tools

### 3.1 Drive-Session Black-Box Recorder & Synchronized Replay
*Catch intermittent faults on the road — not just parked in the driveway.*

Intermittent turbo overboost (`P0234`), fuel rail pressure drops under WOT, or sporadic misfires rarely happen at idle.

- **How It Works:**
  - Records synchronized streams into a compact local SQLite/Parquet/MDF4 log:
    - High-rate PSA live PIDs (using optimized multi-PID polling / `STPX` pipelining on STN or native CAN frames on SocketCAN/Actia).
    - Phone/laptop **GPS** (speed, altitude, grade, route map).
    - Live **DTC & `JDD` event markers** (automatically bookmarks the exact second a fault triggers or a user taps "Flag Issue").
  - **Interactive Replay Studio:** Scrub through the drive on a synchronized map + multi-axis telemetry chart; overlay two runs (e.g., before vs. after replacing a turbo solenoid or MAF sensor).
  - **Standard Exports:** One-click export to **CSV**, **ASAM MDF4 (`.mf4`)** (for `asammdf` / MegaLogViewer), and shareable session bundles.
- **User Value:** Essential for diagnosing under-load drivability issues, tuning verification, and track/enthusiast logging.
- **Technical Feasibility:** High. `pp2000-core` streams typed `DecodedParam` samples; Flutter renders charts + map; Rust writes `.csv` and `.mf4` cleanly with zero GC stutter.
- **Adapter Requirement:** Standard STN2120/2255 BLE/USB (best with high-baud USB/BLE `vLinker`/`OBDLink`), SocketCAN, or Actia XS.
- **Effort Tier:** **High-Impact Differentiator (Tier 2)**

---

### 3.2 Built-in CAN / K-Line Sniffer & Differential Reverse-Engineering Workbench
*Discover undocumented ECUs, retrofit messages, and mystery CAN IDs in minutes.*

For power users, retrofitters (e.g., swapping a NAC head unit into a CAN 2004 308/RCZ, building Arduino/ESP32 CAN bridges), and open-source contributors, reverse-engineering PSA bus traffic normally requires juggling `candump`, SavvyCAN, and spreadsheets.

- **How It Works:**
  - **Live Bus Monitor:** Captures raw CAN (11-bit/29-bit) or K-Line frames with microsecond timestamps, live change-rate heatmaps (highlighting bytes that are actively changing vs. static), and automatic DBC / `pp2000.pack` frame annotation where known.
  - **Interactive "Before / After" Bus Diff Tool:**
    1. Click **Record Baseline (5s)** → tool learns all noisy/periodic bytes (RPM, clocks, rolling counters).
    2. Click **Trigger Event** → user presses a steering wheel button, engages reverse, or flips a switch.
    3. Tool instantly isolates the **exact CAN ID(s), byte index, and bitmask** that changed—eliminating 99% of background bus noise automatically.
  - **Safe Frame Replay / Injector:** Send single or periodic test frames (with safety warnings) to verify decoded signals, and export findings as **DBC** or **Open ECU Profile YAML**.
- **User Value:** Turns `pp2000` into a dream workbench for automotive hackers, retrofitters, and community profile authors.
- **Technical Feasibility:** High on **SocketCAN (Linux)**, **STN2120/2255** (`STMA` / `STM` filtered bus monitoring), and **Actia XS** raw CAN mode. (Note: standard ELM327 clones overflow immediately in monitor mode, so the UI gracefully enforces capable adapters.)
- **Adapter Requirement:** SocketCAN (best, zero-drop), STN2120/2255 (USB/high-speed BLE with hardware `STFAP` filters), or Actia XS.
- **Effort Tier:** **Ambitious / Moonshot (Tier 3)**

---

### 3.3 Custom In-Car Gauge Cluster & Dashboard Builder
*Turn an old phone or tablet into a Peugeot Sport live telemetry display.*

Many Peugeots omit critical gauges (oil temperature, boost pressure, battery voltage, DPF regen status, EGT).

- **How It Works:**
  - Drag-and-drop dashboard editor in Flutter with analog dials, digital readouts, bar graphs, and sparklines bound to any `DSD.FDB` live parameter.
  - **Peugeot-Themed Presets:** "205/208 GTi Sport", "HDi Diesel Monitor" (DPF temp, soot %, regen active LED, boost, rail pressure), and "Minimal Night HUD" (mirrored windshield projection mode).
  - **Visual & Audio Threshold Alerts:** Configurable color shifts and chimes (e.g., coolant > 102 °C, oil temp < 70 °C shift-early reminder, DPF regeneration active).
- **User Value:** Daily-use engagement beyond repairs—keeps the app useful every time you drive.
- **Technical Feasibility:** High. Flutter's Impeller/Skia canvas renders 60/120fps custom gauges effortlessly; `pp2000-core` exposes a lightweight high-frequency polling subscription stream.
- **Adapter Requirement:** Standard STN2120/2255 BLE/Wi-Fi/USB adapter (iOS/Android/Linux/Windows).
- **Effort Tier:** **Quick Win (MVP+) (Tier 1)** for basic presets; **High-Impact Differentiator (Tier 2)** for full drag-and-drop builder + HUD mode.

---

## Pillar 4: Community, Cloud-Optional & Ecosystem Features

### 4.1 Local-First "My Garage" Multi-Vehicle Journal (Optional Encrypted Sync)
*A permanent, searchable medical record for every car you own or service.*

- **How It Works:**
  - Automatically organizes all data by **VIN** inside a local SQLite user database (`garage.db`):
    - Every Global Test & DTC scan (with diff vs. previous scan: *"2 new faults since March 12"*).
    - Every PPI report, Telecoding Time Machine snapshot, Cranking Health test, and DPF regen log.
    - Manual maintenance entries (oil changes, timing belt/wet-belt `PureTech` inspections, receipts/photos) with mileage/time reminders.
  - **Privacy-First Optional Sync:** 100% offline by default. Users who want their garage across phone + workshop laptop can enable optional **end-to-end encrypted sync** via their own WebDAV/S3/iCloud/Google Drive folder (zero vendor lock-in).
- **User Value:** Transforms a stateless scanner into a long-term vehicle ownership & workshop management companion.
- **Technical Feasibility:** High. Pure local SQLite + deterministic encrypted sync blobs; zero required backend server.
- **Adapter Requirement:** None for viewing/logging; any adapter for live captures.
- **Effort Tier:** **Quick Win (MVP+) (Tier 1)** for local Garage & scan diffs; **Tier 2** for E2E encrypted sync.

---

### 4.2 Open Community ECU Profiles (Zero-VM Mode) & Sandboxed Plugin Scripting
*Works out of the box on Day 1 without a DiagBox VM — and grows with the community.*

Our clean-room `pp2000-importer` requires a user's own DiagBox installation for full 37,000-ECU OEM coverage. That creates onboarding friction for casual users.

- **How It Works:**
  1. **Open Community ECU Profiles (YAML/JSON):** A lightweight, human-readable, Git-friendly schema describing ECU CAN IDs, recognition frames, common UDS/KWP2000 PIDs, DTC descriptions, and safe service routines for the most popular Peugeot/Citroën/DS platforms (e.g., 208/308/3008/207/206/Partner/Berlingo). Bundled directly with the app so **scanning, live data, DPF monitoring, and basic resets work immediately out of the box**—and seamlessly upgrade to full depth when a user imports `pp2000.pack`.
  2. **Sandboxed Plugin Engine (Rhai / Lua / WASM):** Allows enthusiasts and independent specialists to author and share custom diagnostic routines, retrofit wizards, or specialized health checks (e.g., *"PureTech 1.2 EB2 Wet-Belt Oil Pressure & Camshaft Correlation Check"*) executed safely inside a capability-restricted sandbox (explicit user approval required for any write/actuator command).
- **User Value:** Eliminates the #1 barrier to adoption (needing a 15 GB VM) and unlocks an open ecosystem of community-maintained PSA tools.
- **Technical Feasibility:** Medium-High. `pp2000-data` already abstracts diagnostic definitions behind a trait/store; adding a YAML/JSON overlay loader + `rhai` (pure Rust, compiles to iOS/Android/Linux/Windows cleanly without JIT issues) is architecturally clean.
- **Adapter Requirement:** Standard STN2120/2255 OBD-II (plus Actia XS / SocketCAN / DoIP).
- **Effort Tier:** **Ambitious / Moonshot (Tier 3)** (with minimal Open Profile MVP achievable earlier in Tier 2).

---

### 4.3 Remote Diagnostic Bridge ("Diagnostic Teleport")
*Let a Peugeot specialist 500 miles away inspect your car plugged into your phone.*

Many owners have a $40 vLinker adapter or a Lexia-3 cable, but lack the expertise to diagnose a tricky BSI or injection fault—while independent PSA specialists want to help remotely without clunky TeamViewer/RDP sessions over a laggy Windows VM.

- **How It Works:**
  - Because `pp2000-hal` separates `DiagnosticChannel` behind a clean Rust async trait, we can implement a **`RemoteDiagnosticChannel`** transport!
  - **Car-Side (Host):** Plugs phone/laptop into the car via BLE/USB/Actia XS, clicks **"Start Remote Session"**, and generates a one-time encrypted pairing code over **LAN, Tailscale/WireGuard, or an E2E-encrypted WebRTC/QUIC relay**.
  - **Specialist-Side (Client):** Connects from their own `pp2000` desktop/mobile app and gets native, low-latency access to the vehicle's bus—running Global Tests, viewing live data, or checking freeze frames as if the car were in their bay.
  - **Granular Safety Permissions:** The car owner chooses **Read-Only Mode** (default: blocks all `0x2E`/`0x2F`/`0x31`/`0x14` write/actuator/clear commands at the host HAL level!) or **Guided Write Mode** (every telecoding write or actuator test pops a confirmation modal on the owner's screen showing the exact action before execution).
- **User Value:** Game-changing for remote troubleshooting, club/forum help, and independent specialists offering paid remote diagnostics.
- **Technical Feasibility:** Medium-High. The `DiagnosticChannel` trait in `pp2000-hal` makes network serialization (`transceive` / `open_bus` / `read_battery_voltage`) remarkably clean; timing-sensitive ISO-TP / TesterPresent keepalives stay **local on the car-side host** so network latency never drops an ECU session!
- **Adapter Requirement:** Any adapter supported on the car-side host (STN2120/2255, Actia XS, SocketCAN, J2534-2, DoIP).
- **Effort Tier:** **Ambitious / Moonshot (Tier 3)**

---

### 4.4 Smart Companion Alerts (CarPlay, Android Auto & Wearables)
*Proactive, glanceable alerts while you drive — starting with the #1 PSA diesel killer: interrupted DPF regens.*

Interrupting a DPF regeneration 3 times in a row dilutes engine oil with diesel and clogs the filter—yet Peugeot never put a "DPF Regen Active" indicator on the dashboard!

- **How It Works:**
  - A lightweight background monitoring mode on iOS/Android stays paired to a permanent BLE STN adapter (e.g., `vLinker MC+` / `OBDLink CX` with auto-sleep so it won't drain the battery).
  - Polls a tiny set of low-overhead PIDs every few seconds and fires native **CarPlay / Android Auto / Smartwatch / Audio notifications** for critical events:
    - *"DPF Regeneration Active (610 °C) — keep driving ~8–12 min above 60 km/h to complete."*
    - *"DPF Regeneration Complete — safe to park."*
    - *"Coolant Temp High (105 °C)"* or *"Alternator / Battery Voltage Low (11.8 V) — Economy Mode risk."*
    - *"New Fault Code Detected (`P20E8`) — tap to view details when parked."*
- **User Value:** Genuine preventative maintenance that actively saves owners thousands in DPF/engine repairs.
- **Technical Feasibility:** Medium. Background BLE polling in `pp2000-core` + Flutter local notifications / WearOS / WatchOS / Android Auto (Car App Library) & CarPlay (entitlement-gated on iOS; audio/notification fallback works immediately without special Apple entitlements).
- **Adapter Requirement:** Low-power BLE STN2120/2255 adapter with auto-sleep (`vLinker MC+` / `OBDLink CX` / `OBDLink MX+`).
- **Effort Tier:** **Ambitious / Moonshot (Tier 3)** (phone/watch audio & push alerts can ship early as a **Tier 2** milestone).

---

## Feature Prioritization Matrix

| Feature | Pillar | Effort Tier | Primary Data / Crates | Min. Adapter (2005–2024) |
|---|---|---|---|---|
| **VIN / DAM (OPR) Decoder & OBD Locator** | Smart Diag | **Tier 1 (MVP+)** | `PORTAL.FDB`, `pp2000-data` | None / Any |
| **Battery / Cranking Oscilloscope Test** | PSA Superpowers | **Tier 1 (MVP+)** | `pp2000-hal` (`read_battery_voltage`), Flutter | Any STN / Actia XS |
| **Local "My Garage" & Scan Diffs** | Ecosystem | **Tier 1 (MVP+)** | Local SQLite, `pp2000-core` | Any |
| **Service & Calibration Quick-Actions** | PSA Superpowers | **Tier 1 (MVP+)** | `GPC.FDB`, IPSA Tree Runner | STN2120/2255 / Actia XS |
| **In-Car Gauge Cluster (Presets → Builder)** | Telemetry | **Tier 1 → Tier 2** | `DSD.FDB`, `pp2000-core`, Flutter | STN2120/2255 BLE/USB |
| **Cross-ECU DTC Correlation & Root Cause** | Smart Diag | **Tier 2 (Differentiator)** | `GPC.FDB`, `JDD.FDB`, `CodesDIAG.xml` | STN2120/2255 / Actia XS |
| **Automated Pre-Purchase Inspection (PPI)** | Smart Diag | **Tier 2 (Differentiator)** | `DSD`, `JDD`, `Recherche_Data.xml`, PDF | STN2120/2255 / Actia XS |
| **DPF / FAP, Eolys & AdBlue Command Center** | PSA Superpowers | **Tier 2 (Differentiator)** | `Recherche_Data.xml`, `DSD`, `GPC` | STN2120/2255 / Actia XS |
| **BSI & ECU Telecoding "Time Machine"** | PSA Superpowers | **Tier 2 (Differentiator)** | `XMLTLCD`, `TPMSCREEN`, `BSI.ini` | STN2120/2255 / Actia XS |
| **Curated Retrofit Presets ("PSA Recipes")** | PSA Superpowers | **Tier 2 (Differentiator)** | `XMLTLCD`, Time Machine, `pp2000-core` | STN2120/2255 / Actia XS |
| **Offline Symptom Assistant (`ADEE` + AI)** | Smart Diag | **Tier 1 → Tier 2** | `ADEE.xml`, `DSD.FDB`, optional LLM | Any |
| **Drive-Session Black-Box Recorder (.mf4)** | Telemetry | **Tier 2 (Differentiator)** | `pp2000-core`, GPS, MDF4/CSV writer | STN2120/2255 / SocketCAN |
| **Open Community Profiles + Rhai Plugins** | Ecosystem | **Tier 2 → Tier 3** | `pp2000-data` YAML overlay, `rhai` | STN2120/2255 / Any |
| **CAN / K-Line Sniffer & Bus Diff Tool** | Telemetry / RE | **Tier 3 (Moonshot)** | `pp2000-hal` raw mode, DBC export | SocketCAN / STN / Actia |
| **Remote Diagnostic Bridge ("Teleport")** | Ecosystem | **Tier 3 (Moonshot)** | `RemoteDiagnosticChannel`, QUIC/WebRTC | Any (on car-side host) |
| **CarPlay / Android Auto / Watch Alerts** | Ecosystem | **Tier 3 (Moonshot)** | Background BLE `pp2000-core` | Auto-sleep BLE STN |

---

## Recommended Sequencing (Aligned with Architecture Phases)

```mermaid
flowchart LR
    P1["Phase 1–2: Core CLI + STN & Actia HAL"] --> F1["Tier 1 CLI/Core Foundations\n• VIN/DAM Decoder\n• Cranking Voltage Capture\n• Open ECU Profiles (Starter)\n• JDD Fault Log Parser"]
    F1 --> P3["Phase 3: Cross-Platform Flutter UI"]
    P3 --> F2["Tier 1–2 Flagship Launch\n• My Garage & Scan Diffs\n• Cross-ECU Root-Cause Graph\n• PPI Tamper Audit PDF\n• DPF/FAP & AdBlue Cockpit\n• In-Car Gauge Presets"]
    F2 --> P4["Phase 4–5: Tree Runner, Telecoding & DoIP"]
    P4 --> F3["Tier 2 Power-User Suite\n• BSI Telecoding Time Machine\n• Curated Retrofit Recipes\n• Drive Black-Box Recorder\n• Offline ADEE Symptom Assistant"]
    F3 --> F4["Tier 3 Ecosystem & Moonshots\n• CAN/K-Line Sniffer & Diff\n• Rhai Plugin Marketplace\n• Remote Diagnostic Bridge\n• CarPlay / AA / Watch Alerts"]
```

### Strategic Takeaway
If we ship just **four** of these capabilities on top of our Phase 3–5 core—**(1) Cross-ECU Root-Cause Correlation**, **(2) Pre-Purchase Inspection PDF with Odometer/`JDD` Tamper Check**, **(3) DPF/FAP & AdBlue Command Center**, and **(4) BSI Telecoding Time Machine**—`pp2000` will not merely be a "modern DiagBox replacement": it will be the undisputed #1 tool in the Peugeot/Citroën/DS community across Linux, Windows, Android, and iOS.
