//! XML parsers for DiagBox & PP2000 metadata catalogs:
//! - `EURO5_MDF_Tool.xml` (ISO 22900-2 D-PDU API protocols & pin multiplexers)
//! - `CodesDIAG.xml` (VAN BSI presence bitmasks)
//! - `XMLTLCD/*.xml` (telecoding screen layouts & read/write services)
//! - `Swap.xml` (commercial vehicle name -> PSA internal project code)
//! - `Made_In.xml` (ISO-2 country designations)

use crate::DataError;
use quick_xml::events::{BytesStart, Event};
use quick_xml::Reader;
use serde::{Deserialize, Serialize};
use std::collections::BTreeMap;

/// Parsed `EURO5_MDF_Tool.xml` protocol and pin multiplexer catalog.
#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
pub struct Euro5Mdf {
    pub protocols: Vec<MdfProtocol>,
    pub pin_muxes: Vec<MdfPinMux>,
    pub comparams: Vec<MdfComParam>,
}

/// Protocol definition from `EURO5_MDF_Tool.xml`.
#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
pub struct MdfProtocol {
    pub id: Option<String>,
    pub short_name: String,
    pub description: Option<String>,
    pub bus_type: Option<String>,
    pub baudrate: Option<u32>,
    pub sample_point: Option<f64>,
}

/// Pin multiplexer entry from `EURO5_MDF_Tool.xml`.
#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
pub struct MdfPinMux {
    pub short_name: String,
    pub bus_type: Option<String>,
    pub pin_high: Option<u8>,
    pub pin_low: Option<u8>,
    pub description: Option<String>,
}

/// ComParam entry from `EURO5_MDF_Tool.xml`.
#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
pub struct MdfComParam {
    pub short_name: String,
    pub default_value: Option<String>,
    pub data_type: Option<String>,
}

/// Parsed `CodesDIAG.xml` VAN BSI presence bitmask table.
#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
pub struct CodesDiag {
    pub entries: Vec<CodesDiagEntry>,
}

/// Single ECU family presence bitmask in BSI response frame.
#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
pub struct CodesDiagEntry {
    pub protocol_type: String,
    pub ecu_family: String,
    pub byte_index: u8,
    pub bit_index: u8,
}

impl CodesDiag {
    /// Tests whether the given ECU family is present in a BSI presence frame.
    pub fn is_present(&self, protocol_type: &str, ecu_family: &str, frame: &[u8]) -> Option<bool> {
        let entry = self
            .entries
            .iter()
            .find(|e| e.protocol_type == protocol_type && e.ecu_family == ecu_family)?;
        let byte = *frame.get(entry.byte_index as usize)?;
        Some((byte & (1u8 << entry.bit_index)) != 0)
    }
}

/// Parsed `XMLTLCD/*.xml` telecoding screen layout.
#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
pub struct TelecodingScreen {
    pub name: String,
    pub title_read: Option<String>,
    pub gui_type: Option<String>,
    pub groups: Vec<TlcdParameterGroup>,
}

/// Parameter group inside a telecoding screen (`<TlcdParameterGroup>`).
#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
pub struct TlcdParameterGroup {
    pub read_service: Option<String>,
    pub read_subservice: Option<String>,
    pub write_service: Option<String>,
    pub write_subservice: Option<String>,
    pub parameters: Vec<TlcdParameter>,
}

/// Single telecoding parameter (`<TlcdParameter>`).
#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
pub struct TlcdParameter {
    pub name: String,
    pub mode: String,
    pub impose: bool,
    pub imposed_value: Option<String>,
    pub signature_data: bool,
}

/// Commercial vehicle -> PSA project code mapping from `Swap.xml`.
#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
pub struct VehicleSwapEntry {
    pub commercial_name: String,
    pub project_code: String,
}

/// Country code entry from `Made_In.xml`.
#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
pub struct CountryEntry {
    pub id: String,
    pub designation_fr: Option<String>,
    pub designation_en: Option<String>,
}

fn collect_attrs(e: &BytesStart<'_>) -> Result<BTreeMap<String, String>, DataError> {
    let mut map = BTreeMap::new();
    for attr in e.attributes() {
        let attr = attr?;
        let key = String::from_utf8_lossy(attr.key.as_ref()).into_owned();
        let val = attr.unescape_value()?.into_owned();
        map.insert(key, val);
    }
    Ok(map)
}

