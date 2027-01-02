import Darwin
import Foundation

// MARK: - Sub-Agent Progress & Failure Policy

public enum SubAgentStatus: String, Sendable, Equatable {
    case queued
    case running
    case retrying
    case completed
    case failed
    case skipped
}

public struct SubAgentProgress: Identifiable, Sendable, Equatable {
    public let id: String
    public let role: String
    public let goal: String
    public var status: SubAgentStatus
    public var attempt: Int
    public var stepCount: Int
    public var lastStepSummary: String
    public var waveIndex: Int

    public init(
        id: String,
        role: String,
        goal: String,
        status: SubAgentStatus = .queued,
        attempt: Int = 0,
        stepCount: Int = 0,
        lastStepSummary: String = "",
        waveIndex: Int = 0
    ) {
        self.id = id
        self.role = role
        self.goal = goal
        self.status = status
        self.attempt = attempt
        self.stepCount = stepCount
        self.lastStepSummary = lastStepSummary
        self.waveIndex = waveIndex
    }
}

public enum SubtaskFailurePolicy: String, Codable, Sendable, Equatable {
    case retry
    case fallback
    case skip
    case abort
}

public struct SubtaskNode: Identifiable, Sendable, Equatable {
    public let id: String
    public let role: String
    public let goal: String
    public let dependsOn: [String]
    public let onFailure: SubtaskFailurePolicy
    public let maxRetries: Int
    public let fallbackGoal: String?

