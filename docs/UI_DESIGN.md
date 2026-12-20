# PP2000 / DiagBox Native Cross-Platform UI/UX Design & Architecture Specification

> **Status**: Implementation-Ready Design & Frontend Architecture Specification  
> **Target Platforms**: Linux, Windows, Android, iOS / iPadOS  
> **UI Stack**: Flutter (Dart) + `flutter_rust_bridge` v2 -> `pp2000-core` / `pp2000-proto` / `pp2000-hal` (Rust)  
> **Grounded In**: [ARCHITECTURE.md](ARCHITECTURE.md), [02-diagbox-runtime.md](re/02-diagbox-runtime.md), [05-obd-adapter-and-crossplatform-feasibility.md](re/05-obd-adapter-and-crossplatform-feasibility.md)

---

## 1. Design Philosophy & Automotive Workshop Ergonomics

### 1.1 Why Legacy DiagBox & PP2000 Feel Painful

Reverse engineering DiagBox 9.91 ([02-diagbox-runtime.md](re/02-diagbox-runtime.md)) explains *why* the legacy interface feels sluggish and frustrating in a real workshop:

| Legacy DiagBox / PP2000 Pain Point | Root Cause in Legacy Runtime | `pp2000` Native Design Solution |
| :--- | :--- | :--- |
| **40-second cold boot & hung processes** | 6 cooperating Windows processes (`LctPOLUX`, `fbserver`, `AWRSrv`, `MCComm`, `AWFInterpreter`, kiosk `FirefoxPortable` ESR 52 + `KillerMMI`). | Single native Flutter + Rust binary with embedded SQLite (`pp2000.pack`). Cold start **< 1.0 s**. |
| **Modal-locked wizard screens** | `ServerWaitForUserAction` blocks the flowchart thread on every dialog; users cannot check live voltage, peek at another ECU, or cancel cleanly without backing out 6 screens. | **Zero-blocking async workspace**. Every bus operation is cancellable; tabs remain navigable while background `TesterPresent` (`0x3E`) keeps sessions alive. |
| **3-minute blank Global Test wait** | Sequential blocking scan with opaque progress dialog (`OPTIMTG_REQUEST`) before showing results. | **Progressive live streaming scan** (`Stream<ScanProgress>`): ECUs appear and light up in real time as each responds, with tap-to-inspect even before scan completion. |
| **Blinding white desktop-only UI** | Bootstrap 4 / KendoUI 2018 white pages designed for 1024x768 mice; unusable in dim garages or on a phone in the driver's seat. | **Garage Dark (default)** for dim bays + **Daylight High-Contrast** for outdoor sunlight; adaptive 4-form-factor layout with 48–56 dp glove-friendly touch targets. |
| **Opaque telecoding & scary writes** | Flat parameter lists with immediate write-on-confirm, no before/after diff, no automatic rollback snapshot. | **Staged diff-based telecoding** (Before vs. After table), **mandatory automatic pre-write hex backup**, and **one-click rollback**. |
| **No cross-session memory** | Encrypted XML traces buried in `/AWRoot/dtwr/trace/`; no per-vehicle history. | **"My Garage"** timeline per VIN storing every Global Test snapshot, DTC delta, telecoding backup, and live telemetry recording. |

### 1.2 Core Workshop UX Principles

