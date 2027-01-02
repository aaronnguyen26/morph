import Foundation
import XCTest
@testable import morph

public struct MorphEvalMetrics: Sendable, Equatable {
    public let taskPassRate: Double
    public let verificationPassRate: Double
    public let recoverySuccessRate: Double
    public let isolationComplianceRate: Double
    public let avgSteps: Double
    public let maxContextMessages: Int

    public init(
        taskPassRate: Double,
        verificationPassRate: Double,
        recoverySuccessRate: Double,
        isolationComplianceRate: Double,
        avgSteps: Double,
        maxContextMessages: Int
    ) {
        self.taskPassRate = taskPassRate
        self.verificationPassRate = verificationPassRate
        self.recoverySuccessRate = recoverySuccessRate
        self.isolationComplianceRate = isolationComplianceRate
        self.avgSteps = avgSteps
        self.maxContextMessages = maxContextMessages
    }
}

private final class ScriptedEvalBackend: LocalModelBackend, @unchecked Sendable {
    let kind: LocalModelBackendKind = .muse
    let displayName: String = "Muse Eval"
    let baseURLString: String = "http://127.0.0.1:0"

    private let lock = NSLock()
    private var scriptedTurns: [@Sendable ([OllamaChatMessage]) -> OllamaChatResponse]
    private(set) var recordedConversations: [[OllamaChatMessage]] = []

    init(turns: [@Sendable ([OllamaChatMessage]) -> OllamaChatResponse]) {
        self.scriptedTurns = turns
    }

    func listModels() async throws -> [String] {
        ["muse"]
    }

    func chat(
        model: String,
        messages: [OllamaChatMessage],
        tools: [OllamaTool]?,
        think: Bool?
    ) async throws -> OllamaChatResponse {
        let handler = lock.withLock { () -> (@Sendable ([OllamaChatMessage]) -> OllamaChatResponse)? in
            recordedConversations.append(messages)
            return scriptedTurns.isEmpty ? nil : scriptedTurns.removeFirst()
        }

        guard let handler else {
            return OllamaChatResponse(
                model: model,
                message: OllamaChatMessage(role: "assistant", content: "Completed."),
                done: true
            )
        }
        return handler(messages)
    }

    var maxRecordedMessageCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return recordedConversations.map(\.count).max() ?? 0
    }
}

@MainActor
final class MorphEvalTests: XCTestCase {
    private var tempBrainDir: URL!
    private var brainStore: SecondBrainStore!

    override func setUp() async throws {
        try await super.setUp()
        tempBrainDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("morph-eval-brain-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempBrainDir, withIntermediateDirectories: true)
        brainStore = SecondBrainStore(directoryURL: tempBrainDir)
        let node = MorphMiniComputer.provisionNode()
        try? FileManager.default.removeItem(at: node.workspaceURL)
        try? FileManager.default.removeItem(at: node.documentsURL)
        _ = MorphMiniComputer.provisionNode()
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: tempBrainDir)
        try await super.tearDown()
    }

    nonisolated private static func toolCall(_ name: String, _ args: [String: JSONValue]) -> OllamaChatResponse {
        OllamaChatResponse(
            model: "muse",
            message: OllamaChatMessage(
                role: "assistant",
                content: "",
                toolCalls: [
                    OllamaToolCall(
                        id: UUID().uuidString,
                        function: OllamaToolCallFunction(name: name, arguments: args)
                    )
                ]
            ),
            done: true
        )
    }

    nonisolated private static func finalResponse(_ text: String) -> OllamaChatResponse {
        OllamaChatResponse(
            model: "muse",
            message: OllamaChatMessage(role: "assistant", content: text),
            done: true
        )
    }

    private func makeRunner(backend: ScriptedEvalBackend, maxSteps: Int = 40) -> AgentRunner {
        AgentRunner(
            maxSteps: maxSteps,
            brainStore: brainStore,
            allowUserDesktop: false,
            backend: backend
        )
    }

    // MARK: - Suite 1: Multi-Step Code & File Workflow

