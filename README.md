# Morph

An autonomous Apple Dynamic Island workspace and Live Activity companion for macOS.

---

## Overview

Morph transforms the top region of your Mac into an autonomous, floating Dynamic Island. Floating downward with 14pt breathing clearance below the menu bar and notch, Morph rests silently without obstructing browser tabs, code editor splits, or application toolbars.

Morph operates across three distinct operational states:

1. **Normal Resting State:** Minimalist whisper-thin outline with transparent interior. Full click-through architecture (`ignoresMouseEvents = true`, `PassthroughHostingView.hitTest = nil`) allows clicking, dragging, and navigating underlying applications with zero interference.
2. **Extended Live Activity Pill:** When a background activity is active (Pomodoro countdown, YouTube Music playback, meeting in session, pinned notes, active file staging, or live form autofill), Morph elongates horizontally to display live status widgets while you work in other apps.
3. **Full Big UI (Fuller UI):** A 4-sided continuous squircle modal workspace (`640 × 225 pt`) expanding smoothly via a 0.38s spring animation upon deliberate hover dwell (`320ms`) or shortcut trigger.

---

## Universal Cross-Platform Intent Differentiation

Morph features an intent differentiation engine that distinguishes between navigating underlying applications and intentionally opening the Dynamic Island:

- **Universal Application Support:** Works universally across all macOS workspaces — Code Editors (VS Code, Xcode, JetBrains), Web Browsers (Chrome, Polar, Safari, Arc, Brave, Firefox, Edge), Terminals (iTerm, Terminal), and Productivity Suites (Figma, Slack, Notion, Pages, Finder).
- **Background Interaction Monitoring:** Global event monitors detect clicks (left, right, middle), drags, keystrokes, and trackpad scrolling in any underlying app, immediately cancelling pending hover expansion and enforcing a 450ms interaction cooldown buffer.
- **Velocity Gating:** Swift cursor movements across the island (`> 140 pt/s`) are recognized as traversal sweeps to tabs or window controls and will not trigger expansion.
- **Zero Bottom Protrusion:** When idle, Morph applies 0pt bottom padding to ensure tabs and toolbar controls directly below the pill remain 100% accessible.

---

## Core Features & Pages

- **Home — Ambient Intelligence Hub (`⌘1`):** Ambient status hub, daily glance, focus progress, and quick-launch launcher cards.
- **Focus Timer (`⌘2`):** Minimalist Pomodoro dial with live countdown Live Activity pill, custom intervals (`25m`, `15m`, `5m`, `1m`), and haptic phase notifications.
- **YouTube Music (`⌘3`):** WebKit-powered client with playlist browsing, artist exploration, live equalizer waveform Live Activity pill, volume slider, and background session persistence.
- **Scratchpad Notes (`⌘4`):** Distraction-free notepad with markdown checklist support, live word counter, clipboard export, and persistent notch wing pinning.
- **Calendar & Schedule (`⌘5`):** 7-column month grid, upcoming agenda countdown Live Activity pill, multi-calendar support, and 1-click Google Meet / FaceTime launcher.
- **Profile & Preferences (`⌘6`):** Apple ID account management, cloud sync status, battery & system health Live Activity pill, and theme customization.
- **Meeting Cockpit (`⌘7`):** Direct in-app meeting stage for Google Meet and Zoom with WebKit WebRTC capture, active call duration Live Activity pill, voice isolation, and tactile mic/video toggles.
- **Drop Shelf (`⌘8`):** AirDrop staging bay for drag-and-drop file organization, staged file count Live Activity pill, file type badges, and multi-file drag-out to external apps.
- **Application Form Tracker (`⌘9`):** Real-time form detection for Google Forms, Typeform, Workday, and 30+ ATS portals with DOM extraction, live question counter Live Activity pill, and automated keystroke streaming.
- **Quick Command Bar (`⌘K`):** Global Spotlight-style command palette to search, navigate tabs, toggle features, and trigger actions with arrow navigation.

---

## Keyboard Shortcuts

| Shortcut | Action |
| :--- | :--- |
| `⌘⌥M` | Toggle Expand / Collapse Island |
| `⌘⌥P` | Pin / Unpin Island Open |
| `⌘K` | Quick Command Palette |
| `⌘1` – `⌘6` | Navigate to Home, Timer, Music, Notes, Calendar, Profile |
| `⌘⌥Space` or `⌘⏎` | Play / Pause Music |
| `⌘⌥T` or `⌘T` | Start / Pause Focus Timer |
| `⌘[` / `⌘]` | Previous Track / Next Track |
| `⌘⇧C` | Copy Scratchpad to Clipboard |
| `⌘⇧P` | Pin Note to Island Wing |
| `⌥Space` | Toggle In-Meeting Mic Mute |
| `⌘W` / `Esc` | Collapse Island / Back to Home |
| `⌘Q` | Quit Morph |

---

## Installation & Build

### Requirements
- macOS 14.0 (Sonoma) or newer
- Swift 6.0+ / Xcode 15+

### Build from Source

```bash
git clone https://github.com/aaronnguyen26/morph.git
cd morph
./scripts/build_app.sh --debug
```

The build script compiles the binary and installs `Morph.app` to `/Applications/Morph.app`.

### Zero-Setup Gmail Sign-In

Morph works **out of the box** with no `.env`, `secrets.plist`, or OAuth client files required:
- **Sign in once with Gmail** in Morph (Calendar or YouTube Music) — Morph shares a persistent WebKit Google session across Calendar, YouTube Music, Profile, and Form Receipts.
- **Local-First Persistence:** Focus sessions, profile data, form receipts, and memories are stored locally in `UserDefaults` with zero network errors when Supabase is unconfigured.
- **Optional Cloud / REST Sync:** If you want optional Supabase cloud backup or Google OAuth2 REST API sync (Calendar/Tasks/Gmail API), see [`.env.example`](.env.example) or place credentials in `~/.config/morph/.env`, `~/.config/morph/secrets.plist`, or `~/.config/morph/oauth_client.json`.

For SwiftPM development and targeted test execution:

```bash
swift build
swift test --filter CalendarGoalAuditTests
```

---

## Documentation

- [System Architecture](docs/ARCHITECTURE.md) — `NotchPanel`, `MorphController`, `NotchModel`, 7 feature modules, persistence, and permissions
- [Feature Reference](docs/FEATURES.md) — Implementation status, key symbols, known issues, and pending UI work
- [Testing, Apple HIG & Release](docs/TESTING_AND_RELEASE.md) — Test suites, pre-existing test notes, HIG audit, and notarization roadmap
- [Contributing & Handoff Roadmap](docs/CONTRIBUTING.md) — Swift 6 / `@MainActor` standards and prioritized next-team roadmap
- [Design System](DESIGN.md) — Monochromatic visual discipline, geometry, and keyboard conventions

---

## Project Structure

```text
morph/
├── Package.swift                 # Swift 6.0 / macOS 14+ package manifest
├── Sources/morph/                # AppKit shell, @MainActor models, SwiftUI views, engines
├── Tests/MorphTests/             # Unit & integration test suites + Fixtures/
├── scripts/build_app.sh          # Debug/release .app bundler & /Applications installer
├── Morph.app/Contents/Info.plist # App bundle metadata & usage descriptions
├── docs/                         # Engineering handoff documentation
├── DESIGN.md                     # Visual & UX design guidelines
└── GEMINI.md                     # Repository AI operating rules
```