/// Parses `EURO5_MDF_Tool.xml` into [`Euro5Mdf`].
pub fn parse_euro5_mdf(xml: &str) -> Result<Euro5Mdf, DataError> {
    let mut reader = Reader::from_str(xml);
    reader.config_mut().trim_text(true);

    let mut mdf = Euro5Mdf {
        protocols: Vec::new(),
        pin_muxes: Vec::new(),
        comparams: Vec::new(),
    };

    #[derive(Clone, Copy, PartialEq, Eq)]
    enum Section {
        None,
        Protocol,
        Pin,
        ComParam,
    }

    let mut section = Section::None;
    let mut cur_tag = String::new();
    let mut cur_proto: Option<MdfProtocol> = None;
    let mut cur_pin: Option<MdfPinMux> = None;
    let mut cur_cp: Option<MdfComParam> = None;

    let mut buf = Vec::new();
    loop {
        match reader.read_event_into(&mut buf)? {
            Event::Start(ref e) => {
                let tag = String::from_utf8_lossy(e.name().as_ref()).into_owned();
                let attrs = collect_attrs(e)?;
                cur_tag = tag.clone();
                match tag.as_str() {
                    "PROTOCOL" => {
                        if !attrs.contains_key("IDREF") {
                            section = Section::Protocol;
                            cur_proto = Some(MdfProtocol {
                                id: attrs.get("ID").or_else(|| attrs.get("EID")).cloned(),
                                short_name: attrs.get("SHORT_NAME").cloned().unwrap_or_default(),
                                description: None,
                                bus_type: attrs.get("BUS_TYPE").cloned(),
                                baudrate: attrs.get("BAUDRATE").and_then(|s| s.parse().ok()),
                                sample_point: attrs.get("SAMPLE_POINT").and_then(|s| s.parse().ok()),
                            });
                        }
                    }
                    "PIN" | "PIN_TYPE" | "RESOURCE" => {
                        if section == Section::None {
                            section = Section::Pin;
                            cur_pin = Some(MdfPinMux {
                                short_name: attrs.get("SHORT_NAME").cloned().unwrap_or_default(),
                                bus_type: attrs.get("BUS_TYPE").cloned(),
                                pin_high: attrs
                                    .get("PIN_HIGH")
                                    .or_else(|| attrs.get("PIN"))
                                    .and_then(|s| s.parse().ok()),
                                pin_low: attrs.get("PIN_LOW").and_then(|s| s.parse().ok()),
                                description: None,
                            });
                        }
                    }
                    "COMPARAM" => {
                        section = Section::ComParam;
                        cur_cp = Some(MdfComParam {
                            short_name: attrs.get("SHORT_NAME").cloned().unwrap_or_default(),
                            default_value: attrs.get("DEFAULT_VALUE").cloned(),
                            data_type: attrs.get("DATA_TYPE").cloned(),
                        });
                    }
                    _ => {}
                }
            }
            Event::Empty(ref e) => {
                let tag = String::from_utf8_lossy(e.name().as_ref()).into_owned();
                let attrs = collect_attrs(e)?;
                if tag == "PROTOCOL" && !attrs.contains_key("IDREF") {
                    let short_name = attrs.get("SHORT_NAME").cloned().unwrap_or_default();
                    if !short_name.is_empty() {
                        mdf.protocols.push(MdfProtocol {
                            id: attrs.get("ID").or_else(|| attrs.get("EID")).cloned(),
                            short_name,
                            description: attrs.get("DESCRIPTION").cloned(),
                            bus_type: attrs.get("BUS_TYPE").cloned(),
                            baudrate: attrs.get("BAUDRATE").and_then(|s| s.parse().ok()),
                            sample_point: attrs.get("SAMPLE_POINT").and_then(|s| s.parse().ok()),
                        });
                    }
                } else if tag == "PIN" || tag == "PIN_TYPE" {
                    mdf.pin_muxes.push(MdfPinMux {
                        short_name: attrs.get("SHORT_NAME").cloned().unwrap_or_default(),
                        bus_type: attrs.get("BUS_TYPE").cloned(),
                        pin_high: attrs
                            .get("PIN_HIGH")
                            .or_else(|| attrs.get("PIN"))
                            .and_then(|s| s.parse().ok()),
                        pin_low: attrs.get("PIN_LOW").and_then(|s| s.parse().ok()),
                        description: attrs.get("DESCRIPTION").cloned(),
                    });
                } else if tag == "COMPARAM" {
                    mdf.comparams.push(MdfComParam {
                        short_name: attrs.get("SHORT_NAME").cloned().unwrap_or_default(),
                        default_value: attrs.get("DEFAULT_VALUE").cloned(),
                        data_type: attrs.get("DATA_TYPE").cloned(),
                    });
                }
            }
            Event::Text(ref t) => {
                let text = t.unescape()?.into_owned();
                if text.is_empty() {
                    continue;
                }
                match section {
                    Section::Protocol => {
                        if let Some(ref mut p) = cur_proto {
                            match cur_tag.as_str() {
                                "SHORT_NAME" => p.short_name = text,
                                "DESCRIPTION" => p.description = Some(text),
                                "BUS_TYPE" | "BUSTYPE" => p.bus_type = Some(text),
                                "BAUDRATE" => p.baudrate = text.parse().ok(),
                                "SAMPLE_POINT" => p.sample_point = text.parse().ok(),
                                _ => {}
                            }
                        }
                    }
                    Section::Pin => {
                        if let Some(ref mut pin) = cur_pin {
                            match cur_tag.as_str() {
                                "SHORT_NAME" => pin.short_name = text,
                                "BUS_TYPE" | "BUSTYPE" => pin.bus_type = Some(text),
                                "PIN_HIGH" | "DLC_PIN_HIGH" | "PIN" => {
                                    pin.pin_high = text.parse().ok()
                                }
                                "PIN_LOW" | "DLC_PIN_LOW" => pin.pin_low = text.parse().ok(),
                                "DESCRIPTION" => pin.description = Some(text),
                                _ => {}
                            }
                        }
                    }
                    Section::ComParam => {
                        if let Some(ref mut cp) = cur_cp {
                            match cur_tag.as_str() {
                                "SHORT_NAME" => cp.short_name = text,
                                "DEFAULT_VALUE" => cp.default_value = Some(text),
                                "DATA_TYPE" => cp.data_type = Some(text),
                                _ => {}
                            }
                        }
                    }
                    Section::None => {}
                }
            }
            Event::End(ref e) => {
                let tag = String::from_utf8_lossy(e.name().as_ref()).into_owned();
                cur_tag.clear();
                match tag.as_str() {
                    "PROTOCOL" => {
                        if let Some(p) = cur_proto.take() {
                            mdf.protocols.push(p);
                        }
                        section = Section::None;
                    }
                    "PIN" | "PIN_TYPE" | "RESOURCE" if section == Section::Pin => {
                        if let Some(p) = cur_pin.take() {
                            mdf.pin_muxes.push(p);
                        }
                        section = Section::None;
                    }
                    "COMPARAM" => {
                        if let Some(cp) = cur_cp.take() {
                            mdf.comparams.push(cp);
                        }
                        section = Section::None;
                    }
                    _ => {}
                }
            }
            Event::Eof => break,
            _ => {}
        }
        buf.clear();
    }

    Ok(mdf)
}

