import Foundation
import Network
import CryptoKit

public struct MorphSupabaseConfig: Equatable, Sendable {
    public let url: URL?
    public let anonKey: String
    public let projectRef: String
    public let googleClientID: String
    public let googleClientSecret: String

    public var isConfigured: Bool {
        url != nil && !anonKey.isEmpty
    }

    public var hasDirectGoogleClientID: Bool {
        !googleClientID.isEmpty
    }

    public var isAnyAuthConfigured: Bool {
        isConfigured || hasDirectGoogleClientID
    }

    public init(
        url: URL?,
        anonKey: String,
        projectRef: String = "",
        googleClientID: String = "",
        googleClientSecret: String = ""
    ) {
        self.url = url
        self.anonKey = anonKey
        self.projectRef = projectRef
        self.googleClientID = googleClientID
        self.googleClientSecret = googleClientSecret
    }

    public static func load(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> MorphSupabaseConfig {
        let dotEnv = parseDotEnv(at: homeDirectory.appendingPathComponent(".config/morph/.env"))
        func value(_ key: String) -> String {
            let envVal = environment[key]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if !envVal.isEmpty { return envVal }
            return dotEnv[key]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        }

        let rawURL = value("MORPH_SUPABASE_URL")
        let anonKey = value("MORPH_SUPABASE_ANON_KEY")
        let projectRef = value("MORPH_SUPABASE_PROJECT_REF")
        let rawGoogleClientID = value("MORPH_GOOGLE_CLIENT_ID")
        let rawGoogleClientSecret = value("MORPH_GOOGLE_CLIENT_SECRET")

        let resolvedURL: URL? = {
            if let parsed = URL(string: rawURL),
               let scheme = parsed.scheme?.lowercased(),
               let host = parsed.host?.lowercased(),
               !host.isEmpty,
               !rawURL.contains("your-project-ref") {
                let isLoopback = (host == "localhost" || host == "127.0.0.1" || host == "::1" || host == "[::1]")
                if scheme == "https" || (scheme == "http" && isLoopback) {
                    return parsed
                }
            }
            if !projectRef.isEmpty,
               !projectRef.contains("your-supabase-project-ref"),
               projectRef.range(of: "^[A-Za-z0-9-]+$", options: .regularExpression) != nil {
                return URL(string: "https://\(projectRef).supabase.co")
            }
            return nil
        }()

        let validAnonKey = anonKey.contains("your-supabase-anon-key") ? "" : anonKey
        let validGoogleID = (rawGoogleClientID == "..." || rawGoogleClientID.contains("your-optional-google-oauth-client-id")) ? "" : rawGoogleClientID
        let validGoogleSecret = (rawGoogleClientSecret == "..." || rawGoogleClientSecret.contains("your-optional-google-oauth-client-secret")) ? "" : rawGoogleClientSecret
        return MorphSupabaseConfig(
            url: resolvedURL,
            anonKey: validAnonKey,
            projectRef: projectRef,
            googleClientID: validGoogleID,
            googleClientSecret: validGoogleSecret
        )
    }

    public static func saveToDotEnv(
        supabaseURL: String,
        supabaseAnonKey: String,
        googleClientID: String,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) throws {
        let fm = FileManager.default
        let dir = homeDirectory.appendingPathComponent(".config/morph", isDirectory: true)
        try fm.createDirectory(
            at: dir,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dir.path)

        let envURL = dir.appendingPathComponent(".env", isDirectory: false)
        var existingLines = ((try? String(contentsOf: envURL, encoding: .utf8)) ?? "")
            .components(separatedBy: .newlines)

        func sanitizeEnvValue(_ raw: String) -> String {
            raw
                .replacingOccurrences(of: "\r", with: "")
                .replacingOccurrences(of: "\n", with: "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }

        let updates: [String: String] = [
            "MORPH_SUPABASE_URL": sanitizeEnvValue(supabaseURL),
            "MORPH_SUPABASE_ANON_KEY": sanitizeEnvValue(supabaseAnonKey),
            "MORPH_GOOGLE_CLIENT_ID": sanitizeEnvValue(googleClientID)
        ]

        for (key, value) in updates where !value.isEmpty {
            let entry = "\(key)=\(value)"
            if let idx = existingLines.firstIndex(where: { $0.trimmingCharacters(in: .whitespaces).hasPrefix("\(key)=") }) {
                existingLines[idx] = entry
            } else {
                existingLines.append(entry)
            }
        }
        let cleaned = existingLines.filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }.joined(separator: "\n") + "\n"
        try cleaned.write(to: envURL, atomically: true, encoding: .utf8)
        try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: envURL.path)
    }

    private static func parseDotEnv(at url: URL) -> [String: String] {
        guard let contents = try? String(contentsOf: url, encoding: .utf8) else { return [:] }
        var result: [String: String] = [:]
        for line in contents.components(separatedBy: .newlines) {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty || trimmed.hasPrefix("#") { continue }
            guard let eqIndex = trimmed.firstIndex(of: "=") else { continue }
            let key = String(trimmed[..<eqIndex]).trimmingCharacters(in: .whitespacesAndNewlines)
            var val = String(trimmed[trimmed.index(after: eqIndex)...]).trimmingCharacters(in: .whitespacesAndNewlines)
            if (val.hasPrefix("\"") && val.hasSuffix("\"")) || (val.hasPrefix("'") && val.hasSuffix("'")) {
                val = String(val.dropFirst().dropLast())
            }
            if !key.isEmpty {
                result[key] = val
            }
        }
        return result
    }
}

public struct MorphSupabaseUser: Equatable, Sendable {
    public let id: String
    public let email: String
    public let displayName: String?
    public let avatarURL: String?

