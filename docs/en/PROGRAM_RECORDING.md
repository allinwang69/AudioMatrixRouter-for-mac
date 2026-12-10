# Program Recording & Passive Analysis Guide

[繁體中文（台灣）](../PROGRAM_RECORDING.md) | **English**

**Program Recording** captures live AMR Matrix outputs alongside an independent measurement microphone simultaneously without generating test tones or mutating playback DSP.

## How to Record

1. Open **Calibration → Measurement Workbench → Program Recording (Current Playback + Mic)**.
2. Start playback on your Matrix Router with your desired FIR bank, Bass Management, and Loudness settings.
3. Choose the measurement microphone device/channel (uses the active Profile's orientation calibration file if it matches the Profile microphone), set duration (`1–30` seconds), and optionally limit capture to a single routed output or record all routed main Matrix outputs.
4. Add optional playback/position notes and click **Start**. Switching tabs or moving the app to the background does not interrupt recording; stop anytime from the workbench or top toolbar.

## Exported Recording Package (`.amrrecording`)

Files are saved under `~/Library/Application Support/AudioMatrixRouter/ProgramRecordings/`:

| File / Folder | Description |
| --- | --- |
| `amr-output.wav` | Multichannel Float32 digital output capture corresponding to `manifest.json` routed output indices |
| `microphone.wav` | Raw Float32 mono microphone capture at the input device's native sample rate |
| `manifest.json` | Capture layout, tap points, stop reason, drop counters, and SHA-256 checksums |
| `analysis.json`, `spectrum.csv` | 1/3-octave power spectra (`20 Hz–20 kHz`), normalized shape comparisons, and clock diagnostics |
| `timing-*.csv` | Per-callback host ticks, sample times, and frame ranges |
| `parameter-timeline.json`, `parameters/` | Periodic parameter snapshots (Router, Matrix, Bass, ISO, Master, Dolby, SUB, Timing, FIR) |
| `control-commands.json` | Control-plane command timestamps |
| `fir/`, `loudness/` | Observed staged FIR and committed Loudness filter coefficients and trims |
| `workspace-start/end.json`, `hardware-start/end.json` | Profile/hardware metadata and buffer callback rates (sensitive tokens/credentials are never exported) |
| `microphone-calibration.txt` | Matched microphone calibration curve (if available) |

## Tap Points & Interpretation Caveats

- Digital tracks tap **post-FIR / Loudness / Final Gain / Limiter** (primary device copies AUHAL client buffers; secondary outputs copy logical output prior to output ring/SRC). App Direct outputs bypass the main Matrix digital capture but are still audible to the microphone.
- Acoustic propagation delay is not removed from passive recordings, and missing/silent frequency bands must not be treated as `0 dB` flat.
- Passive recording is diagnostic only—use **Measurement Workbench** ESS and **Bass Summation** measurements for formal calibration and crossover acceptance.
