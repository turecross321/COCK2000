//! Unified Diagnostic Data & Format Decoder crate for DiagBox / PP2000 / Lexia.
//!
//! Provides native Rust parsers for:
//! - DiagBox `.DU8` UTF-8 binary dictionaries ([`du8`])
//! - PP2000 / Lexia `.DBZ` CP1252 binary dictionaries ([`dbz`])
//! - `Decode32.DLL` obfuscated streams & `LIGNE*.COD` LCD tables ([`decode32`])
//! - DiagBox IPSA `.s` 2D grid flowcharts & PP2000 `<arbdiag>` SGML menus ([`tree_parser`])
//! - ACTIA `.68K` ASCII timing tables & `.pro` binary TLV protocol descriptors ([`pro_68k`])
//! - `EURO5_MDF_Tool.xml`, `CodesDIAG.xml`, `XMLTLCD/*.xml`, `Swap.xml`, `Made_In.xml` ([`xml_parsers`])
//! - `CONVFORM` bitfield extraction, linear scaling, and `STATES` enum evaluator ([`formula`])
//! - Unified `pp2000.pack` SQLite diagnostic database ([`pack`])

pub mod dbz;
pub mod decode32;
pub mod du8;
pub mod formula;
pub mod pack;
pub mod pro_68k;
pub mod tree_parser;
pub mod xml_parsers;

use thiserror::Error;

/// Unified error type for all `pp2000-data` parsers and database operations.
#[derive(Debug, Error)]
pub enum DataError {
    #[error("invalid magic bytes: expected 0x{expected:08X}, got 0x{actual:08X}")]
    InvalidMagic { expected: u32, actual: u32 },

    #[error("unexpected end of data: needed at least {needed} bytes, got {actual}")]
    TruncatedData { needed: usize, actual: usize },

    #[error("invalid format: {0}")]
    InvalidFormat(String),

    #[error("invalid UTF-8 string at offset {offset}: {source}")]
    InvalidUtf8 {
        offset: usize,
        #[source]
        source: std::str::Utf8Error,
    },

    #[error("XML parse error: {0}")]
    Xml(#[from] quick_xml::Error),

    #[error("XML attribute error: {0}")]
    XmlAttr(#[from] quick_xml::events::attributes::AttrError),

    #[error("SQLite error: {0}")]
    Sqlite(#[from] rusqlite::Error),

    #[error("JSON serialization error: {0}")]
    Json(#[from] serde_json::Error),

    #[error("I/O error: {0}")]
    Io(#[from] std::io::Error),
}