    public init(id: String, email: String, displayName: String? = nil, avatarURL: String? = nil) {
        self.id = id
        self.email = email
        self.displayName = displayName
        self.avatarURL = avatarURL
    }
}

public struct MorphSupabaseAccountRow: Codable, Equatable, Sendable {
    public let id: UUID?
    public let userID: String
    public let email: String
    public let displayName: String?
    public let avatarURL: String?
    public let isActive: Bool
    public let signedInAt: String?

    enum CodingKeys: String, CodingKey {
        case id
        case userID = "user_id"
        case email
        case displayName = "display_name"
        case avatarURL = "avatar_url"
        case isActive = "is_active"
        case signedInAt = "signed_in_at"
    }

    public init(
        id: UUID? = nil,
        userID: String,
        email: String,
        displayName: String? = nil,
        avatarURL: String? = nil,
        isActive: Bool = false,
        signedInAt: String? = nil
    ) {
        self.id = id
        self.userID = userID
        self.email = email
        self.displayName = displayName
        self.avatarURL = avatarURL
        self.isActive = isActive
        self.signedInAt = signedInAt
    }
}

public struct MorphSupabaseSession: Codable, Equatable, Sendable {
    public let accessToken: String
    public let refreshToken: String?
    public let userID: String

    public init(accessToken: String, refreshToken: String? = nil, userID: String) {
        self.accessToken = accessToken
        self.refreshToken = refreshToken
        self.userID = userID
    }
}

public enum MorphSupabaseError: Error, LocalizedError, Equatable {
    case notConfigured
    case invalidResponse
    case httpError(Int, String)

    public var errorDescription: String? {
        switch self {
        case .notConfigured:
            return "Supabase is not configured (set MORPH_SUPABASE_URL and MORPH_SUPABASE_ANON_KEY)."
        case .invalidResponse:
            return "Invalid response from Supabase."
        case .httpError(let code, let body):
            return "Supabase HTTP \(code): \(body)"
        }
    }
}

public typealias MorphSupabaseHTTPTransport = @Sendable (URLRequest) async throws -> (Data, HTTPURLResponse)

public final class MorphSupabaseBackend: Sendable {
    public let config: MorphSupabaseConfig
    private let transport: MorphSupabaseHTTPTransport

