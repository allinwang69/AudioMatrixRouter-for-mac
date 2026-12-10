# Bass Management & Crossover Guide

[繁體中文（台灣）](../BASS_MANAGEMENT.md) | **English**

Open **Calibration → Bass Management** to configure per-main high-pass/low-pass crossovers into a physical subwoofer (`SUB`), while keeping dedicated `.1` LFE gain ownership transparent.

## Headroom Policies

- **Conservative Reserve (Default)**: Applies deterministic worst-case filter and summation headroom per managed main and at the `SUB` summing node prior to Timing, ensuring downstream stages remain within `±1.0` bounds.
- **Integrated Reserve**: Keeps nominal passband gain during crossover summation (`0 dB` fixed attenuation deduction), preserves floating-point dynamic range through Timing/FIR/Loudness, accounts for worst-case Matrix + Bass peaks in DRC/ISO design budgets, and protects hardware outputs after Final Gain via a sample-peak limiter (`0.999` threshold) whose real-time gain reduction appears in Audio Flow.

## Comparison Level Match

Enable **Comparison Level Match** to keep the exact Bass reserve (and LFE branch gain/Dolby reserve when active) engaged while bypassing crossover filters, enabling a level-matched A/B comparison on switch without sudden volume jumps. Switching restarts the audio engine briefly and is not a blind instantaneous ABX switch.

## Configuration Workflow

1. Assign the physical subwoofer endpoint in **Output Correction** (role `LFE` or `SUB`) and ensure Matrix routing does not feed main channels directly into that row.
2. Choose the target `SUB` output and select which routed main channels to redirect.
3. Set per-channel crossover frequencies (`30–200 Hz`), filter order (`LR2` 12 dB/oct or `LR4` 24 dB/oct; `LR2` automatically aligns phase), `LFE` low-pass cutoff (default `120 Hz`), and relative branch gains.
4. Click **Apply Playback Settings**. Parameters can be edited offline without changing sound until applied.

## Acoustic Crossover Summation Verification & Optimizer

1. Open **Bass Summation** in **Measurement Workbench** (or jump from the Bass page) with the active Router and desired FIR bank running.
2. Measure **Main (HP)**, **SUB (LP)**, and **Combined Sum (Main + SUB)** twice each against a fixed full-range reference channel with common clock drift correction (`±5 ppm`).
   - Effective passband SNR windows evaluate `SUB` over `20 – fc√2 Hz`, `Main` over `fc/√2 – 400 Hz`, and `Sum` over `20–400 Hz`.
   - Optional manual **Mains Hum Exclusion** (`None`, `50 Hz`, or `60 Hz` ±1.5 Hz single-bin exclusion) is available in manual workbench runs and offline analysis if AC hum contaminates a single bin.
3. Inspection checks two-take repeatability (`≤ 1 dB` RMS / `≤ 15°` phase) and agreement against complex linear prediction (`≤ 1.5 dB` RMS, `≤ 4 dB` max delta, `≤ 20°` phase RMS, max cancellation `≤ 6 dB` vs stronger branch).
4. Use the built-in **Crossover Phase Optimizer** in the Bass results panel to search `0–100 ms` delay and polarity combinations (single-main or joint multi-main optimization), then apply adjustments explicitly in **Output Correction** and re-measure **Bass Summation** to verify acoustic PASS.
