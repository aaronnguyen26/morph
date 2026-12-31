import Foundation
import XCTest
@testable import morph

private actor ConcurrencyTracker {
    private var current = 0
    private var peak = 0
    private var attemptsByID: [String: Int] = [:]

    func enter(id: String) -> Int {
        current += 1
        if current > peak {
            peak = current
        }
        let next = (attemptsByID[id] ?? 0) + 1
        attemptsByID[id] = next
        return next
    }

    func exit() {
        current = max(0, current - 1)
    }

    func peakConcurrency() -> Int {
        peak
    }

    func attempts(for id: String) -> Int {
        attemptsByID[id] ?? 0
    }
}

final class MorphMultiAgentTests: XCTestCase {
    private func makeTempBaseHome() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("morph-multiagent-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    func testParallelWaveExecutionAndEventBus() async throws {
        let baseHome = try makeTempBaseHome()
        defer { try? FileManager.default.removeItem(at: baseHome) }

        let bus = ExecutionEventBus()
        let orchestrator = ClioOrchestrator(eventBus: bus, baseNodeHome: baseHome, maxConcurrencyOverride: 4)
        let tracker = ConcurrencyTracker()

        let nodes = [
            SubtaskNode(id: "w1", role: "researcher", goal: "Research A"),
            SubtaskNode(id: "w2", role: "researcher", goal: "Research B"),
            SubtaskNode(id: "w3", role: "researcher", goal: "Research C"),
            SubtaskNode(id: "synth", role: "synthesizer", goal: "Combine A, B, C", dependsOn: ["w1", "w2", "w3"])
        ]

        let outcome = try await orchestrator.execute(taskID: "task-parallel", nodes: nodes) { context in
            _ = await tracker.enter(id: context.node.id)
            try? await Task.sleep(nanoseconds: 60_000_000)
            await context.onStep(1, "Completed \(context.node.id)", true)
            await tracker.exit()

            if context.node.id == "synth" {
                let deps = context.dependencyOutputs.keys.sorted().joined(separator: ",")
                return ClioWorkerResult(success: true, output: "Merged(\(deps))", stepCount: 1, verified: true)
            }
            return ClioWorkerResult(success: true, output: "Result-\(context.node.id)", stepCount: 1, verified: true)
        }

        XCTAssertTrue(outcome.succeeded)
        XCTAssertFalse(outcome.cancelled)
        XCTAssertNil(outcome.abortedByWorkerID)
        XCTAssertEqual(outcome.results.count, 4)

        let peak = await tracker.peakConcurrency()
        XCTAssertGreaterThanOrEqual(peak, 2)
        XCTAssertLessThanOrEqual(peak, 4)

        let synth = outcome.results.first(where: { $0.nodeID == "synth" })
        XCTAssertEqual(synth?.waveIndex, 1)
        XCTAssertEqual(synth?.output, "Merged(w1,w2,w3)")

        let events = await bus.recentEvents()
        XCTAssertTrue(events.contains(where: {
            if case .taskStarted(let id, let total, _) = $0 { return id == "task-parallel" && total == 4 }
            return false
        }))
        XCTAssertTrue(events.contains(where: {
            if case .waveCompleted(let id, let wave, let completed, _) = $0 {
                return id == "task-parallel" && wave == 0 && completed == 3
            }
            return false
        }))
        XCTAssertTrue(events.contains(where: {
            if case .taskCompleted(let id, let ok, let completed, let failed, let skipped) = $0 {
                return id == "task-parallel" && ok && completed == 4 && failed == 0 && skipped == 0
            }
            return false
        }))
    }

