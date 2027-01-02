import Foundation
import Combine
import AppKit
import Security

public struct MorphProfileAccount: Identifiable, Codable, Equatable, Sendable {
    public let id: UUID
    public var email: String
    public var displayName: String?
    public var isSignedIn: Bool
    public var signedInAt: Date?
    public var googleAccessToken: String?
    public var googleRefreshToken: String?

    public init(
        id: UUID = UUID(),
        email: String,
        displayName: String? = nil,
        isSignedIn: Bool = false,
        signedInAt: Date? = nil,
        googleAccessToken: String? = nil,
        googleRefreshToken: String? = nil
    ) {
        self.id = id
        self.email = email
        self.displayName = displayName
        self.isSignedIn = isSignedIn
        self.signedInAt = signedInAt
        self.googleAccessToken = googleAccessToken
        self.googleRefreshToken = googleRefreshToken
    }

    public var providerLabel: String {
        let domain = email.split(separator: "@").last.map { String($0).lowercased() } ?? ""
        switch domain {
        case "gmail.com", "googlemail.com":
            return "Google"
        case "outlook.com", "hotmail.com", "live.com", "msn.com":
            return "Microsoft"
        case "icloud.com", "me.com", "mac.com":
            return "iCloud"
        case "yahoo.com":
            return "Yahoo"
        default:
            return domain.isEmpty ? "Email" : domain
        }
    }
}

@MainActor
public final class MorphProfileStore: ObservableObject {
    public static let shared = MorphProfileStore()

    private static let accountsDefaultsKey = "com.morph.profile.accounts"
    private static let activeAccountDefaultsKey = "com.morph.profile.activeAccountID"
    private static let supabaseSessionDefaultsKey = "com.morph.profile.supabaseSession"
    private static let tokensKeychainService = "com.morph.profile.googleTokens"
    private static let supabaseSessionKeychainService = "com.morph.profile.supabaseSession"
    private static let supabaseSessionKeychainAccount = "session"

    @Published public private(set) var accounts: [MorphProfileAccount] = []
    @Published public private(set) var activeAccountID: UUID?
    @Published public private(set) var pendingSignInAccountID: UUID?
    @Published public private(set) var supabaseSession: MorphSupabaseSession?
    @Published public var lastErrorMessage: String?

    public private(set) var supabaseBackend: MorphSupabaseBackend
    private let callbackServer = MorphLoopbackCallbackServer()
    private var pendingPKCEVerifier: String?
    private var pendingRedirectURI: String?
    private var pendingUsedDirectGoogle: Bool = false

    public var isSupabaseConfigured: Bool {
        supabaseBackend.isConfigured
    }

    public var isCloudAuthConfigured: Bool {
        supabaseBackend.isAnyAuthConfigured
    }

    public var isSigningInInBrowser: Bool {
        pendingSignInAccountID != nil
    }

    public var activeAccount: MorphProfileAccount? {
        if let activeAccountID,
           let match = accounts.first(where: { $0.id == activeAccountID }) {
            return match
        }
        return accounts.first(where: \.isSignedIn) ?? accounts.first
    }

    public var hasSignedInAccount: Bool {
        accounts.contains(where: \.isSignedIn)
    }

    public init(
        loadPersisted: Bool = !MorphEnvironment.isTestingEnvironment,
        supabaseBackend: MorphSupabaseBackend = MorphSupabaseBackend()
    ) {
        self.supabaseBackend = supabaseBackend
        if loadPersisted {
            loadFromDefaults()
            MorphSandboxBrowser.shared.setActiveAccount(activeAccountID)
        }
    }

    private static let googleAuthUserHosts: Set<String> = [
        "mail.google.com",
        "calendar.google.com",
        "drive.google.com",
        "docs.google.com"
    ]

    public func resolveAccount(forGoal goal: String) -> MorphProfileAccount? {
        let lowerGoal = goal.lowercased()
        if let matched = accounts.first(where: { $0.isSignedIn && Self.isValidEmail($0.email) && lowerGoal.contains($0.email.lowercased()) }) {
            return matched
        }
        guard let active = activeAccount, active.isSignedIn else { return nil }
        return active
    }

