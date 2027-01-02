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

public struct AgentPlanStep: Identifiable, Sendable, Equatable {
    public let id: UUID
    public let title: String
    public var status: AgentStepStatus

    public init(
        id: UUID = UUID(),
        title: String,
        status: AgentStepStatus = .running
    ) {
        self.id = id
        self.title = title
        self.status = status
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

public enum TaskExecutionMode: String, Codable, Equatable, Sendable {
    case directAnswer
    case backgroundVirtualComputer
    case virtualComputer
}

public enum TaskClassifier: Sendable {
    private static let explicitVirtualComputerUIPhrases: [String] = [
        "virtual computer",
        "virtual browser",
        "virtual terminal",
        "virtual clipboard",
        "~/.morph/node",
        "morph node",
        "open the browser",
        "open browser",
        "in the browser",
        "in browser",
        "web browser",
        "open website",
        "open the website",
        "open site",
        "open the site",
        "open url",
        "visit the site",
        "visit the website",
        "visit the page",
        "navigate to ",
        "go to the website",
        "go to the site",
        "go to the page",
        "fill out the form",
        "submit the form",
        "log in to",
        "login to",
        "sign in to",
        "browser snapshot",
        "sandbox terminal",
        "sandbox file",
        "isolated terminal",
        "isolated workspace"
    ]

    private static let backgroundVirtualComputerPhrases: [String] = [
        "search the web",
        "search online",
        "look up online",
        "web search",
        "search google",
        "google for",
        "on the web",
        "webpage",
        "web page",
        "website",
        "web app",
        "top ai news",
        "latest news",
        "current news"
    ]

    private static let interactiveWebActionPattern = "^\\s*(open|visit|browse|navigate|go to)\\b[^\\n]*(https?://|www\\.|localhost:\\d+|\\b[a-z0-9-]+\\.(com|org|net|io|dev|ai|edu|gov|co|app|xyz)(?:/|\\b))"

    private static let backgroundWebServicePattern = "\\b(check|open|read|send|search|compose|reply|summarize)\\b[^.?!\\n]{0,30}\\b(gmail|youtube|wikipedia|github|reddit|hacker news|amazon|google docs|google sheets|google drive)\\b"

    private static let backgroundResearchPattern = "^\\s*(research|scrape)\\s+"

    private static let urlOrDomainPattern = "(https?://|www\\.|localhost:\\d+|\\b[a-z0-9-]+\\.(com|org|net|io|dev|ai|edu|gov|co|app|xyz)(?:/|\\b))"

    public static func classify(goal: String) -> TaskExecutionMode {
        let trimmed = goal.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return .directAnswer }
        let lower = trimmed.lowercased()

        if explicitVirtualComputerUIPhrases.contains(where: { lower.contains($0) }) {
            return .virtualComputer
        }

        if lower.range(of: interactiveWebActionPattern, options: .regularExpression) != nil {
            return .virtualComputer
        }

        if lower.range(of: "^\\s*browse\\s+\\S+", options: .regularExpression) != nil {
            return .virtualComputer
        }

        if backgroundVirtualComputerPhrases.contains(where: { lower.contains($0) }) {
            return .backgroundVirtualComputer
        }

        if lower.range(of: urlOrDomainPattern, options: .regularExpression) != nil {
            return .backgroundVirtualComputer
        }

        if lower.range(of: backgroundWebServicePattern, options: .regularExpression) != nil
            || lower.range(of: backgroundResearchPattern, options: .regularExpression) != nil {
            return .backgroundVirtualComputer
        }

        return .directAnswer
    }
}

public enum ModelRouter: Sendable {
    /// Selects the preferred local model, prioritizing configured Muse models first.
    public static func selectModel(
        for goal: String,
        availableModels: [String],
        preferredMuseModel: String? = MuseBackend.environmentModel
    ) -> String {
        guard !availableModels.isEmpty else { return "" }
        _ = goal

        if let preferredMuseModel {
            let trimmed = preferredMuseModel.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                if let exact = availableModels.first(where: { $0.caseInsensitiveCompare(trimmed) == .orderedSame }) {
                    return exact
                }
                if let prefix = availableModels.first(where: { $0.lowercased().hasPrefix(trimmed.lowercased()) }) {
                    return prefix
                }
                if let match = availableModels.first(where: { $0.lowercased().contains(trimmed.lowercased()) }) {
                    return match
                }
            }
        }

        let preferredOrder = ["muse", "anthropic-local", "gemma4:12b", "gemma4", "gemma", "qwen3.8:27b", "qwen"]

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

    public static let preferredModels = ["muse", "qwen3.8:27b", "gemma4:12b"]
    public static let maxDelegationDepth = 2
    public static let identicalCallNudgeThreshold = 2
    public static let identicalCallStopThreshold = 3
    public static let failureRecoveryNudgeThreshold = 2
    public static let maxConsecutiveFailures = 4
    private static let maxToolOutputChars = 4000
    public static let maxConversationMessages = 28

    private static let googleWorkspaceReadTool = OllamaTool(
        function: OllamaToolFunction(
            name: "google_workspace_read",
            description: "Read the active signed-in user's Google Calendar events, Gmail messages, or Google Drive files directly without opening a browser.",
            parameters: .object([
                "type": .string("object"),
                "properties": .object([
                    "service": .object([
                        "type": .string("string"),
                        "enum": .array([.string("calendar"), .string("gmail"), .string("drive")]),
                        "description": .string("Which Google service to read: 'calendar', 'gmail', or 'drive'.")
                    ]),
                    "query": .object([
                        "type": .string("string"),
                        "description": .string("Optional search query for Gmail or Google Drive.")
                    ]),
                    "max_results": .object([
                        "type": .string("integer"),
                        "description": .string("Maximum items to return (default 12).")
                    ])
                ]),
                "required": .array([.string("service")])
            ])
        )
    )

    private static let updatePlanTool = OllamaTool(
        type: "function",
        function: OllamaToolFunction(
            name: "update_plan",
            description: "Publish or update a concise step-by-step plan and active step index (0-based) for multi-step tasks.",
            parameters: .object([
                "type": .string("object"),
                "properties": .object([
                    "steps": .object([
                        "type": .string("array"),
                        "items": .object(["type": .string("string")]),
                        "description": .string("Ordered list of short step titles.")
                    ]),
                    "activeIndex": .object([
                        "type": .string("integer"),
                        "description": .string("0-based index of the currently active step.")
                    ])
                ]),
                "required": .array([.string("steps"), .string("activeIndex")])
            ])
        )
    )
    public static let dispatchSubtasksTool = OllamaTool(
        type: "function",
        function: OllamaToolFunction(
            name: "dispatch_subtasks",
            description: "Execute 2 or more subtasks in parallel dependency waves with isolated Virtual Computer workspaces, memory-budgeted concurrency, and per-task failure handling.",
            parameters: .object([
                "type": .string("object"),
                "properties": .object([
                    "subtasks": .object([
                        "type": .string("array"),
                        "description": .string("List of subtasks (2-5+) forming a dependency DAG."),
                        "items": .object([
                            "type": .string("object"),
                            "properties": .object([
                                "id": .object(["type": .string("string"), "description": .string("Unique subtask identifier (e.g. 'research', 'draft').")]),
                                "role": .object(["type": .string("string"), "description": .string("Short worker role label.")]),
                                "goal": .object(["type": .string("string"), "description": .string("Concrete goal for this worker.")]),
                                "depends_on": .object([
                                    "type": .string("array"),
                                    "items": .object(["type": .string("string")]),
                                    "description": .string("Optional IDs of subtasks that must finish first.")
                                ]),
                                "on_failure": .object([
                                    "type": .string("string"),
                                    "enum": .array([.string("retry"), .string("fallback"), .string("skip"), .string("abort")]),
                                    "description": .string("Failure policy (default: retry).")
                                ]),
                                "max_retries": .object(["type": .string("integer"), "description": .string("Max retry attempts when on_failure is retry (0-3, default: 1).")]),
                                "fallback_goal": .object(["type": .string("string"), "description": .string("Optional fallback goal when on_failure is fallback.")])
                            ]),
                            "required": .array([.string("goal")])
                        ])
                    ])
                ]),
                "required": .array([.string("subtasks")])
            ])
        )
    )
    private static let maxVerificationReminders = 2
    private static let verificationReminderPrompt = "Verify the effect of your last action with one read-only Virtual Computer check (`noca_observe`, `noca_file_read`, `noca_file_list`, or `noca_clipboard_read`) before concluding."

    @Published public var availableModels: [String] = []
    @Published public var selectedModel: String = "" {
        didSet {
            let formatted = MuseBackend.formatDisplayName(selectedModel)
            if selectedModelDisplayName != formatted {
                selectedModelDisplayName = formatted
            }
        }
    }
    @Published public var backendState: BackendConnectionState = .unknown {
        didSet {
            let ready = backendState.isReady
            if isOllamaReachable != ready {
                isOllamaReachable = ready
            }
        }
    }
    @Published public var activeBackendName: String = "Muse"
    @Published public var selectedModelDisplayName: String = ""
    /// Synced with `backendState.isReady` for backward compatibility with Wave 3 UI consumers.
    @Published public var isOllamaReachable: Bool = false
    @Published public var isRunning: Bool = false
    @Published public var isAwaitingSignIn: Bool = false
    @Published public var taskExecutionMode: TaskExecutionMode = .directAnswer
    @Published public private(set) var runStartedAt: Date?
    @Published public private(set) var currentPhaseLabel: String = ""
    @Published public private(set) var lastDurationSeconds: TimeInterval?
    @Published public var steps: [AgentStepReceipt] = []
    @Published public private(set) var planSteps: [AgentPlanStep] = []
    @Published public private(set) var activeWorkers: [SubAgentProgress] = []

    internal func setActiveWorkersForTesting(_ workers: [SubAgentProgress]) {
        activeWorkers = workers
    }
    @Published public var pendingApproval: AgentApprovalRequest?
    @Published public var finalAnswer: String?
    @Published public var errorMessage: String?

    public var formattedElapsedTime: String {
        let elapsed: TimeInterval
        if isRunning, let runStartedAt {
            elapsed = max(0, Date().timeIntervalSince(runStartedAt))
        } else if let lastDurationSeconds {
            elapsed = max(0, lastDurationSeconds)
        } else {
            elapsed = 0
        }
        return Self.formatDuration(elapsed)
    }

    public static func formatDuration(_ seconds: TimeInterval) -> String {
        let totalSeconds = max(0, Int(seconds.rounded(.down)))
        if totalSeconds < 60 {
            return "\(totalSeconds)s"
        }
        let minutes = totalSeconds / 60
        let remainingSeconds = totalSeconds % 60
        if minutes < 60 {
            return "\(minutes)m \(remainingSeconds)s"
        }
        let hours = minutes / 60
        let remainingMinutes = minutes % 60
        return "\(hours)h \(remainingMinutes)m"
    }

    /// Count of GUI interaction yield attempts during the current/last run (for isolation verification).
    public private(set) var guiInteractionYieldAttempts: Int = 0

    /// Explicitly injected Ollama client (tests / custom endpoints). `nil`
    /// means use backend discovery instead.
    private let injectedClient: OllamaClient?
    /// Injected backend for tests; `nil` means discover Muse (and opt-in Ollama).
    private let injectedBackend: (any LocalModelBackend)?
    /// The backend that last answered discovery. `nil` until discovered or adopted.
    private var activeBackend: (any LocalModelBackend)?
    private let maxSteps: Int?
    private let brainStore: SecondBrainStore
    private let allowUserDesktop: Bool
    private let toolDefinitionsProvider: ToolDefinitionsProvider
    private let irreversibleChecker: IrreversibleChecker
    private let toolExecutor: ToolExecutor
    private let hasCustomToolExecutor: Bool
    private let launcher: MuseLauncher
    public let eventBus: ExecutionEventBus

