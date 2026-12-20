# DiagBox 9.91 VCI Drivers, Host Communication Stack & Firmware Analysis

> **Scope**: Hardware, USB/Bluetooth driver, host communication stack, protocol descriptors, and VCI firmware analysis extracted read-only from DiagBox 9.91 (`/tmp/diagbox-vm/part2.raw`) for cross-platform interoperability (Linux, Windows, Android, iOS).

---

## 1. Executive Summary

DiagBox 9.91 communicates with the vehicle through a **multi-generation layered stack** that supports three hardware/driver families simultaneously:
1. **ACTIA 1st-Gen USB VCI (`PSA XS` / `XS Evolution` / `PPi Evolution`)** — driven by either the legacy WDM kernel driver (`VCommUSB.sys`) or the modern **UMDF 1.9 + WinUSB** user-mode driver (`VCommUsb.dll`). Because the modern driver sits directly on top of **WinUSB**, the entire USB wire protocol is standard USB bulk I/O with **zero kernel-only tricks**, making native reimplementation via `libusb` (Linux/macOS/Windows), Android USB Host API (`UsbDeviceConnection`), or WinUSB straightforward.
2. **ACTIA Add-On Bluetooth Bridge (`XS_ADD_ON_BT`)** — an NXP LPC2468 ARM7 dongle that acts as a USB Host to the XS Evolution VCI and bridges it over Bluegiga iWRAP Bluetooth SPP to a virtual COM port (`VPassRS2.dll`, 115200 8N1).
3. **Standardized J2534-1 (v04.04) & ISO 22900-2 D-PDU API VCIs** — bridged into DiagBox via `PCManager.dll`, `PCMToJ2534.dll`, and `pt4xsev.dll` (supporting Bosch/GM MDI 2, ACTIA Core XS 5H502, PassThru+ XS 2G, DrewTech MongoosePro, and any compliant J2534 adapter).

---

## 2. USB Drivers & Hardware Identification

### 2.1 Driver Generations in the VM

| Driver | VM Path | Arch / Version | Architecture | Target OS |
|---|---|---|---|---|
| **Legacy WDM** | `/APPLIC/DRIVER/VCommUSB.sys`<br>`/APPLIC/DRIVER/ACTIAUSB.inf` | PE32 (x86), `4.0.0.0` (2006-12-21) | Kernel-mode WDM (`USBD.SYS`) | Win9x / Win2k / WinXP |
| **Modern UMDF** | `/Windows/System32/drivers/UMDF/VCommUsb.dll`<br>`/Windows/inf/oem2.inf` (`VCommUsb.inf`) | PE32+ (x64), `1.00.00` (2010/2015) | **UMDF 1.9 + WinUSB lower filter** (`WUDFRd.sys` → `WinUSB.sys`) | Windows Vista / 7 / 8 / 10 / 11 (x86 & x64) |

- **Device Setup Class**: `Class=WdmUSB`, `ClassGUID={189d690b-ae78-47d0-9a31-aa1b2afbda55}` (`"ACTIA USB Devices"`)
- **UMDF Driver CLSID**: `{A67E3996-7BE3-4997-B6A9-2C7BDA745561}`
- **UMDF Symbolic Link**: `\\.\vcommusb%u` (e.g., `\\.\vcommusb0`)
- **Legacy WDM Symbolic Link**: `\\.\VCommUSBDevice` (units tracked in `HKLM\SYSTEM\CurrentControlSet\Control\VCommUSBUnitsTable` / `VCommUSBUnitsTableX`)
- **2nd-Gen USB Driver (referenced in `GestComm.dll`)**: `\\.\VComUSB2%d`, registry `HKLM\SYSTEM\CurrentControlSet\Control\VComUSB2`

### 2.2 USB VID/PID Table

All ACTIA 1st-generation VCIs use **VID `0x103A`** (ACTIA Group / ACTIA Automotive):

| VID | PID | Internal Device Type ID (in `VCommUsb.dll`) | INF Description | Hardware |
|---|---|---|---|---|
| `0x103A` | `0xF000` | `5` (`0x05`) | `USB Com Board Driver` | **PSA XS** (1st-gen Lexia-3 / PP2000) |
| `0x103A` | `0xF001` | `6` (`0x06`) | `USB Mesure Board Driver` | **CMES USB** (Measurement board) |
| `0x103A` | `0xF002` | `7` (`0x07`) | `USB BBP Driver` | **BBP USB** |
| `0x103A` | `0xF007` | `8` (`0x08`) | `USB PassThru Driver` | **PassThru+ XS** |
| `0x103A` | `0xF008` | `9` (`0x09`) | `USB Com Board Evolution Driver` | **PPi Evolution / PSA XS Evolution** (9780.Z5 / 921815C) |
| `0x103A` | `0xFF08` | `9` (`0x09`) | `USB Com Board Evolution test Driver` | **PPi Evolution Test** (UMDF INF only) |
| `0x103A` | `0x0003` | — | *(Enumerated directly in `GestComm.dll`)* | **PassThru+ XS USB** (`\\?\usb#vid_103a&pid_0003`) |

