use anyhow::{bail, Context, Result};
use clap::{Parser, Subcommand, ValueEnum};
use pp2000_data::dbz::DbzDictionary;
use pp2000_data::decode32::{decode32, decode_ligne_cod};
use pp2000_data::du8::Du8Dictionary;
use pp2000_data::pack::{DataPack, ProtocolRecord, VehicleRecord};
use pp2000_data::pro_68k::{Config68k, Protocol68k, ProtocolPro};
use pp2000_data::tree_parser::parse_diagnostic_tree;
use pp2000_data::xml_parsers::{
    parse_codes_diag, parse_euro5_mdf, parse_made_in_xml, parse_swap_xml,
};
use serde::Serialize;
use std::path::{Path, PathBuf};
use std::process::Command;
use tracing::{debug, info, warn};

#[derive(Parser, Debug)]
#[command(
    name = "pp2000-importer",
    version,
    about = "Offline ETL importer & forensic decoder for DiagBox / PP2000 / Lexia diagnostic data"
)]
struct Cli {
    #[command(subcommand)]
    command: Commands,
}

#[derive(Subcommand, Debug)]
enum Commands {
    /// Build a unified pp2000.pack SQLite database from an extracted DiagBox/PP2000 directory or NTFS raw image
    Build {
        /// Path to an extracted DiagBox/PP2000 directory or an NTFS partition raw image (.raw/.img)
        #[arg(long)]
        source: PathBuf,
        /// Output path for the generated SQLite diagnostic pack (e.g., pp2000.pack)
        #[arg(long)]
        output: PathBuf,
        /// Target language filter for .DU8/.DBZ dictionaries (e.g., en_GB, fr_FR, or "all")
        #[arg(long, default_value = "en_GB")]
        lang: String,
    },
    /// Inspect an existing pp2000.pack SQLite database (table stats & sample queries)
    Inspect {
        /// Path to the pp2000.pack file
        #[arg(long)]
        pack: PathBuf,
    },
    /// Decode and inspect a single DiagBox/PP2000/ACTIA binary or SGML file
    DecodeFile {
        /// Input file format
        #[arg(long, value_enum)]
        format: DecodeFormat,
        /// Path to the input file
        #[arg(long)]
        input: PathBuf,
        /// Maximum number of entries/lines to display (for dictionaries/tables)
        #[arg(long, default_value_t = 25)]
        limit: usize,
        /// Emit machine-readable JSON output
        #[arg(long)]
        json: bool,
    },
}

#[derive(ValueEnum, Clone, Copy, Debug)]
enum DecodeFormat {
    Du8,
    Dbz,
    Decode32,
    Ligne,
    Tree,
    #[value(name = "68k")]
    Proto68k,
    Pro,
}

#[derive(Debug, Default, Serialize)]
struct ImportSummary {
    source: String,
    output: String,
    lang: String,
    du8_files: usize,
    dbz_files: usize,
    i18n_strings: usize,
    procedures: usize,
    vehicles: usize,
    protocols: usize,
    van_gateways: usize,
    countries: usize,
    warnings: usize,
}

fn main() -> Result<()> {
    tracing_subscriber::fmt()
        .with_env_filter(
            tracing_subscriber::EnvFilter::try_from_default_env()
                .unwrap_or_else(|_| tracing_subscriber::EnvFilter::new("warn")),
        )
        .with_writer(std::io::stderr)
        .init();

    let cli = Cli::parse();

    match cli.command {
        Commands::Build {
            source,
            output,
            lang,
        } => cmd_build(&source, &output, &lang),
        Commands::Inspect { pack } => cmd_inspect(&pack),
        Commands::DecodeFile {
            format,
            input,
            limit,
            json,
        } => cmd_decode_file(format, &input, limit, json),
    }
}

/// Abstract read-only source supporting both a local directory tree and an NTFS raw partition image.
enum DataSource {
    LocalDir(PathBuf),
    NtfsImage(PathBuf),
}

