import Foundation

// MARK: - JSONValue

/// A Sendable, Codable representation of arbitrary JSON values for Ollama tool schemas and arguments.
public enum JSONValue: Codable, Sendable, Equatable {
    case string(String)
    case int(Int)
    case double(Double)
    case bool(Bool)
    case array([JSONValue])
    case object([String: JSONValue])
    case null

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
        } else if let boolVal = try? container.decode(Bool.self) {
            self = .bool(boolVal)
        } else if let intVal = try? container.decode(Int.self) {
            self = .int(intVal)
        } else if let doubleVal = try? container.decode(Double.self) {
            self = .double(doubleVal)
        } else if let stringVal = try? container.decode(String.self) {
            self = .string(stringVal)
        } else if let arrayVal = try? container.decode([JSONValue].self) {
            self = .array(arrayVal)
        } else if let objectVal = try? container.decode([String: JSONValue].self) {
            self = .object(objectVal)
        } else {
            throw DecodingError.dataCorruptedError(
                in: container,
                debugDescription: "Unsupported JSON value"
            )
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .string(let value):
            try container.encode(value)
        case .int(let value):
            try container.encode(value)
        case .double(let value):
            try container.encode(value)
        case .bool(let value):
            try container.encode(value)
        case .array(let value):
            try container.encode(value)
        case .object(let value):
            try container.encode(value)
        case .null:
            try container.encodeNil()
        }
    }

    public var stringValue: String? {
        if case .string(let value) = self { return value }
        return nil
    }

    public var intValue: Int? {
        switch self {
        case .int(let value): return value
        case .double(let value) where value.isFinite && value >= Double(Int.min) && value < Double(Int.max):
            return Int(value)
        default: return nil
        }
    }

    public var doubleValue: Double? {
        switch self {
        case .double(let value): return value
        case .int(let value): return Double(value)
        default: return nil
        }
    }

    public var boolValue: Bool? {
        if case .bool(let value) = self { return value }
        return nil
    }

    public var arrayValue: [JSONValue]? {
        if case .array(let value) = self { return value }
        return nil
    }

    public var objectValue: [String: JSONValue]? {
        if case .object(let value) = self { return value }
        return nil
    }

    /// Converts to Foundation untyped value for interoperability with dictionary-based APIs.
    public var anyValue: Any {
        switch self {
        case .string(let value): return value
        case .int(let value): return value
        case .double(let value): return value
        case .bool(let value): return value
        case .array(let value): return value.map { $0.anyValue }
        case .object(let value): return value.mapValues { $0.anyValue }
        case .null: return NSNull()
        }
    }

    /// Converts a Foundation untyped value into a `JSONValue`.
    public static func fromAny(_ value: Any) -> JSONValue {
        switch value {
        case is NSNull:
            return .null
        case let str as String:
            return .string(str)
        case let num as NSNumber:
            if CFGetTypeID(num) == CFBooleanGetTypeID() {
                return .bool(num.boolValue)
            }
            if !CFNumberIsFloatType(num) {
                if num.doubleValue >= 0 && num.uint64Value > UInt64(Int.max) {
                    return .double(num.doubleValue)
                }
                return .int(num.intValue)
            }
            let doubleVal = num.doubleValue
            if floor(doubleVal) == doubleVal,
               doubleVal >= Double(Int.min),
               doubleVal < Double(Int.max) {
                return .int(Int(doubleVal))
            }
            return .double(doubleVal)
        case let arr as [Any]:
            return .array(arr.map { fromAny($0) })
        case let dict as [String: Any]:
            return .object(dict.mapValues { fromAny($0) })
        default:
            return .string(String(describing: value))
        }
    }

    /// Compact human-readable representation for logs and UI step summaries.
    public var compactDescription: String {
        switch self {
        case .string(let s): return "\"\(s)\""
        case .int(let i): return String(i)
        case .double(let d): return String(d)
        case .bool(let b): return b ? "true" : "false"
        case .null: return "null"
        case .array(let arr):
            return "[\(arr.map { $0.compactDescription }.joined(separator: ", "))]"
        case .object(let dict):
            let pairs = dict.keys.sorted().map { "\($0): \(dict[$0]?.compactDescription ?? "null")" }
            return "{\(pairs.joined(separator: ", "))}"
        }
    }
}

