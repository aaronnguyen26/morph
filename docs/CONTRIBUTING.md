# Contributing & Next-Team Handoff Guide

---

## 1. Engineering Standards

### Swift 6 & `@MainActor` Concurrency
- `Package.swift` targets **Swift 6.0** and **macOS 14.0+**.
- UI-facing models (`NotchModel`, `PomodoroModel`, `ScratchpadModel`, `CalendarModel`, `MediaControllerModel`, `DropShelfModel`, `ApplicationFormModel`, `ShortcutManager`, `MenuBarManager`, `MorphTheme`) are `@MainActor` `ObservableObject`s.
- Background I/O (disk writes, HTTP requests, AppleScript execution via `MorphAppleScriptRunner`, `MDQuery`) must hop off the main actor or use async/serial queues and publish state updates back on `@MainActor`.
- **Never** leave unguarded `DispatchQueue.main.async` or `Timer` closures mutating `@MainActor` state without `@MainActor` / `Task { @MainActor in ... }` isolation.

### Model / View Separation
- Keep all business logic, persistence, network calls, and timers inside `*Model.swift` / `*Engine.swift` / `*Service.swift` files.
- Keep `*View.swift` files purely declarative SwiftUI bound to `@ObservedObject` / `@EnvironmentObject` models.
- Guard all side effects (window ordering, `NSApp.activate`, `NSHapticFeedbackManager`, `UNUserNotificationCenter`, live AppleScript/network) with `!MorphEnvironment.isTestingEnvironment` so unit tests never disturb the user's desktop.

### Design & Privacy Rules
- Follow [DESIGN.md](../DESIGN.md): strict monochromatic obsidian/silver/white palette, continuous squircles/capsules, `179 × 32 pt` hardware notch clearance, zero decorative status dots/pips, and never surface raw technical errors (e.g. `HTTP 400`) to users.
- Never hardcode API keys, OAuth client secrets, or personal emails in source files; use `MorphSecrets.value(env:plistKey:)`.

---

## 2. Prioritized Next-Team Handoff Roadmap

### P0 — High-Impact User-Facing UI Wiring (Models Already Ready)
1. **Form Assistant (`Sources/morph/ApplicationFormTrackerView.swift`)**:
   - Wire segmented mode switcher (`Live Form` | `Receipt` | `History`) in `body` to expose `historyReceiptsView` and `receiptDocumentView`.
   - Add `"Save Copy"` / `"Mark Submitted"` and `"Autofill All (N)"` CTAs in `minimalFooterBar`.
   - Replace hardcoded `"Google Forms"` labels with dynamic platform names and add a missing-permissions banner with System Settings deep links.
2. **Calendar (`Sources/morph/CalendarView.swift`, `Sources/morph/MorphIslandView.swift`)**:
   - Add task completion checkboxes + `.strikethrough(event.isCompleted)` in `eventCardRow`, `dayEventTile`, and `weekEventChip`.
   - Complete `fullAddEventView` (Task toggle, Description, Guests, Custom Link, Timezone, Repeat `CalendarRecurrenceRule`, Per-event Reminder, and pass `accountEmail` to `deleteEvent`).
   - Add Repeat & Reminder rows to `design2FullSpaceAddView` in `MorphIslandView.swift`, and surface `calendar.accountAuthError`.
3. **Notes (`Sources/morph/ScratchpadView.swift`)**:
   - Expose `scratchpad.notes` list/switcher (`startNewNote()`, `selectNote(id:)`, `deleteNote(id:)`) and `insertTimestamp()` button.
4. **Focus Timer (`Sources/morph/PomodoroView.swift`)**:
   - Add inline 1–180m custom minute input, wire `DialScrollWheelCatcher` to `setCustomDuration` when idle, show `pomodoro.totalFocusedMinutes`, and add a completion banner.
5. **Music & Smart Finder (`Sources/morph/MediaView.swift`, `Sources/morph/GlassSmartFinderView.swift`)**:
   - Surface `media.quickPicksError` with a Retry button in `MediaView.swift`.
   - Update `"FILES ON THIS MAC"` header to `"USER FILES"` and add Quick Look (`QLPreviewPanel`) in `GlassSmartFinderView.swift`.

### P1 — Apple HIG, Focus, & Shell Polish
1. **Stop Focus Stealing**: Remove `NSApp.activate(ignoringOtherApps: true)` from `NotchPanel.makeKeyAndOrderFront` / `makeKey` (use non-activating panel behavior unless text input explicitly requires focus) and after Calendar OAuth.
2. **Typography, Hit Targets, & VoiceOver**: Raise `5.5pt–9.5pt` micro-fonts across all feature views to `>=10pt–11pt`, enlarge `<24pt` buttons to `>=24–28pt`, and add `.accessibilityLabel` / `.accessibilityHint` / `.accessibilityValue` across interactive controls.
3. **Menu Bar & Permissions UX**: Replace `"✓"` strings in `MenuBarManager.swift` with `NSMenuItem.state = .on`, remove debug baseline text, and defer Accessibility prompting in `main.swift` until contextual feature use.

### P2 — Security, Distribution, & Test Hygiene
1. **Keychain & Sandboxed Storage**: Migrate OAuth tokens from `~/.config/morph/calendar_tokens/` to Keychain and remove Chrome `Preferences` file scraping (`CalendarModel.swift`, `YTMProfileManager.swift`).
2. **Release Pipeline**: Add `Morph.entitlements`, `--options runtime` in `scripts/build_app.sh`, and Developer ID notarization (`notarytool` + `stapler`).
3. **Fix Legacy Dimension Tests & Multi-Suite `SIGTRAP`**: Update outdated `NotchModel` resting-width expectations in `LiquidGlassDropShelfTests` / `FormMemorySupabaseTests` / `FormAdaptiveAndInjectionTests`, and isolate view-rendering tests causing intermittent signal 5 in unfiltered `swift test`.