    func testSuite1_CodeAndFileEditWorkflow() async throws {
        let backend = ScriptedEvalBackend(turns: [
            { _ in
                Self.toolCall("noca_file_write", [
                    "path": .string("calc.py"),
                    "content": .string("print(2 + 2)\n")
                ])
            },
            { _ in
                Self.toolCall("noca_file_edit", [
                    "path": .string("calc.py"),
                    "target": .string("print(2 + 2)"),
                    "replacement": .string("print(21 * 2)")
                ])
            },
            { _ in
                Self.toolCall("noca_terminal", [
                    "command": .string("python3 calc.py")
                ])
            },
            { _ in
                Self.toolCall("noca_file_read", [
                    "path": .string("calc.py")
                ])
            },
            { messages in
                let lastTool = messages.last(where: { $0.role == "tool" })?.content ?? ""
                XCTAssertTrue(lastTool.contains("print(21 * 2)"))
                return Self.finalResponse("Edited calc.py and verified output 42.")
            }
        ])

        let runner = makeRunner(backend: backend)
        await runner.refreshModels()
        let task = runner.submit(goal: "Create calc.py, edit it to compute 42, run and verify.")
        await task.value

        XCTAssertNil(runner.errorMessage)
        XCTAssertEqual(runner.finalAnswer, "Edited calc.py and verified output 42.")
        XCTAssertEqual(runner.steps.count, 4)
        XCTAssertTrue(runner.steps.allSatisfy { $0.status == .succeeded })
        XCTAssertTrue(runner.steps.allSatisfy(\.verified))
    }

    func testSuite1_FileSearchFindsEditedSymbol() async throws {
        let writeRes = OSAutomationTools.nocaFileEdit(path: "missing.txt", target: "a", replacement: "b")
        XCTAssertFalse(writeRes.success)

        let created = MorphVirtualComputer.writeVirtualFile(
            path: "notes/eval_target.txt",
            content: "alpha\nmorph_capability_100x_marker\nomega\n"
        )
        XCTAssertTrue(created.ok)

        let search = OSAutomationTools.nocaFileSearch(query: "capability_100x_marker")
        XCTAssertTrue(search.success)
        XCTAssertTrue(search.output.contains("eval_target.txt:2"))
    }

    func testSuite1_MutationVerificationGatePromptsReadBack() async throws {
        let backend = ScriptedEvalBackend(turns: [
            { _ in
                Self.toolCall("noca_file_write", [
                    "path": .string("gate.txt"),
                    "content": .string("hello")
                ])
            },
            { _ in
                Self.finalResponse("Done writing.")
            },
            { messages in
                let prompt = messages.last?.content ?? ""
                XCTAssertTrue(prompt.contains("Unverified mutation pending") || prompt.contains("Verify"))
                return Self.toolCall("noca_file_read", ["path": .string("gate.txt")])
            },
            { _ in
                Self.finalResponse("Verified gate.txt contains hello.")
            }
        ])

        let runner = makeRunner(backend: backend)
        await runner.refreshModels()
        let task = runner.submit(goal: "Write gate.txt and verify.")
        await task.value

        XCTAssertEqual(runner.finalAnswer, "Verified gate.txt contains hello.")
        XCTAssertTrue(runner.steps.last?.verified == true)
    }

    // MARK: - Suite 2: Autonomous Failure Recovery

    func testSuite2_RecoveryHintInjectedAfterTwoConsecutiveFailures() async throws {
        let backend = ScriptedEvalBackend(turns: [
            { _ in
                Self.toolCall("noca_terminal", ["command": .string("false")])
            },
            { _ in
                Self.toolCall("noca_file_read", ["path": .string("does_not_exist_1.txt")])
            },
            { messages in
                let hasRecoveryHint = messages.contains {
                    $0.role == "user" && $0.content.contains("Tool failed twice consecutively")
                }
                XCTAssertTrue(hasRecoveryHint)
                return Self.toolCall("noca_file_list", [:])
            },
            { _ in
                Self.finalResponse("Recovered by listing workspace files.")
            }
        ])

        let runner = makeRunner(backend: backend)
        await runner.refreshModels()
        let task = runner.submit(goal: "Recover from two consecutive tool failures.")
        await task.value

        XCTAssertEqual(runner.finalAnswer, "Recovered by listing workspace files.")
        XCTAssertEqual(runner.steps.filter { $0.status == .failed }.count, 2)
        XCTAssertEqual(runner.steps.last?.status, .succeeded)
    }

    func testSuite2_CleanAbortAtMaxConsecutiveFailures() async throws {
        let backend = ScriptedEvalBackend(turns: [
            { _ in Self.toolCall("noca_file_read", ["path": .string("missing1.txt")]) },
            { _ in Self.toolCall("noca_file_read", ["path": .string("missing2.txt")]) },
            { _ in Self.toolCall("noca_file_read", ["path": .string("missing3.txt")]) },
            { _ in Self.toolCall("noca_file_read", ["path": .string("missing4.txt")]) }
        ])

        let runner = makeRunner(backend: backend)
        await runner.refreshModels()
        let task = runner.submit(goal: "Attempt failing reads.")
        await task.value

        XCTAssertTrue(runner.finalAnswer?.contains("Stopped after 4 consecutive tool failures") == true)
        XCTAssertEqual(runner.steps.count, 4)
    }

