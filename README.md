# Audio Matrix Router

**English** | [繁體中文（台灣）](README.zh-TW.md)

macOS 15+ Core Audio dynamic routing matrix and room-correction workstation built in SwiftUI, C11 real-time DSP, and Accelerate/vDSP.

## Highlights

- **Dynamic Core Audio Routing Matrix**: Multi-device input/output routing, per-application audio capture (`AudioHardwareCreateProcessTap`), ASRC, linear crosspoint gains with Safe Sum protection, and atomic saved **Routing Profiles**.
- **Single-Point DRC & Playback Admission**: Built-in ESS capture with UMIK-1 calibration curves, clock-drift compensation, magnitude repeatability gates, bounded minimum-phase FIR design (up to 131,072 taps via partitioned `vDSP` convolution), dry/wet A/B comparison, and callback-verified hardware admission + soak testing.
- **Bass Management**: Per-main Linkwitz-Riley (LR2/LR4) crossovers into a physical subwoofer, independent LFE low-pass and Dolby LFE +10 dB headroom policies, and acoustic crossover summation verification with offline complex phase/delay optimization.
- **ISO 226:2023 Dynamic Loudness**: Real-time FIR or cascaded biquad SOS equal-loudness compensation driven by committed Router Master attenuation.
- **Live Audio Flow Inspector**: Read-only 8-stage signal-chain visualization showing exact DSP execution order, branch/sum equations, peak taps, gain ownership, and callback timing without mutating playback.
- **Offline Calibration Spectrum Explorer**: Read-only, zero-CDN interactive HTML report opened in your browser to inspect crossover phase summation, LFE FIR before/after response, channel FIR banks, broadband 500–2,000 Hz pink-noise matching, and C/LFE in-band alignment.
- **LAN Remote Control & Local MCP Integration**: Token-authenticated local network web controller (with optional level meters and `/mcp` monitor) and a local stdio Model Context Protocol helper (`amrctl mcp`) backed by macOS `CFMessagePort` with configurable session authorization durations and strict acoustic level ceilings.
- **Bilingual Live UI (`zh-Hant` ↔ `en-US`)**: Instant language switching across the app toolbar, menu bar View menu, Menu Bar popover, LAN/MCP web pages, and Spectrum Explorer HTML without restarting Core Audio or interrupting playback.

## Requirements

- macOS 15.0 or later (Apple Silicon or Intel, Xcode / Command Line Tools with macOS 15+ SDK)
- UMIK-1 or measurement microphone with calibration file for acoustic sweeps

## Download Prebuilt App (GitHub Releases)

If you want to launch the app directly without building from source, download the prebuilt macOS Apple Silicon (`arm64`) release archive from **GitHub Releases**:

- **Archive**: `AudioMatrixRouter-v0.14.0-macos-arm64.zip` (verify checksum against `AudioMatrixRouter-v0.14.0-macos-arm64.zip.sha256` with `shasum -a 256 -c AudioMatrixRouter-v0.14.0-macos-arm64.zip.sha256`)
- **System requirement**: macOS 15.0+ on Apple Silicon (`arm64`) — Intel Macs should build locally from source via `./scripts/build-app.sh`.
- **Signing & First Launch**: The prebuilt `.app` uses free ad-hoc code signing (`codesign --sign -`, not notarized with a paid Apple Developer ID). When downloaded via a browser, macOS Gatekeeper attaches a quarantine attribute. Clear it before opening, or build locally from source:

```sh
unzip AudioMatrixRouter-v0.14.0-macos-arm64.zip
xattr -dr com.apple.quarantine AudioMatrixRouter.app
open AudioMatrixRouter.app
```

Alternatively, clone this repository and run `./scripts/build-app.sh` to compile and sign a fresh bundle directly on your Mac.

## Build & Verification

Run the full C11 DSP, Core Audio control-plane, offline acoustic, LAN, and MCP verification suite:

```sh
./scripts/check.sh
```

Build the standalone signed `.app` bundle, `AudioMatrixProbe`, and embedded `amrctl` CLI helper:

```sh
./scripts/build-app.sh
```

Output is written to `dist/AudioMatrixRouter.app`, `dist/AudioMatrixProbe`, and `Releases/AudioMatrixRouter-<version>-build<build>.app`.

## Quick Start for Humans & AI Agents

### Using the Desktop App

