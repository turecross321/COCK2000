# Reverse Engineering Report: Peugeot Planet 2000 (PP2000) & Lexia Legacy Diagnostic Applications

> **Target Image:** DiagBox 9.91 VM NTFS partition (`/tmp/diagbox-vm/part2.raw`, read-only inspection)  
> **Scope:** `/APP/OUTILREP` (PP2000 800.25), `/APP/LEXIA` (Lexia 700.24), `/APP/COMMON`, `/APP/ddc`, `/APP/gdc`, `/APP/IDAPI`, `/APP/firebird`, `/APPLIC/COMMON`, `/APPLIC/DRIVER`, `/APPLIC/LEXIA`, and `/AWRoot/drv` VCI bridge.

---

## 1. Executive Summary

Inside DiagBox 9.91, **Peugeot Planet 2000 (PP2000 v800.25)** and **Citroën Lexia (v700.24)** are preserved intact as standalone 32-bit Windows GUI applications (`WINCAD.EXE` and `winlex.exe`) compiled with **Borland C++ 5.x / Object Windows Library (OWL 5.2)**. DiagBox invokes them automatically when a technician selects a pre-CAN or early-CAN PSA vehicle (e.g., Peugeot 106, 205, 206, 306, 307 VAN, 405, 406, 605, 607, 806, 807, Partner, Boxer; Citroën AX, Saxo, ZX, Xantia, Xsara, Berlingo, C5 I, etc.).

Despite having separate brand front-ends, **PP2000 and Lexia share the exact same underlying diagnostic, database, and VCI communication engine**:
1. **SGML Diagnostic Decision Trees** (`menu/`, `more/`, `MDTEP/`, `Doc/` in PP2000; `SGML/` in Lexia) drive the UI, vehicle selection, fault trees, and ECU function dispatch.
2. **Binary Thesaurus Dictionaries** (`Dico/*.DBZ` and `Dicortep/<LANG>/LIGNE*.COD`) resolve numeric `<phrase code="...">` IDs into 26+ localized languages.
3. **Firebird 1.5/2.x Relational Databases (ODS 10.1)** (`GPC_PP2000.FDB` / `GPC.FDB`, `DSD.FDB`, `GPC_QUICKDEF_PP2000.FDB` / `QUICKDEF.FDB`, `PP2000V1.FDB` / `LexiaV2.FDB`, `BASEMOTR.FDB`) store vehicle-to-ECU mappings, OBD-II K-Line pin multiplexing, protocol descriptors, DTC/parameter decoding rules, and ODX-like service definitions.
4. **729+ ECU-Specific Driver DLLs** (`EXE/COM/CAL*.dll` in PP2000; `EXE/cal/CAL*.dll` in Lexia) implement legacy per-ECU diagnostic routines (`INITDIAG`, `LECTDEF`, `EFFDEF`, `MESUREPARAMETRE`, actuator tests) and are shared across Peugeot and Citroën models.
5. **Unified VCI Bridge via `GestComm.dll`**: Both PP2000 and Lexia route all hardware communication through `FNCCOM.DLL` → `COMMVEH.DLL` → `CommCAL.dll` → **`\AWRoot\drv\GestComm.dll`** (overriding the legacy `\APP\COMMON\GestComm.dll` path via `commCAL.ini`), allowing seamless VCI sharing with DiagBox's `MCComm.exe`.

---

## 2. `/APP/OUTILREP` (Peugeot Planet 2000) Architecture & File Formats

### 2.1 Top-Level Directory Layout

| Path | Size / Count | Purpose |
|---|---|---|
| `applic.ini` | 81 B | Application metadata (`NOM=OUTILREP`, `VSOFT=800.25`, `VSOFTVISU=Peugeot Planet 2000 (800.25)`) |
| `EXE/` | 190 entries | Main executable `WINCAD.EXE` (3.95 MB), core DLLs (`FNCCOM.DLL`, `COMMVEH.DLL`, `CommCAL.dll`, `Decode32.DLL`, `BDDMOTR.DLL`, `FNCGPC.DLL`, `XMLTRACE.DLL`), `DSD.FDB` (78.6 MB), `BASEMOTR.FDB` (321 KB), `Setup.cad`, `CodesDIAG.xml`, `DCRPAR.PX`, runtime logs (`DbgOut.txt`) |
| `EXE/COM/` | 729 entries | Per-ECU Borland C++ diagnostic DLLs (`CAL1.dll` .. `CAL996.dll`, etc.) |
| `EXE/COM/DATA/` | 9 files | `GPC_PP2000.FDB` (85.2 MB), `GPC_QUICKDEF_PP2000.FDB` (9.1 MB), `BSI.ini`, `LISTEINI.INI`, `SUPER.PC`, `APPLI.COM`, `DOWNLOAD.HEX`, `Applicat.ini` |
| `calculo/` | 16 dirs | ECU firmware flash images (`.ULP`) organized by supplier (`FOUR_001`..`FOUR_048`, `FIAT`, `MMC`) → `SYST_xxx` → `APLI_xxx` → `VERS_xxx` |
| `Calc_GC/` | 11 dirs | Additional ECU `.ULP` flash images (`PathCDUlpFile` in `Setup.cad`) |
| `DATA/` | 6 files + 1 dir | `PP2000V1.FDB` (4.8 MB), `InfoTool.xml`, `tele.ini`, `SUREQUIP.INI`, `infopvn.ini`, `STCAPI/` |
| `Dico/` | ~55 files | Multilingual binary phrase dictionaries (`THESAU<LANG>.DBZ` and `REF_THESAU<LANG>.DBZ`, 1.5–8.8 MB each) |
| `Dicortep/` | 28 lang dirs | Legacy ELIT/TEP 20-char display dictionaries (`LIGNE0.COD` .. `LIGNEF.COD`, `Decode32`-obfuscated) |
| `MDTEP/` | hundreds of `.s` | Obfuscated SGML diagnostic scripts for legacy TEP/ELIT ECUs (decoded via `Decode32.DLL`) |
| `RTEP/` | 100+ ECU dirs | Legacy TEP/ELIT diagnostic tables (`<ECU>/NTEST/*.TT`, `<ECU>/NUMCAL/*.ED`, `*.MEP`) |
| `menu/` | 300 subdirs (`00`..`ZZ`) | Plaintext SGML navigation menus (`MENU0000.S`, `MENU0001.S`, `MENU0009.S`, etc.) |
| `more/` | 99 files | Plaintext SGML auxiliary/utility menus (`MORE0000.S` .. `MORE0081.s`: trace, printing, updates) |
| `Doc/` | 86 dirs | SGML fault-finding documentation and component/wiring descriptions (mapped via `EXE/Codific.ini`) |

