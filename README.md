<img src="assets/icon.svg" width="64" height="64" alt="">

# COCK2000
### **C**AN & **O**BD **C**ommunication **K**it **2000**

A native, cross-platform (**Linux, Windows, Android, iOS**) diagnostic platform for **Peugeot, Citroën, DS, and PSA/Stellantis** vehicles—built from the ground up in **Rust + Flutter** as a modern replacement for legacy DiagBox and Peugeot Planet 2000.

## Highlights
- **Zero Windows VM Required**: Native pure-Rust **Actia Evolution XS / Lexia-3** USB driver (`VID 0x103A`), **STN2120/2255 & ELM327** (BLE / Wi-Fi / USB), and Linux **SocketCAN** support.
- **Full PSA Protocol Stack**: ISO-TP (standard & PSA unpadded variable DLC), UDS (ISO 14229), PSA KWP2000-on-CAN (`0x6xx`/`0x7xx`), K-Line, and 13-ECU Global Test scanner.
- **Original DiagBox Assets & Data Pack**: Offline importer (`pp2000-importer`) compiles `.DU8`/`.DBZ` dictionaries, IPSA `.s` / `Decode32` diagnostic trees, VAN gateways, and protocols into a single SQLite `pp2000.pack`, with all original DiagBox car artwork preserved in `app/assets/vehicles/`.
- **Modern Workshop UI**: Dual Garage Dark & Daylight High-Contrast themes, 4-form-factor responsive layout, interactive PSA Bus Topology, 60/120fps Oscilloscope, DPF/FAP & Eolys Command Center, Diff-based Telecoding with Rollback, and PSA DAM/OPR/RPO Decoder.
- **AI Assistant Control (MCP)**: Embedded Model Context Protocol server (`pp2000-mcp`) over `stdio` or local HTTP with a **3-Tier Automotive Safety Gate** (auto read-only, snapshot-guarded clears, and human-in-the-loop + `>= 12.0 V` battery interlock for writes/actuators).

## Quick Start
```bash
# Run full Rust test suite (8 crates)
cargo test --workspace

# Run end-to-end diagnostic demo with the imported VM pack
cargo run -p pp2000-cli -- --pack data/pp2000.pack demo

# Start the AI MCP server (stdio or local HTTP)
cargo run -p pp2000-mcp -- --adapter mock --pack data/pp2000.pack --http 127.0.0.1:7337 --token my-secret

# Run Flutter UI tests
cd app && flutter test
```

## Documentation
- [Architecture Blueprint](docs/ARCHITECTURE.md)
- [UI/UX Design & Flutter Architecture](docs/UI_DESIGN.md)
- [Next-Gen Feature Roadmap](docs/FEATURE_ROADMAP.md)
- [Reverse Engineering Reports](docs/re/)