    func testMemoryBudgetedSchedulerCapsConcurrency() async throws {
        let gib: UInt64 = 1_073_741_824

        XCTAssertEqual(
            MemoryBudgetedScheduler.recommendedConcurrency(
                taskCount: 5,
                physicalMemoryBytes: 4 * gib,
                availableMemoryBytes: 3 * gib
            ),
            1
        )
        XCTAssertEqual(
            MemoryBudgetedScheduler.recommendedConcurrency(
                taskCount: 5,
                physicalMemoryBytes: 32 * gib,
                availableMemoryBytes: 1 * gib
            ),
            1
        )
        XCTAssertEqual(
            MemoryBudgetedScheduler.recommendedConcurrency(
                taskCount: 5,
                physicalMemoryBytes: 32 * gib,
                availableMemoryBytes: 3 * gib
            ),
            2
        )
        XCTAssertEqual(
            MemoryBudgetedScheduler.recommendedConcurrency(
                taskCount: 5,
                physicalMemoryBytes: 32 * gib,
                availableMemoryBytes: 5 * gib
            ),
            3
        )
        XCTAssertEqual(
            MemoryBudgetedScheduler.recommendedConcurrency(
                taskCount: 6,
                physicalMemoryBytes: 32 * gib,
                availableMemoryBytes: 12 * gib
            ),
            4
        )
        XCTAssertEqual(
            MemoryBudgetedScheduler.recommendedConcurrency(
                taskCount: 2,
                physicalMemoryBytes: 64 * gib,
                availableMemoryBytes: 32 * gib
            ),
            2
        )

        let baseHome = try makeTempBaseHome()
        defer { try? FileManager.default.removeItem(at: baseHome) }

        let tracker = ConcurrencyTracker()
        let orchestrator = ClioOrchestrator(baseNodeHome: baseHome, maxConcurrencyOverride: 2)
        let nodes = (1...4).map { SubtaskNode(id: "cap-\($0)", goal: "Task \($0)") }

        let outcome = try await orchestrator.execute(nodes: nodes) { context in
            _ = await tracker.enter(id: context.node.id)
            try? await Task.sleep(nanoseconds: 40_000_000)
            await tracker.exit()
            return ClioWorkerResult(success: true, output: "ok", stepCount: 1)
        }

        XCTAssertTrue(outcome.succeeded)
        XCTAssertEqual(outcome.maxConcurrencyUsed, 2)
        let peak = await tracker.peakConcurrency()
        XCTAssertLessThanOrEqual(peak, 2)
    }

    func testPerWorkerWorkspaceAndClipboardIsolation() async throws {
        let baseHome = try makeTempBaseHome()
        defer { try? FileManager.default.removeItem(at: baseHome) }

        let orchestrator = ClioOrchestrator(baseNodeHome: baseHome, maxConcurrencyOverride: 2)
        let nodes = [
            SubtaskNode(id: "alpha", role: "writer", goal: "Write alpha artifacts"),
            SubtaskNode(id: "beta", role: "writer", goal: "Write beta artifacts")
        ]

        let outcome = try await orchestrator.execute(nodes: nodes) { context in
            let writeFile = await AgentToolRegistry.execute(
                toolName: "noca_file_write",
                arguments: [
                    "path": .string("shared_name.txt"),
                    "content": .string("payload-\(context.node.id)")
                ],
                nodeHome: context.nodeHome
            )
            let writeClip = await AgentToolRegistry.execute(
                toolName: "noca_clipboard_write",
                arguments: ["text": .string("clip-\(context.node.id)")],
                nodeHome: context.nodeHome
            )
            try? await Task.sleep(nanoseconds: 40_000_000)
            let readFile = await AgentToolRegistry.execute(
                toolName: "noca_file_read",
                arguments: ["path": .string("shared_name.txt")],
                nodeHome: context.nodeHome
            )
            let readClip = await AgentToolRegistry.execute(
                toolName: "noca_clipboard_read",
                arguments: [:],
                nodeHome: context.nodeHome
            )
            let ok = writeFile.success && writeClip.success && readFile.success && readClip.success
            return ClioWorkerResult(
                success: ok,
                output: "\(readFile.output)|\(readClip.output)",
                stepCount: 4
            )
        }

        XCTAssertTrue(outcome.succeeded)
        let alpha = outcome.results.first(where: { $0.nodeID == "alpha" })
        let beta = outcome.results.first(where: { $0.nodeID == "beta" })
        XCTAssertTrue(alpha?.nodeHomePath.hasSuffix("/agents/alpha") == true)
        XCTAssertTrue(beta?.nodeHomePath.hasSuffix("/agents/beta") == true)
        XCTAssertTrue(alpha?.output.contains("payload-alpha") == true)
        XCTAssertTrue(alpha?.output.contains("clip-alpha") == true)
        XCTAssertTrue(beta?.output.contains("payload-beta") == true)
        XCTAssertTrue(beta?.output.contains("clip-beta") == true)
    }

