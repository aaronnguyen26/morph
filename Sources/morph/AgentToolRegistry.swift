import Foundation

/// Central registry of Morph's macOS desktop automation tools, Ollama schemas,
/// safety/irreversibility checks, and async execution dispatch.
public enum AgentToolRegistry {
    // MARK: - Tool Schemas

    private struct ToolSpec: Sendable {
        let name: String
        let description: String
        let parameters: JSONValue
    }

    private static let specs: [ToolSpec] = [
        ToolSpec(
            name: "mouse_move",
            description: "Move the macOS mouse cursor to global screen coordinates (x, y).",
            parameters: .object([
                "type": .string("object"),
                "properties": .object([
                    "x": .object(["type": .string("number"), "description": .string("Horizontal screen coordinate in points.")]),
                    "y": .object(["type": .string("number"), "description": .string("Vertical screen coordinate in points.")])
                ]),
                "required": .array([.string("x"), .string("y")])
            ])
        ),
        ToolSpec(
            name: "mouse_click",
            description: "Click the mouse at (x, y) with left or right button and optional click_count (1 or 2).",
            parameters: .object([
                "type": .string("object"),
                "properties": .object([
                    "x": .object(["type": .string("number"), "description": .string("Horizontal screen coordinate in points.")]),
                    "y": .object(["type": .string("number"), "description": .string("Vertical screen coordinate in points.")]),
                    "button": .object([
                        "type": .string("string"),
                        "enum": .array([.string("left"), .string("right")]),
                        "description": .string("Mouse button to click (default: left).")
                    ]),
                    "click_count": .object([
                        "type": .string("integer"),
                        "description": .string("Number of clicks: 1 for single click, 2 for double click (default: 1).")
                    ])
                ]),
                "required": .array([.string("x"), .string("y")])
            ])
        ),
        ToolSpec(
            name: "mouse_drag",
            description: "Drag the mouse from (from_x, from_y) to (to_x, to_y).",
            parameters: .object([
                "type": .string("object"),
                "properties": .object([
                    "from_x": .object(["type": .string("number"), "description": .string("Starting X coordinate.")]),
                    "from_y": .object(["type": .string("number"), "description": .string("Starting Y coordinate.")]),
                    "to_x": .object(["type": .string("number"), "description": .string("Destination X coordinate.")]),
                    "to_y": .object(["type": .string("number"), "description": .string("Destination Y coordinate.")])
                ]),
                "required": .array([.string("from_x"), .string("from_y"), .string("to_x"), .string("to_y")])
            ])
        ),
        ToolSpec(
            name: "scroll",
            description: "Scroll horizontally or vertically by pixel deltas, optionally at (x, y).",
            parameters: .object([
                "type": .string("object"),
                "properties": .object([
                    "delta_x": .object(["type": .string("integer"), "description": .string("Horizontal scroll delta in pixels (default: 0).")]),
                    "delta_y": .object(["type": .string("integer"), "description": .string("Vertical scroll delta in pixels (positive scrolls up, negative scrolls down).")]),
                    "x": .object(["type": .string("number"), "description": .string("Optional X coordinate to move cursor to before scrolling.")]),
                    "y": .object(["type": .string("number"), "description": .string("Optional Y coordinate to move cursor to before scrolling.")])
                ]),
                "required": .array([.string("delta_y")])
            ])
        ),
        ToolSpec(
            name: "type_text",
            description: "Type Unicode text into the currently focused application.",
            parameters: .object([
                "type": .string("object"),
                "properties": .object([
                    "text": .object(["type": .string("string"), "description": .string("The text string to type.")])
                ]),
                "required": .array([.string("text")])
            ])
        ),
        ToolSpec(
            name: "press_key",
            description: "Press a keyboard key with optional modifiers (cmd, shift, opt/alt, ctrl).",
            parameters: .object([
                "type": .string("object"),
                "properties": .object([
                    "key": .object(["type": .string("string"), "description": .string("Key name (return, tab, escape, space, delete, up, down, left, right, f1-f12, or a letter/digit).")]),
                    "modifiers": .object([
                        "type": .string("array"),
                        "items": .object(["type": .string("string")]),
                        "description": .string("Modifier keys such as cmd, shift, opt, alt, ctrl.")
                    ])
                ]),
                "required": .array([.string("key")])
            ])
        ),
        ToolSpec(
            name: "open_app",
            description: "Open or activate a macOS application by name (e.g., Notes, Terminal, Google Chrome).",
            parameters: .object([
                "type": .string("object"),
                "properties": .object([
                    "name": .object(["type": .string("string"), "description": .string("Application name.")])
                ]),
                "required": .array([.string("name")])
            ])
        ),
        ToolSpec(
            name: "open_url",
            description: "Open an http, https, mailto, or file URL in the user's configured default main browser (or system handler). For autonomous background web tasks without interrupting the user, use browser_open instead.",
            parameters: .object([
                "type": .string("object"),
                "properties": .object([
                    "url": .object(["type": .string("string"), "description": .string("The URL to open.")])
                ]),
                "required": .array([.string("url")])
            ])
        ),
        ToolSpec(
            name: "compose_email",
            description: "Compose an email draft in Mail.app (or mailto fallback). Always drafts safely by default; setting send=true requires user approval.",
            parameters: .object([
                "type": .string("object"),
                "properties": .object([
                    "to": .object(["type": .string("string"), "description": .string("Recipient email address.")]),
                    "subject": .object(["type": .string("string"), "description": .string("Email subject line.")]),
                    "body": .object(["type": .string("string"), "description": .string("Email body content.")]),
                    "send": .object(["type": .string("boolean"), "description": .string("Whether to send immediately (default: false, drafts only).")])
                ]),
                "required": .array([.string("to"), .string("subject"), .string("body")])
            ])
        ),
        ToolSpec(
            name: "run_shell",
            description: "Run a local zsh command and return exit code, stdout, and stderr.",
            parameters: .object([
                "type": .string("object"),
                "properties": .object([
                    "command": .object(["type": .string("string"), "description": .string("Shell command.")]),
                    "timeout": .object(["type": .string("number"), "description": .string("Timeout in seconds (default: 15).")])
                ]),
                "required": .array([.string("command")])
            ])
        ),
        ToolSpec(
            name: "clipboard_read",
            description: "Read the current plain-text contents of the macOS clipboard.",
            parameters: .object([
                "type": .string("object"),
                "properties": .object([:]),
                "required": .array([])
            ])
        ),
        ToolSpec(
            name: "clipboard_write",
            description: "Write plain text to the macOS clipboard.",
            parameters: .object([
                "type": .string("object"),
                "properties": .object([
                    "text": .object(["type": .string("string"), "description": .string("Text to copy to the clipboard.")])
                ]),
                "required": .array([.string("text")])
            ])
        ),
        ToolSpec(
            name: "get_screen_context",
            description: "Get frontmost app, screen bounds, mouse position, and Accessibility/Screen Recording status.",
            parameters: .object([
                "type": .string("object"),
                "properties": .object([:]),
                "required": .array([])
            ])
        ),
        ToolSpec(
            name: "inspect_ui_elements",
            description: "Inspect visible interactive UI elements (buttons, text fields, links, menu items) of the frontmost or named app with their screen (x, y) center coordinates. Automatically falls back to browser page reading and screen vision if Accessibility permission is not granted.",
            parameters: .object([
                "type": .string("object"),
                "properties": .object([
                    "app_name": .object(["type": .string("string"), "description": .string("Optional application name (defaults to frontmost application).")])
                ]),
                "required": .array([])
            ])
        ),
        ToolSpec(
            name: "read_browser_page",
            description: "Strictly read-only: read the already-open active tab's URL, title, and visible page text from the user's main logged-in browser (Google Chrome, Arc, Brave Browser, Microsoft Edge, Dia, Vivaldi, Opera, Safari, Polar, Firefox, Zen, etc.) without ever stealing focus, switching windows, or opening tabs. For Morph's own isolated background browser, use browser_read instead.",
            parameters: .object([
                "type": .string("object"),
                "properties": .object([
                    "app_name": .object(["type": .string("string"), "description": .string("Optional browser name (e.g. Google Chrome, Arc, Brave Browser, Microsoft Edge, Dia, Vivaldi, Opera, Safari, Polar, Firefox). Defaults to the frontmost browser or configured default browser.")])
                ]),
                "required": .array([])
            ])
        ),
        ToolSpec(
            name: "main_browser_click",
            description: "Click a link, button, or element in the active tab of the user's main logged-in browser (Chromium/Safari) via sanctioned AppleScript JavaScript without stealing focus. Requires 'Allow JavaScript from Apple Events' to be enabled. For Morph's isolated offscreen browser, use browser_click.",
            parameters: .object([
                "type": .string("object"),
                "properties": .object([
                    "target": .object(["type": .string("string"), "description": .string("CSS selector, visible text, or aria-label of the element to click.")]),
                    "app_name": .object(["type": .string("string"), "description": .string("Optional browser name (defaults to frontmost or configured default browser).")])
                ]),
                "required": .array([.string("target")])
            ])
        ),
        ToolSpec(
            name: "main_browser_type",
            description: "Type text into an input, textarea, or contenteditable field in the active tab of the user's main logged-in browser (Chromium/Safari) via sanctioned AppleScript JavaScript without stealing focus, and optionally submit. Requires 'Allow JavaScript from Apple Events' to be enabled. For Morph's isolated offscreen browser, use browser_type.",
            parameters: .object([
                "type": .string("object"),
                "properties": .object([
                    "selector": .object(["type": .string("string"), "description": .string("CSS selector, placeholder, aria-label, or name of the input field.")]),
                    "text": .object(["type": .string("string"), "description": .string("Text to enter into the field.")]),
                    "submit": .object(["type": .string("boolean"), "description": .string("Whether to submit/press Enter after typing (default: false).")]),
                    "app_name": .object(["type": .string("string"), "description": .string("Optional browser name (defaults to frontmost or configured default browser).")])
                ]),
                "required": .array([.string("selector"), .string("text")])
            ])
        ),
        ToolSpec(
            name: "read_screen_vision",
            description: "Capture silent screenshot and return windows + OCR text (<1s). Set include_vision=true only when visual description beyond OCR is needed.",
            parameters: .object([
                "type": .string("object"),
                "properties": .object([
                    "question": .object(["type": .string("string"), "description": .string("Optional focus question when include_vision=true.")]),
                    "include_vision": .object(["type": .string("boolean"), "description": .string("Default false (fast OCR). Set true for VLM visual analysis.")]),
                    "mode": .object(["type": .string("string"), "description": .string("'fast' (default) or 'vision'.")])
                ]),
                "required": .array([])
            ])
        ),
        ToolSpec(
            name: "browser_open",
            description: "Open a URL in Morph's own local isolated offscreen browser (MorphSandboxBrowser) for autonomous web tasks—never touches or interrupts the user's main browser—and return the page title, final URL, and visible text.",
            parameters: .object([
                "type": .string("object"),
                "properties": .object([
                    "url": .object(["type": .string("string"), "description": .string("The URL to open in Morph's local isolated browser.")])
                ]),
                "required": .array([.string("url")])
            ])
        ),
        ToolSpec(
            name: "browser_read",
            description: "Read the current page in Morph's own local isolated offscreen browser (MorphSandboxBrowser) for autonomous web tasks: URL, title, visible text, and interactive elements with data-morph-idx selectors. For the user's main browser, use read_browser_page.",
            parameters: .object([
                "type": .string("object"),
                "properties": .object([:]),
                "required": .array([])
            ])
        ),
        ToolSpec(
            name: "browser_click",
            description: "Click a link, button, or element in Morph's own local isolated offscreen browser (MorphSandboxBrowser) by CSS selector, data-morph-idx (e.g. \"[3]\" or \"3\"), or visible text.",
            parameters: .object([
                "type": .string("object"),
                "properties": .object([
                    "target": .object(["type": .string("string"), "description": .string("CSS selector, data-morph-idx, or visible button/link text to click.")])
                ]),
                "required": .array([.string("target")])
            ])
        ),
        ToolSpec(
            name: "browser_type",
            description: "Type text into an input/textarea in Morph's own local isolated offscreen browser (MorphSandboxBrowser) matching CSS selector, data-morph-idx, placeholder, or label, and optionally submit.",
            parameters: .object([
                "type": .string("object"),
                "properties": .object([
                    "selector": .object(["type": .string("string"), "description": .string("CSS selector, data-morph-idx, placeholder, or label of the input field.")]),
                    "text": .object(["type": .string("string"), "description": .string("Text to enter into the field.")]),
                    "submit": .object(["type": .string("boolean"), "description": .string("Whether to press Enter / submit the form after typing (default: false).")])
                ]),
                "required": .array([.string("selector"), .string("text")])
            ])
        ),
        ToolSpec(
            name: "browser_scroll",
            description: "Scroll Morph's own local isolated offscreen browser (MorphSandboxBrowser) vertically by delta_y pixels (positive scrolls down, negative scrolls up).",
            parameters: .object([
                "type": .string("object"),
                "properties": .object([
                    "delta_y": .object(["type": .string("integer"), "description": .string("Vertical scroll delta in pixels (positive scrolls down, negative scrolls up).")])
                ]),
                "required": .array([.string("delta_y")])
            ])
        ),
        ToolSpec(
            name: "browser_back",
            description: "Navigate back to the previous page in Morph's own local isolated offscreen browser (MorphSandboxBrowser) history.",
            parameters: .object([
                "type": .string("object"),
                "properties": .object([:]),
                "required": .array([])
            ])
        ),
        ToolSpec(
            name: "browser_press_key",
            description: "Press a keyboard key (e.g. 'Enter', 'Tab', 'Escape', 'ArrowDown', 'Space') in Morph's own local isolated offscreen browser (MorphSandboxBrowser).",
            parameters: .object([
                "type": .string("object"),
                "properties": .object([
                    "key": .object(["type": .string("string"), "description": .string("Key name to dispatch to the focused element in MorphSandboxBrowser.")])
                ]),
                "required": .array([.string("key")])
            ])
        ),
        ToolSpec(
            name: "browser_wait",
            description: "Wait briefly (in milliseconds, clamped safely) for dynamic content or navigation to settle in Morph's own local isolated offscreen browser (MorphSandboxBrowser).",
            parameters: .object([
                "type": .string("object"),
                "properties": .object([
                    "milliseconds": .object(["type": .string("integer"), "description": .string("Duration to wait in milliseconds (default: 500).")])
                ]),
                "required": .array([])
            ])
        ),
        ToolSpec(
            name: "browser_snapshot",
            description: "Capture an offscreen PNG snapshot of Morph's own local isolated browser (MorphSandboxBrowser) without opening any window on the user's screen.",
            parameters: .object([
                "type": .string("object"),
                "properties": .object([
                    "path": .object(["type": .string("string"), "description": .string("Optional output path (defaults to ~/.morph/node/browser_snapshot.png).")])
                ]),
                "required": .array([])
            ])
        ),
        ToolSpec(
            name: "brain_remember",
            description: "Save a persistent fact, preference, or project note to Second Brain (~/.morph/brain/).",
            parameters: .object([
                "type": .string("object"),
                "properties": .object([
                    "topic": .object(["type": .string("string"), "description": .string("Short topic key.")]),
                    "content": .object(["type": .string("string"), "description": .string("Content to remember.")]),
                    "tags": .object([
                        "type": .string("array"),
                        "items": .object(["type": .string("string")]),
                        "description": .string("Optional tags.")
                    ]),
                    "kind": .object([
                        "type": .string("string"),
                        "enum": .array([.string("fact"), .string("preference"), .string("project_note")]),
                        "description": .string("Memory kind (default: fact).")
                    ]),
                    "source": .object(["type": .string("string"), "description": .string("Optional source (default: agent).")]),
                    "append": .object(["type": .string("boolean"), "description": .string("Append to existing topic instead of overwriting (default: false).")])
                ]),
                "required": .array([.string("topic"), .string("content")])
            ])
        ),
        ToolSpec(
            name: "brain_recall",
            description: "Search Second Brain for facts, preferences, project notes, and past outcomes.",
            parameters: .object([
                "type": .string("object"),
                "properties": .object([
                    "query": .object(["type": .string("string"), "description": .string("Search query.")]),
                    "kind": .object([
                        "type": .string("string"),
                        "enum": .array([.string("fact"), .string("preference"), .string("project_note"), .string("episodic")]),
                        "description": .string("Optional kind filter.")
                    ]),
                    "tags": .object([
                        "type": .string("array"),
                        "items": .object(["type": .string("string")]),
                        "description": .string("Optional tag filters.")
                    ]),
                    "limit": .object(["type": .string("integer"), "description": .string("Max results (default: 5).")])
                ]),
                "required": .array([.string("query")])
            ])
        ),
        ToolSpec(
            name: "brain_list",
            description: "List recent Second Brain memories, optionally filtered by kind or tags.",
            parameters: .object([
                "type": .string("object"),
                "properties": .object([
                    "kind": .object([
                        "type": .string("string"),
                        "enum": .array([.string("fact"), .string("preference"), .string("project_note"), .string("episodic")]),
                        "description": .string("Optional kind filter.")
                    ]),
                    "tags": .object([
                        "type": .string("array"),
                        "items": .object(["type": .string("string")]),
                        "description": .string("Optional tag filters.")
                    ]),
                    "limit": .object(["type": .string("integer"), "description": .string("Max results (default: 20).")])
                ]),
                "required": .array([])
            ])
        ),
        ToolSpec(
            name: "schedule_task",
            description: "Schedule an autonomous background task or reminder (one-shot or recurring) that notifies the user when due.",
            parameters: .object([
                "type": .string("object"),
                "properties": .object([
                    "title": .object(["type": .string("string"), "description": .string("Short title for the reminder or task.")]),
                    "kind": .object([
                        "type": .string("string"),
                        "enum": .array([.string("reminder"), .string("task")]),
                        "description": .string("Whether to show a reminder notification ('reminder') or autonomously execute a goal ('task').")
                    ]),
                    "goal_or_message": .object(["type": .string("string"), "description": .string("Reminder message or autonomous goal prompt.")]),
                    "delay_seconds": .object(["type": .string("number"), "description": .string("Seconds from now until first run (minimum 5).")]),
                    "interval_seconds": .object(["type": .string("number"), "description": .string("Optional repeat interval in seconds for recurring schedules.")])
                ]),
                "required": .array([.string("title"), .string("goal_or_message"), .string("delay_seconds")])
            ])
        ),
        ToolSpec(
            name: "list_schedules",
            description: "List all active and completed autonomous background schedules and reminders.",
            parameters: .object([
                "type": .string("object"),
                "properties": .object([:]),
                "required": .array([])
            ])
        ),
        ToolSpec(
            name: "cancel_schedule",
            description: "Cancel and remove a scheduled task or reminder by UUID.",
            parameters: .object([
                "type": .string("object"),
                "properties": .object([
                    "id": .object(["type": .string("string"), "description": .string("Schedule UUID.")])
                ]),
                "required": .array([.string("id")])
            ])
        ),
        ToolSpec(
            name: "brain_forget",
            description: "Delete a Second Brain memory by UUID.",
            parameters: .object([
                "type": .string("object"),
                "properties": .object([
                    "id": .object(["type": .string("string"), "description": .string("Memory UUID.")])
                ]),
                "required": .array([.string("id")])
            ])
        ),
        ToolSpec(
            name: "delegate_subtask",
            description: "Delegate an independent subtask to an isolated sub-agent and return its verified summary.",
            parameters: .object([
                "type": .string("object"),
                "properties": .object([
                    "goal": .object(["type": .string("string"), "description": .string("Self-contained sub-agent goal.")])
                ]),
                "required": .array([.string("goal")])
            ])
        ),
        ToolSpec(
            name: "noca_open",
            description: "Open a URL in Morph's Virtual Computer browser and return [observation_id: obs-N], title, URL, text, and [idx] elements.",
            parameters: .object([
                "type": .string("object"),
                "properties": .object([
                    "url": .object(["type": .string("string"), "description": .string("URL to open.")])
                ]),
                "required": .array([.string("url")])
            ])
        ),
        ToolSpec(
            name: "noca_observe",
            description: "Observe the Virtual Computer browser (or target=\"desktop\") and return [observation_id: obs-N], scroll metrics, elements, and selectors.",
            parameters: .object([
                "type": .string("object"),
                "properties": .object([
                    "target": .object([
                        "type": .string("string"), "enum": .array([.string("virtual_browser"), .string("desktop")]),
                        "description": .string("Target (default: virtual_browser).")
                    ]),
                    "include_screenshot": .object([
                        "type": .string("boolean"),
                        "description": .string("Attach a vision screenshot (default: false).")
                    ])
                ]),
                "required": .array([])
            ])
        ),
        ToolSpec(
            name: "noca_click",
            description: "Click an element (Virtual browser: \"selector\" [idx]/CSS/text + optional \"observation_id\"; Desktop: \"x\",\"y\"). Returns updated [observation_id].",
            parameters: .object([
                "type": .string("object"),
                "properties": .object([
                    "target": .object(["type": .string("string"), "enum": .array([.string("virtual_browser"), .string("desktop")]), "description": .string("Target (default: virtual_browser).")]),
                    "selector": .object(["type": .string("string"), "description": .string("CSS selector, [idx], or visible text.")]),
                    "observation_id": .object(["type": .string("string"), "description": .string("Optional observation ID (e.g. obs-1).")]),
                    "x": .object(["type": .string("number"), "description": .string("Desktop X coordinate.")]),
                    "y": .object(["type": .string("number"), "description": .string("Desktop Y coordinate.")])
                ]),
                "required": .array([])
            ])
        ),
        ToolSpec(
            name: "noca_type",
            description: "Type text (Virtual browser: \"selector\", \"text\", optional \"submit\"/\"observation_id\"; Desktop: \"text\"). Returns updated [observation_id].",
            parameters: .object([
                "type": .string("object"),
                "properties": .object([
                    "target": .object(["type": .string("string"), "enum": .array([.string("virtual_browser"), .string("desktop")]), "description": .string("Target (default: virtual_browser).")]),
                    "selector": .object(["type": .string("string"), "description": .string("CSS selector, [idx], placeholder, or label.")]),
                    "text": .object(["type": .string("string"), "description": .string("Text to type.")]),
                    "submit": .object(["type": .string("boolean"), "description": .string("Press Enter after typing (default: false).")]),
                    "observation_id": .object(["type": .string("string"), "description": .string("Optional observation ID (e.g. obs-1).")])
                ]),
                "required": .array([.string("text")])
            ])
        ),
        ToolSpec(
            name: "noca_key",
            description: "Send a key press (Virtual browser or focused Desktop app). Returns updated [observation_id].",
            parameters: .object([
                "type": .string("object"),
                "properties": .object([
                    "target": .object(["type": .string("string"), "enum": .array([.string("virtual_browser"), .string("desktop")]), "description": .string("Target (default: virtual_browser).")]),
                    "key": .object(["type": .string("string"), "description": .string("Key name (e.g. Enter, Tab, Escape, Cmd+Enter).")])
                ]),
                "required": .array([.string("key")])
            ])
        ),
        ToolSpec(
            name: "noca_scroll",
            description: "Scroll Virtual Computer browser by pixel deltas (positive delta_y scrolls down). Returns updated [observation_id].",
            parameters: .object([
                "type": .string("object"),
                "properties": .object([
                    "target": .object(["type": .string("string"), "enum": .array([.string("virtual_browser"), .string("desktop")]), "description": .string("Target (default: virtual_browser).")]),
                    "delta_x": .object(["type": .string("integer"), "description": .string("Horizontal delta in pixels.")]),
                    "delta_y": .object(["type": .string("integer"), "description": .string("Vertical delta in pixels.")])
                ]),
                "required": .array([.string("delta_y")])
            ])
        ),
        ToolSpec(
            name: "noca_back",
            description: "Go back in Virtual Computer browser history.",
            parameters: .object([
                "type": .string("object"),
                "properties": .object([:]),
                "required": .array([])
            ])
        ),
        ToolSpec(
            name: "noca_forward",
            description: "Go forward in Virtual Computer browser history.",
            parameters: .object([
                "type": .string("object"),
                "properties": .object([:]),
                "required": .array([])
            ])
        ),
        ToolSpec(
            name: "noca_wait",
            description: "Wait for dynamic content in Virtual Computer (0–30000 ms).",
            parameters: .object([
                "type": .string("object"),
                "properties": .object([
                    "milliseconds": .object(["type": .string("integer"), "description": .string("Wait ms (default: 500).")])
                ]),
                "required": .array([])
            ])
        ),
        ToolSpec(
            name: "noca_snapshot",
            description: "Capture offscreen PNG snapshot of Virtual Computer browser.",
            parameters: .object([
                "type": .string("object"),
                "properties": .object([
                    "path": .object(["type": .string("string"), "description": .string("Optional path inside ~/.morph/node.")])
                ]),
                "required": .array([])
            ])
        ),
        ToolSpec(
            name: "noca_terminal",
            description: "Run a shell command in Virtual Computer workspace (~/.morph/node/workspace).",
            parameters: .object([
                "type": .string("object"),
                "properties": .object([
                    "command": .object(["type": .string("string"), "description": .string("Shell command.")]),
                    "timeout": .object(["type": .string("integer"), "description": .string("Timeout seconds (default: 30, max: 60).")])
                ]),
                "required": .array([.string("command")])
            ])
        ),
        ToolSpec(
            name: "noca_file_read",
            description: "Read a text file in ~/.morph/node/.",
            parameters: .object([
                "type": .string("object"),
                "properties": .object([
                    "path": .object(["type": .string("string"), "description": .string("File path in ~/.morph/node/.")])
                ]),
                "required": .array([.string("path")])
            ])
        ),
        ToolSpec(
            name: "noca_file_write",
            description: "Write UTF-8 text to a file in ~/.morph/node/.",
            parameters: .object([
                "type": .string("object"),
                "properties": .object([
                    "path": .object(["type": .string("string"), "description": .string("File path in ~/.morph/node/.")]),
                    "content": .object(["type": .string("string"), "description": .string("UTF-8 content.")])
                ]),
                "required": .array([.string("path"), .string("content")])
            ])
        ),
        ToolSpec(
            name: "noca_file_list",
            description: "List files in ~/.morph/node/.",
            parameters: .object([
                "type": .string("object"),
                "properties": .object([
                    "path": .object(["type": .string("string"), "description": .string("Optional directory in ~/.morph/node/.")])
                ]),
                "required": .array([])
            ])
        ),
        ToolSpec(
            name: "noca_file_edit",
            description: "Surgically replace a unique target string in a text file inside ~/.morph/node/.",
            parameters: .object([
                "type": .string("object"),
                "properties": .object([
                    "path": .object(["type": .string("string"), "description": .string("File path in ~/.morph/node/.")]),
                    "target": .object(["type": .string("string"), "description": .string("Exact unique text to replace.")]),
                    "replacement": .object(["type": .string("string"), "description": .string("Replacement text.")])
                ]),
                "required": .array([.string("path"), .string("target"), .string("replacement")])
            ])
        ),
        ToolSpec(
            name: "noca_file_search",
            description: "Search filenames and UTF-8 file contents inside ~/.morph/node/.",
            parameters: .object([
                "type": .string("object"),
                "properties": .object([
                    "query": .object(["type": .string("string"), "description": .string("Case-insensitive search text.")]),
                    "path": .object(["type": .string("string"), "description": .string("Optional directory or file in ~/.morph/node/.")])
                ]),
                "required": .array([.string("query")])
            ])
        ),
        ToolSpec(
            name: "noca_browser_extract",
            description: "Extract structured content (links, tables, headings, or compact text) from Morph's Virtual Computer browser.",
            parameters: .object([
                "type": .string("object"),
                "properties": .object([
                    "mode": .object([
                        "type": .string("string"),
                        "enum": .array([.string("links"), .string("tables"), .string("headings"), .string("text")]),
                        "description": .string("Extraction mode (default: text).")
                    ]),
                    "selector": .object(["type": .string("string"), "description": .string("Optional CSS selector to scope extraction.")])
                ]),
                "required": .array(["mode"].map { .string($0) })
            ])
        ),
        ToolSpec(
            name: "web_search",
            description: "Search the web using DuckDuckGo and return top results with titles, URLs, and snippets.",
            parameters: .object([
                "type": .string("object"),
                "properties": .object([
                    "query": .object(["type": .string("string"), "description": .string("Search query string.")]),
                    "max_results": .object(["type": .string("integer"), "description": .string("Maximum number of results to return (1-10, default: 5).")])
                ]),
                "required": .array([.string("query")])
            ])
        ),
        ToolSpec(
            name: "run_python",
            description: "Execute Python 3 code in the isolated Virtual Computer workspace (~/.morph/node/workspace) and return stdout, stderr, and any newly created output/plot files.",
            parameters: .object([
                "type": .string("object"),
                "properties": .object([
                    "code": .object(["type": .string("string"), "description": .string("Python 3 source code to execute.")]),
                    "timeout": .object(["type": .string("number"), "description": .string("Timeout in seconds (1-60, default: 30).")])
                ]),
                "required": .array([.string("code")])
            ])
        ),
        ToolSpec(
            name: "noca_http_fetch",
            description: "Perform a sandboxed HTTP request (GET, POST, PUT, PATCH, DELETE) without host credentials, optionally extracting readable text from HTML.",
            parameters: .object([
                "type": .string("object"),
                "properties": .object([
                    "url": .object(["type": .string("string"), "description": .string("HTTP or HTTPS URL to fetch.")]),
                    "method": .object([
                        "type": .string("string"),
                        "enum": .array([.string("GET"), .string("POST"), .string("PUT"), .string("PATCH"), .string("DELETE")]),
                        "description": .string("HTTP method (default: GET).")
                    ]),
                    "headers": .object([
                        "type": .string("object"),
                        "additionalProperties": .object(["type": .string("string")]),
                        "description": .string("Optional HTTP request headers as key-value string pairs.")
                    ]),
                    "body": .object(["type": .string("string"), "description": .string("Optional request body string.")]),
                    "extract_text": .object(["type": .string("boolean"), "description": .string("When true (default), extracts readable plain text from HTML responses.")]),
                    "maxBytes": .object(["type": .string("integer"), "description": .string("Maximum response bytes to return (default: 32768).")])
                ]),
                "required": .array([.string("url")])
            ])
        ),
        ToolSpec(
            name: "noca_scratchpad",
            description: "Read, write, or list persistent key-value working memory in ~/.morph/node/workspace/.morph_scratchpad.json.",
            parameters: .object([
                "type": .string("object"),
                "properties": .object([
                    "action": .object([
                        "type": .string("string"),
                        "enum": .array([.string("write"), .string("read"), .string("list")]),
                        "description": .string("Scratchpad operation.")
                    ]),
                    "key": .object(["type": .string("string"), "description": .string("Key name for read or write.")]),
                    "value": .object(["type": .string("string"), "description": .string("String value for write.")])
                ]),
                "required": .array([.string("action")])
            ])
        ),
        ToolSpec(
            name: "noca_clipboard_read",
            description: "Read Virtual Computer clipboard (~/.morph/node/clipboard.txt).",
            parameters: .object([
                "type": .string("object"),
                "properties": .object([:]),
                "required": .array([])
            ])
        ),
        ToolSpec(
            name: "noca_clipboard_write",
            description: "Write text to Virtual Computer clipboard (~/.morph/node/clipboard.txt).",
            parameters: .object([
                "type": .string("object"),
                "properties": .object([
                    "text": .object(["type": .string("string"), "description": .string("Clipboard text.")])
                ]),
                "required": .array([.string("text")])
            ])
        ),
        ToolSpec(
            name: "noca_drag",
            description: "NOCA grounded desktop drag from (x, y) to (to_x, to_y). Desktop only; requires user-desktop approval.",
            parameters: .object([
                "type": .string("object"),
                "properties": .object([
                    "x": .object(["type": .string("number"), "description": .string("Starting X coordinate.")]),
                    "y": .object(["type": .string("number"), "description": .string("Starting Y coordinate.")]),
                    "to_x": .object(["type": .string("number"), "description": .string("Destination X coordinate.")]),
                    "to_y": .object(["type": .string("number"), "description": .string("Destination Y coordinate.")])
                ]),
                "required": .array([.string("x"), .string("y"), .string("to_x"), .string("to_y")])
            ])
        )
    ]