/// Parses `CodesDIAG.xml` (VAN BSI presence bitmasks).
pub fn parse_codes_diag(xml: &str) -> Result<CodesDiag, DataError> {
    let mut reader = Reader::from_str(xml.trim_start_matches('\u{feff}'));
    reader.config_mut().trim_text(true);

    let mut entries = Vec::new();
    let mut cur_proto = String::from("KL");
    let mut cur_family: Option<String> = None;
    let mut cur_octet: Option<u8> = None;
    let mut cur_bit: Option<u8> = None;
    let mut cur_tag = String::new();
    let mut buf = Vec::new();

    loop {
        match reader.read_event_into(&mut buf)? {
            Event::Start(ref e) => {
                let tag = String::from_utf8_lossy(e.name().as_ref()).into_owned();
                let attrs = collect_attrs(e)?;
                cur_tag = tag.clone();
                if let Some(tp) = attrs
                    .get("TypeProtocole")
                    .or_else(|| attrs.get("Protocole"))
                {
                    cur_proto = tp.clone();
                }
                if let (Some(octet), Some(bit)) = (
                    attrs.get("Octet").and_then(|v| v.parse::<u8>().ok()),
                    attrs.get("Bit").and_then(|v| v.parse::<u8>().ok()),
                ) {
                    let family = attrs
                        .get("Famille")
                        .or_else(|| attrs.get("Nom"))
                        .or_else(|| attrs.get("ECU"))
                        .cloned()
                        .unwrap_or(tag);
                    entries.push(CodesDiagEntry {
                        protocol_type: cur_proto.clone(),
                        ecu_family: family,
                        byte_index: octet,
                        bit_index: bit,
                    });
                } else if tag == "Famille" {
                    cur_family = attrs
                        .get("Nom")
                        .or_else(|| attrs.get("Famille"))
                        .cloned();
                    cur_octet = None;
                    cur_bit = None;
                }
            }
            Event::Empty(ref e) => {
                let tag = String::from_utf8_lossy(e.name().as_ref()).into_owned();
                let attrs = collect_attrs(e)?;
                if let Some(tp) = attrs
                    .get("TypeProtocole")
                    .or_else(|| attrs.get("Protocole"))
                {
                    cur_proto = tp.clone();
                }
                if let (Some(octet), Some(bit)) = (
                    attrs.get("Octet").and_then(|v| v.parse::<u8>().ok()),
                    attrs.get("Bit").and_then(|v| v.parse::<u8>().ok()),
                ) {
                    let family = attrs
                        .get("Famille")
                        .or_else(|| attrs.get("Nom"))
                        .or_else(|| attrs.get("ECU"))
                        .cloned()
                        .unwrap_or(tag);
                    entries.push(CodesDiagEntry {
                        protocol_type: cur_proto.clone(),
                        ecu_family: family,
                        byte_index: octet,
                        bit_index: bit,
                    });
                }
            }
            Event::Text(ref t) => {
                if cur_family.is_some() {
                    let text = t.unescape()?.into_owned();
                    match cur_tag.as_str() {
                        "Octet" => cur_octet = text.trim().parse::<u8>().ok(),
                        "Bit" => cur_bit = text.trim().parse::<u8>().ok(),
                        _ => {}
                    }
                }
            }
            Event::End(ref e) => {
                if e.name().as_ref() == b"Famille" {
                    if let (Some(family), Some(octet), Some(bit)) =
                        (cur_family.take(), cur_octet.take(), cur_bit.take())
                    {
                        entries.push(CodesDiagEntry {
                            protocol_type: cur_proto.clone(),
                            ecu_family: family,
                            byte_index: octet,
                            bit_index: bit,
                        });
                    }
                }
                cur_tag.clear();
            }
            Event::Eof => break,
            _ => {}
        }
        buf.clear();
    }

    Ok(CodesDiag { entries })
}