> **Note on `/APPLIC/DRIVER/supp.reg`**: Only removes an old InstallShield uninstall key (`HKLM\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\{4407ED6E-4233-4FCF-8E6E-E755907F8B10}`).

### 2.3 IOCTL Interface (`VCommUsb.dll` & `VCommUSB.sys`)

Disassembly of `VCommUsb.dll` (`OnDeviceIoControl` at `0x180002DF0`) and `GestComm.dll` reveals the complete IOCTL contract:

| IOCTL Code | `CTL_CODE` Breakdown | Name | Input Buffer | Output Buffer |
|---|---|---|---|---|
| `0x0022200C` | `(0x22, 0x803, METHOD_BUFFERED, ANY)` | `IOCTL_SEND_COMMAND` | 12-byte header + payload (`<= 8012` bytes / `0x1F4C`):<br>`+0x00`: `uint8_t channel` (ECU/sys code)<br>`+0x01`: `uint8_t cmd_code`<br>`+0x02`: `uint8_t flags`<br>`+0x04`: `uint32_t timeout_ms`<br>`+0x08`: `uint32_t payload_len`<br>`+0x0C`: `uint8_t payload[payload_len]` | 8-byte status:<br>`+0x00`: `uint16_t general_status` (`0`=OK, `0x38`=alloc/err, `0x39`=len>8012, `0x3A`=buf too small, `0x96`=timeout, `0x97..0x9D`/`0x66`=comm err)<br>`+0x02`: `uint16_t firm_status` (`RL_StatusFirm`, byte `+0x0E` of VCI response)<br>`+0x04`: `uint32_t resp_len` |
| `0x00222010` | `(0x22, 0x804, METHOD_BUFFERED, ANY)` | `IOCTL_GET_RESULT` | `uint32_t max_len` | Copies `min(max_len, resp_len)` bytes from driver's cached response buffer and frees it |
| `0x00222014` | `(0x22, 0x805, METHOD_BUFFERED, ANY)` | `IOCTL_GET_VERSION` | None | ASCII version string (`"VCommUSB UMDF 64 bits Driver V1.00.00\0"`) |
| `0x00222402`<br>`0x00222406`<br>`0x0022240E` | `(0x22, 0x900/901/903, METHOD_OUT_DIRECT, ANY)` | `VComUSB2` IOCTLs | Used by `CUSB2CommDriver` in `GestComm.dll` | Used by 2nd-gen `VComUSB2` driver |

### 2.4 ACTIA USB Wire Protocol (Decoded from `VCommUsb.dll`)

`VCommUsb.dll` (`0x180003C58` → `0x180003A74` → `0x180003260`) wraps every host command into a **20-byte (`0x14`) ACTIA Application Header** plus payload (max total `8032 = 0x1F60` bytes):

```text
Offset  Size  Field
------  ----  ------------------------------------------------------
0x00    1     channel / ECU_Code (0x00 = VCI system commands in SUPER.PC)
0x01    1     cmd_code (e.g., 0xFF = version, 0x01 = echo, 0x04 = load .68K)
0x02    2     payload_len (uint16 LE, 0..8012)
0x04    1     flags / subcommand
0x05    15    zeroed on TX; on RX, byte 0x0E = firmware status (RL_StatusFirm)
0x14    N     payload[payload_len]
```

**USB Transaction State Machine (`0x180003A74`)**:
Every `IOCTL_SEND_COMMAND` executes a 3-phase synchronous exchange over WinUSB pipes using 1-byte framing opcodes (`[opcode, dev_type, ...]`):
1. **Phase 1 — Send Command (`opcode = 0x40`, `'@'`)**: Fragments the `20 + payload_len` buffer into **251-byte (`0xFB`) chunks** (for `dev_type` `0..2` and `5..9`, i.e., all ACTIA USB VCIs) and transmits them to the VCI.
2. **Phase 2 — Poll Status (`opcode = 0x41`, `'A'`)**: Polls the VCI until it replies with **`opcode = 0x42` (`'B'`)** and **status byte `[3] == 0x00`** (response ready), or until `timeout_ms` expires (returning error `0x96`).
3. **Phase 3 — Fetch Response (`opcode = 0x43`, `'C'`)**: Requests and reassembles the multi-packet response into the driver's response buffer (`resp_len` bytes, with `firm_status = resp[0x0E]`), which the host retrieves via `IOCTL_GET_RESULT`.