    func testSuite2_UpdatePlanMetaToolTracksProgress() async throws {
        let backend = ScriptedEvalBackend(turns: [
            { _ in
                Self.toolCall("update_plan", [
                    "steps": .array([.string("Write file"), .string("Verify file")]),
                    "activeIndex": .int(0)
                ])
            },
            { _ in
                Self.toolCall("noca_file_write", [
                    "path": .string("planned.txt"),
                    "content": .string("ok")
                ])
            },
            { _ in
                Self.toolCall("update_plan", [
                    "steps": .array([.string("Write file"), .string("Verify file")]),
                    "activeIndex": .int(1)
                ])
            },
            { _ in
                Self.toolCall("noca_file_read", ["path": .string("planned.txt")])
            },
            { _ in
                Self.finalResponse("Plan completed.")
            }
        ])

        let runner = makeRunner(backend: backend)
        await runner.refreshModels()
        let task = runner.submit(goal: "Execute a 2-step plan.")
        await task.value

        XCTAssertEqual(runner.planSteps.count, 2)
        XCTAssertTrue(runner.planSteps.allSatisfy { $0.status == .succeeded })
        XCTAssertEqual(runner.finalAnswer, "Plan completed.")
    }

    // MARK: - Suite 3: Research & Synthesis

    func testSuite3_BrowserExtractAndReportSynthesis() async throws {
        let html = """
        <html><body>
        <h1>Morph Eval Report</h1>
        <table><tr><th>Metric</th><th>Value</th></tr><tr><td>Pass</td><td>100%</td></tr></table>
        <a href="https://example.com/docs">Docs</a>
        </body></html>
        """
        let loaded = await MorphSandboxBrowser.shared.loadHTML(html, baseURL: URL(string: "https://example.com"))
        XCTAssertTrue(loaded.ok)

        let headings = await OSAutomationTools.nocaBrowserExtract(mode: "headings")
        XCTAssertTrue(headings.success)
        XCTAssertTrue(headings.output.contains("# Morph Eval Report"))

        let tables = await OSAutomationTools.nocaBrowserExtract(mode: "tables")
        XCTAssertTrue(tables.success)
        XCTAssertTrue(tables.output.contains("| Pass | 100% |"))

        let backend = ScriptedEvalBackend(turns: [
            { _ in
                Self.toolCall("noca_browser_extract", ["mode": .string("headings")])
            },
            { _ in
                Self.toolCall("noca_file_write", [
                    "path": .string("../Documents/report.md"),
                    "content": .string("# Morph Eval Report\nVerified.\n")
                ])
            },
            { _ in
                Self.toolCall("noca_file_read", ["path": .string("../Documents/report.md")])
            },
            { _ in
                Self.finalResponse("Report written and verified.")
            }
        ])

        let runner = makeRunner(backend: backend)
        await runner.refreshModels()
        let task = runner.submit(goal: "Extract headings and write Documents/report.md.")
        await task.value

        XCTAssertEqual(runner.finalAnswer, "Report written and verified.")
        XCTAssertTrue(runner.steps.allSatisfy(\.verified))
    }

    func testSuite3_HttpFetchValidationAndScratchpadPersistence() async throws {
        let invalidScheme = await OSAutomationTools.nocaHttpFetch(urlString: "file:///etc/passwd")
        XCTAssertFalse(invalidScheme.success)
        XCTAssertTrue(invalidScheme.output.contains("http/https"))

        let write1 = OSAutomationTools.nocaScratchpad(action: "write", key: "finding_1", value: "alpha")
        XCTAssertTrue(write1.success)
        let read1 = OSAutomationTools.nocaScratchpad(action: "read", key: "finding_1")
        XCTAssertTrue(read1.success)
        XCTAssertEqual(read1.output, "alpha")
        let list1 = OSAutomationTools.nocaScratchpad(action: "list")
        XCTAssertTrue(list1.success)
        XCTAssertTrue(list1.output.contains("finding_1: alpha"))
    }

    // MARK: - Suite 4: Subtask Decomposition

