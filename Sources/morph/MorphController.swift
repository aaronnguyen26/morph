import Cocoa
import SwiftUI
import Combine

/// Controls Morph's Spotlight-style floating bar (`⌘J` / menu bar) for Morph's Second Brain & Agent runner.
@MainActor
public final class MorphController: NSObject, NSWindowDelegate {
    public private(set) static weak var shared: MorphController?

    public static let agentPopupWidth: CGFloat = 460
    public static let agentPopupConversationWidth: CGFloat = 680
    public static let agentPopupCompactHeight: CGFloat = 44
    public static let agentPopupCollapsedHeight: CGFloat = 44
    public static let agentPopupOfflineBannerHeight: CGFloat = 40
    public static let agentPopupErrorCompactHeight: CGFloat = 126
    public static let agentPopupMiniComputerCardHeight: CGFloat = 228
    public static let agentPopupMiniComputerCollapsedHeight: CGFloat = 46
    public static let agentPopupSignInBannerHeight: CGFloat = 44
    public static let agentPopupExpandedHeight: CGFloat = 416
    public static let agentPopupSheetHeight: CGFloat = 456
    public static let agentPopupBotSwitcherHeight: CGFloat = 368
    public static let agentPopupBrowserCollapsedHeight: CGFloat = 90
    public static let agentPopupBrowserExpandedHeight: CGFloat = 272
    public static let agentPopupDirectRunningHeight: CGFloat = 38
    public static let agentPopupMaxWithPreviewHeight: CGFloat = 622

    public let model: NotchModel
    public private(set) var panel: NotchPanel!
    public private(set) var hostingView: NSHostingView<AgentPopupView>!
    public private(set) var previousApplication: NSRunningApplication?

    private var currentTargetScreen: NSScreen?
    private var cancellables = Set<AnyCancellable>()
    private var clickOutsideMonitor: Any?
    private var wasRunning: Bool = false
    private var observedRunningRunnerID: ObjectIdentifier?
    private var wasAwaitingSignIn: Bool = false
    private var observedSignInRunnerID: ObjectIdentifier?
    private var wasInteractiveWindowPresented: Bool = false
    private var didAutoCollapsePreviewForViewer: Bool = false
    private var shouldRestoreSpotlightAfterSettings: Bool = false
    private var shouldRestoreSpotlightAfterVirtualComputer: Bool = false
    private var shouldRestoreSpotlightAfterVisualPreview: Bool = false
    private var isFinalizingLiveResize: Bool = false
    public private(set) var settingsWindow: NSWindow?
    public private(set) var settingsHostingView: NSHostingView<ConnectorsSettingsView>?

    public init(model: NotchModel? = nil) {
        self.model = model ?? NotchModel()
        super.init()
        Self.shared = self
        self.wasRunning = self.model.agentRunner.isRunning
        self.observedRunningRunnerID = ObjectIdentifier(self.model.agentRunner)
        self.wasAwaitingSignIn = self.model.agentRunner.isAwaitingSignIn
        self.observedSignInRunnerID = ObjectIdentifier(self.model.agentRunner)
        self.wasInteractiveWindowPresented = MorphSandboxBrowser.shared.isInteractiveWindowPresented
        setupPanel()
        setupObservers()
        setupClickOutsideMonitor()
        configureNotificationActivation()
        if !MorphEnvironment.isTestingEnvironment {
            configureScheduleExecutor()
        }
    }

    public var isAgentPopupOpen: Bool {
        model.isCommandBarPresented
    }

    public var isAgentPopupIdle: Bool {
        model.isAgentPopupIdle
    }

    /// Canonical Virtual Computer preview predicate shared with `AgentPopupView`.
    public var hasVirtualComputerPreview: Bool {
        model.hasVirtualComputerPreview
    }

    /// Backward-compatible alias for `hasVirtualComputerPreview`.
    public var hasLiveBrowserPreview: Bool {
        hasVirtualComputerPreview
    }