1. **Speed & Zero-Blocking Async**:
   - The UI thread **never** waits on OBD/VCI I/O. All vehicle communication runs on a dedicated single-owner Rust VCI actor (retaining DiagBox's sound `MCComm` isolation and ref-counted bus arbitration while removing gSOAP/HTTP/Firebird overhead).
   - Long operations (Global Test, multi-frame UDS dumps, DPF regeneration) stream incremental updates and always expose a clean **Cancel / Safe Abort** control.
2. **Dual-Environment Ergonomics (Gloves + Power Keyboard)**:
   - **Mobile & Tablet (Touch / Nitrile Gloves)**: Minimum `48 × 48 dp` tap targets (`56 dp` for primary actions, `64 dp` for E-Stop & Hold-to-Activate controls), generous `12–16 dp` spacing between destructive and safe buttons, bottom-weighted thumb-zone actions in portrait mode, and haptic feedback on bus events and actuator triggers.
   - **Desktop (Linux / Windows Workshop Laptop)**: Full keyboard navigation, `Ctrl/Cmd + K` **Command Palette** (instant jump to any ECU, PID, DTC lookup, or procedure), single-key bindings when not typing (`Space` pause/resume oscilloscope, `R` record, `F` filter faults, `` ` `` toggle Bus Sniffer drawer, `Esc` cancel/close sheet).
3. **Safety-First Hardware Awareness**:
   - Live **Battery Voltage (`+BAT`)** is visible at all times in the persistent top status bar (`12.6 V`).
   - Hardware limitations (e.g., STN2120 lacks native PSA LS-CAN pins `3 & 8` or pre-2005 multiplexed K-Line) are surfaced **proactively with actionable guidance** rather than cryptic "Communication Error" popups.
   - Destructive/write operations (Clear All DTCs, Actuator Tests, Telecoding Write) enforce automatic precondition checks, backup snapshots, and explicit confirmation gestures.
4. **Offline-First & Simulation-Ready**:
   - Works 100% offline in underground garages with zero cloud login, zero license server, and zero telemetry.
   - Built-in **Demo / Simulator Mode** (backed by `pp2000-hal::mock`) lets users explore full workflows (e.g., simulated Peugeot 308 T7 Full CAN & Peugeot 206 MUX) without plugging into a car.

### 1.3 Visual Identity & Design Token System

#### Dual Theme Palette

| Semantic Role | Token Name | **Garage Dark** (Default — Dim Bay / OLED) | **Daylight High-Contrast** (Outdoor Direct Sun) | Workshop Meaning & Usage |
| :--- | :--- | :--- | :--- | :--- |
| **Canvas Background** | `surface.base` | `#0B0F14` | `#F8FAFC` | App shell background; eliminates glare inside dark cabin |
| **Elevated Card / Pane** | `surface.card` | `#131922` | `#FFFFFF` | ECU cards, PID tiles, sidebar panes (`1px` subtle border) |
| **Inset / Terminal** | `surface.inset` | `#080B0F` | `#EEF2F6` | Oscilloscope plot area, CAN hex sniffer, code blocks |
| **Border / Divider** | `border.subtle` | `#232D3B` | `#CBD5E1` | Crisp structural hairlines (`#334155` on focus/active) |
| **Primary Text** | `text.primary` | `#F1F5F9` (contrast 15.8:1) | `#090D16` (contrast 18.1:1) | Titles, primary PID values, DTC codes |
| **Secondary Text** | `text.secondary` | `#94A3B8` (contrast 6.7:1) | `#334155` (contrast 9.4:1) | Units, timestamps, CAN IDs, helper labels |
| **Primary Interactive** | `accent.cobalt` | `#3B82F6` | `#1D4ED8` | Primary buttons, active tab indicator, selected ECU |
| **Healthy / OK** | `status.ok` | `#22C55E` (`#052E16` bg) | `#15803D` (`#DCFCE7` bg) | Zero DTCs, adapter ready, battery `>= 12.2 V`, preconditions met |
| **Pending / Warning** | `status.warn` | `#F59E0B` (`#2E1F05` bg) | `#B45309` (`#FEF3C7` bg) | Pending/Intermittent DTCs, battery `11.8–12.1 V`, adapter caveat |
| **Active Fault / Critical** | `status.fault` | `#EF4444` (`#330B0B` bg) | `#B91C1C` (`#FEE2E2` bg) | Confirmed DTCs, battery `< 11.8 V`, E-Stop, bus disconnect |
| **Bus Activity / Live** | `status.bus` | `#06B6D4` (`#082B33` bg) | `#0E7490` (`#CFFAFE` bg) | Live TX/RX LED pulse, streaming telemetry, channel trace #1 |
| **Write / Armed / Coding** | `status.caution` | `#F97316` (`#331605` bg) | `#C2410C` (`#FFEDD5` bg) | Telecoding diff staged, Actuator Armed, SecurityAccess `0x27` |
| **Unavailable / Passive** | `status.muted` | `#64748B` (`#1E293B` bg) | `#475569` (`#E2E8F0` bg) | ECU not fitted, bus unsupported by adapter (e.g. LS-CAN on ELM) |

> **Accessibility Guarantee**: All primary data and status badges maintain **WCAG AA (>= 4.5:1)** in Garage Dark and **WCAG AAA (>= 7.0:1)** in Daylight High-Contrast. Status is **never** communicated by color alone — every state pairs color with an icon and explicit text label (`✓ OK`, `▲ 2 PEND`, `✕ 3 FAULT`, `⊘ NO BUS`).

#### Typography Scale

- **UI Sans-Serif**: `Inter` (bundled; crisp geometric legibility at small sizes on HiDPI & 1080p workshop laptops).
- **Technical Monospace**: `JetBrains Mono` (bundled) with **`FontFeature.tabularFigures()`** enforced on **every** numeric readout, CAN ID, DTC code, hex payload, voltage pill, and timestamp. Tabular numerals guarantee zero horizontal jitter when RPM (`0842` -> `3190`) or rail pressure (`0312.4` -> `1284.7 bar`) updates at 20–60 Hz.

| Style Token | Font | Size / Weight | Line Height | Usage |
| :--- | :--- | :--- | :--- | :--- |
| `display.metric` | JetBrains Mono (tabular) | `28 sp` / SemiBold | `1.15` | Hero live PID value in expanded gauge / mobile readout |
| `title.screen` | Inter | `20 sp` / SemiBold | `1.25` | Top screen headers, ECU workspace title |
| `title.section` | Inter | `15 sp` / SemiBold | `1.30` | Card headers, bus group headers, modal sheet titles |
| `body.ui` | Inter | `14 sp` / Regular | `1.45` | DTC descriptions, procedure instructions, labels |
| `mono.code` | JetBrains Mono (tabular) | `13 sp` / Medium | `1.35` | DTC codes (`P0299`), CAN IDs (`0x752`), UDS bytes (`22 F1 90`) |
| `mono.compact` | JetBrains Mono (tabular) | `11.5 sp` / Regular | `1.30` | Bus sniffer rows, freeze-frame hex, oscilloscope axis ticks |
| `label.badge` | Inter | `11 sp` / SemiBold | `1.10` | Capability badges (`HS-CAN`, `STPX`), status pills (uppercase, +0.4 tracking) |

#### Motion & 60/120fps Responsiveness Guidelines

- **Target Frame Budget**: `<= 8.3 ms` on 120 Hz ProMotion/LTPO mobile & desktop monitors; `<= 16.6 ms` on standard 60 Hz displays.
- **Purposeful Micro-Motion Only**:
  - **Bus Heartbeat Pulse**: Subtle `120 ms` cyan LED fade on TX/RX activity (throttled visually to 15 Hz so it reads as smooth activity rather than strobe flicker).
  - **Progressive Scan Arrival**: Newly discovered ECUs slide/fade in (`180 ms`, `Curves.easeOutCubic`) without shifting scroll position.
  - **Value-Change Highlight**: When a discrete status PID flips (e.g., `Clutch Switch: OFF -> ON`), a `350 ms` subtle cyan/amber background tint decays smoothly so mechanics notice state changes out of the corner of their eye.
  - **Reduced Motion**: Automatically honors `MediaQuery.disableAnimations` (`OS Reduce Motion`), switching transitions to instant cross-fades while keeping live telemetry graphs smooth.

---

## 2. Adaptive Responsive Layout System (4 Form Factors)

The entire UI is built on a single responsive shell (`AppShell`) with four Material-aligned adaptive breakpoints and one **Persistent Global Status Bar** shared across every screen.

### 2.1 Breakpoint Matrix

| Form Factor | Viewport Width | Navigation Chrome | Content Layout | Bus Monitor Drawer |
| :--- | :--- | :--- | :--- | :--- |
| **1. Phone Portrait** (iOS / Android) | `< 600 dp` | Bottom Navigation Bar (4 destinations) + Bottom Sheets | Single-column scrollable cards; split-screen pinned mini-graph + PID list | Full-height draggable Bottom Sheet |
| **2. Phone Landscape / Compact Tablet** | `600 – 839 dp` | Compact Navigation Rail (`68 dp`) | 2-pane Master-Detail (collapsible ECU list + main workspace) | Modal Bottom Sheet (`65%` height) |
| **3. Tablet Landscape** (iPad / Android Tab) | `840 – 1199 dp` | Expanded/Collapsible Rail (`72 dp` / `200 dp`) | Persistent 2-pane Master-Detail + right slide-over Inspector | Docked collapsible Bottom Drawer |
| **4. Desktop** (Linux / Windows) | `>= 1200 dp` | Slim Icon Rail (`56 dp`) + Resizable ECU Sidebar (`270 dp`) | **3-Pane Workshop IDE**: ECU Sidebar + Main Diagnostic Canvas + Optional Inspector (`320 dp`) | **Docked Resizable Bottom Drawer** (`240 dp` default, toggle `` ` ``) |

### 2.2 Persistent Global Status Bar (All Form Factors)

Always anchored at the top of the app (`48 dp` desktop / `52 dp` mobile safe-area):

```text
Desktop:
+---------------------------------------------------------------------------------------------------+
| [🦁 PP2000]  [● vLinker MC+ (BLE) ▾]  [TX● RX●]  [⚡ 12.6V]  |  308 T7 · VF34C9HZH... (DAM 11842) |  [⌘K] [☀/☾] |
+---------------------------------------------------------------------------------------------------+

Phone Portrait (Compact 2-row or pill-condensed):
+------------------------------------------+
| [● vLinker BLE] [TX/RX] [⚡12.6V]  [☾]   |
| 308 T7 · VF34C9H... · AEE2004     [▾]    |
+------------------------------------------+
```

- **Connection Pill** (`[● vLinker MC+ (BLE)]`): Green = connected, Cyan pulsing = active bus session, Amber = reconnecting, Slate = disconnected/Demo Mode (`[◈ DEMO: 308 T7]`). Tapping opens the Connection Hub or quick-switcher sheet.
- **Live Bus LEDs** (`TX● RX●`): Real-time transport activity indicator; tapping opens the Bus Sniffer drawer directly.
- **Battery Voltage Pill** (`[⚡ 12.6V]`):
  - Polled automatically via `DiagnosticChannel::read_battery_voltage()` (ATRV on STN/ELM, `SUPER.PC` `0x58..0x62` voltmeter on Actia XS) every 2 seconds when bus is idle (or interleaved between keepalives).
  - **Color Thresholds**:
    - `>= 12.2 V`: Green (safe for all operations including telecoding & actuators)
    - `11.8 – 12.1 V`: Amber (`LOW` badge — caution advised; connect charger for coding)
    - `< 11.8 V`: Pulsing Red (`CRIT` — **blocks telecoding & heavy actuators** unless user explicitly acknowledges voltage override)
    - `>= 13.5 V`: Green + `CHG` indicator (engine running / battery maintainer connected)
  - Tapping the voltage pill reveals a 60-second mini voltage sparkline + adapter firmware & latency stats.

### 2.3 Form Factor Layout Blueprints

#### Form Factor 1: Phone Portrait (`< 600 dp`)

```text
+------------------------------------------+
| [● vLinker BLE] [●]  [⚡12.6V]    [☀/☾]  |  <- Persistent Status Bar
| 308 T7 (2009) · VF34C9HZH9S...   [Swap]  |
+------------------------------------------+
|  < Global Test     BSI2004 (0x752/652)   |  <- Contextual Header
| [Faults (2)] [Live] [Actuators] [Coding] |  <- Scrollable Tab Strip
+------------------------------------------+
|  [Pinned Mini Oscilloscope - 140dp]      |  <- Collapsible / Drag handle
|   RPM ─── 842    Rail ─── 312 bar        |
|  ┌────────────────────────────────────┐  |
|  │ ~~~~~/\~~~~~/\~~~~~~~~~~~~~~~~~~~~ │  |
|  └────────────────────────────────────┘  |
|  [🔍 Search 142 PIDs...]     [★ Pinned]  |
|  ┌──────────────────┐┌────────────────┐  |
|  │ Engine Speed     ││ Fuel Rail Pres │  |  <- 2-col touch-friendly cards
|  │   842  rpm       ││  312.4  bar    │  |     (48dp+ touch targets)
|  │ ████░░░░░░ 8000  ││ ███░░░░░ 1600  │  |
|  └──────────────────┘└────────────────┘  |
|  ┌──────────────────┐┌────────────────┐  |
|  │ Coolant Temp     ││ Battery Volt   │  |
|  │    89  °C        ││   14.1  V      │  |
|  └──────────────────┘└────────────────┘  |
+------------------------------------------+
| [ ● REC ]  [ Freeze ]   [ + Add to Plot] |  <- Thumb-Zone Action Bar
+------------------------------------------+
| [Connect]   [Scan]   [● ECU]   [Garage]  |  <- Bottom Nav Bar (4 items)
+------------------------------------------+
```

#### Form Factor 2 & 3: Phone Landscape / Tablet (`600 – 1199 dp`)

```text
+-----------------------------------------------------------------------------+
| [● Actia XS (USB)] [TX●RX●] [⚡12.8V] | 308 T7 · VF34C9HZH... | [Bus] [☀/☾] |
+-----+-----------------------+-----------------------------------------------+
| Conn| ECUs (14 Found) [All▾]| BSI2004 · 0x752/0x652 · KWP2000-CAN           |
|     | [🔍 Filter ECU...]    | [Faults (2)] [Live] [Actuators] [Coding][Tree]|
| Scan| ───────────────────── +-----------------------------------------------+
|     | > [✕2] BSI2004   HS   |  ACTIVE / CONFIRMED (1)                       |
| ●ECU|   [✓0] EDC16C34  HS   |  ┌─────────────────────────────────────────┐  |
|     |   [▲1] ABS MK60  HS   |  │ [✕] F40A  Oil level gauge fault         │  |
| Gar |   [✓0] AIRBAG    HS   |  │     Permanent · Mileage: 142,810 km     │  |
|     |   [✓0] DAE Steer HS   |  │     [Freeze Frame ▾]  [Notes]  [Copy]   │  |
|     |   [✓0] CLIM      LS   |  └─────────────────────────────────────────┘  |
|     |   [✓0] RD4 Radio LS   |  INTERMITTENT / PENDING (1)                   |
|     |   [✓0] EMF Disp  LS   |  ┌─────────────────────────────────────────┐  |
| Set |                       |  │ [▲] F99C  Left front sidelamp open      │  |
+-----+-----------------------+-----------------------------------------------+
```

#### Form Factor 4: Desktop Workshop Layout (`>= 1200 dp`)

```text
+----------------------------------------------------------------------------------------------------------+
| [🦁 PP2000] [● Actia XS USB ▾] [TX●RX●] [⚡12.8V] | 308 T7 · VF34C9HZH9S123456 · DAM 11842 | [⌘K] [☀/☾] |
+----+--------------------------+----------------------------------------------------+---------------------+
| 🔌 | VEHICLE ECUS   [Rescan]  | BSI2004 · Body Systems Interface    [0x752/0x652]  | INSPECTOR (opt.)    |
|    | [Topology] [● List]      | [Faults 2] [● Live Data] [Actuators] [Coding] [Tr] | ─────────────────── |
| 📡 | ──────────────────────── | ────────────────────────────────────────────────── | Freeze Frame / Info |
|    | HS-CAN 500k (Pins 6/14)  |  ┌──────────────────────────────────────────────┐  | ECU: BSI2004_P08    |
| ●🧩|  ● [✕2] BSI2004    14ms  |  │ 60fps Oscilloscope (4 ch) [Pause][REC][CSV]  │  | SW:  9664059080     |
|    |    [✓0] EDC16C34   11ms  |  │  ╭─╮   ╭───╮  [Ch1 RPM] [Ch2 Rail] [Ch3 EGR] │  | HW:  9663798480     |
| 🚗 |    [▲1] ESP MK60   18ms  |  │ ─╯ ╰───╯   ╰─────────────────────────|────── │  | Proto: KWP-on-CAN   |
|    |    [✓0] RBG Airbag 22ms  |  │                        T=14.22s      |       │  | Keepalive: 3.0s OK  |
|    |    [✓0] DAE Steer  16ms  |  └──────────────────────────────────────────────┘  | ─────────────────── |
|    | LS-CAN 125k (Pins 3/8)   |  [🔍 Search PIDs...] [All] [Engine] [★ Pinned (4)] | Selected Channel:   |
|    |    [✓0] CLIM Auto  34ms  |  ┌────────────────────┬──────────┬──────────────┐  | Fuel Rail Pressure  |
|    |    [✓0] RD4 Audio  29ms  |  │ Parameter          │ Value    │ Min / Avg/Max│  | DID/LID: 0x21 C1    |
|    |    [✓0] EMF-C Disp 31ms  |  │ ★ Engine Speed     │  842 rpm │ 790/845/2410 │  | Raw: 0x0C 0x34      |
|    |                          |  │ ★ Fuel Rail Press  │ 312.4bar │ 298/315/1120 │  | Formula: x*0.1 bar  |
| ⚙  | [Clear All Faults...]    |  │ ★ EGR Command      │  42.0 %  │   0/ 38/  95 │  | Bus Rate: 18.4 Hz   |
+----+--------------------------+----------------------------------------------------+---------------------+
|  ▲ POWER-USER DRAWER  [● Bus Sniffer] [Raw UDS/KWP Console] [Adapter AT/XS Log]      [Filter: 752] [✕]  |
|  11:42:08.114  TX ->  0x752  [2]  21 C1                             (KWP ReadDataByLocalId 0xC1)         |
|  11:42:08.128  <- RX  0x652  [18] 61 C1 03 4A 0C 34 2A 00 ...       (ISO-TP 3 frames · 14ms)             |
+----------------------------------------------------------------------------------------------------------+
```

---

## 3. Complete Screen-by-Screen UX & Interaction Flows

### 3.1 Application Navigation & Session State Machine

```mermaid
stateDiagram-v2
    [*] --> AdapterHub: Cold Start (<1s)
    AdapterHub --> AdapterHub: Auto-Scan BLE / USB / WiFi / SocketCAN / Actia XS
    AdapterHub --> VehicleID: Adapter Connected (or Demo Mode)
    VehicleID --> GarageHistory: Open Saved Vehicle
    VehicleID --> GlobalTest: VIN + DAM Resolved
    GarageHistory --> GlobalTest: Connect & Rescan
    GarageHistory --> SnapshotViewer: View Offline Report / Playback

    state DiagnosticSession {
        GlobalTest --> EcuWorkspace: Select ECU
        EcuWorkspace --> GlobalTest: Back to Topology / Matrix
        state EcuWorkspace {
            [*] --> FaultsTab
            FaultsTab --> LiveDataTab
            LiveDataTab --> ActuatorsTab
            ActuatorsTab --> TelecodingTab
            TelecodingTab --> ProceduresTab
            ProceduresTab --> FaultsTab
        }
    }

    DiagnosticSession --> AdapterHub: Adapter Disconnected (Auto-Reconnect Banner)
```

```mermaid
flowchart LR
    A["Adapter Hub"] --> B["Vehicle ID & DAM Decoder"]
    B --> C["Global Test (Topology / Matrix)"]
    C --> D["ECU Workspace"]
    D --> D1["Faults & Freeze-Frames"]
    D --> D2["Live Data & 60fps Oscilloscope"]
    D --> D3["Actuator Tests (Safe Guarded)"]
    D --> D4["Telecoding (Diff + Auto-Backup)"]
    D --> D5["Guided Procedures (IPSA Stepper)"]
    A -. "Offline / Saved" .-> G["My Garage & History Timeline"]
    D -. "Toggle Anywhere (`)" .-> P["Power-User Bus / Console Drawer"]
```

---

### 3.2 Screen 1: Connection & Adapter Hub

**Goal**: Zero-friction adapter discovery in `< 3 seconds`, crystal-clear bus capability transparency (so users immediately understand what their adapter can and cannot reach on their Peugeot), and instant offline simulator access.

#### Key UX Elements
1. **Multi-Transport Live Discovery List** (auto-scans on screen open, OS-aware):
   - Shows transport badge (`BLE`, `USB-XS`, `USB-SER`, `Wi-Fi`, `SocketCAN`, `J2534-2`, `DoIP`), signal/link indicator, last-used favorite pin, and detected chipset (`STN2255`, `Actia Evolution XS Rev C`, `CANable SocketCAN`, `ELM327 v2.1 Clone`).
   - **OS-Filtered Smart Hints**: On iOS, displays a compact non-intrusive helper note explaining why BLE (`vLinker MC+/FD+`, `OBDLink CX`), Wi-Fi TCP, or USB-C Ethernet DoIP are supported while USB/BT Classic require MFi.
2. **Live Capability Badges** (mapped directly from `pp2000_hal::AdapterCapabilities`):
   - `HS-CAN 500k` (`6/14`) — Green when supported
   - `LS-CAN 3&8` (`125k`) — Green on Actia XS / J2534-2; Amber `Cable Req` on STN/SocketCAN (tooltip: *"PSA Body CAN uses pins 3 & 8, NOT Ford MS-CAN 3 & 11 — use passive 3/8->6/14 breakout cable"*)
   - `K-Line Mux` — Green on Actia XS / J2534-2; Slate `Pin 7 Only` on STN/ELM
   - `PSA2` — Green on Actia XS / bit-bang KKL; Slate otherwise
   - `STPX 4KB` / `8KB Native` — Highlights multi-frame ISO-TP reliability
   - `DoIP` — Green when ISO 13400 Ethernet interface detected
3. **Cheap ELM327 Clone Guardrail**:
   - On connection, Rust automatically runs a quick 300ms capability probe (`ATI`, `STI`, `ATFCSH 752`, `ATFCSM 1`, `ATV1`).
   - If `ATFCSM 1` returns `?`, the UI renders an unambiguous **Amber/Red Warning Card**: *"ELM327 Clone Detected (No Custom Flow Control `ATFCSM 1`) — Multi-frame PSA ECUs (`0x6xx`/`0x7xx`) will fail. Recommended: Vgate vLinker MC+/FD+ or OBDLink CX/EX."*
4. **Voltage & Readiness Check**:
   - Displays live battery voltage immediately upon link-up, warning before entering coding if `< 11.8 V`.
5. **One-Tap Demo / Simulator Mode**:
   - Prominent secondary button: `Launch Demo Mode (No Adapter)` with quick preset picker (`Peugeot 308 T7 1.6 HDi · AEE2004`, `Peugeot 308 T9 2.0 BlueHDi · EMP2 UDS`, `Peugeot 206 MUX · VAN+K-Line`).

#### ASCII Wireframe (Desktop / Tablet Canvas)

```text
+------------------------------------------------------------------------------+
| CONNECTION & ADAPTER HUB                      [⟳ Rescan]  [◈ Try Demo Mode]  |
+------------------------------------------------------------------------------+
| DISCOVERED ADAPTERS                                                          |
| ┌──────────────────────────────────────────────────────────────────────────┐ |
| │ [USB-XS] Actia Evolution XS (Rev C · FW 4.3.7)     [⚡ 12.6V]  [CONNECTED]│ |
| │          VID 0x103A · PID 0xF008 · Native libusb   Latency: 4 ms         │ |
| │  [✓ HS-CAN 6/14] [✓ LS-CAN 3/8] [✓ K-Line Mux] [✓ PSA2] [✓ 8KB ISO-TP]   │ |
| └──────────────────────────────────────────────────────────────────────────┘ |
| ┌──────────────────────────────────────────────────────────────────────────┐ |
| │ [BLE]    Vgate vLinker MC+ (STN2255 · FW 2.2.88)   RSSI -58dBm [Connect] │ |
| │  [✓ HS-CAN 6/14] [⚠ LS-CAN 3/8: Cable] [Pin 7 K-Line] [✓ STPX 4KB]      │ |
| └──────────────────────────────────────────────────────────────────────────┘ |
| ┌──────────────────────────────────────────────────────────────────────────┐ |
| │ [CAN]    Linux SocketCAN (can0 · 500 kbps · UP)                [Connect] │ |
| │  [✓ HS-CAN 6/14] [⚠ LS-CAN 3/8: Cable] [✓ Kernel ISO-TP]                 │ |
| └──────────────────────────────────────────────────────────────────────────┘ |
| ┌──────────────────────────────────────────────────────────────────────────┐ |
| │ [Wi-Fi]  Manual TCP / DoIP Endpoint (192.168.0.10:35000 / DoIP :13400)   │ |
| │          Host: [ 192.168.0.10 ]  Port: [ 35000 ]  Type: [STN/ELM ▾] [Go] │ |
| └──────────────────────────────────────────────────────────────────────────┘ |
|                                                                              |
| DIAGNOSTIC DATA PACK                                                         |
| [✓] pp2000.pack v2026.1 (104 MB · 37,129 ECUs · 217,290 DTCs · EN/FR/DE)     |
|                                                         [Import / Update...] |
+------------------------------------------------------------------------------+
```

---

### 3.3 Screen 2: Vehicle Identification & "My Garage"

**Goal**: Identify the exact Peugeot/Citroën/DS vehicle in **one tap** via Auto-VIN (`UDS 0x22 F190` / `KWP 0x21 81`), effortlessly decode the PSA **DAM / RPO / OPR** build number without Googling lookup tables, and give instant access to saved vehicles and their full diagnostic history.

#### Key UX Elements
1. **Auto-VIN & Architecture Detection Card**:
   - Automatic probe across standard BSI/Engine addresses (`0x752/0x652`, `0x7E0/0x7E8`, `0x6A8/0x688`, K-Line pin 7) as soon as an adapter connects.
   - Displays decoded VIN breakdown: Brand (`Peugeot`), Model (`308 T7 Hatchback 5D`), Engine (`DV6TED4 1.6 HDi 110 FAP`), Electrical Architecture (`AEE 2004 Full CAN`), and detected Protocol (`KWP2000-on-CAN`).
   - Manual fallback selector (Brand -> Model -> Generation -> Engine) for pre-2001 ECUs without electronic VIN storage.
2. **Inline DAM / RPO / OPR Decoder**:
   - Input field accepting 5-digit DAM (`11842`) + optional 2-char factory code (`89`).
   - Instantly renders: **`Build Date: 12 April 2009 · Plant: Sochaux (89)`** + *"Where to find it?"* popover with a clean vector diagram of the driver-door tire pressure / B-pillar sticker showing which digits are DAM vs. paint code.
   - Auto-saved to the vehicle's Garage profile so the user never has to re-enter DAM again (fixing one of PP2000/DiagBox's most annoying repeated prompts!).
3. **My Garage & Diagnostic History Timeline**:
   - Persistent local SQLite vehicle roster (`garage.sqlite`) with nickname, VIN, DAM, odometer, last scan date, and fault health badge.
   - Selecting any saved vehicle shows its **Chronological Timeline**:
     - Global Test Snapshots (`2026-12-18 · 142,810 km · 2 Active DTCs (-1 vs prev)`) -> clickable offline viewer & PDF/JSON export.
     - Pre-Clear & Pre-Telecode Backups (`BSI2004 Zone 2100 backup · Rollback available`).
     - Recorded Live Data Sessions (`DPF Regen Highway Drive · 18m 40s · 6 channels`) -> opens directly in Oscilloscope Playback mode.

#### ASCII Wireframe

```text
+------------------------------------------------------------------------------+
| VEHICLE IDENTIFICATION & MY GARAGE                                           |
+------------------------------------------------------------------------------+
| ┌─ DETECTED VEHICLE (LIVE VIA ACTIA XS) ───────────────────────────────────┐ |
| │  VIN: VF34C9HZH9S123456  [✓ Verified via BSI2004]     [Re-read VIN]      │ |
| │  Peugeot 308 (T7) · 1.6 HDi DV6TED4 (9HZ) · AEE 2004 Full CAN            │ |
| │                                                                          │ |
| │  DAM / RPO / OPR: [ 11842 ][ 89 ]  ->  12 Apr 2009 · Sochaux, France (?) │ |
| │  Odometer (BSI):  142,810 km                                             │ |
| │                                                                          │ |
| │  [ ▶ START GLOBAL TEST ]     [ Quick ECU Jump ▾ ]     [ ★ Save to Garage]│ |
| └──────────────────────────────────────────────────────────────────────────┘ |
|                                                                              |
| MY GARAGE (3 SAVED VEHICLES)                      [+ Add Manually / Offline] |
| ┌──────────────────────────────────┐ ┌─────────────────────────────────────┐ |
| │ 🚗 2009 Peugeot 308 T7 ("Daily") │ │ TIMELINE: 2009 Peugeot 308 T7       │ |
| │    VF34C9HZH9S123456 · DAM 11842 │ │ ─────────────────────────────────── │ |
| │    [✕ 2 Active]  Last: Today     │ │ ● Today 11:30 · Global Test (14 ECU)│ |
| ├──────────────────────────────────┤ │   2 Active, 1 Pending · [View] [PDF]│ |
| │ 🚗 2003 Peugeot 206 GTi (MUX)    │ │ ● Dec 14 · Telecoding Backup (BSI)  │ |
| │    VF32CRFN... · DAM 09612       │ │   Cruise Control enabled · [Diff]   │ |
| │    [✓ 0 Faults]  Last: 6d ago    │ │ ● Dec 10 · Live Log (DPF Drive 14m) │ |
| ├──────────────────────────────────┤ │   6 ch · 16,800 samples · [Replay]  │ |
| │ 🚗 2016 Peugeot 308 T9 SW (EMP2) │ │ ● Nov 22 · Pre-Clear Fault Snapshot │ |
| │    VF3LCBHZ... · DAM 14510       │ │   4 DTCs archived before clear      │ |
| │    [▲ 1 Pending] Last: 3w ago    │ └─────────────────────────────────────┘ |
| └──────────────────────────────────┘                                         |
+------------------------------------------------------------------------------+
```

---

### 3.4 Screen 3: Global Test (Live Topology & ECU Matrix)

**Goal**: Turn the dreaded 3-minute DiagBox Global Test into a **live, transparent, real-time diagnostic dashboard** where ECUs appear as they reply, bus architecture is visually obvious, and bulk fault clearing is 100% auditable.

#### Key UX Elements
1. **Progressive Streaming Scan (`Stream<ScanProgress>`)**:
   - Top slim progress strip shows `Scanning 9 / 16 ECUs · Elapsed 3.4 s · 2 Faults Found` with an immediate **`Stop Scan`** button.
   - As each ECU answers (`0x21 80` / `0x22 F18x` + `0x19 02 FF` / `0x17 FF00`), its card/node immediately transitions from pulsing slate (`Probing 0x6A8...`) to colored status (`✓ OK`, `▲ 1 Pending`, `✕ 2 Active`, or `— Not Fitted`).
   - Users can **click any already-scanned ECU immediately** (which pauses or gracefully yields the scan) or let the scan finish in seconds.
2. **Dual View Mode**:
   - **Visual Bus Topology View**: Clean interactive architectural diagram of the vehicle's actual PSA buses (`HS-CAN 500k Pins 6/14`, `LS-CAN 125k Pins 3/8`, `K-Line Mux`, `VAN-via-BSI Gateway`), showing `BSI` as the central gateway node.
     - If connected via an STN2120 BLE adapter without a `3/8 -> 6/14` cable, the `LS-CAN 125k` branch clearly displays an amber pill: **`Cable Needed (Pins 3 & 8)`** with a one-tap `"Prompt me to swap cable & scan LS-CAN"` guided workflow!
   - **ECU Matrix / List View**: Dense, sortable, filterable table (`All`, `With Faults (3)`, `HS-CAN`, `LS-CAN`, `Unreachable`) showing ECU Name, Subsystem, TX/RX IDs, Protocol, Latency, DTC Count Pill, and Quick Actions (`Open`, `Clear`).
3. **Safe One-Tap "Clear All Faults"**:
   - Clicking **`Clear All Faults (3 ECUs)`** opens a crisp confirmation sheet:
     - **Step 1 (Automatic & Mandatory by default)**: Saves an immutable **Pre-Clear Diagnostic Snapshot** (JSON + exportable PDF containing every active/pending DTC and freeze-frame) to the vehicle's Garage timeline.
     - **Step 2**: Sends clear commands sequentially across every ECU with faults, displaying per-ECU progress (`BSI ✓`, `EDC16 ✓`, `ABS ✓`).
     - **Step 3 (Auto-Verify)**: Automatically re-reads DTCs after 1.5 seconds and highlights **Cleared (green)** vs. **Persisted / Permanent (red)** so the mechanic immediately knows what is a genuine ongoing hardware fault.

#### ASCII Wireframe (Topology View)

```text
+------------------------------------------------------------------------------+
| GLOBAL TEST · Peugeot 308 T7           [● Topology] [List]  [⟳ Rescan]      |
| ██████████████████████ 14/14 Scanned (4.8s) · 2 Active · 1 Pending          |
| [Export PDF/JSON Report]                        [🧹 Clear All Faults (3)]   |
+------------------------------------------------------------------------------+
|                                                                              |
|                     ┌─────────────────────────────┐                          |
|                     │  OBD-II DLC (J1962 16-Pin)  │                          |
|                     └──────┬───────────────┬──────┘                          |
|               Pins 6 & 14  │               │  Pins 3 & 8                     |
|           HS-CAN (500 kbps)│               │  LS-CAN / DIAG-CAN2 (125 kbps)  |
|                            ▼               ▼                                 |
|  ┌──────────────────────────────┐     ┌──────────────────────────────┐       |
|  │ ★ BSI2004 (Gateway)   [✕ 2]  │     │ [✓ 0] CLIM (Auto A/C)        │       |
|  │   0x752 / 0x652 · KWP-CAN    │     │   0x764 / 0x664 · 31 ms      │       |
|  └──┬────────┬────────┬─────────┘     ├──────────────────────────────┤       |
|     │        │        │               │ [✓ 0] RD4 Audio Head Unit    │       |
|     ▼        ▼        ▼               │   0x760 / 0x660 · 28 ms      │       |
| ┌────────┐┌────────┐┌────────┐        ├──────────────────────────────┤       |
| │EDC16C34││ESP MK60││ AIRBAG │        │ [✓ 0] EMF-C Display          │       |
| │ Engine ││ ABS/ESP││  RBG   │        │   0x765 / 0x665 · 34 ms      │       |
| │ [✓ 0]  ││ [▲ 1]  ││ [✓ 0]  │        ├──────────────────────────────┤       |
| │ 0x6A8  ││ 0x6AD  ││ 0x6AF  │        │ [✓ 0] AAS Parking Aid        │       |
| └────────┘└────────┘└────────┘        │   0x75E / 0x65E · 29 ms      │       |
| ┌────────┐┌────────┐                  └──────────────────────────────┘       |
| │  DAE   ││  BSM   │       (Tip: Click any ECU node to open Deep-Dive)       |
| │Steer.  ││Engine  │                                                         |
| │ [✓ 0]  ││Fusebox │                                                         |
| │ 0x6B5  ││ [✓ 0]  │                                                         |
| └────────┘└────────┘                                                         |
+------------------------------------------------------------------------------+
```

---

### 3.5 Screen 4: ECU Deep-Dive Workspace (Tabbed, Zero Modal Lockups)

Every ECU opens into a consistent, persistent header with **5 non-blocking tabs** plus a quick **`ECU ID`** popover (SW/HW/Calibration version, supplier, coding date):

```text
BSI2004 · Body Systems Interface   [HS-CAN · 0x752/0x652 · KWP2000]   [Keepalive ● 3.0s]  [ℹ ECU ID]
[ ● Faults (2) ]   [ Live Data ]   [ Actuators ]   [ Telecoding ]   [ Guided Procedures ]
```

#### Tab 4.1: Faults (DTCs) & Freeze-Frames

- **Smart Grouping**: Automatically segments faults into collapsible priority bands:
  1. **Active / Confirmed (`status.fault`)** — currently present faults
  2. **Pending / Temporary (`status.warn`)** — intermittent or unconfirmed
  3. **Historic / Stored (`status.muted`)** — logged in JDD / *Journal Des Défauts*
- **Rich Expandable Fault Cards**:
  - Code in bold tabular mono (`P0299` / `F40A`), localized description from `GPC.FDB`/`pp2000.pack`, status byte chips (`TestFailed`, `Confirmed`, `WarningIndicator`), occurrence count, mileage.
  - **Inline Freeze-Frame Accordion**: Clean 2-column key-value grid of environmental conditions captured when the DTC triggered (Engine RPM, Speed, Coolant Temp, Battery Voltage, Boost Pressure, Ignition State).
  - **Workshop Context**: Suspected causes & characterization from `GPC.FDB` + optional user repair note field persisted to the Garage timeline.
  - **Actions**: `Copy DTC + Freeze Frame` (clean Markdown/plain text for forums/clients), `Read JDD Fault Log` (BSI journal), `Refresh`, `Clear ECU Faults` (with automatic pre-clear backup).

```text
+------------------------------------------------------------------------------+
| FAULTS · EDC16C34 (Engine)     [⟳ Refresh] [📋 Copy All] [🧹 Clear ECU DTCs] |
| Filter: [● All (3)] [Active (1)] [Pending (1)] [Historic (1)]  [🔍 Search]   |
+------------------------------------------------------------------------------+
| ACTIVE / CONFIRMED (1)                                                       |
| ┌──────────────────────────────────────────────────────────────────────────┐ |
| │ [✕] P0299   Turbocharger pressure regulation: Measured pressure too low  │ |
| │     Confirmed · Permanent · MIL ON · Count: 4                  [Copy] [▾]│ |
| │ ──────────────────────────────────────────────────────────────────────── │ |
| │ FREEZE FRAME SNAPSHOT (Captured at 142,794 km)                           │ |
| │  Engine Speed       2,640 rpm       Measured Boost     1,380 mbar        │ |
| │  Vehicle Speed         94 km/h      Boost Target       2,120 mbar        │ |
| │  Coolant Temp          88 °C        Turbo Solenoid RCO    78.4 %         │ |
| │  Battery Voltage     14.2 V         Atmospheric Press  1,008 mbar        │ |
| │ ──────────────────────────────────────────────────────────────────────── │ |
| │ SUSPECTED CAUSES (GPC): Vacuum circuit leak, electrovalve, intercooler   │ |
| │ hose split, turbocharger variable geometry sticking.                     │ |
| │ [ + Add Workshop Note ]  [ 📈 Plot Related PIDs (Boost/RCO/RPM) ]        │ |
| └──────────────────────────────────────────────────────────────────────────┘ |
|                                                                              |
| PENDING / INTERMITTENT (1)                                                   |
| ┌──────────────────────────────────────────────────────────────────────────┐ |
| │ [▲] P1351   Pre-heating relay circuit: Relay controlled & plugs not fed  │ |
| │     Intermittent · MIL OFF · Count: 12                         [Copy] [▸]│ |
| └──────────────────────────────────────────────────────────────────────────┘ |
+------------------------------------------------------------------------------+
```

> **Signature UX Shortcut**: Notice the **`[ 📈 Plot Related PIDs ]`** button inside the Freeze-Frame! Because freeze-frame parameters map directly to `DSD` live PIDs, one tap switches to the **Live Data** tab with those exact parameters pre-pinned and plotted on the oscilloscope!

---

#### Tab 4.2: Live Data & Real-Time 60fps Oscilloscope

- **Two Integrated Regions** (split view on desktop/tablet; collapsible pinned chart + card grid on phone):
  1. **Multi-Channel 60/120fps Oscilloscope Canvas**:
     - Plots up to **8 color-coded live channels** simultaneously (distinct, colorblind-safe categorical palette: Cyan, Amber, Emerald, Magenta, Cobalt, Coral, Lime, Violet).
     - **Axis Modes**: `Normalized Overlay (0–100%)` for comparing shape/correlation (e.g., Boost Target vs. Actual vs. Turbo Solenoid %) or `Split Stacked Lanes` with exact per-channel engineering units.
     - **Interactive Scrubbing & Cursors**: Touch/drag or hover drops a vertical crosshair cursor showing exact synchronized tabular values at timestamp `T`, plus Delta Cursor mode (`ΔT`, `ΔY`) for measuring actuator rise times and turbo spool lag.
     - **Triggers**: Optional threshold trigger (e.g., *"Auto-freeze capture when `Fuel Rail Pressure < 250 bar` with 5s pre-trigger buffer"*) — a massive workshop upgrade over DiagBox's static MPM tables.
     - **Recording & Playback**: `● REC` streams raw timestamped samples to disk (`CSV` or compressed `.pp2klog`), displays elapsed time & sample count, and lets the user scrub/replay the drive immediately afterward.
  2. **Searchable / Pinable PID Grid & Preset Groups**:
     - Organized by `GPC` logical groups (`Injection`, `Air / Turbo`, `DPF / FAP`, `Electrical`, `All PIDs`) + user-created custom presets (e.g., `"HDi Turbo Check"`).
     - Each PID card/row shows: Pin-to-Graph toggle (`★`), Parameter Name, Tabular Live Value + Unit, Normal Range bar (highlights amber/red if outside spec), `Min / Avg / Max` summary, and optional `Raw Hex` toggle.
     - **Smart Polling Scheduler**: Rust only polls PIDs currently **visible on screen or pinned to the graph/recorder**, dynamically grouping DIDs/LIDs that share the same ECU frame (`DSD` service batching) to maximize refresh rate (often **15–40 Hz** over HS-CAN STN/Actia XS!).

```text
+------------------------------------------------------------------------------+
| LIVE DATA · EDC16C34     Rate: 24.6 Hz · 4 Ch Active   [Preset: HDi Turbo ▾] |
+------------------------------------------------------------------------------+
| ┌─ OSCILLOSCOPE [● Live] [⏸ Pause] [● REC 00:42] [Trigger: Off ▾] [Axes ▾] ─┐|
| │ 2500 mbar                                      │ Cursor T = 00:38.42      │|
| │         ╭───────╮  --- Boost Target (2140)     │ ■ Boost Tgt: 2,140 mbar  │|
| │ 1500   ╭╯  ╭───╮╰╮ ─── Boost Actual (1890)     │ ■ Boost Act: 1,890 mbar  │|
| │       ╭╯  ╭╯   ╰╮╰─────────────────────────────┼ ■ Turbo RCO:  74.2 %     │|
| │  500 ─╯───╯     ╰──────────────────────────────┼ ■ Engine RPM: 2,810 rpm  │|
| │      -30s        -20s        -10s       -0s    │   [Zoom: 30s ▾] [Export] │|
| └───────────────────────────────────────────────────────────────────────────┘|
| [🔍 Search 168 PIDs...] [All] [Injection] [● Air/Turbo] [FAP/DPF] [★ Graph]  |
| ┌────────────────────────────────────┬──────────────┬────────┬──────────────┐|
| │ Parameter                          │ Live Value   │ Spec   │ Min / Avg/Max│|
| ├────────────────────────────────────┼──────────────┼────────┼──────────────┤|
| │ [■★] Turbo Boost Pressure (Actual) │  1,890 mbar  │ ▓▓▓▓░  │ 980/1340/2210│|
| │ [■★] Turbo Boost Target            │  2,140 mbar  │ ▓▓▓▓▓  │ 990/1410/2280│|
| │ [■★] Turbo Electrovalve RCO        │   74.2 %     │ ▓▓▓░░  │ 12.0/54/88.5 │|
| │ [■★] Engine Speed                  │  2,810 rpm   │ ▓▓░░░  │ 795/1840/3620│|
| │ [ ☆] Air Mass Flow Measured        │  612 mg/str  │ ▓▓▓░░  │ 280/410/ 920 │|
| │ [ ☆] EGR Valve Position Copy       │    0.0 %     │ ░░░░░  │  0.0/18/ 72.4│|
| └────────────────────────────────────┴──────────────┴────────┴──────────────┘|
+------------------------------------------------------------------------------+
```

---

#### Tab 4.3: Actuator Tests (`TAM` / `TAMSERV` / UDS `0x2F` & `0x31`)

**Goal**: Make physical component activation safe, crystal clear, and verifiable with live sensor feedback — preventing accidental activation while driving or with a dying battery.

#### Key UX Elements
1. **Automatic Live Preconditions Checklist**:
   - Before any actuator can arm, the card verifies live bus preconditions in real time:
     - `[✓] Ignition ON (+APC)`
     - `[✓] Engine Stopped (0 rpm)` (or `Engine Running` where required)
     - `[✓] Vehicle Stationary (0 km/h)`
     - `[✓] Battery Voltage 12.6 V (>= 12.2 V required)`
   - If any required precondition fails, it turns red with the exact live reading (`Engine Speed: 840 rpm — Turn engine OFF to enable`) and the activation button remains safely disabled.
2. **Safety-Tiered Activation Controls**:
   - **Momentary / Hold-to-Activate** (default for high-draw/mechanical loads like radiator fan, starter relay, fuel pump): User presses and holds (`64 dp` workshop orange button); releasing finger/mouse immediately transmits `ReturnControlToECU` (`0x2F <did> 0x00`).
   - **Timed Cycle + Sticky Red `EMERGENCY STOP` Bar** (for multi-second cycling tests like EGR sweep, injector buzz test, ABS pump bleed): Displays countdown progress ring and pins a high-contrast **`■ STOP ALL ACTUATORS`** button across the bottom of the screen.
3. **Integrated Live Feedback Strip**:
   - Each actuator card embeds 1–3 relevant feedback PIDs right beneath the trigger (e.g., activating *EGR Valve Sweep* shows live `EGR Command %` and `EGR Position Copy %` side-by-side so the technician sees immediately if the valve is jammed!).

```text
+------------------------------------------------------------------------------+
| ACTUATOR TESTS · EDC16C34                     [ ■ EMERGENCY STOP ALL (Esc) ] |
+------------------------------------------------------------------------------+
| PRECONDITIONS (LIVE VERIFIED)                                                |
| [✓ Ignition ON]   [✓ Engine 0 RPM]   [✓ Speed 0 km/h]   [✓ Battery 12.6 V]   |
+------------------------------------------------------------------------------+
| ┌─ EGR Valve Opening Test (UDS 0x2F / TAM_EGR) ────────────────────────────┐ |
| │ Cycles the electric EGR valve from 0% to 80% for 10 seconds. Listen for  │ |
| │ valve movement under the intake manifold.                                │ |
| │                                                                          │ |
| │ LIVE FEEDBACK:  Command:  50.0 %   │   Position Copy:  49.2 %  [✓ TRACK] │ |
| │                 [██████████░░░░░░] │   [██████████░░░░░░]                │ |
| │                                                                          │ |
| │  [ ▶ RUN 10s CYCLE ]    or    [ ✋ HOLD TO ACTIVATE (50%) ]              │ |
| └──────────────────────────────────────────────────────────────────────────┘ |
| ┌─ Cooling Fan High Speed (GMV High) ──────────────────────────────────────┐ |
| │ ⚠️ Keep hands clear of radiator fan blades before activating.             │ |
| │ LIVE FEEDBACK:  Fan State: OFF     │   Battery Drop:  12.6 V             │ |
| │                                    [ ✋ HOLD TO ACTIVATE (Momentary) ]   │ |
| └──────────────────────────────────────────────────────────────────────────┘ |
+------------------------------------------------------------------------------+
```

---

#### Tab 4.4: Telecoding & Configuration (`XMLTLCD` / `TPMSCREEN` / UDS `0x2E`)

**Goal**: Eliminate the fear of bricking a BSI or forgetting original settings. Every edit is **diff-based**, **backed up automatically before writing**, and **reversible in one click**.

#### Key UX Elements
1. **Read & Snapshot First**:
   - Opening Telecoding reads all configuration zones (`0x21`/`0x22`) and immediately caches an in-memory baseline snapshot.
   - Displays current ECU Coding Profile + button to **`Export Current Config (JSON/Hex)`** or **`Restore from Backup (3 saved)`**.
2. **Staged Diff Editing**:
   - Parameters are grouped logically (`Customer Options`, `Lighting & Wipers`, `Security & Locking`, `Cruise Control / Limiter`, `Audio & Displays`) with search.
   - Changing a dropdown or switch highlights the row with a **`MODIFIED` orange accent bar** and increments a persistent bottom staging bar: **`2 Changes Staged · [Discard] [Review & Write ->]`**. Nothing is written to the car yet.
3. **Before vs. After Review Modal / Sheet**:
   - Shows an exact diff table: Parameter Name, Zone/DID, **Before** (human label + raw hex), **After** (human label + raw hex).
   - Displays required security gate: e.g., `PSA Seed-Key SecurityAccess (0x27)` or `Stellantis SGW Token Required (2020+)` (if SGW locked, informs user upfront instead of failing mid-write).
   - **Battery Voltage Guard**: Requires `>= 12.2 V` green check (`< 11.8 V` blocks write with explicit charger advisory).
4. **Automatic Pre-Write Backup & Post-Write Verification**:
   - Clicking **`Slide / Hold to Write Telecoding`**:
     1. Persists full untouched zone hex snapshot to `garage.sqlite` (`telecode_backups`) with timestamp & VIN.
     2. Unlocks SecurityAccess (`0x27`) if needed and writes modified zone(s) (`0x2E` / `0x3B`).
     3. Immediately reads back each modified zone to verify byte-for-byte persistence.
     4. Shows success banner with **`[ ↶ Undo / Rollback to Pre-Write Snapshot ]`** always available in the vehicle's Garage timeline.

```text
+------------------------------------------------------------------------------+
| REVIEW TELECODING CHANGES · BSI2004 (Zone 0x2100)            [⚡ 12.7V ✓ OK] |
+------------------------------------------------------------------------------+
| SAFETY CHECKS                                                                |
| [✓ Pre-Write Backup will be saved automatically]  [✓ Engine OFF · Bat 12.7V] |
+------------------------------------------------------------------------------+
| DIFF SUMMARY (2 PARAMETERS MODIFIED)                                         |
| ┌──────────────────────────┬──────────────────────┬────────────────────────┐ |
| │ Parameter                │ BEFORE (Current)     │ AFTER (New)            │ |
| ├──────────────────────────┼──────────────────────┼────────────────────────┤ |
| │ Cruise Control / Limiter │ Absent (0x00)        │ Present w/ Limiter(0x02│ |
| │ Daytime Running Lights   │ Disabled (0x00)      │ Dedicated LED (0x01)   │ |
| └──────────────────────────┴──────────────────────┴────────────────────────┘ |
| Raw Zone 0x2100 Diff:  ... 4A [00 -> 02] 1F 80 [00 -> 01] 00 ...             |
|                                                                              |
| [ Cancel ]                                [ 🔒 HOLD 1.5s TO WRITE TO ECU ]   |
+------------------------------------------------------------------------------+
```

---

#### Tab 4.5: Guided Procedures (IPSA `.s` & PP2000 `<arbdiag>` Tree Runner)

**Goal**: Replace DiagBox's brittle 2D-coordinate-grid popup windows (`<MsgScreen>`, `<DiagScreen>`, `<Test>`, `<Switch>`) with a **modern, transparent, non-blocking Stepper UI**.

#### Key UX Elements
- **Procedure Catalog**: Searchable list per ECU (`Forced DPF/FAP Regeneration`, `Eolys Additive Tank Reset`, `Injector Coding`, `Throttle Body Relearn`, `Clutch Actuator Bite-Point Learning`, `BSI Sleep / Wake Calibration`, `Service Interval Reset`).
- **Linear Progress Stepper**: Maps the active execution path through the `.s` / `<arbdiag>` AST (`Step 2 of 5: Engine Warm-Up`), hiding internal `<Act>` / `<MathAndLogic>` / `<Test>` bookkeeping nodes unless "Show Engine Trace" is enabled.
- **Rich Embedded Step Cards**:
  - Live telemetry progress bars right inside the step (e.g., *Waiting for Coolant Temp >= 65 °C* showing `58 °C -> 65 °C` live instead of a static text box!).
  - Clean inline inputs (e.g., 8-char injector hex codes with checksum validation matching `API_CODE_INJECTEUR`).
  - Countdown timers with audio/haptic chime when user action is needed (e.g., *"Switch ignition OFF for 15 seconds... 00:09"*).
  - Always-visible **`Abort Safely`** button that executes the procedure's cleanup / exit routine rather than leaving the ECU stranded in an extended diagnostic session.

```text
+------------------------------------------------------------------------------+
| GUIDED PROCEDURE · Forced Particle Filter (DPF/FAP) Regeneration             |
| [1. Checks ✓] ── [2. Warm-Up ✓] ── [● 3. High-RPM Regen] ── [4. Cool] ── [5] |
+------------------------------------------------------------------------------+
| STEP 3 OF 5: ACTIVE REGENERATION IN PROGRESS               Elapsed: 04:18    |
|                                                                              |
| Engine RPM is automatically raised to 3,000 rpm. Ensure vehicle is parked    |
| outdoors away from flammable surfaces. Do NOT touch brake or clutch pedals.  |
|                                                                              |
| ┌───────────────────┐ ┌───────────────────┐ ┌───────────────────┐            |
| │ Exhaust Temp      │ │ Diff. Pressure    │ │ Soot Load Est.    │            |
| │   584 °C  [█████] │ │   28 mbar [██░░░] │ │   19 %   [██░░░░] │            |
| └───────────────────┘ └───────────────────┘ └───────────────────┘            |
|                                                                              |
| [ ⚠ ABORT REGENERATION SAFELY ]                                              |
+------------------------------------------------------------------------------+
```

---

### 3.6 Screen 5: Power-User Bus / Protocol Monitor Drawer

Accessible globally from any screen via the bottom drawer handle, top status bar `TX/RX` LED, or `` ` `` shortcut on desktop (full-height bottom sheet on mobile).

#### 3 Specialized Sub-Tabs
1. **Live Bus Sniffer (`Stream<BusFrame>`)**:
   - Real-time scrolling frame table: Timestamp (`HH:mm:ss.SSS`), Delta (`+14ms`), Direction (`TX ->` cobalt / `<- RX` cyan / `ERR` red), Bus (`HS-CAN`, `LS-CAN`, `K-Line`), ID (`0x752`), DLC/Len, Hex Bytes, and auto-decoded UDS/KWP service tag (`ReadDID 0xF190`, `NRC 0x78 ResponsePending`).
   - Quick filter chips: `ID Filter`, `Hide TesterPresent (0x3E)`, `ISO-TP Reassembled vs. Raw Frames`, `Pause`, `Export (.jsonl / .asc)`.
2. **Raw UDS / KWP Console**:
   - Interactive command line for engineers & tinkerers: pick target ECU (`BSI 0x752/0x652`) or custom `TX/RX` CAN IDs, enter raw hex (`22 F1 90` or `10 03`), view formatted hex + ASCII + automatic NRC description (`0x33 = securityAccessDenied`).
   - Command history (`↑`/`↓`), saved reusable hex snippets/macros.
3. **Adapter & Transport Log**:
   - Displays raw wire-level diagnostics: STN/ELM `AT` & `STPX` commands, Actia XS 3-phase `@`/`A`/`B`/`C` + `SUPER.PC` trace, BLE GATT MTU & RSSI, USB endpoint diagnostics.
   - One-click **`Copy Sanitized Diagnostic Bundle`** (auto-redacts last 6 VIN digits if checked) for GitHub bug reports.

---

## 4. Flutter + Rust (`flutter_rust_bridge`) Frontend Architecture

### 4.1 Workspace & Flutter Project Structure

Aligning directly with the existing Rust workspace (`Cargo.toml`: `pp2000-hal`, `pp2000-proto`, `pp2000-data`, `pp2000-importer`, `pp2000-cli`), we add two thin crates (`pp2000-core` for session/actor orchestration and `pp2000-ffi` for `flutter_rust_bridge` bindings) alongside the Flutter app in `app/`:

```text
pp2000/
├── crates/
│   ├── pp2000-hal/          # Existing: ByteStream, DiagnosticChannel, stn_elm, actia_xs, socketcan, mock
│   ├── pp2000-proto/        # Existing: ISO-TP, KWP2000, UDS, EcuSession, psa_catalog
│   ├── pp2000-data/         # Existing: SQLite pp2000.pack reader, i18n, formula evaluator
│   ├── pp2000-core/         # NEW: Single-owner VCI Actor, GlobalTest runner, PID scheduler,
│   │                        #      Telecode backup/diff engine, IPSA Tree runner, Voltage monitor
│   └── pp2000-ffi/          # NEW: flutter_rust_bridge v2 API surface (DTOs + StreamSinks)
└── app/                     # Flutter Cross-Platform Native App (Linux, Windows, Android, iOS)
    ├── pubspec.yaml
    ├── lib/
    │   ├── main.dart
    │   ├── app/
    │   │   ├── router.dart              # GoRouter adaptive routes + deep links
    │   │   ├── theme/
    │   │   │   ├── tokens.dart          # Garage Dark & Daylight High-Contrast tokens
    │   │   │   └── typography.dart      # Inter + JetBrains Mono (tabularFigures)
    │   │   └── shell/
    │   │       ├── app_shell.dart       # 4-form-factor responsive layout shell
    │   │       ├── status_bar.dart      # Persistent adapter, TX/RX, voltage & VIN bar
    │   │       └── command_palette.dart # Desktop Ctrl/Cmd+K quick navigation
    │   ├── core/
    │   │   ├── ffi/                     # flutter_rust_bridge generated Dart bindings
    │   │   ├── transport/               # Platform transport bridges (iOS/Android BLE, Android USB FD)
    │   │   │   ├── ble_byte_stream.dart
    │   │   │   └── android_usb_bridge.dart
    │   │   ├── storage/                 # Local garage.sqlite (vehicles, history, telecode backups)
    │   │   └── providers/               # Global Riverpod providers (session, voltage, adapter)
    │   ├── features/
    │   │   ├── connection/              # Adapter Hub, capability badges, ELM clone probe UI
    │   │   ├── garage/                  # Auto-VIN, DAM/RPO decoder, My Garage & Timeline
    │   │   ├── global_test/             # Live Topology painter + ECU Matrix + Safe Clear All
    │   │   ├── ecu_workspace/           # Shared tabbed ECU container + Keepalive indicator
    │   │   │   ├── faults/              # DTC list, Freeze-Frames, JDD, export
    │   │   │   ├── live_data/           # PID grid, high-fps Oscilloscope CustomPainter, Recorder
    │   │   │   ├── actuators/           # Preconditions checklist, Hold-to-Activate, E-Stop
    │   │   │   ├── telecoding/          # Staged diff editor, Before/After modal, Rollback
    │   │   │   └── procedures/          # IPSA / PP2000 Stepper UI
    │   │   └── bus_monitor/             # Collapsible Sniffer, Raw UDS/KWP Console, AT/XS Log
    │   └── shared/widgets/              # Reusable badges, tabular value tiles, hold buttons
    ├── android/                         # Kotlin UsbManager FD plugin + BLE/SPP permissions
    ├── ios/                             # Info.plist CoreBluetooth + Local Network entitlements
    ├── linux/                           # CMake integration for libpp2000_ffi.so + udev docs
    └── windows/                         # CMake integration for pp2000_ffi.dll
```

### 4.2 Rust-to-Flutter Streaming & Concurrency Architecture

To guarantee **zero UI jank** and **rock-solid ISO-TP / KWP2000 timing**, all VCI I/O lives inside a **single-owner Tokio Actor** (`VciCoordinator`) in `pp2000-core`. The Flutter UI never calls `DiagnosticChannel::transceive()` directly — it sends typed commands and subscribes to bounded, backpressure-safe streams via `flutter_rust_bridge` v2.

```mermaid
sequenceDiagram
    participant UI as Flutter UI (60/120fps)
    participant Prov as Riverpod / RingBuffer
    participant FFI as pp2000-ffi (FRB v2)
    participant Actor as VciCoordinator (Rust Tokio Actor)
    participant HAL as DiagnosticChannel (STN / Actia XS / SocketCAN)

    UI->>FFI: start_live_polling(ecu_id, pid_ids, rate_hz)
    FFI->>Actor: Command::StartLive(pids)
    loop High-Priority Rust Bus Loop
        Actor->>HAL: transceive(0x22 / 0x21 grouped frame)
        HAL-->>Actor: raw bytes + timestamp_us
        Actor->>Actor: Decode DSD formulas + Push to 16ms batcher
        Actor-->>FFI: StreamSink<LiveSampleBatch> (<= 60 batches/sec)
        Actor-->>FFI: StreamSink<BusFrameBatch> (optional sniffer tap)
    end
    FFI-->>Prov: LiveSampleBatch
    Prov->>Prov: Append to Float64List RingBuffer (no setState!)
    Prov-->>UI: RepaintBoundary CustomPainter ticks at vsync (60/120Hz)
```

#### Key FFI Stream Contracts (`crates/pp2000-ffi/src/api.rs`)

| Rust FFI Stream / Command | Payload Type | Batching / Backpressure Strategy |
| :--- | :--- | :--- |
| `watch_adapter_discovery()` | `Stream<Vec<DiscoveredAdapter>>` | Emits on change / 1 Hz refresh while Adapter Hub is open. |
| `watch_session_health()` | `Stream<SessionHealthEvent>` | Connection state, live battery voltage (`f32`), bus TX/RX pulse counters, active keepalive status (2–5 Hz). |
| `run_global_test(vehicle_ctx)` | `Stream<ScanProgressEvent>` | Emits immediately as each ECU completes (`Probing`, `Found`, `Timeout`, `BusUnsupported`, `Finished`); supports `CancellationToken`. |
| `stream_live_pids(ecu, pids)` | `Stream<LiveSampleBatch>` | Coalesces decoded samples into **16 ms batches** (max 60 FFI crossings/sec even if 30 PIDs poll at 40 Hz), eliminating FFI serialization overhead. |
| `watch_bus_frames(filter)` | `Stream<Vec<BusFrameDto>>` | Ring-buffered `broadcast` tap on `DiagnosticChannel` (drops oldest if UI pauses sniffer; zero impact on ECU timing). |
| `run_procedure(tree_id)` | `Stream<ProcedureStepDto>` + `submit_procedure_input(answer)` | Streams typed stepper views (`Instruction`, `Choice`, `NumericInput`, `LiveGaugeWait`, `Completed`, `Error`) replacing DiagBox's blocking XML/XSLT WebSocket loop. |

### 4.3 State Management Strategy (Riverpod 2 + Zero-Rebuild Telemetry Buffers)

Mixing standard Riverpod providers with dedicated ring-buffered notifiers gives clean architecture **without** dropping frames during 60/120fps telemetry:

1. **App & Domain State -> Riverpod 2 (`@riverpod` codegen)**:
   - `adapterSessionProvider` (connected adapter, `AdapterCapabilities`, connection state)
   - `batteryVoltageProvider` (latest voltage, severity enum, 60-sample mini sparkline)
   - `activeVehicleProvider` (VIN, DAM, architecture, saved Garage ID)
   - `globalTestProvider` (`AsyncNotifier` accumulating `Map<EcuId, EcuScanResult>` as `ScanProgressEvent` arrives)
   - `ecuFaultsProvider(ecuId)` / `telecodingStagingProvider(ecuId)` (immutable staged diffs: `Map<ParamId, StagedEdit>`)
   - Always use granular `ref.watch(provider.select((s) => s.field))` so unrelated widgets never rebuild.
2. **High-Frequency Telemetry & Oscilloscope -> `OscilloscopeStore` (`ChangeNotifier` + Typed Arrays)**:
   - **Rule**: Never put 60 Hz sample arrays inside Riverpod immutable state lists or trigger `ListView` rebuilds on every bus frame.
   - Each active channel owns a pre-allocated fixed-capacity **`Float64List` ring buffer** (e.g., `18,000` samples = 5 minutes at 60 Hz = only ~144 KB per channel, zero GC allocation!).
   - Numeric PID text readouts throttle UI text updates to **10 Hz** (human reading limit) via `ValueNotifier<FormattedPid>`, while the oscilloscope `CustomPainter` reads directly from the `Float64List` ring buffer via `Listenable` on every vsync!

### 4.4 High-FPS Oscilloscope & Topology Rendering Strategy

- **Why not stock charting packages?** Generic Flutter chart libraries (`fl_chart`, etc.) rebuild widget trees and re-allocate `FlSpot` object lists every frame, causing GC jank above ~3 channels x 500 points.
- **Custom GPU-Accelerated Canvas (`CustomPainter` + `RepaintBoundary`)**:
  - Wrap the oscilloscope plot in a dedicated `RepaintBoundary` so repaints never dirty surrounding PID cards or tabs.
  - Use **Largest-Triangle-Three-Buckets (LTTB)** or min/max pixel-column envelope decimation directly over the `Float64List` ring buffer: if the viewport is `900 px` wide and holds `15,000` points, draw at most `<= 1,800` vertices per channel (`min` and `max` per pixel column preserves sharp sensor spikes!).
  - Reuse `Path` and `Paint` objects across frames; render static gridlines and Y-axis labels in a separate lower `RepaintBoundary` layer that only repaints on zoom/pan.
  - Flutter's **Impeller** renderer (default on iOS, Android, and modern desktop builds) compiles these path draws into silky 60/120fps GPU commands with zero shader compilation jank.
- **Interactive Vehicle Bus Topology**:
  - Rendered with a lightweight custom `InteractiveViewer` + `CustomPainter` for bus wiring backbones (`HS-CAN`, `LS-CAN`, `K-Line`) and standard Flutter ECU node cards positioned via layout delegates — supporting pinch-to-zoom on phones and crisp click/hover states on desktop.

### 4.5 Platform-Specific Transport Glue (4 OSes)

The two-tier HAL (`ByteStream` + `DiagnosticChannel`) cleanly separates OS-specific transport permissions from Rust protocol logic:

| Platform | Transport | Implementation Layer | Notes & Permissions |
| :--- | :--- | :--- | :--- |
| **iOS / iPadOS** | **BLE (STN / ELM)** | Flutter `flutter_blue_plus` -> async `DartByteStream` callback into Rust `ElmStnChannel` | CoreBluetooth requires **no MFi**! Supports `vLinker MC+/FD+`, `OBDLink CX`. Requires `NSBluetoothAlwaysUsageDescription`. |
| **iOS / iPadOS** | **Wi-Fi TCP & DoIP** | Pure Rust (`tokio::net::TcpStream` / `UdpSocket`) | Requires `NSLocalNetworkUsageDescription` + multicast entitlement for DoIP UDP `13400` vehicle announcement. |
| **Android** | **BLE & BT Classic SPP** | `flutter_blue_plus` (BLE) + platform channel `BluetoothSocket` (SPP) -> Rust `ByteStream` | Requests `BLUETOOTH_SCAN` / `BLUETOOTH_CONNECT` (API 31+) with `neverForLocation`. |
| **Android** | **Native Actia XS USB & USB Serial** | Small Kotlin plugin (`UsbManager.requestPermission` -> `UsbDeviceConnection.fileDescriptor`) passed directly into Rust `rusb::Context::open_device_with_fd()` (or `nusb`) | **Enables true native Actia Evolution XS (`VID 0x103A`) on Android tablets/phones without root!** Also binds Wi-Fi `Network` handle for OBD Wi-Fi dongles without internet. |
| **Linux** | **Actia XS, SocketCAN, Serial, BLE, Wi-Fi, DoIP** | **100% Pure Rust** (`rusb`, `socketcan`, `serialport`, `btleplug`, `tokio::net`) | Ship a `/etc/udev/rules.d/99-pp2000-actia.rules` file granting user access to `VID 0x103A` (Actia XS) and `dialout` guidance for `/dev/ttyUSB*`. |
| **Windows** | **Actia XS, J2534-2, Serial, BLE, Wi-Fi, DoIP** | **100% Pure Rust** (`rusb` via WinUSB, `j2534` DLL loader, `serialport`, `btleplug` WinRT, `tokio::net`) | Uses standard Windows WinUSB (already used by Actia's 64-bit UMDF driver — zero unsigned kernel drivers!). |

### 4.6 Diagnostic Data Pack (`pp2000.pack`) & Offline Onboarding

Because `pp2000` separates the open-source engine from user-extracted OEM databases ([ARCHITECTURE.md §6](ARCHITECTURE.md)):

1. **First-Run Setup**: If no `pp2000.pack` is found in app storage, the app still works immediately for **Standard EOBD / Raw UDS / Demo Mode**, and presents a clean `"Import Diagnostic Pack"` card:
   - **Desktop**: File picker selecting `pp2000.pack` generated by `pp2000-importer`.
   - **iOS / Android**: Standard OS file picker (Files/iCloud/Drive) **plus** a convenient **"Transfer via Local Wi-Fi (QR Code)"** helper so users can run `pp2000-cli serve-pack` on their PC and pull the ~100 MB pack straight onto their phone/iPad in seconds.
2. **SQLite Performance**: `pp2000.pack` is opened read-only with `mmap_size` enabled in Rust (`rusqlite`), keeping cold lookup of ECU variants, DTC strings, and PID formulas under **< 1 ms**.

### 4.7 Performance & Verification Checklist

| Metric / Verification Target | Acceptance Criteria | How Verified |
| :--- | :--- | :--- |
| **Cold App Startup** | `< 1.0 s` to interactive Adapter Hub on mid-range mobile & desktop | Flutter DevTools timeline & release profile builds |
| **Live Oscilloscope Smoothness** | `0` dropped frames (`< 8.3 ms` @ 120 Hz / `< 16.6 ms` @ 60 Hz) with 8 channels @ 30 Hz | Flutter integration benchmark driven by `pp2000-hal::mock` high-rate stream |
| **Global Test Perceived Speed** | First ECU card renders within `< 50 ms` of first bus response; UI stays 60fps throughout | Widget + integration tests against `mock` progressive stream |
| **Telecoding Safety Invariant** | Write API (`write_telecoding_zone`) refuses execution unless pre-write backup hash is persisted & verified | Unit tests in `pp2000-core` + Flutter widget tests for Before/After diff & rollback |
| **Cross-Form-Factor Layout** | Zero overflow warnings across `360x780`, `844x390`, `1024x768`, `1440x900`, `2560x1440` in both themes | Automated Flutter Golden Tests across all 4 breakpoints × 2 themes |
