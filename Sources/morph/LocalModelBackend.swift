import Foundation

// MARK: - Local model backends
//
// Morph's agent loop speaks one neutral chat shape (the Ollama wire types).
// Two local runtimes serve it:
//
//   * Magnitude local Claude (`POST /v1/messages`, Anthropic-compatible) —
//     the default: the local Muse model on :10100 (MUSE_LOCAL_* /
//     ANTHROPIC_* env, or `~/.config/morph/.env`).
//   * Ollama (`POST /api/chat`) — opt-in only via `MORPH_ALLOW_OLLAMA` or
//     `MORPH_OLLAMA_BASE_URL`; when enabled and its server is down, Morph
//     can start `ollama serve` itself once (prompt-triggered) and retry.

public enum LocalModelBackendKind: String, Sendable, Equatable {
    case ollama
    case magnitudeClaude
}

public protocol LocalModelBackend: Sendable {
    var kind: LocalModelBackendKind { get }
    var displayName: String { get }
    /// The backend's base URL, for user-facing error messages.
    var baseURLString: String { get }
    func listModels() async throws -> [String]
    func chat(
        model: String,
        messages: [OllamaChatMessage],
        tools: [OllamaTool]?,
        think: Bool?
    ) async throws -> OllamaChatResponse
}

public enum MagnitudeBackendError: Error, LocalizedError, Sendable {
    case invalidBaseURL(String)
    case httpError(Int, String)
    case invalidResponse(String)
    case decodingError(String)
    case cancelled
    case unreachable(String)

    public var errorDescription: String? {
        switch self {
        case .invalidBaseURL(let url): return "Invalid local Claude base URL: \(url)"
        case .httpError(let code, let message): return message.isEmpty ? "Local Claude returned HTTP \(code)." : "Local Claude returned HTTP \(code): \(message)"
        case .invalidResponse(let detail): return "Invalid local Claude response: \(detail)"
        case .decodingError(let detail): return "Failed to decode local Claude response: \(detail)"
        case .cancelled: return "Local Claude request was cancelled."
        case .unreachable(let detail): return "Local Claude (Magnitude) is not reachable at \(detail)."
        }
    }
}

// MARK: - Ollama backend

public struct OllamaBackend: LocalModelBackend {
    public let client: OllamaClient
    public var kind: LocalModelBackendKind { .ollama }
    public var displayName: String { "Ollama" }
    public var baseURLString: String { client.baseURL.absoluteString }

    public init(client: OllamaClient = OllamaClient()) {
        self.client = client
    }

    public func listModels() async throws -> [String] {
        try await client.listModels().map(\.name)
    }

    public func chat(
        model: String,
        messages: [OllamaChatMessage],
        tools: [OllamaTool]?,
        think: Bool?
    ) async throws -> OllamaChatResponse {
        try await client.chat(model: model, messages: messages, tools: tools, think: think)
    }
}

// MARK: - Magnitude local Claude (Anthropic-compatible) backend

public struct MagnitudeClaudeBackend: LocalModelBackend {
    public typealias Transport = @Sendable (_ request: URLRequest) async throws -> (Data, URLResponse)

    public let baseURL: URL
    public let defaultModel: String?
    public let timeoutInterval: TimeInterval
    private let transport: Transport

    public var kind: LocalModelBackendKind { .magnitudeClaude }
    public var displayName: String { "local Claude (Magnitude)" }
    public var baseURLString: String { baseURL.absoluteString }

    /// Resolves the proxy base URL from the process environment, then
    /// `~/.config/morph/.env` / Secrets.plist (so a Finder-launched Morph.app,
    /// which does not inherit terminal env, still finds Magnitude), then the
    /// Magnitude default. Same chain for the model id and auth token.
    public static var environmentBaseURL: URL {
        let raw = ProcessInfo.processInfo.environment["MUSE_LOCAL_BASE_URL"]
            ?? ProcessInfo.processInfo.environment["ANTHROPIC_BASE_URL"]
            ?? MorphSecrets.value(env: "MUSE_LOCAL_BASE_URL", plistKey: "MUSE_LOCAL_BASE_URL")
            ?? MorphSecrets.value(env: "ANTHROPIC_BASE_URL", plistKey: "ANTHROPIC_BASE_URL")
            ?? "http://127.0.0.1:10100/inference/anthropic/proxies/claude-code"
        return URL(string: raw.trimmingCharacters(in: .whitespacesAndNewlines)) ?? URL(string: "http://127.0.0.1:10100/inference/anthropic/proxies/claude-code")!
    }