impl DataSource {
    fn open(path: &Path) -> Result<Self> {
        if !path.exists() {
            bail!("source path does not exist: {}", path.display());
        }
        if path.is_dir() {
            Ok(Self::LocalDir(path.to_path_buf()))
        } else {
            // Verify ntfsls is available when given a raw NTFS image file
            let check = Command::new("ntfsls").arg("--version").output();
            if check.is_err() {
                bail!(
                    "source '{}' is a file (expected NTFS raw image), but `ntfsls` (ntfs-3g) was not found in PATH",
                    path.display()
                );
            }
            Ok(Self::NtfsImage(path.to_path_buf()))
        }
    }

    /// Recursively list relative paths (forward-slash separated) matching known importable extensions/names.
    fn list_candidate_files(&self) -> Result<Vec<String>> {
        match self {
            DataSource::LocalDir(root) => {
                let mut out = Vec::new();
                walk_local_dir(root, root, &mut out)?;
                out.sort();
                Ok(out)
            }
            DataSource::NtfsImage(img) => {
                let mut out = Vec::new();
                // Targeted DiagBox & PP2000 directories inside an NTFS DiagBox VM partition
                let roots = [
                    "/AWRoot/dtrd/trans",
                    "/AWRoot/dtrd/database",
                    "/AWRoot/dtrd/tree",
                    "/AWRoot/drv",
                    "/APP/OUTILREP/Dico",
                    "/APP/OUTILREP/MDTEP",
                    "/APP/OUTILREP/EXE",
                    "/APP/OUTILREP/menu",
                ];
                for r in roots {
                    walk_ntfs_dir(img, r, 0, 5, &mut out);
                }
                out.sort();
                out.dedup();
                Ok(out)
            }
        }
    }

    fn read_bytes(&self, rel_path: &str) -> Result<Vec<u8>> {
        match self {
            DataSource::LocalDir(root) => {
                let full = root.join(rel_path.trim_start_matches('/'));
                std::fs::read(&full)
                    .with_context(|| format!("failed to read {}", full.display()))
            }
            DataSource::NtfsImage(img) => {
                let ntfs_path = if rel_path.starts_with('/') {
                    rel_path.to_string()
                } else {
                    format!("/{rel_path}")
                };
                let output = Command::new("ntfscat")
                    .arg("-f")
                    .arg(img)
                    .arg(&ntfs_path)
                    .output()
                    .with_context(|| format!("failed to invoke ntfscat for {ntfs_path}"))?;
                if !output.status.success() {
                    let stderr = String::from_utf8_lossy(&output.stderr);
                    bail!("ntfscat failed for {ntfs_path}: {}", stderr.trim());
                }
                Ok(output.stdout)
            }
        }
    }
}

fn is_candidate_file(path: &str) -> bool {
    let lower = path.to_ascii_lowercase();
    let file_name = lower.rsplit('/').next().unwrap_or(&lower);
    lower.ends_with(".du8")
        || lower.ends_with(".dbz")
        || lower.ends_with(".s")
        || file_name == "euro5_mdf_tool.xml"
        || file_name == "codesdiag.xml"
        || file_name == "swap.xml"
        || file_name == "made_in.xml"
}

fn walk_local_dir(root: &Path, dir: &Path, out: &mut Vec<String>) -> Result<()> {
    let entries = match std::fs::read_dir(dir) {
        Ok(e) => e,
        Err(err) => {
            warn!(dir = %dir.display(), error = %err, "skipping unreadable directory");
            return Ok(());
        }
    };
    for entry in entries.flatten() {
        let path = entry.path();
        if path.is_dir() {
            walk_local_dir(root, &path, out)?;
        } else if path.is_file() {
            if let Ok(rel) = path.strip_prefix(root) {
                let rel_str = rel.to_string_lossy().replace('\\', "/");
                if is_candidate_file(&rel_str) {
                    out.push(rel_str);
                }
            }
        }
    }
    Ok(())
}