    func testFailurePoliciesRetryFallbackSkipAndAbort() async throws {
        let baseHome = try makeTempBaseHome()
        defer { try? FileManager.default.removeItem(at: baseHome) }

        // 1. Retry + Fallback + Skip
        let bus = ExecutionEventBus()
        let tracker = ConcurrencyTracker()
        let orchestrator = ClioOrchestrator(eventBus: bus, baseNodeHome: baseHome, maxConcurrencyOverride: 3)

        let nodes = [
            SubtaskNode(id: "retrying", goal: "Succeed on 3rd try", onFailure: .retry, maxRetries: 2),
            SubtaskNode(id: "falling_back", goal: "Primary fails", onFailure: .fallback, fallbackGoal: "Fallback succeeds"),
            SubtaskNode(id: "skipping", goal: "Always fails", onFailure: .skip),
            SubtaskNode(id: "downstream", goal: "Runs after skip", dependsOn: ["retrying", "falling_back", "skipping"])
        ]

        let outcome = try await orchestrator.execute(nodes: nodes) { context in
            let attempt = await tracker.enter(id: context.node.id)
            defer { Task { await tracker.exit() } }

            switch context.node.id {
            case "retrying":
                if attempt < 3 {
                    return ClioWorkerResult(success: false, output: "Transient error \(attempt)", stepCount: 1)
                }
                return ClioWorkerResult(success: true, output: "Recovered on attempt \(attempt)", stepCount: 1)
            case "falling_back":
                if context.node.goal == "Fallback succeeds" {
                    return ClioWorkerResult(success: true, output: "Fallback output", stepCount: 1)
                }
                return ClioWorkerResult(success: false, output: "Primary failed", stepCount: 1)
            case "skipping":
                return ClioWorkerResult(success: false, output: "Optional failed", stepCount: 1)
            default:
                return ClioWorkerResult(success: true, output: "Downstream done", stepCount: 1)
            }
        }

        XCTAssertTrue(outcome.succeeded)
        let retrying = outcome.results.first(where: { $0.nodeID == "retrying" })
        let fallback = outcome.results.first(where: { $0.nodeID == "falling_back" })
        let skipped = outcome.results.first(where: { $0.nodeID == "skipping" })
        let downstream = outcome.results.first(where: { $0.nodeID == "downstream" })

        XCTAssertEqual(retrying?.status, .completed)
        XCTAssertEqual(retrying?.attempts, 3)
        XCTAssertEqual(fallback?.status, .completed)
        XCTAssertEqual(fallback?.usedFallback, true)
        XCTAssertEqual(skipped?.status, .skipped)
        XCTAssertEqual(downstream?.status, .completed)

        let events = await bus.recentEvents()
        let retryEventCount = events.filter {
            if case .retryAttempt(_, let workerID, _, _, _) = $0 { return workerID == "retrying" }
            return false
        }.count
        XCTAssertEqual(retryEventCount, 2)

        // 2. Abort stops wave & skips downstream
        let abortOrchestrator = ClioOrchestrator(baseNodeHome: baseHome, maxConcurrencyOverride: 2)
        let abortNodes = [
            SubtaskNode(id: "critical", goal: "Fails fatally", onFailure: .abort),
            SubtaskNode(id: "after_abort", goal: "Should not run", dependsOn: ["critical"])
        ]
        let abortOutcome = try await abortOrchestrator.execute(nodes: abortNodes) { context in
            if context.node.id == "critical" {
                return ClioWorkerResult(success: false, output: "Fatal error", stepCount: 1)
            }
            XCTFail("Downstream node should not execute after abort")
            return ClioWorkerResult(success: true, output: "unexpected", stepCount: 1)
        }

        XCTAssertFalse(abortOutcome.succeeded)
        XCTAssertEqual(abortOutcome.abortedByWorkerID, "critical")
        XCTAssertEqual(abortOutcome.results.first(where: { $0.nodeID == "critical" })?.status, .failed)
        XCTAssertEqual(abortOutcome.results.first(where: { $0.nodeID == "after_abort" })?.status, .failed)
    }