---

## 3. Host Communication Stack (`/AWRoot/drv`)

### 3.1 Layered Architecture

```mermaid
flowchart TD
    APP["DiagBox / Lexia / PP2000 / Cal*.dll (600+ ECU modules)"]

    APP --> VCIA["VCIAccess.dll (Native ACTIA API)<br/>15 exports: _openSession, _bindProtocol, _writeAndRead..."]
    APP --> PT4X["pt4xsev.dll (Drop-in J2534 Shim)<br/>Same 15 exports + _getJ2534List / _setJ2534Device"]
    APP --> PCM["PCManager.dll / PCMToJ2534.dll<br/>(27-29 PCM_* exports, ISO 22900-2 D-PDU model)"]

    VCIA --> GC["GestComm.dll (64 exports)<br/>Core ACTIA VCI Router & Session Manager"]
    VCIA --> GP["GestProt.dll (31 exports)<br/>Parses .68K / .pro / C_*.68K -> ComParams"]

    PCM --> PDUXML["PDUXMLnt.dll (19 exports) + expatnt.dll<br/>Parses EURO5_MDF_Tool.xml & EURO5_CDF_Tool.xml"]
    PCM -->|"Component=GestComm"| GC
    PCM -->|"Component=DPDU_API"| DPDU["External D-PDU API DLL<br/>(Core XS 5H502 / Bosch MDI 2 / ETAS)"]
    PCM -->|"Component=PassThru"| J2534["SAE J2534-1 v04.04 DLL<br/>(PTXS2G32.dll / MDI 2 / MongoosePro)"]
    PT4X --> J2534

    GC -->|"USBComm (1st Gen)"| VCOMM["VCommUsb.dll (UMDF+WinUSB) / VCommUSB.sys"]
    GC -->|"AddOnBTComm (BT SPP)"| VPASS["VPassRS2.dll (6 exports)<br/>COM port 115200 8N1"]
    GC -->|"USB2 / PassThru+"| VUSB2["VComUSB2 / PThrXS32.dll"]

    MAJ["MajDevice.dll / LpcFlash.dll / BTPair.dll"] -.->|"Flashing & BT Pairing"| VCOMM
    MAJ -.-> VPASS

    VCOMM --> HW["ACTIA PSA XS Evolution VCI<br/>(Fujitsu MCU + PIC16F Relay/ADC)"]
    VPASS --> BT["Add-On BT Bridge (NXP LPC2468 + iWRAP)<br/>-> USB Host -> XS Evolution VCI"]
```

### 3.2 Key DLLs & Exported Symbols

#### `GestComm.dll` (274 KB — 64 exports)
Core ACTIA VCI communication manager. Uses `Gestcomm.ini`, shared memory (`SharedMemDiagBox`, `ACTIA_CommSessions_FileMapping`), and polymorphic driver classes (`CUSBCommDriver`, `CUSB2CommDriver`, `CUSBGenDriver`, `CRS232CommDriver`, `CPassRSCommDriver`, `CPThrCommDriver`, `CBTCommDriver`, `CASCommDriver`, `CRFCommDriver`, `CISACommDriver`, `CSpyAndSimCommDriver`).
- **Driver/Device Lifecycle**: `_LoadCommDrivers`, `_LoadCommDrivers_Exp`, `_EnumCommDrivers`, `_EnumCommDriversExp`, `_GetDevices`, `_SetCurrentVCI`, `_GetStateCurrentVCI`, `_InitDevice`, `_InitialiseDevice`, `_ResetDevice`, `_IsDeviceResetted`, `_LockDevice`, `_UnlockDevice`, `_CleanupXS`
- **Board Control (Legacy & MVCI variants)**: `_InitialiseCommBoard[MVCI|_Exp|_ExpMVCI]`, `_ResetCommBoard[MVCI|_Exp|_ExpMVCI]`, `_BoardGetInfo[MVCI]`, `_SetBoardInfo[MVCI]`, `_SetDeviceInfo`, `_MesureTension[MVCI]`, `_SetPlusVBat[MVCI]`, `_Test_Communication[MVCI]`, `_Clean[MVCI]`
- **Sessions & Protocol Loading**: `_OpenCommSession[MVCI]`, `_CloseCommSession[MVCI]`, `_GetCommSessions`, `_ChargeProtocolFile[MVCI]`, `_ChargeOneProtocolFile[MVCI]`, `_RouteECU[MVCI]`, `_RemoveECU[MVCI]`, `_CreateRouter[_Exp]`
- **Command Execution & Async Results**: `_SendCommand[MVCI]`, `_SendCmdBlock`, `_SendECUDataBlock`, `_GetCmdID`, `_DeleteCmdID`, `_GetCmdBlockStatus`, `_GetCmdBlockResult`, `_GetResult[MVCI]`, `_GetProgress[MVCI]`, `_GetLastStatus`, `_SetCallBack`

