import Cocoa
import SwiftUI
import Combine

/// A persisted, user-chosen anchor for the Spotlight floating bar.
///
/// `x` is the bar's left edge and `top` is its top edge, both in Cocoa screen
/// coordinates (origin at bottom-left). We store the *top* edge rather than the
/// frame origin so that the bar's top stays fixed as it expands and collapses
/// vertically when the agent shows execution steps or results.
public struct SpotlightAnchor: Codable, Equatable, Sendable {
    public let x: CGFloat
    public let top: CGFloat

    public init(x: CGFloat, top: CGFloat) {
        self.x = x
        self.top = top
    }

    public var isFinite: Bool {
        x.isFinite && top.isFinite
    }
}

/// A concise, non-technical quick workflow chip shown in the idle Spotlight bar.
public struct QuickWorkflow: Identifiable, Equatable, Sendable {
    public let id: String
    public let title: String
    public let icon: String
    public let prompt: String

    public init(id: String, title: String, icon: String, prompt: String) {
        self.id = id
        self.title = title
        self.icon = icon
        self.prompt = prompt
    }
}

/// Minimal state model for Morph's Spotlight-style floating bar and Morph agent runner.
@MainActor
public final class NotchModel: ObservableObject {
    public static let compactPopupHeight: CGFloat = 44
    public static let agentPopupIdleHeight: CGFloat = 44
    public static let expandedPopupHeight: CGFloat = 416

    public static let defaultQuickWorkflows: [QuickWorkflow] = [
        QuickWorkflow(
            id: "research",
            title: "Research",
            icon: "magnifyingglass",
            prompt: "Research "
        ),
        QuickWorkflow(
            id: "draft",
            title: "Draft",
            icon: "square.and.pencil",
            prompt: "Draft "
        ),
        QuickWorkflow(
            id: "summarize",
            title: "Summarize",
            icon: "text.alignleft",
            prompt: "Summarize "
        ),
        QuickWorkflow(
            id: "automate",
            title: "Automate",
            icon: "sparkles",
            prompt: "Automate "
        )
    ]

    @Published public var isCommandBarPresented: Bool = false
    @Published public var isBrowserPreviewExpanded: Bool = true
    @Published public var hasUnreadCompletion: Bool = false
    @Published public var selectedWorkflowID: String?
    @Published public var autoHideOnSubmit: Bool = false {
        didSet {
            guard !isSyncingAutoHideFromDefaults,
                  let userDefaults,
                  autoHideOnSubmit != oldValue,
                  userDefaults.bool(forKey: Self.autoHideOnSubmitDefaultsKey) != autoHideOnSubmit else { return }
            userDefaults.set(autoHideOnSubmit, forKey: Self.autoHideOnSubmitDefaultsKey)
        }
    }
    @Published public var theme: MorphTheme = MorphTheme.shared
    @Published public var agentRunner: AgentRunner = AgentRunner(allowUserDesktop: false) {
        didSet {
            guard agentRunner !== oldValue else { return }
            bindActiveRunnerObjectWillChange()
        }
    }
    @Published public var conversationStore: MorphConversationStore = MorphConversationStore()
    @Published public var islandMode: MorphIslandMode = .idle
    @Published public var isBotSwitcherPresented: Bool = false
    @Published public var activeMentionQuery: String? = nil
    @Published public var isFullScreenExpanded: Bool = false
    @Published public var customExpandedSize: NSSize? = nil
    @Published public var preferredHistoryTab: String = "Chats"

    public private(set) var runnersByConversationID: [UUID: AgentRunner] = [:]
    private var cancellables = Set<AnyCancellable>()
    private var activeRunnerCancellables = Set<AnyCancellable>()
    private var runnerCompletionObservers: [UUID: AnyCancellable] = [:]

    /// User-chosen Spotlight bar position (top-left anchor). `nil` means "use the
    /// default centered-near-top position." Persisted to `UserDefaults` so the bar
    /// stays wherever the user left it across launches.
    private var spotlightAnchor: SpotlightAnchor?
    private static let spotlightAnchorDefaultsKey = "com.morph.spotlight.anchor"
    private static let autoHideOnSubmitDefaultsKey = "morph.autoHideOnSubmit"

