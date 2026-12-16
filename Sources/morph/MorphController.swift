import Cocoa
import SwiftUI
import Combine

/// Controls Morph's Spotlight-style floating bar (`⌘⇧M` / menu bar) for Morph's Second Brain & Agent runner.
@MainActor
public final class MorphController: NSObject {
    public private(set) static weak var shared: MorphController?

    public static let agentPopupWidth: CGFloat = 640
    public static let agentPopupCompactHeight: CGFloat = 58
    public static let agentPopupExpandedHeight: CGFloat = 416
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
        if !MorphEnvironment.isTestingEnvironment {
            MorphExtensionBridge.shared.start()
        }
    }

    public var isAgentPopupOpen: Bool {
        model.isCommandBarPresented
    }

    public var isAgentPopupIdle: Bool {
        model.isAgentPopupIdle
    }

    public var hasLiveBrowserPreview: Bool {
        let sandbox = MorphSandboxBrowser.shared
        if sandbox.lastSnapshotImage != nil || sandbox.isBusy {
            return true
        }
        let usedSandboxBrowser = model.agentRunner.steps.contains { $0.toolName.hasPrefix("browser_") }
        if usedSandboxBrowser, let url = sandbox.currentURL, !url.isEmpty, url != "about:blank" {
            return true
        }
        return false
    }

    public var currentAgentPopupHeight: CGFloat {
        guard !isAgentPopupIdle else {
            return Self.agentPopupCompactHeight
        }
        let targetHeight = hasLiveBrowserPreview
            ? Self.agentPopupBrowserExpandedHeight
            : max(Self.agentPopupCompactHeight, model.agentPopupHeight)
        return min(Self.agentPopupBrowserExpandedHeight, max(Self.agentPopupCompactHeight, targetHeight))
    }

    public func targetScreen() -> NSScreen? {
        NSScreen.main ?? NSScreen.screens.first
    }

    private func setupPanel() {
        let screen = targetScreen()
        self.currentTargetScreen = screen

        let width = Self.agentPopupWidth
        let height = currentAgentPopupHeight
        let initialFrame: NSRect
        if let screen = screen {
            let visible = screen.visibleFrame
            let x = floor(visible.midX - (width / 2))
            let topOffset = min(140, max(48, floor(visible.height * 0.14)))
            let y = max(visible.minY + 16, floor(visible.maxY - topOffset - height))
            initialFrame = NSRect(x: x, y: y, width: width, height: height)
        } else {
            initialFrame = NSRect(x: 0, y: 0, width: width, height: height)
        }

        let panel = NotchPanel(contentRect: initialFrame)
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
            model.agentRunner.$steps.map { _ in () }.eraseToAnyPublisher(),
            model.agentRunner.$pendingApproval.map { _ in () }.eraseToAnyPublisher(),
            model.agentRunner.$finalAnswer.map { _ in () }.eraseToAnyPublisher(),
            model.agentRunner.$errorMessage.map { _ in () }.eraseToAnyPublisher(),
            model.agentRunner.$isRunning.map { _ in () }.eraseToAnyPublisher(),
            MorphSandboxBrowser.shared.$lastSnapshotImage.map { _ in () }.eraseToAnyPublisher(),
            MorphSandboxBrowser.shared.$isBusy.map { _ in () }.eraseToAnyPublisher(),
            MorphSandboxBrowser.shared.$currentURL.map { _ in () }.eraseToAnyPublisher()
        ])
        .receive(on: RunLoop.main)
        .sink { [weak self] in
            self?.syncPanelLayout()
        }
        .store(in: &cancellables)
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

    private func syncPanelLayout() {
        guard isAgentPopupOpen else { return }
        let screen = currentTargetScreen ?? targetScreen()
        guard let screen = screen else { return }
        panel.updateSpotlightPosition(
            screen: screen,
            width: Self.agentPopupWidth,
            height: currentAgentPopupHeight,
            animate: true
        )
    }

    public func presentAgentPopup() {
        if !MorphEnvironment.isTestingEnvironment {
            if let frontmost = NSWorkspace.shared.frontmostApplication,
               frontmost.processIdentifier != ProcessInfo.processInfo.processIdentifier {
                previousApplication = frontmost
            }
        }
        let screen = targetScreen()
        currentTargetScreen = screen
        model.openCommandBar()
        if let screen = screen {
            panel.updateSpotlightPosition(
                screen: screen,
                width: Self.agentPopupWidth,
                height: currentAgentPopupHeight,
                animate: false
            )
        }
        panel.presentForTyping()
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
            let contentView = ConnectorsSettingsView()
            let hosting = NSHostingView(rootView: contentView)
            let rect = NSRect(x: 0, y: 0, width: 540, height: 560)
            let newWindow = NSWindow(
                contentRect: rect,
                styleMask: [.titled, .closable, .miniaturizable],
                backing: .buffered,
                defer: false
            )
            newWindow.title = "Morph — Connectors & Settings"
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
