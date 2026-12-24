import XCTest
@testable import morph

@MainActor
final class SecondBrainTests: XCTestCase {

    private var tempDir: URL!

    override func setUp() {
        super.setUp()
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("SecondBrainTests-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDown() {
        if let tempDir {
            try? FileManager.default.removeItem(at: tempDir)
        }
        tempDir = nil
        super.tearDown()
    }

    // MARK: - Helpers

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

    private final class StringBox: @unchecked Sendable {
        private let lock = NSLock()
        private var storedValue: String?
        var value: String? {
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

    nonisolated private static func okHTTPResponse(url: URL) -> HTTPURLResponse {
        HTTPURLResponse(
            url: url,
            statusCode: 200,
            httpVersion: "HTTP/1.1",
            headerFields: ["Content-Type": "application/json"]
        )!
    }

    nonisolated private static func chatResponseData(content: String, toolCalls: [[String: Any]]? = nil) throws -> Data {
        var message: [String: Any] = [
            "role": "assistant",
            "content": content
        ]
        if let toolCalls {
            message["tool_calls"] = toolCalls
        }
        let payload: [String: Any] = [
            "model": "qwen3.8:27b",
            "message": message,
            "done": true
        ]
        return try JSONSerialization.data(withJSONObject: payload)
    }

    // MARK: - 1. SecondBrainStore Persistence & Operations

    func testRememberRecallListAndForgetPersistAcrossReload() {
        let store = SecondBrainStore(directoryURL: tempDir)

        let pref = store.remember(
            topic: "preferred_editor",
            content: "User prefers Neovim with LazyVim.",
            tags: ["editor", "Neovim"],
            source: "user",
            kind: .preference
        )
        let project = store.remember(
            topic: "morph_repo",
            content: "Swift 6 macOS Dynamic Island app with Morph local agent.",
            tags: ["swift", "morph"],
            source: "agent",
            kind: .projectNote
        )

        XCTAssertTrue(FileManager.default.fileExists(atPath: store.storeFileURL.path))
        XCTAssertEqual(store.listMemories().count, 2)

        // Reload from disk in a fresh SecondBrainStore instance
        let reloaded = SecondBrainStore(directoryURL: tempDir)
        let all = reloaded.listMemories()
        XCTAssertEqual(all.count, 2)

        let recalled = reloaded.recall(query: "neovim editor", limit: 5)
        XCTAssertEqual(recalled.first?.entry.id, pref.id)

        let prefsOnly = reloaded.listMemories(kind: .preference)
        XCTAssertEqual(prefsOnly.map(\.id), [pref.id])

        // Forget one entry and verify persistence
        XCTAssertTrue(reloaded.forgetMemory(id: pref.id))
        XCTAssertFalse(reloaded.forgetMemory(id: pref.id))

        let afterForget = SecondBrainStore(directoryURL: tempDir)
        XCTAssertEqual(afterForget.listMemories().map(\.id), [project.id])
    }

    func testRememberUpsertsMatchingNonEpisodicTopicAndMergesTags() {
        let store = SecondBrainStore(directoryURL: tempDir)

        let first = store.remember(
            topic: "deploy_target",
            content: "Staging cluster",
            tags: ["infra"],
            kind: .fact
        )
        let second = store.remember(
            topic: "DEPLOY_TARGET",
            content: "Production macOS notarized build",
            tags: ["release", "infra"],
            kind: .fact
        )

        XCTAssertEqual(first.id, second.id)
        XCTAssertEqual(store.listMemories().count, 1)
        XCTAssertEqual(second.content, "Production macOS notarized build")
        XCTAssertEqual(Set(second.tags), Set(["infra", "release"]))
    }

    func testRecallScoringPrefersTagAndTopicMatchesAndRecency() {
        let store = SecondBrainStore(directoryURL: tempDir)
        let now = Date()
        let older = now.addingTimeInterval(-14 * 86_400)

        let oldNote = store.remember(
            topic: "swift_notes",
            content: "Old note mentioning calendar.",
            tags: ["notes"],
            kind: .fact,
            now: older
        )
        let exactTag = store.remember(
            topic: "calendar_sync",
            content: "Google Calendar OAuth sync uses EventKit fallback.",
            tags: ["calendar", "oauth"],
            kind: .projectNote,
            now: now
        )

        let matches = store.recall(query: "calendar", limit: 5, now: now)
        XCTAssertEqual(matches.count, 2)
        XCTAssertEqual(matches.first?.entry.id, exactTag.id)
        XCTAssertEqual(matches.last?.entry.id, oldNote.id)

        let unrelated = store.recall(query: "quantum_banana_xyz", limit: 5, now: now)
        XCTAssertTrue(unrelated.isEmpty)
    }

    func testRecordTaskOutcomeStoresEpisodicMemory() {
        let store = SecondBrainStore(directoryURL: tempDir)
        let entry = store.recordTaskOutcome(
            goal: "Find Swift files and summarize project structure",
            outcome: "Located Package.swift and Sources/morph/",
            success: true,
            stepCount: 3,
            toolsUsed: ["find_files", "run_shell"]
        )

        XCTAssertEqual(entry.kind, .episodic)
        XCTAssertEqual(entry.source, "agent_task")
        XCTAssertTrue(entry.tags.contains("task"))
        XCTAssertTrue(entry.tags.contains("succeeded"))
        XCTAssertTrue(entry.tags.contains("find_files"))
        XCTAssertTrue(entry.content.contains("Located Package.swift"))
    }

    func testConcurrentRememberAndRecallAreThreadSafe() async {
        let store = SecondBrainStore(directoryURL: tempDir)
        await withTaskGroup(of: Void.self) { group in
            for i in 0..<25 {
                group.addTask {
                    store.remember(
                        topic: "concurrent_topic_\(i)",
                        content: "Payload number \(i) for concurrency check",
                        tags: ["concurrent", "item\(i)"]
                    )
                    _ = store.recall(query: "Payload", limit: 5)
                    _ = store.listMemories(limit: 10)
                }
            }
        }
        XCTAssertEqual(store.listMemories().count, 25)
    }

    // MARK: - 2. AgentToolRegistry Wiring

    func testRegistryIncludesSecondBrainAndFindFilesTools() {
        let names = Set(AgentToolRegistry.ollamaTools().map(\.function.name))
        XCTAssertTrue(names.contains("brain_remember"))
        XCTAssertTrue(names.contains("brain_recall"))
        XCTAssertTrue(names.contains("brain_list"))
        XCTAssertTrue(names.contains("brain_forget"))
        XCTAssertTrue(names.contains("find_files"))

        XCTAssertNil(AgentToolRegistry.isIrreversible(toolName: "brain_remember", arguments: ["topic": "a", "content": "b"]))
        XCTAssertNil(AgentToolRegistry.isIrreversible(toolName: "brain_recall", arguments: ["query": "a"]))
        XCTAssertNil(AgentToolRegistry.isIrreversible(toolName: "brain_list", arguments: [:]))
        XCTAssertNil(AgentToolRegistry.isIrreversible(toolName: "brain_forget", arguments: ["id": UUID().uuidString]))
        XCTAssertNil(AgentToolRegistry.isIrreversible(toolName: "find_files", arguments: ["query": "Package.swift"]))
    }

    func testRegistryExecutesSecondBrainAndFindFilesTools() async throws {
        let store = SecondBrainStore(directoryURL: tempDir)

        let saveResult = await AgentToolRegistry.execute(
            toolName: "brain_remember",
            arguments: [
                "topic": .string("api_port"),
                "content": .string("Local Ollama runs on port 11434."),
                "tags": .array([.string("ollama"), .string("network")]),
                "kind": .string("fact")
            ],
            brainStore: store
        )
        XCTAssertTrue(saveResult.success)
        XCTAssertTrue(saveResult.output.contains("api_port"))

        let recallResult = await AgentToolRegistry.execute(
            toolName: "brain_recall",
            arguments: ["query": .string("Ollama port"), "limit": .int(3)],
            brainStore: store
        )
        XCTAssertTrue(recallResult.success)
        XCTAssertTrue(recallResult.output.contains("11434"))

        let listResult = await AgentToolRegistry.execute(
            toolName: "brain_list",
            arguments: ["kind": .string("fact")],
            brainStore: store
        )
        XCTAssertTrue(listResult.success)
        XCTAssertTrue(listResult.output.contains("api_port"))

        let savedID = try XCTUnwrap(store.listMemories().first?.id.uuidString)
        let forgetResult = await AgentToolRegistry.execute(
            toolName: "brain_forget",
            arguments: ["id": .string(savedID)],
            brainStore: store
        )
        XCTAssertTrue(forgetResult.success)
        XCTAssertTrue(store.listMemories().isEmpty)

        // Test find_files with a direct file in tempDir
        let probeFile = tempDir.appendingPathComponent("second_brain_probe.txt")
        try "hello".write(to: probeFile, atomically: true, encoding: .utf8)
        let findResult = await AgentToolRegistry.execute(
            toolName: "find_files",
            arguments: ["query": .string(probeFile.path), "limit": .int(5)],
            brainStore: store
        )
        XCTAssertTrue(findResult.success)
        XCTAssertTrue(findResult.output.contains("second_brain_probe.txt"))
    }

    // MARK: - 3. AgentRunner Memory Injection & Episodic Recording

    func testAgentRunnerInjectsMemoriesAndRecordsTaskOutcome() async throws {
        let store = SecondBrainStore(directoryURL: tempDir)
        store.remember(
            topic: "workspace_convention",
            content: "Always run swift test with -j 1 in this repo.",
            tags: ["swift", "testing"],
            kind: .preference
        )

        let capturedSystemPrompt = StringBox()
        let queue = MockTransportQueue(handlers: [
            { request in
                let bodyData = request.httpBody ?? Data()
                if let json = try JSONSerialization.jsonObject(with: bodyData) as? [String: Any],
                   let messages = json["messages"] as? [[String: Any]],
                   let firstSystem = messages.first(where: { ($0["role"] as? String) == "system" }) {
                    capturedSystemPrompt.value = firstSystem["content"] as? String
                }
                let data = try Self.chatResponseData(
                    content: "",
                    toolCalls: [[
                        "function": [
                            "name": "brain_remember",
                            "arguments": [
                                "topic": "test_runner_flag",
                                "content": "Verified -j 1 flag works cleanly.",
                                "kind": "project_note"
                            ]
                        ]
                    ]]
                )
                return (data, Self.okHTTPResponse(url: request.url!))
            },
            { request in
                let data = try Self.chatResponseData(
                    content: "Saved the swift testing note to Second Brain."
                )
                return (data, Self.okHTTPResponse(url: request.url!))
            }
        ])

        let client = OllamaClient { request in
            try queue.next(for: request)
        }

        let runner = AgentRunner(client: client, maxSteps: 5, brainStore: store)
        runner.availableModels = ["qwen3.8:27b"]
        runner.selectedModel = "qwen3.8:27b"

        await runner.submit(goal: "Check swift testing conventions and save a note").value

        XCTAssertNil(runner.errorMessage)
        XCTAssertEqual(runner.finalAnswer, "Saved the swift testing note to Second Brain.")
        XCTAssertTrue(capturedSystemPrompt.value?.contains("Relevant Second Brain Memories") == true)
        XCTAssertTrue(capturedSystemPrompt.value?.contains("Always run swift test with -j 1") == true)

        // Both the tool-saved project_note and the automatic episodic task outcome should be persisted.
        let projectNotes = store.listMemories(kind: .projectNote)
        XCTAssertEqual(projectNotes.count, 1)
        XCTAssertEqual(projectNotes.first?.topic, "test_runner_flag")

        let episodics = store.listMemories(kind: .episodic)
        XCTAssertEqual(episodics.count, 1)
        XCTAssertTrue(episodics.first?.content.contains("Saved the swift testing note to Second Brain.") == true)
    }

    func testStepSummaryFormattingForSecondBrainAndFindFiles() {
        XCTAssertEqual(
            AgentRunner.formatStepSummary(toolName: "brain_remember", arguments: ["topic": .string("editor")]),
            "Remember \"editor\""
        )
        XCTAssertEqual(
            AgentRunner.formatStepSummary(toolName: "brain_recall", arguments: ["query": .string("oauth")]),
            "Recall \"oauth\""
        )
        XCTAssertEqual(
            AgentRunner.formatStepSummary(toolName: "brain_list", arguments: [:]),
            "List Second Brain memories"
        )
        XCTAssertEqual(
            AgentRunner.formatStepSummary(toolName: "find_files", arguments: ["query": .string("Package.swift")]),
            "Find files matching \"Package.swift\""
        )
    }
}