    public static var environmentModel: String? {
        let raw = ProcessInfo.processInfo.environment["MUSE_LOCAL_MODEL"]
            ?? ProcessInfo.processInfo.environment["ANTHROPIC_MODEL"]
            ?? MorphSecrets.value(env: "MUSE_LOCAL_MODEL", plistKey: "MUSE_LOCAL_MODEL")
            ?? MorphSecrets.value(env: "ANTHROPIC_MODEL", plistKey: "ANTHROPIC_MODEL")
        return raw?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false ? raw : nil
    }

    public static var environmentAuthToken: String? {
        let raw = ProcessInfo.processInfo.environment["ANTHROPIC_AUTH_TOKEN"]
            ?? MorphSecrets.value(env: "ANTHROPIC_AUTH_TOKEN", plistKey: "ANTHROPIC_AUTH_TOKEN")
        return raw?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false ? raw : "magnitude-local"
    }

    public init(baseURL: URL? = nil, defaultModel: String? = nil, timeoutInterval: TimeInterval = 120, transport: Transport? = nil) {
        self.baseURL = baseURL ?? Self.environmentBaseURL
        self.defaultModel = defaultModel ?? Self.environmentModel
        self.timeoutInterval = timeoutInterval
        self.transport = transport ?? { request in try await URLSession.shared.data(for: request) }
    }