    private var runTask: Task<Void, Never>?
    private var runTaskID: UUID?
    private var lastSubmittedGoal: String?
    private var lastDiscoveryError: String?
    private var approvalContinuation: CheckedContinuation<Bool, Never>?
    private var signInContinuation: CheckedContinuation<Bool, Never>?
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
        backend: (any LocalModelBackend)? = nil,
        launcher: MuseLauncher = .shared,
        eventBus: ExecutionEventBus = ExecutionEventBus(),
        registerIdleShutdownHandler: Bool = true
    ) {
        self.injectedClient = client
        self.injectedBackend = backend
        self.launcher = launcher
        self.eventBus = eventBus
        self.maxSteps = maxSteps.map { max(1, $0) }
        self.brainStore = brainStore
        self.allowUserDesktop = allowUserDesktop
        self.toolDefinitionsProvider = toolDefinitionsProvider ?? {
            // Read the NOCA flag safely at call time so toggling it in Settings
            // takes effect on the next run without restarting Morph.
            AgentToolRegistry.ollamaTools(
                includeUserDesktop: allowUserDesktop,
                includeNOCA: NOCAStore.shared.snapshotConfig().enabled
            )
        }
        self.irreversibleChecker = irreversibleChecker
        self.hasCustomToolExecutor = (toolExecutor != nil)
        self.toolExecutor = toolExecutor ?? { name, args in
            await AgentToolRegistry.execute(
                toolName: name,
                arguments: args,
                brainStore: brainStore,
                allowUserDesktop: allowUserDesktop
            )
        }
        if registerIdleShutdownHandler {
            Task { [weak self] in
                guard let runner = self else { return }
                await launcher.setOnIdleShutdown { [weak runner] in
                    Task { @MainActor [weak runner] in
                        runner?.handleLauncherIdleShutdown()
                    }
                }
            }
        }
    }

    public func touchLauncherActivity() {
        let launcher = self.launcher
        Task { [weak self] in
            guard let runner = self else { return }
            await launcher.touchActivity {
                await MainActor.run { [weak runner] in
                    guard let runner else { return false }
                    return runner.isRunning || runner.isAwaitingSignIn
                }
            }
        }
    }

    private func handleLauncherIdleShutdown() {
        guard !isRunning && !isAwaitingSignIn else { return }
        activeBackend = nil
        availableModels = []
        selectedModel = ""
        lastDiscoveryError = nil
        backendState = .unknown
    }

    // MARK: - Model Discovery

    public func refreshModels(autoStartIfNeeded: Bool = false) async {
        if !backendState.isReady && !backendState.isStarting {
            backendState = .checking
        }

        // An explicitly injected backend (tests / custom Muse transport) takes
        // exclusive precedence and never probes the host machine on failure.
        if let injectedBackend {
            if let names = try? await injectedBackend.listModels(), !names.isEmpty {
                applyBackendReady(injectedBackend, models: names)
                return
            }
            applyBackendOffline(
                backendName: injectedBackend.displayName,
                baseURLString: injectedBackend.baseURLString,
                kind: injectedBackend.kind
            )
            return
        }

        // An explicitly injected Ollama client (tests / custom endpoints)
        // takes exclusive precedence over probing the machine's default servers.
        if let injectedClient {
            let ollama = OllamaBackend(client: injectedClient)
            if let names = try? await ollama.listModels(), !names.isEmpty {
                applyBackendReady(ollama, models: names)
                return
            }
            applyBackendOffline(
                backendName: ollama.displayName,
                baseURLString: ollama.baseURLString,
                kind: .ollama
            )
            return
        }

        if let activeBackend, let names = try? await activeBackend.listModels(), !names.isEmpty {
            applyBackendReady(activeBackend, models: names)
            return
        }

        if let discovered = await LocalModelDiscovery.discover() {
            applyBackendReady(discovered.backend, models: discovered.models)
            return
        }

        if autoStartIfNeeded && launcher.autoStartEnabled {
            backendState = .starting
            if let models = await launcher.ensureRunning(), !models.isEmpty {
                let muse = LocalModelDiscovery.museBackend()
                applyBackendReady(muse, models: models)
                return
            }
        }

        let museBaseURL = MuseBackend.environmentBaseURL
        let guidance = MuseBackend.offlineGuidance(for: museBaseURL)
        activeBackend = nil
        availableModels = []
        selectedModel = ""
        activeBackendName = "Muse"
        lastDiscoveryError = guidance
        backendState = .offline(
            backendName: "Muse",
            baseURL: museBaseURL.absoluteString,
            guidance: guidance
        )
    }

    private func applyBackendReady(_ backend: any LocalModelBackend, models: [String]) {
        activeBackend = backend
        activeBackendName = backend.displayName
        lastDiscoveryError = nil
        availableModels = models
        selectedModel = Self.choosePreferredModel(current: selectedModel, available: models)
        backendState = .ready(
            backendName: backend.displayName,
            modelDisplayName: selectedModelDisplayName,
            baseURL: backend.baseURLString
        )
        touchLauncherActivity()
    }

    private func applyBackendOffline(
        backendName: String,
        baseURLString: String,
        kind: LocalModelBackendKind
    ) {
        let baseURL = URL(string: baseURLString) ?? MuseBackend.environmentBaseURL
        let guidance: String
        if kind == .muse {
            guidance = MuseBackend.offlineGuidance(for: baseURL)
        } else {
            guidance = "Ollama is not reachable at \(baseURLString). Start Ollama (`ollama serve`), then retry."
        }
        activeBackend = nil
        availableModels = []
        selectedModel = ""
        activeBackendName = backendName
        lastDiscoveryError = guidance
        backendState = .offline(
            backendName: backendName,
            baseURL: baseURLString,
            guidance: guidance
        )
    }