// MARK: - Ollama API Models

public struct OllamaTagsResponse: Codable, Sendable, Equatable {
    public let models: [OllamaModelTag]

    public init(models: [OllamaModelTag]) {
        self.models = models
    }
}

public struct OllamaModelTag: Codable, Sendable, Equatable {
    public let name: String
    public let model: String?
    public let modifiedAt: String?
    public let size: Int64?
    public let digest: String?

    enum CodingKeys: String, CodingKey {
        case name, model, size, digest
        case modifiedAt = "modified_at"
    }

    public init(
        name: String,
        model: String? = nil,
        modifiedAt: String? = nil,
        size: Int64? = nil,
        digest: String? = nil
    ) {
        self.name = name
        self.model = model
        self.modifiedAt = modifiedAt
        self.size = size
        self.digest = digest
    }
}

public typealias OllamaToolDefinition = OllamaTool

public struct OllamaTool: Codable, Sendable, Equatable {
    public let type: String
    public let function: OllamaToolFunction

    public init(type: String = "function", function: OllamaToolFunction) {
        self.type = type
        self.function = function
    }
}

public struct OllamaToolFunction: Codable, Sendable, Equatable {
    public let name: String
    public let description: String
    public let parameters: JSONValue

    public init(name: String, description: String, parameters: JSONValue) {
        self.name = name
        self.description = description
        self.parameters = parameters
    }
}

public struct OllamaToolCall: Codable, Sendable, Equatable {
    /// Provider call id (Anthropic `tool_use` ids). Ollama omits it; the
    /// Anthropic/Magnitude backend preserves it so follow-up `tool_result`
    /// blocks pair up correctly.
    public let id: String?
    public let function: OllamaToolCallFunction

    public init(id: String? = nil, function: OllamaToolCallFunction) {
        self.id = id
        self.function = function
    }
}

public struct OllamaToolCallFunction: Codable, Sendable, Equatable {
    public let name: String
    public let arguments: [String: JSONValue]

    enum CodingKeys: String, CodingKey {
        case name, arguments
    }

    public init(name: String, arguments: [String: JSONValue]) {
        self.name = name
        self.arguments = arguments
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.name = try container.decode(String.self, forKey: .name)

        if !container.contains(.arguments) || (try? container.decodeNil(forKey: .arguments)) == true {
            self.arguments = [:]
            return
        }

        // Support both JSON object and JSON-encoded string arguments.
        if let objectArgs = try? container.decode([String: JSONValue].self, forKey: .arguments) {
            self.arguments = objectArgs
            return
        }

        if let stringArgs = try? container.decode(String.self, forKey: .arguments) {
            let trimmed = stringArgs.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty {
                self.arguments = [:]
                return
            }
            guard let data = trimmed.data(using: .utf8) else {
                throw DecodingError.dataCorruptedError(
                    forKey: .arguments,
                    in: container,
                    debugDescription: "Tool arguments string could not be encoded as UTF-8"
                )
            }
            do {
                self.arguments = try JSONDecoder().decode([String: JSONValue].self, from: data)
                return
            } catch {
                throw DecodingError.dataCorruptedError(
                    forKey: .arguments,
                    in: container,
                    debugDescription: "Tool arguments string is not a valid JSON object: \(error.localizedDescription)"
                )
            }
        }

        throw DecodingError.dataCorruptedError(
            forKey: .arguments,
            in: container,
            debugDescription: "Tool arguments must be a JSON object or JSON string"
        )
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(name, forKey: .name)
        try container.encode(arguments, forKey: .arguments)
    }
}

public struct OllamaChatMessage: Codable, Sendable, Equatable {
    public let role: String
    public let content: String
    public var images: [String]?
    public let toolCalls: [OllamaToolCall]?
    public let toolName: String?

    enum CodingKeys: String, CodingKey {
        case role, content, images
        case toolCalls = "tool_calls"
        case toolName = "tool_name"
    }

