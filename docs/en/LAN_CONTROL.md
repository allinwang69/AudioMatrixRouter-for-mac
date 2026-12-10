# LAN Remote Control & MCP Monitor Guide

[繁體中文（台灣）](../LAN_CONTROL.md) | **English**

Audio Matrix Router includes an authenticated local-network web server for remote control from phones, tablets, or another computer on your LAN.

## Connecting Safely

1. Enable **LAN Control** from the app toolbar popover.
2. Open one of the displayed local IP URLs (which include a per-session random access `token`).
3. Do not share the full tokenized URL publicly; restarting LAN Control generates a new token.
4. Click **MCP Activity Log** (繁中: **MCP 操作紀錄**) in the header to open `/mcp` using the same token, or use the top-right **`繁中 / EN`** button to switch web UI languages independently of the desktop app.

## Available Controls (`/`)

- **Router Master**: Adjust Global Attenuation (`−48…0 dB`, clamped by active ceiling), apply `±6 dB` steps, or jump to `−48 dB`. Slider previews submit on release and are protected from background poll overwrites while dragging.
- **LFE / SUB Extra Attenuation**: Numeric field (`−48…0 dB`), `±1 dB` steppers, and enable switch shared with the Menu Bar popover (disabling keeps the saved value).
- **Routing Profile**: Preview and explicitly **Apply** saved Matrix Routing Profiles using the app's full topology/FIR/Bass/Dolby validation checks.
- **Quick Toggles**: Toggle **ISO 226 Dynamic Loudness**, **Bass Management** + **Comparison Level Match**, and **Dolby LFE +10 dB** + headroom policy.
- **Matrix Inspector**: Zoomable matrix grid (`0.7×–1.6×`), optional **Hide Unrouted**, explicit **Apply / 0 dB / Mute** editing (clicking a cell only selects it).
- **Channel Levels**: Optional real-time **IN** and **OUT** peak meters (reads atomic DSP snapshots directly without waking background SwiftUI publishing; can be unchecked per browser).

## MCP Monitor Page (`/mcp`)

- Displays local MCP enablement, active Profile, active authorization remaining time and level ceilings, running/recent jobs, and expandable argument/result logs (polling pauses automatically when the browser tab is hidden).
- Supports stopping an active MCP job even when normal audio controls are locked during measurement.

## Server-Side Safety Locks

All write endpoints check locks server-side during active measurements or Router startup, allow only one active write at a time, discard stale GET snapshots, and never auto-retry unconfirmed POST writes.
