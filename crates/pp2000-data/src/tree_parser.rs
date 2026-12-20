//! Parser for DiagBox IPSA `.s` 2D grid flowcharts and PP2000 `<arbdiag>` SGML menus.
//!
//! Both formats use SGML/XML-like markup where numeric or identifier attributes are
//! frequently unquoted (e.g., `posc=5 posl=1 destc=5 destl=3 ident=12`). This module
//! preprocesses unquoted attributes into well-formed XML and parses them into a
//! unified, serializable [`DiagnosticTree`] AST.

use crate::DataError;
use quick_xml::events::{BytesStart, Event};
use quick_xml::Reader;
use serde::{Deserialize, Serialize};
use std::collections::BTreeMap;

/// Source format of a parsed diagnostic tree.
#[derive(Debug, Clone, Copy, Serialize, Deserialize, PartialEq, Eq)]
pub enum TreeFormat {
    /// DiagBox ACTIA IPSA flowchart (`<!DOCTYPE Tree SYSTEM "IPSA.dtd">`).
    Ipsa,
    /// PP2000 / Lexia legacy SGML decision tree (`<arbdiag>`).
    Arbdiag,
}

/// 2D grid coordinates on the flowchart canvas `(col, row)`.
#[derive(Debug, Clone, Copy, Serialize, Deserialize, PartialEq, Eq, Hash)]
pub struct GridPos {
    pub col: i32,
    pub row: i32,
}

/// Unified, serializable AST for DiagBox `.s` and PP2000 `<arbdiag>` trees.
#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
pub struct DiagnosticTree {
    pub format: TreeFormat,
    pub name: Option<String>,
    pub title: Option<String>,
    pub role: Option<String>,
    pub category_type: Option<String>,
    pub category_description: Option<String>,
    pub nodes: Vec<TreeNode>,
}

/// A single node on the diagnostic flowchart grid.
#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
pub struct TreeNode {
    pub kind: NodeKind,
    pub ident: Option<u32>,
    pub pos: Option<GridPos>,
    pub dest: Option<GridPos>,
    pub dest_yes: Option<GridPos>,
    pub dest_no: Option<GridPos>,
}

/// Typed payload of a flowchart node.
#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
#[serde(tag = "type")]
pub enum NodeKind {
    Start,
    End,
    DiagScreen {
        screen_kind: DiagScreenKind,
        title: Option<String>,
        screen_name: Option<String>,
        attributes: BTreeMap<String, String>,
        clear_dtc_overload: Option<FileRef>,
    },
    SubTree {
        file_name: Option<String>,
        file_path: Option<String>,
    },
    Act {
        math_and_logic: Vec<Assignment>,
        ecu_calls: Vec<EcuFunctionCall>,
        trace_type: Option<String>,
        info_screen: bool,
    },
    Test {
        expression: Option<String>,
        ecu_calls: Vec<EcuFunctionCall>,
    },
    Switch {
        cases: Vec<SwitchCase>,
    },
    Menu {
        title: Option<String>,
        condition: Option<ConditionExpr>,
        items: Vec<MenuItem>,
    },
    Link {
        target_file: String,
        condition: Option<ConditionExpr>,
    },
    FaultTable {
        title_phrases: Vec<u32>,
        entries: Vec<FaultDefEntry>,
    },
    Actuator {
        actuator_type: Option<String>,
        family: Option<String>,
    },
    Generic {
        tag: String,
        attributes: BTreeMap<String, String>,
        text: Option<String>,
    },
}

/// Kind of DiagBox `<DiagScreen>` child element.
#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
pub enum DiagScreenKind {
    GlobalTest,
    ReadDtc,
    ReadEcuData,
    ActuatorTest,
    MenuScreen,
    MsgScreen,
    Other(String),
}

/// File reference (used by `<SubTree>` and `<ClearDTCOverload>`).
#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
pub struct FileRef {
    pub file_name: String,
    pub file_path: Option<String>,
}

/// `<MathAndLogic><Assignment>` inside an `<Act>` node.
#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
pub struct Assignment {
    pub source_kind: String,
    pub source_value: String,
    pub destination: String,
}

/// `<ECUFunctionCall>` inside `<ECUCommunication>`.
#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
pub struct EcuFunctionCall {
    pub name: String,
    pub inputs: Vec<String>,
    pub destination: Option<String>,
}

/// Case branch inside a `<Switch>` node.
#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
pub struct SwitchCase {
    pub value: Option<String>,
    pub dest: Option<GridPos>,
}

/// Menu item inside `<mlien>` or `<MenuScreen>`.
#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
pub struct MenuItem {
    pub target_file: Option<String>,
    pub phrase_codes: Vec<u32>,
    pub params: Vec<String>,
    pub label: Option<String>,
}

/// Conditional applicability expression (`<appl><pour>...`) from PP2000 `<partdiag>`.
#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
pub struct ConditionExpr {
    pub include: Vec<String>,
    pub exclude: Vec<String>,
}

/// Fault mapping entry `<def>` inside PP2000 `<lecturedef>`.
#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
pub struct FaultDefEntry {
    pub typedef: Option<String>,
    pub caract: Option<String>,
    pub famille: Option<String>,
    pub numfich: Option<String>,
    pub phrase_codes: Vec<u32>,
}

