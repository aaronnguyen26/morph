# Morph Product Direction & Systems Architecture

**Status:** Proposed Product & Architecture Direction  
**Scope:** Positioning, UX Pillars, Subsystem Architecture, and Phased Roadmap  
**Baseline:** Swift 6.0 / macOS 14+ (`Package.swift`), `DESIGN.md`, `docs/ARCHITECTURE.md`

---

## 1. Market Positioning & Differentiation

The macOS productivity and AI companion market is split across three disconnected categories:

| Category | Representative Products | Strengths | Structural Gaps |
| :--- | :--- | :--- | :--- |
| **Notch / Dynamic Island Utilities** | Alcove, NotchNook, Boring Notch, DynamicLake | Native feel, media controls, file trays, Live Activities | Passive drawers; battery/WindowServer bloat (reported 2–11 GB leaks / CPU spikes); no real agentic execution |
| **Launchers & File Shelves** | Raycast, Alfred, Monarch, Dropover | Fast keyboard dispatch, extension ecosystems, drag-and-drop shelves | Command bars interrupt flow; shelves only *hold* files without acting on them |
| **AI Desktop Companions & Browsers** | Screenpipe, Cluely, Highlight AI, Dia | Screen/audio memory, meeting copilots, tab-aware synthesis | Cloud-only privacy tradeoffs (Cluely, Dia), developer-heavy setup (Screenpipe), or focus-stealing OS automation |

### Where Morph Wins
Morph already combines two primitives no competitor has unified:
1. **A monochromatic obsidian Dynamic Island** (`640×225 pt`, `⌘⌥M`, `179×32 pt` notch clearance) governed by strict Zen Simplicity (`DESIGN.md`).
2. **Morph + the Isolated Background Computer**: a 100% local Ollama agent (`OllamaClient` on `http://127.0.0.1:11434`, `ModelRouter` selecting `qwen3.8:27b` or `gemma4:12b`) paired with an offscreen `1280×800` `WKWebView` (`MorphSandboxBrowser`) and `~/.morph/sandbox` shell (`OSAutomationTools.runShell`).

Morph's uncontested category is **an ambient control plane in the notch for a silent local co-worker operating on a Shadow Desk in parallel with the user**—zero cloud dependency, zero focus-stealing, and zero visual clutter.

---

## 2. Core Product Thesis & UX Pillars

**Thesis:** *From "Notch Utility + Chat Popup" to "Your Mac's Ambient Second Desk."*  
The user works on their **Live Desk** (foreground apps, spaces, cursor). Morph works on a **Shadow Desk** (`MorphSandboxBrowser` + `~/.morph/sandbox` + `MorphSmartFinderService`). The notch is the **physical mail slot** between the two.

### Pillar 1: The Notch as a "Mail Slot" (Live Peek & Artifact Handoffs)
- **Live Peek Lens:** While Morph runs background browser tasks in `MorphSandboxBrowser`, the collapsed notch displays only a subtle monochrome progress hairline (`DESIGN.md` compliant—no orange indicators or status pips). Hovering or pressing `⌘⌥M` lets the user peek a scaled live snapshot of Morph's offscreen `WKWebView` without switching spaces or losing foreground focus.
- **Artifact Bus (Drop Shelf & Scratchpad):** Instead of dumping walls of markdown into a chat modal (`AgentPopupView`), Morph delivers finished artifacts—cleaned CSVs, compiled PDFs, summaries, or drafts—directly to `DropShelfModel` (`DropShelfItem`) or `ScratchpadModel`.
- **Single-Gesture Approval Gates:** Irreversible actions (`AgentToolRegistry.isIrreversible`, such as `compose_email(send: true)` or destructive `run_shell` commands) surface as a compact monochrome `Approve / Deny` capsule bound to `AgentApprovalRequest`.

