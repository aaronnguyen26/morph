import Cocoa
import SwiftUI
import Combine

/// Controls Morph's Spotlight-style floating bar (`⌘⇧M` / menu bar) for Morph's Second Brain & Agent runner.
@MainActor
public final class MorphController: NSObject, NSWindowDelegate {
    public private(set) static weak var shared: MorphController?

    public static let agentPopupWidth: CGFloat = 560
    public static let agentPopupCompactHeight: CGFloat = 58
    public static let agentPopupOfflineBannerHeight: CGFloat = 40
    public static let agentPopupErrorCompactHeight: CGFloat = 140
    public static let agentPopupExpandedHeight: CGFloat = 416
    public static let agentPopupBrowserCollapsedHeight: CGFloat = 458
    public static let agentPopupBrowserExpandedHeight: CGFloat = 636

    public let model: NotchModel
    public private(set) var panel: NotchPanel!
    public private(set) var hostingView: NSHostingView<AgentPopupView>!
    public private(set) var previousApplication: NSRunningApplication?

    private var currentTargetScreen: NSScreen?
    private var cancellables = Set<AnyCancellable>()
    private var clickOutsideMonitor: Any?
    public private(set) var settingsWindow: NSWindow?

    public init(model: NotchModel? = nil) {
        self.model = model ?? NotchModel()
        super.init()
        Self.shared = self
        setupPanel()
        setupObservers()
        setupClickOutsideMonitor()
        syncExtensionBridgeState()
    }