    public init(
        id: String,
        role: String = "worker",
        goal: String,
        dependsOn: [String] = [],
        onFailure: SubtaskFailurePolicy = .retry,
        maxRetries: Int = 1,
        fallbackGoal: String? = nil
    ) {
        self.id = id.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedRole = role.trimmingCharacters(in: .whitespacesAndNewlines)
        self.role = trimmedRole.isEmpty ? "worker" : trimmedRole
        self.goal = goal.trimmingCharacters(in: .whitespacesAndNewlines)
        self.dependsOn = dependsOn.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        self.onFailure = onFailure
        self.maxRetries = max(0, min(3, maxRetries))
        self.fallbackGoal = fallbackGoal?.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

// MARK: - Execution Event Bus

public enum ExecutionEvent: Sendable, Equatable {
    case taskStarted(taskID: String, totalSubtasks: Int, maxConcurrency: Int)
    case workerStarted(taskID: String, workerID: String, role: String, waveIndex: Int, attempt: Int)
    case stepCompleted(taskID: String, workerID: String, stepNumber: Int, summary: String, success: Bool)
    case retryAttempt(taskID: String, workerID: String, attempt: Int, maxRetries: Int, reason: String)
    case workerFailed(taskID: String, workerID: String, policy: SubtaskFailurePolicy, reason: String)
    case waveCompleted(taskID: String, waveIndex: Int, completedCount: Int, failedCount: Int)
    case taskCompleted(taskID: String, succeeded: Bool, completedCount: Int, failedCount: Int, skippedCount: Int)
}

public actor ExecutionEventBus {
    private var continuations: [UUID: AsyncStream<ExecutionEvent>.Continuation] = [:]
    private var history: [ExecutionEvent] = []
    private let maxHistoryCount = 500

    public init() {}

    public func emit(_ event: ExecutionEvent) {
        history.append(event)
        if history.count > maxHistoryCount {
            history.removeFirst(history.count - maxHistoryCount)
        }
        for continuation in continuations.values {
            continuation.yield(event)
        }
    }

    public func events() -> AsyncStream<ExecutionEvent> {
        let id = UUID()
        return AsyncStream { continuation in
            continuations[id] = continuation
            continuation.onTermination = { [weak self] _ in
                Task { await self?.removeContinuation(id: id) }
            }
        }
    }

    public func recentEvents() -> [ExecutionEvent] {
        history
    }

    public func clearHistory() {
        history.removeAll()
    }

    private func removeContinuation(id: UUID) {
        continuations.removeValue(forKey: id)
    }
}

// MARK: - Memory-Budgeted Scheduler

public struct MemoryBudgetedScheduler: Sendable {
    public static func currentAvailableMemoryBytes() -> UInt64 {
        var vmStats = vm_statistics64()
        var count = mach_msg_type_number_t(
            MemoryLayout<vm_statistics64_data_t>.stride / MemoryLayout<integer_t>.stride
        )
        let result = withUnsafeMutablePointer(to: &vmStats) { ptr in
            ptr.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { intPtr in
                host_statistics64(mach_host_self(), HOST_VM_INFO64, intPtr, &count)
            }
        }
        guard result == KERN_SUCCESS else {
            return ProcessInfo.processInfo.physicalMemory / 2
        }
        let pageSize = UInt64(max(4096, Int(getpagesize())))
        let availablePages = UInt64(vmStats.free_count) + UInt64(vmStats.inactive_count)
        return availablePages * pageSize
    }

    public static func recommendedConcurrency(
        taskCount: Int,
        physicalMemoryBytes: UInt64 = ProcessInfo.processInfo.physicalMemory,
        availableMemoryBytes: UInt64 = MemoryBudgetedScheduler.currentAvailableMemoryBytes()
    ) -> Int {
        guard taskCount > 1 else { return 1 }

        let gib: UInt64 = 1_073_741_824
        // On macOS, os_proc_available_memory() returns 0 when no jetsam limit applies.
        let effectiveAvailable = availableMemoryBytes > 0 ? availableMemoryBytes : (physicalMemoryBytes / 2)

        let physicalCap: Int
        switch physicalMemoryBytes {
        case ..<(8 * gib):
            physicalCap = 1
        case ..<(16 * gib):
            physicalCap = 2
        case ..<(24 * gib):
            physicalCap = 3
        default:
            physicalCap = 4
        }

        let availableCap: Int
        switch effectiveAvailable {
        case ..<(2 * gib):
            availableCap = 1
        case ..<(4 * gib):
            availableCap = 2
        case ..<(6 * gib):
            availableCap = 3
        default:
            availableCap = 4
        }

        let budget = min(physicalCap, availableCap)
        return max(1, min(4, min(taskCount, budget)))
    }
}

// MARK: - DAG Validation & Wave Partitioning

public enum ClioDAGError: Error, LocalizedError, Equatable, Sendable {
    case emptySubtasks
    case invalidNodeID(String)
    case emptyGoal(String)
    case duplicateNodeID(String)
    case missingDependency(nodeID: String, dependencyID: String)
    case selfDependency(String)
    case cycleDetected([String])

    public var errorDescription: String? {
        switch self {
        case .emptySubtasks:
            return "Subtask list cannot be empty."
        case .invalidNodeID(let id):
            return "Invalid subtask id '\(id)'."
        case .emptyGoal(let id):
            return "Subtask '\(id)' must have a non-empty goal."
        case .duplicateNodeID(let id):
            return "Duplicate subtask id '\(id)'."
        case .missingDependency(let nodeID, let dependencyID):
            return "Subtask '\(nodeID)' depends on unknown subtask '\(dependencyID)'."
        case .selfDependency(let id):
            return "Subtask '\(id)' cannot depend on itself."
        case .cycleDetected(let ids):
            return "Dependency cycle detected among subtasks: \(ids.joined(separator: ", "))."
        }
    }
}

public enum ClioDAGPlanner {
    public static func partitionIntoWaves(_ nodes: [SubtaskNode]) throws -> [[SubtaskNode]] {
        guard !nodes.isEmpty else {
            throw ClioDAGError.emptySubtasks
        }

        var nodeByID: [String: SubtaskNode] = [:]
        var orderIndex: [String: Int] = [:]
        for (idx, node) in nodes.enumerated() {
            guard !node.id.isEmpty else {
                throw ClioDAGError.invalidNodeID(node.id)
            }
            guard !node.goal.isEmpty else {
                throw ClioDAGError.emptyGoal(node.id)
            }
            guard nodeByID[node.id] == nil else {
                throw ClioDAGError.duplicateNodeID(node.id)
            }
            nodeByID[node.id] = node
            orderIndex[node.id] = idx
        }

        var inDegree: [String: Int] = [:]
        var dependents: [String: [String]] = [:]
        for node in nodes {
            let uniqueDeps = Array(Set(node.dependsOn))
            for dep in uniqueDeps {
                if dep == node.id {
                    throw ClioDAGError.selfDependency(node.id)
                }
                guard nodeByID[dep] != nil else {
                    throw ClioDAGError.missingDependency(nodeID: node.id, dependencyID: dep)
                }
                dependents[dep, default: []].append(node.id)
            }
            inDegree[node.id] = uniqueDeps.count
        }

        var currentWaveIDs = nodes
            .filter { (inDegree[$0.id] ?? 0) == 0 }
            .map(\.id)
        var waves: [[SubtaskNode]] = []
        var visitedCount = 0

        while !currentWaveIDs.isEmpty {
            let sortedWave = currentWaveIDs
                .compactMap { nodeByID[$0] }
                .sorted { (orderIndex[$0.id] ?? 0) < (orderIndex[$1.id] ?? 0) }
            waves.append(sortedWave)
            visitedCount += sortedWave.count

            var nextWaveIDs: [String] = []
            for node in sortedWave {
                for dependentID in dependents[node.id] ?? [] {
                    let remaining = (inDegree[dependentID] ?? 0) - 1
                    inDegree[dependentID] = remaining
                    if remaining == 0 {
                        nextWaveIDs.append(dependentID)
                    }
                }
            }
            currentWaveIDs = nextWaveIDs
        }

        if visitedCount != nodes.count {
            let remainingIDs = nodes.map(\.id).filter { (inDegree[$0] ?? 0) > 0 }
            throw ClioDAGError.cycleDetected(remainingIDs)
        }

        return waves
    }

    public static func parseSubtasks(from arguments: [String: JSONValue]) throws -> [SubtaskNode] {
        guard let rawItems = arguments["subtasks"]?.arrayValue, !rawItems.isEmpty else {
            throw ClioDAGError.emptySubtasks
        }

        var nodes: [SubtaskNode] = []
        nodes.reserveCapacity(rawItems.count)

        for (index, item) in rawItems.enumerated() {
            guard let obj = item.objectValue else {
                throw ClioDAGError.invalidNodeID("index_\(index)")
            }
            let rawID = obj["id"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines)
            let id = (rawID?.isEmpty == false) ? rawID! : "worker-\(index + 1)"
            let role = obj["role"]?.stringValue ?? "worker"
            let goal = obj["goal"]?.stringValue ?? ""
            let deps = obj["depends_on"]?.arrayValue?.compactMap(\.stringValue) ?? []
            let policyRaw = obj["on_failure"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? "retry"
            let policy = SubtaskFailurePolicy(rawValue: policyRaw) ?? .retry
            let maxRetries = obj["max_retries"]?.intValue ?? 1
            let fallbackGoal = obj["fallback_goal"]?.stringValue

            nodes.append(SubtaskNode(
                id: id,
                role: role,
                goal: goal,
                dependsOn: deps,
                onFailure: policy,
                maxRetries: maxRetries,
                fallbackGoal: fallbackGoal
            ))
        }

        _ = try partitionIntoWaves(nodes)
        return nodes
    }
}

// MARK: - Worker Context & Outcome Models

public struct ClioWorkerContext: Sendable {
    public let taskID: String
    public let node: SubtaskNode
    public let waveIndex: Int
    public let attempt: Int
    public let nodeHome: URL
    public let dependencyOutputs: [String: String]
    public let onStep: @Sendable (Int, String, Bool) async -> Void

    public init(
        taskID: String,
        node: SubtaskNode,
        waveIndex: Int,
        attempt: Int,
        nodeHome: URL,
        dependencyOutputs: [String: String],
        onStep: @escaping @Sendable (Int, String, Bool) async -> Void
    ) {
        self.taskID = taskID
        self.node = node
        self.waveIndex = waveIndex
        self.attempt = attempt
        self.nodeHome = nodeHome
        self.dependencyOutputs = dependencyOutputs
        self.onStep = onStep
    }
}

public struct ClioWorkerResult: Sendable, Equatable {
    public let success: Bool
    public let output: String
    public let stepCount: Int
    public let verified: Bool

    public init(success: Bool, output: String, stepCount: Int = 0, verified: Bool = false) {
        self.success = success
        self.output = output
        self.stepCount = stepCount
        self.verified = verified
    }
}

public struct SubtaskExecutionResult: Identifiable, Sendable, Equatable {
    public var id: String { nodeID }
    public let nodeID: String
    public let role: String
    public let waveIndex: Int
    public let status: SubAgentStatus
    public let output: String
    public let stepCount: Int
    public let attempts: Int
    public let usedFallback: Bool
    public let verified: Bool
    public let nodeHomePath: String

    public init(
        nodeID: String,
        role: String,
        waveIndex: Int,
        status: SubAgentStatus,
        output: String,
        stepCount: Int,
        attempts: Int,
        usedFallback: Bool = false,
        verified: Bool = false,
        nodeHomePath: String
    ) {
        self.nodeID = nodeID
        self.role = role
        self.waveIndex = waveIndex
        self.status = status
        self.output = output
        self.stepCount = stepCount
        self.attempts = attempts
        self.usedFallback = usedFallback
        self.verified = verified
        self.nodeHomePath = nodeHomePath
    }
}

public struct ClioOrchestrationOutcome: Sendable, Equatable {
    public let taskID: String
    public let succeeded: Bool
    public let cancelled: Bool
    public let abortedByWorkerID: String?
    public let maxConcurrencyUsed: Int
    public let results: [SubtaskExecutionResult]
    public let summary: String
}

// MARK: - Orchestrator

private actor ClioProgressState {
    private var progressByID: [String: SubAgentProgress]
    private let orderedIDs: [String]
    private var resultsByID: [String: SubtaskExecutionResult] = [:]

    init(nodes: [SubtaskNode], waveIndexByID: [String: Int]) {
        self.orderedIDs = nodes.map(\.id)
        var initial: [String: SubAgentProgress] = [:]
        for node in nodes {
            initial[node.id] = SubAgentProgress(
                id: node.id,
                role: node.role,
                goal: node.goal,
                status: .queued,
                attempt: 0,
                stepCount: 0,
                lastStepSummary: "",
                waveIndex: waveIndexByID[node.id] ?? 0
            )
        }
        self.progressByID = initial
    }

    func update(
        id: String,
        status: SubAgentStatus? = nil,
        attempt: Int? = nil,
        stepCount: Int? = nil,
        lastStepSummary: String? = nil
    ) -> [SubAgentProgress] {
        if var entry = progressByID[id] {
            if let status { entry.status = status }
            if let attempt { entry.attempt = attempt }
            if let stepCount { entry.stepCount = stepCount }
            if let lastStepSummary { entry.lastStepSummary = lastStepSummary }
            progressByID[id] = entry
        }
        return orderedIDs.compactMap { progressByID[$0] }
    }

    func recordResult(_ result: SubtaskExecutionResult) {
        resultsByID[result.nodeID] = result
    }

    func dependencyOutputs(for dependencies: [String]) -> (outputs: [String: String], failedDep: String?) {
        var outputs: [String: String] = [:]
        for dep in dependencies {
            if let res = resultsByID[dep] {
                if res.status == .failed {
                    return (outputs, dep)
                }
                outputs[dep] = res.status == .skipped ? "(skipped: \(res.output))" : res.output
            }
        }
        return (outputs, nil)
    }

    func orderedResults() -> [SubtaskExecutionResult] {
        orderedIDs.compactMap { resultsByID[$0] }
    }

    func markRemainingCancelled(nodeByID: [String: SubtaskNode], waveIndexByID: [String: Int], baseNodeHome: URL?) -> [SubAgentProgress] {
        for id in orderedIDs where resultsByID[id] == nil {
            let node = nodeByID[id]
            let wave = waveIndexByID[id] ?? 0
            let homePath = ClioOrchestrator.workerNodeHome(workerID: id, baseNodeHome: baseNodeHome).path
            resultsByID[id] = SubtaskExecutionResult(
                nodeID: id,
                role: node?.role ?? "worker",
                waveIndex: wave,
                status: .failed,
                output: "Cancelled.",
                stepCount: 0,
                attempts: 0,
                nodeHomePath: homePath
            )
            if var entry = progressByID[id] {
                entry.status = .failed
                entry.lastStepSummary = "Cancelled"
                progressByID[id] = entry
            }
        }
        return orderedIDs.compactMap { progressByID[$0] }
    }
}

public final class ClioOrchestrator: Sendable {
    public typealias WorkerExecutor = @Sendable (ClioWorkerContext) async -> ClioWorkerResult
    public typealias ProgressHandler = @Sendable ([SubAgentProgress]) async -> Void

    public let eventBus: ExecutionEventBus
    private let baseNodeHome: URL?
    private let maxConcurrencyOverride: Int?

    public init(
        eventBus: ExecutionEventBus = ExecutionEventBus(),
        baseNodeHome: URL? = nil,
        maxConcurrencyOverride: Int? = nil
    ) {
        self.eventBus = eventBus
        self.baseNodeHome = baseNodeHome
        self.maxConcurrencyOverride = maxConcurrencyOverride
    }

    public static func workerNodeHome(workerID: String, baseNodeHome: URL? = nil) -> URL {
        let sanitized = sanitizeWorkerID(workerID)
        let root = baseNodeHome ?? MorphMiniComputer.nodeHomeURL()
        return root
            .appendingPathComponent("agents", isDirectory: true)
            .appendingPathComponent(sanitized, isDirectory: true)
    }

    public static func sanitizeWorkerID(_ rawID: String) -> String {
        let maxBaseBytes = 64
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_"))
        let mapped = rawID.unicodeScalars.map { allowed.contains($0) ? Character($0) : "-" }
        let collapsed = String(mapped).trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        let base = collapsed.isEmpty ? "worker" : collapsed
        if base == rawID && rawID.utf8.count <= maxBaseBytes {
            return base
        }

        var truncated = ""
        var byteCount = 0
        for ch in base {
            let chBytes = ch.utf8.count
            if byteCount + chBytes > maxBaseBytes {
                break
            }
            truncated.append(ch)
            byteCount += chBytes
        }
        let cleanPrefix = truncated.trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        let prefix = cleanPrefix.isEmpty ? "worker" : cleanPrefix
        return "\(prefix)-\(shortHash(rawID))"
    }

    private static func shortHash(_ input: String) -> String {
        var hash: UInt64 = 0xcbf29ce484222325
        for byte in input.utf8 {
            hash ^= UInt64(byte)
            hash &*= 0x100000001b3
        }
        return String(format: "%012llx", hash & 0xffff_ffff_ffff)
    }

    public func execute(
        taskID: String = UUID().uuidString,
        nodes: [SubtaskNode],
        onProgress: ProgressHandler? = nil,
        workerExecutor: @escaping WorkerExecutor
    ) async throws -> ClioOrchestrationOutcome {
        let waves = try ClioDAGPlanner.partitionIntoWaves(nodes)
        let maxConcurrency = maxConcurrencyOverride.map { max(1, min(4, $0)) }
            ?? MemoryBudgetedScheduler.recommendedConcurrency(taskCount: nodes.count)

        var waveIndexByID: [String: Int] = [:]
        var nodeByID: [String: SubtaskNode] = [:]
        for (waveIndex, wave) in waves.enumerated() {
            for node in wave {
                waveIndexByID[node.id] = waveIndex
                nodeByID[node.id] = node
            }
        }

        let state = ClioProgressState(nodes: nodes, waveIndexByID: waveIndexByID)
        await eventBus.emit(.taskStarted(taskID: taskID, totalSubtasks: nodes.count, maxConcurrency: maxConcurrency))

        var abortedByWorkerID: String?
        var wasCancelled = false

        for (waveIndex, wave) in waves.enumerated() {
            if Task.isCancelled || abortedByWorkerID != nil {
                wasCancelled = Task.isCancelled
                break
            }

            var waveCompletedCount = 0
            var waveFailedCount = 0

            await withTaskGroup(of: SubtaskExecutionResult.self) { group in
                var nextIndex = 0
                let initialBatch = min(maxConcurrency, wave.count)

                while nextIndex < initialBatch {
                    let node = wave[nextIndex]
                    nextIndex += 1
                    group.addTask {
                        await self.runSingleNode(
                            taskID: taskID,
                            node: node,
                            waveIndex: waveIndex,
                            state: state,
                            onProgress: onProgress,
                            workerExecutor: workerExecutor
                        )
                    }
                }

                while let result = await group.next() {
                    await state.recordResult(result)
                    if result.status == .completed || result.status == .skipped {
                        waveCompletedCount += 1
                    } else {
                        waveFailedCount += 1
                    }

                    if result.status == .failed,
                       let node = nodeByID[result.nodeID],
                       node.onFailure == .abort {
                        abortedByWorkerID = result.nodeID
                        group.cancelAll()
                    } else if !Task.isCancelled && abortedByWorkerID == nil && nextIndex < wave.count {
                        let node = wave[nextIndex]
                        nextIndex += 1
                        group.addTask {
                            await self.runSingleNode(
                                taskID: taskID,
                                node: node,
                                waveIndex: waveIndex,
                                state: state,
                                onProgress: onProgress,
                                workerExecutor: workerExecutor
                            )
                        }
                    }
                }
            }

            await eventBus.emit(.waveCompleted(
                taskID: taskID,
                waveIndex: waveIndex,
                completedCount: waveCompletedCount,
                failedCount: waveFailedCount
            ))

            if Task.isCancelled {
                wasCancelled = true
                break
            }
        }

        if wasCancelled || abortedByWorkerID != nil {
            let snapshot = await state.markRemainingCancelled(
                nodeByID: nodeByID,
                waveIndexByID: waveIndexByID,
                baseNodeHome: baseNodeHome
            )
            if let onProgress {
                await onProgress(snapshot)
            }
        }

        let ordered = await state.orderedResults()
        let completedCount = ordered.filter { $0.status == .completed }.count
        let failedCount = ordered.filter { $0.status == .failed }.count
        let skippedCount = ordered.filter { $0.status == .skipped }.count
        let overallSuccess = !wasCancelled && abortedByWorkerID == nil && failedCount == 0

        await eventBus.emit(.taskCompleted(
            taskID: taskID,
            succeeded: overallSuccess,
            completedCount: completedCount,
            failedCount: failedCount,
            skippedCount: skippedCount
        ))

        let summary = Self.formatSummary(
            results: ordered,
            succeeded: overallSuccess,
            cancelled: wasCancelled,
            abortedByWorkerID: abortedByWorkerID
        )

        return ClioOrchestrationOutcome(
            taskID: taskID,
            succeeded: overallSuccess,
            cancelled: wasCancelled,
            abortedByWorkerID: abortedByWorkerID,
            maxConcurrencyUsed: maxConcurrency,
            results: ordered,
            summary: summary
        )
    }

    private func runSingleNode(
        taskID: String,
        node: SubtaskNode,
        waveIndex: Int,
        state: ClioProgressState,
        onProgress: ProgressHandler?,
        workerExecutor: @escaping WorkerExecutor
    ) async -> SubtaskExecutionResult {
        let nodeHome = Self.workerNodeHome(workerID: node.id, baseNodeHome: baseNodeHome)
        MorphMiniComputer.provisionNode(at: nodeHome)

        let (dependencyOutputs, failedDep) = await state.dependencyOutputs(for: node.dependsOn)
        if let failedDep {
            let reason = "Dependency '\(failedDep)' failed."
            let snapshot = await state.update(id: node.id, status: .failed, lastStepSummary: reason)
            if let onProgress { await onProgress(snapshot) }
            await eventBus.emit(.workerFailed(taskID: taskID, workerID: node.id, policy: node.onFailure, reason: reason))
            return SubtaskExecutionResult(
                nodeID: node.id,
                role: node.role,
                waveIndex: waveIndex,
                status: .failed,
                output: reason,
                stepCount: 0,
                attempts: 0,
                nodeHomePath: nodeHome.path
            )
        }

        let maxAttempts = node.onFailure == .retry ? (1 + node.maxRetries) : 1
        var totalSteps = 0
        var lastOutput = ""
        var attemptsRun = 0

        for attempt in 1...maxAttempts {
            if Task.isCancelled {
                let snapshot = await state.update(id: node.id, status: .failed, lastStepSummary: "Cancelled")
                if let onProgress { await onProgress(snapshot) }
                return SubtaskExecutionResult(
                    nodeID: node.id,
                    role: node.role,
                    waveIndex: waveIndex,
                    status: .failed,
                    output: "Cancelled.",
                    stepCount: totalSteps,
                    attempts: attemptsRun,
                    nodeHomePath: nodeHome.path
                )
            }

            attemptsRun = attempt
            let status: SubAgentStatus = attempt > 1 ? .retrying : .running
            let snapshot = await state.update(id: node.id, status: status, attempt: attempt)
            if let onProgress { await onProgress(snapshot) }
            await eventBus.emit(.workerStarted(
                taskID: taskID,
                workerID: node.id,
                role: node.role,
                waveIndex: waveIndex,
                attempt: attempt
            ))

            let context = ClioWorkerContext(
                taskID: taskID,
                node: node,
                waveIndex: waveIndex,
                attempt: attempt,
                nodeHome: nodeHome,
                dependencyOutputs: dependencyOutputs,
                onStep: { stepNumber, summary, success in
                    let snap = await state.update(id: node.id, stepCount: stepNumber, lastStepSummary: summary)
                    if let onProgress { await onProgress(snap) }
                    await self.eventBus.emit(.stepCompleted(
                        taskID: taskID,
                        workerID: node.id,
                        stepNumber: stepNumber,
                        summary: summary,
                        success: success
                    ))
                }
            )

            let workerResult = await workerExecutor(context)
            totalSteps += workerResult.stepCount
            lastOutput = workerResult.output

            if Task.isCancelled {
                let snap = await state.update(id: node.id, status: .failed, stepCount: totalSteps, lastStepSummary: "Cancelled")
                if let onProgress { await onProgress(snap) }
                return SubtaskExecutionResult(
                    nodeID: node.id,
                    role: node.role,
                    waveIndex: waveIndex,
                    status: .failed,
                    output: "Cancelled.",
                    stepCount: totalSteps,
                    attempts: attemptsRun,
                    nodeHomePath: nodeHome.path
                )
            }

            if workerResult.success {
                let snap = await state.update(
                    id: node.id,
                    status: .completed,
                    stepCount: totalSteps,
                    lastStepSummary: workerResult.output
                )
                if let onProgress { await onProgress(snap) }
                return SubtaskExecutionResult(
                    nodeID: node.id,
                    role: node.role,
                    waveIndex: waveIndex,
                    status: .completed,
                    output: workerResult.output,
                    stepCount: totalSteps,
                    attempts: attemptsRun,
                    verified: workerResult.verified,
                    nodeHomePath: nodeHome.path
                )
            }

            if attempt < maxAttempts {
                await eventBus.emit(.retryAttempt(
                    taskID: taskID,
                    workerID: node.id,
                    attempt: attempt,
                    maxRetries: node.maxRetries,
                    reason: workerResult.output
                ))
            }
        }

        switch node.onFailure {
        case .fallback:
            let fallbackText = (node.fallbackGoal?.isEmpty == false)
                ? node.fallbackGoal!
                : "Provide a concise fallback summary for: \(node.goal)"
            let fallbackNode = SubtaskNode(
                id: node.id,
                role: node.role,
                goal: fallbackText,
                dependsOn: node.dependsOn,
                onFailure: .abort,
                maxRetries: 0
            )
            let fallbackAttempt = attemptsRun + 1
            let snap = await state.update(id: node.id, status: .retrying, attempt: fallbackAttempt)
            if let onProgress { await onProgress(snap) }
            await eventBus.emit(.workerStarted(
                taskID: taskID,
                workerID: node.id,
                role: node.role,
                waveIndex: waveIndex,
                attempt: fallbackAttempt
            ))

            let priorSteps = totalSteps
            let fallbackContext = ClioWorkerContext(
                taskID: taskID,
                node: fallbackNode,
                waveIndex: waveIndex,
                attempt: fallbackAttempt,
                nodeHome: nodeHome,
                dependencyOutputs: dependencyOutputs,
                onStep: { stepNumber, summary, success in
                    let s = await state.update(id: node.id, stepCount: priorSteps + stepNumber, lastStepSummary: summary)
                    if let onProgress { await onProgress(s) }
                    await self.eventBus.emit(.stepCompleted(
                        taskID: taskID,
                        workerID: node.id,
                        stepNumber: stepNumber,
                        summary: summary,
                        success: success
                    ))
                }
            )
            let fallbackResult = await workerExecutor(fallbackContext)
            totalSteps += fallbackResult.stepCount
            if fallbackResult.success {
                let doneSnap = await state.update(
                    id: node.id,
                    status: .completed,
                    stepCount: totalSteps,
                    lastStepSummary: fallbackResult.output
                )
                if let onProgress { await onProgress(doneSnap) }
                return SubtaskExecutionResult(
                    nodeID: node.id,
                    role: node.role,
                    waveIndex: waveIndex,
                    status: .completed,
                    output: fallbackResult.output,
                    stepCount: totalSteps,
                    attempts: fallbackAttempt,
                    usedFallback: true,
                    verified: fallbackResult.verified,
                    nodeHomePath: nodeHome.path
                )
            }
            lastOutput = fallbackResult.output
            let failSnap = await state.update(id: node.id, status: .failed, stepCount: totalSteps, lastStepSummary: lastOutput)
            if let onProgress { await onProgress(failSnap) }
            await eventBus.emit(.workerFailed(taskID: taskID, workerID: node.id, policy: .fallback, reason: lastOutput))
            return SubtaskExecutionResult(
                nodeID: node.id,
                role: node.role,
                waveIndex: waveIndex,
                status: .failed,
                output: lastOutput,
                stepCount: totalSteps,
                attempts: fallbackAttempt,
                usedFallback: true,
                nodeHomePath: nodeHome.path
            )

        case .skip:
            let skipSnap = await state.update(id: node.id, status: .skipped, stepCount: totalSteps, lastStepSummary: lastOutput)
            if let onProgress { await onProgress(skipSnap) }
            await eventBus.emit(.workerFailed(taskID: taskID, workerID: node.id, policy: .skip, reason: lastOutput))
            return SubtaskExecutionResult(
                nodeID: node.id,
                role: node.role,
                waveIndex: waveIndex,
                status: .skipped,
                output: lastOutput,
                stepCount: totalSteps,
                attempts: attemptsRun,
                verified: true,
                nodeHomePath: nodeHome.path
            )

        case .retry, .abort:
            let failSnap = await state.update(id: node.id, status: .failed, stepCount: totalSteps, lastStepSummary: lastOutput)
            if let onProgress { await onProgress(failSnap) }
            await eventBus.emit(.workerFailed(taskID: taskID, workerID: node.id, policy: node.onFailure, reason: lastOutput))
            return SubtaskExecutionResult(
                nodeID: node.id,
                role: node.role,
                waveIndex: waveIndex,
                status: .failed,
                output: lastOutput,
                stepCount: totalSteps,
                attempts: attemptsRun,
                nodeHomePath: nodeHome.path
            )
        }
    }

    private static func formatSummary(
        results: [SubtaskExecutionResult],
        succeeded: Bool,
        cancelled: Bool,
        abortedByWorkerID: String?
    ) -> String {
        var lines: [String] = []
        if cancelled {
            lines.append("Parallel orchestration cancelled.")
        } else if let abortedByWorkerID {
            lines.append("Parallel orchestration aborted by '\(abortedByWorkerID)'.")
        } else {
            lines.append(succeeded ? "Parallel subtasks completed (\(results.count)/\(results.count))." : "Parallel subtasks finished with failures.")
        }
        for res in results {
            let fallbackTag = res.usedFallback ? " [fallback]" : ""
            lines.append("- [\(res.nodeID) (\(res.role)) | \(res.status.rawValue)\(fallbackTag) | \(res.stepCount) steps]: \(res.output)")
        }
        return lines.joined(separator: "\n")
    }
}
