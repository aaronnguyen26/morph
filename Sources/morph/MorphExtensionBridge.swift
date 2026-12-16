import Combine
import Foundation
import Network

public enum MorphExtensionBridgeError: LocalizedError, Sendable, Equatable {
    case notConnected(String)
    case timeout(String)
    case remoteError(String)
    case invalidResponse(String)
    case serverError(String)

    public var errorDescription: String? {
        switch self {
        case .notConnected(let message),
             .timeout(let message),
             .remoteError(let message),
             .invalidResponse(let message),
             .serverError(let message):
            return message
        }
    }
}

/// Localhost (`127.0.0.1`) HTTP bridge for Morph's Zero-Key Browser Extension.
/// The extension polls `/poll` for queued tab commands and posts results back to `/result`.
@MainActor
public final class MorphExtensionBridge: ObservableObject {
    public static let shared = MorphExtensionBridge()
    public static let defaultPort: UInt16 = 48291

    @Published public private(set) var isConnected: Bool = false
    @Published public private(set) var connectedBrowser: String?
    @Published public private(set) var lastHeartbeat: Date?
    @Published public private(set) var isRunning: Bool = false
    @Published public private(set) var listeningPort: UInt16 = MorphExtensionBridge.defaultPort

    /// Optional shared secret; nil allows open localhost pairing on 127.0.0.1.
    public var expectedToken: String?

    private struct QueuedCommand {
        let id: String
        let payloadData: Data
    }

    private let networkQueue = DispatchQueue(label: "com.morph.extension-bridge", qos: .userInitiated)
    private var listener: NWListener?
    private var commandQueue: [QueuedCommand] = []
    private var pendingContinuations: [String: CheckedContinuation<String, Error>] = [:]
    private var watchdogTask: Task<Void, Never>?
    private let heartbeatTimeoutSeconds: TimeInterval = 15.0

    private init() {}