#### `GestProt.dll` (90 KB — 31 exports)
Parses ACTIA `.68K` / `.pro` protocol descriptors and `C_*.68K` / `C_*.pro` config descriptors, translating them to ISO 22900-2 `CP_*` ComParams (`CP_Baudrate`, `CP_CanPhysReqId`, `CP_CanRespUSDTId`, `CP_CanFillerByteHandling`, `CP_TesterPresent*`, `CP_K_L_LineInit`, `CP_HeaderFormatKW`, `CAN_IS`, `CAN_DIAG`).
- **Handle Management (Multi-Com `_MCOM`)**: `_GestProtGetNewHandle_MCOM`, `_GestProtDeleteHandle_MCOM`, `_GestProtGetLastStatus`
- **Descriptor Loading**: `_GestProtLoadProt[_MCOM]`, `_GestProtLoadConf[_MCOM]`
- **Query & Framing**: `_GestProtGetInfosProt[Exp][_MCOM]`, `_GestProtGetInfosConf[_MCOM]`, `_GestProtGetBaudRate[_MCOM]`, `_GestProtGetLines_MCOM`, `GestProtGetLines`, `_GestProtGetParamValue[_MCOM]`, `GestProtGetComParamValue`, `GestProtGetPaddingOverLoadValue`, `GetTesterPresentValue`, `_GestProtActivatePadding[_MCOM]`, `_GestProtGetDegModeProtCode`, `_GestProtGetEntireReq[_MCOM]`, `_GestProtGetFollowMsg[_MCOM]`, `_GestProtPrepareResp[_MCOM]`

#### `PCManager.dll` (139 KB — 27 exports) & `PCMToJ2534.dll` (307 KB — 29 exports)
Uniform D-PDU-style `PCM_*` abstraction layer. `PCManager.dll` wraps native ISO 22900-2 D-PDU API DLLs (`PCManager.ini`). `PCMToJ2534.dll` bridges `PCM_*` to `PassThru` (J2534-1), `GestComm`, or `DPDU_API` (`PCMToJ2534.ini`), including software TesterPresent threading (`CCanalCoPs_PThrACTIA::ThreadTP`) and ISO-TP parameter overrides (`ISO15765_STMIN`, `ISO15765_BS`, `N_BR_MIN`, `N_CS_MIN` for Bosch MDI 2 and MongoosePro MFC2).
- **Shared 25 exports**: `PCM_Prepare`, `PCM_Unprepare`, `PCM_GetVersion`, `PCM_GetStatus`, `PCM_GetAvailableModules`, `PCM_SetMVCIExp`, `PCM_ConnectModule`, `PCM_DisconnectModule`, `PCM_GetCables`, `PCM_FreeCablesList`, `PCM_GetCableID`, `PCM_GetPins`, `PCM_FreePinsList`, `PCM_ReadVoltage`, `PCM_OpenLogicalLink`, `PCM_CloseLogicalLink`, `PCM_ConnectLogicalLink`, `PCM_DisconnectLogicalLink`, `PCM_GetComParam`, `PCM_SetComParam`, `PCM_StartComPrimitive`, `PCM_CancelComPrimitive`, `PCM_GetEventItem`, `PCM_DestroyItem`, `PCM_RegisterEventCallback`
- **`PCManager.dll` extras**: `PCM_StartAsyncComPrimitive`, `PCM_UseRegisterCallBack`
- **`PCMToJ2534.dll` extras**: `PCM_GetStateVCI`, `PCM_Ioctl`, `PCM_ScanAllProtocols`, `PCM_SetMVCI`

#### `PDUXMLnt.dll` (78 KB — 19 exports)
XML parser (wrapping `expatnt.dll` per `PDUXML.ini`) for ISO 22900-2 MDF and CDF files:
- `LoadPDUXML`, `UnloadPDUXML`, `LoadPDUXMLBuffer`, `UnloadPDUXMLBuffer`
- `GetModules`, `FreeModulesList`, `GetBusTypeList`, `FreeBusList`, `GetProtocolList`, `FreeProtocolList`, `GetPinList`, `FreePinList`, `GetCableList`, `FreeCableList`, `GetParamList`, `FreeParamList`, `GetIoctlList`, `FreeIoctlList`, `GetCLLComParams`