/// Quotes unquoted SGML attribute values (e.g. `posc=5` -> `posc="5"`) so `quick-xml`
/// can parse legacy ACTIA IPSA `.s` and PP2000 `<arbdiag>` files without errors.
pub fn normalize_sgml_attributes(input: &str) -> String {
    let bytes = input.as_bytes();
    let len = bytes.len();
    let mut out = String::with_capacity(len + 64);
    let mut i = 0;

    while i < len {
        // Pass XML comments through untouched
        if bytes[i..].starts_with(b"<!--") {
            if let Some(end) = input[i..].find("-->") {
                out.push_str(&input[i..i + end + 3]);
                i += end + 3;
                continue;
            }
        }
        // Pass <!DOCTYPE ...> or <?...?> through untouched
        if bytes[i] == b'<'
            && i + 1 < len
            && (bytes[i + 1] == b'!' || bytes[i + 1] == b'?' || bytes[i + 1] == b'/')
        {
            if let Some(end) = input[i..].find('>') {
                out.push_str(&input[i..i + end + 1]);
                i += end + 1;
                continue;
            }
        }

        if bytes[i] == b'<' {
            // Opening tag: rewrite unquoted attribute values until '>'
            out.push('<');
            i += 1;
            let mut in_quote: Option<u8> = None;
            while i < len {
                let b = bytes[i];
                if let Some(q) = in_quote {
                    out.push(b as char);
                    if b == q {
                        in_quote = None;
                    }
                    i += 1;
                    continue;
                }
                if b == b'"' || b == b'\'' {
                    in_quote = Some(b);
                    out.push(b as char);
                    i += 1;
                    continue;
                }
                if b == b'>' {
                    out.push('>');
                    i += 1;
                    break;
                }
                if b == b'=' {
                    out.push('=');
                    i += 1;
                    // Skip whitespace after '='
                    while i < len && bytes[i].is_ascii_whitespace() {
                        i += 1;
                    }
                    if i < len && (bytes[i] == b'"' || bytes[i] == b'\'') {
                        // Already quoted
                        continue;
                    }
                    // Collect unquoted value until whitespace, '>', or '/>'
                    let start = i;
                    while i < len {
                        let c = bytes[i];
                        if c.is_ascii_whitespace() || c == b'>' {
                            break;
                        }
                        if c == b'/' && i + 1 < len && bytes[i + 1] == b'>' {
                            break;
                        }
                        i += 1;
                    }
                    out.push('"');
                    out.push_str(&input[start..i]);
                    out.push('"');
                    continue;
                }
                // Copy UTF-8 char properly
                let ch = input[i..].chars().next().unwrap();
                out.push(ch);
                i += ch.len_utf8();
            }
        } else {
            let ch = input[i..].chars().next().unwrap();
            out.push(ch);
            i += ch.len_utf8();
        }
    }

    out
}

