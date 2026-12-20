# DiagBox 9.91 Diagnostic Data, Databases, Decision Trees & Protocol Plugins

> **Source**: Read-only forensic inspection of DiagBox 9.91 (`AWRoot/dtrd/`) on NTFS partition image `/tmp/diagbox-vm/part2.raw`.
> **Version metadata**: `DataVersion.ini` = `2012.06` (Build `1196`), `DataActiaVersion.ini` = `2012.04` (Build `2648`), `RTVersion.ini` = `06.41.03`, `campaignversion.ini` = `Rev_56`, `version_DLPR.txt` = `DLPR : V 30.0`, `VersionDicoRT.ini` = `2020.10.05`.

---

## 1. Executive Summary & Architectural Overview

DiagBox 9.91 separates diagnostic knowledge into **five clean, data-driven layers** under `/AWRoot/dtrd/`:

1. **Catalog & Context Databases (`/AWRoot/dtrd/database/*.FDB` + `*.xml`)**: 14 Firebird 2.5 (ODS 11.2, Dialect 3) databases (~61 MB total) plus XML catalogs defining vehicle makes/models/architectures (`PORTAL.FDB`), per-vehicle ECU family rosters (`REF_FAM_VEH.FDB`), ODX variant mappings (`RTODX.FDB`), EOBD calibration references (`EOBD.FDB`), BSI Fault Log metadata (`JDD.FDB`), Telecoding/Telecharging error catalogs (`TELEXX.FDB`), and physical measurement/oscilloscope references (`MEASURE.FDB`, `AC_CHARTS.FDB`).
2. **Core ECU Protocol & Presentation Databases (`/AWRoot/dtrd/comm/data/DSD.FDB` & `GPC.FDB`)**: The two massive (~875 MB combined) Firebird 2.5 databases that hold the actual diagnostic intelligence:
   - **`DSD.FDB` (385 MB)** — *Diagnostic Service Database*: a relationalized ODX (ISO 22901-1) & D-PDU API (ISO 22900-2) database containing **37,129 ECU variants**, **11,760 services**, **104,233 service units**, **221,942 protocol parameters**, **576,253 discrete states**, **48,510 scaling formulas**, and **35,604 ECU recognition frames**.
   - **`GPC.FDB` (491 MB)** — *Generic Presentation & Configuration Database*: maps protocol parameters and services to UI screens, **217,290 DTC definitions**, **46,130 live-data/ID screens**, **33,044 actuator tests** (`TAM*`), **11,222 telecoding screens** (`TPMSCREEN`/`PARAMTPM`), and **OBD connector pinouts**.
3. **Diagnostic Decision Trees (`/AWRoot/dtrd/tree/**/*.s`)**: ACTIA IPSA (`IPSA.dtd`) SGML/XML-like flowchart scripts authored in `ime2` / `fr.actia.flowchart.editor` that orchestrate vehicle selection, Global Test, ECU recognition, fault reading, live parameters, actuator tests, guided maintenance, and telecoding.
4. **Translation Dictionaries (`/AWRoot/dtrd/trans/*.DU8`)**: 290 compact binary UTF-8 string tables (11 dictionaries × 26–27 locales) referenced throughout databases and trees via `@P<id>-<DICO>` / `@F<id>-<DICO>` tokens.
5. **ECU Communication Plugins (`/AWRoot/dtrd/comm/Cal*.dll` + `DLL_PGP.dll` + `XMLTLCD/`)**: 532 generated MSVC 8.0 C++ DLLs (`Cal<ECUTYID>.dll`) built on top of `DLL_PGP.dll` and `COMMVEH32.dll`, exporting standardized and ECU-specific diagnostic functions (`INITDIAG51`, `LECTDEF67`, `TA_GEN142`, `TLCD_DLPR128`, `GET_SEED132`/`SEND_KEY133`, etc.), alongside 472 XML telecoding screen definitions (`XMLTLCD/*.xml`).

```mermaid
flowchart TD
    PORTAL["PORTAL.FDB<br/>Make / Model / Architecture / WMI"] --> TREE["tree/**/*.s<br/>IPSA Flowcharts"]
    REF["REF_FAM_VEH.FDB<br/>Vehicle -> ECU Families -> script_reco_*.s"] --> TREE
    TREE -->|DiagScreen / ECUFunctionCall| PGP["DLL_PGP.dll + Cal*.dll<br/>(532 ECU plugins)"]
    TREE -->|"@P12345-POLUXDATA"| DU8["trans/*.DU8<br/>(290 UTF-8 string tables)"]
    PGP --> GPC["comm/data/GPC.FDB (491 MB)<br/>Screens, DTCs, Actuators, Telecoding"]
    PGP --> DSD["comm/data/DSD.FDB (385 MB)<br/>Services, Frames, Params, Scaling, D-PDU ComParams"]
    PGP --> XMLTLCD["comm/XMLTLCD/*.xml (472 files)<br/>Telecoding Screen Layouts"]
    DSD --> COMM["COMMVEH32.dll / D-PDU API<br/>ISO 15765-2 / KWP2000 / PSA2000 / UDS"]
```

---

## 2. Firebird Databases Inventory & Schemas

All 16 `.FDB` files across `/AWRoot/dtrd/database/` and `/AWRoot/dtrd/comm/data/` share the same binary format:
- **Engine**: Firebird 2.5
- **ODS Version**: **11.2** (`hdr_ods_version = 0x800B`, `hdr_ods_minor = 2`)
- **SQL Dialect**: **3** (`hdr_flags` bit `0x0100` set; `0x0002` = `force_write` on most `database/*.FDB`)
- **Page Size**: **4096 bytes** (uniform across all 16 databases)

### 2.1 `/AWRoot/dtrd/database/*.FDB` (14 Databases, 61 MB)

