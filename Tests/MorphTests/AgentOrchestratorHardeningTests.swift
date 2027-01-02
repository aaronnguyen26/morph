import XCTest
@testable import morph

@MainActor
final class AgentOrchestratorHardeningTests: XCTestCase {

    // MARK: - Helpers

    private final class ScriptedBackend: LocalModelBackend, @unchecked Sendable {
        let kind: LocalModelBackendKind = .muse
        let displayName = "ScriptedMuse"
        let baseURLString = "http://127.0.0.1:0"

        private let lock = NSLock()
        private let turns: [@Sendable ([OllamaChatMessage]) -> OllamaChatResponse]
        private var turnIndex = 0
        private(set) var recordedMessages: [[OllamaChatMessage]] = []

        init(turns: [@Sendable ([OllamaChatMessage]) -> OllamaChatResponse]) {
            self.turns = turns
        }

        func listModels() async throws -> [String] {
            ["qwen3.8:27b"]
        }

        func chat(
            model: String,
            messages: [OllamaChatMessage],
            tools: [OllamaTool]?,
            think: Bool?
        ) async throws -> OllamaChatResponse {
            let handler: @Sendable ([OllamaChatMessage]) -> OllamaChatResponse = lock.withLock {
                recordedMessages.append(messages)
                let idx = min(turnIndex, max(0, turns.count - 1))
                turnIndex += 1
                return turns[idx]
            }
            return handler(messages)
        }
    }

    private final class FlagBox: @unchecked Sendable {
        private let lock = NSLock()
        private var _value = false
        var value: Bool {
            get { lock.withLock { _value } }
            set { lock.withLock { _value = newValue } }
        }
    }

    private final class Int32ArrayBox: @unchecked Sendable {
        private let lock = NSLock()
        private var items: [Int32] = []
        func append(_ item: Int32) {
            lock.withLock { items.append(item) }
        }
        func snapshot() -> [Int32] {
            lock.withLock { items }
        }
    }

    private final class URLArrayBox: @unchecked Sendable {
        private let lock = NSLock()
        private var items: [URL] = []
        func append(_ item: URL) {
            lock.withLock { items.append(item) }
        }
        func snapshot() -> [URL] {
            lock.withLock { items }
        }
    }

    nonisolated private static func toolCallResponse(_ name: String, _ args: [String: JSONValue]) -> OllamaChatResponse {
        OllamaChatResponse(
            model: "qwen3.8:27b",
            message: OllamaChatMessage(
                role: "assistant",
                content: "",
                toolCalls: [
                    OllamaToolCall(function: OllamaToolCallFunction(name: name, arguments: args))
                ]
            ),
            done: true
        )
    }

    nonisolated private static func finalResponse(_ content: String) -> OllamaChatResponse {
        OllamaChatResponse(
            model: "qwen3.8:27b",
            message: OllamaChatMessage(role: "assistant", content: content),
            done: true
        )
    }

    nonisolated private static func okHTTPResponse(url: URL) -> HTTPURLResponse {
        HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
    }

    // MARK: - 1. isReadOnlyShellCommand Command & Process Substitution

    func testIsReadOnlyShellCommandRejectsCommandAndProcessSubstitution() {
        XCTAssertFalse(AgentRunner.isReadOnlyShellCommand("echo $(id)"))
        XCTAssertFalse(AgentRunner.isReadOnlyShellCommand("echo `whoami`"))
        XCTAssertFalse(AgentRunner.isReadOnlyShellCommand("cat <(ls -la)"))
        XCTAssertFalse(AgentRunner.isReadOnlyShellCommand("cat >(tee /tmp/out)"))
        XCTAssertTrue(AgentRunner.isReadOnlyShellCommand("ls -la"))
        XCTAssertTrue(AgentRunner.isReadOnlyShellCommand("git status"))
    }

    // MARK: - 2. MorphLoopbackCallbackServer.errorHTML XSS

