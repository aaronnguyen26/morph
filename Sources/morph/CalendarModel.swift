import Foundation
import Combine
import SwiftUI
import UserNotifications

public enum CalendarViewMode: String, CaseIterable, Identifiable, Codable {
    case day = "1 Day"
    case threeDay = "3 Days"
    case week = "Week"
    case month = "Month"
    
    public var id: String { rawValue }

    public var shortLabel: String {
        switch self {
        case .day: return "1D"
        case .threeDay: return "3D"
        case .week: return "W"
        case .month: return "M"
        }
    }
    
    public var iconName: String {
        switch self {
        case .day: return "calendar.day.timeline.left"
        case .threeDay: return "calendar.day.timeline.leading"
        case .week: return "calendar.badge.clock"
        case .month: return "calendar"
        }
    }
}

@MainActor
public final class CalendarModel: ObservableObject {
    @Published public var selectedDate: Date = Date() {
        didSet {
            if isMacCalendarSyncEnabled && eventKitEngine.isAuthorized {
                _ = eventKitEngine.fetchEvents(for: selectedDate, matchingEmail: configuredUserEmail)
                mergeAllEvents()
            }
        }
    }
    @Published public var displayedMonth: Date = Date()
    @Published public var viewMode: CalendarViewMode = .month {
        didSet {
            UserDefaults.standard.set(viewMode.rawValue, forKey: "com.morph.calendar_view_mode")
        }
    }
    @Published public var events: [CalendarEvent] = []
    @Published public var isSyncing: Bool = false
    @Published public var activeAlertEvent: CalendarEvent?
    @Published public var showNotchAlert: Bool = false
    @Published public var configuredUserEmail: String?
    @Published public var isSignedIn: Bool = false
    @Published public var isAddingEvent: Bool = false
    @Published public var accounts: [CalendarAccount] = []
    @Published public var isAddingAccountOAuth: Bool = false
    @Published public var accountAuthError: String? = nil
    @Published public var isAccountSwitcherOpen: Bool = false
    @Published public var isInlineSignInActive: Bool = false
    @Published public var isAuthSuccessShowing: Bool = false
    @Published public var lastAuthenticatedEmail: String? = nil
    private let kAccountsStorageKey = "com.morph.calendar.accounts"
    @Published public var notificationsEnabled: Bool = true {
        didSet {
            UserDefaults.standard.set(notificationsEnabled, forKey: "com.morph.calendar.notifications_enabled")
        }
    }
    @Published public var notificationLeadMinutes: Int = 10 {
        didSet {
            UserDefaults.standard.set(notificationLeadMinutes, forKey: "com.morph.calendar.lead_minutes")
        }
    }
    @Published public var isMacCalendarSyncEnabled: Bool = false {
        didSet {
            UserDefaults.standard.set(isMacCalendarSyncEnabled, forKey: "com.morph.calendar.enable_mac_calendar")
        }
    }
    private var sentNotificationEventIDs = Set<String>()
    public var deletedEventIDs = Set<String>()
    public private(set) var completedEventIDs = Set<String>()
    private let userDefaults: UserDefaults
    private let kCompletedEventIDsKey = "com.morph.calendar.completed_ids"
    private let kLocalEventsKey = "com.morph.calendar.local_events"
    
    public let engine: GoogleCalendarEngine
    public let eventKitEngine: EventKitCalendarEngine
    public let icsEngine: GoogleICSEngine
    public let apiBridge: GoogleCalendarAPIBridge
    private var cancellables = Set<AnyCancellable>()
    private var alertTimer: AnyCancellable?
    private var liveSyncTimer: AnyCancellable?
    private var browserSignInTask: Task<Void, Never>?
    
    private static var isTestingEnvironment: Bool {
        return MorphEnvironment.isTestingEnvironment
    }
    
    public init(
        engine: GoogleCalendarEngine? = nil,
        eventKitEngine: EventKitCalendarEngine? = nil,
        icsEngine: GoogleICSEngine? = nil,
        apiBridge: GoogleCalendarAPIBridge? = nil,
        userDefaults: UserDefaults = .standard
    ) {
        self.userDefaults = userDefaults
        if let engine = engine {
            self.engine = engine
        } else if Self.isTestingEnvironment {
            self.engine = GoogleCalendarEngine()
        } else {
            self.engine = GoogleCalendarEngine.shared
        }
        
        if let ek = eventKitEngine {
            self.eventKitEngine = ek
        } else if Self.isTestingEnvironment {
            self.eventKitEngine = EventKitCalendarEngine()
        } else {
            self.eventKitEngine = EventKitCalendarEngine.shared
        }
        
        if let ics = icsEngine {
            self.icsEngine = ics
        } else if Self.isTestingEnvironment {
            self.icsEngine = GoogleICSEngine()
        } else {
            self.icsEngine = GoogleICSEngine.shared
        }
        
        if let api = apiBridge {
            self.apiBridge = api
        } else if Self.isTestingEnvironment {
            self.apiBridge = GoogleCalendarAPIBridge()
        } else {
            self.apiBridge = GoogleCalendarAPIBridge.shared
        }
        
        self.events = []
        if UserDefaults.standard.object(forKey: "com.morph.calendar.notifications_enabled") != nil {
            self.notificationsEnabled = UserDefaults.standard.bool(forKey: "com.morph.calendar.notifications_enabled")
        }
        if UserDefaults.standard.object(forKey: "com.morph.calendar.lead_minutes") != nil {
            let savedLead = UserDefaults.standard.integer(forKey: "com.morph.calendar.lead_minutes")
            if savedLead > 0 {
                self.notificationLeadMinutes = savedLead
            }
        }
        if UserDefaults.standard.object(forKey: "com.morph.calendar.enable_mac_calendar") != nil {
            self.isMacCalendarSyncEnabled = UserDefaults.standard.bool(forKey: "com.morph.calendar.enable_mac_calendar")
        } else {
            self.isMacCalendarSyncEnabled = false
        }
        
        if UserDefaults.standard.object(forKey: "com.morph.calendar_view_mode") != nil,
           let savedMode = UserDefaults.standard.string(forKey: "com.morph.calendar_view_mode"),
           let mode = CalendarViewMode(rawValue: savedMode) {
            self.viewMode = mode
        }
        
        setupEngineObservers()
        startAlertWatcher()
        
        if !Self.isTestingEnvironment || userDefaults !== UserDefaults.standard {
            loadPersistedLocalState()
        }
        
        if !Self.isTestingEnvironment {
            requestNotificationPermission()
            loadPersistedAccounts()
            if configuredUserEmail == nil {
                if let firstAcct = accounts.first {
                    self.configuredUserEmail = firstAcct.email
                    self.isSignedIn = true
                } else {
                    let legacyTokensPath = ("~/.mcp-auth/mcp-remote-v1/f257e7d5e7cfcb809c421abe8c7962ae_tokens.json" as NSString).expandingTildeInPath
                    let hasLegacyToken = FileManager.default.fileExists(atPath: legacyTokensPath)
                    if hasLegacyToken {
                        self.isSignedIn = true
                    }
                }
            } else if let email = configuredUserEmail {
                addAccount(email: email, isVisible: true, isAuthenticated: self.apiBridge.isAuthenticated)
            }
            if self.isMacCalendarSyncEnabled && self.eventKitEngine.isAuthorized {
                _ = self.eventKitEngine.fetchEvents(for: selectedDate, matchingEmail: configuredUserEmail)
                mergeAllEvents()
            }
            Task {
                await syncGoogleCalendarAndApiAsync()
            }
        }
    }
    
    private func setupEngineObservers() {
        engine.$isSyncing
            .assign(to: \.isSyncing, on: self)
            .store(in: &cancellables)
            
        engine.$isSignedIn
            .sink { [weak self] signedIn in
                guard let self = self else { return }
                if signedIn || self.configuredUserEmail != nil {
                    self.isSignedIn = true
                }
            }
            .store(in: &cancellables)
            
        engine.$configuredUserEmail
            .sink { [weak self] newEmail in
                guard let self = self else { return }
                if let clean = newEmail?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
                   !clean.isEmpty, clean.contains("@") {
                    if self.accounts.count <= 1 {
                        self.configuredUserEmail = clean
                    }
                    if self.engine.isSignedIn {
                        self.isSignedIn = true
                        self.addAccount(
                            email: clean,
                            displayName: self.engine.accountDisplayName,
                            avatarURL: self.engine.accountAvatarURL,
                            isVisible: true,
                            isAuthenticated: true
                        )
                        if !Self.isTestingEnvironment {
                            YTMProfileManager.shared.handleDetectedEmail(
                                clean,
                                avatarURL: self.engine.accountAvatarURL,
                                displayName: self.engine.accountDisplayName
                            )
                            SupabaseService.shared.syncFromGoogleAccount(
                                email: clean,
                                displayName: self.engine.accountDisplayName
                            )
                        }
                    }
                } else if self.accounts.count <= 1 {
                    self.configuredUserEmail = newEmail
                }
            }
            .store(in: &cancellables)
            
        engine.$rawEvents
            .sink { [weak self] newEvents in
                guard let self = self else { return }
                if self.configuredUserEmail != nil {
                    self.mergeAllEvents(overrideGoogleEvents: newEvents)
                } else if !newEvents.isEmpty {
                    self.mergeAllEvents(overrideGoogleEvents: newEvents)
                } else {
                    self.events = []
                    self.evaluateUpcomingAlerts()
                }
            }
            .store(in: &cancellables)
            
        eventKitEngine.$events
            .sink { [weak self] newEvents in
                guard let self = self else { return }
                if self.configuredUserEmail != nil {
                    self.mergeAllEvents(overrideEventKitEvents: newEvents)
                } else if !newEvents.isEmpty {
                    self.mergeAllEvents(overrideEventKitEvents: newEvents)
                }
            }
            .store(in: &cancellables)
            
        icsEngine.$events
            .sink { [weak self] newEvents in
                guard let self = self else { return }
                if self.configuredUserEmail != nil {
                    self.mergeAllEvents(overrideICSEvents: newEvents)
                } else if !newEvents.isEmpty {
                    self.mergeAllEvents(overrideICSEvents: newEvents)
                }
            }
            .store(in: &cancellables)
            
        apiBridge.$events
            .sink { [weak self] newEvents in
                guard let self = self else { return }
                if self.configuredUserEmail != nil {
                    self.mergeAllEvents(overrideAPIEvents: newEvents)
                } else if !newEvents.isEmpty {
                    self.mergeAllEvents(overrideAPIEvents: newEvents)
                }
            }
            .store(in: &cancellables)
            
        apiBridge.$isAuthenticated
            .sink { [weak self] isAuth in
                guard let self = self else { return }
                if isAuth {
                    self.isSignedIn = true
                    if self.configuredUserEmail == nil, let primary = self.apiBridge.primaryEmail {
                        self.configuredUserEmail = primary
                    }
                }
            }
            .store(in: &cancellables)
    }
    
