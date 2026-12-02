# Jelly

**Jelly** is the native iPadOS / iOS chord chart companion app for **PeanutButter** (macOS multitrack workstation), powered by [JellyChartKit](../JellyChartKit).

## Features
- **Zero-Config Bonjour Discovery:** Automatically finds PeanutButter hosts on stage Wi-Fi (`_peanutbutter._tcp`).
- **Live Arrangement & Section Sync:** Follows PeanutButter's active song, live transposed key, section order, loops, directional cues (*Build*, *All In*, *Hits*), and amber queued section jumps (`NEXT: ...`).
- **Per-Musician Display Controls:** Independent Capo (0–7), Chords vs. Nashville Numbers (`1`, `4`, `5`, `6m`), Chords + Lyrics / Chords Only / Lyrics Only, Sharp/Flat preference, 1- or 2-column layout, and Dark/Light stage theme.
- **PDF Fallback & PencilKit Annotations:** View PDF charts with section-to-page/scroll anchors and draw personal Apple Pencil notes per song.
- **Offline Rehearsal:** Caches the last synced setlist automatically and imports `.jellyset`, `.jellychart`, ChordPro (`.cho`/`.chordpro`/`.pro`), and plain-text charts.

## Running on Your iPad
1. Open `Jelly.xcodeproj` in Xcode.
2. Select the **Jelly** target → **Signing & Capabilities** → choose your Apple Developer **Team** (and adjust the Bundle Identifier if needed).
3. Select your connected iPad (with **Developer Mode** enabled in `Settings → Privacy & Security → Developer Mode`) and press **Cmd + R**.
