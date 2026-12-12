# Morph Feature Reference

This document details all seven core feature modules in Morph: implemented capabilities, key source files/symbols, known pre-existing issues, and pending UI/HIG work.

---

## 1. Focus Timer

- **Status**: Model **Complete**; UI **Partially Complete** (arbitrary 1–180m input pending).
- **Key Files & Symbols**:
  - `Sources/morph/PomodoroModel.swift`: `PomodoroModel`, `PomodoroMode` (`.work`, `.shortBreak`, `.longBreak`), `targetEndDate` wall-clock countdown, `totalFocusedMinutes`, `setCustomDuration(_:)`, `adjustTime(by:)`.
  - `Sources/morph/NotchModel.swift`: `MorphTimerQueryParser` (parses `"45m"`, `"1h 30m"`, `"half an hour"`, `"break"`, `"long break"`).
  - `Sources/morph/PomodoroView.swift`: Zen Dial, mode pills, preset buttons, `DialScrollWheelCatcher`.
- **Recent Model Fixes**:
  - Wall-clock `targetEndDate` prevents macOS App Nap / timer drift.
  - `start()` resets `timeRemaining = totalDuration` when `timeRemaining <= 0` so completed timers restart cleanly.
  - `pause()` fires `MorphHaptics.levelChange()` only when `wasRunning == true`.
  - `totalFocusedMinutes` tracks actual completed session minutes instead of a hardcoded `25m` assumption.
- **Pending UI & HIG Work**:
  - Add an inline `TextField`/`Stepper` popover in `PomodoroView.swift` for arbitrary 1–180m durations (currently restricted to 5m drag/scroll steps or 4 presets).
  - Wire `DialScrollWheelCatcher` to `setCustomDuration` when `!pomodoro.isRunning`.
  - Display `pomodoro.totalFocusedMinutes` in `momentumText` and add a completion banner when `pomodoro.isCompleted` is `true`.
  - Raise `7.5pt–9.5pt` fonts and `<20pt` buttons to macOS HIG minimums (`>=11pt`, `>=24pt` hit targets) and add VoiceOver labels/adjustable actions to the Zen Dial.

---

## 2. Scratchpad Notes

- **Status**: Multi-note CRUD **Complete in Model**; Multi-note switcher **Pending in UI**.
- **Key Files & Symbols**:
  - `Sources/morph/ScratchpadModel.swift`: `ScratchpadNote` (`id`, `title`, `content`, `createdAt`, `updatedAt`, `preview`), `@Published notes`, `activeNoteID`, `startNewNote()`, `saveNewNote()`, `selectNote(id:)`, `updateNote(id:content:title:)`, `deleteNote(id:)`, `clear()`, `undoClear()`, `insertTimestamp()`.
  - `Sources/morph/ScratchpadView.swift`: Distraction-free `TextEditor`, markdown checklist support, `+ Bullet`, `Copy (⌘⇧C)`, `Pin (⌘⇧P)`, `Clear (⌘N)` with 8s undo.
- **Recent Model Fixes**:
  - Added multi-note CRUD with `UserDefaults` (`MorphScratchpadNotes`) and debounced (0.25s) `Application Support/Morph/scratchpad_notes.json` persistence, auto-migrating legacy single-string `text`.
  - Fixed `copyAll()` `DispatchWorkItem` cancellation race and `@MainActor` isolation in `undoTimer`.
- **Pending UI & HIG Work**:
  - Add a compact saved-notes list/switcher in `ScratchpadView.swift` exposing `startNewNote()`, `selectNote(id:)`, and `deleteNote(id:)`, plus a button for `insertTimestamp()`.
  - Add `.accessibilityLabel` to `TextEditor`, `.allowsHitTesting(false)` to the placeholder, and raise `7.5pt–9.5pt` text / `<20pt` pills to HIG minimums.

---

## 3. Calendar & Schedule

- **Status**: Multi-account, recurrence, completion, and notifications **Complete in Model**; Task completion & full field parity **Pending in UI** (`CalendarView.swift`).
- **Key Files & Symbols**:
  - `Sources/morph/CalendarEvent.swift`: `CalendarEvent`, `CalendarRecurrenceRule`, `recurrence: [String]?`, `reminderMinutes: Int?`, `isTaskItem`, `isRecurring`.
  - `Sources/morph/CalendarModel.swift`: Multi-account management (`mergeAllEvents()`), `addQuickEvent`, `updateEvent`, `deleteEvent`, `toggleTaskCompletion`, `evaluateUpcomingAlerts()`, `scheduleUpcomingSystemNotifications()`, `cancelSystemNotification(for:)`.
  - `Sources/morph/GoogleCalendarAPIBridge.swift`: OAuth2 + REST fetch/create/update/delete, `buildEventPayload` with `recurrence` and `reminders` overrides.
  - `Sources/morph/GoogleCalendarEngine.swift`, `Sources/morph/GoogleICSEngine.swift`, `Sources/morph/EventKitCalendarEngine.swift`: Browser sign-in, ICS feed fallback, and opt-in Apple EventKit sync.
  - `Sources/morph/CalendarView.swift`, `Sources/morph/CalendarAccountSwitcherView.swift`, `Sources/morph/MorphIslandView.swift` (Design 2 calendar views).