### 2.2 Core Configuration (`EXE/Setup.cad`)

`Setup.cad` is the master path and runtime configuration file for `WINCAD.EXE`:
```ini
target=PC
PathFichierExec=%HD%\APP\OUTILREP\EXE
PathBdDMoteur=%HD%\APP\OUTILREP\EXE\BASEMOTR
PathFichierSgmlMenu=%HD%\APP\OUTILREP\MENU
PathFichierSgmlDef=%HD%\APP\OUTILREP\DOC
PathFichierSgmlTep=%HD%\APP\OUTILREP\MDTEP
PathFichierMore=%HD%\APP\OUTILREP\MORE
PathFichierCBDParam=%HD%\APP\OUTILREP\EXE\COM\DATA
FichierCBDParam=GPC_PP2000.FDB
LoginCBDParam=sysdba
MdpCBDParam=masterkey
PathFichierTelechargeableCD=%HD%\APP\OUTILREP\CALCULO\
PathCDUlpFile=%HD%\APP\OUTILREP\CALC_GC\
PathDico=%HD%\APP\OUTILREP\DICO
```

### 2.3 SGML Menus (`menu/`, `more/`) & Obfuscated Diagnostic Scripts (`MDTEP/`)

PP2000 represents UI screens, vehicle/option filters, fault reading tables, and actuator tests as **SGML decision trees** (`<arbdiag>`).

#### Plaintext Menu Sample (`/APP/OUTILREP/menu/00/MENU0000.S`)
```xml
<arbdiag nomfich=menu0000>
<tarb>
  <textlibr>Premiere ecran du PP2000</textlibr>
</tarb>
<cel>
  <debut poscol=5 poslig=1 destc=5 destl=3 ident=10><vide></vide></debut>
  <partdiag>
    <appl><pour><descr>V4</descr></pour></appl>
    <lien poscol=5 poslig=7 ident=11 nomfichier="MENU0009"></lien>
  </partdiag>
  <partdiag>
    <appl><pour><sauf><descr>V4</descr></sauf></pour></appl>
    <mlien poscol=5 poslig=7 ident=12>
      <mitem nomfichier="MENU0001">
        <par><phrase code="70087"></phrase></par>
      </mitem>
      <mitem nomfichier="MENU0300">
        <par><phrase code="3052"><param type="VALEUR">09.B</param></phrase></par>
      </mitem>
      ...
    </mlien>
  </partdiag>
  <act poscol=5 poslig=3 destc=5 destl=5 ident=13><trace type="DEBUT"></trace></act>
  <act poscol=5 poslig=5 destc=5 destl=7 ident=14><ecraninfo></ecraninfo></act>
</cel>
</arbdiag>
```
*Key SGML tags:* `<arbdiag>` (tree root), `<debut>` (entry node on a `(poscol, poslig)` grid), `<partdiag>` + `<appl><pour><descr>` (conditional branch based on vehicle/option descriptors like `206`, `406`, `V4`), `<mlien>`/`<mitem>` (menu choice linking to next SGML file), `<phrase code="N">` (dictionary lookup with `<param type="VALEUR">` substituting `*`), `<ajoutcontexte><saisie nbchiffres=8>` (DAM/RPO entry prompt), `<testactionneur>`, and `<exec><lecturedef>`.

#### `MDTEP/*.s` Obfuscation (`Decode32.DLL` Reversed)
Files in `/APP/OUTILREP/MDTEP/` are obfuscated with a simple backward byte-chain cipher implemented in `EXE/Decode32.DLL` (`@Decodage$qpuci` at RVA `0x1190`). Disassembly of `0x401190..0x4011BB`:

```python
def decode_pp2000_stream(data: bytes) -> bytes:
    """Exact inverse of Decode32.DLL @Decodage(unsigned char* buf, int len)."""
    buf = bytearray(data)
    for i in range(len(buf) - 1, 0, -1):
        buf[i] = (buf[i] - buf[i - 1] - (i * 5 + 13)) & 0xFF
    return bytes(buf)
```
Byte 0 is left unmodified (always `0x3C` `'<'` in SGML files). Applying this decoder to `MDTEP/B1HZL001.s` (Magneti Marelli 8P menu) and `MDTEP/B1HZL004.s` (MM8P fault table) yields clean SGML:

```xml
<!-- Decoded /APP/OUTILREP/MDTEP/B1HZL001.s (786 bytes) -->
<arbdiag nomfich=97>
<tarb><textlibr>MENU TEP MM8P</textlibr></tarb>
<cel>
  <debut poscol=5 poslig=1 destc=5 destl=2><vide></vide></debut>
  <mlien poscol=5 poslig=2>
    <mitem nomfichier=TEPB1HZL00G><par><phrase code="22722"></phrase></par></mitem> <!-- identification of the control unit -->
    <mitem nomfichier=TEPB1HZL004><par><phrase code="8925"></phrase></par></mitem>  <!-- fault reading -->
    <mitem nomfichier=TEPB1HZL003><par><phrase code="33300"></phrase></par></mitem> <!-- Clearing of fault code(s) -->
    <mitem nomfichier=TEPB1HZL009><par><phrase code="4522"></phrase></par></mitem>  <!-- parameter measurements -->
  </mlien>
</cel>
</arbdiag>
```