| Database | Size (Bytes) | Pages | User Tables | Purpose & Key Tables |
| :--- | ---: | ---: | ---: | :--- |
| `MEASURE.FDB` | 22,016,000 | 5,375 | 8 | Oscilloscope / physical measurement module (`COURBES`, `PARAMETRAGES`, `BBPAPPLI`, `BBPMULTI`, `CORAPPLI`, `CORMULTI`, `APPS`, `ASSETS`). Links component tests to `/AWRoot/dtrd/asc/*.asc` & `*.crv` reference curves. |
| `AC_CHARTS.FDB` | 8,884,224 | 2,169 | 7 | A/C efficiency abacus charts (`VEHICLE`, `TEMPERATURE`, `HYGROMETRIE`, `VNOMINALE`, `I_ABAQUE`, `I_VEHABA`, `TYPE_DONNEES`). Used by `tree/CheckUpClim/`. |
| `DLPR.FDB` | 8,884,224 | 2,169 | 11 | Telecoding parameter dictionary (`DLPR`: `VEHCOMTYPE`, `CALCFMLY`, `CALCNAME`, `PMNEMNAME`, `EMNEMID`, `PDATAFRMT`, `EDATALEN`; `NOMMNEMO`: `MNEMO`, `PHRASE`; plus `IBE$*` IBExpert metadata). |
| `RTODX.FDB` | 5,619,712 | 1,372 | 1 | Runtime ODX mapping (`RT_ODXID`: ~36,652 rows mapping `VEHICLENAME`, `ECUNAME`, `MESS_VERSION` → `ODX_ID`, e.g., `AAS`, `AAS_B5_V2_1_4_CANAUX` → `AAS_AAS_B5_V2_1_4_CANAUX`). |
| `EOBD.FDB` | 5,619,712 | 1,372 | 2 | EOBD calibration/software reference table (`REF_EOBD`: ~35,169 rows mapping `VEH`, `ECU`, `TYPEBVA`, `SILHOUETTE`, `TYPEMOTEUR` → `REFEOBD`, `REMARQUE`). |
| `FLOWCHART_CONTEXT.FDB` | 3,194,880 | 780 | 8 | Per-application flowchart visibility & buffer overrides (`FLOWCHARTS`, `CELLS`, `APPS`, `BUFFERS`, `I_APPS_CELLS`, `I_APPS_BUFF`, `I_FLOW_APPS`). |
| `REF_FAM_VEH.FDB` | 1,978,368 | 483 | 6 | **Vehicle → ECU Family roster** (`VEHICLE` ~249 rows, `ECUINFO` ~4,021 rows, `I_VEHECUINFO` ~4,276 rows, `FLOWCHARTSFILE` ~1,876 rows, `ICONS` ~190 rows). Maps each `(VARIANTE, APPNAME)` (e.g., `B78`, `Breakdown_research`) to ordered ECU families (`BMF`, `INJ`, ...) and their recognition scripts (`Vehicle\B78\BMF\script_reco_BMF.s`). |
| `PORTAL.FDB` | 1,601,536 | 391 | 21 | **Top-level vehicle & application catalog**: `MAKE` (~6 rows: `CITROEN`, `PEUGEOT`, `DSAUTO`, ...), `VEHICLE` (~100), `MODEL` (~189), `ARCHITECTURE` (~219: `ARCNAME`, `ARCPROTOCOL` = `CAN_PSA` / `UDS_PSA`, `ARCLCDV`, `ARCHASJDDCAN`, `ARCHASOPR`), `APPLICATION` (`EXPERT`, `LEXIA`, ...), `MOTR` (WMI prefixes `VF3`, `VF7` → `PSA`), `OBD` (OBD socket location images), `CONTEXT`, `SPECIFICITY`. |
| `BASEMOTR.FDB` | 933,888 | 228 | 8 | Localization, brand/country, and vehicle code tables (`COUNTRY`, `LANGUAGE`, `DATEFMT`, `MAKE`, `VEH_GPC2CODE`, `FCT2CODE`, `WRS`). |
| `JDD.FDB` | 933,888 | 228 | 8 | **BSI Fault Log (*Journal Des Défauts*)** schema (`KIND`: `VAN_CAN`/`UDS`; `PARAM` ~75 rows e.g. `VOLTAGE_BATTERY`, `WORKING_MODE`; `VAL` ~268; `UNIT` ~6; `FILTER_PARAM` ~25). |
| `MEASURESVEHICULE.FDB` | 933,888 | 228 | 6 | Vehicle/model/application index for the standalone Measurement module (`VEHICLE`, `MODEL`, `APPLICATION`, `MOD_APP`, `ASSETS`). |
| `TELEXX.FDB` | 933,888 | 228 | 9 | Telecoding & Telecharging runtime tables: `NETWORKNAME` (`LIGNE_K`, `CAN_IS`, `LIGNE_HI`, `LIGNE_LOW`), `COMECU_ERROR`, `SERAV_ERROR`, `STCAPI_ERROR`, `PHASES_ETAPES`, `PROGRESS_STEP_INFO`, `SENTENCES`, `HELPTEXT_SENTENCES`. |
| `DIAGOBJECT_CONTEXT.FDB` | 905,216 | 221 | 8 | Screen parameter visibility overrides (`DIAGOBJECTS`, `SCREENPARAMETERS`, `APPS`, `BUFFERS`, `I_DO_APPS`, `I_APPS_SPS`). |
| `CAMPAIGN.FDB` | 802,816 | 196 | 4 | Modernization/recall campaign metadata (`DESCRIPTION`, `ARCHITECTURE`, `I_DESCARC`, `INFORMATION`). |

### 2.2 `/AWRoot/dtrd/comm/data/DSD.FDB` (385 MB — Diagnostic Service Database)