    /// Primary NVIDIA NOCA Virtual Computer toolset (21 tools across virtual browser,
    /// virtual terminal, virtual files, HTTP fetch, scratchpad, and virtual clipboard).
    public static let nocaVirtualComputerToolNames: Set<String> = [
        "noca_open", "noca_observe", "noca_click", "noca_type", "noca_key",
        "noca_scroll", "noca_back", "noca_forward", "noca_wait", "noca_snapshot",
        "noca_terminal", "noca_file_read", "noca_file_write", "noca_file_list",
        "noca_file_edit", "noca_file_search", "noca_browser_extract",
        "noca_http_fetch", "noca_scratchpad",
        "noca_clipboard_read", "noca_clipboard_write"
    ]

    /// All NOCA tool names (Virtual Computer tools + desktop-gated `noca_drag`).
    public static let nocaToolNames: Set<String> = nocaVirtualComputerToolNames.union(["noca_drag"])

    /// Legacy sandbox browser wrapper tools superseded by `noca_*` when NOCA is active.
    public static let legacySandboxBrowserToolNames: Set<String> = [
        "browser_open", "browser_read", "browser_click", "browser_type",
        "browser_scroll", "browser_back", "browser_press_key", "browser_wait",
        "browser_snapshot"
    ]

    /// Tools that act on (or mutate) the user's real screen, real
    /// mouse/keyboard, real clipboard, real Mail.app, or real browser tabs.
    /// Gated behind `allowUserDesktop` so the default mode is Virtual Computer only
    /// (plus passive read-only screen reading and guarded `run_shell`).
    public static let userDesktopToolNames: Set<String> = [
        // Reads the user's already-open main-browser tab.
        "read_browser_page",
        // Host Mail.app / host clipboard / desktop drag.
        "compose_email",
        "clipboard_read",
        "clipboard_write",
        "noca_drag",
        // Raw host mouse/keyboard/app/main-browser control.
        "mouse_move",
        "mouse_click",
        "mouse_drag",
        "scroll",
        "type_text",
        "press_key",
        "open_app",
        "inspect_ui_elements",
        "open_url",
        "main_browser_click",
        "main_browser_type"
    ]

