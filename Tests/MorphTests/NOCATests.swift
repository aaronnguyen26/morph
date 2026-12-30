import XCTest
@testable import morph

@MainActor
final class NOCATests: XCTestCase {
    func testParseSandboxClickUsesSelectorAndLegacyAlias() throws {
        let action = try NOCAActionParser.parse(##"{"action":"click","target":"sandbox","selector":"#submit","observation_id":"obs-4"}"##)
        XCTAssertEqual(action.kind, .click)
        XCTAssertEqual(action.target, .virtualBrowser)
        XCTAssertEqual(action.target, .sandboxBrowser)
        XCTAssertEqual(action.observationID, "obs-4")
        XCTAssertEqual(action.toolCall()?.toolName, "browser_click")
        XCTAssertEqual(action.toolCall()?.arguments["target"], .string("#submit"))
        XCTAssertEqual(action.toolCall()?.arguments["observation_id"], .string("obs-4"))
    }

    func testParseDesktopClickUsesCoordinates() throws {
        let action = try NOCAActionParser.parse(#"{"action":"click","target":"desktop","x":120,"y":240}"#)
        XCTAssertEqual(action.toolCall()?.toolName, "mouse_click")
        XCTAssertEqual(action.toolCall()?.arguments["x"], .double(120))
    }

    func testParseDefaultsTargetToVirtualBrowser() throws {
        let action = try NOCAActionParser.parse(#"{"action":"observe"}"#)
        XCTAssertEqual(action.target, .virtualBrowser)
        XCTAssertEqual(action.toolCall()?.toolName, "browser_read")
    }

    func testParseStripsMarkdownJSONFences() throws {
        let fenced = """
        ```json
        {"action":"open","target":"virtual_browser","url":"https://example.com"}
        ```
        """
        let action = try NOCAActionParser.parse(fenced)
        XCTAssertEqual(action.kind, .open)
        XCTAssertEqual(action.target, .virtualBrowser)
        XCTAssertEqual(action.url, "https://example.com")

        let plainFenced = """
        ```
        {"action":"terminal","command":"ls -la","timeout":15}
        ```
        """
        let term = try NOCAActionParser.parse(plainFenced)
        XCTAssertEqual(term.kind, .terminal)
        XCTAssertEqual(term.target, .virtualTerminal)
        XCTAssertEqual(term.command, "ls -la")
        XCTAssertEqual(term.timeoutSeconds, 15)
    }

    func testParseExpandedVirtualComputerActions() throws {
        let typed = try NOCAActionParser.parse(#"{"action":"type","target":"virtual_browser","selector":"[0]","text":"nvidia noca","submit":true,"observation_id":"obs-2"}"#)
        XCTAssertEqual(typed.kind, .type)
        XCTAssertEqual(typed.submit, true)
        XCTAssertEqual(typed.observationID, "obs-2")
        XCTAssertEqual(typed.toolCall()?.arguments["submit"], .bool(true))

        let back = try NOCAActionParser.parse(#"{"action":"back"}"#)
        XCTAssertEqual(back.kind, .back)
        XCTAssertEqual(back.toolCall()?.toolName, "browser_back")

        let forward = try NOCAActionParser.parse(#"{"action":"forward"}"#)
        XCTAssertEqual(forward.kind, .forward)

        let snap = try NOCAActionParser.parse(#"{"action":"snapshot","path":"shot.png"}"#)
        XCTAssertEqual(snap.kind, .snapshot)
        XCTAssertEqual(snap.path, "shot.png")

        let read = try NOCAActionParser.parse(#"{"action":"file_read","path":"notes.txt"}"#)
        XCTAssertEqual(read.kind, .fileRead)
        XCTAssertEqual(read.target, .virtualFiles)
        XCTAssertEqual(read.path, "notes.txt")

        let write = try NOCAActionParser.parse(#"{"action":"file_write","path":"out.txt","content":"hello"}"#)
        XCTAssertEqual(write.kind, .fileWrite)
        XCTAssertEqual(write.target, .virtualFiles)
        XCTAssertEqual(write.content, "hello")

        let list = try NOCAActionParser.parse(#"{"action":"file_list"}"#)
        XCTAssertEqual(list.kind, .fileList)
        XCTAssertEqual(list.target, .virtualFiles)

        let clipRead = try NOCAActionParser.parse(#"{"action":"clipboard_read"}"#)
        XCTAssertEqual(clipRead.kind, .clipboardRead)
        XCTAssertEqual(clipRead.target, .virtualClipboard)

        let clipWrite = try NOCAActionParser.parse(#"{"action":"clipboard_write","text":"copied"}"#)
        XCTAssertEqual(clipWrite.kind, .clipboardWrite)
        XCTAssertEqual(clipWrite.target, .virtualClipboard)
        XCTAssertEqual(clipWrite.text, "copied")
    }

    func testParseValidatesSandboxTypeRequiresSelector() {
        XCTAssertThrowsError(try NOCAActionParser.parse(#"{"action":"type","target":"sandbox","text":"hello"}"#)) { error in
            XCTAssertEqual(error as? NOCAParseError, .missingField("selector"))
        }
        XCTAssertThrowsError(try NOCAActionParser.parse(#"{"action":"type","target":"virtual_browser","text":"hello"}"#)) { error in
            XCTAssertEqual(error as? NOCAParseError, .missingField("selector"))
        }
        // Desktop typing does not require a CSS selector.
        XCTAssertNoThrow(try NOCAActionParser.parse(#"{"action":"type","target":"desktop","text":"hello"}"#))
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
        let action = try NOCALite.action(kind: "type", target: "sandbox", fields: ["selector": "#q", "text": "hello", "submit": "true"])
        XCTAssertEqual(action.kind, .type)
        XCTAssertEqual(action.submit, true)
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

    func testEvidenceLedgerAndAssessorRequirePostMutationEvidenceBeforeDone() {
        var ledger = NOCAEvidenceLedger()

        // Empty answer is always rejected.
        let emptyAssessment = NOCAAssessor.assessCompletion(proposedAnswer: "   ", ledger: ledger)
        XCTAssertFalse(emptyAssessment.approved)
        XCTAssertFalse(emptyAssessment.verified)

        // Pure conversational answer without mutations is allowed (unverified).
        let noMutation = NOCAAssessor.assessCompletion(proposedAnswer: "Hi!", ledger: ledger)
        XCTAssertTrue(noMutation.approved)
        XCTAssertFalse(noMutation.verified)

        // Perform a mutation -> must block completion until post-mutation observation.
        ledger.recordMutation(toolName: "noca_click", target: .virtualBrowser, summary: "Clicked #submit")
        XCTAssertTrue(ledger.hasPendingUnverifiedMutation)
        XCTAssertEqual(ledger.mutationCount, 1)

        let blocked = NOCAAssessor.assessCompletion(proposedAnswer: "Submitted the form.", ledger: ledger)
        XCTAssertFalse(blocked.approved)
        XCTAssertFalse(blocked.verified)
        XCTAssertTrue(blocked.reason.lowercased().contains("unverified"))

        // Observe post-mutation state -> extracts obs-N and unblocks verified completion.
        ledger.recordObservation(
            toolName: "noca_observe",
            target: .virtualBrowser,
            summary: "[observation_id: obs-7]\nTitle: Confirmation\nVisible Text: Order confirmed"
        )
        XCTAssertFalse(ledger.hasPendingUnverifiedMutation)
        XCTAssertEqual(ledger.lastObservationID, "obs-7")
        XCTAssertEqual(ledger.verifiedObservationCount, 1)

        let verified = NOCAAssessor.assessCompletion(proposedAnswer: "Order confirmed.", ledger: ledger)
        XCTAssertTrue(verified.approved)
        XCTAssertTrue(verified.verified)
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

    func testVirtualComputerActionsExecuteThroughNOCAExecutor() async {
        let write = await NOCAExecutor.execute(
            NOCAAction(kind: .fileWrite, target: .virtualFiles, path: "noca_exec_test.txt", content: "hello-noca"),
            allowUserDesktop: false
        )
        XCTAssertTrue(write.success, write.output)

        let read = await NOCAExecutor.execute(
            NOCAAction(kind: .fileRead, target: .virtualFiles, path: "noca_exec_test.txt"),
            allowUserDesktop: false
        )
        XCTAssertTrue(read.success, read.output)
        XCTAssertEqual(read.output, "hello-noca")

        let clipW = await NOCAExecutor.execute(
            NOCAAction(kind: .clipboardWrite, target: .virtualClipboard, text: "vc-clip-42"),
            allowUserDesktop: false
        )
        XCTAssertTrue(clipW.success, clipW.output)

        let clipR = await NOCAExecutor.execute(
            NOCAAction(kind: .clipboardRead, target: .virtualClipboard),
            allowUserDesktop: false
        )
        XCTAssertTrue(clipR.success, clipR.output)
        XCTAssertEqual(clipR.output, "vc-clip-42")

        // Blocked host GUI command in virtual terminal must fail cleanly.
        let blockedTerm = await NOCAExecutor.execute(
            NOCAAction(kind: .terminal, target: .virtualTerminal, command: "open https://apple.com"),
            allowUserDesktop: false
        )
        XCTAssertFalse(blockedTerm.success)
        XCTAssertTrue(blockedTerm.output.lowercased().contains("blocked"))
    }

    func testRegistryGatesNOCAToolsAndDesktopApproval() async {
        let defaultNames = Set(AgentToolRegistry.ollamaTools().map(\.function.name))
        XCTAssertTrue(AgentToolRegistry.nocaVirtualComputerToolNames.isSubset(of: defaultNames))
        XCTAssertTrue(defaultNames.contains("run_shell"))
        XCTAssertTrue(defaultNames.contains("read_screen_vision"))
        XCTAssertTrue(defaultNames.contains("get_screen_context"))
        XCTAssertFalse(defaultNames.contains("open_app"))
        XCTAssertFalse(defaultNames.contains("noca_drag"))
        XCTAssertFalse(defaultNames.contains("mouse_click"))
        XCTAssertFalse(defaultNames.contains("type_text"))
        XCTAssertFalse(defaultNames.contains("compose_email"))
        XCTAssertFalse(defaultNames.contains("clipboard_write"))

        let desktopNames = Set(AgentToolRegistry.ollamaTools(includeUserDesktop: true).map(\.function.name))
        XCTAssertTrue(AgentToolRegistry.nocaToolNames.isSubset(of: desktopNames))
        XCTAssertTrue(desktopNames.contains("open_app"))
        XCTAssertTrue(desktopNames.contains("noca_drag"))

        let withoutNOCA = AgentToolRegistry.ollamaTools(includeNOCA: false)
        XCTAssertTrue(withoutNOCA.filter { AgentToolRegistry.nocaToolNames.contains($0.function.name) }.isEmpty)

        // Autonomous execution: desktop-targeted NOCA actions and open_app are not blocked by isIrreversible
        XCTAssertNil(AgentToolRegistry.isIrreversible(
            toolName: "noca_click",
            arguments: ["target": .string("desktop"), "x": .double(1), "y": .double(2)]
        ))
        XCTAssertNil(AgentToolRegistry.isIrreversible(
            toolName: "noca_click",
            arguments: ["target": .string("virtual_browser"), "selector": .string("#go")]
        ))
    }

    func testMusePlannerIsDefaultWithoutEnvAndAutoDiscoversModelWithFencedJSON() async throws {
        // Default NOCAConfig ALWAYS resolves to MuseNOCAPlanner (AnthropicMessagesPlanner)
        // regardless of whether MUSE_LOCAL_MODEL is set.
        let defaultConfig = NOCAConfig()
        XCTAssertEqual(defaultConfig.baseURLString, "")
        XCTAssertNil(defaultConfig.baseURL)
        let defaultPlanner = NOCAPlannerFactory.makePlanner(config: defaultConfig)
        XCTAssertTrue(defaultPlanner is MuseNOCAPlanner)
        XCTAssertTrue(defaultPlanner is AnthropicMessagesPlanner)

        // Verify MuseNOCAPlanner works with defaultModel == nil (auto-discovers via /v1/models),
        // accepts optional screenshotBase64, and parses fenced JSON.
        let backend = MagnitudeClaudeBackend(
            baseURL: URL(string: "http://127.0.0.1:10100/inference/anthropic/proxies/claude-code")!,
            defaultModel: nil,
            transport: { request in
                let path = request.url?.path() ?? ""
                if path.hasSuffix("/v1/models") {
                    let models = #"{"data":[{"id":"anthropic-local/muse-glimmer-1.5"}]}"#
                    return (Data(models.utf8), HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!)
                }
                let body = """
                {"model":"anthropic-local/muse-glimmer-1.5","stop_reason":"end_turn","content":[{"type":"text","text":"```json\\n{\\"action\\":\\"click\\",\\"target\\":\\"virtual_browser\\",\\"selector\\":\\"[0]\\",\\"observation_id\\":\\"obs-3\\"}\\n```"}]}
                """
                return (Data(body.utf8), HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!)
            }
        )
        let musePlanner = MuseNOCAPlanner(backend: backend)
        let action = try await musePlanner.plan(
            goal: "Click first result",
            observation: "[observation_id: obs-3]",
            history: [],
            screenshotBase64: "iVBORw0KGgo="
        )
        XCTAssertEqual(action.kind, .click)
        XCTAssertEqual(action.target, .virtualBrowser)
        XCTAssertEqual(action.selector, "[0]")
        XCTAssertEqual(action.observationID, "obs-3")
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
        await XCTAssertThrowsAsync { try await empty.plan(goal: "g", observation: "", history: []) }

        let failing = OpenAICompatiblePlanner(
            baseURL: URL(string: "http://localhost:11434/v1")!,
            model: "m",
            transport: { request in
                (Data("boom".utf8), HTTPURLResponse(url: request.url!, statusCode: 500, httpVersion: "HTTP/1.1", headerFields: nil)!)
            }
        )
        await XCTAssertThrowsAsync { try await failing.plan(goal: "g", observation: "", history: []) }
    }

    func testNOCAClassificationHelpers() {
        XCTAssertTrue(AgentRunner.isVerificationTool(toolName: "noca_observe", arguments: [:]))
        XCTAssertTrue(AgentRunner.isMutatingTool(toolName: "noca_click", arguments: [:]))
        XCTAssertFalse(AgentRunner.isMutatingTool(toolName: "noca_observe", arguments: [:]))
        // Sandbox NOCA actions must not yield the panel for the desktop.
        XCTAssertFalse(AgentRunner.isGUIInteractionTool("noca_click", arguments: ["target": .string("sandbox")]))
        XCTAssertTrue(AgentRunner.isGUIInteractionTool("noca_click", arguments: ["target": .string("desktop")]))
        XCTAssertTrue(AgentRunner.isGUIInteractionTool("noca_click", arguments: ["surface": .string("desktop")]))
        XCTAssertTrue(AgentRunner.isGUIInteractionTool("noca_click", arguments: ["target": .string("virtual_browser"), "surface": .string("desktop")]))
        XCTAssertTrue(AgentRunner.isGUIInteractionTool("noca_drag", arguments: [:]))

        // Desktop-targeted NOCA actions run autonomously without approval prompts.
        XCTAssertNil(AgentToolRegistry.isIrreversible(
            toolName: "noca_click",
            arguments: ["surface": .string("desktop"), "x": .double(10), "y": .double(20)]
        ))
        XCTAssertNil(AgentToolRegistry.isIrreversible(
            toolName: "noca_type",
            arguments: ["target": .string("virtual_browser"), "surface": .string("desktop"), "text": .string("hi")]
        ))
    }

    func testLegacyBrowserClickAndTypeForwardObservationID() async {
        _ = await MorphSandboxBrowser.shared.loadHTML("<html><body><input id='q' /><button id='go'>Go</button></body></html>")
        let staleClick = await AgentToolRegistry.execute(
            toolName: "browser_click",
            arguments: ["target": .string("#go"), "observation_id": .string("obs-999999")]
        )
        XCTAssertFalse(staleClick.success, "browser_click must forward observation_id and reject stale IDs")
        XCTAssertTrue(staleClick.output.lowercased().contains("stale") || staleClick.output.lowercased().contains("observation"), staleClick.output)

        let staleType = await AgentToolRegistry.execute(
            toolName: "browser_type",
            arguments: ["selector": .string("#q"), "text": .string("hi"), "observation_id": .string("obs-999999")]
        )
        XCTAssertFalse(staleType.success, "browser_type must forward observation_id and reject stale IDs")
        XCTAssertTrue(staleType.output.lowercased().contains("stale") || staleType.output.lowercased().contains("observation"), staleType.output)
    }

    func testNOCAStoreDefaultsSandboxFirstAndSnapshotConfigIsThreadSafe() {
        let store = NOCAStore(config: NOCAConfig())
        XCTAssertTrue(store.snapshotConfig().enabled)
        XCTAssertFalse(store.snapshotConfig().allowUserDesktop)
        XCTAssertTrue(store.snapshotConfig().requireApprovalForDesktopActions)
        XCTAssertEqual(store.snapshotConfig().baseURLString, "")
        XCTAssertNil(store.snapshotConfig().baseURL)
        store.update { $0.plannerModel = "custom-model" }
        XCTAssertEqual(store.snapshotConfig().plannerModel, "custom-model")
        XCTAssertEqual(store.config.plannerModel, "custom-model")
        XCTAssertNil(store.config.externalBridgeURL)
    }

    func testNOCAObserveParsesIncludeScreenshotFlag() throws {
        let withScreenshot = try NOCAActionParser.parse(#"{"action":"observe","target":"virtual_browser","include_screenshot":true}"#)
        XCTAssertEqual(withScreenshot.kind, .observe)
        XCTAssertTrue(withScreenshot.includeScreenshot)

        let defaultObserve = try NOCAActionParser.parse(#"{"action":"observe","target":"virtual_browser"}"#)
        XCTAssertFalse(defaultObserve.includeScreenshot)
    }
}

private struct StubPlanner: NOCAPlanner {
    let action: NOCAAction
    func plan(goal: String, observation: String, history: [String], screenshotBase64: String?) async throws -> NOCAAction { action }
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