    /// Resolves the on-disk directory containing `MorphBrowserExtension`.
    public var extensionBundlePath: String {
        let fm = FileManager.default
        if let bundled = Bundle.main.resourceURL?.appendingPathComponent("MorphBrowserExtension").path,
           fm.fileExists(atPath: bundled) {
            return bundled
        }

        let cwdCandidate = URL(fileURLWithPath: fm.currentDirectoryPath)
            .appendingPathComponent("Resources/MorphBrowserExtension").path
        if fm.fileExists(atPath: cwdCandidate) {
            return cwdCandidate
        }

        let sourceURL = URL(fileURLWithPath: #filePath)
        let repoRoot = sourceURL
            .deletingLastPathComponent() // morph
            .deletingLastPathComponent() // Sources
            .deletingLastPathComponent() // repo root
        return repoRoot.appendingPathComponent("Resources/MorphBrowserExtension").path
    }

    /// Starts the `127.0.0.1` HTTP bridge listener.
    /// Pass `port: 0` for an ephemeral port in tests.
    public func start(port: UInt16 = MorphExtensionBridge.defaultPort) {
        if isRunning, listener != nil {
            return
        }

        stop()

        do {
            let nwPort: NWEndpoint.Port = (port == 0) ? .any : (NWEndpoint.Port(rawValue: port) ?? .any)
            let params = NWParameters.tcp
            params.allowLocalEndpointReuse = true
            params.requiredLocalEndpoint = NWEndpoint.hostPort(host: .ipv4(.loopback), port: nwPort)

            let newListener = try NWListener(using: params)
            newListener.stateUpdateHandler = { [weak self] state in
                Task { @MainActor [weak self] in
                    guard let self, self.listener === newListener else { return }
                    switch state {
                    case .ready:
                        self.isRunning = true
                        if let boundPort = newListener.port?.rawValue {
                            self.listeningPort = boundPort
                        }
                    case .failed(let error):
                        self.isRunning = false
                        self.isConnected = false
                        self.listener = nil
                        self.failAllPending(with: MorphExtensionBridgeError.serverError("Extension bridge listener failed: \(error.localizedDescription)"))
                    case .cancelled:
                        self.isRunning = false
                    default:
                        break
                    }
                }
            }

            newListener.newConnectionHandler = { [weak self] connection in
                guard let self else {
                    connection.cancel()
                    return
                }
                self.handleIncomingConnection(connection)
            }

            self.listener = newListener
            self.listeningPort = port
            newListener.start(queue: networkQueue)
            startWatchdog()
        } catch {
            isRunning = false
            isConnected = false
        }
    }

    /// Stops the HTTP bridge listener and fails any in-flight commands.
    public func stop() {
        watchdogTask?.cancel()
        watchdogTask = nil

        listener?.cancel()
        listener = nil

        commandQueue.removeAll()
        failAllPending(with: MorphExtensionBridgeError.notConnected("Browser extension bridge stopped."))

        isRunning = false
        isConnected = false
    }

    // MARK: - Public Async Tab API

    public func listTabs() async throws -> String {
        try await enqueueCommand(name: "list_tabs", args: [:])
    }

    public func openBackgroundTab(url: String) async throws -> String {
        try await enqueueCommand(name: "open_background_tab", args: ["url": url])
    }

    public func readTab(tabId: Int? = nil) async throws -> String {
        var args: [String: Any] = [:]
        if let tabId {
            args["tabId"] = tabId
        }
        return try await enqueueCommand(name: "read_tab", args: args)
    }

    public func clickInTab(tabId: Int, target: String) async throws -> String {
        try await enqueueCommand(
            name: "click_in_tab",
            args: ["tabId": tabId, "target": target]
        )
    }

    public func typeInTab(tabId: Int, selector: String, text: String, submit: Bool = false) async throws -> String {
        try await enqueueCommand(
            name: "type_in_tab",
            args: [
                "tabId": tabId,
                "selector": selector,
                "text": text,
                "submit": submit
            ]
        )
    }

    public func closeTab(tabId: Int) async throws -> String {
        try await enqueueCommand(name: "close_tab", args: ["tabId": tabId])
    }

    // MARK: - Command Queue & Continuation Management

    private func enqueueCommand(
        name: String,
        args: [String: Any],
        timeoutSeconds: TimeInterval = 15.0
    ) async throws -> String {
        guard isRunning, listener != nil else {
            throw MorphExtensionBridgeError.notConnected(
                "Browser extension bridge is not running. Start MorphExtensionBridge first."
            )
        }
        guard isConnected else {
            throw MorphExtensionBridgeError.notConnected(
                "No browser extension is connected. Load \(extensionBundlePath) in your browser."
            )
        }

        let commandId = UUID().uuidString
        let payloadObject: [String: Any] = [
            "id": commandId,
            "command": name,
            "args": args
        ]
        let payloadData = try JSONSerialization.data(withJSONObject: payloadObject, options: [])

        return try await withCheckedThrowingContinuation { continuation in
            pendingContinuations[commandId] = continuation
            commandQueue.append(QueuedCommand(id: commandId, payloadData: payloadData))

            Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(timeoutSeconds * 1_000_000_000))
                guard let self else { return }
                if let timedOut = self.pendingContinuations.removeValue(forKey: commandId) {
                    self.commandQueue.removeAll { $0.id == commandId }
                    timedOut.resume(
                        throwing: MorphExtensionBridgeError.timeout(
                            "Timed out waiting for browser extension response to '\(name)'."
                        )
                    )
                }
            }
        }
    }

    private func failAllPending(with error: Error) {
        let pending = pendingContinuations
        pendingContinuations.removeAll()
        for (_, continuation) in pending {
            continuation.resume(throwing: error)
        }
    }

    private func startWatchdog() {
        watchdogTask?.cancel()
        watchdogTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 5_000_000_000)
                guard let self else { break }
                if let last = self.lastHeartbeat,
                   Date().timeIntervalSince(last) > self.heartbeatTimeoutSeconds {
                    if self.isConnected {
                        self.isConnected = false
                    }
                }
            }
        }
    }

    // MARK: - HTTP Connection Handling

    private nonisolated func handleIncomingConnection(_ connection: NWConnection) {
        connection.start(queue: networkQueue)
        receiveHTTPRequest(on: connection, buffer: Data())
    }

    private nonisolated func receiveHTTPRequest(on connection: NWConnection, buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, isComplete, error in
            guard let self else {
                connection.cancel()
                return
            }

            if error != nil {
                connection.cancel()
                return
            }

            var accumulated = buffer
            if let data, !data.isEmpty {
                accumulated.append(data)
            }

            if let parsed = Self.parseHTTPRequest(from: accumulated) {
                Task { @MainActor [weak self] in
                    guard let self else {
                        connection.cancel()
                        return
                    }
                    let responseData = self.routeHTTPRequest(parsed)
                    self.sendHTTPResponse(responseData, on: connection)
                }
                return
            }

            if isComplete || accumulated.count > 2 * 1024 * 1024 {
                connection.cancel()
                return
            }

            self.receiveHTTPRequest(on: connection, buffer: accumulated)
        }
    }

    private nonisolated func sendHTTPResponse(_ data: Data, on connection: NWConnection) {
        connection.send(content: data, completion: .contentProcessed { _ in
            connection.cancel()
        })
    }

    private struct ParsedHTTPRequest: Sendable {
        let method: String
        let path: String
        let headers: [String: String]
        let body: Data
    }

    private nonisolated static func parseHTTPRequest(from data: Data) -> ParsedHTTPRequest? {
        guard let separatorRange = data.range(of: Data("\r\n\r\n".utf8)) else {
            return nil
        }

        let headerData = data.subdata(in: 0..<separatorRange.lowerBound)
        guard let headerString = String(data: headerData, encoding: .utf8) else {
            return nil
        }

        let lines = headerString.components(separatedBy: "\r\n")
        guard let requestLine = lines.first else {
            return nil
        }

        let parts = requestLine.split(separator: " ", omittingEmptySubsequences: true)
        guard parts.count >= 2 else {
            return nil
        }

        let method = String(parts[0]).uppercased()
        let rawTarget = String(parts[1])
        let path = rawTarget.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? rawTarget

        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            guard let colonIndex = line.firstIndex(of: ":") else { continue }
            let key = line[..<colonIndex].trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let value = line[line.index(after: colonIndex)...].trimmingCharacters(in: .whitespacesAndNewlines)
            headers[key] = value
        }

        let bodyStart = separatorRange.upperBound
        let contentLength = Int(headers["content-length"] ?? "0") ?? 0
        if data.count - bodyStart < contentLength {
            return nil
        }

        let body = contentLength > 0
            ? data.subdata(in: bodyStart..<(bodyStart + contentLength))
            : Data()

        return ParsedHTTPRequest(method: method, path: path, headers: headers, body: body)
    }

    private func routeHTTPRequest(_ request: ParsedHTTPRequest) -> Data {
        if request.method == "OPTIONS" {
            return buildHTTPResponse(status: 204, statusText: "No Content", body: nil)
        }

        if let expectedToken, !expectedToken.isEmpty {
            let provided = request.headers["x-morph-token"]
            if provided != expectedToken {
                return buildJSONResponse(status: 401, statusText: "Unauthorized", object: ["error": "Invalid X-Morph-Token"])
            }
        }

        if let browser = request.headers["x-morph-browser"], !browser.isEmpty {
            connectedBrowser = browser
        }

        switch (request.method, request.path) {
        case ("GET", "/poll"):
            lastHeartbeat = Date()
            if !isConnected {
                isConnected = true
            }
            if !commandQueue.isEmpty {
                let next = commandQueue.removeFirst()
                return buildHTTPResponse(
                    status: 200,
                    statusText: "OK",
                    contentType: "application/json",
                    body: next.payloadData
                )
            }
            return buildHTTPResponse(status: 204, statusText: "No Content", body: nil)

        case ("POST", "/result"):
            lastHeartbeat = Date()
            if !isConnected {
                isConnected = true
            }
            guard let json = try? JSONSerialization.jsonObject(with: request.body) as? [String: Any],
                  let id = json["id"] as? String else {
                return buildJSONResponse(status: 400, statusText: "Bad Request", object: ["error": "Missing command id"])
            }

            let ok = (json["ok"] as? Bool) ?? false
            if let continuation = pendingContinuations.removeValue(forKey: id) {
                if ok {
                    let resultValue = json["result"] ?? [:]
                    if let formatted = Self.formatResultJSON(resultValue) {
                        continuation.resume(returning: formatted)
                    } else {
                        continuation.resume(returning: String(describing: resultValue))
                    }
                } else {
                    let errorMessage = (json["error"] as? String) ?? "Browser extension command failed."
                    continuation.resume(throwing: MorphExtensionBridgeError.remoteError(errorMessage))
                }
            }

            return buildJSONResponse(status: 200, statusText: "OK", object: ["ok": true])

        case ("GET", "/health"), ("GET", "/status"):
            return buildJSONResponse(
                status: 200,
                statusText: "OK",
                object: [
                    "running": isRunning,
                    "connected": isConnected,
                    "browser": connectedBrowser ?? NSNull(),
                    "port": Int(listeningPort)
                ]
            )

        default:
            return buildJSONResponse(status: 404, statusText: "Not Found", object: ["error": "Not found"])
        }
    }

    private static func formatResultJSON(_ value: Any) -> String? {
        guard JSONSerialization.isValidJSONObject(value),
              let data = try? JSONSerialization.data(withJSONObject: value, options: [.prettyPrinted, .sortedKeys]),
              let str = String(data: data, encoding: .utf8) else {
            return nil
        }
        return str
    }

    private func buildJSONResponse(status: Int, statusText: String, object: [String: Any]) -> Data {
        let data = (try? JSONSerialization.data(withJSONObject: object, options: [])) ?? Data("{}".utf8)
        return buildHTTPResponse(status: status, statusText: statusText, contentType: "application/json", body: data)
    }

    private func buildHTTPResponse(
        status: Int,
        statusText: String,
        contentType: String = "text/plain",
        body: Data?
    ) -> Data {
        let bodyData = body ?? Data()
        var header = "HTTP/1.1 \(status) \(statusText)\r\n"
        header += "Access-Control-Allow-Origin: *\r\n"
        header += "Access-Control-Allow-Methods: GET, POST, OPTIONS\r\n"
        header += "Access-Control-Allow-Headers: Content-Type, X-Morph-Token, X-Morph-Browser\r\n"
        header += "Connection: close\r\n"
        if !bodyData.isEmpty {
            header += "Content-Type: \(contentType); charset=utf-8\r\n"
        }
        header += "Content-Length: \(bodyData.count)\r\n\r\n"

        var response = Data(header.utf8)
        response.append(bodyData)
        return response
    }
}