### Pillar 2: "Drop-to-Act" Smart Drop Shelf
Competitors' drop shelves (Dropover, NotchNook) are passive buckets. In Morph, dragging a file, screenshot, or URL onto `NotchPanel` (which already registers `[.fileURL, .URL, .string]`) offers **Hold** alongside **zero-prompt local Morph actions** executed on the Shadow Desk:
- **Receipt / Invoice:** Extract line items into `ScratchpadModel`.
- **CSV / JSON:** Clean, summarize, or generate a chart artifact back onto `DropShelfModel`.
- **URL:** Load offscreen in `MorphSandboxBrowser` and pin a 3-bullet TL;DR to the collapsed notch HUD (`CompactHUDMode` / `MorphBackgroundTaskPillState`).
- **Dense PDF:** Flag key dates/clauses and stage `CalendarModel` reminders behind an `Approve` capsule.

### Pillar 3: Ambient Cross-Module Loops
Morph's existing modules (`CalendarModel`, `MeetingFlightControllerModel`, `ScratchpadModel`, `ApplicationFormModel`, `MorphSmartFinderService`, `PomodoroModel`, `AgentRunner`) currently operate as separate views (`MorphTab` / `GlassIslandState`). Unifying them around shared event triggers turns them into zero-prompt workflows:
- **Pre-Flight / Post-Flight Meeting Autopilot:** Before a `CalendarEvent`, Morph silently gathers related local files (`MorphSmartFinderService`), prior notes (`ScratchpadModel`), and meeting URLs (`MorphSandboxBrowser`) into one monochrome Pre-Flight card. Post-meeting, Morph stages follow-up drafts (`compose_email(send: false)`) behind an approval gate.
- **Shadow Form & Research Relay:** When `ApplicationFormModel` detects a multi-field form, Morph runs parallel background lookups across local files and `MorphSandboxBrowser` to stage verified answers and an `AgentStepReceipt` before DOM/AX injection.
- **Focus-Shielded Batching:** During an active `PomodoroModel` `.work` session, Morph suppresses non-urgent handoffs and surfaces batched results only on transition to `.shortBreak` or `.longBreak`.

### Pillar 4: "Glass Box" Local Trust & Thermal Discipline
- **Verifiable Receipt Trail:** Every Morph run already records `AgentStepReceipt` entries (`toolName`, `argumentsSummary`, `status`, `verified`, `durationMs`). Exposing a compact local audit view (model used, `~/.morph/sandbox` paths touched, `MorphSandboxBrowser` URLs visited) proves zero bytes left `127.0.0.1`.
- **Battery & WindowServer Governor:** Directly counters NotchNook/Boring Notch battery and RAM complaints. Resting `NotchPanel` remains `ignoresMouseEvents = true` with zero active timers/animations; background Ollama inference and `MorphSandboxBrowser` tasks throttle or defer on low battery unless explicitly pinned (`isPinned`).

### Pillar 5: Morphy as Silent State Telemetry
`DESIGN.md` mandates a pure Zen Home screen (Morphy + single-line greeting + 3 action capsules, nothing else). Rather than adding badges or text counters, `MorphyMascotView` communicates Morph's state through subtle monochrome posture and aura transitions:
- **Resting:** Idle, zero-CPU ambient state.
- **Working:** Subtle monochrome motion indicating Morph is active on the Shadow Desk.
- **Awaiting Input / Handoff:** Gentle pulse when an `AgentApprovalRequest` or break-time batch is ready.

---

## 3. Proposed Architecture & Subsystem Design

The goal is to connect Morph, screen context, sandboxed tools, and the notch/island UX cleanly without turning `NotchModel` (already ~4,086 lines) into a deeper monolith.

```text
+-------------------------------------------------------------------+
|                        LIVE DESK (User)                           |
|  Foreground Apps   |  NotchPanel (NSPanel, click-through resting) |
+---------+----------+-----------------------+----------------------+
          |                                  ^
          | AX / ScreenContext / Drag-Drop   | Peek / Capsule / Artifact
          v                                  |
+-------------------------------------------------------------------+
|                   AMBIENT ORCHESTRATION LAYER                     |
|  NotchController / NotchModel (UI State & Module Ownership)       |
|  AmbientTriggerBus (Drop, Calendar Pre-Flight, Pomodoro, Form)    |
|  FocusGovernor (Thermal/Battery + Pomodoro .work batching)        |
+---------+----------------------------------+----------------------+
          |                                  |
          | Routed Goal + Scoped Context     | AgentStepReceipt /
          v                                  | AgentApprovalRequest
+-------------------------------------------------------------------+
|                    SHADOW DESK (Morph Runtime)                    |
|  AgentRunner (maxSteps=12, ModelRouter: qwen3.8:27b / gemma4:12b) |
|  OllamaClient (127.0.0.1:11434)                                   |
|  AgentToolRegistry (22 tools + isIrreversible safety gate)        |
|    ├── MorphSandboxBrowser (isolated offscreen WKWebView)         |
|    ├── OSAutomationTools (~/.morph/sandbox + ScreenContextInfo)   |
|    └── Local Context Adapters (SmartFinder, Scratchpad, DropShelf)|
+-------------------------------------------------------------------+
```