    public init(
        config: MorphSupabaseConfig = MorphSupabaseConfig.load(),
        transport: @escaping MorphSupabaseHTTPTransport = { request in
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse else {
                throw MorphSupabaseError.invalidResponse
            }
            return (data, http)
        }
    ) {
        self.config = config
        self.transport = transport
    }

    public var isConfigured: Bool {
        config.isConfigured
    }

    public var isAnyAuthConfigured: Bool {
        config.isAnyAuthConfigured
    }

    private static func randomURLSafeToken(byteCount: Int = 32) -> String {
        var bytes = [UInt8](repeating: 0, count: byteCount)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        return Data(bytes).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    public static func generateOAuthState() -> String {
        randomURLSafeToken()
    }

    public static func generatePKCE() -> (verifier: String, challenge: String) {
        let verifier = randomURLSafeToken()
        let digest = SHA256.hash(data: Data(verifier.utf8))
        let challenge = Data(digest).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
        return (verifier, challenge)
    }

    public func googleAuthorizeURL(
        redirectTo: URL,
        codeChallenge: String? = nil,
        state: String? = nil,
        promptAccountSelection: Bool = true,
        scopes: String = "https://www.googleapis.com/auth/calendar.readonly https://www.googleapis.com/auth/gmail.readonly https://www.googleapis.com/auth/drive.readonly"
    ) -> URL? {
        guard let baseURL = config.url else { return nil }
        var components = URLComponents(url: baseURL.appendingPathComponent("auth/v1/authorize"), resolvingAgainstBaseURL: false)
        var items = [
            URLQueryItem(name: "provider", value: "google"),
            URLQueryItem(name: "redirect_to", value: redirectTo.absoluteString),
            URLQueryItem(name: "access_type", value: "offline")
        ]
        if !scopes.isEmpty {
            items.append(URLQueryItem(name: "scopes", value: scopes))
        }
        if let codeChallenge, !codeChallenge.isEmpty {
            items.append(URLQueryItem(name: "code_challenge", value: codeChallenge))
            items.append(URLQueryItem(name: "code_challenge_method", value: "s256"))
        }
        if let state, !state.isEmpty {
            items.append(URLQueryItem(name: "state", value: state))
        }
        if promptAccountSelection {
            items.append(URLQueryItem(name: "prompt", value: "consent select_account"))
        }
        components?.queryItems = items
        return components?.url
    }

    public func directGoogleAuthorizeURL(
        redirectTo: URL,
        codeChallenge: String,
        state: String? = nil,
        promptAccountSelection: Bool = true
    ) -> URL? {
        guard !config.googleClientID.isEmpty else { return nil }
        var components = URLComponents(string: "https://accounts.google.com/o/oauth2/v2/auth")!
        var items = [
            URLQueryItem(name: "client_id", value: config.googleClientID),
            URLQueryItem(name: "redirect_uri", value: redirectTo.absoluteString),
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "scope", value: "openid email profile"),
            URLQueryItem(name: "code_challenge", value: codeChallenge),
            URLQueryItem(name: "code_challenge_method", value: "S256"),
            URLQueryItem(name: "access_type", value: "offline")
        ]
        if let state, !state.isEmpty {
            items.append(URLQueryItem(name: "state", value: state))
        }
        if promptAccountSelection {
            items.append(URLQueryItem(name: "prompt", value: "select_account"))
        }
        components.queryItems = items
        return components.url
    }

    public func exchangeSupabasePKCECode(code: String, codeVerifier: String) async throws -> (accessToken: String, refreshToken: String?, providerToken: String?, providerRefreshToken: String?) {
        guard let baseURL = config.url, !config.anonKey.isEmpty else {
            throw MorphSupabaseError.notConfigured
        }
        var components = URLComponents(url: baseURL.appendingPathComponent("auth/v1/token"), resolvingAgainstBaseURL: false)!
        components.queryItems = [URLQueryItem(name: "grant_type", value: "pkce")]
        var request = URLRequest(url: components.url!)
        request.httpMethod = "POST"
        request.setValue(config.anonKey, forHTTPHeaderField: "apikey")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: [
            "auth_code": code,
            "code_verifier": codeVerifier
        ])

