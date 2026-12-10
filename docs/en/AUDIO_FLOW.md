# Audio Flow Signal Chain Guide

[繁體中文（台灣）](../AUDIO_FLOW.md) | **English**

The **Audio Flow** tab visualizes the exact live DSP execution order for the selected output channel without adding extra audio processing, polling overhead, or state mutations.

## How to Read the Diagram

1. **Select an Output**: Choose any routed output channel at the top of Audio Flow. Switching channels is read-only and never interrupts playback.
2. **Typography & Layout**: Choose standard `16 pt` body (`14 pt` captions) or switch to Large (`18 pt`) / Extra Large (`20 pt`) presets. Narrow windows stack Input → Processing → Output cards vertically instead of shrinking text.
3. **Stages 01–08**:
   - **01 · Sources & Ring / ASRC**: Hardware devices, virtual loopback drivers, and App Process Taps enter dedicated lock-free ring buffers and asynchronous sample-rate converters. Source OS volume acts upstream of the Router.
   - **02 · Matrix Crosspoints & Safe Sum**: Linear routing gains and crosspoint summation. Safe Sum normalization is folded directly into the matrix coefficients.
   - **03 · Bass Management**: High-pass stays on managed main channels; low-pass branches sum with the dedicated LFE low-pass branch and pre-sum Dolby LFE +10 dB gain (when active) before entering SUB timing.
   - **04 · Timing (Polarity → Fractional Delay → All-Pass)**: Output timing compensation, followed by hard ±1 clipping in Conservative mode or bounded float headroom in Integrated mode.
   - **05 · DRC FIR & Bank Crossfade**: Partitioned convolution (`vDSP`) with bank pre-trim, latency-matched Dry comparison reference, and glitch-free wet/dry blending or bank crossfades.
   - **06 · ISO 226:2023 Dynamic Loudness**: Accelerate FIR or cascaded SOS filter path responding to the effective Master level, including LFE/SUB compensation policies.
   - **07 · Combined Final Output Gain**: Sequentially sums calibration trim, night attenuation, and LFE/SUB safety attenuation (clamped to `−48…0 dB`), adds Router Master (clamped again), then adds eligible low-frequency alignment and dedicated non-summed LFE Dolby +10 dB in one smooth linear multiplier.
   - **08 · Peak Protection & Hardware Output / Shadow Probe**: Optional Integrated-mode sample-peak limiter/gate, AUHAL client buffer handoff, passive Program Recording mirror, and bounded Shadow IOProc timing probe.

## Peak Measurement Taps (①–⑤)

| Tap | Actual DSP Position | Notes |
| --- | --- | --- |
| **① Raw Matrix** | After matrix summation, before Bass filters | Sample peak over the recent 0.5 s window; not LUFS or true-peak |
| **② Bass / Timing** | After Bass crossover and Timing, before hard clip | Reflects combined Bass + Timing stages |
| **③ FIR + Loudness** | After DRC FIR and ISO 226 Loudness, before Final Gain | Dry/Wet mix already applied |
| **④ Final Gain / Protected** | After combined Final Output Gain and sample limiter/gate | Shows active limiter gain reduction (negative dB) and event counts |
| **⑤ AUHAL Buffer** | Digital samples copied to primary AUHAL / secondary output ring | Digital buffer level only; not analog DAC output |

## Off-Chain Tools

Calibration sweeps, offline FIR solvers, Program Recording analysis, **Spectrum Explorer**, and LAN/MCP UIs are control or offline analysis surfaces—only committed playback settings affect the audio chain shown above. Switching the app language affects display labels only and adds no DSP or playback interruption.
