# Dynamic Loudness & Routing Profiles Guide

[繁體中文（台灣）](../LOUDNESS_AND_PROFILES.md) | **English**

## ISO 226:2023 Dynamic Loudness

Open the **Loudness** tab (or toggle **ISO 226 Dynamic Loudness** from the Menu Bar popover / LAN Control) to enable equal-loudness contour compensation relative to your reference SPL phon level and committed Router Master attenuation.

- **Two Accelerate Backends**: Switch between minimum/linear-phase **FIR** convolution or cascaded **SOS** biquads.
- **Persistent Settings on Bypass**: Toggling ISO 226 off bypasses compensation cleanly while retaining your chosen backend, reference phon, maximum boost limits, and LFE/SUB policies. Re-enabling recomputes from the current Router Master.
- **Transparent Status**: Displays both user intent and actual DSP confirmation (`Active`, `Switching`, `Bypassed`, `Router Stopped`, `Temporarily Bypassed for Measurement`, or `Update Failed` with a one-click **Retry** button if needed).
- **LFE / SUB Design Headroom**: Includes active Bass Management reserves in the loudness design budget so Bass + Loudness headroom remains consistent.

## Matrix Routing Profiles

Manage complete Matrix snapshots directly at the top of the **Matrix** tab, with quick switching in the Menu Bar popover and LAN Control:

- **Explicit Save / Apply / Overwrite / Rename / Undo**: Store up to 64 named profiles (complete linear crosspoint matrix including negative-gain inversion and **Safe Sum** state). Selecting an item in the quick picker never changes audio until you click **Apply**; **Restore Pre-Apply Routing** reverts the latest switch within the current session.
- **Full Topology Replacement & Protection**: Applying a profile replaces the entire Matrix rather than merging partial routes, resolving channels strictly by hardware device UID + channel index and App Bundle ID + L/R. Missing devices, incompatible active Bass LFE/Dolby sources, or insufficient FIR headroom cause clean rejection with a descriptive reason rather than silent fallback.
- **Scope**: Routing Profiles change Matrix routing and Safe Sum only—they never overwrite Router Master, Timing delays/polarity/all-pass, FIR banks, Bass Management, Loudness, or audio device selection. Full settings backup/restore remains separate in the toolbar.