```xml
<!-- Decoded /APP/OUTILREP/MDTEP/B1HZL004.s (excerpt: ECU fault code mapping) -->
<exec>
  <lecturedef>
    <par><phrase code="8925"></phrase><phrase code="46486"></phrase></par>
    <def typedef="00" caract="Z" famille="INJ" numfich="TEPB1HZL008">
      <par><phrase code="11833"></phrase></par>
    </def>
    <def typedef="02" caract="Z" famille="INJ" numfich="TEPB1H02Z00">
      <par><phrase code="8921"></phrase><phrase code="1600"></phrase></par>
    </def>
    <def typedef="H2" caract="Z" famille="INJ" numfich="TEPB1H02Z00">
      <par><phrase code="10069"></phrase><phrase code="1600"></phrase></par>
    </def>
```
Similarly, `MDTEP/B1HZL00G.s` dispatches an ECU command via `<testactionneur><type>IDENTIFICATION</type><famille>INJ</famille></testactionneur>`.

### 2.4 Binary Dictionaries (`Dico/*.DBZ` & `Dicortep/<LANG>/LIGNE*.COD`)

#### `.DBZ` Format (`THESAUGB.DBZ`, `REF_THESAUGB.DBZ`, Lexia `CitactGB.DBZ`)
Despite the `.DBZ` extension, these files are **uncompressed** indexed string tables with a 100-byte header:

| Offset | Type | Value in `THESAUGB.DBZ` | Meaning |
|---|---|---|---|
| `0x00` | `uint32 LE` | `0x13421342` | Magic signature (`B\x13B\x13`) |
| `0x04` | `uint32 LE` | `100` (`0x64`) | Header size / offset to offset table |
| `0x08` | `uint32 LE` | `0x00096A2C` | Start offset of string pool (`100 + count * 4`) |
| `0x0C` | `uint32 LE` | `154226` (`0x025A72`) | Total phrase count |
| `0x10..0x63` | `uint8[84]` | `0x00` | Reserved / padding |
| `0x64..str_off-1` | `uint32[count]` | file offsets | **1-based** offset table: `<phrase code="N">` uses index `N - 1` (`0` = empty) |
| `str_off..EOF` | `char[]` | null-terminated | CP1252 / codepage-specific strings (codepage per language in `LANGUE.INI`) |

*Sample Decoded Entries from `THESAUGB.DBZ`:*
- `code=3052` (idx `3051`): `"information *"`
- `code=4522` (idx `4521`): `"parameter measurements"`
- `code=8925` (idx `8924`): `"fault reading"`
- `code=22722` (idx `22721`): `"identification of the control unit"`
- `code=33300` (idx `33299`): `"Clearing of fault code(s)"`
- `code=70087` (idx `70086`): `"consultation and diagnosis per vehicle"`
- `code=84165` (idx `84164`): `"printing"`
- `code=109708` (idx `109707`): `"updating of programmes by Internet"`

#### `Dicortep/<LANG>/LIGNE*.COD` Format
Used by the legacy TEP/ELIT diagnostic interpreter (`RTEP/`). Each `.COD` file is a flat array of **20-byte fixed-width CP850 strings** (the 20-character LCD line width of the 1990s handheld Actia ELIT/TEP92 tool), obfuscated with the **exact same `Decode32` algorithm** as `MDTEP/*.s`.

*Sample Decoded Records from `/APP/OUTILREP/Dicortep/GB/LIGNE0.COD` (14,920 bytes = 746 × 20-byte lines):*
```text
[0000] |-=   AUTOMOBILE   =-|
[0001] |-=   DIAGNOSIS    =-|
[0002] |    ACTIA France    |
[0004] | R6A BOSCH LE2     ?|
[0006] | RFZ BOSCH MP3.1    |
[0014] |   605  --->|  94 MY|
[0019] | P8C LUCAS EPIC     |
[0021] | GLOBAL TEST        |
```

### 2.5 Legacy ELIT/TEP Bytecode (`RTEP/`)

`/APP/OUTILREP/RTEP/` contains 100+ ECU directories (`CAA`, `CCE`, `CEB`..`TAV`, `TCC`), each holding:
- `NTEST/*.TT`: Compiled TEP/ELIT bytecode tables (`$ C:\TEP_ELIT\SOFTS\COM\MS20\PARBSID9.PRN`, `$ Mesure Parametres Ntest = 00`, hex offset + opcode/command rows like `010A 2182` for KWP2000 `ReadDataByLocalIdentifier 0x82`).
- `NUMCAL/*.ED`: Links a `LigneXX.sin` dictionary and `#`-table (`Table des dièses`) to hex address/screen IDs.
- `NUMCAL/*.MEP`: Screen layout / menu paging definitions (`0-T`, `1-N,2`, `4,5-N,12,13`).

### 2.6 ECU Firmware Repositories (`calculo/` & `Calc_GC/`)

Both `calculo/` and `Calc_GC/` store ECU reflash (téléchargement) images in **Motorola S-Record format (`.ULP`)**, organized hierarchically as:
```text
calculo/FOUR_<supplier_id>/SYST_<system_id>/APLI_<app_id>/VERS_<version_id>/<HEX_ID>.ULP
```
plus vendor-specific trees `calculo/FIAT/{MCV,X250,X250_MINIBUS}` and `calculo/MMC/`.
Supplier codes (`FOUR_001`..`FOUR_048`) map to supplier names (Bosch, Magneti Marelli, Siemens, Sagem, Delphi/Lucas, Valeo, etc.) via the `FOURNISS` table in `BASEMOTR.FDB`.

*Sample Header (`/APP/OUTILREP/calculo/FOUR_002/SYST_001/APLI_001/VERS_035/A6086ADB.ULP`):*
```text
S00C000010080000010182000057
S10D00005982FF23020101230800C6
S23400000001FF00000000020100000001230800000000FE00000001FFFFFF963449628000029641576280FFFFFFFF0501FFFFFFFF9B
```
`S0`/`S1` records carry PSA calibration/header metadata (hardware/software reference, edition, checksum), while `S2` records carry 24-bit addressed flash payload blocks converted at runtime by `ULPCONV.DLL`.

