import AppKit
import CryptoKit
import Darwin
import Foundation
import Security

public enum GoogleOAuthError: LocalizedError, Sendable, Equatable {
    case missingClientCredentials
    case notAuthenticated
    case insufficientScopes([String])
    case loopbackFailed(String)
    case cancelled
    case timeout
    case tokenExchangeFailed(String)
    case tokenRefreshFailed(String)
    case keychainError(OSStatus)
    case testingEnvironmentBlocked

    public var errorDescription: String? {
        switch self {
        case .missingClientCredentials:
            return "Google OAuth Client ID is not configured. Add it in Google OAuth Client Setup."
        case .notAuthenticated:
            return "Google account is not connected. Toggle the connector on in Settings to sign in."
        case .insufficientScopes(let missing):
            return "Missing Google OAuth permissions: \(missing.joined(separator: ", ")). Reconnect in Settings."
        case .loopbackFailed(let reason):
            return "Google OAuth loopback listener failed: \(reason)"
        case .cancelled:
            return "Google sign-in was cancelled."
        case .timeout:
            return "Google sign-in timed out before completing."
        case .tokenExchangeFailed(let reason):
            return "Failed to exchange Google authorization code: \(reason)"
        case .tokenRefreshFailed(let reason):
            return "Failed to refresh Google access token: \(reason)"
        case .keychainError(let status):
            return "Keychain error (\(status)) while accessing Google OAuth credentials."
        case .testingEnvironmentBlocked:
            return "Interactive Google OAuth browser sign-in is disabled in test mode."
        }
    }
}

public struct GoogleOAuthSession: Sendable, Equatable {
    public let email: String?
    public let scopes: [String]

    public init(email: String?, scopes: [String]) {
        self.email = email
        self.scopes = scopes
    }
}

public struct GoogleOAuthClientConfig: Codable, Sendable, Equatable {
    public let clientId: String
    public let clientSecret: String?

    public init(clientId: String, clientSecret: String? = nil) {
        self.clientId = clientId
        self.clientSecret = clientSecret
    }
}

struct GoogleOAuthTokens: Codable, Sendable, Equatable {
    var accessToken: String
    var refreshToken: String?
    var expiresAt: Date
    var scopes: [String]
    var email: String?
}

public final class GoogleOAuthConnector: @unchecked Sendable {
    public static let shared = GoogleOAuthConnector()

    public static let defaultKeychainService = "com.morph.notch.google-oauth"
    private static let tokensAccount = "oauth_tokens"
    private static let clientConfigAccount = "oauth_client_config"

    private let lock = NSLock()
    private let keychainService: String
    private let urlSession: URLSession

    private var cachedTokens: GoogleOAuthTokens?
    private var hasLoadedTokens = false
    private var cachedClientConfig: GoogleOAuthClientConfig?
    private var hasLoadedClientConfig = false
    private var inFlightRefreshTask: Task<String, Error>?

    public init(
        keychainService: String? = nil,
        urlSession: URLSession = .shared
    ) {
        if let keychainService {
            self.keychainService = keychainService
        } else if MorphEnvironment.isTestingEnvironment {
            self.keychainService = "\(Self.defaultKeychainService).test.\(ProcessInfo.processInfo.processIdentifier)"
        } else {
            self.keychainService = Self.defaultKeychainService
        }
        self.urlSession = urlSession
    }

    // MARK: - Client Credentials