    public func mergeAllEvents(
        overrideGoogleEvents: [CalendarEvent]? = nil,
        overrideEventKitEvents: [CalendarEvent]? = nil,
        overrideICSEvents: [CalendarEvent]? = nil,
        overrideAPIEvents: [CalendarEvent]? = nil
    ) {
        var combined: [CalendarEvent] = []
        var seenIDs = Set<String>()
        var seenSharedGoogleIDs = Set<String>()
        
        func isDeleted(_ evt: CalendarEvent) -> Bool {
            let rawId: String
            if evt.id.hasPrefix("gcal_") {
                rawId = String(evt.id.dropFirst(5))
            } else if evt.id.hasPrefix("gtask_") {
                rawId = String(evt.id.dropFirst(6))
            } else {
                rawId = evt.id
            }
            if let acct = evt.accountEmail?.lowercased(), !acct.isEmpty {
                if deletedEventIDs.contains("\(acct)|\(evt.id)") ||
                   deletedEventIDs.contains("\(acct)|\(rawId)") ||
                   deletedEventIDs.contains("\(acct)|gcal_\(rawId)") ||
                   deletedEventIDs.contains("\(acct)|gtask_\(rawId)") {
                    return true
                }
            }
            return deletedEventIDs.contains(evt.id) ||
                   deletedEventIDs.contains(rawId) ||
                   deletedEventIDs.contains("gcal_\(rawId)") ||
                   deletedEventIDs.contains("gtask_\(rawId)")
        }
        
        func isAlreadyIncluded(_ evt: CalendarEvent, allowUntaggedLocal: Bool = false) -> Bool {
            if isDeleted(evt) { return true }
            let isPurelyLocal = allowUntaggedLocal && evt.id.hasPrefix("local_") && (evt.accountEmail?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
            if !isPurelyLocal && !isAccountVisible(evt.accountEmail) { return true }
            if (evt.id.hasPrefix("gcal_") || evt.id.hasPrefix("gtask_")),
               seenSharedGoogleIDs.contains(evt.id) {
                return true
            }
            let acctKey = evt.accountEmail?.lowercased() ?? ""
            let scopedID = "\(acctKey)|\(evt.id)"
            if seenIDs.contains(scopedID) { return true }
            return combined.contains { existing in
                let sameAccount = (existing.accountEmail == nil || evt.accountEmail == nil || existing.accountEmail?.lowercased() == evt.accountEmail?.lowercased())
                return sameAccount &&
                    existing.title.lowercased() == evt.title.lowercased() &&
                    abs(existing.startTime.timeIntervalSince(evt.startTime)) < 90
            }
        }
        
        func trackIncluded(_ evt: CalendarEvent) {
            var resolvedEvt = evt
            let acctKey = resolvedEvt.accountEmail?.lowercased() ?? ""
            let scopedID = "\(acctKey)|\(resolvedEvt.id)"
            if !resolvedEvt.isCompleted && (completedEventIDs.contains(scopedID) || completedEventIDs.contains(resolvedEvt.id)) {
                resolvedEvt.isCompleted = true
            }
            seenIDs.insert(scopedID)
            if resolvedEvt.id.hasPrefix("gcal_") || resolvedEvt.id.hasPrefix("gtask_") {
                seenSharedGoogleIDs.insert(resolvedEvt.id)
            }
            combined.append(resolvedEvt)
        }
        
        let googleEvents = (overrideGoogleEvents ?? engine.rawEvents).map { evt -> CalendarEvent in
            guard evt.accountEmail == nil else { return evt }
            var copy = evt
            copy.accountEmail = engine.configuredUserEmail ?? configuredUserEmail
            return copy
        }
        let ekEvents = (overrideEventKitEvents ?? eventKitEngine.events).map { evt -> CalendarEvent in
            guard evt.accountEmail == nil else { return evt }
            var copy = evt
            copy.accountEmail = configuredUserEmail
            return copy
        }
        let ics = (overrideICSEvents ?? icsEngine.events).map { evt -> CalendarEvent in
            guard evt.accountEmail == nil else { return evt }
            var copy = evt
            copy.accountEmail = configuredUserEmail
            return copy
        }
        let apiEvents = overrideAPIEvents ?? apiBridge.events
        
        // 1. Ingest Google Calendar REST API events (highest fidelity from Google Cloud OAuth)
        for evt in apiEvents {
            if !isAlreadyIncluded(evt) {
                trackIncluded(evt)
            }
        }
        
        // 2. Ingest Google Calendar Engine events
        for evt in googleEvents {
            if !isAlreadyIncluded(evt) {
                trackIncluded(evt)
            }
        }
        
        // 3. Ingest native macOS EventKit events (includes Google Calendar if connected in macOS)
        for evt in ekEvents {
            if !isAlreadyIncluded(evt) {
                trackIncluded(evt)
            }
        }
        
        // 4. Ingest Google private ICS Feed events
        for evt in ics {
            if !isAlreadyIncluded(evt) {
                trackIncluded(evt)
            }
        }
        
        // 5. Ingest optimistic local / user-added events in self.events that do not originate from external Google/EventKit/ICS sync feeds
        for evt in self.events {
            let isExternalFeedEvent = evt.id.hasPrefix("google_") || evt.id.hasPrefix("gcal_") || evt.id.hasPrefix("gtask_") || evt.id.hasPrefix("ics_")
            if !isExternalFeedEvent && !isAlreadyIncluded(evt, allowUntaggedLocal: true) {
                trackIncluded(evt)
            }
        }
        
        let finalEvents = combined
        
        if configuredUserEmail != nil || !accounts.isEmpty {
            // Real profile user signed in: strictly show merged real events from visible accounts
            self.events = finalEvents.sorted(by: { $0.startTime < $1.startTime })
        } else if !finalEvents.isEmpty {
            self.events = finalEvents.sorted(by: { $0.startTime < $1.startTime })
        } else {
            self.events = []
        }
        
        evaluateUpcomingAlerts()
    }
    
    // MARK: - Multi-Account Management
    
    private func loadPersistedAccounts() {
        var loaded: [CalendarAccount] = []
        if let data = UserDefaults.standard.data(forKey: kAccountsStorageKey),
           let decoded = try? JSONDecoder().decode([CalendarAccount].self, from: data) {
            loaded = decoded
        }
        let discovered = apiBridge.discoverAuthenticatedAccounts()
        for acct in discovered {
            if let idx = loaded.firstIndex(where: { $0.id == acct.id }) {
                loaded[idx].isAuthenticated = true
                if loaded[idx].tokenFilePath == nil {
                    loaded[idx].tokenFilePath = acct.tokenFilePath
                }
                if loaded[idx].avatarURL == nil, let avatar = acct.avatarURL {
                    loaded[idx].avatarURL = avatar
                }
                let localPart = loaded[idx].email.components(separatedBy: "@").first ?? loaded[idx].email
                if loaded[idx].displayName == localPart && acct.displayName != localPart {
                    loaded[idx].displayName = acct.displayName
                }
            } else {
                loaded.append(acct)
            }
        }
        for idx in loaded.indices {
            if loaded[idx].tokenFilePath == nil &&
               !FileManager.default.fileExists(atPath: apiBridge.sanitizedTokenPath(for: loaded[idx].email)) {
                loaded[idx].isAuthenticated = false
            }
        }
        self.accounts = loaded
        if !loaded.isEmpty {
            self.isSignedIn = true
        }
        backfillAccountAvatarsFromChromePreferences()
        saveAccounts()
    }
    
    private func saveAccounts() {
        guard !Self.isTestingEnvironment else { return }
        if accounts.isEmpty {
            UserDefaults.standard.removeObject(forKey: kAccountsStorageKey)
        } else if let data = try? JSONEncoder().encode(accounts) {
            UserDefaults.standard.set(data, forKey: kAccountsStorageKey)
        }
    }
    
    @discardableResult
    public func addAccount(
        email: String,
        displayName: String? = nil,
        avatarURL: String? = nil,
        colorHex: String? = nil,
        isVisible: Bool = true,
        isAuthenticated: Bool = false,
        tokenFilePath: String? = nil
    ) -> CalendarAccount? {
        let clean = email.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !clean.isEmpty, clean.contains("@") else { return nil }
        let cleanAvatar = avatarURL?.trimmingCharacters(in: .whitespacesAndNewlines)
        let validAvatar = (cleanAvatar?.isEmpty == false) ? cleanAvatar : nil
        
        if let idx = accounts.firstIndex(where: { $0.id == clean }) {
            if let name = displayName, !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                accounts[idx].displayName = name
            }
            if let validAvatar {
                accounts[idx].avatarURL = validAvatar
            }
            if let color = colorHex {
                accounts[idx].colorHex = color
            }
            if isAuthenticated {
                accounts[idx].isAuthenticated = true
            }
            if let path = tokenFilePath {
                accounts[idx].tokenFilePath = path
            }
            saveAccounts()
            mergeAllEvents()
            return accounts[idx]
        }
        
        let assignedColor = colorHex ?? CalendarAccount.accountPalette[accounts.count % CalendarAccount.accountPalette.count]
        let newAccount = CalendarAccount(
            email: clean,
            displayName: displayName,
            avatarURL: validAvatar,
            colorHex: assignedColor,
            isVisible: isVisible,
            isAuthenticated: isAuthenticated,
            tokenFilePath: tokenFilePath
        )
        accounts.append(newAccount)
        self.isSignedIn = true
        if self.configuredUserEmail == nil {
            self.configuredUserEmail = clean
        }
        saveAccounts()
        mergeAllEvents()
        return newAccount
    }
    