    func testCancellationPropagation() async throws {
        let baseHome = try makeTempBaseHome()
        defer { try? FileManager.default.removeItem(at: baseHome) }

        let orchestrator = ClioOrchestrator(baseNodeHome: baseHome, maxConcurrencyOverride: 2)
        let nodes = [
            SubtaskNode(id: "slow-1", goal: "Wait for cancel"),
            SubtaskNode(id: "slow-2", goal: "Wait for cancel"),
            SubtaskNode(id: "after", goal: "Never runs", dependsOn: ["slow-1", "slow-2"])
        ]

        let task = Task {
            try await orchestrator.execute(nodes: nodes) { context in
                while !Task.isCancelled {
                    try? await Task.sleep(nanoseconds: 10_000_000)
                }
                return ClioWorkerResult(success: false, output: "Cancelled", stepCount: 0)
            }
        }

        try? await Task.sleep(nanoseconds: 40_000_000)
        task.cancel()

        let outcome = try await task.value
        XCTAssertTrue(outcome.cancelled)
        XCTAssertFalse(outcome.succeeded)
    }

    func testDAGValidationAndRunnerIntegrationSurface() async {
        XCTAssertThrowsError(try ClioDAGPlanner.partitionIntoWaves([
            SubtaskNode(id: "a", goal: "A", dependsOn: ["b"]),
            SubtaskNode(id: "b", goal: "B", dependsOn: ["a"])
        ])) { error in
            XCTAssertEqual(error as? ClioDAGError, .cycleDetected(["a", "b"]))
        }

        XCTAssertThrowsError(try ClioDAGPlanner.partitionIntoWaves([
            SubtaskNode(id: "a", goal: "A", dependsOn: ["missing"])
        ])) { error in
            XCTAssertEqual(error as? ClioDAGError, .missingDependency(nodeID: "a", dependencyID: "missing"))
        }

        let parsed = try? ClioDAGPlanner.parseSubtasks(from: [
            "subtasks": .array([
                .object(["id": .string("s1"), "role": .string("research"), "goal": .string("Find facts"), "on_failure": .string("skip")]),
                .object(["id": .string("s2"), "goal": .string("Write summary"), "depends_on": .array([.string("s1")]), "max_retries": .int(2)])
            ])
        ])
        XCTAssertEqual(parsed?.count, 2)
        XCTAssertEqual(parsed?.first?.onFailure, .skip)
        XCTAssertEqual(parsed?.last?.dependsOn, ["s1"])
        XCTAssertEqual(parsed?.last?.maxRetries, 2)

        let dispatchToolName = await MainActor.run {
            let runner = AgentRunner()
            XCTAssertTrue(runner.activeWorkers.isEmpty)
            return AgentRunner.dispatchSubtasksTool.function.name
        }
        XCTAssertEqual(dispatchToolName, "dispatch_subtasks")
        XCTAssertEqual(AgentToolRegistry.humanReadableLabel(for: "dispatch_subtasks"), "Running parallel subtasks")
    }
}
