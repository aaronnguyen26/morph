import Foundation
import XCTest
@testable import morph

// MARK: - Thread-safe box for @Sendable test closures

private final class LockedBox<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: Value

    init(_ initial: Value) {
        self.storage = initial
    }

    var value: Value {
        get {
            lock.lock()
            defer { lock.unlock() }
            return storage
        }
        set {
            lock.lock()
            storage = newValue
            lock.unlock()
        }
    }
}

// MARK: - In-process URLProtocol stub for testing live URLSession SSE streaming

private final class MuseStubURLProtocol: URLProtocol, @unchecked Sendable {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var handler: (@Sendable (URLRequest) throws -> (HTTPURLResponse, Data))?

    static func setHandler(_ newHandler: (@Sendable (URLRequest) throws -> (HTTPURLResponse, Data))?) {
        lock.lock()
        handler = newHandler
        lock.unlock()
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        Self.lock.lock()
        let currentHandler = Self.handler
        Self.lock.unlock()

        guard let currentHandler else {
            client?.urlProtocol(self, didFailWithError: URLError(.cannotConnectToHost))
            return
        }

        // URLSession converts httpBody to httpBodyStream inside URLProtocol; reconstruct body bytes.
        var reconstructed = request
        if reconstructed.httpBody == nil, let stream = request.httpBodyStream {
            stream.open()
            var data = Data()
            var buffer = [UInt8](repeating: 0, count: 4096)
            while stream.hasBytesAvailable {
                let read = stream.read(&buffer, maxLength: buffer.count)
                if read > 0 {
                    data.append(buffer, count: read)
                } else {
                    break
                }
            }
            stream.close()
            reconstructed.httpBody = data
        }

        do {
            let (response, data) = try currentHandler(reconstructed)
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}

// MARK: - LocalModelBackendTests

@MainActor
final class LocalModelBackendTests: XCTestCase {
    private func tool(name: String) -> OllamaTool {
        OllamaTool(function: OllamaToolFunction(
            name: name,
            description: "Test tool",
            parameters: .object([
                "type": .string("object"),
                "properties": .object(["x": .object(["type": .string("number")])]),
                "required": .array([.string("x")])
            ])
        ))
    }

    // MARK: - Backend identity, compatibility aliases & connection state

    func testMuseBackendIdentityAndCompatibilityAliases() {
        let backend = MuseBackend(
            baseURL: MuseBackend.defaultBaseURL,
            defaultModel: "test-model",
            transport: { _ in throw URLError(.cannotConnectToHost) }
        )
        XCTAssertEqual(backend.kind, .muse)
        XCTAssertEqual(LocalModelBackendKind.magnitudeClaude, .muse)
        XCTAssertEqual(backend.displayName, "Muse")
        XCTAssertTrue(MagnitudeClaudeBackend.self == MuseBackend.self)
        XCTAssertTrue(MagnitudeBackendError.self == MuseBackendError.self)
    }

    func testBackendConnectionStateEqualityAndHelpers() {
        let unknown: BackendConnectionState = .unknown
        let checking: BackendConnectionState = .checking
        let starting: BackendConnectionState = .starting
        let ready: BackendConnectionState = .ready(
            backendName: "Muse",
            modelDisplayName: "Muse Glimmer 1.5 30B",
            baseURL: MuseBackend.defaultBaseURL.absoluteString
        )
        let offline: BackendConnectionState = .offline(
            backendName: "Muse",
            baseURL: MuseBackend.defaultBaseURL.absoluteString,
            guidance: MuseBackend.offlineGuidance(for: MuseBackend.defaultBaseURL)
        )

        XCTAssertFalse(unknown.isReady)
        XCTAssertFalse(unknown.isStarting)
        XCTAssertFalse(unknown.isOffline)
        XCTAssertFalse(checking.isReady)
        XCTAssertFalse(checking.isStarting)
        XCTAssertFalse(checking.isOffline)
        XCTAssertFalse(starting.isReady)
        XCTAssertTrue(starting.isStarting)
        XCTAssertFalse(starting.isOffline)
        XCTAssertTrue(ready.isReady)
        XCTAssertFalse(ready.isStarting)
        XCTAssertFalse(ready.isOffline)
        XCTAssertFalse(offline.isReady)
        XCTAssertFalse(offline.isStarting)
        XCTAssertTrue(offline.isOffline)
        XCTAssertEqual(
            ready,
            .ready(
                backendName: "Muse",
                modelDisplayName: "Muse Glimmer 1.5 30B",
                baseURL: MuseBackend.defaultBaseURL.absoluteString
            )
        )
        XCTAssertNotEqual(ready, offline)
        XCTAssertNotEqual(starting, offline)
    }

    // MARK: - Config resolution order (read-only) & URL normalization

    func testConfigResolutionOrderEnvSecretsRuntimeSettingsAndDefaults() throws {
        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("muse-config-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let runtimeURL = tmpDir.appendingPathComponent("runtime-settings.json")
        let runtimeJSON = """
        {
          "env": {
            "ANTHROPIC_BASE_URL": "http://127.0.0.1:10101/inference/anthropic/v1",
            "ANTHROPIC_MODEL": "runtime-muse-model",
            "ANTHROPIC_AUTH_TOKEN": "runtime-token"
          }
        }
        """
        try Data(runtimeJSON.utf8).write(to: runtimeURL)
        let missingURL = tmpDir.appendingPathComponent("does-not-exist.json")

        // 1. Env wins over MorphSecrets and runtime-settings.json.
        let fromEnv = MuseBackend.resolveConfig(
            environment: [
                "MUSE_LOCAL_BASE_URL": "http://127.0.0.1:10200/proxy/",
                "ANTHROPIC_BASE_URL": "http://127.0.0.1:10201/proxy",
                "MUSE_LOCAL_MODEL": "env-muse-model",
                "ANTHROPIC_MODEL": "env-anthropic-model",
                "ANTHROPIC_AUTH_TOKEN": "env-token"
            ],
            secretsLookup: { key, _ in
                switch key {
                case "MUSE_LOCAL_BASE_URL": return "http://127.0.0.1:10300/secrets"
                case "MUSE_LOCAL_MODEL": return "secrets-model"
                case "ANTHROPIC_AUTH_TOKEN": return "secrets-token"
                default: return nil
                }
            },
            runtimeSettingsURL: runtimeURL
        )
        XCTAssertEqual(fromEnv.baseURL.absoluteString, "http://127.0.0.1:10200/proxy")
        XCTAssertEqual(fromEnv.model, "env-muse-model")
        XCTAssertEqual(fromEnv.authToken, "env-token")

        // 2. MorphSecrets wins over runtime-settings.json when env is empty.
        let fromSecrets = MuseBackend.resolveConfig(
            environment: [:],
            secretsLookup: { key, _ in
                switch key {
                case "ANTHROPIC_BASE_URL": return "http://127.0.0.1:10300/secrets/v1/messages"
                case "MUSE_LOCAL_MODEL": return "secrets-model"
                case "ANTHROPIC_AUTH_TOKEN": return "secrets-token"
                default: return nil
                }
            },
            runtimeSettingsURL: runtimeURL
        )
        XCTAssertEqual(fromSecrets.baseURL.absoluteString, "http://127.0.0.1:10300/secrets")
        XCTAssertEqual(fromSecrets.model, "secrets-model")
        XCTAssertEqual(fromSecrets.authToken, "secrets-token")

        // 3. Read-only fallback to runtime-settings.json when env and MorphSecrets are empty.
        let fromRuntime = MuseBackend.resolveConfig(
            environment: [:],
            secretsLookup: { _, _ in nil },
            runtimeSettingsURL: runtimeURL
        )
        XCTAssertEqual(fromRuntime.baseURL.absoluteString, "http://127.0.0.1:10101/inference/anthropic")
        XCTAssertEqual(fromRuntime.model, "runtime-muse-model")
        XCTAssertEqual(fromRuntime.authToken, "runtime-token")

        // 4. Hardcoded defaults when all sources are absent.
        let fromDefaults = MuseBackend.resolveConfig(
            environment: [:],
            secretsLookup: { _, _ in nil },
            runtimeSettingsURL: missingURL
        )
        XCTAssertEqual(fromDefaults.baseURL, MuseBackend.defaultBaseURL)
        XCTAssertNil(fromDefaults.model)
        XCTAssertEqual(fromDefaults.authToken, "magnitude-local")
    }

    func testURLNormalizationAndEndpointConstruction() {
        let cases: [(String, String, String)] = [
            (
                "http://127.0.0.1:10100/inference/anthropic/proxies/claude-code",
                "v1/models",
                "http://127.0.0.1:10100/inference/anthropic/proxies/claude-code/v1/models"
            ),
            (
                "http://127.0.0.1:10100/inference/anthropic/proxies/claude-code/",
                "v1/messages",
                "http://127.0.0.1:10100/inference/anthropic/proxies/claude-code/v1/messages"
            ),
            (
                "http://127.0.0.1:10100/inference/anthropic/v1",
                "v1/messages",
                "http://127.0.0.1:10100/inference/anthropic/v1/messages"
            ),
            (
                "http://127.0.0.1:10100/inference/anthropic/v1/messages",
                "v1/models",
                "http://127.0.0.1:10100/inference/anthropic/v1/models"
            )
        ]

        for (rawBase, path, expected) in cases {
            let url = URL(string: rawBase)!
            XCTAssertEqual(MuseBackend.endpointURL(baseURL: url, path: path).absoluteString, expected)
        }
    }

    func testDiscoveryProbeCapsTimeoutAtTwoPointFiveSeconds() async throws {
        let observedTimeout = LockedBox<TimeInterval>(0)
        let backend = MuseBackend(
            baseURL: MuseBackend.defaultBaseURL,
            defaultModel: nil,
            timeoutInterval: 120,
            transport: { request in
                observedTimeout.value = request.timeoutInterval
                let body = #"{"data":[{"type":"model","id":"muse-test"}],"has_more":false}"#
                return (Data(body.utf8), HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!)
            }
        )
        _ = try await backend.listModels()
        XCTAssertEqual(observedTimeout.value, 2.5, accuracy: 0.001)

        let shorterTimeout = LockedBox<TimeInterval>(0)
        let fastBackend = MuseBackend(
            baseURL: MuseBackend.defaultBaseURL,
            defaultModel: nil,
            timeoutInterval: 1.0,
            transport: { request in
                shorterTimeout.value = request.timeoutInterval
                let body = #"{"data":[{"type":"model","id":"muse-test"}],"has_more":false}"#
                return (Data(body.utf8), HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!)
            }
        )
        _ = try await fastBackend.listModels()
        XCTAssertEqual(shorterTimeout.value, 1.0, accuracy: 0.001)
    }

    // MARK: - Model display name formatting

    func testFormatDisplayNameCleansMuseGGUFAndPreservesShortNames() {
        XCTAssertEqual(
            MuseBackend.formatDisplayName("anthropic-local/hf:meta-models/Muse-Glimmer-1.5-30B-GGUF/Muse-Glimmer-1.5-30B-INT4-Q4_K.gguf"),
            "Muse Glimmer 1.5 30B"
        )
        XCTAssertEqual(
            MuseBackend.formatDisplayName("hf:meta-models/Muse-Glimmer-1.5-30B-GGUF/Muse-Glimmer-1.5-30B-Q4_K_M.gguf"),
            "Muse Glimmer 1.5 30B"
        )
        XCTAssertEqual(
            MuseBackend.formatDisplayName("Muse-Glimmer-1.5-30B-FP8-Q8_0.gguf"),
            "Muse Glimmer 1.5 30B"
        )
        XCTAssertEqual(
            MuseBackend.formatDisplayName("Muse_Glimmer_1.5_30B_IQ4_XS.gguf"),
            "Muse Glimmer 1.5 30B"
        )
        XCTAssertEqual(
            MuseBackend.formatDisplayName("gemma4:12b"),
            "gemma4:12b"
        )
        XCTAssertEqual(MuseBackend.formatDisplayName("   "), "")
    }

    // MARK: - Anthropic /v1/messages request building

    func testBuildRequestMapsSystemToolsToolResultsAndMaxTokens8192() throws {
        let request = MuseBackend.buildRequest(
            model: "local-model",
            messages: [
                OllamaChatMessage(role: "system", content: "Be Morph."),
                OllamaChatMessage(role: "user", content: "Click it."),
                OllamaChatMessage(role: "assistant", content: "", toolCalls: [
                    OllamaToolCall(id: "call_abc", function: OllamaToolCallFunction(name: "mouse_click", arguments: ["x": .int(10)]))
                ]),
                OllamaChatMessage(role: "tool", content: "clicked", toolName: "mouse_click")
            ],
            tools: [tool(name: "mouse_click")]
        )
        XCTAssertEqual(request["model"] as? String, "local-model")
        XCTAssertEqual(request["max_tokens"] as? Int, 8192)
        XCTAssertNil(request["stream"])
        XCTAssertEqual(request["system"] as? String, "Be Morph.")
        let messages = request["messages"] as? [[String: Any]]
        XCTAssertEqual(messages?.count, 3)
        let assistant = messages?[1]
        let blocks = assistant?["content"] as? [[String: Any]]
        XCTAssertEqual(blocks?.first?["type"] as? String, "tool_use")
        XCTAssertEqual(blocks?.first?["id"] as? String, "call_abc")
        XCTAssertEqual(blocks?.first?["name"] as? String, "mouse_click")
        let toolResult = messages?[2]
        XCTAssertEqual(toolResult?["role"] as? String, "user")
        let resultBlocks = toolResult?["content"] as? [[String: Any]]
        XCTAssertEqual(resultBlocks?.first?["type"] as? String, "tool_result")
        XCTAssertEqual(resultBlocks?.first?["tool_use_id"] as? String, "call_abc")
        XCTAssertEqual(resultBlocks?.first?["content"] as? String, "clicked")
        let tools = request["tools"] as? [[String: Any]]
        XCTAssertEqual(tools?.first?["name"] as? String, "mouse_click")
        let thinking = request["thinking"] as? [String: Any]
        XCTAssertEqual(thinking?["type"] as? String, "disabled")
        XCTAssertNil(request["output_config"])
    }

    func testBuildRequestSetsThinkingDisabledByDefaultAndLowEffortWhenThinkIsTrue() {
        let disabledRequest = MuseBackend.buildRequest(
            model: "local-model",
            messages: [OllamaChatMessage(role: "user", content: "Hi")],
            tools: nil,
            think: false
        )
        XCTAssertEqual((disabledRequest["thinking"] as? [String: Any])?["type"] as? String, "disabled")
        XCTAssertNil(disabledRequest["output_config"])

        let lowEffortRequest = MuseBackend.buildRequest(
            model: "local-model",
            messages: [OllamaChatMessage(role: "user", content: "Plan this")],
            tools: nil,
            think: true
        )
        XCTAssertEqual((lowEffortRequest["output_config"] as? [String: Any])?["effort"] as? String, "low")
        XCTAssertNil(lowEffortRequest["thinking"])
    }

    func testBuildRequestMergesConsecutiveToolResultsAndGeneratesStableSequentialIDs() {
        let pngBase64 = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII="
        let request = MuseBackend.buildRequest(
            model: "m",
            messages: [
                OllamaChatMessage(role: "assistant", content: "", toolCalls: [
                    OllamaToolCall(function: OllamaToolCallFunction(name: "a", arguments: [:])),
                    OllamaToolCall(function: OllamaToolCallFunction(name: "b", arguments: [:]))
                ]),
                OllamaChatMessage(role: "tool", content: "first", toolName: "a"),
                OllamaChatMessage(role: "tool", content: "second with screenshot", images: [pngBase64], toolName: "b")
            ],
            tools: nil
        )
        let messages = request["messages"] as? [[String: Any]]
        // Must merge both consecutive tool results into ONE user message (total: 1 assistant + 1 user).
        XCTAssertEqual(messages?.count, 2)
        let assistantBlocks = messages?[0]["content"] as? [[String: Any]]
        XCTAssertEqual(assistantBlocks?[0]["id"] as? String, "morph_call_1")
        XCTAssertEqual(assistantBlocks?[1]["id"] as? String, "morph_call_2")

        XCTAssertEqual(messages?[1]["role"] as? String, "user")
        let resultBlocks = messages?[1]["content"] as? [[String: Any]]
        XCTAssertEqual(resultBlocks?.count, 2)
        XCTAssertEqual(resultBlocks?[0]["type"] as? String, "tool_result")
        XCTAssertEqual(resultBlocks?[0]["tool_use_id"] as? String, "morph_call_1")
        XCTAssertEqual(resultBlocks?[0]["content"] as? String, "first")

        XCTAssertEqual(resultBlocks?[1]["type"] as? String, "tool_result")
        XCTAssertEqual(resultBlocks?[1]["tool_use_id"] as? String, "morph_call_2")
        let multimodalContent = resultBlocks?[1]["content"] as? [[String: Any]]
        XCTAssertEqual(multimodalContent?.count, 2)
        XCTAssertEqual(multimodalContent?[0]["type"] as? String, "text")
        XCTAssertEqual(multimodalContent?[0]["text"] as? String, "second with screenshot")
        XCTAssertEqual(multimodalContent?[1]["type"] as? String, "image")
        let imgSource = multimodalContent?[1]["source"] as? [String: Any]
        XCTAssertEqual(imgSource?["type"] as? String, "base64")
        XCTAssertEqual(imgSource?["media_type"] as? String, "image/png")
        XCTAssertEqual(imgSource?["data"] as? String, pngBase64)
    }

    func testBuildRequestEncodesMultimodalUserImagesWithSniffedMediaTypes() {
        let pngBase64 = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII="
        let jpegBase64 = "/9j/4AAQSkZJRgABAQAAAQABAAD/2wBDAAgGBgcGBQgHBwcJCQgKDBQNDAsLDBkSEw8UHRofHh0aHBwgJC4nICIsIxwcKDcpLDAxNDQ0Hyc5PTgyPC4zNDL/wAALCAABAAEBAREA/8QAFAABAAAAAAAAAAAAAAAAAAAACf/EABQQAQAAAAAAAAAAAAAAAAAAAAD/2gAIAQEAAD8AVN//2Q=="
        let unknownBase64 = "AAAAFallbackDefaultJPEG=="

        let request = MuseBackend.buildRequest(
            model: "muse-vision",
            messages: [
                OllamaChatMessage(
                    role: "user",
                    content: "What is on the virtual computer screen?",
                    images: [pngBase64, jpegBase64, unknownBase64]
                )
            ],
            tools: nil,
            stream: true
        )
        XCTAssertEqual(request["stream"] as? Bool, true)
        let messages = request["messages"] as? [[String: Any]]
        XCTAssertEqual(messages?.count, 1)
        XCTAssertEqual(messages?[0]["role"] as? String, "user")
        let blocks = messages?[0]["content"] as? [[String: Any]]
        XCTAssertEqual(blocks?.count, 4)

        let pngSource = blocks?[0]["source"] as? [String: Any]
        XCTAssertEqual(blocks?[0]["type"] as? String, "image")
        XCTAssertEqual(pngSource?["type"] as? String, "base64")
        XCTAssertEqual(pngSource?["media_type"] as? String, "image/png")
        XCTAssertEqual(pngSource?["data"] as? String, pngBase64)

        let jpegSource = blocks?[1]["source"] as? [String: Any]
        XCTAssertEqual(blocks?[1]["type"] as? String, "image")
        XCTAssertEqual(jpegSource?["media_type"] as? String, "image/jpeg")
        XCTAssertEqual(jpegSource?["data"] as? String, jpegBase64)

        let fallbackSource = blocks?[2]["source"] as? [String: Any]
        XCTAssertEqual(blocks?[2]["type"] as? String, "image")
        XCTAssertEqual(fallbackSource?["media_type"] as? String, "image/jpeg")
        XCTAssertEqual(fallbackSource?["data"] as? String, unknownBase64)

        XCTAssertEqual(blocks?[3]["type"] as? String, "text")
        XCTAssertEqual(blocks?[3]["text"] as? String, "What is on the virtual computer screen?")
    }

    // MARK: - Response & SSE streaming decoding

    func testParseResponseExtractsTextAndToolUseAndSkipsThinking() throws {
        let json = """
        {"model":"local-model","stop_reason":"tool_use","content":[
          {"type":"thinking","thinking":"hidden","signature":"magnitude-local-v1"},
          {"type":"text","text":"Checking."},
          {"type":"tool_use","id":"call_xyz","name":"browser_click","input":{"target":"#go"}}
        ]}
        """
        let response = try MuseBackend.parseResponse(data: Data(json.utf8), model: "local-model")
        XCTAssertEqual(response.message.content, "Checking.")
        XCTAssertEqual(response.message.toolCalls?.first?.id, "call_xyz")
        XCTAssertEqual(response.message.toolCalls?.first?.function.name, "browser_click")
        XCTAssertEqual(response.message.toolCalls?.first?.function.arguments["target"], .string("#go"))
        XCTAssertEqual(response.doneReason, "tool_use")
    }

    func testParseSSEResponseAccumulatesTextAndToolInputAndSkipsThinking() throws {
        let sse = """
        event: message_start
        data: {"type":"message_start","message":{"id":"msg_1","type":"message","role":"assistant","content":[],"model":"anthropic-local/muse-glimmer","stop_reason":null}}

        event: content_block_start
        data: {"type":"content_block_start","index":0,"content_block":{"type":"thinking","thinking":""}}

        event: content_block_delta
        data: {"type":"content_block_delta","index":0,"delta":{"type":"thinking_delta","thinking":"secret reasoning"}}

        event: content_block_stop
        data: {"type":"content_block_stop","index":0}

        event: content_block_start
        data: {"type":"content_block_start","index":1,"content_block":{"type":"text","text":""}}

        event: content_block_delta
        data: {"type":"content_block_delta","index":1,"delta":{"type":"text_delta","text":"Opening "}}

        event: content_block_delta
        data: {"type":"content_block_delta","index":1,"delta":{"type":"text_delta","text":"sandbox."}}

        event: content_block_stop
        data: {"type":"content_block_stop","index":1}

        event: content_block_start
        data: {"type":"content_block_start","index":2,"content_block":{"type":"tool_use","id":"toolu_1","name":"noca_step","input":{}}}

        event: content_block_delta
        data: {"type":"content_block_delta","index":2,"delta":{"type":"input_json_delta","partial_json":"{\\"action\\":\\"click\\","}}

        event: content_block_delta
        data: {"type":"content_block_delta","index":2,"delta":{"type":"input_json_delta","partial_json":"\\"selector\\":\\"#submit\\"}"}}

        event: content_block_stop
        data: {"type":"content_block_stop","index":2}

        event: message_delta
        data: {"type":"message_delta","delta":{"stop_reason":"tool_use"}}

        event: message_stop
        data: {"type":"message_stop"}
        """

        let response = try MuseBackend.parseSSEResponse(data: Data(sse.utf8), model: "fallback")
        XCTAssertEqual(response.model, "anthropic-local/muse-glimmer")
        XCTAssertEqual(response.message.content, "Opening sandbox.")
        XCTAssertFalse(response.message.content.contains("secret reasoning"))
        XCTAssertEqual(response.doneReason, "tool_use")
        XCTAssertEqual(response.message.toolCalls?.count, 1)
        XCTAssertEqual(response.message.toolCalls?.first?.id, "toolu_1")
        XCTAssertEqual(response.message.toolCalls?.first?.function.name, "noca_step")
        XCTAssertEqual(response.message.toolCalls?.first?.function.arguments["action"], .string("click"))
        XCTAssertEqual(response.message.toolCalls?.first?.function.arguments["selector"], .string("#submit"))
    }

    func testParseSSEResponsePropagatesStreamErrors() {
        let sse = """
        event: error
        data: {"type":"error","error":{"type":"overloaded_error","message":"Muse busy"}}
        """
        XCTAssertThrowsError(try MuseBackend.parseSSEResponse(data: Data(sse.utf8), model: "m")) { error in
            XCTAssertEqual(error as? MuseBackendError, .httpError(500, "Muse busy"))
        }
    }

    func testLiveURLSessionUsesSSEStreamingAndParsesResponse() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MuseStubURLProtocol.self]
        let session = URLSession(configuration: config)
        defer { MuseStubURLProtocol.setHandler(nil) }

        let ssePayload = """
        event: message_start
        data: {"type":"message_start","message":{"id":"msg_live","model":"muse-stream-model","role":"assistant","content":[]}}

        event: content_block_start
        data: {"type":"content_block_start","index":0,"content_block":{"type":"text","text":""}}

        event: content_block_delta
        data: {"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"Streamed reply"}}

        event: message_delta
        data: {"type":"message_delta","delta":{"stop_reason":"end_turn"}}

        event: message_stop
        data: {"type":"message_stop"}
        """

        MuseStubURLProtocol.setHandler { request in
            XCTAssertEqual(request.value(forHTTPHeaderField: "Accept"), "text/event-stream")
            let bodyJSON = try JSONSerialization.jsonObject(with: request.httpBody ?? Data()) as? [String: Any]
            XCTAssertEqual(bodyJSON?["stream"] as? Bool, true)
            XCTAssertEqual(bodyJSON?["max_tokens"] as? Int, 8192)
            let response = HTTPURLResponse(
                url: request.url!,
                statusCode: 200,
                httpVersion: "HTTP/1.1",
                headerFields: ["Content-Type": "text/event-stream"]
            )!
            return (response, Data(ssePayload.utf8))
        }

        let backend = MuseBackend(
            baseURL: MuseBackend.defaultBaseURL,
            defaultModel: "muse-stream-model",
            session: session
        )
        let response = try await backend.chat(
            model: "muse-stream-model",
            messages: [OllamaChatMessage(role: "user", content: "hello")],
            tools: nil,
            think: false
        )
        XCTAssertEqual(response.model, "muse-stream-model")
        XCTAssertEqual(response.message.content, "Streamed reply")
        XCTAssertEqual(response.doneReason, "end_turn")
    }

    // MARK: - Transport round-trip, auto-discovery & offline errors

    func testBackendChatRoundTripsThroughStubTransportNonStreaming() async throws {
        let payload = """
        {"model":"m","stop_reason":"end_turn","content":[{"type":"text","text":"done"}]}
        """
        let backend = MuseBackend(
            baseURL: MuseBackend.defaultBaseURL,
            defaultModel: "local-model",
            transport: { request in
                XCTAssertTrue((request.url?.path() ?? "").hasSuffix("/v1/messages"))
                XCTAssertEqual(request.value(forHTTPHeaderField: "anthropic-version"), "2023-06-01")
                let bodyJSON = try JSONSerialization.jsonObject(with: request.httpBody ?? Data()) as? [String: Any]
                XCTAssertEqual(bodyJSON?["model"] as? String, "local-model")
                XCTAssertNil(bodyJSON?["stream"])
                return (Data(payload.utf8), HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!)
            }
        )
        let response = try await backend.chat(
            model: "local-model",
            messages: [OllamaChatMessage(role: "user", content: "hi")],
            tools: nil,
            think: false
        )
        XCTAssertEqual(response.message.content, "done")
    }

    func testBackendListModelsParsesMagnitudeShape() async throws {
        let payload = """
        {"data":[{"type":"model","id":"local-muse-id"}],"has_more":false}
        """
        let backend = MuseBackend(
            baseURL: MuseBackend.defaultBaseURL,
            transport: { request in
                (Data(payload.utf8), HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!)
            }
        )
        let models = try await backend.listModels()
        XCTAssertEqual(models, ["local-muse-id"])
    }

    func testBackendUnreachableMapsToFriendlyMuseGuidanceError() async {
        let backend = MuseBackend(
            baseURL: MuseBackend.defaultBaseURL,
            defaultModel: "m",
            timeoutInterval: 2,
            transport: { _ in throw URLError(.cannotConnectToHost) }
        )
        do {
            _ = try await backend.listModels()
            XCTFail("Expected unreachable error")
        } catch {
            let expectedUnreachable = "Morph's local AI engine is unavailable. Click Retry to start it."
            let expectedGuidance = "Morph's local AI engine is not running. Click Retry to start it automatically."
            let desc = (error as? MuseBackendError)?.errorDescription ?? ""
            XCTAssertEqual(desc, expectedUnreachable)
            XCTAssertEqual(MuseBackend.offlineGuidance(for: MuseBackend.defaultBaseURL), expectedGuidance)
            for forbidden in ["Muse", "Magnitude", "muse-fast", "127.0.0.1:10100"] {
                XCTAssertFalse(desc.contains(forbidden), "Unreachable description must not expose '\(forbidden)'")
                XCTAssertFalse(expectedGuidance.contains(forbidden), "Offline guidance must not expose '\(forbidden)'")
            }
        }
    }

    func testChatWithEmptyModelDiscoversServedModelViaModelsEndpoint() async throws {
        let sawModelsProbe = LockedBox(false)
        let sentModelInMessages = LockedBox<String?>(nil)

        let backend = MuseBackend(
            baseURL: MuseBackend.defaultBaseURL,
            defaultModel: nil,
            transport: { request in
                if (request.url?.path() ?? "").hasSuffix("/v1/models") {
                    sawModelsProbe.value = true
                    let body = #"{"data":[{"type":"model","id":"discovered-muse"}],"has_more":false}"#
                    return (Data(body.utf8), HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!)
                }
                let bodyJSON = try JSONSerialization.jsonObject(with: request.httpBody ?? Data()) as? [String: Any]
                sentModelInMessages.value = bodyJSON?["model"] as? String
                let body = #"{"model":"discovered-muse","stop_reason":"end_turn","content":[{"type":"text","text":"ok"}]}"#
                return (Data(body.utf8), HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!)
            }
        )
        XCTAssertNil(backend.defaultModel)
        let response = try await backend.chat(
            model: "",
            messages: [OllamaChatMessage(role: "user", content: "hi")],
            tools: nil,
            think: false
        )
        XCTAssertTrue(sawModelsProbe.value)
        XCTAssertEqual(sentModelInMessages.value, "discovered-muse")
        XCTAssertEqual(response.message.content, "ok")
        XCTAssertEqual(response.model, "discovered-muse")
    }

    func testChatWithEmptyModelPropagatesUnreachableWhenMuseIsOffline() async {
        let backend = MuseBackend(
            baseURL: MuseBackend.defaultBaseURL,
            defaultModel: nil,
            transport: { _ in throw URLError(.cannotConnectToHost) }
        )
        do {
            _ = try await backend.chat(
                model: "",
                messages: [OllamaChatMessage(role: "user", content: "hi")],
                tools: nil,
                think: false
            )
            XCTFail("Expected unreachable error")
        } catch let error as MuseBackendError {
            XCTAssertEqual(error, .unreachable("127.0.0.1:10100"))
        } catch {
            XCTFail("Unexpected error type: \(error)")
        }
    }

    // MARK: - Discovery & zero auto-start guarantees

    func testOllamaIsOffByDefaultUnlessExplicitlyEnabled() throws {
        guard ProcessInfo.processInfo.environment["MORPH_ALLOW_OLLAMA"] == nil,
              ProcessInfo.processInfo.environment["MORPH_OLLAMA_BASE_URL"] == nil else {
            throw XCTSkip("Ollama opt-in env is set in this shell")
        }
        XCTAssertFalse(LocalModelDiscovery.ollamaExplicitlyEnabled)
    }

    func testDiscoveryNeverAutoStartsAnyServerWhenOffline() async {
        let offlineMuse = MuseBackend(
            baseURL: MuseBackend.defaultBaseURL,
            defaultModel: nil,
            transport: { _ in throw URLError(.cannotConnectToHost) }
        )
        let offlineOllama = OllamaBackend(
            client: OllamaClient(
                baseURL: OllamaClient.defaultBaseURL,
                transport: { _ in throw URLError(.cannotConnectToHost) }
            )
        )
        let discovered = await LocalModelDiscovery.discover(
            museBackend: offlineMuse,
            ollamaBackend: offlineOllama,
            allowOllama: true
        )
        XCTAssertNil(discovered)
    }

    func testDiscoveryPrefersMuseAndKeepsOllamaStrictlyOptIn() async {
        let offlineMuse = MuseBackend(
            baseURL: MuseBackend.defaultBaseURL,
            defaultModel: nil,
            transport: { _ in throw URLError(.cannotConnectToHost) }
        )
        let ollamaWasProbed = LockedBox(false)
        let onlineOllama = OllamaBackend(
            client: OllamaClient(
                baseURL: OllamaClient.defaultBaseURL,
                transport: { request in
                    ollamaWasProbed.value = true
                    let body = #"{"models":[{"name":"gemma4:12b"}]}"#
                    return (Data(body.utf8), HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!)
                }
            )
        )

        // When Ollama is NOT opted in, offline Muse returns nil without ever probing Ollama.
        let whenDisallowed = await LocalModelDiscovery.discover(
            museBackend: offlineMuse,
            ollamaBackend: onlineOllama,
            allowOllama: false
        )
        XCTAssertNil(whenDisallowed)
        XCTAssertFalse(ollamaWasProbed.value)

        // When Ollama IS explicitly opted in, offline Muse falls back to Ollama.
        let whenAllowed = await LocalModelDiscovery.discover(
            museBackend: offlineMuse,
            ollamaBackend: onlineOllama,
            allowOllama: true
        )
        XCTAssertEqual(whenAllowed?.backend.kind, .ollama)
        XCTAssertEqual(whenAllowed?.models, ["gemma4:12b"])
        XCTAssertTrue(ollamaWasProbed.value)

        // When Muse IS online, Muse wins even if Ollama is opted in.
        ollamaWasProbed.value = false
        let onlineMuse = MuseBackend(
            baseURL: MuseBackend.defaultBaseURL,
            defaultModel: "muse-local",
            transport: { request in
                let body = #"{"data":[{"type":"model","id":"muse-local"}],"has_more":false}"#
                return (Data(body.utf8), HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!)
            }
        )
        let musePrimary = await LocalModelDiscovery.discover(
            museBackend: onlineMuse,
            ollamaBackend: onlineOllama,
            allowOllama: true
        )
        XCTAssertEqual(musePrimary?.backend.kind, .muse)
        XCTAssertEqual(musePrimary?.models, ["muse-local"])
        XCTAssertFalse(ollamaWasProbed.value)
    }

    // MARK: - Existing compatibility tests

    func testPlannerFactoryPrefersExplicitModelThenLocalClaude() {
        var config = NOCAConfig()
        config.plannerModel = "gemma4:12b"
        XCTAssertTrue(NOCAPlannerFactory.makePlanner(config: config) is OpenAICompatiblePlanner)
        config.plannerModel = ""
        if MuseBackend.environmentModel != nil {
            XCTAssertTrue(NOCAPlannerFactory.makePlanner(config: config) is AnthropicMessagesPlanner)
        }
    }

    func testAgentRunnerUsesInjectedMuseBackend() async {
        let payload = """
        {"model":"local-model","stop_reason":"end_turn","content":[{"type":"text","text":"Hello from Muse."}]}
        """
        let backend = MuseBackend(
            baseURL: MuseBackend.defaultBaseURL,
            defaultModel: "local-model",
            transport: { request in
                let body = (request.url?.path() ?? "").hasSuffix("/v1/models")
                    ? #"{"data":[{"type":"model","id":"local-model"}],"has_more":false}"#
                    : payload
                return (Data(body.utf8), HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!)
            }
        )
        let runner = AgentRunner(backend: backend)
        XCTAssertFalse(runner.isOllamaReachable)
        await runner.refreshModels()
        XCTAssertTrue(runner.isOllamaReachable)
        XCTAssertEqual(runner.availableModels.first, "local-model")
    }

    // MARK: - MuseLauncher single-flight, test-safety & discovery tests

    func testMuseLauncherAutoStartIsDisabledInTestEnvironment() async {
        XCTAssertTrue(MorphEnvironment.isTestingEnvironment)
        XCTAssertFalse(MuseLauncher.defaultAutoStartEnabled)
        XCTAssertFalse(MuseLauncher.shared.autoStartEnabled)

        let spawnCount = LockedBox(0)
        let launcher = MuseLauncher(
            binaryLocator: { URL(fileURLWithPath: "/fake/magnitude") },
            processSpawner: { _, _ in
                spawnCount.value += 1
                return 1001
            },
            processTerminator: { _ in },
            readinessProbe: { nil },
            pollIntervalNanoseconds: 5_000_000,
            timeoutSeconds: 0.05
        )
        XCTAssertFalse(launcher.autoStartEnabled)
        let result = await launcher.ensureRunning()
        XCTAssertNil(result)
        XCTAssertEqual(spawnCount.value, 0, "Default launcher in test environment must never spawn a process")
    }

    func testMuseLauncherReturnsImmediatelyWhenProbeAlreadyReadyWithoutSpawning() async {
        let spawnCount = LockedBox(0)
        let probeCount = LockedBox(0)
        let launcher = MuseLauncher(
            autoStartEnabled: true,
            binaryLocator: { URL(fileURLWithPath: "/fake/magnitude") },
            processSpawner: { _, _ in
                spawnCount.value += 1
                return 1002
            },
            processTerminator: { _ in },
            readinessProbe: {
                probeCount.value += 1
                return ["local-muse-ready"]
            },
            pollIntervalNanoseconds: 5_000_000,
            timeoutSeconds: 1.0
        )

        let models = await launcher.ensureRunning()
        XCTAssertEqual(models, ["local-muse-ready"])
        XCTAssertEqual(spawnCount.value, 0, "Must not spawn when backend is already ready")
        XCTAssertEqual(probeCount.value, 1)
    }

    func testMuseLauncherCoalescesConcurrentCallersSingleFlight() async {
        let spawnCount = LockedBox(0)
        let spawnedArgs = LockedBox<[String]>([])
        let probeCount = LockedBox(0)

        let launcher = MuseLauncher(
            autoStartEnabled: true,
            binaryLocator: { URL(fileURLWithPath: "/fake/magnitude") },
            processSpawner: { _, args in
                spawnCount.value += 1
                spawnedArgs.value = args
                return 1003
            },
            processTerminator: { _ in },
            readinessProbe: {
                let count = probeCount.value + 1
                probeCount.value = count
                // Initial probe (1) and first poll (2) return nil; second poll (3+) returns ready.
                if count >= 3 {
                    return ["coalesced-model"]
                }
                return nil
            },
            pollIntervalNanoseconds: 15_000_000,
            timeoutSeconds: 2.0
        )

        let results = await withTaskGroup(of: [String]?.self) { group in
            for _ in 0..<5 {
                group.addTask {
                    await launcher.ensureRunning()
                }
            }
            var collected: [[String]?] = []
            for await r in group {
                collected.append(r)
            }
            return collected
        }

        XCTAssertEqual(spawnCount.value, 1, "Concurrent callers must coalesce into a single spawn")
        XCTAssertEqual(spawnedArgs.value, ["serve"])
        XCTAssertEqual(results.count, 5)
        for result in results {
            XCTAssertEqual(result, ["coalesced-model"])
        }
    }

    func testMuseLauncherTimeoutReturnsNilWithoutSpawningRealDaemon() async {
        let spawnCount = LockedBox(0)
        let terminatedPIDs = LockedBox<[Int32]>([])
        let launcher = MuseLauncher(
            autoStartEnabled: true,
            binaryLocator: { URL(fileURLWithPath: "/fake/magnitude") },
            processSpawner: { _, _ in
                spawnCount.value += 1
                return 1004
            },
            processTerminator: { pid in
                terminatedPIDs.value.append(pid)
            },
            readinessProbe: { nil },
            pollIntervalNanoseconds: 10_000_000,
            timeoutSeconds: 0.06
        )

        let result = await launcher.ensureRunning()
        XCTAssertNil(result)
        XCTAssertEqual(spawnCount.value, 1)
        XCTAssertEqual(terminatedPIDs.value, [1004], "Timed-out spawn must terminate the leaked child process")
        let owned = await launcher.hasOwnedProcess
        XCTAssertFalse(owned)
    }

    func testMuseLauncherExternalReadyProbeNeverSetsOwnedProcessOrTerminates() async {
        let terminatedPIDs = LockedBox<[Int32]>([])
        let idleShutdownCount = LockedBox(0)
        let launcher = MuseLauncher(
            autoStartEnabled: true,
            binaryLocator: { URL(fileURLWithPath: "/fake/magnitude") },
            processSpawner: { _, _ in 2001 },
            processTerminator: { pid in
                terminatedPIDs.value.append(pid)
            },
            readinessProbe: { ["external-muse"] },
            pollIntervalNanoseconds: 5_000_000,
            timeoutSeconds: 0.5,
            idleTimeoutSeconds: 0.05,
            onIdleShutdown: {
                idleShutdownCount.value += 1
            }
        )

        let models = await launcher.ensureRunning()
        XCTAssertEqual(models, ["external-muse"])
        let owned = await launcher.hasOwnedProcess
        XCTAssertFalse(owned)

        await launcher.touchActivity { false }
        try? await Task.sleep(nanoseconds: 120_000_000)

        XCTAssertTrue(terminatedPIDs.value.isEmpty, "External magnitude process must never be terminated")
        XCTAssertEqual(idleShutdownCount.value, 0)
    }

    func testMuseLauncherTerminatesOwnedProcessAfterIdleTimeoutAndFiresCallback() async {
        let terminatedPIDs = LockedBox<[Int32]>([])
        let idleShutdownCount = LockedBox(0)
        let probeCount = LockedBox(0)

        let launcher = MuseLauncher(
            autoStartEnabled: true,
            binaryLocator: { URL(fileURLWithPath: "/fake/magnitude") },
            processSpawner: { _, _ in 3001 },
            processTerminator: { pid in
                terminatedPIDs.value.append(pid)
            },
            readinessProbe: {
                probeCount.value += 1
                return probeCount.value >= 2 ? ["owned-muse"] : nil
            },
            pollIntervalNanoseconds: 5_000_000,
            timeoutSeconds: 1.0,
            idleTimeoutSeconds: 0.06,
            onIdleShutdown: {
                idleShutdownCount.value += 1
            }
        )

        let models = await launcher.ensureRunning()
        XCTAssertEqual(models, ["owned-muse"])
        let ownedBefore = await launcher.hasOwnedProcess
        XCTAssertTrue(ownedBefore)

        await launcher.touchActivity { false }
        try? await Task.sleep(nanoseconds: 180_000_000)

        XCTAssertEqual(terminatedPIDs.value, [3001])
        XCTAssertEqual(idleShutdownCount.value, 1)
        let ownedAfter = await launcher.hasOwnedProcess
        XCTAssertFalse(ownedAfter)
    }

    func testMuseLauncherTouchActivityResetsIdleTimer() async {
        let terminatedPIDs = LockedBox<[Int32]>([])
        let probeCount = LockedBox(0)

        let launcher = MuseLauncher(
            autoStartEnabled: true,
            binaryLocator: { URL(fileURLWithPath: "/fake/magnitude") },
            processSpawner: { _, _ in 4001 },
            processTerminator: { pid in
                terminatedPIDs.value.append(pid)
            },
            readinessProbe: {
                probeCount.value += 1
                return probeCount.value >= 2 ? ["owned-muse"] : nil
            },
            pollIntervalNanoseconds: 5_000_000,
            timeoutSeconds: 1.0,
            idleTimeoutSeconds: 0.12
        )

        _ = await launcher.ensureRunning()
        await launcher.touchActivity { false }
        try? await Task.sleep(nanoseconds: 70_000_000)
        // Refresh before the 120ms timeout expires.
        await launcher.touchActivity { false }
        try? await Task.sleep(nanoseconds: 70_000_000)

        XCTAssertTrue(terminatedPIDs.value.isEmpty, "touchActivity must reset the idle countdown")

        // Wait past the refreshed 120ms deadline.
        try? await Task.sleep(nanoseconds: 120_000_000)
        XCTAssertEqual(terminatedPIDs.value, [4001])
    }

    func testMuseLauncherBusySuppressesIdleShutdown() async {
        let terminatedPIDs = LockedBox<[Int32]>([])
        let idleShutdownCount = LockedBox(0)
        let probeCount = LockedBox(0)

        let launcher = MuseLauncher(
            autoStartEnabled: true,
            binaryLocator: { URL(fileURLWithPath: "/fake/magnitude") },
            processSpawner: { _, _ in 5001 },
            processTerminator: { pid in
                terminatedPIDs.value.append(pid)
            },
            readinessProbe: {
                probeCount.value += 1
                return probeCount.value >= 2 ? ["owned-muse"] : nil
            },
            pollIntervalNanoseconds: 5_000_000,
            timeoutSeconds: 1.0,
            idleTimeoutSeconds: 0.05,
            onIdleShutdown: {
                idleShutdownCount.value += 1
            }
        )

        _ = await launcher.ensureRunning()
        await launcher.touchActivity { true }
        try? await Task.sleep(nanoseconds: 140_000_000)

        XCTAssertTrue(terminatedPIDs.value.isEmpty, "isBusy == true must suppress idle shutdown")
        XCTAssertEqual(idleShutdownCount.value, 0)
        let owned = await launcher.hasOwnedProcess
        XCTAssertTrue(owned)
    }

    func testMuseLauncherBinaryDiscoveryRespectsEnvOverride() throws {
        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("morph-bin-discovery-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let fakeBin = tmpDir.appendingPathComponent("magnitude")
        try Data("#!/bin/sh\nexit 0\n".utf8).write(to: fakeBin)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fakeBin.path)

        let found = MuseLauncher.findBinary(
            environment: ["MORPH_MAGNITUDE_BIN": fakeBin.path],
            homeDirectory: tmpDir
        )
        XCTAssertEqual(found?.path, fakeBin.path)
    }
}