/// Parses a DiagBox `XMLTLCD/*.xml` telecoding screen layout.
pub fn parse_xml_tlcd(xml: &str) -> Result<TelecodingScreen, DataError> {
    let mut reader = Reader::from_str(xml);
    reader.config_mut().trim_text(true);

    let mut screen = TelecodingScreen {
        name: String::new(),
        title_read: None,
        gui_type: None,
        groups: Vec::new(),
    };
    let mut cur_group: Option<TlcdParameterGroup> = None;
    let mut buf = Vec::new();

    loop {
        match reader.read_event_into(&mut buf)? {
            Event::Start(ref e) => {
                let tag = String::from_utf8_lossy(e.name().as_ref()).into_owned();
                let attrs = collect_attrs(e)?;
                match tag.as_str() {
                    "Screen" => {
                        screen.name = attrs.get("Name").cloned().unwrap_or_default();
                        screen.title_read = attrs.get("TitleRead").cloned();
                        screen.gui_type = attrs.get("TypeOfGUI").cloned();
                    }
                    "TlcdParameterGroup" => {
                        cur_group = Some(TlcdParameterGroup {
                            read_service: None,
                            read_subservice: None,
                            write_service: None,
                            write_subservice: None,
                            parameters: Vec::new(),
                        });
                    }
                    "Read" => {
                        if let Some(ref mut g) = cur_group {
                            g.read_service = attrs.get("Service").cloned();
                            g.read_subservice = attrs.get("SubService").cloned();
                        }
                    }
                    "Write" => {
                        if let Some(ref mut g) = cur_group {
                            g.write_service = attrs.get("Service").cloned();
                            g.write_subservice = attrs.get("SubService").cloned();
                        }
                    }
                    "TlcdParameter" => {
                        if let Some(ref mut g) = cur_group {
                            g.parameters.push(parse_tlcd_param(&attrs));
                        }
                    }
                    _ => {}
                }
            }
            Event::Empty(ref e) => {
                let tag = String::from_utf8_lossy(e.name().as_ref()).into_owned();
                let attrs = collect_attrs(e)?;
                match tag.as_str() {
                    "Read" => {
                        if let Some(ref mut g) = cur_group {
                            g.read_service = attrs.get("Service").cloned();
                            g.read_subservice = attrs.get("SubService").cloned();
                        }
                    }
                    "Write" => {
                        if let Some(ref mut g) = cur_group {
                            g.write_service = attrs.get("Service").cloned();
                            g.write_subservice = attrs.get("SubService").cloned();
                        }
                    }
                    "TlcdParameter" => {
                        if let Some(ref mut g) = cur_group {
                            g.parameters.push(parse_tlcd_param(&attrs));
                        }
                    }
                    _ => {}
                }
            }
            Event::End(ref e) => {
                if e.name().as_ref() == b"TlcdParameterGroup" {
                    if let Some(g) = cur_group.take() {
                        screen.groups.push(g);
                    }
                }
            }
            Event::Eof => break,
            _ => {}
        }
        buf.clear();
    }

    Ok(screen)
}