    private func syncExtensionBridgeState() {
        guard !MorphEnvironment.isTestingEnvironment else { return }
        if ConnectorsStore.shared.isEnabled(.browserExtension) {
            MorphExtensionBridge.shared.start()
        } else {
            MorphExtensionBridge.shared.stop()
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

    public var currentAgentPopupHeight: CGFloat {
        let offlineExtra: CGFloat = model.shouldShowOfflineBanner ? Self.agentPopupOfflineBannerHeight : 0
        guard !isAgentPopupIdle else {
            return Self.agentPopupCompactHeight + offlineExtra
        }
        let runner = model.agentRunner
        let isErrorOnly = !runner.isRunning
            && runner.steps.isEmpty
            && (runner.finalAnswer ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && runner.pendingApproval == nil
            && runner.errorMessage != nil
            && !hasVirtualComputerPreview
        if isErrorOnly {
            return Self.agentPopupErrorCompactHeight + offlineExtra
        }
        let baseHeight: CGFloat
        if hasVirtualComputerPreview {
            baseHeight = model.isBrowserPreviewExpanded
                ? Self.agentPopupBrowserExpandedHeight
                : Self.agentPopupBrowserCollapsedHeight
        } else {
            baseHeight = max(Self.agentPopupCompactHeight, model.agentPopupHeight)
        }
        let maxAllowed = Self.agentPopupBrowserExpandedHeight + Self.agentPopupOfflineBannerHeight
        return min(maxAllowed, max(Self.agentPopupCompactHeight, baseHeight + offlineExtra))
    }

    public func targetScreen() -> NSScreen? {
        NSScreen.main ?? NSScreen.screens.first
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
                self.dismissAgentPopup()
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
        hostingView.frame = NSRect(origin: .zero, size: initialFrame.size)
        hostingView.autoresizingMask = [.width, .height]
        self.hostingView = hostingView

        panel.contentView = hostingView
        panel.dismissToBackground()
    }

    private func setupObservers() {
        Publishers.MergeMany([
            model.$isCommandBarPresented.map { _ in () }.eraseToAnyPublisher(),
            model.$isBrowserPreviewExpanded.map { _ in () }.eraseToAnyPublisher(),
            model.agentRunner.$steps.map { _ in () }.eraseToAnyPublisher(),
            model.agentRunner.$pendingApproval.map { _ in () }.eraseToAnyPublisher(),
            model.agentRunner.$finalAnswer.map { _ in () }.eraseToAnyPublisher(),
            model.agentRunner.$errorMessage.map { _ in () }.eraseToAnyPublisher(),
            model.agentRunner.$isRunning.map { _ in () }.eraseToAnyPublisher(),
            model.agentRunner.$backendState.map { _ in () }.eraseToAnyPublisher(),
            MorphSandboxBrowser.shared.$lastSnapshotImage.map { _ in () }.eraseToAnyPublisher(),
            MorphSandboxBrowser.shared.$isBusy.map { _ in () }.eraseToAnyPublisher(),
            MorphSandboxBrowser.shared.$currentURL.map { _ in () }.eraseToAnyPublisher(),
            MorphSandboxBrowser.shared.$needsUserSignIn.map { _ in () }.eraseToAnyPublisher(),
            MorphSandboxBrowser.shared.$isSignInHandoffPending.map { _ in () }.eraseToAnyPublisher(),
            MorphSandboxBrowser.shared.$isInteractiveWindowPresented.map { _ in () }.eraseToAnyPublisher(),
            MorphSandboxBrowser.shared.$isShowingHomeScreen.map { _ in () }.eraseToAnyPublisher()
        ])
        .receive(on: RunLoop.main)
        .sink { [weak self] in
            self?.syncPanelLayout()
        }
        .store(in: &cancellables)

        if !MorphEnvironment.isTestingEnvironment {
            ConnectorsStore.shared.$enabledStates
                .receive(on: RunLoop.main)
                .sink { [weak self] _ in
                    self?.syncExtensionBridgeState()
                }
                .store(in: &cancellables)
        }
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
    private func resolvedSpotlightFrame() -> NSRect? {
        let screen = currentTargetScreen ?? targetScreen()
        guard let screen else { return nil }
        let visible = screen.visibleFrame
        let width = Self.agentPopupWidth
        let height = currentAgentPopupHeight
        if let anchor = model.spotlightAnchorValue {
            return NotchPanel.frame(forAnchor: anchor, visible: visible, width: width, height: height)
        }
        let frame = NotchPanel.defaultSpotlightFrame(visible: visible, width: width, height: height)
        model.setSpotlightAnchor(NotchPanel.anchor(from: frame))
        return frame
    }

    private func syncPanelLayout() {
        guard isAgentPopupOpen else { return }
        // Never snap the bar back to the persisted anchor while the user is
        // dragging it; the drag is the source of truth until it ends.
        guard !panel.isDraggingSpotlight else { return }
        guard let frame = resolvedSpotlightFrame() else { return }
        panel.setSpotlightFrame(frame, animate: true)
    }

    /// Persists the panel's current top-left anchor once a drag ends.
    public func persistSpotlightAnchorFromPanel() {
        guard !MorphEnvironment.isTestingEnvironment, isAgentPopupOpen else { return }
        let anchor = NotchPanel.anchor(from: panel.frame)
        if model.spotlightAnchorValue != anchor {
            model.setSpotlightAnchor(anchor)
        }
    }

    public func presentAgentPopup() {
        if !MorphEnvironment.isTestingEnvironment {
            if let frontmost = NSWorkspace.shared.frontmostApplication,
               frontmost.processIdentifier != ProcessInfo.processInfo.processIdentifier {
                previousApplication = frontmost
            }
        }
        currentTargetScreen = targetScreen()
        model.openCommandBar()
        if let frame = resolvedSpotlightFrame() {
            panel.setSpotlightFrame(frame, animate: false)
        }
        panel.presentForTyping()
    }

    /// Returns the bar to the default centered-near-top position and clears any
    /// persisted custom position.
    public func recenterSpotlight() {
        model.resetSpotlightPosition()
        guard let screen = currentTargetScreen ?? targetScreen() else { return }
        let frame = NotchPanel.defaultSpotlightFrame(
            visible: screen.visibleFrame,
            width: Self.agentPopupWidth,
            height: currentAgentPopupHeight
        )
        panel.setSpotlightFrame(frame, animate: true)
    }

    public func dismissAgentPopup(restorePreviousApp: Bool = true) {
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
        if isAgentPopupOpen {
            dismissAgentPopup(restorePreviousApp: false)
        }

        let window: NSWindow
        if let existing = settingsWindow {
            window = existing
        } else {
            let contentView = ConnectorsSettingsView(agentRunner: model.agentRunner)
            let hosting = NSHostingView(rootView: contentView)
            let rect = NSRect(x: 0, y: 0, width: 540, height: 600)
            let newWindow = NSWindow(
                contentRect: rect,
                styleMask: [.titled, .closable, .miniaturizable],
                backing: .buffered,
                defer: false
            )
            newWindow.title = "Morph — Settings"
            newWindow.isReleasedWhenClosed = false
            newWindow.contentView = hosting
            newWindow.center()
            self.settingsWindow = newWindow
            window = newWindow
        }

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
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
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
              !panel.isProgrammaticallyUpdatingFrame else { return }
        let anchor = NotchPanel.anchor(from: panel.frame)
        if model.spotlightAnchorValue != anchor {
            model.setSpotlightAnchor(anchor)
        }
    }

    public func teardown() {
        if let monitor = clickOutsideMonitor {
            NSEvent.removeMonitor(monitor)
            clickOutsideMonitor = nil
        }
        cancellables.removeAll()
        MorphExtensionBridge.shared.stop()
        settingsWindow?.close()
        settingsWindow = nil
        panel?.dismissToBackground()
    }
}