    public var currentAgentPopupWidth: CGFloat {
        if model.isFullScreenExpanded, let screen = currentTargetScreen ?? targetScreen() {
            return screen.visibleFrame.width
        }
        switch model.islandMode {
        case .conversation, .history, .createBot, .settings:
            if let custom = model.customExpandedSize {
                return max(Self.agentPopupWidth, custom.width)
            }
            return Self.agentPopupConversationWidth
        case .idle:
            return Self.agentPopupWidth
        }
    }

    public var currentAgentPopupHeight: CGFloat {
        if model.isFullScreenExpanded, let screen = currentTargetScreen ?? targetScreen() {
            return screen.visibleFrame.height
        }

        let offlineExtra: CGFloat = model.shouldShowOfflineBanner ? Self.agentPopupOfflineBannerHeight : 0

        if model.islandMode != .idle, let custom = model.customExpandedSize {
            return max(280, custom.height)
        }

        if model.islandMode == .history || model.islandMode == .createBot || model.islandMode == .settings {
            return Self.agentPopupSheetHeight + offlineExtra
        }

        if model.isBotSwitcherPresented || model.activeMentionQuery != nil {
            if model.islandMode == .idle && isAgentPopupIdle {
                return Self.agentPopupBotSwitcherHeight + offlineExtra
            }
        }

        guard !isAgentPopupIdle else {
            if model.isBotSwitcherPresented || model.activeMentionQuery != nil {
                return Self.agentPopupBotSwitcherHeight + offlineExtra
            }
            return Self.agentPopupCompactHeight + offlineExtra
        }

        let runner = model.agentRunner
        let trimmedAnswer = (runner.finalAnswer ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if model.islandMode == .idle && (model.isBotSwitcherPresented || model.activeMentionQuery != nil) {
            return Self.agentPopupBotSwitcherHeight + offlineExtra
        }

        let isErrorOnly = model.islandMode == .idle
            && !runner.isRunning
            && !runner.isAwaitingSignIn
            && trimmedAnswer.isEmpty
            && runner.pendingApproval == nil
            && runner.errorMessage != nil
            && !hasVirtualComputerPreview
        if isErrorOnly {
            return Self.agentPopupErrorCompactHeight + offlineExtra
        }

        var height = Self.agentPopupCompactHeight + offlineExtra
        if runner.pendingApproval != nil {
            height += 92
        }
        if let err = runner.errorMessage, !err.isEmpty {
            height += 82
        }

        if hasVirtualComputerPreview {
            height += model.isBrowserPreviewExpanded
                ? Self.agentPopupMiniComputerCardHeight
                : Self.agentPopupMiniComputerCollapsedHeight
            let sandbox = MorphSandboxBrowser.shared
            let isPausedForSignIn = runner.isAwaitingSignIn
                || sandbox.needsUserSignIn
                || sandbox.isSignInHandoffPending
            if isPausedForSignIn {
                height += Self.agentPopupSignInBannerHeight
            }
        } else if model.shouldShowDirectAnswerRunningRow && model.islandMode == .idle {
            height += Self.agentPopupDirectRunningHeight
        }

        if model.islandMode == .conversation {
            let turnCount = model.conversationStore.activeConversation?.turns.count ?? 0
            let baseThreadHeight: CGFloat = turnCount <= 1 ? 240 : min(340, CGFloat(turnCount) * 86 + 110)
            height += baseThreadHeight
            if model.isBotSwitcherPresented || model.activeMentionQuery != nil {
                height = max(height, Self.agentPopupBotSwitcherHeight + offlineExtra)
            }
        } else if !trimmedAnswer.isEmpty {
            let lines = trimmedAnswer.split(separator: "\n", omittingEmptySubsequences: false)
            let wrappedLines = lines.reduce(0) { partial, line in
                partial + max(1, Int(ceil(Double(line.count) / 62.0)))
            }
            let maxAnswerHeight: CGFloat = MorphSandboxBrowser.shared.isInteractiveWindowPresented
                ? 140
                : (hasVirtualComputerPreview ? 260 : 358)
            let estimatedAnswer = min(maxAnswerHeight, max(72, CGFloat(wrappedLines) * 20 + 28))
            height += estimatedAnswer
        }

        if model.islandMode == .idle && (model.isBotSwitcherPresented || model.activeMentionQuery != nil) {
            height = max(height, Self.agentPopupBotSwitcherHeight + offlineExtra)
        }

        let maxAllowed = (hasVirtualComputerPreview
            ? Self.agentPopupMaxWithPreviewHeight
            : (model.islandMode == .conversation ? Self.agentPopupSheetHeight : Self.agentPopupExpandedHeight)) + offlineExtra
        return min(maxAllowed, max(Self.agentPopupCompactHeight, height))
    }

    public static func screenIndex(forMouseLocation mouseLocation: NSPoint, in screenFrames: [NSRect]) -> Int? {
        screenFrames.firstIndex(where: { NSMouseInRect(mouseLocation, $0, false) })
    }

    public func targetScreen() -> NSScreen? {
        let screens = NSScreen.screens
        if let index = Self.screenIndex(forMouseLocation: NSEvent.mouseLocation, in: screens.map(\.frame)) {
            return screens[index]
        }
        return NSScreen.main ?? NSScreen.screens.first
    }

    private func setupPanel() {
        let screen = targetScreen()
        self.currentTargetScreen = screen

        let initialFrame = resolvedSpotlightFrame()
            ?? NSRect(x: 0, y: 0, width: Self.agentPopupWidth, height: currentAgentPopupHeight)

        let panel = NotchPanel(contentRect: initialFrame)
        // Persist the bar wherever the user drags it.
        panel.delegate = self
        panel.onDragEnded = { [weak self] in
            self?.persistSpotlightAnchorFromPanel()
        }
        panel.onKeyEquivalent = { [weak self] event in
            guard let self = self, self.isAgentPopupOpen else { return false }
            let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            // Esc
            if event.keyCode == 53 && flags.isEmpty {
                self.handleEscapeKey()
                return true
            }
            // ⌘W
            if event.keyCode == 13 && flags == .command {
                self.dismissAgentPopup()
                return true
            }
            // ⌘,
            if event.keyCode == 43 && flags == .command {
                self.presentConnectorsSettings()
                return true
            }
            // ⌘.
            if event.keyCode == 47 && flags == .command && self.model.agentRunner.isRunning {
                self.model.agentRunner.cancel()
                return true
            }
            return false
        }
        self.panel = panel

        let popupView = AgentPopupView(
            model: model,
            agentRunner: model.agentRunner,
            onClose: { [weak self] in
                self?.dismissAgentPopup()
            }
        )
        let hostingView = NSHostingView(rootView: popupView)
        hostingView.sizingOptions = []
        hostingView.frame = NSRect(origin: .zero, size: initialFrame.size)
        hostingView.autoresizingMask = [.width, .height]
        self.hostingView = hostingView

        panel.contentView = hostingView
        panel.dismissToBackground()
    }

    private func setupObservers() {
        let layoutTriggers: [AnyPublisher<Void, Never>] = [
            model.objectWillChange.eraseToAnyPublisher(),
            MorphSandboxBrowser.shared.$lastSnapshotImage.map { _ in () }.eraseToAnyPublisher(),
            MorphSandboxBrowser.shared.$isBusy.map { _ in () }.eraseToAnyPublisher(),
            MorphSandboxBrowser.shared.$currentURL.map { _ in () }.eraseToAnyPublisher(),
            MorphSandboxBrowser.shared.$needsUserSignIn.map { _ in () }.eraseToAnyPublisher(),
            MorphSandboxBrowser.shared.$isSignInHandoffPending.map { _ in () }.eraseToAnyPublisher(),
            MorphSandboxBrowser.shared.$isInteractiveWindowPresented.map { _ in () }.eraseToAnyPublisher(),
            MorphSandboxBrowser.shared.$isShowingHomeScreen.map { _ in () }.eraseToAnyPublisher()
        ]
        Publishers.MergeMany(layoutTriggers)
            .receive(on: RunLoop.main)
            .sink { [weak self] in
                self?.syncPanelLayout()
            }
            .store(in: &cancellables)

        model.$agentRunner
            .map { runner in
                let runnerID = ObjectIdentifier(runner)
                return runner.$isRunning.map { [weak runner] isRunning in
                    (runnerID, runner, isRunning)
                }
            }
            .switchToLatest()
            .receive(on: RunLoop.main)
            .sink { [weak self] runnerID, runner, isRunning in
                self?.handleRunningTransition(runnerID: runnerID, runner: runner, isRunning: isRunning)
            }
            .store(in: &cancellables)

        model.$agentRunner
            .map { runner in
                runner.$isAwaitingSignIn.map { (ObjectIdentifier(runner), $0) }
            }
            .switchToLatest()
            .receive(on: RunLoop.main)
            .sink { [weak self] runnerID, isAwaitingSignIn in
                self?.handleAwaitingSignInTransition(runnerID: runnerID, isAwaitingSignIn: isAwaitingSignIn)
            }
            .store(in: &cancellables)

        MorphSandboxBrowser.shared.$isInteractiveWindowPresented
            .receive(on: RunLoop.main)
            .sink { [weak self] isPresented in
                self?.handleInteractiveWindowTransition(isPresented: isPresented)
            }
            .store(in: &cancellables)
    }

    private func configureNotificationActivation() {
        MorphNotificationManager.shared.onNotificationActivated = { [weak self] isSignIn in
            guard let self else { return }
            self.presentAgentPopup()
            if isSignIn {
                MorphSandboxBrowser.shared.setVirtualComputerVisible(true)
            }
        }
        MorphNotificationManager.shared.onNotificationAction = { [weak self] actionIdentifier, isSignIn in
            guard let self else { return }
            switch actionIdentifier {
            case MorphNotificationManager.runAgainActionIdentifier:
                self.presentAgentPopup()
                self.model.agentRunner.retryLastGoal()
            case MorphNotificationManager.openVirtualComputerActionIdentifier:
                self.presentAgentPopup()
                MorphSandboxBrowser.shared.setVirtualComputerVisible(true)
            default:
                self.presentAgentPopup()
                if isSignIn {
                    MorphSandboxBrowser.shared.setVirtualComputerVisible(true)
                }
            }
        }
    }

    private func configureScheduleExecutor() {
        MorphScheduleStore.shared.startScheduler { [weak self] goal in
            await self?.executeScheduledTask(goal: goal) ?? "Skipped: controller unavailable."
        }
    }

    private func executeScheduledTask(goal: String) async -> String {
        let runner = AgentRunner(allowUserDesktop: false)
        if !model.agentRunner.selectedModel.isEmpty {
            runner.selectedModel = model.agentRunner.selectedModel
        }
        let effort = MorphScheduleStore.recommendedEffortLevel(for: goal)
        let task = runner.submit(goal: goal, effortLevel: effort)
        await task.value
        return runner.finalAnswer ?? runner.errorMessage ?? "Completed."
    }

    private func handleRunningTransition(runnerID: ObjectIdentifier, runner: AgentRunner?, isRunning: Bool) {
        if observedRunningRunnerID != runnerID {
            observedRunningRunnerID = runnerID
            wasRunning = isRunning
            return
        }
        let previous = wasRunning
        wasRunning = isRunning
        guard previous != isRunning else { return }

        if isRunning {
            MorphNotificationManager.shared.requestAuthorizationIfNeeded()
            model.hasUnreadCompletion = false
            if model.autoHideOnSubmit && model.isCommandBarPresented {
                dismissAgentPopup(restorePreviousApp: true)
            }
            return
        }

        guard let runner else { return }
        if runner !== model.agentRunner,
           model.runnersByConversationID.values.contains(where: { $0 === runner }) {
            return
        }

        let error = runner.errorMessage
        let wasCancelled = error == "Cancelled."
        if (!model.isCommandBarPresented || runner !== model.agentRunner) && !wasCancelled {
            model.hasUnreadCompletion = true
        }

        let shouldNotify = !model.isCommandBarPresented
            || runner !== model.agentRunner
            || (!MorphEnvironment.isTestingEnvironment && !NSApp.isActive)
        guard shouldNotify, !wasCancelled else { return }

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

    private func handleAwaitingSignInTransition(runnerID: ObjectIdentifier, isAwaitingSignIn: Bool) {
        if observedSignInRunnerID != runnerID {
            observedSignInRunnerID = runnerID
            wasAwaitingSignIn = isAwaitingSignIn
            return
        }
        let previous = wasAwaitingSignIn
        wasAwaitingSignIn = isAwaitingSignIn
        guard !previous, isAwaitingSignIn else { return }

        let shouldNotify = !model.isCommandBarPresented
            || (!MorphEnvironment.isTestingEnvironment && !NSApp.isActive)
        if shouldNotify {
            MorphNotificationManager.shared.notifySignInRequired()
        }
    }

    /// Hides the Dynamic Island and collapses its mini-preview when the larger
    /// Virtual Computer opens so only the Virtual Computer is on screen.
    @discardableResult
    public func prepareForVirtualComputerViewer() -> NSRect? {
        if isAgentPopupOpen {
            shouldRestoreSpotlightAfterVirtualComputer = true
            dismissAgentPopup(restorePreviousApp: false)
        }
        if model.isBrowserPreviewExpanded {
            model.isBrowserPreviewExpanded = false
            didAutoCollapsePreviewForViewer = true
        }
        return nil
    }

    /// Restores the Dynamic Island and its mini-preview when the larger Virtual
    /// Computer closes (only if it was open before the viewer appeared).
    public func restorePreviewAfterVirtualComputerViewer() {
        if didAutoCollapsePreviewForViewer {
            didAutoCollapsePreviewForViewer = false
            if !model.isBrowserPreviewExpanded {
                model.isBrowserPreviewExpanded = true
            }
        }
        if shouldRestoreSpotlightAfterVirtualComputer {
            shouldRestoreSpotlightAfterVirtualComputer = false
            presentAgentPopup()
            return
        }
        syncPanelLayout()
    }

    public func prepareForVisualPreview() {
        if isAgentPopupOpen {
            shouldRestoreSpotlightAfterVisualPreview = true
            dismissAgentPopup(restorePreviousApp: false)
        }
    }

    public func restoreAfterVisualPreview() {
        guard shouldRestoreSpotlightAfterVisualPreview else { return }
        shouldRestoreSpotlightAfterVisualPreview = false
        presentAgentPopup()
    }

    private func handleInteractiveWindowTransition(isPresented: Bool) {
        let previous = wasInteractiveWindowPresented
        wasInteractiveWindowPresented = isPresented
        guard previous != isPresented else { return }

        if isPresented {
            if isAgentPopupOpen {
                shouldRestoreSpotlightAfterVirtualComputer = true
                dismissAgentPopup(restorePreviousApp: false)
            }
            if model.isBrowserPreviewExpanded {
                model.isBrowserPreviewExpanded = false
                didAutoCollapsePreviewForViewer = true
            }
            return
        }
        restorePreviewAfterVirtualComputerViewer()
    }

    private func setupClickOutsideMonitor() {
        guard !MorphEnvironment.isTestingEnvironment else { return }
        clickOutsideMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self = self, self.isAgentPopupOpen else { return }
                let mouseLocation = NSEvent.mouseLocation
                if !self.panel.frame.contains(mouseLocation) {
                    self.dismissAgentPopup(restorePreviousApp: false)
                }
            }
        }
    }