    /// Strips `"desktop"` targets and desktop-only parameters/descriptions from `noca_*`
    /// schemas when `includeUserDesktop == false`.
    private static func stripDesktopFromNOCASpec(_ spec: ToolSpec) -> ToolSpec {
        guard nocaToolNames.contains(spec.name) else { return spec }
        switch spec.name {
        case "noca_observe":
            return ToolSpec(
                name: spec.name,
                description: "Observe Morph's Virtual Computer browser page and return [observation_id: obs-N], URL, title, scroll metrics, visible text, and viewport-prioritized interactive elements. Set include_screenshot=true to also attach a vision screenshot.",
                parameters: .object([
                    "type": .string("object"),
                    "properties": .object([
                        "target": .object([
                            "type": .string("string"),
                            "enum": .array([.string("virtual_browser")]),
                            "description": .string("Virtual Computer surface to observe (default: virtual_browser).")
                        ]),
                        "include_screenshot": .object([
                            "type": .string("boolean"),
                            "description": .string("Optional. Set true to attach a downscaled vision screenshot of the Virtual Computer browser (default: false).")
                        ])
                    ]),
                    "required": .array([])
                ])
            )
        case "noca_click":
            return ToolSpec(
                name: spec.name,
                description: "Click an element in Morph's Virtual Computer browser by CSS selector, [idx], or visible text, bound to an optional observation_id.",
                parameters: .object([
                    "type": .string("object"),
                    "properties": .object([
                        "selector": .object(["type": .string("string"), "description": .string("CSS selector, [idx] from noca_observe, or visible element text.")]),
                        "observation_id": .object(["type": .string("string"), "description": .string("Optional observation ID (e.g. obs-1) from the latest noca_observe or noca_open.")])
                    ]),
                    "required": .array([.string("selector")])
                ])
            )
        case "noca_type":
            return ToolSpec(
                name: spec.name,
                description: "Type text into an input or editable element in Morph's Virtual Computer browser and optionally submit, bound to an optional observation_id.",
                parameters: .object([
                    "type": .string("object"),
                    "properties": .object([
                        "selector": .object(["type": .string("string"), "description": .string("CSS selector, [idx], placeholder, or label of the input field.")]),
                        "text": .object(["type": .string("string"), "description": .string("Text to enter into the field.")]),
                        "submit": .object(["type": .string("boolean"), "description": .string("Whether to submit/press Enter after typing (default: false).")]),
                        "observation_id": .object(["type": .string("string"), "description": .string("Optional observation ID (e.g. obs-1) from the latest noca_observe or noca_open.")])
                    ]),
                    "required": .array([.string("selector"), .string("text")])
                ])
            )
        case "noca_key":
            return ToolSpec(
                name: spec.name,
                description: "Press a keyboard key (e.g. Enter, Tab, Escape, ArrowDown) inside Morph's Virtual Computer browser.",
                parameters: .object([
                    "type": .string("object"),
                    "properties": .object([
                        "key": .object(["type": .string("string"), "description": .string("Key name, e.g. Enter, Tab, Escape, ArrowDown.")])
                    ]),
                    "required": .array([.string("key")])
                ])
            )
        case "noca_scroll":
            return ToolSpec(
                name: spec.name,
                description: "Scroll Morph's Virtual Computer browser by pixel deltas (positive delta_y scrolls down, negative scrolls up).",
                parameters: .object([
                    "type": .string("object"),
                    "properties": .object([
                        "delta_x": .object(["type": .string("integer"), "description": .string("Optional horizontal scroll delta in pixels.")]),
                        "delta_y": .object(["type": .string("integer"), "description": .string("Vertical scroll delta in pixels.")])
                    ]),
                    "required": .array([.string("delta_y")])
                ])
            )
        default:
            return spec
        }
    }

