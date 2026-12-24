import XCTest
@testable import morph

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

    func testBuildRequestMapsSystemToolsAndToolResults() throws {
        let request = MagnitudeClaudeBackend.buildRequest(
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
        XCTAssertEqual(request["system"] as? String, "Be Morph.")
        let messages = request["messages"] as? [[String: Any]]
        XCTAssertEqual(messages?.count, 3)
        let assistant = messages?[1] as? [String: Any]
        let blocks = assistant?["content"] as? [[String: Any]]
        XCTAssertEqual(blocks?.first?["type"] as? String, "tool_use")
        XCTAssertEqual(blocks?.first?["id"] as? String, "call_abc")
        XCTAssertEqual(blocks?.first?["name"] as? String, "mouse_click")
        let toolResult = messages?[2] as? [String: Any]
        let resultBlocks = toolResult?["content"] as? [[String: Any]]
        XCTAssertEqual(resultBlocks?.first?["type"] as? String, "tool_result")
        XCTAssertEqual(resultBlocks?.first?["tool_use_id"] as? String, "call_abc")
        XCTAssertEqual(resultBlocks?.first?["content"] as? String, "clicked")
        let tools = request["tools"] as? [[String: Any]]
        XCTAssertEqual(tools?.first?["name"] as? String, "mouse_click")
    }

    func testBuildRequestGeneratesStableSequentialToolIDs() {
        let request = MagnitudeClaudeBackend.buildRequest(
            model: "m",
            messages: [
                OllamaChatMessage(role: "assistant", content: "", toolCalls: [
                    OllamaToolCall(function: OllamaToolCallFunction(name: "a", arguments: [:])),
                    OllamaToolCall(function: OllamaToolCallFunction(name: "b", arguments: [:]))
                ]),
                OllamaChatMessage(role: "tool", content: "first", toolName: "a"),
                OllamaChatMessage(role: "tool", content: "second", toolName: "b")
            ],
            tools: nil
        )
        let messages = request["messages"] as? [[String: Any]]
        let blocks = messages?[0]["content"] as? [[String: Any]]
        XCTAssertEqual(blocks?[0]["id"] as? String, "morph_call_1")
        XCTAssertEqual(blocks?[1]["id"] as? String, "morph_call_2")
        let results = messages?.dropFirst().compactMap { ($0["content"] as? [[String: Any]])?.first?["tool_use_id"] as? String }
        XCTAssertEqual(results, ["morph_call_1", "morph_call_2"])
    }

    func testParseResponseExtractsTextAndToolUse() throws {
        let json = """
        {"model":"local-model","stop_reason":"tool_use","content":[
          {"type":"thinking","thinking":"hidden","signature":"magnitude-local-v1"},
          {"type":"text","text":"Checking."},
          {"type":"tool_use","id":"call_xyz","name":"browser_click","input":{"target":"#go"}}
        ]}
        """
        let response = try MagnitudeClaudeBackend.parseResponse(data: Data(json.utf8), model: "local-model")
        XCTAssertEqual(response.message.content, "Checking.")
        XCTAssertEqual(response.message.toolCalls?.first?.id, "call_xyz")
        XCTAssertEqual(response.message.toolCalls?.first?.function.name, "browser_click")
        XCTAssertEqual(response.message.toolCalls?.first?.function.arguments["target"], .string("#go"))
    }

    func testBackendChatRoundTripsThroughStubTransport() async throws {
        let payload = """
        {"model":"m","stop_reason":"end_turn","content":[{"type":"text","text":"done"}]}
        """
        let backend = MagnitudeClaudeBackend(
            baseURL: URL(string: "http://127.0.0.1:10100/inference/anthropic/proxies/claude-code")!,
            defaultModel: "local-model",
            transport: { request in
                XCTAssertTrue((request.url?.path() ?? "").hasSuffix("/v1/messages"))
                XCTAssertEqual(request.value(forHTTPHeaderField: "anthropic-version"), "2023-06-01")
                let body = String(data: request.httpBody ?? Data(), encoding: .utf8) ?? ""
                XCTAssertTrue(body.contains("local-model"))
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
        {"data":[{"type":"model","id":"local-claude-id"}],"has_more":false}
        """
        let backend = MagnitudeClaudeBackend(
            baseURL: URL(string: "http://127.0.0.1:10100/inference/anthropic/proxies/claude-code")!,
            transport: { request in
                (Data(payload.utf8), HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!)
            }
        )
        let models = try await backend.listModels()
        XCTAssertEqual(models, ["local-claude-id"])
    }

    func testBackendUnreachableMapsToFriendlyError() async {
        let backend = MagnitudeClaudeBackend(
            baseURL: URL(string: "http://127.0.0.1:9/nope")!,
            defaultModel: "m",
            timeoutInterval: 2,
            transport: { _ in throw URLError(.cannotConnectToHost) }
        )
        do {
            _ = try await backend.listModels()
            XCTFail("Expected unreachable error")
        } catch {
            XCTAssertTrue((error as? MagnitudeBackendError)?.errorDescription?.contains("not reachable") ?? false)
        }
    }

    func testPlannerFactoryPrefersExplicitModelThenLocalClaude() {
        var config = NOCAConfig()
        config.plannerModel = "gemma4:12b"
        XCTAssertTrue(NOCAPlannerFactory.makePlanner(config: config) is OpenAICompatiblePlanner)
        config.plannerModel = ""
        if MagnitudeClaudeBackend.environmentModel != nil {
            XCTAssertTrue(NOCAPlannerFactory.makePlanner(config: config) is AnthropicMessagesPlanner)
        }
    }

    func testOllamaIsOffByDefaultUnlessExplicitlyEnabled() throws {
        guard ProcessInfo.processInfo.environment["MORPH_ALLOW_OLLAMA"] == nil,
              ProcessInfo.processInfo.environment["MORPH_OLLAMA_BASE_URL"] == nil else {
            throw XCTSkip("Ollama opt-in env is set in this shell")
        }
        XCTAssertFalse(LocalModelDiscovery.ollamaExplicitlyEnabled)
    }

    func testChatWithEmptyModelDiscoversServedModel() async throws {
        let backend = MagnitudeClaudeBackend(
            baseURL: URL(string: "http://127.0.0.1:10100/inference/anthropic/proxies/claude-code")!,
            defaultModel: nil,
            transport: { request in
                if (request.url?.path() ?? "").hasSuffix("/v1/models") {
                    let body = #"{"data":[{"type":"model","id":"discovered-claude"}],"has_more":false}"#
                    return (Data(body.utf8), HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!)
                }
                let body = #"{"model":"discovered-claude","stop_reason":"end_turn","content":[{"type":"text","text":"ok"}]}"#
                return (Data(body.utf8), HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!)
            }
        )
        let response = try await backend.chat(
            model: "",
            messages: [OllamaChatMessage(role: "user", content: "hi")],
            tools: nil,
            think: false
        )
        XCTAssertEqual(response.message.content, "ok")
        XCTAssertEqual(response.model, "discovered-claude")
    }

    func testAgentRunnerUsesInjectedMagnitudeBackend() async {
        let payload = """
        {"model":"local-model","stop_reason":"end_turn","content":[{"type":"text","text":"Hello from local Claude."}]}
        """
        let backend = MagnitudeClaudeBackend(
            baseURL: URL(string: "http://127.0.0.1:10100/inference/anthropic/proxies/claude-code")!,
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
}