    public func resolvedClientConfig() -> GoogleOAuthClientConfig? {
        if let saved = loadSavedClientConfig(), !saved.clientId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return saved
        }
        if let envCreds = MorphSecrets.googleOAuthClientCredentials() {
            return GoogleOAuthClientConfig(clientId: envCreds.clientId, clientSecret: envCreds.clientSecret)
        }
        return nil
    }

    public func hasClientCredentials() -> Bool {
        resolvedClientConfig() != nil
    }

    public func configuredClientID() -> String? {
        resolvedClientConfig()?.clientId
    }

    public func saveClientCredentials(clientId: String, clientSecret: String?) throws {
        let trimmedId = clientId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedId.isEmpty else {
            try clearClientCredentials()
            return
        }
        let trimmedSecret = clientSecret?.trimmingCharacters(in: .whitespacesAndNewlines)
        let config = GoogleOAuthClientConfig(
            clientId: trimmedId,
            clientSecret: (trimmedSecret?.isEmpty == false) ? trimmedSecret : nil
        )
        let data = try JSONEncoder().encode(config)
        try saveKeychainData(data, account: Self.clientConfigAccount)
        lock.lock()
        cachedClientConfig = config
        hasLoadedClientConfig = true
        lock.unlock()
    }

    public func clearClientCredentials() throws {
        try deleteKeychainItem(account: Self.clientConfigAccount)
        lock.lock()
        cachedClientConfig = nil
        hasLoadedClientConfig = true
        lock.unlock()
    }

    // MARK: - Token State

    public func hasStoredTokens() -> Bool {
        guard let tokens = loadTokens() else { return false }
        return !tokens.accessToken.isEmpty || (tokens.refreshToken?.isEmpty == false)
    }

    public func storedAccountEmail() -> String? {
        loadTokens()?.email
    }

    public func storedScopes() -> [String] {
        loadTokens()?.scopes ?? []
    }

    public func clearTokens() throws {
        try deleteKeychainItem(account: Self.tokensAccount)
        lock.lock()
        cachedTokens = nil
        hasLoadedTokens = true
        inFlightRefreshTask?.cancel()
        inFlightRefreshTask = nil
        lock.unlock()
    }

    // MARK: - Access Token & Automatic Refresh

    public func validAccessToken(forScopes scopes: [String] = []) async throws -> String {
        guard let tokens = loadTokens() else {
            throw GoogleOAuthError.notAuthenticated
        }

        if !scopes.isEmpty && !tokens.scopes.isEmpty {
            let granted = Set(tokens.scopes)
            let missing = scopes.filter { !granted.contains($0) }
            if !missing.isEmpty {
                throw GoogleOAuthError.insufficientScopes(missing)
            }
        }

        if !tokens.accessToken.isEmpty && tokens.expiresAt > Date().addingTimeInterval(60) {
            return tokens.accessToken
        }

        guard let refreshToken = tokens.refreshToken, !refreshToken.isEmpty else {
            throw GoogleOAuthError.notAuthenticated
        }

        let task: Task<String, Error> = lock.withLock {
            if let existing = inFlightRefreshTask {
                return existing
            }
            let created = Task<String, Error> { [weak self] in
                guard let self else { throw GoogleOAuthError.notAuthenticated }
                defer {
                    self.clearInFlightRefreshTask()
                }
                return try await self.performTokenRefresh(refreshToken: refreshToken, existingTokens: tokens)
            }
            inFlightRefreshTask = created
            return created
        }

        return try await task.value
    }

    private func clearInFlightRefreshTask() {
        lock.withLock {
            inFlightRefreshTask = nil
        }
    }

    // MARK: - PKCE Loopback OAuth Flow

    public func authenticate(scopes: [String]) async throws -> GoogleOAuthSession {
        if MorphEnvironment.isTestingEnvironment {
            throw GoogleOAuthError.testingEnvironmentBlocked
        }
        guard let config = resolvedClientConfig() else {
            throw GoogleOAuthError.missingClientCredentials
        }

        let existingScopes = storedScopes()
        var mergedScopes = ["openid", "email"]
        for scope in existingScopes + scopes where !mergedScopes.contains(scope) {
            mergedScopes.append(scope)
        }

        let codeVerifier = try Self.generateRandomBase64URL(byteCount: 48)
        let codeChallenge = Self.base64URLEncode(Data(SHA256.hash(data: Data(codeVerifier.utf8))))
        let state = try Self.generateRandomBase64URL(byteCount: 24)

        let loopback = try LoopbackHTTPServer()
        defer { loopback.stop() }

        let redirectURI = "http://127.0.0.1:\(loopback.port)/oauth2callback"
        var components = URLComponents(string: "https://accounts.google.com/o/oauth2/v2/auth")!
        components.queryItems = [
            URLQueryItem(name: "client_id", value: config.clientId),
            URLQueryItem(name: "redirect_uri", value: redirectURI),
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "scope", value: mergedScopes.joined(separator: " ")),
            URLQueryItem(name: "code_challenge", value: codeChallenge),
            URLQueryItem(name: "code_challenge_method", value: "S256"),
            URLQueryItem(name: "state", value: state),
            URLQueryItem(name: "access_type", value: "offline"),
            URLQueryItem(name: "prompt", value: "consent")
        ]

        guard let authURL = components.url else {
            throw GoogleOAuthError.loopbackFailed("Invalid Google OAuth URL")
        }

        await MainActor.run {
            _ = NSWorkspace.shared.open(authURL)
        }

        let callbackQuery = try await loopback.waitForCallback(timeoutSeconds: 180)
        if let errorParam = callbackQuery["error"] {
            if errorParam == "access_denied" {
                throw GoogleOAuthError.cancelled
            }
            throw GoogleOAuthError.tokenExchangeFailed(errorParam)
        }

        guard callbackQuery["state"] == state else {
            throw GoogleOAuthError.tokenExchangeFailed("OAuth state mismatch")
        }
        guard let code = callbackQuery["code"], !code.isEmpty else {
            throw GoogleOAuthError.tokenExchangeFailed("Missing authorization code")
        }

        let tokens = try await exchangeCodeForTokens(
            code: code,
            codeVerifier: codeVerifier,
            redirectURI: redirectURI,
            config: config,
            requestedScopes: mergedScopes
        )

        try saveTokens(tokens)
        return GoogleOAuthSession(email: tokens.email, scopes: tokens.scopes)
    }

    // MARK: - Testing / Internal Helpers

    func storeTokensForTesting(
        accessToken: String,
        refreshToken: String?,
        expiresAt: Date,
        scopes: [String],
        email: String? = nil
    ) throws {
        let tokens = GoogleOAuthTokens(
            accessToken: accessToken,
            refreshToken: refreshToken,
            expiresAt: expiresAt,
            scopes: scopes,
            email: email
        )
        try saveTokens(tokens)
    }

    // MARK: - Token Network Requests

    private func exchangeCodeForTokens(
        code: String,
        codeVerifier: String,
        redirectURI: String,
        config: GoogleOAuthClientConfig,
        requestedScopes: [String]
    ) async throws -> GoogleOAuthTokens {
        var params: [(String, String)] = [
            ("client_id", config.clientId),
            ("code", code),
            ("code_verifier", codeVerifier),
            ("grant_type", "authorization_code"),
            ("redirect_uri", redirectURI)
        ]
        if let secret = config.clientSecret, !secret.isEmpty {
            params.append(("client_secret", secret))
        }

        let json = try await postFormURLEncoded(
            url: URL(string: "https://oauth2.googleapis.com/token")!,
            params: params,
            errorBuilder: { .tokenExchangeFailed($0) }
        )

        guard let accessToken = json["access_token"] as? String, !accessToken.isEmpty else {
            throw GoogleOAuthError.tokenExchangeFailed("Missing access_token in response")
        }

        let expiresIn = (json["expires_in"] as? Double) ?? Double(json["expires_in"] as? Int ?? 3600)
        let existingRefresh = loadTokens()?.refreshToken
        let refreshToken = (json["refresh_token"] as? String) ?? existingRefresh
        let grantedScopes: [String]
        if let scopeString = json["scope"] as? String, !scopeString.isEmpty {
            grantedScopes = scopeString.split(separator: " ").map(String.init)
        } else {
            grantedScopes = requestedScopes
        }

        var email = (json["id_token"] as? String).flatMap(Self.extractEmailFromJWT)
        if email == nil {
            email = await fetchUserEmail(accessToken: accessToken)
        }

        return GoogleOAuthTokens(
            accessToken: accessToken,
            refreshToken: refreshToken,
            expiresAt: Date().addingTimeInterval(expiresIn),
            scopes: grantedScopes,
            email: email ?? loadTokens()?.email
        )
    }

    private func performTokenRefresh(refreshToken: String, existingTokens: GoogleOAuthTokens) async throws -> String {
        guard let config = resolvedClientConfig() else {
            throw GoogleOAuthError.missingClientCredentials
        }

        var params: [(String, String)] = [
            ("client_id", config.clientId),
            ("refresh_token", refreshToken),
            ("grant_type", "refresh_token")
        ]
        if let secret = config.clientSecret, !secret.isEmpty {
            params.append(("client_secret", secret))
        }

        let json = try await postFormURLEncoded(
            url: URL(string: "https://oauth2.googleapis.com/token")!,
            params: params,
            errorBuilder: { .tokenRefreshFailed($0) }
        )

        guard let accessToken = json["access_token"] as? String, !accessToken.isEmpty else {
            throw GoogleOAuthError.tokenRefreshFailed("Missing access_token in refresh response")
        }

        let expiresIn = (json["expires_in"] as? Double) ?? Double(json["expires_in"] as? Int ?? 3600)
        var updated = existingTokens
        updated.accessToken = accessToken
        updated.expiresAt = Date().addingTimeInterval(expiresIn)
        if let newRefresh = json["refresh_token"] as? String, !newRefresh.isEmpty {
            updated.refreshToken = newRefresh
        }
        if let scopeString = json["scope"] as? String, !scopeString.isEmpty {
            updated.scopes = scopeString.split(separator: " ").map(String.init)
        }

        try saveTokens(updated)
        return accessToken
    }

    private func postFormURLEncoded(
        url: URL,
        params: [(String, String)],
        errorBuilder: (String) -> GoogleOAuthError
    ) async throws -> [String: Any] {
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded; charset=utf-8", forHTTPHeaderField: "Content-Type")
        request.httpBody = Self.formURLEncode(params).data(using: .utf8)

        let (data, response) = try await urlSession.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw errorBuilder("Invalid HTTP response")
        }
        let json = (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
        if !(200...299).contains(http.statusCode) {
            let desc = (json["error_description"] as? String)
                ?? (json["error"] as? String)
                ?? String(data: data, encoding: .utf8)
                ?? "HTTP \(http.statusCode)"
            throw errorBuilder(desc)
        }
        return json
    }

    private func fetchUserEmail(accessToken: String) async -> String? {
        var request = URLRequest(url: URL(string: "https://www.googleapis.com/oauth2/v2/userinfo")!)
        request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        guard let (data, response) = try? await urlSession.data(for: request),
              let http = response as? HTTPURLResponse,
              (200...299).contains(http.statusCode),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        return json["email"] as? String
    }

    // MARK: - Keychain Persistence

    private func loadTokens() -> GoogleOAuthTokens? {
        lock.lock()
        if hasLoadedTokens {
            let cached = cachedTokens
            lock.unlock()
            return cached
        }
        lock.unlock()

        guard let data = try? readKeychainData(account: Self.tokensAccount),
              let decoded = try? JSONDecoder().decode(GoogleOAuthTokens.self, from: data) else {
            lock.lock()
            hasLoadedTokens = true
            cachedTokens = nil
            lock.unlock()
            return nil
        }

        lock.lock()
        hasLoadedTokens = true
        cachedTokens = decoded
        lock.unlock()
        return decoded
    }

    private func saveTokens(_ tokens: GoogleOAuthTokens) throws {
        let data = try JSONEncoder().encode(tokens)
        try saveKeychainData(data, account: Self.tokensAccount)
        lock.lock()
        cachedTokens = tokens
        hasLoadedTokens = true
        lock.unlock()
    }

    private func loadSavedClientConfig() -> GoogleOAuthClientConfig? {
        lock.lock()
        if hasLoadedClientConfig {
            let cached = cachedClientConfig
            lock.unlock()
            return cached
        }
        lock.unlock()

        guard let data = try? readKeychainData(account: Self.clientConfigAccount),
              let decoded = try? JSONDecoder().decode(GoogleOAuthClientConfig.self, from: data) else {
            lock.lock()
            hasLoadedClientConfig = true
            cachedClientConfig = nil
            lock.unlock()
            return nil
        }

        lock.lock()
        hasLoadedClientConfig = true
        cachedClientConfig = decoded
        lock.unlock()
        return decoded
    }

    private func baseKeychainQuery(account: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keychainService,
            kSecAttrAccount as String: account
        ]
    }

    private func saveKeychainData(_ data: Data, account: String) throws {
        let deleteQuery = baseKeychainQuery(account: account)
        SecItemDelete(deleteQuery as CFDictionary)

        var addQuery = deleteQuery
        addQuery[kSecValueData as String] = data
        addQuery[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock

        let status = SecItemAdd(addQuery as CFDictionary, nil)
        guard status == errSecSuccess else {
            throw GoogleOAuthError.keychainError(status)
        }
    }

    private func readKeychainData(account: String) throws -> Data? {
        var query = baseKeychainQuery(account: account)
        query[kSecReturnData as String] = kCFBooleanTrue
        query[kSecMatchLimit as String] = kSecMatchLimitOne

        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        if status == errSecItemNotFound {
            return nil
        }
        guard status == errSecSuccess else {
            throw GoogleOAuthError.keychainError(status)
        }
        return item as? Data
    }

    private func deleteKeychainItem(account: String) throws {
        let status = SecItemDelete(baseKeychainQuery(account: account) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw GoogleOAuthError.keychainError(status)
        }
    }

    // MARK: - Encoding & PKCE Helpers

    private static func generateRandomBase64URL(byteCount: Int) throws -> String {
        var bytes = [UInt8](repeating: 0, count: byteCount)
        let status = SecRandomCopyBytes(kSecRandomDefault, byteCount, &bytes)
        guard status == errSecSuccess else {
            throw GoogleOAuthError.loopbackFailed("SecRandomCopyBytes failed (\(status))")
        }
        return base64URLEncode(Data(bytes))
    }

    private static func base64URLEncode(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    private static func formURLEncode(_ params: [(String, String)]) -> String {
        var allowed = CharacterSet.urlQueryAllowed
        allowed.remove(charactersIn: "+&=")
        return params.map { key, value in
            let k = key.addingPercentEncoding(withAllowedCharacters: allowed) ?? key
            let v = value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
            return "\(k)=\(v)"
        }.joined(separator: "&")
    }

    private static func extractEmailFromJWT(_ jwt: String) -> String? {
        let parts = jwt.split(separator: ".")
        guard parts.count >= 2 else { return nil }
        var payload = String(parts[1])
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        let remainder = payload.count % 4
        if remainder != 0 {
            payload += String(repeating: "=", count: 4 - remainder)
        }
        guard let data = Data(base64Encoded: payload),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        return json["email"] as? String
    }
}

// MARK: - Ephemeral Loopback HTTP Server (127.0.0.1)

private final class LoopbackHTTPServer: @unchecked Sendable {
    let port: UInt16
    private let listenFD: Int32
    private let stateLock = NSLock()
    private var stopped = false

    init() throws {
        let fd = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else {
            throw GoogleOAuthError.loopbackFailed("socket() failed (\(errno))")
        }

        var reuse: Int32 = 1
        Darwin.setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &reuse, socklen_t(MemoryLayout<Int32>.size))

        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = 0
        addr.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))

        let bindResult = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                Darwin.bind(fd, sockPtr, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bindResult == 0 else {
            let err = errno
            Darwin.close(fd)
            throw GoogleOAuthError.loopbackFailed("bind() failed (\(err))")
        }

        var assignedAddr = sockaddr_in()
        var addrLen = socklen_t(MemoryLayout<sockaddr_in>.size)
        let nameResult = withUnsafeMutablePointer(to: &assignedAddr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                Darwin.getsockname(fd, sockPtr, &addrLen)
            }
        }
        guard nameResult == 0 else {
            let err = errno
            Darwin.close(fd)
            throw GoogleOAuthError.loopbackFailed("getsockname() failed (\(err))")
        }

        guard Darwin.listen(fd, 4) == 0 else {
            let err = errno
            Darwin.close(fd)
            throw GoogleOAuthError.loopbackFailed("listen() failed (\(err))")
        }

        self.listenFD = fd
        self.port = UInt16(bigEndian: assignedAddr.sin_port)
    }

    deinit {
        stop()
    }

    func stop() {
        stateLock.lock()
        let alreadyStopped = stopped
        stopped = true
        stateLock.unlock()
        if !alreadyStopped {
            Darwin.close(listenFD)
        }
    }

    func waitForCallback(timeoutSeconds: Int) async throws -> [String: String] {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                guard let self else {
                    continuation.resume(throwing: GoogleOAuthError.cancelled)
                    return
                }

                let deadline = Date().addingTimeInterval(TimeInterval(timeoutSeconds))
                while true {
                    let remaining = deadline.timeIntervalSinceNow
                    if remaining <= 0 {
                        continuation.resume(throwing: GoogleOAuthError.timeout)
                        return
                    }

                    var pfd = pollfd(fd: self.listenFD, events: Int16(POLLIN), revents: 0)
                    let pollTimeoutMs = Int32(min(remaining, 1.0) * 1000)
                    let ready = Darwin.poll(&pfd, 1, pollTimeoutMs)
                    if ready < 0 {
                        if errno == EINTR { continue }
                        continuation.resume(throwing: GoogleOAuthError.loopbackFailed("poll() failed (\(errno))"))
                        return
                    }
                    if ready == 0 {
                        self.stateLock.lock()
                        let isStopped = self.stopped
                        self.stateLock.unlock()
                        if isStopped {
                            continuation.resume(throwing: GoogleOAuthError.cancelled)
                            return
                        }
                        continue
                    }

                    var clientAddr = sockaddr_in()
                    var clientLen = socklen_t(MemoryLayout<sockaddr_in>.size)
                    let clientFD = withUnsafeMutablePointer(to: &clientAddr) { ptr in
                        ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                            Darwin.accept(self.listenFD, sockPtr, &clientLen)
                        }
                    }
                    if clientFD < 0 {
                        if errno == EINTR { continue }
                        continuation.resume(throwing: GoogleOAuthError.loopbackFailed("accept() failed (\(errno))"))
                        return
                    }

                    var buffer = [UInt8](repeating: 0, count: 8192)
                    let bytesRead = Darwin.read(clientFD, &buffer, buffer.count)
                    let requestText = bytesRead > 0 ? String(bytes: buffer[0..<bytesRead], encoding: .utf8) ?? "" : ""

                    if let query = Self.parseCallbackQuery(from: requestText) {
                        let html = """
                        <!doctype html>
                        <html><body style="font-family:-apple-system,sans-serif;text-align:center;padding:48px;">
                        <h2>Morph Connected</h2>
                        <p>You can close this tab and return to Morph.</p>
                        </body></html>
                        """
                        let response = "HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: \(html.utf8.count)\r\nConnection: close\r\n\r\n\(html)"
                        _ = response.withCString { cStr in
                            Darwin.write(clientFD, cStr, strlen(cStr))
                        }
                        Darwin.close(clientFD)
                        continuation.resume(returning: query)
                        return
                    } else {
                        let notFound = "HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
                        _ = notFound.withCString { cStr in
                            Darwin.write(clientFD, cStr, strlen(cStr))
                        }
                        Darwin.close(clientFD)
                    }
                }
            }
        }
    }

    private static func parseCallbackQuery(from httpRequest: String) -> [String: String]? {
        guard let firstLine = httpRequest.split(separator: "\r\n", maxSplits: 1).first else {
            return nil
        }
        let parts = firstLine.split(separator: " ")
        guard parts.count >= 2 else { return nil }
        let pathAndQuery = String(parts[1])
        guard pathAndQuery.hasPrefix("/oauth2callback") else { return nil }
        guard let components = URLComponents(string: "http://127.0.0.1\(pathAndQuery)") else {
            return nil
        }
        var result: [String: String] = [:]
        for item in components.queryItems ?? [] {
            if let value = item.value {
                result[item.name] = value
            }
        }
        return result
    }
}