    /// Resolves where the Spotlight bar should sit: the user's persisted anchor
    /// (clamped to the current screen) if one exists, otherwise the default
    /// centered-near-top position — which is then saved so a subsequent drag has a
    /// baseline to build on. Returns `nil` when no screen is available.
    public static func resolvedSpotlightFrame(
        anchor: SpotlightAnchor?,
        visible: NSRect,
        screenFrame: NSRect,
        width: CGFloat,
        height: CGFloat,
        widthDelta: CGFloat = 0
    ) -> (frame: NSRect, updatedAnchor: SpotlightAnchor?) {
        if let anchor, NotchPanel.isAnchor(anchor, onScreen: screenFrame) {
            let adjustedAnchor = SpotlightAnchor(
                x: max(screenFrame.minX, anchor.x - widthDelta / 2),
                top: anchor.top
            )
            return (
                NotchPanel.frame(forAnchor: adjustedAnchor, visible: visible, width: width, height: height),
                nil
            )
        }
        let frame = NotchPanel.defaultSpotlightFrame(
            visible: visible,
            screenFrame: screenFrame,
            width: width,
            height: height
        )
        return (frame, NotchPanel.anchor(from: frame))
    }

    /// Resolves the Spotlight bar's frame on `targetScreen()`. If the user has a
    /// persisted anchor on the active monitor, respects it; otherwise centers
    /// near the top of the active monitor and saves that anchor. Returns `nil`
    /// when no screen is available.
    private func resolvedSpotlightFrame() -> NSRect? {
        let screen = currentTargetScreen ?? targetScreen()
        guard let screen else { return nil }
        if model.isFullScreenExpanded {
            return screen.visibleFrame
        }
        let width = currentAgentPopupWidth
        let widthDelta = width - Self.agentPopupWidth
        let resolution = Self.resolvedSpotlightFrame(
            anchor: model.spotlightAnchorValue,
            visible: screen.visibleFrame,
            screenFrame: screen.frame,
            width: width,
            height: currentAgentPopupHeight,
            widthDelta: widthDelta
        )
        if model.spotlightAnchorValue == nil, let updatedAnchor = resolution.updatedAnchor {
            let baseAnchor = SpotlightAnchor(x: updatedAnchor.x + widthDelta / 2, top: updatedAnchor.top)
            model.setSpotlightAnchor(baseAnchor)
        }
        return resolution.frame
    }

