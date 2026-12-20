# Standard OBD-II Adapter Compatibility & Cross-Platform Native Architecture Feasibility

This report evaluates two foundational questions for building a modern, native replacement for **DiagBox + Peugeot Planet 2000 (PP2000)** targeting **Linux, Android, iOS, and Windows**:

1. **Hardware Compatibility**: What can standard, off-the-shelf OBD-II adapters (ELM327, STN1110/2120, J2534 PassThru, SocketCAN) actually do on Peugeot/PSA vehicles—and where do they hit hard electrical or protocol walls compared to the native **Actia Evolution XS / Lexia-3** VCI?
2. **Cross-Platform Native Feasibility**: What OS-level transport constraints (USB, Bluetooth Classic, BLE, Wi-Fi, SocketCAN, J2534, Ethernet/DoIP) govern Linux, Windows, Android, and iOS, and what software architecture and Hardware Abstraction Layer (HAL) design cleanly unifies them?

All vehicle bus, pinout, and protocol findings are grounded directly in DiagBox 9.91's driver and database artifacts extracted from `/tmp/diagbox-vm/part2.raw`.

---

## Executive Summary

| Question | Answer |
| :--- | :--- |
| **Can a standard OBD-II adapter replace Actia Evolution XS?** | **Partially—and completely for 2005+ HS-CAN ECUs if you choose the right adapter.** A genuine **STN2120/STN2255** adapter (e.g., OBDLink EX/MX+/CX, Vgate vLinker MC+/FD+/FS) or **SocketCAN / J2534** interface can handle **~90% of diagnostics** on 2005–2024 Peugeots (Full CAN 2004 KWP2000-on-CAN & CAN 2010/EMP2 UDS on pins 6 & 14). |
| **Where do standard OBD-II adapters fail?** | 1. **Cheap ELM327 clones (v2.1 / bad v1.5)** fail on PSA's non-standard `0x6xx`/`0x7xx` ISO-TP Flow Control (`ATFCSH`/`ATFCSD`/`ATFCSM`), variable DLC, and multi-frame buffer sizes.<br>2. **PSA LS-CAN / Body CAN (125 kbps)** sits on **J1962 pins 3 & 8**—NOT pins 6 & 14 and NOT Ford MS-CAN pins 3 & 11. Standard adapters need a passive pin-remapping cable, J2534-2 pin switching, or Actia XS.<br>3. **Pre-2005 Multiplexed K-Line** (106/206/306/406/307 Ph1) places non-engine ECUs (BSI, ABS, Airbag, Climate) on **8 different K-Line pins** and uses proprietary **PSA2** framing on pre-2000 ECUs. Standard ELM327 only wires pin 7 and lacks PSA2. |
| **Is a native Linux/Android/iOS/Windows app feasible?** | **Yes.** A **Rust core diagnostic engine** (`pp2000-core`) behind a layered Transport HAL, paired with a cross-platform UI (**Flutter** via `flutter_rust_bridge` or **Tauri v2**), cleanly supports all four OSes. |
| **What is the #1 platform constraint?** | **iOS blocks arbitrary USB serial, `libusb`, and Bluetooth Classic SPP** (requires Apple MFi certification). Therefore, **iOS MUST use BLE (CoreBluetooth)** (vLinker MC+/FD+, OBDLink CX), **Wi-Fi TCP** (`192.168.0.10:35000`), or **DoIP Ethernet** (USB-C/Lightning Ethernet adapter). Meanwhile, **Linux, Windows, and Android** can additionally drive USB serial, J2534 (Windows), SocketCAN (Linux), and even **native Actia Evolution XS over USB** (`libusb` / Android USB Host API). |

---

## 1. Grounding in DiagBox 9.91 VM Artifacts

Inspection of `/AWRoot/drv/` and `/AWRoot/dtrd/` inside `/tmp/diagbox-vm/part2.raw` reveals the exact hardware abstraction, buses, pinouts, and protocols DiagBox actually uses.

### 1.1 Three-Tier VCI Driver Architecture (`PCMToJ2534.ini`, `PCManager.ini`, `Gestcomm.ini`)

DiagBox supports three VCI backends configured via `/AWRoot/drv/PCMToJ2534.ini`, `/AWRoot/drv/PCManager.ini`, and `/AWRoot/drv/Gestcomm.ini`:

1. **`GestComm` (Native Actia Evolution XS / Lexia-3)**:
   - Uses `GestComm.dll` with `USBComm` (`DriverType=KLCAN`, `LinkType=USB`, `ToolName=XS`, `MaxBlockSize=8012`, `PingTime=1000`) or `AddOnBTComm` (`LinkType=BT_2`, `VPassRS2.dll`, 115200 8N1).
   - Loads protocol firmware blobs onto the VCI's 68K/LPC microcontroller (`P_PSA2.68K`, `P_5B.68K`, `P_FAST.68K`, `P_CAN.pro`, `P_KWPOnCAN.pro`, `P_CanUds.pro`, `P_UDSCQCA.pro`, `P_UDSMCV.pro`).
