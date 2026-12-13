import Foundation
import WebKit
import Cocoa
import Combine
import SwiftUI

@MainActor
public final class GoogleCalendarEngine: NSObject, ObservableObject, WKNavigationDelegate, WKUIDelegate, WKScriptMessageHandler {
    public static let shared = GoogleCalendarEngine()
    
    @Published public var isSyncing: Bool = false
    @Published public var isSignedIn: Bool = false
    @Published public var lastSyncDate: Date?
    @Published public var rawEvents: [CalendarEvent] = []
    @Published public var configuredUserEmail: String?
    @Published public var accountDisplayName: String?
    @Published public var accountAvatarURL: String?
    @Published public var isCalendarWindowVisible: Bool = false
    @Published public var currentURLString: String = "https://calendar.google.com/calendar/r"
    
    private var _webView: WKWebView?
    private var _authWebView: WKWebView?
    public var loadedWebView: WKWebView? { _webView }
    public var webView: WKWebView {
        if let existing = _webView { return existing }
        let created = createMainWebView()
        _webView = created
        return created
    }
    public var authWebView: WKWebView {
        if let existing = _authWebView { return existing }
        let created = createAuthWebView()
        _authWebView = created
        return created
    }
    private var calendarWindow: NSWindow?
    private var windowDelegate: CalendarWindowDelegate?
    private var syncTimer: AnyCancellable?
    
    private let kHandlerName = "morphCalendarBridge"
    private let kCalendarURL = "https://calendar.google.com/calendar/r"
    private let kCustomUserAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36"
    
    public override init() {
        super.init()
        setupPeriodicSync()
    }
    
    private func createMainWebView() -> WKWebView {
        let contentController = WKUserContentController()
        contentController.add(self, name: kHandlerName)
        
        // 1. Injected at Document Start: Chrome Stealth Fingerprint for Google
        let stealthScript = WKUserScript(
            source: chromeStealthJavaScript,
            injectionTime: .atDocumentStart,
            forMainFrameOnly: false
        )
        contentController.addUserScript(stealthScript)
        
        // 2. Injected at Document End: Google Calendar Event Observer & Extractor
        let extractorScript = WKUserScript(
            source: calendarExtractorJavaScript,
            injectionTime: .atDocumentEnd,
            forMainFrameOnly: false
        )
        contentController.addUserScript(extractorScript)
        
        let config = WKWebViewConfiguration()
        config.userContentController = contentController
        config.websiteDataStore = WKWebsiteDataStore.default() // Shared persistent cookie store with Google/YouTube
        
        let preferences = WKPreferences()
        preferences.javaScriptCanOpenWindowsAutomatically = true
        config.preferences = preferences
        
        let wv = WKWebView(frame: NSRect(x: 0, y: 0, width: 1080, height: 720), configuration: config)
        wv.customUserAgent = kCustomUserAgent
        wv.navigationDelegate = self
        wv.uiDelegate = self
        return wv
    }
    
    private func createAuthWebView() -> WKWebView {
        let authController = WKUserContentController()
        let stealthScript = WKUserScript(
            source: chromeStealthJavaScript,
            injectionTime: .atDocumentStart,
            forMainFrameOnly: false
        )
        authController.addUserScript(stealthScript)
        
        let authConfig = WKWebViewConfiguration()
        authConfig.userContentController = authController
        authConfig.websiteDataStore = WKWebsiteDataStore.nonPersistent()
        let prefs = WKPreferences()
        prefs.javaScriptCanOpenWindowsAutomatically = true
        authConfig.preferences = prefs
        
        let wv = WKWebView(frame: NSRect(x: 0, y: 0, width: 460, height: 480), configuration: authConfig)
        wv.customUserAgent = kCustomUserAgent
        wv.navigationDelegate = self
        wv.uiDelegate = self
        return wv
    }
    
    public func resetAndLoadAuthURL(_ url: URL) {
        let store = authWebView.configuration.websiteDataStore
        let types = WKWebsiteDataStore.allWebsiteDataTypes()
        store.removeData(ofTypes: types, modifiedSince: .distantPast) { [weak self] in
            DispatchQueue.main.async {
                self?.authWebView.load(URLRequest(url: url))
            }
        }
    }
    
    private func setupPeriodicSync() {
        // Automatically sync every 5 minutes (coalesced) only when signed in or window is visible
        syncTimer = Timer.publish(every: 300, tolerance: 60, on: .main, in: .common)
            .autoconnect()
            .sink { [weak self] _ in
                guard let self = self else { return }
                guard self._webView != nil, (self.isSignedIn || self.isCalendarWindowVisible) else { return }
                self.refresh()
            }
    }
    
    public func configureAccount(email: String) {
        let cleanEmail = email.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanEmail.isEmpty, cleanEmail.contains("@") else { return }
        
        if self.configuredUserEmail == cleanEmail && self.isSignedIn {
            return
        }
        
        self.configuredUserEmail = cleanEmail
        self.isSignedIn = true
        self.rawEvents = [] // Reset previous events for clean account fetch
        
        let escapedEmail = cleanEmail.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? cleanEmail
        let ssoURLString = "https://accounts.google.com/AccountChooser?Email=\(escapedEmail)&continue=https%3A%2F%2Fcalendar.google.com%2Fcalendar%2Fr"
        
        isSyncing = true
        if let url = URL(string: ssoURLString) {
            currentURLString = url.absoluteString
            webView.load(URLRequest(url: url))
        }
    }
    
    public func clearAccount() {
        self.configuredUserEmail = nil
        self.isSignedIn = false
        self.rawEvents = []
        self.isSyncing = false
    }
    
    public func refresh() {
        guard _webView != nil || isSignedIn || configuredUserEmail != nil || isCalendarWindowVisible else {
            return
        }
        isSyncing = true
        
        // First try triggering extraction directly if already on calendar page
        if let current = _webView?.url?.absoluteString, current.contains("calendar.google.com") {
            webView.evaluateJavaScript("if (typeof window.morphExtractCalendar === 'function') { window.morphExtractCalendar(); }") { [weak self] _, _ in
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                    self?.isSyncing = false
                }
            }
            return
        }
        
        if let email = configuredUserEmail, !email.isEmpty {
            let escapedEmail = email.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? email
            let ssoURLString = "https://accounts.google.com/AccountChooser?Email=\(escapedEmail)&continue=https%3A%2F%2Fcalendar.google.com%2Fcalendar%2Fr"
            if let url = URL(string: ssoURLString) {
                currentURLString = url.absoluteString
                webView.load(URLRequest(url: url))
                return
            }
        }
        