#### `VCIAccess.dll` (74 KB — 15 exports) & `pt4xsev.dll` (44 KB — 18 exports)
High-level diagnostic session API (also exercised by diagnostic test CLI tools `vci1400.exe` and `vci1417.exe`).
- **Common 14 exports**: `_openSession`, `_closeSession`, `_bindProtocol`, `_changeComLine`, `_changeComParam`, `_performInit`, `_writeAndRead`, `_writeAndReadMultipleFrames`, `_performTransferData`, `_getAnalogicData`, `_getFirmwareVersion`, `_getOperationStatus`, `_getOperationResult`, `_getVersion`
- **`VCIAccess.dll`**: adds `_broadcast`; dynamically calls `GestComm.dll` and implements Toyota 1KR block flashing (`CCmde_PerformTransferData_1KR`).
- **`pt4xsev.dll` ("PassThru for XS Evolution")**: adds `_getAvailableMdiCount`, `_getJ2534List`, `_setJ2534Device`, `_setLogLevel`. Enumerates `HKLM\Software\PassThruSupport.04.04` and translates `VCIAccess` protocol descriptors directly to J2534 `ISO15765` / `KWP2000` (`initISO15765`, `initKWP200_PSA`) and MDI pin-voltage API (`VtxRtGetDlcPinVoltages`).

#### Supporting Utilities
- **`VPassRS2.dll`** (6 exports: `RS_Init`, `RS_Close`, `RS_Connected`, `RS_DeviceIoControl`, `RS_SetDTR`, `RS_SetRTS`): Serial/BT-SPP transport for `AddOnBTComm` (`VPassRS2.ini`: `retry_max=5`, `retry_time=2000`).
- **`MajDevice.dll`** (15 exports: `Construct`, `Destruct`, `GetDevices`, `OpenDevice[Exp]`, `CloseDevice`, `GetDeviceInfos`, `GetBTInfos`, `GetFwVersion`, `SendCmd`, `SetOption`, `DownloadDevice[Exp]`, `StartFwFlash[Exp]`): VCI firmware flashing manager.
- **`LpcFlash.dll`** (1 export: `LpcDoUpdate`): NXP LPC2378/LPC2468 UART ISP flasher (`LpcFlash.ini`: `BAUDRATE=115200`, `OSCILLATOR=14746` kHz).
- **`BTPair.dll`** (20 exports: `InitModule`, `CloseModule`, `StartSearch`, `StopSearch`, `GetDevicesListBT`, `PairVCIBT`, `AuthenticateDevice`, `RemoveDevice[BT|AllBT]`, `SetVCIAliasBT`, `GetVersionPairedVCI`, `StartBuzzer`, `StopBuzzer`, etc.): Windows Bluetooth (`irprops.cpl`) pairing utility for the Add-On BT bridge.
- **`UlpConv.dll`** (85 exports): ECU flash image converter (ULP, ULC, VBF, Intel HEX, Motorola S-record, Continental/Delphi/Fiat/Bollore formats).

---

## 4. Configuration Files, VCI System Commands & Protocol Descriptors

### 4.1 INI Configuration Summary