    public init(
        role: String,
        content: String,
        images: [String]? = nil,
        toolCalls: [OllamaToolCall]? = nil,
        toolName: String? = nil
    ) {
        self.role = role
        self.content = content
        self.images = images
        self.toolCalls = toolCalls
        self.toolName = toolName
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.role = try container.decode(String.self, forKey: .role)
        self.content = (try? container.decodeIfPresent(String.self, forKey: .content)) ?? ""
        self.images = try container.decodeIfPresent([String].self, forKey: .images)
        self.toolCalls = try container.decodeIfPresent([OllamaToolCall].self, forKey: .toolCalls)
        self.toolName = try container.decodeIfPresent(String.self, forKey: .toolName)
    }
}

public struct OllamaChatRequest: Codable, Sendable, Equatable {
    public let model: String
    public let messages: [OllamaChatMessage]
    public let tools: [OllamaTool]?
    public let stream: Bool
    public let think: Bool?
    public let keepAlive: String?
    public let options: [String: JSONValue]?

    enum CodingKeys: String, CodingKey {
        case model, messages, tools, stream, think, options
        case keepAlive = "keep_alive"
    }

    public init(
        model: String,
        messages: [OllamaChatMessage],
        tools: [OllamaTool]? = nil,
        stream: Bool = false,
        think: Bool? = nil,
        keepAlive: String? = nil,
        options: [String: JSONValue]? = nil
    ) {
        self.model = model
        self.messages = messages
        self.tools = tools
        self.stream = stream
        self.think = think
        self.keepAlive = keepAlive
        self.options = options
    }
}

public struct OllamaChatResponse: Codable, Sendable, Equatable {
    public let model: String?
    public let createdAt: String?
    public let message: OllamaChatMessage
    public let done: Bool?
    public let doneReason: String?
    public let totalDuration: Int64?
    public let evalCount: Int?

    enum CodingKeys: String, CodingKey {
        case model, message, done
        case createdAt = "created_at"
        case doneReason = "done_reason"
        case totalDuration = "total_duration"
        case evalCount = "eval_count"
    }

    public init(
        model: String? = nil,
        createdAt: String? = nil,
        message: OllamaChatMessage,
        done: Bool? = true,
        doneReason: String? = nil,
        totalDuration: Int64? = nil,
        evalCount: Int? = nil
    ) {
        self.model = model
        self.createdAt = createdAt
        self.message = message
        self.done = done
        self.doneReason = doneReason
        self.totalDuration = totalDuration
        self.evalCount = evalCount
    }
}

// MARK: - OllamaClientError

public enum OllamaClientError: Error, LocalizedError, Sendable, Equatable {
    case invalidBaseURL(String)
    case ollamaNotRunning(String)
    case timeout
    case httpError(statusCode: Int, message: String)
    case invalidResponse
    case decodingError(String)
    case cancelled

    public var errorDescription: String? {
        switch self {
        case .invalidBaseURL(let urlString):
            return "Invalid Ollama base URL: \(urlString)"
        case .ollamaNotRunning(let baseURL):
            return "Ollama is not reachable at \(baseURL). Start Ollama locally (e.g. `ollama serve`)."
        case .timeout:
            return "Timed out waiting for local Ollama response."
        case .httpError(let statusCode, let message):
            if message.isEmpty {
                return "Ollama returned HTTP \(statusCode)."
            }
            return "Ollama returned HTTP \(statusCode): \(message)"
        case .invalidResponse:
            return "Received an invalid response from Ollama."
        case .decodingError(let details):
            return "Failed to decode Ollama response: \(details)"
        case .cancelled:
            return "Ollama request was cancelled."
        }
    }
}

// MARK: - OllamaClient

/// Zero-cloud-key async client for local Ollama (`GET /api/tags`, `POST /api/chat`).
public final class OllamaClient: Sendable {
    public typealias HTTPTransport = @Sendable (URLRequest) async throws -> (Data, URLResponse)

    public static let defaultBaseURL = URL(string: "http://127.0.0.1:11434")!
    public static let defaultKeepAlive = "15m"
    public static let defaultNumCtx = 16384
    public static let defaultNumPredict = 1024

    public static let defaultSession: URLSession = {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 120
        config.timeoutIntervalForResource = 300
        config.waitsForConnectivity = false
        config.httpMaximumConnectionsPerHost = 4
        return URLSession(configuration: config)
    }()

