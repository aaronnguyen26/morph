# Testing, Apple HIG, & Release Roadmap

---

## 1. Building & Running Tests

### Build

```bash
# Clean compile of morph executable + MorphTests
swift build

# Build & install Morph.app to /Applications/Morph.app (and ./Morph.app)
./scripts/build_app.sh --debug   # Debug build
./scripts/build_app.sh           # Release build (falls back to debug on OOM/failure)
```

> **Note on `.build` locks**: Avoid running multiple `swift build` or `swift test` invocations concurrently in the same workspace; SwiftPM locks `.build`.

### Running Tests

Targeted feature test suites are the most reliable way to verify changes:

```bash
swift test --filter CalendarGoalAuditTests
swift test --filter CalendarMultiAccountTests
swift test --filter FocusCustomTimeTests
swift test --filter ScratchpadNotesTests
swift test --filter MorphSmartFinderTests
swift test --filter YTMContinuousPlaylistAndQueueTests
swift test --filter LiquidGlassDropShelfTests
swift test --filter FormMemorySupabaseTests
```

#### Latest Verified Baseline (Post-Final-Edit)
- **`swift build`** (`morph` + `MorphTests`): **0 errors**.
- **79/79 passed** across the primary feature suites:
  - `CalendarGoalAuditTests`: 6/6 passed
  - `CalendarMultiAccountTests`: 19/19 passed
  - `FocusCustomTimeTests`: 10/10 passed
  - `ScratchpadNotesTests`: 3/3 passed
  - `MorphSmartFinderTests`: 11/11 passed
  - `YTMContinuousPlaylistAndQueueTests`: 30/30 passed (standalone run)

### Known Pre-Existing Test Issues

1. **Legacy `NotchModel` Dimension Assertions**:
   - `LiquidGlassDropShelfTests` (11/13 passed; 2 failures expecting resting width `280`/`220` vs current `348`).
   - `FormMemorySupabaseTests` (6/16 passed; 10 pre-existing `NotchModel` dimension mismatches; all form-prediction/DOM-injection tests pass).
   - `FormAdaptiveAndInjectionTests` also contains pre-existing `NotchModel` dimension mismatches.
2. **Intermittent Multi-Suite `SIGTRAP` (Signal 5)**:
   - Running an unfiltered `swift test` (or chaining `YTMContinuousPlaylistAndQueueTests` / `AppleUXEnhancementsTests` after view-rendering tests) can intermittently exit with signal 5 (`SIGTRAP`), whereas running the affected suite standalone (e.g., `swift test --filter YTMContinuousPlaylistAndQueueTests` or `testTabCyclingForwardAndBackwardWrapsCleanly`) passes cleanly.
3. **Test Environment Isolation**:
   - `MorphEnvironment.isTestingEnvironment` suppresses `NotchPanel` ordering, `MenuBarManager` status items, `MorphHaptics`, `UNUserNotificationCenter` scheduling, and live network/AppleScript side effects. Keep new tests isolated with dedicated `UserDefaults(suiteName:)` and temporary directories.

---

## 2. Apple macOS HIG Audit Summary

1. **Typography & Contrast**:
   - Multiple views (`MediaView.swift`, `YTMProfileSwitcherView.swift`, `PomodoroView.swift`, `ScratchpadView.swift`, `CalendarView.swift`, `DropShelfView.swift`, `ApplicationFormTrackerView.swift`) use `5.5pt–9.5pt` fonts. Raise to macOS HIG minimums (`>= 10pt–11pt` for captions/body, supporting Dynamic Type).
2. **Hit Targets & Keyboard Navigation**:
   - Several `.buttonStyle(.plain)` pills and icon buttons are `16–20pt` (`DropShelfView`, `CalendarView`, `PomodoroView`, `GlassSmartFinderView`). Increase to `>= 24×24pt` (ideally `28×28pt`) and ensure Full Keyboard Access focus rings.
3. **VoiceOver Accessibility**:
   - Add `.accessibilityLabel`, `.accessibilityValue`, `.accessibilityHint`, and `.accessibilityAdjustableAction` on custom interactive surfaces (Zen Dial, `ScratchpadView` `TextEditor`, `.onDrag` cards, `YTMProfileSwitcherView` rows, `GlassSmartFinderView` rows, icon-only buttons).