### 3.1 Clean Shell & Focus Isolation (`NotchPanel` & `MorphController`)
- **Non-Stealing Panel Activation:** `docs/ARCHITECTURE.md` notes that `NotchPanel.makeKeyAndOrderFront` and `makeKey` currently call `NSApp.activate(ignoringOtherApps: true)`, which steals focus from the user's active browser or editor. For ambient peeks, approval capsules, and drag-and-drop actions, Morph must present `NotchPanel` without activating `NSApp` unless the user explicitly invokes text input (e.g., typing in `AgentPopupView` or `ScratchpadView`).
- **Two-Mode Tool Routing:** `AgentRunner` currently triggers `didYieldPanelForGUI` when desktop GUI tools (`mouse_*`, `type_text`, `press_key`) run. The architecture should treat **Shadow Desk tools** (`browser_*`, `run_shell` in `~/.morph/sandbox`, `MorphSmartFinderService`, `DropShelfModel`, `ScratchpadModel`) as the default path so `NotchPanel` never needs to yield or move the user's cursor.

### 3.2 Hardened Shadow Desk (`MorphSandboxBrowser` & `OSAutomationTools`)
- **Isolated Browser Data Store:** `MorphSandboxBrowser.init()` currently uses `WKWebsiteDataStore.default()`, which shares cookies/storage with any other default WebKit contexts. Switching to a dedicated `WKWebsiteDataStore.nonPersistent()` (or a named Morph sandbox store) prevents cross-contamination with the user's personal sessions and supports clean resets.
- **Snapshot Stream for Live Peek:** Add a throttled, on-demand `WKSnapshotConfiguration` capture method on `MorphSandboxBrowser` (invoked *only* while the user hovers/opens the Live Peek Lens, never continuously in the background) so zero GPU/WindowServer work occurs when collapsed.
- **Receipt Provenance:** Extend `AgentStepReceipt` (or pair it with a lightweight `RunAuditSummary`) to tag each step's execution domain (`.shadowBrowser`, `.sandboxShell`, `.localContext`, `.liveDesktop`) and model name, powering the Glass Box trust view.

### 3.3 `AmbientTriggerBus` & `FocusGovernor` (Decoupled from `NotchModel`)
Instead of embedding agent orchestration inside `NotchModel`, introduce two focused, testable coordinators:
1. **`AmbientTriggerBus`:** Subscribes to existing publishers:
   - `DropShelfModel` item additions (Drop-to-Act classification by UTType/extension/URL).
   - `CalendarModel` upcoming event window (Pre-Flight / Post-Flight hooks).
   - `ApplicationFormModel` active multi-field detection (Shadow Form Relay).
   - `PomodoroModel.$mode` transitions (flushing queued handoffs on `.shortBreak` / `.longBreak`).
2. **`FocusGovernor`:** Pure policy layer deciding *when* a Morph result or `AgentApprovalRequest` may surface:
   - **During `PomodoroMode.work`:** Buffer non-critical results; allow only explicit user-triggered Drop-to-Act or safety approvals.
   - **On Low Power / Thermal Pressure (`ProcessInfo.processInfo.isLowPowerModeEnabled` / `thermalState`):** Pause speculative background triggers (Pre-Flight prefetching) while still honoring explicit user requests.