    func testMorphLoopbackCallbackServerEscapesErrorHTML() {
        let html = MorphLoopbackCallbackServer.errorHTML(#"<script>alert(1)</script> & "x" 'y'"#)
        XCTAssertFalse(html.contains("<script>"))
        XCTAssertTrue(html.contains("&lt;script&gt;alert(1)&lt;/script&gt; &amp; &quot;x&quot; &#39;y&#39;"))
    }

    // MARK: - 3. Clio Worker Does Not Clobber Parent Idle Shutdown Handler

    func testClioWorkerDoesNotClobberParentIdleShutdownHandler() async throws {
        let parentIdleFired = FlagBox()
        let probeCalls = FlagBox()
        let launcher = MuseLauncher(
            autoStartEnabled: true,
            binaryLocator: { URL(fileURLWithPath: "/bin/echo") },
            processSpawner: { _, _ in 42424 },
            processTerminator: { _ in },
            readinessProbe: {
                if !probeCalls.value {
                    probeCalls.value = true
                    return nil
                }
                return ["qwen3.8:27b"]
            },
            pollIntervalNanoseconds: 5_000_000,
            timeoutSeconds: 1.0,
            idleTimeoutSeconds: 0.05
        )
        await launcher.setOnIdleShutdown {
            parentIdleFired.value = true
        }
        let models = await launcher.ensureRunning()
        XCTAssertEqual(models, ["qwen3.8:27b"])

        let workerRunner = AgentRunner(
            launcher: launcher,
            registerIdleShutdownHandler: false
        )
        _ = workerRunner

        let delegateBackend = ScriptedBackend(turns: [
            { _ in
                Self.toolCallResponse("delegate_subtask", [
                    "role": .string("researcher"),
                    "goal": .string("Return ok")
                ])
            },
            { _ in Self.finalResponse("Worker done") },
            { _ in Self.finalResponse("Parent done") }
        ])

        let parentRunner = AgentRunner(
            maxSteps: 10,
            toolDefinitionsProvider: { AgentToolRegistry.ollamaTools() },
            irreversibleChecker: { _, _ in nil },
            toolExecutor: { _, _ in AgentToolResult(success: true, output: "ok") },
            backend: delegateBackend,
            launcher: launcher,
            registerIdleShutdownHandler: false
        )
        await parentRunner.refreshModels()
        await parentRunner.submit(goal: "Delegate a quick check").value

        await launcher.touchActivity { false }
        try await Task.sleep(nanoseconds: 150_000_000)

        XCTAssertTrue(parentIdleFired.value)
    }

    // MARK: - 4. ClioOrchestrator sanitizeWorkerID Collision Prevention

    func testSanitizeWorkerIDPreventsCollisions() {
        let dashID = ClioOrchestrator.sanitizeWorkerID("worker-1")
        let slashID = ClioOrchestrator.sanitizeWorkerID("worker/1")
        XCTAssertEqual(dashID, "worker-1")
        XCTAssertNotEqual(dashID, slashID)

        let traversalID = ClioOrchestrator.sanitizeWorkerID("../a")
        let plainID = ClioOrchestrator.sanitizeWorkerID("a")
        XCTAssertEqual(plainID, "a")
        XCTAssertNotEqual(traversalID, plainID)

        let dashesID = ClioOrchestrator.sanitizeWorkerID("---")
        let workerID = ClioOrchestrator.sanitizeWorkerID("worker")
        XCTAssertEqual(workerID, "worker")
        XCTAssertNotEqual(dashesID, workerID)

        let base = URL(fileURLWithPath: "/tmp/morph-test-node")
        XCTAssertNotEqual(
            ClioOrchestrator.workerNodeHome(workerID: "worker-1", baseNodeHome: base),
            ClioOrchestrator.workerNodeHome(workerID: "worker/1", baseNodeHome: base)
        )
    }

    // MARK: - 5. Oscillating 2-Tool Loop Detection

    func testOscillatingTwoToolLoopNudgedAndStopped() async {
        let twoStepCycle = [
            AgentRunner.ToolCallSignature(name: "noca_file_list", args: [:]),
            AgentRunner.ToolCallSignature(name: "noca_observe", args: [:]),
            AgentRunner.ToolCallSignature(name: "noca_file_list", args: [:]),
            AgentRunner.ToolCallSignature(name: "noca_observe", args: [:])
        ]
        let detected = AgentRunner.detectToolCallCycle(in: twoStepCycle)
        XCTAssertEqual(detected?.period, 2)
        XCTAssertEqual(detected?.repetitions, 2)

        let turns: [@Sendable ([OllamaChatMessage]) -> OllamaChatResponse] = [
            { _ in Self.toolCallResponse("noca_file_list", [:]) },
            { _ in Self.toolCallResponse("noca_observe", [:]) },
            { _ in Self.toolCallResponse("noca_file_list", [:]) },
            { _ in Self.toolCallResponse("noca_observe", [:]) },
            { _ in Self.toolCallResponse("noca_file_list", [:]) },
            { _ in Self.toolCallResponse("noca_observe", [:]) },
            { _ in Self.finalResponse("Should not reach") }
        ]

        let backend = ScriptedBackend(turns: turns)
        let runner = AgentRunner(
            maxSteps: 12,
            toolDefinitionsProvider: { AgentToolRegistry.ollamaTools() },
            irreversibleChecker: { _, _ in nil },
            toolExecutor: { name, _ in AgentToolResult(success: true, output: "ok:\(name)") },
            backend: backend,
            registerIdleShutdownHandler: false
        )
        await runner.refreshModels()
        await runner.submit(goal: "Oscillate").value

        XCTAssertEqual(runner.steps.count, 5)
        XCTAssertTrue(runner.finalAnswer?.contains("2-tool call cycle") == true)
        XCTAssertTrue(
            backend.recordedMessages.last?.contains(where: {
                $0.role == "user" && $0.content.contains("2-tool call cycle")
            }) == true
        )
    }

    // MARK: - 6. JSONValue.fromAny Overflow at 2^63

    func testJSONValueFromAnyDoesNotOverflowAtTwoTo63() throws {
        let twoTo63 = UInt64(Int.max) + 1
        let parsedUInt = JSONValue.fromAny(NSNumber(value: twoTo63))
        if case .int(let intVal) = parsedUInt {
            XCTFail("Expected .double for 2^63, got .int(\(intVal))")
        }

        let jsonData = Data(#"{"big": 9223372036854775808, "max": 9223372036854775807, "min": -9223372036854775808}"#.utf8)
        let rawObj = try JSONSerialization.jsonObject(with: jsonData)
        let jsonValue = JSONValue.fromAny(rawObj)
        guard case .object(let dict) = jsonValue else {
            return XCTFail("Expected object")
        }
        if case .int(let bigInt) = dict["big"] {
            XCTFail("9223372036854775808 overflowed to .int(\(bigInt))")
        }
        XCTAssertEqual(dict["max"], .int(Int.max))
        XCTAssertEqual(dict["min"], .int(Int.min))
    }

    // MARK: - 7. Gmail ID Path Traversal & Force-Unwrap

    func testGmailMessageIDValidationRejectsTraversalAndSkipsUnsafeIDs() async throws {
        XCTAssertFalse(MorphGoogleWorkspaceClient.isValidGmailMessageID("../etc/passwd"))
        XCTAssertFalse(MorphGoogleWorkspaceClient.isValidGmailMessageID("abc?format=full"))
        XCTAssertFalse(MorphGoogleWorkspaceClient.isValidGmailMessageID(""))
        XCTAssertTrue(MorphGoogleWorkspaceClient.isValidGmailMessageID("18f2a_b-c"))

        let requestedURLs = URLArrayBox()
        let client = MorphGoogleWorkspaceClient { request in
            let url = request.url!
            requestedURLs.append(url)
            if url.path.hasSuffix("/messages") {
                let body = Data(#"{"messages":[{"id":"../../users/me/settings"},{"id":"valid_msg-1"}]}"#.utf8)
                return (body, Self.okHTTPResponse(url: url))
            }
            let detail = Data(#"{"snippet":"hello","payload":{"headers":[{"name":"Subject","value":"Test"},{"name":"From","value":"a@b.com"}]}}"#.utf8)
            return (detail, Self.okHTTPResponse(url: url))
        }

        let summary = try await client.fetchGmailMessages(accessToken: "tok")
        XCTAssertTrue(summary.contains("Test"))
        let urls = requestedURLs.snapshot()
        XCTAssertEqual(urls.count, 2)
        XCTAssertFalse(urls.contains(where: { $0.absoluteString.contains("settings") }))
        XCTAssertTrue(urls.contains(where: { $0.path.hasSuffix("/messages/valid_msg-1") }))
    }

    // MARK: - 8. Drive Query Backslash Injection

    func testDriveQueryEscapesBackslashBeforeQuote() async throws {
        let escaped = MorphGoogleWorkspaceClient.escapeDriveQueryLiteral(#"foo\' or trashed = true"#)
        XCTAssertEqual(escaped, #"foo\\\' or trashed = true"#)

        let capturedQuery = URLArrayBox()
        let client = MorphGoogleWorkspaceClient { request in
            capturedQuery.append(request.url!)
            return (Data(#"{"files":[]}"#.utf8), Self.okHTTPResponse(url: request.url!))
        }

        _ = try await client.fetchDriveFiles(accessToken: "tok", query: #"foo\' or trashed = true"#)
        let url = try XCTUnwrap(capturedQuery.snapshot().first)
        let components = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false))
        let qValue = components.queryItems?.first(where: { $0.name == "q" })?.value
        XCTAssertEqual(qValue, #"name contains 'foo\\\' or trashed = true' and trashed = false"#)
    }

    // MARK: - 9. MorphSupabaseConfig projectRef Injection & Cleartext HTTP

    func testMorphSupabaseConfigRejectsProjectRefInjectionAndCleartextNonLoopbackHTTP() {
        let isolatedHome = URL(fileURLWithPath: "/tmp/morph-test-home-\(UUID().uuidString)")
        let injected = MorphSupabaseConfig.load(
            environment: [
                "MORPH_SUPABASE_PROJECT_REF": "evil.com#@",
                "MORPH_SUPABASE_ANON_KEY": "anon"
            ],
            homeDirectory: isolatedHome
        )
        XCTAssertNil(injected.url)

        let cleartextRemote = MorphSupabaseConfig.load(
            environment: [
                "MORPH_SUPABASE_URL": "http://example.com",
                "MORPH_SUPABASE_ANON_KEY": "anon"
            ],
            homeDirectory: isolatedHome
        )
        XCTAssertNil(cleartextRemote.url)

        let loopbackHTTP = MorphSupabaseConfig.load(
            environment: [
                "MORPH_SUPABASE_URL": "http://127.0.0.1:54321",
                "MORPH_SUPABASE_ANON_KEY": "anon"
            ],
            homeDirectory: isolatedHome
        )
        XCTAssertEqual(loopbackHTTP.url?.absoluteString, "http://127.0.0.1:54321")

        let validRef = MorphSupabaseConfig.load(
            environment: [
                "MORPH_SUPABASE_PROJECT_REF": "abc-123",
                "MORPH_SUPABASE_ANON_KEY": "anon"
            ],
            homeDirectory: isolatedHome
        )
        XCTAssertEqual(validRef.url?.absoluteString, "https://abc-123.supabase.co")
    }

    // MARK: - 10. MuseLauncher.ensureRunning() Cancellation

    func testMuseLauncherEnsureRunningReturnsNilImmediatelyOnCancellation() async throws {
        let terminatedPIDs = Int32ArrayBox()
        let launcher = MuseLauncher(
            autoStartEnabled: true,
            binaryLocator: { URL(fileURLWithPath: "/bin/echo") },
            processSpawner: { _, _ in 99999 },
            processTerminator: { pid in terminatedPIDs.append(pid) },
            readinessProbe: { nil },
            pollIntervalNanoseconds: 50_000_000,
            timeoutSeconds: 10.0
        )

        let start = Date()
        let task = Task<[String]?, Never> {
            await launcher.ensureRunning()
        }
        try await Task.sleep(nanoseconds: 30_000_000)
        task.cancel()
        let result = await task.value
        let elapsed = Date().timeIntervalSince(start)

        XCTAssertNil(result)
        XCTAssertLessThan(elapsed, 1.0)
        XCTAssertEqual(terminatedPIDs.snapshot(), [99999])
    }

    // MARK: - 11. MuseBackend.buildRequest Merges Consecutive User Messages

    func testMuseBackendBuildRequestMergesConsecutiveUserMessages() throws {
        var messages: [OllamaChatMessage] = [
            OllamaChatMessage(role: "system", content: "SYSTEM"),
            OllamaChatMessage(role: "user", content: "GOAL")
        ]
        for i in 0..<25 {
            messages.append(OllamaChatMessage(role: "assistant", content: "step \(i)"))
            messages.append(OllamaChatMessage(role: "tool", content: "result \(i)", toolName: "noca_file_read"))
        }

        AgentRunner.trimConversationIfNeeded(
            &messages,
            maxMessages: 20,
            pinnedPlanSnapshot: "1. [done] Step A\n2. [active] Step B"
        )

        let body = MuseBackend.buildRequest(
            model: "qwen3.8:27b",
            messages: messages,
            tools: nil
        )
        let anthropicMessages = try XCTUnwrap(body["messages"] as? [[String: Any]])
        for idx in 1..<anthropicMessages.count {
            let prevRole = anthropicMessages[idx - 1]["role"] as? String
            let currRole = anthropicMessages[idx]["role"] as? String
            XCTAssertFalse(prevRole == "user" && currRole == "user", "Consecutive user messages at index \(idx - 1) and \(idx)")
        }

        let firstUser = try XCTUnwrap(anthropicMessages.first { ($0["role"] as? String) == "user" })
        let contentBlocks = try XCTUnwrap(firstUser["content"] as? [[String: Any]])
        let combinedText = contentBlocks.compactMap { $0["text"] as? String }.joined(separator: "\n")
        XCTAssertTrue(combinedText.contains("GOAL"))
        XCTAssertTrue(combinedText.contains("[Pinned Plan]"))
    }

    // MARK: - 12. Round 2 Hardening: isReadOnlyShellCommand (env, &, git -C)

    func testIsReadOnlyShellCommandBlocksEnvSingleAmpersandAndMutatingGitWithFlags() {
        XCTAssertFalse(AgentRunner.isReadOnlyShellCommand("env python3 -c 'print(1)'"))
        XCTAssertFalse(AgentRunner.isReadOnlyShellCommand("env bash -c id"))
        XCTAssertFalse(AgentRunner.isReadOnlyShellCommand("env"))

        XCTAssertFalse(AgentRunner.isReadOnlyShellCommand("ls & rm -rf /tmp/x"))
        XCTAssertFalse(AgentRunner.isReadOnlyShellCommand("ls & python3 -c 'print(1)'"))
        XCTAssertFalse(AgentRunner.isReadOnlyShellCommand("ls&touch /tmp/x"))
        XCTAssertTrue(AgentRunner.isReadOnlyShellCommand("echo \"a & b\""))
        XCTAssertTrue(AgentRunner.isReadOnlyShellCommand("grep 'foo & bar' Notes.txt"))

        XCTAssertFalse(AgentRunner.isReadOnlyShellCommand("git -C /tmp push"))
        XCTAssertFalse(AgentRunner.isReadOnlyShellCommand("git -C /tmp commit -m x"))
        XCTAssertFalse(AgentRunner.isReadOnlyShellCommand("git -C /tmp branch -D main"))
        XCTAssertFalse(AgentRunner.isReadOnlyShellCommand("git -C /tmp tag -d v1"))
        XCTAssertFalse(AgentRunner.isReadOnlyShellCommand("git --git-dir /tmp/.git reset --hard"))
        XCTAssertFalse(AgentRunner.isReadOnlyShellCommand("git -C /tmp diff --output=/tmp/out"))
        XCTAssertTrue(AgentRunner.isReadOnlyShellCommand("git -C /tmp status"))
        XCTAssertTrue(AgentRunner.isReadOnlyShellCommand("git -C /tmp log -n 5"))
        XCTAssertTrue(AgentRunner.isReadOnlyShellCommand("git --git-dir=/tmp/.git rev-parse HEAD"))
    }

    // MARK: - 13. Round 2 Hardening: OAuth State CSRF & Loopback Bind

    func testMorphLoopbackCallbackServerRejectsMismatchedOrMissingState() async throws {
        let state = MorphSupabaseBackend.generateOAuthState()
        XCTAssertGreaterThanOrEqual(state.count, 32)

        let config = MorphSupabaseConfig(
            url: URL(string: "https://abc-123.supabase.co"),
            anonKey: "anon",
            googleClientID: "google-client-id"
        )
        let backend = MorphSupabaseBackend(config: config)
        let server = MorphLoopbackCallbackServer()
        defer { server.stop() }

        var receivedPayloads: [OAuthCallbackPayload] = []
        let redirectURL = try server.start(expectedState: state) { payload in
            receivedPayloads.append(payload)
        }
        XCTAssertEqual(redirectURL.host, "127.0.0.1")

        let supabaseURL = try XCTUnwrap(backend.googleAuthorizeURL(
            redirectTo: redirectURL,
            codeChallenge: "challenge",
            state: state
        ))
        let directURL = try XCTUnwrap(backend.directGoogleAuthorizeURL(
            redirectTo: redirectURL,
            codeChallenge: "challenge",
            state: state
        ))
        XCTAssertEqual(URLComponents(url: supabaseURL, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "state" })?.value, state)
        XCTAssertEqual(URLComponents(url: directURL, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "state" })?.value, state)

        let missingStateURL = URL(string: "\(redirectURL.absoluteString)?code=attacker-code")!
        let (_, missingResp) = try await URLSession.shared.data(from: missingStateURL)
        XCTAssertEqual((missingResp as? HTTPURLResponse)?.statusCode, 403)
        try await Task.sleep(nanoseconds: 20_000_000)
        XCTAssertTrue(receivedPayloads.isEmpty)

        let wrongStateURL = URL(string: "\(redirectURL.absoluteString)?code=attacker-code&state=wrong-state")!
        let (_, wrongResp) = try await URLSession.shared.data(from: wrongStateURL)
        XCTAssertEqual((wrongResp as? HTTPURLResponse)?.statusCode, 403)
        try await Task.sleep(nanoseconds: 20_000_000)
        XCTAssertTrue(receivedPayloads.isEmpty)

        let validURL = URL(string: "\(redirectURL.absoluteString)?code=valid-code&state=\(state)")!
        let (_, validResp) = try await URLSession.shared.data(from: validURL)
        XCTAssertEqual((validResp as? HTTPURLResponse)?.statusCode, 200)
        try await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertEqual(receivedPayloads.count, 1)
        XCTAssertEqual(receivedPayloads.first?.code, "valid-code")
        XCTAssertEqual(receivedPayloads.first?.state, state)
    }

    // MARK: - 14. Round 2 Hardening: Longer Tool Call Cycles (Period 2...6)

    func testDetectToolCallCycleDetectsPeriod4AndPeriod6Cycles() {
        let sigs: [AgentRunner.ToolCallSignature] = (0..<6).map { idx in
            AgentRunner.ToolCallSignature(name: "tool_\(idx)", args: ["i": .int(idx)])
        }

        let period4 = Array(sigs[0..<4]) + Array(sigs[0..<4])
        let detected4 = AgentRunner.detectToolCallCycle(in: period4)
        XCTAssertEqual(detected4?.period, 4)
        XCTAssertEqual(detected4?.repetitions, 2)

        let period6 = sigs + sigs
        let detected6 = AgentRunner.detectToolCallCycle(in: period6)
        XCTAssertEqual(detected6?.period, 6)
        XCTAssertEqual(detected6?.repetitions, 2)
    }

    // MARK: - 15. Round 2 Hardening: MuseLauncher Secondary Waiter & Log Path

    func testMuseLauncherSecondaryWaiterCancellationDoesNotCancelPrimaryWaiter() async throws {
        let terminatedPIDs = Int32ArrayBox()
        let probeTracker = Int32ArrayBox()

        let launcher = MuseLauncher(
            autoStartEnabled: true,
            binaryLocator: { URL(fileURLWithPath: "/bin/echo") },
            processSpawner: { _, _ in 88888 },
            processTerminator: { pid in terminatedPIDs.append(pid) },
            readinessProbe: {
                probeTracker.append(1)
                let current = probeTracker.snapshot().count
                return current >= 4 ? ["qwen3.8:27b"] : nil
            },
            pollIntervalNanoseconds: 40_000_000,
            timeoutSeconds: 5.0
        )

        let primary = Task<[String]?, Never> {
            await launcher.ensureRunning()
        }
        try await Task.sleep(nanoseconds: 15_000_000)

        let secondary = Task<[String]?, Never> {
            await launcher.ensureRunning()
        }
        try await Task.sleep(nanoseconds: 15_000_000)

        let cancelStart = Date()
        secondary.cancel()
        let secondaryResult = await secondary.value
        let cancelElapsed = Date().timeIntervalSince(cancelStart)

        XCTAssertNil(secondaryResult)
        XCTAssertLessThan(cancelElapsed, 0.5)
        XCTAssertTrue(terminatedPIDs.snapshot().isEmpty)

        let primaryResult = await primary.value
        XCTAssertEqual(primaryResult, ["qwen3.8:27b"])
        XCTAssertTrue(terminatedPIDs.snapshot().isEmpty)
    }

    func testMuseLauncherDefaultLogPathAndSymlinkRejection() throws {
        XCTAssertFalse(MuseLauncher.defaultLogPath.hasPrefix("/tmp/"))
        XCTAssertTrue(MuseLauncher.defaultLogPath.hasSuffix("Library/Logs/Morph/morph-backend.log"))

        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("morph-log-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let targetFile = tempDir.appendingPathComponent("target.log")
        FileManager.default.createFile(atPath: targetFile.path, contents: Data())
        let symlinkFile = tempDir.appendingPathComponent("symlink.log")
        try FileManager.default.createSymbolicLink(at: symlinkFile, withDestinationURL: targetFile)

        XCTAssertNil(MuseLauncher.openLogFileHandle(atPath: symlinkFile.path))

        let regularFile = tempDir.appendingPathComponent("regular.log")
        let handle = MuseLauncher.openLogFileHandle(atPath: regularFile.path)
        XCTAssertNotNil(handle)
        try? handle?.close()
    }

    // MARK: - 16. Round 2 Hardening: ClioOrchestrator sanitizeWorkerID NAME_MAX Bound

    func testSanitizeWorkerIDBoundsLengthUnderNameMaxAndPreservesUniqueness() {
        let prefix = String(repeating: "a", count: 200)
        let idA = prefix + String(repeating: "x", count: 100)
        let idB = prefix + String(repeating: "y", count: 100)

        let sanitizedA = ClioOrchestrator.sanitizeWorkerID(idA)
        let sanitizedB = ClioOrchestrator.sanitizeWorkerID(idB)

        XCTAssertLessThanOrEqual(sanitizedA.utf8.count, 255)
        XCTAssertLessThanOrEqual(sanitizedB.utf8.count, 255)
        XCTAssertLessThanOrEqual(sanitizedA.utf8.count, 80)
        XCTAssertNotEqual(sanitizedA, sanitizedB)

        let unicodeLong = String(repeating: "é", count: 200)
        let sanitizedUnicode = ClioOrchestrator.sanitizeWorkerID(unicodeLong)
        XCTAssertLessThanOrEqual(sanitizedUnicode.utf8.count, 80)
    }

    // MARK: - 17. Round 3 Hardening: isReadOnlyShellCommand (git, pmset, ifconfig)

    func testIsReadOnlyShellCommandRejectsMutatingGitPmsetIfconfigAndAllowsReadOnly() {
        XCTAssertFalse(AgentRunner.isReadOnlyShellCommand("git -c core.sshCommand=evil status"))
        XCTAssertFalse(AgentRunner.isReadOnlyShellCommand("git -c=foo log"))
        XCTAssertFalse(AgentRunner.isReadOnlyShellCommand("git --exec-path=/tmp status"))
        XCTAssertFalse(AgentRunner.isReadOnlyShellCommand("git --upload-pack=/tmp/evil status"))
        XCTAssertFalse(AgentRunner.isReadOnlyShellCommand("git --receive-pack=/tmp/evil log"))
        XCTAssertFalse(AgentRunner.isReadOnlyShellCommand("git status --exec-path=/tmp"))

        XCTAssertFalse(AgentRunner.isReadOnlyShellCommand("git branch new-branch"))
        XCTAssertFalse(AgentRunner.isReadOnlyShellCommand("git branch -a new-branch"))
        XCTAssertFalse(AgentRunner.isReadOnlyShellCommand("git branch -d old-branch"))
        XCTAssertFalse(AgentRunner.isReadOnlyShellCommand("git tag v1.0.0"))
        XCTAssertFalse(AgentRunner.isReadOnlyShellCommand("git tag -a v1.0.0"))

        XCTAssertTrue(AgentRunner.isReadOnlyShellCommand("git branch"))
        XCTAssertTrue(AgentRunner.isReadOnlyShellCommand("git branch -a"))
        XCTAssertTrue(AgentRunner.isReadOnlyShellCommand("git branch --show-current"))
        XCTAssertTrue(AgentRunner.isReadOnlyShellCommand("git branch --contains main"))
        XCTAssertTrue(AgentRunner.isReadOnlyShellCommand("git branch --merged=main --sort=-committerdate"))
        XCTAssertTrue(AgentRunner.isReadOnlyShellCommand("git branch --list \"feat/*\""))
        XCTAssertTrue(AgentRunner.isReadOnlyShellCommand("git tag"))
        XCTAssertTrue(AgentRunner.isReadOnlyShellCommand("git tag -l \"v1.*\""))
        XCTAssertTrue(AgentRunner.isReadOnlyShellCommand("git tag --points-at HEAD"))

        XCTAssertFalse(AgentRunner.isReadOnlyShellCommand("pmset"))
        XCTAssertFalse(AgentRunner.isReadOnlyShellCommand("pmset sleepnow"))
        XCTAssertFalse(AgentRunner.isReadOnlyShellCommand("pmset -a displaysleep 10"))
        XCTAssertTrue(AgentRunner.isReadOnlyShellCommand("pmset -g"))
        XCTAssertTrue(AgentRunner.isReadOnlyShellCommand("pmset -g batt"))

        XCTAssertFalse(AgentRunner.isReadOnlyShellCommand("ifconfig en0 down"))
        XCTAssertFalse(AgentRunner.isReadOnlyShellCommand("ifconfig en0 up"))
        XCTAssertFalse(AgentRunner.isReadOnlyShellCommand("ifconfig en0 inet 10.0.0.2"))
        XCTAssertFalse(AgentRunner.isReadOnlyShellCommand("ifconfig en0 mtu 1400"))
        XCTAssertFalse(AgentRunner.isReadOnlyShellCommand("ifconfig lo0 alias 127.0.0.2"))
        XCTAssertFalse(AgentRunner.isReadOnlyShellCommand("ifconfig gif0 create"))
        XCTAssertFalse(AgentRunner.isReadOnlyShellCommand("ifconfig gif0 destroy"))
        XCTAssertTrue(AgentRunner.isReadOnlyShellCommand("ifconfig"))
        XCTAssertTrue(AgentRunner.isReadOnlyShellCommand("ifconfig en0"))
        XCTAssertTrue(AgentRunner.isReadOnlyShellCommand("ifconfig -a"))
    }

    // MARK: - 18. Round 3 Hardening: trimConversationIfNeeded Tail Wipe

    func testTrimConversationIfNeededDoesNotWipeTrailingAssistantAndToolBatch() {
        let toolCall = OllamaToolCall(function: OllamaToolCallFunction(name: "run_shell", arguments: ["command": .string("pwd")]))
        var messages: [OllamaChatMessage] = [
            OllamaChatMessage(role: "system", content: "sys"),
            OllamaChatMessage(role: "user", content: "goal"),
            OllamaChatMessage(role: "user", content: "old1"),
            OllamaChatMessage(role: "assistant", content: "old2"),
            OllamaChatMessage(role: "assistant", content: "", toolCalls: [toolCall]),
            OllamaChatMessage(role: "tool", content: "t1", toolName: "run_shell"),
            OllamaChatMessage(role: "tool", content: "t2", toolName: "run_shell"),
            OllamaChatMessage(role: "tool", content: "t3", toolName: "run_shell"),
            OllamaChatMessage(role: "tool", content: "t4", toolName: "run_shell")
        ]

        AgentRunner.trimConversationIfNeeded(
            &messages,
            maxMessages: 5,
            maxRetainedImageMessages: 2,
            pinnedPlanSnapshot: nil
        )

        XCTAssertEqual(messages.count, 7)
        XCTAssertEqual(messages[0].role, "system")
        XCTAssertEqual(messages[1].role, "user")
        XCTAssertEqual(messages[2].role, "assistant")
        XCTAssertEqual(messages[2].toolCalls?.count, 1)
        XCTAssertEqual(messages[3...6].map(\.role), ["tool", "tool", "tool", "tool"])
    }

    // MARK: - 19. Round 3 Hardening: MuseLauncher Cancellation Preserves Previously Owned Process

    func testMuseLauncherCancellationDoesNotKillPreviouslyOwnedProcess() async throws {
        let terminatedPIDs = Int32ArrayBox()
        let probeStep = FlagBox()
        let delayNextProbe = FlagBox()

        let launcher = MuseLauncher(
            autoStartEnabled: true,
            binaryLocator: { URL(fileURLWithPath: "/bin/echo") },
            processSpawner: { _, _ in 77777 },
            processTerminator: { pid in terminatedPIDs.append(pid) },
            readinessProbe: {
                if delayNextProbe.value {
                    try? await Task.sleep(nanoseconds: 150_000_000)
                    return ["qwen3.8:27b"]
                }
                if !probeStep.value {
                    probeStep.value = true
                    return nil
                }
                return ["qwen3.8:27b"]
            },
            pollIntervalNanoseconds: 5_000_000,
            timeoutSeconds: 1.0,
            idleTimeoutSeconds: 60.0
        )

        let initialModels = await launcher.ensureRunning()
        XCTAssertEqual(initialModels, ["qwen3.8:27b"])
        let hasOwnedBefore = await launcher.hasOwnedProcess
        XCTAssertTrue(hasOwnedBefore)

        delayNextProbe.value = true
        let secondCall = Task<[String]?, Never> {
            await launcher.ensureRunning()
        }
        try await Task.sleep(nanoseconds: 20_000_000)
        secondCall.cancel()
        let cancelledResult = await secondCall.value

        XCTAssertNil(cancelledResult)
        XCTAssertTrue(terminatedPIDs.snapshot().isEmpty)
        let hasOwnedAfter = await launcher.hasOwnedProcess
        XCTAssertTrue(hasOwnedAfter)

        await launcher.stopOwnedProcess()
        XCTAssertEqual(terminatedPIDs.snapshot(), [77777])
    }

    // MARK: - 20. Round 3 Hardening: MorphSupabaseConfig.saveToDotEnv Permissions & Newline Stripping

    func testSaveToDotEnvSetsStrictPermissionsAndStripsNewlines() throws {
        let tempHome = FileManager.default.temporaryDirectory
            .appendingPathComponent("morph-dotenv-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempHome, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempHome) }

        try MorphSupabaseConfig.saveToDotEnv(
            supabaseURL: "https://example.supabase.co\nMORPH_INJECTED=evil",
            supabaseAnonKey: "anon-key\r\nEXTRA_KEY=bad",
            googleClientID: "client-id\r",
            homeDirectory: tempHome
        )

        let dir = tempHome.appendingPathComponent(".config/morph", isDirectory: true)
        let envURL = dir.appendingPathComponent(".env", isDirectory: false)

        let dirAttrs = try FileManager.default.attributesOfItem(atPath: dir.path)
        let dirPerms = (dirAttrs[.posixPermissions] as? NSNumber)?.intValue
        XCTAssertEqual(dirPerms, 0o700)

        let fileAttrs = try FileManager.default.attributesOfItem(atPath: envURL.path)
        let filePerms = (fileAttrs[.posixPermissions] as? NSNumber)?.intValue
        XCTAssertEqual(filePerms, 0o600)

        let contents = try String(contentsOf: envURL, encoding: .utf8)
        let lines = contents.split(separator: "\n").map(String.init)
        XCTAssertEqual(lines.count, 3)
        XCTAssertTrue(lines.contains("MORPH_SUPABASE_URL=https://example.supabase.coMORPH_INJECTED=evil"))
        XCTAssertTrue(lines.contains("MORPH_SUPABASE_ANON_KEY=anon-keyEXTRA_KEY=bad"))
        XCTAssertTrue(lines.contains("MORPH_GOOGLE_CLIENT_ID=client-id"))
    }

    // MARK: - 21. Round 4 Hardening: Task Cancellation Unblocks requestApproval & waitForUserSignIn

    func testTaskCancellationUnblocksRequestApproval() async throws {
        let backend = ScriptedBackend(turns: [
            { _ in Self.toolCallResponse("shell", ["command": .string("rm -rf /tmp/morph-nope")]) },
            { _ in Self.finalResponse("Should not reach") }
        ])
        let runner = AgentRunner(
            maxSteps: 5,
            toolDefinitionsProvider: { AgentToolRegistry.ollamaTools() },
            irreversibleChecker: { _, _ in "Requires explicit approval" },
            toolExecutor: { _, _ in AgentToolResult(success: true, output: "ok") },
            backend: backend,
            registerIdleShutdownHandler: false
        )
        await runner.refreshModels()

        let task = runner.submit(goal: "Run irreversible command")
        for _ in 0..<200 {
            if runner.pendingApproval != nil { break }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertNotNil(runner.pendingApproval)

        task.cancel()
        await task.value

        XCTAssertNil(runner.pendingApproval)
        XCTAssertFalse(runner.isRunning)
    }

    func testTaskCancellationUnblocksWaitForUserSignIn() async throws {
        let backend = ScriptedBackend(turns: [
            { _ in Self.toolCallResponse("noca_observe", [:]) },
            { _ in Self.finalResponse("Should not reach") }
        ])
        let runner = AgentRunner(
            maxSteps: 5,
            toolDefinitionsProvider: { AgentToolRegistry.ollamaTools() },
            irreversibleChecker: { _, _ in nil },
            toolExecutor: { _, _ in AgentToolResult(success: false, output: "NEEDS_SIGN_IN") },
            backend: backend,
            registerIdleShutdownHandler: false
        )
        await runner.refreshModels()

        let task = runner.submit(goal: "Observe authenticated page")
        for _ in 0..<200 {
            if runner.isAwaitingSignIn { break }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertTrue(runner.isAwaitingSignIn)

        task.cancel()
        await task.value

        XCTAssertFalse(runner.isAwaitingSignIn)
        XCTAssertFalse(runner.isRunning)
    }

    // MARK: - 22. Round 4 Hardening: dispatch_subtasks Propagates Worker Verification Status

    func testDispatchSubtasksPropagatesWorkerVerificationStatus() async throws {
        let orchestrator = ClioOrchestrator()
        let nodes = [
            SubtaskNode(id: "w1", role: "editor", goal: "Mutate without verify", onFailure: .abort),
            SubtaskNode(id: "w2", role: "helper", goal: "Fail and skip", onFailure: .skip)
        ]
        let outcome = try await orchestrator.execute(nodes: nodes) { context in
            if context.node.id == "w1" {
                return ClioWorkerResult(success: true, output: "Mutated", stepCount: 1, verified: false)
            }
            return ClioWorkerResult(success: false, output: "Failed", stepCount: 1, verified: false)
        }
        let w1 = outcome.results.first(where: { $0.nodeID == "w1" })
        let w2 = outcome.results.first(where: { $0.nodeID == "w2" })
        XCTAssertEqual(w1?.status, .completed)
        XCTAssertEqual(w1?.verified, false)
        XCTAssertEqual(w2?.status, .skipped)
        XCTAssertEqual(w2?.verified, true)

        let backend = ScriptedBackend(turns: [
            { _ in
                Self.toolCallResponse("dispatch_subtasks", [
                    "subtasks": .array([
                        .object([
                            "id": .string("w1"),
                            "role": .string("editor"),
                            "goal": .string("Write out.txt")
                        ])
                    ])
                ])
            },
            { _ in
                Self.toolCallResponse("noca_file_write", [
                    "path": .string("out.txt"),
                    "content": .string("hello")
                ])
            },
            { _ in Self.finalResponse("Wrote out.txt") },
            { _ in Self.finalResponse("Done") },
            { _ in Self.finalResponse("Done") }
        ])
        let runner = AgentRunner(
            maxSteps: 10,
            toolDefinitionsProvider: { AgentToolRegistry.ollamaTools() },
            irreversibleChecker: { _, _ in nil },
            toolExecutor: { _, _ in AgentToolResult(success: true, output: "ok") },
            backend: backend,
            registerIdleShutdownHandler: false
        )
        await runner.refreshModels()
        await runner.submit(goal: "Dispatch unverified worker").value

        let dispatchStep = runner.steps.first(where: { $0.toolName == "dispatch_subtasks" })
        XCTAssertNotNil(dispatchStep)
        XCTAssertEqual(dispatchStep?.status, .succeeded)
        XCTAssertEqual(dispatchStep?.verified, false)
    }

    // MARK: - 23. Round 4 Hardening: isReadOnlyShellCommand rg --pre & sysctl -w

    func testIsReadOnlyShellCommandRejectsRgPreAndSysctlWrite() {
        XCTAssertFalse(AgentRunner.isReadOnlyShellCommand("rg --pre cat foo"))
        XCTAssertFalse(AgentRunner.isReadOnlyShellCommand("rg --pre=cat foo"))
        XCTAssertFalse(AgentRunner.isReadOnlyShellCommand("rg --pre-glob '*.sh' foo"))
        XCTAssertFalse(AgentRunner.isReadOnlyShellCommand("rg --pre-glob='*.sh' foo"))
        XCTAssertTrue(AgentRunner.isReadOnlyShellCommand("rg --pretty foo"))
        XCTAssertTrue(AgentRunner.isReadOnlyShellCommand("rg -- --pre foo"))

        XCTAssertFalse(AgentRunner.isReadOnlyShellCommand("sysctl -w kern.maxfiles=10000"))
        XCTAssertFalse(AgentRunner.isReadOnlyShellCommand("sysctl -nw kern.maxfiles=10000"))
        XCTAssertFalse(AgentRunner.isReadOnlyShellCommand("sysctl kern.maxfiles=10000"))
        XCTAssertTrue(AgentRunner.isReadOnlyShellCommand("sysctl -n hw.ncpu"))
        XCTAssertTrue(AgentRunner.isReadOnlyShellCommand("sysctl kern.ostype"))
    }

    // MARK: - 24. Round 4 Hardening: MuseBackend.buildRequest Clears Stale pendingToolUseIDs

    func testMuseBackendBuildRequestClearsStalePendingToolUseIDs() {
        let messages: [OllamaChatMessage] = [
            OllamaChatMessage(
                role: "assistant",
                content: "",
                toolCalls: [
                    OllamaToolCall(id: "call_1", function: OllamaToolCallFunction(name: "t1", arguments: [:])),
                    OllamaToolCall(id: "call_2", function: OllamaToolCallFunction(name: "t2", arguments: [:]))
                ]
            ),
            OllamaChatMessage(role: "tool", content: "result_1", toolName: "t1"),
            OllamaChatMessage(role: "user", content: "continue"),
            OllamaChatMessage(
                role: "assistant",
                content: "",
                toolCalls: [
                    OllamaToolCall(id: "call_3", function: OllamaToolCallFunction(name: "t3", arguments: [:]))
                ]
            ),
            OllamaChatMessage(role: "tool", content: "result_3", toolName: "t3"),
            OllamaChatMessage(
                role: "assistant",
                content: "",
                toolCalls: [
                    OllamaToolCall(id: "call_4", function: OllamaToolCallFunction(name: "t4", arguments: [:])),
                    OllamaToolCall(id: "call_5", function: OllamaToolCallFunction(name: "t5", arguments: [:]))
                ]
            ),
            OllamaChatMessage(
                role: "assistant",
                content: "",
                toolCalls: [
                    OllamaToolCall(id: "call_6", function: OllamaToolCallFunction(name: "t6", arguments: [:]))
                ]
            ),
            OllamaChatMessage(role: "tool", content: "result_6", toolName: "t6")
        ]

        let body = MuseBackend.buildRequest(model: "claude-sonnet-4-6", messages: messages, tools: nil)
        let anthropicMessages = body["messages"] as? [[String: Any]] ?? []

        var toolResultIDs: [String] = []
        for msg in anthropicMessages {
            if let blocks = msg["content"] as? [[String: Any]] {
                for block in blocks where (block["type"] as? String) == "tool_result" {
                    if let id = block["tool_use_id"] as? String {
                        toolResultIDs.append(id)
                    }
                }
            }
        }

        XCTAssertEqual(toolResultIDs, ["call_1", "call_3", "call_6"])
    }
}