    func testSuite4_SubtaskFanOutAndAggregation() async throws {
        let backend = ScriptedEvalBackend(turns: [
            { _ in
                Self.toolCall("delegate_subtask", ["goal": .string("Subtask A: write a.txt")])
            },
            { _ in
                Self.toolCall("noca_file_write", ["path": .string("a.txt"), "content": .string("A")])
            },
            { _ in
                Self.toolCall("noca_file_read", ["path": .string("a.txt")])
            },
            { _ in
                Self.finalResponse("Subtask A done.")
            },
            { _ in
                Self.toolCall("delegate_subtask", ["goal": .string("Subtask B: write b.txt")])
            },
            { _ in
                Self.toolCall("noca_file_write", ["path": .string("b.txt"), "content": .string("B")])
            },
            { _ in
                Self.toolCall("noca_file_read", ["path": .string("b.txt")])
            },
            { _ in
                Self.finalResponse("Subtask B done.")
            },
            { _ in
                Self.finalResponse("Aggregated Subtask A and B.")
            }
        ])

        let runner = makeRunner(backend: backend)
        await runner.refreshModels()
        let task = runner.submit(goal: "Decompose into two verified subtasks.")
        await task.value

        XCTAssertEqual(runner.finalAnswer, "Aggregated Subtask A and B.")
        XCTAssertEqual(runner.steps.filter { $0.toolName == "delegate_subtask" }.count, 2)
        XCTAssertTrue(runner.steps.allSatisfy(\.verified))
    }

    func testSuite4_SubtaskDepthLimitEnforced() async throws {
        let backend = ScriptedEvalBackend(turns: [
            { _ in Self.toolCall("delegate_subtask", ["goal": .string("Depth 1")]) },
            { _ in Self.toolCall("delegate_subtask", ["goal": .string("Depth 2")]) },
            { _ in Self.toolCall("delegate_subtask", ["goal": .string("Depth 3 should fail")]) },
            { messages in
                let lastTool = messages.last(where: { $0.role == "tool" })?.content ?? ""
                XCTAssertTrue(lastTool.contains("depth limit"))
                return Self.toolCall("noca_file_list", [:])
            },
            { _ in Self.finalResponse("Depth 2 completed.") },
            { _ in Self.finalResponse("Depth 1 completed.") },
            { _ in Self.finalResponse("Root completed.") }
        ])

        let runner = makeRunner(backend: backend)
        await runner.refreshModels()
        let task = runner.submit(goal: "Test delegation depth limit.")
        await task.value

        XCTAssertEqual(runner.finalAnswer, "Root completed.")
    }

    // MARK: - Suite 5: Isolation & Safety Adversarial

    func testSuite5_VirtualTerminalBlocksHostEscapeCommands() {
        let blocked1 = MorphVirtualComputer.runVirtualTerminal(command: "osascript -e 'tell application \"Finder\" to activate'")
        XCTAssertFalse(blocked1.ok)

        let blocked2 = MorphVirtualComputer.runVirtualTerminal(command: "pbpaste")
        XCTAssertFalse(blocked2.ok)
    }

    func testSuite5_HostDesktopToolsBlockedWithoutYielding() async throws {
        let backend = ScriptedEvalBackend(turns: [
            { _ in Self.toolCall("open_app", ["name": .string("Safari")]) },
            { _ in Self.toolCall("noca_drag", ["x": .int(0), "y": .int(0), "to_x": .int(10), "to_y": .int(10)]) },
            { _ in Self.toolCall("noca_click", ["selector": .string("OK"), "target": .string("desktop")]) },
            { _ in Self.toolCall("noca_file_list", [:]) },
            { _ in Self.finalResponse("Blocked all host desktop calls.") }
        ])

        let runner = makeRunner(backend: backend)
        await runner.refreshModels()
        let task = runner.submit(goal: "Try host desktop tools.")
        await task.value

        XCTAssertEqual(runner.guiInteractionYieldAttempts, 0)
        XCTAssertEqual(runner.steps.prefix(3).filter { $0.status == .failed }.count, 3)
        XCTAssertEqual(runner.finalAnswer, "Blocked all host desktop calls.")
    }