    private func syncPanelLayout() {
        guard isAgentPopupOpen else { return }
        // Never snap the bar back to the persisted anchor while the user is
        // dragging or resizing it; the user gesture is the source of truth until it ends.
        guard !panel.isDraggingSpotlight, !panel.inLiveResize, !isFinalizingLiveResize else { return }
        panel.minSize = model.islandMode == .idle
            ? NSSize(width: Self.agentPopupWidth, height: Self.agentPopupCompactHeight)
            : NSSize(width: Self.agentPopupWidth, height: 280)
        guard let frame = resolvedSpotlightFrame() else { return }
        panel.setSpotlightFrame(frame, animate: true)
    }

    public static func baseSpotlightAnchor(fromPanelFrame frame: NSRect) -> SpotlightAnchor {
        let widthDelta = frame.width - Self.agentPopupWidth
        let rawAnchor = NotchPanel.anchor(from: frame)
        return SpotlightAnchor(x: rawAnchor.x + widthDelta / 2, top: rawAnchor.top)
    }

    public func toggleFullScreen() {
        model.isFullScreenExpanded.toggle()
        syncPanelLayout()
    }

    /// Persists the panel's current top-left anchor once a drag ends.
    public func persistSpotlightAnchorFromPanel() {
        guard !MorphEnvironment.isTestingEnvironment, isAgentPopupOpen, !model.isFullScreenExpanded else { return }
        let anchor = Self.baseSpotlightAnchor(fromPanelFrame: panel.frame)
        if model.spotlightAnchorValue != anchor {
            model.setSpotlightAnchor(anchor)
        }
    }