`DSD.FDB` (`403,566,592` bytes, `98,527` pages, `30` user tables, schema `EcuLayer.xsd v2.0.6` / `EcuLayerIdentification.xsd v1.0.0`) is the **complete protocol-layer database** encoding every ECU's diagnostic messaging, frame layouts, data conversions, and D-PDU API communication parameters.

| Table | ~Rows | Key Columns | Role |
| :--- | ---: | :--- | :--- |
| `ECUVER` | 37,129 | `ECUVEID`, `ECUVEECUNAME`, `ECUVEMNEMONAME`, `ECUVEFILENAME`, `ECUVEDEFMODE` | ECU variant registry (e.g., `CDPL_UDS_HELLA_B78_V1` → `CDPL_UDS_HELLA_V1.xml`). |
| `SERVICE` | 11,760 | `SERID`, `SERSNAME`, `SERLNAME`, `SERDESCRIPTION` | Diagnostic service groups (`SDS`, `RDBLID`, `RDBI`, `SRBLID`, `REQDWN`, `RDSDTC`, ...). |
| `SERVUNIT` | 104,233 | `SERUNID`, `SERID`, `SERUNSNAME`, `SERUNTYPE`, `SERUNFRAMETYPE`, `SERUNSECURED`, `SERUN*CYCLES` | Concrete service units (e.g., `RDBLID_LID_A0_020304`, `DIAG`, `DEFAULT`), including security flag and timing cycles. |
| `SERVUNITFRAME` | — | `SERUNFRID`, `SERUNID`, `SERUNFRTYID`, `SERUNFRDESCRIPTION` | Request, positive response, and negative response frames per `SERVUNIT`. |
| `I_SERPAR` | — | `SERUNFRID`, `PARID`, `BLOID`, `CRCID`, `MAPID`, `DYNID`, `ISPBYTEPOS`, `PARTYID`, `ISPVALUE`, `ISPNUMBER` | Maps parameters, repeating `BLOCK`s, `DYNAMICBLOCK`s, `MAPPED` LIDs, and `CRC`s onto exact byte positions in a frame. |
| `PARAM` | 221,942 | `PARID`, `DATTYID`, `PARSNAME`, `PARLNAME`, `PARENCODING`, `PARTYPE`, `PARBASEENCODING`, `PARINTERNALENCODING`, `PARPHYSICALENCODING`, `PARCOMPUTMETHOD` | Protocol parameter definitions (encodings: `HEXA`, `UNM`, `INT`, `ASCII`, `BCD`, etc.). |
| `ADDDATA` | — | `PARID`, `ADDBYTELENGTH`, `ADDBYTEORDER`, `ADDBITLENGTH`, `ADDBITCONDENSED`, `ADDMINLENGTH`, `ADDMAXLENGTH`, `ADDTERMINATION` | Exact bit/byte length, endianness (`ADDBYTEORDER`), and bit-mask/condensation rules. |
| `CONVFORM` | 48,510 | `CONID`, `PARID`, `CONTYID`, `CONFACTOR`, `CONOFFSET`, `CONFORMULA`, `CONUNIT`, `CONPARAMVALUE` | Physical scaling (`y = factor * x + offset` or expression `CONFORMULA`) and engineering unit (`minute`, `°C`, `rpm`, `bar`, ...). |
| `STATES` | 576,253 | `STAID`, `PARID`, `STATYID`, `STASNAME`, `STALNAME`, `STAVALUE`, `STAMINVALUE`, `STAMAXVALUE`, `STAGROUPNAME` | Discrete enum/range mappings (e.g., `0x00` → `TEMPSCOMM_00` / "Moins de 5 minutes"). |
| `BLOCK` / `DYNAMICBLOCK` / `CRC` / `MAPPED` | — | `BLOBYTEPOS`, `BLOMINOCCURS`, `BLOMAXOCCURS`, `DYNKEYNAME`, `CRCPOLYNOM`, `MAPLID` | Structured/repeating PDU blocks, dynamic key-switched subframes, and CRC polynomials. |
| `PDURESOURCE` / `COMPARAM` / `I_COMPARAM` | 2,788 | `MODULE` (`PASSTHRU_XS_2G`), `PROTOCOL` (`ISO_14230_3_on_ISO_15765_2`), `SHORTNAME` (`CP_P3Phys`, ...), `COMPARAMVALUE` | ISO 22900-2 D-PDU API bus/protocol/timing/addressing parameters per service unit. |
| `RECO` / `IDENTIF` / `MNEMORECO` | 35,604 | `ECUNAME`, `VARIANTENAME`, `REQUESTINITFRAME`, `ANSWEROKINITFRAME`, `REQUESTRECOFRAME`, `ANSWEROKRECOFRAME`, `ANSWERKORECOFRAME` | Raw hex recognition frames! E.g., `AAS_A51_V1`: Init `10C0`→`50C0`, Reco `2180`→`6180` (KO: `7F21`). |

### 2.3 `/AWRoot/dtrd/comm/data/GPC.FDB` (491 MB — Generic Presentation & Configuration Database)

`GPC.FDB` (`514,306,048` bytes, `125,563` pages, `67` user tables, schema `GpcTool.xsd v1.0.0` / `GpcVeh.xsd v1.8.0`) is the **application/UI-layer database** that binds `DSD.FDB` protocol mnemonics to screens, DTC catalogs, actuator test state machines, telecoding screens, and `Cal*.dll` plugins.