    public static func applyActiveGoogleAccountIfNeeded(
        to urlString: String,
        accountID: UUID?,
        store: MorphProfileStore? = nil
    ) -> String {
        let resolvedStore = store ?? shared
        let account: MorphProfileAccount? = {
            if let accountID {
                return resolvedStore.accounts.first(where: { $0.id == accountID && $0.isSignedIn })
            }
            return resolvedStore.activeAccount
        }()
        return applyGoogleAccount(to: urlString, account: account)
    }

    public static func applyGoogleAccount(to urlString: String, account: MorphProfileAccount?) -> String {
        guard let account,
              account.isSignedIn,
              isValidEmail(account.email),
              var components = URLComponents(string: urlString),
              let host = components.host?.lowercased(),
              googleAuthUserHosts.contains(host) else {
            return urlString
        }
        var items = components.queryItems ?? []
        if items.contains(where: { $0.name.lowercased() == "authuser" }) {
            return urlString
        }
        items.append(URLQueryItem(name: "authuser", value: account.email))
        components.queryItems = items
        return components.url?.absoluteString ?? urlString
    }

    public static func normalizeEmail(_ raw: String) -> String {
        raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    public static func isValidEmail(_ raw: String) -> Bool {
        let email = normalizeEmail(raw)
        guard !email.isEmpty, !email.contains(" ") else { return false }
        let parts = email.split(separator: "@", omittingEmptySubsequences: false)
        guard parts.count == 2, !parts[0].isEmpty, !parts[1].isEmpty else { return false }
        return parts[1].contains(".") && !parts[1].hasPrefix(".") && !parts[1].hasSuffix(".")
    }

    public static func signInURL(forEmail rawEmail: String) -> URL {
        let email = normalizeEmail(rawEmail)
        let domain = email.split(separator: "@").last.map(String.init) ?? ""
        switch domain {
        case "outlook.com", "hotmail.com", "live.com", "msn.com":
            var components = URLComponents(string: "https://login.live.com/")!
            if !email.isEmpty {
                components.queryItems = [URLQueryItem(name: "username", value: email)]
            }
            return components.url!
        case "icloud.com", "me.com", "mac.com":
            return URL(string: "https://www.icloud.com/mail/")!
        case "yahoo.com":
            return URL(string: "https://login.yahoo.com/")!
        default:
            var components = URLComponents(string: "https://accounts.google.com/ServiceLogin")!
            var items = [URLQueryItem(name: "continue", value: "https://mail.google.com/")]
            if !email.isEmpty {
                items.insert(URLQueryItem(name: "Email", value: email), at: 0)
            }
            components.queryItems = items
            return components.url!
        }
    }

    public static func inboxURL(forEmail rawEmail: String) -> URL {
        let email = normalizeEmail(rawEmail)
        let domain = email.split(separator: "@").last.map(String.init) ?? ""
        switch domain {
        case "outlook.com", "hotmail.com", "live.com", "msn.com":
            return URL(string: "https://outlook.live.com/mail/")!
        case "icloud.com", "me.com", "mac.com":
            return URL(string: "https://www.icloud.com/mail/")!
        case "yahoo.com":
            return URL(string: "https://mail.yahoo.com/")!
        default:
            return URL(string: "https://mail.google.com/")!
        }
    }

    private func autoProvisionFromSupabaseCLI() {
        let candidates = ["/opt/homebrew/bin/supabase", "/usr/local/bin/supabase"]
        guard let supabaseBin = candidates.first(where: { FileManager.default.isExecutableFile(atPath: $0) }) else {
            return
        }
        guard let projectsData = runCLI(supabaseBin, args: ["projects", "list", "--output", "json"]),
              let projects = try? JSONSerialization.jsonObject(with: projectsData) as? [[String: Any]],
              !projects.isEmpty else {
            return
        }
        let chosen = projects.first(where: { ($0["name"] as? String)?.lowercased() == "morph" }) ?? projects[0]
        guard let projectRef = chosen["id"] as? String, !projectRef.isEmpty else { return }

        guard let keysData = runCLI(supabaseBin, args: ["projects", "api-keys", "--project-ref", projectRef, "--output", "json"]),
              let keys = try? JSONSerialization.jsonObject(with: keysData) as? [[String: Any]],
              let anonKey = keys.first(where: { ($0["name"] as? String) == "anon" })?["api_key"] as? String,
              !anonKey.isEmpty else {
            return
        }
        saveAuthConfiguration(
            supabaseURL: "https://\(projectRef).supabase.co",
            supabaseAnonKey: anonKey,
            googleClientID: ""
        )
    }

    private func runCLI(_ executable: String, args: [String]) -> Data? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = args
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
            process.waitUntilExit()
            guard process.terminationStatus == 0 else { return nil }
            return pipe.fileHandleForReading.readDataToEndOfFile()
        } catch {
            return nil
        }
    }

    public func reloadConfiguration() {
        supabaseBackend = MorphSupabaseBackend(config: MorphSupabaseConfig.load())
        objectWillChange.send()
    }

    public func saveAuthConfiguration(
        supabaseURL: String,
        supabaseAnonKey: String,
        googleClientID: String
    ) {
        do {
            try MorphSupabaseConfig.saveToDotEnv(
                supabaseURL: supabaseURL,
                supabaseAnonKey: supabaseAnonKey,
                googleClientID: googleClientID
            )
            lastErrorMessage = nil
            reloadConfiguration()
        } catch {
            lastErrorMessage = error.localizedDescription
        }
    }

    public static func googleSignInURL(addingAnotherAccount: Bool) -> URL {
        if addingAnotherAccount {
            return URL(string: "https://accounts.google.com/AddSession?continue=https://mail.google.com/")!
        }
        return URL(string: "https://accounts.google.com/ServiceLogin?continue=https://mail.google.com/")!
    }

    @discardableResult
    public func beginGoogleBrowserSignIn(openBrowser: Bool = true) -> MorphProfileAccount {
        lastErrorMessage = nil
        let isAdding = hasSignedInAccount
        let placeholder: MorphProfileAccount
        if let existingPending = accounts.first(where: { !$0.isSignedIn && $0.email == "Google Account" }) {
            placeholder = existingPending
        } else {
            let created = MorphProfileAccount(email: "Google Account", isSignedIn: false)
            accounts.append(created)
            placeholder = created
        }

        activeAccountID = placeholder.id
        pendingSignInAccountID = placeholder.id
        persistToDefaults()

        if openBrowser {
            openGoogleSignInInUserBrowser(addingAnotherAccount: isAdding)
        }
        return placeholder
    }

    private func openGoogleSignInInUserBrowser(addingAnotherAccount: Bool) {
        if !supabaseBackend.isAnyAuthConfigured && !MorphEnvironment.isTestingEnvironment {
            autoProvisionFromSupabaseCLI()
        }
        guard supabaseBackend.isAnyAuthConfigured else {
            lastErrorMessage = "Run 'supabase login' in Terminal once so Morph can connect to your Supabase project automatically."
            cancelPendingBrowserSignIn()
            return
        }
        guard !MorphEnvironment.isTestingEnvironment else { return }

        do {
            let pkce = MorphSupabaseBackend.generatePKCE()
            let redirectURL = try callbackServer.start { [weak self] payload in
                Task { @MainActor [weak self] in
                    await self?.handleOAuthCallback(payload)
                }
            }
            pendingPKCEVerifier = pkce.verifier
            pendingRedirectURI = redirectURL.absoluteString

            if supabaseBackend.isConfigured,
               let authURL = supabaseBackend.googleAuthorizeURL(
                   redirectTo: redirectURL,
                   codeChallenge: pkce.challenge,
                   promptAccountSelection: true
               ) {
                pendingUsedDirectGoogle = false
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    let enabled = await self.supabaseBackend.isGoogleProviderEnabled()
                    if enabled == false {
                        self.lastErrorMessage = "Google Sign-In is not enabled yet for project morph. Enable Google in Supabase (Authentication → Providers → Google), then try again."
                        self.callbackServer.stop()
                        self.cancelPendingBrowserSignIn()
                        return
                    }
                    NSWorkspace.shared.open(authURL)
                }
                return
            }

            if supabaseBackend.config.hasDirectGoogleClientID,
               let googleURL = supabaseBackend.directGoogleAuthorizeURL(
                   redirectTo: redirectURL,
                   codeChallenge: pkce.challenge,
                   promptAccountSelection: true
               ) {
                pendingUsedDirectGoogle = true
                NSWorkspace.shared.open(googleURL)
                return
            }

            lastErrorMessage = "Unable to build Google Sign-In URL."
            cancelPendingBrowserSignIn()
        } catch {
            lastErrorMessage = error.localizedDescription
            cancelPendingBrowserSignIn()
        }
    }

    public func handleOAuthCallback(_ payload: OAuthCallbackPayload) async {
        if let err = payload.errorDescription, !err.isEmpty {
            lastErrorMessage = err
            cancelPendingBrowserSignIn()
            return
        }

        let verifier = pendingPKCEVerifier
        let redirectURI = pendingRedirectURI
        let usedDirectGoogle = pendingUsedDirectGoogle
        pendingPKCEVerifier = nil
        pendingRedirectURI = nil
        pendingUsedDirectGoogle = false

        do {
            if usedDirectGoogle {
                guard let code = payload.code, let verifier, let redirectURI else {
                    throw MorphSupabaseError.invalidResponse
                }
                let user = try await supabaseBackend.exchangeDirectGoogleCode(
                    code: code,
                    codeVerifier: verifier,
                    redirectURI: redirectURI
                )
                _ = completePendingBrowserSignIn(
                    detectedEmail: user.email,
                    detectedDisplayName: user.displayName
                )
                persistToDefaults()
            } else {
                var accessToken = payload.accessToken
                var refreshToken = payload.refreshToken
                var providerToken = payload.providerToken
                var providerRefreshToken = payload.providerRefreshToken
                if (accessToken?.isEmpty ?? true), let code = payload.code, let verifier {
                    let exchanged = try await supabaseBackend.exchangeSupabasePKCECode(
                        code: code,
                        codeVerifier: verifier
                    )
                    accessToken = exchanged.accessToken
                    refreshToken = exchanged.refreshToken ?? refreshToken
                    providerToken = exchanged.providerToken ?? providerToken
                    providerRefreshToken = exchanged.providerRefreshToken ?? providerRefreshToken
                }
                guard let resolvedToken = accessToken, !resolvedToken.isEmpty else {
                    lastErrorMessage = "Missing access token from Google Sign-In."
                    cancelPendingBrowserSignIn()
                    return
                }

                let user = try await supabaseBackend.fetchAuthenticatedUser(accessToken: resolvedToken)
                let session = MorphSupabaseSession(
                    accessToken: resolvedToken,
                    refreshToken: refreshToken,
                    userID: user.id
                )
                supabaseSession = session
                let completed = completePendingBrowserSignIn(
                    detectedEmail: user.email,
                    detectedDisplayName: user.displayName,
                    googleAccessToken: providerToken,
                    googleRefreshToken: providerRefreshToken
                )
                if let completed {
                    let row = MorphSupabaseAccountRow(
                        userID: user.id,
                        email: completed.email,
                        displayName: completed.displayName,
                        avatarURL: user.avatarURL,
                        isActive: true
                    )
                    _ = try? await supabaseBackend.upsertAccount(row, accessToken: resolvedToken)
                }
                persistToDefaults()
            }

            if !MorphEnvironment.isTestingEnvironment {
                NSApp.activate(ignoringOtherApps: true)
                MorphController.shared?.presentConnectorsSettings()
            }
        } catch {
            lastErrorMessage = error.localizedDescription
            cancelPendingBrowserSignIn()
        }
    }

    @discardableResult
    public func beginBrowserSignIn(email rawEmail: String, openBrowser: Bool = true) -> MorphProfileAccount? {
        let normalized = Self.normalizeEmail(rawEmail)
        guard Self.isValidEmail(normalized) else {
            lastErrorMessage = "Enter a valid email address."
            return nil
        }
        lastErrorMessage = nil

        let account: MorphProfileAccount
        if let existingIndex = accounts.firstIndex(where: { $0.email == normalized }) {
            account = accounts[existingIndex]
        } else {
            let created = MorphProfileAccount(email: normalized, isSignedIn: false)
            accounts.append(created)
            account = created
        }

        activeAccountID = account.id
        pendingSignInAccountID = account.id
        persistToDefaults()

        if openBrowser {
            let url = Self.signInURL(forEmail: normalized)
            if !MorphEnvironment.isTestingEnvironment {
                NSWorkspace.shared.open(url)
            }
        }
        return account
    }

    public func reauthorizeAccount(_ id: UUID, openBrowser: Bool = true) {
        guard accounts.contains(where: { $0.id == id }) else { return }
        lastErrorMessage = nil
        activeAccountID = id
        pendingSignInAccountID = id
        persistToDefaults()
        if openBrowser {
            openGoogleSignInInUserBrowser(addingAnotherAccount: false)
        }
    }

    public func openBrowserForAccount(_ id: UUID, openBrowser: Bool = true) {
        guard let account = accounts.first(where: { $0.id == id }) else { return }
        lastErrorMessage = nil
        activeAccountID = id
        persistToDefaults()

        if openBrowser {
            if account.isSignedIn {
                if !MorphEnvironment.isTestingEnvironment {
                    NSWorkspace.shared.open(Self.inboxURL(forEmail: account.email))
                }
            } else {
                pendingSignInAccountID = id
                persistToDefaults()
                openGoogleSignInInUserBrowser(addingAnotherAccount: hasSignedInAccount)
            }
        }
    }

    @discardableResult
    public func completePendingBrowserSignIn(
        detectedEmail: String? = nil,
        detectedDisplayName: String? = nil,
        googleAccessToken: String? = nil,
        googleRefreshToken: String? = nil
    ) -> MorphProfileAccount? {
        guard let pendingID = pendingSignInAccountID,
              var index = accounts.firstIndex(where: { $0.id == pendingID }) else {
            pendingSignInAccountID = nil
            return nil
        }

        if let detectedEmail {
            let normalizedDetected = Self.normalizeEmail(detectedEmail)
            if Self.isValidEmail(normalizedDetected) {
                if let existingIndex = accounts.firstIndex(where: { $0.id != pendingID && $0.email == normalizedDetected }) {
                    let existingID = accounts[existingIndex].id
                    accounts.remove(at: index)
                    if let updatedIndex = accounts.firstIndex(where: { $0.id == existingID }) {
                        index = updatedIndex
                    }
                } else {
                    accounts[index].email = normalizedDetected
                }
            }
        }
        if let detectedDisplayName {
            let trimmed = detectedDisplayName.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                accounts[index].displayName = trimmed
            }
        }
        if let googleAccessToken, !googleAccessToken.isEmpty {
            accounts[index].googleAccessToken = googleAccessToken
        }
        if let googleRefreshToken, !googleRefreshToken.isEmpty {
            accounts[index].googleRefreshToken = googleRefreshToken
        }

        accounts[index].isSignedIn = true
        accounts[index].signedInAt = Date()
        activeAccountID = accounts[index].id
        pendingSignInAccountID = nil
        lastErrorMessage = nil
        persistToDefaults()
        if !MorphEnvironment.isTestingEnvironment {
            MorphSandboxBrowser.shared.setActiveAccount(activeAccountID)
        }
        return accounts[index]
    }

    public func cancelPendingBrowserSignIn() {
        if let pendingID = pendingSignInAccountID,
           let pending = accounts.first(where: { $0.id == pendingID }),
           !pending.isSignedIn && pending.email == "Google Account" {
            accounts.removeAll { $0.id == pendingID }
            if activeAccountID == pendingID {
                activeAccountID = accounts.first(where: \.isSignedIn)?.id ?? accounts.first?.id
            }
            persistToDefaults()
        }
        pendingSignInAccountID = nil
    }

    public func setActiveAccount(_ id: UUID) {
        guard accounts.contains(where: { $0.id == id }) else { return }
        activeAccountID = id
        persistToDefaults()
        if !MorphEnvironment.isTestingEnvironment {
            MorphSandboxBrowser.shared.setActiveAccount(id)
        }
    }

    public func signOutAccount(_ id: UUID) {
        guard let index = accounts.firstIndex(where: { $0.id == id }) else { return }
        accounts[index].isSignedIn = false
        accounts[index].signedInAt = nil
        accounts[index].googleAccessToken = nil
        accounts[index].googleRefreshToken = nil
        if pendingSignInAccountID == id {
            pendingSignInAccountID = nil
        }
        if activeAccountID == id {
            activeAccountID = accounts.first(where: { $0.id != id && $0.isSignedIn })?.id ?? id
        }
        if !accounts.contains(where: \.isSignedIn) {
            supabaseSession = nil
        }
        persistToDefaults()
        if !MorphEnvironment.isTestingEnvironment {
            MorphSandboxBrowser.shared.setActiveAccount(activeAccountID)
        }
    }

    public func removeAccount(_ id: UUID) {
        let removedEmail = accounts.first(where: { $0.id == id })?.email
        accounts.removeAll { $0.id == id }
        if !MorphEnvironment.isTestingEnvironment {
            MorphProfileKeychain.delete(service: Self.tokensKeychainService, account: id.uuidString)
        }
        if pendingSignInAccountID == id {
            pendingSignInAccountID = nil
        }
        if activeAccountID == id {
            activeAccountID = accounts.first(where: \.isSignedIn)?.id ?? accounts.first?.id
        }
        if !accounts.contains(where: \.isSignedIn) {
            supabaseSession = nil
        }
        persistToDefaults()
        if !MorphEnvironment.isTestingEnvironment {
            MorphSandboxBrowser.shared.setActiveAccount(activeAccountID)
        }
        if let removedEmail, let session = supabaseSession, supabaseBackend.isConfigured {
            Task {
                try? await supabaseBackend.deleteAccount(
                    email: removedEmail,
                    userID: session.userID,
                    accessToken: session.accessToken
                )
            }
        }
    }

    public func resetForTesting() {
        callbackServer.stop()
        accounts = []
        activeAccountID = nil
        pendingSignInAccountID = nil
        supabaseSession = nil
        lastErrorMessage = nil
    }

    internal static func scrubbedAccountsForDefaults(_ accounts: [MorphProfileAccount]) -> [MorphProfileAccount] {
        accounts.map { account in
            var copy = account
            copy.googleAccessToken = nil
            copy.googleRefreshToken = nil
            return copy
        }
    }

    private func loadFromDefaults() {
        let defaults = UserDefaults.standard
        var needsMigrationPersist = false

        if let data = defaults.data(forKey: Self.accountsDefaultsKey),
           let decoded = try? JSONDecoder().decode([MorphProfileAccount].self, from: data) {
            accounts = decoded.filter { $0.isSignedIn }.map { account in
                var hydrated = account
                if hydrated.googleAccessToken != nil || hydrated.googleRefreshToken != nil {
                    needsMigrationPersist = true
                }
                if let tokenData = MorphProfileKeychain.loadData(
                    service: Self.tokensKeychainService,
                    account: account.id.uuidString
                ),
                   let tokens = try? JSONDecoder().decode(MorphProfileTokens.self, from: tokenData) {
                    hydrated.googleAccessToken = tokens.googleAccessToken
                    hydrated.googleRefreshToken = tokens.googleRefreshToken
                }
                return hydrated
            }
        }

        if let sessionData = MorphProfileKeychain.loadData(
            service: Self.supabaseSessionKeychainService,
            account: Self.supabaseSessionKeychainAccount
        ),
           let decodedSession = try? JSONDecoder().decode(MorphSupabaseSession.self, from: sessionData) {
            supabaseSession = decodedSession
        } else if let legacySessionData = defaults.data(forKey: Self.supabaseSessionDefaultsKey),
                  let decodedSession = try? JSONDecoder().decode(MorphSupabaseSession.self, from: legacySessionData) {
            supabaseSession = decodedSession
            needsMigrationPersist = true
        }

        if let rawID = defaults.string(forKey: Self.activeAccountDefaultsKey),
           let uuid = UUID(uuidString: rawID),
           accounts.contains(where: { $0.id == uuid }) {
            activeAccountID = uuid
        } else {
            activeAccountID = accounts.first(where: \.isSignedIn)?.id ?? accounts.first?.id
        }

        if needsMigrationPersist {
            persistToDefaults()
        }
    }

    private func persistToDefaults() {
        guard !MorphEnvironment.isTestingEnvironment else { return }
        persistToDefaults(
            defaults: .standard,
            saveKeychainData: MorphProfileKeychain.saveData,
            deleteKeychainData: MorphProfileKeychain.delete
        )
    }

    internal func persistToDefaults(
        defaults: UserDefaults,
        saveKeychainData: (Data, String, String) -> Bool,
        deleteKeychainData: (String, String) -> Void
    ) {
        var accountsForDefaults: [MorphProfileAccount] = []
        accountsForDefaults.reserveCapacity(accounts.count)

        for account in accounts {
            let accountKey = account.id.uuidString
            var copy = account

            if account.isSignedIn,
               account.googleAccessToken != nil || account.googleRefreshToken != nil {
                let tokens = MorphProfileTokens(
                    googleAccessToken: account.googleAccessToken,
                    googleRefreshToken: account.googleRefreshToken
                )
                let savedToKeychain = MorphProfileKeychain.saveAccountTokens(
                    tokens,
                    service: Self.tokensKeychainService,
                    account: accountKey,
                    saveData: saveKeychainData
                )
                if savedToKeychain {
                    copy.googleAccessToken = nil
                    copy.googleRefreshToken = nil
                }
            } else {
                deleteKeychainData(Self.tokensKeychainService, accountKey)
                copy.googleAccessToken = nil
                copy.googleRefreshToken = nil
            }

            accountsForDefaults.append(copy)
        }

        if let data = try? JSONEncoder().encode(accountsForDefaults) {
            defaults.set(data, forKey: Self.accountsDefaultsKey)
        }

        if let supabaseSession,
           let sessionData = try? JSONEncoder().encode(supabaseSession) {
            let savedSession = saveKeychainData(
                sessionData,
                Self.supabaseSessionKeychainService,
                Self.supabaseSessionKeychainAccount
            )
            if savedSession {
                defaults.removeObject(forKey: Self.supabaseSessionDefaultsKey)
            }
        } else {
            deleteKeychainData(
                Self.supabaseSessionKeychainService,
                Self.supabaseSessionKeychainAccount
            )
            defaults.removeObject(forKey: Self.supabaseSessionDefaultsKey)
        }

        if let activeAccountID {
            defaults.set(activeAccountID.uuidString, forKey: Self.activeAccountDefaultsKey)
        } else {
            defaults.removeObject(forKey: Self.activeAccountDefaultsKey)
        }
    }
}

internal struct MorphProfileTokens: Codable {
    let googleAccessToken: String?
    let googleRefreshToken: String?
}

internal enum MorphProfileKeychain {
    @discardableResult
    static func saveAccountTokens(
        _ tokens: MorphProfileTokens,
        service: String,
        account: String,
        saveData: (Data, String, String) -> Bool = saveData
    ) -> Bool {
        guard let tokenData = try? JSONEncoder().encode(tokens) else { return false }
        return saveData(tokenData, service, account)
    }

    @discardableResult
    static func saveData(_ data: Data, service: String, account: String) -> Bool {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        SecItemDelete(query as CFDictionary)
        var attributes = query
        attributes[kSecValueData as String] = data
        attributes[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        return SecItemAdd(attributes as CFDictionary, nil) == errSecSuccess
    }

    static func loadData(service: String, account: String) -> Data? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess else { return nil }
        return result as? Data
    }

    static func delete(service: String, account: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        SecItemDelete(query as CFDictionary)
    }
}