2. **`PassThru` (SAE J2534-1 & J2534-2 via `PCMToJ2534.dll`)**:
   - Explicitly lists supported PassThru VCIs in `PCMToJ2534.ini`:
     - `I+ME ACTIA - PassThru+ XS 2G` (`PTXS2G32.dll`)
     - `Bosch - MDI 2` (`ISO15765_STMIN=0`, `ISO15765_BS=0`, `N_BR_MIN=5`)
     - `Drew Technologies Inc. - MongoosePro MFC2` / `MFC2-BT` (`ISO15765_STMIN=0`, `ISO15765_BS=0`, `N_BR_MIN=5`, `N_CS_MIN=0`)
   - Strings inside `PCMToJ2534.dll` confirm it uses **SAE J2534-2 Pin-Switched (`_PS`)** protocol IDs (`CAN_PS`, `ISO15765_PS`, `ISO14230_PS`, `ISO9141_PS`, `J1850PWM_PS`, `J1850VPW_PS`) alongside standard J2534-1 (`ISO15765`, `ISO14230`, `ISO9141`). **Standard J2534-1 alone cannot switch pins to PSA's non-standard K-Line or secondary CAN pins.**
3. **`DPDU_API` (ISO 22900-2 D-PDU API)**:
   - Configured in `PCManager.ini` for modern VCIs (`ACTIA Core XS 5H502`, `Bosch MDI 2`, `ETAS-VCI`), using `PDUXMLnt.dll` (`PDUXML.ini` -> `Expatnt.dll`).

### 1.2 Protocol & Pin Matrix from `EURO5_MDF_Tool.xml` and `EURO5_CDF_Tool.xml`

`EURO5_CDF_Tool.xml` defines a 16-pin ISO 15031-3 OBD-II cable (`EURO5_OBD16_190CM`, 1:1 DLC pins 1–16). `EURO5_MDF_Tool.xml` enumerates every protocol and physical resource supported by the Actia EURO5/PassThru+ VCI:

| MDF Protocol ID | Short Name | Description (from `EURO5_MDF_Tool.xml`) | Bus Type / Physical Layer |
| :--- | :--- | :--- | :--- |
| `PROT_PS` | `ACTIA_PROT_PS` | Specific ACTIA: **PSA2** (pre-KWP proprietary) | `ISO_9141_2` K/L-Line |
| `PROT_K1` | `ACTIA_PROT_K1` | Specific ACTIA: **Kw2000 PSA Type 1** | `ISO_9141_2` K/L-Line |
| `PROT_K2` | `ACTIA_PROT_K2` | Specific ACTIA: **Kw2000 PSA Type 2** | `ISO_9141_2` K/L-Line |
| `PROT_K3` | `ACTIA_PROT_K3` | Specific ACTIA: **Kw2000 PSA Type 3 (OBD K)** | `ISO_9141_2` K/L-Line |
| `PROT_K4` / `K5` / `K6` | `ACTIA_PROT_K4..K6` | Kw2000 Toyota (107/C1), Fiat (Boxer/Jumper), Generic | `ISO_9141_2` K/L-Line |
| `PROT_C1` | `ACTIA_PROT_C1` | **ISO 15765-2 for PSA at 250 kbps** (Sample Point 81.25%) | `ISO_11898_2_DWCAN1` |
| `PROT_C2` | `ACTIA_PROT_C2` | **ISO 15765-2 for PSA at 500 kbps** (Sample Point 81.25%) | `ISO_11898_2_DWCAN1` |
| `PROT_C5` / `C6` / `C7` | `ACTIA_PROT_C5..C7` | ISO 15765-2 Mitsubishi 500k (4007/C-Crosser), Fiat 500k & 50k | `ISO_11898_2_DWCAN1` |
| `PROT_C8` / `CB` / `CC` | `ACTIA_PROT_C8..CC` | ISO 15765-2 J1939 250k, ISO 15765-4 EOBD 250k | `ISO_11898_2_DWCAN1` |
| `PROT_R1` / `R2` | `ACTIA_PROT_R1..R2` | ISO 15765-2 Renault 250k / 500k | `ISO_11898_2_DWCAN1` |

