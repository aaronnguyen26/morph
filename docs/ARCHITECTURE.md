# Morph System Architecture

Morph is a native macOS 14+ (`Package.swift`: `.macOS(.v14)`, Swift 6.0) Dynamic Island workspace and Live Activity companion built with AppKit (`NSPanel`, `NSHostingView`) and SwiftUI (`@MainActor` `ObservableObject` models).

---

## 1. High-Level Layering

```text
main.swift (AppDelegate, NSApplication.shared.setActivationPolicy(.accessory))
  ├── NotchModel (@MainActor ObservableObject — central state, geometry, routing, sub-models)
  ├── MorphController (@MainActor — NSPanel lifecycle, hover/dwell intent, click-through, drag)
  │     ├── NotchPanel (borderless NSPanel at .popUpMenu level, ignoresMouseEvents = true when resting)
  │     └── PassthroughHostingView<MorphIslandView> (hit-testing passthrough outside active bounds)
  ├── MenuBarManager (NSStatusItem menu bar controls)
  ├── ShortcutManager (NSMenu + local/global NSEvent & CGEvent media/hotkey taps)
  └── 7 Feature Modules + Supporting Engines
```

---

## 2. Core Shell & Windowing

### `Sources/morph/main.swift` (`AppDelegate`)
- Configures the app as a `.accessory` app (no Dock icon; overlays the hardware notch).
- Checks `AXIsProcessTrusted()` once on first launch (guarded by `Morph_HasPromptedAccessibility` in `UserDefaults` and `!MorphEnvironment.isTestingEnvironment`).
- Instantiates `NotchModel`, sets `model.interactionMode = .glassIsland`, and wires `MorphController`, `MenuBarManager`, and `ShortcutManager.shared`.

### `Sources/morph/NotchPanel.swift` (`NotchPanel: NSPanel`)
- Borderless, non-opaque, clear-background `NSPanel` at `.popUpMenu` window level with `.canJoinAllSpaces`, `.fullScreenAuxiliary`, `.stationary`, `.ignoresCycle`.
- Starts with `ignoresMouseEvents = true` for resting click-through.
- Registers for dragged types `[.fileURL, .URL, .string]` and delegates `NSDraggingDestination` callbacks.
- Suppresses all window ordering (`orderFrontRegardless`, `orderFront`, `makeKeyAndOrderFront`, `makeKey`, `order`) when `MorphEnvironment.isTestingEnvironment` is `true`.
- **Known shell issue**: `makeKeyAndOrderFront` and `makeKey` currently call `NSApp.activate(ignoringOtherApps: true)`, which can steal focus from the user's active browser/editor when triggered interactively.

### `Sources/morph/PassthroughHostingView.swift` (`PassthroughHostingView<Content: View>`)
- Subclass of `NSHostingView` that manages `NSTrackingArea` (`.mouseEnteredAndExited`, `.mouseMoved`, `.activeAlways`, `.inVisibleRect`) and forwards pointer/drag events to `MorphController`.
- Uses `getActiveBounds`, `isExpanded`, and `isDraggingActive` closures so pointer events outside the active island bounds pass through to underlying apps.

### `Sources/morph/MorphController.swift` (`MorphController`)
- Anchors the panel under the primary/built-in notch screen via `targetScreen()` (`NSScreen.screens.first(where: { $0.auxiliaryTopLeftArea != nil }) ?? NSScreen.main ?? NSScreen.screens[0]`).
- Coordinates three operational states (`MorphIslandState` / `GlassIslandState`):
  1. **Resting / Idle**: Whisper-thin outline, click-through (`ignoresMouseEvents = true`).
  2. **Extended Live Activity Pill**: Horizontally expanded pill when background tasks (timer, music, calendar alert, meeting, drop shelf, form tracker) are active.
  3. **Full Expanded Workspace**: `640 × 225 pt` squircle modal (`legacyLargeUI`) or Liquid Glass Island (`glassIsland`) / Spotlight Bar (`spotlightBar`).
- **Intent Differentiation**: Monitors global mouse velocity, clicks, keystrokes, and scroll events to cancel accidental hover triggers while users work in underlying apps.

### `Sources/morph/NotchModel.swift` (`NotchModel`)
Central `@MainActor` `ObservableObject` owning:
- Geometry & state: `idleWidth`, `idleHeight`, `currentWidth`, `currentHeight`, `islandState`, `glassIslandState`, `interactionMode`, `selectedTab` (`MorphTab`), `isExpanded`, `isPinned`.
- Child feature models (lines `1010–1018`):
  - `pomodoro: PomodoroModel`
  - `media: MediaControllerModel`
  - `scratchpad: ScratchpadModel`
  - `calendar: CalendarModel`
  - `dropShelf: DropShelfModel`
  - `meetingController: MeetingFlightControllerModel`
  - `formTracker: ApplicationFormModel`
  - `theme: MorphTheme` (`.shared`)
