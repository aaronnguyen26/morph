import XCTest
import AppKit
import CoreGraphics
import SQLite3
@testable import morph

@MainActor
final class AgentAutomationTests: XCTestCase {

    // MARK: - Helpers

    private final class MockCGEventPoster: CGEventPosting, @unchecked Sendable {
        private let lock = NSLock()
        private(set) var postedEvents: [CGEvent] = []

        func post(_ event: CGEvent) {
            lock.lock()
            postedEvents.append(event)
            lock.unlock()
        }

        var count: Int {
            lock.lock()
            defer { lock.unlock() }
            return postedEvents.count
        }
    }

    private final class MockTransportQueue: @unchecked Sendable {
        private let lock = NSLock()
        private var handlers: [@Sendable (URLRequest) throws -> (Data, URLResponse)]

        init(handlers: [@Sendable (URLRequest) throws -> (Data, URLResponse)]) {
            self.handlers = handlers
        }

        func next(for request: URLRequest) throws -> (Data, URLResponse) {
            lock.lock()
            let handler = handlers.isEmpty ? nil : handlers.removeFirst()
            lock.unlock()
            guard let handler else {
                throw OllamaClientError.invalidResponse
            }
            return try handler(request)
        }
    }

    nonisolated private static func okHTTPResponse(url: URL) -> HTTPURLResponse {
        HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "application/json"])!
    }

    // MARK: - 1. OllamaClient Decoding & Transport

    func testOllamaTagsDecodingAndListModels() async throws {
        let json = """
        {
          "models": [
            { "name": "gemma4:12b", "model": "gemma4:12b", "size": 7700000000 },
            { "name": "qwen3.8:27b", "model": "qwen3.8:27b", "size": 18000000000 }
          ]
        }
        """
        let client = OllamaClient { request in
            XCTAssertEqual(request.httpMethod, "GET")
            XCTAssertEqual(request.url?.path, "/api/tags")
            let data = Data(json.utf8)
            return (data, Self.okHTTPResponse(url: request.url!))
        }

        let models = try await client.listModels()
        XCTAssertEqual(models.map(\.name), ["gemma4:12b", "qwen3.8:27b"])
        XCTAssertEqual(models.last?.size, 18_000_000_000)
    }

    func testOllamaChatToolCallDecodingSupportsObjectAndStringArguments() throws {
        let objectArgsJSON = """
        {
          "model": "qwen3.8:27b",
          "message": {
            "role": "assistant",
            "content": "",
            "tool_calls": [
              {
                "function": {
                  "name": "run_shell",
                  "arguments": { "command": "ls -la", "timeout": 10 }
                }
              }
            ]
          },
          "done": true
        }
        """
        let objectResponse = try JSONDecoder().decode(OllamaChatResponse.self, from: Data(objectArgsJSON.utf8))
        let objectCall = try XCTUnwrap(objectResponse.message.toolCalls?.first)
        XCTAssertEqual(objectCall.function.name, "run_shell")
        XCTAssertEqual(objectCall.function.arguments["command"]?.stringValue, "ls -la")
        XCTAssertEqual(objectCall.function.arguments["timeout"]?.intValue, 10)

        let stringArgsJSON = """
        {
          "model": "gemma4:12b",
          "message": {
            "role": "assistant",
            "content": "",
            "tool_calls": [
              {
                "function": {
                  "name": "open_url",
                  "arguments": "{\\"url\\": \\"https://example.com\\"}"
                }
              }
            ]
          },
          "done": true
        }
        """
        let stringResponse = try JSONDecoder().decode(OllamaChatResponse.self, from: Data(stringArgsJSON.utf8))
        let stringCall = try XCTUnwrap(stringResponse.message.toolCalls?.first)
        XCTAssertEqual(stringCall.function.name, "open_url")
        XCTAssertEqual(stringCall.function.arguments["url"]?.stringValue, "https://example.com")
    }

    func testOllamaClientHandlesHTTPErrorAndConnectionRefused() async {
        let httpErrorClient = OllamaClient { request in
            let response = HTTPURLResponse(url: request.url!, statusCode: 500, httpVersion: "HTTP/1.1", headerFields: nil)!
            return (Data("{\"error\":\"model not found\"}".utf8), response)
        }

        do {
            _ = try await httpErrorClient.listModels()
            XCTFail("Expected HTTP error")
        } catch let error as OllamaClientError {
            if case .httpError(let status, let message) = error {
                XCTAssertEqual(status, 500)
                XCTAssertEqual(message, "model not found")
            } else {
                XCTFail("Unexpected OllamaClientError: \(error)")
            }
        } catch {
            XCTFail("Unexpected error type: \(error)")
        }

        let offlineClient = OllamaClient { _ in
            throw URLError(.cannotConnectToHost)
        }

        do {
            _ = try await offlineClient.listModels()
            XCTFail("Expected ollamaNotRunning error")
        } catch let error as OllamaClientError {
            if case .ollamaNotRunning = error {
                // expected
            } else {
                XCTFail("Unexpected OllamaClientError: \(error)")
            }
        } catch {
            XCTFail("Unexpected error type: \(error)")
        }
    }

    // MARK: - 2. AgentToolRegistry Definitions & Safety Gate

    func testAgentToolRegistryDefinitionsContainAllExpectedTools() {
        let expectedMemoryAndSubtask: Set<String> = [
            "brain_remember",
            "brain_recall",
            "brain_list",
            "brain_forget",
            "delegate_subtask",
            "web_search",
            "run_python",
            "schedule_task",
            "list_schedules",
            "cancel_schedule"
        ]
        let expectedNonInterruptingHostTools: Set<String> = [
            "run_shell",
            "read_screen_vision",
            "get_screen_context"
        ]
        let expectedDefault = AgentToolRegistry.nocaVirtualComputerToolNames
            .union(expectedMemoryAndSubtask)
            .union(expectedNonInterruptingHostTools)
        let expectedFull = expectedDefault
            .union(AgentToolRegistry.userDesktopToolNames)
            .union(AgentToolRegistry.legacySandboxBrowserToolNames)

        // Default toolset isolates GUI/browser/mouse/keyboard to NOCA Virtual Computer
        // while keeping passive screen reading and VirtualTerminalPolicy-guarded run_shell.
        let defaultTools = AgentToolRegistry.ollamaTools()
        let defaultNames = Set(defaultTools.map(\.function.name))
        XCTAssertEqual(defaultNames, expectedDefault)
        XCTAssertEqual(defaultNames.count, 34)
        XCTAssertEqual(AgentToolRegistry.ollamaToolDefinitions().count, expectedDefault.count)
        XCTAssertTrue(defaultNames.isDisjoint(with: AgentToolRegistry.userDesktopToolNames))
        XCTAssertTrue(defaultNames.isDisjoint(with: AgentToolRegistry.legacySandboxBrowserToolNames))
        XCTAssertTrue(defaultNames.contains("run_shell"))
        XCTAssertTrue(defaultNames.contains("read_screen_vision"))
        XCTAssertTrue(defaultNames.contains("get_screen_context"))
        XCTAssertTrue(defaultNames.contains("noca_open"))
        XCTAssertFalse(defaultNames.contains("open_app"))
        XCTAssertFalse(defaultNames.contains("noca_drag"))

        // Explicit full Mac host mode (includeUserDesktop: true, includeNOCA: true) exposes all tools.
        let fullNames = Set(AgentToolRegistry.ollamaTools(includeUserDesktop: true, includeNOCA: true).map(\.function.name))
        XCTAssertEqual(fullNames, expectedFull)
        XCTAssertTrue(fullNames.contains("open_app"))
        XCTAssertTrue(fullNames.contains("noca_drag"))

        // Legacy non-NOCA sandbox mode keeps legacy browser_* + non-interrupting tools while blocking userDesktopToolNames.
        let legacyNames = Set(AgentToolRegistry.ollamaTools(includeUserDesktop: false, includeNOCA: false).map(\.function.name))
        let expectedLegacy = expectedMemoryAndSubtask
            .union(AgentToolRegistry.legacySandboxBrowserToolNames)
            .union(expectedNonInterruptingHostTools)
        XCTAssertEqual(legacyNames, expectedLegacy)
        XCTAssertTrue(legacyNames.isDisjoint(with: AgentToolRegistry.nocaToolNames))
        XCTAssertTrue(legacyNames.isDisjoint(with: AgentToolRegistry.userDesktopToolNames))
    }

    func testDefaultToolsetBlocksUserDesktopToolsAndRoutesBrowserToSandbox() async {
        // Executing any host-desktop, host-clipboard, Mail.app, or main-browser tool
        // without explicit allowUserDesktop must fail cleanly.
        for blockedTool in [
            "mouse_move", "mouse_click", "mouse_drag", "scroll", "type_text", "press_key", "open_app", "inspect_ui_elements",
            "open_url", "main_browser_click", "main_browser_type", "read_browser_page",
            "compose_email", "clipboard_read", "clipboard_write", "noca_drag"
        ] {
            let res = await AgentToolRegistry.execute(toolName: blockedTool, arguments: [:] as [String: JSONValue], allowUserDesktop: false)
            XCTAssertFalse(res.success, "\(blockedTool) must be blocked when allowUserDesktop == false")
            XCTAssertTrue(res.output.contains("Virtual Computer"), "\(blockedTool) output: \(res.output)")
        }

        // AgentRunner with default settings strips UserDesktop tools from model request and blocks hallucinated calls.
        final class StringArrayBox: @unchecked Sendable {
            private let lock = NSLock()
            private var items: [String] = []
            func set(_ value: [String]) {
                lock.lock()
                items = value
                lock.unlock()
            }
            func append(_ item: String) {
                lock.lock()
                items.append(item)
                lock.unlock()
            }
            var all: [String] {
                lock.lock()
                defer { lock.unlock() }
                return items
            }
        }
        let capturedToolNames = StringArrayBox()
        let hallucinatedMouseClick = """
        {
          "model": "qwen3.8:27b",
          "message": {
            "role": "assistant",
            "content": "",
            "tool_calls": [
              { "function": { "name": "mouse_click", "arguments": { "x": 100, "y": 200 } } }
            ]
          },
          "done": true
        }
        """
        let nocaBrowserOpen = """
        {
          "model": "qwen3.8:27b",
          "message": {
            "role": "assistant",
            "content": "",
            "tool_calls": [
              { "function": { "name": "noca_open", "arguments": { "url": "https://example.com" } } }
            ]
          },
          "done": true
        }
        """
        let finalJSON = """
        {
          "model": "qwen3.8:27b",
          "message": {
            "role": "assistant",
            "content": "Checked website in Morph Virtual Computer."
          },
          "done": true
        }
        """
        let queue = MockTransportQueue(handlers: [
            { req in
                if let body = req.httpBody,
                   let json = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
                   let tools = json["tools"] as? [[String: Any]] {
                    capturedToolNames.set(tools.compactMap { ($0["function"] as? [String: Any])?["name"] as? String })
                }
                return (Data(hallucinatedMouseClick.utf8), Self.okHTTPResponse(url: req.url!))
            },
            { req in (Data(nocaBrowserOpen.utf8), Self.okHTTPResponse(url: req.url!)) },
            { req in (Data(finalJSON.utf8), Self.okHTTPResponse(url: req.url!)) }
        ])

        let client = OllamaClient { try queue.next(for: $0) }
        let executedTools = StringArrayBox()
        let runner = AgentRunner(
            client: client,
            allowUserDesktop: false,
            toolExecutor: { name, _ in
                executedTools.append(name)
                return AgentToolResult(success: true, output: "[observation_id: obs-1] virtual:\(name)")
            }
        )
        runner.selectedModel = "qwen3.8:27b"

        let task = runner.submit(goal: "open a browser and go to example.com")
        await task.value

        XCTAssertTrue(Set(capturedToolNames.all).isDisjoint(with: AgentToolRegistry.userDesktopToolNames))
        XCTAssertTrue(capturedToolNames.all.contains("noca_open"))
        XCTAssertTrue(capturedToolNames.all.contains("noca_observe"))
        XCTAssertTrue(capturedToolNames.all.contains("noca_terminal"))
        XCTAssertTrue(capturedToolNames.all.contains("run_shell"))
        XCTAssertTrue(capturedToolNames.all.contains("read_screen_vision"))
        XCTAssertTrue(capturedToolNames.all.contains("get_screen_context"))
        XCTAssertFalse(capturedToolNames.all.contains("browser_history"))
        XCTAssertFalse(capturedToolNames.all.contains("browser_bookmarks"))
        XCTAssertFalse(capturedToolNames.all.contains("browser_open"))
        XCTAssertFalse(capturedToolNames.all.contains("read_browser_page"))
        XCTAssertFalse(capturedToolNames.all.contains("open_app"))
        XCTAssertFalse(capturedToolNames.all.contains("open_url"))
        XCTAssertFalse(capturedToolNames.all.contains("main_browser_click"))
        XCTAssertFalse(capturedToolNames.all.contains("main_browser_type"))
        XCTAssertEqual(executedTools.all, ["noca_open"])
        XCTAssertEqual(runner.steps.count, 2)
        XCTAssertEqual(runner.steps[0].toolName, "mouse_click")
        XCTAssertEqual(runner.steps[0].status, .failed)
        XCTAssertEqual(runner.steps[1].toolName, "noca_open")
        XCTAssertEqual(runner.steps[1].status, .succeeded)
        XCTAssertEqual(runner.finalAnswer, "Checked website in Morph Virtual Computer.")
    }

    func testIsIrreversibleSafetyGate() {
        // Destructive shell commands must be flagged for both run_shell and noca_terminal
        XCTAssertNotNil(AgentToolRegistry.isIrreversible(toolName: "run_shell", arguments: ["command": .string("rm -rf /tmp/morph_test")]))
        XCTAssertNotNil(AgentToolRegistry.isIrreversible(toolName: "run_shell", arguments: ["command": .string("sudo dscacheutil -flushcache")]))
        XCTAssertNotNil(AgentToolRegistry.isIrreversible(toolName: "run_shell", arguments: ["command": .string("shutdown -h now")]))
        XCTAssertNotNil(AgentToolRegistry.isIrreversible(toolName: "noca_terminal", arguments: ["command": .string("rm -rf /tmp/morph_test")]))
        XCTAssertNotNil(AgentToolRegistry.isIrreversible(toolName: "noca_terminal", arguments: ["command": .string("sudo ls")]))

        // Sending email explicitly requires approval; drafting does not
        XCTAssertNotNil(AgentToolRegistry.isIrreversible(toolName: "compose_email", arguments: ["to": .string("a@example.com"), "send": .bool(true)]))
        XCTAssertNil(AgentToolRegistry.isIrreversible(toolName: "compose_email", arguments: ["to": .string("a@example.com"), "send": .bool(false)]))

        // Autonomous host Mac & Virtual Computer actions must NOT be blocked by isIrreversible
        for autonomousTool in [
            "mouse_click", "open_app", "open_url", "main_browser_click", "main_browser_type",
            "read_browser_page", "read_screen_vision", "get_screen_context",
            "inspect_ui_elements", "clipboard_read", "clipboard_write", "noca_drag", "type_text"
        ] {
            XCTAssertNil(AgentToolRegistry.isIrreversible(toolName: autonomousTool, arguments: [:]), "\(autonomousTool) must run autonomously without approval prompt")
        }
        XCTAssertNil(AgentToolRegistry.isIrreversible(toolName: "noca_click", arguments: ["target": .string("desktop"), "x": .double(10), "y": .double(20)]))
        XCTAssertNil(AgentToolRegistry.isIrreversible(toolName: "noca_type", arguments: ["target": .string("desktop"), "text": .string("hi")]))

        // Safe read-only / isolated Virtual Computer NOCA actions & connectors must NOT be flagged
        XCTAssertNil(AgentToolRegistry.isIrreversible(toolName: "noca_terminal", arguments: ["command": .string("ls -la")]))
        XCTAssertNil(AgentToolRegistry.isIrreversible(toolName: "noca_open", arguments: ["url": .string("https://example.com")]))
        XCTAssertNil(AgentToolRegistry.isIrreversible(toolName: "noca_observe", arguments: [:]))
        XCTAssertNil(AgentToolRegistry.isIrreversible(toolName: "noca_click", arguments: ["selector": .string("[0]")]))
        XCTAssertNil(AgentToolRegistry.isIrreversible(toolName: "noca_type", arguments: ["selector": .string("[0]"), "text": .string("hello")]))
        XCTAssertNil(AgentToolRegistry.isIrreversible(toolName: "noca_file_read", arguments: ["path": .string("notes.txt")]))
        XCTAssertNil(AgentToolRegistry.isIrreversible(toolName: "noca_file_write", arguments: ["path": .string("notes.txt"), "content": .string("hi")]))
        XCTAssertNil(AgentToolRegistry.isIrreversible(toolName: "noca_clipboard_read", arguments: [:]))
        XCTAssertNil(AgentToolRegistry.isIrreversible(toolName: "noca_clipboard_write", arguments: ["text": .string("hi")]))
        XCTAssertNil(AgentToolRegistry.isIrreversible(toolName: "run_shell", arguments: ["command": .string("ls -la")]))
        XCTAssertNil(AgentToolRegistry.isIrreversible(toolName: "browser_open", arguments: ["url": .string("https://example.com")]))
        XCTAssertNil(AgentToolRegistry.isIrreversible(toolName: "browser_read", arguments: [:]))
    }

    func testAgentToolRegistryExecuteUnknownToolReturnsFailure() async {
        let result = await AgentToolRegistry.execute(toolName: "nonexistent_tool", arguments: [:] as [String: JSONValue])
        XCTAssertFalse(result.success)
        XCTAssertTrue(result.output.contains("Unknown tool"))
    }

    // MARK: - 3. OSAutomationTools Execution & Helpers

    func testRunShellExecutesCommandsAndReportsExitCodes() {
        let ok = OSAutomationTools.runShell("echo morph_shell_ok")
        XCTAssertTrue(ok.success)
        XCTAssertTrue(ok.output.contains("exit_code: 0"))
        XCTAssertTrue(ok.output.contains("morph_shell_ok"))

        let fail = OSAutomationTools.runShell("exit 7")
        XCTAssertFalse(fail.success)
        XCTAssertTrue(fail.output.contains("exit_code: 7"))
    }

    func testClipboardWriteAndReadRoundTrip() {
        let previous = NSPasteboard.general.string(forType: .string)
        defer {
            if let previous {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(previous, forType: .string)
            }
        }

        let marker = "morph-clipboard-test-\(UUID().uuidString)"
        let writeResult = OSAutomationTools.writeClipboard(marker)
        XCTAssertTrue(writeResult.success)

        let readResult = OSAutomationTools.readClipboard()
        XCTAssertTrue(readResult.success)
        XCTAssertEqual(readResult.output, marker)
    }

    func testComposeEmailDraftAndHelpers() {
        let draftResult = OSAutomationTools.composeEmail(
            to: "lauren@example.com",
            subject: "Hello",
            body: "Draft body"
        )
        XCTAssertTrue(draftResult.success)
        XCTAssertTrue(draftResult.output.contains("lauren@example.com"))

        let invalidResult = OSAutomationTools.composeEmail(to: "   ", subject: "S", body: "B")
        XCTAssertFalse(invalidResult.success)

        let mailto = OSAutomationTools.mailtoURL(to: "lauren@example.com", subject: "Quick Note", body: "Line 1")
        XCTAssertEqual(mailto?.scheme, "mailto")
        XCTAssertTrue(mailto?.absoluteString.contains("Quick%20Note") == true)

        let draftScript = OSAutomationTools.appleScriptForEmail(to: "a@b.com", subject: "Sub", body: "Body", send: false)
        XCTAssertFalse(draftScript.contains("send newMessage"))

        let sendScript = OSAutomationTools.appleScriptForEmail(to: "a@b.com", subject: "Sub", body: "Body", send: true)
        XCTAssertTrue(sendScript.contains("send newMessage"))
    }

    func testKeyboardMappingHelpersAndMockPoster() {
        XCTAssertEqual(OSAutomationTools.keyCode(for: "return"), 0x24)
        XCTAssertEqual(OSAutomationTools.keyCode(for: "tab"), 0x30)
        XCTAssertEqual(OSAutomationTools.keyCode(for: "escape"), 0x35)
        XCTAssertEqual(OSAutomationTools.keyCode(for: "space"), 0x31)
        XCTAssertEqual(OSAutomationTools.keyCode(for: "delete"), 0x33)
        XCTAssertEqual(OSAutomationTools.keyCode(for: "left"), 0x7B)
        XCTAssertEqual(OSAutomationTools.keyCode(for: "a"), 0x00)
        XCTAssertEqual(OSAutomationTools.keyCode(for: "1"), 0x12)
        XCTAssertNil(OSAutomationTools.keyCode(for: "unknown_key_xyz"))

        let flags = OSAutomationTools.modifierFlags(for: ["cmd", "shift", "opt", "ctrl"])
        XCTAssertTrue(flags.contains(.maskCommand))
        XCTAssertTrue(flags.contains(.maskShift))
        XCTAssertTrue(flags.contains(.maskAlternate))
        XCTAssertTrue(flags.contains(.maskControl))

        let poster = MockCGEventPoster()
        let moveResult = OSAutomationTools.moveMouse(x: 120, y: 240, poster: poster)
        XCTAssertTrue(moveResult.success)
        XCTAssertEqual(poster.count, 1)

        let keyResult = OSAutomationTools.pressKey(key: "return", modifiers: ["cmd"], poster: poster)
        XCTAssertTrue(keyResult.success)
        XCTAssertEqual(poster.count, 3) // 1 move + keyDown + keyUp
    }

    // MARK: - 4. AgentRunner State, Tool Loop & Approval Flow (Zero Cloud Keys)

    func testAgentRunnerModelSelectionPrefersQwenThenGemma() async {
        let tagsJSON = """
        {
          "models": [
            { "name": "gemma4:12b" },
            { "name": "qwen3.8:27b" }
          ]
        }
        """
        let client = OllamaClient { request in
            (Data(tagsJSON.utf8), Self.okHTTPResponse(url: request.url!))
        }
        let runner = AgentRunner(client: client)
        await runner.refreshModels()

        XCTAssertTrue(runner.isOllamaReachable)
        XCTAssertEqual(runner.availableModels, ["gemma4:12b", "qwen3.8:27b"])
        XCTAssertEqual(runner.selectedModel, "qwen3.8:27b")

        XCTAssertEqual(
            AgentRunner.choosePreferredModel(current: "", available: ["llama3:8b", "gemma4:12b"]),
            "gemma4:12b"
        )
    }

    func testAgentRunnerExecutesSafeToolLoopToFinalAnswer() async {
        let step1Chat = """
        {
          "model": "qwen3.8:27b",
          "message": {
            "role": "assistant",
            "content": "",
            "tool_calls": [
              { "function": { "name": "run_shell", "arguments": { "command": "echo hi" } } }
            ]
          },
          "done": true
        }
        """
        let step2Chat = """
        {
          "model": "qwen3.8:27b",
          "message": {
            "role": "assistant",
            "content": "Completed shell check: hi"
          },
          "done": true
        }
        """

        let queue = MockTransportQueue(handlers: [
            { req in (Data(step1Chat.utf8), Self.okHTTPResponse(url: req.url!)) },
            { req in (Data(step2Chat.utf8), Self.okHTTPResponse(url: req.url!)) }
        ])

        let client = OllamaClient { request in
            try queue.next(for: request)
        }

        let runner = AgentRunner(
            client: client,
            maxSteps: 20,
            toolDefinitionsProvider: { AgentToolRegistry.ollamaTools() },
            irreversibleChecker: { name, args in
                AgentToolRegistry.isIrreversible(toolName: name, arguments: args)
            },
            toolExecutor: { name, args in
                XCTAssertEqual(name, "run_shell")
                XCTAssertEqual(args["command"]?.stringValue, "echo hi")
                return AgentToolResult(success: true, output: "exit_code: 0\nstdout:\nhi")
            }
        )
        runner.selectedModel = "qwen3.8:27b"

        let task = runner.submit(goal: "Run echo hi")
        await task.value

        XCTAssertFalse(runner.isRunning)
        XCTAssertNil(runner.errorMessage)
        XCTAssertEqual(runner.finalAnswer, "Completed shell check: hi")
        XCTAssertEqual(runner.steps.count, 1)
        XCTAssertEqual(runner.steps.first?.toolName, "run_shell")
        XCTAssertEqual(runner.steps.first?.status, .succeeded)
    }

    func testAgentRunnerApprovalAndDenialFlow() async throws {
        let destructiveCallJSON = """
        {
          "model": "qwen3.8:27b",
          "message": {
            "role": "assistant",
            "content": "",
            "tool_calls": [
              { "function": { "name": "run_shell", "arguments": { "command": "rm -rf /tmp/morph_dummy" } } }
            ]
          },
          "done": true
        }
        """
        let afterDenialJSON = """
        {
          "model": "qwen3.8:27b",
          "message": {
            "role": "assistant",
            "content": "Skipped destructive command as requested."
          },
          "done": true
        }
        """

        // 1. Test Denial
        let denyQueue = MockTransportQueue(handlers: [
            { req in (Data(destructiveCallJSON.utf8), Self.okHTTPResponse(url: req.url!)) },
            { req in (Data(afterDenialJSON.utf8), Self.okHTTPResponse(url: req.url!)) }
        ])
        let denyClient = OllamaClient { try denyQueue.next(for: $0) }
        final class BoolBox: @unchecked Sendable {
            private let lock = NSLock()
            private var storedValue = false
            var value: Bool {
                get {
                    lock.lock()
                    defer { lock.unlock() }
                    return storedValue
                }
                set {
                    lock.lock()
                    storedValue = newValue
                    lock.unlock()
                }
            }
        }
        let executedOnDeny = BoolBox()

        let denyRunner = AgentRunner(
            client: denyClient,
            toolDefinitionsProvider: { AgentToolRegistry.ollamaTools() },
            irreversibleChecker: { name, args in
                AgentToolRegistry.isIrreversible(toolName: name, arguments: args)
            },
            toolExecutor: { _, _ in
                executedOnDeny.value = true
                return AgentToolResult(success: true, output: "should not run")
            }
        )
        denyRunner.selectedModel = "qwen3.8:27b"

        let denyTask = denyRunner.submit(goal: "Clean dummy dir")
        for _ in 0..<50 where denyRunner.pendingApproval == nil {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertNotNil(denyRunner.pendingApproval)
        XCTAssertEqual(denyRunner.steps.first?.status, .pendingApproval)

        denyRunner.denyPending()
        await denyTask.value

        XCTAssertFalse(executedOnDeny.value)
        XCTAssertEqual(denyRunner.steps.first?.status, .denied)
        XCTAssertEqual(denyRunner.finalAnswer, "Skipped destructive command as requested.")

        // 2. Test Approval + Cancel safety
        let approveQueue = MockTransportQueue(handlers: [
            { req in (Data(destructiveCallJSON.utf8), Self.okHTTPResponse(url: req.url!)) },
            { req in (Data(afterDenialJSON.utf8), Self.okHTTPResponse(url: req.url!)) }
        ])
        let approveClient = OllamaClient { try approveQueue.next(for: $0) }
        let approveRunner = AgentRunner(
            client: approveClient,
            toolDefinitionsProvider: { AgentToolRegistry.ollamaTools() },
            irreversibleChecker: { name, args in
                AgentToolRegistry.isIrreversible(toolName: name, arguments: args)
            },
            toolExecutor: { _, _ in
                AgentToolResult(success: true, output: "exit_code: 0")
            }
        )
        approveRunner.selectedModel = "qwen3.8:27b"

        let approveTask = approveRunner.submit(goal: "Clean dummy dir")
        for _ in 0..<50 where approveRunner.pendingApproval == nil {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertNotNil(approveRunner.pendingApproval)
        approveRunner.approvePending()
        await approveTask.value

        XCTAssertEqual(approveRunner.steps.first?.status, .succeeded)
        XCTAssertFalse(approveRunner.isRunning)
    }

    func testAgentRunnerCancelStopsPendingApproval() async throws {
        let destructiveCallJSON = """
        {
          "model": "qwen3.8:27b",
          "message": {
            "role": "assistant",
            "content": "",
            "tool_calls": [
              { "function": { "name": "run_shell", "arguments": { "command": "sudo ls" } } }
            ]
          },
          "done": true
        }
        """
        let client = OllamaClient { req in
            (Data(destructiveCallJSON.utf8), Self.okHTTPResponse(url: req.url!))
        }
        let runner = AgentRunner(client: client)
        runner.selectedModel = "qwen3.8:27b"

        let task = runner.submit(goal: "Run sudo")
        for _ in 0..<50 where runner.pendingApproval == nil {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertNotNil(runner.pendingApproval)

        runner.cancel()
        await task.value

        XCTAssertFalse(runner.isRunning)
        XCTAssertNil(runner.pendingApproval)
    }

    func testAgentRunnerExecutesMoreThanTwelveSequentialStepsCleanly() async {
        let totalSteps = 15
        var handlers: [@Sendable (URLRequest) throws -> (Data, URLResponse)] = []

        for step in 1...totalSteps {
            let chatJSON = """
            {
              "model": "qwen3.8:27b",
              "message": {
                "role": "assistant",
                "content": "",
                "tool_calls": [
                  { "function": { "name": "run_shell", "arguments": { "command": "echo step_\(step)" } } }
                ]
              },
              "done": true
            }
            """
            handlers.append { req in (Data(chatJSON.utf8), Self.okHTTPResponse(url: req.url!)) }
        }

        let finalChatJSON = """
        {
          "model": "qwen3.8:27b",
          "message": {
            "role": "assistant",
            "content": "Completed all 15 steps."
          },
          "done": true
        }
        """
        handlers.append { req in (Data(finalChatJSON.utf8), Self.okHTTPResponse(url: req.url!)) }

        let queue = MockTransportQueue(handlers: handlers)
        let client = OllamaClient { request in
            try queue.next(for: request)
        }

        let runner = AgentRunner(
            client: client,
            maxSteps: 20,
            toolDefinitionsProvider: { AgentToolRegistry.ollamaTools() },
            irreversibleChecker: { _, _ in nil },
            toolExecutor: { name, args in
                XCTAssertEqual(name, "run_shell")
                let cmd = args["command"]?.stringValue ?? ""
                return AgentToolResult(success: true, output: "exit_code: 0\nstdout:\n\(cmd)")
            }
        )
        runner.selectedModel = "qwen3.8:27b"

        await runner.submit(goal: "Run 15 sequential steps").value

        XCTAssertFalse(runner.isRunning)
        XCTAssertNil(runner.errorMessage)
        XCTAssertEqual(runner.finalAnswer, "Completed all 15 steps.")
        XCTAssertEqual(runner.steps.count, totalSteps)
        XCTAssertTrue(runner.steps.allSatisfy { $0.status == .succeeded })
        XCTAssertEqual(runner.steps.last?.stepNumber, totalSteps)
    }

    func testAgentRunnerIdenticalCallLoopGuardNudgesAndStopsCleanly() async {
        let repeatedCallJSON = """
        {
          "model": "qwen3.8:27b",
          "message": {
            "role": "assistant",
            "content": "",
            "tool_calls": [
              { "function": { "name": "browser_read", "arguments": {} } }
            ]
          },
          "done": true
        }
        """

        final class RequestRecorder: @unchecked Sendable {
            private let lock = NSLock()
            private(set) var requestBodies: [String] = []
            func append(_ body: String) {
                lock.lock()
                requestBodies.append(body)
                lock.unlock()
            }
            var all: [String] {
                lock.lock()
                defer { lock.unlock() }
                return requestBodies
            }
        }

        let recorder = RequestRecorder()
        let client = OllamaClient { request in
            if let body = request.httpBody, let text = String(data: body, encoding: .utf8) {
                recorder.append(text)
            }
            return (Data(repeatedCallJSON.utf8), Self.okHTTPResponse(url: request.url!))
        }

        let runner = AgentRunner(
            client: client,
            maxSteps: 20,
            toolDefinitionsProvider: { AgentToolRegistry.ollamaTools() },
            irreversibleChecker: { _, _ in nil },
            toolExecutor: { _, _ in
                AgentToolResult(success: false, output: "No active sandbox browser page.")
            }
        )
        runner.selectedModel = "qwen3.8:27b"

        await runner.submit(goal: "Keep reading browser").value

        XCTAssertFalse(runner.isRunning)
        XCTAssertNil(runner.errorMessage)
        // 3-repeat loop guard: executes 2 times (nudges at 2), stops on 3rd identical attempt.
        XCTAssertEqual(runner.steps.count, 2)
        XCTAssertTrue(runner.finalAnswer?.contains("browser_read") == true)
        XCTAssertTrue(recorder.all.last?.contains("2 times consecutively") == true)
    }

    func testScreenVisionOCRExtractsTextFromSyntheticImage() throws {
        let width = 800
        let height = 240
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            XCTFail("Failed to create CGContext")
            return
        }

        ctx.setFillColor(NSColor.white.cgColor)
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))

        let graphicsContext = NSGraphicsContext(cgContext: ctx, flipped: false)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = graphicsContext
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 36, weight: .semibold),
            .foregroundColor: NSColor.black
        ]
        NSAttributedString(string: "Morph Screen Reader Active", attributes: attrs)
            .draw(at: NSPoint(x: 40, y: 100))
        NSGraphicsContext.restoreGraphicsState()

        let cgImage = try XCTUnwrap(ctx.makeImage())
        let extracted = OSAutomationTools.recognizeText(in: cgImage)
        XCTAssertTrue(
            extracted.localizedCaseInsensitiveContains("Morph Screen Reader Active"),
            "Expected OCR to extract synthetic text, got: '\(extracted)'"
        )
    }

    func testScreenVisionEncodeJPEGDownscalesAndCompresses() throws {
        let width = 3024
        let height = 1964
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            XCTFail("Failed to create CGContext")
            return
        }
        ctx.setFillColor(NSColor.systemBlue.cgColor)
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))

        let cgImage = try XCTUnwrap(ctx.makeImage())
        let jpegData = try XCTUnwrap(
            OSAutomationTools.encodeJPEGData(from: cgImage, maxDimension: 1280, quality: 0.75)
        )
        XCTAssertGreaterThan(jpegData.count, 100)
        XCTAssertEqual(jpegData.prefix(2), Data([0xFF, 0xD8]))

        let source = try XCTUnwrap(CGImageSourceCreateWithData(jpegData as CFData, nil))
        let decoded = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
        XCTAssertLessThanOrEqual(max(decoded.width, decoded.height), 1280)
        XCTAssertEqual(decoded.width, 1280)
    }

    func testScreenVisionReportAssemblyAndContextSummary() {
        let report = OSAutomationTools.assembleScreenVisionReport(
            windowsSummary: "- Safari: \"Docs\" (1200x800 at 0,0)",
            ocrText: "Welcome to Morph",
            visionAnalysis: nil,
            visionError: "timeout"
        )
        XCTAssertTrue(report.contains("[Visible Windows]"))
        XCTAssertTrue(report.contains("Safari"))
        XCTAssertTrue(report.contains("[Screen Text (OCR)]"))
        XCTAssertTrue(report.contains("Welcome to Morph"))
        XCTAssertTrue(report.contains("[Screen Vision]\n(unavailable: timeout)"))

        let permErr = OSAutomationTools.screenCapturePermissionErrorMessage(detail: "denied")
        XCTAssertTrue(permErr.contains("Screen & System Audio Recording"))
        XCTAssertTrue(permErr.contains("signing certificate"))

        let info = ScreenContextInfo(
            frontmostAppName: "Safari",
            frontmostBundleID: "com.apple.Safari",
            screenBounds: CGRect(x: 0, y: 0, width: 1440, height: 900),
            mouseX: 100,
            mouseY: 200,
            accessibilityTrusted: false,
            screenCaptureTrusted: true
        )
        XCTAssertTrue(info.formattedSummary.contains("screen_capture_trusted: true"))
    }

    // MARK: - 5. MorphSandboxBrowser (Isolated Offscreen Background Browser)

    func testMorphSandboxBrowserUsesIsolatedNonPersistentDataStoreAndOffscreenWebView() async {
        let browserA = MorphSandboxBrowser()
        let browserB = MorphSandboxBrowser()

        XCTAssertTrue(browserA.isUsingNonPersistentDataStore)
        XCTAssertTrue(browserB.isUsingNonPersistentDataStore)
        XCTAssertFalse(browserA.isAttachedToWindow)
        XCTAssertFalse(browserB.isAttachedToWindow)

        let htmlA = """
        <!doctype html>
        <html>
          <head><title>Isolation A</title></head>
          <body>
            <p id="status">Initial A</p>
            <script>
              localStorage.setItem('morph_isolation_key', 'from_A');
              document.cookie = 'morph_cookie=secret_A; path=/';
            </script>
          </body>
        </html>
        """
        let loadA = await browserA.loadHTML(htmlA, baseURL: URL(string: "https://sandbox-a.example.com/"))
        XCTAssertTrue(loadA.ok, loadA.summary)

        let loadB = await browserB.loadHTML("<html><head><title>Isolation B</title></head><body><p>B</p></body></html>", baseURL: URL(string: "https://sandbox-a.example.com/"))
        XCTAssertTrue(loadB.ok, loadB.summary)

        let valA = try? await browserA.evaluateJS("localStorage.getItem('morph_isolation_key')") as? String
        let valB = try? await browserB.evaluateJS("localStorage.getItem('morph_isolation_key')") as? String
        XCTAssertEqual(valA, "from_A")
        XCTAssertNil(valB, "Separate MorphSandboxBrowser instances must not share localStorage")

        let resetRes = await browserA.resetSession()
        XCTAssertTrue(resetRes.ok)
        XCTAssertEqual(browserA.currentURLString, "about:blank")
    }

    func testMorphSandboxBrowserNavigationReadClickTypeSelectScrollAndHistoryWithoutFocusSteal() async throws {
        let frontmostBefore = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
        let browser = MorphSandboxBrowser()

        let nodeTmp = MorphMiniComputer.provisionNode().tmpURL
        let tempDir = nodeTmp.appendingPathComponent("morph_sandbox_test_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let page2URL = tempDir.appendingPathComponent("page2.html")
        try """
        <!doctype html>
        <html>
          <head><title>Sandbox Page 2</title></head>
          <body>
            <h1>Welcome to Page 2</h1>
            <p>Navigated cleanly in background.</p>
          </body>
        </html>
        """.write(to: page2URL, atomically: true, encoding: .utf8)

        let page1URL = tempDir.appendingPathComponent("page1.html")
        try """
        <!doctype html>
        <html>
          <head><title>Sandbox Page 1</title></head>
          <body style="height: 2400px;">
            <h1>Sandbox Home</h1>
            <label for="nameInput">Full Name</label>
            <input id="nameInput" name="fullName" placeholder="Enter name" type="text" />
            <input id="secretInput" name="secret" type="password" value="hunter2" />
            <select id="roleSelect" name="role">
              <option value="viewer">Viewer</option>
              <option value="editor">Editor</option>
            </select>
            <input id="agreeBox" type="checkbox" />
            <button id="applyBtn" type="button" onclick="document.getElementById('result').innerText = 'Applied:' + document.getElementById('nameInput').value + ':' + document.getElementById('roleSelect').value;">Apply</button>
            <button id="alertBtn" type="button" onclick="alert('Background alert handled');">Trigger Alert</button>
            <a id="nextLink" href="page2.html" target="_blank">Next Page</a>
            <div id="result">Waiting</div>
            <button id="hiddenBtn" style="display:none;">Hidden Action</button>
          </body>
        </html>
        """.write(to: page1URL, atomically: true, encoding: .utf8)

        let openRes = await browser.open(urlString: page1URL.absoluteString)
        XCTAssertTrue(openRes.ok, openRes.summary)
        XCTAssertTrue(openRes.summary.contains("Sandbox Page 1"))

        let readRes = await browser.readPage()
        XCTAssertTrue(readRes.ok, readRes.summary)
        XCTAssertTrue(readRes.summary.contains("Interactive Elements:"))
        XCTAssertTrue(readRes.summary.contains("placeholder=\"Enter name\""))
        XCTAssertTrue(readRes.summary.contains("value=\"***\""), "Password input value must be masked")
        XCTAssertFalse(readRes.summary.contains("hunter2"))
        XCTAssertFalse(readRes.summary.contains("Hidden Action"), "Hidden elements must be excluded")

        let typeRes = await browser.typeText(selector: "Enter name", text: "Morph Agent", submit: false)
        XCTAssertTrue(typeRes.ok, typeRes.summary)

        let selectRes = await browser.typeText(selector: "#roleSelect", text: "Editor", submit: false)
        XCTAssertTrue(selectRes.ok, selectRes.summary)

        let checkRes = await browser.click(target: "#agreeBox")
        XCTAssertTrue(checkRes.ok, checkRes.summary)
        XCTAssertTrue(checkRes.summary.contains("checked=true"))

        let clickRes = await browser.click(target: "Apply")
        XCTAssertTrue(clickRes.ok, clickRes.summary)

        let afterClickRead = await browser.readPage()
        XCTAssertTrue(afterClickRead.summary.contains("Applied:Morph Agent:editor"))

        let alertClick = await browser.click(target: "Trigger Alert")
        XCTAssertTrue(alertClick.ok, alertClick.summary)
        let afterAlertRead = await browser.readPage()
        XCTAssertTrue(afterAlertRead.summary.contains("Last JS Dialog: alert(Background alert handled)"))

        let scrollRes = await browser.scroll(deltaY: 500)
        XCTAssertTrue(scrollRes.ok, scrollRes.summary)
        XCTAssertTrue(scrollRes.summary.contains("scrollY=500"))

        // target="_blank" link must navigate in-place without opening any window
        let linkClick = await browser.click(target: "Next Page")
        XCTAssertTrue(linkClick.ok, linkClick.summary)
        let page2Read = await browser.readPage()
        XCTAssertTrue(page2Read.summary.contains("Sandbox Page 2"))
        XCTAssertTrue(page2Read.summary.contains("Navigated cleanly in background."))

        // Back navigation
        let backRes = await browser.goBack()
        XCTAssertTrue(backRes.ok, backRes.summary)
        XCTAssertTrue(backRes.summary.contains("Sandbox Page 1"))

        XCTAssertFalse(browser.isAttachedToWindow)
        let frontmostAfter = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
        XCTAssertEqual(frontmostBefore, frontmostAfter, "Sandbox browser must never steal focus from the frontmost app")
    }

    func testAgentToolRegistryExecutesBrowserToolsInBackground() async {
        let htmlPayload = Data("<title>Data Page</title><h1>Hello Morph</h1><button onclick=\"document.title='Clicked'\">Go</button>".utf8).base64EncodedString()
        let openResult = await AgentToolRegistry.execute(
            toolName: "browser_open",
            arguments: ["url": .string("data:text/html;base64,\(htmlPayload)")]
        )
        XCTAssertTrue(openResult.success, openResult.output)
        XCTAssertTrue(openResult.output.contains("Hello Morph"))

        let readResult = await AgentToolRegistry.execute(toolName: "browser_read", arguments: [:] as [String: JSONValue])
        XCTAssertTrue(readResult.success, readResult.output)
        XCTAssertTrue(readResult.output.contains("Go"))

        let clickResult = await AgentToolRegistry.execute(
            toolName: "browser_click",
            arguments: ["target": .string("Go")]
        )
        XCTAssertTrue(clickResult.success, clickResult.output)
        XCTAssertTrue(clickResult.output.contains("Title: Clicked"))

        _ = await MorphSandboxBrowser.shared.resetSession()
    }

    // MARK: - 6. Permission Probe & One-Time Prompt Gating

    private final class MockPermissionProbeBackend: PermissionProbeBackend, @unchecked Sendable {
        private let lock = NSLock()
        var accessibilityTrusted: Bool
        var preflightScreenCaptureTrusted: Bool
        var shareableContentTrusted: Bool
        private(set) var accessibilityPromptCount = 0
        private(set) var screenCapturePromptCount = 0
        private(set) var shareableContentProbeCount = 0

        init(
            accessibilityTrusted: Bool = false,
            preflightScreenCaptureTrusted: Bool = false,
            shareableContentTrusted: Bool = false
        ) {
            self.accessibilityTrusted = accessibilityTrusted
            self.preflightScreenCaptureTrusted = preflightScreenCaptureTrusted
            self.shareableContentTrusted = shareableContentTrusted
        }

        func isAccessibilityTrusted() -> Bool {
            lock.lock()
            defer { lock.unlock() }
            return accessibilityTrusted
        }

        func requestAccessibilityPrompt() -> Bool {
            lock.lock()
            accessibilityPromptCount += 1
            let trusted = accessibilityTrusted
            lock.unlock()
            return trusted
        }

        func preflightScreenCapture() -> Bool {
            lock.lock()
            defer { lock.unlock() }
            return preflightScreenCaptureTrusted
        }

        func requestScreenCapturePrompt() -> Bool {
            lock.lock()
            screenCapturePromptCount += 1
            let trusted = preflightScreenCaptureTrusted || shareableContentTrusted
            lock.unlock()
            return trusted
        }

        private func recordShareableContentProbe() -> Bool {
            lock.lock()
            defer { lock.unlock() }
            shareableContentProbeCount += 1
            return shareableContentTrusted
        }

        func probeShareableContent() async -> Bool {
            recordShareableContentProbe()
        }
    }

    func testPermissionCoordinatorTrustsShareableContentOverFalseCGPreflightAndCaches() async {
        let suiteName = "morph.test.perms.cached.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let backend = MockPermissionProbeBackend(
            accessibilityTrusted: true,
            preflightScreenCaptureTrusted: false,
            shareableContentTrusted: true
        )
        let coordinator = MorphPermissionCoordinator(backend: backend, defaults: defaults)

        let firstVerify = await coordinator.verifyScreenCaptureAccess()
        let secondVerify = await coordinator.verifyScreenCaptureAccess()
        XCTAssertTrue(firstVerify)
        XCTAssertTrue(secondVerify)
        XCTAssertEqual(backend.shareableContentProbeCount, 1, "Positive SCShareableContent probe should be cached")
        XCTAssertTrue(coordinator.currentCachedScreenCaptureTrusted())

        let requestResult = await coordinator.requestScreenCaptureIfNeeded()
        XCTAssertTrue(requestResult)
        XCTAssertEqual(backend.screenCapturePromptCount, 0, "Must never prompt when SCShareableContent succeeds")

        let axResult = coordinator.requestAccessibilityIfNeeded()
        XCTAssertTrue(axResult)
        XCTAssertEqual(backend.accessibilityPromptCount, 0, "Must never prompt when Accessibility is already trusted")
    }

    func testPermissionCoordinatorPromptsOnlyOnceWhenTrulyUngranted() async {
        let suiteName = "morph.test.perms.once.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let backend = MockPermissionProbeBackend(
            accessibilityTrusted: false,
            preflightScreenCaptureTrusted: false,
            shareableContentTrusted: false
        )
        let firstLaunchCoordinator = MorphPermissionCoordinator(
            backend: backend,
            defaults: defaults,
            signingRequirementProvider: { "identifier \"com.morph.notch\" and certificate leaf = H\"abc\"" }
        )

        let screenFirst = await firstLaunchCoordinator.requestScreenCaptureIfNeeded()
        let screenSecond = await firstLaunchCoordinator.requestScreenCaptureIfNeeded()
        XCTAssertFalse(screenFirst)
        XCTAssertFalse(screenSecond)
        XCTAssertEqual(backend.screenCapturePromptCount, 1, "Screen Recording prompt must fire at most once")

        let axFirst = firstLaunchCoordinator.requestAccessibilityIfNeeded()
        let axSecond = firstLaunchCoordinator.requestAccessibilityIfNeeded()
        XCTAssertFalse(axFirst)
        XCTAssertFalse(axSecond)
        XCTAssertEqual(backend.accessibilityPromptCount, 1, "Accessibility prompt must fire at most once")

        // Simulate app relaunch with persisted UserDefaults and same signing requirement
        let relaunchedCoordinator = MorphPermissionCoordinator(
            backend: backend,
            defaults: defaults,
            signingRequirementProvider: { "identifier \"com.morph.notch\" and certificate leaf = H\"abc\"" }
        )
        _ = await relaunchedCoordinator.requestScreenCaptureIfNeeded()
        _ = relaunchedCoordinator.requestAccessibilityIfNeeded()
        XCTAssertEqual(backend.screenCapturePromptCount, 1, "Must not re-prompt Screen Recording after relaunch")
        XCTAssertEqual(backend.accessibilityPromptCount, 1, "Must not re-prompt Accessibility after relaunch")

        // Simulate upgrade from ad-hoc cdhash to certificate-backed signing requirement
        let upgradedCoordinator = MorphPermissionCoordinator(
            backend: backend,
            defaults: defaults,
            signingRequirementProvider: { "identifier \"com.morph.notch\" and certificate leaf = H\"def\"" }
        )
        _ = await upgradedCoordinator.requestScreenCaptureIfNeeded()
        _ = upgradedCoordinator.requestAccessibilityIfNeeded()
        XCTAssertEqual(backend.screenCapturePromptCount, 2, "Must allow one fresh prompt when signing requirement changes")
        XCTAssertEqual(backend.accessibilityPromptCount, 2, "Must allow one fresh Accessibility prompt when signing requirement changes")
    }

    func testScreenAndVisionToolsExecuteCleanlyInTestEnvironment() async {
        // Virtual Computer mode (allowUserDesktop: false) allows passive read-only screen context & vision,
        // while still blocking interactive UI inspection.
        let passiveContextRes = await AgentToolRegistry.execute(toolName: "get_screen_context", arguments: [:], allowUserDesktop: false)
        XCTAssertTrue(passiveContextRes.success, passiveContextRes.output)

        let passiveVisionRes = await AgentToolRegistry.execute(
            toolName: "read_screen_vision",
            arguments: ["question": .string("Describe the latest picture")],
            allowUserDesktop: false
        )
        XCTAssertTrue(passiveVisionRes.success, passiveVisionRes.output)

        let blockedInspectRes = await AgentToolRegistry.execute(
            toolName: "inspect_ui_elements",
            arguments: ["app_name": .string("Photos")],
            allowUserDesktop: false
        )
        XCTAssertFalse(blockedInspectRes.success, blockedInspectRes.output)

        // Explicit allowUserDesktop allows test-mode execution.
        let contextRes = await AgentToolRegistry.execute(
            toolName: "get_screen_context",
            arguments: [:],
            allowUserDesktop: true
        )
        XCTAssertTrue(contextRes.success, contextRes.output)
        XCTAssertTrue(contextRes.output.contains("screen_capture_trusted: false"))

        let inspectRes = await AgentToolRegistry.execute(
            toolName: "inspect_ui_elements",
            arguments: ["app_name": .string("Photos")],
            allowUserDesktop: true
        )
        XCTAssertTrue(inspectRes.success, inspectRes.output)
        XCTAssertTrue(inspectRes.output.contains("Photos"))

        let visionRes = await AgentToolRegistry.execute(
            toolName: "read_screen_vision",
            arguments: ["question": .string("Describe the latest picture")],
            allowUserDesktop: true
        )
        XCTAssertTrue(visionRes.success, visionRes.output)
        XCTAssertTrue(visionRes.output.contains("Describe the latest picture"))
        XCTAssertTrue(visionRes.output.contains("mode: fast"))

        let explicitVisionRes = await AgentToolRegistry.execute(
            toolName: "read_screen_vision",
            arguments: [
                "question": .string("Describe the photo"),
                "include_vision": .bool(true)
            ],
            allowUserDesktop: true
        )
        XCTAssertTrue(explicitVisionRes.success, explicitVisionRes.output)
        XCTAssertTrue(explicitVisionRes.output.contains("mode: vision"))

        let modeVisionRes = await AgentToolRegistry.execute(
            toolName: "read_screen_vision",
            arguments: [
                "question": .string("Inspect layout"),
                "mode": .string("vision")
            ],
            allowUserDesktop: true
        )
        XCTAssertTrue(modeVisionRes.success, modeVisionRes.output)
        XCTAssertTrue(modeVisionRes.output.contains("mode: vision"))
    }

    func testReadScreenVisionFastPathAndTimeoutCap() async throws {
        // 1. Verify fast-path OCR + 768px JPEG encode stay well under 1 second on a 2048x1330 frame
        let width = 2048
        let height = 1330
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            XCTFail("Failed to create CGContext")
            return
        }
        ctx.setFillColor(NSColor.white.cgColor)
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))

        let graphicsContext = NSGraphicsContext(cgContext: ctx, flipped: false)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = graphicsContext
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 32, weight: .medium),
            .foregroundColor: NSColor.black
        ]
        NSAttributedString(string: "Sub-second Morph Screen Vision Benchmark", attributes: attrs)
            .draw(at: NSPoint(x: 60, y: 600))
        NSGraphicsContext.restoreGraphicsState()

        let cgImage = try XCTUnwrap(ctx.makeImage())
        let t0 = DispatchTime.now().uptimeNanoseconds
        let ocrText = OSAutomationTools.recognizeText(in: cgImage, recognitionLevel: .fast)
        let jpeg768 = try XCTUnwrap(OSAutomationTools.encodeJPEGData(from: cgImage, maxDimension: 768, quality: 0.72))
        let elapsedSeconds = Double(DispatchTime.now().uptimeNanoseconds - t0) / 1_000_000_000.0

        XCTAssertTrue(ocrText.localizedCaseInsensitiveContains("Sub-second Morph Screen Vision"), "Got: \(ocrText)")
        XCTAssertLessThan(elapsedSeconds, 1.0, "Fast OCR + 768px encode should complete in < 1s, took \(elapsedSeconds)s")
        let source = try XCTUnwrap(CGImageSourceCreateWithData(jpeg768 as CFData, nil))
        let decoded = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
        XCTAssertLessThanOrEqual(max(decoded.width, decoded.height), 768)

        // 2. Verify timeout cap prevents stalling on slow VLM calls
        let timeoutStart = DispatchTime.now().uptimeNanoseconds
        do {
            let _: String = try await OSAutomationTools.runWithTimeout(seconds: 0.15) {
                try await Task.sleep(nanoseconds: 5_000_000_000)
                return "late"
            }
            XCTFail("Expected runWithTimeout to throw on slow operation")
        } catch {
            let timeoutElapsed = Double(DispatchTime.now().uptimeNanoseconds - timeoutStart) / 1_000_000_000.0
            XCTAssertLessThan(timeoutElapsed, 0.75, "Timeout cap should abort promptly, took \(timeoutElapsed)s")
            XCTAssertTrue(error.localizedDescription.localizedCaseInsensitiveContains("timed out"))
        }

        // 3. Verify report assembly includes screen metadata and preserves windows + OCR on VLM timeout
        let report = OSAutomationTools.assembleScreenVisionReport(
            windowsSummary: "- Photos: \"Library\" (1200x800 at 0,0)",
            ocrText: "Album: Vacation",
            visionAnalysis: nil,
            visionError: "Vision analysis timed out after 15s; returning windows and OCR text.",
            screenMetadata: "capture: 1512x982, visible_windows: 1, ocr_ms: 95, total_ms: 140, mode: vision"
        )
        XCTAssertTrue(report.contains("[Screen Metadata]"))
        XCTAssertTrue(report.contains("[Visible Windows]"))
        XCTAssertTrue(report.contains("[Screen Text (OCR)]"))
        XCTAssertTrue(report.contains("[Screen Vision]\n(unavailable: Vision analysis timed out"))
    }

    // MARK: - 4. Dynamic Browser Resolution & Routing

    func testDefaultBrowserResolutionPrefersConfiguredNonSafariBrowser() throws {
        let chromeCandidate = OSAutomationTools.defaultBrowserCandidate {
            URL(fileURLWithPath: "/Applications/Google Chrome.app")
        }
        XCTAssertEqual(chromeCandidate?.appName, "Google Chrome")

        let diaCandidate = OSAutomationTools.defaultBrowserCandidate {
            URL(fileURLWithPath: "/Applications/Dia.app")
        }
        XCTAssertEqual(diaCandidate?.appName, "Dia")

        let firefoxCandidate = OSAutomationTools.defaultBrowserCandidate {
            URL(fileURLWithPath: "/Applications/Firefox.app")
        }
        XCTAssertEqual(firefoxCandidate?.appName, "Firefox")

        // When both Safari and Google Chrome are running and Terminal is frontmost,
        // the user's configured default browser (Google Chrome) must win over Safari.
        let safari = OSAutomationTools.BrowserCandidate(appName: "Safari", bundleIdentifier: "com.apple.Safari")
        let chrome = OSAutomationTools.BrowserCandidate(appName: "Google Chrome", bundleIdentifier: "com.google.Chrome")
        let terminal = OSAutomationTools.BrowserCandidate(appName: "Terminal", bundleIdentifier: "com.apple.Terminal")

        let defaultWins = try OSAutomationTools.resolveBrowserTarget(
            appName: nil,
            frontmostApp: terminal,
            defaultBrowser: chrome,
            runningApps: [safari, chrome, terminal]
        ).get()
        XCTAssertEqual(defaultWins.appName, "Google Chrome")
        XCTAssertEqual(defaultWins.kind, .chromium)

        // When another supported browser (e.g. Dia or Firefox) is frontmost, it takes priority over default.
        let dia = OSAutomationTools.BrowserCandidate(appName: "Dia", bundleIdentifier: "company.thebrowser.dia")
        let frontmostDia = try OSAutomationTools.resolveBrowserTarget(
            appName: nil,
            frontmostApp: dia,
            defaultBrowser: chrome,
            runningApps: [safari, chrome, dia]
        ).get()
        XCTAssertEqual(frontmostDia.appName, "Dia")
        XCTAssertEqual(frontmostDia.kind, .chromium)

        let firefox = OSAutomationTools.BrowserCandidate(appName: "Firefox", bundleIdentifier: "org.mozilla.firefox")
        let frontmostFirefox = try OSAutomationTools.resolveBrowserTarget(
            appName: nil,
            frontmostApp: firefox,
            defaultBrowser: chrome,
            runningApps: [safari, chrome, firefox]
        ).get()
        XCTAssertEqual(frontmostFirefox.appName, "Firefox")
        XCTAssertEqual(frontmostFirefox.kind, .fallbackOnly)

        // Custom/unlisted default browser resolves via fallbackOnly instead of failing.
        let customDefault = OSAutomationTools.BrowserCandidate(appName: "MyCustomBrowser", bundleIdentifier: "com.example.custombrowser")
        let customResolved = try OSAutomationTools.resolveBrowserTarget(
            appName: nil,
            frontmostApp: terminal,
            defaultBrowser: customDefault,
            runningApps: [safari, customDefault]
        ).get()
        XCTAssertEqual(customResolved.appName, "MyCustomBrowser")
        XCTAssertEqual(customResolved.kind, .fallbackOnly)
    }

    func testReadBrowserPageRoutesChromiumSafariAndFallbackCleanly() async {
        let chrome = OSAutomationTools.BrowserCandidate(appName: "Google Chrome", bundleIdentifier: "com.google.Chrome")
        let safari = OSAutomationTools.BrowserCandidate(appName: "Safari", bundleIdentifier: "com.apple.Safari")
        let firefox = OSAutomationTools.BrowserCandidate(appName: "Firefox", bundleIdentifier: "org.mozilla.firefox")
        let notes = OSAutomationTools.BrowserCandidate(appName: "Notes", bundleIdentifier: "com.apple.Notes")

        // 1. Chromium default browser routes to Chromium AppleScript (not Safari)
        let capturedScripts = LockedBox<[String]>([])
        let fallbackCalls = LockedBox<[String]>([])

        let chromeRes = await OSAutomationTools.readBrowserPage(
            appName: nil,
            frontmostApp: notes,
            defaultBrowser: chrome,
            runningApps: [safari, chrome, notes],
            appleScriptRunner: { script in
                capturedScripts.withLock { $0.append(script) }
                return "https://example.com\n---MORPH_PAGE_FIELD---\nExample Domain\n---MORPH_PAGE_FIELD---\nHello from Chrome"
            },
            fallbackReader: { browser in
                fallbackCalls.withLock { $0.append(browser) }
                return AgentToolResult(success: true, output: "fallback:\(browser)")
            }
        )
        XCTAssertTrue(chromeRes.success)
        XCTAssertTrue(chromeRes.output.contains("browser: Google Chrome"))
        XCTAssertTrue(chromeRes.output.contains("https://example.com"))
        XCTAssertTrue(chromeRes.output.contains("Hello from Chrome"))
        XCTAssertEqual(fallbackCalls.value, [])
        XCTAssertEqual(capturedScripts.value.count, 1)
        XCTAssertTrue(capturedScripts.value[0].contains("tell application \"Google Chrome\""))
        XCTAssertTrue(capturedScripts.value[0].contains("execute active tab of front window javascript"))

        // 2. Non-AppleScript browser (Firefox) routes straight to AX/screen-reading fallback without AppleScript
        let firefoxRes = await OSAutomationTools.readBrowserPage(
            appName: nil,
            frontmostApp: firefox,
            defaultBrowser: chrome,
            runningApps: [chrome, firefox],
            appleScriptRunner: { script in
                capturedScripts.withLock { $0.append(script) }
                return nil
            },
            fallbackReader: { browser in
                fallbackCalls.withLock { $0.append(browser) }
                return AgentToolResult(success: true, output: "browser: \(browser)\nmethod: fallback")
            }
        )
        XCTAssertTrue(firefoxRes.success)
        XCTAssertTrue(firefoxRes.output.contains("browser: Firefox"))
        XCTAssertEqual(capturedScripts.value.count, 1, "Firefox must not invoke AppleScript")
        XCTAssertEqual(fallbackCalls.value, ["Firefox"])

        // 3. Chromium AppleScript failure falls back to AX/screen-reading
        let chromeFallbackRes = await OSAutomationTools.readBrowserPage(
            appName: "Arc",
            frontmostApp: notes,
            defaultBrowser: chrome,
            runningApps: [chrome],
            appleScriptRunner: { _ in nil },
            fallbackReader: { browser in
                fallbackCalls.withLock { $0.append(browser) }
                return AgentToolResult(success: true, output: "browser: \(browser)\nmethod: fallback")
            }
        )
        XCTAssertTrue(chromeFallbackRes.success)
        XCTAssertTrue(chromeFallbackRes.output.contains("browser: Arc"))
        XCTAssertEqual(fallbackCalls.value, ["Firefox", "Arc"])
    }

    func testToolRegistryDescriptionsDistinguishMainBrowserFromSandboxBrowser() {
        let sandboxTools = Dictionary(uniqueKeysWithValues: AgentToolRegistry.ollamaTools(includeUserDesktop: false).map { ($0.function.name, $0.function.description) })
        XCTAssertNil(sandboxTools["open_url"])
        XCTAssertNil(sandboxTools["read_browser_page"])
        XCTAssertNil(sandboxTools["main_browser_click"])
        XCTAssertNil(sandboxTools["main_browser_type"])
        XCTAssertNil(sandboxTools["browser_open"])
        XCTAssertTrue(sandboxTools["noca_open"]?.contains("Virtual Computer") == true)
        XCTAssertTrue(sandboxTools["noca_observe"]?.contains("Virtual Computer") == true)
        XCTAssertTrue(sandboxTools["noca_terminal"]?.contains("~/.morph/node") == true)
        XCTAssertNil(sandboxTools["browser_history"])
        XCTAssertNil(sandboxTools["browser_bookmarks"])

        let allTools = Dictionary(uniqueKeysWithValues: AgentToolRegistry.ollamaTools(includeUserDesktop: true).map { ($0.function.name, $0.function.description) })
        XCTAssertTrue(allTools["open_url"]?.contains("default main browser") == true)
        XCTAssertTrue(allTools["read_browser_page"]?.contains("main logged-in browser") == true)
        XCTAssertTrue(allTools["read_browser_page"]?.contains("browser_read") == true)
        XCTAssertTrue(allTools["main_browser_click"]?.contains("main logged-in browser") == true)
        XCTAssertTrue(allTools["main_browser_type"]?.contains("main logged-in browser") == true)
    }

    func testMainBrowserClickTypeAndOpenTabScriptsAndErrors() async {
        let chrome = OSAutomationTools.BrowserCandidate(appName: "Google Chrome", bundleIdentifier: "com.google.Chrome")
        let safari = OSAutomationTools.BrowserCandidate(appName: "Safari", bundleIdentifier: "com.apple.Safari")
        let polar = OSAutomationTools.BrowserCandidate(appName: "Polar", bundleIdentifier: "com.polar.browser")
        let notes = OSAutomationTools.BrowserCandidate(appName: "Notes", bundleIdentifier: "com.apple.Notes")

        // 1. Background tab scripts never call activate
        let safariTarget = OSAutomationTools.BrowserTarget(appName: "Safari", bundleIdentifier: "com.apple.Safari", kind: .safari)
        let safariTabScript = OSAutomationTools.browserOpenTabAppleScript(for: safariTarget, urlString: "https://mail.google.com")
        XCTAssertNotNil(safariTabScript)
        XCTAssertFalse(safariTabScript?.contains("activate") == true)
        XCTAssertTrue(safariTabScript?.contains("make new tab") == true)

        let chromeTarget = OSAutomationTools.BrowserTarget(appName: "Google Chrome", bundleIdentifier: "com.google.Chrome", kind: .chromium)
        let chromeTabScript = OSAutomationTools.browserOpenTabAppleScript(for: chromeTarget, urlString: "https://mail.google.com")
        XCTAssertNotNil(chromeTabScript)
        XCTAssertFalse(chromeTabScript?.contains("activate") == true)
        XCTAssertTrue(chromeTabScript?.contains("make new tab") == true)

        // 2. mainBrowserClick on Chromium executes JS without activate
        let capturedScripts = LockedBox<[String]>([])
        let clickRes = await OSAutomationTools.mainBrowserClick(
            target: "Compose",
            appName: nil,
            frontmostApp: notes,
            defaultBrowser: chrome,
            runningApps: [chrome, notes],
            appleScriptRunner: { script in
                capturedScripts.withLock { $0.append(script) }
                return "clicked:div:Compose"
            }
        )
        XCTAssertTrue(clickRes.success)
        XCTAssertTrue(clickRes.output.contains("Google Chrome"))
        XCTAssertFalse(capturedScripts.value[0].contains("activate"))
        XCTAssertTrue(capturedScripts.value[0].contains("execute active tab of front window javascript"))

        // 3. mainBrowserType on Safari handles "Allow JavaScript from Apple Events" disabled error clearly
        let jsDisabledRes = await OSAutomationTools.mainBrowserType(
            selector: "input[name='q']",
            text: "from:alice",
            submit: true,
            appName: nil,
            frontmostApp: notes,
            defaultBrowser: safari,
            runningApps: [safari, notes],
            appleScriptRunner: { _ in
                "__JS_ERROR__:-1728:Safari got an error: Allow JavaScript from Apple Events is turned off."
            }
        )
        XCTAssertFalse(jsDisabledRes.success)
        XCTAssertTrue(jsDisabledRes.output.contains("Allow JavaScript from Apple Events"))

        // 4. Polar (fallbackOnly) returns clear unsupported message without invoking AppleScript
        let polarScripts = LockedBox<[String]>([])
        let polarClickRes = await OSAutomationTools.mainBrowserClick(
            target: "Compose",
            appName: nil,
            frontmostApp: notes,
            defaultBrowser: polar,
            runningApps: [polar, notes],
            appleScriptRunner: { script in
                polarScripts.withLock { $0.append(script) }
                return nil
            }
        )
        XCTAssertFalse(polarClickRes.success)
        XCTAssertEqual(polarScripts.value, [])
        XCTAssertTrue(polarClickRes.output.contains("Polar"))
        XCTAssertTrue(polarClickRes.output.contains("MorphSandboxBrowser"))
    }

    // MARK: - 14. Mini-Computer Node & Automatic Browser Snapshots

    func testMorphSandboxBrowserAutoCapturesLiveSnapshots() async throws {
        let browser = MorphSandboxBrowser(websiteDataStore: .nonPersistent())
        XCTAssertFalse(browser.isAttachedToWindow)
        _ = await browser.resetSession()
        XCTAssertNil(browser.lastSnapshotImage)
        let initialVersion = browser.snapshotVersion

        let html = """
        <!doctype html>
        <html>
          <head><title>Mini Node Test</title></head>
          <body style="background: #112233; color: white; font-family: sans-serif;">
            <h1>Morph Mini Node</h1>
            <input id="query" type="text" placeholder="Search" />
            <button id="go" onclick="document.getElementById('status').innerText='clicked'">Go</button>
            <div id="status">idle</div>
          </body>
        </html>
        """

        let loadRes = await browser.loadHTML(html)
        XCTAssertTrue(loadRes.ok, loadRes.summary)
        XCTAssertNotNil(browser.lastSnapshotImage)
        XCTAssertNotNil(browser.lastSnapshotPath)
        XCTAssertGreaterThan(browser.snapshotVersion, initialVersion)

        let vAfterLoad = browser.snapshotVersion
        let typeRes = await browser.typeText(selector: "#query", text: "morph", submit: false)
        XCTAssertTrue(typeRes.ok, typeRes.summary)
        XCTAssertNotNil(browser.lastSnapshotImage)
        XCTAssertGreaterThan(browser.snapshotVersion, vAfterLoad)

        let vAfterType = browser.snapshotVersion
        let clickRes = await browser.click(target: "#go")
        XCTAssertTrue(clickRes.ok, clickRes.summary)
        XCTAssertNotNil(browser.lastSnapshotImage)
        XCTAssertGreaterThan(browser.snapshotVersion, vAfterType)

        let tempHTML = MorphMiniComputer.provisionNode().tmpURL
            .appendingPathComponent("morph-open-test-\(UUID().uuidString).html")
        try html.write(to: tempHTML, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: tempHTML) }

        let vAfterClick = browser.snapshotVersion
        let openRes = await browser.open(urlString: tempHTML.absoluteString)
        XCTAssertTrue(openRes.ok, openRes.summary)
        XCTAssertNotNil(browser.lastSnapshotImage)
        XCTAssertGreaterThan(browser.snapshotVersion, vAfterClick)
        XCTAssertFalse(browser.isAttachedToWindow)
    }

    func testMorphMiniComputerProvisionsNodeAndRunsShellInsideWorkspace() {
        let fakeHome = FileManager.default.temporaryDirectory
            .appendingPathComponent("morph-fake-home-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: fakeHome) }

        let prodHomeURL = MorphMiniComputer.nodeHomeURL(homeDirectory: fakeHome, isTesting: false)
        XCTAssertEqual(prodHomeURL.path, fakeHome.appendingPathComponent(".morph/node", isDirectory: true).path)

        let provisioned = MorphMiniComputer.provisionNode(at: prodHomeURL)
        for dir in [
            provisioned.homeURL,
            provisioned.desktopURL,
            provisioned.documentsURL,
            provisioned.downloadsURL,
            provisioned.tmpURL,
            provisioned.workspaceURL
        ] {
            var isDir: ObjCBool = false
            XCTAssertTrue(FileManager.default.fileExists(atPath: dir.path, isDirectory: &isDir), "Missing \(dir.path)")
            XCTAssertTrue(isDir.boolValue)
        }

        let shellResult = OSAutomationTools.runShell("pwd && printf '%s|%s' \"$MORPH_NODE_HOME\" \"$TMPDIR\"")
        XCTAssertTrue(shellResult.success, shellResult.output)
        let testNodePaths = MorphMiniComputer.provisionNode()
        XCTAssertTrue(shellResult.output.contains(testNodePaths.workspaceURL.path), shellResult.output)
        XCTAssertTrue(shellResult.output.contains("\(testNodePaths.homeURL.path)|\(testNodePaths.tmpURL.path)"), shellResult.output)
    }

    // MARK: - 15. Wave 2 NOCA-Primary, Strict Isolation, Muse & Assessor Tests

    func testDefaultNOCAToolsetStripsDesktopFromSchemasAndUsesNodePath() throws {
        let sandboxTools = AgentToolRegistry.ollamaTools(includeUserDesktop: false)
        let nocaTools = sandboxTools.filter { $0.function.name.hasPrefix("noca_") }
        XCTAssertEqual(Set(nocaTools.map(\.function.name)), AgentToolRegistry.nocaVirtualComputerToolNames)

        for tool in nocaTools {
            let paramsData = try JSONSerialization.data(withJSONObject: tool.function.parameters.anyValue)
            let paramsJSON = String(decoding: paramsData, as: UTF8.self).lowercased()
            XCTAssertFalse(paramsJSON.contains("desktop"), "Schema for \(tool.function.name) must strip 'desktop' when !includeUserDesktop: \(paramsJSON)")
            XCTAssertFalse(tool.function.description.lowercased().contains("desktop"), "Description for \(tool.function.name) must not advertise desktop when !includeUserDesktop")
            XCTAssertFalse(tool.function.description.contains("~/.morph/sandbox"), "Stale sandbox path in \(tool.function.name)")
        }

        // Verify noca_type exposes submit + observation_id, and noca_click exposes observation_id
        let toolByName = Dictionary(uniqueKeysWithValues: nocaTools.map { ($0.function.name, $0) })
        let typeProps = toolByName["noca_type"]?.function.parameters.objectValue?["properties"]?.objectValue
        XCTAssertNotNil(typeProps?["submit"])
        XCTAssertNotNil(typeProps?["observation_id"])
        let clickProps = toolByName["noca_click"]?.function.parameters.objectValue?["properties"]?.objectValue
        XCTAssertNotNil(clickProps?["observation_id"])
        XCTAssertNil(clickProps?["x"])
        XCTAssertNil(clickProps?["y"])

        // Explicit includeUserDesktop restores desktop target & noca_drag
        let desktopTools = Dictionary(uniqueKeysWithValues: AgentToolRegistry.ollamaTools(includeUserDesktop: true).map { ($0.function.name, $0) })
        XCTAssertNotNil(desktopTools["noca_drag"])
        let desktopClickParams = try JSONSerialization.data(withJSONObject: desktopTools["noca_click"]!.function.parameters.anyValue)
        XCTAssertTrue(String(decoding: desktopClickParams, as: UTF8.self).contains("desktop"))
    }

    func testAllFiveHostIsolationLeaksClosedAndRunShellEnforcesVirtualTerminalPolicy() async {
        // 1-4: Host Mail.app email, host clipboard, desktop drag, open_app, mouse_click, and type_text are all blocked.
        for leakedTool in [
            "compose_email", "clipboard_read", "clipboard_write", "noca_drag",
            "open_app", "mouse_click", "type_text"
        ] {
            XCTAssertTrue(AgentToolRegistry.userDesktopToolNames.contains(leakedTool), "\(leakedTool) must be in userDesktopToolNames")
            let res = await AgentToolRegistry.execute(toolName: leakedTool, arguments: [:] as [String: JSONValue], allowUserDesktop: false)
            XCTAssertFalse(res.success, "\(leakedTool) must fail when allowUserDesktop == false")
        }

        // 5: OSAutomationTools.runShell enforces VirtualTerminalPolicy.validateCommand + sanitizedEnvironment when !allowUserDesktop.
        let blockedOpen = OSAutomationTools.runShell("open https://example.com", allowUserDesktop: false)
        XCTAssertFalse(blockedOpen.success)
        XCTAssertTrue(blockedOpen.output.lowercased().contains("blocked"), blockedOpen.output)

        let blockedAppleScript = OSAutomationTools.runShell("osascript -e 'tell application \"Finder\" to activate'", allowUserDesktop: false)
        XCTAssertFalse(blockedAppleScript.success)
        XCTAssertTrue(blockedAppleScript.output.lowercased().contains("blocked"), blockedAppleScript.output)

        let blockedPasteboard = OSAutomationTools.runShell("pbpaste", allowUserDesktop: false)
        XCTAssertFalse(blockedPasteboard.success)
        XCTAssertTrue(blockedPasteboard.output.lowercased().contains("blocked"), blockedPasteboard.output)

        let envCheck = OSAutomationTools.runShell("printf '%s' \"$MORPH_VIRTUAL_COMPUTER|$OPENAI_API_KEY|$ANTHROPIC_API_KEY\"", allowUserDesktop: false)
        XCTAssertTrue(envCheck.success, envCheck.output)
        XCTAssertTrue(envCheck.output.contains("1||"), "Expected MORPH_VIRTUAL_COMPUTER=1 and stripped secret keys, got: \(envCheck.output)")

        // Virtual computer NOCA tools execute cleanly inside ~/.morph/node without touching host clipboard.
        let nocaClipWrite = await AgentToolRegistry.execute(
            toolName: "noca_clipboard_write",
            arguments: ["text": .string("isolated-vc-clipboard")]
        )
        XCTAssertTrue(nocaClipWrite.success, nocaClipWrite.output)
        let nocaClipRead = await AgentToolRegistry.execute(
            toolName: "noca_clipboard_read",
            arguments: [:] as [String: JSONValue]
        )
        XCTAssertTrue(nocaClipRead.success, nocaClipRead.output)
        XCTAssertEqual(nocaClipRead.output, "isolated-vc-clipboard")
    }

    func testBlockedNOCADesktopCallHardRejectsBeforeApprovalAndNeverYieldsGUI() async {
        let desktopClickCall = """
        {
          "model": "muse-local",
          "message": {
            "role": "assistant",
            "content": "",
            "tool_calls": [
              { "function": { "name": "noca_click", "arguments": { "target": "desktop", "x": 120, "y": 240 } } },
              { "function": { "name": "noca_observe", "arguments": { "target": "desktop" } } },
              { "function": { "name": "noca_drag", "arguments": { "x": 10, "y": 10, "to_x": 50, "to_y": 50 } } }
            ]
          },
          "done": true
        }
        """
        let finalResponse = """
        {
          "model": "muse-local",
          "message": {
            "role": "assistant",
            "content": "Desktop actions are disabled; staying in Virtual Computer."
          },
          "done": true
        }
        """
        let queue = MockTransportQueue(handlers: [
            { req in (Data(desktopClickCall.utf8), Self.okHTTPResponse(url: req.url!)) },
            { req in (Data(finalResponse.utf8), Self.okHTTPResponse(url: req.url!)) }
        ])

        let checkerCalls = LockedBox<Int>(0)
        let executorCalls = LockedBox<Int>(0)
        let client = OllamaClient { try queue.next(for: $0) }
        let runner = AgentRunner(
            client: client,
            allowUserDesktop: false,
            irreversibleChecker: { name, args in
                checkerCalls.withLock { $0 += 1 }
                return AgentToolRegistry.isIrreversible(toolName: name, arguments: args)
            },
            toolExecutor: { _, _ in
                executorCalls.withLock { $0 += 1 }
                return AgentToolResult(success: true, output: "should never run")
            }
        )
        runner.selectedModel = "muse-local"

        await runner.submit(goal: "click the user's real desktop").value

        XCTAssertEqual(checkerCalls.value, 0, "Blocked NOCA desktop calls must reject BEFORE irreversibleChecker")
        XCTAssertEqual(executorCalls.value, 0, "Blocked NOCA desktop calls must never execute")
        XCTAssertEqual(runner.guiInteractionYieldAttempts, 0, "Blocked NOCA desktop calls must NEVER yield the panel or steal focus")
        XCTAssertNil(runner.pendingApproval)
        XCTAssertEqual(runner.steps.count, 3)
        XCTAssertTrue(runner.steps.allSatisfy { $0.status == .failed })
        XCTAssertEqual(runner.finalAnswer, "Desktop actions are disabled; staying in Virtual Computer.")
    }

    func testTrimConversationIfNeededNeverLeavesOrphanedToolMessages() {
        var messages: [OllamaChatMessage] = [
            OllamaChatMessage(role: "system", content: "System"),
            OllamaChatMessage(role: "user", content: "Initial goal")
        ]
        // Append 16 assistant(tool_use) + 2 parallel tool_result triplets (50 total messages)
        for i in 1...16 {
            let call1 = OllamaToolCall(id: "call_\(i)_a", function: OllamaToolCallFunction(name: "noca_observe", arguments: [:]))
            let call2 = OllamaToolCall(id: "call_\(i)_b", function: OllamaToolCallFunction(name: "noca_file_list", arguments: [:]))
            messages.append(OllamaChatMessage(role: "assistant", content: "", toolCalls: [call1, call2]))
            messages.append(OllamaChatMessage(role: "tool", content: "obs \(i)", toolName: "noca_observe"))
            messages.append(OllamaChatMessage(role: "tool", content: "files \(i)", toolName: "noca_file_list"))
        }

        // Choose a maxMessages boundary that would land right on a role == "tool" message.
        AgentRunner.trimConversationIfNeeded(&messages, maxMessages: 10)

        XCTAssertEqual(messages[0].role, "system")
        XCTAssertEqual(messages[1].role, "user")
        XCTAssertNotEqual(messages[2].role, "tool", "Tail must never begin with an orphaned tool message")

        // Building an Anthropic request via MuseBackend must produce zero unmatched "morph_call_unknown" IDs.
        let body = MuseBackend.buildRequest(model: "muse-local", messages: messages, tools: nil)
        let serialized = (try? JSONSerialization.data(withJSONObject: body)).flatMap { String(data: $0, encoding: .utf8) } ?? ""
        XCTAssertFalse(serialized.contains("morph_call_unknown"), "Trimmed conversation produced unmatched tool_result: \(serialized)")
    }

    func testMuseOfflineStateAndMidRunRecoveryWithoutSpawningProcesses() async {
        // 1. Offline Muse backend sets .offline state with friendly muse-fast / Magnitude guidance.
        let offlineMuse = MuseBackend(
            baseURL: MuseBackend.defaultBaseURL,
            defaultModel: nil,
            transport: { _ in throw URLError(.cannotConnectToHost) }
        )
        let offlineRunner = AgentRunner(backend: offlineMuse)
        await offlineRunner.refreshModels()

        XCTAssertTrue(offlineRunner.backendState.isOffline)
        XCTAssertFalse(offlineRunner.isOllamaReachable)
        XCTAssertEqual(offlineRunner.activeBackendName, "Muse")
        XCTAssertEqual(offlineRunner.availableModels, [])
        XCTAssertEqual(offlineRunner.selectedModel, "")
        if case .offline(let name, _, let guidance) = offlineRunner.backendState {
            XCTAssertEqual(name, "Muse")
            XCTAssertEqual(guidance, "Morph's local AI engine is not running. Click Retry to start it automatically.")
            XCTAssertFalse(guidance.contains("muse-fast"), guidance)
            XCTAssertFalse(guidance.contains("Magnitude"), guidance)
        } else {
            XCTFail("Expected .offline state, got \(offlineRunner.backendState)")
        }

        await offlineRunner.submit(goal: "hello").value
        XCTAssertFalse(offlineRunner.isRunning)
        XCTAssertEqual(
            offlineRunner.errorMessage,
            "Morph's local AI engine is not running. Click Retry to start it automatically."
        )

        // 2. Mid-run recovery: first chat fails with unreachable, refreshModels discovers new model ID,
        //    and the loop reads the refreshed activeBackend + selectedModel on retry.
        let chatAttempt = LockedBox<Int>(0)
        let seenModels = LockedBox<[String]>([])
        let recoveringMuse = MuseBackend(
            baseURL: MuseBackend.defaultBaseURL,
            defaultModel: nil,
            transport: { request in
                let path = request.url?.path() ?? ""
                if path.hasSuffix("/v1/models") {
                    let body = #"{"data":[{"type":"model","id":"anthropic-local/hf:meta-models/Muse-Glimmer-1.5-30B-GGUF/Muse-Glimmer-1.5-30B-INT4-Q4_K.gguf"}],"has_more":false}"#
                    return (Data(body.utf8), Self.okHTTPResponse(url: request.url!))
                }
                if let httpBody = request.httpBody,
                   let json = try? JSONSerialization.jsonObject(with: httpBody) as? [String: Any],
                   let model = json["model"] as? String {
                    seenModels.withLock { $0.append(model) }
                }
                let attempt = chatAttempt.withLock { count -> Int in
                    count += 1
                    return count
                }
                if attempt == 1 {
                    throw URLError(.cannotConnectToHost)
                }
                let okBody = #"{"model":"anthropic-local/hf:meta-models/Muse-Glimmer-1.5-30B-GGUF/Muse-Glimmer-1.5-30B-INT4-Q4_K.gguf","stop_reason":"end_turn","content":[{"type":"text","text":"Recovered on Muse."}]}"#
                return (Data(okBody.utf8), Self.okHTTPResponse(url: request.url!))
            }
        )

        let recoveryRunner = AgentRunner(backend: recoveringMuse)
        recoveryRunner.selectedModel = "stale-model-id"
        await recoveryRunner.submit(goal: "say hi").value

        XCTAssertNil(recoveryRunner.errorMessage)
        XCTAssertEqual(recoveryRunner.finalAnswer, "Recovered on Muse.")
        XCTAssertTrue(recoveryRunner.backendState.isReady)
        XCTAssertTrue(recoveryRunner.isOllamaReachable)
        XCTAssertEqual(recoveryRunner.selectedModelDisplayName, "Muse Glimmer 1.5 30B")
        XCTAssertEqual(seenModels.value.count, 2)
        XCTAssertEqual(seenModels.value[0], "stale-model-id")
        XCTAssertEqual(seenModels.value[1], "anthropic-local/hf:meta-models/Muse-Glimmer-1.5-30B-GGUF/Muse-Glimmer-1.5-30B-INT4-Q4_K.gguf")
    }

    func testNOCAEvidenceLedgerAssessorLiveStatusAndClearPreview() async {
        // Turn 1: mutating noca_file_write
        // Turn 2: model attempts premature final answer without observing -> NOCAAssessor rejects & injects reminder
        // Turn 3: model calls noca_file_read -> evidence ledger records observation & marks steps verified
        // Turn 4: model finishes -> accepted with verified steps and cleared liveStatusText
        let turn1 = """
        {
          "model": "muse-local",
          "message": {
            "role": "assistant",
            "content": "",
            "tool_calls": [
              { "function": { "name": "noca_file_write", "arguments": { "path": "note.txt", "content": "hello" } } }
            ]
          },
          "done": true
        }
        """
        let turn2Premature = """
        {
          "model": "muse-local",
          "message": {
            "role": "assistant",
            "content": "Done writing note.txt!"
          },
          "done": true
        }
        """
        let turn3Verify = """
        {
          "model": "muse-local",
          "message": {
            "role": "assistant",
            "content": "",
            "tool_calls": [
              { "function": { "name": "noca_file_read", "arguments": { "path": "note.txt" } } }
            ]
          },
          "done": true
        }
        """
        let turn4Final = """
        {
          "model": "muse-local",
          "message": {
            "role": "assistant",
            "content": "Verified note.txt contains hello."
          },
          "done": true
        }
        """

        let seenRequests = LockedBox<[String]>([])
        let queue = MockTransportQueue(handlers: [
            { req in (Data(turn1.utf8), Self.okHTTPResponse(url: req.url!)) },
            { req in (Data(turn2Premature.utf8), Self.okHTTPResponse(url: req.url!)) },
            { req in
                if let body = req.httpBody, let str = String(data: body, encoding: .utf8) {
                    seenRequests.withLock { $0.append(str) }
                }
                return (Data(turn3Verify.utf8), Self.okHTTPResponse(url: req.url!))
            },
            { req in (Data(turn4Final.utf8), Self.okHTTPResponse(url: req.url!)) }
        ])

        let observedLiveStatuses = LockedBox<[String]>([])
        let client = OllamaClient { try queue.next(for: $0) }
        let runner = AgentRunner(
            client: client,
            toolExecutor: { name, _ in
                let status = await MainActor.run { MorphSandboxBrowser.shared.liveStatusText }
                observedLiveStatuses.withLock { $0.append(status) }
                if name == "noca_file_write" {
                    return AgentToolResult(success: true, output: "Wrote 5 bytes to note.txt")
                }
                return AgentToolResult(success: true, output: "hello")
            }
        )
        runner.selectedModel = "muse-local"

        await runner.submit(goal: "Write hello to note.txt").value

        XCTAssertNil(runner.errorMessage)
        XCTAssertEqual(runner.finalAnswer, "Verified note.txt contains hello.")
        XCTAssertEqual(runner.steps.count, 2)
        XCTAssertTrue(runner.steps[0].verified, "Mutating step must be marked verified after post-mutation observation")
        XCTAssertTrue(runner.steps[1].verified, "Verification step must be marked verified")
        XCTAssertEqual(runner.steps[0].summary, "Write note.txt", "formatStepSummary must omit redundant NOCA prefix")
        XCTAssertEqual(runner.steps[1].summary, "Read note.txt")
        XCTAssertTrue(seenRequests.value.first?.contains("Unverified mutation pending") == true)
        XCTAssertEqual(observedLiveStatuses.value, ["Write note.txt", "Read note.txt"])
        XCTAssertEqual(MorphSandboxBrowser.shared.liveStatusText, "", "liveStatusText must clear when run completes")

        // Verify AgentRunner.clear() clears MorphSandboxBrowser preview state
        MorphSandboxBrowser.shared.liveStatusText = "Residual status"
        runner.clear()
        XCTAssertEqual(MorphSandboxBrowser.shared.liveStatusText, "")
        XCTAssertNil(MorphSandboxBrowser.shared.lastSnapshotImage)
    }

    func testModelRouterAndSystemPromptPrioritizeMuseAndNOCAVirtualComputer() {
        let models = [
            "gemma4:12b",
            "qwen3.8:27b",
            "anthropic-local/hf:meta-models/Muse-Glimmer-1.5-30B-GGUF/Muse-Glimmer-1.5-30B-INT4-Q4_K.gguf"
        ]
        XCTAssertEqual(
            ModelRouter.selectModel(for: "browse", availableModels: models, preferredMuseModel: nil),
            models[2]
        )
        XCTAssertEqual(
            ModelRouter.selectModel(for: "browse", availableModels: ["custom-muse-model", "gemma4:12b"], preferredMuseModel: "custom-muse-model"),
            "custom-muse-model"
        )
        XCTAssertEqual(
            AgentRunner.choosePreferredModel(current: "", available: models, preferredMuseModel: nil),
            models[2]
        )

        let prompt = AgentRunner.systemPrompt(allowUserDesktop: false)
        XCTAssertTrue(prompt.contains("running locally on your Mac"))
        XCTAssertFalse(prompt.contains("running via Ollama"))
        XCTAssertFalse(prompt.contains("Muse"))
        XCTAssertFalse(prompt.contains("Magnitude"))
        XCTAssertFalse(prompt.contains("Google OAuth"))
        XCTAssertFalse(prompt.contains("find_files"))
        XCTAssertTrue(prompt.contains("noca_open"))
        XCTAssertTrue(prompt.contains("noca_observe"))
        XCTAssertTrue(prompt.contains("noca_terminal"))
        XCTAssertTrue(prompt.contains("run_shell"))
        XCTAssertTrue(prompt.contains("read_screen_vision"))
        XCTAssertTrue(prompt.contains("get_screen_context"))
        XCTAssertTrue(prompt.contains("~/.morph/node"))
        XCTAssertFalse(prompt.contains("~/.morph/sandbox"))
        XCTAssertFalse(prompt.contains("target=\"desktop\""))

        let fullPrompt = AgentRunner.systemPrompt(allowUserDesktop: true)
        XCTAssertTrue(fullPrompt.contains("open_app"))
        XCTAssertTrue(fullPrompt.contains("run_shell"))
        XCTAssertTrue(fullPrompt.contains("read_screen_vision"))
        XCTAssertTrue(fullPrompt.contains("noca_open"))
        XCTAssertTrue(fullPrompt.contains("noca_terminal"))
        XCTAssertFalse(fullPrompt.contains("Muse"))
        XCTAssertFalse(fullPrompt.contains("Magnitude"))
        XCTAssertFalse(fullPrompt.contains("Google OAuth"))
    }

    func testMultiToolIdenticalCallNudgePreservesAnthropicRoleAlternation() async throws {
        let turn1 = #"{"model":"muse-local","stop_reason":"tool_use","content":[{"type":"tool_use","id":"call_1","name":"noca_file_read","input":{"path":"a.txt"}}]}"#
        let turn2Batch = #"{"model":"muse-local","stop_reason":"tool_use","content":[{"type":"tool_use","id":"call_2","name":"noca_file_read","input":{"path":"a.txt"}},{"type":"tool_use","id":"call_3","name":"noca_file_list","input":{"path":"."}}]}"#
        let turn3Final = #"{"model":"muse-local","stop_reason":"end_turn","content":[{"type":"text","text":"Concluded after nudge."}]}"#

        let capturedTurn3Messages = LockedBox<[[String: Any]]>([])
        let callIndex = LockedBox<Int>(0)
        let backend = MuseBackend(
            baseURL: URL(string: "http://127.0.0.1:10100")!,
            defaultModel: "muse-local",
            transport: { request in
                let idx = callIndex.withLock { c -> Int in
                    c += 1
                    return c
                }
                if idx == 3,
                   let body = request.httpBody,
                   let json = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
                   let msgs = json["messages"] as? [[String: Any]] {
                    capturedTurn3Messages.withLock { $0 = msgs }
                }
                let reply: String
                switch idx {
                case 1: reply = turn1
                case 2: reply = turn2Batch
                default: reply = turn3Final
                }
                return (Data(reply.utf8), Self.okHTTPResponse(url: request.url!))
            }
        )

        let runner = AgentRunner(
            toolExecutor: { name, _ in
                AgentToolResult(success: true, output: "ok:\(name)")
            },
            backend: backend
        )
        runner.selectedModel = "muse-local"

        await runner.submit(goal: "Read a.txt").value

        XCTAssertNil(runner.errorMessage)
        XCTAssertEqual(runner.finalAnswer, "Concluded after nudge.")

        let msgs = capturedTurn3Messages.value
        XCTAssertGreaterThanOrEqual(msgs.count, 3, "Expected turn 3 request messages to be captured")
        if msgs.count >= 2 {
            for i in 1..<msgs.count {
                let prevRole = msgs[i - 1]["role"] as? String
                let currRole = msgs[i]["role"] as? String
                XCTAssertNotEqual(prevRole, currRole, "Anthropic messages must strictly alternate roles (index \(i - 1) & \(i) both \(currRole ?? "nil"))")
            }
        }

        let lastUser = msgs.last
        XCTAssertEqual(lastUser?["role"] as? String, "user")
        let blocks = lastUser?["content"] as? [[String: Any]] ?? []
        let blockTypes = blocks.compactMap { $0["type"] as? String }
        XCTAssertEqual(blockTypes, ["tool_result", "tool_result", "text"])
        let nudgeText = blocks.last?["text"] as? String ?? ""
        XCTAssertTrue(nudgeText.contains("identical arguments"), "Expected identical-call nudge text, got: \(nudgeText)")
    }

    func testToolResultImagesForwardedToBackendAndOldScreenshotsTrimmed() async {
        // 1. Verify trimConversationIfNeeded keeps at most the latest 2 messages with images.
        var history: [OllamaChatMessage] = [
            OllamaChatMessage(role: "system", content: "sys"),
            OllamaChatMessage(role: "user", content: "goal"),
            OllamaChatMessage(role: "tool", content: "snap1", images: ["iVBORw0KGgoAAA1"], toolName: "noca_snapshot"),
            OllamaChatMessage(role: "tool", content: "snap2", images: ["iVBORw0KGgoAAA2"], toolName: "noca_snapshot"),
            OllamaChatMessage(role: "tool", content: "snap3", images: ["iVBORw0KGgoAAA3"], toolName: "noca_snapshot")
        ]
        AgentRunner.trimConversationIfNeeded(&history, maxMessages: 28)
        XCTAssertNil(history[2].images, "Oldest screenshot should be stripped to avoid context bloat")
        XCTAssertEqual(history[3].images, ["iVBORw0KGgoAAA2"])
        XCTAssertEqual(history[4].images, ["iVBORw0KGgoAAA3"])

        // 2. Verify AgentRunner forwards AgentToolResult.images into MuseBackend tool_result image blocks.
        let turnBox = LockedBox(0)
        let sawImageBlock = LockedBox(false)
        let backend = MuseBackend(
            baseURL: URL(string: "http://127.0.0.1:10100/inference")!,
            defaultModel: "muse-local",
            transport: { request in
                if request.url?.path.hasSuffix("/v1/models") == true {
                    let body = #"{"data":[{"id":"muse-local"}]}"#
                    return (Data(body.utf8), Self.okHTTPResponse(url: request.url!))
                }
                let turn = turnBox.withLock { c -> Int in c += 1; return c }
                if turn == 2,
                   let data = request.httpBody,
                   let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                   let msgs = json["messages"] as? [[String: Any]],
                   let lastUser = msgs.last,
                   let blocks = lastUser["content"] as? [[String: Any]],
                   let toolResult = blocks.first(where: { ($0["type"] as? String) == "tool_result" }),
                   let trContent = toolResult["content"] as? [[String: Any]],
                   trContent.contains(where: { ($0["type"] as? String) == "image" }) {
                    sawImageBlock.withLock { $0 = true }
                }

                let reply: String
                if turn == 1 {
                    reply = #"{"id":"m1","model":"muse-local","content":[{"type":"tool_use","id":"tu1","name":"noca_snapshot","input":{}}],"stop_reason":"tool_use"}"#
                } else {
                    reply = #"{"id":"m2","model":"muse-local","content":[{"type":"text","text":"Saw screenshot."}],"stop_reason":"end_turn"}"#
                }
                return (Data(reply.utf8), Self.okHTTPResponse(url: request.url!))
            }
        )

        let runner = AgentRunner(
            toolExecutor: { _, _ in
                AgentToolResult(
                    success: true,
                    output: "Captured snapshot",
                    images: ["/9j/4AAQSkZJRgABAQAAAQABAAD/2wBDAAgGBgcGBQgHBwcJCQgKDBQNDAsLDBkSEw8UHRofHh0a"]
                )
            },
            backend: backend
        )
        runner.selectedModel = "muse-local"

        await runner.submit(goal: "Check visual layout").value
        XCTAssertTrue(sawImageBlock.value, "AgentToolResult.images must be forwarded into Anthropic tool_result image blocks")
        XCTAssertEqual(runner.finalAnswer, "Saw screenshot.")
    }

    func testAgentRunnerPausesOnSignInWallAndResumesAutonomously() async {
        let turnBox = LockedBox(0)
        let sawResumeMessage = LockedBox(false)
        let backend = MuseBackend(
            baseURL: URL(string: "http://127.0.0.1:10100/inference")!,
            defaultModel: "muse-local",
            transport: { request in
                if request.url?.path.hasSuffix("/v1/models") == true {
                    let body = #"{"data":[{"id":"muse-local"}]}"#
                    return (Data(body.utf8), Self.okHTTPResponse(url: request.url!))
                }
                let turn = turnBox.withLock { c -> Int in c += 1; return c }
                if turn == 2,
                   let data = request.httpBody,
                   let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                   let msgs = json["messages"] as? [[String: Any]],
                   let raw = try? JSONSerialization.data(withJSONObject: msgs),
                   let str = String(data: raw, encoding: .utf8),
                   str.contains("completed sign-in") {
                    sawResumeMessage.withLock { $0 = true }
                }

                let reply: String
                if turn == 1 {
                    reply = #"{"id":"m1","model":"muse-local","content":[{"type":"tool_use","id":"tu1","name":"noca_open","input":{"url":"https://mail.google.com"}}],"stop_reason":"tool_use"}"#
                } else {
                    reply = #"{"id":"m2","model":"muse-local","content":[{"type":"text","text":"Continued after sign-in."}],"stop_reason":"end_turn"}"#
                }
                return (Data(reply.utf8), Self.okHTTPResponse(url: request.url!))
            }
        )

        let runner = AgentRunner(
            toolExecutor: { _, _ in
                AgentToolResult(
                    success: true,
                    output: "[observation_id: obs-1]\n[NEEDS_SIGN_IN] User sign-in required.\nTitle: Sign in\nURL: https://accounts.google.com/v3/signin"
                )
            },
            backend: backend
        )
        runner.selectedModel = "muse-local"

        let task = runner.submit(goal: "Open Gmail and check inbox")
        for _ in 0..<50 {
            if runner.isAwaitingSignIn { break }
            try? await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertTrue(runner.isAwaitingSignIn, "Runner must pause with isAwaitingSignIn == true on NEEDS_SIGN_IN")

        runner.resumeAfterSignIn()
        await task.value

        XCTAssertFalse(runner.isAwaitingSignIn)
        XCTAssertTrue(sawResumeMessage.value, "Resuming after sign-in must inject fresh authenticated observation")
        XCTAssertEqual(runner.finalAnswer, "Continued after sign-in.")
    }

    func testAgentRunnerCancelUnblocksSignInPauseCleanly() async {
        let backend = MuseBackend(
            baseURL: URL(string: "http://127.0.0.1:10100/inference")!,
            defaultModel: "muse-local",
            transport: { request in
                if request.url?.path.hasSuffix("/v1/models") == true {
                    let body = #"{"data":[{"id":"muse-local"}]}"#
                    return (Data(body.utf8), Self.okHTTPResponse(url: request.url!))
                }
                let reply = #"{"id":"m1","model":"muse-local","content":[{"type":"tool_use","id":"tu1","name":"noca_open","input":{"url":"https://accounts.google.com"}}],"stop_reason":"tool_use"}"#
                return (Data(reply.utf8), Self.okHTTPResponse(url: request.url!))
            }
        )

        let runner = AgentRunner(
            toolExecutor: { _, _ in
                AgentToolResult(success: true, output: "[observation_id: obs-1]\n[NEEDS_SIGN_IN] User sign-in required.")
            },
            backend: backend
        )
        runner.selectedModel = "muse-local"

        let task = runner.submit(goal: "Open Gmail")
        for _ in 0..<50 {
            if runner.isAwaitingSignIn { break }
            try? await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertTrue(runner.isAwaitingSignIn)

        runner.cancel()
        await task.value

        XCTAssertFalse(runner.isAwaitingSignIn)
        XCTAssertFalse(runner.isRunning)
    }

    func testAgentRunnerKeepsSystemPromptStaticAndPrependsMemoryToUserMessage() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("morph-kv-cache-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = SecondBrainStore(directoryURL: tempDir)
        store.remember(
            topic: "deploy_branch",
            content: "Always deploy from main branch.",
            tags: ["deploy", "git"],
            kind: .preference
        )

        let capturedSystem = LockedBox<String?>(nil)
        let capturedUser = LockedBox<String?>(nil)
        let backend = MuseBackend(
            baseURL: URL(string: "http://127.0.0.1:10100/inference")!,
            defaultModel: "muse-local",
            transport: { request in
                if let body = request.httpBody,
                   let json = try? JSONSerialization.jsonObject(with: body) as? [String: Any] {
                    capturedSystem.withLock { $0 = json["system"] as? String }
                    if let msgs = json["messages"] as? [[String: Any]],
                       let firstUser = msgs.first(where: { ($0["role"] as? String) == "user" }) {
                        capturedUser.withLock { $0 = firstUser["content"] as? String }
                    }
                }
                let reply = #"{"id":"m1","model":"muse-local","content":[{"type":"text","text":"Use main."}],"stop_reason":"end_turn"}"#
                return (Data(reply.utf8), Self.okHTTPResponse(url: request.url!))
            }
        )

        let runner = AgentRunner(brainStore: store, backend: backend)
        runner.selectedModel = "muse-local"
        await runner.submit(goal: "Which deploy branch should I use?").value

        XCTAssertEqual(capturedSystem.value, AgentRunner.systemPrompt(allowUserDesktop: false))
        XCTAssertTrue(capturedUser.value?.hasPrefix("[Context from memory]\n") == true)
        XCTAssertTrue(capturedUser.value?.contains("Always deploy from main branch.") == true)
        XCTAssertTrue(capturedUser.value?.contains("\n\nUser request: Which deploy branch should I use?") == true)
    }

    func testAgentRunnerCreditsPostMutationObservationIDWithoutExtraObserveTurn() async {
        let turnCount = LockedBox(0)
        let backend = MuseBackend(
            baseURL: URL(string: "http://127.0.0.1:10100/inference")!,
            defaultModel: "muse-local",
            transport: { request in
                let turn = turnCount.withLock { value -> Int in
                    value += 1
                    return value
                }
                let reply: String
                if turn == 1 {
                    reply = #"{"id":"m1","model":"muse-local","content":[{"type":"tool_use","id":"tu1","name":"noca_click","input":{"selector":"[0]"}}],"stop_reason":"tool_use"}"#
                } else {
                    reply = #"{"id":"m2","model":"muse-local","content":[{"type":"text","text":"Clicked Submit and saw confirmation."}],"stop_reason":"end_turn"}"#
                }
                return (Data(reply.utf8), Self.okHTTPResponse(url: request.url!))
            }
        )

        let runner = AgentRunner(
            toolExecutor: { _, _ in
                AgentToolResult(
                    success: true,
                    output: "[observation_id: obs-2]\nClicked [0]\nURL: https://example.com/done\nElements:\n[1] text \"Confirmed\""
                )
            },
            backend: backend
        )
        runner.selectedModel = "muse-local"
        await runner.submit(goal: "Click Submit").value

        XCTAssertEqual(turnCount.value, 2, "Should not force an extra noca_observe verification turn when noca_click already returned [observation_id: obs-2]")
        XCTAssertEqual(runner.finalAnswer, "Clicked Submit and saw confirmation.")
        XCTAssertEqual(runner.steps.count, 1)
        XCTAssertTrue(runner.steps[0].verified)
    }
}

private final class LockedBox<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: Value

    init(_ initial: Value) {
        self.storage = initial
    }

    var value: Value {
        lock.lock()
        defer { lock.unlock() }
        return storage
    }

    func withLock<R>(_ body: (inout Value) -> R) -> R {
        lock.lock()
        defer { lock.unlock() }
        return body(&storage)
    }
}