### 2.7 Firebird 1.5/2.x Relational Databases (ODS 10.1)

All PP2000/Lexia databases use **Firebird ODS 10.1** (credentials `SYSDBA` / `masterkey`, accessed via `fbclient.dll` + `actbd32fb.dll` / `ActBD48F.DLL`):

| Database | Size (PP2000) | Consumer DLL | Core Tables (Recovered from Binary SQL Queries) |
|---|---|---|---|
| `EXE/COM/DATA/GPC_PP2000.FDB` | 85.2 MB | `COMMVEH.DLL`, `FNCCOM.DLL` | `VEHICULE`, `FAMILY`, `PIN` (OBD-II pin multiplexing), `ECU`, `ECUTYPE` (`ECUNAME`, `PROTID`, `ECUTYPEINIT`, `ECUREVEIL`), `PROTOCOL`, `PROTTYPE`, `COMMAND`, `FILES` (`filcont` blob storing `.68K`/`.pro` VCI protocol files), `ASKIDENT`, `RECO`, `ENGINE`, `ENGTYPE`, `I_ENGECU`, `I_ECUREC`, `I_ECUFUN`, `FUNC`, `MNEMO`, `FAULT` (`faucodemethod`, `faupos`, `faucodeecu`, `fautype`, `faustat`), `I_ECUFAU`, `PARAM`, `I_SCRPAR`, `PORTAGE`, `EQUI` |
| `EXE/DSD.FDB` | 78.6 MB | `CommCAL.dll` | **Diagnostic Service Database** (ODX-like): `ECUVER`, `IDENTIF`, `I_ECUSER`, `SERVICE` (`SERSNAME` e.g. `RDBLID`, `RECUID`, `MODE01`, `MODEA4`, `RDBI`, `SC`), `SERVUNIT`, `SERVUNITFRAME` (`SERUNFRTYID`: 0=req, 1=pos resp, 2=neg resp), `I_SERPAR` (`ISPBYTEPOS`, `ISPVALUE`), `PARAM` (`PARSNAME`, `PARENCODING`, `PARTYPE`), `DATATYPE`, `ADDDATA` (`ADDBYTELENGTH`, `ADDBYTEORDER`, `ADDBITLENGTH`, `ADDBITMASK`), `BLOCK` (repeating blocks), `CRC` (`CRCPOLYNOM`), `MAPPED`, `STATES`, `STATESTYPE` |
| `EXE/COM/DATA/GPC_QUICKDEF_PP2000.FDB` | 9.1 MB | `COMMVEH.DLL` | Quick fault characterization & freeze-frame lookup: `BA_SYST`, `BB_FAM`, `BC_TYPE`, `GC_CODEF`, `GD_COCAR`, `HA_VARAS` (`HA_CHAINELIB`, `HA_CHAINEUNIT`), `HB_CARVA` |
| `DATA/PP2000V1.FDB` | 4.8 MB | `FNCGPC.DLL`, `Servpsa.dll` | `CALC` (`CALCID`, `CALCPATH`, `CALCPAPC`, `CALCIEA`, `CALCFMLY`), `TLCHI3I4` & `ConfigTlchI3I4` (firmware upgrade matrix: `OLD_SW` → `NEW_SW`, `FILE_C`/`FILE_1`/`FILE_2`), `TRANSCOD` (`NEWMNEMO` ↔ `FULMNEMO`), `VEH_GPC2CODE`, `FCT2CODE`, telecoding metadata (`FDB_TLCDG`) and fault log (`FDB_JDD`) |
| `EXE/BASEMOTR.FDB` | 321 KB | `BDDMOTR.DLL`, `BD_Fbd.dll` | Application engine metadata: `BUR_VEH` (`CODE_VEH` → `NOMINTERNE`, `NOMVEH`), `BUR_LANG`, `INTNAME` (`TYPE_COM` → `NOM_INT`, `SCHEMAS`, `JDD_P1`), `CODEPRJT` (`VIN_VEH` → `PROJECT`, `OUTLINE`), `CFAMILLE`, `COMPAT`, `MENU_DEF`, `FOURNISS`, `CALCTLCH`, `DESCTLCH`, `JDD`, `LECTDEF`, `PAYS_PLT`, `NOMMNEMO`, `DEPEND` |

### 2.8 Vehicle, VIN, and DAM (RPO) Lookup