4. **Windowing & Focus Stealing**:
   - `NotchPanel.makeKeyAndOrderFront` / `makeKey` (`Sources/morph/NotchPanel.swift:47-57`) and `CalendarModel` post-OAuth (`Sources/morph/CalendarModel.swift:594-595`) call `NSApp.activate(ignoringOtherApps: true)`, stealing focus from the user's active app.
   - `MorphController.targetScreen()` (`Sources/morph/MorphController.swift:63`) falls back to `NSScreen.screens[0]`, which should be guarded safely when `NSScreen.screens` is empty.
5. **Menu Bar & Permissions UX**:
   - `MenuBarManager.swift` (`:58-64, :93, :141`) uses `"✓"` in menu titles instead of `NSMenuItem.state = .on`, and shows `"Hardware Baseline: ... pt"` debug text.
   - `main.swift` (`:15-22`) prompts Accessibility immediately at launch instead of contextually when a feature needs it, and does not offer a System Settings link if denied.

---

## 3. Distribution & Notarization Roadmap

### Mac App Store (MAS) vs. Developer ID + Notarization

| Requirement / Capability | Developer ID + Notarization | Mac App Store (App Sandbox) |
| :--- | :--- | :--- |
| `AXIsProcessTrusted()` / `CGEvent.tapCreate` | Allowed (user grants in System Settings) | **Blocked** by App Sandbox |
| `/usr/bin/osascript` browser automation (`UniversalMediaController`, `ApplicationFormModel`) | Allowed with `com.apple.security.automation.apple-events` | **Blocked** without temporary exceptions |
| Reading Chrome `~/Library/Application Support/Google/Chrome/Default/Preferences` (`CalendarModel`, `YTMProfileManager`) | Allowed (though discouraged; prefer OAuth/Keychain) | **Blocked** by App Sandbox |
| Plaintext OAuth tokens in `~/.config/morph/calendar_tokens/` | Allowed (migrate to Keychain recommended) | **Blocked** (must use App Group/Container + Keychain) |
| `YouTubeMusicEngine` `WKWebView` ad fast-forward / auto-skip (`playbackRate = 16.0`) | No App Review gate | **High Risk** under App Review Guideline 5.2 (Intellectual Property / third-party terms) |

**Recommendation**: Target **Direct Distribution (Developer ID + Hardened Runtime + Notarization)** first, while progressively migrating tokens/data into Keychain and `~/Library/Application Support/Morph/`.

### Required Release Artifacts (Currently Missing)

1. **Entitlements file (`Morph.entitlements`)**:
   - Currently `scripts/build_app.sh` signs ad-hoc (`codesign --sign -`) or with `Apple Development` without `--options runtime` or an `.entitlements` file.
   - For Developer ID + Hardened Runtime, add `Morph.entitlements` with:
     - `com.apple.security.automation.apple-events` (`true`)
     - `com.apple.security.cs.allow-jit` / `com.apple.security.network.client` (if needed for WebKit/networking under Hardened Runtime)
     - `com.apple.security.personal-information.calendars` (`true`)
2. **`Info.plist` (`Morph.app/Contents/Info.plist` & `scripts/build_app.sh`)**:
   - Already includes: `LSUIElement = true`, `LSMinimumSystemVersion = 14.0`, `NSCalendarsUsageDescription`, `NSCalendarsFullAccessUsageDescription`, `NSAppleEventsUsageDescription`, `NSAccessibilityUsageDescription`.
   - Add `NSInputMonitoringUsageDescription` (or document Input Monitoring requirement) if global `CGEvent` taps are used, and update `CFBundleShortVersionString` / `CFBundleVersion` per release.
3. **Code Signing & Notarization Pipeline**:
   - Sign with `codesign --force --deep --options runtime --entitlements Morph.entitlements --sign "Developer ID Application: <Team>" Morph.app`.
   - Archive with `ditto -c -k --keepParent Morph.app Morph.zip`.
   - Submit via `xcrun notarytool submit Morph.zip --keychain-profile "<profile>" --wait` and staple with `xcrun stapler staple Morph.app`.
