<p align="center">
  <img src="Jelly/Assets.xcassets/AppIcon.appiconset/AppIcon.png" alt="Jelly App Icon" width="128" height="128" />
</p>

<h1 align="center">Jelly</h1>

**Jelly** is the native iPadOS chord chart and sheet music companion app for **PeanutButter** (macOS multitrack workstation), powered by [JellyChartKit](https://github.com/rghapro/JellyChartKit). Looking for Android? See [Jelly for Android](https://github.com/rghapro/JellyAndroid).

## Features
- **Zero-Config Bonjour Discovery & Smart Reconnect:** Automatically finds PeanutButter hosts on stage Wi-Fi (`_peanutbutter._tcp`) with a 60-second auto-reconnect timeout, 1-tap **Stop Reconnecting**, 1-tap **Reconnect**, and automatic pause of background scanning when offline.
- **Live Arrangement, Transport & Section Sync:** Follows PeanutButter's active song, live transposed key, section order, live beat & section bar counter (`Bar X/Y` with last-bar orange warning), loops, directional cues (*Build*, *All In*, *Hits*), amber queued section jumps (`NEXT: ...`), and configurable Auto-Link flip lead time (`On Beat 1`, `1 Beat Early`, `2 Beats Early`).
- **Multi-Chart Variants & Offline MusicXML:** Switch between Chord Charts, PDFs, and MusicXML scores per song via the 1-tap header Chart Switcher, set a **Preferred Part** (with **In This Setlist**, grouped Strings, Brass, Woodwinds, and Rhythm & Vocals submenus, plus 1-tap **Always Prefer**), and render MusicXML completely offline with live transposition, part hiding, zoom, and bar-by-bar measure highlights.
- **Smooth 120fps Swipe & Page-Turner Navigation:** Swipe left/right smoothly between songs with each song's Roadmap sliding in alongside its chart, or flip pages hands-free with a Bluetooth pedal / hardware arrow keys.
- **Per-Musician Display Controls & Apple Pencil Annotations:** Independent Capo (0–7), Chords vs. Nashville Numbers (`1`, `4`, `5`, `6m`), Chords + Lyrics / Chords Only / Lyrics Only, Sharp/Flat preference, 1- or 2-column layout with drag-to-move section cards, Dark/Light stage theme, PDF charts, and per-part PencilKit annotations.
- **Offline Library, Custom Sets & Cloud Folder Sync:** 3-tab `Live | Sets | Library` sidebar with auto-saved synced charts, a custom setlist builder with per-song key overrides and `.jellyset` sharing, multi-file import (`.jellyset`, `.jellychart`, `.pdf`, `.musicxml`/`.xml`, ChordPro, plain text), Open-in-Jelly from Files/Google Drive, native iCloud/OneDrive folder sync, and Clear Cached Live Charts.

## Running on Your iPad
1. Open `Jelly.xcodeproj` in Xcode.
2. Select the **Jelly** target → **Signing & Capabilities** → choose your Apple Developer **Team** (and adjust the Bundle Identifier if needed).
3. Select your connected iPad (with **Developer Mode** enabled in `Settings → Privacy & Security → Developer Mode`) and press **Cmd + R**.

## License
See [LICENSE](LICENSE).