        let (data, response) = try await transport(request)
        guard (200...299).contains(response.statusCode) else {
            throw MorphSupabaseError.httpError(response.statusCode, String(data: data, encoding: .utf8) ?? "")
        }
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let accessToken = json["access_token"] as? String else {
            throw MorphSupabaseError.invalidResponse
        }
        return (
            accessToken,
            json["refresh_token"] as? String,
            json["provider_token"] as? String,
            json["provider_refresh_token"] as? String
        )
    }

    public func exchangeDirectGoogleCode(
        code: String,
        codeVerifier: String,
        redirectURI: String
    ) async throws -> MorphSupabaseUser {
        guard !config.googleClientID.isEmpty else {
            throw MorphSupabaseError.notConfigured
        }
        var tokenRequest = URLRequest(url: URL(string: "https://oauth2.googleapis.com/token")!)
        tokenRequest.httpMethod = "POST"
        tokenRequest.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")

        var bodyItems = [
            URLQueryItem(name: "client_id", value: config.googleClientID),
            URLQueryItem(name: "code", value: code),
            URLQueryItem(name: "code_verifier", value: codeVerifier),
            URLQueryItem(name: "grant_type", value: "authorization_code"),
            URLQueryItem(name: "redirect_uri", value: redirectURI)
        ]
        if !config.googleClientSecret.isEmpty {
            bodyItems.append(URLQueryItem(name: "client_secret", value: config.googleClientSecret))
        }
        var bodyComponents = URLComponents()
        bodyComponents.queryItems = bodyItems
        tokenRequest.httpBody = Data((bodyComponents.percentEncodedQuery ?? "").utf8)

        let (tokenData, tokenResp) = try await transport(tokenRequest)
        guard (200...299).contains(tokenResp.statusCode) else {
            throw MorphSupabaseError.httpError(tokenResp.statusCode, String(data: tokenData, encoding: .utf8) ?? "")
        }
        guard let tokenJSON = try JSONSerialization.jsonObject(with: tokenData) as? [String: Any],
              let googleAccessToken = tokenJSON["access_token"] as? String else {
            throw MorphSupabaseError.invalidResponse
        }

        var userInfoRequest = URLRequest(url: URL(string: "https://www.googleapis.com/oauth2/v3/userinfo")!)
        userInfoRequest.httpMethod = "GET"
        userInfoRequest.setValue("Bearer \(googleAccessToken)", forHTTPHeaderField: "Authorization")

        let (userData, userResp) = try await transport(userInfoRequest)
        guard (200...299).contains(userResp.statusCode) else {
            throw MorphSupabaseError.httpError(userResp.statusCode, String(data: userData, encoding: .utf8) ?? "")
        }
        guard let userJSON = try JSONSerialization.jsonObject(with: userData) as? [String: Any],
              let email = userJSON["email"] as? String else {
            throw MorphSupabaseError.invalidResponse
        }
        let sub = (userJSON["sub"] as? String) ?? email
        let name = userJSON["name"] as? String
        let picture = userJSON["picture"] as? String
        return MorphSupabaseUser(id: sub, email: email, displayName: name, avatarURL: picture)
    }

    public func isGoogleProviderEnabled() async -> Bool? {
        guard let baseURL = config.url, !config.anonKey.isEmpty else { return nil }
        var request = URLRequest(url: baseURL.appendingPathComponent("auth/v1/settings"))
        request.httpMethod = "GET"
        request.setValue(config.anonKey, forHTTPHeaderField: "apikey")
        guard let (data, response) = try? await transport(request),
              (200...299).contains(response.statusCode),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let external = json["external"] as? [String: Any],
              let googleEnabled = external["google"] as? Bool else {
            return nil
        }
        return googleEnabled
    }