**Multiplexed Pin Resources in `EURO5_MDF_Tool.xml`**:
- **8 distinct K-Line module pins**: `[6, 8, 9, 12, 13, 14, 15, 16]` (plus L-line on module pin `17` on Actia's circular VCI connector, mapped to J1962 K/L pins 7, 1, 3, 8, 9, 11, 12, 13, 15).
- **2 dual-wire CAN pin pairs**: `(8, 16)` and `(7, 10)` on the Actia module connector (mapping to J1962 **pins 6/14** primary HS-CAN and **pins 3/8** secondary PSA DIAG/LS-CAN).

### 1.3 Concrete PSA KWP2000-over-CAN Parameters (`PDUDescriptor_File_CAN_CORE_XS.xml`)

`/AWRoot/dtrd/comm/data/PDUDescriptor_File_CAN_CORE_XS.xml` provides exact transport parameters for PSA's KWP2000-on-CAN stack (`ISO_14230_3_on_ISO_15765_2`):

```xml
<Protocol ShortName="ISO_14230_3_on_ISO_15765_2">
  <Comparam ShortName="CP_Baudrate" Value="500000"/>
  <Comparam ShortName="CP_CanPhysReqId" Value="0x6A8"/>
  <Comparam ShortName="CP_CanRespUSDTId" Value="0x688"/>
  <Comparam ShortName="CP_CanPhysReqFormat" Value="0x05"/>  <!-- 11-bit Normal ISO-TP -->
  <Comparam ShortName="CP_CanFillerByteHandling" Value="0"/> <!-- Variable DLC (NO padding!) -->
  <Comparam ShortName="CP_TesterPresentMessage" Value="12 1 0x3E"/>
  <Comparam ShortName="CP_TesterPresentTime" Value="3000000"/> <!-- 3.0 s -->
  <Comparam ShortName="CP_P2Max" Value="100000"/> <!-- 100 ms -->
  <Comparam ShortName="CP_P2Star" Value="6000000"/> <!-- 6000 ms -->
</Protocol>
```

> **Key Takeaway**: Notice `CP_CanPhysReqId = 0x6A8` / `CP_CanRespUSDTId = 0x688` (non-OBD `0x6xx` IDs where `RX = TX - 0x20` or asymmetric `0x7xx`/`0x6xx` pairs) and `CP_CanFillerByteHandling = 0` (unpadded variable-DLC frames). Both of these break naïve OBD-II tools.

### 1.4 Database Evidence (`REF_FAM_VEH.FDB`, `EOBD.FDB`, `CodesDIAG.xml`)

- `CodesDIAG.xml` splits all ECU diagnostic families into two top-level physical protocol categories: `TypeProtocole="KL"` and `TypeProtocole="CAN"`.
- `REF_FAM_VEH.FDB` (Firebird) maps modern PSA architectures (`B78` 308 T9 / C4 Picasso, `P2` 208 II / 2008 II, `M3_M4` 301/C-Elysée) to `BSI2010`, `BSI2010_EV`, `BSM_2010`, `BPGA2010`, and `*_UDS` ECU scripts (`RBG_SPEED_UDS`, `DAE_UDS`, `PDPC_UDS`, `MOTED_UDS`).
- `EOBD.FDB` (Firebird, table `REF_EOBD`) holds standard legislated EOBD definitions.

---

## 2. Peugeot / PSA Bus Evolution & J1962 Pinout Map

### 2.1 Vehicle Architecture Generations

| Era | PSA Architecture | Representative Models | Primary Diagnostic Bus(es) | Application Protocol(s) |
| :--- | :--- | :--- | :--- | :--- |
| **Pre-2001** | Non-Mux (AEE) | 106, 206 (early), 306, 406 D8, 605, 806 | **Multiplexed K-Line** (and L-Line) across 8+ pins; older models use 30-pin PSA brown connector | **PSA2** (proprietary 5-baud init) & early **KWP2000** (ISO 14230) |
| **2001–2005** | **VAN + CAN** (AEE 2001) | 206 MUX, 307 Ph1, 406 D9, 807, C2/C3/C5 Ph1 | **Multiplexed K-Line** on OBD port for most ECUs; HS-CAN (500k) on pins 6/14 on later models. *(VAN bus is internal; BSI gateways VAN ECUs to K-Line)* | **KWP2000** (PSA Type 1/2/3), occasional PSA2 |
| **2005–2013** | **Full CAN** (AEE 2004) | 207, 307 Ph2, 308 T7, 407, 3008 T84, 5008 T87, RCZ, C4, C5 X7 | **HS-CAN (500 kbps)** on pins **6 & 14** (Engine, Gearbox, ABS/ESP, BSI, Airbag, Power Steering).<br>**LS-CAN / DIAG-CAN2 (125 kbps)** on pins **3 & 8** (Comfort/Body/Info-Div direct access). | **PSA KWP2000-over-CAN** (`ISO 14230-3` on `ISO 15765-2`, 11-bit `0x6xx`/`0x7xx` IDs, variable DLC) |
| **2013–2020** | **CAN 2010 / EMP2** (AEE 2010) | 208 (A9), 308 (T9), 508 (W2/R8), 2008, 3008 (P84), 5008 (P87) | **HS-CAN (500 kbps)** on pins **6 & 14** (`BSI2010` acts as central gateway routing to CAN-CAR, CAN-CONF, CAN-INFO-DIV, LIN). Secondary CAN on pins **3 & 8** on select trims. | **UDS (ISO 14229-1)** over **ISO 15765-2** (11-bit `0x7xx`/`0x6xx` IDs) |
| **2020+** | **EMP2 V3 / CMP / STLA** | 208 II (P21), 2008 II (P24), 308 III (P5), 408, 3008 III | **HS-CAN / CAN-FD** on pins **6 & 14** + **DoIP (ISO 13400)** on pins **3, 11, 12, 13, 8**. Protected by **Stellantis Secure Gateway (SGW)**. | **UDS over CAN-FD & DoIP** (SGW auth required for writes/DTC clear) |

### 2.2 PSA J1962 (OBD-II 16-Pin) Pinout Table

| Pin | Standard SAE J1962 | Pre-2005 PSA (K-Line / VAN+CAN) | 2005–2019 PSA (Full CAN 2004 / CAN 2010) | 2020+ PSA / Stellantis (DoIP) | Standard ELM327 Wired? |
| :---: | :--- | :--- | :--- | :--- | :---: |
| **1** | OEM Discretionary | **K-Line** (Ignition +12V / ABS / Climate / Aux) | +12V Ignition (`+APC`) / Aux | +12V Ignition (`+APC`) | No |
| **2** | J1850 Bus+ | Unused | Unused | Unused | Yes (unused on PSA) |
| **3** | OEM Discretionary | **K-Line** (Airbag / Suspension / Steering) | **PSA LS-CAN / DIAG-CAN2 High (125 kbps)** | **DoIP Ethernet TX+** | **No** *(OBDLink MX+ uses 3 & 11 for Ford, NOT 3 & 8!)* |
| **4** | Chassis Ground | Chassis Ground | Chassis Ground | Chassis Ground | Yes |
| **5** | Signal Ground | Signal Ground | Signal Ground | Signal Ground | Yes |
| **6** | **CAN High (ISO 15765-4)** | Unused (or HS-CAN on late VAN+CAN) | **HS-CAN / DIAG-CAN High (500 kbps)** | **HS-CAN / CAN-FD High** | **Yes** |
| **7** | **ISO 9141 / KWP K-Line** | **Engine ECU / Gearbox K-Line** | Legacy K-Line (rare, e.g., Boxer/Bipper) | Unused | **Yes** |
| **8** | OEM Discretionary | **K-Line** (BSI / Instrument Cluster / Audio) | **PSA LS-CAN / DIAG-CAN2 Low (125 kbps)** | **DoIP Activation Line** | **No** |
| **9** | OEM Discretionary | **K-Line** (Auto Gearbox / Alarm / Aux) | Unused | Unused | No |
| **10** | J1850 Bus- | Unused | Unused | Unused | Yes (unused on PSA) |
| **11** | OEM Discretionary | **K-Line** (BSI / Body / Parking Aid) | Unused | **DoIP Ethernet TX-** | No |
| **12** | OEM Discretionary | **K-Line** (ABS / ESP / Power Steering) | Unused | **DoIP Ethernet RX+** | No |
| **13** | OEM Discretionary | **K-Line** (Airbag / Pretensioners) | Unused | **DoIP Ethernet RX-** | No |
| **14** | **CAN Low (ISO 15765-4)** | Unused (or HS-CAN on late VAN+CAN) | **HS-CAN / DIAG-CAN Low (500 kbps)** | **HS-CAN / CAN-FD Low** | **Yes** |
| **15** | ISO 9141 / KWP L-Line | **L-Line** (5-baud wake-up on older ECUs) | Unused | Unused | Yes |
| **16** | Battery +12V (`+BAT`) | Battery +12V | Battery +12V | Battery +12V | Yes |

> **Critical Pitfall**: Many users assume an **OBDLink MX+** or **vLinker FD+** can read PSA's 125 kbps Body/Comfort CAN because those adapters advertise "MS-CAN support". **This is false for PSA**: Ford MS-CAN is on **pins 3 & 11**, whereas PSA LS-CAN / DIAG-CAN2 is on **pins 3 & 8**. Without a pin-remapping adapter (mapping DLC 3/8 -> adapter 6/14), J2534-2 pin switching, or an Actia XS, no standard ELM/STN adapter touches pin 8.

---

## 3. Standard OBD-II Adapter Compatibility Matrix

### 3.1 Adapter Capability Comparison

| Adapter Class | Examples | HS-CAN 500k (Pins 6/14)<br>UDS & PSA KWP-on-CAN | LS-CAN 125k (Pins 3/8) | Multiplexed K-Line (Non-Pin 7) | PSA2 (Pre-2000) | CAN-FD | DoIP | Multi-Frame ISO-TP Reliability | Approx. Cost |
| :--- | :--- | :--- | :--- | :--- | :--- | :---: | :---: | :--- | :---: |
| **Cheap ELM327 Clone (v2.1 / fake v1.5)** | $5 blue BT/Wi-Fi dongles | **BROKEN** (missing `ATFCSH`/`ATFCSM`, tiny buffer, bad timing) | No | No | No | No | No | **Fails** (`BUFFER FULL`, drops CF frames) | $5–$10 |
| **Good ELM327 v1.5 Clone (PIC18F25K80)** | Konnwei KW902, Viecar PIC18 | **Partial** (works for short frames; struggles on >128B telecoding/dumps) | Only w/ passive 3/8->6/14 cable | Pin 7 only (needs manual K-switch) | No | No | No | **Fair** (512B buffer limit, 38.4k baud bottleneck) | $12–$20 |
| **Genuine ELM327 v2.2 / v2.3** | Rare OEM boards | **Good** (`ATFCSH`/`ATV1` work reliably) | Only w/ passive 3/8->6/14 cable | Pin 7 only | No | No | No | **Good** (up to ~512B; still lacks `STPX`) | $40+ |
| **STN1110 / STN2120 / STN2255** | **Vgate vLinker MC+/FD+/FS**, **OBDLink EX/SX/MX+/CX** | **EXCELLENT** (`STPX` handles full 4095B ISO-TP, fast UART/BLE, clean FC) | Only w/ passive 3/8->6/14 cable + `STPBR 125000` | Pin 7 only (needs manual K-switch) | No | vLinker FD+ / OBDLink MX+ (limited) / STN2255 | No | **Excellent** (4KB+ buffers, hardware ISO-TP via `STPX`) | $30–$140 |
| **SAE J2534-1 PassThru** | Tactrix OpenPort 2.0, Mini-VCI | **Excellent** (native ISO 15765-2) | No (pins 6/14 only) | Pin 7 only | No | No | No | **Excellent** | $25–$180 |
| **SAE J2534-2 Pin-Switched** | **Scanmatik 2 Pro**, MongoosePro MFC2, Bosch MDI 2, Actia PassThru+ XS 2G | **Excellent** | **YES** (`ISO15765_PS` on 3/8) | **YES** (`ISO14230_PS` / `ISO9141_PS`) | Partial (only Actia PassThru+) | Yes (newer models) | Select (MDI 2 / VCX SE) | **Excellent** | $150–$600+ |
| **Linux SocketCAN** | CANable, Peak PCAN-USB, Kvaser, USB2CAN | **Excellent** (kernel `can-isotp` or Rust ISO-TP) | **YES** w/ passive 3/8->6/14 cable (set bitrate `125000`) | No (CAN only) | No | Yes (PCAN-FD, CANable 2.0) | No | **Excellent** (zero adapter firmware quirks) | $25–$250 |
| **Native Actia Evolution XS / Lexia-3** | Full-chip rev C (`921815C`) via `libusb` / USB Host | **NATIVE** (100% DiagBox parity) | **NATIVE** (internal relay mux + FT-CAN) | **NATIVE** (all 8+ K/L pins) | **NATIVE** (`P_PSA2.68K`) | No | No | **Native** (8012B blocks) | $70–$120 |
| **Passive DoIP ENET Cable** | OBD-to-RJ45 + USB-C Ethernet | No (DoIP only) | No | No | No | No | **NATIVE** (TCP/UDP 13400) | **Excellent** (100 Mbps) | $15–$25 |

---

### 3.2 Protocol Deep-Dive & Concrete ELM327 / STN Command Flows

#### A. HS-CAN (500 kbps, Pins 6 & 14): PSA KWP2000-on-CAN (2004 Arch)

PSA's 2004 Full CAN architecture runs **KWP2000 (`ISO 14230-3`)** over **ISO-TP (`ISO 15765-2`)** at 500 kbps. Unlike standard OBD-II (`0x7E0 -> 0x7E8`), PSA ECUs use **asymmetric 11-bit CAN IDs** in both `0x7xx` and `0x6xx` ranges:
- **BSI (2004)**: TX `0x752`, RX `0x652`
- **Engine ECU (e.g., EDC16/ME7.4.5)**: TX `0x6A8`, RX `0x688` (or `0x7E0`/`0x7E8` for EOBD)
- **ABS/ESP (MK60/Bosch 8.1)**: TX `0x6AD`, RX `0x68D`
- **Airbag**: TX `0x6AF`, RX `0x68F`
- **Climate (CLIM)**: TX `0x6A9`, RX `0x689`

Because `RX != TX + 8`, **ELM327's automatic ISO-TP Flow Control will send the Flow Control frame to the wrong CAN ID** unless explicitly overridden with `ATFCSH`, `ATFCSD`, and `ATFCSM 1`. Additionally, many 2004-arch ECUs expect **variable DLC (no 8-byte padding)** (`CP_CanFillerByteHandling=0`), enabled via `ATV1` on ELM327 v1.3+.

**Concrete ELM327 Command Flow — Talking to a PSA 2004 BSI (`0x752` / `0x652`)**:
```text
> ATZ                # Reset adapter
> ATE0               # Echo off
> ATL0               # Linefeeds off
> ATS0               # Spaces off (faster throughput)
> ATH1               # Headers ON (verify RX CAN ID)
> ATSP6              # ISO 15765-4 CAN (11-bit ID, 500 kbps)
> ATCAF1             # CAN Auto Formatting ON (ISO-TP framing)
> ATV1               # Variable DLC ON (matches PSA CP_CanFillerByteHandling=0)
> ATAT1              # Adaptive Timing Auto1
> ATST 32            # Timeout = 50 * 4ms = 200ms (covers PSA P2Max=100ms)
> ATSH 752           # Set TX CAN ID = 0x752 (BSI request)
> ATCRA 652          # Set RX CAN filter = 0x652 (BSI response)
> ATFCSH 752         # Set Flow Control TX CAN ID = 0x752 (CRITICAL!)
> ATFCSD 30 00 00    # Flow Control data: CTS (0x30), BS=0 (unlimited), STmin=0ms
> ATFCSM 1           # Flow Control Mode 1 (use custom FCSH + FCSD)

# 1. Start KWP2000 Diagnostic Session (0x81 = StartCommunication or 0x10 0xC0)
> 81
< 652 03 C1 D0 8F    # Positive response (KWP2000 StartCommunication OK)

# 2. Read ECU Identification (Service 0x21, Local ID 0x80) - Multi-frame ISO-TP!
> 21 80
< 652 10 1A 61 80 ... # First Frame (26 bytes); ELM automatically sends 752 30 00 00
< 652 21 ...          # Consecutive Frame 1
< 652 22 ...          # Consecutive Frame 2
< 652 23 ...          # Consecutive Frame 3

# 3. Keep session alive every 2.5-3.0s (matches CP_TesterPresentTime=3000000us)
> 3E
< 652 01 7E
```

#### B. HS-CAN (500 kbps, Pins 6 & 14): PSA UDS (2010+ Arch / EMP2)

On CAN 2010 / EMP2 vehicles (`BSI2010`, `BSM_2010`, `DAE_UDS`), ECUs speak standard **UDS (`ISO 14229-1`)** over ISO 15765-2 at 500 kbps. Many ECUs still use `0x7xx`/`0x6xx` addressing (e.g., `BSI2010`: TX `0x752` / RX `0x652`, `CMM` Engine: `0x7E0`/`0x7E8` or `0x6A8`/`0x688`), so custom Flow Control (`ATFCSH`/`ATFCSM 1`) is still mandatory.

**Concrete STN2120 / vLinker Command Flow — Reading VIN & DTCs from `BSI2010` via `STPX`**:
```text
> ATZ
> ATE0
> ATL0
> ATS0
> ATH0               # STPX handles ISO-TP reassembly cleanly
> STP 33             # Select ISO 15765-4 CAN 11-bit 500 kbps
> STCSEGR 1          # Enable ISO-TP multi-frame segmentation on RX
> STCSEGT 1          # Enable ISO-TP multi-frame segmentation on TX (up to 4095B!)
> ATSH 752           # TX ID = 0x752
> ATCRA 652          # RX ID = 0x652
> ATFCSH 752         # Flow Control TX ID = 0x752
> ATFCSD 30 00 00    # CTS, BS=0, STmin=0
> ATFCSM 1           # Use custom Flow Control

# 1. Enter Extended Diagnostic Session (UDS 0x10 0x03)
> STPX d:1003
< 5003003201F4       # Positive response (P2=50ms, P2*=5000ms)

# 2. Read VIN (UDS ReadDataByIdentifier 0x22 0xF190) - automatic multi-frame reassembly
> STPX d:22F190
< 62F190564633...    # Full 17-byte ASCII VIN returned as one clean hex string

# 3. Read All DTCs by Status Mask (UDS 0x19 0x02 0xFF)
> STPX d:1902FF
< 5902FF...          # Reassembled multi-frame DTC list (even >500 bytes!)

# 4. Write long telecoding zone (UDS 0x2E, e.g., 64 bytes — impossible on cheap ELM327!)
> STPX d:2E2100<64_bytes_of_config_data>
< 6E2100             # WriteDataByIdentifier positive response
```

**Why Cheap ELM327 Clones Fail on PSA**:
1. **Unimplemented `ATFCSH`/`ATFCSD`/`ATFCSM`**: Most $5 v2.1 clones return `?` or silently ignore `ATFCSM 1`. Every multi-frame query (`21 80`, `22 F1 90`, `19 02 FF`, live data blocks) stalls after the First Frame (`10 XX ...`) and times out with `NO DATA`.
2. **TX/RX Buffer Overflow**: Genuine ELM327 caps single-command TX at 8 bytes (in `ATCAF1`) unless segmented manually, and clones have 128–256 byte RX buffers that trigger `BUFFER FULL` on BSI telecoding zones or large DTC dumps. STN2120's `STPX` + `STCSEGT 1` / `STCSEGR 1` eliminates this entirely (up to 4095 bytes).
3. **Padding & Timing Bugs**: Clones ignore `ATV1` (breaking variable-DLC 2004 KWP ECUs) and hardcode 38400 bps UART, causing RX FIFO overruns when multiple consecutive frames arrive with `STmin = 0` (which PSA explicitly requests in `PCMToJ2534.ini`: `ISO15765_STMIN=0`).

#### C. LS-CAN / FT-CAN / Body CAN (125 kbps, Pins 3 & 8)

- **Physical Wiring**: PSA routes its secondary 125 kbps Comfort/Body/Info-Div diagnostic bus to **J1962 pins 3 (CAN-H) and 8 (CAN-L)**.
- **Transceiver Caveat**: True PSA Comfort/Body CAN (2004/2010) is **ISO 11898-3 Fault-Tolerant Low-Speed CAN (FT-CAN, TJA1054/TJA1055)**, which uses different dominant/recessive voltage levels than High-Speed CAN (ISO 11898-2, TJA1050/MCP2551). While a standard HS-CAN transceiver at 125 kbps often communicates successfully on a healthy bus via a passive 3/8->6/14 pin-remapping cable (using STN `STP 33` + `STPBR 125000`, or ELM327 User1 CAN `ATPP 2C SV 04`, `ATPP 2C ON`, `ATPP 2D SV 04`, `ATSP B`), **an FT-CAN transceiver (Actia XS or J2534-2 with FT-CAN)** is required for guaranteed electrical compliance and single-wire fault-tolerant operation.

#### D. Multiplexed K-Line & PSA2 (Pre-2005 Peugeots)

- **Pin Multiplexing**: On 106, 206, 306, 406, and 307 Phase 1, only the Engine ECU (and occasionally automatic gearbox) sits on **pin 7**. ABS, Airbag, BSI, Climate, and Instrument Cluster sit on **pins 1, 3, 8, 9, 11, 12, 13** (matching the 8 K-Line pins in `EURO5_MDF_Tool.xml`).
- **PSA2 Protocol**: Pre-2000 Peugeots use Actia's `PROT_PS` (**PSA2**), which uses a proprietary 5-baud initialization and byte-echo/acknowledge framing that **neither ELM327 nor STN2120 implements**.
- **Workarounds**:
  - **Best**: Native **Actia Evolution XS / Lexia-3** (handles all 8+ K-Line pins via internal relays and runs `P_PSA2.68K` / `P_5B.68K` / `P_FAST.68K` natively).
  - **Budget DIY (Linux/Windows/Android)**: FTDI FT232RL KKL USB cable (raw UART bit-banged 5-baud init + PSA2/KWP2000 in Rust) paired with a manual 16-pin K-Line switch box (or VAG-COM/FiatECUscan-style DIP switch).

#### E. VAN Bus & DoIP

- **VAN Bus (ISO 11519-3, 62.5 / 125 kbps)**: Never wired directly to the J1962 diagnostic port on PSA vehicles. All VAN ECUs (COM2000, radio, multifunction display, airbag, rain sensor) are diagnosed **through the BSI gateway** over K-Line (2001–2005) or HS-CAN. No VAN transceiver is needed in the adapter.
- **DoIP (ISO 13400, 2020+ Stellantis)**: Uses standard 100BASE-TX Ethernet on J1962 pins 3/11 (TX+/-), 12/13 (RX+/-), and pin 8 (Activation Line pulled high via 510 Ω resistor to +12V). A **$15 passive ENET cable** + standard OS TCP/UDP sockets (port 13400) works identically across **Linux, Windows, Android, and iOS**. *(Note: Stellantis Secure Gateway / SGW still requires authenticated unlock tokens for telecoding and DTC clearing.)*

---

## 4. Cross-Platform Native Architecture (Linux, Android, iOS, Windows)

### 4.1 OS Hardware Transport Matrix

| Transport | **Linux** | **Windows** | **Android** | **iOS / iPadOS** | Supported Adapters |
| :--- | :--- | :--- | :--- | :--- | :--- |
| **BLE (GATT)** | **Yes** (`btleplug` / BlueZ D-Bus) | **Yes** (`btleplug` / WinRT) | **Yes** (Android BLE API, needs `BLUETOOTH_SCAN`/`CONNECT`) | **YES (Primary!)** (CoreBluetooth, **NO MFi needed**) | Vgate vLinker MC+/FD+/BM+, OBDLink CX, Carista, BLE ELM327 |
| **Wi-Fi TCP** (`192.168.0.10:35000`) | **Yes** (standard TCP socket) | **Yes** (standard TCP socket) | **Yes** (bind to Wi-Fi `Network` to bypass cellular routing) | **YES** (standard TCP socket + Local Network permission) | Wi-Fi STN/ELM327, Wi-Fi DoIP/ENET routers |
| **Bluetooth Classic (SPP / RFCOMM)** | **Yes** (`/dev/rfcomm*` or BlueZ RFCOMM socket) | **Yes** (Virtual COM port / Winsock RFCOMM) | **Yes** (`BluetoothSocket` UUID `00001101-...`) | **NO** (Blocked by Apple MFi unless adapter has MFi chip like OBDLink MX+ & app registers EA protocol) | OBDLink LX/MX+, vLinker MC, classic BT ELM327 |
| **USB Serial** (FTDI / CH340 / CP210x / CDC-ACM) | **Yes** (`/dev/ttyUSB*`, `/dev/ttyACM*`) | **Yes** (`COM*` via Win32) | **Yes** (Android USB Host API + `usb-serial` userspace drivers) | **NO** (Blocked on Lightning/USB-C without MFi; no arbitrary CDC/FTDI API) | OBDLink EX/SX, vLinker FS, FTDI KKL cables |
| **USB Raw (`libusb`) — Actia Evolution XS** | **YES** (`libusb` / `rusb`, udev rule) | **YES** (WinUSB via Zadig + `rusb`) | **YES** (Android `UsbManager` FD passed to `rusb`/userspace USB!) | **NO** (iOS forbids raw USB bulk/interrupt transfers) | **Actia Evolution XS / Lexia-3** (native, no VM!) |
| **Linux SocketCAN** | **YES** (`socketcan` crate / `can-isotp` kernel module) | **No** (Linux-only) | Rooted/custom kernel only | **No** | CANable, Peak PCAN-USB, Kvaser, USB2CAN |
| **SAE J2534 PassThru DLL** | **No** (Windows DLLs only; Wine bridge possible) | **YES** (`libloading` / `j2534` crate) | **No** | **No** | Scanmatik 2 Pro, OpenPort 2.0, MongoosePro, MDI 2, Actia PassThru+ |
| **DoIP Ethernet (TCP/UDP 13400)** | **Yes** (native Ethernet) | **Yes** (native Ethernet) | **Yes** (USB-C Ethernet adapter) | **YES** (USB-C / Lightning Ethernet adapter) | $15 ENET cable, DoIP VCIs |

### 4.2 Recommended Adapter Strategy by User Tier

1. **Universal Consumer Tier (Works on iOS + Android + Linux + Windows)**:
   - **Vgate vLinker MC+ / FD+** (BLE + STN2255) or **OBDLink CX** (BLE + STN2255).
   - Zero MFi friction on iOS, full 4095-byte ISO-TP via `STPX`, handles all 2005–2024 HS-CAN Peugeots out of the box.
   - Add a **$10 passive PSA 3/8 -> 6/14 OBD breakout cable** if direct 125 kbps Body CAN access is needed.
2. **Enthusiast / Workshop Tier (Linux + Windows + Android)**:
   - **Native Actia Evolution XS / Lexia-3** driven directly via `rusb` (`libusb`) on Linux/Windows and Android USB Host API—**eliminating the Windows VM completely** while retaining 100% legacy K-Line, PSA2, and 125k FT-CAN coverage.
   - Or **SAE J2534-2** (Scanmatik 2 Pro / MongoosePro) on Windows, and **SocketCAN** on Linux.

### 4.3 Recommended Tech Stack

| Stack Option | Pros | Cons | Verdict |
| :--- | :--- | :--- | :--- |
| **Rust Core (`pp2000-core`) + Flutter UI (`flutter_rust_bridge`)** | True native compilation on **Linux, Windows, Android, iOS**; single UI codebase; 60/120fps charts for live sensor telemetry; mature mobile BLE (`flutter_blue_plus`) & Android USB Host plugins; zero-copy async Rust FFI. | Requires Dart + Rust toolchain. | **RECOMMENDED** |
| **Rust Core + Tauri v2 (Web UI)** | Single Rust + TypeScript/HTML codebase for desktop & mobile; fast to build rich diagnostic tables/dashboards. | Tauri v2 mobile BLE/USB plugin ecosystem is less mature than Flutter's; WebView memory overhead on mobile. | Strong alternative if web-first team |
| **Rust Core + UniFFI + Native UIs (SwiftUI / Compose / Slint)** | Peak platform-native look & feel. | Maintaining 3–4 separate UI codebases slows feature velocity dramatically. | Overkill for small team |

**Why Rust for the Core Engine?**
- Deterministic, zero-GC timing for ISO-TP (`STmin`, `P2`/`P2*`), K-Line 5-baud init, and Actia XS USB framing.
- Compiles natively to `x86_64`/`aarch64` Linux, Windows, Android (`jni`/NDK), and iOS (`xcframework`).
- Rich ecosystem: `tokio` (async runtime), `rusb` (Actia XS USB), `serialport` (COM/TTY), `btleplug` (desktop BLE), `socketcan` (Linux CAN), `j2534` (Windows PassThru), `rusqlite` (converted ECU/DTC/parameter databases).

### 4.4 Transport Abstraction Layer (HAL) Trait Design

A clean two-tier HAL separates **physical transports** from **diagnostic link protocols**, so upper layers (`Kwp2000Client`, `UdsClient`, ECU interpreter, UI) never care whether they are talking over BLE to a vLinker on iOS, SocketCAN on Linux, or an Actia Evolution XS over USB on Android:

```rust
use async_trait::async_trait;
use std::time::Duration;

/// Physical pin routing request on the J1962 16-pin DLC.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum PinRouting {
    CanHs6_14 { bitrate: u32 },           // Standard 500k (or 250k) HS-CAN
    CanLs3_8 { bitrate: u32 },            // PSA 125k Body/Comfort CAN
    KLine { k_pin: u8, l_pin: Option<u8> }, // Multiplexed K-Line (pins 1,3,7,8,9,11,12,13)
    DoIpEthernet,                         // ISO 13400 (pins 3,11,12,13,8)
}

/// Addressing & framing parameters for a diagnostic session.
#[derive(Debug, Clone)]
pub struct ChannelConfig {
    pub routing: PinRouting,
    pub tx_id: u32,                       // e.g. 0x752 (BSI) or 0x6A8 (Engine)
    pub rx_id: u32,                       // e.g. 0x652 (BSI) or 0x688 (Engine)
    pub variable_dlc: bool,               // true for PSA 2004 KWP-on-CAN (CP_CanFillerByteHandling=0)
    pub p2_timeout: Duration,             // e.g. 100ms
    pub p2_star_timeout: Duration,        // e.g. 6000ms (NRC 0x78 ResponsePending)
}

/// Capabilities advertised by the connected adapter so the UI can warn the user
/// (e.g., "Switch to PSA 3/8 adapter cable" or "Requires Actia XS / J2534-2 for K-Line pin 12").
#[derive(Debug, Clone)]
pub struct AdapterCapabilities {
    pub supports_can_hs: bool,
    pub supports_can_ls_pin_switch: bool, // True for Actia XS & J2534-2; false for ELM/STN
    pub supports_can_fd: bool,
    pub supports_kline_multiplex: bool,   // True for Actia XS & J2534-2
    pub supports_psa2: bool,              // True for Actia XS & bit-bang KKL
    pub supports_doip: bool,
    pub max_isotp_payload: usize,         // 4095 for STN/SocketCAN/J2534/XS; ~128-512 for ELM327
}

/// Layer 1: Raw byte stream for AT/ST command adapters (Serial, BLE GATT, BT SPP, Wi-Fi TCP).
#[async_trait]
pub trait ByteStream: Send + Sync {
    async fn write_all(&mut self, data: &[u8]) -> Result<(), TransportError>;
    async fn read_until(&mut self, delimiter: u8, timeout: Duration) -> Result<Vec<u8>, TransportError>;
}

/// Layer 2: Unified PDU-level Diagnostic Channel consumed by KWP2000 & UDS clients.
/// Implemented by:
///   - ElmStnChannel<B: ByteStream>  (STN2120/2255 STPX + ELM327 fallback over BLE/Wi-Fi/Serial)
///   - SocketCanIsoTpChannel         (Linux SocketCAN + software/kernel ISO-TP)
///   - J2534Channel                  (Windows J2534-1 & J2534-2 PassThru)
///   - ActiaXsChannel                (Native libusb / Android USB Host Actia Evolution XS)
///   - DoIpChannel                   (Cross-platform TCP/UDP port 13400)
#[async_trait]
pub trait DiagnosticChannel: Send + Sync {
    fn capabilities(&self) -> AdapterCapabilities;
    async fn configure(&mut self, cfg: &ChannelConfig) -> Result<(), TransportError>;
    /// Send a complete application-layer PDU (e.g., `[0x22, 0xF1, 0x90]`) and return
    /// the reassembled response PDU, transparently handling ISO-TP multi-frame & NRC 0x78.
    async fn transceive(&mut self, request: &[u8]) -> Result<Vec<u8>, TransportError>;
    async fn close(&mut self) -> Result<(), TransportError>;
}
```

### 4.5 Phased Implementation Roadmap

1. **Phase 1 — Universal HS-CAN Engine (All 4 OSes)**:
   - Implement `ElmStnChannel` (prioritizing STN2120/2255 `STPX` + full `ATFCSH`/`ATFCSM 1`/`ATV1` support) over **BLE**, **Wi-Fi TCP**, and **USB Serial**, plus `SocketCanIsoTpChannel` on Linux.
   - Implement `Kwp2000Client` (2004 Full CAN) and `UdsClient` (2010+ CAN / EMP2) on top of `DiagnosticChannel`.
   - **Result**: Immediate native Linux/Windows/Android/iOS coverage for ~90% of 2005–2024 Peugeot ECUs using affordable $30–$60 vLinker/OBDLink adapters.
2. **Phase 2 — Native Actia Evolution XS & J2534-2 (Linux, Windows, Android)**:
   - Implement `ActiaXsChannel` using `rusb` (Linux/Windows) and Android USB Host FD bridging, plus `J2534Channel` on Windows.
   - **Result**: Full pre-2005 multiplexed K-Line, PSA2, and automatic 125 kbps FT-CAN (pins 3 & 8) without a Windows VM.
3. **Phase 3 — Modern Stellantis (DoIP + CAN-FD)**:
   - Implement `DoIpChannel` (ISO 13400 over standard TCP/UDP) for 2020+ vehicles across all 4 OSes, plus CAN-FD support on STN2255 / SocketCAN / J2534.
