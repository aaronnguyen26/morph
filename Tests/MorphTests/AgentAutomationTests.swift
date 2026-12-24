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
        // Default toolset must exclude foreground desktop-hijacking / user-browser tools
        let defaultTools = AgentToolRegistry.ollamaTools()
        let defaultNames = Set(defaultTools.map(\.function.name))

        let expectedSandbox: Set<String> = [
            "compose_email",
            "run_shell",
            "clipboard_read",
            "clipboard_write",
            "get_screen_context",
            "read_screen_vision",
            "browser_open",
            "browser_read",
            "browser_click",
            "browser_type",
            "browser_scroll",
            "browser_back",
            "browser_press_key",
            "browser_wait",
            "browser_snapshot",
            "browser_history",
            "browser_bookmarks",
            "calendar_list",
            "calendar_create",
            "reminders_list",
            "reminders_create",
            "gmail_search",
            "gmail_read",
            "drive_search",
            "ext_list_tabs",
            "ext_open_tab",
            "ext_read_tab",
            "ext_click",
            "ext_type",
            "ext_close_tab",
            "notes_search",
            "notes_create",
            "contacts_search",
            "read_browser_page",
            "brain_remember",
            "brain_recall",
            "brain_list",
            "brain_forget",
            "find_files",
            "delegate_subtask"
        ]
        XCTAssertEqual(defaultNames, expectedSandbox)
        XCTAssertEqual(AgentToolRegistry.ollamaToolDefinitions().count, expectedSandbox.count)
        XCTAssertTrue(defaultNames.isDisjoint(with: AgentToolRegistry.userDesktopToolNames))

        // Explicit UserDesktop opt-in includes all tools
        let fullNames = Set(AgentToolRegistry.ollamaTools(includeUserDesktop: true).map(\.function.name))
        XCTAssertEqual(fullNames, expectedSandbox.union(AgentToolRegistry.userDesktopToolNames))
        XCTAssertEqual(
            AgentToolRegistry.ollamaToolDefinitions(includeUserDesktop: true).count,
            expectedSandbox.union(AgentToolRegistry.userDesktopToolNames).count
        )
    }

    func testDefaultToolsetBlocksUserDesktopToolsAndRoutesBrowserToSandbox() async {
        // Executing any foreground desktop-hijacking or main-browser tool without explicit allowUserDesktop must fail cleanly
        for blockedTool in [
            "mouse_move", "mouse_click", "mouse_drag", "scroll", "type_text", "press_key", "open_app", "inspect_ui_elements",
            "open_url", "main_browser_click", "main_browser_type"
        ] {
            let res = await AgentToolRegistry.execute(toolName: blockedTool, arguments: [:] as [String: JSONValue])
            XCTAssertFalse(res.success, "\(blockedTool) must be blocked by default")
            XCTAssertTrue(res.output.contains("isolated sandbox mode"), "\(blockedTool) output: \(res.output)")
        }

        // AgentRunner with default settings strips UserDesktop tools from Ollama request and blocks hallucinated calls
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
        let sandboxBrowserOpen = """
        {
          "model": "qwen3.8:27b",
          "message": {
            "role": "assistant",
            "content": "",
            "tool_calls": [
              { "function": { "name": "browser_open", "arguments": { "url": "https://example.com" } } }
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
            "content": "Checked website in MorphSandboxBrowser."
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
            { req in (Data(sandboxBrowserOpen.utf8), Self.okHTTPResponse(url: req.url!)) },
            { req in (Data(finalJSON.utf8), Self.okHTTPResponse(url: req.url!)) }
        ])

        let client = OllamaClient { try queue.next(for: $0) }
        let executedTools = StringArrayBox()
        let runner = AgentRunner(
            client: client,
            toolExecutor: { name, _ in
                executedTools.append(name)
                return AgentToolResult(success: true, output: "sandbox:\(name)")
            }
        )
        runner.selectedModel = "qwen3.8:27b"

        let task = runner.submit(goal: "open a browser and go to example.com")
        await task.value

        XCTAssertTrue(Set(capturedToolNames.all).isDisjoint(with: AgentToolRegistry.userDesktopToolNames))
        XCTAssertTrue(capturedToolNames.all.contains("browser_open"))
        XCTAssertTrue(capturedToolNames.all.contains("browser_history"))
        XCTAssertTrue(capturedToolNames.all.contains("browser_bookmarks"))
        XCTAssertTrue(capturedToolNames.all.contains("read_browser_page"))
        XCTAssertFalse(capturedToolNames.all.contains("open_url"))
        XCTAssertFalse(capturedToolNames.all.contains("main_browser_click"))
        XCTAssertFalse(capturedToolNames.all.contains("main_browser_type"))
        XCTAssertEqual(executedTools.all, ["browser_open"])
        XCTAssertEqual(runner.steps.count, 2)
        XCTAssertEqual(runner.steps[0].toolName, "mouse_click")
        XCTAssertEqual(runner.steps[0].status, .failed)
        XCTAssertEqual(runner.steps[1].toolName, "browser_open")
        XCTAssertEqual(runner.steps[1].status, .succeeded)
        XCTAssertEqual(runner.finalAnswer, "Checked website in MorphSandboxBrowser.")
    }

    func testIsIrreversibleSafetyGate() {
        // Destructive shell commands must be flagged
        XCTAssertNotNil(AgentToolRegistry.isIrreversible(toolName: "run_shell", arguments: ["command": .string("rm -rf /tmp/morph_test")]))
        XCTAssertNotNil(AgentToolRegistry.isIrreversible(toolName: "run_shell", arguments: ["command": .string("sudo dscacheutil -flushcache")]))
        XCTAssertNotNil(AgentToolRegistry.isIrreversible(toolName: "run_shell", arguments: ["command": .string("shutdown -h now")]))

        // Sending email immediately must be flagged
        XCTAssertNotNil(AgentToolRegistry.isIrreversible(
            toolName: "compose_email",
            arguments: ["to": .string("a@example.com"), "subject": .string("Hi"), "body": .string("Test"), "send": .bool(true)]
        ))

        // Foreground UserDesktop cursor/keyboard/app/main-browser tools must always be gated behind explicit approval
        XCTAssertNotNil(AgentToolRegistry.isIrreversible(toolName: "mouse_click", arguments: ["x": .double(100), "y": .double(100)]))
        XCTAssertNotNil(AgentToolRegistry.isIrreversible(toolName: "open_app", arguments: ["name": .string("Safari")]))
        XCTAssertNotNil(AgentToolRegistry.isIrreversible(toolName: "open_url", arguments: ["url": .string("https://example.com")]))
        XCTAssertNotNil(AgentToolRegistry.isIrreversible(toolName: "main_browser_click", arguments: ["target": .string("Inbox")]))
        XCTAssertNotNil(AgentToolRegistry.isIrreversible(toolName: "main_browser_type", arguments: ["selector": .string("input"), "text": .string("hi")]))

        // Safe read-only / isolated sandbox / draft actions must NOT be flagged
        XCTAssertNil(AgentToolRegistry.isIrreversible(toolName: "run_shell", arguments: ["command": .string("ls -la")]))
        XCTAssertNil(AgentToolRegistry.isIrreversible(toolName: "browser_open", arguments: ["url": .string("https://example.com")]))
        XCTAssertNil(AgentToolRegistry.isIrreversible(toolName: "browser_read", arguments: [:]))
        XCTAssertNil(AgentToolRegistry.isIrreversible(toolName: "browser_history", arguments: [:]))
        XCTAssertNil(AgentToolRegistry.isIrreversible(toolName: "browser_bookmarks", arguments: [:]))
        XCTAssertNil(AgentToolRegistry.isIrreversible(toolName: "calendar_list", arguments: [:]))
        XCTAssertNil(AgentToolRegistry.isIrreversible(toolName: "calendar_create", arguments: ["title": .string("Sync"), "start_iso": .string("2026-12-16T10:00:00Z"), "end_iso": .string("2026-12-16T11:00:00Z")]))
        XCTAssertNil(AgentToolRegistry.isIrreversible(toolName: "reminders_list", arguments: [:]))
        XCTAssertNil(AgentToolRegistry.isIrreversible(toolName: "reminders_create", arguments: ["title": .string("Buy milk")]))
        XCTAssertNil(AgentToolRegistry.isIrreversible(toolName: "gmail_search", arguments: ["query": .string("invoice")]))
        XCTAssertNil(AgentToolRegistry.isIrreversible(toolName: "gmail_read", arguments: ["id": .string("msg-1")]))
        XCTAssertNil(AgentToolRegistry.isIrreversible(toolName: "drive_search", arguments: ["query": .string("roadmap")]))
        XCTAssertNil(AgentToolRegistry.isIrreversible(toolName: "ext_list_tabs", arguments: [:]))
        XCTAssertNil(AgentToolRegistry.isIrreversible(toolName: "ext_open_tab", arguments: ["url": .string("https://mail.google.com")]))
        XCTAssertNil(AgentToolRegistry.isIrreversible(toolName: "ext_read_tab", arguments: [:]))
        XCTAssertNil(AgentToolRegistry.isIrreversible(toolName: "ext_click", arguments: ["tab_id": .int(1), "target": .string("button")]))
        XCTAssertNil(AgentToolRegistry.isIrreversible(toolName: "ext_type", arguments: ["tab_id": .int(1), "selector": .string("input"), "text": .string("hi")]))
        XCTAssertNil(AgentToolRegistry.isIrreversible(toolName: "ext_close_tab", arguments: ["tab_id": .int(1)]))
        XCTAssertNil(AgentToolRegistry.isIrreversible(toolName: "notes_search", arguments: ["query": .string("meeting")]))
        XCTAssertNil(AgentToolRegistry.isIrreversible(toolName: "notes_create", arguments: ["title": .string("Todo"), "body": .string("Buy milk")]))
        XCTAssertNil(AgentToolRegistry.isIrreversible(toolName: "contacts_search", arguments: ["query": .string("Alice")]))
        XCTAssertNil(AgentToolRegistry.isIrreversible(toolName: "read_browser_page", arguments: [:]))
        XCTAssertNil(AgentToolRegistry.isIrreversible(
            toolName: "compose_email",
            arguments: ["to": .string("a@example.com"), "subject": .string("Draft"), "body": .string("Hello"), "send": .bool(false)]
        ))
        XCTAssertNil(AgentToolRegistry.isIrreversible(
            toolName: "compose_email",
            arguments: ["to": .string("a@example.com"), "subject": .string("Draft"), "body": .string("Hello")]
        ))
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
        XCTAssertEqual(runner.steps.count, 4)
        XCTAssertTrue(runner.finalAnswer?.contains("browser_read") == true)
        XCTAssertTrue(recorder.all.last?.contains("4 times consecutively") == true)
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
        XCTAssertTrue(permErr.contains("CDHash"))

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

        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("morph_sandbox_test_\(UUID().uuidString)", isDirectory: true)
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
        let contextRes = await AgentToolRegistry.execute(toolName: "get_screen_context", arguments: [:])
        XCTAssertTrue(contextRes.success, contextRes.output)
        XCTAssertTrue(contextRes.output.contains("screen_capture_trusted: false"))

        let blockedInspectRes = await AgentToolRegistry.execute(
            toolName: "inspect_ui_elements",
            arguments: ["app_name": .string("Photos")]
        )
        XCTAssertFalse(blockedInspectRes.success, blockedInspectRes.output)

        let inspectRes = await AgentToolRegistry.execute(
            toolName: "inspect_ui_elements",
            arguments: ["app_name": .string("Photos")],
            allowUserDesktop: true
        )
        XCTAssertTrue(inspectRes.success, inspectRes.output)
        XCTAssertTrue(inspectRes.output.contains("Photos"))

        let visionRes = await AgentToolRegistry.execute(
            toolName: "read_screen_vision",
            arguments: ["question": .string("Describe the latest picture")]
        )
        XCTAssertTrue(visionRes.success, visionRes.output)
        XCTAssertTrue(visionRes.output.contains("Describe the latest picture"))
        XCTAssertTrue(visionRes.output.contains("mode: fast"))

        let explicitVisionRes = await AgentToolRegistry.execute(
            toolName: "read_screen_vision",
            arguments: [
                "question": .string("Describe the photo"),
                "include_vision": .bool(true)
            ]
        )
        XCTAssertTrue(explicitVisionRes.success, explicitVisionRes.output)
        XCTAssertTrue(explicitVisionRes.output.contains("mode: vision"))

        let modeVisionRes = await AgentToolRegistry.execute(
            toolName: "read_screen_vision",
            arguments: [
                "question": .string("Inspect layout"),
                "mode": .string("vision")
            ]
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
        let defaultTools = Dictionary(uniqueKeysWithValues: AgentToolRegistry.ollamaTools().map { ($0.function.name, $0.function.description) })
        XCTAssertNil(defaultTools["open_url"])
        XCTAssertTrue(defaultTools["read_browser_page"]?.contains("Strictly read-only") == true)
        XCTAssertNil(defaultTools["main_browser_click"])
        XCTAssertNil(defaultTools["main_browser_type"])
        XCTAssertTrue(defaultTools["browser_open"]?.contains("MorphSandboxBrowser") == true)
        XCTAssertTrue(defaultTools["browser_read"]?.contains("MorphSandboxBrowser") == true)
        XCTAssertTrue(defaultTools["browser_history"]?.contains("browser history") == true)
        XCTAssertTrue(defaultTools["browser_bookmarks"]?.contains("browser bookmarks") == true)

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

        let tempHTML = FileManager.default.temporaryDirectory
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

    func testMorphBrowserDataBridgeReadsHistoryAndBookmarksSafely() throws {
        let fm = FileManager.default
        let tempRoot = fm.temporaryDirectory.appendingPathComponent("morph-browser-bridge-test-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tempRoot) }

        let polarRoot = tempRoot.appendingPathComponent("com.polar.browser.host", isDirectory: true)
        let defaultDir = polarRoot.appendingPathComponent("Default", isDirectory: true)
        let workDir = polarRoot.appendingPathComponent("Profile 4", isDirectory: true)
        try fm.createDirectory(at: defaultDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: workDir, withIntermediateDirectories: true)

        let localState: [String: Any] = [
            "profile": [
                "last_active_profiles": ["Default", "Profile 4"],
                "info_cache": [
                    "Default": ["name": "Personal"],
                    "Profile 4": ["name": "Work"]
                ]
            ]
        ]
        let localStateData = try JSONSerialization.data(withJSONObject: localState)
        try localStateData.write(to: polarRoot.appendingPathComponent("Local State"))

        // Create SQLite History DB in Default profile
        let historyURL = defaultDir.appendingPathComponent("History")
        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open(historyURL.path, &db), SQLITE_OK)
        defer { if let db { sqlite3_close(db) } }

        let createSQL = "CREATE TABLE urls (id INTEGER PRIMARY KEY, url TEXT, title TEXT, visit_count INTEGER, last_visit_time INTEGER);"
        XCTAssertEqual(sqlite3_exec(db, createSQL, nil, nil, nil), SQLITE_OK)
        let insertSQL = """
        INSERT INTO urls (url, title, visit_count, last_visit_time) VALUES
        ('https://mail.google.com/mail/u/0/#inbox', 'Inbox - Gmail', 12, 13380000000000000),
        ('https://github.com/aaron/morph', 'Morph Repo', 5, 13379000000000000);
        """
        XCTAssertEqual(sqlite3_exec(db, insertSQL, nil, nil, nil), SQLITE_OK)

        // Create Bookmarks JSON in Default and AccountBookmarks in Profile 4
        let defaultBookmarks: [String: Any] = [
            "roots": [
                "bookmark_bar": [
                    "type": "folder",
                    "name": "Bookmarks Bar",
                    "children": [
                        ["type": "url", "name": "Gmail", "url": "https://mail.google.com"],
                        [
                            "type": "folder",
                            "name": "Dev",
                            "children": [
                                ["type": "url", "name": "Swift Docs", "url": "https://swift.org/documentation"]
                            ]
                        ]
                    ]
                ]
            ]
        ]
        try JSONSerialization.data(withJSONObject: defaultBookmarks)
            .write(to: defaultDir.appendingPathComponent("Bookmarks"))

        let workBookmarks: [String: Any] = [
            "roots": [
                "bookmark_bar": [
                    "type": "folder",
                    "name": "Bookmarks Bar",
                    "children": [
                        ["type": "url", "name": "Linear", "url": "https://linear.app"]
                    ]
                ]
            ]
        ]
        try JSONSerialization.data(withJSONObject: workBookmarks)
            .write(to: workDir.appendingPathComponent("AccountBookmarks"))

        let roots = [MorphBrowserDataBridge.BrowserDataRoot(browserName: "Polar", directoryURL: polarRoot)]
        let profiles = MorphBrowserDataBridge.discoverProfiles(roots: roots)
        XCTAssertEqual(profiles.map(\.displayName), ["Personal", "Work"])

        let allHistory = MorphBrowserDataBridge.readHistory(roots: roots)
        XCTAssertEqual(allHistory.count, 2)
        XCTAssertEqual(allHistory.first?.url, "https://mail.google.com/mail/u/0/#inbox")
        XCTAssertEqual(allHistory.first?.profileName, "Personal")
        XCTAssertNotNil(allHistory.first?.lastVisitDate)

        let gmailHistory = MorphBrowserDataBridge.readHistory(query: "gmail", roots: roots)
        XCTAssertEqual(gmailHistory.count, 1)
        XCTAssertEqual(gmailHistory.first?.title, "Inbox - Gmail")

        let allBookmarks = MorphBrowserDataBridge.readBookmarks(roots: roots)
        XCTAssertEqual(allBookmarks.count, 3)

        let devBookmarks = MorphBrowserDataBridge.readBookmarks(query: "swift", profile: "Personal", roots: roots)
        XCTAssertEqual(devBookmarks.count, 1)
        XCTAssertEqual(devBookmarks.first?.folderPath, "Bookmarks Bar/Dev")

        let historyToolOut = MorphBrowserDataBridge.formatHistoryToolResult(query: "morph", roots: roots)
        XCTAssertTrue(historyToolOut.success)
        XCTAssertTrue(historyToolOut.output.contains("https://github.com/aaron/morph"))

        let bookmarksToolOut = MorphBrowserDataBridge.formatBookmarksToolResult(profile: "Work", roots: roots)
        XCTAssertTrue(bookmarksToolOut.success)
        XCTAssertTrue(bookmarksToolOut.output.contains("https://linear.app"))
    }

    func testConnectorBackedToolsRespectConnectorsStoreToggles() async {
        // Ensure calendar, reminders, gmail, googleDrive are disabled
        for id in [ConnectorID.calendar, .reminders, .gmail, .googleDrive] {
            await ConnectorsStore.shared.setEnabled(id, enabled: false)
        }

        let gatedTools: [(String, [String: JSONValue])] = [
            ("calendar_list", [:]),
            ("calendar_create", ["title": .string("Sync"), "start_iso": .string("2026-12-16T10:00:00Z"), "end_iso": .string("2026-12-16T11:00:00Z")]),
            ("reminders_list", [:]),
            ("reminders_create", ["title": .string("Buy milk")]),
            ("gmail_search", ["query": .string("test")]),
            ("gmail_read", ["id": .string("123")]),
            ("drive_search", ["query": .string("notes")])
        ]

        for (toolName, args) in gatedTools {
            let result = await AgentToolRegistry.execute(toolName: toolName, arguments: args)
            XCTAssertFalse(result.success, "\(toolName) should fail when its connector is disabled")
            XCTAssertTrue(result.output.contains("Connectors & Settings (⌘,)"), "\(toolName) output: \(result.output)")
        }

        // Verify browserData, screenVision, browserExtension, and localMacData tools also respect ConnectorsStore toggles
        await ConnectorsStore.shared.setEnabled(.browserData, enabled: false)
        await ConnectorsStore.shared.setEnabled(.screenVision, enabled: false)
        await ConnectorsStore.shared.setEnabled(.browserExtension, enabled: false)
        await ConnectorsStore.shared.setEnabled(.localMacData, enabled: false)

        let zeroKeyGatedTools: [(String, [String: JSONValue])] = [
            ("browser_history", [:]),
            ("browser_bookmarks", [:]),
            ("read_screen_vision", [:]),
            ("ext_list_tabs", [:]),
            ("ext_open_tab", ["url": .string("https://example.com")]),
            ("ext_read_tab", [:]),
            ("ext_click", ["tab_id": .int(1), "target": .string("button")]),
            ("ext_type", ["tab_id": .int(1), "selector": .string("input"), "text": .string("hi")]),
            ("ext_close_tab", ["tab_id": .int(1)]),
            ("notes_search", ["query": .string("meeting")]),
            ("notes_create", ["title": .string("Test"), "body": .string("Body")]),
            ("contacts_search", ["query": .string("Alice")])
        ]

        for (toolName, args) in zeroKeyGatedTools {
            let result = await AgentToolRegistry.execute(toolName: toolName, arguments: args)
            XCTAssertFalse(result.success, "\(toolName) should fail when its connector is disabled")
            XCTAssertTrue(result.output.contains("Connectors & Settings (⌘,)"), "\(toolName) output: \(result.output)")
        }

        // Restore default enabled states for zero-key connectors
        await ConnectorsStore.shared.setEnabled(.browserData, enabled: true)
        await ConnectorsStore.shared.setEnabled(.screenVision, enabled: true)
        await ConnectorsStore.shared.setEnabled(.browserExtension, enabled: true)
        await ConnectorsStore.shared.setEnabled(.localMacData, enabled: true)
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

    func withLock(_ body: (inout Value) -> Void) {
        lock.lock()
        defer { lock.unlock() }
        body(&storage)
    }
}