    private static func filteredSpecs(includeUserDesktop: Bool, includeNOCA: Bool = true) -> [ToolSpec] {
        var result = includeUserDesktop
            ? specs
            : specs.filter { !userDesktopToolNames.contains($0.name) }
        if !includeNOCA {
            result = result.filter { !nocaToolNames.contains($0.name) }
        } else if !includeUserDesktop {
            // Default NOCA Virtual Computer toolset excludes duplicate legacy browser_*
            // wrapper tools so the model uses NOCA as its main toolset, while keeping
            // guarded `run_shell` (enforced by VirtualTerminalPolicy) for local file/CLI access.
            result = result.filter {
                !legacySandboxBrowserToolNames.contains($0.name)
            }
        }
        if !includeUserDesktop {
            result = result.map { stripDesktopFromNOCASpec($0) }
        }
        return result
    }

    /// Typed tool definitions for `LocalModelBackend` / `OllamaClient`.
    /// Defaults to Morph's isolated NOCA Virtual Computer toolset + passive screen reading + guarded `run_shell` (`includeUserDesktop: false, includeNOCA: true`).
    public static func ollamaTools(includeUserDesktop: Bool = false, includeNOCA: Bool = true) -> [OllamaTool] {
        filteredSpecs(includeUserDesktop: includeUserDesktop, includeNOCA: includeNOCA).map { spec in
            OllamaTool(
                type: "function",
                function: OllamaToolFunction(
                    name: spec.name,
                    description: spec.description,
                    parameters: spec.parameters
                )
            )
        }
    }

