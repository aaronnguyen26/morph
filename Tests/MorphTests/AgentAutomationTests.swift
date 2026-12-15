import XCTest
import AppKit
import CoreGraphics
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

    private static func okHTTPResponse(url: URL) -> HTTPURLResponse {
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
        let tools = AgentToolRegistry.ollamaTools()
        let names = Set(tools.map(\.function.name))

        let expected: Set<String> = [
            "mouse_move",
            "mouse_click",
            "mouse_drag",
            "scroll",
            "type_text",
            "press_key",
            "open_app",
            "open_url",
            "compose_email",
            "run_shell",
            "clipboard_read",
            "clipboard_write",
            "get_screen_context"
        ]
        XCTAssertEqual(names, expected)
        XCTAssertEqual(AgentToolRegistry.ollamaToolDefinitions().count, expected.count)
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

        // Safe read-only / draft actions must NOT be flagged
        XCTAssertNil(AgentToolRegistry.isIrreversible(toolName: "run_shell", arguments: ["command": .string("ls -la")]))
        XCTAssertNil(AgentToolRegistry.isIrreversible(toolName: "open_url", arguments: ["url": .string("https://example.com")]))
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
        var executedOnDeny = false

        let denyRunner = AgentRunner(
            client: denyClient,
            toolDefinitionsProvider: { AgentToolRegistry.ollamaTools() },
            irreversibleChecker: { name, args in
                AgentToolRegistry.isIrreversible(toolName: name, arguments: args)
            },
            toolExecutor: { _, _ in
                executedOnDeny = true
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

        XCTAssertFalse(executedOnDeny)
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
}
