import AppKit
import Foundation
import WebKit

/// Morph's isolated, offscreen virtual browser (`1280x800` `WKWebView`).
/// Runs offscreen by default without stealing focus, and can temporarily attach to
/// a dedicated interactive sign-in / debug window while preserving its persistent data store.
@MainActor
public final class MorphSandboxBrowser: NSObject, WKNavigationDelegate, WKUIDelegate, NSWindowDelegate, ObservableObject {
    public static let shared = MorphSandboxBrowser()

    /// Standard macOS Safari User-Agent so Google Sign-In (`accounts.google.com`) and modern web apps
    /// treat Morph's isolated `WKWebView` as a supported Safari browser.
    public static let defaultSafariUserAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15"

    /// Deterministic Morph-specific identifier for Morph's isolated persistent `WKWebsiteDataStore`
    /// on macOS 14+, keeping Morph's cookies/sessions separate from the user's browsers.
    public static let persistentStoreIdentifier = UUID(uuidString: "A6E4F7D2-9C1B-4E8A-B3D5-6F2C1E9A4B80")!

    /// Directory inside Morph's mini-computer node where browser snapshots are written (`~/.morph/node/`).
    public static var defaultSnapshotDirectory: URL {
        MorphMiniComputer.nodeHomeURL()
    }

    /// Default file path for `captureSnapshot()`.
    public static var defaultSnapshotURL: URL {
        defaultSnapshotDirectory.appendingPathComponent("browser_snapshot.png", isDirectory: false)
    }

    /// Returns an isolated persistent `WKWebsiteDataStore` in production and `.nonPersistent()` in test mode.
    public static func defaultWebsiteDataStore() -> WKWebsiteDataStore {
        if MorphEnvironment.isTestingEnvironment {
            return .nonPersistent()
        }
        return WKWebsiteDataStore(forIdentifier: persistentStoreIdentifier)
    }

    @Published public private(set) var currentURL: String?
    @Published public private(set) var pageTitle: String?
    @Published public private(set) var isBusy: Bool = false
    @Published public private(set) var lastSnapshotImage: NSImage?
    @Published public private(set) var lastSnapshotPath: String?
    @Published public private(set) var snapshotVersion: Int = 0
    @Published public private(set) var isInteractiveWindowPresented: Bool = false
    @Published public private(set) var needsUserSignIn: Bool = false

    /// Whether the virtual-computer viewer window (the live `WKWebView`
    /// detached from offscreen mode) is currently open for watching.
    @Published public private(set) var isVirtualComputerVisible: Bool = false
    /// Whether the Spotlight preview is refreshing on a live interval while
    /// the agent works (see `setLivePreviewEnabled(_:)`).
    @Published public private(set) var isLivePreviewActive: Bool = false
    /// True after Sign In opened the user's own browser, while waiting
    /// for them to finish signing in there.
    @Published public private(set) var isSignInHandoffPending: Bool = false
    /// The URL the user's browser was opened to for sign-in, if any.
    @Published public private(set) var signInHandoffURLString: String?

    /// How often the Spotlight preview re-captures the virtual computer
    /// while live preview is enabled. Fast enough to follow the agent,
    /// slow enough to keep `takeSnapshot` off the hot path.
    public static let livePreviewInterval: TimeInterval = 1.0

    private let webView: WKWebView
    private var navigationContinuation: CheckedContinuation<Result<Void, Error>, Never>?
    private var navigationTimeoutTask: Task<Void, Never>?
    private var lastDialogMessage: String?
    private var sessionGeneration: Int = 0
    private var interactiveWindow: NSWindow?
    private var interactiveURLField: NSTextField?
    private var interactiveBackButton: NSButton?
    private var interactiveForwardButton: NSButton?
    private var livePreviewTask: Task<Void, Never>?
    private var livePreviewRequested: Bool = false
    nonisolated(unsafe) private var willTerminateObserver: NSObjectProtocol?