| Domain | Key Tables | ~Rows | Purpose |
| :--- | :--- | ---: | :--- |
| **DTC / Faults** | `DTC`, `FAULT`, `DTCPROPERTY`, `DTCPROPERTYVALUE`, `DTCFILTER`, `I_ECUDTC`, `I_ECUFAU`, `I_DTCPRO` | 217,290 `DTC`<br>2,542 `FAULT` | Fault code definitions (`DTCCODE`, `DTCLABEL` → `@P39808-POLUXDATA`, `DTCHELP`), freeze-frame screen links (`SCRID`), and status/origin properties. |
| **Live Data & ID Screens** | `SCREEN`, `PARAM`, `DISCVAL`, `I_SCRPAR`, `I_PARDIS` | 46,130 `SCREEN`<br>73,550 `PARAM` | Defines screens (`IDENTIFICATION`, `MESUREPARAMETRE1`, `DEH_VARCONTEXTE`), parameter ordering (`PARPOS`), refresh rates, min/max bounds, discrete value labels, and thesaurus IDs. |
| **Actuator Tests (`TAM*`)** | `TAM`, `TAMCTRL`, `TAMSCN`, `TAMSCR`, `TAMSERV`, `TAMSTEP`, `TAMPARAM`, `TAMSTATUSDISCVAL`, `I_ECUTAM`, `I_CTRLSERV`, `I_SCNSTEP` | 33,044 `TAM`<br>91,107 `TAMSERV` | Full declarative actuator test state machines: `TAMTYPE` (`ON_OFF`, etc.), `MAXDURATION`, `MINTIMEBEFORERESTART`, `TAMSERV` roles (`ACTUATE` → `SRBLID`/`SRBLID_CONSIGNE`, `GET_STATUS` → `SRBLIDST`), step sequences, and status enums. |
| **Telecoding (`TPM*`)** | `TPMSCREEN`, `PARAMTPM`, `COMBPARAMTPM`, `I_TPMSCRPAR`, `I_PARAMTPM`, `TELEENTRY`, `TLCDENTRY`, `TLCHENTRY`, `PARSERAV` | 11,222 `TPMSCREEN`<br>3,534 `PARAMTPM` | Telecoding screens (`EST_SECURITAIRE_SCREEN`, `TELECODAGES`), parameter class/type/mode (`NUMERIC`/`STATE`, `READ`/`READWRITE`, `PARTPMSECURED`, `PARTPMIMPOSEDVALUE`), and read/write service bindings. |
| **ECU Recognition & Plugins** | `RECO`, `ASKIDENT`, `FUNC`, `I_ECUFUN`, `MNEMO`, `EQUI`, `INCLUDE` | 90,248 `RECO` | Maps ECU variants (`VSM_DPE_V1`) to recognition frames, mnemonics (`EQUI`: ACTIA vs OEM mnemonic), and exported `Cal<ECUTYID>.dll` functions (`FUNC.FUNCNAME` + `FUNCID`). |
| **Physical / Bus** | `COMPARAM`, `CONNECTOR`, `CONNECTORPIN`, `I_PHYCON`, `I_FAMPRO` | 67 `CONNECTOR` | OBD-II pin mappings (`OBD_PSA`) and CAN/DoIP `COMPARAM` schema (`CP_CANPHYSREQID`, `CP_CANRESPUSDTID`, `CP_DOIPLOGICALECUADDRESS`, `CP_P2MAX`, `CP_P6MAX`). |

### 2.4 Database XML Catalogs (`/AWRoot/dtrd/database/*.xml` & `database/xml/*.xml`)

| File | Size | Purpose & Structure |
| :--- | ---: | :--- |
| `ADEE.xml` | 20 KB | Maps symptom/complaint codes (`id="1_1_NA"`, `"2_1_0"`) to thesaurus expressions (`@P31812-POLUXDATA@T:@\n@T-@P17978-POLUXDATA`) for guided fault finding (ADEE). |
| `Made_In.xml` | 8 KB | ISO-2 country code lookup table (`id="FR"`, `designationFR`, `designationEN`). |
| `xml/Swap.xml` | 5 KB | Maps commercial vehicle names (`C3 (A51)`, `DS3`, `207_`, `208_`, `C4`) to internal PSA project codes (`A51`, `A55`, `A7x`, `A9`, `B5A`). |
| `xml/contextualisation.xml` | 201 KB | Maps each ECU name (`AAS`, `AAS_UDS`, `VSM`, `TCM`, ...) and vehicle project code (`T7`, `B78`, ...) to its variant selection script (`<path>Vehicle\B78\AAS\AAS_UDS</path><filename>B78_AAS_AAS_UDS_VARIANTE_CALCULATEUR.s</filename>`). |
| `xml/Recherche_Data.xml` | 591 KB | 13,141-line catalog of DPF/FAP additive calculation parameters per `(Vehicle, FamilleCylindree, BoiteVitesse, Ecu, OPR)`: `SID_LECT_Masse` (`0x21`), `LID_LECT_Masse` (`D1`), byte position/length/scale/endianness, `VolumeAdditifInitial`, `DensiteMatiereActive`, `ConsommationNominale`. |

---

## 3. Diagnostic Decision Trees, Translations, XSL, ASC & Templates

### 3.1 Diagnostic Tree Format (`/AWRoot/dtrd/tree/**/*.s`)

All diagnostic workflows live in `/AWRoot/dtrd/tree/`:
- **Root scripts (45 `.s` files)**: startup (`Menu0000.s`, `script_commonStartup.s`, `script_startSupervisor.s`), VCI & VIN detection (`script_check_vci.s`, `script_vinandprotocol.s`, `script_automatic_vehicle_detection.s`), session launch (`script_openvehicle.s`, `tree_launchDiagnostic.s`), and telecoding wrappers (`script_automatic_telecoding*.s`).
- **Functional modules**: `Diagnostic/`, `Maintenance/`, `Measure/`, `Mechanic/`, `PVN/`, `Campaign/`, `CheckUpClim/`, `DiagPR/`, `TeleXX*/`, `util/`.
- **Vehicle & ECU trees**:
  - `tree/Vehicle/` (**71 vehicle project directories**: `A51`, `A55`, `A55P`, `A58`, `A7`, `A9`, `B5`, `B7`, `B78`, `B8`, `B9`, `T7`, `X7`, ..., plus `gen/` shared helpers and `menu_tgref.s`). Each vehicle contains ECU family subdirectories (`AAS`, `ABRASR`, `AIRBAG`, `BMF`, `INJ`, `CLIM`, ...) with `script_reco_<FAM>.s` and per-ECU subdirectories (e.g., `Vehicle/A51/INJ/EDC16C3/`, `Vehicle/B78/BMF/BSI2010/`).
  - `tree/Family/` (**64 generic ECU family directories**: `AAS`, `ABRASR`, `AIRBAG`, `BMF`, `BOITEVIT`, `CLIM`, `INJ`, ...) shared across modern UDS/EMP2 vehicles.