- **`/AWRoot/drv/Gestcomm.ini`**:
  - Active driver: `NB_Drivers=1`, `1=USBComm`, `2=AddOnBTComm`, `SharedVciMemName=SharedMemDiagBox`
  - `[USBComm]`: `DriverType=KLCAN`, `LinkType=USB`, `ToolName=XS`, `FilePath=\AWRoot\dtrd\comm\data\`, `SysCmdFile=super.pc`, `USBReconnectionTimeout=150`, `MaxBlockSize=8012`, `PingTime=1000`
  - `[AddOnBTComm]`: `LinkType=BT_2`, `DLLName=VPassRS2.dll`, `PortSpeed=115200`, `8N1`, `PortCOMNum=7`, `RSReconnectionTimeout=5000`
- **`/AWRoot/drv/PCMToJ2534.ini`**:
  - Selects backend via `Component=PassThru` (options: `DPDU_API`, `GestComm`, `PassThru`)
  - Default PassThru target: `RegistryKey=I+ME ACTIA - PassThru+ XS 2G`, `DLLName=\AWRoot\drv\PTXS2G32.dll`, `MDFName=\AWRoot\drv\EURO5_MDF_Tool.xml`, `CDFName=\AWRoot\drv\EURO5_CDF_Tool.xml`
  - Device-specific ISO-TP timing overrides for `Bosch - MDI 2` and `Drew Technologies Inc. - MongoosePro MFC2[-BT]` (`ISO15765_STMIN=0`, `ISO15765_BS=0`, `N_BR_MIN=5`, `N_CS_MIN=0`).

### 4.2 VCI Firmware System Command Table (`/AWRoot/dtrd/comm/data/SUPER.PC`)

All system commands use **Channel `0x00`**. Key commands extracted from `SUPER.PC`:

| Mode | Cmd | Timeout (ms) | Function (from `SUPER.PC`) |
|---|---|---|---|
| **BOOT** | `0x00` | 20 | RAM self-test / EEPROM unlock |
| **BOOT / APPLI** | `0x01` | 4000 | Echo (link ping) |
| **BOOT / DL** | `0x02` | 6000 / 600 | Download `*.HEX` / `*.COM` |
| **BOOT / APPLI** | `0x03` | 40 / 100 | Jump to RAM / Application `n` |
| **APPLI** | `0x04` | 100 | **Load ASCII Protocol Descriptor (`P_*.68K`)** |
| **APPLI** | `0x05` | 100 | **Load ASCII Config Descriptor (`C_*.68K`)** |
| **APPLI** | `0x06` | 100 | Load Flashcode Protocol Descriptor |
| **APPLI / DL** | `0x07` | 150 / 40 | Return to Bootloader (Reset) |
| **BOOT / APPLI** | `0x08` / `0x09` | 100 | Write / Read EEPROM (also `0x88`/`0x99` EEPROM 2) |
| **BOOT / APPLI** | `0x0A` / `0x0B` | 40 | Digital I/O / Voltmeter |
| **APPLI** | `0x0E`–`0x10` | 100 | Bosch protocol descriptors (`*.BLC`, `*.TPS`, `*.CMM`) |
| **APPLI** | `0x11` | 100 | Set communication speed |
| **APPLI** | `0x16` | 100 | **Load Binary Protocol Descriptor (`P_*.pro`)** |
| **DOWNLOAD** | `0x30` / `0x70` | 500 / 10000 | Download `*.COM` XS / Boot2 `*.COM` XS |
| **PIC** | `0x58` | 300 | **PIC Read Banner** |
| **PIC** | `0x59` | 300 | **PIC Voltmeter** (battery / pin voltage) |
| **PIC** | `0x60` | 300 | **PIC Relay** (OBD-II pin multiplexer switching) |
| **PIC** | `0x61` / `0x62` | 300 | PIC Erase / Flash device |
| **APPLI** | `0x77` | 300 | Special Reset |
| **APPLI** | `0xAB` / `0xBB` | 100 | Gateway command / ATAL command |
| **BOOT / APPLI** | `0xFA`–`0xFF` | 100–4000 | Version queries (`0xFC`=Boot, `0xFD`=Reset cause, `0xFE`=Comm status, `0xFF`=Running Appli version) |

> **`CANTOY.pc`** defines channel `0xFF` commands for Toyota/CAN: `0x01` `<GENERIQUE_HN>` (300 ms), `0x05` `<GENERIC_NO_REP>` (30 ms), `0x03` `<TELECHARGEMENT>` (3000 ms), `0x06` `<STATUS>` (50 ms), `0xFF` `<MODE_CMD_GEN>` (150 ms).

### 4.3 Protocol & Config Descriptor Formats (`.68K` vs `.pro`)

1. **Config Descriptors (`C_Conf.68K`, `C_CANTOY.68K`, `C_CANTOY.pro` — 28 bytes ASCII)**:
   - Example CAN: `FF0102C02+3KLC2NXX0000000000` (Channel `FF`, rev `01`, mode `02`, `C02`=CAN 500k/250k, `+3`, `KLC2`)
   - Example K-Line: `DD0104K--+1KL--NXX0000000000` (Channel `DD`, rev `01`, mode `04`, `K--`=K-Line, `+1`, `KL--`)
2. **Legacy K-Line/PSA2 Protocol Descriptors (`P_*.68K` — N × 45-byte fixed-width ASCII records)**:
   - **Not 68000 machine code!** These are ASCII timing and init-sequence tables downloaded via `SUPER.PC` cmd `0x04`:
     - `P_5B.68K` (40 recs), `p_5BO2.68K` (36 recs), `P_5BTO.68K` (34 recs), `P_5BX250.68K` (29 recs): ISO 9141-2 / KWP2000 5-baud init (`181N    5` → `181N10400` / `19200` for Ducato X250), with `W1..W5` and `P1..P4` timing records (`M`=ms, `S`=sec, `m`=min, `M`=max).
     - `P_FAST.68K` (35 recs), `P_FASTO2.68K` (31 recs), `p_FASTTO.68K` (31 recs), `P_FASTX250.68K` (33 recs): KWP2000 Fast Init (25 ms low / 25 ms high wakeup pulse, `0x81` header, 10400 baud).
     - `P_PSA2.68K` (18 recs): Legacy PSA2 protocol (5-baud init → **9600 baud** 8N1).
3. **Binary CAN/UDS Protocol Descriptors (`P_*.pro` — compact binary TLV)**:
   - Downloaded via `SUPER.PC` cmd `0x16`. Files: `P_CAN.pro` (78 B), `P_CANTOY.pro` (158 B), `P_CanUds.pro` (106 B), `P_KWPOnCAN.pro` (100 B), `P_KwpOnCanMMC.pro` (74 B), `P_UDSCQCA.pro` (144 B), `P_UDSMCV.pro` (50 B).
   - **Decoded Record Tags**:
     - `0x54` (`'T'`, 4 bytes: `'T'`, `id`, `uint16_le val`): Protocol timers (ms), e.g., `T[0]=250`, `T[1]=10..25`, `T[5]=400..1000`, `T[10]=5000`.
     - `0x66` (`'f'`, 4 bytes: `'f'`, `id`, `uint16_le val`): Feature flags (padding, flow control, extended addressing).
     - `0x50` (`'P'`, 4 bytes: `'P'`, `id`, `uint16_le can_id`): 11-bit CAN arbitration IDs (e.g., `P_CAN.pro`: `0x6A7`/`0x687`; `P_CanUds.pro`: `0x6C8`/`0x628`; `P_KWPOnCAN.pro`: `0x7B0`).
     - `0x51` (`'Q'`, 6 bytes: `'Q'`, `id`, `uint32_le can_id`): 29-bit extended CAN IDs (e.g., `P_UDSMCV.pro`: `0x18DA06A0` / `0x18DA0680`).
     - `0x43 0x55` (`"CU"`) / `0x43 0x54` (`"CT"`) + `0x56` (`'V'`) + `0x52` (`'R'`): CAN channel/mask/filter descriptors.

### 4.4 ISO 22900-2 XMLs (`EURO5_CDF_Tool.xml` & `EURO5_MDF_Tool.xml`)

- **`EURO5_CDF_Tool.xml`**: Defines 1:1 16-pin OBD-II DLC (`ISO_15031_3`, cable `EURO5_OBD16_190CM`, `CABLE_ID=502016190`, identified by 3300 Ω resistor to ground on module pin 1).
- **`EURO5_MDF_Tool.xml`** (177 KB): Defines 4 module types (`GM_MDI`, `EURO5_VCI2..4`), 6 bus types, **17 ACTIA protocols**, 9 pin types, 4 IOCTLs (`PDU_IOCTL_READ_VBATT`, `GET_CABLE_ID`, `GET_CARD_ID`, `GET_CARD_VERSION`), and 23 ComParams:
  - **K-Line Protocols**: `ACTIA_PROT_PS` (PSA2), `ACTIA_PROT_K1/K2/K3` (KWP2000 PSA Types 1–3 / OBD-K), `K4` (Toyota), `K5` (Fiat), `K6` (Generic).
  - **CAN / ISO 15765-2 Protocols** (all at **81.25% sample point**): `ACTIA_PROT_C1` (PSA 250k), `C2` (PSA 500k), `C5` (Mitsubishi 500k), `C6` (Fiat 500k), `C7` (Fiat 50k), `C8` (J1939 250k), `CB`/`CC` (ISO 15765-4 OBD 250k), `R1`/`R2` (Renault 250k/500k).
  - **OBD Pin Multiplexing Matrix (Module Pins)**:
    - **Dual-Wire CAN**: 2 switchable pairs (`pin7/10` and `pin8/16`, mapping to High-Speed CAN OBD 6/14 and PSA Low-Speed/Comfort CAN OBD 3/8).
    - **K-Line / L-Line**: 8 multiplexed K-Line pins (`6, 8, 9, 12, 13, 14, 15, 16`) with optional L-Line (`pin17`) on VCI1.

---

## 5. VCI Firmware Architecture (`/AWRoot/dtrd/firmware`)

| File | Size | Target MCU / Arch | Version / Metadata | Role |
|---|---|---|---|---|
| `appli.com` | 200,358 B | **Fujitsu** (`APPLI_XS_Fuji_`, F2MC-16LX / FR family) + companion **Microchip PIC16F** | `P106138A`, **`V4.4.0`**, `@ACTIA`, `17.09.20` | Main XS Evolution VCI application firmware. Handles USB framing, `.68K`/`.pro` protocol execution, CAN/K-Line/VAN transceivers; delegates relay multiplexing & voltmeter ADC to the PIC (`SUPER.PC` `0x58`–`0x62`). |
| `fw_Add_ON_BT-lpc2468-FLASH.bin` | 102,728 B | **NXP LPC2468** (ARM7TDMI-S, standard ARM vector table `0xE59FF018` / VIC `0xE51FF120`) | `XS_ADD_ON_BT__`, **`V1.2.5`** (`.ver`: `crc=2218`) | Firmware for the ACTIA Add-On Bluetooth dongle. Runs a USB Host stack (`vvci-driver`) talking to the XS Evolution VCI and bridges it over a **Bluegiga iWRAP** Bluetooth SPP module (`SET BT BDADDR/AUTH/NAME/PAIR`) to the host COM port. |
| `MCB2300-lpc2378-FLASH.rst` | 92 B | **NXP LPC2378/2468** (ARM7TDMI-S) | — | 92-byte ARM stub that feeds the LPC Watchdog (`0xAA`/`0x55`) to trigger a clean hardware reset after `LpcFlash.dll` completes 115200-baud UART ISP flashing (`14.746 MHz` oscillator). |

---

## 6. Takeaways for Native Cross-Platform Reimplementation

1. **Direct Native ACTIA XS Evolution Support (Linux, Windows, Android)**:
   - Because `VCommUsb.dll` is a thin UMDF+WinUSB wrapper, **no custom kernel driver is required**:
     - **Linux**: `libusb-1.0` (with udev rule for `VID 0x103A`, `PID 0xF000/0xF007/0xF008`).
     - **Windows**: Bind standard `WinUSB.sys` (via Zadig/INF) and talk via `libusb` or `WinUsb_WritePipe`/`WinUsb_ReadPipe`, OR open `\\.\vcommusb0` directly via `DeviceIoControl` (`0x22200C`/`0x222010`) if ACTIA's UMDF driver is already installed.
     - **Android**: Standard `UsbManager` / `UsbDeviceConnection.bulkTransfer()` over USB OTG.
   - Implement the 3-phase framing (`0x40` send in 251-byte chunks → `0x41`/`0x42` poll → `0x43` receive) + 20-byte ACTIA header + `SUPER.PC` commands (`0xFF` version, `0x04`/`0x05`/`0x16` load descriptors, `0x59` voltmeter, `0x60` relay mux).
2. **iOS & Wireless Cross-Platform Support**:
   - iOS does not expose raw USB Host bulk transfers to third-party apps. For iOS (and wireless Linux/Windows/Android), target **BLE/Wi-Fi OBD-II adapters** (e.g., STN2120/OBDLink MX+/CX, ENET/DoIP, or ESP32-based open-source CAN/K-Line bridge) implementing **ISO 15765-2 (UDS/KWP-on-CAN)**, **ISO 14230 (KWP2000 5-baud & Fast Init)**, and **PSA2 (9600 baud)** directly in your host/bridge protocol engine.
3. **Standard J2534-1 & SocketCAN Backend**:
   - Follow `pt4xsev.dll` and `PCMToJ2534.dll`'s exact abstraction: expose a unified **Transport Trait** (`open_session`, `set_pins`, `configure_protocol`, `init_ecu`, `transceive`, `read_vbatt`) with pluggable backends:
     - **ACTIA XS Evolution USB** (native `libusb`/WinUSB wire protocol)
     - **Linux SocketCAN (`can0`) + ISO-TP (`can-isotp`)** for CAN/UDS/KWP-on-CAN
     - **Windows SAE J2534-1 v04.04** (enumerated from `HKLM\Software\PassThruSupport.04.04`)
     - **Serial / Bluetooth SPP / BLE / Wi-Fi** (ELM327/STN2120 or ACTIA Add-On BT)
   - Remember two critical PSA-specific details from `EURO5_MDF_Tool.xml` and `PCMToJ2534.ini`:
     - **CAN Sample Point**: PSA CAN buses use **81.25%** sample point at 250 kbps and 500 kbps.
     - **Multiplexed Pins**: Older PSA vehicles require switching between OBD pins **6/14** (HS-CAN), **3/8** (LS/Comfort CAN), and multiple **K-Line pins** (pins 1, 3, 7, 8, 11, 12, 13, 15). Standard single-pin J2534/ELM adapters cannot reach non-7 K-Line or 3/8 CAN ECUs without a pin-switching adapter or ACTIA XS Evolution hardware.
