import Foundation

// MARK: - Local model backends
//
// Morph's agent loop speaks one neutral chat shape (the Ollama wire types).
// Two local runtimes serve it:
//
//   * Muse / Magnitude (`POST /v1/messages`, Anthropic-compatible) —
//     the primary default local model runtime on `127.0.0.1:10100`.
//   * Ollama (`POST /api/chat`) — strictly opt-in via `MORPH_ALLOW_OLLAMA=1`
//     or `MORPH_OLLAMA_BASE_URL`.
//
// Local backend startup for the primary runtime is handled transparently
// behind the scenes by `MuseLauncher` (Ollama is never auto-started).

public enum LocalModelBackendKind: String, Sendable, Equatable {
    case muse
    case ollama

    /// Backward-compatibility alias for Wave 1 callers referencing the previous name.
    public static let magnitudeClaude: LocalModelBackendKind = .muse
}

public enum BackendConnectionState: Sendable, Equatable {
    case unknown
    case checking
    case starting
    case ready(backendName: String, modelDisplayName: String, baseURL: String)
    case offline(backendName: String, baseURL: String, guidance: String)

    public var isReady: Bool {
        if case .ready = self { return true }
        return false
    }

    public var isStarting: Bool {
        if case .starting = self { return true }
        return false
    }

    public var isOffline: Bool {
        if case .offline = self { return true }
        return false
    }
}

public protocol LocalModelBackend: Sendable {
    var kind: LocalModelBackendKind { get }
    var displayName: String { get }
    /// The backend's base URL, for user-facing status and error messages.
    var baseURLString: String { get }
    func listModels() async throws -> [String]
    func chat(
        model: String,
        messages: [OllamaChatMessage],
        tools: [OllamaTool]?,
        think: Bool?
    ) async throws -> OllamaChatResponse
}

public enum MuseBackendError: Error, LocalizedError, Sendable, Equatable {
    case invalidBaseURL(String)
    case httpError(Int, String)
    case invalidResponse(String)
    case decodingError(String)
    case cancelled
    case unreachable(String)

    public var errorDescription: String? {
        switch self {
        case .invalidBaseURL(let url):
            return "Invalid Morph local AI base URL: \(url)"
        case .httpError(let code, let message):
            return message.isEmpty ? "Morph local AI returned HTTP \(code)." : "Morph local AI returned HTTP \(code): \(message)"
        case .invalidResponse(let detail):
            return "Invalid Morph local AI response: \(detail)"
        case .decodingError(let detail):
            return "Failed to decode Morph local AI response: \(detail)"
        case .cancelled:
            return "Morph request was cancelled."
        case .unreachable:
            return "Morph's local AI engine is unavailable. Click Retry to start it."
        }
    }

    private static func formatEndpoint(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return MuseBackend.defaultEndpointDisplay }
        if (trimmed.hasPrefix("http://") || trimmed.hasPrefix("https://")),
           let url = URL(string: trimmed) {
            return MuseBackend.displayEndpoint(for: url)
        }
        return trimmed
    }
}

public typealias MagnitudeBackendError = MuseBackendError

// MARK: - Ollama backend (strictly opt-in)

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
        think: Bool? = false
    ) async throws -> OllamaChatResponse {
        try await client.chat(model: model, messages: messages, tools: tools, think: think)
    }
}

// MARK: - Muse resolved configuration

public struct MuseResolvedConfig: Sendable, Equatable {
    public let baseURL: URL
    public let model: String?
    public let authToken: String

    public init(baseURL: URL, model: String?, authToken: String) {
        self.baseURL = baseURL
        self.model = model
        self.authToken = authToken
    }
}

// MARK: - Muse (Magnitude Anthropic-compatible) backend

public struct MuseBackend: LocalModelBackend {
    public typealias Transport = @Sendable (_ request: URLRequest) async throws -> (Data, URLResponse)

    public static let defaultBaseURL = URL(string: "http://127.0.0.1:10100/inference/anthropic/proxies/claude-code")!
    public static let defaultEndpointDisplay = "127.0.0.1:10100"
    public static let defaultAuthToken = "magnitude-local"
    public static let defaultMaxTokens = 8192
    public static let discoveryTimeoutInterval: TimeInterval = 2.5

    public static var defaultRuntimeSettingsURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".config/muse-team/runtime-settings.json")
    }

    public static let defaultSession: URLSession = {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 120
        config.timeoutIntervalForResource = 600
        config.waitsForConnectivity = false
        config.httpMaximumConnectionsPerHost = 4
        return URLSession(configuration: config)
    }()

    public let baseURL: URL
    public let defaultModel: String?
    public let authToken: String?
    public let timeoutInterval: TimeInterval
    private let session: URLSession?
    private let transport: Transport

    public var kind: LocalModelBackendKind { .muse }
    public var displayName: String { "Muse" }
    public var baseURLString: String { baseURL.absoluteString }

    /// Resolves Muse configuration in strict read-only priority order:
    /// 1. Process environment (`MUSE_LOCAL_BASE_URL`/`ANTHROPIC_BASE_URL`, `MUSE_LOCAL_MODEL`/`ANTHROPIC_MODEL`, `ANTHROPIC_AUTH_TOKEN`)
    /// 2. `MorphSecrets` (`~/.config/morph/.env`, `Secrets.plist`)
    /// 3. Read-only fallback `~/.config/muse-team/runtime-settings.json`
    /// 4. Defaults (`http://127.0.0.1:10100/inference/anthropic/proxies/claude-code`, `nil` model, `"magnitude-local"`)
    public static func resolveConfig(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        secretsLookup: (_ env: String, _ plistKey: String) -> String? = { MorphSecrets.value(env: $0, plistKey: $1) },
        runtimeSettingsURL: URL = defaultRuntimeSettingsURL
    ) -> MuseResolvedConfig {
        let runtimeEnv = readRuntimeSettingsEnv(from: runtimeSettingsURL)

        func nonEmpty(_ raw: String?) -> String? {
            guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
                return nil
            }
            return trimmed
        }

        func resolveKey(_ keys: [String]) -> String? {
            for key in keys {
                if let val = nonEmpty(environment[key]) { return val }
            }
            for key in keys {
                if let val = nonEmpty(secretsLookup(key, key)) { return val }
            }
            for key in keys {
                if let val = nonEmpty(runtimeEnv[key]) { return val }
            }
            return nil
        }

        let rawBaseURL = resolveKey(["MUSE_LOCAL_BASE_URL", "ANTHROPIC_BASE_URL"])
        let parsedURL = rawBaseURL.flatMap { URL(string: $0) }
        let baseURL = normalizeBaseURL(parsedURL ?? defaultBaseURL)
        let model = resolveKey(["MUSE_LOCAL_MODEL", "ANTHROPIC_MODEL"])
        let authToken = resolveKey(["ANTHROPIC_AUTH_TOKEN"]) ?? defaultAuthToken

        return MuseResolvedConfig(baseURL: baseURL, model: model, authToken: authToken)
    }

    public static var environmentBaseURL: URL {
        resolveConfig().baseURL
    }

    public static var environmentModel: String? {
        resolveConfig().model
    }

    public static var environmentAuthToken: String? {
        resolveConfig().authToken
    }

    /// Reads the `env` dictionary from `~/.config/muse-team/runtime-settings.json` (read-only).
    public static func readRuntimeSettingsEnv(from url: URL = defaultRuntimeSettingsURL) -> [String: String] {
        guard let data = try? Data(contentsOf: url),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return [:]
        }
        let source = (json["env"] as? [String: Any]) ?? json
        var result: [String: String] = [:]
        for (key, value) in source {
            if let str = value as? String {
                let trimmed = str.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty {
                    result[key] = trimmed
                }
            }
        }
        return result
    }

    /// Normalizes a Muse/Anthropic base URL by removing trailing slashes and any
    /// accidentally appended `/v1`, `/v1/models`, or `/v1/messages` suffixes.
    public static func normalizeBaseURL(_ url: URL) -> URL {
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            return url
        }
        var path = components.path
        while path.hasSuffix("/") {
            path.removeLast()
        }
        for suffix in ["/v1/messages", "/v1/models", "/v1"] {
            if path.hasSuffix(suffix) {
                path = String(path.dropLast(suffix.count))
                break
            }
        }
        components.path = path
        return components.url ?? url
    }

    /// Builds a normalized endpoint URL such as `{baseURL}/v1/models` or `{baseURL}/v1/messages`.
    public static func endpointURL(baseURL: URL, path: String) -> URL {
        let normalized = normalizeBaseURL(baseURL)
        let trimmedPath = path.hasPrefix("/") ? String(path.dropFirst()) : path
        return normalized.appendingPathComponent(trimmedPath)
    }

    public static func displayEndpoint(for baseURL: URL) -> String {
        guard let host = baseURL.host, !host.isEmpty else {
            return defaultEndpointDisplay
        }
        if let port = baseURL.port {
            return "\(host):\(port)"
        }
        return host
    }

    public static func offlineGuidance(for baseURL: URL = MuseBackend.environmentBaseURL) -> String {
        _ = baseURL
        return "Morph's local AI engine is not running. Click Retry to start it automatically."
    }

    public static func offlineGuidance(endpoint: String) -> String {
        _ = endpoint
        return "Morph's local AI engine is not running. Click Retry to start it automatically."
    }

    /// Formats a verbose raw model identifier (such as a Magnitude/HuggingFace GGUF path)
    /// into a clean human-readable display name.
    /// Example:
    /// `anthropic-local/hf:meta-models/Muse-Glimmer-1.5-30B-GGUF/Muse-Glimmer-1.5-30B-INT4-Q4_K.gguf`
    /// -> `"Muse Glimmer 1.5 30B"`
    public static func formatDisplayName(_ rawModelID: String) -> String {
        let trimmed = rawModelID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }

        var working = trimmed
        for prefix in ["anthropic-local/", "openai-local/", "hf:"] {
            if working.lowercased().hasPrefix(prefix) {
                working = String(working.dropFirst(prefix.count))
            }
        }
        if working.lowercased().hasPrefix("hf:") {
            working = String(working.dropFirst(3))
        }

        let hadPathSeparator = working.contains("/")
        if hadPathSeparator, let lastComponent = working.split(separator: "/").last {
            working = String(lastComponent)
        }

        // Preserve concise Ollama-style tags (e.g. "gemma4:12b") when there is no path/file suffix.
        let lowerWorking = working.lowercased()
        let hasModelFileExtension = lowerWorking.hasSuffix(".gguf")
            || lowerWorking.hasSuffix(".bin")
            || lowerWorking.hasSuffix(".safetensors")
            || lowerWorking.hasSuffix(".mlx")
        if !hadPathSeparator && !hasModelFileExtension && working.contains(":") {
            return working
        }

        for ext in [".gguf", ".bin", ".safetensors", ".mlx"] {
            if working.lowercased().hasSuffix(ext) {
                working = String(working.dropLast(ext.count))
                break
            }
        }

        // Strip trailing quantization / packaging suffixes (e.g. -INT4, -Q4_K, -Q4_K_M, -GGUF, -BF16, -QAT).
        let quantSuffixPattern = #"(?i)[-_](?:I?Q\d+(?:_[A-Z0-9]+)*|INT[48]|FP(?:4|8|16|32)|BF16|F(?:16|32)|GGUF|QAT)$"#
        while let range = working.range(of: quantSuffixPattern, options: .regularExpression) {
            let candidate = String(working[..<range.lowerBound])
            if candidate.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                break
            }
            working = candidate
        }

        let formatted = working
            .replacingOccurrences(of: "-", with: " ")
            .replacingOccurrences(of: "_", with: " ")
            .split(whereSeparator: { $0.isWhitespace })
            .joined(separator: " ")

        return formatted.isEmpty ? trimmed : formatted
    }

    public init(
        baseURL: URL? = nil,
        defaultModel: String? = MuseBackend.environmentModel,
        authToken: String? = MuseBackend.environmentAuthToken,
        timeoutInterval: TimeInterval = 120,
        session: URLSession? = nil,
        transport: Transport? = nil
    ) {
        self.baseURL = Self.normalizeBaseURL(baseURL ?? Self.environmentBaseURL)
        let trimmedModel = defaultModel?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.defaultModel = (trimmedModel?.isEmpty == false) ? trimmedModel : nil
        let trimmedToken = authToken?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.authToken = (trimmedToken?.isEmpty == false) ? trimmedToken : nil
        self.timeoutInterval = timeoutInterval
        if let transport {
            self.session = nil
            self.transport = transport
        } else {
            let liveSession = session ?? Self.defaultSession
            self.session = liveSession
            self.transport = { request in
                try await liveSession.data(for: request)
            }
        }
    }

    public func listModels() async throws -> [String] {
        var request = URLRequest(url: Self.endpointURL(baseURL: baseURL, path: "v1/models"))
        request.httpMethod = "GET"
        request.timeoutInterval = min(timeoutInterval, Self.discoveryTimeoutInterval)
        request.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
        applyAuth(&request)
        let data = try await perform(request)
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let entries = json["data"] as? [[String: Any]] else {
            throw MuseBackendError.invalidResponse("missing data[] in /v1/models")
        }
        return entries
            .compactMap { ($0["id"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    public func chat(
        model: String,
        messages: [OllamaChatMessage],
        tools: [OllamaTool]?,
        think: Bool? = false
    ) async throws -> OllamaChatResponse {
        var resolvedModel = model.trimmingCharacters(in: .whitespacesAndNewlines)
        if resolvedModel.isEmpty {
            resolvedModel = defaultModel ?? ""
        }
        if resolvedModel.isEmpty {
            // Auto-discover the active served model via /v1/models when none was configured.
            resolvedModel = (try await listModels()).first ?? ""
        }
        guard !resolvedModel.isEmpty else {
            throw MuseBackendError.invalidResponse("no Muse model configured or advertised by /v1/models")
        }

        let useStreaming = (session != nil)
        var request = URLRequest(url: Self.endpointURL(baseURL: baseURL, path: "v1/messages"))
        request.httpMethod = "POST"
        request.timeoutInterval = timeoutInterval
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(useStreaming ? "text/event-stream" : "application/json", forHTTPHeaderField: "Accept")
        request.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
        applyAuth(&request)
        request.httpBody = try JSONSerialization.data(
            withJSONObject: Self.buildRequest(
                model: resolvedModel,
                messages: messages,
                tools: tools,
                stream: useStreaming,
                think: think ?? false
            )
        )

        if let session {
            return try await performStreamingChat(request, session: session, model: resolvedModel)
        }

        let data = try await perform(request)
        return try Self.parseResponse(data: data, model: resolvedModel)
    }

    // MARK: - Image media type detection

    /// Detects the MIME media type for a base64-encoded image string (with optional `data:` URI prefix).
    /// Sniffs PNG (`iVBOR`), JPEG (`/9j/`), GIF (`R0lGOD`), WebP (`UklGR`), defaulting to `image/jpeg`.
    public static func imageMediaType(forBase64 raw: String) -> String {
        let (mediaType, _) = parseBase64Image(raw)
        return mediaType
    }

    private static func parseBase64Image(_ raw: String) -> (mediaType: String, data: String) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.lowercased().hasPrefix("data:"),
           let commaIndex = trimmed.firstIndex(of: ",") {
            let header = String(trimmed[trimmed.index(trimmed.startIndex, offsetBy: 5)..<commaIndex])
            let payload = String(trimmed[trimmed.index(after: commaIndex)...]).trimmingCharacters(in: .whitespacesAndNewlines)
            if let semiIndex = header.firstIndex(of: ";") {
                let declaredType = String(header[..<semiIndex]).trimmingCharacters(in: .whitespacesAndNewlines)
                if !declaredType.isEmpty {
                    return (declaredType, payload)
                }
            }
            return (sniffMediaType(payload), payload)
        }
        return (sniffMediaType(trimmed), trimmed)
    }

    private static func sniffMediaType(_ base64Data: String) -> String {
        if base64Data.hasPrefix("iVBOR") {
            return "image/png"
        }
        if base64Data.hasPrefix("/9j/") {
            return "image/jpeg"
        }
        if base64Data.hasPrefix("R0lGOD") {
            return "image/gif"
        }
        if base64Data.hasPrefix("UklGR") {
            return "image/webp"
        }
        return "image/jpeg"
    }

    private static func imageContentBlocks(from images: [String]?) -> [[String: Any]] {
        guard let images, !images.isEmpty else { return [] }
        return images.compactMap { raw in
            let (mediaType, data) = parseBase64Image(raw)
            guard !data.isEmpty else { return nil }
            return [
                "type": "image",
                "source": [
                    "type": "base64",
                    "media_type": mediaType,
                    "data": data
                ]
            ]
        }
    }

    // MARK: - Request & Response Conversion

    /// Converts neutral chat history into Anthropic Messages API format.
    /// - Encodes `message.images` as Anthropic base64 `image` content blocks in `user` and `tool_result` messages.
    /// - Merges consecutive `role: "tool"` messages into ONE `role: "user"` message containing all `tool_result` blocks in order.
    /// - Generates stable sequential tool IDs when missing and pairs `tool_result` blocks in FIFO order.
    public static func buildRequest(
        model: String,
        messages: [OllamaChatMessage],
        tools: [OllamaTool]?,
        stream: Bool = false,
        maxTokens: Int = defaultMaxTokens,
        think: Bool = false
    ) -> [String: Any] {
        var systemParts: [String] = []
        var anthropicMessages: [[String: Any]] = []
        var pendingToolUseIDs: [String] = []
        var pendingToolResultBlocks: [[String: Any]] = []
        var generatedCounter = 0

        func appendMergedUserTurn(blocks newBlocks: [[String: Any]]) {
            if let lastRole = anthropicMessages.last?["role"] as? String, lastRole == "user" {
                let lastIndex = anthropicMessages.count - 1
                var merged: [[String: Any]] = []
                if let existingBlocks = anthropicMessages[lastIndex]["content"] as? [[String: Any]] {
                    merged.append(contentsOf: existingBlocks)
                } else if let existingText = anthropicMessages[lastIndex]["content"] as? String, !existingText.isEmpty {
                    merged.append(["type": "text", "text": existingText])
                }
                merged.append(contentsOf: newBlocks)
                anthropicMessages[lastIndex]["content"] = merged
            } else {
                anthropicMessages.append(["role": "user", "content": newBlocks])
            }
        }

        func flushPendingToolResults() {
            guard !pendingToolResultBlocks.isEmpty else { return }
            appendMergedUserTurn(blocks: pendingToolResultBlocks)
            pendingToolResultBlocks.removeAll(keepingCapacity: true)
        }

        for message in messages {
            switch message.role {
            case "system":
                if !message.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    systemParts.append(message.content)
                }

            case "assistant":
                flushPendingToolResults()
                pendingToolUseIDs.removeAll(keepingCapacity: true)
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
                let imgBlocks = imageContentBlocks(from: message.images)
                let toolResultContent: Any
                if imgBlocks.isEmpty {
                    toolResultContent = message.content
                } else {
                    var blocks: [[String: Any]] = []
                    if !message.content.isEmpty {
                        blocks.append(["type": "text", "text": message.content])
                    }
                    blocks.append(contentsOf: imgBlocks)
                    toolResultContent = blocks
                }
                pendingToolResultBlocks.append([
                    "type": "tool_result",
                    "tool_use_id": id,
                    "content": toolResultContent
                ])

            default: // "user" and anything else
                pendingToolUseIDs.removeAll(keepingCapacity: true)
                let imgBlocks = imageContentBlocks(from: message.images)
                if !pendingToolResultBlocks.isEmpty {
                    var combined = pendingToolResultBlocks
                    pendingToolResultBlocks.removeAll(keepingCapacity: true)
                    combined.append(contentsOf: imgBlocks)
                    if !message.content.isEmpty {
                        combined.append(["type": "text", "text": message.content])
                    }
                    appendMergedUserTurn(blocks: combined)
                } else if !imgBlocks.isEmpty {
                    var blocks: [[String: Any]] = imgBlocks
                    if !message.content.isEmpty {
                        blocks.append(["type": "text", "text": message.content])
                    }
                    appendMergedUserTurn(blocks: blocks)
                } else if let lastRole = anthropicMessages.last?["role"] as? String, lastRole == "user" {
                    let blocks: [[String: Any]] = message.content.isEmpty
                        ? []
                        : [["type": "text", "text": message.content]]
                    appendMergedUserTurn(blocks: blocks)
                } else {
                    anthropicMessages.append(["role": "user", "content": message.content])
                }
            }
        }

        flushPendingToolResults()

        var body: [String: Any] = [
            "model": model,
            "max_tokens": maxTokens,
            "messages": anthropicMessages
        ]
        if think {
            body["output_config"] = ["effort": "low"]
        } else {
            body["thinking"] = ["type": "disabled"]
        }
        if stream {
            body["stream"] = true
        }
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
            throw MuseBackendError.decodingError("response is not JSON")
        }
        if let error = json["error"] as? [String: Any], let message = error["message"] as? String {
            throw MuseBackendError.httpError(500, message)
        }
        guard let blocks = json["content"] as? [[String: Any]] else {
            throw MuseBackendError.invalidResponse("missing content[] in response")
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

    /// Parses a buffered Anthropic Messages SSE payload (`text/event-stream`) into `OllamaChatResponse`.
    public static func parseSSEResponse(data: Data, model: String) throws -> OllamaChatResponse {
        let text = String(decoding: data, as: UTF8.self)
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false).map {
            String($0).trimmingCharacters(in: CharacterSet(charactersIn: "\r"))
        }
        return try parseSSEResponse(lines: lines, model: model)
    }

    /// Parses Anthropic Messages SSE lines (`event:` / `data:`) into `OllamaChatResponse`,
    /// accumulating `text_delta` and `input_json_delta` tool inputs while skipping `thinking_delta`.
    public static func parseSSEResponse(lines: [String], model: String) throws -> OllamaChatResponse {
        var parser = MuseSSEParser(fallbackModel: model)
        for line in lines {
            let shouldStop = try parser.consume(line: line)
            if shouldStop {
                break
            }
        }
        return try parser.finish()
    }

    // MARK: - SSE Stream Parser

    struct MuseSSEParser {
        private enum StreamBlock {
            case text
            case thinking
            case toolUse(id: String?, name: String, initialInput: [String: JSONValue], jsonFragments: String)
        }

        private var resolvedModel: String
        private var stopReason: String?
        private var textBuffer = ""
        private var blocks: [Int: StreamBlock] = [:]
        private var toolOrder: [Int] = []
        private var sawEvent = false
        private var nextFallbackIndex = 0

        init(fallbackModel: String) {
            self.resolvedModel = fallbackModel
        }

        /// Consumes one SSE line. Returns `true` when `message_stop` is reached.
        mutating func consume(line: String) throws -> Bool {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            guard trimmed.hasPrefix("data:") else {
                return false
            }
            let payloadString = trimmed.dropFirst(5).trimmingCharacters(in: .whitespacesAndNewlines)
            if payloadString.isEmpty || payloadString == "[DONE]" {
                return false
            }
            guard let payloadData = payloadString.data(using: .utf8),
                  let json = try? JSONSerialization.jsonObject(with: payloadData) as? [String: Any] else {
                throw MuseBackendError.decodingError("invalid SSE JSON frame")
            }

            sawEvent = true
            let eventType = json["type"] as? String ?? ""

            switch eventType {
            case "message_start":
                if let message = json["message"] as? [String: Any] {
                    if let m = message["model"] as? String, !m.isEmpty {
                        resolvedModel = m
                    }
                    if let sr = message["stop_reason"] as? String, !sr.isEmpty {
                        stopReason = sr
                    }
                }

            case "content_block_start":
                let index = json["index"] as? Int ?? nextFallbackIndex
                nextFallbackIndex = max(nextFallbackIndex, index + 1)
                let contentBlock = json["content_block"] as? [String: Any]
                switch contentBlock?["type"] as? String {
                case "text":
                    blocks[index] = .text
                    if let initialText = contentBlock?["text"] as? String, !initialText.isEmpty {
                        textBuffer += initialText
                    }
                case "tool_use":
                    let id = contentBlock?["id"] as? String
                    let name = contentBlock?["name"] as? String ?? ""
                    let initialInput = (contentBlock?["input"] as? [String: Any] ?? [:]).mapValues { JSONValue.fromAny($0) }
                    blocks[index] = .toolUse(id: id, name: name, initialInput: initialInput, jsonFragments: "")
                    if !toolOrder.contains(index) {
                        toolOrder.append(index)
                    }
                default:
                    blocks[index] = .thinking
                }

            case "content_block_delta":
                let delta = json["delta"] as? [String: Any]
                switch delta?["type"] as? String {
                case "text_delta":
                    if let text = delta?["text"] as? String {
                        textBuffer += text
                    }
                case "input_json_delta":
                    if let index = json["index"] as? Int,
                       case .toolUse(let id, let name, let initialInput, var fragments) = blocks[index],
                       let partial = delta?["partial_json"] as? String {
                        fragments += partial
                        blocks[index] = .toolUse(id: id, name: name, initialInput: initialInput, jsonFragments: fragments)
                    }
                default:
                    // Ignore thinking_delta, signature_delta, and unknown delta types.
                    break
                }

            case "message_delta":
                if let delta = json["delta"] as? [String: Any],
                   let sr = delta["stop_reason"] as? String, !sr.isEmpty {
                    stopReason = sr
                }

            case "message_stop":
                return true

            case "error":
                let message = ((json["error"] as? [String: Any])?["message"] as? String) ?? "Muse stream error"
                throw MuseBackendError.httpError(500, message)

            default:
                break
            }

            return false
        }

        func finish() throws -> OllamaChatResponse {
            guard sawEvent else {
                throw MuseBackendError.invalidResponse("empty SSE stream")
            }

            var toolCalls: [OllamaToolCall] = []
            for index in toolOrder {
                guard case .toolUse(let id, let name, let initialInput, let fragments) = blocks[index],
                      !name.isEmpty else {
                    continue
                }
                let trimmed = fragments.trimmingCharacters(in: .whitespacesAndNewlines)
                let arguments: [String: JSONValue]
                if trimmed.isEmpty {
                    arguments = initialInput
                } else {
                    guard let data = trimmed.data(using: .utf8),
                          let parsed = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                        throw MuseBackendError.decodingError("invalid tool_use input_json_delta for \(name)")
                    }
                    arguments = parsed.mapValues { JSONValue.fromAny($0) }
                }
                toolCalls.append(OllamaToolCall(
                    id: id,
                    function: OllamaToolCallFunction(name: name, arguments: arguments)
                ))
            }

            return OllamaChatResponse(
                model: resolvedModel,
                message: OllamaChatMessage(
                    role: "assistant",
                    content: textBuffer,
                    toolCalls: toolCalls.isEmpty ? nil : toolCalls
                ),
                done: true,
                doneReason: stopReason
            )
        }
    }

    // MARK: - Transport Helpers

    private func applyAuth(_ request: inout URLRequest) {
        if let token = authToken {
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            request.setValue(token, forHTTPHeaderField: "x-api-key")
        }
    }

    private func performStreamingChat(
        _ request: URLRequest,
        session: URLSession,
        model: String
    ) async throws -> OllamaChatResponse {
        let bytes: URLSession.AsyncBytes
        let response: URLResponse
        do {
            (bytes, response) = try await session.bytes(for: request)
        } catch {
            throw mapTransportError(error)
        }

        guard let http = response as? HTTPURLResponse else {
            throw MuseBackendError.invalidResponse("non-HTTP response")
        }

        guard (200..<300).contains(http.statusCode) else {
            var errorData = Data()
            do {
                for try await byte in bytes {
                    errorData.append(byte)
                    if errorData.count >= 8192 { break }
                }
            } catch {
                // Fall back to empty/partial error body on stream read failure.
            }
            throw MuseBackendError.httpError(http.statusCode, extractErrorMessage(from: errorData))
        }

        let contentType = http.value(forHTTPHeaderField: "Content-Type")?.lowercased() ?? ""
        if contentType.contains("application/json") && !contentType.contains("text/event-stream") {
            var data = Data()
            do {
                for try await byte in bytes {
                    data.append(byte)
                }
            } catch {
                throw mapTransportError(error)
            }
            return try Self.parseResponse(data: data, model: model)
        }

        var parser = MuseSSEParser(fallbackModel: model)
        do {
            for try await line in bytes.lines {
                if try parser.consume(line: line) {
                    break
                }
            }
        } catch let museError as MuseBackendError {
            throw museError
        } catch {
            throw mapTransportError(error)
        }

        return try parser.finish()
    }

    private func perform(_ request: URLRequest) async throws -> Data {
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await transport(request)
        } catch {
            throw mapTransportError(error)
        }
        guard let http = response as? HTTPURLResponse else {
            throw MuseBackendError.invalidResponse("non-HTTP response")
        }
        guard (200..<300).contains(http.statusCode) else {
            throw MuseBackendError.httpError(http.statusCode, extractErrorMessage(from: data))
        }
        return data
    }

    private func mapTransportError(_ error: Error) -> MuseBackendError {
        if let urlError = error as? URLError {
            switch urlError.code {
            case .cancelled:
                return .cancelled
            case .timedOut:
                return .httpError(408, "Morph local AI request timed out.")
            case .cannotConnectToHost, .cannotFindHost, .networkConnectionLost, .notConnectedToInternet:
                return .unreachable(Self.displayEndpoint(for: baseURL))
            default:
                return .unreachable(Self.displayEndpoint(for: baseURL))
            }
        }
        if error is CancellationError {
            return .cancelled
        }
        return .unreachable(Self.displayEndpoint(for: baseURL))
    }

    private func extractErrorMessage(from data: Data) -> String {
        if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let error = json["error"] as? [String: Any],
           let message = error["message"] as? String,
           !message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return message.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

public typealias MagnitudeClaudeBackend = MuseBackend

// MARK: - Discovery

public struct DiscoveredBackend: Sendable {
    public let backend: any LocalModelBackend
    public let models: [String]

    public init(backend: any LocalModelBackend, models: [String]) {
        self.backend = backend
        self.models = models
    }
}

public enum LocalModelDiscovery {
    /// Ollama base URL from `MORPH_OLLAMA_BASE_URL` / `OLLAMA_HOST`, else :11434.
    public static var ollamaBaseURL: URL {
        if let raw = ProcessInfo.processInfo.environment["MORPH_OLLAMA_BASE_URL"]?.trimmingCharacters(in: .whitespacesAndNewlines),
           !raw.isEmpty,
           let url = URL(string: raw) {
            return url
        }
        if let host = ProcessInfo.processInfo.environment["OLLAMA_HOST"]?.trimmingCharacters(in: .whitespacesAndNewlines),
           !host.isEmpty {
            if let url = URL(string: host.hasPrefix("http") ? host : "http://\(host)") {
                return url
            }
        }
        return OllamaClient.defaultBaseURL
    }

    public static func ollamaBackend() -> OllamaBackend {
        OllamaBackend(client: OllamaClient(baseURL: ollamaBaseURL))
    }

    public static func museBackend(timeoutInterval: TimeInterval = 120) -> MuseBackend {
        MuseBackend(timeoutInterval: timeoutInterval)
    }

    /// Backward-compatibility alias for Wave 1 callers.
    public static func magnitudeBackend() -> MuseBackend {
        museBackend()
    }

    /// True only when the user explicitly opts into Ollama:
    /// `MORPH_ALLOW_OLLAMA=1` or an explicit `MORPH_OLLAMA_BASE_URL`.
    /// By default Morph talks only to Muse.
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

    /// Probes Muse first — Morph's default local model runtime.
    /// Ollama is only probed when explicitly enabled via `MORPH_ALLOW_OLLAMA` / `MORPH_OLLAMA_BASE_URL`.
    /// Discovery itself is read-only; background startup is managed separately by `MuseLauncher`.
    public static func discover(
        museBackend: MuseBackend? = nil,
        ollamaBackend: OllamaBackend? = nil,
        allowOllama: Bool? = nil
    ) async -> DiscoveredBackend? {
        let muse = museBackend ?? self.museBackend()
        if let models = try? await muse.listModels(), !models.isEmpty {
            return DiscoveredBackend(backend: muse, models: models)
        }
        let ollamaEnabled = allowOllama ?? ollamaExplicitlyEnabled
        if ollamaEnabled {
            let ollama = ollamaBackend ?? self.ollamaBackend()
            if let models = try? await ollama.listModels(), !models.isEmpty {
                return DiscoveredBackend(backend: ollama, models: models)
            }
        }
        return nil
    }
}