    /// Untyped dictionary representation of tool definitions.
    /// Defaults to Morph's isolated NOCA Virtual Computer toolset + passive screen reading + guarded `run_shell` (`includeUserDesktop: false, includeNOCA: true`).
    public static func ollamaToolDefinitions(includeUserDesktop: Bool = false, includeNOCA: Bool = true) -> [[String: Any]] {
        filteredSpecs(includeUserDesktop: includeUserDesktop, includeNOCA: includeNOCA).map { spec in
            [
                "type": "function",
                "function": [
                    "name": spec.name,
                    "description": spec.description,
                    "parameters": spec.parameters.anyValue
                ] as [String: Any]
            ]
        }
    }

    /// Clean, user-facing action verb for a tool name (never exposes internal
    /// prefixes like `noca_`, `browser_`, or `brain_`).
    public static func humanReadableLabel(for toolName: String) -> String {
        switch toolName {
        case "noca_open", "browser_open", "open_url":
            return "Opening page"
        case "noca_observe", "browser_read", "read_browser_page", "get_screen_context":
            return "Reading screen"
        case "noca_click", "browser_click", "main_browser_click", "mouse_click":
            return "Clicking element"
        case "noca_type", "browser_type", "main_browser_type", "type_text":
            return "Typing text"
        case "noca_key", "browser_press_key", "press_key":
            return "Pressing key"
        case "noca_scroll", "browser_scroll", "scroll":
            return "Scrolling page"
        case "noca_back", "browser_back":
            return "Going back"
        case "noca_forward":
            return "Going forward"
        case "noca_wait", "browser_wait":
            return "Waiting for page"
        case "noca_snapshot", "browser_snapshot", "read_screen_vision":
            return "Capturing screen"
        case "noca_terminal", "run_shell":
            return "Running command"
        case "noca_file_read":
            return "Reading file"
        case "noca_file_write":
            return "Writing file"
        case "noca_file_edit":
            return "Editing file"
        case "noca_file_list":
            return "Listing files"
        case "noca_file_search":
            return "Searching files"
        case "noca_browser_extract":
            return "Extracting page data"
        case "noca_http_fetch":
            return "Fetching URL"
        case "web_search":
            return "Searching the web"
        case "run_python":
            return "Running Python"
        case "noca_scratchpad":
            return "Updating scratchpad"
        case "update_plan":
            return "Updating plan"
        case "noca_clipboard_read", "clipboard_read":
            return "Reading clipboard"
        case "noca_clipboard_write", "clipboard_write":
            return "Copying to clipboard"
        case "noca_drag", "mouse_drag":
            return "Dragging item"
        case "mouse_move":
            return "Moving cursor"
        case "open_app":
            return "Opening app"
        case "compose_email":
            return "Drafting email"
        case "inspect_ui_elements":
            return "Inspecting elements"
        case "brain_remember", "second_brain_remember":
            return "Saving note"
        case "brain_recall", "second_brain_recall":
            return "Recalling note"
        case "brain_list", "second_brain_list":
            return "Listing notes"
        case "brain_forget", "second_brain_forget":
            return "Removing note"
        case "delegate_subtask":
            return "Running subtask"
        case "dispatch_subtasks":
            return "Running parallel subtasks"
        default:
            return "Working"
        }
    }

    // MARK: - Safety / Irreversibility Gate

    /// Returns a human-readable reason if executing `toolName` with `arguments` would be
    /// destructive or irreversible, or `nil` if safe to execute directly.
    public static func isIrreversible(toolName: String, arguments: [String: Any]) -> String? {
        let jsonArgs = arguments.mapValues { JSONValue.fromAny($0) }
        return isIrreversible(toolName: toolName, arguments: jsonArgs)
    }

    /// Sendable `JSONValue` overload for `isIrreversible(toolName:arguments:)`.
    public static func isIrreversible(toolName: String, arguments: [String: JSONValue]) -> String? {
        switch toolName {
        case "compose_email":
            if boolArg(arguments, keys: ["send"]) == true {
                let recipient = stringArg(arguments, keys: ["to"]) ?? "recipient"
                return "Sending an email to \(recipient) is irreversible."
            }
            return nil

        case "run_shell", "noca_terminal":
            guard let command = stringArg(arguments, keys: ["command"]) else {
                return nil
            }
            return destructiveShellReason(for: command)

        default:
            return nil
        }
    }

