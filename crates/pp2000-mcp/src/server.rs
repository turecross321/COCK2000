//! Full Model Context Protocol (MCP) JSON-RPC 2.0 Server over `stdio` and HTTP (`POST /mcp`).
//!
//! Supported MCP methods:
//! - `initialize`
//! - `notifications/initialized`
//! - `ping`
//! - `tools/list`
//! - `tools/call`
//! - `resources/list`
//! - `resources/read`

use crate::tools::{call_tool, read_resource, resource_definitions, tool_definitions, McpAppState};
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};
use std::sync::Arc;
use tokio::io::{AsyncBufReadExt, AsyncReadExt, AsyncWriteExt, BufReader};
use tokio::net::{TcpListener, TcpStream};
use tracing::{debug, error, info, warn};

/// MCP protocol version advertised during `initialize`.
pub const MCP_PROTOCOL_VERSION: &str = "2024-11-05";

/// Incoming JSON-RPC 2.0 request or notification.
#[derive(Debug, Clone, Deserialize)]
pub struct JsonRpcRequest {
    pub jsonrpc: Option<String>,
    pub id: Option<Value>,
    pub method: String,
    #[serde(default)]
    pub params: Value,
}

/// Outgoing JSON-RPC 2.0 response.
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct JsonRpcResponse {
    pub jsonrpc: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub id: Option<Value>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub result: Option<Value>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub error: Option<JsonRpcError>,
}

/// JSON-RPC 2.0 error object.
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct JsonRpcError {
    pub code: i64,
    pub message: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub data: Option<Value>,
}

impl JsonRpcResponse {
    pub fn ok(id: Option<Value>, result: Value) -> Self {
        Self {
            jsonrpc: "2.0".into(),
            id,
            result: Some(result),
            error: None,
        }
    }

    pub fn err(id: Option<Value>, code: i64, message: impl Into<String>, data: Option<Value>) -> Self {
        Self {
            jsonrpc: "2.0".into(),
            id,
            result: None,
            error: Some(JsonRpcError {
                code,
                message: message.into(),
                data,
            }),
        }
    }
}

/// Core MCP server wrapping [`McpAppState`].
pub struct McpServer {
    pub state: Arc<McpAppState>,
}

impl McpServer {
    pub fn new(state: Arc<McpAppState>) -> Self {
        Self { state }
    }

    /// Process a single JSON-RPC 2.0 message line and return an optional serialized JSON response.
    ///
    /// Returns `None` for notifications (requests with no `id`, e.g. `notifications/initialized`).
    pub async fn handle_json_str(&self, raw: &str) -> Option<String> {
        let trimmed = raw.trim();
        if trimmed.is_empty() {
            return None;
        }

        let req: JsonRpcRequest = match serde_json::from_str(trimmed) {
            Ok(r) => r,
            Err(e) => {
                let resp = JsonRpcResponse::err(None, -32700, format!("Parse error: {e}"), None);
                return serde_json::to_string(&resp).ok();
            }
        };

        self.handle_request(req)
            .await
            .and_then(|resp| serde_json::to_string(&resp).ok())
    }

