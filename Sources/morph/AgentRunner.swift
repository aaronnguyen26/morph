import AppKit
import Foundation

// MARK: - Step & Approval Models

public enum AgentStepStatus: String, Sendable, Equatable {
    case running
    case pendingApproval
    case succeeded
    case failed
    case denied
}

public struct AgentStepReceipt: Identifiable, Sendable, Equatable {
    public let id: UUID
    public let stepNumber: Int
    public let toolName: String
    public let argumentsSummary: String
    public var status: AgentStepStatus
    public var summary: String
    public var verified: Bool
    public var output: String
    public var durationMs: Int?
    public let timestamp: Date

    public init(
        id: UUID = UUID(),
        stepNumber: Int,
        toolName: String,
        argumentsSummary: String,
        status: AgentStepStatus,
        summary: String = "",
        verified: Bool = false,
        output: String = "",
        durationMs: Int? = nil,
        timestamp: Date = Date()
    ) {
        self.id = id
        self.stepNumber = stepNumber
        self.toolName = toolName
        self.argumentsSummary = argumentsSummary
        self.status = status
        self.summary = summary
        self.verified = verified
        self.output = output
        self.durationMs = durationMs
        self.timestamp = timestamp
    }
}

public struct AgentApprovalRequest: Identifiable, Sendable, Equatable {
    public let id: UUID
    public let toolName: String
    public let argumentsSummary: String
    public let reason: String

    public init(
        id: UUID = UUID(),
        toolName: String,
        argumentsSummary: String,
        reason: String
    ) {
        self.id = id
        self.toolName = toolName
        self.argumentsSummary = argumentsSummary
        self.reason = reason
    }
}

// MARK: - Model Router

public enum ModelRouter: Sendable {
    /// Selects the fastest capable local model consistently to avoid GPU memory thrashing
    /// between large 27B models and the 12B multimodal model used by vision tools.
    public static func selectModel(for goal: String, availableModels: [String]) -> String {
        guard !availableModels.isEmpty else { return "" }
        _ = goal

        let preferredOrder = ["gemma4:12b", "gemma4", "gemma", "qwen3.8:27b", "qwen"]

        for candidate in preferredOrder {
            if let exact = availableModels.first(where: { $0.caseInsensitiveCompare(candidate) == .orderedSame }) {
                return exact
            }
            if let prefix = availableModels.first(where: { $0.lowercased().hasPrefix(candidate) }) {
                return prefix
            }
            if let match = availableModels.first(where: { $0.lowercased().contains(candidate) }) {
                return match
            }
        }

        return availableModels[0]
    }
}

// MARK: - AgentRunner

@MainActor
public final class AgentRunner: ObservableObject {
    public typealias ToolExecutor = @Sendable (_ toolName: String, _ arguments: [String: JSONValue]) async -> AgentToolResult
    public typealias IrreversibleChecker = @Sendable (_ toolName: String, _ arguments: [String: JSONValue]) -> String?
    public typealias ToolDefinitionsProvider = @Sendable () -> [OllamaTool]

    public static let preferredModels = ["qwen3.8:27b", "gemma4:12b"]
    public static let maxDelegationDepth = 2
    private static let maxToolOutputChars = 4000
    private static let maxConversationMessages = 28
    private static let identicalCallNudgeThreshold = 4
    private static let identicalCallStopThreshold = 5
    private static let verificationReminderPrompt = "Verify the effect of your last action with one read-only check before concluding."

    @Published public var availableModels: [String] = []
    @Published public var selectedModel: String = ""
    @Published public var isOllamaReachable: Bool = false
    @Published public var isRunning: Bool = false
    @Published public var steps: [AgentStepReceipt] = []
    @Published public var pendingApproval: AgentApprovalRequest?
    @Published public var finalAnswer: String?
    @Published public var errorMessage: String?

    /// Explicitly injected Ollama client (tests / custom endpoints). `nil`
    /// means use backend discovery instead.
    private let injectedClient: OllamaClient?
    /// Injected backend for tests; `nil` means discover Ollama → local Claude.
    private let injectedBackend: (any LocalModelBackend)?
    /// The backend that last answered discovery. `nil` until a prompt runs.
    private var activeBackend: (any LocalModelBackend)?
    private let maxSteps: Int?
    private let brainStore: SecondBrainStore
    private let allowUserDesktop: Bool
    private let toolDefinitionsProvider: ToolDefinitionsProvider
    private let irreversibleChecker: IrreversibleChecker
    private let toolExecutor: ToolExecutor

    private var runTask: Task<Void, Never>?
    private var runTaskID: UUID?
    private var lastDiscoveryError: String?
    private var approvalContinuation: CheckedContinuation<Bool, Never>?
    private var didYieldPanelForGUI: Bool = false

    public init(
        client: OllamaClient? = nil,
        maxSteps: Int? = nil,
        brainStore: SecondBrainStore = .shared,
        allowUserDesktop: Bool = false,
        toolDefinitionsProvider: ToolDefinitionsProvider? = nil,
        irreversibleChecker: @escaping IrreversibleChecker = { name, args in
            AgentToolRegistry.isIrreversible(toolName: name, arguments: args)
        },
        toolExecutor: ToolExecutor? = nil,
        backend: (any LocalModelBackend)? = nil
    ) {
        self.injectedClient = client
        self.injectedBackend = backend
        self.maxSteps = maxSteps.map { max(1, $0) }
        self.brainStore = brainStore
        self.allowUserDesktop = allowUserDesktop
        self.toolDefinitionsProvider = toolDefinitionsProvider ?? {
            // Read the NOCA flag at call time so toggling it in Settings
            // takes effect on the next run without restarting Morph.
            AgentToolRegistry.ollamaTools(
                includeUserDesktop: allowUserDesktop,
                includeNOCA: NOCAStore.shared.isEnabled
            )
        }
        self.irreversibleChecker = irreversibleChecker
        self.toolExecutor = toolExecutor ?? { name, args in
            await AgentToolRegistry.execute(
                toolName: name,
                arguments: args,
                brainStore: brainStore,
                allowUserDesktop: allowUserDesktop
            )
        }
    }