    public func listModels() async throws -> [String] {
        var request = URLRequest(url: baseURL.appendingPathComponent("v1/models"))
        request.httpMethod = "GET"
        request.timeoutInterval = min(timeoutInterval, 5)
        request.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
        applyAuth(&request)
        let data = try await perform(request)
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let entries = json["data"] as? [[String: Any]] else {
            throw MagnitudeBackendError.invalidResponse("missing data[] in /v1/models")
        }
        return entries.compactMap { ($0["id"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
    }

    public func chat(
        model: String,
        messages: [OllamaChatMessage],
        tools: [OllamaTool]?,
        think: Bool?
    ) async throws -> OllamaChatResponse {
        var resolvedModel = model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? (defaultModel ?? "") : model
        if resolvedModel.isEmpty {
            // No env/configured model: discover the one Magnitude is serving.
            resolvedModel = (try? await listModels().first) ?? ""
        }
        guard !resolvedModel.isEmpty else {
            throw MagnitudeBackendError.invalidResponse("no local Claude model configured")
        }
        var request = URLRequest(url: baseURL.appendingPathComponent("v1/messages"))
        request.httpMethod = "POST"
        request.timeoutInterval = timeoutInterval
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
        applyAuth(&request)
        request.httpBody = try JSONSerialization.data(withJSONObject: Self.buildRequest(model: resolvedModel, messages: messages, tools: tools))

        let data = try await perform(request)
        return try Self.parseResponse(data: data, model: resolvedModel)
    }

    // MARK: - Conversion

    /// Converts neutral chat history into Anthropic Messages format.
    /// Tool calls get stable ids (stored on the call when available, else
    /// generated sequentially); subsequent `role: "tool"` results dequeue
    /// those ids in order, which matches how `AgentRunner` appends them.
    public static func buildRequest(
        model: String,
        messages: [OllamaChatMessage],
        tools: [OllamaTool]?
    ) -> [String: Any] {
        var systemParts: [String] = []
        var anthropicMessages: [[String: Any]] = []
        var pendingToolUseIDs: [String] = []
        var generatedCounter = 0

        for message in messages {
            switch message.role {
            case "system":
                if !message.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    systemParts.append(message.content)
                }
            case "assistant":
                var blocks: [[String: Any]] = []
                if !message.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    blocks.append(["type": "text", "text": message.content])
                }
                for call in message.toolCalls ?? [] {
                    generatedCounter += 1
                    let id = call.id ?? "morph_call_\(generatedCounter)"
                    pendingToolUseIDs.append(id)
                    blocks.append([
                        "type": "tool_use",
                        "id": id,
                        "name": call.function.name,
                        "input": call.function.arguments.mapValues { $0.anyValue }
                    ])
                }
                if !blocks.isEmpty {
                    anthropicMessages.append(["role": "assistant", "content": blocks])
                }
            case "tool":
                let id = pendingToolUseIDs.isEmpty ? "morph_call_unknown" : pendingToolUseIDs.removeFirst()
                anthropicMessages.append([
                    "role": "user",
                    "content": [[
                        "type": "tool_result",
                        "tool_use_id": id,
                        "content": message.content
                    ]]
                ])
            default: // "user" and anything else
                anthropicMessages.append(["role": "user", "content": message.content])
            }
        }

        var body: [String: Any] = [
            "model": model,
            "max_tokens": 4096,
            "messages": anthropicMessages
        ]
        if !systemParts.isEmpty {
            body["system"] = systemParts.joined(separator: "\n\n")
        }
        if let tools, !tools.isEmpty {
            body["tools"] = tools.map { tool in
                [
                    "name": tool.function.name,
                    "description": tool.function.description,
                    "input_schema": tool.function.parameters.anyValue
                ]
            }
        }
        return body
    }

    public static func parseResponse(data: Data, model: String) throws -> OllamaChatResponse {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw MagnitudeBackendError.decodingError("response is not JSON")
        }
        if let error = json["error"] as? [String: Any], let message = error["message"] as? String {
            throw MagnitudeBackendError.httpError(500, message)
        }
        guard let blocks = json["content"] as? [[String: Any]] else {
            throw MagnitudeBackendError.invalidResponse("missing content[] in response")
        }
        var content = ""
        var toolCalls: [OllamaToolCall] = []
        for block in blocks {
            switch block["type"] as? String {
            case "text":
                content += block["text"] as? String ?? ""
            case "tool_use":
                guard let name = block["name"] as? String, !name.isEmpty else { continue }
                let input = (block["input"] as? [String: Any] ?? [:]).mapValues { JSONValue.fromAny($0) }
                toolCalls.append(OllamaToolCall(
                    id: block["id"] as? String,
                    function: OllamaToolCallFunction(name: name, arguments: input)
                ))
            default:
                continue // thinking / redacted_thinking blocks are not surfaced
            }
        }
        return OllamaChatResponse(
            model: json["model"] as? String ?? model,
            message: OllamaChatMessage(
                role: "assistant",
                content: content,
                toolCalls: toolCalls.isEmpty ? nil : toolCalls
            ),
            done: true,
            doneReason: json["stop_reason"] as? String
        )
    }

    private func applyAuth(_ request: inout URLRequest) {
        if let token = Self.environmentAuthToken {
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            request.setValue(token, forHTTPHeaderField: "x-api-key")
        }
    }

    private func perform(_ request: URLRequest) async throws -> Data {
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await transport(request)
        } catch {
            if let urlError = error as? URLError {
                switch urlError.code {
                case .cancelled: throw MagnitudeBackendError.cancelled
                case .timedOut: throw MagnitudeBackendError.httpError(408, "Local Claude request timed out.")
                case .cannotConnectToHost, .cannotFindHost, .networkConnectionLost, .notConnectedToInternet:
                    throw MagnitudeBackendError.unreachable(baseURL.absoluteString)
                default: throw MagnitudeBackendError.unreachable("\(baseURL.absoluteString) (\(urlError.localizedDescription))")
                }
            }
            if error is CancellationError { throw MagnitudeBackendError.cancelled }
            throw MagnitudeBackendError.unreachable(baseURL.absoluteString)
        }
        guard let http = response as? HTTPURLResponse else {
            throw MagnitudeBackendError.invalidResponse("non-HTTP response")
        }
        guard (200..<300).contains(http.statusCode) else {
            let body = String(decoding: data, as: UTF8.self)
            throw MagnitudeBackendError.httpError(http.statusCode, body)
        }
        return data
    }
}

// MARK: - Discovery & Ollama auto-start