fn walk_ntfs_dir(img: &Path, dir: &str, depth: usize, max_depth: usize, out: &mut Vec<String>) {
    if depth > max_depth {
        return;
    }
    let output = match Command::new("ntfsls")
        .arg("-f")
        .arg("-F")
        .arg("-p")
        .arg(dir)
        .arg(img)
        .output()
    {
        Ok(o) if o.status.success() => o,
        _ => return,
    };

    let stdout = String::from_utf8_lossy(&output.stdout);
    for line in stdout.lines() {
        let name = line.trim();
        if name.is_empty() || name == "." || name == ".." || name == "./" || name == "../" {
            continue;
        }
        let is_dir = name.ends_with('/');
        let clean_name = name.trim_end_matches('/');
        let child = if dir == "/" {
            format!("/{clean_name}")
        } else {
            format!("{}/{clean_name}", dir.trim_end_matches('/'))
        };

        if is_dir {
            walk_ntfs_dir(img, &child, depth + 1, max_depth, out);
        } else if is_candidate_file(&child) {
            out.push(child);
        }
    }
}

/// Checks if a dictionary filename matches the requested language filter (e.g. `en_GB` matches `en_GB` and `GB`).
fn matches_lang_filter(detected_lang: &str, filter: &str) -> bool {
    if filter.eq_ignore_ascii_case("all") || filter == "*" {
        return true;
    }
    let det_up = detected_lang.to_ascii_uppercase();
    let filt_up = filter.to_ascii_uppercase();
    if det_up == filt_up {
        return true;
    }
    // Map en_GB <-> GB, fr_FR <-> FR, de_DE <-> DE, etc.
    if let Some((_, region)) = filt_up.split_once('_') {
        if det_up == region {
            return true;
        }
    }
    if let Some((lang_part, _)) = filt_up.split_once('_') {
        if det_up == lang_part {
            return true;
        }
    }
    false
}

/// Parse DiagBox `.DU8` filename into `(dict_name, lang)`.
/// Examples:
/// - `POLUXDATAen_GB.DU8` -> `("POLUXDATA", "en_GB")`
/// - `POLUXDATA_en_GB.DU8` -> `("POLUXDATA", "en_GB")`
/// - `DICO.DU8` -> `("DICO", "en_GB")`
fn parse_du8_filename(filename: &str, default_lang: &str) -> (String, String) {
    let stem = filename
        .rsplit('/')
        .next()
        .unwrap_or(filename)
        .trim_end_matches(".DU8")
        .trim_end_matches(".du8");

    // Handle DiagBox's standard `<DICT><ll>_<CC>` (e.g. `POLUXDATAen_GB`) and `<DICT>_<ll>_<CC>`
    if stem.len() > 5 {
        let split_at = stem.len() - 5;
        if stem.is_char_boundary(split_at) {
            let suffix = &stem[split_at..];
            let bytes = suffix.as_bytes();
            if bytes[0].is_ascii_lowercase()
                && bytes[1].is_ascii_lowercase()
                && bytes[2] == b'_'
                && bytes[3].is_ascii_uppercase()
                && bytes[4].is_ascii_uppercase()
            {
                let dict = stem[..split_at].trim_end_matches('_');
                if !dict.is_empty() {
                    return (dict.to_string(), suffix.to_string());
                }
            }
        }
    }

    let parts: Vec<&str> = stem.split('_').collect();
    if parts.len() >= 3 {
        let last = parts[parts.len() - 1];
        let prev = parts[parts.len() - 2];
        if prev.len() == 2 && last.len() == 2 {
            let lang = format!("{}_{}", prev.to_ascii_lowercase(), last.to_ascii_uppercase());
            let dict = parts[..parts.len() - 2].join("_");
            return (dict, lang);
        }
    }
    if parts.len() >= 2 {
        let last = parts[parts.len() - 1];
        if last.len() == 2 {
            let dict = parts[..parts.len() - 1].join("_");
            return (dict, last.to_ascii_uppercase());
        }
    }
    (stem.to_string(), default_lang.to_string())
}

