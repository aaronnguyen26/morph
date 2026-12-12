import Foundation
import Combine
import Network
import AppKit

public struct GoogleCalendarInfo: Identifiable, Hashable, Equatable, Sendable {
    public let id: String
    public let summary: String
    public let isPrimary: Bool
    public let accessRole: String
    public let colorHex: String?
    public let accountEmail: String?
    
    public init(id: String, summary: String, isPrimary: Bool, accessRole: String, colorHex: String? = nil, accountEmail: String? = nil) {
        self.id = id
        self.summary = summary
        self.isPrimary = isPrimary
        self.accessRole = accessRole
        self.colorHex = colorHex
        self.accountEmail = accountEmail
    }
}

@MainActor
public final class GoogleCalendarAPIBridge: ObservableObject {
    public static let shared = GoogleCalendarAPIBridge()
    
    @Published public var isSyncing: Bool = false
    @Published public var isAuthenticated: Bool = false
    @Published public var events: [CalendarEvent] = []
    @Published public var primaryEmail: String?
    @Published public var lastSyncDate: Date?
    @Published public var availableCalendars: [GoogleCalendarInfo] = []
    @Published public var availableTaskLists: [GoogleTaskListInfo] = []
    
    // Map event ID -> Google Calendar ID (e.g. primary or secondary group calendar)
    private var eventCalendarMap: [String: String] = [:]
    // Map event ID -> Account Email
    private var eventAccountMap: [String: String] = [:]
    
    private let clientInfoPath = ("~/.config/google-mcp/oauth_client.json" as NSString).expandingTildeInPath
    private let tokensPath = ("~/.mcp-auth/mcp-remote-v1/f257e7d5e7cfcb809c421abe8c7962ae_tokens.json" as NSString).expandingTildeInPath
    private let calendarTokensDir = ("~/.config/morph/calendar_tokens" as NSString).expandingTildeInPath
    
    private var accessToken: String?
    private var tokenExpiry: Date?
    private var accountAccessTokens: [String: (token: String, expiry: Date)] = [:]
    private var accountEventsCache: [String: [CalendarEvent]] = [:]
    private var accountCalendarsCache: [String: [GoogleCalendarInfo]] = [:]
    private var accountTaskListsCache: [String: [GoogleTaskListInfo]] = [:]
    private var pendingOAuthCancel: (() -> Void)?
    public private(set) var currentOAuthURL: URL?
    
    private static var isTestingEnvironment: Bool {
        return MorphEnvironment.isTestingEnvironment
    }
    
    public init() {
        if !Self.isTestingEnvironment {
            checkTokenAvailability()
        }
    }
    
    public func checkTokenAvailability() {
        if FileManager.default.fileExists(atPath: tokensPath) || !discoverAuthenticatedAccounts().isEmpty {
            self.isAuthenticated = true
        }
    }
    
    public func sanitizedTokenPath(for email: String) -> String {
        let clean = email.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let safe = clean.replacingOccurrences(of: "[^a-z0-9._-]", with: "_", options: .regularExpression)
        return (calendarTokensDir as NSString).appendingPathComponent("\(safe).json")
    }
    
    public func removeToken(for email: String) {
        let clean = email.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        accountAccessTokens.removeValue(forKey: clean)
        accountEventsCache.removeValue(forKey: clean)
        accountCalendarsCache.removeValue(forKey: clean)
        accountTaskListsCache.removeValue(forKey: clean)
        rebuildPublishedCollectionsFromCache()
        let path = sanitizedTokenPath(for: clean)
        if FileManager.default.fileExists(atPath: path) {
            try? FileManager.default.removeItem(atPath: path)
        }
    }
    
