//! `pp2000-mcp` — Model Context Protocol (MCP) Server for Native PP2000 / DiagBox Diagnostics.
//!
//! Exposes 3-Tier safety-gated automotive diagnostic tools over newline-delimited `stdio`
//! (for Claude Desktop, Cursor, Antigravity, Codex) or authenticated HTTP (`--http 127.0.0.1:7337 --token <secret>`).

mod policy;
mod server;
mod tools;

use crate::policy::SafetyMode;
use crate::server::{run_http, run_stdio, McpServer};
use crate::tools::McpAppState;
use clap::{Parser, ValueEnum};
use std::path::PathBuf;
use std::sync::Arc;
use tracing::{info, warn};
use tracing_subscriber::EnvFilter;

#[derive(Debug, Clone, Copy, ValueEnum)]
enum CliSafetyMode {
    /// Only Tier 0 read-only tools are permitted.
    ReadOnly,
    /// Tier 0 auto-approved; Tier 1 requires confirm=true; Tier 2 creates human-approval proposals.
    Standard,
    /// Tier 0 & Tier 1 auto-approved (with snapshots); Tier 2 still requires human approval.
    Expert,
}

impl From<CliSafetyMode> for SafetyMode {
    fn from(value: CliSafetyMode) -> Self {
        match value {
            CliSafetyMode::ReadOnly => SafetyMode::ReadOnlyStrict,
            CliSafetyMode::Standard => SafetyMode::StandardWithApproval,
            CliSafetyMode::Expert => SafetyMode::WorkshopExpert,
        }
    }
}

#[derive(Debug, Parser)]
#[command(
    name = "pp2000-mcp",
    version,
    about = "COCK2000 (CAN & OBD Communication Kit 2000) Model Context Protocol (MCP) server with 3-tier automotive safety policy"
)]
struct Cli {
    /// VCI adapter URI: mock, stn-tcp://host:port, socketcan://can0, or actia-usb
    #[arg(long, default_value = "mock")]
    adapter: String,

    /// Optional path to a compiled pp2000.pack SQLite diagnostic database
    #[arg(long)]
    pack: Option<PathBuf>,

    /// Optional path to a My Garage SQLite database (defaults to in-memory)
    #[arg(long)]
    garage: Option<PathBuf>,

    /// Serve MCP over HTTP POST /mcp at this address (e.g. 127.0.0.1:7337). Omit for stdio mode.
    #[arg(long)]
    http: Option<String>,

    /// Bearer token required in `Authorization: Bearer <token>` when using `--http`
    #[arg(long)]
    token: Option<String>,

    /// Automotive safety policy mode
    #[arg(long, value_enum, default_value_t = CliSafetyMode::Standard)]
    safety_mode: CliSafetyMode,
}

#[tokio::main]
async fn main() -> anyhow::Result<()> {
    // Always log to stderr so stdout remains clean for stdio JSON-RPC framing.
    tracing_subscriber::fmt()
        .with_env_filter(
            EnvFilter::try_from_default_env().unwrap_or_else(|_| EnvFilter::new("info")),
        )
        .with_writer(std::io::stderr)
        .init();

    let cli = Cli::parse();
    let safety_mode: SafetyMode = cli.safety_mode.into();

    info!(
        adapter = %cli.adapter,
        safety_mode = ?safety_mode,
        "Initializing pp2000-mcp state"
    );

    let state = McpAppState::new(
        &cli.adapter,
        cli.pack.as_deref(),
        cli.garage.as_deref(),
        safety_mode,
    )
    .await?;

    let server = Arc::new(McpServer::new(Arc::new(state)));

    if let Some(bind_addr) = cli.http {
        let token = match cli.token {
            Some(t) if !t.trim().is_empty() => t,
            _ => {
                warn!("--http specified without --token; using default local pairing token '482917'");
                "482917".to_string()
            }
        };
        run_http(server, &bind_addr, token).await?;
    } else {
        run_stdio(server).await?;
    }

    Ok(())
}