/// Parse PP2000/Lexia `.DBZ` filename into `(dict_name, lang)`.
/// Examples: `THESAUGB.DBZ` -> `("THESAU", "GB")`, `REF_THESAUFR.DBZ` -> `("REF_THESAU", "FR")`.
fn parse_dbz_filename(filename: &str, default_lang: &str) -> (String, String) {
    let stem = filename
        .rsplit('/')
        .next()
        .unwrap_or(filename)
        .trim_end_matches(".DBZ")
        .trim_end_matches(".dbz");
    let upper = stem.to_ascii_uppercase();

    for prefix in ["REF_THESAU", "THESAU"] {
        if let Some(rest) = upper.strip_prefix(prefix) {
            let clean = rest.trim_start_matches('_');
            if !clean.is_empty() {
                return (prefix.to_string(), clean.to_string());
            }
        }
    }
    (stem.to_string(), default_lang.to_string())
}

fn cmd_build(source_path: &Path, output_path: &Path, lang: &str) -> Result<()> {
    let source = DataSource::open(source_path)?;

    if let Some(parent) = output_path.parent() {
        if !parent.as_os_str().is_empty() {
            std::fs::create_dir_all(parent)?;
        }
    }
    if output_path.exists() {
        std::fs::remove_file(output_path)
            .with_context(|| format!("failed to replace existing {}", output_path.display()))?;
    }

    let mut pack = DataPack::create(output_path)
        .with_context(|| format!("failed to create DataPack at {}", output_path.display()))?;

    pack.set_meta("source", &source_path.display().to_string())?;
    pack.set_meta("lang", lang)?;

    // Always seed built-in PSA defaults so the pack is immediately usable
    pack.seed_builtin_psa_defaults()?;

    let mut summary = ImportSummary {
        source: source_path.display().to_string(),
        output: output_path.display().to_string(),
        lang: lang.to_string(),
        ..Default::default()
    };

    let files = source.list_candidate_files()?;
    info!(count = files.len(), "discovered candidate source files");

    let mut tree_files: Vec<&str> = Vec::new();
    let mut other_files: Vec<&str> = Vec::new();
    for rel_path in &files {
        if rel_path.to_ascii_lowercase().ends_with(".s") {
            tree_files.push(rel_path.as_str());
        } else {
            other_files.push(rel_path.as_str());
        }
    }

    for rel_path in other_files {
        let lower = rel_path.to_ascii_lowercase();
        let file_name = lower.rsplit('/').next().unwrap_or(&lower);

        if lower.ends_with(".du8") {
            let (dict, file_lang) = parse_du8_filename(rel_path, lang);
            if !matches_lang_filter(&file_lang, lang) {
                continue;
            }
            match source.read_bytes(rel_path).and_then(|b| {
                Du8Dictionary::parse(&b).map_err(|e| anyhow::anyhow!(e))
            }) {
                Ok(du8) => {
                    let entries: Vec<(u32, &str)> = du8.entries().collect();
                    let inserted = pack.insert_i18n_batch(&dict, &file_lang, &entries)?;
                    summary.du8_files += 1;
                    summary.i18n_strings += inserted;
                    debug!(file = %rel_path, dict = %dict, lang = %file_lang, count = inserted, "imported DU8");
                }
                Err(err) => {
                    warn!(file = %rel_path, error = %err, "failed to import DU8");
                    summary.warnings += 1;
                }
            }
        } else if lower.ends_with(".dbz") {
            let (dict, file_lang) = parse_dbz_filename(rel_path, lang);
            if !matches_lang_filter(&file_lang, lang) {
                continue;
            }
            match source.read_bytes(rel_path).and_then(|b| {
                DbzDictionary::parse(&b).map_err(|e| anyhow::anyhow!(e))
            }) {
                Ok(dbz) => {
                    let entries: Vec<(u32, &str)> = dbz.entries().collect();
                    let inserted = pack.insert_i18n_batch(&dict, &file_lang, &entries)?;
                    summary.dbz_files += 1;
                    summary.i18n_strings += inserted;
                    debug!(file = %rel_path, dict = %dict, lang = %file_lang, count = inserted, "imported DBZ");
                }
                Err(err) => {
                    warn!(file = %rel_path, error = %err, "failed to import DBZ");
                    summary.warnings += 1;
                }
            }
        } else if file_name == "euro5_mdf_tool.xml" {
            match source.read_bytes(rel_path).and_then(|b| {
                let xml = String::from_utf8_lossy(&b).into_owned();
                parse_euro5_mdf(&xml).map_err(|e| anyhow::anyhow!(e))
            }) {
                Ok(mdf) => {
                    for proto in &mdf.protocols {
                        let pin_mux = mdf.pin_muxes.iter().find(|pm| {
                            pm.bus_type.as_deref() == proto.bus_type.as_deref()
                        });
                        pack.insert_protocol(&ProtocolRecord {
                            name: proto.short_name.clone(),
                            bus_type: proto
                                .bus_type
                                .clone()
                                .unwrap_or_else(|| "UNKNOWN".to_string()),
                            baudrate: proto.baudrate,
                            sample_point: proto.sample_point,
                            pin_high: pin_mux.and_then(|p| p.pin_high),
                            pin_low: pin_mux.and_then(|p| p.pin_low),
                            descriptor_json: serde_json::to_string(proto).ok(),
                        })?;
                        summary.protocols += 1;
                    }
                }
                Err(err) => {
                    warn!(file = %rel_path, error = %err, "failed to import EURO5_MDF_Tool.xml");
                    summary.warnings += 1;
                }
            }
        } else if file_name == "codesdiag.xml" {
            match source.read_bytes(rel_path).and_then(|b| {
                let xml = String::from_utf8_lossy(&b).into_owned();
                parse_codes_diag(&xml).map_err(|e| anyhow::anyhow!(e))
            }) {
                Ok(codes) => {
                    for entry in &codes.entries {
                        pack.insert_van_gateway(
                            &entry.protocol_type,
                            &entry.ecu_family,
                            entry.byte_index,
                            entry.bit_index,
                        )?;
                        summary.van_gateways += 1;
                    }
                }
                Err(err) => {
                    warn!(file = %rel_path, error = %err, "failed to import CodesDIAG.xml");
                    summary.warnings += 1;
                }
            }
        } else if file_name == "swap.xml" {
            match source.read_bytes(rel_path).and_then(|b| {
                let xml = String::from_utf8_lossy(&b).into_owned();
                parse_swap_xml(&xml).map_err(|e| anyhow::anyhow!(e))
            }) {
                Ok(swaps) => {
                    for entry in &swaps {
                        let make = infer_psa_make(&entry.commercial_name);
                        pack.insert_vehicle(&VehicleRecord {
                            code: entry.project_code.clone(),
                            make: make.to_string(),
                            commercial_name: entry.commercial_name.clone(),
                            project_code: Some(entry.project_code.clone()),
                            architecture: None,
                            protocol: None,
                        })?;
                        summary.vehicles += 1;
                    }
                }
                Err(err) => {
                    warn!(file = %rel_path, error = %err, "failed to import Swap.xml");
                    summary.warnings += 1;
                }
            }
        } else if file_name == "made_in.xml" {
            match source.read_bytes(rel_path).and_then(|b| {
                let xml = String::from_utf8_lossy(&b).into_owned();
                parse_made_in_xml(&xml).map_err(|e| anyhow::anyhow!(e))
            }) {
                Ok(countries) => {
                    summary.countries += countries.len();
                    if let Ok(json) = serde_json::to_string(&countries) {
                        pack.set_meta("countries_json", &json)?;
                    }
                }
                Err(err) => {
                    warn!(file = %rel_path, error = %err, "failed to import Made_In.xml");
                    summary.warnings += 1;
                }
            }
        }
    }

    // Parallel read + parse of diagnostic tree (.s) files in batches, committed per batch
    let workers = std::thread::available_parallelism()
        .map(|n| n.get().min(16))
        .unwrap_or(8);
    let batch_size = workers * 64;
    for chunk in tree_files.chunks(batch_size) {
        let sub_size = (chunk.len() + workers - 1) / workers;
        let mut parsed_batch = Vec::with_capacity(chunk.len());
        let mut batch_warnings = 0usize;

        std::thread::scope(|s| {
            let mut handles = Vec::new();
            for sub in chunk.chunks(sub_size.max(1)) {
                let source_ref = &source;
                handles.push(s.spawn(move || {
                    let mut local_ok = Vec::with_capacity(sub.len());
                    let mut local_warn = 0usize;
                    for &rel_path in sub {
                        let lower = rel_path.to_ascii_lowercase();
                        let is_mdtep = lower.contains("/mdtep/") || lower.starts_with("mdtep/");
                        match source_ref.read_bytes(rel_path) {
                            Ok(raw) => {
                                let decoded_bytes = if is_mdtep { decode32(&raw) } else { raw };
                                let text = String::from_utf8_lossy(&decoded_bytes);
                                match parse_diagnostic_tree(&text) {
                                    Ok(tree) => local_ok.push((rel_path, tree)),
                                    Err(_) => local_warn += 1,
                                }
                            }
                            Err(_) => local_warn += 1,
                        }
                    }
                    (local_ok, local_warn)
                }));
            }
            for h in handles {
                if let Ok((ok_vec, w)) = h.join() {
                    parsed_batch.extend(ok_vec);
                    batch_warnings += w;
                }
            }
        });

        summary.warnings += batch_warnings;
        if !parsed_batch.is_empty() {
            pack.connection().execute_batch("BEGIN IMMEDIATE")?;
            for (rel_path, tree) in &parsed_batch {
                pack.insert_procedure(rel_path, tree)?;
                summary.procedures += 1;
            }
            pack.connection().execute_batch("COMMIT")?;
        }
    }

    let _ = pack.connection().execute_batch("PRAGMA wal_checkpoint(TRUNCATE);");

    let stats = pack.get_stats()?;
    let file_size = std::fs::metadata(output_path).map(|m| m.len()).unwrap_or(0);

    println!("=== PP2000 Data Pack Build Complete ===");
    println!("Source:           {}", summary.source);
    println!("Output:           {} ({})", summary.output, format_size(file_size));
    println!("Language filter:  {}", summary.lang);
    println!("---------------------------------------");
    println!(
        "Imported i18n:    {} strings ({} .DU8, {} .DBZ)",
        summary.i18n_strings, summary.du8_files, summary.dbz_files
    );
    println!("Imported trees:   {} procedures", summary.procedures);
    println!("Imported swaps:   {} vehicles (total in pack: {})", summary.vehicles, stats.vehicles);
    println!("Imported MDF:     {} protocols (total in pack: {})", summary.protocols, stats.protocols);
    println!("Imported VAN BSI: {} gateway bits (total in pack: {})", summary.van_gateways, stats.van_gateways);
    if summary.countries > 0 {
        println!("Imported regions: {} country codes (Made_In.xml)", summary.countries);
    }
    println!(
        "Seeded defaults:  {} VIN prefixes, {} DTCs, {} live params",
        stats.vin_prefixes, stats.dtcs, stats.params
    );
    if summary.warnings > 0 {
        println!("Warnings:         {} files skipped (set RUST_LOG=warn for details)", summary.warnings);
    }

    Ok(())
}