    /// Discovers any persisted per-account OAuth token files in `~/.config/morph/calendar_tokens`
    /// as well as the legacy `~/.mcp-auth/mcp-remote-v1/` calendar token.
    public func discoverAuthenticatedAccounts() -> [CalendarAccount] {
        var discovered: [CalendarAccount] = []
        var seenEmails = Set<String>()
        var seenRefreshTokens = Set<String>()
        let fm = FileManager.default
        
        if fm.fileExists(atPath: calendarTokensDir),
           let files = try? fm.contentsOfDirectory(atPath: calendarTokensDir) {
            for file in files.sorted() where file.hasSuffix(".json") {
                let fullPath = (calendarTokensDir as NSString).appendingPathComponent(file)
                if let data = try? Data(contentsOf: URL(fileURLWithPath: fullPath)),
                   let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                   let email = (json["email"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
                   !email.isEmpty,
                   !seenEmails.contains(email) {
                    seenEmails.insert(email)
                    if let rt = json["refresh_token"] as? String, !rt.isEmpty {
                        seenRefreshTokens.insert(rt)
                    }
                    let color = CalendarAccount.accountPalette[discovered.count % CalendarAccount.accountPalette.count]
                    let displayName = json["display_name"] as? String
                    let avatarURL = json["avatar_url"] as? String
                    discovered.append(CalendarAccount(
                        email: email,
                        displayName: displayName,
                        avatarURL: avatarURL,
                        colorHex: color,
                        isVisible: true,
                        isAuthenticated: true,
                        tokenFilePath: fullPath
                    ))
                }
            }
        }
        
        if fm.fileExists(atPath: tokensPath),
           let data = try? Data(contentsOf: URL(fileURLWithPath: tokensPath)),
           let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let rt = json["refresh_token"] as? String, !rt.isEmpty,
           !seenRefreshTokens.contains(rt) {
            let legacyEmail = (json["email"] as? String ?? primaryEmail)?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if let email = legacyEmail, !email.isEmpty, !seenEmails.contains(email) {
                seenEmails.insert(email)
                let color = CalendarAccount.accountPalette[discovered.count % CalendarAccount.accountPalette.count]
                let displayName = json["display_name"] as? String
                let avatarURL = json["avatar_url"] as? String
                discovered.append(CalendarAccount(
                    email: email,
                    displayName: displayName,
                    avatarURL: avatarURL,
                    colorHex: color,
                    isVisible: true,
                    isAuthenticated: true,
                    tokenFilePath: tokensPath
                ))
            }
        }
        
        return discovered
    }
    
    /// Migrates the legacy `~/.mcp-auth/mcp-remote-v1/` OAuth token into `~/.config/morph/calendar_tokens/<sanitized_email>.json`
    /// if it exists and no per-account token file for it exists yet.
    @discardableResult
    public func migrateLegacyTokenIfNeeded() async -> CalendarAccount? {
        guard !Self.isTestingEnvironment else { return nil }
        let fm = FileManager.default
        guard fm.fileExists(atPath: tokensPath),
              let legacyData = try? Data(contentsOf: URL(fileURLWithPath: tokensPath)),
              let legacyJson = try? JSONSerialization.jsonObject(with: legacyData) as? [String: Any],
              let refreshToken = legacyJson["refresh_token"] as? String, !refreshToken.isEmpty else {
            return nil
        }
        
        // Check if calendarTokensDir already has a token for this email or refresh_token
        if let existingEmail = (legacyJson["email"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
           !existingEmail.isEmpty,
           fm.fileExists(atPath: sanitizedTokenPath(for: existingEmail)) {
            return nil
        }
        if fm.fileExists(atPath: calendarTokensDir),
           let files = try? fm.contentsOfDirectory(atPath: calendarTokensDir) {
            for file in files where file.hasSuffix(".json") {
                let fullPath = (calendarTokensDir as NSString).appendingPathComponent(file)
                if let data = try? Data(contentsOf: URL(fileURLWithPath: fullPath)),
                   let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                   let existingRT = json["refresh_token"] as? String,
                   existingRT == refreshToken {
                    return nil
                }
            }
        }
        
        guard let clientData = try? Data(contentsOf: URL(fileURLWithPath: clientInfoPath)),
              let clientJson = try? JSONSerialization.jsonObject(with: clientData) as? [String: Any],
              let clientId = clientJson["client_id"] as? String,
              let clientSecret = clientJson["client_secret"] as? String else {
            return nil
        }
        
        var tokenReq = URLRequest(url: URL(string: "https://oauth2.googleapis.com/token")!)
        tokenReq.httpMethod = "POST"
        tokenReq.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        var bodyComp = URLComponents()
        bodyComp.queryItems = [
            URLQueryItem(name: "client_id", value: clientId),
            URLQueryItem(name: "client_secret", value: clientSecret),
            URLQueryItem(name: "refresh_token", value: refreshToken),
            URLQueryItem(name: "grant_type", value: "refresh_token")
        ]
        tokenReq.httpBody = bodyComp.percentEncodedQuery?.data(using: .utf8)
        
        guard let (tokenData, tokenResp) = try? await URLSession.shared.data(for: tokenReq),
              let tokenHttp = tokenResp as? HTTPURLResponse, tokenHttp.statusCode == 200,
              let refreshedJson = try? JSONSerialization.jsonObject(with: tokenData) as? [String: Any],
              let newAccessToken = refreshedJson["access_token"] as? String else {
            return nil
        }
        
        let expiresIn = (refreshedJson["expires_in"] as? Double) ?? 3600.0
        let expiryDate = Date().addingTimeInterval(expiresIn)
        
        // Resolve email, display name, and avatar via userinfo, falling back to primary calendarList id
        var resolvedEmail = (legacyJson["email"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        var resolvedName = (legacyJson["display_name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        var resolvedAvatarURL = (legacyJson["avatar_url"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        if resolvedEmail == nil || resolvedEmail?.isEmpty == true || resolvedAvatarURL == nil || resolvedAvatarURL?.isEmpty == true {
            var userInfoReq = URLRequest(url: URL(string: "https://www.googleapis.com/oauth2/v2/userinfo")!)
            userInfoReq.setValue("Bearer \(newAccessToken)", forHTTPHeaderField: "Authorization")
            if let (uData, uResp) = try? await URLSession.shared.data(for: userInfoReq),
               let uHttp = uResp as? HTTPURLResponse, uHttp.statusCode == 200,
               let uJson = try? JSONSerialization.jsonObject(with: uData) as? [String: Any] {
                if (resolvedEmail == nil || resolvedEmail?.isEmpty == true),
                   let email = (uJson["email"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
                   !email.isEmpty {
                    resolvedEmail = email
                }
                if (resolvedName == nil || resolvedName?.isEmpty == true),
                   let name = (uJson["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                   !name.isEmpty {
                    resolvedName = name
                }
                if (resolvedAvatarURL == nil || resolvedAvatarURL?.isEmpty == true),
                   let picture = (uJson["picture"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                   !picture.isEmpty {
                    resolvedAvatarURL = picture
                }
            }
        }
        if resolvedEmail == nil || resolvedEmail?.isEmpty == true {
            var calReq = URLRequest(url: URL(string: "https://www.googleapis.com/calendar/v3/users/me/calendarList?maxResults=250")!)
            calReq.setValue("Bearer \(newAccessToken)", forHTTPHeaderField: "Authorization")
            if let (cData, cResp) = try? await URLSession.shared.data(for: calReq),
               let cHttp = cResp as? HTTPURLResponse, cHttp.statusCode == 200,
               let cJson = try? JSONSerialization.jsonObject(with: cData) as? [String: Any],
               let items = cJson["items"] as? [[String: Any]],
               let primaryId = (items.first(where: { ($0["primary"] as? Bool) == true })?["id"] as? String)?
                .trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
               !primaryId.isEmpty {
                resolvedEmail = primaryId
            }
        }
        
        guard let finalEmail = resolvedEmail, !finalEmail.isEmpty else {
            return nil
        }
        
        let savePath = sanitizedTokenPath(for: finalEmail)
        if fm.fileExists(atPath: savePath) {
            return nil
        }
        
        try? fm.createDirectory(atPath: calendarTokensDir, withIntermediateDirectories: true)
        var migratedTokens = legacyJson
        migratedTokens["access_token"] = newAccessToken
        migratedTokens["refresh_token"] = refreshToken
        migratedTokens["expires_in"] = Int(expiresIn)
        migratedTokens["expires_at"] = Int(Date().timeIntervalSince1970 * 1000.0) + Int(expiresIn * 1000.0)
        migratedTokens["email"] = finalEmail
        if let resolvedName, !resolvedName.isEmpty {
            migratedTokens["display_name"] = resolvedName
        }
        if let resolvedAvatarURL, !resolvedAvatarURL.isEmpty {
            migratedTokens["avatar_url"] = resolvedAvatarURL
        }
        if let serialized = try? JSONSerialization.data(withJSONObject: migratedTokens, options: [.prettyPrinted]) {
            try? serialized.write(to: URL(fileURLWithPath: savePath))
        }
        
        self.accountAccessTokens[finalEmail] = (newAccessToken, expiryDate)
        self.isAuthenticated = true
        if self.primaryEmail == nil {
            self.primaryEmail = finalEmail
        }
        
        let existingCount = discoverAuthenticatedAccounts().count
        let color = CalendarAccount.accountPalette[max(0, existingCount - 1) % CalendarAccount.accountPalette.count]
        return CalendarAccount(
            email: finalEmail,
            displayName: resolvedName,
            avatarURL: resolvedAvatarURL,
            colorHex: color,
            isVisible: true,
            isAuthenticated: true,
            tokenFilePath: savePath,
            lastSyncDate: Date()
        )
    }
    
    /// Fetches Google profile metadata (`name`, `picture`) for an authenticated account and persists it
    /// to the account's token file so avatars survive restarts.
    public func fetchUserProfile(for accountEmail: String, tokenFilePath: String? = nil) async -> (displayName: String?, avatarURL: String?)? {
        guard !Self.isTestingEnvironment else { return nil }
        let normalizedEmail = accountEmail.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !normalizedEmail.isEmpty,
              let token = await ensureValidAccessToken(for: normalizedEmail, tokenFilePath: tokenFilePath) else {
            return nil
        }
        
        var userInfoReq = URLRequest(url: URL(string: "https://www.googleapis.com/oauth2/v2/userinfo")!)
        userInfoReq.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        guard let (uData, uResp) = try? await URLSession.shared.data(for: userInfoReq),
              let uHttp = uResp as? HTTPURLResponse, uHttp.statusCode == 200,
              let uJson = try? JSONSerialization.jsonObject(with: uData) as? [String: Any] else {
            return nil
        }
        
        let displayName = (uJson["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let avatarURL = (uJson["picture"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        
        let resolvedPath: String? = {
            if let explicit = tokenFilePath, FileManager.default.fileExists(atPath: explicit) {
                return explicit
            }
            let perAccount = sanitizedTokenPath(for: normalizedEmail)
            if FileManager.default.fileExists(atPath: perAccount) {
                return perAccount
            }
            return nil
        }()
        if let path = resolvedPath,
           let data = try? Data(contentsOf: URL(fileURLWithPath: path)),
           var json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            var didChange = false
            if let displayName, !displayName.isEmpty, (json["display_name"] as? String) != displayName {
                json["display_name"] = displayName
                didChange = true
            }
            if let avatarURL, !avatarURL.isEmpty, (json["avatar_url"] as? String) != avatarURL {
                json["avatar_url"] = avatarURL
                didChange = true
            }
            if didChange, let updated = try? JSONSerialization.data(withJSONObject: json, options: [.prettyPrinted]) {
                try? updated.write(to: URL(fileURLWithPath: path))
            }
        }
        
        return (
            displayName: (displayName?.isEmpty == false) ? displayName : nil,
            avatarURL: (avatarURL?.isEmpty == false) ? avatarURL : nil
        )
    }
    
    public func ensureValidAccessToken(for accountEmail: String? = nil, tokenFilePath: String? = nil) async -> String? {
        let rawEmail = accountEmail?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let normalizedEmail = (rawEmail?.isEmpty == false) ? rawEmail : nil
        if let email = normalizedEmail, let cached = accountAccessTokens[email], cached.expiry > Date().addingTimeInterval(60) {
            return cached.token
        }
        if normalizedEmail == nil, let token = accessToken, let expiry = tokenExpiry, expiry > Date().addingTimeInterval(60) {
            return token
        }
        
        guard let clientData = try? Data(contentsOf: URL(fileURLWithPath: clientInfoPath)),
              let clientJson = try? JSONSerialization.jsonObject(with: clientData) as? [String: Any],
              let clientId = clientJson["client_id"] as? String,
              let clientSecret = clientJson["client_secret"] as? String else {
            return nil
        }
        
        let resolvedTokenPath: String
        if let explicit = tokenFilePath, FileManager.default.fileExists(atPath: explicit) {
            resolvedTokenPath = explicit
        } else if let email = normalizedEmail, FileManager.default.fileExists(atPath: sanitizedTokenPath(for: email)) {
            resolvedTokenPath = sanitizedTokenPath(for: email)
        } else if normalizedEmail == nil {
            resolvedTokenPath = tokensPath
        } else {
            return nil
        }
        
        guard let tokensData = try? Data(contentsOf: URL(fileURLWithPath: resolvedTokenPath)),
              let tokensJson = try? JSONSerialization.jsonObject(with: tokensData) as? [String: Any],
              let refreshToken = tokensJson["refresh_token"] as? String else {
            return nil
        }
        
        var request = URLRequest(url: URL(string: "https://oauth2.googleapis.com/token")!)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        
        var comp = URLComponents()
        comp.queryItems = [
            URLQueryItem(name: "client_id", value: clientId),
            URLQueryItem(name: "client_secret", value: clientSecret),
            URLQueryItem(name: "refresh_token", value: refreshToken),
            URLQueryItem(name: "grant_type", value: "refresh_token")
        ]
        request.httpBody = comp.percentEncodedQuery?.data(using: .utf8)
        
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse, http.statusCode == 200,
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let newAccessToken = json["access_token"] as? String else {
                return nil
            }
            
            let expiresIn = (json["expires_in"] as? Double) ?? 3600.0
            let expiryDate = Date().addingTimeInterval(expiresIn)
            if let email = normalizedEmail {
                self.accountAccessTokens[email] = (newAccessToken, expiryDate)
            } else {
                self.accessToken = newAccessToken
                self.tokenExpiry = expiryDate
            }
            self.isAuthenticated = true
            
            // Persist updated token to disk to keep auth in sync
            var updatedTokens = tokensJson
            updatedTokens["access_token"] = newAccessToken
            updatedTokens["expires_in"] = Int(expiresIn)
            updatedTokens["expires_at"] = Int(Date().timeIntervalSince1970 * 1000.0) + Int(expiresIn * 1000.0)
            if let updatedData = try? JSONSerialization.data(withJSONObject: updatedTokens, options: [.prettyPrinted]) {
                try? updatedData.write(to: URL(fileURLWithPath: resolvedTokenPath))
            }
            
            return newAccessToken
        } catch {
            return nil
        }
    }
    
    public func fetchAllGoogleCalendarEvents() async -> [CalendarEvent] {
        guard let token = await ensureValidAccessToken() else {
            return []
        }
        
        isSyncing = true
        defer { isSyncing = false }
        
        let result = await fetchCalendarsAndEvents(using: token, accountEmail: primaryEmail)
        self.availableCalendars = result.calendars
        self.availableTaskLists = result.taskLists
        if let primaryCal = result.calendars.first(where: { $0.isPrimary }) {
            self.primaryEmail = primaryCal.id
        }
        let resolvedEmail = self.primaryEmail ?? result.calendars.first(where: { $0.isPrimary })?.id
        let taggedEvents = result.events.map { evt -> CalendarEvent in
            var copy = evt
            if copy.accountEmail == nil {
                copy.accountEmail = resolvedEmail
            }
            if let email = resolvedEmail {
                self.eventAccountMap[evt.id] = email
                let rawId = evt.id.hasPrefix("gcal_") ? String(evt.id.dropFirst(5)) : (evt.id.hasPrefix("gtask_") ? String(evt.id.dropFirst(6)) : evt.id)
                self.eventAccountMap[rawId] = email
            }
            return copy
        }
        self.events = taggedEvents
        if let email = resolvedEmail?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), !email.isEmpty {
            self.accountCalendarsCache[email] = result.calendars
            self.accountTaskListsCache[email] = result.taskLists
            self.accountEventsCache[email] = taggedEvents
        }
        self.lastSyncDate = Date()
        return taggedEvents
    }
    
    private func rebuildPublishedCollectionsFromCache(allowedEmails: Set<String>? = nil) {
        let keysToInclude: [String]
        if let allowed = allowedEmails {
            keysToInclude = accountEventsCache.keys.filter { allowed.contains($0) }.sorted()
        } else {
            keysToInclude = accountEventsCache.keys.sorted()
        }
        let calKeysToInclude: [String]
        if let allowed = allowedEmails {
            calKeysToInclude = accountCalendarsCache.keys.filter { allowed.contains($0) }.sorted()
        } else {
            calKeysToInclude = accountCalendarsCache.keys.sorted()
        }
        let taskListKeysToInclude: [String]
        if let allowed = allowedEmails {
            taskListKeysToInclude = accountTaskListsCache.keys.filter { allowed.contains($0) }.sorted()
        } else {
            taskListKeysToInclude = accountTaskListsCache.keys.sorted()
        }
        
        var allCalendars: [GoogleCalendarInfo] = []
        for key in calKeysToInclude {
            if let cals = accountCalendarsCache[key] {
                allCalendars.append(contentsOf: cals)
            }
        }
        
        var allTaskLists: [GoogleTaskListInfo] = []
        for key in taskListKeysToInclude {
            if let lists = accountTaskListsCache[key] {
                allTaskLists.append(contentsOf: lists)
            }
        }
        
        // Deduplicate cross-account identical events (gcal_<id> / gtask_<id>) across visible accounts
        // so shared/subscribed calendars don't double events in the unified view.
        var allEvents: [CalendarEvent] = []
        var seenEventIDs = Set<String>()
        for key in keysToInclude {
            guard let evts = accountEventsCache[key] else { continue }
            for evt in evts {
                if !seenEventIDs.contains(evt.id) {
                    seenEventIDs.insert(evt.id)
                    allEvents.append(evt)
                }
            }
        }
        
        allEvents.sort(by: { $0.startTime < $1.startTime })
        self.availableCalendars = allCalendars
        self.availableTaskLists = allTaskLists
        self.events = allEvents
    }
    
    /// Fetches calendars and events across all enabled ("Use in Google Calendar" = ON) Google accounts concurrently,
    /// tagging every calendar and event with its owning `accountEmail` and `calendarId`, while preserving caches for disabled accounts.
    public func fetchAllGoogleCalendarEvents(for accounts: [CalendarAccount]) async -> [CalendarEvent] {
        if accounts.isEmpty {
            return await fetchAllGoogleCalendarEvents()
        }
        
        let accountEmails = Set(accounts.map { $0.email.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() })
        // Prune caches for accounts that were removed entirely, while preserving disabled accounts' caches
        for cachedKey in Array(accountEventsCache.keys) where !accountEmails.contains(cachedKey) {
            accountEventsCache.removeValue(forKey: cachedKey)
        }
        for cachedKey in Array(accountCalendarsCache.keys) where !accountEmails.contains(cachedKey) {
            accountCalendarsCache.removeValue(forKey: cachedKey)
        }
        for cachedKey in Array(accountTaskListsCache.keys) where !accountEmails.contains(cachedKey) {
            accountTaskListsCache.removeValue(forKey: cachedKey)
        }
        
        let authAccounts = accounts.filter { $0.isVisible && ($0.isAuthenticated || $0.tokenFilePath != nil) }
        if authAccounts.isEmpty {
            rebuildPublishedCollectionsFromCache(allowedEmails: accountEmails)
            return self.events
        }
        
        isSyncing = true
        defer { isSyncing = false }
        
        var accountTokens: [(account: CalendarAccount, token: String)] = []
        for account in authAccounts {
            if let validToken = await ensureValidAccessToken(for: account.email, tokenFilePath: account.tokenFilePath) {
                accountTokens.append((account, validToken))
            }
        }
        
        let results = await withTaskGroup(of: (String, [GoogleCalendarInfo], [GoogleTaskListInfo], [CalendarEvent]).self) { group in
            for pair in accountTokens {
                let acctEmail = pair.account.email
                let token = pair.token
                group.addTask {
                    let fetched = await Self.fetchCalendarsAndEventsStatic(using: token, accountEmail: acctEmail)
                    return (acctEmail, fetched.calendars, fetched.taskLists, fetched.events)
                }
            }
            var collected: [(String, [GoogleCalendarInfo], [GoogleTaskListInfo], [CalendarEvent])] = []
            for await item in group {
                collected.append(item)
            }
            return collected
        }
        
        for (acctEmail, cals, taskLists, evts) in results {
            let normalizedKey = acctEmail.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            self.accountCalendarsCache[normalizedKey] = cals
            self.accountTaskListsCache[normalizedKey] = taskLists
            self.accountEventsCache[normalizedKey] = evts
            
            for evt in evts {
                let rawId = evt.id.hasPrefix("gcal_") ? String(evt.id.dropFirst(5)) : (evt.id.hasPrefix("gtask_") ? String(evt.id.dropFirst(6)) : evt.id)
                let scopedKey = "\(normalizedKey)|\(rawId)"
                if let calId = evt.calendarId {
                    self.eventCalendarMap[scopedKey] = calId
                    self.eventCalendarMap[evt.id] = calId
                    self.eventCalendarMap[rawId] = calId
                }
                self.eventAccountMap[scopedKey] = acctEmail
                self.eventAccountMap[evt.id] = acctEmail
                self.eventAccountMap[rawId] = acctEmail
            }
        }
        
        rebuildPublishedCollectionsFromCache(allowedEmails: accountEmails)
        if self.primaryEmail == nil {
            self.primaryEmail = authAccounts.first?.email ?? self.availableCalendars.first(where: { $0.isPrimary })?.id
        }
        self.lastSyncDate = Date()
        return self.events
    }
    
    private func fetchCalendarsAndEvents(
        using token: String,
        accountEmail: String?
    ) async -> (calendars: [GoogleCalendarInfo], taskLists: [GoogleTaskListInfo], events: [CalendarEvent]) {
        let fetched = await Self.fetchCalendarsAndEventsStatic(using: token, accountEmail: accountEmail)
        for evt in fetched.events {
            let rawId = evt.id.hasPrefix("gcal_") ? String(evt.id.dropFirst(5)) : (evt.id.hasPrefix("gtask_") ? String(evt.id.dropFirst(6)) : evt.id)
            if let calId = evt.calendarId {
                self.eventCalendarMap[rawId] = calId
                self.eventCalendarMap[evt.id] = calId
                if let acct = evt.accountEmail?.lowercased() {
                    self.eventCalendarMap["\(acct)|\(rawId)"] = calId
                }
            }
            if let acct = evt.accountEmail {
                self.eventAccountMap[rawId] = acct
                self.eventAccountMap[evt.id] = acct
                self.eventAccountMap["\(acct.lowercased())|\(rawId)"] = acct
            }
        }
        return fetched
    }
    
    private nonisolated static func fetchCalendarsAndEventsStatic(
        using token: String,
        accountEmail: String?
    ) async -> (calendars: [GoogleCalendarInfo], taskLists: [GoogleTaskListInfo], events: [CalendarEvent]) {
        // 1. Fetch paginated calendar list (maxResults=250)
        var items: [[String: Any]] = []
        var calPageToken: String? = nil
        var calPageCount = 0
        repeat {
            var calComp = URLComponents(string: "https://www.googleapis.com/calendar/v3/users/me/calendarList")!
            var calQuery = [URLQueryItem(name: "maxResults", value: "250")]
            if let pt = calPageToken, !pt.isEmpty {
                calQuery.append(URLQueryItem(name: "pageToken", value: pt))
            }
            calComp.queryItems = calQuery
            guard let calURL = calComp.url else { break }
            
            var calListReq = URLRequest(url: calURL)
            calListReq.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            
            guard let (calListData, calListResp) = try? await URLSession.shared.data(for: calListReq),
                  let http = calListResp as? HTTPURLResponse, http.statusCode == 200,
                  let calListJson = try? JSONSerialization.jsonObject(with: calListData) as? [String: Any],
                  let pageItems = calListJson["items"] as? [[String: Any]] else {
                if calPageCount == 0 {
                    return ([], [], [])
                }
                break
            }
            
            items.append(contentsOf: pageItems)
            calPageToken = calListJson["nextPageToken"] as? String
            calPageCount += 1
        } while calPageToken != nil && !calPageToken!.isEmpty && calPageCount < 20
        
        let resolvedAccountEmail = accountEmail
            ?? (items.first(where: { ($0["primary"] as? Bool) == true })?["id"] as? String)
        
        // Ingest available calendars list
        var loadedCalendars: [GoogleCalendarInfo] = []
        for c in items {
            guard let id = c["id"] as? String else { continue }
            let summary = (c["summary"] as? String) ?? id
            let isPrimary = (c["primary"] as? Bool) ?? false
            let accessRole = (c["accessRole"] as? String) ?? "reader"
            let bg = c["backgroundColor"] as? String
            loadedCalendars.append(GoogleCalendarInfo(
                id: id,
                summary: summary,
                isPrimary: isPrimary,
                accessRole: accessRole,
                colorHex: bg,
                accountEmail: resolvedAccountEmail
            ))
        }
        
        // 2. Fetch paginated events across all calendars for [-30 days ... +90 days]
        let now = Date()
        let startQueryDate = now.addingTimeInterval(-86400 * 30)
        let endQueryDate = now.addingTimeInterval(86400 * 90)
        
        let isoFormatter = ISO8601DateFormatter()
        let timeMinStr = isoFormatter.string(from: startQueryDate)
        let timeMaxStr = isoFormatter.string(from: endQueryDate)
        
        var combinedEvents: [CalendarEvent] = []
        var seenIDs = Set<String>()
        
        for cal in items {
            guard let calId = cal["id"] as? String,
                  let encodedId = calId.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) else { continue }
            let calSummary = (cal["summary"] as? String) ?? "Google Calendar"
            
            var evtPageToken: String? = nil
            var evtPageCount = 0
            repeat {
                var evtComp = URLComponents(string: "https://www.googleapis.com/calendar/v3/calendars/\(encodedId)/events")!
                var evtQuery = [
                    URLQueryItem(name: "timeMin", value: timeMinStr),
                    URLQueryItem(name: "timeMax", value: timeMaxStr),
                    URLQueryItem(name: "singleEvents", value: "true"),
                    URLQueryItem(name: "orderBy", value: "startTime"),
                    URLQueryItem(name: "maxResults", value: "250")
                ]
                if let pt = evtPageToken, !pt.isEmpty {
                    evtQuery.append(URLQueryItem(name: "pageToken", value: pt))
                }
                evtComp.queryItems = evtQuery
                guard let url = evtComp.url else { break }
                
                var eventReq = URLRequest(url: url)
                eventReq.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
                
                guard let (evtData, evtResp) = try? await URLSession.shared.data(for: eventReq),
                      let evtHttp = evtResp as? HTTPURLResponse, evtHttp.statusCode == 200,
                      let evtJson = try? JSONSerialization.jsonObject(with: evtData) as? [String: Any],
                      let eventItems = evtJson["items"] as? [[String: Any]] else {
                    break
                }
                
                for item in eventItems {
                    guard let id = item["id"] as? String, !seenIDs.contains(id) else { continue }
                    seenIDs.insert(id)
                    
                    let title = (item["summary"] as? String) ?? "Untitled Event"
                    let desc = (item["description"] as? String) ?? ""
                    let loc = item["location"] as? String
                    let meet = (item["hangoutLink"] as? String) ?? Self.extractMeetLink(from: desc) ?? Self.extractMeetLink(from: loc ?? "")
                    
                    var start = now
                    var end = now.addingTimeInterval(1800)
                    var isAllDay = false
                    
                    if let startDict = item["start"] as? [String: Any] {
                        if let dtStr = startDict["dateTime"] as? String, let parsed = isoFormatter.date(from: dtStr) {
                            start = parsed
                        } else if let dStr = startDict["date"] as? String {
                            let df = DateFormatter()
                            df.dateFormat = "yyyy-MM-dd"
                            df.timeZone = TimeZone.current
                            if let parsed = df.date(from: dStr) {
                                start = parsed
                                isAllDay = true
                            }
                        }
                    }
                    
                    if let endDict = item["end"] as? [String: Any] {
                        if let dtStr = endDict["dateTime"] as? String, let parsed = isoFormatter.date(from: dtStr) {
                            end = parsed
                        } else if let dStr = endDict["date"] as? String {
                            let df = DateFormatter()
                            df.dateFormat = "yyyy-MM-dd"
                            df.timeZone = TimeZone.current
                            if let parsed = df.date(from: dStr) {
                                end = parsed
                            }
                        }
                    }
                    
                    let colorId = item["colorId"] as? String
                    let resolvedColorHex = GoogleCalendarColor.hexForColorId(colorId)
                        ?? (cal["backgroundColor"] as? String)
                    let attendees: [String] = (item["attendees"] as? [[String: Any]])?
                        .compactMap { ($0["email"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) }
                        .filter { !$0.isEmpty } ?? []
                    let recurrence = item["recurrence"] as? [String]
                    var parsedReminderMinutes: Int? = nil
                    if let remindersDict = item["reminders"] as? [String: Any],
                       let useDefault = remindersDict["useDefault"] as? Bool, !useDefault,
                       let overrides = remindersDict["overrides"] as? [[String: Any]],
                       let firstMinutes = overrides.first?["minutes"] as? Int {
                        parsedReminderMinutes = firstMinutes
                    }
                    
                    let event = CalendarEvent(
                        id: "gcal_\(id)",
                        title: title,
                        description: desc.isEmpty ? calSummary : "\(calSummary) • \(desc)",
                        startTime: start,
                        endTime: end,
                        isAllDay: isAllDay,
                        meetLink: meet,
                        location: loc ?? (meet != nil ? "Google Meet" : nil),
                        attendees: attendees,
                        colorHex: resolvedColorHex,
                        calendarName: calSummary,
                        accountEmail: resolvedAccountEmail,
                        calendarId: calId,
                        recurrence: recurrence,
                        reminderMinutes: parsedReminderMinutes
                    )
                    combinedEvents.append(event)
                }
                
                evtPageToken = evtJson["nextPageToken"] as? String
                evtPageCount += 1
            } while evtPageToken != nil && !evtPageToken!.isEmpty && evtPageCount < 20
        }
        
        // 3. Fetch Google Tasks per account (gracefully ignore 401/403 if older token lacks tasks scope)
        let tasksResult = await fetchGoogleTasksStatic(using: token, accountEmail: resolvedAccountEmail, now: now)
        combinedEvents.append(contentsOf: tasksResult.events)
        
        combinedEvents.sort(by: { $0.startTime < $1.startTime })
        return (loadedCalendars, tasksResult.taskLists, combinedEvents)
    }
    
    private nonisolated static func fetchGoogleTasksStatic(
        using token: String,
        accountEmail: String?,
        now: Date
    ) async -> (taskLists: [GoogleTaskListInfo], events: [CalendarEvent]) {
        var taskLists: [[String: Any]] = []
        var listPageToken: String? = nil
        var listPageCount = 0
        repeat {
            var listComp = URLComponents(string: "https://tasks.googleapis.com/tasks/v1/users/@me/lists")!
            var listQuery = [URLQueryItem(name: "maxResults", value: "100")]
            if let pt = listPageToken, !pt.isEmpty {
                listQuery.append(URLQueryItem(name: "pageToken", value: pt))
            }
            listComp.queryItems = listQuery
            guard let listURL = listComp.url else { break }
            
            var listReq = URLRequest(url: listURL)
            listReq.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            
            guard let (data, resp) = try? await URLSession.shared.data(for: listReq),
                  let http = resp as? HTTPURLResponse else {
                break
            }
            if http.statusCode == 401 || http.statusCode == 403 {
                return ([], [])
            }
            guard http.statusCode == 200,
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let items = json["items"] as? [[String: Any]] else {
                break
            }
            taskLists.append(contentsOf: items)
            listPageToken = json["nextPageToken"] as? String
            listPageCount += 1
        } while listPageToken != nil && !listPageToken!.isEmpty && listPageCount < 10
        
        guard !taskLists.isEmpty else { return ([], []) }
        
        let dayFormatter = DateFormatter()
        dayFormatter.dateFormat = "yyyy-MM-dd"
        dayFormatter.timeZone = TimeZone.current
        let todayStart = Calendar.current.startOfDay(for: now)
        
        var loadedTaskLists: [GoogleTaskListInfo] = []
        var tasksAsEvents: [CalendarEvent] = []
        var seenTaskIDs = Set<String>()
        
        for list in taskLists {
            guard let listId = list["id"] as? String,
                  let encodedListId = listId.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) else { continue }
            let listTitle = (list["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let resolvedListTitle = (listTitle?.isEmpty == false ? listTitle! : "My Tasks")
            loadedTaskLists.append(GoogleTaskListInfo(id: listId, title: resolvedListTitle, accountEmail: accountEmail))
            
            var taskPageToken: String? = nil
            var taskPageCount = 0
            repeat {
                var taskComp = URLComponents(string: "https://tasks.googleapis.com/tasks/v1/lists/\(encodedListId)/tasks")!
                var taskQuery = [
                    URLQueryItem(name: "showCompleted", value: "true"),
                    URLQueryItem(name: "maxResults", value: "100")
                ]
                if let pt = taskPageToken, !pt.isEmpty {
                    taskQuery.append(URLQueryItem(name: "pageToken", value: pt))
                }
                taskComp.queryItems = taskQuery
                guard let taskURL = taskComp.url else { break }
                
                var taskReq = URLRequest(url: taskURL)
                taskReq.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
                
                guard let (tData, tResp) = try? await URLSession.shared.data(for: taskReq),
                      let tHttp = tResp as? HTTPURLResponse else {
                    break
                }
                if tHttp.statusCode == 401 || tHttp.statusCode == 403 {
                    break
                }
                guard tHttp.statusCode == 200,
                      let tJson = try? JSONSerialization.jsonObject(with: tData) as? [String: Any],
                      let tItems = tJson["items"] as? [[String: Any]] else {
                    break
                }
                
                for item in tItems {
                    if (item["deleted"] as? Bool) == true || (item["hidden"] as? Bool) == true { continue }
                    let isCompleted = (item["status"] as? String) == "completed"
                    guard let taskId = item["id"] as? String, !seenTaskIDs.contains(taskId) else { continue }
                    seenTaskIDs.insert(taskId)
                    
                    let rawTitle = (item["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
                    let title = (rawTitle?.isEmpty == false ? rawTitle! : "Untitled Task")
                    let notes = (item["notes"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                    
                    var dueDay = todayStart
                    if let dueStr = item["due"] as? String, dueStr.count >= 10 {
                        let datePrefix = String(dueStr.prefix(10))
                        if let parsed = dayFormatter.date(from: datePrefix) {
                            dueDay = parsed
                        }
                    }
                    let endDay = Calendar.current.date(byAdding: .day, value: 1, to: dueDay) ?? dueDay.addingTimeInterval(86400)
                    
                    let event = CalendarEvent(
                        id: "gtask_\(taskId)",
                        title: title,
                        description: notes.isEmpty ? resolvedListTitle : "\(resolvedListTitle) • \(notes)",
                        startTime: dueDay,
                        endTime: endDay,
                        isAllDay: true,
                        meetLink: nil,
                        location: nil,
                        attendees: [],
                        colorHex: nil,
                        calendarName: resolvedListTitle,
                        accountEmail: accountEmail,
                        calendarId: listId,
                        isCompleted: isCompleted
                    )
                    tasksAsEvents.append(event)
                }
                
                taskPageToken = tJson["nextPageToken"] as? String
                taskPageCount += 1
            } while taskPageToken != nil && !taskPageToken!.isEmpty && taskPageCount < 10
        }
        
        return (loadedTaskLists, tasksAsEvents)
    }
    
    public func cancelPendingOAuth() {
        pendingOAuthCancel?()
        pendingOAuthCancel = nil
        currentOAuthURL = nil
    }
    
    /// Launches a local loopback OAuth2 flow (either inline via `onAuthURLReady` or in the user's browser)
    /// to connect an additional Gmail account. Supports adding 2, 3, 4+ Google accounts.
    public func authenticateNewAccount(
        hintEmail: String? = nil,
        onAuthURLReady: (@MainActor @Sendable (URL) -> Void)? = nil
    ) async -> CalendarAccount? {
        guard !Self.isTestingEnvironment else { return nil }
        guard let clientData = try? Data(contentsOf: URL(fileURLWithPath: clientInfoPath)),
              let clientJson = try? JSONSerialization.jsonObject(with: clientData) as? [String: Any],
              let clientId = clientJson["client_id"] as? String,
              let clientSecret = clientJson["client_secret"] as? String else {
            return nil
        }
        
        cancelPendingOAuth()
        
        guard let listener = try? NWListener(using: .tcp, on: .any) else {
            return nil
        }
        
        final class OAuthContinuationBox: @unchecked Sendable {
            private let lock = NSLock()
            private var didResume = false
            private let listener: NWListener
            private let continuation: CheckedContinuation<(code: String, port: UInt16)?, Never>
            
            init(listener: NWListener, continuation: CheckedContinuation<(code: String, port: UInt16)?, Never>) {
                self.listener = listener
                self.continuation = continuation
            }
            
            func resumeOnce(_ value: (code: String, port: UInt16)?) {
                lock.lock()
                let shouldResume = !didResume
                didResume = true
                lock.unlock()
                guard shouldResume else { return }
                listener.cancel()
                continuation.resume(returning: value)
            }
        }
        
        let codeResult: (code: String, port: UInt16)? = await withCheckedContinuation { continuation in
            let box = OAuthContinuationBox(listener: listener, continuation: continuation)
            self.pendingOAuthCancel = {
                box.resumeOnce(nil)
            }
            
            listener.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    guard let port = listener.port?.rawValue else {
                        box.resumeOnce(nil)
                        return
                    }
                    let redirectURI = "http://127.0.0.1:\(port)/oauth2callback"
                    var authComp = URLComponents(string: "https://accounts.google.com/o/oauth2/v2/auth")!
                    var queryItems = [
                        URLQueryItem(name: "client_id", value: clientId),
                        URLQueryItem(name: "redirect_uri", value: redirectURI),
                        URLQueryItem(name: "response_type", value: "code"),
                        URLQueryItem(name: "scope", value: "https://www.googleapis.com/auth/calendar https://www.googleapis.com/auth/userinfo.email https://www.googleapis.com/auth/userinfo.profile https://www.googleapis.com/auth/tasks"),
                        URLQueryItem(name: "access_type", value: "offline"),
                        URLQueryItem(name: "prompt", value: "select_account consent")
                    ]
                    if let hint = hintEmail?.trimmingCharacters(in: .whitespacesAndNewlines), !hint.isEmpty {
                        queryItems.append(URLQueryItem(name: "login_hint", value: hint))
                    }
                    authComp.queryItems = queryItems
                    if let authURL = authComp.url {
                        Task { @MainActor in
                            self.currentOAuthURL = authURL
                            if let onAuthURLReady = onAuthURLReady {
                                onAuthURLReady(authURL)
                            } else {
                                NSWorkspace.shared.open(authURL)
                            }
                        }
                    } else {
                        box.resumeOnce(nil)
                    }
                case .failed:
                    box.resumeOnce(nil)
                default:
                    break
                }
            }
            
            listener.newConnectionHandler = { connection in
                connection.start(queue: .global(qos: .userInitiated))
                connection.receive(minimumIncompleteLength: 1, maximumLength: 8192) { data, _, _, _ in
                    let reqText = data.flatMap { String(data: $0, encoding: .utf8) } ?? ""
                    let firstLine = reqText.components(separatedBy: "\r\n").first ?? ""
                    let parts = firstLine.components(separatedBy: " ")
                    let requestPath = parts.count >= 2 ? parts[1] : ""
                    
                    // Ignore browser preflight/favicon requests that are not the OAuth callback
                    guard requestPath.hasPrefix("/oauth2callback") else {
                        let notFoundResp = "HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
                        connection.send(content: notFoundResp.data(using: .utf8), completion: .contentProcessed { _ in
                            connection.cancel()
                        })
                        return
                    }
                    
                    var extractedCode: String? = nil
                    if let comps = URLComponents(string: "http://127.0.0.1\(requestPath)") {
                        extractedCode = comps.queryItems?.first(where: { $0.name == "code" })?.value
                    }
                    
                    let html = extractedCode != nil
                        ? "<html><body style='font-family:-apple-system,sans-serif;background:#121214;color:#fff;display:flex;align-items:center;justify-content:center;height:100vh;margin:0'><div><h2>Connected to Morph!</h2><p>You can close this tab and return to Morph.</p></div><script>setTimeout(function(){window.close();}, 250);</script></body></html>"
                        : "<html><body style='font-family:-apple-system,sans-serif;background:#121214;color:#fff;display:flex;align-items:center;justify-content:center;height:100vh;margin:0'><div><h2>Authorization Cancelled</h2><p>Please try again in Morph.</p></div><script>setTimeout(function(){window.close();}, 250);</script></body></html>"
                    let httpResp = "HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: \(html.utf8.count)\r\nConnection: close\r\n\r\n\(html)"
                    connection.send(content: httpResp.data(using: .utf8), completion: .contentProcessed { _ in
                        connection.cancel()
                    })
                    
                    if let code = extractedCode, let port = listener.port?.rawValue {
                        box.resumeOnce((code, port))
                    } else {
                        box.resumeOnce(nil)
                    }
                }
            }
            
            listener.start(queue: .global(qos: .userInitiated))
            DispatchQueue.global().asyncAfter(deadline: .now() + 120) {
                box.resumeOnce(nil)
            }
        }
        
        self.pendingOAuthCancel = nil
        guard let result = codeResult else { return nil }
        let redirectURI = "http://127.0.0.1:\(result.port)/oauth2callback"
        
        if !Self.isTestingEnvironment {
            Self.closeOAuthCallbackTabAndActivateMorph(callbackPrefix: redirectURI)
            NSApp.activate(ignoringOtherApps: true)
            MorphController.shared?.panel?.makeKeyAndOrderFront(nil)
        }
        
        var tokenReq = URLRequest(url: URL(string: "https://oauth2.googleapis.com/token")!)
        tokenReq.httpMethod = "POST"
        tokenReq.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        var bodyComp = URLComponents()
        bodyComp.queryItems = [
            URLQueryItem(name: "code", value: result.code),
            URLQueryItem(name: "client_id", value: clientId),
            URLQueryItem(name: "client_secret", value: clientSecret),
            URLQueryItem(name: "redirect_uri", value: redirectURI),
            URLQueryItem(name: "grant_type", value: "authorization_code")
        ]
        tokenReq.httpBody = bodyComp.percentEncodedQuery?.data(using: .utf8)
        
        guard let (tokenData, tokenResp) = try? await URLSession.shared.data(for: tokenReq),
              let tokenHttp = tokenResp as? HTTPURLResponse, tokenHttp.statusCode == 200,
              var tokenJson = try? JSONSerialization.jsonObject(with: tokenData) as? [String: Any],
              let accessToken = tokenJson["access_token"] as? String else {
            return nil
        }
        
        // Resolve authenticated user's email, display name, and profile picture
        var resolvedEmail = hintEmail?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        var resolvedName: String? = nil
        var resolvedAvatarURL: String? = nil
        var userInfoReq = URLRequest(url: URL(string: "https://www.googleapis.com/oauth2/v2/userinfo")!)
        userInfoReq.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        if let (uData, uResp) = try? await URLSession.shared.data(for: userInfoReq),
           let uHttp = uResp as? HTTPURLResponse, uHttp.statusCode == 200,
           let uJson = try? JSONSerialization.jsonObject(with: uData) as? [String: Any] {
            if let email = (uJson["email"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
               !email.isEmpty {
                resolvedEmail = email
            }
            if let name = (uJson["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
               !name.isEmpty {
                resolvedName = name
            }
            if let picture = (uJson["picture"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
               !picture.isEmpty {
                resolvedAvatarURL = picture
            }
        }
        
        guard let finalEmail = resolvedEmail, !finalEmail.isEmpty else {
            return nil
        }
        
        try? FileManager.default.createDirectory(atPath: calendarTokensDir, withIntermediateDirectories: true)
        let savePath = sanitizedTokenPath(for: finalEmail)
        let expiresIn = (tokenJson["expires_in"] as? Double) ?? 3600.0
        tokenJson["email"] = finalEmail
        if let resolvedName, !resolvedName.isEmpty {
            tokenJson["display_name"] = resolvedName
        }
        if let resolvedAvatarURL, !resolvedAvatarURL.isEmpty {
            tokenJson["avatar_url"] = resolvedAvatarURL
        }
        tokenJson["expires_at"] = Int(Date().timeIntervalSince1970 * 1000.0) + Int(expiresIn * 1000.0)
        if let serialized = try? JSONSerialization.data(withJSONObject: tokenJson, options: [.prettyPrinted]) {
            try? serialized.write(to: URL(fileURLWithPath: savePath))
        }
        
        if !Self.isTestingEnvironment {
            NSApp.activate(ignoringOtherApps: true)
            MorphController.shared?.panel?.makeKeyAndOrderFront(nil)
        }
        
        self.accountAccessTokens[finalEmail] = (accessToken, Date().addingTimeInterval(expiresIn))
        self.isAuthenticated = true
        
        let existingCount = discoverAuthenticatedAccounts().count
        let color = CalendarAccount.accountPalette[max(0, existingCount - 1) % CalendarAccount.accountPalette.count]
        return CalendarAccount(
            email: finalEmail,
            displayName: resolvedName,
            avatarURL: resolvedAvatarURL,
            colorHex: color,
            isVisible: true,
            isAuthenticated: true,
            tokenFilePath: savePath,
            lastSyncDate: Date()
        )
    }
    
    private nonisolated static func closeOAuthCallbackTabAndActivateMorph(callbackPrefix: String) {
        let escapedPrefix = callbackPrefix
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + 0.35) {
            if !NSRunningApplication.runningApplications(withBundleIdentifier: "com.google.Chrome").isEmpty {
                let chromeScript = """
                tell application "Google Chrome"
                    repeat with w in windows
                        try
                            close (every tab of w whose URL starts with "\(escapedPrefix)")
                        end try
                    end repeat
                end tell
                """
                MorphAppleScriptRunner.run(chromeScript, timeout: 2.0)
            }
            
            if !NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.Safari").isEmpty {
                let safariScript = """
                tell application "Safari"
                    repeat with w in windows
                        try
                            close (every tab of w whose URL starts with "\(escapedPrefix)")
                        end try
                    end repeat
                end tell
                """
                MorphAppleScriptRunner.run(safariScript, timeout: 2.0)
            }
            
            DispatchQueue.main.async {
                NSApp.activate(ignoringOtherApps: true)
                MorphController.shared?.panel?.makeKeyAndOrderFront(nil)
            }
        }
    }
    
    private nonisolated static func extractMeetLink(from text: String) -> String? {
        guard !text.isEmpty else { return nil }
        let pattern = #"https://meet\.google\.com/[a-z]{3}-[a-z]{4}-[a-z]{3}"#
        if let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) {
            let range = NSRange(location: 0, length: text.utf16.count)
            if let match = regex.firstMatch(in: text, options: [], range: range) {
                if let r = Range(match.range, in: text) {
                    return String(text[r])
                }
            }
        }
        return nil
    }
    
    public func createGoogleCalendarEvent(
        title: String,
        startTime: Date,
        endTime: Date,
        isAllDay: Bool = false,
        description: String? = nil,
        location: String? = nil,
        addMeetLink: Bool = false,
        calendarId: String? = nil,
        colorHex: String? = nil,
        calendarName: String? = nil,
        timeZoneIdentifier: String? = nil,
        accountEmail: String? = nil,
        attendees: [String] = [],
        recurrence: [String]? = nil,
        reminderMinutes: Int? = nil
    ) async -> CalendarEvent? {
        let matchedCalForTarget = availableCalendars.first(where: { $0.id == calendarId })
        let resolvedAccount = accountEmail ?? matchedCalForTarget?.accountEmail ?? primaryEmail
        guard let token = await ensureValidAccessToken(for: resolvedAccount) else {
            return nil
        }
        
        let targetCalId = calendarId ?? resolvedAccount ?? primaryEmail ?? "primary"
        guard let encodedCalId = targetCalId.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) else {
            return nil
        }
        
        let urlString = addMeetLink 
            ? "https://www.googleapis.com/calendar/v3/calendars/\(encodedCalId)/events?conferenceDataVersion=1"
            : "https://www.googleapis.com/calendar/v3/calendars/\(encodedCalId)/events"
        guard let url = URL(string: urlString) else {
            return nil
        }
        
        let cleanedAttendees = attendees
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        let bodyDict = buildEventPayload(
            title: title,
            startTime: startTime,
            endTime: endTime,
            isAllDay: isAllDay,
            description: description,
            location: location,
            addMeetLink: addMeetLink,
            colorHex: colorHex,
            timeZoneIdentifier: timeZoneIdentifier,
            attendees: cleanedAttendees,
            recurrence: recurrence,
            reminderMinutes: reminderMinutes
        )
        let _ = bodyDict.count
        guard let httpBody = try? JSONSerialization.data(withJSONObject: bodyDict, options: []) else {
            return nil
        }
        
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = httpBody
        
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode),
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let eventId = json["id"] as? String else {
                return nil
            }
            
            let meet = (json["hangoutLink"] as? String) ?? Self.extractMeetLink(from: description ?? "")
            let matchedCal = availableCalendars.first(where: { $0.id == targetCalId })
            let finalCalName = calendarName ?? matchedCal?.summary ?? "Google Calendar"
            let finalColor = colorHex ?? matchedCal?.colorHex
            let newEvent = CalendarEvent(
                id: "gcal_\(eventId)",
                title: title,
                description: description ?? "Google Calendar Event",
                startTime: startTime,
                endTime: endTime,
                isAllDay: isAllDay,
                meetLink: isAllDay ? nil : meet,
                location: location,
                attendees: cleanedAttendees,
                colorHex: finalColor,
                calendarName: finalCalName,
                accountEmail: resolvedAccount,
                calendarId: targetCalId,
                recurrence: recurrence,
                reminderMinutes: reminderMinutes
            )
            
            // Ingest into local event cache
            self.eventCalendarMap[eventId] = targetCalId
            self.eventCalendarMap[newEvent.id] = targetCalId
            if let acct = resolvedAccount {
                self.eventAccountMap[eventId] = acct
                self.eventAccountMap[newEvent.id] = acct
            }
            if !self.events.contains(where: { $0.id == newEvent.id }) {
                self.events.append(newEvent)
                self.events.sort(by: { $0.startTime < $1.startTime })
            }
            if let acct = resolvedAccount?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
               var cached = self.accountEventsCache[acct] {
                if !cached.contains(where: { $0.id == newEvent.id }) {
                    cached.append(newEvent)
                    cached.sort(by: { $0.startTime < $1.startTime })
                    self.accountEventsCache[acct] = cached
                }
            }
            
            return newEvent
        } catch {
            return nil
        }
    }
    
    public func calendarId(forEventId id: String) -> String? {
        let rawEventId = id.hasPrefix("gcal_") ? String(id.dropFirst(5)) : id
        return eventCalendarMap[id] ?? eventCalendarMap[rawEventId]
    }
    
    public func accountEmail(forEventId id: String) -> String? {
        let rawEventId = id.hasPrefix("gcal_") ? String(id.dropFirst(5)) : id
        return eventAccountMap[id] ?? eventAccountMap[rawEventId]
    }

    private func buildEventPayload(
        title: String,
        startTime: Date,
        endTime: Date,
        isAllDay: Bool,
        description: String?,
        location: String?,
        addMeetLink: Bool,
        colorHex: String?,
        timeZoneIdentifier: String? = nil,
        attendees: [String] = [],
        recurrence: [String]? = nil,
        reminderMinutes: Int? = nil
    ) -> [String: Any] {
        var bodyDict: [String: Any] = ["summary": title]
        if let hex = colorHex,
           let colorId = GoogleCalendarColor.standardPalette.first(where: { $0.hex.lowercased() == hex.lowercased() })?.id {
            bodyDict["colorId"] = colorId
        }
        if isAllDay {
            let dayFormatter = DateFormatter()
            dayFormatter.dateFormat = "yyyy-MM-dd"
            dayFormatter.timeZone = TimeZone.current
            bodyDict["start"] = ["date": dayFormatter.string(from: startTime)]
            bodyDict["end"] = ["date": dayFormatter.string(from: endTime)]
        } else {
            let isoFormatter = ISO8601DateFormatter()
            let timeZoneId = timeZoneIdentifier ?? TimeZone.current.identifier
            bodyDict["start"] = ["dateTime": isoFormatter.string(from: startTime), "timeZone": timeZoneId]
            bodyDict["end"] = ["dateTime": isoFormatter.string(from: endTime), "timeZone": timeZoneId]
        }
        if let desc = description, !desc.isEmpty {
            bodyDict["description"] = desc
        }
        if let loc = location, !loc.isEmpty {
            bodyDict["location"] = loc
        }
        let cleanedAttendees = attendees
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        if !cleanedAttendees.isEmpty {
            bodyDict["attendees"] = cleanedAttendees.map { ["email": $0] }
        }
        if addMeetLink && !isAllDay {
            bodyDict["conferenceData"] = [
                "createRequest": [
                    "requestId": "morph-\(UUID().uuidString)",
                    "conferenceSolutionKey": ["type": "hangoutsMeet"]
                ]
            ]
        }
        if let rec = recurrence, !rec.isEmpty {
            bodyDict["recurrence"] = rec
        }
        if let mins = reminderMinutes, mins >= 0 {
            bodyDict["reminders"] = [
                "useDefault": false,
                "overrides": [
                    ["method": "popup", "minutes": mins]
                ]
            ]
        }
        return bodyDict
    }

    public func updateGoogleCalendarEvent(
        id: String,
        title: String,
        startTime: Date,
        endTime: Date,
        isAllDay: Bool = false,
        description: String? = nil,
        location: String? = nil,
        addMeetLink: Bool = false,
        calendarId: String? = nil,
        colorHex: String? = nil,
        calendarName: String? = nil,
        timeZoneIdentifier: String? = nil,
        accountEmail: String? = nil,
        attendees: [String] = [],
        recurrence: [String]? = nil,
        reminderMinutes: Int? = nil
    ) async -> CalendarEvent? {
        let rawEventId = id.hasPrefix("gcal_") ? String(id.dropFirst(5)) : id
        let resolvedAccount = accountEmail ?? eventAccountMap[id] ?? eventAccountMap[rawEventId] ?? availableCalendars.first(where: { $0.id == calendarId })?.accountEmail ?? primaryEmail
        guard let token = await ensureValidAccessToken(for: resolvedAccount) else {
            return nil
        }

        var activeCalId = eventCalendarMap[id] ?? eventCalendarMap[rawEventId] ?? calendarId ?? resolvedAccount ?? primaryEmail ?? "primary"

        if let desiredCalId = calendarId, !desiredCalId.isEmpty, desiredCalId != activeCalId,
           let encSrc = activeCalId.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed),
           let encEvt = rawEventId.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed),
           let encDst = desiredCalId.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
           let moveUrl = URL(string: "https://www.googleapis.com/calendar/v3/calendars/\(encSrc)/events/\(encEvt)/move?destination=\(encDst)") {
            var moveReq = URLRequest(url: moveUrl)
            moveReq.httpMethod = "POST"
            moveReq.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            if let (_, moveResp) = try? await URLSession.shared.data(for: moveReq),
               let httpMove = moveResp as? HTTPURLResponse, (200...299).contains(httpMove.statusCode) {
                activeCalId = desiredCalId
            }
        }

        guard let encodedCalId = activeCalId.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed),
              let encodedEventId = rawEventId.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) else {
            return nil
        }

        let urlString = addMeetLink && !isAllDay
            ? "https://www.googleapis.com/calendar/v3/calendars/\(encodedCalId)/events/\(encodedEventId)?conferenceDataVersion=1"
            : "https://www.googleapis.com/calendar/v3/calendars/\(encodedCalId)/events/\(encodedEventId)"
        guard let url = URL(string: urlString) else {
            return nil
        }

        let cleanedAttendees = attendees
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        let bodyDict = buildEventPayload(
            title: title,
            startTime: startTime,
            endTime: endTime,
            isAllDay: isAllDay,
            description: description,
            location: location,
            addMeetLink: addMeetLink,
            colorHex: colorHex,
            timeZoneIdentifier: timeZoneIdentifier,
            attendees: cleanedAttendees,
            recurrence: recurrence,
            reminderMinutes: reminderMinutes
        )
        guard let httpBody = try? JSONSerialization.data(withJSONObject: bodyDict, options: []) else {
            return nil
        }

        var request = URLRequest(url: url)
        request.httpMethod = "PATCH"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = httpBody

        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode),
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let eventId = json["id"] as? String else {
                return nil
            }

            let meet = (json["hangoutLink"] as? String) ?? Self.extractMeetLink(from: description ?? "")
            let matchedCal = availableCalendars.first(where: { $0.id == activeCalId })
            let finalCalName = calendarName ?? matchedCal?.summary ?? "Google Calendar"
            let finalColor = colorHex ?? matchedCal?.colorHex
            let updatedEvent = CalendarEvent(
                id: "gcal_\(eventId)",
                title: title,
                description: description ?? "Google Calendar Event",
                startTime: startTime,
                endTime: endTime,
                isAllDay: isAllDay,
                meetLink: isAllDay ? nil : meet,
                location: location,
                attendees: cleanedAttendees,
                colorHex: finalColor,
                calendarName: finalCalName,
                accountEmail: resolvedAccount,
                calendarId: activeCalId,
                recurrence: recurrence,
                reminderMinutes: reminderMinutes
            )

            self.eventCalendarMap[eventId] = activeCalId
            self.eventCalendarMap[updatedEvent.id] = activeCalId
            if let acct = resolvedAccount {
                self.eventAccountMap[eventId] = acct
                self.eventAccountMap[updatedEvent.id] = acct
            }
            if let idx = self.events.firstIndex(where: { $0.id == id || $0.id == "gcal_\(rawEventId)" || $0.id == rawEventId }) {
                self.events[idx] = updatedEvent
            } else {
                self.events.append(updatedEvent)
            }
            self.events.sort(by: { $0.startTime < $1.startTime })
            if let acct = resolvedAccount?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
               var cached = self.accountEventsCache[acct] {
                if let idx = cached.firstIndex(where: { $0.id == id || $0.id == "gcal_\(rawEventId)" || $0.id == rawEventId }) {
                    cached[idx] = updatedEvent
                } else {
                    cached.append(updatedEvent)
                }
                cached.sort(by: { $0.startTime < $1.startTime })
                self.accountEventsCache[acct] = cached
            }
            return updatedEvent
        } catch {
            return nil
        }
    }

    @discardableResult
    public func deleteGoogleCalendarEvent(id: String, accountEmail: String? = nil) async -> Bool {
        // Strip any "gcal_" prefix if present to obtain the raw Google Calendar event ID
        let rawEventId = id.hasPrefix("gcal_") ? String(id.dropFirst(5)) : id
        let resolvedAccount = accountEmail ?? eventAccountMap[id] ?? eventAccountMap[rawEventId] ?? primaryEmail
        guard let token = await ensureValidAccessToken(for: resolvedAccount) else {
            return false
        }
        
        let scopedCalId = resolvedAccount.flatMap { eventCalendarMap["\($0.lowercased())|\(rawEventId)"] }
        let calId = scopedCalId ?? eventCalendarMap[id] ?? eventCalendarMap[rawEventId] ?? resolvedAccount ?? primaryEmail ?? "primary"
        
        guard let encodedCalId = calId.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed),
              let encodedEventId = rawEventId.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed),
              let url = URL(string: "https://www.googleapis.com/calendar/v3/calendars/\(encodedCalId)/events/\(encodedEventId)") else {
            return false
        }
        
        var request = URLRequest(url: url)
        request.httpMethod = "DELETE"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        
        do {
            let (_, response) = try await URLSession.shared.data(for: request)
            if let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) || http.statusCode == 404 || http.statusCode == 410 {
                // Remove from in-memory cache
                self.events.removeAll(where: { $0.id == id || $0.id == "gcal_\(rawEventId)" || $0.id == rawEventId })
                if let acct = resolvedAccount?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
                   var cached = self.accountEventsCache[acct] {
                    cached.removeAll(where: { $0.id == id || $0.id == "gcal_\(rawEventId)" || $0.id == rawEventId })
                    self.accountEventsCache[acct] = cached
                }
                self.eventCalendarMap.removeValue(forKey: id)
                self.eventCalendarMap.removeValue(forKey: rawEventId)
                self.eventAccountMap.removeValue(forKey: id)
                self.eventAccountMap.removeValue(forKey: rawEventId)
                return true
            }
            return false
        } catch {
            return false
        }
    }
    
    // MARK: - Google Tasks API
    
    private func formatTaskDueDate(_ date: Date) -> String {
        let dayFormatter = DateFormatter()
        dayFormatter.dateFormat = "yyyy-MM-dd"
        dayFormatter.timeZone = TimeZone.current
        return "\(dayFormatter.string(from: date))T00:00:00.000Z"
    }
    
    private func upsertTaskInCache(
        _ task: CalendarEvent,
        rawTaskId: String,
        listId: String,
        accountEmail: String?
    ) {
        self.eventCalendarMap[rawTaskId] = listId
        self.eventCalendarMap[task.id] = listId
        if let acct = accountEmail {
            let normalized = acct.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            self.eventCalendarMap["\(normalized)|\(rawTaskId)"] = listId
            self.eventAccountMap[rawTaskId] = acct
            self.eventAccountMap[task.id] = acct
            self.eventAccountMap["\(normalized)|\(rawTaskId)"] = acct
        }
        if let idx = self.events.firstIndex(where: { $0.id == task.id || $0.id == rawTaskId }) {
            self.events[idx] = task
        } else {
            self.events.append(task)
        }
        self.events.sort(by: { $0.startTime < $1.startTime })
        if let acct = accountEmail?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
           var cached = self.accountEventsCache[acct] {
            if let idx = cached.firstIndex(where: { $0.id == task.id || $0.id == rawTaskId }) {
                cached[idx] = task
            } else {
                cached.append(task)
            }
            cached.sort(by: { $0.startTime < $1.startTime })
            self.accountEventsCache[acct] = cached
        }
    }
    
    public func createGoogleTask(
        title: String,
        dueDate: Date,
        isAllDay: Bool = true,
        notes: String? = nil,
        taskListId: String? = nil,
        accountEmail: String? = nil
    ) async -> CalendarEvent? {
        let matchedList = taskListId.flatMap { lid in
            availableTaskLists.first(where: {
                $0.id == lid && (accountEmail == nil || $0.accountEmail?.lowercased() == accountEmail?.lowercased())
            }) ?? availableTaskLists.first(where: { $0.id == lid })
        }
        let resolvedAccount = accountEmail ?? matchedList?.accountEmail ?? primaryEmail
        guard let token = await ensureValidAccessToken(for: resolvedAccount) else {
            return nil
        }
        
        let targetListId: String
        if let lid = taskListId, !lid.isEmpty {
            targetListId = lid
        } else if let acct = resolvedAccount?.lowercased(),
                  let firstForAcct = availableTaskLists.first(where: { $0.accountEmail?.lowercased() == acct }) {
            targetListId = firstForAcct.id
        } else {
            targetListId = "@default"
        }
        
        guard let encodedListId = targetListId.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed),
              let url = URL(string: "https://tasks.googleapis.com/tasks/v1/lists/\(encodedListId)/tasks") else {
            return nil
        }
        
        var bodyDict: [String: Any] = [
            "title": title,
            "due": formatTaskDueDate(dueDate)
        ]
        let trimmedNotes = notes?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !trimmedNotes.isEmpty {
            bodyDict["notes"] = trimmedNotes
        }
        guard let httpBody = try? JSONSerialization.data(withJSONObject: bodyDict, options: []) else {
            return nil
        }
        
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = httpBody
        
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode),
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let taskId = json["id"] as? String else {
                return nil
            }
            
            let dueDay = Calendar.current.startOfDay(for: dueDate)
            let endDay = Calendar.current.date(byAdding: .day, value: 1, to: dueDay) ?? dueDay.addingTimeInterval(86400)
            let listTitle = matchedList?.title
                ?? availableTaskLists.first(where: { $0.id == targetListId })?.title
                ?? "My Tasks"
            let newTask = CalendarEvent(
                id: "gtask_\(taskId)",
                title: title,
                description: trimmedNotes.isEmpty ? listTitle : "\(listTitle) • \(trimmedNotes)",
                startTime: dueDay,
                endTime: endDay,
                isAllDay: isAllDay,
                meetLink: nil,
                location: nil,
                attendees: [],
                colorHex: nil,
                calendarName: listTitle,
                accountEmail: resolvedAccount,
                calendarId: targetListId,
                isCompleted: (json["status"] as? String) == "completed"
            )
            upsertTaskInCache(newTask, rawTaskId: taskId, listId: targetListId, accountEmail: resolvedAccount)
            return newTask
        } catch {
            return nil
        }
    }
    
    public func updateGoogleTask(
        id: String,
        title: String,
        dueDate: Date,
        isAllDay: Bool = true,
        notes: String? = nil,
        isCompleted: Bool = false,
        taskListId: String? = nil,
        accountEmail: String? = nil
    ) async -> CalendarEvent? {
        let rawTaskId = id.hasPrefix("gtask_") ? String(id.dropFirst(6)) : id
        let resolvedAccount = accountEmail ?? eventAccountMap[id] ?? eventAccountMap[rawTaskId] ?? primaryEmail
        guard let token = await ensureValidAccessToken(for: resolvedAccount) else {
            return nil
        }
        
        let scopedListId = resolvedAccount.flatMap { eventCalendarMap["\($0.lowercased())|\(rawTaskId)"] }
        let targetListId: String
        if let lid = taskListId, !lid.isEmpty {
            targetListId = lid
        } else {
            targetListId = scopedListId ?? eventCalendarMap[id] ?? eventCalendarMap[rawTaskId] ?? "@default"
        }
        
        guard let encodedListId = targetListId.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed),
              let encodedTaskId = rawTaskId.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed),
              let url = URL(string: "https://tasks.googleapis.com/tasks/v1/lists/\(encodedListId)/tasks/\(encodedTaskId)") else {
            return nil
        }
        
        let trimmedNotes = notes?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        var bodyDict: [String: Any] = [
            "title": title,
            "due": formatTaskDueDate(dueDate),
            "notes": trimmedNotes,
            "status": isCompleted ? "completed" : "needsAction"
        ]
        if !isCompleted {
            bodyDict["completed"] = NSNull()
        }
        guard let httpBody = try? JSONSerialization.data(withJSONObject: bodyDict, options: []) else {
            return nil
        }
        
        var request = URLRequest(url: url)
        request.httpMethod = "PATCH"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = httpBody
        
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode),
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let taskId = json["id"] as? String else {
                return nil
            }
            
