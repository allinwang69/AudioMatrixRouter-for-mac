# Automatic Calibration & Local MCP Server Guide

[繁體中文（台灣）](../AUTOMATIC_CALIBRATION_AND_MCP.md) | **English**

Audio Matrix Router exposes its measurement workbench, calibration workspace, FIR designer, playback admission, and program recording to local AI agents via the **Model Context Protocol (MCP)** over stdio (`amrctl mcp` → `CFMessagePort`).

## Setup & Safety Model

1. Open the **MCP** tab in the main window.
2. Toggle **Local Model Connection** on and click **Copy MCP Config** to copy the JSON snippet pointing to `<AudioMatrixRouter.app>/Contents/Helpers/amrctl`.
3. By default, **read-only tools work without emitting audio**.
4. To permit model-driven measurements or playback changes:
   - Confirm **Maximum Test Signal (dBFS)** (`−60…−18`), **Maximum SUB Attenuation (dB)** (`−66…0`), and **Maximum Router Master (dB)** (`−48…upperLimit`).
   - Select **Authorization Duration** (`5 / 10 / 15 / 30 / 60 / 120` minutes, default `5`).
   - Click **Allow Model Playback & Measurement**. You can click **Revoke Subsequent Permissions** or **Stop** at any time.
5. All calls, arguments, job IDs, and results are logged locally (latest 200 events / 100 jobs) and mirrored in read-only mode on the LAN `/mcp` page.

## Automatic Center & LFE Calibration

Available under **Calibration → Measurement Workbench → Automatic C/LFE Calibration** (and via `amr_calibration_automatic` / legacy `amr_start`):
- Compares Center (`C`) and `LFE` at fixed bands (`50 / 63 / 80 Hz`) using calibrated pink noise.
- If frequency-shape error exceeds `3 dB`, captures `LFE` raw ESS before calibration, designs a bounded candidate FIR, validates hardware admission, runs `FIR After` verification twice, and re-verifies in-band balance.
- If Bass Management is enabled, optionally verifies managed crossover summation afterward.
- On cancellation, failure, or interrupted restart, unverified trial playback settings are automatically rolled back while raw measurement captures remain saved.

## Public Single-Point MCP Tool Reference

| Tool | Purpose |
| --- | --- |
| `amr_calibration_read` | Read-only paginated inspection of `overview`, `profiles`, `channels`, `speakers`, `positions`, `campaigns`, `sessions`, `groups`, `filters`, `assets`, `timing`, `bass`, `loudness`, `jobs`, `events`, and `diagnostics` |
| `amr_calibration_profile` | Create, duplicate, select, update, save, JSON import/export, delete, and sync endpoints |
| `amr_calibration_speaker` | Assign speaker names, roles, Core Audio devices, and channel indices |
| `amr_calibration_position` | Create, update, and select listening positions (with optional pose metadata) |
| `amr_calibration_campaign` | Create/query/rebind/delete single-point capture campaigns (`preset: "one"`) |
| `amr_calibration_group` | Create or select measurement groups for incremental single-channel retakes |
| `amr_calibration_measure` | Start async workbench sweeps/captures (`before`, `timing`, `firAfter`, `timingAfter`, `bassAfter`, `level`, `lfeInBand`, `loudness`) within permission bounds |
| `amr_calibration_automatic` | Configure and launch integrated Automatic C/LFE Calibration |
| `amr_calibration_stop` | Stop an active async calibration job by `jobId` and restore safe state |
| `amr_calibration_output` | Apply/restore output trim, delay, polarity, all-pass, timing alignment, LFE baseline, or manual PEQ notes |
| `amr_calibration_analysis` | Run `raw`, `repeatability`, `rew`, `exit_gates`, offline 500–2,000 Hz `broadband_levels`, or `crossover_optimize` |
| `amr_calibration_drc` | Async single-point minimum-phase FIR `preview`, `optimize`, and verified `save` |
| `amr_calibration_playback` | Manage FIR playback `plan`, hardware `admit`, `stage`, `routing`, `wet`, `rollback`, `clear`, `soak`, and `hot_swap` |
| `amr_calibration_bass` | Read or apply Bass Management crossovers, slopes, headroom policy, and comparison mode |
| `amr_calibration_asset` | Import/export/remove microphone calibration and REW/FIR local files |
| `amr_calibration_recording` | Start/stop passive output + microphone recording (`ProgramRecording`) and inspect analysis |
| `amr_calibration_diagnostics` | Read-only FIR cost, headroom, and validation diagnostics |

Legacy tools (`amr_plan`, `amr_start`, `amr_status`, `amr_stop`, `amr_report`, `amr_recording_analysis`) remain supported under the same ceiling and authorization rules.

## Command-Line Usage

```sh
./amrctl list
./amrctl amr_calibration_read '{"section":"overview"}'
./amrctl amr_status
```