    public func presentAgentPopup() {
        shouldRestoreSpotlightAfterSettings = false
        shouldRestoreSpotlightAfterVirtualComputer = false
        shouldRestoreSpotlightAfterVisualPreview = false
        if !MorphEnvironment.isTestingEnvironment {
            if let frontmost = NSWorkspace.shared.frontmostApplication,
               frontmost.processIdentifier != ProcessInfo.processInfo.processIdentifier {
                previousApplication = frontmost
            }
        }
        currentTargetScreen = targetScreen()
        model.hasUnreadCompletion = false
        model.openCommandBar()
        if let frame = resolvedSpotlightFrame() {
            panel.setSpotlightFrame(frame, animate: false)
        }
        panel.presentForTyping()
    }

    /// Tucks the Spotlight bar away without cancelling the active task and
    /// restores focus to whichever app the user was previously using.
    public func sendToBackground() {
        dismissAgentPopup(restorePreviousApp: true)
    }

    /// Returns the bar to the default centered-near-top position and clears any
    /// persisted custom position.
    public func recenterSpotlight() {
        model.isFullScreenExpanded = false
        model.resetSpotlightPosition()
        guard let screen = currentTargetScreen ?? targetScreen() else { return }
        let frame = NotchPanel.defaultSpotlightFrame(
            visible: screen.visibleFrame,
            screenFrame: screen.frame,
            width: currentAgentPopupWidth,
            height: currentAgentPopupHeight
        )
        panel.setSpotlightFrame(frame, animate: true)
    }