    // MARK: - Model Discovery

    public func refreshModels() async {
        // Prefer the backend that already answered; fall back to discovery
        // (Ollama → local Claude) and, if Ollama is down, auto-start it once.
        if let activeBackend, let names = try? await activeBackend.listModels(), !names.isEmpty {
            isOllamaReachable = true
            lastDiscoveryError = nil
            availableModels = names
            selectedModel = Self.choosePreferredModel(current: selectedModel, available: names)
            return
        }

        if let injectedBackend, let names = try? await injectedBackend.listModels(), !names.isEmpty {
            activeBackend = injectedBackend
            isOllamaReachable = true
            lastDiscoveryError = nil
            availableModels = names
            selectedModel = Self.choosePreferredModel(current: selectedModel, available: names)
            return
        }

        // An explicitly injected Ollama client (tests, custom endpoints)
        // takes precedence over probing the machine's default servers.
        if let injectedClient {
            let ollama = OllamaBackend(client: injectedClient)
            if let names = try? await ollama.listModels(), !names.isEmpty {
                activeBackend = ollama
                isOllamaReachable = true
                lastDiscoveryError = nil
                availableModels = names
                selectedModel = Self.choosePreferredModel(current: selectedModel, available: names)
                return
            }
        }

        if let discovered = await LocalModelDiscovery.discover() {
            activeBackend = discovered.backend
            isOllamaReachable = true
            lastDiscoveryError = nil
            availableModels = discovered.models
            selectedModel = Self.choosePreferredModel(current: selectedModel, available: discovered.models)
            return
        }

        // Ollama is opt-in only (MORPH_ALLOW_OLLAMA / MORPH_OLLAMA_BASE_URL).
        // When explicitly enabled and its server is down, start it once and
        // retry before giving up. By default Morph never touches Ollama.
        if !MorphEnvironment.isTestingEnvironment,
           LocalModelDiscovery.ollamaExplicitlyEnabled,
           await LocalModelDiscovery.startOllamaServerIfNeeded(),
           let discovered = await LocalModelDiscovery.discover() {
            activeBackend = discovered.backend
            isOllamaReachable = true
            lastDiscoveryError = nil
            availableModels = discovered.models
            selectedModel = Self.choosePreferredModel(current: selectedModel, available: discovered.models)
            return
        }

        isOllamaReachable = false
        lastDiscoveryError = LocalModelDiscovery.ollamaExplicitlyEnabled
            ? "No local model server is reachable. The local Claude (Magnitude) proxy was not found at \(MagnitudeClaudeBackend.environmentBaseURL.absoluteString) and Ollama was not found at \(LocalModelDiscovery.ollamaBaseURL.absoluteString). Start Magnitude or Ollama (`ollama serve`), then try again."
            : "The local Claude (Magnitude) model is not reachable at \(MagnitudeClaudeBackend.environmentBaseURL.absoluteString). Start Magnitude, then try again."
        availableModels = []
    }

    public static func choosePreferredModel(current: String, available: [String]) -> String {
        if !current.isEmpty, available.contains(current) {
            return current
        }
        for preferred in preferredModels {
            if let exact = available.first(where: { $0.caseInsensitiveCompare(preferred) == .orderedSame }) {
                return exact
            }
            if let prefixMatch = available.first(where: { $0.lowercased().hasPrefix(preferred.lowercased()) }) {
                return prefixMatch
            }
        }
        return available.first ?? ""
    }

    // MARK: - Execution

