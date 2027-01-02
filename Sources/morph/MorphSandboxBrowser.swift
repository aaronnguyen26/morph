import AppKit
import Combine
import Foundation
import SwiftUI
import WebKit

/// Isolated, offscreen `1280x800` `WKWebView` browsing session with its own
/// `observationGeneration` (`obs-N`), navigation state, and `WKWebsiteDataStore`.
/// Parallel sub-agents each use their own `MorphSandboxSession` so `obs-N` tokens
/// and DOM element indices never collide.
@MainActor
public final class MorphSandboxSession: NSObject, WKNavigationDelegate, WKUIDelegate, ObservableObject {
    public let sessionID: String

    @Published public private(set) var currentURL: String?
    @Published public private(set) var pageTitle: String?
    @Published public private(set) var isBusy: Bool = false
    @Published public private(set) var estimatedProgress: Double = 0
    @Published public private(set) var canGoBackState: Bool = false
    @Published public private(set) var canGoForwardState: Bool = false
    @Published public private(set) var lastSnapshotImage: NSImage?
    @Published public private(set) var lastSnapshotPath: String?
    @Published public private(set) var snapshotVersion: Int = 0
    @Published public private(set) var needsUserSignIn: Bool = false
    @Published public private(set) var isShowingHomeScreen: Bool = false

    /// Monotonic observation counter bumped on navigation commit/finish/reset so
    /// NOCA actions remain bound to the latest observed page state.
    @Published public private(set) var observationGeneration: Int = 0

    /// Current observation identifier (`obs-N`) returned by `open()` / `readPage()`
    /// and verified by `click()` / `typeText()`.
    public var currentObservationID: String {
        "obs-\(observationGeneration)"
    }

    internal let webView: WKWebView
    private let userContentController: WKUserContentController
    internal let snapshotURL: URL?
    internal var onStateChange: (@MainActor () -> Void)?
    internal var shouldSuppressLivePreview: (@MainActor () -> Bool)?
    internal var shouldWriteAutomaticSnapshotToDisk: (@MainActor () -> Bool)?
    internal var onDidFinishNonAwaitingNavigation: (@MainActor () -> Void)?

    private var navigationContinuation: CheckedContinuation<Result<Void, Error>, Never>?
    private var navigationTimeoutTask: Task<Void, Never>?
    private var lastDialogMessage: String?
    private var sessionGeneration: Int = 0
    private var lastReadObservationGeneration: Int?
    private var lastPageObservedGeneration: Int?
    private var lastObservedURL: String?
    private var lastObservedSPARouteVersion: Int = 0
    private var progressObservation: NSKeyValueObservation?
    nonisolated(unsafe) private var willTerminateObserver: NSObjectProtocol?

    public init(
        sessionID: String = UUID().uuidString,
        websiteDataStore: WKWebsiteDataStore = .nonPersistent(),
        snapshotURL: URL? = nil
    ) {
        self.sessionID = sessionID
        self.snapshotURL = snapshotURL
        let config = WKWebViewConfiguration()
        config.websiteDataStore = websiteDataStore
        config.preferences.javaScriptCanOpenWindowsAutomatically = false
        let spaRouteHookJS = """
        (() => {
            if (window.__morphSPARouteHooked) return;
            window.__morphSPARouteHooked = true;
            window.__morphSPARouteVersion = window.__morphSPARouteVersion || 0;
            const bump = () => { window.__morphSPARouteVersion = (window.__morphSPARouteVersion || 0) + 1; };
            const origPush = history.pushState;
            if (typeof origPush === 'function') {
                history.pushState = function(...args) {
                    const res = origPush.apply(this, args);
                    bump();
                    return res;
                };
            }
            const origReplace = history.replaceState;
            if (typeof origReplace === 'function') {
                history.replaceState = function(...args) {
                    const res = origReplace.apply(this, args);
                    bump();
                    return res;
                };
            }
            window.addEventListener('popstate', bump, true);
            window.addEventListener('hashchange', bump, true);
        })();
        """
        config.userContentController.addUserScript(WKUserScript(
            source: spaRouteHookJS,
            injectionTime: .atDocumentStart,
            forMainFrameOnly: true
        ))
        self.userContentController = config.userContentController
        self.webView = WKWebView(frame: CGRect(x: 0, y: 0, width: 1280, height: 800), configuration: config)
        self.webView.customUserAgent = MorphSandboxBrowser.defaultSafariUserAgent
        self.webView.allowsBackForwardNavigationGestures = false
        super.init()
        self.webView.navigationDelegate = self
        self.webView.uiDelegate = self
        self.progressObservation = self.webView.observe(\.estimatedProgress, options: [.new]) { [weak self] _, change in
            let progress = change.newValue ?? 0
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.estimatedProgress = progress
                self.onStateChange?()
            }
        }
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
        progressObservation?.invalidate()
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

    /// URL string formatted for the viewer address bar: empty on the home screen or `about:blank`.
    public var displayURLString: String {
        guard !isShowingHomeScreen,
              let url = currentURL,
              !url.isEmpty,
              url != "about:blank" else {
            return ""
        }
        return url
    }

    public func clearPreview() {
        isBusy = false
        lastSnapshotImage = nil
        lastSnapshotPath = nil
        currentURL = nil
        pageTitle = nil
        needsUserSignIn = false
        snapshotVersion += 1
        onStateChange?()
    }

    internal func markHomeScreen(_ showing: Bool) {
        isShowingHomeScreen = showing
        syncPublishedState()
    }

    internal func setNeedsUserSignIn(_ value: Bool) {
        needsUserSignIn = value
        onStateChange?()
    }

    /// Loads `urlString` in the offscreen browser and returns `[observation_id: obs-N]`,
    /// title, final URL, and first ~1500 chars of visible text.
    public func open(urlString: String) async -> (ok: Bool, summary: String) {
        let trimmed = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return (false, "URL cannot be empty.")
        }

        let normalized: String
        if trimmed.contains("://") || trimmed.hasPrefix("about:") || trimmed.hasPrefix("data:") {
            normalized = trimmed
        } else if trimmed.hasPrefix("/") || trimmed.hasPrefix("~") {
            let expanded = (trimmed as NSString).expandingTildeInPath
            normalized = URL(fileURLWithPath: expanded).absoluteString
        } else {
            normalized = "https://\(trimmed)"
        }

        guard let url = URL(string: normalized),
              let scheme = url.scheme?.lowercased(),
              ["http", "https", "file", "about", "data"].contains(scheme) else {
            return (false, "Invalid or unsupported URL '\(urlString)'. Use http, https, file, about, or data URLs.")
        }

        let targetURL: URL
        if scheme == "http" || scheme == "https" {
            if let ssrfError = OSAutomationTools.validatePublicHTTPURL(url) {
                return (false, ssrfError)
            }
            targetURL = url
        } else if scheme == "file" {
            if let host = url.host?.lowercased(), !host.isEmpty, host != "localhost" {
                return (false, "Refused to open remote file URL '\(urlString)'.")
            }
            let filePath = url.path
            guard !filePath.isEmpty else {
                return (false, "Refused to open empty file URL '\(urlString)'.")
            }
            do {
                targetURL = try MorphVirtualComputer.resolvePath(filePath)
            } catch {
                return (false, "Refused to open local file outside Morph's Virtual Computer jail (~/.morph/node/): \(error.localizedDescription)")
            }
        } else {
            targetURL = url
        }

        isShowingHomeScreen = false
        lastDialogMessage = nil
        await ensureSSRFContentRuleListInstalled()
        let navResult = await loadAndWait(url: targetURL, timeoutSeconds: 12.0)
        if case .failure(let error) = navResult {
            let currentURL = webView.url?.absoluteString ?? targetURL.absoluteString
            return (false, "Failed to load \(currentURL): \(error.localizedDescription)")
        }