- Intelligence & Search: Integrates `MorphLocalIntelligenceEngine` (natural-language command routing), `MorphTimerQueryParser`, `MorphSpotlightCommandParser`, and `MorphSmartFinderService`.

---

## 3. Feature Modules Overview

| Feature | Model / Service | Primary Views |
| :--- | :--- | :--- |
| **Focus Timer** | `PomodoroModel` | `PomodoroView` |
| **Scratchpad Notes** | `ScratchpadModel` | `ScratchpadView` |
| **Calendar & Schedule** | `CalendarModel`, `CalendarEvent`, `GoogleCalendarAPIBridge`, `GoogleCalendarEngine`, `GoogleICSEngine`, `EventKitCalendarEngine` | `CalendarView`, `CalendarAccountSwitcherView`, `MorphIslandView` |
| **Music Player (YTM + System)** | `MediaControllerModel`, `YouTubeMusicEngine`, `YTMInnerTube`, `YTMProfileManager`, `YTMUserOfflineStore`, `NowPlayingManager`, `UniversalMediaController`, `SystemAudioService` | `MediaView`, `YTMProfileSwitcherView` |
| **Drop Shelf** | `DropShelfModel` | `DropShelfView`, `MorphIslandView` |
| **Form Assistant** | `ApplicationFormModel`, `MorphAppleScriptRunner` | `ApplicationFormTrackerView` |
| **Smart Finder** | `MorphSmartFinderService` (driven by `NotchModel`) | `GlassSmartFinderView` |
| **Supporting Hubs** | `MeetingFlightControllerModel`, `InAppMeetingEngine`, `GmailEngine`, `SupabaseService`, `NetworkMonitor` | `HomeView`, `ProfileView`, `GlassProfileView`, `CollapsedNotchView`, `MeetingFlightControllerView`, `MorphyMascotView`, `MorphAvatarView` |

---

## 4. Persistence & Configuration

| Store | Location / Keys | Used By |
| :--- | :--- | :--- |
| **`UserDefaults.standard`** | `MorphThemeMode`, `Morph_HasPromptedAccessibility`, `MorphScratchpadNotes`, `com.morph.calendar*`, `MorphDropShelfHold*`, `YTMProfile*`, `Pomodoro*` | `MorphTheme`, `main.swift`, `ScratchpadModel`, `CalendarModel`, `DropShelfModel`, `YTMProfileManager`, `PomodoroModel` |
| **Application Support** | `~/Library/Application Support/Morph/` (`scratchpad.json`, `scratchpad_notes.json`, offline YTM cache) | `ScratchpadModel`, `YTMUserOfflineStore` |
| **Config Directory** | `~/.config/morph/secrets.plist`, `~/.config/morph/calendar_tokens/<email>.json` | `MorphSecrets`, `GoogleCalendarAPIBridge` |
| **Cloud Backend** | Supabase REST (`SupabaseService.swift`) — focus sessions, form receipts, memory items, user profiles | `SupabaseService`, `ApplicationFormModel`, `UserProfile` |
| **Secrets Loading** | `MorphSecrets.value(env:plistKey:)` checks environment variables first, then `Bundle.main` `Secrets.plist`, then `~/.config/morph/secrets.plist` | All API/OAuth integrations |

---

## 5. External APIs & macOS Permissions

- **Accessibility (`NSAccessibilityUsageDescription`)**: `AXIsProcessTrusted()` / `AXObserver` for reading active browser/app UI and form fields (`ApplicationFormModel`), plus global `CGEvent` media/key taps (`ShortcutManager`).
- **Automation (`NSAppleEventsUsageDescription`)**: `MorphAppleScriptRunner` (`/usr/bin/osascript`) for browser DOM form detection/injection (`ApplicationFormModel`) and browser media tab control (`UniversalMediaController`).
- **Input Monitoring**: `CGEvent.tapCreate` / global key monitors (`ApplicationFormModel`, `ShortcutManager`).
- **Calendar (`NSCalendarsUsageDescription`, `NSCalendarsFullAccessUsageDescription`)**: Opt-in `EventKit` sync (`EventKitCalendarEngine`, disabled by default via `isMacCalendarSyncEnabled = false`), plus Google Calendar OAuth2 REST (`GoogleCalendarAPIBridge`) and ICS feeds (`GoogleICSEngine`).
- **Notifications (`UNUserNotificationCenter`)**: Upcoming event alerts (`CalendarModel.scheduleUpcomingSystemNotifications()`, guarded by `!isTestingEnvironment && Bundle.main.bundleIdentifier != nil`).
- **Spotlight (`NSMetadataQuery` / `MDQuery`)**: User-folder scoped file indexing (`MorphSmartFinderService`).
- **WebKit & Media**: Embedded `WKWebView` for `music.youtube.com` + direct InnerTube HTTP (`YouTubeMusicEngine`, `YTMInnerTube`), `MPNowPlayingInfoCenter` / `MPRemoteCommandCenter` (`NowPlayingManager`).