        if let url = URL(string: kCalendarURL) {
            currentURLString = url.absoluteString
            webView.load(URLRequest(url: url))
        }
    }
    
    public func loadGoogleSignIn(hintEmail: String? = nil) {
        openGoogleSignInInBrowser(hintEmail: hintEmail)
    }
    
    public func goBack() {
        if webView.canGoBack {
            webView.goBack()
        }
    }
    
    public func goForward() {
        if webView.canGoForward {
            webView.goForward()
        }
    }
    
    public func reload() {
        webView.reload()
    }
    
    public func clearCookiesAndCache() {
        let dataStore = WKWebsiteDataStore.default()
        let types = WKWebsiteDataStore.allWebsiteDataTypes()
        let dateFrom = Date(timeIntervalSince1970: 0)
        dataStore.removeData(ofTypes: types, modifiedSince: dateFrom) { [weak self] in
            DispatchQueue.main.async {
                self?.loadGoogleSignIn()
            }
        }
    }
    
    public func openGoogleSignInInBrowser(hintEmail: String? = nil) {
        let effectiveEmail = (hintEmail?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false)
            ? hintEmail?.trimmingCharacters(in: .whitespacesAndNewlines)
            : configuredUserEmail
        let signInURL: String
        if let email = effectiveEmail, !email.isEmpty {
            let escaped = email.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? email
            signInURL = "https://accounts.google.com/AccountChooser?Email=\(escaped)&continue=https%3A%2F%2Fcalendar.google.com%2Fcalendar%2Fr"
        } else {
            signInURL = "https://accounts.google.com/AccountChooser?continue=https%3A%2F%2Fcalendar.google.com%2Fcalendar%2Fr"
        }
        guard let url = URL(string: signInURL) else { return }
        openInSystemBrowser(url: url, activate: true)
    }
    
    public func openGoogleCalendarInBrowser() {
        let targetURLString: String
        if let email = configuredUserEmail?.trimmingCharacters(in: .whitespacesAndNewlines), !email.isEmpty {
            let escapedEmail = email.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? email
            targetURLString = "https://accounts.google.com/AccountChooser?Email=\(escapedEmail)&continue=https%3A%2F%2Fcalendar.google.com%2Fcalendar%2Fr"
        } else {
            targetURLString = "https://calendar.google.com/calendar/r"
        }
        guard let url = URL(string: targetURLString) else { return }
        openInSystemBrowser(url: url, activate: true)
    }
    
    private static var isTestingEnvironment: Bool {
        return MorphEnvironment.isTestingEnvironment
    }
    
    private func openInSystemBrowser(url: URL, activate: Bool = true) {
        // Never trigger external browser launches or AppleScripts during unit tests!
        guard !Self.isTestingEnvironment else { return }
        
        // Reuse existing browser tab if one is already open to decrease tab clutter
        if reuseExistingBrowserTabIfPossible(targetURL: url) {
            return
        }
        
        if let defaultBrowserAppURL = NSWorkspace.shared.urlForApplication(toOpen: url) {
            let config = NSWorkspace.OpenConfiguration()
            config.activates = activate
            NSWorkspace.shared.open([url], withApplicationAt: defaultBrowserAppURL, configuration: config, completionHandler: nil)
        } else {
            NSWorkspace.shared.open(url)
        }
    }
    
    @discardableResult
    private func reuseExistingBrowserTabIfPossible(targetURL: URL) -> Bool {
        // Check running Chromium browsers for existing Google Calendar / Accounts tabs and activate/reuse
        let chromiumApps: [(bundleId: String, appName: String)] = [
            ("com.google.Chrome", "Google Chrome"),
            ("company.thebrowser.Browser", "Arc"),
            ("com.brave.Browser", "Brave Browser"),
            ("com.microsoft.edgemac", "Microsoft Edge")
        ]
        for browser in chromiumApps where !NSRunningApplication.runningApplications(withBundleIdentifier: browser.bundleId).isEmpty {
            let script = """
            tell application "\(browser.appName)"
                repeat with w in windows
                    set tabIndex to 1
                    repeat with t in tabs of w
                        set theURL to (URL of t as text)
                        if theURL contains "calendar.google.com" or theURL contains "accounts.google.com" then
                            set URL of t to "\(targetURL.absoluteString)"
                            set active tab index of w to tabIndex
                            set index of w to 1
                            activate
                            return true
                        end if
                        set tabIndex to tabIndex + 1
                    end repeat
                end repeat
                return false
            end tell
            """
            if MorphAppleScriptRunner.runBoolean(script, timeout: 2.5) {
                return true
            }
        }
        
        // Check Safari for existing Google Calendar / Accounts tabs and activate/reuse
        if !NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.Safari").isEmpty {
            let safariScript = """
            tell application "Safari"
                repeat with w in windows
                    repeat with t in tabs of w
                        set theURL to (URL of t as text)
                        if theURL contains "calendar.google.com" or theURL contains "accounts.google.com" then
                            set URL of t to "\(targetURL.absoluteString)"
                            set current tab of w to t
                            set index of w to 1
                            activate
                            return true
                        end if
                    end repeat
                end repeat
                return false
            end tell
            """
            if MorphAppleScriptRunner.runBoolean(safariScript, timeout: 2.5) {
                return true
            }
        }
        
        return false
    }
    
    public var onOpenMeet: ((URL) -> Bool)?
    
    public func openMeet(link: String) {
        guard let url = URL(string: link) else { return }
        if let handler = onOpenMeet, handler(url) {
            return
        }
        NSWorkspace.shared.open(url)
    }
    
    // MARK: - Dedicated Calendar Window
    @discardableResult
    public func ensureCalendarWindow() -> NSWindow {
        if let win = calendarWindow {
            return win
        }
        let win = NSWindow(
            contentRect: NSRect(x: 120, y: 120, width: 1100, height: 760),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        win.title = "Google Calendar — Morph Engine"
        win.titlebarAppearsTransparent = false
        win.isReleasedWhenClosed = false
        win.backgroundColor = NSColor(red: 0.1, green: 0.1, blue: 0.1, alpha: 1.0)
        
        let delegate = CalendarWindowDelegate { [weak self] in
            self?.isCalendarWindowVisible = false
        }
        self.windowDelegate = delegate
        win.delegate = delegate
        
        let container = NSView(frame: NSRect(x: 0, y: 0, width: 1100, height: 760))
        container.autoresizingMask = [.width, .height]
        
        let toolbarHeight: CGFloat = 42
        let toolbarView = NSHostingView(rootView: CalendarWindowToolbarView(engine: self))
        toolbarView.frame = NSRect(x: 0, y: 760 - toolbarHeight, width: 1100, height: toolbarHeight)
        toolbarView.autoresizingMask = [.width, .minYMargin]
        
        self.webView.frame = NSRect(x: 0, y: 0, width: 1100, height: 760 - toolbarHeight)
        self.webView.autoresizingMask = [.width, .height]
        
        container.addSubview(toolbarView)
        
        win.contentView = container
        win.center()
        self.calendarWindow = win
        return win
    }
    
    public func showCalendarWindow() {
        // Embedded "Google Calendar — Morph Engine" window is disabled;
        // always open Google Calendar in the user's default browser instead.
        self.isCalendarWindowVisible = false
        if !Self.isTestingEnvironment {
            openGoogleCalendarInBrowser()
        }
    }
    
    public func hideCalendarWindow() {
        calendarWindow?.orderOut(nil)
        self.isCalendarWindowVisible = false
    }
    
    // MARK: - Navigation Delegate
    public func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        if let urlStr = webView.url?.absoluteString {
            self.currentURLString = urlStr
        }
        self.isSyncing = false
        // Trigger extraction after page load settles
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in
            self?.webView.evaluateJavaScript("if (typeof window.morphExtractCalendar === 'function') { window.morphExtractCalendar(); }")
        }
    }
    
    public func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        self.isSyncing = false
    }
    
    // MARK: - WKUIDelegate (Google OAuth Popups)
    public func webView(
        _ webView: WKWebView,
        createWebViewWith configuration: WKWebViewConfiguration,
        for navigationAction: WKNavigationAction,
        windowFeatures: WKWindowFeatures
    ) -> WKWebView? {
        if navigationAction.targetFrame == nil || !navigationAction.targetFrame!.isMainFrame {
            webView.load(navigationAction.request)
        }
        return nil
    }
    
    public func webViewDidClose(_ webView: WKWebView) {
        refresh()
    }
    
    // MARK: - Script Message Handler
    public func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.name == kHandlerName, let dict = message.body as? [String: Any] else { return }
        parseIncomingPayload(dict)
    }
    
    public func parseIncomingPayload(_ dict: [String: Any]) {
        let isOnCalendarHost = Self.isTestingEnvironment || (_webView?.url?.host?.contains("calendar.google.com") == true)
        if let signedIn = dict["isSignedIn"] as? Bool {
            self.isSignedIn = isOnCalendarHost && signedIn
        }
        
        if let emailFromPage = dict["accountEmail"] as? String, !emailFromPage.isEmpty {
            // Verify and track matched account email
            if self.configuredUserEmail == nil || isOnCalendarHost {
                self.configuredUserEmail = emailFromPage
            }
        }
        if let nameFromPage = dict["displayName"] as? String, !nameFromPage.isEmpty {
            self.accountDisplayName = nameFromPage
        }
        if let avatarFromPage = dict["avatarURL"] as? String, !avatarFromPage.isEmpty {
            self.accountAvatarURL = avatarFromPage
        }
        
        if let eventsArray = dict["events"] as? [[String: Any]] {
            self.rawEvents = Self.parseEvents(from: eventsArray, accountEmail: self.configuredUserEmail)
        }
        
        self.lastSyncDate = Date()
        self.isSyncing = false
    }
    
    public nonisolated static func parseEvents(from eventsArray: [[String: Any]], accountEmail: String?) -> [CalendarEvent] {
        var parsedList: [CalendarEvent] = []
        let now = Date()
        let cal = Calendar.current
        
        for item in eventsArray {
            guard let title = item["title"] as? String, !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
            let id = (item["id"] as? String) ?? UUID().uuidString
            let desc = (item["description"] as? String) ?? ""
            let meetLink = item["meetLink"] as? String
            let loc = item["location"] as? String
            let attendees = (item["attendees"] as? [String]) ?? []
            let isAllDay = (item["isAllDay"] as? Bool) ?? false
            
            var start = now.addingTimeInterval(3600)
            var end = start.addingTimeInterval(1800)
            
            if let startMs = item["startTimeMs"] as? Double, startMs > 0 {
                start = Date(timeIntervalSince1970: startMs / 1000.0)
            } else if let timeStr = item["timeText"] as? String, !timeStr.isEmpty {
                let df = DateFormatter()
                df.dateFormat = "h:mma"
                df.locale = Locale(identifier: "en_US_POSIX")
                let cleanTime = timeStr.replacingOccurrences(of: " ", with: "").uppercased()
                if let parsedTime = df.date(from: cleanTime) {
                    let comp = cal.dateComponents([.hour, .minute], from: parsedTime)
                    if let combined = cal.date(bySettingHour: comp.hour ?? 12, minute: comp.minute ?? 0, second: 0, of: now) {
                        start = combined
                    }
                }
            }
            
            if let endMs = item["endTimeMs"] as? Double, endMs > 0 {
                end = Date(timeIntervalSince1970: endMs / 1000.0)
            } else {
                end = start.addingTimeInterval(1800)
            }
            
            let event = CalendarEvent(
                id: id,
                title: title.trimmingCharacters(in: .whitespacesAndNewlines),
                description: desc,
                startTime: start,
                endTime: end,
                isAllDay: isAllDay,
                meetLink: meetLink,
                location: loc,
                attendees: attendees,
                accountEmail: accountEmail
            )
            parsedList.append(event)
        }
        
        return parsedList
    }
    
    // MARK: - Browser Session Sync (Chrome, Polar, Safari, Arc, Brave, Edge)
    
    public struct BrowserGoogleAccountInfo: Sendable, Equatable {
        public let email: String
        public let displayName: String?
        public let avatarURL: String?
        public let browserName: String
        public let isRunning: Bool
    }
    
    public struct BrowserGoogleSessionSnapshot: Sendable {
        public let email: String?
        public let displayName: String?
        public let avatarURL: String?
        public let events: [CalendarEvent]
        public let hasSignedInSession: Bool
        public let discoveredAccounts: [BrowserGoogleAccountInfo]
    }
    
    /// Discovers signed-in Google accounts from Chromium browser profiles on disk
    /// (Polar, Google Chrome, Arc, Brave, Microsoft Edge), prioritizing currently running browsers.
    public nonisolated static func discoverChromiumBrowserAccounts() -> [BrowserGoogleAccountInfo] {
        guard !MorphEnvironment.isTestingEnvironment else { return [] }
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let runningBundleIDs = Set(NSWorkspace.shared.runningApplications.compactMap { $0.bundleIdentifier })
        let runningNames = Set(NSWorkspace.shared.runningApplications.compactMap { $0.localizedName })
        
        let browserConfigs: [(name: String, basePath: String, bundleIDs: [String])] = [
            ("Polar", home + "/Library/Application Support/Polar", ["com.polar.Polar", "ai.polar.Polar", "com.electron.polar"]),
            ("Google Chrome", home + "/Library/Application Support/Google/Chrome", ["com.google.Chrome"]),
            ("Arc", home + "/Library/Application Support/Arc/User Data", ["company.thebrowser.Browser"]),
            ("Brave Browser", home + "/Library/Application Support/BraveSoftware/Brave-Browser", ["com.brave.Browser"]),
            ("Microsoft Edge", home + "/Library/Application Support/Microsoft Edge", ["com.microsoft.edgemac"])
        ]
        
        var collected: [BrowserGoogleAccountInfo] = []
        var seenEmails = Set<String>()
        
        func appendAccount(email: String?, displayName: String?, avatarURL: String?, browserName: String, isRunning: Bool) {
            guard let raw = email?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
                  !raw.isEmpty, raw.contains("@"), !seenEmails.contains(raw) else { return }
            seenEmails.insert(raw)
            let cleanName = displayName?.trimmingCharacters(in: .whitespacesAndNewlines)
            let cleanAvatar = avatarURL?.trimmingCharacters(in: .whitespacesAndNewlines)
            collected.append(BrowserGoogleAccountInfo(
                email: raw,
                displayName: (cleanName?.isEmpty == false) ? cleanName : nil,
                avatarURL: (cleanAvatar?.isEmpty == false) ? cleanAvatar : nil,
                browserName: browserName,
                isRunning: isRunning
            ))
        }
        
        // Sort so running browsers are inspected first
        let sortedConfigs = browserConfigs.sorted { lhs, rhs in
            let lhsRunning = lhs.bundleIDs.contains(where: { runningBundleIDs.contains($0) }) || runningNames.contains(lhs.name)
            let rhsRunning = rhs.bundleIDs.contains(where: { runningBundleIDs.contains($0) }) || runningNames.contains(rhs.name)
            return lhsRunning && !rhsRunning
        }
        
        let fm = FileManager.default
        for config in sortedConfigs {
            guard fm.fileExists(atPath: config.basePath) else { continue }
            let isRunning = config.bundleIDs.contains(where: { runningBundleIDs.contains($0) }) || runningNames.contains(config.name)
            
            // 1. Check Preferences -> account_info across Default and Profile * folders
            if let entries = try? fm.contentsOfDirectory(atPath: config.basePath) {
                let profileFolders = entries.filter { $0 == "Default" || $0.hasPrefix("Profile ") }.sorted()
                for folder in profileFolders {
                    let prefsPath = (config.basePath as NSString).appendingPathComponent("\(folder)/Preferences")
                    if let data = try? Data(contentsOf: URL(fileURLWithPath: prefsPath)),
                       let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                       let accountInfo = json["account_info"] as? [[String: Any]] {
                        for info in accountInfo {
                            appendAccount(
                                email: info["email"] as? String,
                                displayName: (info["full_name"] as? String) ?? (info["given_name"] as? String),
                                avatarURL: info["picture_url"] as? String,
                                browserName: config.name,
                                isRunning: isRunning
                            )
                        }
                    }
                }
            }
            
            // 2. Check Local State -> profile.info_cache
            let localStatePath = (config.basePath as NSString).appendingPathComponent("Local State")
            if let data = try? Data(contentsOf: URL(fileURLWithPath: localStatePath)),
               let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let profileDict = json["profile"] as? [String: Any],
               let infoCache = profileDict["info_cache"] as? [String: Any] {
                for (_, value) in infoCache {
                    guard let info = value as? [String: Any] else { continue }
                    let email = info["user_name"] as? String
                    let name = (info["gaia_name"] as? String) ?? (info["name"] as? String)
                    let avatar = info["last_downloaded_gaia_picture_url_with_size"] as? String
                    appendAccount(email: email, displayName: name, avatarURL: avatar, browserName: config.name, isRunning: isRunning)
                }
            }
        }
        
        return collected
    }
    
    /// Inspects open browser tabs (Chrome, Arc, Brave, Edge, Safari) and Chromium disk profiles (including Polar)
    /// to detect a signed-in Google session, extract account metadata & Calendar DOM events, and update engine state.
    @discardableResult
    public func syncFromBrowserSession(allowDiskProfileDiscovery: Bool = true) async -> BrowserGoogleSessionSnapshot {
        guard !Self.isTestingEnvironment else {
            return BrowserGoogleSessionSnapshot(email: nil, displayName: nil, avatarURL: nil, events: [], hasSignedInSession: false, discoveredAccounts: [])
        }
        
        let currentConfiguredEmail = self.configuredUserEmail
        
        let snapshot: BrowserGoogleSessionSnapshot = await Task.detached(priority: .utility) {
            let discoveredAccounts = Self.discoverChromiumBrowserAccounts()
            
            let tabExtractJS = """
            (function(){try{var h=window.location.hostname||'';var isCal=h.indexOf('calendar.google.com')!==-1;var isGoogle=isCal||h.indexOf('myaccount.google.com')!==-1||h.indexOf('mail.google.com')!==-1||h.indexOf('music.youtube.com')!==-1;if(!isGoogle)return JSON.stringify({signedIn:false});var hasLogin=!!document.querySelector('a[href*="ServiceLogin"],a[href*="accounts.google.com/signin"]');var signedIn=!hasLogin;var email=null,name=null,avatar=null;var els=document.querySelectorAll('a[href*="SignOutOptions"],[data-email],a[aria-label*="@"],div[aria-label*="@"],button#avatar-btn,img#avatar-btn');for(var i=0;i<els.length;i++){var el=els[i];var lbl=(el.getAttribute('aria-label')||el.getAttribute('data-email')||'');var em=lbl.match(/[a-zA-Z0-9._%+-]+@[a-zA-Z0-9.-]+\\.[a-zA-Z]{2,}/);if(em&&!email)email=em[0];var nm=lbl.match(/Google Account:\\s*([^(\\n]+)/i);if(nm&&nm[1]&&!name)name=nm[1].trim();var img=el.tagName==='IMG'?el:el.querySelector('img');if(img&&img.src&&!avatar)avatar=img.src;if(email&&avatar)break;}if(!email&&window.ytcfg&&typeof window.ytcfg.get==='function'){var ye=window.ytcfg.get('USER_EMAIL');if(ye&&ye.indexOf('@')!==-1)email=ye;}if(!email&&document.title){var tm=document.title.match(/[a-zA-Z0-9._%+-]+@[a-zA-Z0-9.-]+\\.[a-zA-Z]{2,}/);if(tm)email=tm[0];}var evts=[];if(isCal&&signedIn){var nodes=document.querySelectorAll('[data-eventid],[data-event-chip],[data-eventchip],[role="button"][data-date],div[data-key],.N4D8Eb');for(var j=0;j<Math.min(nodes.length,60);j++){var n=nodes[j];var txt=(n.innerText||n.textContent||'').trim();var aria=(n.getAttribute('aria-label')||'').trim();if(!txt&&!aria)continue;var id=n.getAttribute('data-eventid')||n.getAttribute('data-key')||('evt_'+j);var title='',timeText='',desc='';if(aria&&aria.indexOf(',')!==-1){var parts=aria.split(',').map(function(s){return s.trim();});if(/\\d{1,2}(:\\d{2})?\\s*(am|pm)/i.test(parts[0])){timeText=parts[0];title=parts[1]||parts[0];}else{title=parts[0];for(var p=1;p<parts.length;p++){if(/\\d{1,2}(:\\d{2})?\\s*(am|pm)/i.test(parts[p])){timeText=parts[p];break;}}}desc=parts.slice(2).join(' • ');}if(!title&&txt){var lines=txt.split('\\n').map(function(s){return s.trim();}).filter(Boolean);title=lines[0]||'';if(lines.length>1){if(/\\d{1,2}(:\\d{2})?\\s*(am|pm)/i.test(lines[0])){timeText=lines[0];title=lines[1]||lines[0];}else if(/\\d{1,2}(:\\d{2})?\\s*(am|pm)/i.test(lines[1])){timeText=lines[1];}}}if(!title||title.length<2)continue;var meet=null;var ml=n.querySelector('a[href*="meet.google.com"]');if(ml)meet=ml.href;evts.push({id:id,title:title,timeText:timeText,description:desc,meetLink:meet});}}return JSON.stringify({signedIn:signedIn,accountEmail:email,displayName:name,avatarURL:avatar,events:evts});}catch(e){return JSON.stringify({signedIn:false});}})()
            """
            
            var tabSignedIn = false
            var tabEmail: String? = nil
            var tabName: String? = nil
            var tabAvatar: String? = nil
            var tabEvents: [CalendarEvent] = []
            
            func extractEmailFromText(_ text: String) -> String? {
                let pattern = "[a-zA-Z0-9._%+-]+@[a-zA-Z0-9.-]+\\.[a-zA-Z]{2,}"
                guard let regex = try? NSRegularExpression(pattern: pattern),
                      let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
                      let range = Range(match.range, in: text) else {
                    return nil
                }
                return String(text[range]).lowercased()
            }
            
            func parseTabPayload(_ rawJSON: String) -> Bool {
                guard let data = rawJSON.data(using: .utf8),
                      let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                      let signedIn = dict["signedIn"] as? Bool, signedIn else {
                    return false
                }
                tabSignedIn = true
                if let em = (dict["accountEmail"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
                   !em.isEmpty, em.contains("@") {
                    tabEmail = em
                }
                if let nm = (dict["displayName"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                   !nm.isEmpty {
                    tabName = nm
                }
                if let av = (dict["avatarURL"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                   !av.isEmpty {
                    tabAvatar = av
                }
                if let eventsArr = dict["events"] as? [[String: Any]], !eventsArr.isEmpty {
                    tabEvents = Self.parseEvents(from: eventsArr, accountEmail: tabEmail ?? currentConfiguredEmail)
                }
                return true
            }
            
            let runningBrowsers: [(bundleId: String, appName: String)] = [
                ("com.google.Chrome", "Google Chrome"),
                ("company.thebrowser.Browser", "Arc"),
                ("com.brave.Browser", "Brave Browser"),
                ("com.microsoft.edgemac", "Microsoft Edge")
            ].filter { !NSRunningApplication.runningApplications(withBundleIdentifier: $0.bundleId).isEmpty }
            
            let escapedJS = tabExtractJS.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
            
            for browser in runningBrowsers {
                let metaScript = """
                tell application "\(browser.appName)"
                    repeat with w in windows
                        repeat with t in tabs of w
                            set u to (URL of t as text)
                            if u contains "calendar.google.com" or u contains "myaccount.google.com" or u contains "mail.google.com" or u contains "music.youtube.com" then
                                set ttl to (title of t as text)
                                set jsRes to ""
                                try
                                    set jsRes to execute t javascript "\(escapedJS)"
                                end try
                                return u & "|||" & ttl & "|||" & jsRes
                            end if
                        end repeat
                    end repeat
                    return ""
                end tell
                """
                if let output = MorphAppleScriptRunner.run(metaScript, timeout: 2.5), !output.isEmpty {
                    let parts = output.components(separatedBy: "|||")
                    let tabURL = parts.count > 0 ? parts[0] : ""
                    let tabTitle = parts.count > 1 ? parts[1] : ""
                    let jsRes = parts.count > 2 ? parts[2] : ""
                    
                    if !jsRes.isEmpty, parseTabPayload(jsRes) {
                        if tabEmail == nil {
                            tabEmail = extractEmailFromText(tabTitle) ?? extractEmailFromText(tabURL)
                        }
                        break
                    } else if tabURL.contains("calendar.google.com") || tabURL.contains("myaccount.google.com") || tabURL.contains("mail.google.com") {
                        // Tab landed on authenticated Google surface even if JS from Apple Events is disabled
                        if let em = extractEmailFromText(tabTitle) ?? extractEmailFromText(tabURL) {
                            tabSignedIn = true
                            tabEmail = em
                            break
                        }
                    }
                }
            }
            
            if !tabSignedIn && !NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.Safari").isEmpty {
                let safariScript = """
                tell application "Safari"
                    repeat with w in windows
                        repeat with t in tabs of w
                            set u to (URL of t as text)
                            if u contains "calendar.google.com" or u contains "myaccount.google.com" or u contains "mail.google.com" or u contains "music.youtube.com" then
                                set ttl to (name of t as text)
                                set jsRes to ""
                                try
                                    set jsRes to do JavaScript "\(escapedJS)" in t
                                end try
                                return u & "|||" & ttl & "|||" & jsRes
                            end if
                        end repeat
                    end repeat
                    return ""
                end tell
                """
                if let output = MorphAppleScriptRunner.run(safariScript, timeout: 2.5), !output.isEmpty {
                    let parts = output.components(separatedBy: "|||")
                    let tabURL = parts.count > 0 ? parts[0] : ""
                    let tabTitle = parts.count > 1 ? parts[1] : ""
                    let jsRes = parts.count > 2 ? parts[2] : ""
                    
                    if !jsRes.isEmpty, parseTabPayload(jsRes) {
                        if tabEmail == nil {
                            tabEmail = extractEmailFromText(tabTitle) ?? extractEmailFromText(tabURL)
                        }
                    } else if tabURL.contains("calendar.google.com") || tabURL.contains("myaccount.google.com") || tabURL.contains("mail.google.com") {
                        if let em = extractEmailFromText(tabTitle) ?? extractEmailFromText(tabURL) {
                            tabSignedIn = true
                            tabEmail = em
                        }
                    }
                }
            }
            
            // Merge tab metadata with disk-discovered Chromium profiles (e.g. Polar / Chrome / Arc / Brave / Edge)
            var resolvedEmail = tabEmail
            var resolvedName = tabName
            var resolvedAvatar = tabAvatar
            
            if let em = resolvedEmail, let matchingDisk = discoveredAccounts.first(where: { $0.email == em }) {
                if resolvedName == nil { resolvedName = matchingDisk.displayName }
                if resolvedAvatar == nil { resolvedAvatar = matchingDisk.avatarURL }
            } else if resolvedEmail == nil, allowDiskProfileDiscovery {
                // Prefer an account from a currently running browser (e.g. Polar/Chrome/Arc), else first discovered
                let preferred = discoveredAccounts.first(where: { $0.isRunning }) ?? discoveredAccounts.first
                if let preferred {
                    resolvedEmail = preferred.email
                    if resolvedName == nil { resolvedName = preferred.displayName }
                    if resolvedAvatar == nil { resolvedAvatar = preferred.avatarURL }
                }
            }
            
            let hasSession = tabSignedIn || (allowDiskProfileDiscovery && resolvedEmail != nil)
            return BrowserGoogleSessionSnapshot(
                email: resolvedEmail,
                displayName: resolvedName,
                avatarURL: resolvedAvatar,
                events: tabEvents,
                hasSignedInSession: hasSession,
                discoveredAccounts: discoveredAccounts
            )
        }.value
        
        if snapshot.hasSignedInSession {
            if let email = snapshot.email, !email.isEmpty {
                if self.configuredUserEmail == nil {
                    self.configuredUserEmail = email
                }
            }
            if let name = snapshot.displayName, !name.isEmpty {
                self.accountDisplayName = name
            }
            if let avatar = snapshot.avatarURL, !avatar.isEmpty {
                self.accountAvatarURL = avatar
            }
            if !snapshot.events.isEmpty {
                self.rawEvents = snapshot.events
            }
            self.isSignedIn = true
            self.lastSyncDate = Date()
        }
        
        return snapshot
    }
    
    // MARK: - Chrome Stealth Fingerprint Script (Injected at .atDocumentStart)
    // Satisfies Google Botguard checks on accounts.google.com before any scripts run
    private var chromeStealthJavaScript: String {
        return """
        (function() {
            // 1. Emulate standard window.chrome namespace
            if (!window.chrome) {
                window.chrome = {
                    app: {
                        isInstalled: false,
                        InstallState: { DISABLED: 'disabled', INSTALLED: 'installed', NOT_INSTALLED: 'not_installed' },
                        RunningState: { CANNOT_RUN: 'cannot_run', READY_TO_RUN: 'ready_to_run', RUNNING: 'running' }
                    },
                    runtime: {
                        OnInstalledReason: {},
                        OnRestartRequiredReason: {},
                        PlatformArch: { ARM: 'arm', X86_64: 'x86_64' },
                        PlatformNaclArch: {},
                        PlatformOs: { MAC: 'mac' },
                        RequestUpdateCheckStatus: {}
                    },
                    loadTimes: function() {
                        return {
                            requestTime: performance.now() / 1000,
                            startLoadTime: performance.now() / 1000,
                            commitLoadTime: performance.now() / 1000,
                            finishDocumentLoadTime: performance.now() / 1000,
                            firstPaintTime: performance.now() / 1000,
                            finishLoadTime: performance.now() / 1000,
                            wasFetchedViaSpdy: true,
                            wasNpnNegotiated: true,
                            npnNegotiatedProtocol: 'h2',
                            wasAlternateProtocolAvailable: false,
                            connectionInfo: 'h2'
                        };
                    },
                    csi: function() {
                        return {
                            startE: Date.now(),
                            onloadT: Date.now(),
                            pageT: performance.now(),
                            tran: 15
                        };
                    }
                };
            }
            
            // 2. Set vendor to 'Google Inc.'
            try {
                Object.defineProperty(navigator, 'vendor', {
                    get: function() { return 'Google Inc.'; },
                    configurable: true
                });
            } catch(e) {}
            
            // 3. Ensure webdriver is false (not automated)
            try {
                Object.defineProperty(navigator, 'webdriver', {
                    get: function() { return false; },
                    configurable: true
                });
            } catch(e) {}
            
            // 4. Emulate navigator.userAgentData client hints
            try {
                if (!navigator.userAgentData) {
                    Object.defineProperty(navigator, 'userAgentData', {
                        get: function() {
                            return {
                                brands: [
                                    { brand: 'Chromium', version: '131' },
                                    { brand: 'Google Chrome', version: '131' },
                                    { brand: 'Not_A Brand', version: '24' }
                                ],
                                mobile: false,
                                platform: 'macOS',
                                getHighEntropyValues: function(hints) {
                                    return Promise.resolve({
                                        architecture: 'arm',
                                        bitness: '64',
                                        brands: [
                                            { brand: 'Chromium', version: '131' },
                                            { brand: 'Google Chrome', version: '131' },
                                            { brand: 'Not_A Brand', version: '24' }
                                        ],
                                        mobile: false,
                                        model: '',
                                        platform: 'macOS',
                                        platformVersion: '15.0.0',
                                        uaFullVersion: '131.0.6778.86'
                                    });
                                }
                            };
                        },
                        configurable: true
                    });
                }
            } catch(e) {}
            
            // 5. Emulate standard Chrome plugins
            try {
                if (!navigator.plugins || navigator.plugins.length === 0) {
                    var fakePlugins = [
                        { name: 'Chrome PDF Plugin', filename: 'internal-pdf-viewer', description: 'Portable Document Format' },
                        { name: 'Chrome PDF Viewer', filename: 'mhjfbmdgcfjbbpaeojofohoefgiehjai', description: '' }
                    ];
                    fakePlugins.item = function(i) { return this[i]; };
                    fakePlugins.namedItem = function(name) {
                        for (var i = 0; i < this.length; i++) {
                            if (this[i].name === name) return this[i];
                        }
                        return null;
                    };
                    fakePlugins.refresh = function() {};
                    Object.defineProperty(navigator, 'plugins', {
                        get: function() { return fakePlugins; },
                        configurable: true
                    });
                }
            } catch(e) {}
        })();
        """
    }
    
    // MARK: - Comprehensive Calendar Extractor Script
    private var calendarExtractorJavaScript: String {
        return """
        (function() {
            window.morphExtractCalendar = function() {
                try {
                    var events = [];
                    var isOnCalendar = window.location.hostname === 'calendar.google.com';
                    var signedIn = isOnCalendar && !document.querySelector('a[href*="ServiceLogin"], a[href*="accounts.google.com/signin"]');
                    
                    // Detect active Google Account email, display name, and avatar from DOM
                    var accountEmail = null;
                    var displayName = null;
                    var avatarURL = null;
                    var accountEl = document.querySelector('a[href*="SignOutOptions"], [data-email], a[aria-label*="@"], div[aria-label*="@"]');
                    if (accountEl) {
                        var label = accountEl.getAttribute('aria-label') || accountEl.getAttribute('data-email') || '';
                        var emailMatch = label.match(/[a-zA-Z0-9._%+-]+@[a-zA-Z0-9.-]+\\\\.[a-zA-Z]{2,}/);
                        if (emailMatch) accountEmail = emailMatch[0];
                        var nameMatch = label.match(/Google Account:\\s*([^(\\n]+)/i);
                        if (nameMatch && nameMatch[1]) displayName = nameMatch[1].trim();
                        var imgEl = accountEl.querySelector('img');
                        if (imgEl && imgEl.src) avatarURL = imgEl.src;
                    }
                    
                    // 1. Check for modern Google Calendar event elements
                    var eventElements = document.querySelectorAll('[data-eventid], [data-event-chip], [data-eventchip], [role="button"][data-date], div[data-key], .N4D8Eb');
                    
                    for (var i = 0; i < Math.min(eventElements.length, 60); i++) {
                        var el = eventElements[i];
                        var text = (el.innerText || el.textContent || '').trim();
                        var ariaLabel = (el.getAttribute('aria-label') || '').trim();
                        
                        if (!text && !ariaLabel) continue;
                        
                        var eventId = el.getAttribute('data-eventid') || el.getAttribute('data-key') || ('evt_' + i);
                        var title = '';
                        var timeText = '';
                        var description = '';
                        
                        // Parse from aria-label if available (Google Calendar accessibility standard)
                        if (ariaLabel && ariaLabel.includes(',')) {
                            var parts = ariaLabel.split(',').map(function(s) { return s.trim(); });
                            // Typically: "Title, Time, Status" or "Time, Title"
                            if (/\\\\d{1,2}(:\\\\d{2})?\\\\s*(am|pm)/i.test(parts[0])) {
                                timeText = parts[0];
                                title = parts[1] || parts[0];
                            } else {
                                title = parts[0];
                                for (var p = 1; p < parts.length; p++) {
                                    if (/\\\\d{1,2}(:\\\\d{2})?\\\\s*(am|pm)/i.test(parts[p])) {
                                        timeText = parts[p];
                                        break;
                                    }
                                }
                            }
                            description = parts.slice(2).join(' • ');
                        }
                        
                        if (!title && text) {
                            var lines = text.split('\\\\n').map(function(s) { return s.trim(); }).filter(Boolean);
                            title = lines[0];
                            if (lines.length > 1) {
                                if (/\\\\d{1,2}(:\\\\d{2})?\\\\s*(am|pm)/i.test(lines[0])) {
                                    timeText = lines[0];
                                    title = lines[1] || lines[0];
                                } else if (/\\\\d{1,2}(:\\\\d{2})?\\\\s*(am|pm)/i.test(lines[1])) {
                                    timeText = lines[1];
                                }
                            }
                            description = lines.slice(2).join(' • ');
                        }
                        
                        if (!title || title.length < 2) continue;
                        
                        // Extract Google Meet link if present
                        var meetLink = null;
                        var meetEl = el.querySelector('a[href*="meet.google.com"]');
                        if (meetEl) {
                            meetLink = meetEl.href;
                        }
                        
                        events.push({
                            id: eventId,
                            title: title,
                            description: description,
                            timeText: timeText,
                            meetLink: meetLink,
                            location: meetLink ? 'Google Meet' : null,
                            isAllDay: timeText === ''
                        });
                    }
                    
                    // 2. Fallback: Parse Agenda / Schedule view rows if present
                    if (events.length === 0) {
                        var agendaRows = document.querySelectorAll('[role="row"], .g-event, [data-row-index]');
                        for (var j = 0; j < Math.min(agendaRows.length, 30); j++) {
                            var r = agendaRows[j];
                            var rText = (r.innerText || r.textContent || '').trim();
                            if (rText && rText.length > 3) {
                                var rParts = rText.split('\\\\n').filter(Boolean);
                                events.push({
                                    id: 'agenda_' + j,
                                    title: rParts[rParts.length > 1 ? 1 : 0],
                                    timeText: rParts[0],
                                    description: rParts.slice(2).join(' • ')
                                });
                            }
                        }
                    }
                    
                    window.webkit.messageHandlers.\(kHandlerName).postMessage({
                        isSignedIn: signedIn,
                        accountEmail: accountEmail,
                        displayName: displayName,
                        avatarURL: avatarURL,
                        events: events
                    });
                } catch(e) {}
            };
            
            // Watch for DOM changes in calendar view
            var observer = new MutationObserver(function() {
                if (window._morphExtractTimer) clearTimeout(window._morphExtractTimer);
                window._morphExtractTimer = setTimeout(window.morphExtractCalendar, 1500);
            });
            observer.observe(document.body || document.documentElement, { childList: true, subtree: true });
            
            setTimeout(window.morphExtractCalendar, 2000);
        })();
        """
    }
}

// Window delegate to track when the calendar window is closed
private final class CalendarWindowDelegate: NSObject, NSWindowDelegate {
    private let onClose: () -> Void
    init(onClose: @escaping () -> Void) {
        self.onClose = onClose
    }
    func windowWillClose(_ notification: Notification) {
        onClose()
    }
}

// Dedicated Toolbar View for Google Calendar Web View Window (Matching YouTube Music Engine Window)
public struct CalendarWindowToolbarView: View {
    @ObservedObject var engine: GoogleCalendarEngine
    
    public init(engine: GoogleCalendarEngine) {
        self.engine = engine
    }
    
    public var body: some View {
        HStack(spacing: 10) {
            // Navigation History
            HStack(spacing: 4) {
                Button(action: {
                    engine.goBack()
                }) {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundColor(engine.loadedWebView?.canGoBack == true ? .white : Color.white.opacity(0.3))
                        .frame(width: 26, height: 26)
                        .background(Color.white.opacity(0.08))
                        .clipShape(Circle())
                }
                .buttonStyle(.plain)
                .disabled(engine.loadedWebView?.canGoBack != true)
                
                Button(action: {
                    engine.goForward()
                }) {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundColor(engine.loadedWebView?.canGoForward == true ? .white : Color.white.opacity(0.3))
                        .frame(width: 26, height: 26)
                        .background(Color.white.opacity(0.08))
                        .clipShape(Circle())
                }
                .buttonStyle(.plain)
                .disabled(engine.loadedWebView?.canGoForward != true)
                
                Button(action: {
                    engine.refresh()
                }) {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundColor(.white)
                        .rotationEffect(.degrees(engine.isSyncing ? 360 : 0))
                        .animation(engine.isSyncing ? Animation.linear(duration: 1).repeatForever(autoreverses: false) : .default, value: engine.isSyncing)
                        .frame(width: 26, height: 26)
                        .background(Color.white.opacity(0.08))
                        .clipShape(Circle())
                }
                .buttonStyle(.plain)
            }
            
            // Home Button
            Button(action: {
                engine.refresh()
            }) {
                HStack(spacing: 4) {
                    Image(systemName: "calendar")
                        .font(.system(size: 10))
                    Text("Google Calendar")
                        .font(.system(size: 10.5, weight: .semibold))
                }
                .foregroundColor(.white)
                .padding(.horizontal, 8)
                .padding(.vertical, 4.5)
                .background(Color.white.opacity(0.12))
                .clipShape(Capsule())
            }
            .buttonStyle(.plain)
            
            Spacer()
            
            // URL Status Pill
            Text(engine.currentURLString.replacingOccurrences(of: "https://", with: ""))
                .font(.system(size: 9.5, weight: .medium, design: .monospaced))
                .foregroundColor(Color.white.opacity(0.45))
                .lineLimit(1)
                .frame(maxWidth: 300)
            
            Spacer()
            
            // Direct Google Sign-In Action Button / Signed In Indicator
            if engine.isSignedIn {
                HStack(spacing: 5) {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 10.5, weight: .bold))
                        .foregroundColor(Color.green)
                    Text("Signed In")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundColor(.white)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(Color.white.opacity(0.12))
                .clipShape(Capsule())
                
                Button(action: {
                    engine.loadGoogleSignIn()
                }) {
                    HStack(spacing: 4) {
                        Image(systemName: "arrow.triangle.2.circlepath")
                            .font(.system(size: 9.5))
                        Text("Switch Account")
                            .font(.system(size: 10, weight: .medium))
                    }
                    .foregroundColor(.white)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4.5)
                    .background(Color.white.opacity(0.12))
                    .clipShape(Capsule())
                }
                .buttonStyle(.plain)
                .help("Sign in with another Google Account")
            } else {
                Button(action: {
                    engine.loadGoogleSignIn()
                }) {
                    HStack(spacing: 5) {
                        Image(systemName: "person.crop.circle.badge.plus")
                            .font(.system(size: 10.5, weight: .bold))
                        Text("Sign In with Google")
                            .font(.system(size: 11, weight: .bold))
                    }
                    .foregroundColor(.black)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(Color.white)
                    .clipShape(Capsule())
                }
                .buttonStyle(.plain)
            }
            
            // Open in System Browser Button (Safari / Chrome fallback)
            Button(action: {
                engine.openGoogleCalendarInBrowser()
            }) {
                Image(systemName: "safari")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundColor(.white)
                    .frame(width: 26, height: 26)
                    .background(Color.white.opacity(0.08))
                    .clipShape(Circle())
            }
            .buttonStyle(.plain)
            .help("Open in System Browser (Safari / Chrome)")
            
            // Clear & Reset Cache Button
            Button(action: {
                engine.clearCookiesAndCache()
            }) {
                Image(systemName: "trash")
                    .font(.system(size: 10))
                    .foregroundColor(Color.white.opacity(0.55))
                    .frame(width: 24, height: 24)
                    .background(Color.white.opacity(0.06))
                    .clipShape(Circle())
            }
            .buttonStyle(.plain)
            .help("Clear Cookies & Reset Google Calendar Session")
        }
        .padding(.horizontal, 14)
        .frame(height: 42)
        .background(Color(red: 0.1, green: 0.1, blue: 0.1))
        .overlay(
            Rectangle()
                .fill(Color.white.opacity(0.1))
                .frame(height: 1),
            alignment: .bottom
        )
    }
}