        let summary = await extractPageSummary(maxTextLength: 1500, fallbackURL: targetURL.absoluteString)
        var finalSummary = summary.summary
        if summary.ok {
            let compact = await readCompactElements(limit: 25)
            if !compact.elements.isEmpty {
                finalSummary += "\n\nInteractive Elements:\n" + compact.elements.joined(separator: "\n")
            }
        }
        await captureAutomaticSnapshot()
        return (summary.ok, finalSummary)
    }

    /// Loads raw HTML directly into the offscreen browser (useful for local/offline rendering and tests).
    public func loadHTML(_ html: String, baseURL: URL? = nil) async -> (ok: Bool, summary: String) {
        isShowingHomeScreen = (html == MorphSandboxBrowser.virtualComputerHomeHTML)
        lastDialogMessage = nil
        await ensureSSRFContentRuleListInstalled()
        pendingSyntheticHTMLBaseURL = baseURL?.absoluteString
        defer { pendingSyntheticHTMLBaseURL = nil }
        let navResult = await awaitNavigation(timeoutSeconds: 10.0) {
            webView.loadHTMLString(html, baseURL: baseURL)
        }
        if case .failure(let error) = navResult {
            return (false, "Failed to load HTML: \(error.localizedDescription)")
        }
        let summary = await extractPageSummary(maxTextLength: 1500, fallbackURL: baseURL?.absoluteString ?? "about:blank")
        await captureAutomaticSnapshot(blockingDiskWrite: snapshotURL != nil)
        return summary
    }

    /// Navigates back in the sandbox browser's history if possible.
    public func goBack() async -> (ok: Bool, summary: String) {
        guard webView.canGoBack else {
            return (false, "No previous page in sandbox browser history.")
        }
        isShowingHomeScreen = false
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
        isShowingHomeScreen = false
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
        bumpObservationGeneration()
        isShowingHomeScreen = false
        lastDialogMessage = nil
        let dataStore = webView.configuration.websiteDataStore
        let allTypes = WKWebsiteDataStore.allWebsiteDataTypes()
        await dataStore.removeData(ofTypes: allTypes, modifiedSince: .distantPast)
        if let blank = URL(string: "about:blank") {
            _ = await loadAndWait(url: blank, timeoutSeconds: 5.0)
        }
        clearPreview()
        syncPublishedState()
        return (true, "Sandbox browser session reset (cookies/storage cleared, navigated to about:blank).")
    }

    /// Evaluates JavaScript in the offscreen browser and returns its stringified result.
    public func evaluateJS(_ script: String) async throws -> Any? {
        try await webView.evaluateJavaScript(script)
    }

    private func bumpObservationGeneration() {
        observationGeneration += 1
        lastReadObservationGeneration = nil
        lastPageObservedGeneration = nil
        lastObservedURL = nil
        onStateChange?()
    }

    private func currentSPARouteVersion() async -> Int {
        if let val = try? await webView.evaluateJavaScript("window.__morphSPARouteVersion || 0") as? Int {
            return val
        }
        if let num = try? await webView.evaluateJavaScript("window.__morphSPARouteVersion || 0") as? NSNumber {
            return num.intValue
        }
        return lastObservedSPARouteVersion
    }

    private func recordPageObservation(url: String?, includeElements: Bool) async {
        lastPageObservedGeneration = observationGeneration
        if includeElements {
            lastReadObservationGeneration = observationGeneration
        }
        lastObservedURL = url ?? webView.url?.absoluteString
        lastObservedSPARouteVersion = await currentSPARouteVersion()
        _ = try? await webView.evaluateJavaScript("if (document.documentElement && document.documentElement.dataset) { document.documentElement.dataset.morphObsToken = '\(observationGeneration)'; }")
    }

    private func checkAndBumpForSPAChange() async {
        if let observedURL = lastObservedURL,
           let currentURL = webView.url?.absoluteString,
           currentURL != observedURL {
            bumpObservationGeneration()
            return
        }
        if lastPageObservedGeneration == observationGeneration {
            let currentVersion = await currentSPARouteVersion()
            if currentVersion != lastObservedSPARouteVersion {
                bumpObservationGeneration()
                return
            }
            let tokenMatches = (try? await webView.evaluateJavaScript("(document.documentElement && document.documentElement.dataset && document.documentElement.dataset.morphObsToken === '\(observationGeneration)') ? '1' : '0'") as? String) == "1"
            if !tokenMatches {
                bumpObservationGeneration()
            }
        }
    }

    private func validateObservationBinding(target: String, observationID: String?) -> String? {
        if let expectedID = observationID?.trimmingCharacters(in: .whitespacesAndNewlines), !expectedID.isEmpty {
            if expectedID != currentObservationID {
                return "Stale observation_id '\(expectedID)' (current is '\(currentObservationID)'). Call noca_observe / readPage() before acting."
            }
        }
        if lastPageObservedGeneration != observationGeneration {
            return "Stale page observation for '\(target)' after navigation (current observation_id: \(currentObservationID)). Call noca_observe / readPage() before acting."
        }
        if Self.isIndexedSelector(target), lastReadObservationGeneration != observationGeneration {
            return "Stale element index '\(target)' after navigation (current observation_id: \(currentObservationID)). Call noca_observe / readPage() to refresh element indices."
        }
        return nil
    }

    private static func isIndexedSelector(_ selector: String) -> Bool {
        if selector.range(of: #"^\[?\d+\]?$"#, options: .regularExpression) != nil {
            return true
        }
        if selector.range(of: #"\[data-morph-idx\s*=\s*["']?\d+["']?\]"#, options: [.regularExpression, .caseInsensitive]) != nil {
            return true
        }
        return false
    }

    private static let signInGuidanceText = "[NEEDS_SIGN_IN] User sign-in required. Ask the user to click Sign In to sign in directly inside Morph's isolated Virtual Computer window."

    private func extractPageSummary(maxTextLength: Int, fallbackURL: String) async -> (ok: Bool, summary: String) {
        let obsHeader = "[observation_id: \(currentObservationID)]\n"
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
                hasEmailSignInInput,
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
                let signInPrefix = needsUserSignIn ? "\(Self.signInGuidanceText)\n" : ""
                return (true, "\(obsHeader)\(signInPrefix)Loaded \(webView.url?.absoluteString ?? fallbackURL)\nTitle: \(webView.title ?? "")")
            }
            let title = (obj["title"] as? String) ?? ""
            let finalURL = (obj["url"] as? String) ?? (webView.url?.absoluteString ?? fallbackURL)
            let text = (obj["text"] as? String) ?? ""
            let truncated = (obj["truncated"] as? Bool) ?? false
            let textLength = (obj["textLength"] as? Int) ?? text.count
            let hasPasswordInput = (obj["hasPasswordInput"] as? Bool) ?? false
            let hasEmailSignInInput = (obj["hasEmailSignInInput"] as? Bool) ?? false
            let hasSignInCues = (obj["hasSignInCues"] as? Bool) ?? false
            let hasAuthenticatedCues = (obj["hasAuthenticatedCues"] as? Bool) ?? false

            needsUserSignIn = evaluateNeedsUserSignIn(
                urlString: finalURL,
                hasVisiblePasswordInput: hasPasswordInput,
                hasVisibleEmailSignInInput: hasEmailSignInInput,
                hasSignInCues: hasSignInCues,
                hasAuthenticatedCues: hasAuthenticatedCues,
                visibleTextLength: textLength
            )
            await recordPageObservation(url: finalURL, includeElements: false)
            let signInPrefix = needsUserSignIn ? "\(Self.signInGuidanceText)\n" : ""
            let suffix = truncated ? "\n... [truncated]" : ""
            return (true, "\(obsHeader)\(signInPrefix)Title: \(title)\nURL: \(finalURL)\n\nVisible Text:\n\(text)\(suffix)")
        } catch {
            let finalURL = webView.url?.absoluteString ?? fallbackURL
            let title = webView.title ?? ""
            needsUserSignIn = Self.isSignInHost(URL(string: finalURL))
            let signInPrefix = needsUserSignIn ? "\(Self.signInGuidanceText)\n" : ""
            return (true, "\(obsHeader)\(signInPrefix)Loaded \(finalURL) (Title: \(title)), but failed to extract body text: \(error.localizedDescription)")
        }
    }

    /// Shared JS snippet that strips stale `data-morph-idx` attributes, collects viewport-prioritized
    /// visible interactive elements up to `limit`, and assigns fresh `data-morph-idx` indices.
    private static func indexedElementsJS(limit: Int) -> String {
        """
        document.querySelectorAll('[data-morph-idx]').forEach((node) => {
            node.removeAttribute('data-morph-idx');
        });

        const isVisibleElement = (el) => {
            if (!el) return false;
            let cur = el;
            while (cur && cur.nodeType === 1) {
                if (cur.hasAttribute('hidden') || cur.getAttribute('aria-hidden') === 'true') {
                    return false;
                }
                const style = window.getComputedStyle(cur);
                if (style.display === 'none' || style.visibility === 'hidden' || parseFloat(style.opacity || '1') <= 0.01) {
                    return false;
                }
                cur = cur.parentElement;
            }
            const rect = el.getBoundingClientRect();
            return rect.width > 0 || rect.height > 0;
        };

        const viewportWidth = window.innerWidth || 1280;
        const viewportHeight = window.innerHeight || 800;

        const selectorQuery = [
            'a', 'button', 'input', 'textarea', 'select',
            '[role="button"]', '[role="link"]', '[role="textbox"]',
            '[role="checkbox"]', '[role="radio"]', '[role="tab"]',
            '[role="menuitem"]', '[role="combobox"]', '[role="option"]',
            '[role="listbox"]', '[role="searchbox"]', '[role="switch"]',
            '[contenteditable="true"]', '[contenteditable=""]', '[contenteditable="plaintext-only"]',
            'summary'
        ].join(', ');

        const candidates = Array.from(document.querySelectorAll(selectorQuery));
        const inViewport = [];
        const offscreen = [];

        for (const el of candidates) {
            if (!isVisibleElement(el)) continue;
            const rect = el.getBoundingClientRect();
            const visibleInViewport = rect.bottom > 0 && rect.top < viewportHeight && rect.right > 0 && rect.left < viewportWidth;
            if (visibleInViewport) {
                inViewport.push(el);
            } else {
                offscreen.push(el);
            }
        }

        const ordered = inViewport.concat(offscreen).slice(0, \(max(1, limit)));
        const elements = [];

        for (let idx = 0; idx < ordered.length; idx++) {
            const el = ordered[idx];
            el.setAttribute('data-morph-idx', String(idx));

            const tag = el.tagName.toLowerCase();
            const type = (el.getAttribute('type') || '').toLowerCase();
            const role = (el.getAttribute('role') || '').trim();
            const text = (el.innerText || '').trim().replace(/\\s+/g, ' ').slice(0, 80);
            const placeholder = (el.getAttribute('placeholder') || '').trim();
            const ariaLabel = (el.getAttribute('aria-label') || '').trim();
            const titleAttr = (el.getAttribute('title') || '').trim().slice(0, 60);
            const tooltip = (el.getAttribute('data-tooltip') || '').trim().slice(0, 60);
            const ariaExpanded = el.getAttribute('aria-expanded');
            const ariaSelected = el.getAttribute('aria-selected');
            const ariaChecked = el.getAttribute('aria-checked');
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
            const tagLabel = tag + (type ? `[${type}]` : '') + (role && role !== tag ? `[role=${role}]` : '');
            const parts = [tagLabel];
            if (el.isContentEditable) {
                parts.push('contenteditable');
                const ceText = (el.innerText || el.textContent || '').trim().replace(/\\s+/g, ' ').slice(0, 60);
                if (ceText) parts.push(`value="${ceText}"`);
            } else if (text) {
                parts.push(`text="${text}"`);
            }

            let emittedChecked = false;
            if (tag === 'input' || tag === 'textarea' || tag === 'select') {
                if (type === 'checkbox' || type === 'radio') {
                    parts.push(`checked=${Boolean(el.checked)}`);
                    emittedChecked = true;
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
            if (titleAttr && titleAttr !== text && titleAttr !== ariaLabel) parts.push(`title="${titleAttr}"`);
            if (tooltip && tooltip !== text && tooltip !== ariaLabel && tooltip !== titleAttr) parts.push(`tooltip="${tooltip}"`);
            if (ariaExpanded !== null && ariaExpanded !== '') parts.push(`expanded=${ariaExpanded}`);
            if (ariaSelected !== null && ariaSelected !== '') parts.push(`selected=${ariaSelected}`);
            if (!emittedChecked && ariaChecked !== null && ariaChecked !== '') parts.push(`checked=${ariaChecked}`);
            if (name) parts.push(`name="${name}"`);
            if (id) parts.push(`#${id}`);
            if (el.disabled || el.getAttribute('aria-disabled') === 'true') parts.push('disabled');
            parts.push(`selector=${selector}`);

            elements.push(`[${idx}] ` + parts.join(' | '));
        }
        """
    }

    /// Extracts `[observation_id: obs-N]`, `location.href`, `document.title`, scroll metrics,
    /// `document.body.innerText`, and viewport-prioritized interactive elements with `data-morph-idx`
    /// selectors so the agent can click or type reliably across modern SPAs.
    public func readPage() async -> (ok: Bool, summary: String) {
        let js = """
        (() => {
            const title = document.title || '';
            const href = location.href || '';
            const root = document.body || document.documentElement;
            const bodyText = root ? ((root.innerText || root.textContent || '').trim()) : '';

            \(Self.indexedElementsJS(limit: 80))

            const scrollY = Math.round(window.scrollY || 0);
            const scrollHeight = Math.round(Math.max(
                (document.documentElement && document.documentElement.scrollHeight) || 0,
                (document.body && document.body.scrollHeight) || 0
            ));
            const canScrollDown = (scrollY + viewportHeight) < (scrollHeight - 4);
            const canScrollUp = scrollY > 4;

            return JSON.stringify({
                url: href,
                title,
                text: bodyText.slice(0, 3000),
                truncated: bodyText.length > 3000,
                textLength: bodyText.length,
                scrollY,
                viewportHeight: Math.round(viewportHeight),
                scrollHeight,
                canScrollDown,
                canScrollUp,
                elements,
                ...( (() => {
                    \(Self.signInDetectionJS(textVar: "bodyText"))
                    return { hasPasswordInput, hasEmailSignInInput, hasSignInCues, hasAuthenticatedCues };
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
            await recordPageObservation(url: url, includeElements: true)
            let title = (obj["title"] as? String) ?? (webView.title ?? "")
            let text = (obj["text"] as? String) ?? ""
            let truncated = (obj["truncated"] as? Bool) ?? false
            let textLength = (obj["textLength"] as? Int) ?? text.count
            let scrollY = (obj["scrollY"] as? Int) ?? 0
            let viewportHeight = (obj["viewportHeight"] as? Int) ?? 800
            let scrollHeight = (obj["scrollHeight"] as? Int) ?? viewportHeight
            let canScrollDown = (obj["canScrollDown"] as? Bool) ?? false
            let canScrollUp = (obj["canScrollUp"] as? Bool) ?? false
            let elements = (obj["elements"] as? [String]) ?? []
            let hasPasswordInput = (obj["hasPasswordInput"] as? Bool) ?? false
            let hasEmailSignInInput = (obj["hasEmailSignInInput"] as? Bool) ?? false
            let hasSignInCues = (obj["hasSignInCues"] as? Bool) ?? false
            let hasAuthenticatedCues = (obj["hasAuthenticatedCues"] as? Bool) ?? false

            setNeedsUserSignIn(evaluateNeedsUserSignIn(
                urlString: url,
                hasVisiblePasswordInput: hasPasswordInput,
                hasVisibleEmailSignInInput: hasEmailSignInInput,
                hasSignInCues: hasSignInCues,
                hasAuthenticatedCues: hasAuthenticatedCues,
                visibleTextLength: textLength
            ))

            var lines: [String] = ["[observation_id: \(currentObservationID)]"]
            if needsUserSignIn {
                lines.append(Self.signInGuidanceText)
            }
            lines.append(contentsOf: [
                "Title: \(title)",
                "URL: \(url)",
                "Scroll: Y=\(scrollY)px / total=\(scrollHeight)px (viewport=\(viewportHeight)px, canScrollDown=\(canScrollDown), canScrollUp=\(canScrollUp))",
                "",
                "Visible Text:",
                text.isEmpty ? "(empty)" : (truncated ? "\(text)\n... [truncated]" : text)
            ])

            if !elements.isEmpty {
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

    /// Waits for the DOM to become mutation-free for `idleMs` (capped at `maxMs`) using a `MutationObserver`
    /// on `document.documentElement` with a `requestAnimationFrame` / timer fallback.
    public func awaitDOMSettle(idleMs: Int = 120, maxMs: Int = 600) async {
        let clampedIdle = max(10, idleMs)
        let clampedMax = max(clampedIdle, maxMs)
        let script = """
        return await new Promise((resolve) => {
            const root = document.documentElement || document.body;
            if (!root) {
                resolve(true);
                return;
            }
            let settled = false;
            let idleTimer = null;
            let maxTimer = null;
            let observer = null;

            const finish = () => {
                if (settled) return;
                settled = true;
                if (idleTimer !== null) clearTimeout(idleTimer);
                if (maxTimer !== null) clearTimeout(maxTimer);
                if (observer) observer.disconnect();
                resolve(true);
            };

            const scheduleIdle = () => {
                if (idleTimer !== null) clearTimeout(idleTimer);
                idleTimer = setTimeout(finish, idleMs);
            };

            maxTimer = setTimeout(finish, maxMs);

            if (typeof MutationObserver === 'function') {
                observer = new MutationObserver(() => {
                    scheduleIdle();
                });
                observer.observe(root, {
                    childList: true,
                    subtree: true,
                    attributes: true,
                    characterData: true
                });
            }

            scheduleIdle();
            if (typeof requestAnimationFrame === 'function') {
                requestAnimationFrame(() => {
                    if (!settled && idleTimer === null) scheduleIdle();
                });
            }
        });
        """
        let maxFallbackMs = clampedMax + 150
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            var resumed = false
            let resumeOnce = {
                guard !resumed else { return }
                resumed = true
                continuation.resume()
            }
            let jsTask = Task { @MainActor [weak self] in
                guard let self else {
                    resumeOnce()
                    return
                }
                _ = try? await self.webView.callAsyncJavaScript(
                    script,
                    arguments: ["idleMs": clampedIdle, "maxMs": clampedMax],
                    in: nil,
                    contentWorld: .page
                )
                resumeOnce()
            }
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(maxFallbackMs))
                jsTask.cancel()
                resumeOnce()
            }
        }
    }

    /// Waits for any in-flight navigation triggered by an action, then lets DOM mutations settle adaptively.
    private func awaitPostActionSettle() async {
        if webView.isLoading {
            _ = await waitForCurrentNavigation(timeoutSeconds: 8.0)
        }
        await awaitDOMSettle(idleMs: 120, maxMs: 600)
        if webView.isLoading {
            _ = await waitForCurrentNavigation(timeoutSeconds: 8.0)
        }
    }

    /// Returns the top `limit` viewport-sorted `[idx]` interactive elements alongside `[observation_id: obs-N]`
    /// and a short visible text snippet, updating `lastReadObservationGeneration` so returned indices are immediately usable.
    public func readCompactElements(limit: Int = 25) async -> (observationID: String, snippet: String, elements: [String]) {
        let js = """
        (() => {
            const root = document.body || document.documentElement;
            const bodyText = root ? ((root.innerText || root.textContent || '').trim()) : '';
            const snippet = bodyText.replace(/\\s+/g, ' ').slice(0, 260);
            \(Self.indexedElementsJS(limit: limit))
            return JSON.stringify({ snippet, elements });
        })()
        """
        guard let raw = try? await webView.evaluateJavaScript(js) as? String,
              let data = raw.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return (currentObservationID, "", [])
        }
        await recordPageObservation(url: nil, includeElements: true)
        let snippet = (obj["snippet"] as? String) ?? ""
        let elements = (obj["elements"] as? [String]) ?? []
        return (currentObservationID, snippet, elements)
    }

    /// Captures concise post-action page feedback (URL, SPA route change detection, sign-in check,
    /// and a short visible-text snippet) so Muse can act without burning redundant `noca_observe` turns.
    private func collectPostActionFeedback(urlBefore: String, generationBefore: Int) async -> (url: String, title: String, snippet: String) {
        let js = """
        (() => {
            const url = location.href || '';
            const title = document.title || '';
            const root = document.body || document.documentElement;
            const bodyText = root ? ((root.innerText || root.textContent || '').trim()) : '';
            const snippet = bodyText.replace(/\\s+/g, ' ').slice(0, 260);
            \(Self.signInDetectionJS(textVar: "bodyText"))
            return JSON.stringify({
                url,
                title,
                snippet,
                textLength: bodyText.length,
                hasPasswordInput,
                hasEmailSignInInput,
                hasSignInCues,
                hasAuthenticatedCues
            });
        })()
        """

        guard let raw = try? await webView.evaluateJavaScript(js) as? String,
              let data = raw.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            let currentURL = webView.url?.absoluteString ?? urlBefore
            if !urlBefore.isEmpty && currentURL != urlBefore && observationGeneration == generationBefore {
                bumpObservationGeneration()
            }
            return (currentURL, webView.title ?? "", "")
        }

        let currentURL = (obj["url"] as? String) ?? (webView.url?.absoluteString ?? urlBefore)
        let title = (obj["title"] as? String) ?? (webView.title ?? "")
        let snippet = (obj["snippet"] as? String) ?? ""
        let textLength = (obj["textLength"] as? Int) ?? snippet.count
        let hasPasswordInput = (obj["hasPasswordInput"] as? Bool) ?? false
        let hasEmailSignInInput = (obj["hasEmailSignInInput"] as? Bool) ?? false
        let hasSignInCues = (obj["hasSignInCues"] as? Bool) ?? false
        let hasAuthenticatedCues = (obj["hasAuthenticatedCues"] as? Bool) ?? false

        if !urlBefore.isEmpty && currentURL != urlBefore && observationGeneration == generationBefore {
            bumpObservationGeneration()
        }

        needsUserSignIn = evaluateNeedsUserSignIn(
            urlString: currentURL,
            hasVisiblePasswordInput: hasPasswordInput,
            hasVisibleEmailSignInInput: hasEmailSignInInput,
            hasSignInCues: hasSignInCues,
            hasAuthenticatedCues: hasAuthenticatedCues,
            visibleTextLength: textLength
        )

        return (currentURL, title, snippet)
    }

    /// Clicks a matching CSS selector, `data-morph-idx`, or visible button/link text via JS and waits briefly for updates.
    /// Rejects stale `observationID` or stale `[idx]` targets after navigation without re-observation.
    public func click(target: String, observationID: String? = nil) async -> (ok: Bool, summary: String) {
        let trimmed = target.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return (false, "Click target cannot be empty.")
        }
        await checkAndBumpForSPAChange()
        if let staleError = validateObservationBinding(target: trimmed, observationID: observationID) {
            return (false, staleError)
        }

        let urlBefore = webView.url?.absoluteString ?? ""
        let generationBefore = observationGeneration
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
                    let cur = node;
                    while (cur && cur.nodeType === 1) {
                        if (cur.hasAttribute('hidden') || cur.getAttribute('aria-hidden') === 'true') return false;
                        const style = window.getComputedStyle(cur);
                        if (style.display === 'none' || style.visibility === 'hidden' || parseFloat(style.opacity || '1') <= 0.01) return false;
                        cur = cur.parentElement;
                    }
                    const rect = node.getBoundingClientRect();
                    return rect.width > 0 || rect.height > 0;
                };
                const candidates = Array.from(document.querySelectorAll(
                    'a, button, input[type="submit"], input[type="button"], input[type="checkbox"], input[type="radio"], [role="button"], [role="link"], [role="tab"], [role="menuitem"], [role="option"], [role="combobox"], [role="switch"], [role="checkbox"], [role="radio"], summary'
                )).filter(isVisible);
                const labelOf = (node) => ((node.innerText || node.value || node.getAttribute('aria-label') || node.getAttribute('title') || node.getAttribute('data-tooltip') || '').trim());

                el = candidates.find(node => labelOf(node).toLowerCase() === lower)
                  || candidates.find(node => labelOf(node).toLowerCase().includes(lower));
            }

            if (!el) {
                return JSON.stringify({ ok: false, error: `No element matching "${target}" found.` });
            }

            // Walk up to clickable ancestor when a nested <span>/<svg>/<path> is targeted.
            const clickableAncestor = el.closest('button, a, [role="button"], [role="menuitem"], [role="option"], [role="tab"], [role="checkbox"], [role="radio"], [role="switch"], summary');
            if (clickableAncestor && el.tagName.toLowerCase() !== 'input' && el.tagName.toLowerCase() !== 'textarea' && el.tagName.toLowerCase() !== 'select') {
                el = clickableAncestor;
            }

            if (el.disabled || el.getAttribute('aria-disabled') === 'true') {
                return JSON.stringify({ ok: false, error: `Element matching "${target}" is disabled.` });
            }

            el.scrollIntoView({ block: 'center', behavior: 'instant' });
            const rect = el.getBoundingClientRect();
            const cx = Math.round(rect.left + rect.width / 2);
            const cy = Math.round(rect.top + rect.height / 2);
            const desc = `${el.tagName.toLowerCase()}: ${(el.innerText || el.value || el.getAttribute('aria-label') || el.getAttribute('title') || target).trim().slice(0, 80)}`;

            const pointerBase = { bubbles: true, cancelable: true, clientX: cx, clientY: cy, pointerId: 1, pointerType: 'mouse', isPrimary: true };
            const mouseBase = { bubbles: true, cancelable: true, clientX: cx, clientY: cy, button: 0 };

            if (typeof PointerEvent === 'function') {
                el.dispatchEvent(new PointerEvent('pointerover', pointerBase));
                el.dispatchEvent(new PointerEvent('pointerdown', { ...pointerBase, buttons: 1 }));
            }
            el.dispatchEvent(new MouseEvent('mouseover', mouseBase));
            el.dispatchEvent(new MouseEvent('mousedown', { ...mouseBase, buttons: 1 }));
            if (typeof PointerEvent === 'function') {
                el.dispatchEvent(new PointerEvent('pointerup', { ...pointerBase, buttons: 0 }));
            }
            el.dispatchEvent(new MouseEvent('mouseup', { ...mouseBase, buttons: 0 }));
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

            // Wait adaptively for DOM mutations to settle (or navigation to finish).
            await awaitPostActionSettle()

            let feedback = await collectPostActionFeedback(urlBefore: urlBefore, generationBefore: generationBefore)
            let compact = await readCompactElements(limit: 25)
            await captureAutomaticSnapshot()

            let clicked = (obj["clicked"] as? String) ?? trimmed
            var lines: [String] = ["[observation_id: \(compact.observationID)]"]
            if needsUserSignIn {
                lines.append(Self.signInGuidanceText)
            }
            lines.append("Clicked \(clicked)")
            lines.append("Current URL: \(feedback.url)")
            lines.append("Title: \(feedback.title)")
            if !feedback.snippet.isEmpty {
                lines.append("Visible Snippet: \(feedback.snippet)")
            }
            if !compact.elements.isEmpty {
                lines.append("")
                lines.append("Interactive Elements:")
                lines.append(contentsOf: compact.elements)
            }
            return (true, lines.joined(separator: "\n"))
        } catch {
            return (false, "Failed to click '\(trimmed)': \(error.localizedDescription)")
        }
    }

    /// Focuses an input/textarea/contenteditable matching CSS selector/placeholder/label,
    /// inserts its value + dispatches `input`/`change` events, and optionally submits Enter/form.
    /// Rejects stale `observationID` or stale `[idx]` selectors after navigation without re-observation.
    public func typeText(selector: String, text: String, submit: Bool, observationID: String? = nil) async -> (ok: Bool, summary: String) {
        let trimmedSelector = selector.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedSelector.isEmpty else {
            return (false, "Selector cannot be empty.")
        }
        await checkAndBumpForSPAChange()
        if let staleError = validateObservationBinding(target: trimmedSelector, observationID: observationID) {
            return (false, staleError)
        }

        let urlBefore = webView.url?.absoluteString ?? ""
        let generationBefore = observationGeneration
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
                const inputs = Array.from(document.querySelectorAll(
                    'input, textarea, select, [contenteditable="true"], [contenteditable=""], [contenteditable="plaintext-only"], [role="textbox"], [role="combobox"], [role="searchbox"]'
                ));
                const matchesAttr = (node, exact) => {
                    const attrs = [
                        node.getAttribute('placeholder') || '',
                        node.getAttribute('aria-label') || '',
                        node.getAttribute('title') || '',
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
                el.dispatchEvent(new Event('input', { bubbles: true }));
                el.dispatchEvent(new Event('change', { bubbles: true }));
            } else if (el.isContentEditable) {
                // Select existing contents so execCommand('insertText') cleanly replaces text
                // inside rich editors (Gmail compose, ProseMirror, Draft.js, Slate).
                const selection = window.getSelection();
                if (selection) {
                    const range = document.createRange();
                    range.selectNodeContents(el);
                    selection.removeAllRanges();
                    selection.addRange(range);
                }
                let inserted = false;
                try {
                    inserted = document.execCommand('insertText', false, valueText);
                } catch (e) {}
                const currentContent = (el.innerText || el.textContent || '');
                if (!inserted || (valueText.length > 0 && currentContent.trim().length === 0)) {
                    el.textContent = valueText;
                }
                try {
                    el.dispatchEvent(new InputEvent('input', { bubbles: true, cancelable: true, inputType: 'insertText', data: valueText }));
                } catch (e) {
                    el.dispatchEvent(new Event('input', { bubbles: true }));
                }
                el.dispatchEvent(new Event('change', { bubbles: true }));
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
                el.dispatchEvent(new Event('input', { bubbles: true }));
                el.dispatchEvent(new Event('change', { bubbles: true }));
            }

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
                await awaitDOMSettle(idleMs: 120, maxMs: 600)
                if webView.isLoading {
                    _ = await waitForCurrentNavigation(timeoutSeconds: 8.0)
                }
            }

            let feedback = await collectPostActionFeedback(urlBefore: urlBefore, generationBefore: generationBefore)
            let compact = submit ? await readCompactElements(limit: 25) : nil
            await captureAutomaticSnapshot()

            let submitNote = submit ? " and submitted" : ""
            var lines: [String] = ["[observation_id: \(compact?.observationID ?? currentObservationID)]"]
            if needsUserSignIn {
                lines.append(Self.signInGuidanceText)
            }
            lines.append("Typed \(text.count) chars into '\(trimmedSelector)'\(submitNote).")
            lines.append("Current URL: \(feedback.url)")
            lines.append("Title: \(feedback.title)")
            if submit && !feedback.snippet.isEmpty {
                lines.append("Visible Snippet: \(feedback.snippet)")
            }
            if let compact, !compact.elements.isEmpty {
                lines.append("")
                lines.append("Interactive Elements:")
                lines.append(contentsOf: compact.elements)
            }
            return (true, lines.joined(separator: "\n"))
        } catch {
            return (false, "Failed to type into '\(trimmedSelector)': \(error.localizedDescription)")
        }
    }

    /// Scrolls the sandbox browser vertically by `deltaY` pixels.
    /// Falls back to scrolling the largest visible inner scrollable container when `window.scrollY` does not change.
    public func scroll(deltaY: Int, observationID: String? = nil) async -> (ok: Bool, summary: String) {
        await checkAndBumpForSPAChange()
        if let staleError = validateObservationBinding(target: "scroll", observationID: observationID) {
            return (false, staleError)
        }

        let js = """
        (() => {
            const deltaY = \(deltaY);
            const prevY = window.scrollY;
            window.scrollBy(0, deltaY);
            const afterY = window.scrollY;

            if (deltaY !== 0 && Math.round(afterY) === Math.round(prevY)) {
                const candidates = Array.from(document.querySelectorAll('main, [role="main"], section, article, div, ul, ol'));
                let best = null;
                let bestArea = 0;

                for (const el of candidates) {
                    const style = window.getComputedStyle(el);
                    const oy = style.overflowY;
                    if (oy !== 'auto' && oy !== 'scroll' && oy !== 'overlay') continue;
                    if (el.scrollHeight <= el.clientHeight + 4) continue;
                    const rect = el.getBoundingClientRect();
                    if (rect.width < 100 || rect.height < 100) continue;
                    const canMove = deltaY > 0
                        ? (el.scrollTop + el.clientHeight < el.scrollHeight - 2)
                        : (el.scrollTop > 2);
                    const area = rect.width * rect.height + (canMove ? 1_000_000_000 : 0);
                    if (area > bestArea) {
                        bestArea = area;
                        best = el;
                    }
                }

                if (best) {
                    best.scrollTop = best.scrollTop + deltaY;
                    const sy = Math.round(best.scrollTop);
                    const vh = Math.round(best.clientHeight);
                    const sh = Math.round(best.scrollHeight);
                    return JSON.stringify({
                        target: 'container',
                        scrollY: sy,
                        innerHeight: vh,
                        scrollHeight: sh,
                        canScrollDown: (sy + vh) < (sh - 4),
                        canScrollUp: sy > 4
                    });
                }
            }

            const sy = Math.round(window.scrollY);
            const vh = Math.round(window.innerHeight);
            const sh = Math.round(document.documentElement.scrollHeight);
            return JSON.stringify({
                target: 'window',
                scrollY: sy,
                innerHeight: vh,
                scrollHeight: sh,
                canScrollDown: (sy + vh) < (sh - 4),
                canScrollUp: sy > 4
            });
        })()
        """

        do {
            let raw = try await webView.evaluateJavaScript(js) as? String ?? "{}"
            let compact = await readCompactElements(limit: 25)
            await captureAutomaticSnapshot()
            guard let data = raw.data(using: .utf8),
                  let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                var fallback = "[observation_id: \(compact.observationID)]\nScrolled by \(deltaY)px."
                if !compact.elements.isEmpty {
                    fallback += "\n\nInteractive Elements:\n" + compact.elements.joined(separator: "\n")
                }
                return (true, fallback)
            }
            let scrollY = (obj["scrollY"] as? Int) ?? 0
            let innerHeight = (obj["innerHeight"] as? Int) ?? 0
            let scrollHeight = (obj["scrollHeight"] as? Int) ?? 0
            let canScrollDown = (obj["canScrollDown"] as? Bool) ?? false
            let canScrollUp = (obj["canScrollUp"] as? Bool) ?? false
            let target = (obj["target"] as? String) ?? "window"
            let containerNote = target == "container" ? ", target=inner_container" : ""
            var lines: [String] = [
                "[observation_id: \(compact.observationID)]",
                "Scrolled by \(deltaY)px (scrollY=\(scrollY), viewportHeight=\(innerHeight), pageHeight=\(scrollHeight), canScrollDown=\(canScrollDown), canScrollUp=\(canScrollUp)\(containerNote))."
            ]
            if !compact.snippet.isEmpty {
                lines.append("Visible Snippet: \(compact.snippet)")
            }
            if !compact.elements.isEmpty {
                lines.append("")
                lines.append("Interactive Elements:")
                lines.append(contentsOf: compact.elements)
            }
            return (true, lines.joined(separator: "\n"))
        } catch {
            return (false, "Failed to scroll: \(error.localizedDescription)")
        }
    }

    /// Dispatches a keyboard event (`Enter`, `Escape`, `Tab`, `Cmd+Enter`, `Ctrl+K`, `Alt+ArrowLeft`, `Shift+Tab`, etc.) to the focused element in the offscreen browser.
    public func pressKey(key: String, observationID: String? = nil) async -> (ok: Bool, summary: String) {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return (false, "Key cannot be empty.")
        }
        await checkAndBumpForSPAChange()
        if let staleError = validateObservationBinding(target: trimmed, observationID: observationID) {
            return (false, staleError)
        }

        let urlBefore = webView.url?.absoluteString ?? ""
        let generationBefore = observationGeneration
        let encodedKey = jsStringLiteral(trimmed)
        let js = """
        (() => {
            const rawKey = \(encodedKey);
            let shiftKey = false;
            let metaKey = false;
            let ctrlKey = false;
            let altKey = false;

            const parts = rawKey.split('+').map(p => p.trim()).filter(Boolean);
            let keyToken = rawKey;
            if (parts.length > 1) {
                keyToken = parts[parts.length - 1];
                for (let i = 0; i < parts.length - 1; i++) {
                    const mod = parts[i].toLowerCase();
                    if (mod === 'shift') shiftKey = true;
                    else if (mod === 'cmd' || mod === 'command' || mod === 'meta' || mod === 'super') metaKey = true;
                    else if (mod === 'ctrl' || mod === 'control') ctrlKey = true;
                    else if (mod === 'alt' || mod === 'opt' || mod === 'option') altKey = true;
                }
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
                metaKey,
                ctrlKey,
                altKey,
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
            const hasCommandModifier = metaKey || ctrlKey || altKey;

            if (downNotCanceled && !hasCommandModifier) {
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
                key: rawKey,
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

            await awaitPostActionSettle()
            let feedback = await collectPostActionFeedback(urlBefore: urlBefore, generationBefore: generationBefore)
            let compact = await readCompactElements(limit: 25)
            await captureAutomaticSnapshot()

            let keyName = (obj["key"] as? String) ?? trimmed
            let actionNote = (obj["actionNote"] as? String) ?? ""
            let suffix = actionNote.isEmpty ? "" : " (\(actionNote))"
            var lines: [String] = ["[observation_id: \(compact.observationID)]"]
            if needsUserSignIn {
                lines.append(Self.signInGuidanceText)
            }
            lines.append("Pressed key '\(keyName)'\(suffix).")
            lines.append("Current URL: \(feedback.url)")
            lines.append("Title: \(feedback.title)")
            if !feedback.snippet.isEmpty {
                lines.append("Visible Snippet: \(feedback.snippet)")
            }
            if !compact.elements.isEmpty {
                lines.append("")
                lines.append("Interactive Elements:")
                lines.append(contentsOf: compact.elements)
            }
            return (true, lines.joined(separator: "\n"))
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

    /// In-memory-only preview snapshot for the 1s Spotlight live preview poll:
    /// updates `lastSnapshotImage` directly with zero PNG encoding or disk writes on `@MainActor`.
    public func captureLivePreviewImage() async {
        guard !isShowingHomeScreen, shouldSuppressLivePreview?() != true else { return }
        let gen = sessionGeneration
        let config = WKSnapshotConfiguration()
        config.rect = webView.bounds
        config.afterScreenUpdates = false
        guard let image = try? await webView.takeSnapshot(configuration: config),
              gen == sessionGeneration,
              !isShowingHomeScreen else {
            return
        }
        lastSnapshotImage = image
        snapshotVersion += 1
        syncPublishedState()
    }

    /// Captures a downscaled JPEG (or PNG fallback) base64 screenshot of the Virtual Computer
    /// `WKWebView` for vision-grounded model turns. Encoding runs off `@MainActor`.
    public func captureVisionBase64(maxWidth: Int = 1024) async -> String? {
        guard !isShowingHomeScreen else { return nil }
        let gen = sessionGeneration
        let config = WKSnapshotConfiguration()
        config.rect = webView.bounds
        config.afterScreenUpdates = false
        guard let image = try? await webView.takeSnapshot(configuration: config),
              gen == sessionGeneration,
              !isShowingHomeScreen else {
            return nil
        }

        let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil)
        let fallbackTiff = cgImage == nil ? image.tiffRepresentation : nil
        let targetMaxWidth = max(128, maxWidth)

        let encoded: String? = await Task.detached(priority: .utility) {
            let sourceCG: CGImage?
            if let cgImage {
                sourceCG = cgImage
            } else if let fallbackTiff, let rep = NSBitmapImageRep(data: fallbackTiff) {
                sourceCG = rep.cgImage
            } else {
                sourceCG = nil
            }
            guard let sourceCG else { return nil }

            let finalCG: CGImage
            if sourceCG.width > targetMaxWidth, sourceCG.width > 0, sourceCG.height > 0 {
                let scale = Double(targetMaxWidth) / Double(sourceCG.width)
                let newWidth = targetMaxWidth
                let newHeight = max(1, Int((Double(sourceCG.height) * scale).rounded()))
                let colorSpace = CGColorSpaceCreateDeviceRGB()
                if let ctx = CGContext(
                    data: nil,
                    width: newWidth,
                    height: newHeight,
                    bitsPerComponent: 8,
                    bytesPerRow: 0,
                    space: colorSpace,
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                ) {
                    ctx.interpolationQuality = .high
                    ctx.draw(sourceCG, in: CGRect(x: 0, y: 0, width: newWidth, height: newHeight))
                    finalCG = ctx.makeImage() ?? sourceCG
                } else {
                    finalCG = sourceCG
                }
            } else {
                finalCG = sourceCG
            }

            let bitmap = NSBitmapImageRep(cgImage: finalCG)
            if let jpegData = bitmap.representation(using: .jpeg, properties: [.compressionFactor: 0.78]) {
                return jpegData.base64EncodedString()
            }
            if let pngData = bitmap.representation(using: .png, properties: [:]) {
                return pngData.base64EncodedString()
            }
            return nil
        }.value

        guard gen == sessionGeneration else { return nil }
        return encoded
    }

    /// Captures an offscreen PNG snapshot of the virtual `1280x800` browser viewport without opening any window.
    /// PNG encoding runs off `@MainActor` to avoid UI thread stutter.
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
            let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil)
            let fallbackTiff = cgImage == nil ? image.tiffRepresentation : nil

            let pngData: Data? = await Task.detached(priority: .utility) {
                if let cgImage {
                    return NSBitmapImageRep(cgImage: cgImage).representation(using: .png, properties: [:])
                }
                if let fallbackTiff, let bitmap = NSBitmapImageRep(data: fallbackTiff) {
                    return bitmap.representation(using: .png, properties: [:])
                }
                return nil
            }.value

            guard gen == sessionGeneration else {
                return .failure(CancellationError())
            }
            guard let pngData else {
                return .failure(NSError(
                    domain: "MorphSandboxBrowser",
                    code: -2,
                    userInfo: [NSLocalizedDescriptionKey: "Failed to encode sandbox browser snapshot as PNG."]
                ))
            }
            lastSnapshotImage = image
            snapshotVersion += 1
            onStateChange?()
            return .success(pngData)
        } catch {
            return .failure(error)
        }
    }

    /// Captures an offscreen snapshot after browser actions.
    /// By default (`blockingDiskWrite: false`), updates the in-memory preview fast and schedules any
    /// 1280×800 PNG disk write asynchronously off the critical tool-return path.
    /// Skipped while showing the Virtual Computer home screen so idle opens never pollute Spotlight previews.
    internal func captureAutomaticSnapshot(blockingDiskWrite: Bool = false) async {
        guard !isShowingHomeScreen else {
            syncPublishedState()
            return
        }
        if blockingDiskWrite {
            await performAutomaticSnapshotDiskWrite()
            return
        }
        await captureLivePreviewImage()
        guard snapshotURL != nil, shouldWriteAutomaticSnapshotToDisk?() == true else { return }
        let gen = sessionGeneration
        Task { @MainActor [weak self] in
            guard let self, gen == self.sessionGeneration, !self.isShowingHomeScreen else { return }
            await self.performAutomaticSnapshotDiskWrite()
        }
    }

    private func performAutomaticSnapshotDiskWrite() async {
        guard !isShowingHomeScreen, let outputURL = snapshotURL else {
            syncPublishedState()
            return
        }
        let gen = sessionGeneration
        let dataResult = await captureSnapshotData()
        guard gen == sessionGeneration, !isShowingHomeScreen else { return }
        if case .success(let pngData) = dataResult {
            let wrote = await Task.detached(priority: .utility) { () -> Bool in
                do {
                    try FileManager.default.createDirectory(
                        at: outputURL.deletingLastPathComponent(),
                        withIntermediateDirectories: true
                    )
                    try pngData.write(to: outputURL, options: .atomic)
                    return true
                } catch {
                    return false
                }
            }.value
            if wrote, gen == sessionGeneration {
                lastSnapshotPath = outputURL.path
            }
        }
        syncPublishedState()
    }

    /// Captures an offscreen PNG snapshot and writes it to `toPath` (defaults to `~/.morph/node/browser_snapshot.png`).
    public func captureSnapshot(toPath: String? = nil) async -> (ok: Bool, path: String?, summary: String) {
        let outputURL: URL
        if let custom = toPath?.trimmingCharacters(in: .whitespacesAndNewlines), !custom.isEmpty {
            do {
                outputURL = try MorphVirtualComputer.resolvePath(custom)
            } catch {
                return (false, nil, "Refused to write snapshot outside Morph's Virtual Computer jail (~/.morph/node/): \(error.localizedDescription)")
            }
        } else {
            outputURL = snapshotURL ?? MorphSandboxBrowser.defaultSnapshotURL
        }

        let dataResult = await captureSnapshotData()
        switch dataResult {
        case .failure(let error):
            return (false, nil, "Failed to capture sandbox browser snapshot: \(error.localizedDescription)")
        case .success(let pngData):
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
        currentURL = isShowingHomeScreen ? nil : webView.url?.absoluteString
        pageTitle = webView.title
        isBusy = webView.isLoading
        canGoBackState = webView.canGoBack
        canGoForwardState = webView.canGoForward
        onStateChange?()
    }

    // MARK: - Navigation Awaiting

    private func loadAndWait(url: URL, timeoutSeconds: TimeInterval) async -> Result<Void, Error> {
        await awaitNavigation(timeoutSeconds: timeoutSeconds) {
            if url.isFileURL {
                let jailRoot = MorphMiniComputer.nodeHomeURL().resolvingSymlinksInPath()
                webView.loadFileURL(url, allowingReadAccessTo: jailRoot)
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

    private static var cachedSSRFContentRuleList: WKContentRuleList?
    private var hasInstalledSSRFContentRuleList = false
    private var pendingSyntheticHTMLBaseURL: String?

    private func ensureSSRFContentRuleListInstalled() async {
        guard !hasInstalledSSRFContentRuleList else { return }
        if let cached = Self.cachedSSRFContentRuleList {
            userContentController.add(cached)
            hasInstalledSSRFContentRuleList = true
            return
        }
        let ssrfRulesJSON = """
        [
          {"trigger":{"url-filter":"^https?://localhost[:/?#]"},"action":{"type":"block"}},
          {"trigger":{"url-filter":"^https?://localhost$"},"action":{"type":"block"}},
          {"trigger":{"url-filter":"^https?://[^/]+\\\\.localhost[:/?#]"},"action":{"type":"block"}},
          {"trigger":{"url-filter":"^https?://[^/]+\\\\.local[:/?#]"},"action":{"type":"block"}},
          {"trigger":{"url-filter":"^https?://127\\\\."},"action":{"type":"block"}},
          {"trigger":{"url-filter":"^https?://10\\\\."},"action":{"type":"block"}},
          {"trigger":{"url-filter":"^https?://192\\\\.168\\\\."},"action":{"type":"block"}},
          {"trigger":{"url-filter":"^https?://169\\\\.254\\\\."},"action":{"type":"block"}},
          {"trigger":{"url-filter":"^https?://0\\\\."},"action":{"type":"block"}},
          {"trigger":{"url-filter":"^https?://172\\\\.1[6-9]\\\\."},"action":{"type":"block"}},
          {"trigger":{"url-filter":"^https?://172\\\\.2[0-9]\\\\."},"action":{"type":"block"}},
          {"trigger":{"url-filter":"^https?://172\\\\.3[01]\\\\."},"action":{"type":"block"}},
          {"trigger":{"url-filter":"^https?://100\\\\.6[4-9]\\\\."},"action":{"type":"block"}},
          {"trigger":{"url-filter":"^https?://100\\\\.[7-9][0-9]\\\\."},"action":{"type":"block"}},
          {"trigger":{"url-filter":"^https?://100\\\\.1[01][0-9]\\\\."},"action":{"type":"block"}},
          {"trigger":{"url-filter":"^https?://100\\\\.12[0-7]\\\\."},"action":{"type":"block"}},
          {"trigger":{"url-filter":"^https?://\\\\[::1\\\\]"},"action":{"type":"block"}},
          {"trigger":{"url-filter":"^https?://\\\\[::\\\\]"},"action":{"type":"block"}},
          {"trigger":{"url-filter":"^https?://\\\\[fc"},"action":{"type":"block"}},
          {"trigger":{"url-filter":"^https?://\\\\[fd"},"action":{"type":"block"}},
          {"trigger":{"url-filter":"^https?://\\\\[fe[89ab]"},"action":{"type":"block"}},
          {"trigger":{"url-filter":"^https?://\\\\[::ffff:"},"action":{"type":"block"}}
        ]
        """
        if let compiled = try? await WKContentRuleListStore.default().compileContentRuleList(
            forIdentifier: "morph-sandbox-ssrf-block-v3",
            encodedContentRuleList: ssrfRulesJSON
        ) {
            Self.cachedSSRFContentRuleList = compiled
            userContentController.add(compiled)
            hasInstalledSSRFContentRuleList = true
        }
    }

    // MARK: - WKNavigationDelegate

    internal static func isAllowedNavigationURL(_ url: URL?) -> Bool {
        guard let url else {
            return true
        }
        let scheme = url.scheme?.lowercased() ?? ""
        if scheme == "http" || scheme == "https" {
            return OSAutomationTools.validatePublicHTTPURL(url) == nil
        }
        guard scheme == "file" else {
            return true
        }
        if let host = url.host?.lowercased(), !host.isEmpty, host != "localhost" {
            return false
        }
        let filePath = url.path
        guard !filePath.isEmpty else {
            return false
        }
        return (try? MorphVirtualComputer.resolvePath(filePath)) != nil
    }

    public func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationAction: WKNavigationAction,
        decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void
    ) {
        if let syntheticBase = pendingSyntheticHTMLBaseURL,
           navigationAction.targetFrame?.isMainFrame == true,
           navigationAction.request.url?.absoluteString == syntheticBase {
            pendingSyntheticHTMLBaseURL = nil
            decisionHandler(.allow)
            return
        }
        guard Self.isAllowedNavigationURL(navigationAction.request.url) else {
            decisionHandler(.cancel)
            return
        }
        decisionHandler(.allow)
    }

    public func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        bumpObservationGeneration()
        if let urlStr = webView.url?.absoluteString, !urlStr.isEmpty, urlStr != "about:blank" {
            isShowingHomeScreen = false
        }
        needsUserSignIn = Self.isSignInHost(webView.url)
        syncPublishedState()
    }

    public func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        bumpObservationGeneration()
        let wasAwaitingNavigation = (navigationContinuation != nil)
        resolvePendingNavigation(with: .success(()))
        let onHome = isShowingHomeScreen
        Task { @MainActor [weak self] in
            await self?.flushPersistentStorage()
            if !wasAwaitingNavigation && !onHome {
                await self?.refreshSignInStateFromDOM()
                await self?.captureAutomaticSnapshot()
                self?.onDidFinishNonAwaitingNavigation?()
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
        bumpObservationGeneration()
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
            guard Self.isAllowedNavigationURL(navigationAction.request.url) else {
                return nil
            }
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
        const visibleEmailInputs = Array.from(document.querySelectorAll(
            'input[type="email"], input[name="identifier"], input[autocomplete="username"], input[autocomplete="email"]'
        )).filter(isVisibleSignInInput);
        const hasEmailSignInInput = visibleEmailInputs.length > 0;
        const authInputs = visiblePasswordInputs.concat(visibleEmailInputs);
        const formText = authInputs
            .map((el) => {
                const container = el.closest('form, main, [role="main"], section, dialog') || el.parentElement;
                return container ? (container.innerText || container.textContent || '') : '';
            })
            .join(' ');
        const lowerAuthText = ((document.title || '') + ' ' + formText).toLowerCase();
        const hasSignInCues = /\\b(sign in|log in|signin|login|enter your password|continue with google|use your google account|continue to gmail|email or phone)\\b/.test(lowerAuthText);
        const lowerBodyText = ((document.title || '') + ' ' + \(textVar)).toLowerCase();
        const hasAuthenticatedCues = /\\b(sign out|log out|logout)\\b/.test(lowerBodyText);
        """
    }

    private func evaluateNeedsUserSignIn(
        urlString: String,
        hasVisiblePasswordInput: Bool,
        hasVisibleEmailSignInInput: Bool = false,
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
        if hasVisibleEmailSignInInput && hasSignInCues && !hasAuthenticatedCues && visibleTextLength < 1500 {
            return true
        }
        return false
    }

    internal func refreshSignInStateFromDOM() async {
        if Self.isSignInHost(webView.url) {
            setNeedsUserSignIn(true)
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
                hasEmailSignInInput,
                hasSignInCues,
                hasAuthenticatedCues
            });
        })()
        """
        guard let raw = try? await webView.evaluateJavaScript(js) as? String,
              let data = raw.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            setNeedsUserSignIn(Self.isSignInHost(webView.url))
            return
        }
        let urlString = (obj["url"] as? String) ?? (webView.url?.absoluteString ?? "")
        let textLength = (obj["textLength"] as? Int) ?? 0
        let hasPasswordInput = (obj["hasPasswordInput"] as? Bool) ?? false
        let hasEmailSignInInput = (obj["hasEmailSignInInput"] as? Bool) ?? false
        let hasSignInCues = (obj["hasSignInCues"] as? Bool) ?? false
        let hasAuthenticatedCues = (obj["hasAuthenticatedCues"] as? Bool) ?? false
        setNeedsUserSignIn(evaluateNeedsUserSignIn(
            urlString: urlString,
            hasVisiblePasswordInput: hasPasswordInput,
            hasVisibleEmailSignInInput: hasEmailSignInInput,
            hasSignInCues: hasSignInCues,
            hasAuthenticatedCues: hasAuthenticatedCues,
            visibleTextLength: textLength
        ))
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

/// Morph's isolated, offscreen virtual browser (`1280x800` `WKWebView`).
/// Runs offscreen by default without stealing focus, and can temporarily attach to
/// the dedicated **Morph Virtual Computer** viewer window while preserving its
/// isolated persistent data store. Never opens or touches the user's real browser.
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

    public static func websiteDataStore(forAccountID accountID: UUID?) -> WKWebsiteDataStore {
        if MorphEnvironment.isTestingEnvironment {
            return .nonPersistent()
        }
        guard let accountID else {
            return defaultWebsiteDataStore()
        }
        return WKWebsiteDataStore(forIdentifier: accountID)
    }

    @Published public private(set) var currentURL: String?
    @Published public private(set) var pageTitle: String?
    @Published public private(set) var isBusy: Bool = false
    @Published public private(set) var estimatedProgress: Double = 0
    @Published public private(set) var canGoBackState: Bool = false
    @Published public private(set) var canGoForwardState: Bool = false
    @Published public private(set) var lastSnapshotImage: NSImage?
    @Published public private(set) var lastSnapshotPath: String?
    @Published public private(set) var snapshotVersion: Int = 0
    @Published public private(set) var isInteractiveWindowPresented: Bool = false
    @Published public private(set) var needsUserSignIn: Bool = false
    @Published public private(set) var isShowingHomeScreen: Bool = false

    /// Monotonic observation counter bumped on navigation commit/finish/reset so
    /// NOCA actions remain bound to the latest observed page state.
    @Published public private(set) var observationGeneration: Int = 0

    /// Current observation identifier (`obs-N`) returned by `open()` / `readPage()`
    /// and verified by `click()` / `typeText()`.
    public var currentObservationID: String {
        activeSession.currentObservationID
    }

    /// Optional live NOCA action ticker displayed in the Virtual Computer viewer chrome.
    @Published public var liveStatusText: String = ""

    /// Whether the virtual-computer viewer window (the live `WKWebView`
    /// detached from offscreen mode) is currently open for watching.
    @Published public private(set) var isVirtualComputerVisible: Bool = false
    /// Whether the Spotlight preview is refreshing on a live interval while
    /// the agent works (see `setLivePreviewEnabled(_:)`).
    @Published public private(set) var isLivePreviewActive: Bool = false
    /// True while waiting for the user to complete sign-in inside the isolated
    /// Morph Virtual Computer window.
    @Published public private(set) var isSignInHandoffPending: Bool = false
    /// The URL currently awaiting sign-in inside the isolated Virtual Computer, if any.
    @Published public private(set) var signInHandoffURLString: String?

    /// How often the Spotlight preview re-captures the virtual computer
    /// while live preview is enabled. Fast enough to follow the agent,
    /// slow enough to keep `takeSnapshot` off the hot path.
    public static let livePreviewInterval: TimeInterval = 0.5

    /// Optional callback invoked when `completeSignInHandoff()` confirms the user
    /// has signed in (`!needsUserSignIn`), used by `AgentRunner` to resume paused runs.
    public var onSignInCompleted: (@MainActor () -> Void)?

    public let defaultSession: MorphSandboxSession
    @Published public private(set) var activeAccountID: UUID?

    private static let savedWindowFrameDefaultsKey = "com.morph.virtualComputer.windowFrame"

    private var sessions: [String: MorphSandboxSession] = [:]
    private var accountSessions: [UUID: MorphSandboxSession] = [:]
    private var interactiveWindow: NSWindow?
    private var livePreviewTask: Task<Void, Never>?
    private var livePreviewRequested: Bool = false
    private var themeCancellable: AnyCancellable?

    public var activeSession: MorphSandboxSession {
        if let activeAccountID, let accountSession = accountSessions[activeAccountID] {
            return accountSession
        }
        return defaultSession
    }

    private var webView: WKWebView {
        activeSession.webView
    }

    public init(websiteDataStore: WKWebsiteDataStore = MorphSandboxBrowser.defaultWebsiteDataStore()) {
        self.defaultSession = MorphSandboxSession(
            sessionID: "default",
            websiteDataStore: websiteDataStore,
            snapshotURL: Self.defaultSnapshotURL
        )
        super.init()
        self.defaultSession.onStateChange = { [weak self] in
            guard let self, self.activeAccountID == nil else { return }
            self.syncFromActiveSession()
        }
        self.defaultSession.shouldSuppressLivePreview = { [weak self] in
            self?.isInteractiveWindowPresented ?? false
        }
        self.defaultSession.shouldWriteAutomaticSnapshotToDisk = { [weak self] in
            guard let self else { return false }
            return self.isLivePreviewActive || self.isVirtualComputerVisible
        }
        self.defaultSession.onDidFinishNonAwaitingNavigation = { [weak self] in
            Task { @MainActor [weak self] in
                await self?.syncProfileSignInFromCurrentPageIfNeeded()
            }
        }
        self.syncFromActiveSession()
    }

    public func setActiveAccount(_ accountID: UUID?) {
        guard activeAccountID != accountID else { return }
        if interactiveWindow != nil {
            dismissInteractiveWindow()
        }
        if let accountID, accountSessions[accountID] == nil {
            let session = MorphSandboxSession(
                sessionID: "account-\(accountID.uuidString)",
                websiteDataStore: Self.websiteDataStore(forAccountID: accountID),
                snapshotURL: Self.defaultSnapshotURL
            )
            session.onStateChange = { [weak self] in
                guard let self, self.activeAccountID == accountID else { return }
                self.syncFromActiveSession()
            }
            session.shouldSuppressLivePreview = { [weak self] in
                self?.isInteractiveWindowPresented ?? false
            }
            session.shouldWriteAutomaticSnapshotToDisk = { [weak self] in
                guard let self else { return false }
                return self.isLivePreviewActive || self.isVirtualComputerVisible
            }
            session.onDidFinishNonAwaitingNavigation = { [weak self] in
                Task { @MainActor [weak self] in
                    await self?.syncProfileSignInFromCurrentPageIfNeeded()
                }
            }
            accountSessions[accountID] = session
        }
        activeAccountID = accountID
        syncFromActiveSession()
    }

    // MARK: - Isolated Sub-Agent Sessions

    /// Creates a fresh isolated `MorphSandboxSession` with its own `WKWebView` and `observationGeneration`.
    public func createSession(
        id: String = UUID().uuidString,
        websiteDataStore: WKWebsiteDataStore = .nonPersistent()
    ) -> MorphSandboxSession {
        let session = MorphSandboxSession(sessionID: id, websiteDataStore: websiteDataStore, snapshotURL: nil)
        sessions[id] = session
        return session
    }

    /// Returns an existing isolated session for `id` or creates a new one.
    public func session(
        for id: String,
        websiteDataStore: WKWebsiteDataStore = .nonPersistent()
    ) -> MorphSandboxSession {
        if let existing = sessions[id] {
            return existing
        }
        return createSession(id: id, websiteDataStore: websiteDataStore)
    }

    /// Releases an isolated session created for a sub-agent.
    public func releaseSession(id: String) {
        sessions.removeValue(forKey: id)
    }

    public var activeSessionIDs: [String] {
        Array(sessions.keys).sorted()
    }

    private func syncFromActiveSession() {
        let session = activeSession
        currentURL = session.currentURL
        pageTitle = session.pageTitle
        isBusy = session.isBusy
        estimatedProgress = session.estimatedProgress
        canGoBackState = session.canGoBackState
        canGoForwardState = session.canGoForwardState
        lastSnapshotImage = session.lastSnapshotImage
        lastSnapshotPath = session.lastSnapshotPath
        snapshotVersion = session.snapshotVersion
        needsUserSignIn = session.needsUserSignIn
        isShowingHomeScreen = session.isShowingHomeScreen
        observationGeneration = session.observationGeneration
        interactiveWindow?.title = interactiveWindowTitle()
    }

    public var isUsingNonPersistentDataStore: Bool {
        activeSession.isUsingNonPersistentDataStore
    }

    public var isAttachedToWindow: Bool {
        activeSession.isAttachedToWindow
    }

    public var currentURLString: String? {
        activeSession.currentURLString
    }

    public var currentTitle: String? {
        activeSession.currentTitle
    }

    public var canGoBack: Bool {
        activeSession.canGoBack
    }

    public var canGoForward: Bool {
        activeSession.canGoForward
    }

    /// URL string formatted for the viewer address bar: empty on the home screen or `about:blank`.
    public var displayURLString: String {
        activeSession.displayURLString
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

    /// Clears transient preview state (snapshot image, URL, title, sign-in banner, live status)
    /// without wiping persistent cookies or storage. Safe to call on session reset / clear.
    public func clearPreview() {
        isBusy = false
        isSignInHandoffPending = false
        signInHandoffURLString = nil
        liveStatusText = ""
        activeSession.clearPreview()
    }

    private func reconcileLivePreview() {
        if livePreviewRequested, !MorphEnvironment.isTestingEnvironment, !isInteractiveWindowPresented, livePreviewTask == nil {
            isLivePreviewActive = true
            livePreviewTask = Task { [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(nanoseconds: UInt64(Self.livePreviewInterval * 1_000_000_000))
                    guard !Task.isCancelled, let self else { return }
                    if !self.isInteractiveWindowPresented {
                        await self.captureLivePreviewImage()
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
    /// supporting both Light and Dark appearance via `prefers-color-scheme`.
    public static let virtualComputerHomeHTML = """
    <!doctype html><html><head><meta charset="utf-8"><title>Morph Virtual Computer</title>
    <style>
    :root {
      color-scheme: light dark;
      --bg: #f5f5f7;
      --card: rgba(255, 255, 255, 0.72);
      --border: rgba(0, 0, 0, 0.08);
      --fg: #1d1d1f;
      --muted: #6e6e73;
      --pill-bg: rgba(0, 0, 0, 0.05);
    }
    @media (prefers-color-scheme: dark) {
      :root {
        --bg: #0c0c0e;
        --card: rgba(255, 255, 255, 0.045);
        --border: rgba(255, 255, 255, 0.09);
        --fg: #f5f5f7;
        --muted: #98989d;
        --pill-bg: rgba(255, 255, 255, 0.08);
      }
    }
    body {
      margin: 0;
      background: var(--bg);
      color: var(--fg);
      font-family: -apple-system, BlinkMacSystemFont, "SF Pro Text", Helvetica, Arial, sans-serif;
      display: flex;
      align-items: center;
      justify-content: center;
      height: 100vh;
      text-align: center;
      -webkit-font-smoothing: antialiased;
    }
    .box {
      max-width: 460px;
      padding: 40px 44px;
      border-radius: 20px;
      background: var(--card);
      border: 1px solid var(--border);
      box-shadow: 0 12px 36px rgba(0, 0, 0, 0.08);
    }
    .pill {
      display: inline-block;
      font-size: 11px;
      font-weight: 600;
      letter-spacing: 0.04em;
      text-transform: uppercase;
      padding: 4px 11px;
      border-radius: 999px;
      background: var(--pill-bg);
      color: var(--muted);
      margin-bottom: 18px;
    }
    h1 {
      font-family: -apple-system, BlinkMacSystemFont, "SF Pro Display", Helvetica, Arial, sans-serif;
      font-size: 24px;
      font-weight: 600;
      letter-spacing: -0.02em;
      margin: 0 0 12px;
    }
    p {
      color: var(--muted);
      font-size: 13.5px;
      line-height: 1.65;
      margin: 10px 0;
    }
    .meta {
      margin-top: 20px;
      padding-top: 16px;
      border-top: 1px solid var(--border);
      font-size: 12px;
    }
    code {
      color: var(--fg);
      font-family: ui-monospace, SFMono-Regular, Menlo, monospace;
      font-size: 11.5px;
    }
    </style></head>
    <body><div class="box">
    <div class="pill">Isolated Session</div>
    <h1>Morph Virtual Computer</h1>
    <p>Morph works here in its own private browser, terminal, and file system — keeping your Mac screen uninterrupted.</p>
    <p class="meta"><code>1280 &times; 800</code> &middot; isolated data store &middot; <code>~/.morph/node</code></p>
    </div></body></html>
    """

    /// Loads the virtual-computer home screen without polluting Spotlight preview snapshots.
    public func showVirtualComputerHome() {
        activeSession.markHomeScreen(true)
        Task { @MainActor [weak self] in
            guard let self else { return }
            _ = await self.loadHTML(Self.virtualComputerHomeHTML)
        }
    }

    /// Loads the virtual-computer home screen when the viewer is blank.
    private func showVirtualComputerHomeIfBlank() {
        let current = webView.url?.absoluteString ?? ""
        guard current.isEmpty || current == "about:blank" else { return }
        showVirtualComputerHome()
    }

    public func presentInteractiveWindow(initialURL: String? = nil) {
        let normalizedInitialURL = initialURL?.trimmingCharacters(in: .whitespacesAndNewlines)
        let hasInitialURL = (normalizedInitialURL?.isEmpty == false)
        let targetSpotlightFrame = MorphController.shared?.prepareForVirtualComputerViewer()

        if let existing = interactiveWindow {
            applyThemeAppearance(to: existing)
            if !MorphEnvironment.isTestingEnvironment,
               let spotlight = targetSpotlightFrame,
               Self.frameOverlapsSpotlight(existing.frame, spotlightFrame: spotlight) {
                let screen = existing.screen ?? NSScreen.main ?? NSScreen.screens.first
                let adjusted = Self.resolvedInitialViewerFrame(
                    visibleFrame: screen?.visibleFrame,
                    spotlightFrame: spotlight,
                    savedFrameString: NSStringFromRect(existing.frame),
                    screenFrame: screen?.frame
                )
                existing.setFrame(adjusted, display: true, animate: true)
            }
            if !MorphEnvironment.isTestingEnvironment {
                NSApp.activate(ignoringOtherApps: true)
                existing.makeKeyAndOrderFront(nil)
            }
            if let urlToOpen = normalizedInitialURL, hasInitialURL {
                Task { @MainActor [weak self] in
                    _ = await self?.open(urlString: urlToOpen)
                }
            } else {
                showVirtualComputerHomeIfBlank()
            }
            return
        }

        let styleMask: NSWindow.StyleMask = [.titled, .closable, .miniaturizable, .resizable]
        let windowFrame = resolvedInitialViewerFrame(spotlightFrameOverride: targetSpotlightFrame)
        let contentRect = NSWindow.contentRect(forFrameRect: windowFrame, styleMask: styleMask)
        let window = NSWindow(
            contentRect: contentRect,
            styleMask: styleMask,
            backing: .buffered,
            defer: false
        )
        window.setFrame(windowFrame, display: false)
        window.title = interactiveWindowTitle()
        window.isReleasedWhenClosed = false
        window.isOpaque = false
        window.backgroundColor = .clear
        window.minSize = NSSize(width: 640, height: 420)
        window.delegate = self
        applyThemeAppearance(to: window)

        let contentRoot = NSView(frame: NSRect(origin: .zero, size: contentRect.size))

        let headerView = VirtualComputerHeaderView(
            browser: self,
            theme: MorphTheme.shared,
            onBack: { [weak self] in _ = self?.webView.goBack() },
            onForward: { [weak self] in _ = self?.webView.goForward() },
            onReload: { [weak self] in _ = self?.webView.reload() },
            onHome: { [weak self] in self?.showVirtualComputerHome() },
            onNavigate: { [weak self] entered in
                Task { @MainActor [weak self] in
                    _ = await self?.open(urlString: entered)
                }
            },
            onDone: { [weak self] in self?.dismissInteractiveWindow() },
            onCompleteSignIn: { [weak self] in
                Task { @MainActor [weak self] in
                    _ = await self?.completeSignInHandoff()
                }
            }
        )
        let headerHost = NSHostingView(rootView: headerView)
        headerHost.translatesAutoresizingMaskIntoConstraints = false
        headerHost.sizingOptions = [.intrinsicContentSize]

        webView.removeFromSuperview()
        webView.translatesAutoresizingMaskIntoConstraints = false

        contentRoot.addSubview(headerHost)
        contentRoot.addSubview(webView)

        NSLayoutConstraint.activate([
            headerHost.topAnchor.constraint(equalTo: contentRoot.topAnchor),
            headerHost.leadingAnchor.constraint(equalTo: contentRoot.leadingAnchor),
            headerHost.trailingAnchor.constraint(equalTo: contentRoot.trailingAnchor),

            webView.topAnchor.constraint(equalTo: headerHost.bottomAnchor),
            webView.leadingAnchor.constraint(equalTo: contentRoot.leadingAnchor),
            webView.trailingAnchor.constraint(equalTo: contentRoot.trailingAnchor),
            webView.bottomAnchor.constraint(equalTo: contentRoot.bottomAnchor)
        ])

        window.contentView = contentRoot
        self.interactiveWindow = window
        self.isInteractiveWindowPresented = true
        self.isVirtualComputerVisible = true
        self.themeCancellable = MorphTheme.shared.$isDark
            .receive(on: RunLoop.main)
            .sink { [weak self, weak window] _ in
                guard let self, let window else { return }
                self.applyThemeAppearance(to: window)
            }
        reconcileLivePreview()

        if let urlToOpen = normalizedInitialURL, hasInitialURL {
            Task { @MainActor [weak self] in
                _ = await self?.open(urlString: urlToOpen)
            }
        } else {
            showVirtualComputerHomeIfBlank()
        }

        if !MorphEnvironment.isTestingEnvironment {
            contentRoot.wantsLayer = true
            window.alphaValue = 0.0
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)

            if let layer = contentRoot.layer {
                let timing = CAMediaTimingFunction(controlPoints: 0.22, 1.0, 0.36, 1.0)
                let scaleAnim = CABasicAnimation(keyPath: "transform.scale")
                scaleAnim.fromValue = 0.96
                scaleAnim.toValue = 1.0
                scaleAnim.duration = 0.22
                scaleAnim.timingFunction = timing

                let slideAnim = CABasicAnimation(keyPath: "transform.translation.y")
                slideAnim.fromValue = 14.0
                slideAnim.toValue = 0.0
                slideAnim.duration = 0.22
                slideAnim.timingFunction = timing

                layer.add(scaleAnim, forKey: "morphViewerScaleIn")
                layer.add(slideAnim, forKey: "morphViewerSlideIn")
            }

            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.20
                context.timingFunction = CAMediaTimingFunction(controlPoints: 0.22, 1.0, 0.36, 1.0)
                window.animator().alphaValue = 1.0
            }
        }
    }

    private func applyThemeAppearance(to window: NSWindow) {
        window.appearance = NSAppearance(named: MorphTheme.shared.isDark ? .darkAqua : .aqua)
    }

    private static func frameOverlapsSpotlight(
        _ candidate: NSRect,
        spotlightFrame: NSRect,
        verticalGap: CGFloat = 14.0
    ) -> Bool {
        let horizontallyOverlaps = candidate.maxX > spotlightFrame.minX && candidate.minX < spotlightFrame.maxX
        guard horizontallyOverlaps else { return false }
        let clearsBelow = candidate.maxY <= spotlightFrame.minY - verticalGap
        let clearsAbove = candidate.minY >= spotlightFrame.maxY + verticalGap
        return !clearsBelow && !clearsAbove
    }

    /// Resolves the outer window frame rect (including title bar) for the Virtual Computer viewer.
    /// Kept as a pure static helper so frame persistence and Spotlight clearance are directly testable.
    public static func resolvedInitialViewerFrame(
        visibleFrame: NSRect?,
        spotlightFrame: NSRect?,
        savedFrameString: String?,
        screenFrame: NSRect? = nil
    ) -> NSRect {
        let defaultSize = NSSize(width: 1080, height: 700)
        var preferredSize = defaultSize
        var preferredX: CGFloat?

        if let saved = savedFrameString {
            let parsed = NSRectFromString(saved)
            if parsed.width >= 640, parsed.height >= 420 {
                let isVisible: Bool
                if let visible = visibleFrame {
                    let overlap = visible.intersection(parsed)
                    isVisible = !overlap.isNull && overlap.width >= 200 && overlap.height >= 150
                } else {
                    isVisible = true
                }
                if isVisible {
                    if let spotlight = spotlightFrame, frameOverlapsSpotlight(parsed, spotlightFrame: spotlight) {
                        preferredSize = parsed.size
                        preferredX = parsed.minX
                    } else {
                        return parsed
                    }
                }
            }
        }
        guard let visible = visibleFrame else {
            return NSRect(origin: .zero, size: preferredSize)
        }
        let gap: CGFloat = 14.0
        let margin: CGFloat = 16.0
        let width = min(preferredSize.width, max(640, visible.width - 60))
        let targetMidX = screenFrame?.midX ?? visible.midX
        let rawX = preferredX ?? (targetMidX - (width / 2.0))
        let x = max(visible.minX + margin, min(rawX, visible.maxX - width - margin))

        let height: CGFloat
        let y: CGFloat
        if let spotlight = spotlightFrame {
            let spaceBelow = max(0, spotlight.minY - gap - (visible.minY + margin))
            let spaceAbove = max(0, (visible.maxY - margin) - (spotlight.maxY + gap))
            if spaceBelow >= 420 || spaceBelow >= spaceAbove {
                let maxBelow = max(420, spaceBelow)
                height = min(preferredSize.height, min(max(420, visible.height - 96.0), maxBelow))
                let belowSpotlight = spotlight.minY - gap - height
                y = max(visible.minY + margin, min(belowSpotlight, visible.maxY - height - margin))
            } else {
                let maxAbove = max(420, spaceAbove)
                height = min(preferredSize.height, min(max(420, visible.height - 96.0), maxAbove))
                let aboveSpotlight = spotlight.maxY + gap
                y = min(visible.maxY - margin - height, max(visible.minY + margin, aboveSpotlight))
            }
        } else {
            height = min(preferredSize.height, max(420, visible.height - 96.0))
            y = max(visible.minY + 24.0, visible.maxY - height - 76.0)
        }
        return NSRect(x: round(x), y: round(y), width: round(width), height: round(height))
    }

    private func resolvedInitialViewerFrame(spotlightFrameOverride: NSRect? = nil) -> NSRect {
        guard !MorphEnvironment.isTestingEnvironment else {
            return NSRect(origin: .zero, size: NSSize(width: 1080, height: 700))
        }
        let screen = NSScreen.main ?? NSScreen.screens.first
        let spotlightFrame: NSRect?
        if let override = spotlightFrameOverride {
            spotlightFrame = override
        } else if let spotlightPanel = MorphController.shared?.panel, spotlightPanel.isVisible {
            spotlightFrame = spotlightPanel.frame
        } else {
            spotlightFrame = nil
        }
        return Self.resolvedInitialViewerFrame(
            visibleFrame: screen?.visibleFrame,
            spotlightFrame: spotlightFrame,
            savedFrameString: UserDefaults.standard.string(forKey: Self.savedWindowFrameDefaultsKey),
            screenFrame: screen?.frame
        )
    }

    private func persistViewerFrameIfNeeded(_ window: NSWindow) {
        guard !MorphEnvironment.isTestingEnvironment, window === interactiveWindow else { return }
        UserDefaults.standard.set(NSStringFromRect(window.frame), forKey: Self.savedWindowFrameDefaultsKey)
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

    // MARK: - Isolated 1-Step Sign-In (strictly inside Morph Virtual Computer)

    /// Opens the current sign-in page directly inside Morph's isolated
    /// **Morph Virtual Computer** viewer window so cookies persist in Morph's
    /// isolated `WKWebsiteDataStore` in a single step — never opening or touching
    /// the user's host browser. Call `completeSignInHandoff()` when done.
    public func beginSignInHandoff() {
        guard let url = webView.url,
              url.scheme == "http" || url.scheme == "https" else { return }
        signInHandoffURLString = url.absoluteString
        isSignInHandoffPending = true
        presentInteractiveWindow(initialURL: nil)
    }

    public func beginProfileSignIn(url: URL) {
        guard url.scheme == "http" || url.scheme == "https" else { return }
        signInHandoffURLString = url.absoluteString
        isSignInHandoffPending = true
        presentInteractiveWindow(initialURL: url.absoluteString)
    }

    public func syncProfileSignInFromCurrentPageIfNeeded() async {
        guard MorphProfileStore.shared.pendingSignInAccountID != nil else { return }
        guard !needsUserSignIn,
              !isShowingHomeScreen,
              let url = webView.url,
              url.scheme == "https",
              !MorphSandboxSession.isSignInHost(url) else {
            return
        }
        let account = await extractSignedInAccountFromPage()
        MorphProfileStore.shared.completePendingBrowserSignIn(
            detectedEmail: account.email,
            detectedDisplayName: account.displayName
        )
        isSignInHandoffPending = false
        signInHandoffURLString = nil
    }

    private func extractSignedInAccountFromPage() async -> (email: String?, displayName: String?) {
        let js = """
        (() => {
            const emailRegex = /[a-zA-Z0-9._%+-]+@[a-zA-Z0-9.-]+\\.[a-zA-Z]{2,}/;
            const candidates = document.querySelectorAll('[aria-label*="@"], [data-email], [title*="@"]');
            for (const el of candidates) {
                const raw = el.getAttribute('data-email') || el.getAttribute('aria-label') || el.getAttribute('title') || '';
                const match = raw.match(emailRegex);
                if (match) {
                    let name = null;
                    const accountMatch = raw.match(/Google Account:\\s*([^(\\n]+?)\\s*\\(/i);
                    if (accountMatch && accountMatch[1]) {
                        name = accountMatch[1].trim();
                    }
                    return { email: match[0], displayName: name };
                }
            }
            return null;
        })();
        """
        guard let dict = try? await webView.evaluateJavaScript(js) as? [String: Any],
              let rawEmail = dict["email"] as? String,
              MorphProfileStore.isValidEmail(rawEmail) else {
            return (nil, nil)
        }
        let name = dict["displayName"] as? String
        return (rawEmail, name)
    }

    /// Finalizes the 1-step isolated sign-in inside the Morph Virtual Computer:
    /// flushes persistent cookies and re-checks sign-in state from the DOM.
    /// Returns whether the virtual computer now appears signed in.
    @discardableResult
    public func completeSignInHandoff() async -> Bool {
        isSignInHandoffPending = false
        signInHandoffURLString = nil
        await flushPersistentStorage()
        let session = activeSession
        await session.refreshSignInStateFromDOM()
        if !needsUserSignIn {
            await syncProfileSignInFromCurrentPageIfNeeded()
            await session.captureAutomaticSnapshot()
            onSignInCompleted?()
            return true
        }
        return false
    }

    public func windowDidMove(_ notification: Notification) {
        guard let window = notification.object as? NSWindow else { return }
        persistViewerFrameIfNeeded(window)
    }

    public func windowDidResize(_ notification: Notification) {
        guard let window = notification.object as? NSWindow else { return }
        persistViewerFrameIfNeeded(window)
    }

    public func windowWillClose(_ notification: Notification) {
        guard let closingWindow = notification.object as? NSWindow,
              closingWindow === interactiveWindow else { return }
        persistViewerFrameIfNeeded(closingWindow)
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
        themeCancellable = nil
        interactiveWindow = nil
        isInteractiveWindowPresented = false
        isVirtualComputerVisible = false
        MorphController.shared?.restorePreviewAfterVirtualComputerViewer()
        reconcileLivePreview()
        syncFromActiveSession()

        let closingSession = activeSession
        let onHome = isShowingHomeScreen
        Task { @MainActor [weak self] in
            await closingSession.flushPersistentStorage()
            await self?.syncProfileSignInFromCurrentPageIfNeeded()
            if MorphProfileStore.shared.pendingSignInAccountID != nil {
                MorphProfileStore.shared.cancelPendingBrowserSignIn()
            }
            if !onHome {
                await closingSession.refreshSignInStateFromDOM()
                await closingSession.captureAutomaticSnapshot()
            }
        }
    }

    private func interactiveWindowTitle() -> String {
        if !isShowingHomeScreen,
           let title = webView.title?.trimmingCharacters(in: .whitespacesAndNewlines),
           !title.isEmpty,
           title != "Morph Virtual Computer" {
            return "Morph Virtual Computer — \(title)"
        }
        return "Morph Virtual Computer"
    }

    // MARK: - Public Browser Actions (delegated to activeSession)

    public func open(urlString: String) async -> (ok: Bool, summary: String) {
        let resolvedURL = MorphProfileStore.applyActiveGoogleAccountIfNeeded(
            to: urlString,
            accountID: activeAccountID
        )
        return await activeSession.open(urlString: resolvedURL)
    }

    public func loadHTML(_ html: String, baseURL: URL? = nil) async -> (ok: Bool, summary: String) {
        await activeSession.loadHTML(html, baseURL: baseURL)
    }

    public func goBack() async -> (ok: Bool, summary: String) {
        await activeSession.goBack()
    }

    public func goForward() async -> (ok: Bool, summary: String) {
        await activeSession.goForward()
    }

    public func resetSession() async -> (ok: Bool, summary: String) {
        let result = await activeSession.resetSession()
        clearPreview()
        return result
    }

    public func evaluateJS(_ script: String) async throws -> Any? {
        try await activeSession.evaluateJS(script)
    }

    public func readPage() async -> (ok: Bool, summary: String) {
        await activeSession.readPage()
    }

    public func awaitDOMSettle(idleMs: Int = 120, maxMs: Int = 600) async {
        await activeSession.awaitDOMSettle(idleMs: idleMs, maxMs: maxMs)
    }

    public func readCompactElements(limit: Int = 25) async -> (observationID: String, snippet: String, elements: [String]) {
        await activeSession.readCompactElements(limit: limit)
    }

    public func click(target: String, observationID: String? = nil) async -> (ok: Bool, summary: String) {
        await activeSession.click(target: target, observationID: observationID)
    }

    public func typeText(selector: String, text: String, submit: Bool, observationID: String? = nil) async -> (ok: Bool, summary: String) {
        await activeSession.typeText(selector: selector, text: text, submit: submit, observationID: observationID)
    }

    public func scroll(deltaY: Int, observationID: String? = nil) async -> (ok: Bool, summary: String) {
        await activeSession.scroll(deltaY: deltaY, observationID: observationID)
    }

    public func pressKey(key: String, observationID: String? = nil) async -> (ok: Bool, summary: String) {
        await activeSession.pressKey(key: key, observationID: observationID)
    }

    public func wait(milliseconds: Int) async -> (ok: Bool, summary: String) {
        await activeSession.wait(milliseconds: milliseconds)
    }

    public func waitForLoad(timeoutSeconds: TimeInterval = 10.0) async -> (ok: Bool, summary: String) {
        await activeSession.waitForLoad(timeoutSeconds: timeoutSeconds)
    }

    public func captureLivePreviewImage() async {
        await activeSession.captureLivePreviewImage()
    }

    public func captureVisionBase64(maxWidth: Int = 1024) async -> String? {
        await activeSession.captureVisionBase64(maxWidth: maxWidth)
    }

    public func captureSnapshotData() async -> Result<Data, Error> {
        await activeSession.captureSnapshotData()
    }

    public func captureSnapshot(toPath: String? = nil) async -> (ok: Bool, path: String?, summary: String) {
        await activeSession.captureSnapshot(toPath: toPath)
    }

    public func flushPersistentStorage() async {
        await activeSession.flushPersistentStorage()
    }

    public static func isSignInHost(_ url: URL?) -> Bool {
        MorphSandboxSession.isSignInHost(url)
    }

    // MARK: - WKNavigationDelegate & WKUIDelegate Forwarding

    public func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationAction: WKNavigationAction,
        decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void
    ) {
        defaultSession.webView(webView, decidePolicyFor: navigationAction, decisionHandler: decisionHandler)
    }

    public func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        defaultSession.webView(webView, didCommit: navigation)
    }

    public func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        defaultSession.webView(webView, didFinish: navigation)
    }

    public func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        defaultSession.webView(webView, didFail: navigation, withError: error)
    }

    public func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        defaultSession.webView(webView, didFailProvisionalNavigation: navigation, withError: error)
    }

    public func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        defaultSession.webViewWebContentProcessDidTerminate(webView)
    }

    public func webView(
        _ webView: WKWebView,
        createWebViewWith configuration: WKWebViewConfiguration,
        for navigationAction: WKNavigationAction,
        windowFeatures: WKWindowFeatures
    ) -> WKWebView? {
        defaultSession.webView(webView, createWebViewWith: configuration, for: navigationAction, windowFeatures: windowFeatures)
    }

    public func webView(
        _ webView: WKWebView,
        runJavaScriptAlertPanelWithMessage message: String,
        initiatedByFrame frame: WKFrameInfo,
        completionHandler: @escaping @MainActor () -> Void
    ) {
        defaultSession.webView(webView, runJavaScriptAlertPanelWithMessage: message, initiatedByFrame: frame, completionHandler: completionHandler)
    }

    public func webView(
        _ webView: WKWebView,
        runJavaScriptConfirmPanelWithMessage message: String,
        initiatedByFrame frame: WKFrameInfo,
        completionHandler: @escaping @MainActor (Bool) -> Void
    ) {
        defaultSession.webView(webView, runJavaScriptConfirmPanelWithMessage: message, initiatedByFrame: frame, completionHandler: completionHandler)
    }

    public func webView(
        _ webView: WKWebView,
        runJavaScriptTextInputPanelWithPrompt prompt: String,
        defaultText: String?,
        initiatedByFrame frame: WKFrameInfo,
        completionHandler: @escaping @MainActor (String?) -> Void
    ) {
        defaultSession.webView(webView, runJavaScriptTextInputPanelWithPrompt: prompt, defaultText: defaultText, initiatedByFrame: frame, completionHandler: completionHandler)
    }
}

// MARK: - SwiftUI Virtual Computer Viewer Chrome

@MainActor
private struct VirtualComputerHeaderView: View {
    @ObservedObject var browser: MorphSandboxBrowser
    @ObservedObject var theme: MorphTheme

    let onBack: () -> Void
    let onForward: () -> Void
    let onReload: () -> Void
    let onHome: () -> Void
    let onNavigate: (String) -> Void
    let onDone: () -> Void
    let onCompleteSignIn: () -> Void

    @State private var urlDraft: String = ""
    @State private var isHoveringDone: Bool = false
    @FocusState private var isURLFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
            // Top bar: Morph icon + Virtual Computer + calm monochrome status pill + active Eye toggle
            HStack(spacing: 10) {
                HStack(spacing: 7) {
                    Image(systemName: "sparkles")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundColor(theme.textPrimary)

                    Text("Virtual Computer")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundColor(theme.textPrimary)

                    HStack(spacing: 5) {
                        if browser.isBusy {
                            ProgressView()
                                .controlSize(.mini)
                        } else {
                            Circle()
                                .fill(theme.textSecondary)
                                .frame(width: 5, height: 5)
                        }
                        Text(browser.isBusy ? "Working" : "Isolated")
                            .font(.system(size: 11, weight: .medium))
                    }
                    .foregroundColor(theme.badgeText)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(
                        Capsule(style: .continuous)
                            .fill(theme.badgeBackground)
                    )
                }

                Spacer(minLength: 8)

                HStack(spacing: 6) {
                    Button(action: onDone) {
                        Image(systemName: "eye.fill")
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundColor(theme.activePillText)
                            .frame(width: 28, height: 24)
                            .background(
                                Capsule(style: .continuous)
                                    .fill(theme.activePillBackground)
                            )
                    }
                    .buttonStyle(.plain)
                    .help("Minimize Virtual Computer")
                    .accessibilityLabel("Minimize Virtual Computer")
                    .accessibilityIdentifier("virtual-computer-eye-toggle")

                    Button(action: onDone) {
                        Image(systemName: "xmark")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundColor(isHoveringDone ? theme.textPrimary : theme.textSecondary)
                            .frame(width: 24, height: 24)
                            .background(
                                Circle()
                                    .fill(isHoveringDone ? theme.elevatedHoverBackground : Color.clear)
                            )
                    }
                    .buttonStyle(.plain)
                    .help("Close Virtual Computer")
                    .onHover { hovering in
                        withAnimation(.easeInOut(duration: 0.12)) {
                            isHoveringDone = hovering
                        }
                    }
                }
                .fixedSize()
            }
            .padding(.horizontal, 14)
            .padding(.top, 8)
            .padding(.bottom, 6)

            // Safari-style navigation bar: borderless < > Reload Home + centered URL pill
            HStack(spacing: 10) {
                HStack(spacing: 2) {
                    SafariToolbarButton(icon: "chevron.left", help: "Back", disabled: !browser.canGoBackState, theme: theme, action: onBack)
                    SafariToolbarButton(icon: "chevron.right", help: "Forward", disabled: !browser.canGoForwardState, theme: theme, action: onForward)
                    SafariToolbarButton(icon: "arrow.clockwise", help: "Reload", disabled: browser.isShowingHomeScreen, theme: theme, action: onReload)
                    SafariToolbarButton(icon: "house", help: "Virtual Computer Home", disabled: false, theme: theme, action: onHome)
                }

                Spacer(minLength: 8)

                // Unified centered Safari-style address pill
                HStack(spacing: 6) {
                    Image(systemName: browser.isShowingHomeScreen ? "desktopcomputer" : "lock.shield")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundColor(theme.textTertiary)

                    TextField("Search or enter website name", text: $urlDraft)
                        .textFieldStyle(.plain)
                        .font(.system(size: 12))
                        .foregroundColor(theme.textPrimary)
                        .multilineTextAlignment(isURLFocused ? .leading : .center)
                        .focused($isURLFocused)
                        .onSubmit {
                            let trimmed = urlDraft.trimmingCharacters(in: .whitespacesAndNewlines)
                            guard !trimmed.isEmpty else { return }
                            isURLFocused = false
                            onNavigate(trimmed)
                        }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 4.5)
                .frame(maxWidth: 480)
                .background(theme.surfaceInset)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(isURLFocused ? theme.focusRingBorder : theme.hairlineSubtle, lineWidth: 1)
                )

                Spacer(minLength: 8)

                // Balance leading controls so URL pill stays centered
                Color.clear
                    .frame(width: 110, height: 1)
            }
            .padding(.horizontal, 14)
            .padding(.bottom, 8)

            if !browser.liveStatusText.isEmpty {
                HStack(spacing: 6) {
                    if browser.isBusy {
                        ProgressView()
                            .controlSize(.mini)
                    } else {
                        Circle()
                            .fill(theme.textTertiary)
                            .frame(width: 5, height: 5)
                    }
                    Text(browser.liveStatusText)
                        .font(.system(size: 11))
                        .foregroundColor(theme.textSecondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Spacer()
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 6)
            }

            if browser.needsUserSignIn || browser.isSignInHandoffPending {
                HStack(spacing: 10) {
                    Image(systemName: "lock.shield")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundColor(theme.semanticWarning)
                    Text("Sign in inside Morph's isolated Virtual Computer — your session stays private.")
                        .font(.system(size: 11.5))
                        .foregroundColor(theme.textPrimary)
                        .lineLimit(1)
                    Spacer()
                    Button("Done Signing In", action: onCompleteSignIn)
                        .buttonStyle(.plain)
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundColor(theme.activePillText)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background(Capsule().fill(theme.activePillBackground))
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 7)
                .background(theme.cardBackground)
                .overlay(alignment: .top) {
                    Rectangle().fill(theme.hairlineSubtle).frame(height: 1)
                }
            }

            ZStack(alignment: .leading) {
                Rectangle()
                    .fill(theme.hairlineSubtle)
                    .frame(height: 1)
                if browser.isBusy {
                    GeometryReader { geo in
                        Rectangle()
                            .fill(theme.textPrimary.opacity(0.65))
                            .frame(width: max(24, geo.size.width * CGFloat(min(max(browser.estimatedProgress, 0.08), 1.0))), height: 2)
                            .animation(.easeOut(duration: 0.18), value: browser.estimatedProgress)
                    }
                    .frame(height: 2)
                }
            }
            .frame(height: browser.isBusy ? 2 : 1)
        }
        .background(
            ZStack {
                MorphVisualEffectBlur(
                    material: .popover,
                    blendingMode: .behindWindow,
                    isDark: theme.isDark
                )
                theme.islandSurfaceColor.opacity(theme.islandBlurOpacity)
                theme.islandTopSheen
            }
        )
        .onAppear {
            urlDraft = browser.displayURLString
        }
        .onChange(of: browser.currentURL) { _, _ in
            if !isURLFocused {
                urlDraft = browser.displayURLString
            }
        }
        .onChange(of: browser.isShowingHomeScreen) { _, _ in
            if !isURLFocused {
                urlDraft = browser.displayURLString
            }
        }
    }
}

private struct SafariToolbarButton: View {
    let icon: String
    let help: String
    let disabled: Bool
    @ObservedObject var theme: MorphTheme
    let action: () -> Void

    @State private var isHovering: Bool = false

    var body: some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 12, weight: .medium))
                .foregroundColor(disabled ? theme.textTertiary.opacity(0.6) : theme.textPrimary)
                .frame(width: 26, height: 24)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(isHovering && !disabled ? theme.elevatedHoverBackground : Color.clear)
                )
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .help(help)
        .onHover { hovering in
            withAnimation(.easeInOut(duration: 0.12)) {
                isHovering = hovering
            }
        }
    }
}