/// Parses either a DiagBox IPSA `.s` flowchart or a PP2000 `<arbdiag>` SGML file.
pub fn parse_diagnostic_tree(input: &str) -> Result<DiagnosticTree, DataError> {
    let normalized = normalize_sgml_attributes(input);
    let trimmed = normalized.trim_start();
    if trimmed.contains("<arbdiag") || trimmed.contains("<ARBDIAG") {
        parse_arbdiag(&normalized)
    } else {
        parse_ipsa(&normalized)
    }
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

fn attr_i32(attrs: &BTreeMap<String, String>, keys: &[&str]) -> Option<i32> {
    for k in keys {
        if let Some(v) = attrs.get(*k) {
            if let Ok(n) = v.trim().parse::<i32>() {
                return Some(n);
            }
        }
    }
    None
}

fn attr_u32(attrs: &BTreeMap<String, String>, keys: &[&str]) -> Option<u32> {
    for k in keys {
        if let Some(v) = attrs.get(*k) {
            if let Ok(n) = v.trim().parse::<u32>() {
                return Some(n);
            }
        }
    }
    None
}

fn grid_pos(attrs: &BTreeMap<String, String>, col_keys: &[&str], row_keys: &[&str]) -> Option<GridPos> {
    let col = attr_i32(attrs, col_keys)?;
    let row = attr_i32(attrs, row_keys)?;
    Some(GridPos { col, row })
}

fn parse_ipsa(xml: &str) -> Result<DiagnosticTree, DataError> {
    let mut reader = Reader::from_str(xml);
    reader.config_mut().trim_text(true);
    reader.config_mut().check_end_names = false;

    let mut tree = DiagnosticTree {
        format: TreeFormat::Ipsa,
        name: None,
        title: None,
        role: None,
        category_type: None,
        category_description: None,
        nodes: Vec::new(),
    };

    let mut buf = Vec::new();
    loop {
        match reader.read_event_into(&mut buf)? {
            Event::Start(ref e) => {
                let tag = String::from_utf8_lossy(e.name().as_ref()).into_owned();
                let attrs = collect_attrs(e)?;
                match tag.as_str() {
                    "Tree" => {
                        if let Some(n) = attrs.get("name").or_else(|| attrs.get("Name")) {
                            tree.name = Some(n.clone());
                        }
                    }
                    "Start" => {
                        let node = parse_ipsa_start(&mut reader, &attrs, &mut tree)?;
                        tree.nodes.push(node);
                    }
                    "End" => {
                        tree.nodes.push(make_node(NodeKind::End, &attrs));
                    }
                    "DiagScreen" => {
                        let node = parse_ipsa_diag_screen(&mut reader, &attrs)?;
                        tree.nodes.push(node);
                    }
                    "SubTree" => {
                        let node = parse_ipsa_subtree(&mut reader, &attrs)?;
                        tree.nodes.push(node);
                    }
                    "Act" => {
                        let node = parse_ipsa_act(&mut reader, &attrs)?;
                        tree.nodes.push(node);
                    }
                    "Test" => {
                        let node = parse_ipsa_test(&mut reader, &attrs)?;
                        tree.nodes.push(node);
                    }
                    "Switch" => {
                        let node = parse_ipsa_switch(&mut reader, &attrs)?;
                        tree.nodes.push(node);
                    }
                    "MenuScreen" | "MsgScreen" => {
                        let screen_kind = if tag == "MenuScreen" {
                            DiagScreenKind::MenuScreen
                        } else {
                            DiagScreenKind::MsgScreen
                        };
                        let title = read_nested_thesau_or_text(&mut reader, &tag)?;
                        tree.nodes.push(make_node(
                            NodeKind::DiagScreen {
                                screen_kind,
                                title,
                                screen_name: attrs.get("Name").cloned(),
                                attributes: attrs.clone(),
                                clear_dtc_overload: None,
                            },
                            &attrs,
                        ));
                    }
                    _ => {}
                }
            }
            Event::Empty(ref e) => {
                let tag = String::from_utf8_lossy(e.name().as_ref()).into_owned();
                let attrs = collect_attrs(e)?;
                match tag.as_str() {
                    "Start" => tree.nodes.push(make_node(NodeKind::Start, &attrs)),
                    "End" => tree.nodes.push(make_node(NodeKind::End, &attrs)),
                    "SubTree" => {
                        let file_name = attrs
                            .get("FileName")
                            .or_else(|| attrs.get("fileName"))
                            .cloned();
                        let file_path = attrs.get("path").or_else(|| attrs.get("Path")).cloned();
                        tree.nodes.push(make_node(
                            NodeKind::SubTree {
                                file_name,
                                file_path,
                            },
                            &attrs,
                        ));
                    }
                    _ => {}
                }
            }
            Event::Eof => break,
            _ => {}
        }
        buf.clear();
    }

    Ok(tree)
}

fn make_node(kind: NodeKind, attrs: &BTreeMap<String, String>) -> TreeNode {
    TreeNode {
        kind,
        ident: attr_u32(attrs, &["ident", "Ident"]),
        pos: grid_pos(attrs, &["posc", "poscol"], &["posl", "poslig"]),
        dest: grid_pos(attrs, &["destc"], &["destl"]),
        dest_yes: grid_pos(attrs, &["destyesc"], &["destyesl"]),
        dest_no: grid_pos(attrs, &["destnoc"], &["destnol"]),
    }
}

fn parse_ipsa_start(
    reader: &mut Reader<&[u8]>,
    attrs: &BTreeMap<String, String>,
    tree: &mut DiagnosticTree,
) -> Result<TreeNode, DataError> {
    let mut buf = Vec::new();
    loop {
        match reader.read_event_into(&mut buf)? {
            Event::Start(ref e) | Event::Empty(ref e) => {
                let tag = String::from_utf8_lossy(e.name().as_ref()).into_owned();
                let a = collect_attrs(e)?;
                if tag == "Role" {
                    if let Some(v) = a.get("value") {
                        tree.role = Some(v.clone());
                    }
                } else if tag == "FlowchartCategory" {
                    tree.category_type = a.get("type").cloned();
                    tree.category_description = a.get("description").cloned();
                }
            }
            Event::End(ref e) if e.name().as_ref() == b"Start" => break,
            Event::Eof => break,
            _ => {}
        }
        buf.clear();
    }
    Ok(make_node(NodeKind::Start, attrs))
}

fn parse_ipsa_diag_screen(
    reader: &mut Reader<&[u8]>,
    attrs: &BTreeMap<String, String>,
) -> Result<TreeNode, DataError> {
    let mut screen_kind = DiagScreenKind::Other("Unknown".into());
    let mut screen_name = None;
    let mut screen_attrs = BTreeMap::new();
    let mut title = None;
    let mut clear_dtc_overload: Option<FileRef> = None;
    let mut in_thesau = false;
    let mut in_clear_dtc = false;

    let mut buf = Vec::new();
    loop {
        match reader.read_event_into(&mut buf)? {
            Event::Start(ref e) => {
                let tag = String::from_utf8_lossy(e.name().as_ref()).into_owned();
                let a = collect_attrs(e)?;
                match tag.as_str() {
                    "GlobalTestScr" => {
                        screen_kind = DiagScreenKind::GlobalTest;
                        screen_attrs = a;
                    }
                    "ReadDTCScr" => {
                        screen_kind = DiagScreenKind::ReadDtc;
                        screen_attrs = a;
                    }
                    "ReadECUDataScr" => {
                        screen_kind = DiagScreenKind::ReadEcuData;
                        screen_name = a.get("ScreenName").cloned();
                        screen_attrs = a;
                    }
                    "ActuatorTestScr" => {
                        screen_kind = DiagScreenKind::ActuatorTest;
                        screen_name = a.get("Name").cloned();
                        screen_attrs = a;
                    }
                    "ThesauRequest" => in_thesau = true,
                    "ClearDTCOverload" => {
                        in_clear_dtc = true;
                        if let Some(fname) = a.get("FileName") {
                            clear_dtc_overload = Some(FileRef {
                                file_name: fname.clone(),
                                file_path: None,
                            });
                        }
                    }
                    "FilePath" if in_clear_dtc => {
                        if let (Some(ref mut fref), Some(p)) = (&mut clear_dtc_overload, a.get("path")) {
                            fref.file_path = Some(p.clone());
                        }
                    }
                    _ => {}
                }
            }
            Event::Empty(ref e) => {
                let tag = String::from_utf8_lossy(e.name().as_ref()).into_owned();
                let a = collect_attrs(e)?;
                match tag.as_str() {
                    "GlobalTestScr" => {
                        screen_kind = DiagScreenKind::GlobalTest;
                        screen_attrs = a;
                    }
                    "ReadDTCScr" => {
                        screen_kind = DiagScreenKind::ReadDtc;
                        screen_attrs = a;
                    }
                    "ReadECUDataScr" => {
                        screen_kind = DiagScreenKind::ReadEcuData;
                        screen_name = a.get("ScreenName").cloned();
                        screen_attrs = a;
                    }
                    "ActuatorTestScr" => {
                        screen_kind = DiagScreenKind::ActuatorTest;
                        screen_name = a.get("Name").cloned();
                        screen_attrs = a;
                    }
                    "FilePath" if in_clear_dtc => {
                        if let (Some(ref mut fref), Some(p)) = (&mut clear_dtc_overload, a.get("path")) {
                            fref.file_path = Some(p.clone());
                        }
                    }
                    _ => {}
                }
            }
            Event::Text(ref t) if in_thesau => {
                let text = t.unescape()?.into_owned();
                if !text.is_empty() && title.is_none() {
                    title = Some(text);
                }
            }
            Event::End(ref e) => {
                let tag = e.name();
                if tag.as_ref() == b"ThesauRequest" {
                    in_thesau = false;
                } else if tag.as_ref() == b"ClearDTCOverload" {
                    in_clear_dtc = false;
                } else if tag.as_ref() == b"DiagScreen" {
                    break;
                }
            }
            Event::Eof => break,
            _ => {}
        }
        buf.clear();
    }

    Ok(make_node(
        NodeKind::DiagScreen {
            screen_kind,
            title,
            screen_name,
            attributes: screen_attrs,
            clear_dtc_overload,
        },
        attrs,
    ))
}

fn parse_ipsa_subtree(
    reader: &mut Reader<&[u8]>,
    attrs: &BTreeMap<String, String>,
) -> Result<TreeNode, DataError> {
    let mut file_name = attrs
        .get("FileName")
        .or_else(|| attrs.get("fileName"))
        .cloned();
    let mut file_path = attrs.get("path").or_else(|| attrs.get("Path")).cloned();

    let mut buf = Vec::new();
    loop {
        match reader.read_event_into(&mut buf)? {
            Event::Start(ref e) | Event::Empty(ref e) => {
                let tag = String::from_utf8_lossy(e.name().as_ref()).into_owned();
                let a = collect_attrs(e)?;
                if tag == "FilePath" {
                    if let Some(p) = a.get("path") {
                        file_path = Some(p.clone());
                    }
                } else if tag == "FileName" {
                    if let Some(n) = a.get("name").or_else(|| a.get("value")) {
                        file_name = Some(n.clone());
                    }
                }
            }
            Event::End(ref e) if e.name().as_ref() == b"SubTree" => break,
            Event::Eof => break,
            _ => {}
        }
        buf.clear();
    }

    Ok(make_node(
        NodeKind::SubTree {
            file_name,
            file_path,
        },
        attrs,
    ))
}

fn parse_ipsa_act(
    reader: &mut Reader<&[u8]>,
    attrs: &BTreeMap<String, String>,
) -> Result<TreeNode, DataError> {
    let mut math_and_logic = Vec::new();
    let mut ecu_calls = Vec::new();

    let mut in_assignment = false;
    let mut in_source = false;
    let mut in_dest = false;
    let mut cur_src_kind = String::new();
    let mut cur_src_val = String::new();
    let mut cur_dst = String::new();

    let mut cur_call: Option<EcuFunctionCall> = None;
    let mut in_call_dest = false;

    let mut buf = Vec::new();
    loop {
        match reader.read_event_into(&mut buf)? {
            Event::Start(ref e) => {
                let tag = String::from_utf8_lossy(e.name().as_ref()).into_owned();
                let a = collect_attrs(e)?;
                match tag.as_str() {
                    "Assignment" => {
                        in_assignment = true;
                        cur_src_kind.clear();
                        cur_src_val.clear();
                        cur_dst.clear();
                    }
                    "Source" if in_assignment => in_source = true,
                    "Destination" if in_assignment => in_dest = true,
                    "Destination" if cur_call.is_some() => in_call_dest = true,
                    "ECUFunctionCall" => {
                        cur_call = Some(EcuFunctionCall {
                            name: a.get("name").cloned().unwrap_or_default(),
                            inputs: Vec::new(),
                            destination: None,
                        });
                    }
                    _ if in_source => {
                        cur_src_kind = tag;
                        if let Some(v) = a.get("value").or_else(|| a.get("name")) {
                            cur_src_val = v.clone();
                        }
                    }
                    _ if in_dest => {
                        if let Some(v) = a.get("name").or_else(|| a.get("value")) {
                            cur_dst = v.clone();
                        }
                    }
                    "TextBuffer" | "NumericBuffer" | "Buffer" if cur_call.is_some() => {
                        if let Some(name) = a.get("name") {
                            if let Some(ref mut call) = cur_call {
                                if in_call_dest {
                                    call.destination = Some(name.clone());
                                } else {
                                    call.inputs.push(name.clone());
                                }
                            }
                        }
                    }
                    _ => {}
                }
            }
            Event::Empty(ref e) => {
                let tag = String::from_utf8_lossy(e.name().as_ref()).into_owned();
                let a = collect_attrs(e)?;
                if in_source {
                    cur_src_kind = tag;
                    if let Some(v) = a.get("value").or_else(|| a.get("name")) {
                        cur_src_val = v.clone();
                    }
                } else if in_dest {
                    if let Some(v) = a.get("name").or_else(|| a.get("value")) {
                        cur_dst = v.clone();
                    }
                } else if cur_call.is_some() {
                    if let Some(name) = a.get("name") {
                        if let Some(ref mut call) = cur_call {
                            if in_call_dest {
                                call.destination = Some(name.clone());
                            } else {
                                call.inputs.push(name.clone());
                            }
                        }
                    }
                }
            }
            Event::End(ref e) => {
                let tag = e.name();
                match tag.as_ref() {
                    b"Source" => in_source = false,
                    b"Destination" => {
                        in_dest = false;
                        in_call_dest = false;
                    }
                    b"Assignment" => {
                        if in_assignment {
                            math_and_logic.push(Assignment {
                                source_kind: cur_src_kind.clone(),
                                source_value: cur_src_val.clone(),
                                destination: cur_dst.clone(),
                            });
                            in_assignment = false;
                        }
                    }
                    b"ECUFunctionCall" => {
                        if let Some(call) = cur_call.take() {
                            ecu_calls.push(call);
                        }
                    }
                    b"Act" => break,
                    _ => {}
                }
            }
            Event::Eof => break,
            _ => {}
        }
        buf.clear();
    }

    Ok(make_node(
        NodeKind::Act {
            math_and_logic,
            ecu_calls,
            trace_type: None,
            info_screen: false,
        },
        attrs,
    ))
}

fn parse_ipsa_test(
    reader: &mut Reader<&[u8]>,
    attrs: &BTreeMap<String, String>,
) -> Result<TreeNode, DataError> {
    let mut expr_parts = Vec::new();
    let mut ecu_calls = Vec::new();
    let mut buf = Vec::new();

    loop {
        match reader.read_event_into(&mut buf)? {
            Event::Start(ref e) | Event::Empty(ref e) => {
                let tag = String::from_utf8_lossy(e.name().as_ref()).into_owned();
                let a = collect_attrs(e)?;
                if tag == "ECUFunctionCall" {
                    ecu_calls.push(EcuFunctionCall {
                        name: a.get("name").cloned().unwrap_or_default(),
                        inputs: Vec::new(),
                        destination: None,
                    });
                } else if let Some(v) = a.get("name").or_else(|| a.get("value")) {
                    expr_parts.push(format!("{tag}({v})"));
                }
            }
            Event::End(ref e) if e.name().as_ref() == b"Test" => break,
            Event::Eof => break,
            _ => {}
        }
        buf.clear();
    }

    let expression = if expr_parts.is_empty() {
        None
    } else {
        Some(expr_parts.join(" "))
    };

    Ok(make_node(
        NodeKind::Test {
            expression,
            ecu_calls,
        },
        attrs,
    ))
}

fn parse_ipsa_switch(
    reader: &mut Reader<&[u8]>,
    attrs: &BTreeMap<String, String>,
) -> Result<TreeNode, DataError> {
    let mut cases = Vec::new();
    let mut buf = Vec::new();

    loop {
        match reader.read_event_into(&mut buf)? {
            Event::Start(ref e) | Event::Empty(ref e) => {
                let tag = String::from_utf8_lossy(e.name().as_ref()).into_owned();
                if tag == "Case" || tag == "Default" {
                    let a = collect_attrs(e)?;
                    cases.push(SwitchCase {
                        value: a.get("value").cloned(),
                        dest: grid_pos(&a, &["destc"], &["destl"]),
                    });
                }
            }
            Event::End(ref e) if e.name().as_ref() == b"Switch" => break,
            Event::Eof => break,
            _ => {}
        }
        buf.clear();
    }

    Ok(make_node(NodeKind::Switch { cases }, attrs))
}

fn read_nested_thesau_or_text(
    reader: &mut Reader<&[u8]>,
    end_tag: &str,
) -> Result<Option<String>, DataError> {
    let mut title = None;
    let mut in_thesau = false;
    let mut buf = Vec::new();
    loop {
        match reader.read_event_into(&mut buf)? {
            Event::Start(ref e) if e.name().as_ref() == b"ThesauRequest" => in_thesau = true,
            Event::Text(ref t) if in_thesau => {
                let s = t.unescape()?.into_owned();
                if !s.is_empty() && title.is_none() {
                    title = Some(s);
                }
            }
            Event::End(ref e) => {
                let name = String::from_utf8_lossy(e.name().as_ref()).into_owned();
                if name == "ThesauRequest" {
                    in_thesau = false;
                } else if name == end_tag {
                    break;
                }
            }
            Event::Eof => break,
            _ => {}
        }
        buf.clear();
    }
    Ok(title)
}

fn parse_arbdiag(xml: &str) -> Result<DiagnosticTree, DataError> {
    let mut reader = Reader::from_str(xml);
    reader.config_mut().trim_text(true);
    reader.config_mut().check_end_names = false;

    let mut tree = DiagnosticTree {
        format: TreeFormat::Arbdiag,
        name: None,
        title: None,
        role: None,
        category_type: None,
        category_description: None,
        nodes: Vec::new(),
    };

    let mut cur_cond: Option<ConditionExpr> = None;
    let mut in_sauf = false;
    let mut in_descr = false;
    let mut in_textlibr = false;

    let mut buf = Vec::new();
    loop {
        match reader.read_event_into(&mut buf)? {
            Event::Start(ref e) => {
                let tag = String::from_utf8_lossy(e.name().as_ref()).to_lowercase();
                let attrs = collect_attrs(e)?;
                match tag.as_str() {
                    "arbdiag" => {
                        tree.name = attrs.get("nomfich").cloned();
                    }
                    "textlibr" => in_textlibr = true,
                    "debut" => {
                        tree.nodes.push(make_node(NodeKind::Start, &attrs));
                    }
                    "partdiag" => {
                        cur_cond = Some(ConditionExpr {
                            include: Vec::new(),
                            exclude: Vec::new(),
                        });
                    }
                    "sauf" => in_sauf = true,
                    "descr" => in_descr = true,
                    "lien" => {
                        let target = attrs
                            .get("nomfichier")
                            .cloned()
                            .unwrap_or_default();
                        tree.nodes.push(make_node(
                            NodeKind::Link {
                                target_file: target,
                                condition: cur_cond.clone(),
                            },
                            &attrs,
                        ));
                    }
                    "mlien" => {
                        let items = parse_arbdiag_mlien(&mut reader)?;
                        tree.nodes.push(make_node(
                            NodeKind::Menu {
                                title: None,
                                condition: cur_cond.clone(),
                                items,
                            },
                            &attrs,
                        ));
                    }
                    "act" => {
                        let node = parse_arbdiag_act(&mut reader, &attrs)?;
                        tree.nodes.push(node);
                    }
                    "lecturedef" => {
                        let (title_phrases, entries) = parse_arbdiag_lecturedef(&mut reader)?;
                        tree.nodes.push(make_node(
                            NodeKind::FaultTable {
                                title_phrases,
                                entries,
                            },
                            &attrs,
                        ));
                    }
                    "testactionneur" => {
                        let (actuator_type, family) = parse_arbdiag_actuator(&mut reader)?;
                        tree.nodes.push(make_node(
                            NodeKind::Actuator {
                                actuator_type,
                                family,
                            },
                            &attrs,
                        ));
                    }
                    _ => {}
                }
            }
            Event::Empty(ref e) => {
                let tag = String::from_utf8_lossy(e.name().as_ref()).to_lowercase();
                let attrs = collect_attrs(e)?;
                if tag == "debut" {
                    tree.nodes.push(make_node(NodeKind::Start, &attrs));
                } else if tag == "lien" {
                    let target = attrs.get("nomfichier").cloned().unwrap_or_default();
                    tree.nodes.push(make_node(
                        NodeKind::Link {
                            target_file: target,
                            condition: cur_cond.clone(),
                        },
                        &attrs,
                    ));
                }
            }
            Event::Text(ref t) => {
                let text = t.unescape()?.into_owned();
                if in_textlibr && !text.is_empty() && tree.title.is_none() {
                    tree.title = Some(text);
                } else if in_descr && !text.is_empty() {
                    if let Some(ref mut cond) = cur_cond {
                        if in_sauf {
                            cond.exclude.push(text);
                        } else {
                            cond.include.push(text);
                        }
                    }
                }
            }
            Event::End(ref e) => {
                let tag = String::from_utf8_lossy(e.name().as_ref()).to_lowercase();
                match tag.as_str() {
                    "textlibr" => in_textlibr = false,
                    "descr" => in_descr = false,
                    "sauf" => in_sauf = false,
                    "partdiag" => cur_cond = None,
                    _ => {}
                }
            }
            Event::Eof => break,
            _ => {}
        }
        buf.clear();
    }

    Ok(tree)
}

fn parse_arbdiag_mlien(reader: &mut Reader<&[u8]>) -> Result<Vec<MenuItem>, DataError> {
    let mut items = Vec::new();
    let mut cur_item: Option<MenuItem> = None;
    let mut in_param = false;
    let mut buf = Vec::new();

    loop {
        match reader.read_event_into(&mut buf)? {
            Event::Start(ref e) => {
                let tag = String::from_utf8_lossy(e.name().as_ref()).to_lowercase();
                let attrs = collect_attrs(e)?;
                match tag.as_str() {
                    "mitem" => {
                        cur_item = Some(MenuItem {
                            target_file: attrs.get("nomfichier").cloned(),
                            phrase_codes: Vec::new(),
                            params: Vec::new(),
                            label: None,
                        });
                    }
                    "phrase" => {
                        if let Some(code) = attr_u32(&attrs, &["code"]) {
                            if let Some(ref mut item) = cur_item {
                                item.phrase_codes.push(code);
                            }
                        }
                    }
                    "param" => in_param = true,
                    _ => {}
                }
            }
            Event::Empty(ref e) => {
                let tag = String::from_utf8_lossy(e.name().as_ref()).to_lowercase();
                let attrs = collect_attrs(e)?;
                if tag == "phrase" {
                    if let Some(code) = attr_u32(&attrs, &["code"]) {
                        if let Some(ref mut item) = cur_item {
                            item.phrase_codes.push(code);
                        }
                    }
                }
            }
            Event::Text(ref t) if in_param => {
                let text = t.unescape()?.into_owned();
                if !text.is_empty() {
                    if let Some(ref mut item) = cur_item {
                        item.params.push(text);
                    }
                }
            }
            Event::End(ref e) => {
                let tag = String::from_utf8_lossy(e.name().as_ref()).to_lowercase();
                match tag.as_str() {
                    "param" => in_param = false,
                    "mitem" => {
                        if let Some(item) = cur_item.take() {
                            items.push(item);
                        }
                    }
                    "mlien" => break,
                    _ => {}
                }
            }
            Event::Eof => break,
            _ => {}
        }
        buf.clear();
    }

    Ok(items)
}

fn parse_arbdiag_act(
    reader: &mut Reader<&[u8]>,
    attrs: &BTreeMap<String, String>,
) -> Result<TreeNode, DataError> {
    let mut trace_type = None;
    let mut info_screen = false;
    let mut buf = Vec::new();

    loop {
        match reader.read_event_into(&mut buf)? {
            Event::Start(ref e) | Event::Empty(ref e) => {
                let tag = String::from_utf8_lossy(e.name().as_ref()).to_lowercase();
                let a = collect_attrs(e)?;
                if tag == "trace" {
                    trace_type = a.get("type").cloned();
                } else if tag == "ecraninfo" {
                    info_screen = true;
                }
            }
            Event::End(ref e) if e.name().as_ref().eq_ignore_ascii_case(b"act") => break,
            Event::Eof => break,
            _ => {}
        }
        buf.clear();
    }

    Ok(make_node(
        NodeKind::Act {
            math_and_logic: Vec::new(),
            ecu_calls: Vec::new(),
            trace_type,
            info_screen,
        },
        attrs,
    ))
}

fn parse_arbdiag_lecturedef(
    reader: &mut Reader<&[u8]>,
) -> Result<(Vec<u32>, Vec<FaultDefEntry>), DataError> {
    let mut title_phrases = Vec::new();
    let mut entries = Vec::new();
    let mut cur_def: Option<FaultDefEntry> = None;
    let mut buf = Vec::new();

    loop {
        match reader.read_event_into(&mut buf)? {
            Event::Start(ref e) => {
                let tag = String::from_utf8_lossy(e.name().as_ref()).to_lowercase();
                let attrs = collect_attrs(e)?;
                match tag.as_str() {
                    "def" => {
                        cur_def = Some(FaultDefEntry {
                            typedef: attrs.get("typedef").cloned(),
                            caract: attrs.get("caract").cloned(),
                            famille: attrs.get("famille").cloned(),
                            numfich: attrs.get("numfich").cloned(),
                            phrase_codes: Vec::new(),
                        });
                    }
                    "phrase" => {
                        if let Some(code) = attr_u32(&attrs, &["code"]) {
                            if let Some(ref mut def) = cur_def {
                                def.phrase_codes.push(code);
                            } else {
                                title_phrases.push(code);
                            }
                        }
                    }
                    _ => {}
                }
            }
            Event::Empty(ref e) => {
                let tag = String::from_utf8_lossy(e.name().as_ref()).to_lowercase();
                let attrs = collect_attrs(e)?;
                if tag == "phrase" {
                    if let Some(code) = attr_u32(&attrs, &["code"]) {
                        if let Some(ref mut def) = cur_def {
                            def.phrase_codes.push(code);
                        } else {
                            title_phrases.push(code);
                        }
                    }
                }
            }
            Event::End(ref e) => {
                let tag = String::from_utf8_lossy(e.name().as_ref()).to_lowercase();
                if tag == "def" {
                    if let Some(def) = cur_def.take() {
                        entries.push(def);
                    }
                } else if tag == "lecturedef" {
                    break;
                }
            }
            Event::Eof => break,
            _ => {}
        }
        buf.clear();
    }

    Ok((title_phrases, entries))
}

fn parse_arbdiag_actuator(
    reader: &mut Reader<&[u8]>,
) -> Result<(Option<String>, Option<String>), DataError> {
    let mut actuator_type = None;
    let mut family = None;
    let mut cur_tag = String::new();
    let mut buf = Vec::new();

    loop {
        match reader.read_event_into(&mut buf)? {
            Event::Start(ref e) => {
                cur_tag = String::from_utf8_lossy(e.name().as_ref()).to_lowercase();
            }
            Event::Text(ref t) => {
                let text = t.unescape()?.into_owned();
                if cur_tag == "type" && !text.is_empty() {
                    actuator_type = Some(text);
                } else if cur_tag == "famille" && !text.is_empty() {
                    family = Some(text);
                }
            }
            Event::End(ref e) => {
                let tag = String::from_utf8_lossy(e.name().as_ref()).to_lowercase();
                cur_tag.clear();
                if tag == "testactionneur" {
                    break;
                }
            }
            Event::Eof => break,
            _ => {}
        }
        buf.clear();
    }

    Ok((actuator_type, family))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn parse_ipsa_flowchart_with_unquoted_attrs() {
        let ipsa = r#"<!DOCTYPE Tree SYSTEM "IPSA.dtd">
<Tree name="B78_BSI2010_lecture_defauts">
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
<Act posc=37 posl=17 destc=37 destl=26 ident=65>
  <MathAndLogic>
    <Assignment>
      <Source><ASCIIString value="$VEHNAME$A51$ECUNAME$EDC16C3"/></Source>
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
<SubTree posc=37 posl=26 destc=37 destl=30 ident=90 FileName="sub_reco.s">
  <FilePath path="Vehicle\A51\INJ"/>
</SubTree>
</Tree>"#;

        let tree = parse_diagnostic_tree(ipsa).expect("IPSA parse should succeed");
        assert_eq!(tree.format, TreeFormat::Ipsa);
        assert_eq!(tree.name.as_deref(), Some("B78_BSI2010_lecture_defauts"));
        assert_eq!(tree.role.as_deref(), Some("FAULT_READING"));
        assert_eq!(tree.nodes.len(), 4);

        assert_eq!(tree.nodes[0].pos, Some(GridPos { col: 3, row: 2 }));
        assert_eq!(tree.nodes[0].dest, Some(GridPos { col: 7, row: 11 }));
        assert_eq!(tree.nodes[0].ident, Some(250));

        match &tree.nodes[1].kind {
            NodeKind::DiagScreen {
                screen_kind,
                title,
                clear_dtc_overload,
                ..
            } => {
                assert_eq!(*screen_kind, DiagScreenKind::ReadDtc);
                assert_eq!(title.as_deref(), Some("@P15579-POLUXDATA"));
                let overload = clear_dtc_overload.as_ref().expect("overload present");
                assert_eq!(overload.file_name, "B78_effdef.s");
                assert_eq!(overload.file_path.as_deref(), Some(r"Vehicle\B78\BMF\BSI2010"));
            }
            other => panic!("unexpected node: {other:?}"),
        }

        match &tree.nodes[2].kind {
            NodeKind::Act {
                math_and_logic,
                ecu_calls,
                ..
            } => {
                assert_eq!(math_and_logic.len(), 1);
                assert_eq!(math_and_logic[0].destination, "INAPPR");
                assert_eq!(ecu_calls.len(), 1);
                assert_eq!(ecu_calls[0].name, "TELECODAGE_GEN");
                assert_eq!(ecu_calls[0].inputs, vec!["INAPPR"]);
                assert_eq!(ecu_calls[0].destination.as_deref(), Some("OUTPUT"));
            }
            other => panic!("unexpected node: {other:?}"),
        }

        match &tree.nodes[3].kind {
            NodeKind::SubTree {
                file_name,
                file_path,
            } => {
                assert_eq!(file_name.as_deref(), Some("sub_reco.s"));
                assert_eq!(file_path.as_deref(), Some(r"Vehicle\A51\INJ"));
            }
            other => panic!("unexpected node: {other:?}"),
        }

        // Verify JSON serialization round-trip
        let json = serde_json::to_string(&tree).expect("serialize");
        let back: DiagnosticTree = serde_json::from_str(&json).expect("deserialize");
        assert_eq!(back, tree);
    }

    #[test]
    fn parse_pp2000_arbdiag_menu_and_faults() {
        let sgml = r#"<arbdiag nomfich=menu0000>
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
      <mitem nomfichier=MENU0001>
        <par><phrase code="70087"></phrase></par>
      </mitem>
      <mitem nomfichier="MENU0300">
        <par><phrase code="3052"><param type="VALEUR">09.B</param></phrase></par>
      </mitem>
    </mlien>
  </partdiag>
</cel>
</arbdiag>"#;

        let tree = parse_diagnostic_tree(sgml).expect("arbdiag parse should succeed");
        assert_eq!(tree.format, TreeFormat::Arbdiag);
        assert_eq!(tree.name.as_deref(), Some("menu0000"));
        assert_eq!(tree.title.as_deref(), Some("Premiere ecran du PP2000"));
        assert_eq!(tree.nodes.len(), 3);

        match &tree.nodes[1].kind {
            NodeKind::Link {
                target_file,
                condition,
            } => {
                assert_eq!(target_file, "MENU0009");
                let c = condition.as_ref().unwrap();
                assert_eq!(c.include, vec!["V4"]);
                assert!(c.exclude.is_empty());
            }
            other => panic!("unexpected node: {other:?}"),
        }

        match &tree.nodes[2].kind {
            NodeKind::Menu {
                condition, items, ..
            } => {
                let c = condition.as_ref().unwrap();
                assert_eq!(c.exclude, vec!["V4"]);
                assert_eq!(items.len(), 2);
                assert_eq!(items[0].target_file.as_deref(), Some("MENU0001"));
                assert_eq!(items[0].phrase_codes, vec![70087]);
                assert_eq!(items[1].phrase_codes, vec![3052]);
                assert_eq!(items[1].params, vec!["09.B"]);
            }
            other => panic!("unexpected node: {other:?}"),
        }
    }
}