- **Recent Model Fixes**:
  - Removed hardcoded personal email fallbacks in `CalendarModel` and `GoogleCalendarEngine`.
  - Persisted `completedEventIDs` and `local_*` events in `UserDefaults`, preserved across `mergeAllEvents()`.
  - Fixed `evaluateUpcomingAlerts()` to exclude `isAllDay` and `isCompleted` events and respect per-event `reminderMinutes`.
- **Pending UI & HIG Work**:
  - `CalendarView.swift`: Add task completion checkbox + `.strikethrough(event.isCompleted)` in `eventCardRow`, `dayEventTile`, and `weekEventChip`.
  - `CalendarView.swift` (`fullAddEventView`): Add Event/Task toggle, Description, Guests, Custom Video Link, Timezone, Repeat (`CalendarRecurrenceRule`), Per-event Reminder picker, and pass `accountEmail` to `deleteEvent(id:accountEmail:)`.
  - `MorphIslandView.swift` (`design2FullSpaceAddView`): Add Repeat and Per-event Reminder rows.
  - Surface `calendar.accountAuthError` banner on OAuth failures.
  - Address HIG font sizes (`6.5–9.5pt`), `16–20pt` circular buttons, `NSApp.activate` focus-stealing after OAuth (`CalendarModel.swift:594-595`), and migrate Chrome `Preferences` scraping / plaintext tokens in `~/.config/morph/calendar_tokens/` to Keychain/sandboxed storage if targeting MAS.

---

## 4. Music Player (YouTube Music & Universal Controls)

- **Status**: Playback, Queue, Search, Playlists, Profiles, and Universal F8 Controls **Complete & Hardened**.
- **Key Files & Symbols**:
  - `Sources/morph/MediaControllerModel.swift`: `play`, `nextTrack`, `previousTrack`, `playNext`, `playQueueTrack`, catalog search, `syncPlaybackTicker()` (`ProcessInfo.beginActivity` App Nap prevention), mid-track stall watchdog, `friendlyYouTubeErrorMessage(_:)`.
  - `Sources/morph/YouTubeMusicEngine.swift`: `WKWebView` + InnerTube engine (`ensurePlayback`, `nextTrack`, `previousTrack`, `fetchUpNextQueue`, `refreshLibraryPlaylists`, `refreshQuickPicks`, `fetchAuthenticatedAccountProfile`, `startTransitionWatchdog`, `friendlyErrorMessage(_:)`).
  - `Sources/morph/YTMInnerTube.swift`, `Sources/morph/YTMProfileManager.swift`, `Sources/morph/YTMUserOfflineStore.swift`.
  - `Sources/morph/NowPlayingManager.swift` (`MPRemoteCommandCenter` / `MPNowPlayingInfoCenter`), `Sources/morph/UniversalMediaController.swift` (F8 browser/Morph toggle), `Sources/morph/SystemAudioService.swift`.
  - `Sources/morph/MediaView.swift`, `Sources/morph/YTMProfileSwitcherView.swift`.
- **Recent Model Fixes**:
  - Unified error abstraction via `YouTubeMusicEngine.friendlyErrorMessage(_:)` so raw HTTP codes (e.g., `HTTP 400`) and technical errors are never surfaced.
  - Added single transient retry (300ms backoff) in `directInnerTubeHTTP` for timeouts/429/5xx, HTML5 `<video>` `waiting`/`error` recovery, mid-track stall detection, and `ProcessInfo.beginActivity` to prevent App Nap throttling.
- **Pending UI & HIG/App Review Work**:
  - `MediaView.swift`: Surface `media.quickPicksError` with a friendly message + Retry button.
  - `MediaView.swift` & `YTMProfileSwitcherView.swift`: Raise `6pt–8.5pt` micro-fonts to `>=10pt–11pt` and add VoiceOver `.accessibilityLabel` / `.accessibilityHint` to profile rows and buttons.
  - **App Review note**: `UniversalMediaController` uses AppleScript against browsers, and `YouTubeMusicEngine` embeds `music.youtube.com` with ad fast-forwarding (`playbackRate = 16.0`, auto-skip) — see [Testing & Release](TESTING_AND_RELEASE.md) for MAS vs Developer ID implications.

---

## 5. Drop Shelf

- **Status**: Staging, Context-Awareness, and Drag-Out **Complete in Model**.
- **Key Files & Symbols**:
  - `Sources/morph/DropShelfModel.swift`: `stageFile(url:)` (standardized URL deduplication), drag-out lifecycle + Hold Mode (`MorphDropShelfHold*`), `resolveShareAnchorView()`, `triggerShareSheet`, `triggerShareAll`.
  - `Sources/morph/NotchModel.swift`: Context-aware visibility (`isContextAware`, `isBackgroundDropActive`, `activeIdleFeatures`, `onItemExported`/`onShelfEmptied`). Excluded from permanent `topBarFeatures`.
  - `Sources/morph/DropShelfView.swift`, `Sources/morph/MorphIslandView.swift`.
