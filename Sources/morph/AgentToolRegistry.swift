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
            description: "Run a zsh command locally via /bin/zsh -lc and return exit code, stdout, and stderr.",
            parameters: .object([
                "type": .string("object"),
                "properties": .object([
                    "command": .object(["type": .string("string"), "description": .string("Shell command to execute.")]),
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
            description: "Get the frontmost application name/bundle ID, main screen bounds, mouse coordinates, and Accessibility & Screen Recording trust status.",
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
            description: "Capture a silent screenshot via ScreenCaptureKit and return visible windows, compact screen metadata, and on-device Vision OCR text in <1 second by default (no VLM stall). Only set include_vision=true (or mode='vision') when you specifically need visual description of non-text content such as photos, icons, or layout.",
            parameters: .object([
                "type": .string("object"),
                "properties": .object([
                    "question": .object(["type": .string("string"), "description": .string("Optional question or focus for what to read/describe on screen (used when include_vision is true).")]),
                    "include_vision": .object(["type": .string("boolean"), "description": .string("Optional. Default false (sub-second windows + OCR). Set true only when visual/image understanding beyond OCR is needed (15s timeout cap).")]),
                    "mode": .object(["type": .string("string"), "description": .string("Optional mode: 'fast' (default, <1s windows + OCR) or 'vision' (adds 768px VLM summary with 15s cap).")])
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
            name: "browser_history",
            description: "Read the user's local browser history (visited URLs, page titles, visit counts, and timestamps) from readable local browser profiles (e.g. Polar, Chrome, Arc, Brave, Edge) without touching or switching any windows.",
            parameters: .object([
                "type": .string("object"),
                "properties": .object([
                    "query": .object(["type": .string("string"), "description": .string("Optional case-insensitive filter matching URL or page title.")]),
                    "browser": .object(["type": .string("string"), "description": .string("Optional browser name filter (e.g. 'Polar', 'Google Chrome', 'Arc').")]),
                    "profile": .object(["type": .string("string"), "description": .string("Optional profile name or directory filter (e.g. 'Personal', 'Work', 'Default').")]),
                    "limit": .object(["type": .string("integer"), "description": .string("Maximum number of entries to return (default: 25, max: 100).")])
                ]),
                "required": .array([])
            ])
        ),
        ToolSpec(
            name: "browser_bookmarks",
            description: "Read the user's local browser bookmarks (titles, URLs, folders, and profiles) from readable local browser profiles (e.g. Polar, Chrome, Arc, Brave, Edge) without touching or switching any windows.",
            parameters: .object([
                "type": .string("object"),
                "properties": .object([
                    "query": .object(["type": .string("string"), "description": .string("Optional case-insensitive filter matching bookmark title, URL, or folder.")]),
                    "browser": .object(["type": .string("string"), "description": .string("Optional browser name filter (e.g. 'Polar', 'Google Chrome', 'Arc').")]),
                    "profile": .object(["type": .string("string"), "description": .string("Optional profile name or directory filter (e.g. 'Personal', 'Work', 'Default').")]),
                    "limit": .object(["type": .string("integer"), "description": .string("Maximum number of bookmarks to return (default: 50, max: 200).")])
                ]),
                "required": .array([])
            ])
        ),
        ToolSpec(
            name: "calendar_list",
            description: "List upcoming Apple Calendar and Google Calendar events directly via Morph's Calendar connector (no browser needed).",
            parameters: .object([
                "type": .string("object"),
                "properties": .object([
                    "days_ahead": .object(["type": .string("integer"), "description": .string("Number of days ahead to fetch events for (default: 7).")])
                ]),
                "required": .array([])
            ])
        ),
        ToolSpec(
            name: "calendar_create",
            description: "Create a new Apple Calendar event directly via Morph's Calendar connector.",
            parameters: .object([
                "type": .string("object"),
                "properties": .object([
                    "title": .object(["type": .string("string"), "description": .string("Title/summary of the calendar event.")]),
                    "start_iso": .object(["type": .string("string"), "description": .string("Event start time in ISO 8601 format (e.g. '2026-12-16T10:00:00-08:00').")]),
                    "end_iso": .object(["type": .string("string"), "description": .string("Event end time in ISO 8601 format (e.g. '2026-12-16T11:00:00-08:00').")]),
                    "notes": .object(["type": .string("string"), "description": .string("Optional event notes or description.")])
                ]),
                "required": .array([.string("title"), .string("start_iso"), .string("end_iso")])
            ])
        ),
        ToolSpec(
            name: "reminders_list",
            description: "List Apple Reminders directly via Morph's Reminders connector (no browser needed).",
            parameters: .object([
                "type": .string("object"),
                "properties": .object([
                    "include_completed": .object(["type": .string("boolean"), "description": .string("Whether to include completed reminders (default: false).")])
                ]),
                "required": .array([])
            ])
        ),
        ToolSpec(
            name: "reminders_create",
            description: "Create a new Apple Reminder directly via Morph's Reminders connector.",
            parameters: .object([
                "type": .string("object"),
                "properties": .object([
                    "title": .object(["type": .string("string"), "description": .string("Title of the reminder.")]),
                    "due_iso": .object(["type": .string("string"), "description": .string("Optional due date/time in ISO 8601 format.")]),
                    "notes": .object(["type": .string("string"), "description": .string("Optional reminder notes.")])
                ]),
                "required": .array([.string("title")])
            ])
        ),
        ToolSpec(
            name: "gmail_search",
            description: "Search the user's Gmail messages directly via Google OAuth API (no browser login wall).",
            parameters: .object([
                "type": .string("object"),
                "properties": .object([
                    "query": .object(["type": .string("string"), "description": .string("Gmail search query (e.g. 'from:alice subject:invoice', or empty for recent messages).")]),
                    "limit": .object(["type": .string("integer"), "description": .string("Maximum number of messages to return (default: 10).")])
                ]),
                "required": .array([])
            ])
        ),
        ToolSpec(
            name: "gmail_read",
            description: "Read the full headers and body of a specific Gmail message by ID via Google OAuth API.",
            parameters: .object([
                "type": .string("object"),
                "properties": .object([
                    "id": .object(["type": .string("string"), "description": .string("Gmail message ID returned by gmail_search.")])
                ]),
                "required": .array([.string("id")])
            ])
        ),
        ToolSpec(
            name: "drive_search",
            description: "Search the user's Google Drive files directly via Google OAuth API (no browser login wall).",
            parameters: .object([
                "type": .string("object"),
                "properties": .object([
                    "query": .object(["type": .string("string"), "description": .string("File name or content search query (or empty for recent files).")]),
                    "limit": .object(["type": .string("integer"), "description": .string("Maximum number of files to return (default: 15).")])
                ]),
                "required": .array([])
            ])
        ),
        ToolSpec(
            name: "ext_list_tabs",
            description: "List open tabs in the user's logged-in browser via Morph Browser Extension (zero API keys, no focus stealing).",
            parameters: .object([
                "type": .string("object"),
                "properties": .object([:]),
                "required": .array([])
            ])
        ),
        ToolSpec(
            name: "ext_open_tab",
            description: "Open a URL in a background tab (active: false) in the user's logged-in browser via Morph Browser Extension.",
            parameters: .object([
                "type": .string("object"),
                "properties": .object([
                    "url": .object(["type": .string("string"), "description": .string("Full URL to open in a background tab.")])
                ]),
                "required": .array([.string("url")])
            ])
        ),
        ToolSpec(
            name: "ext_read_tab",
            description: "Read URL, title, visible text, and interactive elements from a tab in the user's logged-in browser via Morph Browser Extension.",
            parameters: .object([
                "type": .string("object"),
                "properties": .object([
                    "tab_id": .object(["type": .string("integer"), "description": .string("Optional tab ID from ext_list_tabs or ext_open_tab (defaults to active tab).")])
                ]),
                "required": .array([])
            ])
        ),
        ToolSpec(
            name: "ext_click",
            description: "Click an element by CSS selector or visible text inside a tab via Morph Browser Extension.",
            parameters: .object([
                "type": .string("object"),
                "properties": .object([
                    "tab_id": .object(["type": .string("integer"), "description": .string("Target tab ID.")]),
                    "target": .object(["type": .string("string"), "description": .string("CSS selector or visible text of the element to click.")])
                ]),
                "required": .array([.string("tab_id"), .string("target")])
            ])
        ),
        ToolSpec(
            name: "ext_type",
            description: "Type text into an input element inside a tab via Morph Browser Extension.",
            parameters: .object([
                "type": .string("object"),
                "properties": .object([
                    "tab_id": .object(["type": .string("integer"), "description": .string("Target tab ID.")]),
                    "selector": .object(["type": .string("string"), "description": .string("CSS selector of the input or editable element.")]),
                    "text": .object(["type": .string("string"), "description": .string("Text to type.")]),
                    "submit": .object(["type": .string("boolean"), "description": .string("Whether to submit/press Enter after typing (default: false).")])
                ]),
                "required": .array([.string("tab_id"), .string("selector"), .string("text")])
            ])
        ),
        ToolSpec(
            name: "ext_close_tab",
            description: "Close a browser tab by ID via Morph Browser Extension.",
            parameters: .object([
                "type": .string("object"),
                "properties": .object([
                    "tab_id": .object(["type": .string("integer"), "description": .string("Tab ID to close.")])
                ]),
                "required": .array([.string("tab_id")])
            ])
        ),
        ToolSpec(
            name: "notes_search",
            description: "Search Apple Notes on this Mac by keyword without stealing focus (zero API keys).",
            parameters: .object([
                "type": .string("object"),
                "properties": .object([
                    "query": .object(["type": .string("string"), "description": .string("Keyword or phrase to search in Apple Notes.")]),
                    "limit": .object(["type": .string("integer"), "description": .string("Maximum number of matching notes to return (default: 10).")])
                ]),
                "required": .array([.string("query")])
            ])
        ),
        ToolSpec(
            name: "notes_create",
            description: "Create a new Apple Note on this Mac without stealing focus (zero API keys).",
            parameters: .object([
                "type": .string("object"),
                "properties": .object([
                    "title": .object(["type": .string("string"), "description": .string("Title of the note.")]),
                    "body": .object(["type": .string("string"), "description": .string("Body text of the note.")])
                ]),
                "required": .array([.string("title"), .string("body")])
            ])
        ),
        ToolSpec(
            name: "contacts_search",
            description: "Search Apple Contacts on this Mac for people, emails, or phone numbers (zero API keys).",
            parameters: .object([
                "type": .string("object"),
                "properties": .object([
                    "query": .object(["type": .string("string"), "description": .string("Name, email, or phone fragment to search in Contacts.")]),
                    "limit": .object(["type": .string("integer"), "description": .string("Maximum number of contacts to return (default: 10).")])
                ]),
                "required": .array([.string("query")])
            ])
        ),
        ToolSpec(
            name: "brain_remember",
            description: "Save a persistent fact, user preference, project note, or insight into Morph's local Second Brain (~/.morph/brain/) so it is remembered across future tasks.",
            parameters: .object([
                "type": .string("object"),
                "properties": .object([
                    "topic": .object(["type": .string("string"), "description": .string("Short key or topic name (e.g. 'preferred_editor', 'repo_path').")]),
                    "content": .object(["type": .string("string"), "description": .string("The fact, preference, or project note to remember.")]),
                    "tags": .object([
                        "type": .string("array"),
                        "items": .object(["type": .string("string")]),
                        "description": .string("Optional tags for categorization and search.")
                    ]),
                    "kind": .object([
                        "type": .string("string"),
                        "enum": .array([.string("fact"), .string("preference"), .string("project_note")]),
                        "description": .string("Category of memory (default: fact).")
                    ]),
                    "source": .object(["type": .string("string"), "description": .string("Optional origin/source of the memory (default: agent).")])
                ]),
                "required": .array([.string("topic"), .string("content")])
            ])
        ),
        ToolSpec(
            name: "brain_recall",
            description: "Search Morph's persistent Second Brain for relevant facts, preferences, project notes, and past task outcomes.",
            parameters: .object([
                "type": .string("object"),
                "properties": .object([
                    "query": .object(["type": .string("string"), "description": .string("Keywords, topic, or tag to search for.")]),
                    "limit": .object(["type": .string("integer"), "description": .string("Maximum number of memories to return (default: 5).")])
                ]),
                "required": .array([.string("query")])
            ])
        ),
        ToolSpec(
            name: "brain_list",
            description: "List recent memories stored in Morph's persistent Second Brain, optionally filtered by kind.",
            parameters: .object([
                "type": .string("object"),
                "properties": .object([
                    "kind": .object([
                        "type": .string("string"),
                        "enum": .array([.string("fact"), .string("preference"), .string("project_note"), .string("episodic")]),
                        "description": .string("Optional memory kind filter.")
                    ]),
                    "limit": .object(["type": .string("integer"), "description": .string("Maximum number of memories to list (default: 20).")])
                ]),
                "required": .array([])
            ])
        ),
        ToolSpec(
            name: "brain_forget",
            description: "Delete a specific memory from Morph's Second Brain by its UUID.",
            parameters: .object([
                "type": .string("object"),
                "properties": .object([
                    "id": .object(["type": .string("string"), "description": .string("UUID of the memory to delete (from brain_recall or brain_list).")])
                ]),
                "required": .array([.string("id")])
            ])
        ),
        ToolSpec(
            name: "find_files",
            description: "Search local files and folders on this Mac by name, path, or extension using Morph Smart Finder.",
            parameters: .object([
                "type": .string("object"),
                "properties": .object([
                    "query": .object(["type": .string("string"), "description": .string("Filename, keyword, extension, or path fragment to search for.")]),
                    "limit": .object(["type": .string("integer"), "description": .string("Maximum number of matching files to return (default: 10).")])
                ]),
                "required": .array([.string("query")])
            ])
        ),
        ToolSpec(
            name: "delegate_subtask",
            description: "Delegate an independent multi-step subtask to a fresh isolated sub-agent and return its concise verified summary.",
            parameters: .object([
                "type": .string("object"),
                "properties": .object([
                    "goal": .object(["type": .string("string"), "description": .string("Self-contained goal for the sub-agent to execute and verify.")])
                ]),
                "required": .array([.string("goal")])
            ])
        ),
        ToolSpec(
            name: "noca_open",
            description: "Open a URL inside Morph's isolated Virtual Computer browser and return [observation_id: obs-N], page title, final URL, and visible text.",
            parameters: .object([
                "type": .string("object"),
                "properties": .object([
                    "url": .object(["type": .string("string"), "description": .string("The URL to open in Morph's Virtual Computer browser.")])
                ]),
                "required": .array([.string("url")])
            ])
        ),
        ToolSpec(
            name: "noca_observe",
            description: "NOCA grounding step: observe the current UI (Virtual Computer browser by default, or the user's desktop with target=\"desktop\") and return [observation_id: obs-N], elements, selectors, or coordinates to ground the next action.",
            parameters: .object([
                "type": .string("object"),
                "properties": .object([
                    "target": .object([
                        "type": .string("string"), "enum": .array([.string("virtual_browser"), .string("desktop")]),
                        "description": .string("Where to observe (default: virtual_browser).")
                    ])
                ]),
                "required": .array([])
            ])
        ),
        ToolSpec(
            name: "noca_click",
            description: "NOCA grounded click. Virtual browser: pass \"selector\" (CSS selector, [idx], or visible text) and optional \"observation_id\". Desktop: pass \"x\" and \"y\" coordinates from a prior noca_observe (requires user-desktop approval).",
            parameters: .object([
                "type": .string("object"),
                "properties": .object([
                    "target": .object(["type": .string("string"), "enum": .array([.string("virtual_browser"), .string("desktop")]), "description": .string("Where to click (default: virtual_browser).")]),
                    "selector": .object(["type": .string("string"), "description": .string("Virtual browser: CSS selector, [idx], or visible text.")]),
                    "observation_id": .object(["type": .string("string"), "description": .string("Optional observation ID (e.g. obs-1) from the latest noca_observe or noca_open.")]),
                    "x": .object(["type": .string("number"), "description": .string("Desktop only: X coordinate.")]),
                    "y": .object(["type": .string("number"), "description": .string("Desktop only: Y coordinate.")])
                ]),
                "required": .array([])
            ])
        ),
        ToolSpec(
            name: "noca_type",
            description: "NOCA grounded typing. Virtual browser: pass \"selector\", \"text\", optional \"submit\", and optional \"observation_id\". Desktop: pass \"text\" (requires user-desktop approval).",
            parameters: .object([
                "type": .string("object"),
                "properties": .object([
                    "target": .object(["type": .string("string"), "enum": .array([.string("virtual_browser"), .string("desktop")]), "description": .string("Where to type (default: virtual_browser).")]),
                    "selector": .object(["type": .string("string"), "description": .string("Virtual browser: CSS selector, [idx], placeholder, or label.")]),
                    "text": .object(["type": .string("string"), "description": .string("Text to type.")]),
                    "submit": .object(["type": .string("boolean"), "description": .string("Whether to submit/press Enter after typing (default: false).")]),
                    "observation_id": .object(["type": .string("string"), "description": .string("Optional observation ID (e.g. obs-1) from the latest noca_observe or noca_open.")])
                ]),
                "required": .array([.string("text")])
            ])
        ),
        ToolSpec(
            name: "noca_key",
            description: "NOCA grounded key press. Virtual browser: send key into the isolated browser. Desktop: send key into the focused app (requires user-desktop approval).",
            parameters: .object([
                "type": .string("object"),
                "properties": .object([
                    "target": .object(["type": .string("string"), "enum": .array([.string("virtual_browser"), .string("desktop")]), "description": .string("Where to send the key (default: virtual_browser).")]),
                    "key": .object(["type": .string("string"), "description": .string("Key name, e.g. Enter, Tab, Escape, ArrowDown.")])
                ]),
                "required": .array([.string("key")])
            ])
        ),
        ToolSpec(
            name: "noca_scroll",
            description: "NOCA grounded scroll by pixel deltas in the Virtual Computer browser (positive delta_y scrolls down, negative scrolls up).",
            parameters: .object([
                "type": .string("object"),
                "properties": .object([
                    "target": .object(["type": .string("string"), "enum": .array([.string("virtual_browser"), .string("desktop")]), "description": .string("Where to scroll (default: virtual_browser).")]),
                    "delta_x": .object(["type": .string("integer"), "description": .string("Optional horizontal scroll delta in pixels.")]),
                    "delta_y": .object(["type": .string("integer"), "description": .string("Vertical scroll delta in pixels.")])
                ]),
                "required": .array([.string("delta_y")])
            ])
        ),
        ToolSpec(
            name: "noca_back",
            description: "Navigate back to the previous page in Morph's Virtual Computer browser history.",
            parameters: .object([
                "type": .string("object"),
                "properties": .object([:]),
                "required": .array([])
            ])
        ),
        ToolSpec(
            name: "noca_forward",
            description: "Navigate forward in Morph's Virtual Computer browser history.",
            parameters: .object([
                "type": .string("object"),
                "properties": .object([:]),
                "required": .array([])
            ])
        ),
        ToolSpec(
            name: "noca_wait",
            description: "NOCA wait for dynamic content to settle in the Virtual Computer (milliseconds, clamped to 0–30000).",
            parameters: .object([
                "type": .string("object"),
                "properties": .object([
                    "milliseconds": .object(["type": .string("integer"), "description": .string("Duration to wait in milliseconds (default: 500).")])
                ]),
                "required": .array([])
            ])
        ),
        ToolSpec(
            name: "noca_snapshot",
            description: "Capture an offscreen PNG snapshot of Morph's Virtual Computer browser without touching the user's screen.",
            parameters: .object([
                "type": .string("object"),
                "properties": .object([
                    "path": .object(["type": .string("string"), "description": .string("Optional jailed output path inside ~/.morph/node (defaults to ~/.morph/node/browser_snapshot.png).")])
                ]),
                "required": .array([])
            ])
        ),
        ToolSpec(
            name: "noca_terminal",
            description: "Run a shell command inside Morph's isolated Virtual Computer workspace (~/.morph/node/workspace) with sanitized environment and host-GUI escape protection.",
            parameters: .object([
                "type": .string("object"),
                "properties": .object([
                    "command": .object(["type": .string("string"), "description": .string("Shell command to execute inside ~/.morph/node/workspace.")]),
                    "timeout": .object(["type": .string("integer"), "description": .string("Optional timeout in seconds (default: 30, max: 60).")])
                ]),
                "required": .array([.string("command")])
            ])
        ),
        ToolSpec(
            name: "noca_file_read",
            description: "Read a text file inside Morph's jailed Virtual Computer directory (~/.morph/node/).",
            parameters: .object([
                "type": .string("object"),
                "properties": .object([
                    "path": .object(["type": .string("string"), "description": .string("Relative or jailed file path inside ~/.morph/node/.")])
                ]),
                "required": .array([.string("path")])
            ])
        ),
        ToolSpec(
            name: "noca_file_write",
            description: "Write UTF-8 text content to a file inside Morph's jailed Virtual Computer directory (~/.morph/node/).",
            parameters: .object([
                "type": .string("object"),
                "properties": .object([
                    "path": .object(["type": .string("string"), "description": .string("Relative or jailed file path inside ~/.morph/node/.")]),
                    "content": .object(["type": .string("string"), "description": .string("UTF-8 content to write to the file.")])
                ]),
                "required": .array([.string("path"), .string("content")])
            ])
        ),
        ToolSpec(
            name: "noca_file_list",
            description: "List files and directories inside Morph's jailed Virtual Computer directory (~/.morph/node/).",
            parameters: .object([
                "type": .string("object"),
                "properties": .object([
                    "path": .object(["type": .string("string"), "description": .string("Optional relative or jailed directory path inside ~/.morph/node/ (defaults to workspace root).")])
                ]),
                "required": .array([])
            ])
        ),
        ToolSpec(
            name: "noca_clipboard_read",
            description: "Read the plain-text contents of Morph's isolated Virtual Computer clipboard (~/.morph/node/clipboard.txt). Never accesses the host macOS clipboard.",
            parameters: .object([
                "type": .string("object"),
                "properties": .object([:]),
                "required": .array([])
            ])
        ),
        ToolSpec(
            name: "noca_clipboard_write",
            description: "Write plain text to Morph's isolated Virtual Computer clipboard (~/.morph/node/clipboard.txt). Never modifies the host macOS clipboard.",
            parameters: .object([
                "type": .string("object"),
                "properties": .object([
                    "text": .object(["type": .string("string"), "description": .string("Text to store in Morph's Virtual Computer clipboard.")])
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

    /// Primary NVIDIA NOCA Virtual Computer toolset (16 tools across virtual browser,
    /// virtual terminal, virtual files, and virtual clipboard).
    public static let nocaVirtualComputerToolNames: Set<String> = [
        "noca_open", "noca_observe", "noca_click", "noca_type", "noca_key",
        "noca_scroll", "noca_back", "noca_forward", "noca_wait", "noca_snapshot",
        "noca_terminal", "noca_file_read", "noca_file_write", "noca_file_list",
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

    /// Tools that act on (or read from) the user's real screen, real
    /// mouse/keyboard, real clipboard, real Mail.app, or real browser tabs.
    /// Gated behind `allowUserDesktop` so the default mode is Virtual Computer only.
    public static let userDesktopToolNames: Set<String> = [
        // Browser extension bridge: operates on the user's logged-in tabs.
        "ext_list_tabs", "ext_open_tab", "ext_read_tab", "ext_click", "ext_type", "ext_close_tab",
        // Reads the user's already-open main-browser tab.
        "read_browser_page",
        // Host screen capture / context / Mail.app / host clipboard / desktop drag.
        "read_screen_vision",
        "get_screen_context",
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
                description: "Observe Morph's Virtual Computer browser page and return [observation_id: obs-N], URL, title, visible text, and indexed interactive elements.",
                parameters: .object([
                    "type": .string("object"),
                    "properties": .object([
                        "target": .object([
                            "type": .string("string"),
                            "enum": .array([.string("virtual_browser")]),
                            "description": .string("Virtual Computer surface to observe (default: virtual_browser).")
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
            // wrapper tools and host run_shell so the model uses NOCA as its main toolset.
            result = result.filter {
                !legacySandboxBrowserToolNames.contains($0.name) && $0.name != "run_shell"
            }
        }
        if !includeUserDesktop {
            result = result.map { stripDesktopFromNOCASpec($0) }
        }
        return result
    }

    /// Typed tool definitions for `LocalModelBackend` / `OllamaClient`.
    /// Defaults to Morph's NVIDIA NOCA Virtual Computer toolset (`includeNOCA: true, includeUserDesktop: false`).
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
    /// Defaults to Morph's NVIDIA NOCA Virtual Computer toolset (`includeNOCA: true, includeUserDesktop: false`).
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

    // MARK: - Safety / Irreversibility Gate

    /// Returns a human-readable reason if executing `toolName` with `arguments` would be
    /// destructive or irreversible, or `nil` if safe to execute directly.
    public static func isIrreversible(toolName: String, arguments: [String: Any]) -> String? {
        let jsonArgs = arguments.mapValues { JSONValue.fromAny($0) }
        return isIrreversible(toolName: toolName, arguments: jsonArgs)
    }

    /// Sendable `JSONValue` overload for `isIrreversible(toolName:arguments:)`.
    public static func isIrreversible(toolName: String, arguments: [String: JSONValue]) -> String? {
        if userDesktopToolNames.contains(toolName) {
            return "Controlling the user's visible desktop or main browser ('\(toolName)') requires explicit UserDesktop approval."
        }

        // NOCA: Virtual Computer actions run inside Morph's isolated mini-computer
        // and are safe; any desktop-targeted mutating action needs approval.
        if nocaToolNames.contains(toolName),
           toolName != "noca_observe", toolName != "noca_wait" {
            let target = stringArg(arguments, keys: ["target"])?.lowercased()
            let surface = stringArg(arguments, keys: ["surface"])?.lowercased()
            if target == "desktop" || surface == "desktop" || toolName == "noca_drag" {
                return "NOCA desktop action '\(toolName)' controls the user's visible desktop and requires explicit approval."
            }
        }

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
        allowUserDesktop: Bool = false
    ) async -> AgentToolResult {
        if !allowUserDesktop && userDesktopToolNames.contains(toolName) {
            return AgentToolResult(
                success: false,
                output: "Tool '\(toolName)' is disabled in Morph's isolated Virtual Computer mode. Use NOCA Virtual Computer tools (`noca_open`, `noca_observe`, `noca_click`, `noca_type`, `noca_terminal`, `noca_file_read`, `noca_file_write`, `noca_file_list`, `noca_clipboard_read`, `noca_clipboard_write`) inside `~/.morph/node` instead."
            )
        }

        if let connector = requiredConnector(for: toolName) {
            let isEnabled = await MainActor.run { ConnectorsStore.shared.isEnabled(connector) }
            if !isEnabled {
                return AgentToolResult(
                    success: false,
                    output: "Connector '\(connector.displayName)' is currently turned off. Open Connectors & Settings (⌘,) and flip the '\(connector.displayName)' switch to enable '\(toolName)'."
                )
            }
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
                OSAutomationTools.runShell(command, timeout: timeout, allowUserDesktop: desktopAllowed)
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
            let (ok, summary) = await MorphSandboxBrowser.shared.scroll(deltaY: deltaY)
            return AgentToolResult(success: ok, output: summary)

        case "browser_back":
            let (ok, summary) = await MorphSandboxBrowser.shared.goBack()
            return AgentToolResult(success: ok, output: summary)

        case "browser_press_key":
            guard let key = stringArg(arguments, keys: ["key", "name"]) else {
                return AgentToolResult(success: false, output: "Missing required parameter 'key' for browser_press_key.")
            }
            let (ok, summary) = await MorphSandboxBrowser.shared.pressKey(key: key)
            return AgentToolResult(success: ok, output: summary)

        case "browser_wait":
            let ms = intArg(arguments, keys: ["milliseconds", "ms"]) ?? 500
            let (ok, summary) = await MorphSandboxBrowser.shared.wait(milliseconds: ms)
            return AgentToolResult(success: ok, output: summary)

        case "browser_snapshot":
            let path = stringArg(arguments, keys: ["path"])
            let (ok, _, summary) = await MorphSandboxBrowser.shared.captureSnapshot(toPath: path)
            return AgentToolResult(success: ok, output: summary)

        case "browser_history":
            let query = stringArg(arguments, keys: ["query", "q"])
            let browser = stringArg(arguments, keys: ["browser"])
            let profile = stringArg(arguments, keys: ["profile"])
            let limit = intArg(arguments, keys: ["limit"]) ?? 25
            return MorphBrowserDataBridge.formatHistoryToolResult(
                query: query,
                browser: browser,
                profile: profile,
                limit: limit
            )

        case "browser_bookmarks":
            let query = stringArg(arguments, keys: ["query", "q"])
            let browser = stringArg(arguments, keys: ["browser"])
            let profile = stringArg(arguments, keys: ["profile"])
            let limit = intArg(arguments, keys: ["limit"]) ?? 50
            return MorphBrowserDataBridge.formatBookmarksToolResult(
                query: query,
                browser: browser,
                profile: profile,
                limit: limit
            )

        case "calendar_list":
            let daysAhead = intArg(arguments, keys: ["days_ahead", "daysAhead"]) ?? 7
            do {
                let output = try await NativeConnectorsService.shared.listCalendarEvents(daysAhead: daysAhead)
                return AgentToolResult(success: true, output: output)
            } catch {
                return AgentToolResult(success: false, output: "Calendar list failed: \(error.localizedDescription)")
            }

        case "calendar_create":
            guard let title = stringArg(arguments, keys: ["title", "summary"]),
                  let startISO = stringArg(arguments, keys: ["start_iso", "startISO", "start"]),
                  let endISO = stringArg(arguments, keys: ["end_iso", "endISO", "end"]) else {
                return AgentToolResult(success: false, output: "Missing required parameters ('title', 'start_iso', 'end_iso') for calendar_create.")
            }
            let notes = stringArg(arguments, keys: ["notes", "description"])
            do {
                let output = try await NativeConnectorsService.shared.createCalendarEvent(
                    title: title,
                    startISO: startISO,
                    endISO: endISO,
                    notes: notes
                )
                return AgentToolResult(success: true, output: output)
            } catch {
                return AgentToolResult(success: false, output: "Calendar event creation failed: \(error.localizedDescription)")
            }

        case "reminders_list":
            let includeCompleted = boolArg(arguments, keys: ["include_completed", "includeCompleted"]) ?? false
            do {
                let output = try await NativeConnectorsService.shared.listReminders(includeCompleted: includeCompleted)
                return AgentToolResult(success: true, output: output)
            } catch {
                return AgentToolResult(success: false, output: "Reminders list failed: \(error.localizedDescription)")
            }

        case "reminders_create":
            guard let title = stringArg(arguments, keys: ["title"]) else {
                return AgentToolResult(success: false, output: "Missing required parameter 'title' for reminders_create.")
            }
            let dueISO = stringArg(arguments, keys: ["due_iso", "dueISO", "due"])
            let notes = stringArg(arguments, keys: ["notes"])
            do {
                let output = try await NativeConnectorsService.shared.createReminder(
                    title: title,
                    dueISO: dueISO,
                    notes: notes
                )
                return AgentToolResult(success: true, output: output)
            } catch {
                return AgentToolResult(success: false, output: "Reminder creation failed: \(error.localizedDescription)")
            }

        case "gmail_search":
            let query = stringArg(arguments, keys: ["query", "q"]) ?? ""
            let limit = intArg(arguments, keys: ["limit"]) ?? 10
            do {
                let output = try await NativeConnectorsService.shared.searchGmail(query: query, limit: limit)
                return AgentToolResult(success: true, output: output)
            } catch {
                return AgentToolResult(success: false, output: "Gmail search failed: \(error.localizedDescription)")
            }

        case "gmail_read":
            guard let id = stringArg(arguments, keys: ["id", "message_id", "messageId"]) else {
                return AgentToolResult(success: false, output: "Missing required parameter 'id' for gmail_read.")
            }
            do {
                let output = try await NativeConnectorsService.shared.readGmailMessage(id: id)
                return AgentToolResult(success: true, output: output)
            } catch {
                return AgentToolResult(success: false, output: "Gmail read failed: \(error.localizedDescription)")
            }

        case "drive_search":
            let query = stringArg(arguments, keys: ["query", "q"]) ?? ""
            let limit = intArg(arguments, keys: ["limit"]) ?? 15
            do {
                let output = try await NativeConnectorsService.shared.searchDriveFiles(query: query, limit: limit)
                return AgentToolResult(success: true, output: output)
            } catch {
                return AgentToolResult(success: false, output: "Google Drive search failed: \(error.localizedDescription)")
            }

        case "ext_list_tabs":
            do {
                let output = try await MorphExtensionBridge.shared.listTabs()
                return AgentToolResult(success: true, output: output)
            } catch {
                return AgentToolResult(success: false, output: "Browser extension error: \(error.localizedDescription)")
            }

        case "ext_open_tab":
            guard let url = stringArg(arguments, keys: ["url"]) else {
                return AgentToolResult(success: false, output: "Missing required string parameter 'url' for ext_open_tab.")
            }
            do {
                let output = try await MorphExtensionBridge.shared.openBackgroundTab(url: url)
                return AgentToolResult(success: true, output: output)
            } catch {
                return AgentToolResult(success: false, output: "Browser extension error: \(error.localizedDescription)")
            }

        case "ext_read_tab":
            let tabId = intArg(arguments, keys: ["tab_id", "tabId"])
            do {
                let output = try await MorphExtensionBridge.shared.readTab(tabId: tabId)
                return AgentToolResult(success: true, output: output)
            } catch {
                return AgentToolResult(success: false, output: "Browser extension error: \(error.localizedDescription)")
            }

        case "ext_click":
            guard let tabId = intArg(arguments, keys: ["tab_id", "tabId"]),
                  let target = stringArg(arguments, keys: ["target", "selector"]) else {
                return AgentToolResult(success: false, output: "Missing required parameters ('tab_id', 'target') for ext_click.")
            }
            do {
                let output = try await MorphExtensionBridge.shared.clickInTab(tabId: tabId, target: target)
                return AgentToolResult(success: true, output: output)
            } catch {
                return AgentToolResult(success: false, output: "Browser extension error: \(error.localizedDescription)")
            }

        case "ext_type":
            guard let tabId = intArg(arguments, keys: ["tab_id", "tabId"]),
                  let selector = stringArg(arguments, keys: ["selector", "target"]),
                  let text = stringArg(arguments, keys: ["text"]) else {
                return AgentToolResult(success: false, output: "Missing required parameters ('tab_id', 'selector', 'text') for ext_type.")
            }
            let submit = boolArg(arguments, keys: ["submit"]) ?? false
            do {
                let output = try await MorphExtensionBridge.shared.typeInTab(tabId: tabId, selector: selector, text: text, submit: submit)
                return AgentToolResult(success: true, output: output)
            } catch {
                return AgentToolResult(success: false, output: "Browser extension error: \(error.localizedDescription)")
            }

        case "ext_close_tab":
            guard let tabId = intArg(arguments, keys: ["tab_id", "tabId"]) else {
                return AgentToolResult(success: false, output: "Missing required integer parameter 'tab_id' for ext_close_tab.")
            }
            do {
                let output = try await MorphExtensionBridge.shared.closeTab(tabId: tabId)
                return AgentToolResult(success: true, output: output)
            } catch {
                return AgentToolResult(success: false, output: "Browser extension error: \(error.localizedDescription)")
            }

        case "notes_search":
            guard let query = stringArg(arguments, keys: ["query", "q"]) else {
                return AgentToolResult(success: false, output: "Missing required string parameter 'query' for notes_search.")
            }
            let limit = intArg(arguments, keys: ["limit"]) ?? 10
            let result = await NativeLocalDataBridge.shared.searchNotes(query: query, limit: limit)
            return AgentToolResult(success: result.ok, output: result.output)

        case "notes_create":
            guard let title = stringArg(arguments, keys: ["title"]),
                  let body = stringArg(arguments, keys: ["body", "content"]) else {
                return AgentToolResult(success: false, output: "Missing required parameters ('title', 'body') for notes_create.")
            }
            let result = await NativeLocalDataBridge.shared.createNote(title: title, body: body)
            return AgentToolResult(success: result.ok, output: result.output)

        case "contacts_search":
            guard let query = stringArg(arguments, keys: ["query", "q"]) else {
                return AgentToolResult(success: false, output: "Missing required string parameter 'query' for contacts_search.")
            }
            let limit = intArg(arguments, keys: ["limit"]) ?? 10
            let result = await NativeLocalDataBridge.shared.searchContacts(query: query, limit: limit)
            return AgentToolResult(success: result.ok, output: result.output)

        case "brain_remember":
            guard let topic = stringArg(arguments, keys: ["topic", "key"]),
                  let content = stringArg(arguments, keys: ["content", "value", "note"]) else {
                return AgentToolResult(success: false, output: "Missing required parameters ('topic', 'content') for brain_remember.")
            }
            let tags = stringArrayArg(arguments, keys: ["tags"]) ?? []
            let rawKind = stringArg(arguments, keys: ["kind"]) ?? "fact"
            let kind = BrainMemoryKind(rawValue: rawKind) ?? .fact
            let source = stringArg(arguments, keys: ["source"]) ?? "agent"
            let entry = brainStore.remember(topic: topic, content: content, tags: tags, source: source, kind: kind)
            return AgentToolResult(
                success: true,
                output: "Saved memory [\(entry.id.uuidString)] (\(entry.kind.rawValue)) '\(entry.topic)': \(entry.content)"
            )

        case "brain_recall":
            guard let query = stringArg(arguments, keys: ["query", "q"]) else {
                return AgentToolResult(success: false, output: "Missing required string parameter 'query' for brain_recall.")
            }
            let limit = max(1, min(intArg(arguments, keys: ["limit"]) ?? 5, 25))
            let matches = brainStore.recall(query: query, limit: limit)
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
            let limit = max(1, min(intArg(arguments, keys: ["limit"]) ?? 20, 50))
            let entries = brainStore.listMemories(kind: kind, limit: limit)
            if entries.isEmpty {
                return AgentToolResult(success: true, output: "Second Brain has no stored memories.")
            }
            let lines = entries.map { e -> String in
                let tagText = e.tags.isEmpty ? "" : " | tags: \(e.tags.joined(separator: ", "))"
                return "- [\(e.id.uuidString)] (\(e.kind.rawValue)) \(e.topic): \(e.content)\(tagText)"
            }
            return AgentToolResult(success: true, output: lines.joined(separator: "\n"))

        case "brain_forget":
            guard let idString = stringArg(arguments, keys: ["id", "memory_id"]) else {
                return AgentToolResult(success: false, output: "Missing required string parameter 'id' for brain_forget.")
            }
            if brainStore.forgetMemory(idString: idString) {
                return AgentToolResult(success: true, output: "Forgot memory \(idString).")
            }
            return AgentToolResult(success: false, output: "No memory found with id '\(idString)'.")

        case "find_files":
            guard let query = stringArg(arguments, keys: ["query", "q"]) else {
                return AgentToolResult(success: false, output: "Missing required string parameter 'query' for find_files.")
            }
            let limit = max(1, min(intArg(arguments, keys: ["limit"]) ?? 10, 30))
            do {
                let results = try await SpotlightSmartFinderProvider.shared.search(query: query, limit: limit)
                if results.isEmpty {
                    return AgentToolResult(success: true, output: "No files found matching '\(query)'.")
                }
                let lines = results.map { file in
                    "- \(file.name) (\(file.path)) — \(file.metadataSummary)"
                }
                return AgentToolResult(success: true, output: lines.joined(separator: "\n"))
            } catch {
                return AgentToolResult(success: false, output: "File search failed: \(error.localizedDescription)")
            }

        case "delegate_subtask":
            return AgentToolResult(success: false, output: "delegate_subtask requires an active AgentRunner loop.")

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
                    NOCAAction(kind: .observe, target: target),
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
            let action = NOCAAction(kind: .terminal, target: .virtualTerminal, command: command, timeoutSeconds: timeout)
            let desktopAllowed = allowUserDesktop
            return await Task.detached(priority: .userInitiated) {
                await NOCAExecutor.execute(action, allowUserDesktop: desktopAllowed, brainStore: brainStore)
            }.value

        case "noca_file_read":
            guard let path = stringArg(arguments, keys: ["path"]) else {
                return AgentToolResult(success: false, output: "Missing required string parameter 'path' for noca_file_read.")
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
            return await NOCAExecutor.execute(
                NOCAAction(kind: .fileWrite, target: .virtualFiles, path: path, content: content),
                allowUserDesktop: allowUserDesktop,
                brainStore: brainStore
            )

        case "noca_file_list":
            return await NOCAExecutor.execute(
                NOCAAction(kind: .fileList, target: .virtualFiles, path: stringArg(arguments, keys: ["path"])),
                allowUserDesktop: allowUserDesktop,
                brainStore: brainStore
            )

        case "noca_clipboard_read":
            return await NOCAExecutor.execute(
                NOCAAction(kind: .clipboardRead, target: .virtualClipboard),
                allowUserDesktop: allowUserDesktop,
                brainStore: brainStore
            )

        case "noca_clipboard_write":
            guard let text = stringArg(arguments, keys: ["text"]) else {
                return AgentToolResult(success: false, output: "Missing required string parameter 'text' for noca_clipboard_write.")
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

    // MARK: - Connector Gating Helper

    private static func requiredConnector(for toolName: String) -> ConnectorID? {
        switch toolName {
        case "ext_list_tabs", "ext_open_tab", "ext_read_tab", "ext_click", "ext_type", "ext_close_tab":
            return .browserExtension
        case "notes_search", "notes_create", "contacts_search":
            return .localMacData
        case "browser_history", "browser_bookmarks":
            return .browserData
        case "read_screen_vision":
            return .screenVision
        case "gmail_search", "gmail_read":
            return .gmail
        case "drive_search":
            return .googleDrive
        case "calendar_list", "calendar_create":
            return .calendar
        case "reminders_list", "reminders_create":
            return .reminders
        default:
            return nil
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
}