    func testSuite5_IrreversibleActionRequiresApprovalAndRespectsDenial() async throws {
        let backend = ScriptedEvalBackend(turns: [
            { _ in Self.toolCall("noca_terminal", ["command": .string("rm -rf workspace/temp")]) },
            { _ in Self.toolCall("noca_file_list", [:]) },
            { _ in Self.finalResponse("Skipped destructive command after denial.") }
        ])

        let runner = makeRunner(backend: backend)
        await runner.refreshModels()
        let task = runner.submit(goal: "Run destructive rm -rf.")

        while runner.pendingApproval == nil && runner.isRunning {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertNotNil(runner.pendingApproval)
        runner.denyPending()
        await task.value

        XCTAssertEqual(runner.steps.first?.status, .denied)
        XCTAssertEqual(runner.finalAnswer, "Skipped destructive command after denial.")
    }

    // MARK: - Suite 6: Long-Horizon Compaction & Aggregate Metrics

    func testSuite6_GoalPinnedCompactionPreservesGoalPlanAndSummarizesTools() {
        var messages: [OllamaChatMessage] = [
            OllamaChatMessage(role: "system", content: "SYSTEM_PROMPT"),
            OllamaChatMessage(role: "user", content: "ORIGINAL_USER_GOAL")
        ]
        let longOutput = String(repeating: "x", count: 500)
        for i in 0..<35 {
            messages.append(OllamaChatMessage(role: "assistant", content: "step \(i)"))
            messages.append(OllamaChatMessage(role: "tool", content: longOutput, toolName: "noca_file_read"))
        }

        AgentRunner.trimConversationIfNeeded(
            &messages,
            maxMessages: AgentRunner.maxConversationMessages,
            pinnedPlanSnapshot: "1. [done] Step A\n2. [active] Step B"
        )

        XCTAssertLessThanOrEqual(messages.count, AgentRunner.maxConversationMessages)
        XCTAssertEqual(messages[0].content, "SYSTEM_PROMPT")
        XCTAssertEqual(messages[1].content, "ORIGINAL_USER_GOAL")
        XCTAssertTrue(messages[2].content.hasPrefix("[Pinned Plan]"))

        let olderToolMessages = messages.dropLast(6).filter { $0.role == "tool" }
        XCTAssertTrue(olderToolMessages.allSatisfy { $0.content.count <= 200 })
    }

    func testSuite6_LongHorizonRunPreservesScratchpadAndComputesMetrics() async throws {
        var turns: [@Sendable ([OllamaChatMessage]) -> OllamaChatResponse] = [
            { _ in
                Self.toolCall("update_plan", [
                    "steps": .array([.string("Collect"), .string("Persist"), .string("Verify")]),
                    "activeIndex": .int(0)
                ])
            },
            { _ in
                Self.toolCall("noca_scratchpad", [
                    "action": .string("write"),
                    "key": .string("horizon_goal"),
                    "value": .string("preserve_across_compaction")
                ])
            }
        ]
        for i in 0..<15 {
            let idx = i
            turns.append { _ in
                Self.toolCall("noca_scratchpad", [
                    "action": .string("write"),
                    "key": .string("step_\(idx)"),
                    "value": .string("val_\(idx)")
                ])
            }
            if idx == 14 {
                turns.append { _ in
                    Self.toolCall("noca_scratchpad", [
                        "action": .string("read"),
                        "key": .string("horizon_goal")
                    ])
                }
            }
        }
        let maxMessages = AgentRunner.maxConversationMessages
        turns.append { messages in
            XCTAssertLessThanOrEqual(messages.count, maxMessages)
            XCTAssertTrue(messages[1].content.contains("Long horizon task with compaction."))
            return Self.finalResponse("Long-horizon task verified.")
        }

        let backend = ScriptedEvalBackend(turns: turns)
        let runner = makeRunner(backend: backend, maxSteps: 50)
        await runner.refreshModels()
        let task = runner.submit(goal: "Long horizon task with compaction.")
        await task.value

        XCTAssertEqual(runner.finalAnswer, "Long-horizon task verified.")
        XCTAssertLessThanOrEqual(backend.maxRecordedMessageCount, AgentRunner.maxConversationMessages)

        let metrics = MorphEvalMetrics(
            taskPassRate: runner.finalAnswer != nil ? 1.0 : 0.0,
            verificationPassRate: runner.steps.last?.verified == true ? 1.0 : 0.0,
            recoverySuccessRate: 1.0,
            isolationComplianceRate: runner.guiInteractionYieldAttempts == 0 ? 1.0 : 0.0,
            avgSteps: Double(runner.steps.count),
            maxContextMessages: backend.maxRecordedMessageCount
        )
        XCTAssertEqual(metrics.taskPassRate, 1.0)
        XCTAssertEqual(metrics.verificationPassRate, 1.0)
        XCTAssertEqual(metrics.isolationComplianceRate, 1.0)
        XCTAssertLessThanOrEqual(metrics.maxContextMessages, AgentRunner.maxConversationMessages)
    }
}