    public func removeAccount(email: String) {
        let clean = email.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        accounts.removeAll(where: { $0.id == clean })
        apiBridge.removeToken(for: clean)
        if configuredUserEmail?.lowercased() == clean {
            configuredUserEmail = accounts.first?.email
        }
        if accounts.isEmpty && configuredUserEmail == nil {
            isSignedIn = false
        }
        saveAccounts()
        mergeAllEvents()
    }
    
    public func toggleAccountVisibility(email: String) {
        let clean = email.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard let idx = accounts.firstIndex(where: { $0.id == clean }) else { return }
        let newState = !accounts[idx].isVisible
        setAccountVisibility(email: clean, isVisible: newState)
    }
    
    public func setAccountVisibility(email: String, isVisible: Bool) {
        let clean = email.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard let idx = accounts.firstIndex(where: { $0.id == clean }) else { return }
        accounts[idx].isVisible = isVisible
        saveAccounts()
        mergeAllEvents()
        if isVisible && !Self.isTestingEnvironment {
            Task {
                await syncGoogleCalendarAndApiAsync()
            }
        }
    }
    
    public func isAccountVisible(_ email: String?) -> Bool {
        guard !accounts.isEmpty else {
            return true
        }
        guard let raw = email?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), !raw.isEmpty else {
            return false
        }
        guard let matched = accounts.first(where: { $0.id == raw }) else {
            return false
        }
        return matched.isVisible
    }
    
    public func accountColorHex(for email: String?) -> String? {
        guard let raw = email?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), !raw.isEmpty else {
            return nil
        }
        return accounts.first(where: { $0.id == raw })?.colorHex
    }
    
    public func accountShortLabel(for email: String?) -> String? {
        guard let raw = email?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), !raw.isEmpty else {
            return nil
        }
        return accounts.first(where: { $0.id == raw })?.shortLabel
    }
    
    @discardableResult
    public func beginAddGoogleAccountOAuth(hintEmail: String? = nil) async -> CalendarAccount? {
        accountAuthError = nil
        
        // Zero-setup fallback: when no OAuth client JSON/env is configured,
        // open Google Calendar sign-in in the user's default browser and wait for sync.
        if !apiBridge.hasOAuthClientConfig {
            if !Self.isTestingEnvironment {
                startBrowserSignInPolling(hintEmail: hintEmail)
            }
            return nil
        }
        
        isAddingAccountOAuth = true
        defer { isAddingAccountOAuth = false }
        
        guard let authed = await apiBridge.authenticateNewAccount(hintEmail: hintEmail) else {
            accountAuthError = "Google sign-in was cancelled or could not be completed."
            return nil
        }
        
        let stored = addAccount(
            email: authed.email,
            displayName: authed.displayName,
            avatarURL: authed.avatarURL,
            colorHex: authed.colorHex,
            isVisible: true,
            isAuthenticated: true,
            tokenFilePath: authed.tokenFilePath
        )
        lastAuthenticatedEmail = authed.email
        if !Self.isTestingEnvironment {
            NSApp.activate(ignoringOtherApps: true)
            MorphController.shared?.panel?.makeKeyAndOrderFront(nil)
            YTMProfileManager.shared.handleDetectedEmail(
                authed.email,
                avatarURL: authed.avatarURL,
                displayName: authed.displayName
            )
            SupabaseService.shared.syncFromGoogleAccount(
                email: authed.email,
                displayName: authed.displayName,
                avatarURL: authed.avatarURL
            )
        }
        await syncGoogleCalendarAndApiAsync()
        return stored
    }
    
    private func startBrowserSignInPolling(hintEmail: String? = nil) {
        browserSignInTask?.cancel()
        engine.openGoogleSignInInBrowser(hintEmail: hintEmail)
        isAddingAccountOAuth = true
        browserSignInTask = Task { @MainActor [weak self] in
            guard let self = self else { return }
            let initialAccountCount = self.accounts.count
            let wasSignedIn = self.isSignedIn
            for _ in 0..<75 {
                try? await Task.sleep(nanoseconds: 1_500_000_000)
                guard !Task.isCancelled, self.isAddingAccountOAuth else { return }
                await self.syncGoogleCalendarAndApiAsync(fromExplicitSignIn: true)
                if (!wasSignedIn && self.isSignedIn && !self.accounts.isEmpty) || self.accounts.count > initialAccountCount {
                    self.isAddingAccountOAuth = false
                    self.isAuthSuccessShowing = true
                    NSApp.activate(ignoringOtherApps: true)
                    MorphController.shared?.panel?.makeKeyAndOrderFront(nil)
                    Task { @MainActor [weak self] in
                        try? await Task.sleep(nanoseconds: 2_000_000_000)
                        self?.isAuthSuccessShowing = false
                    }
                    return
                }
            }
            self.isAddingAccountOAuth = false
        }
    }
    
    /// Opens Google Sign-In via loopback OAuth2 (when configured) or the user's default browser
    /// with live session detection so any user can sign in with one click without external config files.
    public func openInlineSignIn(hintEmail: String? = nil) {
        guard !isAddingAccountOAuth else { return }
        isAccountSwitcherOpen = false
        accountAuthError = nil
        isAuthSuccessShowing = false
        isInlineSignInActive = false
        
        if Self.isTestingEnvironment {
            isAddingAccountOAuth = true
            return
        }
        
        if !apiBridge.hasOAuthClientConfig {
            startBrowserSignInPolling(hintEmail: hintEmail)
            return
        }
        
        isAddingAccountOAuth = true
        Task { @MainActor [weak self] in
            guard let self = self else { return }
            _ = await self.beginAddGoogleAccountOAuth(hintEmail: hintEmail)
        }
    }
    
    public func openCurrentOAuthInBrowser() {
        guard !Self.isTestingEnvironment else { return }
        if let url = apiBridge.currentOAuthURL {
            NSWorkspace.shared.open(url)
        } else {
            engine.openGoogleSignInInBrowser()
        }
    }
    
    public func cancelInlineSignIn() {
        browserSignInTask?.cancel()
        browserSignInTask = nil
        apiBridge.cancelPendingOAuth()
        isAddingAccountOAuth = false
        isAuthSuccessShowing = false
        withAnimation(MorphUniversalAnimation.stateExpansion) {
            isInlineSignInActive = false
        }
    }
    
    public func configureUser(email: String) {
        let clean = email.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty, clean.contains("@") else { return }
        self.configuredUserEmail = clean
        self.isSignedIn = true
        addAccount(email: clean, isVisible: true, isAuthenticated: apiBridge.isAuthenticated)
        engine.configureAccount(email: clean)
        mergeAllEvents()
        
        // Seamlessly sync Google Calendar API and accounts without prompting for Apple Calendar
        if !Self.isTestingEnvironment {
            Task {
                await syncGoogleCalendarAndApiAsync()
            }
        }
    }
    
    public func clearUser() {
        self.configuredUserEmail = nil
        self.isSignedIn = false
        self.accounts = []
        self.events = []
        self.activeAlertEvent = nil
        self.showNotchAlert = false
        saveAccounts()
        engine.clearAccount()
        eventKitEngine.events = []
        icsEngine.events = []
    }

    
    private func startAlertWatcher() {
        // Watch for events starting within the next 15 minutes and trigger notch notification
        alertTimer = Timer.publish(every: 30, tolerance: 10, on: .main, in: .common)
            .autoconnect()
            .sink { [weak self] _ in
                guard let self = self, !self.events.isEmpty else { return }
                self.evaluateUpcomingAlerts()
            }

        // Periodically poll Google Calendar REST API so browser edits reflect in Morph (3 min coalesced)
        guard !Self.isTestingEnvironment else { return }
        liveSyncTimer = Timer.publish(every: 180, tolerance: 30, on: .main, in: .common)
            .autoconnect()
            .sink { [weak self] _ in
                guard let self = self else { return }
                guard (self.apiBridge.isAuthenticated || self.isSignedIn), !self.apiBridge.isSyncing else { return }
                Task { @MainActor in
                    await self.syncGoogleCalendarAndApiAsync()
                }
            }
    }
    
    public func requestNotificationPermission() {
        guard !Self.isTestingEnvironment else { return }
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]) { granted, _ in
            // System notification permission recorded
        }
    }
    
    public func toggleNotifications() {
        notificationsEnabled.toggle()
        if notificationsEnabled {
            requestNotificationPermission()
            evaluateUpcomingAlerts()
        }
    }
    
    public func cycleNotificationLeadMinutes() {
        switch notificationLeadMinutes {
        case 5: notificationLeadMinutes = 10
        case 10: notificationLeadMinutes = 15
        case 15: notificationLeadMinutes = 30
        default: notificationLeadMinutes = 5
        }
        evaluateUpcomingAlerts()
    }
    
    private var dismissedAlertEventIDs = Set<String>()
    private var alertAutoDismissTask: Task<Void, Never>?
    
    public func evaluateUpcomingAlerts() {
        if events.isEmpty {
            self.showNotchAlert = false
            self.activeAlertEvent = nil
            return
        }
        
        let now = Date()
        let upcoming = events.filter { evt in
            guard !evt.isCompleted && !evt.isAllDay else { return false }
            let leadMinutes = evt.reminderMinutes ?? notificationLeadMinutes
            let leadSeconds = Double(max(1, leadMinutes) * 60)
            let diff = evt.startTime.timeIntervalSince(now)
            return diff > 0 && diff <= leadSeconds && !dismissedAlertEventIDs.contains(evt.id)
        }
        
        scheduleUpcomingSystemNotifications()
        
        if let next = upcoming.sorted(by: { $0.startTime < $1.startTime }).first {
            if self.activeAlertEvent?.id != next.id || !self.showNotchAlert {
                self.activeAlertEvent = next
                self.showNotchAlert = true
                
                // Cancel previous auto-dismiss task if any
                alertAutoDismissTask?.cancel()
                
                // Auto-dismiss the notch alert after 12 seconds so the collapsed island doesn't stay blocked
                alertAutoDismissTask = Task { @MainActor [weak self] in
                    try? await Task.sleep(nanoseconds: 12_000_000_000)
                    guard let self = self, !Task.isCancelled else { return }
                    if self.activeAlertEvent?.id == next.id {
                        self.dismissNotchAlert(for: next.id)
                    }
                }
                
                // Dispatch native macOS notification if enabled and not already sent for this event instance
                if notificationsEnabled && !sentNotificationEventIDs.contains(next.id) {
                    dispatchSystemNotification(for: next)
                    sentNotificationEventIDs.insert(next.id)
                }
            }
        } else {
            self.showNotchAlert = false
            self.activeAlertEvent = nil
        }
    }
    
    private static var canUseUserNotifications: Bool {
        !isTestingEnvironment && Bundle.main.bundleIdentifier != nil
    }
    
    private func buildNotificationContent(for event: CalendarEvent) -> UNMutableNotificationContent {
        let content = UNMutableNotificationContent()
        let lead = event.reminderMinutes ?? notificationLeadMinutes
        let minsUntil = max(1, min(event.minutesUntilStart, lead))
        content.title = "Upcoming Meeting in \(minsUntil)m"
        content.subtitle = event.title
        var bodyText = event.formattedTimeRange
        if let loc = event.location, !loc.isEmpty {
            bodyText += " • \(loc)"
        }
        if event.meetLink != nil {
            bodyText += " • Google Meet attached"
        }
        content.body = bodyText
        content.sound = .default
        return content
    }
    
    private func dispatchSystemNotification(for event: CalendarEvent) {
        guard Self.canUseUserNotifications else { return }
        let content = buildNotificationContent(for: event)
        let request = UNNotificationRequest(
            identifier: "morph_cal_\(event.id)",
            content: content,
            trigger: nil // Deliver immediately
        )
        UNUserNotificationCenter.current().add(request) { _ in }
    }
    
    private func scheduleUpcomingSystemNotifications() {
        guard Self.canUseUserNotifications else { return }
        Task { @MainActor [weak self] in
            let center = UNUserNotificationCenter.current()
            let pending = await center.pendingNotificationRequests()
            let staleIds = pending.map(\.identifier).filter { $0.hasPrefix("morph_cal_") }
            if !staleIds.isEmpty {
                center.removePendingNotificationRequests(withIdentifiers: staleIds)
            }
            guard let self = self, self.notificationsEnabled else { return }
            let now = Date()
            let horizon = now.addingTimeInterval(86400)
            for evt in self.events {
                guard !evt.isCompleted && !evt.isAllDay,
                      !self.sentNotificationEventIDs.contains(evt.id),
                      !self.dismissedAlertEventIDs.contains(evt.id),
                      evt.startTime > now && evt.startTime <= horizon else { continue }
                let leadSeconds = Double(max(1, evt.reminderMinutes ?? self.notificationLeadMinutes) * 60)
                let fireDate = evt.startTime.addingTimeInterval(-leadSeconds)
                let interval = fireDate.timeIntervalSince(now)
                // Only schedule future triggers (>= 5s out); nearer ones are handled by evaluateUpcomingAlerts immediate dispatch
                guard interval >= 5 else { continue }
                let trigger = UNTimeIntervalNotificationTrigger(timeInterval: interval, repeats: false)
                let request = UNNotificationRequest(
                    identifier: "morph_cal_\(evt.id)",
                    content: self.buildNotificationContent(for: evt),
                    trigger: trigger
                )
                try? await center.add(request)
            }
        }
    }
    
    private func cancelSystemNotification(for eventId: String) {
        guard Self.canUseUserNotifications else { return }
        let center = UNUserNotificationCenter.current()
        let ids = ["morph_cal_\(eventId)"]
        center.removePendingNotificationRequests(withIdentifiers: ids)
        center.removeDeliveredNotifications(withIdentifiers: ids)
    }
    
    public func dismissNotchAlert(for eventId: String? = nil) {
        if let id = eventId ?? activeAlertEvent?.id {
            dismissedAlertEventIDs.insert(id)
        }
        alertAutoDismissTask?.cancel()
        alertAutoDismissTask = nil
        showNotchAlert = false
        activeAlertEvent = nil
    }
    
    public struct CalendarBriefingInfo: Equatable {
        public let headline: String
        public let detail: String
        public let meetLink: String?
        public let event: CalendarEvent?
        
        public init(headline: String, detail: String, meetLink: String? = nil, event: CalendarEvent? = nil) {
            self.headline = headline
            self.detail = detail
            self.meetLink = meetLink
            self.event = event
        }
    }
    
    public func fetchTodayBriefing() -> CalendarBriefingInfo {
        let cal = Calendar.current
        let todayEvents = events.filter { cal.isDate($0.startTime, inSameDayAs: Date()) }
            .sorted(by: { $0.startTime < $1.startTime })
            
        let now = Date()
        let upcoming = todayEvents.filter { $0.endTime > now }
        
        if let next = upcoming.first {
            let formatter = DateFormatter()
            formatter.dateFormat = "h:mm a"
            let timeStr = formatter.string(from: next.startTime)
            
            let diffMinutes = Int(next.startTime.timeIntervalSince(now) / 60)
            let relativeText: String
            if diffMinutes > 0 {
                relativeText = "in \(diffMinutes)m"
            } else if diffMinutes == 0 {
                relativeText = "starting now"
            } else {
                relativeText = "in progress"
            }
            
            let headline = "\(timeStr) • \(next.title)"
            let detail = "(\(relativeText))"
            return CalendarBriefingInfo(headline: headline, detail: detail, meetLink: next.meetLink, event: next)
        } else if !todayEvents.isEmpty {
            return CalendarBriefingInfo(
                headline: "Done for today",
                detail: "\(todayEvents.count) event\(todayEvents.count == 1 ? "" : "s") completed",
                meetLink: nil,
                event: nil
            )
        } else {
            return CalendarBriefingInfo(
                headline: "No events today",
                detail: "Schedule is completely clear",
                meetLink: nil,
                event: nil
            )
        }
    }
    
    public var nextUpcomingEvent: CalendarEvent? {
        let now = Date()
        return events
            .filter { $0.endTime > now }
            .sorted(by: { $0.startTime < $1.startTime })
            .first
    }
    
    public var eventsForSelectedDate: [CalendarEvent] {
        return eventsForDate(selectedDate)
            .sorted(by: { $0.startTime < $1.startTime })
    }
    
    public func eventsForDate(_ date: Date) -> [CalendarEvent] {
        let cal = Calendar.current
        let dayStart = cal.startOfDay(for: date)
        let dayEnd = cal.date(byAdding: .day, value: 1, to: dayStart) ?? dayStart.addingTimeInterval(86400)
        return events.filter { evt in
            if evt.isAllDay {
                if cal.isDate(evt.startTime, inSameDayAs: date) {
                    return true
                }
                // Single-day all-day events/tasks (<= 24h) belong strictly to their start day
                if evt.endTime.timeIntervalSince(evt.startTime) <= 86401 {
                    return false
                }
                let inclusiveEnd = evt.endTime.addingTimeInterval(-1)
                return evt.startTime < dayEnd && inclusiveEnd >= dayStart
            }
            if cal.isDate(evt.startTime, inSameDayAs: date) {
                return true
            }
            return evt.startTime < dayEnd && evt.endTime > dayStart
        }
    }
    
    public var availableCalendarLabels: [CalendarLabelOption] {
        return availableCalendarLabels(for: nil)
    }

    public func availableCalendarLabels(for accountEmail: String?) -> [CalendarLabelOption] {
        let normalizedTarget = accountEmail?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let filterByAccount = (normalizedTarget?.isEmpty == false)

        if !filterByAccount && !accounts.isEmpty && accounts.allSatisfy({ !$0.isVisible }) {
            return []
        }
        if !apiBridge.availableCalendars.isEmpty {
            let matchingCalendars = apiBridge.availableCalendars.filter { cal in
                if filterByAccount {
                    return cal.accountEmail?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == normalizedTarget
                }
                return isAccountVisible(cal.accountEmail)
            }
            if !matchingCalendars.isEmpty {
                return matchingCalendars.map { cal in
                    let color = cal.colorHex ?? accountColorHex(for: cal.accountEmail) ?? (cal.isPrimary ? "#3b6fb5" : "#6ab7ff")
                    return CalendarLabelOption(
                        id: cal.id,
                        name: cal.summary,
                        colorHex: color,
                        isPrimary: cal.isPrimary,
                        accountEmail: cal.accountEmail
                    )
                }
            }
        }
        
        // Secondary fallback: extract unique calendar names and colors from existing loaded events
        var seenNames = Set<String>()
        var options: [CalendarLabelOption] = []
        for evt in events {
            if filterByAccount,
               evt.accountEmail?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() != normalizedTarget {
                continue
            }
            if let name = evt.calendarName?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty, !seenNames.contains(name.lowercased()) {
                seenNames.insert(name.lowercased())
                let hex = evt.colorHex ?? "#6ab7ff"
                options.append(CalendarLabelOption(id: name.lowercased(), name: name, colorHex: hex, isPrimary: options.isEmpty, accountEmail: evt.accountEmail))
            }
        }
        if !options.isEmpty {
            return options
        }
        
        // Final fallback: standard Google Calendar palette with recognizable names
        return [
            CalendarLabelOption(id: "primary", name: "Personal", colorHex: "#4285f4", isPrimary: true, accountEmail: filterByAccount ? normalizedTarget : nil),
            CalendarLabelOption(id: "work", name: "Work", colorHex: "#34a853", isPrimary: false, accountEmail: filterByAccount ? normalizedTarget : nil),
            CalendarLabelOption(id: "study", name: "Study", colorHex: "#a142f4", isPrimary: false, accountEmail: filterByAccount ? normalizedTarget : nil),
            CalendarLabelOption(id: "focus", name: "Focus", colorHex: "#f4511e", isPrimary: false, accountEmail: filterByAccount ? normalizedTarget : nil),
            CalendarLabelOption(id: "general", name: "General", colorHex: "#039be5", isPrimary: false, accountEmail: filterByAccount ? normalizedTarget : nil)
        ]
    }

    public func availableTaskLists(for accountEmail: String?) -> [GoogleTaskListInfo] {
        let normalizedTarget = accountEmail?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if let target = normalizedTarget, !target.isEmpty {
            return apiBridge.availableTaskLists.filter {
                $0.accountEmail?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == target
            }
        }
        if !accounts.isEmpty && accounts.allSatisfy({ !$0.isVisible }) {
            return []
        }
        return apiBridge.availableTaskLists.filter { isAccountVisible($0.accountEmail) }
    }
    
    public func previousMonth() {
        if let prev = Calendar.current.date(byAdding: .month, value: -1, to: displayedMonth) {
            displayedMonth = prev
        }
    }
    
    public func nextMonth() {
        if let next = Calendar.current.date(byAdding: .month, value: 1, to: displayedMonth) {
            displayedMonth = next
        }
    }
    
    // MARK: - Multi-Day & View Mode Navigation Helpers
    public func datesForThreeDays(startingFrom baseDate: Date? = nil) -> [Date] {
        let cal = Calendar.current
        let start = cal.startOfDay(for: baseDate ?? selectedDate)
        return (0..<3).compactMap { cal.date(byAdding: .day, value: $0, to: start) }
    }
    
    public func eventsForThreeDays(startingFrom baseDate: Date? = nil) -> [Date: [CalendarEvent]] {
        var map: [Date: [CalendarEvent]] = [:]
        for day in datesForThreeDays(startingFrom: baseDate) {
            map[day] = eventsForDate(day)
        }
        return map
    }
    
    public func datesForCurrentWeek(containing baseDate: Date? = nil) -> [Date] {
        let cal = Calendar.current
        let target = baseDate ?? selectedDate
        let weekday = cal.component(.weekday, from: target) // 1 = Sunday, 2 = Monday, ...
        // We align Monday as the first day of the week
        let daysToSubtract = (weekday == 1) ? 6 : (weekday - 2)
        guard let monday = cal.date(byAdding: .day, value: -daysToSubtract, to: cal.startOfDay(for: target)) else {
            return [target]
        }
        return (0..<7).compactMap { cal.date(byAdding: .day, value: $0, to: monday) }
    }
    
    public func eventsForCurrentWeek(containing baseDate: Date? = nil) -> [Date: [CalendarEvent]] {
        var map: [Date: [CalendarEvent]] = [:]
        for day in datesForCurrentWeek(containing: baseDate) {
            map[day] = eventsForDate(day)
        }
        return map
    }
    
    public func nextPeriod() {
        let cal = Calendar.current
        switch viewMode {
        case .day:
            if let next = cal.date(byAdding: .day, value: 1, to: selectedDate) {
                selectedDate = next
                displayedMonth = next
            }
        case .threeDay:
            if let next = cal.date(byAdding: .day, value: 3, to: selectedDate) {
                selectedDate = next
                displayedMonth = next
            }
        case .week:
            let weekday = cal.component(.weekday, from: selectedDate)
            let monOffset = (weekday == 1) ? -6 : (2 - weekday)
            let currentMonday = cal.date(byAdding: .day, value: monOffset, to: cal.startOfDay(for: selectedDate)) ?? selectedDate
            if let nextMonday = cal.date(byAdding: .day, value: 7, to: currentMonday) {
                selectedDate = nextMonday
                displayedMonth = nextMonday
            }
        case .month:
            nextMonth()
        }
    }
    
    public func previousPeriod() {
        let cal = Calendar.current
        switch viewMode {
        case .day:
            if let prev = cal.date(byAdding: .day, value: -1, to: selectedDate) {
                selectedDate = prev
                displayedMonth = prev
            }
        case .threeDay:
            if let prev = cal.date(byAdding: .day, value: -3, to: selectedDate) {
                selectedDate = prev
                displayedMonth = prev
            }
        case .week:
            let weekday = cal.component(.weekday, from: selectedDate)
            let monOffset = (weekday == 1) ? -6 : (2 - weekday)
            let currentMonday = cal.date(byAdding: .day, value: monOffset, to: cal.startOfDay(for: selectedDate)) ?? selectedDate
            if let prevMonday = cal.date(byAdding: .day, value: -7, to: currentMonday) {
                selectedDate = prevMonday
                displayedMonth = prevMonday
            }
        case .month:
            previousMonth()
        }
    }
    
    public func goToToday() {
        displayedMonth = Date()
        selectedDate = Date()
    }
    
    public func syncWithGoogle() {
        engine.refresh()
        if isMacCalendarSyncEnabled && eventKitEngine.isAuthorized {
            _ = eventKitEngine.fetchEvents(for: selectedDate, matchingEmail: configuredUserEmail)
            mergeAllEvents()
        }
        if let feed = icsEngine.feedURL {
            Task {
                _ = await icsEngine.sync(feedURL: feed)
                await MainActor.run {
                    self.mergeAllEvents()
                }
            }
        }
        if !Self.isTestingEnvironment {
            Task {
                let apiEvents = await apiBridge.fetchAllGoogleCalendarEvents(for: accounts)
                await MainActor.run {
                    if !apiEvents.isEmpty {
                        self.isSignedIn = true
                    }
                    self.mergeAllEvents()
                }
            }
        }
    }
    
    public func signInWithGoogle() {
        openInlineSignIn()
    }
    
    /// Syncs with the native macOS system calendar ONLY if explicitly enabled or requested by the user.
    /// By default (`requestPermissionIfNeeded: false`), this never prompts macOS TCC permission dialogs.
    public func syncWithSystemCalendar(requestPermissionIfNeeded: Bool = false) {
        Task {
            await syncWithSystemCalendarAsync(requestPermissionIfNeeded: requestPermissionIfNeeded)
        }
    }
    
    public func syncWithSystemCalendarAsync(requestPermissionIfNeeded: Bool = false) async {
        if requestPermissionIfNeeded {
            self.isMacCalendarSyncEnabled = true
            let granted = await eventKitEngine.requestAccess()
            if granted {
                _ = eventKitEngine.fetchEvents(for: selectedDate, matchingEmail: configuredUserEmail)
                self.isSignedIn = true
                mergeAllEvents()
            }
        } else if isMacCalendarSyncEnabled && eventKitEngine.isAuthorized {
            _ = eventKitEngine.fetchEvents(for: selectedDate, matchingEmail: configuredUserEmail)
            mergeAllEvents()
        }
        
        // Sync Google Calendar API events and Chrome accounts
        await syncGoogleCalendarAndApiAsync()
    }
    
    /// User-initiated action to explicitly request access to macOS Apple Calendar
    public func requestMacCalendarAccess() {
        syncWithSystemCalendar(requestPermissionIfNeeded: true)
    }
    
    /// Syncs Google Calendar via API Bridge and active browser sessions (Chrome, Polar, Safari, Arc, Brave, Edge).
    /// This NEVER prompts for macOS Apple Calendar (EventKit) permissions.
    public func syncGoogleCalendarAndApiAsync(fromExplicitSignIn: Bool = false) async {
        if isMacCalendarSyncEnabled && eventKitEngine.isAuthorized {
            _ = eventKitEngine.fetchEvents(for: selectedDate, matchingEmail: configuredUserEmail)
            mergeAllEvents()
        }
        
        // Ingest Google Calendar API events if OAuth tokens are available
        if !Self.isTestingEnvironment {
            if let migrated = await apiBridge.migrateLegacyTokenIfNeeded() {
                addAccount(
                    email: migrated.email,
                    displayName: migrated.displayName,
                    avatarURL: migrated.avatarURL,
                    colorHex: nil,
                    isVisible: migrated.isVisible,
                    isAuthenticated: true,
                    tokenFilePath: migrated.tokenFilePath
                )
            }
            for discovered in apiBridge.discoverAuthenticatedAccounts() {
                addAccount(
                    email: discovered.email,
                    displayName: discovered.displayName,
                    avatarURL: discovered.avatarURL,
                    colorHex: nil,
                    isVisible: discovered.isVisible,
                    isAuthenticated: true,
                    tokenFilePath: discovered.tokenFilePath
                )
            }
            await backfillMissingAccountProfiles()
            let apiEvents = await apiBridge.fetchAllGoogleCalendarEvents(for: accounts)
            if !apiEvents.isEmpty {
                self.isSignedIn = true
            }
            
            // Inspect active browser tabs and Chromium/Polar profiles for signed-in Google sessions
            let allowDiskDiscovery = fromExplicitSignIn || isAddingAccountOAuth || isSignedIn || configuredUserEmail != nil
            let browserSnapshot = await engine.syncFromBrowserSession(allowDiskProfileDiscovery: allowDiskDiscovery)
            if browserSnapshot.hasSignedInSession {
                self.isSignedIn = true
                if let primaryEmail = browserSnapshot.email, !primaryEmail.isEmpty {
                    if self.configuredUserEmail == nil {
                        self.configuredUserEmail = primaryEmail
                    }
                    addAccount(
                        email: primaryEmail,
                        displayName: browserSnapshot.displayName,
                        avatarURL: browserSnapshot.avatarURL,
                        isVisible: true,
                        isAuthenticated: true
                    )
                    YTMProfileManager.shared.handleDetectedEmail(
                        primaryEmail,
                        avatarURL: browserSnapshot.avatarURL,
                        displayName: browserSnapshot.displayName
                    )
                    SupabaseService.shared.syncFromGoogleAccount(
                        email: primaryEmail,
                        displayName: browserSnapshot.displayName,
                        avatarURL: browserSnapshot.avatarURL
                    )
                }
                if !browserSnapshot.events.isEmpty {
                    mergeAllEvents(overrideGoogleEvents: browserSnapshot.events)
                }
            }
            
            mergeAllEvents()
        }
        
        // Backfill avatars/names from Chromium browser profiles (Chrome, Polar, Arc, Brave, Edge)
        if fromExplicitSignIn || isAddingAccountOAuth || isSignedIn || configuredUserEmail != nil {
            checkChromeGoogleAccountSync()
        }
    }
    
    /// Checks if user is signed in to Google in Chromium browsers (Chrome, Polar, Arc, Brave, Edge) and syncs the account.
    public func checkChromeGoogleAccountSync() {
        guard !Self.isTestingEnvironment else { return }
        let discovered = GoogleCalendarEngine.discoverChromiumBrowserAccounts()
        guard !discovered.isEmpty else { return }
        
        if let targetEmail = configuredUserEmail?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
           let matched = discovered.first(where: { $0.email == targetEmail }) {
            self.isSignedIn = true
            addAccount(
                email: matched.email,
                displayName: matched.displayName,
                avatarURL: matched.avatarURL,
                isVisible: true,
                isAuthenticated: true
            )
            YTMProfileManager.shared.handleDetectedEmail(
                matched.email,
                avatarURL: matched.avatarURL,
                displayName: matched.displayName
            )
            SupabaseService.shared.syncFromGoogleAccount(
                email: matched.email,
                displayName: matched.displayName,
                avatarURL: matched.avatarURL
            )
        } else if let preferred = discovered.first(where: { $0.isRunning }) ?? discovered.first {
            self.configuredUserEmail = preferred.email
            self.isSignedIn = true
            addAccount(
                email: preferred.email,
                displayName: preferred.displayName,
                avatarURL: preferred.avatarURL,
                isVisible: true,
                isAuthenticated: true
            )
            YTMProfileManager.shared.handleDetectedEmail(
                preferred.email,
                avatarURL: preferred.avatarURL,
                displayName: preferred.displayName
            )
            SupabaseService.shared.syncFromGoogleAccount(
                email: preferred.email,
                displayName: preferred.displayName,
                avatarURL: preferred.avatarURL
            )
        }
        backfillAccountAvatarsFromChromePreferences(discovered: discovered)
    }
    
    private func backfillAccountAvatarsFromChromePreferences(discovered provided: [GoogleCalendarEngine.BrowserGoogleAccountInfo]? = nil) {
        guard !Self.isTestingEnvironment else { return }
        let browserAccounts = provided ?? GoogleCalendarEngine.discoverChromiumBrowserAccounts()
        
        var didUpdate = false
        for info in browserAccounts {
            guard let idx = self.accounts.firstIndex(where: { $0.id == info.email }) else { continue }
            
            if (self.accounts[idx].avatarURL == nil || self.accounts[idx].avatarURL?.isEmpty == true),
               let pic = info.avatarURL, !pic.isEmpty {
                self.accounts[idx].avatarURL = pic
                didUpdate = true
            }
            let localPart = info.email.components(separatedBy: "@").first ?? info.email
            if self.accounts[idx].displayName == localPart,
               let fullName = info.displayName, !fullName.isEmpty {
                self.accounts[idx].displayName = fullName
                didUpdate = true
            }
        }
        for idx in self.accounts.indices {
            if self.accounts[idx].avatarURL == nil || self.accounts[idx].avatarURL?.isEmpty == true {
                let resolved = YTMProfileManager.shared.resolveAvatarForProfile(email: self.accounts[idx].email)
                if let url = resolved.url?.trimmingCharacters(in: .whitespacesAndNewlines), !url.isEmpty {
                    self.accounts[idx].avatarURL = url
                    didUpdate = true
                }
            }
        }
        if didUpdate {
            saveAccounts()
        }
    }
    
    private func backfillMissingAccountProfiles() async {
        guard !Self.isTestingEnvironment else { return }
        backfillAccountAvatarsFromChromePreferences()
        
        var didUpdate = false
        for idx in accounts.indices {
            let needsAvatar = (accounts[idx].avatarURL == nil || accounts[idx].avatarURL?.isEmpty == true)
            let localPart = accounts[idx].email.components(separatedBy: "@").first ?? accounts[idx].email
            let needsName = (accounts[idx].displayName == localPart)
            guard needsAvatar || needsName else { continue }
            guard let profile = await apiBridge.fetchUserProfile(
                for: accounts[idx].email,
                tokenFilePath: accounts[idx].tokenFilePath
            ) else {
                continue
            }
            if needsAvatar, let avatar = profile.avatarURL, !avatar.isEmpty {
                accounts[idx].avatarURL = avatar
                didUpdate = true
            }
            if needsName, let name = profile.displayName, !name.isEmpty {
                accounts[idx].displayName = name
                didUpdate = true
            }
        }
        if didUpdate {
            saveAccounts()
        }
    }
    
    public func openGoogleCalendarInBrowser() {
        engine.openGoogleCalendarInBrowser()
    }
    
    public func openGoogleCalendar() {
        engine.openGoogleCalendarInBrowser()
    }
    
    public func openMacCalendarApp() {
        eventKitEngine.openMacCalendarApp()
    }
    
    public func openInternetAccountsSettings() {
        eventKitEngine.openInternetAccountsSettings()
    }
    
    public func addQuickEvent(
        title: String,
        durationMinutes: Int = 30,
        startHour: Int? = nil,
        startMinute: Int = 0,
        isAllDay: Bool = false,
        addMeetLink: Bool = false,
        description: String? = nil,
        location: String? = nil,
        targetCalendarId: String? = nil,
        colorHex: String? = nil,
        calendarName: String? = nil,
        timeZoneIdentifier: String? = nil
    ) {
        let cal = Calendar.current
        let now = Date()
        
        let start: Date
        let end: Date
        
        if isAllDay {
            var startComponents = cal.dateComponents([.year, .month, .day], from: selectedDate)
            startComponents.hour = 0
            startComponents.minute = 0
            startComponents.second = 0
            let dayStart = cal.date(from: startComponents) ?? cal.startOfDay(for: selectedDate)
            start = dayStart
            end = cal.date(byAdding: .day, value: 1, to: dayStart) ?? dayStart.addingTimeInterval(86400)
        } else {
            // Base start time on selectedDate with specified hour or current hour + 1
            var startComponents = cal.dateComponents([.year, .month, .day], from: selectedDate)
            if let hour = startHour {
                startComponents.hour = hour
                startComponents.minute = startMinute
            } else {
                let nowComponents = cal.dateComponents([.hour, .minute], from: now)
                let targetHour = (nowComponents.hour ?? 12) + 1
                startComponents.hour = min(targetHour, 23)
                startComponents.minute = 0
            }
            startComponents.second = 0
            
            start = cal.date(from: startComponents) ?? now.addingTimeInterval(3600)
            end = start.addingTimeInterval(Double(durationMinutes * 60))
        }
        
        let initialMeet = (addMeetLink && !isAllDay) ? "https://meet.google.com/new" : nil
        let eventDesc = description ?? (isAllDay ? "All-Day Event / Deadline via Morph" : "Created via Morph Dynamic Notch")
        let eventLoc = location ?? (addMeetLink && !isAllDay ? "Google Meet" : nil)
        
        let resolvedTargetAccount = apiBridge.availableCalendars.first(where: { $0.id == targetCalendarId })?.accountEmail
            ?? accounts.first(where: { $0.isVisible })?.email
            ?? configuredUserEmail
        
        // Optimistically create local CalendarEvent
        let localEvent = CalendarEvent(
            id: "local_\(UUID().uuidString)",
            title: title,
            description: eventDesc,
            startTime: start,
            endTime: end,
            isAllDay: isAllDay,
            meetLink: initialMeet,
            location: eventLoc,
            colorHex: colorHex,
            calendarName: calendarName,
            accountEmail: resolvedTargetAccount,
            calendarId: targetCalendarId
        )
        if !events.contains(where: { $0.id == localEvent.id }) {
            events.append(localEvent)
            events.sort(by: { $0.startTime < $1.startTime })
        }
        savePersistedLocalState()
        evaluateUpcomingAlerts()
        
        // 1. Direct Google Calendar REST API event creation (updates user's real Google Calendar)
        if !Self.isTestingEnvironment {
            Task {
                if let apiCreated = await apiBridge.createGoogleCalendarEvent(
                    title: title,
                    startTime: start,
                    endTime: end,
                    isAllDay: isAllDay,
                    description: eventDesc,
                    location: eventLoc,
                    addMeetLink: addMeetLink && !isAllDay,
                    calendarId: targetCalendarId,
                    colorHex: colorHex,
                    calendarName: calendarName,
                    timeZoneIdentifier: timeZoneIdentifier,
                    accountEmail: resolvedTargetAccount
                ) {
                    await MainActor.run {
                        // Replace optimistic local event with real Google Calendar event ID
                        self.events.removeAll(where: { $0.id == localEvent.id })
                        if !self.events.contains(where: { $0.id == apiCreated.id }) {
                            self.events.append(apiCreated)
                            self.events.sort(by: { $0.startTime < $1.startTime })
                        }
                        self.evaluateUpcomingAlerts()
                    }
                }
            }
        }
        
        // 2. Also save to EventKit if authorized and explicitly enabled (and not running in automated tests)
        if !Self.isTestingEnvironment,
           isMacCalendarSyncEnabled,
           eventKitEngine.isAuthorized,
           let created = eventKitEngine.createEvent(
            title: title,
            startDate: start,
            endDate: end,
            description: eventDesc,
            location: eventLoc,
            url: (addMeetLink && !isAllDay) ? URL(string: "https://meet.google.com/new") : nil,
            matchingEmail: configuredUserEmail
           ) {
            self.events.removeAll(where: { $0.id == localEvent.id })
            if !self.events.contains(where: { $0.id == created.id }) {
                self.events.append(created)
                self.events.sort(by: { $0.startTime < $1.startTime })
            }
            self.evaluateUpcomingAlerts()
        }
    }
    
    public func addQuickEvent(
        title: String,
        startTime: Date,
        endTime: Date? = nil,
        durationMinutes: Int = 30,
        isAllDay: Bool = false,
        hasMeetLink: Bool = false,
        description: String? = nil,
        location: String? = nil,
        colorHex: String? = nil,
        targetCalendarId: String? = nil,
        calendarName: String? = nil,
        customMeetLink: String? = nil,
        timeZoneIdentifier: String? = nil,
        attendees: [String] = [],
        isTask: Bool = false,
        targetAccountEmail: String? = nil,
        recurrence: [String]? = nil,
        reminderMinutes: Int? = nil
    ) {
        let cal = Calendar.current
        self.selectedDate = startTime
        
        let start: Date
        let end: Date
        
        if isAllDay {
            let startDay = cal.startOfDay(for: startTime)
            let oneDayEnd = cal.date(byAdding: .day, value: 1, to: startDay) ?? startDay.addingTimeInterval(86400)
            start = startDay
            if let specifiedEnd = endTime, specifiedEnd > oneDayEnd {
                let endDayStart = cal.startOfDay(for: specifiedEnd)
                end = cal.date(byAdding: .day, value: 1, to: endDayStart) ?? endDayStart.addingTimeInterval(86400)
            } else {
                end = oneDayEnd
            }
        } else {
            start = startTime
            if let specifiedEnd = endTime, specifiedEnd > startTime {
                end = specifiedEnd
            } else {
                end = startTime.addingTimeInterval(Double(durationMinutes * 60))
            }
        }
        
        let trimmedLink = customMeetLink?.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedCustomLink = (trimmedLink?.isEmpty == false) ? trimmedLink : nil
        let initialMeet = (isAllDay || isTask) ? nil : (resolvedCustomLink ?? (hasMeetLink ? "https://meet.google.com/new" : nil))
        let eventDesc = description ?? (isTask ? (calendarName ?? "My Tasks") : (isAllDay ? "All-Day Event / Task via Morph" : "Created via Morph Dynamic Notch"))
        let eventLoc = isTask ? nil : (location ?? (initialMeet != nil ? (initialMeet!.lowercased().contains("zoom") ? "Zoom" : "Google Meet") : nil))
        
        let normalizedTargetAcct = targetAccountEmail?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let resolvedTargetAccount = (normalizedTargetAcct?.isEmpty == false ? normalizedTargetAcct : nil)
            ?? (isTask ? apiBridge.availableTaskLists.first(where: { $0.id == targetCalendarId })?.accountEmail : nil)
            ?? apiBridge.availableCalendars.first(where: { $0.id == targetCalendarId })?.accountEmail
            ?? accounts.first(where: { $0.isVisible })?.email
            ?? configuredUserEmail
        
        // Optimistically create local CalendarEvent
        let localEvent = CalendarEvent(
            id: isTask ? "local_gtask_\(UUID().uuidString)" : "local_\(UUID().uuidString)",
            title: title,
            description: eventDesc,
            startTime: start,
            endTime: end,
            isAllDay: isAllDay,
            meetLink: initialMeet,
            location: eventLoc,
            attendees: isTask ? [] : attendees,
            colorHex: colorHex,
            calendarName: calendarName,
            accountEmail: resolvedTargetAccount,
            calendarId: targetCalendarId,
            recurrence: isTask ? nil : recurrence,
            reminderMinutes: isTask ? nil : reminderMinutes
        )
        if !events.contains(where: { $0.id == localEvent.id }) {
            events.append(localEvent)
            events.sort(by: { $0.startTime < $1.startTime })
        }
        savePersistedLocalState()
        evaluateUpcomingAlerts()
        
        // 1. Direct Google Calendar / Tasks REST API creation
        if !Self.isTestingEnvironment {
            Task {
                if isTask {
                    if let apiCreated = await apiBridge.createGoogleTask(
                        title: title,
                        dueDate: start,
                        isAllDay: isAllDay,
                        notes: description,
                        taskListId: targetCalendarId,
                        accountEmail: resolvedTargetAccount
                    ) {
                        await MainActor.run {
                            self.events.removeAll(where: { $0.id == localEvent.id })
                            if !self.events.contains(where: { $0.id == apiCreated.id }) {
                                self.events.append(apiCreated)
                                self.events.sort(by: { $0.startTime < $1.startTime })
                            }
                            self.savePersistedLocalState()
                            self.evaluateUpcomingAlerts()
                        }
                    }
                } else if let apiCreated = await apiBridge.createGoogleCalendarEvent(
                    title: title,
                    startTime: start,
                    endTime: end,
                    isAllDay: isAllDay,
                    description: eventDesc,
                    location: eventLoc,
                    addMeetLink: hasMeetLink && !isAllDay,
                    calendarId: targetCalendarId,
                    colorHex: colorHex,
                    calendarName: calendarName,
                    timeZoneIdentifier: timeZoneIdentifier,
                    accountEmail: resolvedTargetAccount,
                    attendees: attendees,
                    recurrence: recurrence,
                    reminderMinutes: reminderMinutes
                ) {
                    await MainActor.run {
                        self.events.removeAll(where: { $0.id == localEvent.id })
                        if !self.events.contains(where: { $0.id == apiCreated.id }) {
                            self.events.append(apiCreated)
                            self.events.sort(by: { $0.startTime < $1.startTime })
                        }
                        self.evaluateUpcomingAlerts()
                    }
                }
            }
        }
        
        // 2. Also save to EventKit if authorized and explicitly enabled (and not running in automated tests)
        if !isTask,
           !Self.isTestingEnvironment,
           isMacCalendarSyncEnabled,
           eventKitEngine.isAuthorized,
           let created = eventKitEngine.createEvent(
            title: title,
            startDate: start,
            endDate: end,
            description: eventDesc,
            location: eventLoc,
            url: (hasMeetLink && !isAllDay) ? URL(string: "https://meet.google.com/new") : nil,
            matchingEmail: configuredUserEmail
           ) {
            self.events.removeAll(where: { $0.id == localEvent.id })
            if !self.events.contains(where: { $0.id == created.id }) {
                self.events.append(created)
                self.events.sort(by: { $0.startTime < $1.startTime })
            }
            self.evaluateUpcomingAlerts()
        }
    }
    
    private func completionKey(for event: CalendarEvent) -> String {
        let acct = event.accountEmail?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
        return "\(acct)|\(event.id)"
    }
    
    private var shouldPersistLocalState: Bool {
        !Self.isTestingEnvironment || userDefaults !== UserDefaults.standard
    }
    
    private func loadPersistedLocalState() {
        if let savedIDs = userDefaults.array(forKey: kCompletedEventIDsKey) as? [String] {
            self.completedEventIDs = Set(savedIDs)
        }
        if let data = userDefaults.data(forKey: kLocalEventsKey),
           let decoded = try? JSONDecoder().decode([CalendarEvent].self, from: data) {
            for var evt in decoded {
                let key = completionKey(for: evt)
                if completedEventIDs.contains(key) || completedEventIDs.contains(evt.id) {
                    evt.isCompleted = true
                }
                if !self.events.contains(where: { $0.id == evt.id }) {
                    self.events.append(evt)
                }
            }
            self.events.sort(by: { $0.startTime < $1.startTime })
        }
    }
    
    private func savePersistedLocalState() {
        guard shouldPersistLocalState else { return }
        userDefaults.set(Array(completedEventIDs), forKey: kCompletedEventIDsKey)
        let localOnly = self.events.filter { $0.id.hasPrefix("local_") }
        if localOnly.isEmpty {
            userDefaults.removeObject(forKey: kLocalEventsKey)
        } else if let data = try? JSONEncoder().encode(localOnly) {
            userDefaults.set(data, forKey: kLocalEventsKey)
        }
    }
    
    public func toggleTaskCompletion(_ task: CalendarEvent) {
        let newCompleted = !task.isCompleted
        func matches(_ evt: CalendarEvent) -> Bool {
            guard evt.id == task.id else { return false }
            if let taskAcct = task.accountEmail?.lowercased(), !taskAcct.isEmpty,
               let evtAcct = evt.accountEmail?.lowercased(), !evtAcct.isEmpty {
                return taskAcct == evtAcct
            }
            return true
        }

        let key = completionKey(for: task)
        if newCompleted {
            completedEventIDs.insert(key)
            completedEventIDs.insert(task.id)
            cancelSystemNotification(for: task.id)
            if activeAlertEvent?.id == task.id {
                dismissNotchAlert(for: task.id)
            }
        } else {
            completedEventIDs.remove(key)
            completedEventIDs.remove(task.id)
        }

        for idx in self.events.indices where matches(self.events[idx]) {
            self.events[idx].isCompleted = newCompleted
        }
        for idx in self.apiBridge.events.indices where matches(self.apiBridge.events[idx]) {
            self.apiBridge.events[idx].isCompleted = newCompleted
        }
        savePersistedLocalState()
        evaluateUpcomingAlerts()

        if task.id.hasPrefix("gtask_") && !Self.isTestingEnvironment {
            Task {
                let success = await apiBridge.toggleGoogleTaskCompletion(
                    id: task.id,
                    isCompleted: newCompleted,
                    taskListId: task.calendarId,
                    accountEmail: task.accountEmail
                )
                if !success {
                    await MainActor.run {
                        if task.isCompleted {
                            self.completedEventIDs.insert(key)
                            self.completedEventIDs.insert(task.id)
                        } else {
                            self.completedEventIDs.remove(key)
                            self.completedEventIDs.remove(task.id)
                        }
                        for idx in self.events.indices where matches(self.events[idx]) {
                            self.events[idx].isCompleted = task.isCompleted
                        }
                        for idx in self.apiBridge.events.indices where matches(self.apiBridge.events[idx]) {
                            self.apiBridge.events[idx].isCompleted = task.isCompleted
                        }
                        self.savePersistedLocalState()
                    }
                }
            }
        }
    }
    
    public func deleteEvent(id: String, accountEmail: String? = nil) {
        // 1. Record ID and its prefixed/unprefixed variants in deletedEventIDs to prevent resurrection
        let isTask = id.hasPrefix("gtask_")
        let rawId: String
        if id.hasPrefix("gcal_") {
            rawId = String(id.dropFirst(5))
        } else if isTask {
            rawId = String(id.dropFirst(6))
        } else {
            rawId = id
        }
        let normalizedAcct = accountEmail?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if let acct = normalizedAcct, !acct.isEmpty {
            deletedEventIDs.insert("\(acct)|\(id)")
            deletedEventIDs.insert("\(acct)|\(rawId)")
            deletedEventIDs.insert("\(acct)|gcal_\(rawId)")
            deletedEventIDs.insert("\(acct)|gtask_\(rawId)")
        } else {
            deletedEventIDs.insert(id)
            deletedEventIDs.insert(rawId)
            deletedEventIDs.insert("gcal_\(rawId)")
            deletedEventIDs.insert("gtask_\(rawId)")
        }
        
        func matchesTarget(_ evt: CalendarEvent) -> Bool {
            let idMatches = evt.id == id || evt.id == rawId || evt.id == "gcal_\(rawId)" || evt.id == "gtask_\(rawId)"
            guard idMatches else { return false }
            if let acct = normalizedAcct, !acct.isEmpty, let evtAcct = evt.accountEmail?.lowercased() {
                return evtAcct == acct
            }
            return true
        }
        
        let existingEvent = self.events.first(where: matchesTarget) ?? self.apiBridge.events.first(where: matchesTarget)
        let resolvedAcct = normalizedAcct ?? existingEvent?.accountEmail?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        
        // 2. Remove immediately from all in-memory arrays
        self.events.removeAll(where: matchesTarget)
        self.engine.rawEvents.removeAll(where: matchesTarget)
        self.apiBridge.events.removeAll(where: matchesTarget)
        self.eventKitEngine.events.removeAll(where: matchesTarget)
        self.icsEngine.events.removeAll(where: matchesTarget)
        
        if activeAlertEvent?.id == id || activeAlertEvent?.id == rawId || activeAlertEvent?.id == "gcal_\(rawId)" || activeAlertEvent?.id == "gtask_\(rawId)" {
            dismissNotchAlert(for: id)
        }
        cancelSystemNotification(for: id)
        cancelSystemNotification(for: rawId)
        savePersistedLocalState()
        evaluateUpcomingAlerts()
        
        // 3. Dispatch deletion to Google Calendar / Tasks API Bridge
        if !Self.isTestingEnvironment {
            Task {
                if isTask {
                    await apiBridge.deleteGoogleTask(id: id, taskListId: existingEvent?.calendarId, accountEmail: resolvedAcct)
                } else {
                    await apiBridge.deleteGoogleCalendarEvent(id: id, accountEmail: resolvedAcct)
                }
            }
        }
        
        // 4. Dispatch deletion to EventKit if authorized and explicitly enabled
        if !isTask && !Self.isTestingEnvironment && isMacCalendarSyncEnabled && eventKitEngine.isAuthorized {
            eventKitEngine.deleteEvent(id: id, matchingEmail: resolvedAcct ?? configuredUserEmail)
            eventKitEngine.deleteEvent(id: rawId, matchingEmail: resolvedAcct ?? configuredUserEmail)
        }
    }
    
    public func updateEvent(
        id: String,
        title: String,
        startTime: Date,
        endTime: Date,
        isAllDay: Bool = false,
        hasMeetLink: Bool = false,
        description: String? = nil,
        location: String? = nil,
        colorHex: String? = nil,
        targetCalendarId: String? = nil,
        calendarName: String? = nil,
        customMeetLink: String? = nil,
        timeZoneIdentifier: String? = nil,
        attendees: [String] = [],
        isTask: Bool = false,
        targetAccountEmail: String? = nil,
        recurrence: [String]? = nil,
        reminderMinutes: Int? = nil
    ) {
        let effectiveIsTask = isTask || id.hasPrefix("gtask_")
        let rawId: String
        if id.hasPrefix("gcal_") {
            rawId = String(id.dropFirst(5))
        } else if id.hasPrefix("gtask_") {
            rawId = String(id.dropFirst(6))
        } else {
            rawId = id
        }
        let existing = events.first(where: { $0.id == id || $0.id == rawId || $0.id == "gcal_\(rawId)" || $0.id == "gtask_\(rawId)" })
        let trimmedLink = customMeetLink?.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedCustomLink = (trimmedLink?.isEmpty == false) ? trimmedLink : nil
        let resolvedMeet = (isAllDay || effectiveIsTask) ? nil : (resolvedCustomLink ?? (hasMeetLink ? (existing?.meetLink ?? "https://meet.google.com/new") : nil))
        let resolvedDesc = description ?? (effectiveIsTask ? (calendarName ?? existing?.calendarName ?? "My Tasks") : (isAllDay ? "All-Day Event / Task via Morph" : "Created via Morph Dynamic Notch"))
        let resolvedLoc = effectiveIsTask ? nil : (location ?? (resolvedMeet != nil ? (resolvedMeet!.lowercased().contains("zoom") ? "Zoom" : "Google Meet") : nil))

        let normalizedTargetAcct = targetAccountEmail?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let resolvedAccount = (normalizedTargetAcct?.isEmpty == false ? normalizedTargetAcct : nil)
            ?? existing?.accountEmail
            ?? (effectiveIsTask ? apiBridge.availableTaskLists.first(where: { $0.id == targetCalendarId })?.accountEmail : nil)
            ?? apiBridge.availableCalendars.first(where: { $0.id == targetCalendarId })?.accountEmail
            ?? accounts.first(where: { $0.isVisible })?.email
            ?? configuredUserEmail

        let updated = CalendarEvent(
            id: existing?.id ?? id,
            title: title,
            description: resolvedDesc,
            startTime: startTime,
            endTime: endTime,
            isAllDay: isAllDay,
            meetLink: resolvedMeet,
            location: resolvedLoc,
            attendees: effectiveIsTask ? [] : attendees,
            colorHex: colorHex ?? existing?.colorHex,
            calendarName: calendarName ?? existing?.calendarName,
            accountEmail: resolvedAccount,
            calendarId: targetCalendarId ?? existing?.calendarId,
            hasAlerted: existing?.hasAlerted ?? false,
            isCompleted: existing?.isCompleted ?? false,
            recurrence: effectiveIsTask ? nil : (recurrence ?? existing?.recurrence),
            reminderMinutes: effectiveIsTask ? nil : (reminderMinutes ?? existing?.reminderMinutes)
        )

        func replaceIn(_ list: inout [CalendarEvent]) {
            if let idx = list.firstIndex(where: { $0.id == id || $0.id == rawId || $0.id == "gcal_\(rawId)" || $0.id == "gtask_\(rawId)" }) {
                list[idx] = updated
            } else {
                list.append(updated)
            }
            list.sort(by: { $0.startTime < $1.startTime })
        }

        replaceIn(&self.events)
        replaceIn(&self.apiBridge.events)
        replaceIn(&self.engine.rawEvents)
        savePersistedLocalState()
        evaluateUpcomingAlerts()

        if !Self.isTestingEnvironment {
            Task {
                if effectiveIsTask {
                    if let remoteUpdated = await apiBridge.updateGoogleTask(
                        id: id,
                        title: title,
                        dueDate: startTime,
                        isAllDay: isAllDay,
                        notes: description,
                        isCompleted: existing?.isCompleted ?? false,
                        taskListId: targetCalendarId,
                        accountEmail: resolvedAccount
                    ) {
                        await MainActor.run {
                            self.mergeAllEvents()
                            let _ = remoteUpdated
                        }
                    }
                } else if let remoteUpdated = await apiBridge.updateGoogleCalendarEvent(
                    id: id,
                    title: title,
                    startTime: startTime,
                    endTime: endTime,
                    isAllDay: isAllDay,
                    description: resolvedDesc,
                    location: resolvedLoc,
                    addMeetLink: hasMeetLink && !isAllDay,
                    calendarId: targetCalendarId,
                    colorHex: colorHex,
                    calendarName: calendarName,
                    timeZoneIdentifier: timeZoneIdentifier,
                    accountEmail: resolvedAccount,
                    attendees: attendees,
                    recurrence: recurrence ?? existing?.recurrence,
                    reminderMinutes: reminderMinutes ?? existing?.reminderMinutes
                ) {
                    await MainActor.run {
                        self.mergeAllEvents()
                        let _ = remoteUpdated
                    }
                }
            }
        }
    }

    public func deleteEvent(_ event: CalendarEvent) {
        deleteEvent(id: event.id, accountEmail: event.accountEmail)
    }
}