    public func fetchAuthenticatedUser(accessToken: String) async throws -> MorphSupabaseUser {
        guard let baseURL = config.url, !config.anonKey.isEmpty else {
            throw MorphSupabaseError.notConfigured
        }
        var request = URLRequest(url: baseURL.appendingPathComponent("auth/v1/user"))
        request.httpMethod = "GET"
        request.setValue(config.anonKey, forHTTPHeaderField: "apikey")
        request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")

        let (data, response) = try await transport(request)
        guard (200...299).contains(response.statusCode) else {
            throw MorphSupabaseError.httpError(response.statusCode, String(data: data, encoding: .utf8) ?? "")
        }

        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let id = json["id"] as? String,
              let email = json["email"] as? String else {
            throw MorphSupabaseError.invalidResponse
        }
        let metadata = json["user_metadata"] as? [String: Any]
        let displayName = (metadata?["full_name"] as? String) ?? (metadata?["name"] as? String)
        let avatarURL = metadata?["avatar_url"] as? String
        return MorphSupabaseUser(id: id, email: email, displayName: displayName, avatarURL: avatarURL)
    }

    @discardableResult
    public func upsertAccount(_ row: MorphSupabaseAccountRow, accessToken: String) async throws -> [MorphSupabaseAccountRow] {
        guard let baseURL = config.url, !config.anonKey.isEmpty else {
            throw MorphSupabaseError.notConfigured
        }
        var components = URLComponents(url: baseURL.appendingPathComponent("rest/v1/morph_google_accounts"), resolvingAgainstBaseURL: false)!
        components.queryItems = [URLQueryItem(name: "on_conflict", value: "user_id,email")]

        var request = URLRequest(url: components.url!)
        request.httpMethod = "POST"
        request.setValue(config.anonKey, forHTTPHeaderField: "apikey")
        request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("resolution=merge-duplicates,return=representation", forHTTPHeaderField: "Prefer")
        request.httpBody = try JSONEncoder().encode([row])

        let (data, response) = try await transport(request)
        guard (200...299).contains(response.statusCode) else {
            throw MorphSupabaseError.httpError(response.statusCode, String(data: data, encoding: .utf8) ?? "")
        }
        return (try? JSONDecoder().decode([MorphSupabaseAccountRow].self, from: data)) ?? []
    }

    public func fetchAccounts(userID: String, accessToken: String) async throws -> [MorphSupabaseAccountRow] {
        guard let baseURL = config.url, !config.anonKey.isEmpty else {
            throw MorphSupabaseError.notConfigured
        }
        var components = URLComponents(url: baseURL.appendingPathComponent("rest/v1/morph_google_accounts"), resolvingAgainstBaseURL: false)!
        components.queryItems = [
            URLQueryItem(name: "user_id", value: "eq.\(userID)"),
            URLQueryItem(name: "order", value: "signed_in_at.asc")
        ]

        var request = URLRequest(url: components.url!)
        request.httpMethod = "GET"
        request.setValue(config.anonKey, forHTTPHeaderField: "apikey")
        request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")

        let (data, response) = try await transport(request)
        guard (200...299).contains(response.statusCode) else {
            throw MorphSupabaseError.httpError(response.statusCode, String(data: data, encoding: .utf8) ?? "")
        }
        return try JSONDecoder().decode([MorphSupabaseAccountRow].self, from: data)
    }

    public func deleteAccount(email: String, userID: String, accessToken: String) async throws {
        guard let baseURL = config.url, !config.anonKey.isEmpty else {
            throw MorphSupabaseError.notConfigured
        }
        var components = URLComponents(url: baseURL.appendingPathComponent("rest/v1/morph_google_accounts"), resolvingAgainstBaseURL: false)!
        components.queryItems = [
            URLQueryItem(name: "user_id", value: "eq.\(userID)"),
            URLQueryItem(name: "email", value: "eq.\(email)")
        ]

        var request = URLRequest(url: components.url!)
        request.httpMethod = "DELETE"
        request.setValue(config.anonKey, forHTTPHeaderField: "apikey")
        request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")

        let (data, response) = try await transport(request)
        guard (200...299).contains(response.statusCode) else {
            throw MorphSupabaseError.httpError(response.statusCode, String(data: data, encoding: .utf8) ?? "")
        }
    }
}

