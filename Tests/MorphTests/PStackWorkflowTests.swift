import XCTest
@testable import morph

final class PStackWorkflowTests: XCTestCase {
    func testPlaybookRoutingMatchesIntent() {
        XCTAssertEqual(
            PStackPlaybookRouter.route(goal: "Fix the crash in NotchPanel", executionMode: .directAnswer),
            .bugFix
        )
        XCTAssertEqual(
            PStackPlaybookRouter.route(goal: "Refactor CalendarModel to remove dead code", executionMode: .directAnswer),
            .refactoring
        )
        XCTAssertEqual(
            PStackPlaybookRouter.route(goal: "Implement a CSV export feature", executionMode: .directAnswer),
            .feature
        )
        XCTAssertEqual(
            PStackPlaybookRouter.route(goal: "How does NOCAEvidenceLedger work?", executionMode: .directAnswer),
            .investigation
        )
        XCTAssertEqual(
            PStackPlaybookRouter.route(goal: "Open github.com and star the repo", executionMode: .virtualComputer),
            .autonomousRun
        )
        XCTAssertEqual(
            PStackPlaybookRouter.route(goal: "What is 2 + 2?", executionMode: .directAnswer),
            .directAnswer
        )
    }

    func testContextGuardPreservesShortOutputAndCompactsOversizedOutput() {
        let short = "ok\nline2"
        XCTAssertEqual(PStackContextGuard.compactToolOutput(short, maxChars: 500), short)

        let headMarker = "HEAD_START_"
        let tailMarker = "_TAIL_END"
        let middle = String(repeating: "x", count: 3000)
        let huge = "\(headMarker)\(middle)\(tailMarker)"
        let compacted = PStackContextGuard.compactToolOutput(huge, maxChars: 600)

        XCTAssertLessThanOrEqual(compacted.count, 600)
        XCTAssertTrue(compacted.hasPrefix(headMarker))
        XCTAssertTrue(compacted.hasSuffix(tailMarker))
        XCTAssertTrue(compacted.contains("P-Stack Context Guard: omitted"))
    }

    func testBoundaryValidatorCatchesMissingRequiredArguments() {
        XCTAssertNotNil(
            PStackBoundaryValidator.validateToolCall(name: "run_shell", arguments: ["command": .string("   ")])
        )
        XCTAssertNil(
            PStackBoundaryValidator.validateToolCall(name: "run_shell", arguments: ["command": .string("git status")])
        )
        XCTAssertNotNil(
            PStackBoundaryValidator.validateToolCall(name: "noca_file_read", arguments: [:])
        )
        XCTAssertNil(
            PStackBoundaryValidator.validateToolCall(name: "noca_file_read", arguments: ["path": .string("notes.txt")])
        )
        XCTAssertNotNil(
            PStackBoundaryValidator.validateToolCall(name: "noca_open", arguments: ["url": .string("")])
        )
    }

    @MainActor
    func testAgentRunnerSeedsPlaybookPlanStepsAndInjectsDirective() async {
        final class CapturingBackend: LocalModelBackend, @unchecked Sendable {
            var kind: LocalModelBackendKind { .muse }
            var displayName: String { "Muse" }
            var baseURLString: String { "http://127.0.0.1:10100" }
            var capturedFirstUserMessage = ""

            func listModels() async throws -> [String] { ["Muse-Glimmer-1.5-30B"] }

            func chat(
                model: String,
                messages: [OllamaChatMessage],
                tools: [OllamaTool]?,
                think: Bool?
            ) async throws -> OllamaChatResponse {
                if capturedFirstUserMessage.isEmpty,
                   let firstUser = messages.first(where: { $0.role == "user" }) {
                    capturedFirstUserMessage = firstUser.content
                }
                return OllamaChatResponse(
                    model: model,
                    message: OllamaChatMessage(role: "assistant", content: "Root cause fixed and verified."),
                    done: true
                )
            }
        }

        let backend = CapturingBackend()
        let runner = AgentRunner(
            allowUserDesktop: false,
            backend: backend
        )
        await runner.refreshModels()

        let task = runner.submit(goal: "Fix the scroll drift bug")
        await task.value
        XCTAssertEqual(runner.finalAnswer, "Root cause fixed and verified.")
        XCTAssertTrue(backend.capturedFirstUserMessage.contains("[P-Stack Playbook: Bug Fix"))
        XCTAssertEqual(runner.planSteps.map(\.title), PStackPlaybookKind.bugFix.steps)
    }
}