fn parse_tlcd_param(attrs: &BTreeMap<String, String>) -> TlcdParameter {
    TlcdParameter {
        name: attrs.get("Name").cloned().unwrap_or_default(),
        mode: attrs
            .get("Mode")
            .cloned()
            .unwrap_or_else(|| "None".to_owned()),
        impose: attrs
            .get("Impose")
            .map(|v| v.eq_ignore_ascii_case("true"))
            .unwrap_or(false),
        imposed_value: attrs.get("ImposedValue").cloned(),
        signature_data: attrs
            .get("SignatureData")
            .map(|v| v.eq_ignore_ascii_case("true"))
            .unwrap_or(false),
    }
}

/// Parses `Swap.xml` (commercial vehicle name -> internal PSA project code).
pub fn parse_swap_xml(xml: &str) -> Result<Vec<VehicleSwapEntry>, DataError> {
    let mut reader = Reader::from_str(xml.trim_start_matches('\u{feff}'));
    reader.config_mut().trim_text(true);

    let mut entries = Vec::new();
    let mut cur_model_name: Option<String> = None;
    let mut cur_tag = String::new();
    let mut buf = Vec::new();

    loop {
        match reader.read_event_into(&mut buf)? {
            Event::Start(ref e) => {
                let tag = String::from_utf8_lossy(e.name().as_ref()).into_owned();
                let attrs = collect_attrs(e)?;
                cur_tag = tag.clone();
                let commercial = attrs
                    .get("commercial")
                    .or_else(|| attrs.get("Commercial"))
                    .or_else(|| attrs.get("name"))
                    .or_else(|| attrs.get("Name"))
                    .or_else(|| attrs.get("vehicule"))
                    .or_else(|| attrs.get("id"));
                let project = attrs
                    .get("project")
                    .or_else(|| attrs.get("Project"))
                    .or_else(|| attrs.get("code"))
                    .or_else(|| attrs.get("Code"))
                    .or_else(|| attrs.get("value"))
                    .or_else(|| attrs.get("swap"));

                if let (Some(c), Some(p)) = (commercial, project) {
                    entries.push(VehicleSwapEntry {
                        commercial_name: c.clone(),
                        project_code: p.clone(),
                    });
                } else if tag == "ModelName" {
                    cur_model_name = commercial.cloned();
                }
            }
            Event::Empty(ref e) => {
                let attrs = collect_attrs(e)?;
                let commercial = attrs
                    .get("commercial")
                    .or_else(|| attrs.get("Commercial"))
                    .or_else(|| attrs.get("name"))
                    .or_else(|| attrs.get("Name"))
                    .or_else(|| attrs.get("vehicule"))
                    .or_else(|| attrs.get("id"));
                let project = attrs
                    .get("project")
                    .or_else(|| attrs.get("Project"))
                    .or_else(|| attrs.get("code"))
                    .or_else(|| attrs.get("Code"))
                    .or_else(|| attrs.get("value"))
                    .or_else(|| attrs.get("swap"));

                if let (Some(c), Some(p)) = (commercial, project) {
                    entries.push(VehicleSwapEntry {
                        commercial_name: c.clone(),
                        project_code: p.clone(),
                    });
                }
            }
            Event::Text(ref t) => {
                if cur_tag == "Veh_Name" {
                    if let Some(ref model_name) = cur_model_name {
                        let proj = t.unescape()?.trim().to_string();
                        if !proj.is_empty() {
                            entries.push(VehicleSwapEntry {
                                commercial_name: model_name.clone(),
                                project_code: proj,
                            });
                        }
                    }
                }
            }
            Event::End(ref e) => {
                if e.name().as_ref() == b"ModelName" {
                    cur_model_name = None;
                }
                cur_tag.clear();
            }
            Event::Eof => break,
            _ => {}
        }
        buf.clear();
    }

    Ok(entries)
}