    /// Dispatch a parsed [`JsonRpcRequest`].
    pub async fn handle_request(&self, req: JsonRpcRequest) -> Option<JsonRpcResponse> {
        debug!(method = %req.method, id = ?req.id, "MCP request received");

        // JSON-RPC 2.0 notifications omit `id` and expect no response.
        if req.method == "notifications/initialized" || req.method.starts_with("notifications/") {
            return None;
        }

        let id = req.id.clone();

        if let Some(ref version) = req.jsonrpc {
            if version != "2.0" {
                return Some(JsonRpcResponse::err(
                    id,
                    -32600,
                    format!("Unsupported jsonrpc version '{version}', expected '2.0'"),
                    None,
                ));
            }
        }

        let resp = match req.method.as_str() {
            "initialize" => JsonRpcResponse::ok(
                id,
                json!({
                    "protocolVersion": MCP_PROTOCOL_VERSION,
                    "capabilities": {
                        "tools": { "listChanged": false },
                        "resources": { "subscribe": false, "listChanged": false }
                    },
                    "serverInfo": {
                        "name": "pp2000-mcp",
                        "version": env!("CARGO_PKG_VERSION")
                    },
                    "instructions": "COCK2000 (CAN & OBD Communication Kit 2000) native Peugeot/PSA automotive diagnostic MCP server. Tier 0 read tools execute immediately; Tier 1 tools require confirm=true; Tier 2 actuator tests and telecoding NEVER execute directly and create PendingApproval proposals requiring human confirmation and >= 12.0V battery voltage."
                }),
            ),

            "ping" => JsonRpcResponse::ok(id, json!({})),

            "tools/list" => JsonRpcResponse::ok(
                id,
                json!({
                    "tools": tool_definitions()
                }),
            ),

            "tools/call" => {
                let Some(tool_name) = req.params.get("name").and_then(Value::as_str) else {
                    return Some(JsonRpcResponse::err(
                        id,
                        -32602,
                        "Missing required parameter 'name' in tools/call",
                        None,
                    ));
                };
                let args = req
                    .params
                    .get("arguments")
                    .cloned()
                    .unwrap_or_else(|| json!({}));

                let exec = call_tool(&self.state, tool_name, &args).await;
                let text = serde_json::to_string_pretty(&exec.payload)
                    .unwrap_or_else(|_| exec.payload.to_string());

                JsonRpcResponse::ok(
                    id,
                    json!({
                        "content": [
                            {
                                "type": "text",
                                "text": text
                            }
                        ],
                        "structuredContent": exec.payload,
                        "isError": exec.is_error
                    }),
                )
            }

            "resources/list" => JsonRpcResponse::ok(
                id,
                json!({
                    "resources": resource_definitions()
                }),
            ),

            "resources/read" => {
                let Some(uri) = req.params.get("uri").and_then(Value::as_str) else {
                    return Some(JsonRpcResponse::err(
                        id,
                        -32602,
                        "Missing required parameter 'uri' in resources/read",
                        None,
                    ));
                };

                match read_resource(&self.state, uri).await {
                    Ok((mime_type, text)) => JsonRpcResponse::ok(
                        id,
                        json!({
                            "contents": [
                                {
                                    "uri": uri,
                                    "mimeType": mime_type,
                                    "text": text
                                }
                            ]
                        }),
                    ),
                    Err(msg) => JsonRpcResponse::err(id, -32002, msg, None),
                }
            }

            other => JsonRpcResponse::err(id, -32601, format!("Method not found: {other}"), None),
        };

        Some(resp)
    }
}

/// Run the MCP server over newline-delimited `stdio` (for Claude Desktop, Cursor, Antigravity, etc.).
pub async fn run_stdio(server: Arc<McpServer>) -> anyhow::Result<()> {
    info!("Starting pp2000-mcp over stdio (newline-delimited JSON-RPC 2.0)");
    let stdin = tokio::io::stdin();
    let mut stdout = tokio::io::stdout();
    let mut reader = BufReader::new(stdin);
    let mut line = String::new();

    loop {
        line.clear();
        let bytes = reader.read_line(&mut line).await?;
        if bytes == 0 {
            debug!("EOF on stdin, shutting down stdio MCP server");
            break;
        }
        if let Some(response_json) = server.handle_json_str(&line).await {
            stdout.write_all(response_json.as_bytes()).await?;
            stdout.write_all(b"\n").await?;
            stdout.flush().await?;
        }
    }

    Ok(())
}

/// Run the MCP server over HTTP (`POST /mcp` with `Authorization: Bearer <token>`).
pub async fn run_http(server: Arc<McpServer>, bind_addr: &str, token: String) -> anyhow::Result<()> {
    let listener = TcpListener::bind(bind_addr).await?;
    let actual_addr = listener.local_addr()?;
    info!(addr = %actual_addr, "Starting pp2000-mcp HTTP server (POST /mcp)");

    let expected_auth = Arc::new(format!("Bearer {token}"));

    loop {
        let (stream, peer) = listener.accept().await?;
        let srv = Arc::clone(&server);
        let auth = Arc::clone(&expected_auth);
        tokio::spawn(async move {
            if let Err(e) = handle_http_connection(stream, srv, &auth).await {
                warn!(peer = %peer, error = %e, "HTTP connection error");
            }
        });
    }
}