    private static func destructiveShellReason(for command: String) -> String? {
        let lower = command.lowercased()

        let patternChecks: [(pattern: String, reason: String)] = [
            (#"\brm\b[^\n;&|]*(\s-[a-z]*r[a-z]*f[a-z]*|\s-[a-z]*f[a-z]*r[a-z]*)"#, "Recursive forced file deletion (`rm -rf`)"),
            (#"\brm\b[^\n;&|]*(\s-[a-z]*r[a-z]*\b|\s--recursive\b)[^\n;&|]*(\s-[a-z]*f[a-z]*\b|\s--force\b)"#, "Recursive forced file deletion (`rm -r -f`)"),
            (#"\brm\b[^\n;&|]*(\s-[a-z]*f[a-z]*\b|\s--force\b)[^\n;&|]*(\s-[a-z]*r[a-z]*\b|\s--recursive\b)"#, "Recursive forced file deletion (`rm -f -r`)"),
            (#"\brm\b[^\n;&|]*(\s-[a-z]*r[a-z]*\b|\s--recursive\b)\s+(/(\*|\s|$)|~)"#, "Recursive deletion of root or home directory"),
            (#"\bsudo\b"#, "Privileged execution (`sudo`)"),
            (#"\b(mkfs|newfs|fdisk)\b"#, "Filesystem formatting or partition modification"),
            (#"\bdiskutil\s+(erase|partition|apfs\s+delete)"#, "Disk erasure or partition modification (`diskutil`)"),
            (#"\bdd\s+if="#, "Raw block device write (`dd`)"),
            (#"\b(shutdown|reboot|halt|poweroff)\b"#, "System power/reboot command"),
            (#"\b(killall|pkill\s+-9|kill\s+-9)\b"#, "Force-terminating running processes"),
            (#"\bchmod\s+-r\s+777\b"#, "Recursive world-writable permissions change (`chmod -R 777`)"),
            (#"\bchown\s+-r\b"#, "Recursive ownership change (`chown -R`)"),
            (#"\bgit\s+push\b[^\n;&|]*(\s--force\b|\s-f\b)"#, "Force-pushing git history"),
            (#"\bgit\s+reset\s+--hard\b"#, "Hard-resetting git working tree"),
            (#"\b(curl|wget)\b[^|]*\|\s*(sh|zsh|bash)\b"#, "Piping remote script directly into shell")
        ]

        for check in patternChecks {
            if lower.range(of: check.pattern, options: .regularExpression) != nil {
                return "\(check.reason) requires user approval."
            }
        }

        if lower.range(of: #">\s*/dev/(disk|sd)"#, options: .regularExpression) != nil {
            return "Direct write to raw disk device requires user approval."
        }

        return nil
    }

    // MARK: - Execution Dispatch

    /// Executes a tool by name with untyped dictionary arguments.
    public static func execute(
        toolName: String,
        arguments: [String: Any],
        brainStore: SecondBrainStore = .shared,
        allowUserDesktop: Bool = false
    ) async -> AgentToolResult {
        let jsonArgs = arguments.mapValues { JSONValue.fromAny($0) }
        return await execute(
            toolName: toolName,
            arguments: jsonArgs,
            brainStore: brainStore,
            allowUserDesktop: allowUserDesktop
        )
    }

    /// Executes a tool by name with `Sendable` `JSONValue` arguments.
    public static func execute(
        toolName: String,
        arguments: [String: JSONValue],
        brainStore: SecondBrainStore = .shared,
        allowUserDesktop: Bool = false,
        nodeHome: URL? = nil
    ) async -> AgentToolResult {
        if !allowUserDesktop && userDesktopToolNames.contains(toolName) {
            return AgentToolResult(
                success: false,
                output: "Tool '\(toolName)' is disabled in Morph's isolated Virtual Computer mode. Use Virtual Computer tools (`noca_open`, `noca_observe`, `noca_click`, `noca_type`, `noca_terminal`, `noca_file_read`, `noca_file_write`, `noca_file_list`, `noca_clipboard_read`, `noca_clipboard_write`) inside `~/.morph/node` instead."
            )
        }

        switch toolName {
        case "mouse_move":
            guard let x = doubleArg(arguments, keys: ["x"]),
                  let y = doubleArg(arguments, keys: ["y"]) else {
                return AgentToolResult(success: false, output: "Missing required numeric parameters 'x' and 'y' for mouse_move.")
            }
            return OSAutomationTools.moveMouse(x: x, y: y)

        case "mouse_click":
            guard let x = doubleArg(arguments, keys: ["x"]),
                  let y = doubleArg(arguments, keys: ["y"]) else {
                return AgentToolResult(success: false, output: "Missing required numeric parameters 'x' and 'y' for mouse_click.")
            }
            let button = stringArg(arguments, keys: ["button"]) ?? "left"
            let clickCount = intArg(arguments, keys: ["click_count", "clickCount"]) ?? 1
            return OSAutomationTools.clickMouse(x: x, y: y, button: button, clickCount: clickCount)

        case "mouse_drag":
            guard let fromX = doubleArg(arguments, keys: ["from_x", "fromX"]),
                  let fromY = doubleArg(arguments, keys: ["from_y", "fromY"]),
                  let toX = doubleArg(arguments, keys: ["to_x", "toX"]),
                  let toY = doubleArg(arguments, keys: ["to_y", "toY"]) else {
                return AgentToolResult(success: false, output: "Missing required coordinates (from_x, from_y, to_x, to_y) for mouse_drag.")
            }
            return OSAutomationTools.dragMouse(fromX: fromX, fromY: fromY, toX: toX, toY: toY)

        case "scroll":
            guard let deltaY = intArg(arguments, keys: ["delta_y", "deltaY"]) else {
                return AgentToolResult(success: false, output: "Missing required integer parameter 'delta_y' for scroll.")
            }
            let deltaX = intArg(arguments, keys: ["delta_x", "deltaX"]) ?? 0
            let x = doubleArg(arguments, keys: ["x"])
            let y = doubleArg(arguments, keys: ["y"])
            return OSAutomationTools.scroll(deltaX: Int32(clamping: deltaX), deltaY: Int32(clamping: deltaY), x: x, y: y)

        case "type_text":
            guard let text = stringArg(arguments, keys: ["text"]) else {
                return AgentToolResult(success: false, output: "Missing required string parameter 'text' for type_text.")
            }
            return OSAutomationTools.typeText(text)

        case "press_key":
            guard let key = stringArg(arguments, keys: ["key"]) else {
                return AgentToolResult(success: false, output: "Missing required string parameter 'key' for press_key.")
            }
            let modifiers = stringArrayArg(arguments, keys: ["modifiers"]) ?? []
            return OSAutomationTools.pressKey(key: key, modifiers: modifiers)

        case "open_app":
            guard let name = stringArg(arguments, keys: ["name"]) else {
                return AgentToolResult(success: false, output: "Missing required string parameter 'name' for open_app.")
            }
            return OSAutomationTools.openApp(name: name)

        case "open_url":
            guard let url = stringArg(arguments, keys: ["url", "urlString"]) else {
                return AgentToolResult(success: false, output: "Missing required string parameter 'url' for open_url.")
            }
            return OSAutomationTools.openURL(url)

        case "compose_email":
            guard let to = stringArg(arguments, keys: ["to"]),
                  let subject = stringArg(arguments, keys: ["subject"]),
                  let body = stringArg(arguments, keys: ["body"]) else {
                return AgentToolResult(success: false, output: "Missing required parameters ('to', 'subject', 'body') for compose_email.")
            }
            let send = boolArg(arguments, keys: ["send"]) ?? false
            return OSAutomationTools.composeEmail(to: to, subject: subject, body: body, send: send)

        case "run_shell":
            guard let command = stringArg(arguments, keys: ["command"]) else {
                return AgentToolResult(success: false, output: "Missing required string parameter 'command' for run_shell.")
            }
            let timeout = doubleArg(arguments, keys: ["timeout"]) ?? 15.0
            let desktopAllowed = allowUserDesktop
            return await Task.detached(priority: .userInitiated) {
                OSAutomationTools.runShell(command, timeout: timeout, allowUserDesktop: desktopAllowed, nodeHome: nodeHome)
            }.value

        case "clipboard_read":
            return OSAutomationTools.readClipboard()

        case "clipboard_write":
            guard let text = stringArg(arguments, keys: ["text"]) else {
                return AgentToolResult(success: false, output: "Missing required string parameter 'text' for clipboard_write.")
            }
            return OSAutomationTools.writeClipboard(text)

        case "get_screen_context":
            return await OSAutomationTools.getScreenContext()

        case "inspect_ui_elements":
            let appName = stringArg(arguments, keys: ["app_name", "appName"])
            return await OSAutomationTools.inspectUIElements(appName: appName)

        case "read_browser_page":
            let appName = stringArg(arguments, keys: ["app_name", "appName"])
            return await OSAutomationTools.readBrowserPage(appName: appName)

        case "main_browser_click":
            guard let target = stringArg(arguments, keys: ["target", "selector", "text"]) else {
                return AgentToolResult(success: false, output: "Missing required string parameter 'target' for main_browser_click.")
            }
            let appName = stringArg(arguments, keys: ["app_name", "appName"])
            return await OSAutomationTools.mainBrowserClick(target: target, appName: appName)

        case "main_browser_type":
            guard let selector = stringArg(arguments, keys: ["selector", "target"]),
                  let text = stringArg(arguments, keys: ["text"]) else {
                return AgentToolResult(success: false, output: "Missing required string parameters 'selector' and 'text' for main_browser_type.")
            }
            let submit = boolArg(arguments, keys: ["submit"]) ?? false
            let appName = stringArg(arguments, keys: ["app_name", "appName"])
            return await OSAutomationTools.mainBrowserType(selector: selector, text: text, submit: submit, appName: appName)

        case "read_screen_vision":
            let question = stringArg(arguments, keys: ["question", "prompt"])
                ?? "Describe what is currently visible on the screen, including any text, profile details, and interactive UI elements."
            let includeVisionFlag = boolArg(arguments, keys: ["include_vision", "includeVision"]) ?? false
            let mode = stringArg(arguments, keys: ["mode"])?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let includeVision = includeVisionFlag || mode == "vision"
            return await OSAutomationTools.readScreenVision(question: question, includeVision: includeVision)

        case "browser_open":
            guard let url = stringArg(arguments, keys: ["url", "urlString"]) else {
                return AgentToolResult(success: false, output: "Missing required string parameter 'url' for browser_open.")
            }
            let (ok, summary) = await MorphSandboxBrowser.shared.open(urlString: url)
            return AgentToolResult(success: ok, output: summary)

        case "browser_read":
            let (ok, summary) = await MorphSandboxBrowser.shared.readPage()
            return AgentToolResult(success: ok, output: summary)

        case "browser_click":
            guard let target = stringArg(arguments, keys: ["target", "selector", "text"]) else {
                return AgentToolResult(success: false, output: "Missing required string parameter 'target' for browser_click.")
            }
            let observationID = stringArg(arguments, keys: ["observation_id", "observationId"])
            let (ok, summary) = await MorphSandboxBrowser.shared.click(target: target, observationID: observationID)
            return AgentToolResult(success: ok, output: summary)

        case "browser_type":
            guard let selector = stringArg(arguments, keys: ["selector", "target"]),
                  let text = stringArg(arguments, keys: ["text"]) else {
                return AgentToolResult(success: false, output: "Missing required parameters ('selector', 'text') for browser_type.")
            }
            let submit = boolArg(arguments, keys: ["submit"]) ?? false
            let observationID = stringArg(arguments, keys: ["observation_id", "observationId"])
            let (ok, summary) = await MorphSandboxBrowser.shared.typeText(selector: selector, text: text, submit: submit, observationID: observationID)
            return AgentToolResult(success: ok, output: summary)

        case "browser_scroll":
            guard let deltaY = intArg(arguments, keys: ["delta_y", "deltaY"]) else {
                return AgentToolResult(success: false, output: "Missing required integer parameter 'delta_y' for browser_scroll.")
            }
            let observationID = stringArg(arguments, keys: ["observation_id", "observationId"])
            let (ok, summary) = await MorphSandboxBrowser.shared.scroll(deltaY: deltaY, observationID: observationID)
            return AgentToolResult(success: ok, output: summary)

        case "browser_back":
            let (ok, summary) = await MorphSandboxBrowser.shared.goBack()
            return AgentToolResult(success: ok, output: summary)

        case "browser_press_key":
            guard let key = stringArg(arguments, keys: ["key", "name"]) else {
                return AgentToolResult(success: false, output: "Missing required parameter 'key' for browser_press_key.")
            }
            let observationID = stringArg(arguments, keys: ["observation_id", "observationId"])
            let (ok, summary) = await MorphSandboxBrowser.shared.pressKey(key: key, observationID: observationID)
            return AgentToolResult(success: ok, output: summary)

        case "browser_wait":
            let ms = intArg(arguments, keys: ["milliseconds", "ms"]) ?? 500
            let (ok, summary) = await MorphSandboxBrowser.shared.wait(milliseconds: ms)
            return AgentToolResult(success: ok, output: summary)

        case "browser_snapshot":
            let path = stringArg(arguments, keys: ["path"])
            let (ok, _, summary) = await MorphSandboxBrowser.shared.captureSnapshot(toPath: path)
            var images: [String]? = nil
            if ok, let base64 = await MorphSandboxBrowser.shared.captureVisionBase64() {
                images = [base64]
            }
            return AgentToolResult(success: ok, output: summary, images: images)

        case "brain_remember":
            guard let topic = stringArg(arguments, keys: ["topic", "key"]),
                  let content = stringArg(arguments, keys: ["content", "value", "note"]) else {
                return AgentToolResult(success: false, output: "Missing required parameters ('topic', 'content') for brain_remember.")
            }
            let tags = stringArrayArg(arguments, keys: ["tags"]) ?? []
            let rawKind = stringArg(arguments, keys: ["kind"]) ?? "fact"
            let kind = BrainMemoryKind(rawValue: rawKind) ?? .fact
            let source = stringArg(arguments, keys: ["source"]) ?? "agent"
            let append = boolArg(arguments, keys: ["append"]) ?? false
            let entry = brainStore.remember(topic: topic, content: content, tags: tags, source: source, kind: kind, append: append)
            return AgentToolResult(
                success: true,
                output: "Saved memory [\(entry.id.uuidString)] (\(entry.kind.rawValue)) '\(entry.topic)': \(entry.content)"
            )

        case "brain_recall":
            guard let query = stringArg(arguments, keys: ["query", "q"]) else {
                return AgentToolResult(success: false, output: "Missing required string parameter 'query' for brain_recall.")
            }
            let rawKind = stringArg(arguments, keys: ["kind"])
            let kind = rawKind.flatMap { BrainMemoryKind(rawValue: $0) }
            let tags = stringArrayArg(arguments, keys: ["tags"]) ?? []
            let limit = max(1, min(intArg(arguments, keys: ["limit"]) ?? 5, 25))
            let matches = brainStore.recall(query: query, limit: limit, kind: kind, tags: tags)
            if matches.isEmpty {
                return AgentToolResult(success: true, output: "No matching memories found in Second Brain for '\(query)'.")
            }
            let lines = matches.map { match -> String in
                let e = match.entry
                let tagText = e.tags.isEmpty ? "" : " | tags: \(e.tags.joined(separator: ", "))"
                return "- [\(e.id.uuidString)] (\(e.kind.rawValue), score: \(String(format: "%.2f", match.score))) \(e.topic): \(e.content)\(tagText)"
            }
            return AgentToolResult(success: true, output: lines.joined(separator: "\n"))

        case "brain_list":
            let rawKind = stringArg(arguments, keys: ["kind"])
            let kind = rawKind.flatMap { BrainMemoryKind(rawValue: $0) }
            let tags = stringArrayArg(arguments, keys: ["tags"]) ?? []
            let limit = max(1, min(intArg(arguments, keys: ["limit"]) ?? 20, 50))
            let entries = brainStore.list(kind: kind, tags: tags, limit: limit)
            if entries.isEmpty {
                return AgentToolResult(success: true, output: "Second Brain has no stored memories.")
            }
            let lines = entries.map { e -> String in
                let tagText = e.tags.isEmpty ? "" : " | tags: \(e.tags.joined(separator: ", "))"
                return "- [\(e.id.uuidString)] (\(e.kind.rawValue)) \(e.topic): \(e.content)\(tagText)"
            }
            return AgentToolResult(success: true, output: lines.joined(separator: "\n"))

        case "schedule_task":
            guard let title = stringArg(arguments, keys: ["title"]),
                  let goalOrMessage = stringArg(arguments, keys: ["goal_or_message", "goal", "message"]) else {
                return AgentToolResult(success: false, output: "Missing required parameters ('title', 'goal_or_message') for schedule_task.")
            }
            let rawKind = (stringArg(arguments, keys: ["kind"]) ?? "reminder").lowercased()
            let kind: MorphScheduleStore.ScheduledItem.Kind = rawKind == "task" ? .task : .reminder
            let delay = max(5.0, doubleArg(arguments, keys: ["delay_seconds"]) ?? 60.0)
            let interval = doubleArg(arguments, keys: ["interval_seconds"])
            let item = await MorphScheduleStore.shared.schedule(
                title: title,
                kind: kind,
                goalOrMessage: goalOrMessage,
                delaySeconds: delay,
                intervalSeconds: interval
            )
            let repeatDesc = item.intervalSeconds.map { " (repeats every \(Int($0))s)" } ?? ""
            return AgentToolResult(
                success: true,
                output: "Scheduled \(item.kind.rawValue) [\(item.id.uuidString)] '\(item.title)' for \(ISO8601DateFormatter().string(from: item.nextRunAt))\(repeatDesc)."
            )

        case "list_schedules":
            let items = await MorphScheduleStore.shared.listItems()
            if items.isEmpty {
                return AgentToolResult(success: true, output: "No scheduled tasks or reminders.")
            }
            let formatter = ISO8601DateFormatter()
            let lines = items.map { item -> String in
                let state = item.isEnabled ? "active" : "completed"
                return "- [\(item.id.uuidString)] (\(item.kind.rawValue), \(state)) \(item.title) — next: \(formatter.string(from: item.nextRunAt))"
            }
            return AgentToolResult(success: true, output: lines.joined(separator: "\n"))

        case "cancel_schedule":
            guard let idString = stringArg(arguments, keys: ["id", "schedule_id"]),
                  let uuid = UUID(uuidString: idString) else {
                return AgentToolResult(success: false, output: "Invalid or missing UUID 'id' for cancel_schedule.")
            }
            if await MorphScheduleStore.shared.cancel(id: uuid) {
                return AgentToolResult(success: true, output: "Cancelled schedule \(idString).")
            }
            return AgentToolResult(success: false, output: "No schedule found with id '\(idString)'.")

        case "brain_forget":
            guard let idString = stringArg(arguments, keys: ["id", "memory_id"]) else {
                return AgentToolResult(success: false, output: "Missing required string parameter 'id' for brain_forget.")
            }
            if brainStore.forgetMemory(idString: idString) {
                return AgentToolResult(success: true, output: "Forgot memory \(idString).")
            }
            return AgentToolResult(success: false, output: "No memory found with id '\(idString)'.")

        case "delegate_subtask":
            return AgentToolResult(success: false, output: "delegate_subtask requires an active AgentRunner loop.")

        case "dispatch_subtasks":
            return AgentToolResult(success: false, output: "dispatch_subtasks requires an active AgentRunner loop.")

        case "noca_open":
            guard let url = stringArg(arguments, keys: ["url", "urlString"]) else {
                return AgentToolResult(success: false, output: "Missing required string parameter 'url' for noca_open.")
            }
            return await NOCAExecutor.execute(
                NOCAAction(kind: .open, target: .virtualBrowser, url: url),
                allowUserDesktop: allowUserDesktop,
                brainStore: brainStore
            )

        case "noca_observe", "noca_click", "noca_type", "noca_key", "noca_scroll", "noca_drag", "noca_wait":
            let rawTarget = stringArg(arguments, keys: ["target", "surface"])?.lowercased() ?? "virtual_browser"
            let target = NOCATarget(rawValue: rawTarget) ?? .virtualBrowser
            switch toolName {
            case "noca_observe":
                return await NOCAExecutor.execute(
                    NOCAAction(
                        kind: .observe,
                        target: target,
                        includeScreenshot: boolArg(arguments, keys: ["include_screenshot", "includeScreenshot"]) ?? false
                    ),
                    allowUserDesktop: allowUserDesktop,
                    brainStore: brainStore
                )
            case "noca_click":
                return await NOCAExecutor.execute(
                    NOCAAction(
                        kind: .click,
                        target: target,
                        selector: stringArg(arguments, keys: ["selector", "text"]),
                        observationID: stringArg(arguments, keys: ["observation_id", "observationID"]),
                        x: doubleArg(arguments, keys: ["x"]),
                        y: doubleArg(arguments, keys: ["y"])
                    ),
                    allowUserDesktop: allowUserDesktop,
                    brainStore: brainStore
                )
            case "noca_type":
                guard let text = stringArg(arguments, keys: ["text"]) else {
                    return AgentToolResult(success: false, output: "Missing required string parameter 'text' for noca_type.")
                }
                return await NOCAExecutor.execute(
                    NOCAAction(
                        kind: .type,
                        target: target,
                        selector: stringArg(arguments, keys: ["selector"]),
                        text: text,
                        submit: boolArg(arguments, keys: ["submit"]),
                        observationID: stringArg(arguments, keys: ["observation_id", "observationID"])
                    ),
                    allowUserDesktop: allowUserDesktop,
                    brainStore: brainStore
                )
            case "noca_key":
                guard let key = stringArg(arguments, keys: ["key", "name"]) else {
                    return AgentToolResult(success: false, output: "Missing required string parameter 'key' for noca_key.")
                }
                return await NOCAExecutor.execute(
                    NOCAAction(kind: .key, target: target, key: key),
                    allowUserDesktop: allowUserDesktop,
                    brainStore: brainStore
                )
            case "noca_scroll":
                guard let deltaY = intArg(arguments, keys: ["delta_y", "deltaY"]) else {
                    return AgentToolResult(success: false, output: "Missing required integer parameter 'delta_y' for noca_scroll.")
                }
                return await NOCAExecutor.execute(
                    NOCAAction(
                        kind: .scroll,
                        target: target,
                        x: doubleArg(arguments, keys: ["x"]),
                        y: doubleArg(arguments, keys: ["y"]),
                        deltaX: intArg(arguments, keys: ["delta_x", "deltaX"]) ?? 0,
                        deltaY: deltaY
                    ),
                    allowUserDesktop: allowUserDesktop,
                    brainStore: brainStore
                )
            case "noca_drag":
                guard let x = doubleArg(arguments, keys: ["x"]), let y = doubleArg(arguments, keys: ["y"]),
                      let toX = doubleArg(arguments, keys: ["to_x", "toX"]), let toY = doubleArg(arguments, keys: ["to_y", "toY"]) else {
                    return AgentToolResult(success: false, output: "Missing required coordinates (x, y, to_x, to_y) for noca_drag.")
                }
                return await NOCAExecutor.execute(
                    NOCAAction(kind: .drag, target: .desktop, x: x, y: y, toX: toX, toY: toY),
                    allowUserDesktop: allowUserDesktop,
                    brainStore: brainStore
                )
            default: // noca_wait
                return await NOCAExecutor.execute(
                    NOCAAction(
                        kind: .wait,
                        target: target,
                        milliseconds: max(0, min(intArg(arguments, keys: ["milliseconds", "ms"]) ?? 500, 30_000))
                    ),
                    allowUserDesktop: allowUserDesktop,
                    brainStore: brainStore
                )
            }

        case "noca_back":
            return await NOCAExecutor.execute(
                NOCAAction(kind: .back, target: .virtualBrowser),
                allowUserDesktop: allowUserDesktop,
                brainStore: brainStore
            )

        case "noca_forward":
            return await NOCAExecutor.execute(
                NOCAAction(kind: .forward, target: .virtualBrowser),
                allowUserDesktop: allowUserDesktop,
                brainStore: brainStore
            )

        case "noca_snapshot":
            return await NOCAExecutor.execute(
                NOCAAction(kind: .snapshot, target: .virtualBrowser, path: stringArg(arguments, keys: ["path"])),
                allowUserDesktop: allowUserDesktop,
                brainStore: brainStore
            )

        case "noca_terminal":
            guard let command = stringArg(arguments, keys: ["command"]) else {
                return AgentToolResult(success: false, output: "Missing required string parameter 'command' for noca_terminal.")
            }
            let timeout = intArg(arguments, keys: ["timeout"]).map { max(1, min($0, 60)) }
            if let nodeHome {
                let timeoutInterval = TimeInterval(timeout ?? 30)
                return await Task.detached(priority: .userInitiated) {
                    let (ok, output) = MorphVirtualComputer.runVirtualTerminal(
                        command: command,
                        timeout: timeoutInterval,
                        nodeHome: nodeHome
                    )
                    return AgentToolResult(success: ok, output: output)
                }.value
            }
            let action = NOCAAction(kind: .terminal, target: .virtualTerminal, command: command, timeoutSeconds: timeout)
            let desktopAllowed = allowUserDesktop
            return await Task.detached(priority: .userInitiated) {
                await NOCAExecutor.execute(action, allowUserDesktop: desktopAllowed, brainStore: brainStore)
            }.value

        case "noca_file_read":
            guard let path = stringArg(arguments, keys: ["path"]) else {
                return AgentToolResult(success: false, output: "Missing required string parameter 'path' for noca_file_read.")
            }
            if let nodeHome {
                let (ok, output) = MorphVirtualComputer.readVirtualFile(path: path, nodeHome: nodeHome)
                return AgentToolResult(success: ok, output: output)
            }
            return await NOCAExecutor.execute(
                NOCAAction(kind: .fileRead, target: .virtualFiles, path: path),
                allowUserDesktop: allowUserDesktop,
                brainStore: brainStore
            )

        case "noca_file_write":
            guard let path = stringArg(arguments, keys: ["path"]),
                  let content = stringArg(arguments, keys: ["content"]) else {
                return AgentToolResult(success: false, output: "Missing required parameters ('path', 'content') for noca_file_write.")
            }
            if let nodeHome {
                let (ok, output) = MorphVirtualComputer.writeVirtualFile(path: path, content: content, nodeHome: nodeHome)
                return AgentToolResult(success: ok, output: output)
            }
            return await NOCAExecutor.execute(
                NOCAAction(kind: .fileWrite, target: .virtualFiles, path: path, content: content),
                allowUserDesktop: allowUserDesktop,
                brainStore: brainStore
            )

        case "noca_file_list":
            if let nodeHome {
                let (ok, output) = MorphVirtualComputer.listVirtualFiles(path: stringArg(arguments, keys: ["path"]), nodeHome: nodeHome)
                return AgentToolResult(success: ok, output: output)
            }
            return await NOCAExecutor.execute(
                NOCAAction(kind: .fileList, target: .virtualFiles, path: stringArg(arguments, keys: ["path"])),
                allowUserDesktop: allowUserDesktop,
                brainStore: brainStore
            )

        case "noca_file_edit":
            guard let path = stringArg(arguments, keys: ["path"]),
                  let target = stringArg(arguments, keys: ["target"]),
                  let replacement = stringArg(arguments, keys: ["replacement"]) else {
                return AgentToolResult(success: false, output: "Missing required parameters ('path', 'target', 'replacement') for noca_file_edit.")
            }
            return OSAutomationTools.nocaFileEdit(path: path, target: target, replacement: replacement, nodeHome: nodeHome)

        case "noca_file_search":
            guard let query = stringArg(arguments, keys: ["query"]) else {
                return AgentToolResult(success: false, output: "Missing required string parameter 'query' for noca_file_search.")
            }
            return OSAutomationTools.nocaFileSearch(query: query, path: stringArg(arguments, keys: ["path"]), nodeHome: nodeHome)

        case "noca_browser_extract":
            let mode = stringArg(arguments, keys: ["mode"]) ?? "text"
            return await OSAutomationTools.nocaBrowserExtract(mode: mode, selector: stringArg(arguments, keys: ["selector"]))

        case "web_search":
            guard let query = stringArg(arguments, keys: ["query"]) else {
                return AgentToolResult(success: false, output: "Missing required string parameter 'query' for web_search.")
            }
            let maxResults = intArg(arguments, keys: ["max_results", "maxResults"]) ?? 5
            return await OSAutomationTools.webSearch(query: query, maxResults: maxResults)

        case "run_python":
            guard let code = stringArg(arguments, keys: ["code"]) else {
                return AgentToolResult(success: false, output: "Missing required string parameter 'code' for run_python.")
            }
            let timeout = doubleArg(arguments, keys: ["timeout", "timeout_seconds", "timeoutSeconds"]) ?? 30
            return await OSAutomationTools.runPython(
                code: code,
                timeoutSeconds: timeout,
                nodeHome: nodeHome,
                allowUserDesktop: allowUserDesktop
            )

        case "noca_http_fetch":
            guard let url = stringArg(arguments, keys: ["url", "urlString"]) else {
                return AgentToolResult(success: false, output: "Missing required string parameter 'url' for noca_http_fetch.")
            }
            let method = stringArg(arguments, keys: ["method"]) ?? "GET"
            let headers = stringDictionaryArg(arguments, keys: ["headers"])
            let body = stringArg(arguments, keys: ["body"])
            let extractText = boolArg(arguments, keys: ["extract_text", "extractText"]) ?? true
            let maxBytes = intArg(arguments, keys: ["maxBytes", "max_bytes"]) ?? 32_768
            return await OSAutomationTools.nocaHttpFetch(
                urlString: url,
                method: method,
                headers: headers,
                body: body,
                extractText: extractText,
                maxBytes: maxBytes
            )

        case "noca_scratchpad":
            guard let action = stringArg(arguments, keys: ["action"]) else {
                return AgentToolResult(success: false, output: "Missing required string parameter 'action' for noca_scratchpad.")
            }
            return OSAutomationTools.nocaScratchpad(
                action: action,
                key: stringArg(arguments, keys: ["key"]),
                value: stringArg(arguments, keys: ["value"]),
                nodeHome: nodeHome
            )

        case "noca_clipboard_read":
            if let nodeHome {
                let (ok, output) = MorphVirtualComputer.readVirtualClipboard(nodeHome: nodeHome)
                return AgentToolResult(success: ok, output: output)
            }
            return await NOCAExecutor.execute(
                NOCAAction(kind: .clipboardRead, target: .virtualClipboard),
                allowUserDesktop: allowUserDesktop,
                brainStore: brainStore
            )

        case "noca_clipboard_write":
            guard let text = stringArg(arguments, keys: ["text"]) else {
                return AgentToolResult(success: false, output: "Missing required string parameter 'text' for noca_clipboard_write.")
            }
            if let nodeHome {
                let (ok, output) = MorphVirtualComputer.writeVirtualClipboard(text: text, nodeHome: nodeHome)
                return AgentToolResult(success: ok, output: output)
            }
            return await NOCAExecutor.execute(
                NOCAAction(kind: .clipboardWrite, target: .virtualClipboard, text: text),
                allowUserDesktop: allowUserDesktop,
                brainStore: brainStore
            )

        default:
            return AgentToolResult(success: false, output: "Unknown tool '\(toolName)'.")
        }
    }

    // MARK: - Argument Extraction Helpers

    private static func stringArg(_ args: [String: JSONValue], keys: [String]) -> String? {
        for key in keys {
            if let val = args[key]?.stringValue {
                return val
            }
        }
        return nil
    }

    private static func doubleArg(_ args: [String: JSONValue], keys: [String]) -> Double? {
        for key in keys {
            guard let val = args[key] else { continue }
            if let d = val.doubleValue { return d }
            if let s = val.stringValue, let d = Double(s.trimmingCharacters(in: .whitespacesAndNewlines)) {
                return d
            }
        }
        return nil
    }

    private static func intArg(_ args: [String: JSONValue], keys: [String]) -> Int? {
        for key in keys {
            guard let val = args[key] else { continue }
            if let i = val.intValue { return i }
            if let s = val.stringValue, let i = Int(s.trimmingCharacters(in: .whitespacesAndNewlines)) {
                return i
            }
        }
        return nil
    }

    private static func boolArg(_ args: [String: JSONValue], keys: [String]) -> Bool? {
        for key in keys {
            guard let val = args[key] else { continue }
            if let b = val.boolValue { return b }
            if let s = val.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
                if s == "true" || s == "1" || s == "yes" { return true }
                if s == "false" || s == "0" || s == "no" { return false }
            }
        }
        return nil
    }

    private static func stringArrayArg(_ args: [String: JSONValue], keys: [String]) -> [String]? {
        for key in keys {
            guard let val = args[key] else { continue }
            if let arr = val.arrayValue {
                return arr.compactMap { $0.stringValue }
            }
            if let str = val.stringValue {
                return str.split(separator: "+").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
            }
        }
        return nil
    }

    private static func stringDictionaryArg(_ args: [String: JSONValue], keys: [String]) -> [String: String]? {
        for key in keys {
            guard let obj = args[key]?.objectValue else { continue }
            var dict: [String: String] = [:]
            for (k, v) in obj {
                if let s = v.stringValue {
                    dict[k] = s
                }
            }
            return dict
        }
        return nil
    }
}
