import XCTest
@testable import morph

@MainActor
final class NOCATests: XCTestCase {
    func testParseSandboxClickUsesSelector() throws {
        let action = try NOCAActionParser.parse(##"{"action":"click","target":"sandbox","selector":"#submit"}"##)
        XCTAssertEqual(action.kind, .click)
        XCTAssertEqual(action.target, .sandboxBrowser)
        XCTAssertEqual(action.toolCall()?.toolName, "browser_click")
        XCTAssertEqual(action.toolCall()?.arguments["target"], .string("#submit"))
    }

    func testParseDesktopClickUsesCoordinates() throws {
        let action = try NOCAActionParser.parse(#"{"action":"click","target":"desktop","x":120,"y":240}"#)
        XCTAssertEqual(action.toolCall()?.toolName, "mouse_click")
        XCTAssertEqual(action.toolCall()?.arguments["x"], .double(120))
    }

    func testParseDefaultsTargetToSandbox() throws {
        let action = try NOCAActionParser.parse(#"{"action":"observe"}"#)
        XCTAssertEqual(action.target, .sandboxBrowser)
        XCTAssertEqual(action.toolCall()?.toolName, "browser_read")
    }

    func testParseRejectsUnknownActionAndBadJSON() {
        XCTAssertThrowsError(try NOCAActionParser.parse(#"{"action":"teleport"}"#)) { error in
            XCTAssertEqual(error as? NOCAParseError, .unknownAction("teleport"))
        }
        XCTAssertThrowsError(try NOCAActionParser.parse("not json")) { error in
            XCTAssertEqual(error as? NOCAParseError, .invalidJSON)
        }
    }

    func testParseRejectsMissingSelectorAndBadCoordinates() {
        XCTAssertThrowsError(try NOCAActionParser.parse(#"{"action":"click","target":"sandbox"}"#)) { error in
            XCTAssertEqual(error as? NOCAParseError, .missingField("selector"))
        }
        XCTAssertThrowsError(try NOCAActionParser.parse(#"{"action":"click","target":"desktop","x":"oops","y":1}"#))
        XCTAssertThrowsError(try NOCAActionParser.parse(#"{"action":"click","target":"mars","x":1,"y":2}"#)) { error in
            XCTAssertEqual(error as? NOCAParseError, .invalidTarget("mars"))
        }
    }

    func testWaitClampedAndDragRequiresDesktop() throws {
        let wait = try NOCAActionParser.parse(#"{"action":"wait","milliseconds":999999}"#)
        XCTAssertEqual(wait.milliseconds, 30_000)
        let drag = try NOCAActionParser.parse(#"{"action":"drag","target":"desktop","x":1,"y":2,"to_x":3,"to_y":4}"#)
        XCTAssertEqual(drag.toolCall()?.toolName, "mouse_drag")
        let sandboxDrag = try NOCAActionParser.parse(#"{"action":"drag","target":"sandbox","x":1,"y":2,"to_x":3,"to_y":4}"#)
        XCTAssertNil(sandboxDrag.toolCall())
    }

    func testLiteModeMapsDirectRequest() throws {
        let action = try NOCALite.action(kind: "type", target: "sandbox", fields: ["selector": "#q", "text": "hello"])
        XCTAssertEqual(action.kind, .type)
        XCTAssertEqual(action.toolCall()?.toolName, "browser_type")
        XCTAssertEqual(action.toolCall()?.arguments["text"], .string("hello"))
    }

    func testEngineLoopGuardHaltsRepeatedAction() {
        var engine = NOCAEngine(planner: StubPlanner(action: NOCAAction(kind: .observe)), repeatLimit: 3)
        XCTAssertNoThrow(try engine.record(NOCAAction(kind: .observe)))
        XCTAssertNoThrow(try engine.record(NOCAAction(kind: .observe)))
        XCTAssertThrowsError(try engine.record(NOCAAction(kind: .observe))) { error in
            XCTAssertTrue((error as? NOCAEngineError)?.errorDescription?.contains("loop guard") ?? false)
        }
        // A different action resets the counter.
        XCTAssertNoThrow(try engine.record(NOCAAction(kind: .wait, milliseconds: 10)))
    }

    func testDesktopExecutorRefusedWhenDisabled() async {
        let result = await NOCAExecutor.execute(
            NOCAAction(kind: .click, target: .desktop, x: 10, y: 10),
            allowUserDesktop: false
        )
        XCTAssertFalse(result.success)
        XCTAssertTrue(result.output.contains("disabled"))
    }

    func testDesktopObserveAlsoRefusedWhenDisabled() async {
        // Observing the real desktop inspects the user's screen, so it
        // is gated exactly like desktop mutations.
        let result = await NOCAExecutor.execute(
            NOCAAction(kind: .observe, target: .desktop),
            allowUserDesktop: false
        )
        XCTAssertFalse(result.success)
        XCTAssertTrue(result.output.contains("disabled"))
    }

    func testDoneAndWaitActions() async {
        let done = await NOCAExecutor.execute(NOCAAction(kind: .done, answer: "All set."), allowUserDesktop: false)
        XCTAssertTrue(done.success)
        XCTAssertEqual(done.output, "All set.")
        let wait = await NOCAExecutor.execute(NOCAAction(kind: .wait, milliseconds: 1), allowUserDesktop: false)
        XCTAssertTrue(wait.success)
    }

    func testRegistryGatesNOCAToolsAndDesktopApproval() async {
        XCTAssertTrue(AgentToolRegistry.ollamaTools().filter { AgentToolRegistry.nocaToolNames.contains($0.function.name) }.isEmpty)
        let withNOCA = AgentToolRegistry.ollamaTools(includeNOCA: true)
        XCTAssertTrue(AgentToolRegistry.nocaToolNames.isSubset(of: Set(withNOCA.map(\.function.name))))
        XCTAssertNotNil(AgentToolRegistry.isIrreversible(
            toolName: "noca_click",
            arguments: ["target": .string("desktop"), "x": .double(1), "y": .double(2)]
        ))
        XCTAssertNil(AgentToolRegistry.isIrreversible(
            toolName: "noca_click",
            arguments: ["target": .string("sandbox"), "selector": .string("#go")]
        ))
    }

    func testPlannerParsesOpenAICompatibleResponse() async throws {
        let payload = """
        {"choices":[{"message":{"role":"assistant","content":"{\\"action\\":\\"click\\",\\"target\\":\\"sandbox\\",\\"selector\\":\\"#go\\"}"}}]}
        """
        let planner = OpenAICompatiblePlanner(
            baseURL: URL(string: "http://localhost:11434/v1")!,
            model: "test-model",
            transport: { request in
                XCTAssertEqual(request.httpMethod, "POST")
                XCTAssertTrue((request.url?.path() ?? "").contains("/v1/chat/completions"))
                return (Data(payload.utf8), HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!)
            }
        )
        let action = try await planner.plan(goal: "go", observation: "", history: [])
        XCTAssertEqual(action.kind, .click)
        XCTAssertEqual(action.selector, "#go")
    }

    func testPlannerRejectsEmptyModelAndHTTPError() async {
        let empty = OpenAICompatiblePlanner(baseURL: URL(string: "http://localhost:11434/v1")!, model: " ")
        await await XCTAssertThrowsAsync { try await empty.plan(goal: "g", observation: "", history: []) }

        let failing = OpenAICompatiblePlanner(
            baseURL: URL(string: "http://localhost:11434/v1")!,
            model: "m",
            transport: { request in
                (Data("boom".utf8), HTTPURLResponse(url: request.url!, statusCode: 500, httpVersion: "HTTP/1.1", headerFields: nil)!)
            }
        )
        await await XCTAssertThrowsAsync { try await failing.plan(goal: "g", observation: "", history: []) }
    }

    func testNOCAClassificationHelpers() {
        XCTAssertTrue(AgentRunner.isVerificationTool(toolName: "noca_observe", arguments: [:]))
        XCTAssertTrue(AgentRunner.isMutatingTool(toolName: "noca_click", arguments: [:]))
        XCTAssertFalse(AgentRunner.isMutatingTool(toolName: "noca_observe", arguments: [:]))
        // Sandbox NOCA actions must not yield the panel for the desktop.
        XCTAssertFalse(AgentRunner.isGUIInteractionTool("noca_click", arguments: ["target": .string("sandbox")]))
        XCTAssertTrue(AgentRunner.isGUIInteractionTool("noca_click", arguments: ["target": .string("desktop")]))
        XCTAssertTrue(AgentRunner.isGUIInteractionTool("noca_drag", arguments: [:]))
    }

    func testNOCAStoreDefaultsSandboxFirstAndPersistsInMemory() {
        let store = NOCAStore(config: NOCAConfig())
        // NOCA on by default, sandbox-first: desktop stays off and
        // approval-gated until the user opts in.
        XCTAssertTrue(store.config.enabled)
        XCTAssertFalse(store.config.allowUserDesktop)
        XCTAssertTrue(store.config.requireApprovalForDesktopActions)
        XCTAssertEqual(store.config.baseURLString, "http://localhost:11434/v1")
        store.update { $0.enabled = true }
        XCTAssertTrue(store.config.enabled)
        XCTAssertNil(store.config.externalBridgeURL)
    }
}

private struct StubPlanner: NOCAPlanner {
    let action: NOCAAction
    func plan(goal: String, observation: String, history: [String]) async throws -> NOCAAction { action }
}

@MainActor
private func XCTAssertThrowsAsync<T>(_ operation: () async throws -> T, file: StaticString = #filePath, line: UInt = #line) async {
    do {
        _ = try await operation()
        XCTFail("Expected an error to be thrown", file: file, line: line)
    } catch {
        // expected
    }
}