    public let baseURL: URL
    public let timeoutInterval: TimeInterval
    private let transport: HTTPTransport
    private let session: URLSession?

    public init(
        baseURL: URL = OllamaClient.defaultBaseURL,
        timeoutInterval: TimeInterval = 120,
        session: URLSession = OllamaClient.defaultSession
    ) {
        self.baseURL = baseURL
        self.timeoutInterval = timeoutInterval
        self.session = session
        self.transport = { request in
            try await session.data(for: request)
        }
    }

    public init(
        baseURLString: String,
        timeoutInterval: TimeInterval = 120,
        session: URLSession = OllamaClient.defaultSession
    ) throws {
        guard let url = URL(string: baseURLString),
              let scheme = url.scheme,
              !scheme.isEmpty,
              url.host != nil else {
            throw OllamaClientError.invalidBaseURL(baseURLString)
        }
        self.baseURL = url
        self.timeoutInterval = timeoutInterval
        self.session = session
        self.transport = { request in
            try await session.data(for: request)
        }
    }

    public init(
        baseURL: URL = OllamaClient.defaultBaseURL,
        timeoutInterval: TimeInterval = 120,
        transport: @escaping HTTPTransport
    ) {
        self.baseURL = baseURL
        self.timeoutInterval = timeoutInterval
        self.session = nil
        self.transport = transport
    }

    /// Discovers installed local models via `GET /api/tags`.
    public func listModels() async throws -> [OllamaModelTag] {
        let url = endpointURL(path: "/api/tags")
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = min(timeoutInterval, 10)
        request.setValue("application/json", forHTTPHeaderField: "Accept")

        let data = try await perform(request)
        do {
            let decoded = try JSONDecoder().decode(OllamaTagsResponse.self, from: data)
            return decoded.models
        } catch {
            throw OllamaClientError.decodingError(error.localizedDescription)
        }
    }

    /// Quick health check against `GET /api/tags`.
    public func isReachable() async -> Bool {
        let url = endpointURL(path: "/api/tags")
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = min(timeoutInterval, 3)
        do {
            _ = try await perform(request)
            return true
        } catch {
            return false
        }
    }

    /// Sends a chat completion request via `POST /api/chat`.
    /// Uses NDJSON streaming on live `URLSession` connections so token progress resets request idle timeouts,
    /// while preserving non-streaming single-response behavior for injected `HTTPTransport` closures.
    public func chat(
        model: String,
        messages: [OllamaChatMessage],
        tools: [OllamaTool]? = nil,
        options: [String: JSONValue]? = nil,
        think: Bool? = false,
        keepAlive: String? = OllamaClient.defaultKeepAlive
    ) async throws -> OllamaChatResponse {
        let url = endpointURL(path: "/api/chat")
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = timeoutInterval
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")

        var mergedOptions: [String: JSONValue] = [
            "num_ctx": .int(Self.defaultNumCtx),
            "num_predict": .int(Self.defaultNumPredict)
        ]
        if let options {
            for (key, value) in options {
                mergedOptions[key] = value
            }
        }

        let useStreaming = (session != nil)
        let payload = OllamaChatRequest(
            model: model,
            messages: messages,
            tools: tools,
            stream: useStreaming,
            think: think,
            keepAlive: keepAlive,
            options: mergedOptions
        )
        request.httpBody = try JSONEncoder().encode(payload)

        if let session {
            return try await performStreamingChat(request, session: session)
        }

        let data = try await perform(request)
        do {
            return try JSONDecoder().decode(OllamaChatResponse.self, from: data)
        } catch {
            throw OllamaClientError.decodingError(error.localizedDescription)
        }
    }

    // MARK: - Private Helpers

    private func endpointURL(path: String) -> URL {
        let trimmedPath = path.hasPrefix("/") ? String(path.dropFirst()) : path
        return baseURL.appendingPathComponent(trimmedPath)
    }