**Syntax**: `.s` files are **ACTIA IPSA SGML/XML-like flowcharts** (`<!DOCTYPE Tree SYSTEM "IPSA.dtd">`). Note that numeric attributes on older `ime2`-generated files are **unquoted** (`posc=5 posl=1 destc=5 destl=3 ident=12`), whereas newer `fr.actia.flowchart.editor` files quote some attributes (`destc="27"`). Nodes are placed on a 2D grid `(posc, posl)` and linked by coordinates `(destc, destl)` or `(destyesc, destyesl)` / `(destnoc, destnol)`.

#### Concrete Sample Snippets

**1. Global Test (`tree/Vehicle/menu_tgref.s`)**:
```xml
<DiagScreen posc=5 posl=25 destc=1 destl=27 ident=73>
  <GlobalTestScr Printable="NO" Interactive="YES" ShowECULabel="YES"
                 NextBtn="NO" GraphBtn="NO" RefreshBtn="YES" Source="ContextData">
    <ScreenTitle><LabelContent><Paragraph>
      <ThesauRequest>@P30526-POLUXDATA</ThesauRequest>
    </Paragraph></LabelContent></ScreenTitle>
    <CustomDTCHandling ReadType="Display" ShowUnknown="YES">
      <FFHandling ReadType="Display" FFPresenceDisplay="NO" FFListDisplay="YES"/>
      <DTCPresenceDisplay DTCCount="YES" Highlight="NO" Icon="NO"/>
      <DTCListDisplay Code="YES" Label="YES" StatusIcon="NO" StatusLabel="NO"/>
    </CustomDTCHandling>
  </GlobalTestScr>
</DiagScreen>
```
*Runtime behavior*: Reads the vehicle's ECU family list from `REF_FAM_VEH.FDB`, invokes each family's `script_reco_<FAM>.s` to identify the ECU variant (using `DSD.FDB` `RECO` frames), and queries DTCs + freeze frames (`FFHandling`).

**2. Fault Reading (`tree/Vehicle/B78/BMF/BSI2010/B78_BSI2010_lecture_defauts.s`)**:
```xml
<Start posc=3 posl=2 destc=7 destl=11 ident=250>
  <FlowchartRole><Role value="FAULT_READING"/></FlowchartRole>
  <FlowchartCategory type="@P10511-POLUXDATA" description="lecture des défauts"/>
</Start>
<DiagScreen posc=7 posl=11 destc=33 destl=4 ident=1255>
  <ReadDTCScr Monitor="NO" ShowUnknown="YES">
    <ScreenTitle><LabelContent><Paragraph>
      <ThesauRequest>@P15579-POLUXDATA</ThesauRequest>
    </Paragraph></LabelContent></ScreenTitle>
    <ClearDTCOverload FileName="B78_effdef.s">
      <FilePath path="Vehicle\B78\BMF\BSI2010"/>
    </ClearDTCOverload>
  </ReadDTCScr>
</DiagScreen>
```

**3. Live Parameter Reading (`tree/Vehicle/A51/INJ/EDC16C3/A51_EDC16C3_mesures_parametres_standard.s`)**:
```xml
<DiagScreen posc=23 posl=15 destc=37 destl=4 ident=1256>
  <ReadECUDataScr ScreenName="MESUREPARAMETRE1" GraphBtn="NO" FilterFlag="NO"/>
</DiagScreen>
```
*Mapping*: `ScreenName="MESUREPARAMETRE1"` resolves in `GPC.FDB` (`SCREEN` → `I_SCRPAR` → `PARAM`) to the list of parameter mnemonics, which resolve in `DSD.FDB` (`PARAM`, `I_SERPAR`, `SERVUNIT`, `CONVFORM`, `STATES`) to exact UDS/KWP2000 read frames and scaling formulas.

**4. Actuator Tests (`tree/Vehicle/A51/INJ/EDC16C3/A51_EDC16C3_test_des_actionneurs.s`)**:
```xml
<DiagScreen posc=15 posl=29 destc=37 destl=4 ident=1382>
  <ActuatorTestScr Name="Screen_REGULDEBITCARBURANT" NextBtn="NO" EnableBackJumps="DEFAULT"/>
</DiagScreen>
```
*Mapping*: `Name="Screen_REGULDEBITCARBURANT"` resolves in `GPC.FDB` (`TAM` → `I_ECUTAM` → `TAMSCN`/`TAMCTRL`/`TAMSERV`) to the start/status/stop service calls (`SRBLID`, `SRBLIDST`) in `DSD.FDB`.