When DiagBox launches PP2000 (verified from `EXE/DbgOut.txt`), it passes vehicle context on the command line:
```text
shtLangue=en_US, shtNoVehicule=206, ppsVehArchi=206_MUX_, shtNoVin=VF32DRFNF43343020, ppsDAM=262
```
1. **VIN Resolution**: `BASEMOTR.FDB` table `CODEPRJT` maps the VIN VDS prefix (`VIN_VEH`, e.g., `2D` for 206) to `PROJECT` and `OUTLINE`; `BUR_VEH` maps `CODE_VEH` (`206`) to internal architecture (`NOMINTERNE`).
2. **DAM / RPO (Date d'Application de Modification)**: Entered via `<saisie nbchiffres=8>` in `MENU0001.S` (or passed via `ppsDAM`) to distinguish build-date electrical architecture cutovers (e.g., 206 non-MUX vs 206 MUX, 406 D8 vs D9, 307 VAN vs CAN).
3. **BSI Gateway / Global Test Auto-Discovery**: `EXE/CodesDIAG.xml` maps bit positions in the BSI's K-Line (`TypeProtocole="KL"`) or CAN presence response frame to ECU families (`AIRBAG` = Byte 1 Bit 4, `AUTORADIO` = Byte 2 Bit 2, `CLIM` = Byte 2 Bit 6, `ADDITIVATION` = Byte 3 Bit 0, etc.), allowing PP2000 to discover installed ECUs via the BSI before probing individual modules.

---

## 3. VCI Communication Stack & Live Trace Analysis

### 3.1 Layered DLL Call Chain

```text
WINCAD.EXE (PP2000) / winlex.exe (Lexia)
    │
    ▼  [FncCom.ini: ModeCommunication=Reel, NomDllCom=CommVeh.dll]
FNCCOM.DLL   (Command/frame wrapper: CmdComExecFonction, CmdComFamillesVehicule, AnalyseurTrame)
    │
    ▼  [COMMVEH.INI: CommDBGPC2Name=GPC_PP2000.FDB, TYPEDLL=CAL, FuncDLLPath=com]
COMMVEH.DLL  (GPC DB queries, ECU routing, OBD-II pin mux, BSI gateway, XMLTrace)
    ├──► EXE/COM/CAL<N>.dll  (729 per-ECU Borland C++ DLLs: _INITDIAG, _LECTDEF, _EFFDEF, _MESUREPARAMETRE, actuators)
    │
    ▼  [commCAL.ini: Gestcomm_Path=\AWRoot\drv, DSDBDName=DSD.FDB]
CommCAL.dll  (DSD service engine: _COM_OpenDSD, _COM_executeServiceUnit, _COM_RouteECU, _COM_ChargeProtocolFile, _COM_SendCommand)
    │
    ▼  [Gestcomm.ini: DriverType=KLCAN, LinkType=USB, ToolName=XS, SysCmdFile=super.pc, SharedVciMemName=SharedMemDiagBox]
\AWRoot\drv\GestComm.dll  (Actia VCI session manager & protocol multiplexer; shared memory with DiagBox MCComm.exe)
    │
    ▼
VCommUSB.sys (USB kernel driver) ──► Actia XS Evolution VCI (68K/LPC2378 firmware, e.g. V4.4.0) ──► Vehicle OBD-II / 30-pin
```

> **Key Integration Finding:** Notice in `/APP/OUTILREP/EXE/commCAL.ini` and `/APP/LEXIA/EXE/commCAL.ini`:
> ```ini
> ;Gestcomm_Path=\app\common
> Gestcomm_Path=\AWRoot\drv
> ```
> DiagBox redirects legacy PP2000 and Lexia to `\AWRoot\drv\GestComm.dll` (64 exports, including `_BoardGetInfo`, `_OpenCommSession`, `_CloseCommSession`, `_RouteECU`, `_RemoveECU`, `_ChargeProtocolFile`, `_SendCommand`, `_GetResult`, `_MesureTension`, `_SetPlusVBat`, `_Test_Communication`, plus `*MVCI` variants). Shared memory (`SharedMemDiagBox`) arbitrates VCI ownership between DiagBox's `MCComm.exe` and PP2000/Lexia.

### 3.2 Actia VCI Firmware Command Table (`SUPER.PC`)

`EXE/COM/DATA/SUPER.PC` (and `\AWRoot\dtrd\comm\data\super.pc`) defines the low-level VCI command IDs and timeouts (in ms) used by `GestComm.dll` to talk to the Actia XS Evolution microcontroller:

| Cmd ID | Timeout (ms) | Function |
|---|---|---|
| `00 01` | 4000 | `ECHO` (VCI link alive check) |
| `00 04` / `00 16` | 10000 | `APPLI - DESCRIPTEUR PROTOCOLE P_*.68K` (upload K-Line/PSA2/KWP protocol timing & framing descriptor) |
| `00 05` | 100 | `APPLI - DESCRIPTEUR DE CONFIG. C_*.68K` (upload K/L pin routing & electrical config) |
| `00 06` | 100 | `APPLI - DESCRIPTEUR PROTOCOLE FLASHCODE` (legacy 2-pin blink-code protocol) |
| `00 07` | 10000 | `RESET` (return to VCI bootloader) |
| `00 0B` | 40 | `VOLTMETRE` (battery / +APC ignition voltage measurement) |
| `00 0E`..`00 10` | 100 | `BOSCH *.BLC` / `*.TPS` / `*.CMM` (Bosch-specific legacy K-Line block/timing/comm descriptors) |
| `00 11` | 100 | `VITESSE DE COMMUNICATION` (baud rate config) |
| `00 30` | 10000 | `DOWNLOAD *.COM XS` (upload `APPLI.COM` VCI application firmware) |
| `00 FE` / `00 FF` | 4000 / 100 | `STATUS DE COMMUNICATION` / `VERSION APPLI EN COURS` |

### 3.3 Live Wire Trace from `EXE/DbgOut.txt` (Peugeot 206 MUX)

`DbgOut.txt` records an actual diagnostic session on a Peugeot 206 (`VF32DRFNF43343020`):
1. **VCI Discovery & Info**:
   - `BoardGetInfo(InfoType=4)` → `"XS"`, `InfoType=5` → `"8012"` (`MaxBlockSize`), `InfoType=1` → `"ACTIA/921815  C/14-08/013162"`, `InfoType=7` → `"V4.4.0"`.
2. **Legacy KWP2000 (PSA2000) Session with BSI (`EcuID=1378`, `prot_id=9`, `IeaCode=4B`)**:
   ```text
   RouteECU(DriverType: 2, EcuID: 1378) -> OK
   ChargeProtocolFile(EcuID: 1378) -> OK
   SendCommand:  81 D0 F1 81 C3            # KWP2000 Fast Init StartCommunication (Tgt=0xD0 BSI, Src=0xF1, SID=0x81, CS=0xC3)
   GetResult:    01 D0 03 00 05 C1 D0 8F   # 5-byte VCI header + PosResp 0xC1 + KeyBytes 0xD0 0x8F
   SendCommand:  C0 00 00 01               # BSI VAN/configuration block read 1
   GetResult:    01 D0 1A 00 05 75 C0 80 00 00 01 11 00 1D 15 16 25 03 0C 05 26 20 23 24 21 0E 0F FF 01 12 00
   ```
3. **DSD-Driven Session with ABS MK70 (`EcuID=94`, `IdDSD=152` → `161`)**:
   ```text
   OpenDSD(idDSD: 152) -> OpenDiagService('SC') -> ExecuteServiceUnit(EcuID: 94)
   GetServiceUnitECURequest -> 81          # StartCommunication
   GetServiceUnitAnswer     -> "OK"
   IdentifyMessagerie       -> IdDSD: 161, VersionName: ABS_MK70_T12001_V1
   ```
4. **Legacy 406 K-Line Probing (`DbgOut.txt_2020-12-15_23h01.txt`)**:
   PP2000 sequentially calls `RouteECU` + `ChargeProtocolFile` + `CAL*.dll` `INITDIAG*` across candidate engine ECUs (`MM8P` → `INITDIAG0`, `MP7.0` → `INITDIAG17`, `MM1AP`, `SL96`, `EPIC`, `VP20` → `INITDIAG161`, `MP3.2T`, `MP5.1.1`, `MP5.2`, `MP7.3` → `INITDIAG1028`, `EDC15C2`).

---

## 4. Lexia vs PP2000 & Supporting System Directories

### 4.1 PP2000 (`/APP/OUTILREP`) vs Lexia (`/APP/LEXIA`) Comparison

| Component | PP2000 (`/APP/OUTILREP`) | Lexia (`/APP/LEXIA`) | Shared? |
|---|---|---|---|
| **Main Executable** | `EXE/WINCAD.EXE` (3.95 MB, Borland OWL 5.2) | `EXE/winlex.exe` (9.29 MB, Borland OWL 5.2) | Brand-specific UI shell |
| **Comm Stack** | `FNCCOM.DLL` → `COMMVEH.DLL` → `CommCAL.dll` → `\AWRoot\drv\GestComm.dll` | Identical DLL names, versions, and INI structure | **100% Shared Engine** |
| **ECU Driver DLLs** | `EXE/COM/CAL*.dll` (729 files) | `EXE/cal/CAL*.dll` (730 files) | **Shared** (e.g., `CAL1.dll` contains both `$PV$306|405` and `$CV$XANTIA|ZX`) |
| **GPC / QuickDef DB** | `EXE/COM/DATA/GPC_PP2000.FDB` (85 MB), `GPC_QUICKDEF_PP2000.FDB` (9 MB) | `DATA/GPC.FDB` (120 MB), `DATA/QUICKDEF.FDB` (9 MB) | Identical schema, brand-filtered data |
| **DSD Database** | `EXE/DSD.FDB` (78.6 MB) | `EXE/DSD.FDB` (71.1 MB) | Identical ODX-like schema |
| **Brand App DB** | `DATA/PP2000V1.FDB` (4.8 MB) + `EXE/BASEMOTR.FDB` | `DATA/LexiaV2.FDB` (54.2 MB) + `DATA/RTTOOLDB.FDB` | Same `FNCGPC` schema, Citroën has larger telecoding/history DB |
| **SGML Trees** | `menu/00..ZZ/MENU*.S`, `MDTEP/*.s` (`Decode32`), `more/`, `Doc/` | `SGML/Menu/MENU*.S`, `SGML/aide/`, `SGML/ListTlch/`, `SGML/mm/` | Same `<arbdiag>` SGML engine |
| **Dictionaries** | `Dico/THESAU*.DBZ` (magic `0x13421342`), `Dicortep/<LANG>/LIGNE*.COD` | `Dico/Citact*.DBZ` & `CITTT*.DBZ` (same format), `DICORTEP/<LANG>/` | Identical binary formats |
| **Firmware (`calculo/`)** | `calculo/FOUR_001..048`, `FIAT/`, `MMC/` + `Calc_GC/` | `CALCULO/FOUR_001..056`, `MMC/`, `X250/`, `X250_Minibus/` | Same `.ULP` S-Record format |
| **XML/XSLT Engine** | `EXE/Xml/`, `xerces-c_2_7.dll`, `XMLParser.dll`, `XMLTRACE.DLL` | `XML/` (`libxml2.dll`, `libxslt.dll`, `DBZMap.dll`, `DicZcl32.dll`) + `EXE/xerces-c_2_7.dll` | Shared XML trace & reporting |

### 4.2 Supporting Directories

- **`/APP/COMMON`**: Shared PP2000/Lexia integration package (`CommonInfo.ini` v2.0 32-bit, `TraceMgt.dll`/`TraceMgt.ini` for unified trace & MPM graphic log paths, `common_desk.properties` for proxy & SEDRE/OGDS URLs).
- **`/APP/ddc`** (*DiagBox Diagnostic Client*, v6.10.04): PSA workshop infrastructure & plugin host (`DccFsmRunner.exe`, `DdcECUReader.exe`, `DDCHardwarePlugin.dll`, `DDCReppsPlugin.dll`, `DccFsmTraceEngine.dll`, `EmailDiagLauncher.exe`). Bridges workshop traceability, proxy auth (`127.0.0.1:42443`), and `VCIAccess.dll`.
- **`/APP/gdc`**: Empty directory in DiagBox 9.91 (legacy placeholder).
- **`/APP/IDAPI`**: **Borland Database Engine (BDE)** (`IDAPI01.DLL`, `IDPDX01.DLL` Paradox, `IDDBAS01.DLL` dBase, `IDQRY01.DLL`, `IDAPI.CFG` with `DEFAULT DRIVER = PARADOX`). Required by legacy 1990s Borland modules that still read Paradox `.PX` tables (e.g., `/APP/OUTILREP/EXE/DCRPAR.PX`) or dBase `.DBF` tables (e.g., Lexia's `numlcdv.dbf` and `FINDIDX.DB`).
- **`/APP/firebird`**: Local **Firebird SQL server** (`security.fdb`, `firebird.conf`, `bin/`, `lib/`) serving all `.FDB` databases on `127.0.0.1` (`DSDprefix=127.0.0.1:` in `commCAL.ini`).
- **`/APPLIC/COMMON` & `/APPLIC/DRIVER`**: Legacy standalone Lexia/PP2000 VCI installation (`GestComm.dll` 57 exports, `Gestcomm.ini`, `VCommUSB.sys`, `ACTIAUSB.inf`, `ACTIADriverInstaller.exe`). Superseded at runtime by `/AWRoot/drv/GestComm.dll` (64 exports).
- **`/APPLIC/LEXIA`**: Contains `DATA/SUPER.PC` and `MajAppCom/` — the Actia VCI firmware flashing utility (`MajAppCom.exe`, `majcom.dll`, LPC2378/LPC2468 Bluetooth add-on firmware `fw_Add_ON_BT-lpc2468-FLASH.bin`).

---

## 5. Legacy Peugeot Vehicles & Protocols Covered by PP2000

### 5.1 Supported Peugeot Models (from `MENU0001.S`, `MENU0009.S`, `EXE/VehBmp/`)

- **Pre-OBD / 2-pin & 30-pin PSA Connector Era (K-Line / Flashcode / PSA2):** `106`, `106 Remodelage`, `205`, `306`, `306 Remodelage`, `309`, `405`, `406` (D8), `605`, `806`, `Partner` (M49), `Expert` (U64), `Boxer` (230/244).
- **VAN-Bus + Multiplexed K-Line Era (16-pin OBD-II, ~1999–2005):** `206` (non-MUX & MUX), `307` (VAN), `406` (`Nouvelle 406` D9 & `Coupé 406`), `607` (VAN), `807` (VAN), `Partner` (M59), `1007`.
- **Early Full-CAN / Transitional Era (overlap with DiagBox):** `307` (CAN), `607` (CAN), `807` (CAN), `207`, `308`, `407`, `408`, `3008`, `5008`, `RCZ`, `107` (Toyota), `4007` (Mitsubishi `MMC`), `Bipper` / `Boxer III` (`FIAT`/`X250`), `Hoggar`, `G9`, `B9`.

### 5.2 Protocol Matrix & Encoding Details

`COMMVEH.DLL` and `/AWRoot/drv/` reveal 7 core protocol families (`PROTTYPE` table) plus raw `.68K` / `.pro` VCI descriptors:

| `PROTTYID` | Protocol Name | Physical Bus | VCI Descriptor File(s) | Init / Framing / Addressing |
|---|---|---|---|---|
| `2` | **`PSA2`** | K-Line / L-Line (multiplexed OBD-II pins) | `P_PSA2.68K`, `P_5B.68K`, `C_Conf.68K` | **5-baud slow init** (ISO 9141-2 / PSA2 proprietary), 10400 bps (or 9600/4800), K/L inversion flag (`ECUKLINVERT`), `WDD`/`PDD` inter-byte timing in `.68K` |
| `6` | **`PSA2000`** | K-Line (multiplexed OBD-II pins) + BSI VAN gateway | `P_FAST.68K`, `P_5B.68K`, `P_5BO2.68K`, `P_FASTO2.68K` | **KWP2000 Fast Init** (25ms low / 25ms high) or 5-baud init; `81 <Tgt> F1 81 <CS>` → `C1 <KB1> <KB2>`; ECU target addresses (e.g. `0xD0` BSI) and OBD-II pin number stored in `GPC_PP2000.FDB` (`PIN` + `ECU` tables) |
| `7` | **`DIAGONCAN`** | CAN (500 kbps HS / 125 kbps LS) | `P_CAN.pro`, `P_KWPOnCAN.pro`, `P_CanUds.pro` | ISO-TP (ISO 15765-2) with KWP2000 (`0x21` RDBLID, `0x17` ReadStatusOfDTC) or UDS (`0x22` RDBI, `0x19` ReadDTCInformation); TX/RX CAN IDs encoded in `.pro` (`50 01 <id16>`, `50 02 <id16>`) |
| `8` / `17` | **`KWPONCAN_FIAT`** / **`DIAGONCAN_FIAT`** | K-Line / CAN (Fiat/Sevel) | `P_5BX250.68K`, `P_FASTX250.68K`, `P_UDSMCV.pro` | Fiat Boxer/Bipper/X250 KWP2000 & UDS |
| `9` | **`DIAGONCAN_RENAULT`** | CAN | `P_CAN.pro` | Shared Renault-PSA subsystems |
| `16` | **`DIAGONCAN_MMC`** | CAN | `P_KwpOnCanMMC.pro` | Mitsubishi 4007 / C-Crosser KWP-on-CAN |
| *(legacy)* | **`FLASHCODE` / Bosch** | 2-pin / K-Line | `SUPER.PC` cmds `00 06`, `00 0E..10` | Blink-code / Bosch `*.BLC`/`*.TPS`/`*.CMM` for 1980s–early 1990s ECUs (205, 309, 405, 605) |

### 5.3 How PP2000 Encodes ECU Addresses, Telecoding, DTCs & Parameters

1. **K-Line Pin Multiplexing & Init**: Stored in `GPC_PP2000.FDB` (`PIN` joined with `FAMILY` and `ECU`). Before sending any frame, `COMMVEH.DLL` uploads `C_*.68K` (selecting the Actia XS relay matrix pin, e.g., OBD-II pin 7, 1, 2, 3, 8, 11, 12, 13, 15, and K/L inversion `ECUKLINVERT`) and `P_*.68K` (setting `P2`/`P3`/`STmin` timings and 5-baud vs Fast-Init).
2. **VAN-Bus Modules (206 MUX, 307 VAN, 406 D9, 607 VAN, 807 VAN)**: VAN-bus ECUs (COM2000, Instrument Cluster `COMBINE`, Display `AMF`, Climate `CLIM`, Rain/Light sensor, CD Changer, Airbag) are **not directly wired to the OBD-II port**; they are accessed either via dedicated multiplexed K-Line pins or **gatewayed through the BSI** (`TestComGateway` in `COMMVEH.DLL`).
3. **BSI/COM2000 Telecoding Layouts (`EXE/COM/DATA/BSI.ini` & `LISTEINI.INI`)**: `LISTEINI.INI` maps ECU types (`BSI`, `BSM`, `BSR`, `COM2000`, `ALARME_TEXTON`, `PLUIE_LUMINOSITE`) to KWP2000 Local Identifiers (`C0`, `B0`, `D0`, `A0`, `83`), and `BSI.ini` defines the exact byte (`B`), word (`W`), and bit (`b`) packing of every telecoding option inside each LID.
4. **DTC & Live Parameter Decoding**:
   - **Legacy ECUs (`CAL*.dll` + `GPC_PP2000.FDB` + `GPC_QUICKDEF_PP2000.FDB`)**: `FAULT`/`I_ECUFAU` define `faucodemethod`, `faupos`, `faucodeecu`, `fautype`, and `faustat`; `GPC_QUICKDEF` maps `(BA_SYST, BB_FAM, BC_TYPE, GC_CODEF)` to human-readable fault characterizations (`GD_COCAR`) and freeze-frame variables (`HA_VARAS` label + unit). Live parameters are queried by `CAL*.dll` and scaled via `Buf::Interpolation` / `PARAM` + `I_SCRPAR`.
   - **Newer ECUs (`CommCAL.dll` + `DSD.FDB`)**: Fully data-driven via `SERVVIEW`, `PARAMVIEW`, and `STATEVIEW` (byte offset, bit length, bit mask, endianness, encoding, enumerated states, and CRC checks).

---

## 6. Unifying PP2000 Legacy Capabilities with DiagBox in Our Native Cross-Platform App

To build a **single, native cross-platform diagnostic application** (Linux/macOS/Windows) that covers both modern DiagBox vehicles (CAN/UDS/DoIP) and legacy PP2000/Lexia vehicles (1990–2006 K-Line/PSA2/KWP2000/VAN) without a Windows VM, Firebird server, Borland BDE, or 729 x86 DLLs:

### 6.1 Offline Data Ingestion Pipeline (One-Time Extraction to Unified SQLite / Binary Pack)
1. **Firebird `.FDB` → Unified SQLite**: Dump `GPC_PP2000.FDB` (+ Lexia `GPC.FDB`), `DSD.FDB`, `GPC_QUICKDEF_PP2000.FDB`, `PP2000V1.FDB` (+ `LexiaV2.FDB`), and `BASEMOTR.FDB` into a single normalized SQLite database (with indexes on `VEHICULE`, `VIN_VEH`, `ECUID`, `SERUNID`, and `GC_CODEF`). Because `DSD.FDB` is already ODX-like, it maps cleanly alongside DiagBox's ODX/S.1279/AWRoot data model.
2. **Dictionaries (`.DBZ` & `LIGNE*.COD`)**: Parse the `0x13421342` `.DBZ` tables (1-based index) and `Decode32`-decoded `LIGNE*.COD` tables into a unified localization table keyed by `(source, lang, phrase_id)`.
3. **SGML Trees (`menu/`, `MDTEP/`, `more/`)**: Decode `MDTEP/*.s` with the 4-line `Decode32` inverse, parse `<arbdiag>` trees into JSON/SQLite state graphs, and merge vehicle/DAM/option filters with DiagBox's vehicle selector.
4. **Telecoding & Presence Maps**: Ingest `BSI.ini`, `LISTEINI.INI`, and `CodesDIAG.xml` directly as structured JSON/YAML schemas for BSI/COM2000/BSM configuration and Global Test presence bitmasks.

### 6.2 Replacing the 729 `CAL*.dll` Binaries
- **Tier 1 (Data-Driven First — covers ~60%+ of PP2000 ECUs)**: All `DSD.FDB`-backed ECUs and standard KWP2000 (`PSA2000`) / `DIAGONCAN` ECUs already have complete request/response, bit-mask, scaling, and DTC definitions in `DSD.FDB` and `GPC_PP2000.FDB` (`COMMAND`, `FAULT`, `PARAM`). Implement a single native **DSD/GPC Protocol Execution Engine** that interprets these tables directly.
- **Tier 2 (Declarative Legacy ECU Profiles)**: For older `PSA2` / 5-baud / Bosch ECUs whose scaling or actuator sequences live inside compiled `CAL*.dll` functions (e.g., `CAL1.dll` for `MM8P`, `CAL10.dll` for `EPIC`/`VP20`), extract their request frames, init IDs, and scaling formulas into declarative YAML/JSON ECU profiles (prioritizing high-demand 106/206/306/406/Partner/307 VAN ECUs).

### 6.3 Unified VCI & Physical Bus Abstraction Layer
Design a clean `VciTransport` trait/interface supporting both modern and legacy buses:
- **Actia XS Evolution USB Backend (Native libusb)**: Implement the `GestComm.dll` / `SUPER.PC` USB protocol directly (upload `P_*.68K` / `C_*.68K` / `P_*.pro` descriptors extracted from `GPC_PP2000.FDB`'s `FILES` table, control the internal OBD-II 16-pin K-Line multiplexer relay matrix, read battery/+APC voltage via cmd `0x0B`, and exchange framed K-Line/CAN payloads).
- **Generic Hardware Backends (J2534 / SocketCAN / FTDI K-Line)**: Support CAN/ISO-TP via SocketCAN or J2534 for 2005+ vehicles, and ISO 9141-2 / KWP2000 (5-baud & 25ms fast-init) over standard K-Line adapters (with a user prompt or external pin-switch adapter when a non-pin-7 multiplexed K-Line ECU is selected on non-Actia hardware).

### 6.4 Seamless User Experience
- **Single VIN/DAM Vehicle Identification**: Query `BASEMOTR.FDB` (`CODEPRJT`) + DiagBox VIN tables together; auto-detect whether a vehicle uses modern CAN/UDS, VAN+BSI gateway, or legacy multiplexed K-Line, hiding the historic PP2000 vs DiagBox split completely from the user.
- **Unified Global Test**: Run CAN broadcast/functional discovery on CAN vehicles and BSI presence-bitmask (`CodesDIAG.xml`) + K-Line pin-multiplexed probing (`GPC_PP2000.FDB` `PIN` table) on legacy vehicles under the exact same Global Test UI.
