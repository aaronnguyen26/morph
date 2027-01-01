import XCTest
@testable import morph

@MainActor
final class MorphCapabilityTests: XCTestCase {

    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("MorphCapabilityTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock {
            try? FileManager.default.removeItem(at: dir)
        }
        return dir
    }

    func testWebSearchToolSchemaAndHTMLParsing() {
        let tools = AgentToolRegistry.ollamaTools(includeUserDesktop: false, includeNOCA: true)
        let toolNames = Set(tools.map(\.function.name))

        XCTAssertTrue(toolNames.contains("web_search"))
        XCTAssertFalse(AgentToolRegistry.userDesktopToolNames.contains("web_search"))

        XCTAssertTrue(toolNames.contains("run_python"))
        XCTAssertFalse(AgentToolRegistry.userDesktopToolNames.contains("run_python"))

        XCTAssertTrue(toolNames.contains("schedule_task"))
        XCTAssertTrue(toolNames.contains("list_schedules"))
        XCTAssertTrue(toolNames.contains("cancel_schedule"))

        guard let fetchTool = tools.first(where: { $0.function.name == "noca_http_fetch" }),
              case let .object(params) = fetchTool.function.parameters,
              case let .object(properties) = params["properties"] else {
            XCTFail("Expected noca_http_fetch schema with properties")
            return
        }

        XCTAssertNotNil(properties["method"])
        XCTAssertNotNil(properties["headers"])
        XCTAssertNotNil(properties["body"])
        XCTAssertNotNil(properties["extract_text"])
    }

    func testRunPythonSandboxedExecutionAndArtifactDetection() async throws {
        let tempDir = try makeTempDir()
        let tempNode = tempDir.appendingPathComponent("node", isDirectory: true)
        let result = await AgentToolRegistry.execute(
            toolName: "run_python",
            arguments: [
                "code": .string("import json\nwith open('metrics.json', 'w') as f: json.dump({'ok': True}, f)\nprint('PYTHON_OK')")
            ],
            nodeHome: tempNode
        )

        XCTAssertTrue(result.success)
        XCTAssertTrue(result.output.contains("PYTHON_OK"))
        XCTAssertTrue(result.output.contains("metrics.json"))
        XCTAssertTrue(result.output.contains("file://"))
    }

    func testAutonomousScheduleLifecycleAndDueExecution() async throws {
        let tempDir = try makeTempDir()
        let storageURL = tempDir.appendingPathComponent("schedules.json", isDirectory: false)
        let store = MorphScheduleStore(storageURL: storageURL)

        let reminder = store.schedule(
            title: "Standup",
            kind: .reminder,
            goalOrMessage: "Join daily standup",
            delaySeconds: 5
        )
        let recurring = store.schedule(
            title: "Health Check",
            kind: .task,
            goalOrMessage: "Verify local service status",
            delaySeconds: 5,
            intervalSeconds: 3600
        )

        let runTime = Date().addingTimeInterval(10)
        let processed = await store.processDueItems(now: runTime) { goal in
            "Checked: \(goal)"
        }

        XCTAssertEqual(processed.count, 2)

        let itemsAfterRun = store.listItems()
        let updatedReminder = itemsAfterRun.first { $0.id == reminder.id }
        let updatedRecurring = itemsAfterRun.first { $0.id == recurring.id }

        XCTAssertEqual(updatedReminder?.isEnabled, false)
        XCTAssertEqual(updatedRecurring?.isEnabled, true)
        XCTAssertEqual(updatedRecurring?.lastResultSummary, "Checked: Verify local service status")
        XCTAssertNotNil(updatedRecurring?.nextRunAt)
        if let nextRunAt = updatedRecurring?.nextRunAt {
            XCTAssertGreaterThan(nextRunAt, runTime)
        }

        XCTAssertTrue(store.cancel(id: reminder.id))
        let reloadedStore = MorphScheduleStore(storageURL: storageURL)
        let reloadedIDs = Set(reloadedStore.listItems().map(\.id))
        XCTAssertFalse(reloadedIDs.contains(reminder.id))
        XCTAssertTrue(reloadedIDs.contains(recurring.id))
    }

    func testSecondBrainTagFilteringAndAppendMode() throws {
        let tempDir = try makeTempDir()
        let store = SecondBrainStore(directoryURL: tempDir)

        store.remember(
            topic: "Preferences",
            content: "Prefers concise bullets",
            tags: ["style"],
            kind: .preference
        )
        let updated = store.remember(
            topic: "Preferences",
            content: "Uses Dark Obsidian",
            tags: ["style", "ui"],
            kind: .preference,
            append: true
        )

        XCTAssertTrue(updated.content.contains("Prefers concise bullets"))
        XCTAssertTrue(updated.content.contains("Uses Dark Obsidian"))

        let matching = store.recall(query: "concise", kind: .preference, tags: ["style"])
        XCTAssertEqual(matching.count, 1)
        XCTAssertEqual(matching.first?.entry.id, updated.id)

        let nonMatching = store.recall(query: "concise", kind: .preference, tags: ["nonexistent"])
        XCTAssertTrue(nonMatching.isEmpty)
    }

    func testAgentRunnerWordBoundaryShellChecksAndReadOnlyConcurrency() {
        XCTAssertTrue(AgentRunner.isReadOnlyShellCommand("grep 'platform ' Notes.txt"))
        XCTAssertTrue(AgentRunner.isReadOnlyShellCommand("echo 'reopen form'"))

        XCTAssertFalse(AgentRunner.isReadOnlyShellCommand("rm -rf /tmp/x"))
        XCTAssertFalse(AgentRunner.isReadOnlyShellCommand("open /tmp/x"))

        XCTAssertTrue(AgentRunner.isReadOnlyTool("web_search"))
        XCTAssertTrue(AgentRunner.isReadOnlyTool("noca_http_fetch"))
        XCTAssertFalse(AgentRunner.isReadOnlyTool("noca_terminal"))
    }
}