fn infer_psa_make(commercial_name: &str) -> &'static str {
    let upper = commercial_name.to_ascii_uppercase();
    if upper.starts_with("DS") {
        "DSAUTO"
    } else if upper.starts_with('C')
        || upper.contains("BERLINGO")
        || upper.contains("XSARA")
        || upper.contains("SAXO")
        || upper.contains("JUMPY")
        || upper.contains("JUMPER")
        || upper.contains("NEMO")
    {
        "CITROEN"
    } else {
        "PEUGEOT"
    }
}

fn cmd_inspect(pack_path: &Path) -> Result<()> {
    if !pack_path.exists() {
        bail!("pack file does not exist: {}", pack_path.display());
    }
    let pack = DataPack::open(pack_path)
        .with_context(|| format!("failed to open DataPack at {}", pack_path.display()))?;
    let stats = pack.get_stats()?;
    let file_size = std::fs::metadata(pack_path).map(|m| m.len()).unwrap_or(0);

    let schema_ver = pack
        .get_meta("schema_version")?
        .unwrap_or_else(|| "unknown".to_string());
    let lang = pack
        .get_meta("lang")?
        .unwrap_or_else(|| "default".to_string());
    let source = pack
        .get_meta("source")?
        .unwrap_or_else(|| "built-in".to_string());

    println!("=== PP2000 Data Pack Inspection ===");
    println!("File:            {} ({})", pack_path.display(), format_size(file_size));
    println!("Schema version:  {schema_ver}");
    println!("Language:        {lang}");
    println!("Source:          {source}");
    println!();
    println!("Table Counts:");
    println!("  vehicles      : {}", stats.vehicles);
    println!("  vin_prefixes  : {}", stats.vin_prefixes);
    println!("  ecu_variants  : {}", stats.ecu_variants);
    println!("  dtcs          : {}", stats.dtcs);
    println!("  params        : {}", stats.params);
    println!("  conv_forms    : {}", stats.conv_forms);
    println!("  states        : {}", stats.states);
    println!("  i18n          : {}", stats.i18n);
    println!("  procedures    : {}", stats.procedures);
    println!("  protocols     : {}", stats.protocols);
    println!("  van_gateways  : {}", stats.van_gateways);

    println!();
    println!("Sample Queries:");
    let sample_vin = "VF34C5FW09S123456";
    if let Some(vp) = pack.lookup_vin_prefix(sample_vin)? {
        println!(
            "  VIN {sample_vin} -> {} {} (project: {}, arch: {})",
            vp.make,
            vp.vehicle_code,
            vp.project_code.as_deref().unwrap_or("-"),
            vp.architecture.as_deref().unwrap_or("-")
        );
    }
    for code in ["P1351", "P1434", "U1218"] {
        if let Some(dtc) = pack.lookup_dtc(code, None)? {
            println!("  DTC {} [{}] -> {}", dtc.code, dtc.ecu_family, dtc.label);
        }
    }

    let vehicles = pack.list_vehicles()?;
    if !vehicles.is_empty() {
        println!();
        println!("Sample Vehicles (showing up to 10 of {}):", vehicles.len());
        for v in vehicles.iter().take(10) {
            println!(
                "  {:<10} {:<10} {:<24} project={:<6} arch={}",
                v.code,
                v.make,
                v.commercial_name,
                v.project_code.as_deref().unwrap_or("-"),
                v.architecture.as_deref().unwrap_or("-")
            );
        }
    }

    Ok(())
}