/// Handle a single HTTP/1.1 connection for `/mcp` and `/health`.
pub async fn handle_http_connection(
    mut stream: TcpStream,
    server: Arc<McpServer>,
    expected_auth: &str,
) -> anyhow::Result<()> {
    let mut buf = Vec::with_capacity(4096);
    let mut tmp = [0u8; 2048];
    let header_end;

    // Read until CRLFCRLF header terminator (cap at 64 KiB for headers).
    loop {
        let n = stream.read(&mut tmp).await?;
        if n == 0 {
            return Ok(());
        }
        buf.extend_from_slice(&tmp[..n]);
        if let Some(pos) = find_subsequence(&buf, b"\r\n\r\n") {
            header_end = pos + 4;
            break;
        }
        if buf.len() > 65_536 {
            write_http_response(&mut stream, 431, "Request Header Fields Too Large", "application/json", r#"{"error":"headers too large"}"#).await?;
            return Ok(());
        }
    }

    let header_text = String::from_utf8_lossy(&buf[..header_end - 4]).into_owned();
    let mut lines = header_text.lines();
    let request_line = lines.next().unwrap_or_default();
    let mut parts = request_line.split_whitespace();
    let method = parts.next().unwrap_or("").to_string();
    let path = parts.next().unwrap_or("").to_string();

    let mut content_length: usize = 0;
    let mut auth_header: Option<String> = None;

    for line in lines {
        if let Some((k, v)) = line.split_once(':') {
            let key = k.trim().to_ascii_lowercase();
            let val = v.trim();
            if key == "content-length" {
                content_length = val.parse::<usize>().unwrap_or(0);
            } else if key == "authorization" {
                auth_header = Some(val.to_string());
            }
        }
    }

    if content_length > 4 * 1024 * 1024 {
        write_http_response(&mut stream, 413, "Payload Too Large", "application/json", r#"{"error":"body too large"}"#).await?;
        return Ok(());
    }

    // Read remaining body bytes if not already buffered.
    while buf.len() < header_end + content_length {
        let n = stream.read(&mut tmp).await?;
        if n == 0 {
            break;
        }
        buf.extend_from_slice(&tmp[..n]);
    }

    // CORS preflight
    if method == "OPTIONS" {
        write_http_response(&mut stream, 204, "No Content", "text/plain", "").await?;
        return Ok(());
    }

    // Unauthenticated health endpoint
    if method == "GET" && path == "/health" {
        let body = json!({
            "status": "ok",
            "server": "pp2000-mcp",
            "version": env!("CARGO_PKG_VERSION"),
            "adapter": server.state.adapter_uri,
        })
        .to_string();
        write_http_response(&mut stream, 200, "OK", "application/json", &body).await?;
        return Ok(());
    }

    if method != "POST" || path != "/mcp" {
        write_http_response(
            &mut stream,
            404,
            "Not Found",
            "application/json",
            r#"{"error":"use POST /mcp"}"#,
        )
        .await?;
        return Ok(());
    }

    // Enforce Bearer token auth
    if auth_header.as_deref() != Some(expected_auth) {
        write_http_response(
            &mut stream,
            401,
            "Unauthorized",
            "application/json",
            r#"{"error":"missing or invalid Authorization: Bearer <token> header"}"#,
        )
        .await?;
        return Ok(());
    }

    let body_bytes = &buf[header_end..(header_end + content_length).min(buf.len())];
    let body_str = match std::str::from_utf8(body_bytes) {
        Ok(s) => s,
        Err(e) => {
            error!(error = %e, "Invalid UTF-8 in HTTP /mcp body");
            write_http_response(
                &mut stream,
                400,
                "Bad Request",
                "application/json",
                r#"{"error":"body must be valid UTF-8 JSON"}"#,
            )
            .await?;
            return Ok(());
        }
    };

    match server.handle_json_str(body_str).await {
        Some(resp_json) => {
            write_http_response(&mut stream, 200, "OK", "application/json", &resp_json).await?;
        }
        None => {
            write_http_response(&mut stream, 202, "Accepted", "application/json", "{}").await?;
        }
    }

    Ok(())
}

async fn write_http_response(
    stream: &mut TcpStream,
    status: u16,
    reason: &str,
    content_type: &str,
    body: &str,
) -> anyhow::Result<()> {
    let header = format!(
        "HTTP/1.1 {status} {reason}\r\n\
         Content-Type: {content_type}\r\n\
         Content-Length: {}\r\n\
         Access-Control-Allow-Origin: *\r\n\
         Access-Control-Allow-Headers: Authorization, Content-Type\r\n\
         Access-Control-Allow-Methods: POST, GET, OPTIONS\r\n\
         Connection: close\r\n\r\n",
        body.len()
    );
    stream.write_all(header.as_bytes()).await?;
    if !body.is_empty() {
        stream.write_all(body.as_bytes()).await?;
    }
    stream.flush().await?;
    Ok(())
}

fn find_subsequence(haystack: &[u8], needle: &[u8]) -> Option<usize> {
    haystack
        .windows(needle.len())
        .position(|window| window == needle)
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::policy::{ProposalStatus, SafetyMode};

    async fn make_test_server() -> Arc<McpServer> {
        let state = McpAppState::new("mock", None, None, SafetyMode::StandardWithApproval)
            .await
            .expect("mock adapter state should initialize");
        Arc::new(McpServer::new(Arc::new(state)))
    }

    async fn rpc(server: &McpServer, payload: Value) -> JsonRpcResponse {
        let raw = server
            .handle_json_str(&payload.to_string())
            .await
            .expect("expected JSON-RPC response");
        serde_json::from_str(&raw).expect("valid JSON-RPC response")
    }

    #[tokio::test]
    async fn mcp_initialize_ping_and_tools_list() {
        let server = make_test_server().await;

        let init = rpc(
            &server,
            json!({
                "jsonrpc": "2.0",
                "id": 1,
                "method": "initialize",
                "params": {
                    "protocolVersion": "2024-11-05",
                    "clientInfo": { "name": "test-client", "version": "1.0" },
                    "capabilities": {}
                }
            }),
        )
        .await;
        assert!(init.error.is_none());
        let res = init.result.unwrap();
        assert_eq!(res["protocolVersion"], MCP_PROTOCOL_VERSION);
        assert_eq!(res["serverInfo"]["name"], "pp2000-mcp");

        // Notification returns None
        let notif = server
            .handle_json_str(r#"{"jsonrpc":"2.0","method":"notifications/initialized"}"#)
            .await;
        assert!(notif.is_none());

        // Ping
        let ping = rpc(&server, json!({"jsonrpc": "2.0", "id": 2, "method": "ping"})).await;
        assert!(ping.error.is_none());

        // tools/list
        let list = rpc(
            &server,
            json!({"jsonrpc": "2.0", "id": 3, "method": "tools/list"}),
        )
        .await;
        let tools = list.result.unwrap()["tools"].as_array().unwrap().clone();
        let names: Vec<&str> = tools
            .iter()
            .filter_map(|t| t["name"].as_str())
            .collect();
        for expected in [
            "pp2000_adapter_info",
            "pp2000_read_vin",
            "pp2000_decode_dam",
            "pp2000_global_test",
            "pp2000_read_dtcs",
            "pp2000_correlate_dtcs",
            "pp2000_read_live_pids",
            "pp2000_lookup_dtc",
            "pp2000_bus_log",
            "pp2000_garage_list",
            "pp2000_clear_dtcs",
            "pp2000_ui_focus",
            "pp2000_propose_actuator_test",
            "pp2000_propose_telecoding",
            "pp2000_raw_uds_read",
        ] {
            assert!(
                names.contains(&expected),
                "tools/list missing expected tool '{expected}'"
            );
        }
    }

    #[tokio::test]
    async fn tier0_tools_succeed_against_mock_adapter() {
        let server = make_test_server().await;

        // 1. pp2000_read_vin
        let vin_resp = rpc(
            &server,
            json!({
                "jsonrpc": "2.0",
                "id": 10,
                "method": "tools/call",
                "params": { "name": "pp2000_read_vin", "arguments": {} }
            }),
        )
        .await;
        let vin_result = vin_resp.result.unwrap();
        assert_eq!(vin_result["isError"], false);
        let vin = vin_result["structuredContent"]["vin"].as_str().unwrap();
        assert_eq!(vin.len(), 17, "expected 17-char VIN, got '{vin}'");

        // 2. pp2000_decode_dam
        let dam_resp = rpc(
            &server,
            json!({
                "jsonrpc": "2.0",
                "id": 11,
                "method": "tools/call",
                "params": { "name": "pp2000_decode_dam", "arguments": { "dam": "1184289" } }
            }),
        )
        .await;
        let dam_result = dam_resp.result.unwrap();
        assert_eq!(dam_result["isError"], false);
        assert_eq!(dam_result["structuredContent"]["dam_info"]["opr"], 11842);
        assert_eq!(
            dam_result["structuredContent"]["dam_info"]["factory_code"],
            "89"
        );

        // 3. pp2000_global_test
        let gt_resp = rpc(
            &server,
            json!({
                "jsonrpc": "2.0",
                "id": 12,
                "method": "tools/call",
                "params": { "name": "pp2000_global_test", "arguments": {} }
            }),
        )
        .await;
        let gt_result = gt_resp.result.unwrap();
        assert_eq!(gt_result["isError"], false);
        assert!(
            gt_result["structuredContent"]["ecus_present"]
                .as_u64()
                .unwrap()
                >= 3
        );

        // 4. pp2000_correlate_dtcs
        let corr_resp = rpc(
            &server,
            json!({
                "jsonrpc": "2.0",
                "id": 13,
                "method": "tools/call",
                "params": { "name": "pp2000_correlate_dtcs", "arguments": {} }
            }),
        )
        .await;
        let corr_result = corr_resp.result.unwrap();
        assert_eq!(corr_result["isError"], false);
        assert!(corr_result["structuredContent"]["report"]["summary"]
            .as_str()
            .is_some());
    }

    #[tokio::test]
    async fn tier2_proposals_never_execute_and_include_voltage_interlock() {
        let server = make_test_server().await;

        // Propose telecoding
        let tele_resp = rpc(
            &server,
            json!({
                "jsonrpc": "2.0",
                "id": 20,
                "method": "tools/call",
                "params": {
                    "name": "pp2000_propose_telecoding",
                    "arguments": {
                        "ecu_id": "BSI",
                        "parameter": "Daytime Running Lights (DRL)",
                        "current_value": "Disabled",
                        "proposed_value": "Dedicated DRL Bulbs",
                        "zone_hex": "21 04 02 -> 21 04 01",
                        "reason": "Customer requested DRL activation"
                    }
                }
            }),
        )
        .await;
        let tele_res = tele_resp.result.unwrap();
        assert_eq!(tele_res["isError"], false);
        let sc = &tele_res["structuredContent"];
        assert_eq!(sc["status"], "pending_approval");
        assert_eq!(sc["executed"], false);
        assert_eq!(sc["tier"], "physical_or_write");
        assert_eq!(sc["proposal"]["voltage_interlock"]["min_required_v"], 12.0);
        assert_eq!(sc["proposal"]["voltage_interlock"]["passed"], true);
        let proposal_id = sc["proposal"]["id"].as_str().unwrap().to_string();

        // Propose actuator test
        let act_resp = rpc(
            &server,
            json!({
                "jsonrpc": "2.0",
                "id": 21,
                "method": "tools/call",
                "params": {
                    "name": "pp2000_propose_actuator_test",
                    "arguments": {
                        "ecu_id": "ECM_UDS",
                        "actuator": "Turbo VGT Solenoid Valve",
                        "command": "50% duty cycle for 5s"
                    }
                }
            }),
        )
        .await;
        let act_res = act_resp.result.unwrap();
        assert_eq!(act_res["isError"], false);
        assert_eq!(act_res["structuredContent"]["status"], "pending_approval");
        assert_eq!(act_res["structuredContent"]["executed"], false);

        // Human operator approves the telecoding proposal via host API (not AI tool)
        let approved = server
            .state
            .approve_proposal(&proposal_id)
            .await
            .expect("approval should succeed with mock >= 12.0V");
        assert_eq!(approved.status, ProposalStatus::Approved);
    }

    #[tokio::test]
    async fn raw_uds_blocks_write_services_and_allows_read() {
        let server = make_test_server().await;

        // Blocked: 2E WriteDataByIdentifier
        let write_resp = rpc(
            &server,
            json!({
                "jsonrpc": "2.0",
                "id": 30,
                "method": "tools/call",
                "params": {
                    "name": "pp2000_raw_uds_read",
                    "arguments": {
                        "ecu_id": "ECM_UDS",
                        "hex": "2E F1 90 56 46 33"
                    }
                }
            }),
        )
        .await;
        let write_res = write_resp.result.unwrap();
        assert_eq!(write_res["isError"], true);
        assert_eq!(write_res["structuredContent"]["blocked"], true);
        assert_eq!(write_res["structuredContent"]["blocked_sid"], "0x2E");
        assert_eq!(
            write_res["structuredContent"]["required_tier"],
            "physical_or_write"
        );

        // Allowed: 22 F1 90 ReadDataByIdentifier (VIN)
        let read_resp = rpc(
            &server,
            json!({
                "jsonrpc": "2.0",
                "id": 31,
                "method": "tools/call",
                "params": {
                    "name": "pp2000_raw_uds_read",
                    "arguments": {
                        "ecu_id": "ECM_UDS",
                        "hex": "22 F1 90"
                    }
                }
            }),
        )
        .await;
        let read_res = read_resp.result.unwrap();
        assert_eq!(read_res["isError"], false);
        assert_eq!(read_res["structuredContent"]["sid"], "0x22");
    }

    #[tokio::test]
    async fn tier1_clear_dtcs_requires_confirm_and_takes_snapshot() {
        let server = make_test_server().await;

        // Without confirm -> rejected
        let unconfirmed = rpc(
            &server,
            json!({
                "jsonrpc": "2.0",
                "id": 40,
                "method": "tools/call",
                "params": {
                    "name": "pp2000_clear_dtcs",
                    "arguments": { "ecu_id": "ECM_UDS" }
                }
            }),
        )
        .await;
        let u_res = unconfirmed.result.unwrap();
        assert_eq!(u_res["isError"], true);
        assert_eq!(u_res["structuredContent"]["requires_confirmation"], true);

        // With confirm: true -> succeeds with pre_action_snapshot
        let confirmed = rpc(
            &server,
            json!({
                "jsonrpc": "2.0",
                "id": 41,
                "method": "tools/call",
                "params": {
                    "name": "pp2000_clear_dtcs",
                    "arguments": { "ecu_id": "ECM_UDS", "confirm": true }
                }
            }),
        )
        .await;
        let c_res = confirmed.result.unwrap();
        assert_eq!(c_res["isError"], false);
        assert_eq!(c_res["structuredContent"]["cleared"], true);
        assert!(c_res["structuredContent"]["pre_action_snapshot"]["id"]
            .as_str()
            .is_some());
    }

    #[tokio::test]
    async fn http_transport_enforces_bearer_token() {
        let server = make_test_server().await;
        let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
        let addr = listener.local_addr().unwrap();

        let srv_clone = Arc::clone(&server);
        let handle = tokio::spawn(async move {
            for _ in 0..2 {
                let (stream, _) = listener.accept().await.unwrap();
                let srv = Arc::clone(&srv_clone);
                tokio::spawn(async move {
                    let _ = handle_http_connection(stream, srv, "Bearer secret-482917").await;
                });
            }
        });

        // 1. Unauthorized request -> 401
        let mut s1 = TcpStream::connect(addr).await.unwrap();
        let body = r#"{"jsonrpc":"2.0","id":1,"method":"ping"}"#;
        let req1 = format!(
            "POST /mcp HTTP/1.1\r\nHost: localhost\r\nContent-Length: {}\r\n\r\n{}",
            body.len(),
            body
        );
        s1.write_all(req1.as_bytes()).await.unwrap();
        let mut resp1 = String::new();
        s1.read_to_string(&mut resp1).await.unwrap();
        assert!(resp1.starts_with("HTTP/1.1 401"), "expected 401, got {resp1}");

        // 2. Authorized request -> 200 OK with JSON-RPC result
        let mut s2 = TcpStream::connect(addr).await.unwrap();
        let req2 = format!(
            "POST /mcp HTTP/1.1\r\nHost: localhost\r\nAuthorization: Bearer secret-482917\r\nContent-Length: {}\r\n\r\n{}",
            body.len(),
            body
        );
        s2.write_all(req2.as_bytes()).await.unwrap();
        let mut resp2 = String::new();
        s2.read_to_string(&mut resp2).await.unwrap();
        assert!(resp2.starts_with("HTTP/1.1 200"), "expected 200, got {resp2}");
        assert!(resp2.contains(r#""result":{}"#), "expected empty ping result, got {resp2}");

        handle.abort();
    }
}