    private func performStreamingChat(_ request: URLRequest, session: URLSession) async throws -> OllamaChatResponse {
        let bytes: URLSession.AsyncBytes
        let response: URLResponse
        do {
            (bytes, response) = try await session.bytes(for: request)
        } catch {
            throw mapTransportError(error)
        }

        guard let httpResponse = response as? HTTPURLResponse else {
            throw OllamaClientError.invalidResponse
        }

        guard (200...299).contains(httpResponse.statusCode) else {
            var errorData = Data()
            do {
                for try await byte in bytes {
                    errorData.append(byte)
                    if errorData.count >= 4096 { break }
                }
            } catch {
                // Fall back to empty/partial error body on stream read failure.
            }
            let bodyMessage = extractErrorMessage(from: errorData)
            throw OllamaClientError.httpError(statusCode: httpResponse.statusCode, message: bodyMessage)
        }

        let decoder = JSONDecoder()
        var contentBuffer = ""
        var accumulatedToolCalls: [OllamaToolCall] = []
        var lastRole = "assistant"
        var lastModel: String?
        var lastCreatedAt: String?
        var lastDoneReason: String?
        var lastTotalDuration: Int64?
        var lastEvalCount: Int?
        var sawChunk = false

        do {
            for try await line in bytes.lines {
                let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty, let lineData = trimmed.data(using: .utf8) else {
                    continue
                }
                let chunk: OllamaChatResponse
                do {
                    chunk = try decoder.decode(OllamaChatResponse.self, from: lineData)
                } catch {
                    throw OllamaClientError.decodingError(error.localizedDescription)
                }
                sawChunk = true
                if !chunk.message.role.isEmpty {
                    lastRole = chunk.message.role
                }
                if !chunk.message.content.isEmpty {
                    contentBuffer += chunk.message.content
                }
                if let calls = chunk.message.toolCalls, !calls.isEmpty {
                    accumulatedToolCalls.append(contentsOf: calls)
                }
                if let m = chunk.model { lastModel = m }
                if let c = chunk.createdAt { lastCreatedAt = c }
                if let r = chunk.doneReason { lastDoneReason = r }
                if let d = chunk.totalDuration { lastTotalDuration = d }
                if let e = chunk.evalCount { lastEvalCount = e }
                if chunk.done == true {
                    break
                }
            }
        } catch let clientError as OllamaClientError {
            throw clientError
        } catch {
            throw mapTransportError(error)
        }

        guard sawChunk else {
            throw OllamaClientError.invalidResponse
        }

        return OllamaChatResponse(
            model: lastModel,
            createdAt: lastCreatedAt,
            message: OllamaChatMessage(
                role: lastRole,
                content: contentBuffer,
                toolCalls: accumulatedToolCalls.isEmpty ? nil : accumulatedToolCalls
            ),
            done: true,
            doneReason: lastDoneReason,
            totalDuration: lastTotalDuration,
            evalCount: lastEvalCount
        )
    }

    private func perform(_ request: URLRequest) async throws -> Data {
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await transport(request)
        } catch {
            throw mapTransportError(error)
        }

        guard let httpResponse = response as? HTTPURLResponse else {
            throw OllamaClientError.invalidResponse
        }

        guard (200...299).contains(httpResponse.statusCode) else {
            let bodyMessage = extractErrorMessage(from: data)
            throw OllamaClientError.httpError(statusCode: httpResponse.statusCode, message: bodyMessage)
        }

        return data
    }

    private func mapTransportError(_ error: Error) -> OllamaClientError {
        if let urlError = error as? URLError {
            switch urlError.code {
            case .cancelled:
                return .cancelled
            case .timedOut:
                return .timeout
            case .cannotConnectToHost, .cannotFindHost, .networkConnectionLost, .notConnectedToInternet:
                return .ollamaNotRunning(baseURL.absoluteString)
            default:
                return .ollamaNotRunning("\(baseURL.absoluteString) (\(urlError.localizedDescription))")
            }
        }
        if error is CancellationError {
            return .cancelled
        }
        return .ollamaNotRunning(baseURL.absoluteString)
    }

    private func extractErrorMessage(from data: Data) -> String {
        if let json = try? JSONDecoder().decode([String: JSONValue].self, from: data),
           let errorText = json["error"]?.stringValue {
            return errorText.count > 400 ? String(errorText.prefix(397)) + "..." : errorText
        }
        let raw = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return raw.count > 400 ? String(raw.prefix(397)) + "..." : raw
    }
}