**5. Telecoding (`tree/Vehicle/A51/INJ/EDC16C3/A51_EDC16C3_telecodage_manuel.s` + `comm/XMLTLCD/A51_EDC16C3.xml`)**:
```xml
<Act posc=37 posl=17 destc=37 destl=26 ident=65>
  <MathAndLogic>
    <Assignment>
      <Source><ASCIIString value="$VEHNAME$A51$ECUNAME$EDC16C3$TLCDNAME$TELECODAGEEDC16_R234_0301"/></Source>
      <Destination><TextBuffer name="INAPPR"/></Destination>
    </Assignment>
  </MathAndLogic>
  <ECUCommunication>
    <ECUFunctionCall name="TELECODAGE_GEN">
      <TextBuffer name="INAPPR"/>
      <Destination><TextBuffer name="OUTPUT"/></Destination>
    </ECUFunctionCall>
  </ECUCommunication>
</Act>
```
`TELECODAGE_GEN` loads `/AWRoot/dtrd/comm/XMLTLCD/A51_EDC16C3.xml` (472 XML files in `XMLTLCD/`):
```xml
<Screen Name="TELECODAGEEDC16_R234_RB18" TitleRead="@P32742-POLUXDATA" TypeOfGUI="STANDARD_GUI">
  <Telecoding>
    <TlcdParameterGroup>
      <Read Service="RDBLID" SubService="RDBLID_LID_A0_020304"/>
      <Write Service="REQDWN" SubService="REQDWN_LID_A0_R234_RB18"/>
      <TlcdParameterList>
        <TlcdParameter Impose="true" ImposedValue="00" Mode="None" Name="CONFIG_PARAIN1"/>
        <TlcdParameter Impose="false" Mode="ReadWrite" Name="CFG_000_CONFIG_BOITE_DE_VITESSES_W03_temp"/>
        <TlcdParameter Impose="true" ImposedValue="000000" Mode="None" Name="CONFIG_SIGN" SignatureData="true"/>
        <TlcdParameter Impose="true" Mode="None" Name="CRCA0RB18"/>
      </TlcdParameterList>
    </TlcdParameterGroup>
  </Telecoding>
</Screen>
```

### 3.2 Translation System (`/AWRoot/dtrd/trans/*.DU8`)

- **Inventory**: 290 `.DU8` files = **11 dictionaries** (`POLUXDATA`, `POLUXVEH`, `POLUXXPERT`, `POLUXPORT`, `POLUXMES`, `POLUXSPV`, `VEHMNT`, `LAUNCHER`, `ENGINE`, `DBMMI`, `AWMMI`) across **26–27 locales** (`en_GB`, `fr_FR`, `de_DE`, `es_ES`, `it_IT`, `pt_PT`, `pt_BR`, `nl_NL`, `pl_PL`, `ru_RU`, `zh_CN`, `ja_JP`, `ko_KR`, `ar_AE`, `tr_TR`, `cs_CZ`, `da_DK`, `el_GR`, `es_AR`, `fa_IR`, `fi_FI`, `hr_HR`, `hu_HU`, `ro_RO`, `sl_SI`, `sv_SE`, plus `iw_IL` for `POLUXDATA`/`POLUXVEH`).
- **Binary `.DU8` Format (100% reverse-engineered)**:
  - `0x00..0x03`: Magic `0x23142314` (`14 23 14 23` little-endian)
  - `0x04..0x07`: `table_offset` = `uint32(100)` (`0x64`)
  - `0x08..0x0B`: `pool_offset` = `uint32(100 + count * 4)`
  - `0x0C..0x0F`: `count` = `uint32` number of offset entries (e.g., `142` in `DBMMIen_GB.DU8`, `58,266` in `POLUXDATAen_GB.DU8`)
  - `0x10..0x63`: 84 reserved zero bytes
  - `0x64..(pool_offset-1)`: `count` × `uint32` little-endian byte offsets (1-indexed; entry `i` spans `offsets[i] .. offsets[i+1]`, UTF-8 encoded, **not** null-terminated).
- **Token Syntax**:
  - `@P<id>-<DICO>` / `@F<id>-<DICO>`: lookup string `id` in `<DICO><locale>.DU8` (e.g., `@P31801-POLUXDATA` → `"Lighting or signalling lamps remaining on"`).
  - `@T<text>`: literal untranslated text; `@O<text>`: OEM/brand literal; `@\n`: newline; `@\*`: space; `*1`, `*2`: positional parameter placeholders.

### 3.3 Supporting Data Directories (`xml/`, `xsl/`, `asc/`, `template/`)

- **`/AWRoot/dtrd/xml/`**: `correspondence_campaign.xml` (18.5 KB) + `campaign/` — maps recall campaign XML actions to `tree/Campaign/act/*.s` flowcharts and input/output runtime buffers.
- **`/AWRoot/dtrd/xsl/`**: 11 XSLT 1.0 stylesheets (`FaultLogHTML.xsl`, `FaultLogCSV.xsl`, `Tlcd.xsl`, `VciGtReport.xsl`, `CampaignReport.xsl`, `CheckUpClim.xsl`, `DcuReport.xsl`, `PvnReport.xsl`, `TestBattery.xsl`, `NvpReportTransform.xsl`, `Rapport_campaign.xsl`) transforming session XML reports into HTML/CSV/print outputs.
- **`/AWRoot/dtrd/asc/`**: 534 CSV-like time-voltage reference waveform files (`*.asc` and `*.crv`, e.g., `ABS1.asc`, `CAN1.asc`, `apm8.crv`) with `time_sec,voltage` pairs for the oscilloscope module (`MEASURE.FDB`).
- **`/AWRoot/dtrd/template/`**: `infopds.xml` (workshop/session XML template) and `SPPBox_Labels/` (`NOVA4_TT`, `ZEBRA_TT` thermal label templates for replacement ECU preparation).

---

## 4. ECU Communication Plugins (`/AWRoot/dtrd/comm/`)

### 4.1 Inventory & Architecture

`/AWRoot/dtrd/comm/` contains **532 `Cal*.dll` files** (`Cal10.dll` through `Cal500+`, ranging from ~31 KB to ~565 KB, compiled with MSVC 8.0 / `MSVCR80.dll`), plus **5 core runtime DLLs** and configuration files:

| File | Size | Role & Key Exports |
| :--- | ---: | :--- |
| **`DLL_PGP.dll`** | 2.4 MB | Core *Programme Générique Principal* (PGP) framework imported by every `Cal*.dll`. Bridges `COMMVEH32.dll`, `DTCDataLib_vc80.dll`, `ECUDataWriteContextLib_vc80.dll`, `ECUActuatorCommunicationLib_vc80.dll`, and `xerces-c_2_8_PGP.dll`. Exports `Act_Mess`, `BodyAndOBDDTCFormater`, `BodyAndOBDUDSDTCFormater`, `CCCP*`, `CReadFaultFrame`, `C_ActuatorTest`, `C_BackupParameterManager`. |
| **`ConvertGenericLib_vc80.dll`** | 128 KB | Standalone raw ↔ physical conversion engine (`API_RawToConvertedData`, `API_ConvertedDataToRaw`, `API_GetIntervalList`, `API_GetParamValueFormat`). |
| **`EPD_vc80.dll`** | 212 KB | Engine Pressure Diagnostics test code evaluator (`fnGetCodeForEPDCompTestII`, `fnGetCodeForEPDHighPressureTest`, `fnGetCodeForEPDRunUpTest`). |
| **`Walt_vc80.dll`** | 39 KB | Security/seed-key or coding calculator for PSA diesel/Euro6 ECUs (`fnGetCodeForDV6C`, `fnGetCodeForDV6D`, `fnGetCodeForEURO6`). |
| **`xerces-c_2_8_PGP.dll`** | — | Apache Xerces-C 2.8 XML parser used by `DLL_PGP.dll` to parse `XMLTLCD/*.xml` and D-PDU descriptors. |
| **`ConfPgp.ini`** | 780 B | Master PGP config: `DICO=DIAGBOX`, `MDD=MDDODX`, `MPMFlowVersion=ClassCOM`, `TPMXMLPATH=..\..\..\dtrd\comm\XMLTLCD\`, `TRAMEGENSERVICE=RECUID;RDBLID;RDBI;SRBLID;RDBBO;RCDBO;RCDBI`. |
| **`data/PDUDescriptor_File_CAN_CORE_XS.xml`** | 3 KB | ISO 22900-2 D-PDU API descriptor for `CoreXS_5H502` (`ISO_11898_2_DWCAN`, `ISO_14230_3_on_ISO_15765_2`, 500 kbps, `CP_CanPhysReqId=0x6A8`, `CP_CanRespUSDTId=0x688`, `CP_TesterPresentMessage=3E`, `CP_P2Max=100ms`, `CP_P2Star=6000ms`). |
| **`data/BSI.INI` & `LISTEINI.INI`** | 17 KB | Legacy BSI/BSM/BSR/COM2000 LID byte-type layouts (`A0`, `B0`, `C0`, `D0`, `83`). |
| **`data/CodesDIAG.xml`** | 17 KB | Bit-position map (`Octet`/`Bit`) for legacy BSI/K-Line diagnostic presence codes (`CodesDIAG`). |

### 4.2 What `Cal*.dll` Actually Do

Every `Cal<ECUTYID>.dll` imports only `COMMVEH32.dll`, `DLL_PGP.dll`, `MSVCR80.dll`, `MSVCP80.dll`, and `KERNEL32.dll`. Its exported C symbols follow the naming convention **`<FUNCNAME><FUNCID>`**, matching `GPC.FDB`'s `FUNC` (`FUNCNAME`, `FUNCID`) and `I_ECUFUN` (`ECUTYID`, `FUNCID`) tables:

- **Generic PGP wrappers** (present in almost every `Cal*.dll`, delegating to `DLL_PGP.dll` + `DSD.FDB`/`GPC.FDB`):
  - Session lifecycle: `OPEN_COMM214`, `CLOSE_COMM215`, `INITDIAG51`, `FINDIAG52`, `ISPROTOCOLCAN151`, `CHECK_SERVICE162`
  - Generic frame/data execution: `TRAMEGEN56`, `APPGEN61`, `APPGEN_RAW152`, `APPGEN_ROUTINE62`, `APPGEN_ECURESET64`, `DATAWRITE143`, `GET_PARAM_TYPE239`
  - Identification & DTCs: `LECTUREZI53`, `LECTUREZIFLASH139`, `LECTDEF67`, `LECTDEFECU26`, `EFFDEF22`, `EFFDEFGLOBAL2929`, `VARCONTEXTE71`
  - Actuator tests & Telecoding: `TA_GEN142`, `TAM_MCC_GEN140`, `TLCD_DLPR128`
- **ECU-specific procedural logic** (compiled C++ routines for complex multi-step operations, seed-key transforms, or custom telecoding hooks):
  - Security access: `GET_SEED132` / `SEND_KEY133`, `GET_SEED1350` / `SEND_KEY1351`, `SPEC_POST_GETSEED197`, `SPEC_PRE_SENDKEY198`, `DEVEROUILLAGE2724`, `DEVERBSI1086`
  - ECU-specific service hooks: `SPEC_PRE_INITDIAG_MESS`, `SPEC_INITDIAG_MESS`, `SPEC_TRAME_MESS`, `SPEC_TLCD_DLPR1272`, `SPEC_TLCDDLPR_MULTILID1394`
  - Domain procedures: e.g., `CALCULFAP12220` / `MAINT_AUTONOMIE4367` (DPF/FAP additive math in `Cal109.dll` for EDC16), `FORCAGE_JAUGE_CARB1078` / `CODEDIAG65` / `FILTRAGETABSI1119` (BSI procedures in `Cal113.dll`), `DESCRIPTOREDC1140`, `ULPCONV183` (flash file conversion).

**Key takeaway**: Over 85–90% of diagnostic functionality (ECU recognition, live parameters, DTC reading/clearing, actuator tests, and standard telecoding) is **purely data-driven** from `DSD.FDB`, `GPC.FDB`, and `XMLTLCD/*.xml`. The `Cal*.dll` files are thin generated dispatchers around `DLL_PGP.dll`, with only a small subset containing ECU-specific seed-key algorithms or specialized maintenance math.

---

## 5. Clean-Room Data Pipeline Design (Cross-Platform App)

To load and execute PSA/Stellantis diagnostics cleanly on Linux, macOS, and Windows without Firebird 2.5, Windows DLLs, or proprietary runtimes, we can build an offline **Compiler/ETL Pipeline** that converts user-supplied DiagBox data into a compact, indexed, cross-platform **Diagnostic Pack** (SQLite + MessagePack/JSON + normalized flowcharts):

```mermaid
flowchart LR
    subgraph Input["User-Supplied DiagBox Data (Read-Only)"]
        FDB["Firebird 2.5 .FDB<br/>(PORTAL, REF_FAM_VEH, DSD, GPC, JDD, ...)"]
        DU8["trans/*.DU8"]
        TREE["tree/**/*.s"]
        TLCD["comm/XMLTLCD/*.xml"]
    end

    subgraph ETL["Offline Clean-Room Converter (Python / Rust)"]
        P1["Firebird ODS 11.2 Reader<br/>(or firebirdsql/isql)"]
        P2[".DU8 Binary Decoder"]
        P3["IPSA SGML -> JSON/AST<br/>Flowchart Compiler"]
        P4["XMLTLCD Normalizer"]
    end

    subgraph Pack["Cross-Platform Diagnostic Pack"]
        SQL["diag_catalog.sqlite<br/>Vehicles, ECUs, Services, Frames,<br/>Params, Scaling, DTCs, Actuators"]
        I18N["i18n_<locale>.sqlite / .bin<br/>Indexed UTF-8 Strings"]
        AST["trees.pack (zstd)<br/>Normalized Flowchart ASTs"]
    end

    subgraph Runtime["Cross-Platform Diagnostic App (Rust / Tauri / Web)"]
        ENG["Generic Protocol Engine<br/>(UDS / KWP2000 / PSA2000 / ISO-TP)"]
        UI["Dynamic UI Renderer<br/>Global Test, DTC, Live Data, Actuators, Telecoding"]
        VCI["VCI Abstraction<br/>(SocketCAN / J2534 / ELM327 / Evolution XS)"]
    end

    FDB --> P1 --> SQL
    DU8 --> P2 --> I18N
    TREE --> P3 --> AST
    TLCD --> P4 --> SQL
    SQL --> ENG
    AST --> UI
    I18N --> UI
    ENG <--> VCI