    public init(websiteDataStore: WKWebsiteDataStore = MorphSandboxBrowser.defaultWebsiteDataStore()) {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = websiteDataStore
        config.preferences.javaScriptCanOpenWindowsAutomatically = false
        self.webView = WKWebView(frame: CGRect(x: 0, y: 0, width: 1280, height: 800), configuration: config)
        self.webView.customUserAgent = Self.defaultSafariUserAgent
        self.webView.allowsBackForwardNavigationGestures = false
        super.init()
        self.webView.navigationDelegate = self
        self.webView.uiDelegate = self
        if websiteDataStore.isPersistent {
            self.willTerminateObserver = NotificationCenter.default.addObserver(
                forName: NSApplication.willTerminateNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    await self?.flushPersistentStorage()
                }
            }
        }
    }

    deinit {
        if let observer = willTerminateObserver {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    public var isUsingNonPersistentDataStore: Bool {
        !webView.configuration.websiteDataStore.isPersistent
    }

    public var isAttachedToWindow: Bool {
        webView.window != nil
    }

    public var currentURLString: String? {
        webView.url?.absoluteString
    }

    public var currentTitle: String? {
        webView.title
    }

    public var canGoBack: Bool {
        webView.canGoBack
    }

    public var canGoForward: Bool {
        webView.canGoForward
    }

    // MARK: - Virtual Computer Viewer

    /// Opens (or focuses) the virtual-computer viewer: the same isolated
    /// `WKWebView` shown live in a window, so the user watches the agent
    /// work inside Morph's mini-computer without touching their own
    /// browser or desktop. User-initiated only (the eye toggle). When the
    /// virtual computer is blank, a home screen is loaded so it reads as
    /// a computer, not an empty browser tab.
    public func setVirtualComputerVisible(_ visible: Bool) {
        if visible {
            presentInteractiveWindow()
        } else {
            dismissInteractiveWindow()
        }
    }

    /// Starts/stops refreshing the Spotlight preview on
    /// `livePreviewInterval` while the agent is working. Polling is
    /// suppressed while the viewer window is open (the live `WKWebView`
    /// is already on screen) and disabled in test mode.
    public func setLivePreviewEnabled(_ enabled: Bool) {
        livePreviewRequested = enabled
        reconcileLivePreview()
    }

    private func reconcileLivePreview() {
        if livePreviewRequested, !MorphEnvironment.isTestingEnvironment, !isInteractiveWindowPresented, livePreviewTask == nil {
            isLivePreviewActive = true
            livePreviewTask = Task { [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(nanoseconds: UInt64(Self.livePreviewInterval * 1_000_000_000))
                    guard !Task.isCancelled, let self else { return }
                    if !self.isInteractiveWindowPresented {
                        await self.captureAutomaticSnapshot()
                    }
                }
            }
        } else if !livePreviewRequested || isInteractiveWindowPresented {
            livePreviewTask?.cancel()
            livePreviewTask = nil
            isLivePreviewActive = false
        }
    }

    /// Home screen shown inside the virtual computer when it is blank,
    /// so the eye opens an obvious "computer", not an empty browser tab.
    public static let virtualComputerHomeHTML = """
    <!doctype html><html><head><meta charset="utf-8"><title>Morph Virtual Computer</title>
    <style>body{margin:0;background:#111214;color:#e8e8e8;font-family:-apple-system,Helvetica,Arial,sans-serif;
    display:flex;align-items:center;justify-content:center;height:100vh;text-align:center}
    .box{max-width:520px;padding:32px}h1{font-weight:600;letter-spacing:.02em;margin:0 0 12px}
    p{color:#9a9aa0;line-height:1.6}code{color:#e8e8e8}</style></head>
    <body><div class="box"><h1>Morph Virtual Computer</h1>
    <p>This is Morph's isolated computer. The agent works here — in its own
    browser, files, and session — never on your screen or in your browser.</p>
    <p>Viewport <code>1280 &times; 800</code> &middot; isolated data store &middot; <code>~/.morph/node</code></p>
    <p>Press the eye again to hide. Morph will show pages here as it works.</p>
    </div></body></html>
    """

    /// Loads the virtual-computer home screen when the viewer is blank.
    private func showVirtualComputerHomeIfBlank() {
        let current = webView.url?.absoluteString ?? ""
        guard current.isEmpty || current == "about:blank" else { return }
        Task { @MainActor [weak self] in
            _ = await self?.loadHTML(Self.virtualComputerHomeHTML)
        }
    }

    public func presentInteractiveWindow(initialURL: String? = nil) {
        if let existing = interactiveWindow {
            if !MorphEnvironment.isTestingEnvironment {
                existing.makeKeyAndOrderFront(nil)
                NSApp.activate(ignoringOtherApps: true)
            }
            if let initialURL = initialURL?.trimmingCharacters(in: .whitespacesAndNewlines), !initialURL.isEmpty {
                Task { @MainActor [weak self] in
                    _ = await self?.open(urlString: initialURL)
                }
            } else {
                showVirtualComputerHomeIfBlank()
            }
            return
        }

        let windowRect = NSRect(x: 0, y: 0, width: 1120, height: 740)
        let window = NSWindow(
            contentRect: windowRect,
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = interactiveWindowTitle()
        window.isReleasedWhenClosed = false
        window.minSize = NSSize(width: 640, height: 420)
        window.center()
        window.delegate = self

        let contentRoot = NSView(frame: windowRect)

        let toolbar = NSView()
        toolbar.translatesAutoresizingMaskIntoConstraints = false
        toolbar.wantsLayer = true
        toolbar.layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor

        let separator = NSBox()
        separator.translatesAutoresizingMaskIntoConstraints = false
        separator.boxType = .separator

        let backButton = NSButton(
            image: NSImage(systemSymbolName: "chevron.left", accessibilityDescription: "Back") ?? NSImage(),
            target: self,
            action: #selector(interactiveGoBack(_:))
        )
        backButton.bezelStyle = .texturedRounded
        backButton.isEnabled = webView.canGoBack

        let forwardButton = NSButton(
            image: NSImage(systemSymbolName: "chevron.right", accessibilityDescription: "Forward") ?? NSImage(),
            target: self,
            action: #selector(interactiveGoForward(_:))
        )
        forwardButton.bezelStyle = .texturedRounded
        forwardButton.isEnabled = webView.canGoForward

        let reloadButton = NSButton(
            image: NSImage(systemSymbolName: "arrow.clockwise", accessibilityDescription: "Reload") ?? NSImage(),
            target: self,
            action: #selector(interactiveReload(_:))
        )
        reloadButton.bezelStyle = .texturedRounded

        let urlField = NSTextField()
        urlField.placeholderString = "Virtual computer address (e.g. https://example.com)"
        urlField.bezelStyle = .roundedBezel
        urlField.lineBreakMode = .byTruncatingTail
        urlField.target = self
        urlField.action = #selector(interactiveURLSubmitted(_:))
        urlField.stringValue = webView.url?.absoluteString ?? ""
        urlField.setContentHuggingPriority(.defaultLow, for: .horizontal)
        urlField.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let doneButton = NSButton(title: "Done", target: self, action: #selector(interactiveDone(_:)))
        doneButton.bezelStyle = .rounded

        let stack = NSStackView(views: [backButton, forwardButton, reloadButton, urlField, doneButton])
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = 6

        toolbar.addSubview(stack)
        toolbar.addSubview(separator)

        webView.removeFromSuperview()
        webView.translatesAutoresizingMaskIntoConstraints = false

        contentRoot.addSubview(toolbar)
        contentRoot.addSubview(webView)

        NSLayoutConstraint.activate([
            toolbar.topAnchor.constraint(equalTo: contentRoot.topAnchor),
            toolbar.leadingAnchor.constraint(equalTo: contentRoot.leadingAnchor),
            toolbar.trailingAnchor.constraint(equalTo: contentRoot.trailingAnchor),
            toolbar.heightAnchor.constraint(equalToConstant: 42),

            stack.leadingAnchor.constraint(equalTo: toolbar.leadingAnchor, constant: 10),
            stack.trailingAnchor.constraint(equalTo: toolbar.trailingAnchor, constant: -10),
            stack.centerYAnchor.constraint(equalTo: toolbar.centerYAnchor),

            separator.leadingAnchor.constraint(equalTo: toolbar.leadingAnchor),
            separator.trailingAnchor.constraint(equalTo: toolbar.trailingAnchor),
            separator.bottomAnchor.constraint(equalTo: toolbar.bottomAnchor),

            webView.topAnchor.constraint(equalTo: toolbar.bottomAnchor),
            webView.leadingAnchor.constraint(equalTo: contentRoot.leadingAnchor),
            webView.trailingAnchor.constraint(equalTo: contentRoot.trailingAnchor),
            webView.bottomAnchor.constraint(equalTo: contentRoot.bottomAnchor)
        ])

        window.contentView = contentRoot
        self.interactiveWindow = window
        self.interactiveURLField = urlField
        self.interactiveBackButton = backButton
        self.interactiveForwardButton = forwardButton
        self.isInteractiveWindowPresented = true
        self.isVirtualComputerVisible = true
        reconcileLivePreview()
        showVirtualComputerHomeIfBlank()

        if !MorphEnvironment.isTestingEnvironment {
            window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
        }

        if let initialURL = initialURL?.trimmingCharacters(in: .whitespacesAndNewlines), !initialURL.isEmpty {
            Task { @MainActor [weak self] in
                _ = await self?.open(urlString: initialURL)
            }
        }
    }

    /// Detaches Morph's `WKWebView` from the interactive window back into offscreen mode
    /// (`isAttachedToWindow == false`) without clearing cookies or storage.
    public func dismissInteractiveWindow() {
        guard let window = interactiveWindow else {
            if isInteractiveWindowPresented {
                detachWebViewFromInteractiveWindow()
            }
            return
        }
        window.close()
        if interactiveWindow != nil {
            detachWebViewFromInteractiveWindow()
        }
    }

    // MARK: - Sign-In Handoff (user's browser → virtual computer)

    /// Opens the page that needs sign-in in the user's *own* default
    /// browser so they can sign in there. The agent never signs in for
    /// them and never touches their browser session directly; this is
    /// user-initiated only. Call `completeSignInHandoff()` afterwards
    /// to adopt the session into the virtual computer.
    public func beginSignInHandoff() {
        guard let url = webView.url,
              url.scheme == "http" || url.scheme == "https" else { return }
        signInHandoffURLString = url.absoluteString
        isSignInHandoffPending = true
        if !MorphEnvironment.isTestingEnvironment {
            NSWorkspace.shared.open(url)
        }
    }

    /// Adopts the sign-in into the virtual computer: re-loads the page
    /// inside the isolated browser and re-checks the sign-in state from
    /// the DOM. If the virtual computer is still on a sign-in page, the
    /// viewer opens on it so the user can finish sign-in *inside* the
    /// virtual computer, where Morph keeps the session. Returns whether
    /// the virtual computer now looks signed in.
    @discardableResult
    public func completeSignInHandoff() async -> Bool {
        guard let urlString = signInHandoffURLString, !urlString.isEmpty else {
            isSignInHandoffPending = false
            return !needsUserSignIn
        }
        if MorphEnvironment.isTestingEnvironment {
            isSignInHandoffPending = false
            return !needsUserSignIn
        }
        isSignInHandoffPending = false
        _ = await open(urlString: urlString)
        await refreshSignInStateFromDOM()
        if needsUserSignIn {
            // Still a sign-in page inside the virtual computer: let the
            // user finish it there, where the session persists.
            presentInteractiveWindow(initialURL: urlString)
            return false
        }
        return true
    }

    public func windowWillClose(_ notification: Notification) {
        guard let closingWindow = notification.object as? NSWindow,
              closingWindow === interactiveWindow else { return }
        detachWebViewFromInteractiveWindow()
    }

    private func detachWebViewFromInteractiveWindow() {
        webView.removeFromSuperview()
        webView.translatesAutoresizingMaskIntoConstraints = true
        webView.autoresizingMask = []
        webView.frame = CGRect(x: 0, y: 0, width: 1280, height: 800)

        if let window = interactiveWindow {
            window.delegate = nil
            window.contentView = nil
        }
        interactiveWindow = nil
        interactiveURLField = nil
        interactiveBackButton = nil
        interactiveForwardButton = nil
        isInteractiveWindowPresented = false
        isVirtualComputerVisible = false
        reconcileLivePreview()
        syncPublishedState()

        Task { @MainActor [weak self] in
            await self?.flushPersistentStorage()
            await self?.refreshSignInStateFromDOM()
            await self?.captureAutomaticSnapshot()
        }
    }

    private func interactiveWindowTitle() -> String {
        if let title = webView.title?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty, title != "Morph Virtual Computer" {
            return "Morph Virtual Computer — \(title)"
        }
        return "Morph Virtual Computer"
    }

    @objc private func interactiveGoBack(_ sender: Any?) {
        _ = webView.goBack()
    }

    @objc private func interactiveGoForward(_ sender: Any?) {
        _ = webView.goForward()
    }

    @objc private func interactiveReload(_ sender: Any?) {
        _ = webView.reload()
    }

    @objc private func interactiveURLSubmitted(_ sender: NSTextField) {
        let entered = sender.stringValue
        Task { @MainActor [weak self] in
            _ = await self?.open(urlString: entered)
        }
    }

    @objc private func interactiveDone(_ sender: Any?) {
        dismissInteractiveWindow()
    }

    // MARK: - Public Browser Actions

    /// Loads `urlString` in the offscreen browser and returns title, final URL, and first ~1500 chars of visible text.
    public func open(urlString: String) async -> (ok: Bool, summary: String) {
        let trimmed = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return (false, "URL cannot be empty.")
        }

        let normalized: String
        if trimmed.contains("://") || trimmed.hasPrefix("about:") || trimmed.hasPrefix("data:") {
            normalized = trimmed
        } else if trimmed.hasPrefix("/") {
            normalized = URL(fileURLWithPath: trimmed).absoluteString
        } else {
            normalized = "https://\(trimmed)"
        }

        guard let url = URL(string: normalized),
              let scheme = url.scheme?.lowercased(),
              ["http", "https", "file", "about", "data"].contains(scheme) else {
            return (false, "Invalid or unsupported URL '\(urlString)'. Use http, https, file, about, or data URLs.")
        }

        lastDialogMessage = nil
        let navResult = await loadAndWait(url: url, timeoutSeconds: 12.0)
        if case .failure(let error) = navResult {
            let currentURL = webView.url?.absoluteString ?? normalized
            return (false, "Failed to load \(currentURL): \(error.localizedDescription)")
        }

        let summary = await extractPageSummary(maxTextLength: 1500, fallbackURL: normalized)
        await captureAutomaticSnapshot()
        return summary
    }

    /// Loads raw HTML directly into the offscreen browser (useful for local/offline rendering and tests).
    public func loadHTML(_ html: String, baseURL: URL? = nil) async -> (ok: Bool, summary: String) {
        lastDialogMessage = nil
        let navResult = await awaitNavigation(timeoutSeconds: 10.0) {
            webView.loadHTMLString(html, baseURL: baseURL)
        }
        if case .failure(let error) = navResult {
            return (false, "Failed to load HTML: \(error.localizedDescription)")
        }
        let summary = await extractPageSummary(maxTextLength: 1500, fallbackURL: baseURL?.absoluteString ?? "about:blank")
        await captureAutomaticSnapshot()
        return summary
    }

    /// Navigates back in the sandbox browser's history if possible.
    public func goBack() async -> (ok: Bool, summary: String) {
        guard webView.canGoBack else {
            return (false, "No previous page in sandbox browser history.")
        }
        lastDialogMessage = nil
        let navResult = await awaitNavigation(timeoutSeconds: 10.0) {
            _ = webView.goBack()
        }
        if case .failure(let error) = navResult {
            return (false, "Failed to go back: \(error.localizedDescription)")
        }
        let summary = await extractPageSummary(maxTextLength: 1500, fallbackURL: webView.url?.absoluteString ?? "about:blank")
        await captureAutomaticSnapshot()
        return summary
    }

    /// Navigates forward in the sandbox browser's history if possible.
    public func goForward() async -> (ok: Bool, summary: String) {
        guard webView.canGoForward else {
            return (false, "No forward page in sandbox browser history.")
        }
        lastDialogMessage = nil
        let navResult = await awaitNavigation(timeoutSeconds: 10.0) {
            _ = webView.goForward()
        }
        if case .failure(let error) = navResult {
            return (false, "Failed to go forward: \(error.localizedDescription)")
        }
        let summary = await extractPageSummary(maxTextLength: 1500, fallbackURL: webView.url?.absoluteString ?? "about:blank")
        await captureAutomaticSnapshot()
        return summary
    }

    /// Clears all cookies, cache, and storage in the sandbox browser's data store and resets to `about:blank`.
    public func resetSession() async -> (ok: Bool, summary: String) {
        sessionGeneration += 1
        lastDialogMessage = nil
        let dataStore = webView.configuration.websiteDataStore
        let allTypes = WKWebsiteDataStore.allWebsiteDataTypes()
        await dataStore.removeData(ofTypes: allTypes, modifiedSince: .distantPast)
        if let blank = URL(string: "about:blank") {
            _ = await loadAndWait(url: blank, timeoutSeconds: 5.0)
        }
        lastSnapshotImage = nil
        lastSnapshotPath = nil
        needsUserSignIn = false
        isSignInHandoffPending = false
        signInHandoffURLString = nil
        snapshotVersion += 1
        syncPublishedState()
        return (true, "Sandbox browser session reset (cookies/storage cleared, navigated to about:blank).")
    }

    /// Evaluates JavaScript in the offscreen browser and returns its stringified result.
    public func evaluateJS(_ script: String) async throws -> Any? {
        try await webView.evaluateJavaScript(script)
    }

    private func extractPageSummary(maxTextLength: Int, fallbackURL: String) async -> (ok: Bool, summary: String) {
        let js = """
        (() => {
            const title = document.title || '';
            const href = location.href || '';
            const root = document.body || document.documentElement;
            const bodyText = root ? ((root.innerText || root.textContent || '').trim()) : '';
            \(Self.signInDetectionJS(textVar: "bodyText"))
            return JSON.stringify({
                title,
                url: href,
                text: bodyText.slice(0, \(maxTextLength)),
                truncated: bodyText.length > \(maxTextLength),
                textLength: bodyText.length,
                hasPasswordInput,
                hasSignInCues,
                hasAuthenticatedCues
            });
        })()
        """

        do {
            let raw = try await webView.evaluateJavaScript(js) as? String ?? "{}"
            guard let data = raw.data(using: .utf8),
                  let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                needsUserSignIn = Self.isSignInHost(webView.url ?? URL(string: fallbackURL))
                let signInPrefix = needsUserSignIn ? "[NEEDS_SIGN_IN] User sign-in required. Ask the user to click Sign In on Morph's virtual-computer preview: Morph opens their browser to sign in, then adopts the session into the virtual computer.\n" : ""
                return (true, "\(signInPrefix)Loaded \(webView.url?.absoluteString ?? fallbackURL)\nTitle: \(webView.title ?? "")")
            }
            let title = (obj["title"] as? String) ?? ""
            let finalURL = (obj["url"] as? String) ?? (webView.url?.absoluteString ?? fallbackURL)
            let text = (obj["text"] as? String) ?? ""
            let truncated = (obj["truncated"] as? Bool) ?? false
            let textLength = (obj["textLength"] as? Int) ?? text.count
            let hasPasswordInput = (obj["hasPasswordInput"] as? Bool) ?? false
            let hasSignInCues = (obj["hasSignInCues"] as? Bool) ?? false
            let hasAuthenticatedCues = (obj["hasAuthenticatedCues"] as? Bool) ?? false

            needsUserSignIn = evaluateNeedsUserSignIn(
                urlString: finalURL,
                hasVisiblePasswordInput: hasPasswordInput,
                hasSignInCues: hasSignInCues,
                hasAuthenticatedCues: hasAuthenticatedCues,
                visibleTextLength: textLength
            )
            let signInPrefix = needsUserSignIn ? "[NEEDS_SIGN_IN] User sign-in required. Ask the user to click Sign In on Morph's virtual-computer preview: Morph opens their browser to sign in, then adopts the session into the virtual computer.\n" : ""
            let suffix = truncated ? "\n... [truncated]" : ""
            return (true, "\(signInPrefix)Title: \(title)\nURL: \(finalURL)\n\nVisible Text:\n\(text)\(suffix)")
        } catch {
            let finalURL = webView.url?.absoluteString ?? fallbackURL
            let title = webView.title ?? ""
            needsUserSignIn = Self.isSignInHost(URL(string: finalURL))
            let signInPrefix = needsUserSignIn ? "[NEEDS_SIGN_IN] User sign-in required. Ask the user to click Sign In on Morph's virtual-computer preview: Morph opens their browser to sign in, then adopts the session into the virtual computer.\n" : ""
            return (true, "\(signInPrefix)Loaded \(finalURL) (Title: \(title)), but failed to extract body text: \(error.localizedDescription)")
        }
    }

    /// Extracts `location.href`, `document.title`, `document.body.innerText`, and interactive elements
    /// with `data-morph-idx` selectors so the agent can click or type reliably.
    public func readPage() async -> (ok: Bool, summary: String) {
        let js = """
        (() => {
            const title = document.title || '';
            const href = location.href || '';
            const root = document.body || document.documentElement;
            const bodyText = root ? ((root.innerText || root.textContent || '').trim()) : '';

            const candidates = Array.from(document.querySelectorAll(
                'a, button, input, textarea, select, [role="button"], [role="link"], [role="textbox"], [role="checkbox"], [role="radio"], [role="tab"], [role="menuitem"], [contenteditable="true"], summary'
            ));
            const elements = [];
            let idx = 0;

            for (const el of candidates) {
                if (el.hasAttribute('hidden')) continue;
                const style = window.getComputedStyle(el);
                if (style.display === 'none' || style.visibility === 'hidden' || style.opacity === '0') {
                    continue;
                }
                const rect = el.getBoundingClientRect();
                if (rect.width === 0 && rect.height === 0) {
                    continue;
                }

                el.setAttribute('data-morph-idx', String(idx));
                const tag = el.tagName.toLowerCase();
                const type = (el.getAttribute('type') || '').toLowerCase();
                const text = (el.innerText || '').trim().replace(/\\s+/g, ' ').slice(0, 80);
                const placeholder = (el.getAttribute('placeholder') || '').trim();
                const ariaLabel = (el.getAttribute('aria-label') || '').trim();
                const name = (el.getAttribute('name') || '').trim();
                const id = (el.id || '').trim();

                let labelText = '';
                if (id) {
                    const lbl = document.querySelector(`label[for="${CSS.escape(id)}"]`);
                    if (lbl) labelText = (lbl.innerText || '').trim().slice(0, 60);
                }
                if (!labelText) {
                    const parentLbl = el.closest('label');
                    if (parentLbl) labelText = (parentLbl.innerText || '').trim().slice(0, 60);
                }

                const selector = `[data-morph-idx="${idx}"]`;
                const parts = [tag + (type ? `[${type}]` : '')];
                if (text) parts.push(`text="${text}"`);
                if (tag === 'input' || tag === 'textarea' || tag === 'select') {
                    if (type === 'checkbox' || type === 'radio') {
                        parts.push(`checked=${Boolean(el.checked)}`);
                    } else if (type === 'password') {
                        if (el.value) parts.push('value="***"');
                    } else if (el.value !== undefined && String(el.value).length > 0) {
                        parts.push(`value="${String(el.value).trim().slice(0, 60)}"`);
                    }
                }
                if (tag === 'a') {
                    const linkHref = (el.getAttribute('href') || '').trim();
                    if (linkHref && !linkHref.startsWith('javascript:')) {
                        parts.push(`href="${linkHref.slice(0, 100)}"`);
                    }
                }
                if (labelText && labelText !== text) parts.push(`label="${labelText}"`);
                if (placeholder) parts.push(`placeholder="${placeholder}"`);
                if (ariaLabel && ariaLabel !== text) parts.push(`aria="${ariaLabel}"`);
                if (name) parts.push(`name="${name}"`);
                if (id) parts.push(`#${id}`);
                if (el.disabled) parts.push('disabled');
                parts.push(`selector=${selector}`);

                elements.push(`[${idx}] ` + parts.join(' | '));
                idx++;
                if (elements.length >= 60) break;
            }

            return JSON.stringify({
                url: href,
                title,
                text: bodyText.slice(0, 3000),
                truncated: bodyText.length > 3000,
                textLength: bodyText.length,
                elements,
                ...( (() => {
                    \(Self.signInDetectionJS(textVar: "bodyText"))
                    return { hasPasswordInput, hasSignInCues, hasAuthenticatedCues };
                })() )
            });
        })()
        """

        do {
            let raw = try await webView.evaluateJavaScript(js) as? String ?? "{}"
            guard let data = raw.data(using: .utf8),
                  let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                return (false, "Failed to parse page content.")
            }

            let url = (obj["url"] as? String) ?? (webView.url?.absoluteString ?? "about:blank")
            let title = (obj["title"] as? String) ?? (webView.title ?? "")
            let text = (obj["text"] as? String) ?? ""
            let truncated = (obj["truncated"] as? Bool) ?? false
            let textLength = (obj["textLength"] as? Int) ?? text.count
            let elements = (obj["elements"] as? [String]) ?? []
            let hasPasswordInput = (obj["hasPasswordInput"] as? Bool) ?? false
            let hasSignInCues = (obj["hasSignInCues"] as? Bool) ?? false
            let hasAuthenticatedCues = (obj["hasAuthenticatedCues"] as? Bool) ?? false

            needsUserSignIn = evaluateNeedsUserSignIn(
                urlString: url,
                hasVisiblePasswordInput: hasPasswordInput,
                hasSignInCues: hasSignInCues,
                hasAuthenticatedCues: hasAuthenticatedCues,
                visibleTextLength: textLength
            )

            var lines: [String] = []
            if needsUserSignIn {
                lines.append("[NEEDS_SIGN_IN] User sign-in required. Ask the user to click Sign In on Morph's virtual-computer preview: Morph opens their browser to sign in, then adopts the session into the virtual computer.")
            }
            lines.append(contentsOf: [
                "Title: \(title)",
                "URL: \(url)",
                "",
                "Visible Text:",
                text.isEmpty ? "(empty)" : (truncated ? "\(text)\n... [truncated]" : text)
            ])

            if (!elements.isEmpty) {
                lines.append("")
                lines.append("Interactive Elements:")
                lines.append(contentsOf: elements)
            } else {
                lines.append("")
                lines.append("Interactive Elements: (none found)")
            }

            if let dialog = lastDialogMessage {
                lines.append("")
                lines.append("Last JS Dialog: \(dialog)")
            }

            return (true, lines.joined(separator: "\n"))
        } catch {
            return (false, "Failed to read page: \(error.localizedDescription)")
        }
    }

    /// Clicks a matching CSS selector, `data-morph-idx`, or visible button/link text via JS and waits briefly for updates.
    public func click(target: String) async -> (ok: Bool, summary: String) {
        let trimmed = target.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return (false, "Click target cannot be empty.")
        }

        let encodedTarget = jsStringLiteral(trimmed)
        let js = """
        (() => {
            const target = \(encodedTarget);
            let el = null;

            const idxMatch = target.match(/^\\[?(\\d+)\\]?$/);
            if (idxMatch) {
                el = document.querySelector(`[data-morph-idx="${idxMatch[1]}"]`);
            }

            if (!el) {
                try {
                    el = document.querySelector(target);
                } catch (e) {}
            }

            if (!el) {
                const lower = target.toLowerCase();
                const isVisible = (node) => {
                    if (node.hasAttribute('hidden')) return false;
                    const style = window.getComputedStyle(node);
                    if (style.display === 'none' || style.visibility === 'hidden' || style.opacity === '0') return false;
                    const rect = node.getBoundingClientRect();
                    return rect.width > 0 || rect.height > 0;
                };
                const candidates = Array.from(document.querySelectorAll('a, button, input[type="submit"], input[type="button"], input[type="checkbox"], input[type="radio"], [role="button"], [role="link"], [role="tab"], [role="menuitem"], summary'))
                    .filter(isVisible);
                const labelOf = (node) => ((node.innerText || node.value || node.getAttribute('aria-label') || node.getAttribute('title') || '').trim());

                el = candidates.find(node => labelOf(node).toLowerCase() === lower)
                  || candidates.find(node => labelOf(node).toLowerCase().includes(lower));
            }

            if (!el) {
                return JSON.stringify({ ok: false, error: `No element matching "${target}" found.` });
            }

            if (el.disabled) {
                return JSON.stringify({ ok: false, error: `Element matching "${target}" is disabled.` });
            }

            el.scrollIntoView({ block: 'center', behavior: 'instant' });
            const desc = `${el.tagName.toLowerCase()}: ${(el.innerText || el.value || el.getAttribute('aria-label') || target).trim().slice(0, 80)}`;
            el.dispatchEvent(new MouseEvent('mouseover', { bubbles: true, cancelable: true }));
            el.dispatchEvent(new MouseEvent('mousedown', { bubbles: true, cancelable: true }));
            el.dispatchEvent(new MouseEvent('mouseup', { bubbles: true, cancelable: true }));
            el.click();
            const checkedNote = (el.tagName.toLowerCase() === 'input' && (el.type === 'checkbox' || el.type === 'radio'))
                ? ` (checked=${Boolean(el.checked)})`
                : '';
            return JSON.stringify({ ok: true, clicked: desc + checkedNote });
        })()
        """

        do {
            let raw = try await webView.evaluateJavaScript(js) as? String ?? "{}"
            guard let data = raw.data(using: .utf8),
                  let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                return (false, "Unexpected response while clicking '\(trimmed)'.")
            }

            let ok = (obj["ok"] as? Bool) ?? false
            if !ok {
                let err = (obj["error"] as? String) ?? "Element not found."
                return (false, err)
            }

            // Wait briefly for navigation or DOM update to settle.
            try? await Task.sleep(for: .milliseconds(700))
            if webView.isLoading {
                _ = await waitForCurrentNavigation(timeoutSeconds: 8.0)
            }

            await captureAutomaticSnapshot()
            let clicked = (obj["clicked"] as? String) ?? trimmed
            let currentURL = webView.url?.absoluteString ?? ""
            let title = webView.title ?? ""
            return (true, "Clicked \(clicked)\nCurrent URL: \(currentURL)\nTitle: \(title)")
        } catch {
            return (false, "Failed to click '\(trimmed)': \(error.localizedDescription)")
        }
    }

    /// Focuses an input/textarea matching CSS selector/placeholder/label, sets its value + dispatches
    /// `input`/`change` events, and optionally submits Enter/form.
    public func typeText(selector: String, text: String, submit: Bool) async -> (ok: Bool, summary: String) {
        let trimmedSelector = selector.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedSelector.isEmpty else {
            return (false, "Selector cannot be empty.")
        }

        let encodedSelector = jsStringLiteral(trimmedSelector)
        let encodedText = jsStringLiteral(text)
        let submitLiteral = submit ? "true" : "false"

        let js = """
        (() => {
            const sel = \(encodedSelector);
            const valueText = \(encodedText);
            const shouldSubmit = \(submitLiteral);
            let el = null;

            const idxMatch = sel.match(/^\\[?(\\d+)\\]?$/);
            if (idxMatch) {
                el = document.querySelector(`[data-morph-idx="${idxMatch[1]}"]`);
            }

            if (!el) {
                try {
                    el = document.querySelector(sel);
                } catch (e) {}
            }

            if (!el) {
                const lower = sel.toLowerCase();
                const inputs = Array.from(document.querySelectorAll('input, textarea, select, [contenteditable="true"], [role="textbox"]'));
                const matchesAttr = (node, exact) => {
                    const attrs = [
                        node.getAttribute('placeholder') || '',
                        node.getAttribute('aria-label') || '',
                        node.getAttribute('name') || '',
                        node.id || ''
                    ];
                    if (node.id) {
                        const lbl = document.querySelector(`label[for="${CSS.escape(node.id)}"]`);
                        if (lbl) attrs.push(lbl.innerText || '');
                    }
                    const parentLbl = node.closest('label');
                    if (parentLbl) attrs.push(parentLbl.innerText || '');
                    return attrs.some(a => {
                        const t = a.trim().toLowerCase();
                        return exact ? (t === lower) : (t.includes(lower));
                    });
                };

                el = inputs.find(n => matchesAttr(n, true)) || inputs.find(n => matchesAttr(n, false));
            }

            if (!el) {
                return JSON.stringify({ ok: false, error: `No input element matching "${sel}" found.` });
            }

            el.scrollIntoView({ block: 'center', behavior: 'instant' });
            el.focus();

            if (el.tagName.toLowerCase() === 'select') {
                const lowerVal = valueText.trim().toLowerCase();
                const options = Array.from(el.options || []);
                const matched = options.find(o => (o.value || '').toLowerCase() === lowerVal || (o.text || '').trim().toLowerCase() === lowerVal)
                    || options.find(o => (o.text || '').trim().toLowerCase().includes(lowerVal) || (o.value || '').toLowerCase().includes(lowerVal));
                if (!matched) {
                    return JSON.stringify({ ok: false, error: `No option matching "${valueText}" in <select>.` });
                }
                el.value = matched.value;
            } else if (el.isContentEditable) {
                el.innerText = valueText;
            } else {
                const proto = el.tagName.toLowerCase() === 'textarea'
                    ? window.HTMLTextAreaElement.prototype
                    : window.HTMLInputElement.prototype;
                const descriptor = Object.getOwnPropertyDescriptor(proto, 'value');
                if (descriptor && descriptor.set) {
                    descriptor.set.call(el, valueText);
                } else {
                    el.value = valueText;
                }
            }

            el.dispatchEvent(new Event('input', { bubbles: true }));
            el.dispatchEvent(new Event('change', { bubbles: true }));

            if (shouldSubmit) {
                const enterInit = { key: 'Enter', code: 'Enter', keyCode: 13, which: 13, bubbles: true, cancelable: true };
                el.dispatchEvent(new KeyboardEvent('keydown', enterInit));
                el.dispatchEvent(new KeyboardEvent('keypress', enterInit));
                el.dispatchEvent(new KeyboardEvent('keyup', enterInit));
                if (el.form) {
                    if (typeof el.form.requestSubmit === 'function') {
                        el.form.requestSubmit();
                    } else {
                        el.form.submit();
                    }
                }
            }

            return JSON.stringify({
                ok: true,
                tag: el.tagName.toLowerCase(),
                submitted: shouldSubmit
            });
        })()
        """

        do {
            let raw = try await webView.evaluateJavaScript(js) as? String ?? "{}"
            guard let data = raw.data(using: .utf8),
                  let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                return (false, "Unexpected response while typing into '\(trimmedSelector)'.")
            }

            let ok = (obj["ok"] as? Bool) ?? false
            if !ok {
                let err = (obj["error"] as? String) ?? "Input element not found."
                return (false, err)
            }

            if submit {
                try? await Task.sleep(for: .milliseconds(700))
                if webView.isLoading {
                    _ = await waitForCurrentNavigation(timeoutSeconds: 8.0)
                }
            }

            await captureAutomaticSnapshot()
            let currentURL = webView.url?.absoluteString ?? ""
            let title = webView.title ?? ""
            let submitNote = submit ? " and submitted" : ""
            return (true, "Typed \(text.count) chars into '\(trimmedSelector)'\(submitNote).\nCurrent URL: \(currentURL)\nTitle: \(title)")
        } catch {
            return (false, "Failed to type into '\(trimmedSelector)': \(error.localizedDescription)")
        }
    }

    /// Scrolls the sandbox browser vertically by `deltaY` pixels.
    public func scroll(deltaY: Int) async -> (ok: Bool, summary: String) {
        let js = """
        (() => {
            window.scrollBy(0, \(deltaY));
            return JSON.stringify({
                scrollY: Math.round(window.scrollY),
                innerHeight: Math.round(window.innerHeight),
                scrollHeight: Math.round(document.documentElement.scrollHeight)
            });
        })()
        """

        do {
            let raw = try await webView.evaluateJavaScript(js) as? String ?? "{}"
            await captureAutomaticSnapshot()
            guard let data = raw.data(using: .utf8),
                  let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                return (true, "Scrolled by \(deltaY)px.")
            }
            let scrollY = (obj["scrollY"] as? Int) ?? 0
            let innerHeight = (obj["innerHeight"] as? Int) ?? 0
            let scrollHeight = (obj["scrollHeight"] as? Int) ?? 0
            return (true, "Scrolled by \(deltaY)px (scrollY=\(scrollY), viewportHeight=\(innerHeight), pageHeight=\(scrollHeight)).")
        } catch {
            return (false, "Failed to scroll: \(error.localizedDescription)")
        }
    }

    /// Dispatches a keyboard event (`Enter`, `Escape`, `Tab`, `Shift+Tab`, `ArrowUp`, `ArrowDown`, `ArrowLeft`, `ArrowRight`, `Backspace`, `Delete`, `Space`, `Home`, `End`, `PageUp`, `PageDown`, or character keys) to the focused element in the offscreen browser.
    public func pressKey(key: String) async -> (ok: Bool, summary: String) {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return (false, "Key cannot be empty.")
        }

        let encodedKey = jsStringLiteral(trimmed)
        let js = """
        (() => {
            const rawKey = \(encodedKey);
            const lower = rawKey.toLowerCase();
            let shiftKey = false;
            let keyToken = rawKey;
            if (lower.startsWith('shift+')) {
                shiftKey = true;
                keyToken = rawKey.slice(6).trim();
            }

            const keyMap = {
                'enter': { key: 'Enter', code: 'Enter', keyCode: 13 },
                'return': { key: 'Enter', code: 'Enter', keyCode: 13 },
                'esc': { key: 'Escape', code: 'Escape', keyCode: 27 },
                'escape': { key: 'Escape', code: 'Escape', keyCode: 27 },
                'tab': { key: 'Tab', code: 'Tab', keyCode: 9 },
                'space': { key: ' ', code: 'Space', keyCode: 32 },
                ' ': { key: ' ', code: 'Space', keyCode: 32 },
                'backspace': { key: 'Backspace', code: 'Backspace', keyCode: 8 },
                'delete': { key: 'Delete', code: 'Delete', keyCode: 46 },
                'arrowup': { key: 'ArrowUp', code: 'ArrowUp', keyCode: 38 },
                'up': { key: 'ArrowUp', code: 'ArrowUp', keyCode: 38 },
                'arrowdown': { key: 'ArrowDown', code: 'ArrowDown', keyCode: 40 },
                'down': { key: 'ArrowDown', code: 'ArrowDown', keyCode: 40 },
                'arrowleft': { key: 'ArrowLeft', code: 'ArrowLeft', keyCode: 37 },
                'left': { key: 'ArrowLeft', code: 'ArrowLeft', keyCode: 37 },
                'arrowright': { key: 'ArrowRight', code: 'ArrowRight', keyCode: 39 },
                'right': { key: 'ArrowRight', code: 'ArrowRight', keyCode: 39 },
                'home': { key: 'Home', code: 'Home', keyCode: 36 },
                'end': { key: 'End', code: 'End', keyCode: 35 },
                'pageup': { key: 'PageUp', code: 'PageUp', keyCode: 33 },
                'pagedown': { key: 'PageDown', code: 'PageDown', keyCode: 34 }
            };

            const mapped = keyMap[keyToken.toLowerCase()] || {
                key: keyToken,
                code: keyToken.length === 1 ? `Key${keyToken.toUpperCase()}` : keyToken,
                keyCode: keyToken.length === 1 ? keyToken.toUpperCase().charCodeAt(0) : 0
            };

            const target = document.activeElement || document.body || document.documentElement;
            if (!target) {
                return JSON.stringify({ ok: false, error: 'No active document element to receive key event.' });
            }

            const eventInit = {
                key: mapped.key,
                code: mapped.code,
                keyCode: mapped.keyCode,
                which: mapped.keyCode,
                shiftKey,
                bubbles: true,
                cancelable: true
            };

            const downNotCanceled = target.dispatchEvent(new KeyboardEvent('keydown', eventInit));
            if (mapped.key.length === 1 || mapped.key === 'Enter') {
                target.dispatchEvent(new KeyboardEvent('keypress', eventInit));
            }
            target.dispatchEvent(new KeyboardEvent('keyup', eventInit));

            let actionNote = '';
            const tag = (target.tagName || '').toLowerCase();
            const isEditable = tag === 'input' || tag === 'textarea' || tag === 'select' || target.isContentEditable;

            if (downNotCanceled) {
                if (mapped.key === 'Enter') {
                    if (tag === 'a' || tag === 'button' || tag === 'summary' || target.getAttribute('role') === 'button') {
                        target.click();
                        actionNote = 'clicked focused element';
                    } else if (target.form && tag !== 'textarea') {
                        if (typeof target.form.requestSubmit === 'function') {
                            target.form.requestSubmit();
                        } else {
                            target.form.submit();
                        }
                        actionNote = 'submitted form';
                    }
                } else if (mapped.key === 'Escape') {
                    if (typeof target.blur === 'function' && target !== document.body && target !== document.documentElement) {
                        target.blur();
                        actionNote = 'blurred active element';
                    }
                } else if (mapped.key === 'Tab') {
                    const focusables = Array.from(document.querySelectorAll(
                        'a[href], button:not([disabled]), input:not([disabled]), select:not([disabled]), textarea:not([disabled]), [tabindex]:not([tabindex="-1"])'
                    )).filter(el => {
                        const s = window.getComputedStyle(el);
                        return s.display !== 'none' && s.visibility !== 'hidden';
                    });
                    if (focusables.length > 0) {
                        const idx = focusables.indexOf(target);
                        const nextIdx = shiftKey
                            ? (idx <= 0 ? focusables.length - 1 : idx - 1)
                            : (idx < 0 || idx >= focusables.length - 1 ? 0 : idx + 1);
                        focusables[nextIdx].focus();
                        actionNote = `moved focus to ${focusables[nextIdx].tagName.toLowerCase()}`;
                    }
                } else if (!isEditable) {
                    const vh = window.innerHeight || 800;
                    if (mapped.key === 'ArrowDown') { window.scrollBy(0, 48); actionNote = 'scrolled down'; }
                    else if (mapped.key === 'ArrowUp') { window.scrollBy(0, -48); actionNote = 'scrolled up'; }
                    else if (mapped.key === 'PageDown' || mapped.key === ' ') { window.scrollBy(0, Math.round(vh * 0.85)); actionNote = 'paged down'; }
                    else if (mapped.key === 'PageUp') { window.scrollBy(0, -Math.round(vh * 0.85)); actionNote = 'paged up'; }
                    else if (mapped.key === 'Home') { window.scrollTo(0, 0); actionNote = 'scrolled to top'; }
                    else if (mapped.key === 'End') { window.scrollTo(0, document.documentElement.scrollHeight); actionNote = 'scrolled to bottom'; }
                }
            }

            return JSON.stringify({
                ok: true,
                key: mapped.key,
                targetTag: tag || 'document',
                actionNote
            });
        })()
        """

        do {
            let raw = try await webView.evaluateJavaScript(js) as? String ?? "{}"
            guard let data = raw.data(using: .utf8),
                  let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                return (false, "Unexpected response while pressing key '\(trimmed)'.")
            }

            let ok = (obj["ok"] as? Bool) ?? false
            if !ok {
                let err = (obj["error"] as? String) ?? "Failed to press key '\(trimmed)'."
                return (false, err)
            }

            try? await Task.sleep(for: .milliseconds(300))
            if webView.isLoading {
                _ = await waitForCurrentNavigation(timeoutSeconds: 8.0)
            }
            await captureAutomaticSnapshot()

            let keyName = (obj["key"] as? String) ?? trimmed
            let actionNote = (obj["actionNote"] as? String) ?? ""
            let suffix = actionNote.isEmpty ? "" : " (\(actionNote))"
            let currentURL = webView.url?.absoluteString ?? ""
            let title = webView.title ?? ""
            return (true, "Pressed key '\(keyName)'\(suffix).\nCurrent URL: \(currentURL)\nTitle: \(title)")
        } catch {
            return (false, "Failed to press key '\(trimmed)': \(error.localizedDescription)")
        }
    }

    /// Waits for `milliseconds` (clamped to `0...30000`) and any in-flight page load to settle.
    public func wait(milliseconds: Int) async -> (ok: Bool, summary: String) {
        let clamped = max(0, min(milliseconds, 30_000))
        isBusy = true
        defer { syncPublishedState() }

        if clamped > 0 {
            try? await Task.sleep(for: .milliseconds(clamped))
        }
        if webView.isLoading {
            _ = await waitForCurrentNavigation(timeoutSeconds: 8.0)
        }
        await captureAutomaticSnapshot()
        let currentURL = webView.url?.absoluteString ?? "about:blank"
        let title = webView.title ?? ""
        return (true, "Waited \(clamped)ms.\nCurrent URL: \(currentURL)\nTitle: \(title)")
    }

    /// Waits for any active navigation/page load to complete, up to `timeoutSeconds`.
    public func waitForLoad(timeoutSeconds: TimeInterval = 10.0) async -> (ok: Bool, summary: String) {
        isBusy = true
        defer { syncPublishedState() }

        let clampedTimeout = max(0.5, min(timeoutSeconds, 30.0))
        if webView.isLoading {
            let navResult = await waitForCurrentNavigation(timeoutSeconds: clampedTimeout)
            if case .failure(let error) = navResult {
                return (false, "Wait for load failed: \(error.localizedDescription)")
            }
        }
        await captureAutomaticSnapshot()
        let currentURL = webView.url?.absoluteString ?? "about:blank"
        let title = webView.title ?? ""
        return (true, "Page loaded.\nCurrent URL: \(currentURL)\nTitle: \(title)")
    }

    /// Captures an offscreen PNG snapshot of the virtual `1280x800` browser viewport without opening any window.
    public func captureSnapshotData() async -> Result<Data, Error> {
        let gen = sessionGeneration
        let config = WKSnapshotConfiguration()
        config.rect = webView.bounds
        config.afterScreenUpdates = true

        do {
            let image = try await webView.takeSnapshot(configuration: config)
            guard gen == sessionGeneration else {
                return .failure(CancellationError())
            }
            guard let tiffData = image.tiffRepresentation,
                  let bitmap = NSBitmapImageRep(data: tiffData),
                  let pngData = bitmap.representation(using: .png, properties: [:]) else {
                return .failure(NSError(
                    domain: "MorphSandboxBrowser",
                    code: -2,
                    userInfo: [NSLocalizedDescriptionKey: "Failed to encode sandbox browser snapshot as PNG."]
                ))
            }
            lastSnapshotImage = image
            snapshotVersion += 1
            return .success(pngData)
        } catch {
            return .failure(error)
        }
    }

    /// Captures an offscreen snapshot after browser actions and writes it to `~/.morph/node/browser_snapshot.png`.
    private func captureAutomaticSnapshot() async {
        let gen = sessionGeneration
        let dataResult = await captureSnapshotData()
        guard gen == sessionGeneration else { return }
        if case .success(let pngData) = dataResult {
            let outputURL = Self.defaultSnapshotURL
            do {
                try FileManager.default.createDirectory(
                    at: outputURL.deletingLastPathComponent(),
                    withIntermediateDirectories: true
                )
                try pngData.write(to: outputURL, options: .atomic)
                lastSnapshotPath = outputURL.path
            } catch {
                // Preserve in-memory lastSnapshotImage even if disk persistence fails.
            }
        }
        syncPublishedState()
    }

    /// Captures an offscreen PNG snapshot and writes it to `toPath` (defaults to `~/.morph/sandbox/browser_snapshot.png`).
    public func captureSnapshot(toPath: String? = nil) async -> (ok: Bool, path: String?, summary: String) {
        let dataResult = await captureSnapshotData()
        switch dataResult {
        case .failure(let error):
            return (false, nil, "Failed to capture sandbox browser snapshot: \(error.localizedDescription)")
        case .success(let pngData):
            let outputURL: URL
            if let custom = toPath?.trimmingCharacters(in: .whitespacesAndNewlines), !custom.isEmpty {
                let expanded = (custom as NSString).expandingTildeInPath
                outputURL = URL(fileURLWithPath: expanded, isDirectory: false)
            } else {
                outputURL = Self.defaultSnapshotURL
            }

            do {
                try FileManager.default.createDirectory(
                    at: outputURL.deletingLastPathComponent(),
                    withIntermediateDirectories: true
                )
                try pngData.write(to: outputURL, options: .atomic)
                lastSnapshotPath = outputURL.path
                syncPublishedState()
                let currentURL = webView.url?.absoluteString ?? "about:blank"
                let title = webView.title ?? ""
                return (
                    true,
                    outputURL.path,
                    "Captured sandbox browser snapshot (\(pngData.count) bytes) at \(outputURL.path)\nCurrent URL: \(currentURL)\nTitle: \(title)"
                )
            } catch {
                return (false, nil, "Captured snapshot but failed to write \(outputURL.path): \(error.localizedDescription)")
            }
        }
    }

    private func syncPublishedState() {
        currentURL = webView.url?.absoluteString
        pageTitle = webView.title
        isBusy = webView.isLoading
        interactiveBackButton?.isEnabled = webView.canGoBack
        interactiveForwardButton?.isEnabled = webView.canGoForward
        interactiveWindow?.title = interactiveWindowTitle()
        if let urlField = interactiveURLField,
           interactiveWindow?.firstResponder !== urlField.currentEditor() {
            urlField.stringValue = webView.url?.absoluteString ?? ""
        }
    }

    // MARK: - Navigation Awaiting

    private func loadAndWait(url: URL, timeoutSeconds: TimeInterval) async -> Result<Void, Error> {
        await awaitNavigation(timeoutSeconds: timeoutSeconds) {
            if url.isFileURL {
                webView.loadFileURL(url, allowingReadAccessTo: url.deletingLastPathComponent())
            } else {
                webView.load(URLRequest(url: url))
            }
        }
    }

    private func awaitNavigation(timeoutSeconds: TimeInterval, trigger: () -> Void) async -> Result<Void, Error> {
        cancelPendingNavigation(with: .failure(CancellationError()))
        isBusy = true

        return await withCheckedContinuation { continuation in
            self.navigationContinuation = continuation
            self.navigationTimeoutTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(timeoutSeconds))
                guard let self, !Task.isCancelled else { return }
                if self.webView.url != nil {
                    // Page may still be streaming background assets; allow reading partial DOM on timeout.
                    self.resolvePendingNavigation(with: .success(()))
                } else {
                    self.resolvePendingNavigation(with: .failure(NSError(
                        domain: "MorphSandboxBrowser",
                        code: NSURLErrorTimedOut,
                        userInfo: [NSLocalizedDescriptionKey: "Page load timed out after \(Int(timeoutSeconds))s."]
                    )))
                }
            }
            trigger()
        }
    }

    private func waitForCurrentNavigation(timeoutSeconds: TimeInterval) async -> Result<Void, Error> {
        await awaitNavigation(timeoutSeconds: timeoutSeconds) {}
    }

    private func resolvePendingNavigation(with result: Result<Void, Error>) {
        navigationTimeoutTask?.cancel()
        navigationTimeoutTask = nil
        guard let continuation = navigationContinuation else {
            syncPublishedState()
            return
        }
        navigationContinuation = nil
        syncPublishedState()
        continuation.resume(returning: result)
    }

    private func cancelPendingNavigation(with result: Result<Void, Error>) {
        guard navigationContinuation != nil else { return }
        resolvePendingNavigation(with: result)
    }

    // MARK: - WKNavigationDelegate

    public func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        needsUserSignIn = Self.isSignInHost(webView.url)
        syncPublishedState()
    }

    public func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        let wasAwaitingNavigation = (navigationContinuation != nil)
        resolvePendingNavigation(with: .success(()))
        Task { @MainActor [weak self] in
            await self?.flushPersistentStorage()
            if !wasAwaitingNavigation {
                await self?.refreshSignInStateFromDOM()
                await self?.captureAutomaticSnapshot()
            }
        }
    }

    public func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        resolvePendingNavigation(with: .failure(error))
    }

    public func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        resolvePendingNavigation(with: .failure(error))
    }

    public func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        resolvePendingNavigation(with: .failure(NSError(
            domain: "MorphSandboxBrowser",
            code: -1,
            userInfo: [NSLocalizedDescriptionKey: "Sandbox browser web content process terminated."]
        )))
    }

    // MARK: - WKUIDelegate (Offscreen / Non-Focus-Stealing)

    public func webView(
        _ webView: WKWebView,
        createWebViewWith configuration: WKWebViewConfiguration,
        for navigationAction: WKNavigationAction,
        windowFeatures: WKWindowFeatures
    ) -> WKWebView? {
        // Route target="_blank" and window.open() navigations in-place without opening a visible window.
        if navigationAction.targetFrame == nil || navigationAction.targetFrame?.isMainFrame == false {
            webView.load(navigationAction.request)
        }
        return nil
    }

    public func webView(
        _ webView: WKWebView,
        runJavaScriptAlertPanelWithMessage message: String,
        initiatedByFrame frame: WKFrameInfo,
        completionHandler: @escaping @MainActor () -> Void
    ) {
        lastDialogMessage = "alert(\(message))"
        completionHandler()
    }

    public func webView(
        _ webView: WKWebView,
        runJavaScriptConfirmPanelWithMessage message: String,
        initiatedByFrame frame: WKFrameInfo,
        completionHandler: @escaping @MainActor (Bool) -> Void
    ) {
        lastDialogMessage = "confirm(\(message))"
        completionHandler(true)
    }

    public func webView(
        _ webView: WKWebView,
        runJavaScriptTextInputPanelWithPrompt prompt: String,
        defaultText: String?,
        initiatedByFrame frame: WKFrameInfo,
        completionHandler: @escaping @MainActor (String?) -> Void
    ) {
        lastDialogMessage = "prompt(\(prompt))"
        completionHandler(defaultText)
    }

    // MARK: - Helpers

    /// Flushes pending cookies in `WKHTTPCookieStore` so the WebKit networking process
    /// commits session updates to the persistent `WKWebsiteDataStore` on disk.
    public func flushPersistentStorage() async {
        let store = webView.configuration.websiteDataStore
        guard store.isPersistent else { return }
        _ = await store.httpCookieStore.allCookies()
    }

    /// Returns `true` when `url` is a dedicated authentication / SSO login-wall URL (e.g. `accounts.google.com/v3/signin`).
    public static func isSignInHost(_ url: URL?) -> Bool {
        guard let host = url?.host?.lowercased(), !host.isEmpty else { return false }
        let path = url?.path.lowercased() ?? ""
        if host == "accounts.google.com" || host == "accounts.youtube.com" || host.hasSuffix(".accounts.google.com") {
            if path.contains("/manageaccount") || path.contains("/signout") {
                return false
            }
            return path.isEmpty || path == "/" || path.contains("/signin") || path.contains("/v3/signin")
                || path.contains("/servicelogin") || path.contains("/interactivelogin")
                || path.contains("/accountchooser") || path.contains("/o/oauth2")
        }
        let dedicatedLoginHosts = [
            "login.microsoftonline.com",
            "login.live.com",
            "appleid.apple.com"
        ]
        if dedicatedLoginHosts.contains(host) {
            return !path.contains("/logout") && !path.contains("/signout")
        }
        if host.hasSuffix(".auth0.com") || host.hasSuffix(".okta.com") {
            return path.isEmpty || path == "/" || path.contains("/login") || path.contains("/signin")
                || path.contains("/oauth2") || path.contains("/authorize")
        }
        if host.hasSuffix("google.com") {
            if path.contains("/v3/signin") || path.contains("/servicelogin") {
                return true
            }
        }
        return false
    }

    private static func signInDetectionJS(textVar: String) -> String {
        """
        const isVisibleSignInInput = (el) => {
            if (!el) return false;
            let cur = el;
            while (cur && cur.nodeType === 1) {
                if (cur.hasAttribute('hidden') || cur.getAttribute('aria-hidden') === 'true') return false;
                const style = window.getComputedStyle(cur);
                if (style.display === 'none' || style.visibility === 'hidden' || parseFloat(style.opacity || '1') <= 0.01) return false;
                cur = cur.parentElement;
            }
            const rect = el.getBoundingClientRect();
            return rect.width >= 20 && rect.height >= 10;
        };
        const visiblePasswordInputs = Array.from(document.querySelectorAll('input[type="password"]')).filter(isVisibleSignInInput);
        const hasPasswordInput = visiblePasswordInputs.length > 0;
        const formText = visiblePasswordInputs
            .map((el) => {
                const container = el.closest('form, main, [role="main"], section, dialog') || el.parentElement;
                return container ? (container.innerText || container.textContent || '') : '';
            })
            .join(' ');
        const lowerAuthText = ((document.title || '') + ' ' + formText).toLowerCase();
        const hasSignInCues = /\\b(sign in|log in|signin|login|enter your password|continue with google|use your google account)\\b/.test(lowerAuthText);
        const lowerBodyText = ((document.title || '') + ' ' + \(textVar)).toLowerCase();
        const hasAuthenticatedCues = /\\b(sign out|log out|logout)\\b/.test(lowerBodyText);
        """
    }

    private func evaluateNeedsUserSignIn(
        urlString: String,
        hasVisiblePasswordInput: Bool,
        hasSignInCues: Bool,
        hasAuthenticatedCues: Bool,
        visibleTextLength: Int
    ) -> Bool {
        if Self.isSignInHost(URL(string: urlString)) {
            return true
        }
        if hasVisiblePasswordInput && hasSignInCues && !hasAuthenticatedCues && visibleTextLength < 2500 {
            return true
        }
        return false
    }

    private func refreshSignInStateFromDOM() async {
        if Self.isSignInHost(webView.url) {
            needsUserSignIn = true
            return
        }
        let js = """
        (() => {
            const root = document.body || document.documentElement;
            const bodyText = root ? ((root.innerText || root.textContent || '').trim()) : '';
            \(Self.signInDetectionJS(textVar: "bodyText"))
            return JSON.stringify({
                url: location.href || '',
                textLength: bodyText.length,
                hasPasswordInput,
                hasSignInCues,
                hasAuthenticatedCues
            });
        })()
        """
        guard let raw = try? await webView.evaluateJavaScript(js) as? String,
              let data = raw.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            needsUserSignIn = Self.isSignInHost(webView.url)
            return
        }
        let urlString = (obj["url"] as? String) ?? (webView.url?.absoluteString ?? "")
        let textLength = (obj["textLength"] as? Int) ?? 0
        let hasPasswordInput = (obj["hasPasswordInput"] as? Bool) ?? false
        let hasSignInCues = (obj["hasSignInCues"] as? Bool) ?? false
        let hasAuthenticatedCues = (obj["hasAuthenticatedCues"] as? Bool) ?? false
        needsUserSignIn = evaluateNeedsUserSignIn(
            urlString: urlString,
            hasVisiblePasswordInput: hasPasswordInput,
            hasSignInCues: hasSignInCues,
            hasAuthenticatedCues: hasAuthenticatedCues,
            visibleTextLength: textLength
        )
    }

    private func jsStringLiteral(_ value: String) -> String {
        if let data = try? JSONEncoder().encode(value),
           let encoded = String(data: data, encoding: .utf8) {
            return encoded
        }
        let escaped = value
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
            .replacingOccurrences(of: "\n", with: "\\n")
            .replacingOccurrences(of: "\r", with: "\\r")
        return "\"\(escaped)\""
    }
}