/// Parses `Made_In.xml` (ISO-2 country designations).
pub fn parse_made_in_xml(xml: &str) -> Result<Vec<CountryEntry>, DataError> {
    let mut reader = Reader::from_str(xml.trim_start_matches('\u{feff}'));
    reader.config_mut().trim_text(true);

    let mut entries = Vec::new();
    let mut buf = Vec::new();

    loop {
        match reader.read_event_into(&mut buf)? {
            Event::Start(ref e) | Event::Empty(ref e) => {
                let attrs = collect_attrs(e)?;
                if let Some(id) = attrs.get("id").or_else(|| attrs.get("ID")) {
                    if attrs.contains_key("designationFR") || attrs.contains_key("designationEN") {
                        entries.push(CountryEntry {
                            id: id.clone(),
                            designation_fr: attrs.get("designationFR").cloned(),
                            designation_en: attrs.get("designationEN").cloned(),
                        });
                    }
                }
            }
            Event::Eof => break,
            _ => {}
        }
        buf.clear();
    }

    Ok(entries)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn parse_euro5_mdf_protocols_and_pins() {
        let xml = r#"<MVCI_PDU_MODULE_DESCRIPTION>
            <PROTOCOLS>
                <PROTOCOL ID="1">
                    <SHORT_NAME>ACTIA_PROT_C2</SHORT_NAME>
                    <DESCRIPTION>PSA HS-CAN 500k</DESCRIPTION>
                    <BUS_TYPE>ISO_11898_2_DWCAN</BUS_TYPE>
                    <BAUDRATE>500000</BAUDRATE>
                    <SAMPLE_POINT>81.25</SAMPLE_POINT>
                </PROTOCOL>
            </PROTOCOLS>
            <PINS>
                <PIN SHORT_NAME="HS_CAN" BUS_TYPE="ISO_11898_2_DWCAN" PIN_HIGH="6" PIN_LOW="14"/>
                <PIN SHORT_NAME="LS_CAN" BUS_TYPE="ISO_11898_2_DWCAN" PIN_HIGH="3" PIN_LOW="8"/>
            </PINS>
            <COMPARAMS>
                <COMPARAM SHORT_NAME="CP_P2Max" DEFAULT_VALUE="100" DATA_TYPE="PDU_PT_UNUM32"/>
            </COMPARAMS>
        </MVCI_PDU_MODULE_DESCRIPTION>"#;

        let mdf = parse_euro5_mdf(xml).expect("parse MDF");
        assert_eq!(mdf.protocols.len(), 1);
        assert_eq!(mdf.protocols[0].short_name, "ACTIA_PROT_C2");
        assert_eq!(mdf.protocols[0].baudrate, Some(500_000));
        assert_eq!(mdf.protocols[0].sample_point, Some(81.25));
        assert_eq!(mdf.pin_muxes.len(), 2);
        assert_eq!(mdf.pin_muxes[0].pin_high, Some(6));
        assert_eq!(mdf.pin_muxes[0].pin_low, Some(14));
        assert_eq!(mdf.comparams.len(), 1);
        assert_eq!(mdf.comparams[0].short_name, "CP_P2Max");
    }

    #[test]
    fn parse_codes_diag_bitmasks() {
        let xml = r#"<CodesDIAG>
            <Protocole TypeProtocole="KL">
                <ECU Famille="AIRBAG" Octet="1" Bit="4"/>
                <ECU Famille="AUTORADIO" Octet="2" Bit="2"/>
                <ECU Famille="CLIM" Octet="2" Bit="6"/>
            </Protocole>
        </CodesDIAG>"#;

        let cd = parse_codes_diag(xml).expect("parse CodesDIAG");
        assert_eq!(cd.entries.len(), 3);
        let frame = [0x00, 0x10, 0x40]; // byte 1 bit 4 = 1, byte 2 bit 6 = 1, byte 2 bit 2 = 0
        assert_eq!(cd.is_present("KL", "AIRBAG", &frame), Some(true));
        assert_eq!(cd.is_present("KL", "CLIM", &frame), Some(true));
        assert_eq!(cd.is_present("KL", "AUTORADIO", &frame), Some(false));
    }

    #[test]
    fn parse_xml_tlcd_screen() {
        let xml = r#"<Screen Name="TELECODAGEEDC16_R234_RB18" TitleRead="@P32742-POLUXDATA" TypeOfGUI="STANDARD_GUI">
          <Telecoding>
            <TlcdParameterGroup>
              <Read Service="RDBLID" SubService="RDBLID_LID_A0_020304"/>
              <Write Service="REQDWN" SubService="REQDWN_LID_A0_R234_RB18"/>
              <TlcdParameterList>
                <TlcdParameter Impose="true" ImposedValue="00" Mode="None" Name="CONFIG_PARAIN1"/>
                <TlcdParameter Impose="false" Mode="ReadWrite" Name="CFG_000_CONFIG_BOITE_DE_VITESSES"/>
                <TlcdParameter Impose="true" ImposedValue="000000" Mode="None" Name="CONFIG_SIGN" SignatureData="true"/>
              </TlcdParameterList>
            </TlcdParameterGroup>
          </Telecoding>
        </Screen>"#;

        let screen = parse_xml_tlcd(xml).expect("parse XMLTLCD");
        assert_eq!(screen.name, "TELECODAGEEDC16_R234_RB18");
        assert_eq!(screen.title_read.as_deref(), Some("@P32742-POLUXDATA"));
        assert_eq!(screen.groups.len(), 1);
        let g = &screen.groups[0];
        assert_eq!(g.read_service.as_deref(), Some("RDBLID"));
        assert_eq!(g.write_subservice.as_deref(), Some("REQDWN_LID_A0_R234_RB18"));
        assert_eq!(g.parameters.len(), 3);
        assert!(g.parameters[0].impose);
        assert_eq!(g.parameters[1].mode, "ReadWrite");
        assert!(g.parameters[2].signature_data);
    }

    #[test]
    fn parse_swap_and_made_in() {
        let swap = r#"<Swap>
            <Vehicle commercial="C3 (A51)" project="A51"/>
            <Vehicle commercial="208_" project="A9"/>
        </Swap>"#;
        let sw = parse_swap_xml(swap).expect("parse Swap.xml");
        assert_eq!(sw.len(), 2);
        assert_eq!(sw[0].commercial_name, "C3 (A51)");
        assert_eq!(sw[1].project_code, "A9");

        let made_in = r#"<Countries>
            <Country id="FR" designationFR="France" designationEN="France"/>
            <Country id="ES" designationFR="Espagne" designationEN="Spain"/>
        </Countries>"#;
        let countries = parse_made_in_xml(made_in).expect("parse Made_In.xml");
        assert_eq!(countries.len(), 2);
        assert_eq!(countries[1].designation_en.as_deref(), Some("Spain"));
    }
}
