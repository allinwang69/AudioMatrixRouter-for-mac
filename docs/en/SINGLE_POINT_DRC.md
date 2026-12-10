# Single-Point DRC & Calibration Guide

[繁體中文（台灣）](../SINGLE_POINT_DRC.md) | **English**

Audio Matrix Router performs single-point room calibration from a fixed **Main Listening Position (MLP)** using a calibrated measurement microphone (e.g., UMIK-1 with `0°` or `90°` calibration file).

## 1. Setup & Devices

Open **Calibration → Setup & Devices**:
- Select your measurement input device, sample rate (`48` or `96 kHz`), and microphone orientation (`0°` / `90°`), then import the matching calibration `.txt` file.
- Assign each routed output channel a physical speaker role (Mains, Center, Surrounds, Heights, `LFE`, or `SUB`) and define the **Main Listening Position**.

## 2. Measurement Workbench

Open **Calibration → Measurement Workbench** for all acoustic sweeps and level checks:
- **DRC Before**: Fixed full-range reference speaker emits leading/trailing sync pilots (silent target preflight first for low-frequency channels) to compensate HAL transport offsets and clock drift. Captures two independent takes per speaker and enforces SNR, clipping, residual drift, and magnitude repeatability gates. Failed individual channels can be retaken inside the same measurement group without discarding valid siblings.
- **Timing / Crossover**: Measures inter-channel arrival alignment against a common reference speaker (`L` or `C`) and suggests non-destructive output Delays (within the 100 ms DSP capacity), relative Polarity hints, and crossover All-Pass settings (`LFE`/`SUB`).
- **SPL / Level**: Uses Dolby/ITU band-limited pink noise (`500–2,000 Hz` for full-range channels; `40–80 Hz` for low-frequency channels) with overlapping Hann-median transient rejection and mic calibration correction.
- **LFE In-Band Calibration**: Alternates Center (`C`) and `.1` (`LFE`) over user-selected comparison bands (default `50 / 63 / 80 Hz`) using neutral pink noise to fit an LFE alignment baseline bounded by the local SUB ceiling, separating capture quality, level advice, and response-shape diagnostics.
- **FIR After / Timing After**: Measures live playback under the currently staged FIR bank (`100% Wet`) or applied Timing settings, producing fresh raw takes and objective pass/fail verification. On full-range `FIR After`, optional Bank Pre-Trim level compensation boosts excitation up to `min(−18 dBFS, Before level − appliedInputTrimDB)` and normalizes it during deconvolution so surround/height channels maintain ≥ 20 dB SNR without exceeding Before SPL.

## 3. Single-Point DRC Design & Playback Admission

Open **Calibration → Single-Point DRC**:
1. Select a repeatability-qualified Before session from the single-point campaign.
2. Start with conservative defaults (e.g., `20–500 Hz` for full-range, `20–120 Hz` for LFE, `0 dB` max boost, bounded regularization), or run auto-optimization to balance error, headroom trim, and null safety.
3. Inspect the offline preview (measured, target, predicted response, deep-null classification, and required input trim) and save the verified FIR asset.
4. Before live playback, stop the Router, stage a compatible FIR plan, run hardware callback verification (**Bank Cost**, **Scalar vs vDSP A/B**, and **Shadow IOProc Probe**), verify **Summed Headroom**, engage **FIR Routing**, and run a playback **Soak** test.

## 4. Offline Spectrum Explorer

Click **Spectrum Explorer** in the Calibration toolbar to open a zero-CDN interactive HTML report in your system browser (`CalibrationSpectrumExplorer.html`). It runs read-only on a background thread and displays:
1. Bass Management crossover & interactive complex phase/delay simulator
2. LFE linear reconstruction & 20–120 Hz FIR comparison
3. Full-channel FIR Bank responses (`.amfir`, Before, Predicted Post-FIR, and Measured FIR After distinguishing verified PASS vs raw diagnostic captures)
4. 500–2,000 Hz broadband pink-noise & ESS trim matching
5. C vs LFE in-band alignment diagnostics

Use the header buttons inside the HTML report to switch themes (**Light / Dark**) or toggle **`繁中 / EN`** live.