public struct OAuthCallbackPayload: Equatable, Sendable {
    public let code: String?
    public let accessToken: String?
    public let refreshToken: String?
    public let providerToken: String?
    public let providerRefreshToken: String?
    public let errorDescription: String?
    public let state: String?

    public init(
        code: String? = nil,
        accessToken: String? = nil,
        refreshToken: String? = nil,
        providerToken: String? = nil,
        providerRefreshToken: String? = nil,
        errorDescription: String? = nil,
        state: String? = nil
    ) {
        self.code = code
        self.accessToken = accessToken
        self.refreshToken = refreshToken
        self.providerToken = providerToken
        self.providerRefreshToken = providerRefreshToken
        self.errorDescription = errorDescription
        self.state = state
    }
}

@MainActor
public final class MorphLoopbackCallbackServer {
    private var listener: NWListener?
    private var onCallback: ((OAuthCallbackPayload) -> Void)?
    private var expectedState: String?

    public init() {}

    public func start(
        expectedState: String? = nil,
        onCallback: @escaping (OAuthCallbackPayload) -> Void
    ) throws -> URL {
        stop()
        self.expectedState = expectedState
        self.onCallback = onCallback
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = NWEndpoint.hostPort(host: "127.0.0.1", port: .any)
        let listener = try NWListener(using: parameters)
        self.listener = listener

        let portBox = LockedPortBox()
        let semaphore = DispatchSemaphore(value: 0)

        listener.stateUpdateHandler = { [weak self] state in
            switch state {
            case .ready:
                if let port = listener.port?.rawValue {
                    portBox.set(port)
                }
                semaphore.signal()
            case .failed:
                semaphore.signal()
                Task { @MainActor [weak self] in
                    self?.stop()
                }
            default:
                break
            }
        }

        listener.newConnectionHandler = { [weak self] connection in
            Task { @MainActor [weak self] in
                self?.handleConnection(connection)
            }
        }

        listener.start(queue: .global(qos: .userInitiated))
        _ = semaphore.wait(timeout: .now() + 2.0)

        guard let assignedPort = portBox.get() else {
            stop()
            throw MorphSupabaseError.invalidResponse
        }
        return URL(string: "http://127.0.0.1:\(assignedPort)/auth/callback")!
    }

    public func stop() {
        listener?.cancel()
        listener = nil
        onCallback = nil
        expectedState = nil
    }

    private func handleConnection(_ connection: NWConnection) {
        let requiredState = expectedState
        connection.start(queue: .global(qos: .userInitiated))
        connection.receive(minimumIncompleteLength: 1, maximumLength: 16_384) { [weak self] data, _, _, _ in
            guard let data, let rawRequest = String(data: data, encoding: .utf8) else {
                connection.cancel()
                return
            }
            let firstLine = rawRequest.components(separatedBy: "\r\n").first ?? ""
            let parts = firstLine.split(separator: " ")
            let target = parts.count >= 2 ? String(parts[1]) : "/"

            if target.hasPrefix("/auth/fragment") {
                let payload = Self.parsePayload(fromPathAndQuery: target)
                if let requiredState, !requiredState.isEmpty, payload.state != requiredState {
                    Self.sendHTMLResponse(
                        on: connection,
                        statusCode: 403,
                        statusText: "Forbidden",
                        html: Self.errorHTML("Invalid or missing OAuth state.")
                    )
                    return
                }
                Self.sendHTMLResponse(
                    on: connection,
                    html: Self.successHTML
                )
                Task { @MainActor [weak self] in
                    self?.onCallback?(payload)
                    self?.stop()
                }
                return
            }

            let payload = Self.parsePayload(fromPathAndQuery: target)
            if payload.code != nil || payload.accessToken != nil || payload.errorDescription != nil {
                if let requiredState, !requiredState.isEmpty, payload.state != requiredState {
                    Self.sendHTMLResponse(
                        on: connection,
                        statusCode: 403,
                        statusText: "Forbidden",
                        html: Self.errorHTML("Invalid or missing OAuth state.")
                    )
                    return
                }
                Self.sendHTMLResponse(
                    on: connection,
                    html: payload.errorDescription == nil ? Self.successHTML : Self.errorHTML(payload.errorDescription!)
                )
                Task { @MainActor [weak self] in
                    self?.onCallback?(payload)
                    self?.stop()
                }
            } else {
                Self.sendHTMLResponse(on: connection, html: Self.fragmentBridgeHTML)
            }
        }
    }