1. **Matrix & Routing**: Select Core Audio input/output devices (or Application capture sources), configure routing crosspoints and Safe Sum, and start the Router. Adjust Router Master attenuation safely from the main window, Menu Bar Extra, or LAN web UI.
2. **Audio Flow**: Open the **Audio Flow** tab and pick an output channel to inspect the exact 8-stage DSP path, real-time peak taps (`Raw Matrix`, `Bass/Timing`, `FIR + Loudness`, `Final Gain / Limiter`, `AUHAL Buffer`), and per-stage math.
3. **Calibration (Single-Point DRC & Bass)**:
   - Open **Calibration → Setup & Devices** to assign speaker roles, Core Audio endpoints, listening position, and microphone calibration file (`0°` or `90°`).
   - Run measurements in **Measurement Workbench** (`DRC Before`, `Timing / Crossover`, `SPL / Level`, `LFE In-Band`, `Bass Summation`, `Loudness Reference`, `FIR After`).
   - Design bounded FIR filters under **Single-Point DRC**, complete playback hardware admission & soak checks, and inspect visual curves with **Spectrum Explorer**.
4. **Language Switching**: Click the globe menu in the top-right toolbar, use **View → Language**, or toggle `繁中 / EN` in the Menu Bar popover at any time without interrupting audio.

### Local MCP Server (`amrctl`)

Audio Matrix Router bundles a sandboxed stdio MCP bridge (`Contents/Helpers/amrctl`) inside the `.app` bundle:

1. Open the **MCP** tab in Audio Matrix Router, enable **Local Model Connection**, and click **Copy MCP Config**.
2. Paste the configuration into your MCP client (`command: /path/to/AudioMatrixRouter.app/Contents/Helpers/amrctl`, `args: ["mcp"]`).
3. Keep playback read-only by default, or review ceilings (`maximumSignalDBFS`, `maximumSubDB`, `maximumMasterDB`) and session duration in the **MCP** tab before clicking **Allow Model Playback & Measurement**.

You can also invoke tools directly from a shell:

```sh
/path/to/AudioMatrixRouter.app/Contents/Helpers/amrctl list
/path/to/AudioMatrixRouter.app/Contents/Helpers/amrctl amr_calibration_read '{"section":"overview"}'
/path/to/AudioMatrixRouter.app/Contents/Helpers/amrctl amr_status
```

## Architecture & Privacy Guarantees

- **Zero External Telemetry or CDN Dependencies**: All DSP, calibration captures, FIR synthesis, LAN web pages, and HTML spectrum plots run locally on your Mac.
- **Explicit Audio Authorization**: Switching UI tabs, inspecting Audio Flow, querying read-only MCP status, or opening Spectrum Explorer never emits test signals or changes audio state. Acoustic sweeps and live DSP changes require explicit user action or an active, time-limited MCP session grant within configured ceilings.

## Feature Guides

Detailed topic guides for users and AI agents are available in English (`docs/en/`) and Taiwan Traditional Chinese (`docs/`):

| Guide (English) | 繁體中文指南（台灣） | Topic |
| --- | --- | --- |
| [docs/en/AUDIO_FLOW.md](docs/en/AUDIO_FLOW.md) | [docs/AUDIO_FLOW.md](docs/AUDIO_FLOW.md) | 8-stage signal chain diagram, peak taps, gain ownership, and diagnostics |
| [docs/en/SINGLE_POINT_DRC.md](docs/en/SINGLE_POINT_DRC.md) | [docs/SINGLE_POINT_DRC.md](docs/SINGLE_POINT_DRC.md) | Single-Point DRC workflow, repeatability gates, FIR admission, Timing, Level/LFE & Spectrum Explorer |
| [docs/en/BASS_MANAGEMENT.md](docs/en/BASS_MANAGEMENT.md) | [docs/BASS_MANAGEMENT.md](docs/BASS_MANAGEMENT.md) | LR2/LR4 crossovers, Integrated vs Conservative headroom, Dolby LFE +10 dB & acoustic summation |
| [docs/en/AUTOMATIC_CALIBRATION_AND_MCP.md](docs/en/AUTOMATIC_CALIBRATION_AND_MCP.md) | [docs/AUTOMATIC_CALIBRATION_AND_MCP.md](docs/AUTOMATIC_CALIBRATION_AND_MCP.md) | Automatic C/LFE calibration, local MCP server setup, and complete tool reference |
| [docs/en/LAN_CONTROL.md](docs/en/LAN_CONTROL.md) | [docs/LAN_CONTROL.md](docs/LAN_CONTROL.md) | Token-protected LAN web controller, matrix editing, channel meters, and `/mcp` monitor |
| [docs/en/PROGRAM_RECORDING.md](docs/en/PROGRAM_RECORDING.md) | [docs/PROGRAM_RECORDING.md](docs/PROGRAM_RECORDING.md) | Passive simultaneous output + microphone capture and exported WAV/CSV/JSON diagnostics |
| [docs/en/LOUDNESS_AND_PROFILES.md](docs/en/LOUDNESS_AND_PROFILES.md) | [docs/LOUDNESS_AND_PROFILES.md](docs/LOUDNESS_AND_PROFILES.md) | ISO 226:2023 Dynamic Loudness quick switch and atomic Matrix Routing Profiles |