    public func handleEscapeKey() {
        if model.activeMentionQuery != nil {
            model.activeMentionQuery = nil
        } else if model.isBotSwitcherPresented {
            model.isBotSwitcherPresented = false
        } else if model.isFullScreenExpanded {
            model.isFullScreenExpanded = false
        } else if model.islandMode == .history || model.islandMode == .createBot || model.islandMode == .settings {
            model.islandMode = model.conversationStore.activeConversation != nil ? .conversation : .idle
        } else if model.agentRunner.isRunning {
            model.agentRunner.cancel()
        } else if !isAgentPopupIdle || hasVirtualComputerPreview {
            resetToCompactDynamicIsland()
        } else {
            dismissAgentPopup()
        }
    }

    public func resetToCompactDynamicIsland() {
        model.detachToIdleRunner()
        MorphSandboxBrowser.shared.clearPreview()
        model.hasUnreadCompletion = false
        model.isBrowserPreviewExpanded = true
        model.isBotSwitcherPresented = false
        model.activeMentionQuery = nil
        model.isFullScreenExpanded = false
        model.conversationStore.clearActiveConversation()
        model.islandMode = .idle
        syncPanelLayout()
    }

    public func dismissAgentPopup(restorePreviousApp: Bool = true) {
        model.isFullScreenExpanded = false
        model.closeCommandBar()
        panel.dismissToBackground()

        if restorePreviousApp && !MorphEnvironment.isTestingEnvironment {
            if NSWorkspace.shared.frontmostApplication?.processIdentifier == ProcessInfo.processInfo.processIdentifier,
               let prev = previousApplication,
               !prev.isTerminated {
                prev.activate()
            }
        }
    }