- **Recent Model Fixes**:
  - Standardized URLs in `stageFile(url:)` for reliable deduplication.
  - Added `resolveShareAnchorView()` fallback (`keyWindow -> mainWindow -> visible window`) and `MorphEnvironment.isTestingEnvironment` guard for Share sheets on non-activating `NSPanel`.
- **Pending UI & HIG Work**:
  - `DropShelfView.swift`: Increase remove (`xmark`) and expand chevron hit targets (`16–18pt` -> `>=24–28pt`), raise `7.5–9pt` labels to `>=10–11pt`, add VoiceOver labels/hints on `.onDrag` cards, and replace `NSCursor.openHand.push()/pop()` with safer cursor handling.

---

## 6. Form Assistant

- **Status**: Detection, Live Capture, Multi-Source Prediction, and DOM/AX Injection **Complete in Model**; History/Save/Autofill UI **Pending in `ApplicationFormTrackerView.swift`**.
- **Key Files & Symbols**:
  - `Sources/morph/ApplicationFormModel.swift`: `FormPlatformRegistry` (35+ platforms), `FormExclusionRegistry`, `detectActiveApplicationForm`, `FormContentRetriever.retrieveForm`, `FormInputAutoTracker.setupEventTap` (`CGEvent.tapCreate` + `NSEvent` fallback + `AXObserver`), `saveFormSnapshot`, `computeResolvedSavedInput(forQuestionLabel:)`, `injectAnswersWithReport`, `buildDOMInjectionAppleScript`, `executeSimpleAppleScript` (via `MorphAppleScriptRunner.run`).
  - `Sources/morph/ApplicationFormTrackerView.swift`.
- **Recent Model Fixes**:
  - Extended `computeResolvedSavedInput` to resolve predictions across `SupabaseService.shared.formReceipts`, `historySessions`, and `memoryItems` (`kind == "form"`) in addition to `profileAnswers`, `adaptiveProfileEntries`, and `savedFormCopies`.
  - Extended `buildDOMInjectionAppleScript` `directInputs` fallback to match `<label for="...">` / `closest('label')` and `<select>` elements.
  - Routed `executeSimpleAppleScript` through `MorphAppleScriptRunner.run(..., timeout: 1.5)`.
- **Pending UI & HIG Work**:
  - `ApplicationFormTrackerView.swift`: Add segmented mode switcher (`Live Form` | `Receipt` | `History`) in `body` so `historyReceiptsView` and `receiptDocumentView` are accessible.
  - Add `"Save Copy"` / `"Mark Submitted"` and `"Autofill All (N)"` buttons in `minimalFooterBar`.
  - Replace hardcoded `"Google Forms"` strings with dynamic `session?.sourceAppName` / `FormPlatformRegistry` names; add a macOS Permission Banner when Accessibility/Automation/Input Monitoring is missing; remove dead `@State` (`emailInput`, `selectedHistoryReceipt`) and technical jargon.
  - Raise `5.5pt–8pt` fonts to `>=10pt` body / `>=9pt` compact captions and add VoiceOver labels to icon-only controls.

---

## 7. Smart Finder

- **Status**: User-Folder Scoped Search, Python/Bundle Exclusion, and Native Open **Complete in Service**.
- **Key Files & Symbols**:
  - `Sources/morph/MorphSmartFinderService.swift`: Debounced search, shallow cache (`rebuildShallowCache()`), `MDQuery` (`MDQuerySetSearchScope`), `userFolderSearchScopes()`, `isUserFolderPath(_:)`, `isNoisePath(_:)`.
  - `Sources/morph/NotchModel.swift`: Search state, `NSWorkspace.shared.open`, Reveal in Finder, Return-key open.
  - `Sources/morph/GlassSmartFinderView.swift`.
- **Recent Service Fixes**:
  - Switched `MDQuery` and `rebuildShallowCache()` from computer-wide (`kMDQueryScopeComputer` / `/Applications`) to user folders only (`Desktop`, `Downloads`, `Documents`, `Movies`, `Music`, `Pictures`).
  - Expanded `isNoisePath` to exclude `.py`/`.pyc`/`.pyo`/`.pyd`, Python environments/caches (`venv`, `.venv`, `virtualenv`, `.conda`, `site-packages`, `dist-packages`, `__pycache__`, `.pytest_cache`, `.mypy_cache`, `.ruff_cache`, `.tox`, `.ipynb_checkpoints`), and bundle internals (`.app/`, `.framework`, `.bundle`, `.appex`, `.xpc`, `.kext`, `.plugin`, `.lproj`, `.xcodeproj/`, `.xcworkspace/`).
- **Pending UI & HIG Work**:
  - `GlassSmartFinderView.swift`: Update header `"FILES ON THIS MAC"` (`:54`) to `"USER FILES"` or `"DOCUMENTS & FILES"`; add Quick Look (`QLPreviewPanel`) preview support; add `.accessibilityLabel`/`.accessibilityAddTraits(.isButton)` on result rows; bump `24×24pt` quick-action buttons to `28×28pt`.