### 3.4 Screen Context & Permission Integrity
`OSAutomationTools.getScreenContext()` / `read_screen_vision` / `read_browser_page` bridge the Live Desk to Morph when the user explicitly asks about what is on screen.
- **Scoped Read-Only First:** Prefer Accessibility (`AXUIElement`) and `ScreenContextInfo` metadata before pixel capture, and gate continuous or proactive screen reading behind explicit user opt-in.
- **Signing Stability:** macOS TCC Screen Recording and Accessibility permissions bind to the app's code signature (`CDHash`). Release/local builds (`scripts/build_app.sh`) must maintain consistent signing identity so Morph's screen context does not silently break across rebuilds.

---

## 4. Phased Roadmap & Key Technical Risks

### Phase 1: Silent Shadow Desk & Focus Hygiene (Foundation)
- Fix `NotchPanel` focus-stealing (`NSApp.activate(ignoringOtherApps: true)` only on explicit text-input focus).
- Isolate `MorphSandboxBrowser` with a dedicated `WKWebsiteDataStore` and verify offscreen DOM interaction reliability.
- Add `executionDomain` provenance to `AgentStepReceipt` and a minimal Glass Box audit drawer in `AgentPopupView`.
- **Exit Criteria:** Morph completes multi-step `browser_*` + `run_shell` tasks in the background with zero cursor movement, zero window focus loss, and <1% idle CPU when collapsed.

### Phase 2: "Mail Slot" Handoffs & Drop-to-Act
- Implement `AmbientTriggerBus` + `FocusGovernor` (with `PomodoroModel` break batching and low-power gating).
- Add Drop-to-Act quick-action pills on `NotchPanel` drag-enter for URLs, PDFs, CSV/JSON, and images, outputting directly to `DropShelfModel` and `ScratchpadModel`.
- Add on-demand Live Peek Lens thumbnailing from `MorphSandboxBrowser` and monochrome state telemetry in `MorphyMascotView`.
- **Exit Criteria:** Dropping a URL or CSV onto the notch produces a shelf artifact or pinned HUD summary without opening a chat prompt.

### Phase 3: Ambient Cross-Module Loops
- Wire `CalendarModel` + `MeetingFlightControllerModel` Pre-Flight / Post-Flight loops (local file + note gathering via `MorphSmartFinderService` and `ScratchpadModel`, staged `compose_email(send: false)`).
- Wire `ApplicationFormModel` Shadow Form Relay with `AgentStepReceipt` verification before autofill.
- **Exit Criteria:** End-to-end Pre-Flight card and Shadow Form lookup run 100% locally on Ollama with single-tap `Approve / Deny` gates.

### Key Technical Risks & Tradeoffs

| Risk / Tradeoff | Impact | Mitigation |
| :--- | :--- | :--- |
| **Local LLM Latency & RAM Pressure** (`qwen3.8:27b` / `gemma4:12b` on 16 GB Macs) | Slow background turns or thermal throttling during user calls/builds | Keep `ModelRouter` biased toward `gemma4:12b` for fast Drop-to-Act tasks; enforce `FocusGovernor` deferral under `.lowPowerMode` or `.serious`/`.critical` thermal states; cap `maxSteps` for ambient triggers (e.g., 4–6 vs. 12). |
| **TCC Permission Fragility** (Accessibility / Screen Recording) | `AXIsProcessTrusted()` or ScreenCaptureKit silently returns empty after app updates | Default to Shadow Desk tools (`MorphSandboxBrowser`, `MorphSmartFinderService`, `~/.morph/sandbox`) that require zero TCC permissions; maintain stable signing in `scripts/build_app.sh`. |
| **WebKit Bot-Detection / Auth Walls in `MorphSandboxBrowser`** | Offscreen `WKWebView` with an isolated `WKWebsiteDataStore` won't have the user's logged-in cookies | Keep the isolated store as default for privacy/safety; gracefully degrade to a 1-click "Open in Live Browser / Drop URL" handoff rather than scraping authenticated sessions without consent. |
| **Notification / Ambient Fatigue** | Proactive Pre-Flight cards or Drop-to-Act prompts violate `DESIGN.md` Zen Simplicity | Enforce `FocusGovernor` batching during `PomodoroMode.work`, keep resting notch strictly monochrome with zero persistent badges, and require user drag/hover/hotkey intent before expanding. |