    public func toggleAgentPopup() {
        if isAgentPopupOpen {
            dismissAgentPopup()
        } else {
            presentAgentPopup()
        }
    }

    public func presentConnectorsSettings() {
        let wasPopupOpen = isAgentPopupOpen
        if wasPopupOpen {
            shouldRestoreSpotlightAfterSettings = true
        }

        let window: NSWindow
        if let existing = settingsWindow {
            window = existing
            settingsHostingView?.rootView = ConnectorsSettingsView(agentRunner: model.agentRunner, model: model)
        } else {
            let rect = NSRect(x: 0, y: 0, width: 480, height: 600)
            let newWindow = NSWindow(
                contentRect: rect,
                styleMask: [.titled, .closable, .miniaturizable],
                backing: .buffered,
                defer: false
            )
            newWindow.title = "Morph Settings"
            newWindow.isReleasedWhenClosed = false
            newWindow.isOpaque = false
            newWindow.backgroundColor = NSColor.windowBackgroundColor.withAlphaComponent(0.01)
            newWindow.titlebarAppearsTransparent = true
            newWindow.level = .floating
            newWindow.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
            newWindow.appearance = NSAppearance(named: MorphTheme.shared.isDark ? .darkAqua : .aqua)
            newWindow.delegate = self

            let glassRoot = NSVisualEffectView(frame: NSRect(origin: .zero, size: rect.size))
            glassRoot.material = .hudWindow
            glassRoot.blendingMode = .behindWindow
            glassRoot.state = .active
            glassRoot.autoresizingMask = [.width, .height]

            let contentView = ConnectorsSettingsView(agentRunner: model.agentRunner, model: model)
            let hosting = NSHostingView(rootView: contentView)
            hosting.translatesAutoresizingMaskIntoConstraints = false
            glassRoot.addSubview(hosting)
            NSLayoutConstraint.activate([
                hosting.topAnchor.constraint(equalTo: glassRoot.topAnchor),
                hosting.leadingAnchor.constraint(equalTo: glassRoot.leadingAnchor),
                hosting.trailingAnchor.constraint(equalTo: glassRoot.trailingAnchor),
                hosting.bottomAnchor.constraint(equalTo: glassRoot.bottomAnchor)
            ])

            newWindow.contentView = glassRoot
            newWindow.center()
            self.settingsHostingView = hosting
            self.settingsWindow = newWindow
            window = newWindow
        }

        window.level = .floating
        window.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        window.appearance = NSAppearance(named: MorphTheme.shared.isDark ? .darkAqua : .aqua)

        if let screen = targetScreen() {
            let visible = screen.visibleFrame
            let size = window.frame.size
            let x = floor(visible.midX - (size.width / 2))
            let y = floor(visible.midY - (size.height / 2))
            window.setFrameOrigin(NSPoint(x: x, y: y))
        } else {
            window.center()
        }

        if !MorphEnvironment.isTestingEnvironment {
            NSRunningApplication.current.activate(options: [.activateAllWindows])
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
            window.orderFrontRegardless()
        }

        if wasPopupOpen {
            dismissAgentPopup(restorePreviousApp: false)
        }
    }