    @discardableResult
    public func submit(goal: String) -> Task<Void, Never> {
        let trimmedGoal = goal.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedGoal.isEmpty else {
            return Task { }
        }

        cancel()

        steps = []
        finalAnswer = nil
        errorMessage = nil
        pendingApproval = nil
        isRunning = true

        let taskID = UUID()
        runTaskID = taskID

        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            await self.executeLoop(goal: trimmedGoal, expectedTaskID: taskID)
        }
        runTask = task
        return task
    }

    public func clear() {
        cancel()
        steps = []
        finalAnswer = nil
        errorMessage = nil
        pendingApproval = nil
    }

    public func approvePending() {
        guard let continuation = approvalContinuation else { return }
        approvalContinuation = nil
        pendingApproval = nil
        continuation.resume(returning: true)
    }

    public func denyPending() {
        guard let continuation = approvalContinuation else { return }
        approvalContinuation = nil
        pendingApproval = nil
        continuation.resume(returning: false)
    }

    public func cancel() {
        runTaskID = nil
        runTask?.cancel()
        runTask = nil

        if let continuation = approvalContinuation {
            approvalContinuation = nil
            pendingApproval = nil
            continuation.resume(returning: false)
        } else {
            pendingApproval = nil
        }

        if isRunning {
            isRunning = false
        }
    }

    // MARK: - Agent Loop

    private struct LoopOutcome {
        let finalAnswer: String?
        let errorMessage: String?
        let stepCount: Int
        let verified: Bool
        let hitStepLimit: Bool
    }

    @discardableResult
    private func executeLoop(
        goal: String,
        maxSteps: Int? = nil,
        depth: Int = 0,
        expectedTaskID: UUID? = nil
    ) async -> LoopOutcome {
        let isRoot = (depth == 0)
        let stepLimit = maxSteps.map { max(1, $0) } ?? self.maxSteps
        let isCurrentRootRun: () -> Bool = {
            isRoot && (expectedTaskID == nil || self.runTaskID == expectedTaskID)
        }

        defer {
            if isCurrentRootRun() {
                if !MorphEnvironment.isTestingEnvironment && didYieldPanelForGUI {
                    didYieldPanelForGUI = false
                    if let controller = MorphController.shared, controller.isAgentPopupOpen {
                        controller.panel?.becomesKeyOnlyIfNeeded = false
                        controller.panel?.ignoresMouseEvents = false
                        controller.panel?.orderFrontRegardless()
                    }
                }
                isRunning = false
                runTask = nil
                runTaskID = nil
            }
        }

        if selectedModel.isEmpty && availableModels.isEmpty {
            await refreshModels()
        }

        guard !Task.isCancelled else {
            if isCurrentRootRun() { errorMessage = "Cancelled." }
            return LoopOutcome(finalAnswer: nil, errorMessage: "Cancelled.", stepCount: 0, verified: false, hitStepLimit: false)
        }

        if isRoot && !availableModels.isEmpty {
            let routed = ModelRouter.selectModel(for: goal, availableModels: availableModels)
            if !routed.isEmpty {
                selectedModel = routed
            }
        }

        guard !selectedModel.isEmpty else {
            let msg: String
            if let discoveryError = lastDiscoveryError, !discoveryError.isEmpty {
                msg = discoveryError
            } else if isOllamaReachable {
                msg = "The local Claude model returned no models. Restart Magnitude, then try again."
            } else {
                msg = "The local Claude (Magnitude) model is not reachable at \(MagnitudeClaudeBackend.environmentBaseURL.absoluteString). Start Magnitude, then try again."
            }
            if isCurrentRootRun() { errorMessage = msg }
            return LoopOutcome(finalAnswer: nil, errorMessage: msg, stepCount: 0, verified: false, hitStepLimit: false)
        }

        // Lazily adopt an injected client/backend without a discovery round
        // trip (tests preset `selectedModel` and skip `refreshModels`).
        if activeBackend == nil, let injectedBackend {
            activeBackend = injectedBackend
        } else if activeBackend == nil, let injectedClient {
            activeBackend = OllamaBackend(client: injectedClient)
        }
        guard let backend = activeBackend else {
            if isCurrentRootRun() { errorMessage = lastDiscoveryError ?? "No local model backend was discovered." }
            return LoopOutcome(finalAnswer: nil, errorMessage: lastDiscoveryError ?? "No local model backend was discovered.", stepCount: 0, verified: false, hitStepLimit: false)
        }

        let model = selectedModel
        let rawTools = toolDefinitionsProvider()
        let scopedTools = allowUserDesktop
            ? rawTools
            : rawTools.filter { !AgentToolRegistry.userDesktopToolNames.contains($0.function.name) }
        let tools = depth >= Self.maxDelegationDepth
            ? scopedTools.filter { $0.function.name != "delegate_subtask" }
            : scopedTools
        let memoryContext = brainStore.formattedContextBlock(for: goal, limit: 3)
        let basePrompt = Self.systemPrompt(allowUserDesktop: allowUserDesktop)
        let systemContent = memoryContext.map { "\(basePrompt)\n\n\($0)" } ?? basePrompt
        var messages: [OllamaChatMessage] = [
            OllamaChatMessage(role: "system", content: systemContent),
            OllamaChatMessage(role: "user", content: goal)
        ]

        var stepCounter = 0
        var toolsUsed: [String] = []
        var needsVerification = false
        var didInjectVerificationReminder = false
        var unverifiedMutationIndices: [Int] = []
        var lastToolCallName: String?
        var lastToolCallArgs: [String: JSONValue]?
        var consecutiveIdenticalCalls = 0
        var turnCount = 0
        var didBackendRecoveryAttempt = false

        while stepLimit.map({ turnCount < $0 }) ?? true {
            turnCount += 1
            guard !Task.isCancelled else {
                if isCurrentRootRun() { errorMessage = "Cancelled." }
                return LoopOutcome(finalAnswer: nil, errorMessage: "Cancelled.", stepCount: stepCounter, verified: false, hitStepLimit: false)
            }

            Self.trimConversationIfNeeded(&messages)

            let response: OllamaChatResponse
            do {
                response = try await backend.chat(
                    model: model,
                    messages: messages,
                    tools: tools.isEmpty ? nil : tools,
                    think: false
                )
                isOllamaReachable = true
            } catch OllamaClientError.cancelled {
                if isCurrentRootRun() { errorMessage = "Cancelled." }
                return LoopOutcome(finalAnswer: nil, errorMessage: "Cancelled.", stepCount: stepCounter, verified: false, hitStepLimit: false)
            } catch MagnitudeBackendError.cancelled {
                if isCurrentRootRun() { errorMessage = "Cancelled." }
                return LoopOutcome(finalAnswer: nil, errorMessage: "Cancelled.", stepCount: stepCounter, verified: false, hitStepLimit: false)
            } catch is CancellationError {
                if isCurrentRootRun() { errorMessage = "Cancelled." }
                return LoopOutcome(finalAnswer: nil, errorMessage: "Cancelled.", stepCount: stepCounter, verified: false, hitStepLimit: false)
            } catch {
                if (error is OllamaClientError || error is MagnitudeBackendError), !didBackendRecoveryAttempt {
                    // A dead backend mid-run: rediscover and retry this turn
                    // exactly once, then fail loudly instead of looping.
                    didBackendRecoveryAttempt = true
                    await refreshModels()
                    if activeBackend != nil, !availableModels.isEmpty {
                        continue
                    }
                    isOllamaReachable = false
                }
                let msg = error.localizedDescription
                if isCurrentRootRun() {
                    errorMessage = msg
                    if stepCounter > 0 {
                        brainStore.recordTaskOutcome(
                            goal: goal,
                            outcome: msg,
                            success: false,
                            stepCount: stepCounter,
                            toolsUsed: toolsUsed
                        )
                    }
                }
                return LoopOutcome(finalAnswer: nil, errorMessage: msg, stepCount: stepCounter, verified: false, hitStepLimit: false)
            }

            messages.append(response.message)

            guard let toolCalls = response.message.toolCalls, !toolCalls.isEmpty else {
                if needsVerification && !didInjectVerificationReminder {
                    didInjectVerificationReminder = true
                    messages.append(
                        OllamaChatMessage(
                            role: "user",
                            content: Self.verificationReminderPrompt
                        )
                    )
                    continue
                }

                let text = response.message.content.trimmingCharacters(in: .whitespacesAndNewlines)
                let answer = text.isEmpty ? "Completed." : text
                if isCurrentRootRun() {
                    finalAnswer = answer
                    brainStore.recordTaskOutcome(
                        goal: goal,
                        outcome: answer,
                        success: true,
                        stepCount: stepCounter,
                        toolsUsed: toolsUsed
                    )
                }
                return LoopOutcome(
                    finalAnswer: answer,
                    errorMessage: nil,
                    stepCount: stepCounter,
                    verified: !needsVerification,
                    hitStepLimit: false
                )
            }

            for toolCall in toolCalls {
                guard !Task.isCancelled else {
                    if isCurrentRootRun() { errorMessage = "Cancelled." }
                    return LoopOutcome(finalAnswer: nil, errorMessage: "Cancelled.", stepCount: stepCounter, verified: false, hitStepLimit: false)
                }

                let toolName = toolCall.function.name
                let args = toolCall.function.arguments

                if toolName == lastToolCallName && args == lastToolCallArgs {
                    consecutiveIdenticalCalls += 1
                } else {
                    lastToolCallName = toolName
                    lastToolCallArgs = args
                    consecutiveIdenticalCalls = 1
                }

                if consecutiveIdenticalCalls >= Self.identicalCallStopThreshold {
                    let loopMsg = "Stopped after repeating identical tool call `\(toolName)` \(consecutiveIdenticalCalls) times consecutively without progress. Review the tool steps above for observed results."
                    if isCurrentRootRun() {
                        finalAnswer = loopMsg
                        brainStore.recordTaskOutcome(
                            goal: goal,
                            outcome: loopMsg,
                            success: false,
                            stepCount: stepCounter,
                            toolsUsed: toolsUsed
                        )
                    }
                    return LoopOutcome(
                        finalAnswer: loopMsg,
                        errorMessage: nil,
                        stepCount: stepCounter,
                        verified: !needsVerification,
                        hitStepLimit: false
                    )
                }

                stepCounter += 1
                toolsUsed.append(toolName)
                let argSummary = Self.formatArgumentsSummary(args)
                let stepSummary = Self.formatStepSummary(toolName: toolName, arguments: args)

                let receiptIndex: Int?
                if isRoot {
                    let idx = steps.count
                    steps.append(
                        AgentStepReceipt(
                            stepNumber: stepCounter,
                            toolName: toolName,
                            argumentsSummary: argSummary,
                            status: .running,
                            summary: stepSummary,
                            verified: false
                        )
                    )
                    receiptIndex = idx
                } else {
                    receiptIndex = nil
                }

                if toolName != "delegate_subtask",
                   !(!allowUserDesktop && AgentToolRegistry.userDesktopToolNames.contains(toolName)),
                   let reason = irreversibleChecker(toolName, args) {
                    if let idx = receiptIndex {
                        steps[idx].status = .pendingApproval
                    }
                    let approved = await requestApproval(
                        toolName: toolName,
                        argumentsSummary: argSummary,
                        reason: reason
                    )

                    guard !Task.isCancelled else {
                        if let idx = receiptIndex, isCurrentRootRun() {
                            steps[idx].status = .denied
                            steps[idx].output = "Cancelled while awaiting approval."
                        }
                        if isCurrentRootRun() { errorMessage = "Cancelled." }
                        return LoopOutcome(finalAnswer: nil, errorMessage: "Cancelled.", stepCount: stepCounter, verified: false, hitStepLimit: false)
                    }

                    if !approved {
                        let denialMessage = "Action denied by user: \(reason)"
                        if let idx = receiptIndex {
                            steps[idx].status = .denied
                            steps[idx].output = denialMessage
                        }
                        messages.append(
                            OllamaChatMessage(
                                role: "tool",
                                content: denialMessage,
                                toolName: toolName
                            )
                        )
                        continue
                    }

                    if let idx = receiptIndex {
                        steps[idx].status = .running
                    }
                }

                let startTime = Date()
                let result: AgentToolResult
                var subOutcome: LoopOutcome?

                if toolName == "delegate_subtask" {
                    if depth >= Self.maxDelegationDepth {
                        result = AgentToolResult(
                            success: false,
                            output: "Subtask delegation depth limit (\(Self.maxDelegationDepth)) reached. Execute directly."
                        )
                    } else if let subGoal = args["goal"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines),
                              !subGoal.isEmpty {
                        let outcome = await executeLoop(goal: subGoal, maxSteps: nil, depth: depth + 1, expectedTaskID: expectedTaskID)
                        subOutcome = outcome
                        if let err = outcome.errorMessage {
                            result = AgentToolResult(
                                success: false,
                                output: "Subtask failed (\(outcome.stepCount) steps): \(err)"
                            )
                        } else if outcome.hitStepLimit {
                            result = AgentToolResult(
                                success: false,
                                output: "Subtask hit step limit (\(outcome.stepCount) steps, verified: \(outcome.verified)): \(outcome.finalAnswer ?? "Incomplete.")"
                            )
                        } else {
                            result = AgentToolResult(
                                success: true,
                                output: "Subtask (\(outcome.stepCount) steps, verified: \(outcome.verified)): \(outcome.finalAnswer ?? "Completed.")"
                            )
                        }
                    } else {
                        result = AgentToolResult(
                            success: false,
                            output: "Missing required string parameter 'goal' for delegate_subtask."
                        )
                    }
                } else if !allowUserDesktop && AgentToolRegistry.userDesktopToolNames.contains(toolName) {
                    result = AgentToolResult(
                        success: false,
                        output: "Tool '\(toolName)' is disabled in Morph's isolated mini-computer mode. Run all web, Gmail, Drive, and account tasks exclusively in MorphSandboxBrowser (`browser_open`, `browser_read`, `browser_click`, `browser_type`, `browser_scroll`, `browser_back`, `browser_press_key`, `browser_wait`, `browser_snapshot`) or `~/.morph/sandbox` (`run_shell`, `find_files`, `brain_*`). If `browser_open` or `browser_read` reports `NEEDS_SIGN_IN`, ask the user to click Sign In on Morph's Local Browser preview once."
                    )
                } else {
                    if !MorphEnvironment.isTestingEnvironment && Self.isGUIInteractionTool(toolName, arguments: args) {
                        yieldPanelForGUIInteraction()
                    }
                    result = await toolExecutor(toolName, args)
                }

                let elapsedMs = max(0, Int(Date().timeIntervalSince(startTime) * 1000))

                if let idx = receiptIndex {
                    steps[idx].status = result.success ? .succeeded : .failed
                    steps[idx].output = result.output
                    steps[idx].durationMs = elapsedMs
                }

                if result.success {
                    if toolName == "delegate_subtask" {
                        let subVerified = subOutcome?.verified ?? false
                        if subVerified {
                            if let idx = receiptIndex {
                                steps[idx].verified = true
                            }
                        } else {
                            needsVerification = true
                            didInjectVerificationReminder = false
                            if let idx = receiptIndex {
                                unverifiedMutationIndices.append(idx)
                            }
                        }
                    } else if Self.isVerificationTool(toolName: toolName, arguments: args) {
                        needsVerification = false
                        didInjectVerificationReminder = false
                        if let idx = receiptIndex {
                            steps[idx].verified = true
                        }
                        if isRoot {
                            for mutIdx in unverifiedMutationIndices {
                                steps[mutIdx].verified = true
                            }
                            unverifiedMutationIndices.removeAll()
                        }
                    } else if Self.isMutatingTool(toolName: toolName, arguments: args) {
                        needsVerification = true
                        didInjectVerificationReminder = false
                        if let idx = receiptIndex {
                            unverifiedMutationIndices.append(idx)
                        }
                    }
                }

                messages.append(
                    OllamaChatMessage(
                        role: "tool",
                        content: Self.boundedToolOutput(result.output),
                        toolName: toolName
                    )
                )

                if consecutiveIdenticalCalls == Self.identicalCallNudgeThreshold {
                    messages.append(
                        OllamaChatMessage(
                            role: "user",
                            content: "You have called `\(toolName)` with identical arguments \(consecutiveIdenticalCalls) times consecutively. Try a different tool or arguments, or summarize what you have observed and conclude."
                        )
                    )
                }
            }
        }

        let limitMsg = "Stopped after reaching the \(stepLimit ?? turnCount)-turn step limit. Review the tool steps above for observed results."
        if isCurrentRootRun() {
            finalAnswer = limitMsg
            brainStore.recordTaskOutcome(
                goal: goal,
                outcome: limitMsg,
                success: false,
                stepCount: stepCounter,
                toolsUsed: toolsUsed
            )
        }
        return LoopOutcome(
            finalAnswer: limitMsg,
            errorMessage: nil,
            stepCount: stepCounter,
            verified: !needsVerification,
            hitStepLimit: true
        )
    }

    private func yieldPanelForGUIInteraction() {
        guard !MorphEnvironment.isTestingEnvironment else { return }
        if let controller = MorphController.shared,
           controller.isAgentPopupOpen,
           let panel = controller.panel {
            if panel.isVisible {
                panel.ignoresMouseEvents = true
                panel.becomesKeyOnlyIfNeeded = true
                panel.orderOut(nil)
                didYieldPanelForGUI = true
            }
            if NSWorkspace.shared.frontmostApplication?.processIdentifier == ProcessInfo.processInfo.processIdentifier {
                if !OSAutomationTools.activateLastTargetAppIfNeeded(),
                   let prev = controller.previousApplication,
                   !prev.isTerminated {
                    prev.activate()
                }
            }
        }
    }

    private func requestApproval(
        toolName: String,
        argumentsSummary: String,
        reason: String
    ) async -> Bool {
        if !MorphEnvironment.isTestingEnvironment && didYieldPanelForGUI {
            didYieldPanelForGUI = false
            if let controller = MorphController.shared, controller.isAgentPopupOpen {
                controller.panel?.presentForTyping()
            }
        }
        pendingApproval = AgentApprovalRequest(
            toolName: toolName,
            argumentsSummary: argumentsSummary,
            reason: reason
        )

        return await withCheckedContinuation { continuation in
            if Task.isCancelled {
                pendingApproval = nil
                continuation.resume(returning: false)
                return
            }
            self.approvalContinuation = continuation
        }
    }

    // MARK: - Verification Classification & Formatting

    public static func isGUIInteractionTool(_ toolName: String) -> Bool {
        switch toolName {
        case "mouse_move", "mouse_click", "mouse_drag", "scroll", "type_text", "press_key":
            return true
        case "noca_click", "noca_type", "noca_key", "noca_scroll", "noca_drag":
            // Conservative default: treat as GUI interaction; the arguments
            // overload below refines this for sandbox-targeted NOCA actions.
            return true
        default:
            return false
        }
    }

    /// Argument-aware variant: sandbox-targeted NOCA actions stay in the
    /// isolated mini-computer and must not yield the panel for the desktop.
    public static func isGUIInteractionTool(_ toolName: String, arguments: [String: JSONValue]) -> Bool {
        if AgentToolRegistry.nocaToolNames.contains(toolName) {
            // noca_drag is desktop-only regardless of the target argument.
            if toolName == "noca_drag" { return true }
            if let target = arguments["target"]?.stringValue?.lowercased() {
                return target == "desktop"
            }
            return false // default target is the sandbox
        }
        return isGUIInteractionTool(toolName)
    }

    public static func isVerificationTool(toolName: String, arguments: [String: JSONValue]) -> Bool {
        if toolName == "noca_observe" { return true }
        switch toolName {
        case "get_screen_context", "inspect_ui_elements", "read_browser_page", "read_screen_vision", "clipboard_read", "browser_read", "browser_snapshot", "browser_history", "browser_bookmarks", "find_files":
            return true
        case "run_shell":
            guard let command = arguments["command"]?.stringValue else { return false }
            return isReadOnlyShellCommand(command)
        default:
            return false
        }
    }

    public static func isMutatingTool(toolName: String, arguments: [String: JSONValue]) -> Bool {
        if toolName.hasPrefix("mouse_") {
            return true
        }
        switch toolName {
        case "noca_click", "noca_type", "noca_key", "noca_scroll", "noca_drag":
            return true
        default:
            break
        }
        switch toolName {
        case "type_text", "press_key", "open_app", "open_url", "compose_email", "browser_click", "browser_type", "browser_press_key", "main_browser_click", "main_browser_type":
            return true
        case "run_shell":
            guard let command = arguments["command"]?.stringValue else { return true }
            return !isReadOnlyShellCommand(command)
        default:
            return false
        }
    }

    public static func isReadOnlyShellCommand(_ command: String) -> Bool {
        let trimmed = command.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }

        let sanitizedForStderr = trimmed.replacingOccurrences(of: "2>&1", with: "")
        if sanitizedForStderr.contains(">") {
            return false
        }

        let mutatingTokens = [
            "rm ", "mv ", "cp ", "mkdir ", "rmdir ", "touch ", "chmod ", "chown ",
            "tee ", "dd ", "kill ", "pkill ", "killall ", "open ", "sudo ",
            "osascript ", "pbcopy"
        ]
        let lower = trimmed.lowercased()
        for token in mutatingTokens where lower.contains(token) {
            return false
        }

        let readOnlyPrefixes: Set<String> = [
            "cd", "ls", "pwd", "echo", "printf", "cat", "head", "tail",
            "grep", "egrep", "fgrep", "rg", "find", "which", "whereis",
            "whoami", "id", "uname", "date", "ps", "pgrep", "uptime",
            "df", "du", "env", "printenv", "wc", "stat", "file",
            "readlink", "realpath", "basename", "dirname", "sw_vers",
            "sysctl", "pbpaste", "mdfind", "mdls", "lsof", "ifconfig",
            "pmset", "ioreg", "system_profiler"
        ]

        let segments = trimmed
            .components(separatedBy: CharacterSet(charactersIn: ";|\n"))
            .flatMap { $0.components(separatedBy: "&&") }
            .flatMap { $0.components(separatedBy: "||") }
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }

        guard !segments.isEmpty else { return false }

        for segment in segments {
            let parts = segment.split(whereSeparator: { $0.isWhitespace }).map { String($0).lowercased() }
            guard let first = parts.first else { return false }

            if first == "find" {
                let mutatingFindFlags: Set<String> = ["-delete", "-exec", "-execdir", "-ok", "-okdir", "-fprint", "-fprintf", "-fls"]
                if parts.contains(where: { mutatingFindFlags.contains($0) }) {
                    return false
                }
                continue
            }

            if readOnlyPrefixes.contains(first) {
                continue
            }

            if first == "git", parts.count >= 2 {
                var idx = 1
                while idx < parts.count {
                    let arg = parts[idx]
                    if arg == "-c" || arg == "--git-dir" || arg == "--work-tree" {
                        idx += 2
                        continue
                    }
                    if arg.hasPrefix("-") {
                        idx += 1
                        continue
                    }
                    break
                }
                if idx < parts.count {
                    let sub = parts[idx]
                    let readOnlyGit: Set<String> = ["status", "log", "diff", "branch", "show", "rev-parse", "ls-files", "describe", "tag"]
                    if readOnlyGit.contains(sub) { continue }
                }
            }

            if first == "defaults", parts.count >= 2 {
                let sub = parts[1]
                if sub == "read" || sub == "read-type" || sub == "domains" || sub == "find" { continue }
            }

            if first == "diskutil", parts.count >= 2 {
                let sub = parts[1]
                if sub == "list" || sub == "info" { continue }
            }

            if first == "launchctl", parts.count >= 2 {
                let sub = parts[1]
                if sub == "list" || sub == "print" { continue }
            }

            return false
        }

        return true
    }

    public static func formatStepSummary(toolName: String, arguments: [String: JSONValue]) -> String {
        func str(_ keys: [String]) -> String? {
            for key in keys {
                if let val = arguments[key]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines),
                   !val.isEmpty {
                    return val
                }
            }
            return nil
        }

        func num(_ keys: [String]) -> String? {
            for key in keys {
                if let d = arguments[key]?.doubleValue, d.isFinite {
                    let rounded = d.rounded()
                    if rounded >= Double(Int.min) && rounded < Double(Int.max) {
                        return String(Int(rounded))
                    }
                    return String(Int(rounded > 0 ? Int.max : Int.min))
                }
                if let i = arguments[key]?.intValue {
                    return String(i)
                }
                if let s = arguments[key]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines),
                   let d = Double(s), d.isFinite {
                    let rounded = d.rounded()
                    if rounded >= Double(Int.min) && rounded < Double(Int.max) {
                        return String(Int(rounded))
                    }
                    return String(Int(rounded > 0 ? Int.max : Int.min))
                }
            }
            return nil
        }

        func truncate(_ text: String, limit: Int = 56) -> String {
            let singleLine = text.replacingOccurrences(of: "\n", with: " ")
            if singleLine.count <= limit { return singleLine }
            return String(singleLine.prefix(limit - 3)) + "..."
        }

        switch toolName {
        case "mouse_move":
            return "Move cursor to (\(num(["x"]) ?? "?"), \(num(["y"]) ?? "?"))"
        case "mouse_click":
            let btn = str(["button"]) ?? "left"
            return "Click \(btn) at (\(num(["x"]) ?? "?"), \(num(["y"]) ?? "?"))"
        case "mouse_drag":
            return "Drag (\(num(["from_x", "fromX"]) ?? "?"), \(num(["from_y", "fromY"]) ?? "?")) to (\(num(["to_x", "toX"]) ?? "?"), \(num(["to_y", "toY"]) ?? "?"))"
        case "scroll":
            return "Scroll (\(num(["delta_x", "deltaX"]) ?? "0"), \(num(["delta_y", "deltaY"]) ?? "0"))"
        case "type_text":
            let text = str(["text"]) ?? ""
            return "Type \"\(truncate(text, limit: 44))\""
        case "press_key":
            let key = str(["key"]) ?? "?"
            if let mods = arguments["modifiers"]?.arrayValue?.compactMap(\.stringValue), !mods.isEmpty {
                return "Press \(mods.joined(separator: "+"))+\(key)"
            }
            return "Press \(key)"
        case "open_app":
            return "Open \(str(["name"]) ?? "app")"
        case "open_url":
            return "Open \(truncate(str(["url", "urlString"]) ?? "URL", limit: 50))"
        case "compose_email":
            let to = str(["to"]) ?? "recipient"
            let isSend = arguments["send"]?.boolValue ?? false
            return isSend ? "Send email to \(to)" : "Draft email to \(to)"
        case "run_shell":
            return "Run `\(truncate(str(["command"]) ?? "", limit: 52))`"
        case "clipboard_read":
            return "Read clipboard"
        case "clipboard_write":
            return "Copy text to clipboard"
        case "get_screen_context":
            return "Inspect screen context"
        case "inspect_ui_elements":
            if let app = str(["app_name", "appName"]) {
                return "Inspect UI elements in \(app)"
            }
            return "Inspect UI elements"
        case "read_browser_page":
            if let app = str(["app_name", "appName"]) {
                return "Read browser page (\(app))"
            }
            return "Read active browser page"
        case "main_browser_click":
            return "Click \"\(truncate(str(["target", "selector", "text"]) ?? "", limit: 44))\" in main browser"
        case "main_browser_type":
            return "Type \"\(truncate(str(["text"]) ?? "", limit: 36))\" into \(truncate(str(["selector", "target"]) ?? "field", limit: 24)) in main browser"
        case "read_screen_vision":
            if let question = str(["question", "prompt"]) {
                return "Inspect screen: \(truncate(question, limit: 42))"
            }
            return "Inspect screen via vision"
        case "browser_open":
            return "Browse \(truncate(str(["url", "urlString"]) ?? "URL", limit: 50))"
        case "browser_read":
            return "Read sandbox browser page"
        case "browser_click":
            return "Click \"\(truncate(str(["target", "selector", "text"]) ?? "", limit: 44))\" in browser"
        case "browser_type":
            return "Type \"\(truncate(str(["text"]) ?? "", limit: 36))\" into \(truncate(str(["selector", "target"]) ?? "field", limit: 24))"
        case "browser_scroll":
            return "Scroll browser (\(num(["delta_y", "deltaY"]) ?? "0"))"
        case "browser_back":
            return "Go back in sandbox browser"
        case "browser_press_key":
            return "Press \(str(["key"]) ?? "key") in sandbox browser"
        case "browser_wait":
            return "Wait in sandbox browser"
        case "browser_snapshot":
            return "Capture sandbox browser snapshot"
        case "brain_remember":
            return "Remember \"\(truncate(str(["topic", "key"]) ?? "note", limit: 42))\""
        case "brain_recall":
            return "Recall \"\(truncate(str(["query", "q"]) ?? "", limit: 42))\""
        case "brain_list":
            return "List Second Brain memories"
        case "brain_forget":
            return "Forget memory \(truncate(str(["id", "memory_id"]) ?? "", limit: 16))"
        case "find_files":
            return "Find files matching \"\(truncate(str(["query", "q"]) ?? "", limit: 40))\""
        case "delegate_subtask":
            return "Delegate: \(truncate(str(["goal"]) ?? "", limit: 50))"
        case "noca_observe":
            return "NOCA observe \(str(["target"]) ?? "sandbox")"
        case "noca_click":
            if str(["selector"]) != nil {
                return "NOCA click \"\(truncate(str(["selector"]) ?? "", limit: 44))\""
            }
            return "NOCA click at (\(num(["x"]) ?? "?"), \(num(["y"]) ?? "?"))"
        case "noca_type":
            return "NOCA type \"\(truncate(str(["text"]) ?? "", limit: 36))\""
        case "noca_key":
            return "NOCA key \(str(["key"]) ?? "?")"
        case "noca_scroll":
            return "NOCA scroll (\(num(["delta_y", "deltaY"]) ?? "0"))"
        case "noca_drag":
            return "NOCA drag (\(num(["x"]) ?? "?"), \(num(["y"]) ?? "?")) to (\(num(["to_x", "toX"]) ?? "?"), \(num(["to_y", "toY"]) ?? "?"))"
        case "noca_wait":
            return "NOCA wait \(num(["milliseconds"]) ?? "500")ms"
        default:
            return toolName
        }
    }

    public static func formatArgumentsSummary(_ arguments: [String: JSONValue]) -> String {
        guard !arguments.isEmpty else { return "{}" }
        let parts = arguments.keys.sorted().map { key in
            let value = arguments[key]?.compactDescription ?? "null"
            return "\(key): \(value)"
        }
        let joined = parts.joined(separator: ", ")
        if joined.count > 180 {
            return String(joined.prefix(177)) + "..."
        }
        return joined
    }

    private static func boundedToolOutput(_ output: String) -> String {
        guard output.count > maxToolOutputChars else { return output }
        let headCount = maxToolOutputChars - 80
        return String(output.prefix(headCount)) + "\n...[truncated \(output.count - headCount) chars]"
    }

    private static func trimConversationIfNeeded(_ messages: inout [OllamaChatMessage]) {
        guard messages.count > maxConversationMessages else { return }
        let keepHead = 2 // system + initial user goal
        let keepTail = maxConversationMessages - keepHead
        let tailStart = messages.count - keepTail
        if tailStart > keepHead {
            messages.removeSubrange(keepHead..<tailStart)
        }
    }

    private static func systemPrompt(allowUserDesktop: Bool) -> String {
        let nocaLine = NOCAStore.shared.config.enabled
            ? "\n- NOCA computer-use (enabled): when a task needs grounded GUI interaction, use `noca_observe` first, then `noca_click` / `noca_type` / `noca_key` / `noca_scroll` / `noca_wait`. Prefer `target=\"sandbox\"` (Morph's isolated mini-computer); use `target=\"desktop\"` only when the goal genuinely requires the user's visible desktop, and expect approval."
            : ""
        if allowUserDesktop {
            return """
            You are Morph, an autonomous local macOS automation agent running via Ollama.

            Choose the right tools autonomously for each step—no mode-switching is needed:
            - Zero-Key Mac Connectors (no API keys required): use `calendar_list` / `calendar_create` for Calendar, `reminders_list` / `reminders_create` for Reminders, `notes_search` / `notes_create` for Apple Notes, `contacts_search` for Apple Contacts, and `browser_history` / `browser_bookmarks` for browser history/bookmarks.
            - Logged-in Browser Extension (`ext_list_tabs`, `ext_open_tab`, `ext_read_tab`, `ext_click`, `ext_type`, `ext_close_tab`): for logged-in web, Gmail, or Google Drive tasks without Google OAuth tokens (or when `gmail_search` / `drive_search` is turned off), check `ext_list_tabs` / `ext_open_tab` / `ext_read_tab` first to work in background tabs of the user's already-logged-in browser with zero API keys and without stealing focus. If the extension isn't connected, fall back to `MorphSandboxBrowser` (`browser_*`).
            - Optional Google OAuth Connectors: if enabled and signed in, `gmail_search` / `gmail_read` and `drive_search` query Gmail and Drive directly.
            - User's logged-in main browser (`open_url`, `read_browser_page`, `main_browser_click`, `main_browser_type`): use only when extension tabs aren't available and direct main-browser interaction is needed.
            - Sandbox browser (`browser_open`, `browser_read`, `browser_click`, `browser_type`, `browser_scroll`, `browser_back`): use your local offscreen browser for general/anonymous web research or fallback when the extension isn't connected.
            - Screen reading & live desktop (`read_screen_vision`, `inspect_ui_elements`, `get_screen_context`): use `read_screen_vision` for visual/media content on screen, `inspect_ui_elements` for native app controls, and `get_screen_context` for frontmost app/window context. Pick one inspection tool per check rather than chaining redundant checks.
            - Second Brain (`brain_recall`, `brain_remember`, `brain_list`, `brain_forget`): recall or store durable user preferences, context, and project notes.
            - Files & shell (`find_files`, `run_shell`): search local files and run commands (defaults to `~/.morph/sandbox`).

            Rules:
            1. Execute multi-step tasks thoroughly until genuinely complete; do not repeat identical calls without changing approach.
            2. After any mutating action, verify once with a single read-only check before concluding.
            3. Never invent output; cite only observed tool results and keep your final answer terse.\(nocaLine)
            """
        }

        return """
        You are Morph, an autonomous local macOS agent operating strictly inside your isolated background mini-computer (`MorphSandboxBrowser` + `~/.morph/sandbox`).
        NEVER switch the user's windows, open tabs in the user's main browser, or hijack the user's raw mouse cursor, keyboard, or visible desktop.

        Tool routing:
        - Zero-Key Mac Connectors (no API keys required, never steal focus): use `calendar_list` / `calendar_create` for Calendar, `reminders_list` / `reminders_create` for Reminders, `notes_search` / `notes_create` for Apple Notes, `contacts_search` for Apple Contacts, and `browser_history` / `browser_bookmarks` for browser history/bookmarks.
        - Logged-in Browser Extension (`ext_list_tabs`, `ext_open_tab`, `ext_read_tab`, `ext_click`, `ext_type`, `ext_close_tab`): for logged-in web, Gmail, or Google Drive tasks without Google OAuth tokens (or when `gmail_search` / `drive_search` is turned off), check `ext_list_tabs` / `ext_open_tab` / `ext_read_tab` FIRST to read and act inside background tabs of the user's logged-in browser with zero API keys and zero focus stealing. Fall back to `MorphSandboxBrowser` (`browser_*`) if the extension isn't connected.
        - Optional Google OAuth Connectors: if enabled and signed in, `gmail_search` / `gmail_read` and `drive_search` query Gmail and Drive directly.
        - User browser context (strictly read-only, never steals focus or opens windows): use `browser_history` and `browser_bookmarks` to inspect the user's visited sites, URLs, and bookmarks, and `read_browser_page` only when reading an already-open tab in the user's browser.
        - General web, account, and fallback browser navigation: run inside Morph's own `MorphSandboxBrowser` (`browser_open`, `browser_read`, `browser_click`, `browser_type`, `browser_scroll`, `browser_back`, `browser_press_key`, `browser_wait`, `browser_snapshot`) for general research or as fallback when the browser extension isn't connected.
        - Sign-in required: if `browser_open` or `browser_read` reports `NEEDS_SIGN_IN`, ask the user to click **Sign In** on Morph's Local Browser preview once so Morph's persistent mini-computer keeps the session.
        - Files, scripts & local compute: use `run_shell` (defaults to `~/.morph/sandbox`), `find_files`, and Second Brain (`brain_recall`, `brain_remember`, `brain_list`, `brain_forget`).
        - Subtasks: use `delegate_subtask` for independent multi-step subtasks.

        Rules:
        1. Execute multi-step tasks thoroughly until genuinely complete; do not repeat identical calls without changing approach.
        2. After any mutating action, verify once with a single read-only check before concluding.
        3. Never invent output; cite only observed tool results and keep your final answer terse.\(nocaLine)
        """
    }
}