    nonisolated public static func parsePayload(fromPathAndQuery target: String) -> OAuthCallbackPayload {
        guard let components = URLComponents(string: "http://127.0.0.1\(target)") else {
            return OAuthCallbackPayload()
        }
        let items = Dictionary(
            (components.queryItems ?? []).compactMap { item -> (String, String)? in
                guard let value = item.value else { return nil }
                return (item.name, value)
            },
            uniquingKeysWith: { _, latest in latest }
        )
        return OAuthCallbackPayload(
            code: items["code"],
            accessToken: items["access_token"],
            refreshToken: items["refresh_token"],
            providerToken: items["provider_token"],
            providerRefreshToken: items["provider_refresh_token"],
            errorDescription: items["error_description"] ?? items["error"],
            state: items["state"]
        )
    }

    nonisolated private static func sendHTMLResponse(
        on connection: NWConnection,
        statusCode: Int = 200,
        statusText: String = "OK",
        html: String
    ) {
        let body = Data(html.utf8)
        let header = "HTTP/1.1 \(statusCode) \(statusText)\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: \(body.count)\r\nConnection: close\r\n\r\n"
        var response = Data(header.utf8)
        response.append(body)
        connection.send(content: response, completion: .contentProcessed { _ in
            connection.cancel()
        })
    }

    nonisolated private static let fragmentBridgeHTML = """
    <!doctype html><html><body style="font-family:-apple-system,sans-serif;padding:40px;text-align:center;">
    <p>Completing Google Sign-In for Morph...</p>
    <script>
    if (window.location.hash && window.location.hash.length > 1) {
        window.location.replace('/auth/fragment?' + window.location.hash.substring(1));
    }
    </script>
    </body></html>
    """

    nonisolated private static let successHTML = """
    <!doctype html><html><body style="font-family:-apple-system,sans-serif;padding:56px;text-align:center;background:#111;color:#f5f5f5;">
    <h2>Signed in to Morph</h2>
    <p style="color:#a3a3a3;">You signed in successfully. Redirecting back to Morph...</p>
    <p style="margin-top:24px;"><a href="morph://auth-callback" style="display:inline-block;padding:10px 18px;background:#fff;color:#111;text-decoration:none;border-radius:8px;font-weight:600;">Open Morph</a></p>
    <script>
    setTimeout(function() { window.location.href = 'morph://auth-callback'; }, 350);
    </script>
    </body></html>
    """

    nonisolated private static func htmlEscaped(_ text: String) -> String {
        text
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "'", with: "&#39;")
    }

    nonisolated static func errorHTML(_ message: String) -> String {
        let escaped = htmlEscaped(message)
        return "<!doctype html><html><body style=\"font-family:-apple-system,sans-serif;padding:48px;text-align:center;\"><h2>Sign-In Failed</h2><p>\(escaped)</p></body></html>"
    }
}

private final class LockedPortBox: @unchecked Sendable {
    private let lock = NSLock()
    private var port: UInt16?

    func set(_ value: UInt16) {
        lock.lock()
        port = value
        lock.unlock()
    }

    func get() -> UInt16? {
        lock.lock()
        defer { lock.unlock() }
        return port
    }
}
