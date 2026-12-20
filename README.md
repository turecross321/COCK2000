<img src="assets/icon.svg" width="64" height="64" alt="">

# COCK2000
### **C**AN & **O**BD **C**ommunication **K**it **2000**

A native, cross-platform (**Linux, Windows, Android, iOS**) diagnostic platform for **Peugeot, Citroën, DS, and PSA/Stellantis** vehicles—built from the ground up in **Rust + Flutter** as a modern replacement for legacy DiagBox and Peugeot Planet 2000.

## Highlights
- **Zero Windows VM Required**: Native pure-Rust **Actia Evolution XS / Lexia-3** USB driver (`VID 0x103A`), **STN2120/2255 & ELM327** (BLE / Wi-Fi / USB), and Linux **SocketCAN** support.
- **Full PSA Protocol Stack**: ISO-TP (standard & PSA unpadded variable DLC), UDS (ISO 14229), PSA KWP2000-on-CAN (`0x6xx`/`0x7xx`), K-Line, and 13-ECU Global Test scanner.
- **Original DiagBox Assets & Data Pack**: Offline importer (`pp2000-importer`) compiles `.DU8`/`.DBZ` dictionaries, IPSA `.s` / `Decode32` diagnostic trees, VAN gateways, and protocols into a single SQLite `pp2000.pack`, with all original DiagBox car artwork preserved in `app/assets/vehicles/`.
- **Modern Workshop UI**: Dual Garage Dark & Daylight High-Contrast themes, 4-form-factor responsive layout, interactive PSA Bus Topology, 60/120fps Oscilloscope, DPF/FAP & Eolys Command Center, Diff-based Telecoding with Rollback, and PSA DAM/OPR/RPO Decoder.
- **Scriptable CLI & Coding-Agent Friendly**: Full `pp2000-cli` with `--json` output (plus standalone `pp2000-mcp` server) so Claude Code, Codex, Cursor, or shell scripts can run scans, read DTCs, decode DAM/OPR codes, and inspect live PIDs directly from the terminal.

## Quick Start
```bash
# Run full Rust test suite (8 crates)
cargo test --workspace

# CLI diagnostic commands (add --json for machine-readable / AI-agent output)
cargo run -p pp2000-cli -- --adapter mock adapters
cargo run -p pp2000-cli -- --adapter mock --pack data/pp2000.pack vin --json
cargo run -p pp2000-cli -- --adapter mock --pack data/pp2000.pack scan --json
cargo run -p pp2000-cli -- --adapter mock --pack data/pp2000.pack dtc read --ecu ECM_UDS --json
cargo run -p pp2000-cli -- --adapter mock --pack data/pp2000.pack live --ecu ECM_UDS --json
cargo run -p pp2000-cli -- --pack data/pp2000.pack demo

# Optional standalone MCP server for Claude Code / Codex / Cursor
cargo run -p pp2000-mcp -- --adapter mock --pack data/pp2000.pack

# Run Flutter UI tests
cd app && flutter test

# Launch desktop UI with fake Peugeot 308 T7 data + live CLI control mode
./pp2000_app --fake-data --cli-control

# Drive the running GUI from your terminal or Claude Code and watch it happen live!
cargo run -p pp2000-cli -- --ui scan
cargo run -p pp2000-cli -- --ui dtc read --ecu EDC16C34
cargo run -p pp2000-cli -- --ui live --ecu EDC16C34
cargo run -p pp2000-cli -- --ui raw --ecu EDC16C34 --hex "22 F1 90"
# (also accepts --demo, --mock, -f, COCK2000_FAKE_DATA=1, --control-port 7338, or mobile --dart-define=FAKE_DATA=true)
```

## Automated Builds (GitHub Actions)
Every push to `main` (and every `v*` release tag) automatically builds and uploads artifacts for all 4 platforms via [`.github/workflows/build.yml`](.github/workflows/build.yml):
- **Linux x64** (`cock2000-linux-x64.tar.gz`) — Flutter desktop app + `libpp2000_ffi.so` + CLI/MCP/Importer
- **Windows x64** (`cock2000-windows-x64.zip`) — Flutter desktop app + `pp2000_ffi.dll` + CLI/MCP/Importer `.exe`s
- **Android** (`cock2000-android.apk`, `cock2000-android-fakedata.apk`, `cock2000-android.aab`)
- **iOS** (`cock2000-ios-unsigned.ipa`, `cock2000-ios-fakedata-unsigned.ipa` for sideloading via AltStore/Sideloadly)

## Documentation
- [Architecture Blueprint](docs/ARCHITECTURE.md)
- [UI/UX Design & Flutter Architecture](docs/UI_DESIGN.md)
- [Next-Gen Feature Roadmap](docs/FEATURE_ROADMAP.md)
- [Reverse Engineering Reports](docs/re/)