    private let userDefaults: UserDefaults?
    private var isSyncingAutoHideFromDefaults = false

    /// The current anchor, read by the controller when positioning the panel.
    public var spotlightAnchorValue: SpotlightAnchor? { spotlightAnchor }

    public init(userDefaults: UserDefaults? = MorphEnvironment.isTestingEnvironment ? nil : .standard) {
        self.userDefaults = userDefaults
        bindActiveRunnerObjectWillChange()

        theme.objectWillChange
            .sink { [weak self] _ in
                self?.objectWillChange.send()
            }
            .store(in: &cancellables)

        conversationStore.objectWillChange
            .sink { [weak self] _ in
                self?.objectWillChange.send()
            }
            .store(in: &cancellables)

        conversationStore.$conversations
            .sink { [weak self] conversations in
                self?.pruneRunners(keeping: Set(conversations.map(\.id)))
            }
            .store(in: &cancellables)

        // Restore a previously dragged position and auto-hide preference.
        // Suppressed in the test harness by default so tests start from a clean baseline.
        if let userDefaults = self.userDefaults {
            syncAutoHideOnSubmitFromDefaults(userDefaults)
            if let data = userDefaults.data(forKey: Self.spotlightAnchorDefaultsKey),
               let anchor = try? JSONDecoder().decode(SpotlightAnchor.self, from: data),
               anchor.isFinite {
                spotlightAnchor = anchor
            }
            NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification, object: userDefaults)
                .receive(on: RunLoop.main)
                .sink { [weak self] _ in
                    self?.syncAutoHideOnSubmitFromDefaults(userDefaults)
                }
                .store(in: &cancellables)
        }
    }

    public func syncAutoHideOnSubmitFromDefaults(_ defaults: UserDefaults? = nil) {
        guard let targetDefaults = defaults ?? userDefaults else { return }
        let stored = targetDefaults.bool(forKey: Self.autoHideOnSubmitDefaultsKey)
        guard autoHideOnSubmit != stored else { return }
        isSyncingAutoHideFromDefaults = true
        defer { isSyncingAutoHideFromDefaults = false }
        autoHideOnSubmit = stored
    }

    /// Sets the bar's anchor and (when a `UserDefaults` store is configured) persists it.
    /// The in-memory value is always updated so callers in tests still observe it.
    public func setSpotlightAnchor(_ anchor: SpotlightAnchor?) {
        if let anchor, !anchor.isFinite {
            return
        }
        spotlightAnchor = anchor
        guard let userDefaults else { return }
        if let anchor = anchor,
           let data = try? JSONEncoder().encode(anchor) {
            userDefaults.set(data, forKey: Self.spotlightAnchorDefaultsKey)
        } else {
            userDefaults.removeObject(forKey: Self.spotlightAnchorDefaultsKey)
        }
    }

    /// Clears a custom position so the bar returns to the default centered layout.
    public func resetSpotlightPosition() {
        setSpotlightAnchor(nil)
    }

    public var isAgentPopupIdle: Bool {
        islandMode == .idle
            && agentRunner.steps.isEmpty
            && agentRunner.pendingApproval == nil
            && agentRunner.finalAnswer == nil
            && (agentRunner.errorMessage?.isEmpty ?? true)
            && !agentRunner.isRunning
            && !agentRunner.isAwaitingSignIn
    }

    /// True when the slim status notice strip should render under the command bar
    /// (while Morph's local engine is starting up or offline).
    public var shouldShowOfflineBanner: Bool {
        (agentRunner.backendState.isOffline || agentRunner.backendState == .starting)
            && (agentRunner.errorMessage?.isEmpty ?? true)
    }

    /// Alias for `shouldShowOfflineBanner` reflecting both starting and offline states.
    public var shouldShowStatusBanner: Bool {
        shouldShowOfflineBanner
    }

    /// Canonical predicate shared between `MorphController` and `AgentPopupView`
    /// determining whether the Virtual Computer preview card should be displayed.
    public static func hasVirtualComputerPreview(
        steps: [AgentStepReceipt],
        lastSnapshotImage: NSImage?,
        isShowingHomeScreen: Bool,
        isBusy: Bool,
        currentURL: String?,
        needsUserSignIn: Bool,
        isSignInHandoffPending: Bool,
        isInteractiveWindowPresented: Bool,
        isAwaitingSignIn: Bool = false,
        isRunning: Bool = false,
        taskExecutionMode: TaskExecutionMode = .virtualComputer
    ) -> Bool {
        if needsUserSignIn || isSignInHandoffPending || isInteractiveWindowPresented || isAwaitingSignIn {
            return true
        }
        guard taskExecutionMode == .virtualComputer else {
            return false
        }
        if isRunning || isBusy {
            return true
        }
        let hasVirtualComputerStep = steps.contains {
            AgentRunner.isVirtualComputerTool($0.toolName)
        }
        if lastSnapshotImage != nil && !isShowingHomeScreen {
            return true
        }
        if hasVirtualComputerStep,
           !isShowingHomeScreen,
           let url = currentURL,
           !url.isEmpty,
           url != "about:blank" {
            return true
        }
        return false
    }

    public var hasVirtualComputerPreview: Bool {
        let sandbox = MorphSandboxBrowser.shared
        return Self.hasVirtualComputerPreview(
            steps: agentRunner.steps,
            lastSnapshotImage: sandbox.lastSnapshotImage,
            isShowingHomeScreen: sandbox.isShowingHomeScreen,
            isBusy: sandbox.isBusy,
            currentURL: sandbox.currentURL,
            needsUserSignIn: sandbox.needsUserSignIn,
            isSignInHandoffPending: sandbox.isSignInHandoffPending,
            isInteractiveWindowPresented: sandbox.isInteractiveWindowPresented,
            isAwaitingSignIn: agentRunner.isAwaitingSignIn,
            isRunning: agentRunner.isRunning,
            taskExecutionMode: agentRunner.taskExecutionMode
        )
    }

    public var shouldShowDirectAnswerRunningRow: Bool {
        agentRunner.isRunning
            && !hasVirtualComputerPreview
            && (agentRunner.finalAnswer?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
    }

    public var agentPopupHeight: CGFloat {
        isAgentPopupIdle ? Self.compactPopupHeight : Self.expandedPopupHeight
    }

    /// Concise Dynamic Island live-activity status combining phase and elapsed time.
    public var liveActivityElapsedText: String {
        let phase = agentRunner.currentPhaseLabel.trimmingCharacters(in: .whitespacesAndNewlines)
        let elapsed = agentRunner.formattedElapsedTime.trimmingCharacters(in: .whitespacesAndNewlines)
        if !phase.isEmpty && !elapsed.isEmpty {
            return "\(phase) · \(elapsed)"
        }
        if !phase.isEmpty {
            return phase
        }
        return elapsed
    }

    /// Selects a quick workflow chip and returns its prefill prompt text.
    @discardableResult
    public func applyQuickWorkflow(_ workflow: QuickWorkflow) -> String {
        selectedWorkflowID = workflow.id
        return workflow.prompt
    }

    public func toggleTheme() {
        theme.toggleTheme()
    }

    public func openCommandBar() {
        isCommandBarPresented = true
    }

    public func closeCommandBar() {
        isCommandBarPresented = false
    }

    public func toggleCommandBar() {
        isCommandBarPresented.toggle()
    }

    public func runner(for conversationID: UUID) -> AgentRunner {
        if let existing = runnersByConversationID[conversationID] {
            return existing
        }
        let created = makeInheritedRunner()
        runnersByConversationID[conversationID] = created
        observeRunnerCompletion(created, conversationID: conversationID)
        return created
    }

    public func bindActiveRunner(to conversationID: UUID) {
        if let existing = runnersByConversationID[conversationID], existing !== agentRunner {
            if !agentRunner.isRunning && existing.isRunning {
                agentRunner = existing
                return
            }
            existing.cancel()
        }

        let priorConversationIDs = runnersByConversationID.compactMap { id, runner in
            (id != conversationID && runner === agentRunner) ? id : nil
        }
        for priorID in priorConversationIDs {
            runnersByConversationID.removeValue(forKey: priorID)
            runnerCompletionObservers.removeValue(forKey: priorID)?.cancel()
        }

        runnerCompletionObservers.removeValue(forKey: conversationID)?.cancel()
        runnersByConversationID[conversationID] = agentRunner
        observeRunnerCompletion(agentRunner, conversationID: conversationID)
    }

    public func switchToConversationRunner(for conversationID: UUID?) {
        guard let conversationID else {
            detachToIdleRunner()
            return
        }
        agentRunner = runner(for: conversationID)
    }

    public func detachToIdleRunner() {
        agentRunner = makeInheritedRunner()
    }

    internal var runnerCompletionObserverIDs: Set<UUID> {
        Set(runnerCompletionObservers.keys)
    }

    public func pruneRunners(keeping activeIDs: Set<UUID>) {
        let staleIDs = Set(runnersByConversationID.keys)
            .union(runnerCompletionObservers.keys)
            .subtracting(activeIDs)
        guard !staleIDs.isEmpty else { return }

        var detachedActiveRunner = false
        for id in staleIDs {
            if let runner = runnersByConversationID.removeValue(forKey: id) {
                runner.cancel()
                if runner === agentRunner {
                    detachedActiveRunner = true
                }
            }
            runnerCompletionObservers.removeValue(forKey: id)?.cancel()
        }

        if detachedActiveRunner {
            detachToIdleRunner()
        }
    }

    private func makeInheritedRunner() -> AgentRunner {
        let next = AgentRunner(allowUserDesktop: false)
        if !agentRunner.selectedModel.isEmpty {
            next.selectedModel = agentRunner.selectedModel
        }
        if !agentRunner.availableModels.isEmpty {
            next.availableModels = agentRunner.availableModels
        }
        if agentRunner.backendState != .unknown {
            next.backendState = agentRunner.backendState
        }
        return next
    }

    private func bindActiveRunnerObjectWillChange() {
        activeRunnerCancellables.removeAll()
        agentRunner.objectWillChange
            .sink { [weak self] _ in
                self?.objectWillChange.send()
            }
            .store(in: &activeRunnerCancellables)
    }

    private func observeRunnerCompletion(_ runner: AgentRunner, conversationID: UUID) {
        var wasRunning = runner.isRunning
        runnerCompletionObservers[conversationID] = runner.$isRunning
            .receive(on: RunLoop.main)
            .sink { [weak self, weak runner] isRunning in
                let previouslyRunning = wasRunning
                wasRunning = isRunning
                guard previouslyRunning && !isRunning, let self, let runner else { return }
                if let answer = runner.finalAnswer?.trimmingCharacters(in: .whitespacesAndNewlines),
                   !answer.isEmpty {
                    let stepCount = runner.steps.count
                    let summary: String?
                    if stepCount > 0 {
                        let durationText = runner.lastDurationSeconds.map { String(format: "%.1fs", $0) }
                        summary = durationText.map { "Completed \(stepCount) steps · \($0)" } ?? "Completed \(stepCount) steps"
                    } else {
                        summary = nil
                    }
                    self.conversationStore.appendAssistantTurn(
                        answer,
                        stepSummary: summary,
                        conversationID: conversationID
                    )
                }

                guard runner !== self.agentRunner else { return }
                let error = runner.errorMessage
                let wasCancelled = error == "Cancelled."
                guard !wasCancelled else { return }

                self.hasUnreadCompletion = true
                if let error, !error.isEmpty {
                    MorphNotificationManager.shared.notifyTaskFailed(error: error)
                } else {
                    let summary = runner.finalAnswer ?? "Your task is ready to view."
                    MorphNotificationManager.shared.notifyTaskCompleted(
                        summary: summary,
                        durationSeconds: runner.lastDurationSeconds,
                        stepCount: runner.steps.count
                    )
                }
            }
    }
}
