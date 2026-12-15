import Foundation
import WebKit

/// Morph's isolated, offscreen virtual browser (`1280x800` `WKWebView`).
/// Never shown in a window and never steals focus from the user's live desktop.
@MainActor
public final class MorphSandboxBrowser: NSObject, WKNavigationDelegate, WKUIDelegate {
    public static let shared = MorphSandboxBrowser()

    private let webView: WKWebView
    private var navigationContinuation: CheckedContinuation<Result<Void, Error>, Never>?
    private var navigationTimeoutTask: Task<Void, Never>?
    private var lastDialogMessage: String?

    public init(websiteDataStore: WKWebsiteDataStore = .nonPersistent()) {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = websiteDataStore
        config.preferences.javaScriptCanOpenWindowsAutomatically = false
        self.webView = WKWebView(frame: CGRect(x: 0, y: 0, width: 1280, height: 800), configuration: config)
        self.webView.allowsBackForwardNavigationGestures = false
        super.init()
        self.webView.navigationDelegate = self
        self.webView.uiDelegate = self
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

        return await extractPageSummary(maxTextLength: 1500, fallbackURL: normalized)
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
        return await extractPageSummary(maxTextLength: 1500, fallbackURL: baseURL?.absoluteString ?? "about:blank")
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
        return await extractPageSummary(maxTextLength: 1500, fallbackURL: webView.url?.absoluteString ?? "about:blank")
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
        return await extractPageSummary(maxTextLength: 1500, fallbackURL: webView.url?.absoluteString ?? "about:blank")
    }

    /// Clears all cookies, cache, and storage in the sandbox browser's data store and resets to `about:blank`.
    public func resetSession() async -> (ok: Bool, summary: String) {
        lastDialogMessage = nil
        let dataStore = webView.configuration.websiteDataStore
        let allTypes = WKWebsiteDataStore.allWebsiteDataTypes()
        await dataStore.removeData(ofTypes: allTypes, modifiedSince: .distantPast)
        if let blank = URL(string: "about:blank") {
            _ = await loadAndWait(url: blank, timeoutSeconds: 5.0)
        }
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
            const text = root ? ((root.innerText || root.textContent || '').trim()) : '';
            return JSON.stringify({
                title,
                url: href,
                text: text.slice(0, \(maxTextLength)),
                truncated: text.length > \(maxTextLength)
            });
        })()
        """

        do {
            let raw = try await webView.evaluateJavaScript(js) as? String ?? "{}"
            guard let data = raw.data(using: .utf8),
                  let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                return (true, "Loaded \(webView.url?.absoluteString ?? fallbackURL)\nTitle: \(webView.title ?? "")")
            }
            let title = (obj["title"] as? String) ?? ""
            let finalURL = (obj["url"] as? String) ?? (webView.url?.absoluteString ?? fallbackURL)
            let text = (obj["text"] as? String) ?? ""
            let truncated = (obj["truncated"] as? Bool) ?? false
            let suffix = truncated ? "\n... [truncated]" : ""
            return (true, "Title: \(title)\nURL: \(finalURL)\n\nVisible Text:\n\(text)\(suffix)")
        } catch {
            let finalURL = webView.url?.absoluteString ?? fallbackURL
            let title = webView.title ?? ""
            return (true, "Loaded \(finalURL) (Title: \(title)), but failed to extract body text: \(error.localizedDescription)")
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
                elements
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
            let elements = (obj["elements"] as? [String]) ?? []

            var lines: [String] = [
                "Title: \(title)",
                "URL: \(url)",
                "",
                "Visible Text:",
                text.isEmpty ? "(empty)" : (truncated ? "\(text)\n... [truncated]" : text)
            ]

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
        guard let continuation = navigationContinuation else { return }
        navigationContinuation = nil
        continuation.resume(returning: result)
    }

    private func cancelPendingNavigation(with result: Result<Void, Error>) {
        guard navigationContinuation != nil else { return }
        resolvePendingNavigation(with: result)
    }

    // MARK: - WKNavigationDelegate

    public func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        resolvePendingNavigation(with: .success(()))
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