fn cmd_decode_file(format: DecodeFormat, input: &Path, limit: usize, json_out: bool) -> Result<()> {
    let bytes =
        std::fs::read(input).with_context(|| format!("failed to read {}", input.display()))?;

    match format {
        DecodeFormat::Du8 => {
            let dict = Du8Dictionary::parse(&bytes)?;
            if json_out {
                let sample: Vec<(u32, &str)> = dict.entries().take(limit).collect();
                println!(
                    "{}",
                    serde_json::to_string_pretty(&serde_json::json!({
                        "format": "DU8",
                        "slots": dict.capacity_slots(),
                        "populated": dict.len(),
                        "entries": sample,
                    }))?
                );
            } else {
                println!(
                    "DU8 Dictionary: {} populated entries ({} slots)",
                    dict.len(),
                    dict.capacity_slots()
                );
                for (id, text) in dict.entries().take(limit) {
                    println!("  [{id:>6}] {text}");
                }
            }
        }
        DecodeFormat::Dbz => {
            let dict = DbzDictionary::parse(&bytes)?;
            if json_out {
                let sample: Vec<(u32, &str)> = dict.entries().take(limit).collect();
                println!(
                    "{}",
                    serde_json::to_string_pretty(&serde_json::json!({
                        "format": "DBZ",
                        "slots": dict.capacity_slots(),
                        "populated": dict.len(),
                        "entries": sample,
                    }))?
                );
            } else {
                println!(
                    "DBZ Dictionary: {} populated entries ({} slots)",
                    dict.len(),
                    dict.capacity_slots()
                );
                for (id, text) in dict.entries().take(limit) {
                    println!("  [{id:>6}] {text}");
                }
            }
        }
        DecodeFormat::Decode32 => {
            let decoded = decode32(&bytes);
            let text = String::from_utf8_lossy(&decoded);
            if json_out {
                println!(
                    "{}",
                    serde_json::to_string_pretty(&serde_json::json!({
                        "format": "decode32",
                        "bytes": decoded.len(),
                        "text": text,
                    }))?
                );
            } else {
                print!("{text}");
            }
        }
        DecodeFormat::Ligne => {
            let lines = decode_ligne_cod(&bytes);
            if json_out {
                let sample: Vec<&String> = lines.iter().take(limit).collect();
                println!(
                    "{}",
                    serde_json::to_string_pretty(&serde_json::json!({
                        "format": "LIGNE.COD",
                        "total_lines": lines.len(),
                        "lines": sample,
                    }))?
                );
            } else {
                println!("LIGNE.COD: {} LCD lines (showing up to {limit})", lines.len());
                for (idx, line) in lines.iter().take(limit).enumerate() {
                    println!("  [{idx:>4}] |{line}|");
                }
            }
        }
        DecodeFormat::Tree => {
            let plain = String::from_utf8_lossy(&bytes);
            let tree = match parse_diagnostic_tree(&plain) {
                Ok(t) => t,
                Err(_) => {
                    let dec = decode32(&bytes);
                    let dec_str = String::from_utf8_lossy(&dec);
                    parse_diagnostic_tree(&dec_str)?
                }
            };
            if json_out {
                println!("{}", serde_json::to_string_pretty(&tree)?);
            } else {
                println!(
                    "DiagnosticTree ({:?}): name={:?} title={:?} role={:?} nodes={}",
                    tree.format,
                    tree.name,
                    tree.title,
                    tree.role,
                    tree.nodes.len()
                );
                for node in tree.nodes.iter().take(limit) {
                    println!(
                        "  ident={:?} pos={:?} dest={:?} kind={:?}",
                        node.ident, node.pos, node.dest, node.kind
                    );
                }
            }
        }
        DecodeFormat::Proto68k => {
            let file_name = input
                .file_name()
                .and_then(|n| n.to_str())
                .unwrap_or("")
                .to_ascii_uppercase();
            if file_name.starts_with("C_") || bytes.len() <= 32 {
                let cfg = Config68k::parse(&bytes)?;
                if json_out {
                    println!("{}", serde_json::to_string_pretty(&cfg)?);
                } else {
                    println!(
                        "Config68k: channel={} rev={} mode={} bus={} flags={}",
                        cfg.channel, cfg.revision, cfg.mode, cfg.bus_code, cfg.flags
                    );
                }
            } else {
                let proto = Protocol68k::parse(&bytes)?;
                if json_out {
                    println!("{}", serde_json::to_string_pretty(&proto)?);
                } else {
                    println!("Protocol68k: {} records", proto.records.len());
                    for rec in proto.records.iter().take(limit) {
                        println!(
                            "  [{:>2}] baud={:?} timing={:?}:{:?}{:?} raw={}",
                            rec.index,
                            rec.baud_rate,
                            rec.timing_label,
                            rec.timing_value,
                            rec.timing_unit,
                            rec.raw.trim()
                        );
                    }
                }
            }
        }
        DecodeFormat::Pro => {
            let proto = ProtocolPro::parse(&bytes)?;
            if json_out {
                println!("{}", serde_json::to_string_pretty(&proto)?);
            } else {
                println!("ProtocolPro: {} TLV records", proto.records.len());
                for (idx, rec) in proto.records.iter().take(limit).enumerate() {
                    println!("  [{idx:>3}] {rec:?}");
                }
            }
        }
    }

    Ok(())
}

fn format_size(bytes: u64) -> String {
    if bytes >= 1024 * 1024 {
        format!("{:.2} MB", bytes as f64 / (1024.0 * 1024.0))
    } else if bytes >= 1024 {
        format!("{:.1} KB", bytes as f64 / 1024.0)
    } else {
        format!("{bytes} B")
    }
}