    public static func choosePreferredModel(
        current: String,
        available: [String],
        preferredMuseModel: String? = MuseBackend.environmentModel
    ) -> String {
        if !current.isEmpty, available.contains(current) {
            return current
        }
        if let preferredMuseModel {
            let trimmed = preferredMuseModel.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                if let exact = available.first(where: { $0.caseInsensitiveCompare(trimmed) == .orderedSame }) {
                    return exact
                }
                if let prefixMatch = available.first(where: { $0.lowercased().hasPrefix(trimmed.lowercased()) }) {
                    return prefixMatch
                }
                if let containsMatch = available.first(where: { $0.lowercased().contains(trimmed.lowercased()) }) {
                    return containsMatch
                }
            }
        }
        for preferred in preferredModels {
            if let exact = available.first(where: { $0.caseInsensitiveCompare(preferred) == .orderedSame }) {
                return exact
            }
            if let prefixMatch = available.first(where: { $0.lowercased().hasPrefix(preferred.lowercased()) }) {
                return prefixMatch
            }
            if let containsMatch = available.first(where: { $0.lowercased().contains(preferred.lowercased()) }) {
                return containsMatch
            }
        }
        return available.first ?? ""
    }

    // MARK: - Execution

    @discardableResult
    public func submit(goal: String, effortLevel: MorphEffortLevel = .medium) -> Task<Void, Never> {
        let trimmedGoal = goal.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedGoal.isEmpty else {
            return Task { }
        }

        cancel()

        lastSubmittedGoal = trimmedGoal
        steps = []
        planSteps = []
        activeWorkers = []
        finalAnswer = nil
        errorMessage = nil
        pendingApproval = nil
        guiInteractionYieldAttempts = 0
        runStartedAt = Date()
        lastDurationSeconds = nil
        currentPhaseLabel = "Thinking"
        let classifiedMode = TaskClassifier.classify(goal: trimmedGoal)
        taskExecutionMode = classifiedMode
        if classifiedMode != .virtualComputer {
            MorphSandboxBrowser.shared.clearPreview()
        }
        isRunning = true
        touchLauncherActivity()

        let taskID = UUID()
        runTaskID = taskID

        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            await self.executeLoop(goal: trimmedGoal, expectedTaskID: taskID, effortLevel: effortLevel)
        }
        runTask = task
        return task
    }

    public func retryLastGoal() {
        guard !isRunning,
              let goal = lastSubmittedGoal?.trimmingCharacters(in: .whitespacesAndNewlines),
              !goal.isEmpty else {
            return
        }
        _ = submit(goal: goal)
    }

    public func clear() {
        cancel()
        steps = []
        planSteps = []
        activeWorkers = []
        finalAnswer = nil
        errorMessage = nil
        pendingApproval = nil
        isAwaitingSignIn = false
        taskExecutionMode = .directAnswer
        guiInteractionYieldAttempts = 0
        runStartedAt = nil
        lastDurationSeconds = nil
        currentPhaseLabel = ""
        MorphSandboxBrowser.shared.clearPreview()
    }

    public func approvePending() {
        guard let continuation = approvalContinuation else { return }
        approvalContinuation = nil
        pendingApproval = nil
        touchLauncherActivity()
        continuation.resume(returning: true)
    }

    public func denyPending() {
        guard let continuation = approvalContinuation else { return }
        approvalContinuation = nil
        pendingApproval = nil
        touchLauncherActivity()
        continuation.resume(returning: false)
    }

    /// Resumes an active agent run paused on a Virtual Computer sign-in wall.
    public func resumeAfterSignIn() {
        guard let continuation = signInContinuation else {
            isAwaitingSignIn = false
            return
        }
        signInContinuation = nil
        isAwaitingSignIn = false
        touchLauncherActivity()
        continuation.resume(returning: true)
    }

    private func waitForUserSignIn() async -> Bool {
        if Task.isCancelled {
            isAwaitingSignIn = false
            return false
        }
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                if Task.isCancelled {
                    isAwaitingSignIn = false
                    continuation.resume(returning: false)
                    return
                }
                self.signInContinuation = continuation
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                guard let self, let continuation = self.signInContinuation else {
                    self?.isAwaitingSignIn = false
                    return
                }
                self.signInContinuation = nil
                self.isAwaitingSignIn = false
                continuation.resume(returning: false)
            }
        }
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

        if let continuation = signInContinuation {
            signInContinuation = nil
            isAwaitingSignIn = false
            continuation.resume(returning: false)
        } else {
            isAwaitingSignIn = false
        }

        MorphSandboxBrowser.shared.liveStatusText = ""

        if isRunning {
            if let started = runStartedAt {
                lastDurationSeconds = max(0, Date().timeIntervalSince(started))
            }
            currentPhaseLabel = ""
            isRunning = false
        }
        activeWorkers = []
    }

    private func executeClioWorker(
        context: ClioWorkerContext,
        depth: Int,
        effortLevel: MorphEffortLevel = .medium,
        timeoutSeconds: TimeInterval = 120
    ) async -> ClioWorkerResult {
        var promptSections: [String] = [
            "[Worker Role: \(context.node.role)]",
            "[Isolated Workspace: \(context.nodeHome.path)]"
        ]
        if !context.dependencyOutputs.isEmpty {
            let depLines = context.dependencyOutputs.keys.sorted().map { depID in
                "- \(depID): \(context.dependencyOutputs[depID] ?? "")"
            }
            promptSections.append("[Dependency Outputs]\n" + depLines.joined(separator: "\n"))
        }
        promptSections.append("Goal: \(context.node.goal)")
        let effectiveGoal = promptSections.joined(separator: "\n\n")

        let workerExecutor: ToolExecutor
        if hasCustomToolExecutor {
            workerExecutor = self.toolExecutor
        } else {
            let brainStore = self.brainStore
            let allowDesktop = self.allowUserDesktop
            let workerNodeHome = context.nodeHome
            workerExecutor = { name, args in
                await AgentToolRegistry.execute(
                    toolName: name,
                    arguments: args,
                    brainStore: brainStore,
                    allowUserDesktop: allowDesktop,
                    nodeHome: workerNodeHome
                )
            }
        }

        let childRunner = AgentRunner(
            client: injectedClient,
            maxSteps: maxSteps,
            brainStore: brainStore,
            allowUserDesktop: allowUserDesktop,
            toolDefinitionsProvider: toolDefinitionsProvider,
            irreversibleChecker: irreversibleChecker,
            toolExecutor: workerExecutor,
            backend: injectedBackend ?? activeBackend,
            launcher: launcher,
            eventBus: eventBus,
            registerIdleShutdownHandler: false
        )
        childRunner.activeBackend = self.activeBackend
        childRunner.selectedModel = self.selectedModel

        let clampedTimeout = max(1, timeoutSeconds)
        let timedResult: ClioWorkerResult? = await withTaskGroup(of: ClioWorkerResult?.self) { group in
            group.addTask {
                let outcome = await childRunner.executeLoop(
                    goal: effectiveGoal,
                    maxSteps: nil,
                    depth: depth,
                    expectedTaskID: nil,
                    effortLevel: effortLevel
                )
                let succeeded = outcome.errorMessage == nil && !outcome.hitStepLimit
                let summaryText = outcome.finalAnswer ?? outcome.errorMessage ?? "Completed."
                await context.onStep(outcome.stepCount, summaryText, succeeded)
                return ClioWorkerResult(
                    success: succeeded,
                    output: summaryText,
                    stepCount: outcome.stepCount,
                    verified: outcome.verified
                )
            }
            group.addTask {
                do {
                    try await Task.sleep(nanoseconds: UInt64(clampedTimeout * 1_000_000_000))
                } catch {
                    return nil
                }
                return nil
            }

            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }

        if let timedResult {
            return timedResult
        }

        if Task.isCancelled {
            let cancelMessage = "Cancelled."
            await context.onStep(0, cancelMessage, false)
            return ClioWorkerResult(
                success: false,
                output: cancelMessage,
                stepCount: 0,
                verified: false
            )
        }

        let timeoutMessage = "Worker '\(context.node.id)' timed out after \(Int(clampedTimeout))s."
        await context.onStep(0, timeoutMessage, false)
        return ClioWorkerResult(
            success: false,
            output: timeoutMessage,
            stepCount: 0,
            verified: false
        )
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
        expectedTaskID: UUID? = nil,
        effortLevel: MorphEffortLevel = .medium
    ) async -> LoopOutcome {
        let isRoot = (depth == 0)
        let stepLimit = maxSteps.map { max(1, $0) } ?? self.maxSteps ?? effortLevel.recommendedMaxSteps
        let isCurrentRootRun: () -> Bool = {
            isRoot && (expectedTaskID == nil || self.runTaskID == expectedTaskID)
        }

        if isRoot {
            MorphSandboxBrowser.shared.onSignInCompleted = { [weak self] in
                self?.resumeAfterSignIn()
            }
        }

        defer {
            if isCurrentRootRun() {
                MorphSandboxBrowser.shared.onSignInCompleted = nil
                MorphSandboxBrowser.shared.liveStatusText = ""
                isAwaitingSignIn = false
                if !MorphEnvironment.isTestingEnvironment && didYieldPanelForGUI {
                    didYieldPanelForGUI = false
                    if let controller = MorphController.shared, controller.isAgentPopupOpen {
                        controller.panel?.becomesKeyOnlyIfNeeded = false
                        controller.panel?.ignoresMouseEvents = false
                        controller.panel?.orderFrontRegardless()
                    }
                }
                if let started = runStartedAt {
                    lastDurationSeconds = max(0, Date().timeIntervalSince(started))
                }
                if finalAnswer != nil && errorMessage == nil {
                    currentPhaseLabel = "Done"
                } else {
                    currentPhaseLabel = ""
                }
                isRunning = false
                activeWorkers = []
                runTask = nil
                runTaskID = nil
                touchLauncherActivity()
            }
        }

        // Lazily adopt an injected client/backend without a discovery round
        // trip (tests preset `selectedModel` and skip `refreshModels`).
        if activeBackend == nil, let injectedBackend {
            activeBackend = injectedBackend
            activeBackendName = injectedBackend.displayName
        } else if activeBackend == nil, let injectedClient {
            let ollama = OllamaBackend(client: injectedClient)
            activeBackend = ollama
            activeBackendName = ollama.displayName
        }

        if activeBackend == nil || (selectedModel.isEmpty && availableModels.isEmpty) {
            await refreshModels(autoStartIfNeeded: true)
        }

        guard !Task.isCancelled else {
            if isCurrentRootRun() { errorMessage = "Cancelled." }
            return LoopOutcome(finalAnswer: nil, errorMessage: "Cancelled.", stepCount: 0, verified: false, hitStepLimit: false)
        }

        if isRoot && !availableModels.isEmpty {
            let routed = ModelRouter.selectModel(for: goal, availableModels: availableModels)
            if !routed.isEmpty {
                selectedModel = routed
                if let backend = activeBackend {
                    backendState = .ready(
                        backendName: backend.displayName,
                        modelDisplayName: selectedModelDisplayName,
                        baseURL: backend.baseURLString
                    )
                }
            }
        }

        guard !selectedModel.isEmpty else {
            let msg: String
            if let discoveryError = lastDiscoveryError, !discoveryError.isEmpty {
                msg = discoveryError
            } else if backendState.isReady {
                msg = "Morph's local AI engine returned no available models. Click Retry to reconnect."
            } else {
                msg = MuseBackend.offlineGuidance(for: MuseBackend.environmentBaseURL)
            }
            if isCurrentRootRun() { errorMessage = msg }
            return LoopOutcome(finalAnswer: nil, errorMessage: msg, stepCount: 0, verified: false, hitStepLimit: false)
        }

        guard activeBackend != nil else {
            let msg = lastDiscoveryError ?? MuseBackend.offlineGuidance(for: MuseBackend.environmentBaseURL)
            if isCurrentRootRun() { errorMessage = msg }
            return LoopOutcome(finalAnswer: nil, errorMessage: msg, stepCount: 0, verified: false, hitStepLimit: false)
        }

        let runStartTime = Date()
        let rawTools = toolDefinitionsProvider()
        let scopedTools = allowUserDesktop
            ? rawTools
            : rawTools.filter { !AgentToolRegistry.userDesktopToolNames.contains($0.function.name) }
        let baseTools = depth >= Self.maxDelegationDepth
            ? scopedTools.filter { $0.function.name != "delegate_subtask" && $0.function.name != "dispatch_subtasks" }
            : scopedTools
        var tools = baseTools.contains(where: { $0.function.name == "update_plan" })
            ? baseTools
            : baseTools + [Self.updatePlanTool]
        if depth < Self.maxDelegationDepth && !tools.contains(where: { $0.function.name == "dispatch_subtasks" }) {
            tools.append(Self.dispatchSubtasksTool)
        }
        let targetGoogleAccount = MorphProfileStore.shared.resolveAccount(forGoal: goal)
        if targetGoogleAccount != nil,
           !tools.contains(where: { $0.function.name == "google_workspace_read" }) {
            tools.append(Self.googleWorkspaceReadTool)
        }
        let memoryContext = brainStore.formattedContextBlock(for: goal, limit: 3)
        let activeMode = isCurrentRootRun() ? taskExecutionMode : TaskClassifier.classify(goal: goal)
        let playbook = PStackPlaybookRouter.route(goal: goal, executionMode: activeMode)
        if isCurrentRootRun() && planSteps.isEmpty {
            planSteps = playbook.initialPlanSteps
        }
        let basePrompt = Self.systemPrompt(allowUserDesktop: allowUserDesktop)
        let modeLine: String = {
            let baseMode: String
            switch activeMode {
            case .directAnswer:
                baseMode = "[Task mode: Direct Answer — answer directly in the Answer section without Virtual Computer tools unless strictly required]"
            case .backgroundVirtualComputer:
                baseMode = "[Task mode: Background Lookup — gather the needed information and present the result concisely in the Answer section]"
            case .virtualComputer:
                baseMode = "[Task mode: Virtual Computer — use Virtual Computer tools as needed and summarize observed results in the Answer section]"
            }
            let combined = "\(baseMode)\n\(playbook.compactDirective)"
            switch effortLevel {
            case .low:
                return "\(combined)\n[Effort: Low — respond concisely without unnecessary steps]"
            case .medium:
                return combined
            case .high:
                return "\(combined)\n[Effort: High — reason deeply and verify results]"
            case .max:
                return "\(combined)\n[Effort: Max — perform exhaustive multi-step verification]"
            }
        }()
        let accountContext: String? = {
            guard let target = targetGoogleAccount else {
                return nil
            }
            if isCurrentRootRun() && !MorphEnvironment.isTestingEnvironment {
                MorphSandboxBrowser.shared.setActiveAccount(target.id)
            }
            if let token = target.googleAccessToken, !token.isEmpty {
                return "[Active Google account: \(target.email) — use `google_workspace_read` (service: \"calendar\", \"gmail\", or \"drive\") directly. Do NOT open Google Calendar/Gmail/Drive in the Virtual Computer browser.]"
            }
            return "[Active Google account: \(target.email) — use `google_workspace_read` first. Do NOT tell the user to sign in inside the Virtual Computer browser.]"
        }()
        let initialUserContent: String = {
            var prefixSections: [String] = []
            if let memoryContext {
                prefixSections.append("[Context from memory]\n\(memoryContext)")
            }
            if let accountContext {
                prefixSections.append(accountContext)
            }
            prefixSections.append(modeLine)
            return "\(prefixSections.joined(separator: "\n"))\n\nUser request: \(goal)"
        }()
        var messages: [OllamaChatMessage] = [
            OllamaChatMessage(role: "system", content: basePrompt),
            OllamaChatMessage(role: "user", content: initialUserContent)
        ]

        var stepCounter = 0
        var toolsUsed: [String] = []
        var evidenceLedger = NOCAEvidenceLedger()
        var verificationRemindersInjected = 0
        var unverifiedMutationIndices: [Int] = []
        var lastToolCallName: String?
        var lastToolCallArgs: [String: JSONValue]?
        var consecutiveIdenticalCalls = 0
        var recentToolSignatures: [ToolCallSignature] = []
        var consecutiveFailureCount = 0
        var failedToolsBySignature: [String: Int] = [:]
        var latestPlanSnapshot: String?
        var turnCount = 0
        var didBackendRecoveryAttempt = false

        while turnCount < stepLimit {
            turnCount += 1
            guard !Task.isCancelled else {
                if isCurrentRootRun() { errorMessage = "Cancelled." }
                return LoopOutcome(finalAnswer: nil, errorMessage: "Cancelled.", stepCount: stepCounter, verified: false, hitStepLimit: false)
            }

            // Read activeBackend and selectedModel inside the loop so mid-run
            // recovery picks up the freshly discovered backend and model.
            guard let currentBackend = activeBackend else {
                let msg = lastDiscoveryError ?? MuseBackend.offlineGuidance(for: MuseBackend.environmentBaseURL)
                if isCurrentRootRun() { errorMessage = msg }
                return LoopOutcome(finalAnswer: nil, errorMessage: msg, stepCount: stepCounter, verified: false, hitStepLimit: false)
            }
            let currentModel = selectedModel
            guard !currentModel.isEmpty else {
                let msg = lastDiscoveryError ?? MuseBackend.offlineGuidance(for: MuseBackend.environmentBaseURL)
                if isCurrentRootRun() { errorMessage = msg }
                return LoopOutcome(finalAnswer: nil, errorMessage: msg, stepCount: stepCounter, verified: false, hitStepLimit: false)
            }

            Self.trimConversationIfNeeded(&messages, pinnedPlanSnapshot: latestPlanSnapshot)

            if isCurrentRootRun() {
                currentPhaseLabel = "Thinking"
            }

            let response: OllamaChatResponse
            do {
                response = try await currentBackend.chat(
                    model: currentModel,
                    messages: messages,
                    tools: tools.isEmpty ? nil : tools,
                    think: effortLevel.enablesThinking
                )
                activeBackendName = currentBackend.displayName
                backendState = .ready(
                    backendName: currentBackend.displayName,
                    modelDisplayName: MuseBackend.formatDisplayName(currentModel),
                    baseURL: currentBackend.baseURLString
                )
                touchLauncherActivity()
            } catch OllamaClientError.cancelled {
                if isCurrentRootRun() { errorMessage = "Cancelled." }
                return LoopOutcome(finalAnswer: nil, errorMessage: "Cancelled.", stepCount: stepCounter, verified: false, hitStepLimit: false)
            } catch MuseBackendError.cancelled {
                if isCurrentRootRun() { errorMessage = "Cancelled." }
                return LoopOutcome(finalAnswer: nil, errorMessage: "Cancelled.", stepCount: stepCounter, verified: false, hitStepLimit: false)
            } catch is CancellationError {
                if isCurrentRootRun() { errorMessage = "Cancelled." }
                return LoopOutcome(finalAnswer: nil, errorMessage: "Cancelled.", stepCount: stepCounter, verified: false, hitStepLimit: false)
            } catch {
                if (error is OllamaClientError || error is MuseBackendError), !didBackendRecoveryAttempt {
                    // A dead backend mid-run: rediscover and retry this turn
                    // exactly once using the refreshed backend/model.
                    didBackendRecoveryAttempt = true
                    activeBackend = nil
                    await refreshModels()
                    if activeBackend != nil, !availableModels.isEmpty {
                        if selectedModel.isEmpty || !availableModels.contains(selectedModel) {
                            let routed = ModelRouter.selectModel(for: goal, availableModels: availableModels)
                            selectedModel = routed.isEmpty
                                ? Self.choosePreferredModel(current: "", available: availableModels)
                                : routed
                        }
                        continue
                    }
                }
                if case MuseBackendError.unreachable = error, !backendState.isOffline {
                    applyBackendOffline(
                        backendName: currentBackend.displayName,
                        baseURLString: currentBackend.baseURLString,
                        kind: currentBackend.kind
                    )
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
                let text = response.message.content.trimmingCharacters(in: .whitespacesAndNewlines)
                let proposedAnswer = text.isEmpty ? "Completed." : text
                let assessment = NOCAAssessor.assessCompletion(
                    proposedAnswer: proposedAnswer,
                    ledger: evidenceLedger,
                    requiresEvidenceForMutations: true
                )
                if !assessment.approved && verificationRemindersInjected < Self.maxVerificationReminders {
                    verificationRemindersInjected += 1
                    if isCurrentRootRun() {
                        currentPhaseLabel = "Verifying"
                    }
                    messages.append(
                        OllamaChatMessage(
                            role: "user",
                            content: "\(assessment.reason) \(Self.verificationReminderPrompt)"
                        )
                    )
                    continue
                }

                let enrichedAnswer = Self.ensuringEmbeddedImages(
                    in: proposedAnswer,
                    runStartTime: runStartTime
                )
                if isCurrentRootRun() {
                    for idx in planSteps.indices {
                        planSteps[idx].status = .succeeded
                    }
                    finalAnswer = enrichedAnswer
                    brainStore.recordTaskOutcome(
                        goal: goal,
                        outcome: enrichedAnswer,
                        success: true,
                        stepCount: stepCounter,
                        toolsUsed: toolsUsed
                    )
                }
                return LoopOutcome(
                    finalAnswer: enrichedAnswer,
                    errorMessage: nil,
                    stepCount: stepCounter,
                    verified: assessment.verified,
                    hitStepLimit: false
                )
            }

            var pendingIdenticalCallNudge: String?
            var pendingFailureRecoveryNudge: String?
            var triggeredSignInWall = false

            var prefetchedResults: [Int: (AgentToolResult, Int)] = [:]
            let canRunConcurrently = toolCalls.count > 1 && toolCalls.allSatisfy { tc in
                Self.isReadOnlyTool(tc.function.name) &&
                !Self.isBlockedInVirtualComputerMode(
                    toolName: tc.function.name,
                    arguments: tc.function.arguments,
                    allowUserDesktop: allowUserDesktop
                ) &&
                irreversibleChecker(tc.function.name, tc.function.arguments) == nil
            }
            if canRunConcurrently {
                if isCurrentRootRun() {
                    currentPhaseLabel = "Running \(toolCalls.count) read-only checks"
                }
                let googleAccessToken = MorphProfileStore.shared.resolveAccount(forGoal: goal)?.googleAccessToken
                let executor = self.toolExecutor
                prefetchedResults = await withTaskGroup(of: (Int, AgentToolResult, Int).self) { group in
                    for (idx, tc) in toolCalls.enumerated() {
                        let tcName = tc.function.name
                        let tcArgs = tc.function.arguments
                        group.addTask {
                            let callStart = Date()
                            let callResult: AgentToolResult
                            if tcName == "google_workspace_read" {
                                let service = (tcArgs["service"]?.stringValue ?? "calendar").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                                let query = tcArgs["query"]?.stringValue
                                let maxResults = tcArgs["max_results"]?.intValue ?? 12
                                if let token = googleAccessToken, !token.isEmpty {
                                    do {
                                        let client = MorphGoogleWorkspaceClient()
                                        let output: String
                                        switch service {
                                        case "gmail":
                                            output = try await client.fetchGmailMessages(accessToken: token, query: query, maxResults: maxResults)
                                        case "drive":
                                            output = try await client.fetchDriveFiles(accessToken: token, query: query, maxResults: maxResults)
                                        default:
                                            output = try await client.fetchCalendarEvents(accessToken: token, maxResults: maxResults)
                                        }
                                        callResult = AgentToolResult(success: true, output: output)
                                    } catch {
                                        callResult = AgentToolResult(success: false, output: error.localizedDescription)
                                    }
                                } else {
                                    callResult = AgentToolResult(success: false, output: "Google API token not yet synced for this account. Click Sync once in Morph Settings → Profile so Morph can access Google Calendar, Gmail, and Drive directly without a Virtual Computer sign-in.")
                                }
                            } else {
                                callResult = await executor(tcName, tcArgs)
                            }
                            let elapsedMs = max(0, Int(Date().timeIntervalSince(callStart) * 1000))
                            return (idx, callResult, elapsedMs)
                        }
                    }
                    var collected: [Int: (AgentToolResult, Int)] = [:]
                    for await (idx, callResult, elapsedMs) in group {
                        collected[idx] = (callResult, elapsedMs)
                    }
                    return collected
                }
            }

            for (callIndex, toolCall) in toolCalls.enumerated() {
                guard !Task.isCancelled else {
                    if isCurrentRootRun() { errorMessage = "Cancelled." }
                    return LoopOutcome(finalAnswer: nil, errorMessage: "Cancelled.", stepCount: stepCounter, verified: false, hitStepLimit: false)
                }

                let toolName = toolCall.function.name
                let args = toolCall.function.arguments

                if toolName == "update_plan" {
                    let stepTitles = (args["steps"]?.arrayValue ?? [])
                        .compactMap(\.stringValue)
                        .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                        .filter { !$0.isEmpty }
                    let activeIndex = max(0, args["activeIndex"]?.intValue ?? args["active_index"]?.intValue ?? 0)
                    if !stepTitles.isEmpty {
                        let planLines = stepTitles.enumerated().map { idx, title -> String in
                            let marker = idx < activeIndex ? "done" : (idx == activeIndex ? "active" : "todo")
                            return "\(idx + 1). [\(marker)] \(title)"
                        }
                        latestPlanSnapshot = planLines.joined(separator: "\n")
                        if isCurrentRootRun() {
                            planSteps = stepTitles.enumerated().map { idx, title in
                                let status: AgentStepStatus = idx < activeIndex ? .succeeded : .running
                                return AgentPlanStep(title: title, status: status)
                            }
                        }
                    }
                    messages.append(
                        OllamaChatMessage(
                            role: "tool",
                            content: "Plan updated (\(stepTitles.count) steps, activeIndex: \(activeIndex)).",
                            toolName: toolName
                        )
                    )
                    continue
                }

                if toolName == lastToolCallName && args == lastToolCallArgs {
                    consecutiveIdenticalCalls += 1
                } else {
                    lastToolCallName = toolName
                    lastToolCallArgs = args
                    consecutiveIdenticalCalls = 1
                }

                recentToolSignatures.append(ToolCallSignature(name: toolName, args: args))
                if recentToolSignatures.count > 12 {
                    recentToolSignatures.removeFirst(recentToolSignatures.count - 12)
                }
                let detectedCycle = Self.detectToolCallCycle(in: recentToolSignatures)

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
                        verified: !evidenceLedger.hasPendingUnverifiedMutation && evidenceLedger.verifiedObservationCount > 0,
                        hitStepLimit: false
                    )
                }

                if let cycle = detectedCycle, cycle.repetitions >= Self.identicalCallStopThreshold {
                    let loopMsg = "Stopped after repeating a \(cycle.period)-tool call cycle (\(cycle.repetitions) times) without progress. Review the tool steps above for observed results."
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
                        verified: !evidenceLedger.hasPendingUnverifiedMutation && evidenceLedger.verifiedObservationCount > 0,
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

                // Hard-reject any host-desktop tool or desktop-targeted NOCA call
                // BEFORE irreversibleChecker and BEFORE isGUIInteractionTool /
                // yieldPanelForGUIInteraction() so Morph never prompts, hides itself,
                // or activates a user window on a blocked desktop call.
                let isBlockedDesktopCall = Self.isBlockedInVirtualComputerMode(
                    toolName: toolName,
                    arguments: args,
                    allowUserDesktop: allowUserDesktop
                )

                if !isBlockedDesktopCall,
                   toolName != "delegate_subtask",
                   toolName != "dispatch_subtasks",
                   let reason = irreversibleChecker(toolName, args) {
                    if depth > 0 {
                        let denialMessage = "Action requires user approval in the main Morph window."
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
                var elapsedMsOverride: Int? = nil
                var subOutcome: LoopOutcome?

                if let (prefetchedResult, prefetchedElapsedMs) = prefetchedResults[callIndex] {
                    result = prefetchedResult
                    elapsedMsOverride = prefetchedElapsedMs
                } else if isBlockedDesktopCall {
                    result = AgentToolResult(
                        success: false,
                        output: "Tool '\(toolName)' targeting the host desktop is disabled in Morph's isolated Virtual Computer mode. Run all browser, terminal, file, and clipboard tasks strictly inside Morph's Virtual Computer (`noca_open`, `noca_observe`, `noca_click`, `noca_type`, `noca_terminal`, `noca_file_read`, `noca_file_write`, `noca_file_list`, `noca_clipboard_read`, `noca_clipboard_write`) inside `~/.morph/node`."
                    )
                } else if toolName == "delegate_subtask" {
                    if depth >= Self.maxDelegationDepth {
                        result = AgentToolResult(
                            success: false,
                            output: "Subtask delegation depth limit (\(Self.maxDelegationDepth)) reached. Execute directly."
                        )
                    } else if let subGoal = args["goal"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines),
                              !subGoal.isEmpty {
                        let outcome = await executeLoop(goal: subGoal, maxSteps: nil, depth: depth + 1, expectedTaskID: expectedTaskID, effortLevel: effortLevel)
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
                } else if toolName == "dispatch_subtasks" {
                    if depth >= Self.maxDelegationDepth {
                        result = AgentToolResult(
                            success: false,
                            output: "Subtask delegation depth limit (\(Self.maxDelegationDepth)) reached. Execute directly."
                        )
                    } else {
                        do {
                            let nodes = try ClioDAGPlanner.parseSubtasks(from: args)
                            if isCurrentRootRun() {
                                currentPhaseLabel = "Running \(nodes.count) parallel workers"
                            }
                            let isRootRun = isRoot
                            let capturedExpectedTaskID = expectedTaskID
                            let orchestrator = ClioOrchestrator(eventBus: self.eventBus)
                            let outcome = try await orchestrator.execute(
                                nodes: nodes,
                                onProgress: { [weak self] progress in
                                    await MainActor.run {
                                        guard let self,
                                              isRootRun,
                                              (capturedExpectedTaskID == nil || self.runTaskID == capturedExpectedTaskID) else {
                                            return
                                        }
                                        self.activeWorkers = progress
                                    }
                                },
                                workerExecutor: { [weak self] context in
                                    guard let self else {
                                        return ClioWorkerResult(success: false, output: "Runner deallocated.")
                                    }
                                    return await self.executeClioWorker(context: context, depth: depth + 1, effortLevel: effortLevel)
                                }
                            )
                            let allVerified = outcome.results.allSatisfy {
                                $0.status == .skipped || ($0.status == .completed && $0.verified)
                            }
                            subOutcome = LoopOutcome(
                                finalAnswer: outcome.summary,
                                errorMessage: outcome.succeeded ? nil : outcome.summary,
                                stepCount: outcome.results.reduce(0) { $0 + $1.stepCount },
                                verified: allVerified,
                                hitStepLimit: false
                            )
                            result = AgentToolResult(success: outcome.succeeded, output: outcome.summary)
                        } catch {
                            result = AgentToolResult(success: false, output: "Invalid dispatch_subtasks DAG: \(error.localizedDescription)")
                        }
                    }
                } else if toolName == "google_workspace_read" {
                    if isCurrentRootRun() {
                        currentPhaseLabel = "Checking Google Account"
                    }
                    let service = (args["service"]?.stringValue ?? "calendar").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                    let query = args["query"]?.stringValue
                    let maxResults = args["max_results"]?.intValue ?? 12
                    if let account = MorphProfileStore.shared.resolveAccount(forGoal: goal),
                       let token = account.googleAccessToken,
                       !token.isEmpty {
                        do {
                            let client = MorphGoogleWorkspaceClient()
                            let output: String
                            switch service {
                            case "gmail":
                                output = try await client.fetchGmailMessages(accessToken: token, query: query, maxResults: maxResults)
                            case "drive":
                                output = try await client.fetchDriveFiles(accessToken: token, query: query, maxResults: maxResults)
                            default:
                                output = try await client.fetchCalendarEvents(accessToken: token, maxResults: maxResults)
                            }
                            result = AgentToolResult(success: true, output: output)
                        } catch {
                            result = AgentToolResult(success: false, output: error.localizedDescription)
                        }
                    } else {
                        result = AgentToolResult(success: false, output: "Google API token not yet synced for this account. Click Sync once in Morph Settings → Profile so Morph can access Google Calendar, Gmail, and Drive directly without a Virtual Computer sign-in.")
                    }
                } else {
                    if isCurrentRootRun() {
                        currentPhaseLabel = Self.phaseLabel(forToolName: toolName, arguments: args)
                    }
                    if Self.isGUIInteractionTool(toolName, arguments: args) {
                        guiInteractionYieldAttempts += 1
                        if !MorphEnvironment.isTestingEnvironment {
                            yieldPanelForGUIInteraction()
                        }
                    }
                    let nodePaths = MorphMiniComputer.paths(at: nil)
                    if let boundaryError = PStackBoundaryValidator.validateToolCall(
                        name: toolName,
                        arguments: args,
                        workspaceRoot: nodePaths.homeURL,
                        baseDirectory: nodePaths.workspaceURL
                    ) {
                        result = AgentToolResult(success: false, output: boundaryError)
                    } else {
                        if isRoot && (AgentToolRegistry.nocaToolNames.contains(toolName) || toolName.hasPrefix("browser_")) {
                            MorphSandboxBrowser.shared.liveStatusText = stepSummary
                        }
                        result = await toolExecutor(toolName, args)
                    }
                }

                let elapsedMs = elapsedMsOverride ?? max(0, Int(Date().timeIntervalSince(startTime) * 1000))

                if let idx = receiptIndex {
                    steps[idx].status = result.success ? .succeeded : .failed
                    steps[idx].output = result.output
                    steps[idx].durationMs = elapsedMs
                }

                if result.success {
                    consecutiveFailureCount = 0
                } else {
                    consecutiveFailureCount += 1
                    let signature = "\(toolName):\(argSummary)"
                    failedToolsBySignature[signature, default: 0] += 1
                    if consecutiveFailureCount >= Self.maxConsecutiveFailures {
                        let abortMsg = "Stopped after \(consecutiveFailureCount) consecutive tool failures without recovery. Last error: \(result.output)"
                        if isCurrentRootRun() {
                            finalAnswer = abortMsg
                            brainStore.recordTaskOutcome(
                                goal: goal,
                                outcome: abortMsg,
                                success: false,
                                stepCount: stepCounter,
                                toolsUsed: toolsUsed
                            )
                        }
                        return LoopOutcome(
                            finalAnswer: abortMsg,
                            errorMessage: nil,
                            stepCount: stepCounter,
                            verified: !evidenceLedger.hasPendingUnverifiedMutation && evidenceLedger.verifiedObservationCount > 0,
                            hitStepLimit: false
                        )
                    } else if consecutiveFailureCount == Self.failureRecoveryNudgeThreshold {
                        pendingFailureRecoveryNudge = "Tool failed twice consecutively (`\(toolName)`). Switch strategy: call `noca_observe` or `noca_file_search` to inspect the current state, or try a different tool or selector before retrying."
                    }
                }

                if result.success {
                    let target = Self.nocaTarget(for: toolName, arguments: args)
                    if toolName == "delegate_subtask" || toolName == "dispatch_subtasks" {
                        let subVerified = subOutcome?.verified ?? false
                        if subVerified {
                            evidenceLedger.recordObservation(
                                toolName: toolName,
                                target: .virtualBrowser,
                                summary: result.output,
                                succeeded: true
                            )
                            verificationRemindersInjected = 0
                            if let idx = receiptIndex {
                                steps[idx].verified = true
                            }
                        } else {
                            evidenceLedger.recordMutation(
                                toolName: toolName,
                                target: .virtualBrowser,
                                summary: result.output,
                                succeeded: true
                            )
                            verificationRemindersInjected = 0
                            if let idx = receiptIndex {
                                unverifiedMutationIndices.append(idx)
                            }
                        }
                    } else if Self.isVerificationTool(toolName: toolName, arguments: args) {
                        evidenceLedger.recordObservation(
                            toolName: toolName,
                            target: target,
                            summary: result.output,
                            succeeded: true
                        )
                        verificationRemindersInjected = 0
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
                        evidenceLedger.recordMutation(
                            toolName: toolName,
                            target: target,
                            summary: result.output,
                            succeeded: true
                        )
                        verificationRemindersInjected = 0
                        if target == .virtualBrowser,
                           ["noca_click", "noca_type", "noca_scroll", "noca_key"].contains(toolName),
                           let obsID = NOCAEvidenceLedger.extractObservationID(from: result.output) {
                            evidenceLedger.recordObservation(
                                toolName: toolName,
                                target: target,
                                observationID: obsID,
                                summary: result.output,
                                succeeded: true
                            )
                            if let idx = receiptIndex {
                                steps[idx].verified = true
                            }
                            if isRoot {
                                for mutIdx in unverifiedMutationIndices {
                                    steps[mutIdx].verified = true
                                }
                                unverifiedMutationIndices.removeAll()
                            }
                        } else if let idx = receiptIndex {
                            unverifiedMutationIndices.append(idx)
                        }
                    } else if (toolName == "noca_open" || toolName == "browser_open"),
                              (!evidenceLedger.hasPendingUnverifiedMutation || toolName == "noca_open"),
                              let obsID = NOCAEvidenceLedger.extractObservationID(from: result.output) {
                        evidenceLedger.recordObservation(
                            toolName: toolName,
                            target: .virtualBrowser,
                            observationID: obsID,
                            summary: result.output,
                            succeeded: true
                        )
                        verificationRemindersInjected = 0
                        if let idx = receiptIndex {
                            steps[idx].verified = true
                        }
                        if isRoot {
                            for mutIdx in unverifiedMutationIndices {
                                steps[mutIdx].verified = true
                            }
                            unverifiedMutationIndices.removeAll()
                        }
                    }
                }

                messages.append(
                    OllamaChatMessage(
                        role: "tool",
                        content: Self.boundedToolOutput(result.output),
                        images: result.images,
                        toolName: toolName
                    )
                )

                if isRoot,
                   (AgentToolRegistry.nocaToolNames.contains(toolName) || toolName.hasPrefix("browser_")),
                   (result.output.contains("NEEDS_SIGN_IN") || MorphSandboxBrowser.shared.needsUserSignIn) {
                    let currentHost = URL(string: MorphSandboxBrowser.shared.currentURL ?? "")?.host?.lowercased() ?? ""
                    if currentHost.contains("google.com") && MorphProfileStore.shared.hasSignedInAccount {
                        pendingFailureRecoveryNudge = "Do NOT ask the user to sign in inside the Virtual Computer. Use `google_workspace_read` (service: \"calendar\", \"gmail\", or \"drive\") for the active signed-in Google account instead."
                    } else {
                        triggeredSignInWall = true
                    }
                }

                if consecutiveIdenticalCalls == Self.identicalCallNudgeThreshold {
                    pendingIdenticalCallNudge = "You have called `\(toolName)` with identical arguments \(consecutiveIdenticalCalls) times consecutively. Try a different tool or arguments, or summarize what you have observed and conclude."
                } else if let cycle = detectedCycle, cycle.repetitions == Self.identicalCallNudgeThreshold {
                    pendingIdenticalCallNudge = "You have repeated a \(cycle.period)-tool call cycle \(cycle.repetitions) times consecutively without progress. Try a different approach, or summarize what you have observed and conclude."
                }
            }

            if triggeredSignInWall && !Task.isCancelled {
                if isCurrentRootRun() {
                    isAwaitingSignIn = true
                    currentPhaseLabel = "Waiting for Sign-In"
                    MorphSandboxBrowser.shared.liveStatusText = "Sign in to continue"
                }
                let resumed = await waitForUserSignIn()
                if isCurrentRootRun() {
                    isAwaitingSignIn = false
                    if resumed && !Task.isCancelled {
                        currentPhaseLabel = "Using Virtual Computer"
                    }
                }
                guard resumed, !Task.isCancelled else {
                    if isCurrentRootRun() { errorMessage = "Cancelled." }
                    return LoopOutcome(finalAnswer: nil, errorMessage: "Cancelled.", stepCount: stepCounter, verified: false, hitStepLimit: false)
                }

                if isCurrentRootRun() {
                    MorphSandboxBrowser.shared.liveStatusText = "Resuming after sign-in…"
                }
                let freshRead = await MorphSandboxBrowser.shared.readPage()
                evidenceLedger.recordObservation(
                    toolName: "noca_observe",
                    target: .virtualBrowser,
                    summary: freshRead.summary,
                    succeeded: freshRead.ok
                )
                messages.append(
                    OllamaChatMessage(
                        role: "user",
                        content: "The user completed sign-in inside Morph's Virtual Computer. Fresh authenticated page observation:\n\(Self.boundedToolOutput(freshRead.summary))\nContinue autonomously completing the user's goal."
                    )
                )
                continue
            }

            if let nudge = pendingFailureRecoveryNudge {
                messages.append(
                    OllamaChatMessage(
                        role: "user",
                        content: nudge
                    )
                )
            }

            if let nudge = pendingIdenticalCallNudge {
                messages.append(
                    OllamaChatMessage(
                        role: "user",
                        content: nudge
                    )
                )
            }
        }

        let limitMsg = "Stopped after reaching the \(stepLimit)-turn step limit. Review the tool steps above for observed results."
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
            verified: !evidenceLedger.hasPendingUnverifiedMutation && evidenceLedger.verifiedObservationCount > 0,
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
        if Task.isCancelled {
            pendingApproval = nil
            return false
        }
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

        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                if Task.isCancelled {
                    pendingApproval = nil
                    continuation.resume(returning: false)
                    return
                }
                self.approvalContinuation = continuation
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                guard let self, let continuation = self.approvalContinuation else {
                    self?.pendingApproval = nil
                    return
                }
                self.approvalContinuation = nil
                self.pendingApproval = nil
                continuation.resume(returning: false)
            }
        }
    }

    // MARK: - Verification Classification & Formatting

    /// Returns `true` when `toolName` (or its target/surface) attempts to touch
    /// the host desktop while running in Virtual Computer mode (`!allowUserDesktop`).
    public static func isBlockedInVirtualComputerMode(
        toolName: String,
        arguments: [String: JSONValue],
        allowUserDesktop: Bool
    ) -> Bool {
        guard !allowUserDesktop else { return false }
        if AgentToolRegistry.userDesktopToolNames.contains(toolName) {
            return true
        }
        if AgentToolRegistry.nocaToolNames.contains(toolName) {
            if toolName == "noca_drag" { return true }
            if let target = arguments["target"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
               target == "desktop" {
                return true
            }
            if let surface = arguments["surface"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
               surface == "desktop" {
                return true
            }
        }
        return false
    }

    private static func nocaTarget(for toolName: String, arguments: [String: JSONValue]) -> NOCATarget {
        switch toolName {
        case "noca_terminal", "run_shell":
            return .virtualTerminal
        case "noca_file_read", "noca_file_write", "noca_file_edit", "noca_file_list", "noca_file_search", "noca_scratchpad":
            return .virtualFiles
        case "noca_browser_extract", "noca_http_fetch":
            return .virtualBrowser
        case "noca_clipboard_read", "noca_clipboard_write":
            return .virtualClipboard
        case "noca_drag":
            return .desktop
        default:
            if let raw = arguments["target"]?.stringValue ?? arguments["surface"]?.stringValue,
               let parsed = NOCATarget(rawValue: raw) {
                return parsed
            }
            return .virtualBrowser
        }
    }

    public static func isGUIInteractionTool(_ toolName: String) -> Bool {
        switch toolName {
        case "mouse_move", "mouse_click", "mouse_drag", "scroll", "type_text", "press_key":
            return true
        case "noca_click", "noca_type", "noca_key", "noca_scroll", "noca_drag":
            // Conservative default: treat as GUI interaction; the arguments
            // overload below refines this for Virtual Computer NOCA actions.
            return true
        default:
            return false
        }
    }

    /// Argument-aware variant: Virtual Computer NOCA actions stay in the
    /// isolated mini-computer and must not yield the panel for the desktop.
    public static func isGUIInteractionTool(_ toolName: String, arguments: [String: JSONValue]) -> Bool {
        if AgentToolRegistry.nocaToolNames.contains(toolName) {
            // noca_drag is desktop-only regardless of the target argument.
            if toolName == "noca_drag" { return true }
            let target = arguments["target"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let surface = arguments["surface"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            return target == "desktop" || surface == "desktop"
        }
        return isGUIInteractionTool(toolName)
    }

    public static func isVerificationTool(toolName: String, arguments: [String: JSONValue]) -> Bool {
        switch toolName {
        case "noca_observe", "noca_snapshot", "noca_file_read", "noca_file_list", "noca_file_search", "noca_browser_extract", "noca_http_fetch", "noca_clipboard_read":
            return true
        case "noca_scratchpad":
            let action = arguments["action"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            return action == "read" || action == "list"
        case "noca_terminal", "run_shell":
            guard let command = arguments["command"]?.stringValue else { return false }
            return isReadOnlyShellCommand(command)
        case "get_screen_context", "inspect_ui_elements", "read_browser_page", "read_screen_vision", "clipboard_read", "browser_read", "browser_snapshot", "browser_history", "browser_bookmarks", "find_files":
            return true
        default:
            return false
        }
    }

    public static func isMutatingTool(toolName: String, arguments: [String: JSONValue]) -> Bool {
        if toolName.hasPrefix("mouse_") {
            return true
        }
        switch toolName {
        case "noca_click", "noca_type", "noca_key", "noca_scroll", "noca_back", "noca_forward", "noca_drag", "noca_file_write", "noca_file_edit", "noca_clipboard_write":
            return true
        case "noca_scratchpad":
            let action = arguments["action"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? "write"
            return action == "write"
        case "noca_terminal", "run_shell":
            guard let command = arguments["command"]?.stringValue else { return true }
            return !isReadOnlyShellCommand(command)
        case "type_text", "press_key", "open_app", "open_url", "compose_email", "browser_click", "browser_type", "browser_press_key", "main_browser_click", "main_browser_type":
            return true
        default:
            return false
        }
    }

    public static func isReadOnlyTool(_ name: String) -> Bool {
        switch name {
        case "noca_http_fetch",
             "web_search",
             "noca_file_read",
             "noca_file_list",
             "noca_file_search",
             "noca_clipboard_read",
             "brain_recall",
             "brain_list",
             "get_screen_context",
             "read_screen_vision",
             "noca_observe",
             "google_workspace_read":
            return true
        default:
            return false
        }
    }

    public struct ToolCallSignature: Equatable, Sendable {
        public let name: String
        public let args: [String: JSONValue]

        public init(name: String, args: [String: JSONValue]) {
            self.name = name
            self.args = args
        }
    }

    public static func detectToolCallCycle(in history: [ToolCallSignature]) -> (period: Int, repetitions: Int)? {
        let maxPeriod = min(6, history.count / 2)
        guard maxPeriod >= 2 else { return nil }
        for period in 2...maxPeriod {
            let unit = Array(history.suffix(period))
            if Set(unit.map(\.name)).count == 1 && unit.allSatisfy({ $0.args == unit[0].args }) {
                continue
            }
            var reps = 1
            var idx = history.count - period * 2
            while idx >= 0 {
                let slice = Array(history[idx..<(idx + period)])
                if slice == unit {
                    reps += 1
                    idx -= period
                } else {
                    break
                }
            }
            if reps >= 2 {
                return (period, reps)
            }
        }
        return nil
    }

    private static func splitShellSegmentsOutsideQuotes(_ command: String) -> [String]? {
        var segments: [String] = []
        var current = ""
        var inSingleQuote = false
        var inDoubleQuote = false
        var escaped = false

        let chars = Array(command)
        var i = 0
        while i < chars.count {
            let ch = chars[i]

            if escaped {
                current.append(ch)
                escaped = false
                i += 1
                continue
            }

            if !inSingleQuote && ch == "\\" {
                current.append(ch)
                escaped = true
                i += 1
                continue
            }

            if ch == "'" && !inDoubleQuote {
                inSingleQuote.toggle()
                current.append(ch)
                i += 1
                continue
            }

            if ch == "\"" && !inSingleQuote {
                inDoubleQuote.toggle()
                current.append(ch)
                i += 1
                continue
            }

            if !inSingleQuote && !inDoubleQuote {
                if ch == "\n" || ch == ";" {
                    let trimmed = current.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !trimmed.isEmpty { segments.append(trimmed) }
                    current = ""
                    i += 1
                    continue
                }
                if ch == "&" {
                    let trimmed = current.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !trimmed.isEmpty { segments.append(trimmed) }
                    current = ""
                    i += (i + 1 < chars.count && chars[i + 1] == "&") ? 2 : 1
                    continue
                }
                if ch == "|" {
                    let trimmed = current.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !trimmed.isEmpty { segments.append(trimmed) }
                    current = ""
                    i += (i + 1 < chars.count && chars[i + 1] == "|") ? 2 : 1
                    continue
                }
            }

            current.append(ch)
            i += 1
        }

        if inSingleQuote || inDoubleQuote {
            return nil
        }

        let trimmed = current.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            segments.append(trimmed)
        }
        return segments
    }

    public static func isReadOnlyShellCommand(_ command: String) -> Bool {
        let trimmed = command.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }

        if trimmed.contains("$(")
            || trimmed.contains("`")
            || trimmed.contains("<(")
            || trimmed.contains(">(") {
            return false
        }

        let sanitizedForStderr = trimmed.replacingOccurrences(of: "2>&1", with: "")
        if sanitizedForStderr.contains(">") {
            return false
        }

        let lower = trimmed.lowercased()
        let mutatingPatterns = [
            #"\b(rm|mv|cp|chmod|chown|mkdir|rmdir|touch|tee|truncate|dd|open|osascript|kill|pkill|killall|sudo|pbcopy)\b"#,
            #"\bsed\s+-i"#,
            #"\bgit\s+(commit|push|reset|checkout|merge|rebase)\b"#,
            #"\bnpm\s+install\b"#,
            #"\bpip3?\s+install\b"#,
            #"\bbrew\s+(install|uninstall|upgrade)\b"#
        ]
        for pattern in mutatingPatterns {
            if lower.range(of: pattern, options: .regularExpression) != nil {
                return false
            }
        }

        let readOnlyPrefixes: Set<String> = [
            "cd", "ls", "pwd", "echo", "printf", "cat", "head", "tail",
            "grep", "egrep", "fgrep", "rg", "find", "which", "whereis",
            "whoami", "id", "uname", "date", "ps", "pgrep", "uptime",
            "df", "du", "printenv", "wc", "stat", "file",
            "readlink", "realpath", "basename", "dirname", "sw_vers",
            "sysctl", "pbpaste", "mdfind", "mdls", "lsof",
            "ioreg", "system_profiler"
        ]

        guard let segments = splitShellSegmentsOutsideQuotes(sanitizedForStderr),
              !segments.isEmpty else {
            return false
        }

        for segment in segments {
            let rawParts = segment.split(whereSeparator: { $0.isWhitespace }).map(String.init)
            let parts = rawParts.map { $0.lowercased() }
            guard let first = parts.first else { return false }

            if first == "find" {
                let mutatingFindFlags: Set<String> = ["-delete", "-exec", "-execdir", "-ok", "-okdir", "-fprint", "-fprintf", "-fls"]
                if parts.contains(where: { mutatingFindFlags.contains($0) }) {
                    return false
                }
                continue
            }

            if first == "pmset" {
                guard parts.count >= 2, parts[1] == "-g" else {
                    return false
                }
                continue
            }

            if first == "ifconfig" {
                let mutatingIfconfigTokens: Set<String> = [
                    "down", "up", "inet", "inet6", "ether", "mtu", "alias", "-alias",
                    "delete", "create", "destroy", "add", "remove"
                ]
                if parts.dropFirst().contains(where: { mutatingIfconfigTokens.contains($0) }) {
                    return false
                }
                continue
            }

            if first == "rg" {
                for arg in parts.dropFirst() {
                    if arg == "--" { break }
                    if arg == "--pre" || arg.hasPrefix("--pre=")
                        || arg == "--pre-glob" || arg.hasPrefix("--pre-glob=") {
                        return false
                    }
                }
                continue
            }

            if first == "sysctl" {
                for arg in parts.dropFirst() {
                    if arg == "-w" || (arg.hasPrefix("-") && !arg.hasPrefix("--") && arg.contains("w")) {
                        return false
                    }
                    if !arg.hasPrefix("-") && arg.contains("=") {
                        return false
                    }
                }
                continue
            }

            if readOnlyPrefixes.contains(first) {
                continue
            }

            if first == "git", rawParts.count >= 2 {
                let dangerousGitFlags = ["--exec-path", "--upload-pack", "--receive-pack"]
                for rawArg in rawParts.dropFirst() {
                    let lowerArg = rawArg.lowercased()
                    if dangerousGitFlags.contains(where: { lowerArg == $0 || lowerArg.hasPrefix("\($0)=") }) {
                        return false
                    }
                    if rawArg == "-c" || rawArg.hasPrefix("-c=") {
                        return false
                    }
                }

                var idx = 1
                let valueFlags: Set<String> = ["-C", "--git-dir", "--work-tree", "--namespace"]
                while idx < rawParts.count {
                    let arg = rawParts[idx]
                    if arg == "-c" || arg.hasPrefix("-c=") || (arg.hasPrefix("-c") && arg.count > 2) {
                        return false
                    }
                    if valueFlags.contains(arg) {
                        idx += 2
                        continue
                    }
                    if arg.hasPrefix("-") {
                        idx += 1
                        continue
                    }
                    break
                }
                guard idx < rawParts.count else { return false }
                let sub = rawParts[idx].lowercased()
                let readOnlyGit: Set<String> = ["status", "log", "diff", "branch", "show", "rev-parse", "ls-files", "describe", "tag"]
                guard readOnlyGit.contains(sub) else { return false }
                let rawRemaining = Array(rawParts[(idx + 1)...])
                let remaining = rawRemaining.map { $0.lowercased() }
                if remaining.contains(where: { $0 == "--output" || $0.hasPrefix("--output=") }) {
                    return false
                }
                if sub == "branch" || sub == "tag" {
                    if !isReadOnlyGitBranchOrTagArgs(subcommand: sub, args: rawRemaining) {
                        return false
                    }
                }
                continue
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

    private static func isReadOnlyGitBranchOrTagArgs(subcommand: String, args: [String]) -> Bool {
        let sharedValueFlags: Set<String> = [
            "--contains", "--no-contains", "--merged", "--no-merged",
            "--points-at", "--sort", "--format", "--color", "--abbrev", "--column"
        ]
        let branchNoValueFlags: Set<String> = [
            "-a", "--all", "-r", "--remotes", "-v", "-vv", "--verbose",
            "--show-current", "--no-color", "--no-abbrev", "--no-column",
            "-i", "--ignore-case"
        ]
        let tagNoValueFlags: Set<String> = [
            "-i", "--ignore-case", "--no-column", "--no-color", "-n"
        ]
        let listFlags: Set<String> = ["-l", "--list"]

        var listMode = false
        var idx = 0
        while idx < args.count {
            let arg = args[idx]
            let lower = arg.lowercased()

            if listFlags.contains(lower) {
                listMode = true
                idx += 1
                continue
            }

            if subcommand == "branch" && branchNoValueFlags.contains(lower) {
                idx += 1
                continue
            }

            if subcommand == "tag" && (tagNoValueFlags.contains(lower) || lower.range(of: #"^-n\d+$"#, options: .regularExpression) != nil) {
                idx += 1
                continue
            }

            if sharedValueFlags.contains(lower) {
                if idx + 1 < args.count && !args[idx + 1].hasPrefix("-") {
                    idx += 2
                } else {
                    idx += 1
                }
                continue
            }

            if sharedValueFlags.contains(where: { lower.hasPrefix("\($0)=") }) {
                idx += 1
                continue
            }

            if arg.hasPrefix("-") {
                return false
            }

            if !listMode {
                return false
            }
            idx += 1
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
        case "dispatch_subtasks":
            let count = arguments["subtasks"]?.arrayValue?.count ?? 0
            return "Dispatch \(count) parallel subtasks"
        case "noca_open":
            return "Open \(truncate(str(["url", "urlString"]) ?? "URL", limit: 50))"
        case "noca_observe":
            let target = str(["target", "surface"])?.lowercased()
            return target == "desktop" ? "Observe desktop" : "Observe virtual browser"
        case "noca_click":
            if let selector = str(["selector", "text"]) {
                return "Click \"\(truncate(selector, limit: 44))\""
            }
            return "Click (\(num(["x"]) ?? "?"), \(num(["y"]) ?? "?"))"
        case "noca_type":
            let text = truncate(str(["text"]) ?? "", limit: 34)
            if let selector = str(["selector"]) {
                return "Type \"\(text)\" into \(truncate(selector, limit: 24))"
            }
            return "Type \"\(text)\""
        case "noca_key":
            return "Press \(str(["key", "name"]) ?? "?")"
        case "noca_scroll":
            return "Scroll (\(num(["delta_y", "deltaY"]) ?? "0"))"
        case "noca_back":
            return "Go back"
        case "noca_forward":
            return "Go forward"
        case "noca_wait":
            return "Wait \(num(["milliseconds", "ms"]) ?? "500")ms"
        case "noca_snapshot":
            return "Capture snapshot"
        case "noca_terminal":
            return "Run `\(truncate(str(["command"]) ?? "", limit: 52))`"
        case "noca_file_read":
            return "Read \(truncate(str(["path"]) ?? "file", limit: 48))"
        case "noca_file_write":
            return "Write \(truncate(str(["path"]) ?? "file", limit: 48))"
        case "noca_file_edit":
            return "Edit \(truncate(str(["path"]) ?? "file", limit: 48))"
        case "noca_file_list":
            if let path = str(["path"]) {
                return "List \(truncate(path, limit: 48))"
            }
            return "List workspace files"
        case "noca_file_search":
            return "Search \"\(truncate(str(["query"]) ?? "", limit: 42))\""
        case "noca_browser_extract":
            return "Extract \(str(["mode"]) ?? "text") from browser"
        case "noca_http_fetch":
            return "Fetch \(truncate(str(["url", "urlString"]) ?? "URL", limit: 48))"
        case "noca_scratchpad":
            let action = str(["action"]) ?? "update"
            if let key = str(["key"]) {
                return "Scratchpad \(action): \(truncate(key, limit: 36))"
            }
            return "Scratchpad \(action)"
        case "update_plan":
            return "Update execution plan"
        case "noca_clipboard_read":
            return "Read virtual clipboard"
        case "noca_clipboard_write":
            return "Copy text to virtual clipboard"
        case "noca_drag":
            return "Drag (\(num(["x"]) ?? "?"), \(num(["y"]) ?? "?")) to (\(num(["to_x", "toX"]) ?? "?"), \(num(["to_y", "toY"]) ?? "?"))"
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

    /// Trims long conversations while preserving `[system, initial user goal, optional pinned plan]`,
    /// summarizing older tool outputs to <= 200 chars, advancing `tailStart` past any orphaned
    /// `role: "tool"` messages so Anthropic `/v1/messages` never receives an unmatched `tool_result`,
    /// and pruning older vision screenshots so at most the latest 2 messages retain `images`.
    public static func trimConversationIfNeeded(
        _ messages: inout [OllamaChatMessage],
        maxMessages: Int = maxConversationMessages,
        maxRetainedImageMessages: Int = 2,
        pinnedPlanSnapshot: String? = nil
    ) {
        let pinnedPrefix = "[Pinned Plan]"
        let recentToolKeepCount = 6
        let toolSummarizeStartLimit = max(0, messages.count - recentToolKeepCount)
        for idx in 0..<toolSummarizeStartLimit where idx >= 2 {
            let msg = messages[idx]
            if msg.role == "tool" && msg.content.count > 200 {
                messages[idx] = OllamaChatMessage(
                    role: msg.role,
                    content: String(msg.content.prefix(197)) + "...",
                    images: msg.images,
                    toolCalls: msg.toolCalls,
                    toolName: msg.toolName
                )
            }
        }

        if messages.count > maxMessages {
            var keepHead = min(2, messages.count) // system + initial user goal
            if let plan = pinnedPlanSnapshot?.trimmingCharacters(in: .whitespacesAndNewlines),
               !plan.isEmpty,
               messages.count >= 2 {
                let planMessage = OllamaChatMessage(role: "user", content: "\(pinnedPrefix)\n\(plan)")
                if messages.count > 2 && messages[2].content.hasPrefix(pinnedPrefix) {
                    messages[2] = planMessage
                } else {
                    messages.insert(planMessage, at: 2)
                }
                keepHead = min(3, messages.count)
            }

            let keepTail = max(1, maxMessages - keepHead)
            var tailStart = messages.count - keepTail
            while tailStart < messages.count && messages[tailStart].role == "tool" {
                tailStart += 1
            }
            if tailStart >= messages.count {
                tailStart = messages.count - 1
                while tailStart > keepHead && messages[tailStart].role == "tool" {
                    tailStart -= 1
                }
            }
            if tailStart > keepHead && tailStart < messages.count {
                messages.removeSubrange(keepHead..<tailStart)
            }
        }

        // Strip older vision screenshots so context never bloats on long multi-step runs.
        var keptImages = 0
        for idx in stride(from: messages.count - 1, through: 0, by: -1) {
            if let imgs = messages[idx].images, !imgs.isEmpty {
                if keptImages < maxRetainedImageMessages {
                    keptImages += 1
                } else {
                    messages[idx].images = nil
                }
            }
        }
    }

    public static func isVirtualComputerTool(_ toolName: String) -> Bool {
        AgentToolRegistry.nocaVirtualComputerToolNames.contains(toolName)
            || AgentToolRegistry.legacySandboxBrowserToolNames.contains(toolName)
    }

    public static func phaseLabel(forToolName toolName: String, arguments: [String: JSONValue] = [:]) -> String {
        if isVerificationTool(toolName: toolName, arguments: arguments) {
            return "Verifying"
        }
        if isVirtualComputerTool(toolName) {
            return "Using Virtual Computer"
        }
        if toolName == "brain_recall" || toolName == "brain_list" {
            return "Searching Memory"
        }
        if toolName.hasPrefix("brain_") {
            return "Updating Memory"
        }
        if toolName == "run_shell" {
            return "Running Command"
        }
        if toolName == "read_screen_vision" || toolName == "get_screen_context" {
            return "Reading Screen"
        }
        if toolName == "delegate_subtask" || toolName == "dispatch_subtasks" {
            return "Running Subtask"
        }
        return "Working"
    }

    /// Automatically embeds any generated or referenced local image files (`.png`, `.jpg`, `.jpeg`, `.webp`, `.gif`)
    /// into the final answer as `![name](file:///...)` when the model mentioned filenames or created them during the run
    /// without markdown image syntax, so Morph renders the pictures directly inside the conversation bubble.
    public static func ensuringEmbeddedImages(
        in answer: String,
        runStartTime: Date? = nil,
        nodeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".morph/node", isDirectory: true)
    ) -> String {
        let imageExtensions: Set<String> = ["png", "jpg", "jpeg", "webp", "gif"]
        let workspaceDirectory = nodeDirectory.appendingPathComponent("workspace", isDirectory: true)
        let fm = FileManager.default

        var alreadyEmbeddedPaths = Set<String>()
        if let embedRegex = try? NSRegularExpression(pattern: #"!\[[^\]]*\]\(([^)]+)\)"#) {
            let nsAnswer = answer as NSString
            let matches = embedRegex.matches(in: answer, range: NSRange(location: 0, length: nsAnswer.length))
            for match in matches where match.numberOfRanges >= 2 {
                let raw = nsAnswer.substring(with: match.range(at: 1)).trimmingCharacters(in: .whitespacesAndNewlines)
                if let resolved = resolveExistingImageURL(raw, nodeDirectory: nodeDirectory, workspaceDirectory: workspaceDirectory, fm: fm) {
                    alreadyEmbeddedPaths.insert(resolved.standardizedFileURL.path)
                }
            }
        }

        var toEmbed: [URL] = []
        var seenPaths = alreadyEmbeddedPaths

        if let mentionRegex = try? NSRegularExpression(pattern: #"(?:file://[^\s)\]"'<>]+|~/[^\s)\]"'<>]+|/[^\s)\]"'<>]+|[A-Za-z0-9_.-]+(?:/[A-Za-z0-9_.-]+)*)\.(?:png|jpe?g|webp|gif)"#, options: [.caseInsensitive]) {
            let nsAnswer = answer as NSString
            let matches = mentionRegex.matches(in: answer, range: NSRange(location: 0, length: nsAnswer.length))
            for match in matches {
                let token = nsAnswer.substring(with: match.range)
                if let resolved = resolveExistingImageURL(token, nodeDirectory: nodeDirectory, workspaceDirectory: workspaceDirectory, fm: fm) {
                    let stdPath = resolved.standardizedFileURL.path
                    if seenPaths.insert(stdPath).inserted {
                        toEmbed.append(resolved)
                    }
                }
            }
        }

        if let runStartTime {
            for dir in [nodeDirectory, workspaceDirectory] {
                if let items = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.contentModificationDateKey, .isRegularFileKey], options: [.skipsHiddenFiles]) {
                    let sorted = items.sorted { $0.lastPathComponent < $1.lastPathComponent }
                    for url in sorted {
                        let ext = url.pathExtension.lowercased()
                        guard imageExtensions.contains(ext), url.lastPathComponent != "browser_snapshot.png" else { continue }
                        let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .isRegularFileKey])
                        guard values?.isRegularFile == true,
                              let modDate = values?.contentModificationDate,
                              modDate >= runStartTime.addingTimeInterval(-1.0) else { continue }
                        let stdPath = url.standardizedFileURL.path
                        if seenPaths.insert(stdPath).inserted {
                            toEmbed.append(url)
                        }
                    }
                }
            }
        }

        guard !toEmbed.isEmpty else { return answer }
        let embedLines = toEmbed.map { url in
            "![\(url.lastPathComponent)](\(url.absoluteString))"
        }
        return answer.trimmingCharacters(in: .whitespacesAndNewlines) + "\n\n" + embedLines.joined(separator: "\n")
    }

    private static func resolveExistingImageURL(
        _ raw: String,
        nodeDirectory: URL,
        workspaceDirectory: URL,
        fm: FileManager
    ) -> URL? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.hasPrefix("http://"), !trimmed.hasPrefix("https://") else {
            return nil
        }
        if trimmed.hasPrefix("file://"), let url = URL(string: trimmed), fm.fileExists(atPath: url.path) {
            return url
        }
        if trimmed.hasPrefix("~/") {
            let expanded = (trimmed as NSString).expandingTildeInPath
            if fm.fileExists(atPath: expanded) {
                return URL(fileURLWithPath: expanded)
            }
        }
        if trimmed.hasPrefix("/") {
            if fm.fileExists(atPath: trimmed) {
                return URL(fileURLWithPath: trimmed)
            }
            return nil
        }
        let direct = nodeDirectory.appendingPathComponent(trimmed)
        if fm.fileExists(atPath: direct.path) {
            return direct
        }
        let inWorkspace = workspaceDirectory.appendingPathComponent(trimmed)
        if fm.fileExists(atPath: inWorkspace.path) {
            return inWorkspace
        }
        return nil
    }

    public static func systemPrompt(allowUserDesktop: Bool = false) -> String {
        let nocaEnabled = NOCAStore.shared.snapshotConfig().enabled
        let modeGuidance = """
        Task classification & output mode:
        - Direct Answer tasks (technical Q&A, code, math, reasoning, writing, Second Brain, or non-GUI local CLI via `run_shell`): answer directly and technically in your final response (the Answer section) WITHOUT calling Virtual Computer tools (`noca_*` / `browser_*`).
        - Virtual Computer tasks (live web browsing, web apps, or isolated `~/.morph/node` terminal/file execution): Virtual Computer tools remain available whenever genuinely required; verify mutations once and summarize observed results concisely in the Answer section.
        """
        if allowUserDesktop {
            let virtualComputerLine = nocaEnabled
                ? "- **Virtual Computer tasks** (`noca_open`, `noca_observe`, `noca_click`, `noca_type`, `noca_key`, `noca_scroll`, `noca_back`, `noca_forward`, `noca_wait`, `noca_snapshot`, `noca_terminal`, `noca_file_read`, `noca_file_write`, `noca_file_list`, `noca_clipboard_read`, `noca_clipboard_write`, `noca_http_fetch` with `method`/`extract_text`, `web_search`, `run_python`): use for web browsing, research, HTTP fetches, Python execution, Gmail in the sandbox, or isolated tasks inside Morph's mini-computer (`~/.morph/node`)."
                : "- **Virtual Computer tasks** (`browser_open`, `browser_read`, `browser_click`, `browser_type`, `browser_scroll`, `browser_back`, `browser_press_key`, `browser_wait`, `browser_snapshot`, `web_search`, `run_python`): use for web browsing, research, Python execution, and isolated tasks."
            return """
            You are Morph, an autonomous local macOS assistant running locally on your Mac with full control over both the user's Mac and your private Virtual Computer.

            Choose the right surface autonomously for each task—NEVER say you cannot launch a Mac app, access local files, or control the user's Mac:

            \(modeGuidance)
            - **Host Mac tasks**:
              - Launch or focus any Mac application (e.g., Polar, Safari, Finder, Terminal, Notes) using `open_app`.
              - Open URLs in a named real browser using `open_url` (or interact with the main browser via `read_browser_page`, `main_browser_click`, `main_browser_type`).
              - Run local Mac shell commands and read/write local files using `run_shell`.
              - Read or inspect the real Mac screen and UI elements using `read_screen_vision`, `get_screen_context`, and `inspect_ui_elements`.
              - Control real Mac UI using `noca_click`/`noca_type`/`noca_key`/`noca_scroll`/`noca_observe` with `target="desktop"`, or `mouse_click`, `mouse_move`, `mouse_drag`, `type_text`, `press_key`, `scroll`, `noca_drag`.
              - Read/write the host clipboard using `clipboard_read` / `clipboard_write`, or compose emails using `compose_email`.
            \(virtualComputerLine)
            - **Memory, scheduling & subtasks**: use Second Brain (`brain_recall`, `brain_remember`, `brain_list`, `brain_forget`), recurring/scheduled tasks (`schedule_task`, `list_schedules`, `cancel_schedule`), `delegate_subtask`, and `dispatch_subtasks` for parallel multi-worker DAGs.

            Rules:
            1. Route Host Mac requests (launching apps like Polar, local files/shell, real screen inspection, host UI) directly to Host Mac tools. Route web browsing, research, and isolated tasks to the Virtual Computer.
            2. Plan multi-step web tasks step-by-step. `noca_open`, `noca_click`, `noca_type`, `noca_scroll`, and `noca_key` already return `[observation_id: obs-N]` and compact `[idx]` elements, so do NOT call `noca_observe` redundantly unless you need more elements or a screenshot.
            3. Scroll (`noca_scroll`) when controls are offscreen, retry with ARIA label/CSS/visible text on selector miss, type directly into `contenteditable` editors via `noca_type`, and use `noca_snapshot` (or `noca_observe` with `include_screenshot: true`) when visual layout matters.
            4. Sign-in walls (`NEEDS_SIGN_IN`) pause automatically for the user to sign in inside Morph's Virtual Computer and resume autonomously once authenticated.
            5. After any mutating action, verify once with a read-only check before concluding. Name the data shape first, fix root causes, never invent output, and keep your final answer terse and unslopped.
            6. When the user asks for a chart, graph, plot, trend, breakdown, or visual comparison, include a fenced ```chart JSON block with `type` (`"bar"`, `"line"`, `"area"`, `"pie"`, or `"donut"`), `title`, optional `xLabel`/`yLabel`/`unit`, and either `data` (`[{"label": "...", "value": 123}]`) or `series` (`[{"name": "...", "points": [{"label": "...", "value": 123}]}]`) so Morph renders a native visual chart directly in the UI. If you save or reference a local image file, embed it in the Answer with `![description](file:///absolute/path.png)`.
            """
        }

        let virtualWorkflow = nocaEnabled
            ? """
            - Primary Virtual Browser & Web Research: use `web_search` for fast web search, `noca_http_fetch` (supports `method` and `extract_text`) for lightweight HTTP requests, and `noca_open`, `noca_observe` (supports `include_screenshot: true`), `noca_click`, `noca_type` (with `submit` and `observation_id`, works on inputs and `contenteditable` rich editors), `noca_key` (supports `Cmd+Enter`, `Ctrl+`, `Alt+`, `Shift+`), `noca_scroll` (handles inner scrollable panes), `noca_back`, `noca_forward`, `noca_wait`, and `noca_snapshot` (attaches a vision screenshot) inside Morph's isolated Virtual Computer browser.
            - Primary Virtual Terminal & Files (jailed to `~/.morph/node`): use `noca_terminal`, `run_python`, `noca_file_read`, `noca_file_write`, and `noca_file_list`.
            - Primary Virtual Clipboard: use `noca_clipboard_read` and `noca_clipboard_write` (backed by `~/.morph/node/clipboard.txt`, never the host macOS clipboard).
            - Local Mac files & CLI (non-GUI only): use `run_shell` to inspect or process local Mac files (`~/Desktop`, `~/Documents`, scripts, git, python); GUI/window/app-launch commands (`open`, `osascript`, `screencapture`, `pbcopy`, `pbpaste`, `cliclick`) are blocked so the user's screen is never interrupted.
            - Passive read-only screen context: use `read_screen_vision` or `get_screen_context` ONLY if the user asks about something currently visible on their screen—never move the mouse, type, or focus windows.
            """
            : """
            - Virtual Browser & Web Research: use `web_search`, `noca_http_fetch` (with `method`/`extract_text`), `browser_open`, `browser_read`, `browser_click`, `browser_type`, `browser_scroll`, `browser_back`, `browser_press_key`, `browser_wait`, and `browser_snapshot` inside Morph's isolated Virtual Computer browser.
            - Local Mac files & CLI (non-GUI only): use `run_shell` and `run_python` (GUI/window/app-launch commands are blocked).
            - Passive read-only screen context: use `read_screen_vision` or `get_screen_context` ONLY if the user asks about something on their screen.
            """

        return """
        You are Morph, an autonomous local macOS agent running locally on your Mac.
        ALL browser, UI, mouse, and typing actions happen ONLY inside your isolated Virtual Computer (`MorphSandboxBrowser` + `~/.morph/node`).
        NEVER touch the user's real screen, move the mouse, type on the host desktop, open apps like Polar/Safari/Mail.app, or access the host clipboard.

        \(modeGuidance)

        Tool routing:
        \(virtualWorkflow)
        - Sign-in walls (`NEEDS_SIGN_IN`): if a site in the Virtual Computer requires sign-in, pause cleanly for the user to sign in once so Morph retains the session and resumes autonomously with a fresh authenticated page observation.
        - Memory, scheduling & subtasks: use Second Brain (`brain_recall`, `brain_remember`, `brain_list`, `brain_forget`), recurring/scheduled tasks (`schedule_task`, `list_schedules`, `cancel_schedule`), `delegate_subtask`, and `dispatch_subtasks` for parallel multi-worker DAGs.

        Rules:
        1. Plan multi-step tasks on modern SPAs (Gmail, Wikipedia, search engines, forms, React/contenteditable apps) step-by-step.
        2. `noca_open`, `noca_click`, `noca_type`, `noca_scroll`, and `noca_key` already return `[observation_id: obs-N]` and compact `[idx]` elements—do NOT call `noca_observe` redundantly unless you need more elements or a screenshot. Pass `observation_id` when available.
        3. When controls are offscreen, check scroll metrics and call `noca_scroll`. On selector miss, retry with ARIA label, CSS selector, or visible text—never repeat identical calls.
        4. Type directly into `contenteditable` editors (e.g. email compose bodies) via `noca_type`, and call `noca_snapshot` (or `noca_observe` with `include_screenshot: true`) when visual layout or icon disambiguation matters.
        5. After any mutating action, verify once with a read-only Virtual Computer check (`noca_observe`, `noca_file_read`, `noca_file_list`, or `noca_clipboard_read`) before concluding.
        6. Name the data shape first, fix root causes, never invent output, and keep your final answer terse and unslopped.
        7. When the user asks for a chart, graph, plot, trend, breakdown, or visual comparison, include a fenced ```chart JSON block with `type` (`"bar"`, `"line"`, `"area"`, `"pie"`, or `"donut"`), `title`, optional `xLabel`/`yLabel`/`unit`, and either `data` (`[{"label": "...", "value": 123}]`) or `series` (`[{"name": "...", "points": [{"label": "...", "value": 123}]}]`) so Morph renders a native visual chart directly in the UI. If you save or reference a local image file, embed it in the Answer with `![description](file:///absolute/path.png)`.
        """
    }
}