```

### Pipeline Stages

1. **Firebird ODS 11.2 Extraction → Normalized SQLite (`diag_catalog.sqlite`)**:
   - Read `PORTAL.FDB` + `REF_FAM_VEH.FDB` → `vehicles`, `models`, `architectures`, `vehicle_ecu_families` tables.
   - Read `DSD.FDB` → `ecu_variants`, `services`, `service_units`, `frames`, `frame_params` (with pre-resolved byte/bit offsets, endianness, lengths), `conv_formulas`, `states`, `comparams`, `reco_frames`.
   - Read `GPC.FDB` → `dtcs`, `screens`, `screen_params`, `actuators` (`TAM*` flattened into JSON step state machines), `telecoding_screens`, `obd_connectors`.
   - Ingest `comm/XMLTLCD/*.xml` into `telecoding_screens` so both `GPC.FDB` (`TPMSCREEN`) and `XMLTLCD` share one unified telecoding schema.
   - **Size optimization**: Deduplicating repeated strings/states and dropping Firebird B-tree slack compresses the ~940 MB of `.FDB` files to **~80–120 MB** in SQLite (or ~35 MB zstd-compressed).
2. **`.DU8` Dictionary Extractor → Per-Locale String Store**:
   - Parse the 100-byte header + `uint32[]` offset table directly in ~20 lines of Rust/Python.
   - Store `(dict_name, id) -> utf8_text` per locale; resolve `@P<id>-<DICO>`, `@F<id>-<DICO>`, `@T`, `@O`, `@\n`, and `*1`/`*2` placeholders at render time.
3. **IPSA `.s` Flowchart Compiler → Safe AST**:
   - Use a forgiving SGML/attribute-quoting preprocessor (quoting bare `posc=5` tokens) to parse `.s` files into a typed graph AST (`Start`, `End`, `MenuScreen`, `MsgScreen`, `DiagScreen`, `Test`, `Switch`, `Act`, `SubTree`).
   - Map declarative `<DiagScreen>` nodes (`GlobalTestScr`, `ReadDTCScr`, `ReadECUDataScr`, `ActuatorTestScr`) directly to native app views powered by `diag_catalog.sqlite`.
   - Map standard `<ECUFunctionCall>` verbs (`INITDIAG`, `LECTDEF`, `EFFDEF`, `TRAMEGEN`, `TA_GEN`, `TELECODAGE_GEN`, `TLCD_DLPR`) to our clean-room generic protocol engine; flag ECU-specific `Cal*.dll` hooks (such as proprietary seed-key algorithms or custom maintenance math) for explicit, clean-room re-implementation where needed.
4. **Generic Protocol Engine (No `Cal*.dll` Required for Core Diagnostics)**:
   - Uses `DSD.FDB`'s `COMPARAM` (`ISO_14230_3_on_ISO_15765_2`, CAN req/resp IDs, P2/P2*, TesterPresent) to configure the VCI transport (SocketCAN, J2534, or Actia Evolution XS).
   - Executes `RECO` init/identification frames to auto-detect `ECUVEID`.
   - Encodes/decodes all UDS (`0x22`, `0x2E`, `0x19`, `0x14`, `0x2F`, `0x31`) and KWP2000/PSA2000 (`0x21`, `0x3B`, `0x17`/`0x18`, `0x14`, `0x30`, `0x31`) frames directly from `DSD.FDB`'s `SERVUNIT` + `I_SERPAR` + `ADDDATA` + `CONVFORM` + `STATES` tables.