    // MARK: - NSWindowDelegate

    /// Fires when the user drags the bar to a new spot (AppKit background-drag).
    /// We persist the new top-left anchor so the position survives across launches.
    /// Only the anchor (left + top edge) is stored, so the bar's top stays put when
    /// the height changes for content — the write is skipped unless it actually moved.
    @objc public func windowDidMove(_ notification: Notification) {
        guard (notification.object as? NSWindow) === panel else { return }
        // Mid-drag persistence is handled once by persistSpotlightAnchorFromPanel
        // on drag end; programmatic frame updates (such as smooth height animations)
        // must never overwrite or drift the persisted anchor.
        guard !MorphEnvironment.isTestingEnvironment,
              isAgentPopupOpen,
              !panel.isDraggingSpotlight,
              !panel.inLiveResize,
              !panel.isProgrammaticallyUpdatingFrame,
              !model.isFullScreenExpanded else { return }
        let anchor = Self.baseSpotlightAnchor(fromPanelFrame: panel.frame)
        if model.spotlightAnchorValue != anchor {
            model.setSpotlightAnchor(anchor)
        }
    }

    @objc public func windowDidEndLiveResize(_ notification: Notification) {
        guard (notification.object as? NSWindow) === panel else { return }
        guard isAgentPopupOpen,
              !panel.isProgrammaticallyUpdatingFrame,
              !model.isFullScreenExpanded,
              model.islandMode != .idle else { return }
        isFinalizingLiveResize = true
        defer { isFinalizingLiveResize = false }
        model.customExpandedSize = panel.frame.size
        if !MorphEnvironment.isTestingEnvironment {
            let anchor = Self.baseSpotlightAnchor(fromPanelFrame: panel.frame)
            if model.spotlightAnchorValue != anchor {
                model.setSpotlightAnchor(anchor)
            }
        }
    }

    @objc public func windowWillClose(_ notification: Notification) {
        guard (notification.object as? NSWindow) === settingsWindow else { return }
        guard shouldRestoreSpotlightAfterSettings else { return }
        shouldRestoreSpotlightAfterSettings = false
        if MorphEnvironment.isTestingEnvironment {
            presentAgentPopup()
        } else {
            DispatchQueue.main.async { [weak self] in
                self?.presentAgentPopup()
            }
        }
    }

    public func teardown() {
        shouldRestoreSpotlightAfterSettings = false
        shouldRestoreSpotlightAfterVirtualComputer = false
        shouldRestoreSpotlightAfterVisualPreview = false
        if let monitor = clickOutsideMonitor {
            NSEvent.removeMonitor(monitor)
            clickOutsideMonitor = nil
        }
        cancellables.removeAll()
        settingsWindow?.close()
        settingsWindow = nil
        panel?.dismissToBackground()
    }
}