public struct DiscoveredBackend: Sendable {
    public let backend: any LocalModelBackend
    public let models: [String]
}

public enum LocalModelDiscovery {
    /// Ollama base URL from `MORPH_OLLAMA_BASE_URL` / `OLLAMA_HOST`, else :11434.
    public static var ollamaBaseURL: URL {
        if let raw = ProcessInfo.processInfo.environment["MORPH_OLLAMA_BASE_URL"]?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty, let url = URL(string: raw) {
            return url
        }
        if let host = ProcessInfo.processInfo.environment["OLLAMA_HOST"]?.trimmingCharacters(in: .whitespacesAndNewlines), !host.isEmpty {
            if let url = URL(string: host.hasPrefix("http") ? host : "http://\(host)") { return url }
        }
        return OllamaClient.defaultBaseURL
    }

    public static func ollamaBackend() -> OllamaBackend {
        OllamaBackend(client: OllamaClient(baseURL: ollamaBaseURL))
    }

    public static func magnitudeBackend() -> MagnitudeClaudeBackend {
        MagnitudeClaudeBackend()
    }

    /// True only when the user explicitly opts into Ollama:
    /// `MORPH_ALLOW_OLLAMA=1` or an explicit `MORPH_OLLAMA_BASE_URL`.
    /// By default Morph talks only to the local Claude (Magnitude) model.
    public static var ollamaExplicitlyEnabled: Bool {
        if let flag = ProcessInfo.processInfo.environment["MORPH_ALLOW_OLLAMA"]?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
            return flag == "1" || flag == "true" || flag == "yes"
        }
        if let raw = ProcessInfo.processInfo.environment["MORPH_OLLAMA_BASE_URL"]?.trimmingCharacters(in: .whitespacesAndNewlines),
           !raw.isEmpty {
            return true
        }
        return false
    }

    /// Probes the local Claude (Magnitude) first — Morph's default model
    /// source. Ollama is only probed when explicitly enabled via
    /// `MORPH_ALLOW_OLLAMA` / `MORPH_OLLAMA_BASE_URL`.
    public static func discover() async -> DiscoveredBackend? {
        if let models = try? await magnitudeBackend().listModels(), !models.isEmpty {
            return DiscoveredBackend(backend: magnitudeBackend(), models: models)
        }
        if ollamaExplicitlyEnabled,
           let models = try? await ollamaBackend().listModels(), !models.isEmpty {
            return DiscoveredBackend(backend: ollamaBackend(), models: models)
        }
        return nil
    }

    /// Starts `ollama serve` once (detached, logging to `~/.morph/ollama.log`)
    /// and waits briefly for it to answer. Only invoked from the prompt path
    /// when Ollama was expected but unreachable — never on app launch.
    public static func startOllamaServerIfNeeded() async -> Bool {
        if let models = try? await ollamaBackend().listModels(), !models.isEmpty { return true }
        guard let binary = findOllamaBinary() else { return false }
        let home = FileManager.default.homeDirectoryForCurrentUser
        let logURL = home.appendingPathComponent(".morph/ollama.log")
        try? FileManager.default.createDirectory(at: logURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: binary)
        process.arguments = ["serve"]
        process.standardOutput = FileHandle(forWritingAtPath: logURL.path)
        process.standardError = process.standardOutput
        process.currentDirectoryURL = home
        do {
            try process.run()
        } catch {
            return false
        }
        // Poll for up to ~8s.
        for _ in 0..<16 {
            try? await Task.sleep(nanoseconds: 500_000_000)
            if let models = try? await ollamaBackend().listModels(), !models.isEmpty { return true }
        }
        return false
    }

    public static func findOllamaBinary(
        candidates: [String] = ["/usr/local/bin/ollama", "/opt/homebrew/bin/ollama"]
    ) -> String? {
        for candidate in candidates where FileManager.default.isExecutableFile(atPath: candidate) {
            return candidate
        }
        // Fall back to PATH lookup.
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/which")
        process.arguments = ["ollama"]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
            process.waitUntilExit()
            guard process.terminationStatus == 0 else { return nil }
            let output = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return output.isEmpty ? nil : output
        } catch {
            return nil
        }
    }
}