            let dueDay = Calendar.current.startOfDay(for: dueDate)
            let endDay = Calendar.current.date(byAdding: .day, value: 1, to: dueDay) ?? dueDay.addingTimeInterval(86400)
            let listTitle = availableTaskLists.first(where: { $0.id == targetListId })?.title ?? "My Tasks"
            let updatedTask = CalendarEvent(
                id: "gtask_\(taskId)",
                title: title,
                description: trimmedNotes.isEmpty ? listTitle : "\(listTitle) • \(trimmedNotes)",
                startTime: dueDay,
                endTime: endDay,
                isAllDay: isAllDay,
                meetLink: nil,
                location: nil,
                attendees: [],
                colorHex: nil,
                calendarName: listTitle,
                accountEmail: resolvedAccount,
                calendarId: targetListId,
                isCompleted: isCompleted
            )
            upsertTaskInCache(updatedTask, rawTaskId: taskId, listId: targetListId, accountEmail: resolvedAccount)
            return updatedTask
        } catch {
            return nil
        }
    }
    
    @discardableResult
    public func toggleGoogleTaskCompletion(
        id: String,
        isCompleted: Bool,
        taskListId: String? = nil,
        accountEmail: String? = nil
    ) async -> Bool {
        let rawTaskId = id.hasPrefix("gtask_") ? String(id.dropFirst(6)) : id
        let resolvedAccount = accountEmail ?? eventAccountMap[id] ?? eventAccountMap[rawTaskId] ?? primaryEmail
        guard let token = await ensureValidAccessToken(for: resolvedAccount) else {
            return false
        }
        
        let scopedListId = resolvedAccount.flatMap { eventCalendarMap["\($0.lowercased())|\(rawTaskId)"] }
        let targetListId: String
        if let lid = taskListId, !lid.isEmpty {
            targetListId = lid
        } else {
            targetListId = scopedListId ?? eventCalendarMap[id] ?? eventCalendarMap[rawTaskId] ?? "@default"
        }
        
        guard let encodedListId = targetListId.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed),
              let encodedTaskId = rawTaskId.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed),
              let url = URL(string: "https://tasks.googleapis.com/tasks/v1/lists/\(encodedListId)/tasks/\(encodedTaskId)") else {
            return false
        }
        
        var bodyDict: [String: Any] = [
            "status": isCompleted ? "completed" : "needsAction"
        ]
        if !isCompleted {
            bodyDict["completed"] = NSNull()
        }
        guard let httpBody = try? JSONSerialization.data(withJSONObject: bodyDict, options: []) else {
            return false
        }
        
        var request = URLRequest(url: url)
        request.httpMethod = "PATCH"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = httpBody
        
        do {
            let (_, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
                return false
            }
            
            if let idx = self.events.firstIndex(where: { $0.id == id || $0.id == "gtask_\(rawTaskId)" || $0.id == rawTaskId }) {
                self.events[idx].isCompleted = isCompleted
            }
            if let acct = resolvedAccount?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
               var cached = self.accountEventsCache[acct] {
                if let idx = cached.firstIndex(where: { $0.id == id || $0.id == "gtask_\(rawTaskId)" || $0.id == rawTaskId }) {
                    cached[idx].isCompleted = isCompleted
                    self.accountEventsCache[acct] = cached
                }
            }
            return true
        } catch {
            return false
        }
    }
    
    @discardableResult
    public func deleteGoogleTask(
        id: String,
        taskListId: String? = nil,
        accountEmail: String? = nil
    ) async -> Bool {
        let rawTaskId = id.hasPrefix("gtask_") ? String(id.dropFirst(6)) : id
        let resolvedAccount = accountEmail ?? eventAccountMap[id] ?? eventAccountMap[rawTaskId] ?? primaryEmail
        guard let token = await ensureValidAccessToken(for: resolvedAccount) else {
            return false
        }
        
        let scopedListId = resolvedAccount.flatMap { eventCalendarMap["\($0.lowercased())|\(rawTaskId)"] }
        let targetListId: String
        if let lid = taskListId, !lid.isEmpty {
            targetListId = lid
        } else {
            targetListId = scopedListId ?? eventCalendarMap[id] ?? eventCalendarMap[rawTaskId] ?? "@default"
        }
        
        guard let encodedListId = targetListId.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed),
              let encodedTaskId = rawTaskId.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed),
              let url = URL(string: "https://tasks.googleapis.com/tasks/v1/lists/\(encodedListId)/tasks/\(encodedTaskId)") else {
            return false
        }
        
        var request = URLRequest(url: url)
        request.httpMethod = "DELETE"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        
        do {
            let (_, response) = try await URLSession.shared.data(for: request)
            if let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) || http.statusCode == 404 || http.statusCode == 410 {
                self.events.removeAll(where: { $0.id == id || $0.id == "gtask_\(rawTaskId)" || $0.id == rawTaskId })
                if let acct = resolvedAccount?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
                   var cached = self.accountEventsCache[acct] {
                    cached.removeAll(where: { $0.id == id || $0.id == "gtask_\(rawTaskId)" || $0.id == rawTaskId })
                    self.accountEventsCache[acct] = cached
                }
                self.eventCalendarMap.removeValue(forKey: id)
                self.eventCalendarMap.removeValue(forKey: rawTaskId)
                self.eventAccountMap.removeValue(forKey: id)
                self.eventAccountMap.removeValue(forKey: rawTaskId)
                return true
            }
            return false
        } catch {
            return false
        }
    }
}
