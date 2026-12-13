import Cocoa
import SwiftUI
import Combine

@MainActor
public final class MorphController: NSObject {
    public private(set) static weak var shared: MorphController?
    
    public let model: NotchModel
    public private(set) var panel: NotchPanel!
    public private(set) var hostingView: PassthroughHostingView<MorphIslandView>!
    public private(set) var collapseWorkItem: DispatchWorkItem?
    public private(set) var hoverIntentWorkItem: DispatchWorkItem?
    public var hoverDwellDelay: TimeInterval = MorphEnvironment.isTestingEnvironment ? 0.0 : 0.06
    public private(set) var dwellEntryLocation: NSPoint?
    public private(set) var dwellStartTime: TimeInterval = 0
    private var shrinkWorkItem: DispatchWorkItem?
    private var pendingShrinkTargetWidth: CGFloat?
    private var pendingShrinkTargetHeight: CGFloat?
    private var lastAppliedPanelWidth: CGFloat = -1
    private var lastAppliedPanelHeight: CGFloat = -1
    private var lastAppliedPanelScreenID: CGDirectDisplayID?
    private var lastMousePoint: NSPoint?
    private var lastMouseTimestamp: TimeInterval = 0
    private var lastClickTimestamp: TimeInterval = 0
    private var lastUnderlyingKeyTimestamp: TimeInterval = 0
    private var lastUnderlyingScrollTimestamp: TimeInterval = 0
    private var lastGlobalMouseCheckTimestamp: TimeInterval = 0
    private var lastDragMonitorTimestamp: TimeInterval = 0
    private var lastActiveSyncTimestamp: TimeInterval = 0
    public private(set) var lastUnderlyingInteractionTimestamp: TimeInterval = 0
    public private(set) var isExplicitlyDismissed: Bool = false
    public private(set) var lastDismissalTimestamp: TimeInterval = 0
    private var cancellables = Set<AnyCancellable>()
    private var globalMonitor: Any?
    private var localMonitor: Any?
    private var clickMonitor: Any?
    private var keyMonitor: Any?
    private var scrollMonitor: Any?
    private var appSwitchObserver: NSObjectProtocol?
    private var mousePollTimer: Timer?
    internal var isMousePollTimerActiveForTesting: Bool { mousePollTimer != nil }
    
    public init(model: NotchModel? = nil) {
        if let model = model {
            self.model = model
        } else {
            let m = NotchModel()
            m.interactionMode = .glassIsland
            self.model = m
        }
        super.init()
        Self.shared = self
        setupPanel()
        setupObservers()
        setupMouseMonitors()
    }
    
    private var currentTargetScreen: NSScreen?
    
    public func targetScreen() -> NSScreen {
        // Morph UI is strictly kept anchored under the physical notch of the user's primary/laptop screen.
        // It never renders or jumps to external/bigger displays.
        if let screen = NSScreen.screens.first(where: { $0.auxiliaryTopLeftArea != nil }) ?? NSScreen.main ?? NSScreen.screens.first ?? currentTargetScreen {
            return screen
        }
        return NSScreen.screens[0]
    }
    
    private func setupPanel() {
        let screen = targetScreen()
        self.currentTargetScreen = screen
        model.detectScreenNotch(for: screen)
        
        let width = model.currentWidth
        let height = model.currentHeight
        let x = floor(screen.frame.midX - (width / 2))
        let y = floor(screen.frame.maxY - height)
        let initialFrame = NSRect(x: x, y: y, width: width, height: height)
        
        self.panel = NotchPanel(contentRect: initialFrame)
        if !MorphEnvironment.isTestingEnvironment {
            // Click-through by default while collapsed so background browser tabs are 100% clickable
            self.panel.ignoresMouseEvents = true
        }
        
        let islandView = MorphIslandView(
            model: model,
            onMouseEnter: { [weak self] in
                self?.checkMousePosition(NSEvent.mouseLocation)
            },
            onMouseExit: { [weak self] in
                self?.handleMouseExit()
            }
        )
        
        self.hostingView = PassthroughHostingView(rootView: islandView)
        self.hostingView.onMouseEnter = { [weak self] in
            self?.checkMousePosition(NSEvent.mouseLocation)
        }
        self.hostingView.onMouseMove = { [weak self] point in
            self?.checkMousePosition(point)
        }
        self.hostingView.onMouseExit = { [weak self] in
            self?.handleMouseExit()
        }
        self.hostingView.isExpanded = { [weak self] in
            guard let self = self else { return false }
            return self.model.isExpanded || self.model.isHovered || self.model.isSpotlightBarActive || self.model.isCompactActive || self.hasActiveGlassIdlePill || self.model.isEditingTimerInPill || self.model.isTimerPopupActive || self.model.islandState != .resting || (self.model.isGlassIslandEnabled && self.model.glassIslandState != .idle)
        }
        
        self.hostingView.isDraggingActive = { [weak self] in
            guard let self = self else { return false }
            return self.model.dropShelf.isDraggingOverNotch || self.isFileDragActive()
        }
        
        self.hostingView.getActiveBounds = { [weak self] in
            guard let self = self else { return .zero }
            let w = self.model.currentWidth
            let h = self.model.currentHeight
            let bounds = self.hostingView.bounds
            let width = min(bounds.width, w)
            let height = min(bounds.height, h)
            let originX = max(0, (bounds.width - width) / 2)
            let originY = max(0, bounds.height - height)
            return NSRect(
                x: originX,
                y: originY,
                width: width,
                height: height
            )
        }
        
        self.hostingView.onDraggingEntered = { [weak self] sender in
            guard let self = self else { return [] }
            Task { @MainActor [weak self] in
                guard let self = self else { return }
                withAnimation(.spring(response: 0.32, dampingFraction: 0.78)) {
                    self.model.dropShelf.isDraggingOverNotch = true
                }
            }
            return .copy
        }
        
        self.hostingView.onDraggingUpdated = { _ in
            return .copy
        }
        
        self.hostingView.onDraggingExited = { [weak self] _ in
            guard let self = self else { return }
            Task { @MainActor [weak self] in
                guard let self = self else { return }
                withAnimation(.spring(response: 0.32, dampingFraction: 0.78)) {
                    self.model.dropShelf.isDraggingOverNotch = false
                }
            }
        }
        
        self.hostingView.onPerformDragOperation = { [weak self] sender in
            guard let self = self else { return false }
            let pasteboard = sender.draggingPasteboard
            guard let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: nil) as? [URL], !urls.isEmpty else {
                Task { @MainActor [weak self] in
                    self?.model.dropShelf.isDraggingOverNotch = false
                }
                return false
            }
            
            Task { @MainActor [weak self] in
                guard let self = self else { return }
                withAnimation(.spring(response: 0.32, dampingFraction: 0.78)) {
                    self.model.dropShelf.isDraggingOverNotch = false
                    self.model.dropShelf.stageFiles(urls: urls)
                    if self.model.isGlassIslandEnabled {
                        MorphHaptics.levelChange()
                        self.model.setGlassIslandState(.drops)
                    } else {
                        self.model.openContextualFeature(.dropShelf)
                    }
                }
            }
            return true
        }
        
        self.panel.contentView = hostingView
        self.panel.onDraggingEntered = { [weak self] sender in
            return self?.hostingView.draggingEntered(sender) ?? .copy
        }
        self.panel.onDraggingUpdated = { [weak self] sender in
            return self?.hostingView.draggingUpdated(sender) ?? .copy
        }
        self.panel.onDraggingExited = { [weak self] sender in
            self?.hostingView.draggingExited(sender)
        }
        self.panel.onPerformDragOperation = { [weak self] sender in
            return self?.hostingView.performDragOperation(sender) ?? false
        }
        self.panel.onKeyEquivalent = { event in
            ShortcutManager.shared.handleKeyEvent(event)
        }
        if !MorphEnvironment.isTestingEnvironment {
            self.panel.orderFrontRegardless()
        }
    }
    
    private func setupObservers() {
        NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)
            .sink { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.handleScreenChange()
                }
            }
            .store(in: &cancellables)
        
        // Auto-sync calendar (Google) and YouTube Music when returning from an external app,
        // rate-limited so hovering/activating Morph does not trigger redundant syncs.
        NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)
            .sink { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self = self else { return }
                    let now = ProcessInfo.processInfo.systemUptime
                    let ytm = YouTubeMusicEngine.shared
                    if ytm.didOpenBrowserForSignIn && !self.model.media.isSignedIn {
                        ytm.syncSessionFromBrowser()
                    }
                    if self.model.calendar.isAddingAccountOAuth {
                        await self.model.calendar.syncGoogleCalendarAndApiAsync(fromExplicitSignIn: true)
                        if self.model.calendar.isSignedIn && !self.model.calendar.accounts.isEmpty {
                            self.model.calendar.isAddingAccountOAuth = false
                        }
                        if !self.model.media.isSignedIn {
                            ytm.syncSessionFromBrowser()
                        }
                        self.lastActiveSyncTimestamp = now
                        return
                    }
                    guard now - self.lastActiveSyncTimestamp >= 30.0 else { return }
                    self.lastActiveSyncTimestamp = now
                    if self.model.calendar.isSignedIn || self.model.calendar.engine.isSignedIn || GoogleCalendarAPIBridge.shared.isAuthenticated || self.model.calendar.icsEngine.feedURL != nil {
                        await self.model.calendar.syncGoogleCalendarAndApiAsync()
                    }
                    if !self.model.media.isSignedIn && ytm.hasActiveWebView {
                        ytm.syncSessionFromBrowser()
                    }
                }
            }
            .store(in: &cancellables)
        
        // Listen to programmatic expand/collapse changes from model
        model.$isExpanded
            .dropFirst()
            .sink { [weak self] expanded in
                guard let self = self else { return }
                if expanded {
                    self.expandPanel()
                } else if !self.model.isPinned {
                    self.scheduleWindowShrink()
                }
            }
            .store(in: &cancellables)
            
        // Observe spotlight typing bar and timer popup state changes to dynamically resize the panel
        Publishers.Merge(
            model.$isTimerPopupActive.map { _ in () },
            model.$isSpotlightBarActive.map { _ in () }
        )
        .receive(on: DispatchQueue.main)
        .sink { [weak self] _ in
            guard let self = self else { return }
            if self.model.currentWidth >= self.panel.frame.width {
                self.updatePanelGeometry(animate: false)
            } else {
                self.scheduleWindowShrink()
            }
        }
        .store(in: &cancellables)
            
        // Explicitly observe formTracker detection state to guarantee immediate panel resizing
        model.formTracker.$isFormDetected
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                guard let self = self else { return }
                guard !self.model.isExpanded else { return }
                self.resizePanelToRestingState()
            }
            .store(in: &cancellables)
            
        // Observe Smart Finder result/loading/prompt changes to dynamically resize the prompt panel height
        Publishers.Merge4(
            model.$finderResults.map { _ in () },
            model.$isFinderSearching.map { _ in () },
            model.$finderHasCompletedSearch.map { _ in () },
            model.$glassPromptText.map { _ in () }
        )
        .receive(on: DispatchQueue.main)
        .sink { [weak self] _ in
            guard let self = self,
                  self.model.isGlassIslandEnabled,
                  self.model.glassIslandState == .prompt else { return }
            self.updatePanelGeometry(animate: false)
        }
        .store(in: &cancellables)

        // Observe any submodel state changes to dynamically resize the compact notch window
        model.objectWillChange
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                guard let self = self,
                      !self.model.isExpanded,
                      (!self.model.isGlassIslandEnabled || self.model.glassIslandState == .idle) else { return }
                self.resizePanelToRestingState()
            }
            .store(in: &cancellables)
        
        // Listen to external/scriptable distributed notifications
        DistributedNotificationCenter.default().addObserver(
            self,
            selector: #selector(handleToggleExpandNotification(_:)),
            name: NSNotification.Name("com.morph.toggleExpand"),
            object: nil
        )
        
        DistributedNotificationCenter.default().addObserver(
            self,
            selector: #selector(handleTogglePinNotification(_:)),
            name: NSNotification.Name("com.morph.togglePin"),
            object: nil
        )
        
        DistributedNotificationCenter.default().addObserver(
            self,
            selector: #selector(handleSelectTabNotification(_:)),
            name: NSNotification.Name("com.morph.selectTab"),
            object: nil
        )
        
        DistributedNotificationCenter.default().addObserver(
            self,
            selector: #selector(handleToggleTimerNotification(_:)),
            name: NSNotification.Name("com.morph.toggleTimer"),
            object: nil
        )
        
        DistributedNotificationCenter.default().addObserver(
            self,
            selector: #selector(handleToggleMediaNotification(_:)),
            name: NSNotification.Name("com.morph.toggleMedia"),
            object: nil
        )
        
        DistributedNotificationCenter.default().addObserver(
            self,
            selector: #selector(handleTogglePinNoteNotification(_:)),
            name: NSNotification.Name("com.morph.togglePinNote"),
            object: nil
        )
        
        // Contextual IPC Observers (Listen on both Distributed and Default for testability)
        let ipcNames = [
            "com.morph.dropShelf.stage": #selector(handleStageFileNotification(_:))
        ]
        
        for (name, selector) in ipcNames {
            DistributedNotificationCenter.default().addObserver(
                self,
                selector: selector,
                name: NSNotification.Name(name),
                object: nil
            )
            NotificationCenter.default.addObserver(
                self,
                selector: selector,
                name: NSNotification.Name(name),
                object: nil
            )
        }
    }
    
    @objc private func handleSelectTabNotification(_ notification: Notification) {
        DispatchQueue.main.async { [weak self] in
            guard let self = self, let tabRaw = notification.userInfo?["tab"] as? String else { return }
            switch tabRaw.lowercased() {
            case "profile": self.model.openFeature(.profile)
            case "home": self.model.returnToHome()
            case "timer", "focus": self.model.openFeature(.timer)
            case "music": self.model.openFeature(.music)
            case "notes": self.model.openFeature(.notes)
            case "calendar": self.model.openFeature(.calendar)
            default: break
            }
        }
    }
    
    @objc private func handleToggleExpandNotification(_ notification: Notification) {
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            if self.model.isExpanded {
                self.model.isPinned = false
                withAnimation(.spring(response: 0.30, dampingFraction: 0.86)) {
                    self.model.isExpanded = false
                }
                self.scheduleWindowShrink()
            } else {
                self.handleMouseEnter()
            }
        }
    }
    
    @objc private func handleTogglePinNotification(_ notification: Notification) {
        DispatchQueue.main.async { [weak self] in
            self?.model.togglePin()
        }
    }
    
    @objc private func handleToggleTimerNotification(_ notification: Notification) {
        DispatchQueue.main.async { [weak self] in
            self?.model.pomodoro.toggle()
        }
    }
    
    @objc private func handleToggleMediaNotification(_ notification: Notification) {
        DispatchQueue.main.async { [weak self] in
            self?.model.media.togglePlay()
        }
    }
    
    @objc private func handleTogglePinNoteNotification(_ notification: Notification) {
        DispatchQueue.main.async { [weak self] in
            self?.model.isNotePinnedToNotch.toggle()
        }
    }
    
    @objc private func handleStageFileNotification(_ notification: Notification) {
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            if let path = notification.userInfo?["path"] as? String {
                let url = URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
                self.model.dropShelf.stageFile(url: url)
            }
        }
    }
    
    private func startMousePollTimerIfNeeded() {
        guard !MorphEnvironment.isTestingEnvironment, mousePollTimer == nil else { return }
        let timer = Timer(timeInterval: 0.1, repeats: true) { [weak self] _ in
            guard let self = self else { return }
            MainActor.assumeIsolated {
                let mouseLoc = NSEvent.mouseLocation
                let isIdleCollapsed = !self.model.isExpanded && !self.model.isHovered &&
                    !self.model.isSpotlightBarActive && !self.model.isTimerPopupActive &&
                    (self.model.glassIslandState == .idle || !self.model.isGlassIslandEnabled) &&
                    !self.model.dropShelf.isDraggingOverNotch
                if isIdleCollapsed && !self.isFileDragActive() {
                    let screen = self.targetScreen()
                    if mouseLoc.y < (screen.frame.maxY - 120) {
                        self.stopMousePollTimer()
                        return
                    }
                }
                self.checkMousePosition(mouseLoc)
            }
        }
        timer.tolerance = 0.025
        RunLoop.main.add(timer, forMode: .common)
        self.mousePollTimer = timer
    }

    private func stopMousePollTimer() {
        mousePollTimer?.invalidate()
        mousePollTimer = nil
    }

    private func setupMouseMonitors() {
        guard !MorphEnvironment.isTestingEnvironment else { return }
        
        // 1. Global event monitor for mouse moves and drags (throttled to ~28Hz to avoid 120Hz trackpad dispatch storms).
        // When the cursor enters the notch zone or Morph becomes active, an on-demand 10Hz poll timer handles exit/drag edge cases
        // and automatically shuts off when Morph returns to resting state.
        globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.mouseMoved, .leftMouseDragged, .rightMouseDragged]) { [weak self] _ in
            guard let self = self else { return }
            let now = ProcessInfo.processInfo.systemUptime
            guard now - self.lastGlobalMouseCheckTimestamp >= 0.035 else { return }
            self.lastGlobalMouseCheckTimestamp = now
            DispatchQueue.main.async { [weak self] in
                guard let self = self else { return }
                let mouseLoc = NSEvent.mouseLocation
                if !self.model.isExpanded && !self.model.isHovered && !self.model.isSpotlightBarActive && !self.model.isTimerPopupActive &&
                   (self.model.glassIslandState == .idle || !self.model.isGlassIslandEnabled) &&
                   !self.model.dropShelf.isDraggingOverNotch && !self.isFileDragActive() {
                    let screen = self.targetScreen()
                    if mouseLoc.y < (screen.frame.maxY - 120) {
                        self.stopMousePollTimer()
                        return
                    }
                }
                self.startMousePollTimerIfNeeded()
                self.checkMousePosition(mouseLoc)
            }
        }
        
        // 3. Local event monitor for inside-window movements
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: [.mouseMoved, .leftMouseDragged, .rightMouseDragged]) { [weak self] event in
            guard let self = self else { return event }
            self.checkMousePosition(NSEvent.mouseLocation)
            return event
        }
        
        // 4. Universal platform click & drag monitor: detects mouse down & drag events in ANY underlying application
        // (code editors, terminal windows, web browsers, design tools, document suites, Finder, etc.)
        clickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [
            .leftMouseDown, .rightMouseDown, .otherMouseDown,
            .leftMouseDragged, .rightMouseDragged, .otherMouseDragged
        ]) { [weak self] event in
            guard let self = self else { return }
            let isDrag = (event.type == .leftMouseDragged || event.type == .rightMouseDragged || event.type == .otherMouseDragged)
            if isDrag {
                let now = ProcessInfo.processInfo.systemUptime
                guard now - self.lastDragMonitorTimestamp >= 0.05 else { return }
                self.lastDragMonitorTimestamp = now
            }
            let mouseLoc = NSEvent.mouseLocation
            let screen = self.targetScreen()
            let nearTopZone = mouseLoc.y >= (screen.frame.maxY - 140)
            
            if event.type == .leftMouseDragged && nearTopZone && self.isFileDragActive() {
                DispatchQueue.main.async { [weak self] in
                    guard let self = self else { return }
                    self.startMousePollTimerIfNeeded()
                    self.panel?.ignoresMouseEvents = false
                    if self.isMouseInsideMorphUI(mouseLoc) {
                        if !self.model.dropShelf.isDraggingOverNotch {
                            withAnimation(.spring(response: 0.32, dampingFraction: 0.78)) {
                                self.model.dropShelf.isDraggingOverNotch = true
                            }
                        }
                    }
                }
            } else if nearTopZone && self.isMouseInsideMorphUI(mouseLoc) {
                DispatchQueue.main.async { [weak self] in
                    guard let self = self else { return }
                    if self.isExplicitlyDismissed { return }
                    self.startMousePollTimerIfNeeded()
                    self.panel?.ignoresMouseEvents = false
                    if self.model.islandState == .resting {
                        self.handleMouseEnter()
                    }
                }
            } else if !isDrag {
                self.registerUnderlyingAppInteraction()
            } else {
                let now = ProcessInfo.processInfo.systemUptime
                if now - self.lastUnderlyingInteractionTimestamp >= 0.15 {
                    self.registerUnderlyingAppInteraction()
                }
            }
        }
        
        // 5. Universal platform keystroke monitor: detects active typing in ANY underlying application
        // Coalesces keystrokes to max 6Hz main queue dispatches
        keyMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.keyDown]) { [weak self] _ in
            guard let self = self else { return }
            let now = ProcessInfo.processInfo.systemUptime
            if now - self.lastUnderlyingKeyTimestamp >= 0.15 {
                self.lastUnderlyingKeyTimestamp = now
                DispatchQueue.main.async { [weak self] in
                    self?.registerUnderlyingAppInteraction()
                }
            }
        }
        
        // 6. Universal platform scroll monitor: detects trackpad/mousewheel scrolling in ANY underlying application
        // Coalesces high-frequency scrolling (up to 120Hz) to max 6Hz main queue dispatches
        scrollMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.scrollWheel]) { [weak self] _ in
            guard let self = self else { return }
            let now = ProcessInfo.processInfo.systemUptime
            if now - self.lastUnderlyingScrollTimestamp >= 0.15 {
                self.lastUnderlyingScrollTimestamp = now
                DispatchQueue.main.async { [weak self] in
                    self?.registerUnderlyingAppInteraction()
                }
            }
        }
        
        // 7. Universal workspace application activation observer: detects Cmd+Tab or clicking windows
        appSwitchObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            DispatchQueue.main.async { [weak self] in
                self?.registerUnderlyingAppInteraction()
            }
        }
    }
    
    /// Records user interaction with ANY underlying application on macOS, immediately cancelling
    /// any pending hover dwell expansion and enforcing a cooldown buffer.
    public func registerUnderlyingAppInteraction() {
        let now = ProcessInfo.processInfo.systemUptime
        lastUnderlyingInteractionTimestamp = now
        lastClickTimestamp = now
        if !model.isExpanded && hoverIntentWorkItem != nil {
            if Thread.isMainThread {
                hoverIntentWorkItem?.cancel()
                hoverIntentWorkItem = nil
            } else {
                DispatchQueue.main.async { [weak self] in
                    self?.hoverIntentWorkItem?.cancel()
                    self?.hoverIntentWorkItem = nil
                }
            }
        }
    }
    
    public func dismissToStealth() {
        isExplicitlyDismissed = true
        lastDismissalTimestamp = ProcessInfo.processInfo.systemUptime
        hoverIntentWorkItem?.cancel()
        hoverIntentWorkItem = nil
        collapseWorkItem?.cancel()
        collapseWorkItem = nil
        shrinkWorkItem?.cancel()
        shrinkWorkItem = nil
        
        // Immediately ignore mouse events so no stray events at the old 'X' coordinate are captured
        panel?.ignoresMouseEvents = true
        
        withAnimation(MorphUniversalAnimation.stealthRetraction) {
            model.resetTransientStateOnCollapse()
        }
        scheduleWindowShrink()
    }
    
    public func activeUIRect() -> NSRect {
        let screen = targetScreen()
        let w = model.currentWidth
        let h = model.currentHeight
        let x = floor(screen.frame.midX - (w / 2))
        let y = floor(screen.frame.maxY - h)
        return NSRect(x: x, y: y, width: w, height: h)
    }
    
    public func isMouseInsideMorphUI(_ mouseLoc: NSPoint) -> Bool {
        let baseRect = activeUIRect()
        let isExtended = (model.isGlassIslandEnabled && model.glassIslandState != .idle) ||
            ((model.interactionMode == .spotlightBar)
            ? (model.isSpotlightBarActive || model.isTimerPopupActive || model.isExpanded)
            : model.isExpanded)
        let hPadding: CGFloat = isExtended ? 16 : (model.isCompactActive ? 14 : 0)
        let bottomPadding: CGFloat = isExtended ? 16 : (model.isCompactActive ? 12 : 0)
        let topPadding: CGFloat = isExtended ? 10 : 4
        let effectiveWidth = max(baseRect.width, model.hasPhysicalNotch ? model.idleWidth : 0)
        let effectiveX = floor(baseRect.midX - (effectiveWidth / 2))
        
        let sensitiveRect = NSRect(
            x: effectiveX - hPadding,
            y: baseRect.origin.y - bottomPadding,
            width: effectiveWidth + (hPadding * 2),
            height: baseRect.height + bottomPadding + topPadding
        )
        return sensitiveRect.contains(mouseLoc)
    }
    
    public func checkMousePosition(_ mouseLoc: NSPoint) {
        let isDraggingFiles = isFileDragActive()
        let isMorphOpen = (model.isGlassIslandEnabled && model.glassIslandState != .idle) ||
            ((model.interactionMode == .spotlightBar)
            ? (model.isSpotlightBarActive || model.isTimerPopupActive || model.isExpanded)
            : model.isExpanded)
        
        // Fast-path early exit: if Morph is collapsed/resting and no file drag is active,
        // and cursor is far below the notch (> 120pt from top edge of screen),
        // skip all detailed geometry, velocity calculations, and sensitive rect checks.
        if !isMorphOpen && !isDraggingFiles {
            let screen = targetScreen()
            if mouseLoc.y < (screen.frame.maxY - 120) {
                if model.dropShelf.isDraggingOverNotch {
                    withAnimation(.spring(response: 0.32, dampingFraction: 0.78)) {
                        model.dropShelf.isDraggingOverNotch = false
                    }
                    panel?.ignoresMouseEvents = shouldIgnoreMouseEvents
                }
                if hoverIntentWorkItem != nil {
                    hoverIntentWorkItem?.cancel()
                    hoverIntentWorkItem = nil
                }
                dwellEntryLocation = nil
                dwellStartTime = 0
                if model.isHovered {
                    model.isHovered = false
                    panel?.ignoresMouseEvents = shouldIgnoreMouseEvents
                }
                return
            }
        }
        
        let isInside = isMouseInsideMorphUI(mouseLoc)
        let now = ProcessInfo.processInfo.systemUptime
        
        if isDraggingFiles {
            panel?.ignoresMouseEvents = false
            if isInside {
                collapseWorkItem?.cancel()
                collapseWorkItem = nil
                if !model.dropShelf.isDraggingOverNotch {
                    withAnimation(.spring(response: 0.32, dampingFraction: 0.78)) {
                        model.dropShelf.isDraggingOverNotch = true
                    }
                }
                return
            }
        }
        if !isDraggingFiles && model.dropShelf.isDraggingOverNotch {
            withAnimation(.spring(response: 0.32, dampingFraction: 0.78)) {
                model.dropShelf.isDraggingOverNotch = false
            }
            panel?.ignoresMouseEvents = shouldIgnoreMouseEvents
        }
        
        // Calculate cursor velocity to distinguish fast sweeps to browser tabs from intentional hovering
        var velocity: CGFloat = 0
        if let lastPt = lastMousePoint, lastMouseTimestamp > 0 {
            let dt = now - lastMouseTimestamp
            if dt > 0.001 {
                let dist = hypot(mouseLoc.x - lastPt.x, mouseLoc.y - lastPt.y)
                velocity = dist / CGFloat(dt)
            }
        }
        lastMousePoint = mouseLoc
        lastMouseTimestamp = now
        
        if isInside {
            collapseWorkItem?.cancel()
            collapseWorkItem = nil
            panel?.ignoresMouseEvents = shouldIgnoreMouseEvents
            
            if isExplicitlyDismissed {
                if now - lastDismissalTimestamp > 1.2 {
                    isExplicitlyDismissed = false
                } else {
                    hoverIntentWorkItem?.cancel()
                    hoverIntentWorkItem = nil
                    return
                }
            }
            
            if !isMorphOpen {
                // If user interacted recently (< 450ms ago) in ANY background application
                // (clicks, drags, typing, scrolling, app switches), they are actively working
                // in their underlying workspace — suppress hover expansion, but keep compact
                // active pills (such as Form Autofill) immediately clickable!
                let timeSinceInteraction = max(now - lastUnderlyingInteractionTimestamp, now - lastClickTimestamp)
                if timeSinceInteraction < 0.15 {
                    hoverIntentWorkItem?.cancel()
                    hoverIntentWorkItem = nil
                    dwellEntryLocation = mouseLoc
                    dwellStartTime = now
                    if !MorphEnvironment.isTestingEnvironment {
                        panel?.ignoresMouseEvents = shouldIgnoreMouseEvents
                    } else if model.isCompactActive {
                        panel?.ignoresMouseEvents = false
                    }
                    return
                }
                
                // Point 2: Differentiate Pass-By Motion from Intentional Opening:
                // If velocity > 180 pt/s, cursor is sweeping rapidly across the screen (pass-by)
                if velocity > 180 {
                    hoverIntentWorkItem?.cancel()
                    hoverIntentWorkItem = nil
                    dwellEntryLocation = mouseLoc
                    dwellStartTime = now
                    if !MorphEnvironment.isTestingEnvironment {
                        panel?.ignoresMouseEvents = shouldIgnoreMouseEvents
                    } else if model.isCompactActive {
                        panel?.ignoresMouseEvents = false
                    }
                    return
                }
                
                // Check displacement from entry point
                if let entry = dwellEntryLocation {
                    let displacement = hypot(mouseLoc.x - entry.x, mouseLoc.y - entry.y)
                    if displacement > 24 {
                        // Cursor moved across the notch area (pass-by sweep/scroll)
                        hoverIntentWorkItem?.cancel()
                        hoverIntentWorkItem = nil
                        dwellEntryLocation = mouseLoc
                        dwellStartTime = now
                        if !MorphEnvironment.isTestingEnvironment {
                            panel?.ignoresMouseEvents = shouldIgnoreMouseEvents
                        } else if model.isCompactActive {
                            panel?.ignoresMouseEvents = false
                        }
                        return
                    }
                } else {
                    dwellEntryLocation = mouseLoc
                    dwellStartTime = now
                }
                
                if hoverDwellDelay <= 0 {
                    handleMouseEnter()
                    return
                }
                
                // Intentional Hover Dwell: require hoverDwellDelay stationary pause over the island before expanding
                if hoverIntentWorkItem == nil {
                    let entry = mouseLoc
                    let workItem = DispatchWorkItem { [weak self] in
                        guard let self = self else { return }
                        let currentLoc = MorphEnvironment.isTestingEnvironment ? (self.lastMousePoint ?? entry) : NSEvent.mouseLocation
                        let finalDisplacement = hypot(currentLoc.x - entry.x, currentLoc.y - entry.y)
                        if self.isMouseInsideMorphUI(currentLoc) && finalDisplacement <= 16 {
                            self.handleMouseEnter()
                        }
                        self.hoverIntentWorkItem = nil
                    }
                    self.hoverIntentWorkItem = workItem
                    DispatchQueue.main.asyncAfter(deadline: .now() + hoverDwellDelay, execute: workItem)
                }
            } else {
                model.isHovered = true
            }
        } else {
            hoverIntentWorkItem?.cancel()
            hoverIntentWorkItem = nil
            dwellEntryLocation = nil
            dwellStartTime = 0
            
            if now - lastDismissalTimestamp > 0.8 {
                isExplicitlyDismissed = false
            }
            
            if isMorphOpen && !model.isPinned && !model.isCommandBarPresented && !model.calendar.isAddingEvent && !model.calendar.isInlineSignInActive && !model.calendar.isAccountSwitcherOpen && !model.media.isInlineSignInActive && !model.media.isProfileSwitcherOpen && !model.dropShelf.isDraggingOut && !model.dropShelf.isHeldOpen {
                if collapseWorkItem == nil {
                    handleMouseExit()
                }
            } else if !isMorphOpen {
                model.isHovered = false
                panel?.ignoresMouseEvents = shouldIgnoreMouseEvents
            }
        }
    }
    
    public func handleMouseEnter() {
        if isExplicitlyDismissed {
            let now = ProcessInfo.processInfo.systemUptime
            if now - lastDismissalTimestamp < 0.8 {
                return
            }
            isExplicitlyDismissed = false
        }
        
        hoverIntentWorkItem?.cancel()
        hoverIntentWorkItem = nil
        collapseWorkItem?.cancel()
        collapseWorkItem = nil
        shrinkWorkItem?.cancel()
        shrinkWorkItem = nil
        
        model.isHovered = true
        panel?.ignoresMouseEvents = false
        
        if model.isGlassIslandEnabled {
            if model.glassIslandState == .idle {
                let targetState = model.targetedHoverGlassState ?? model.contextualOpenState
                model.targetedHoverGlassState = nil
                model.glassPromptText = ""
                withAnimation(MorphUniversalAnimation.stateExpansion) {
                    model.setGlassIslandState(targetState)
                }
                expandPanel()
                panel?.ignoresMouseEvents = false
                if !MorphEnvironment.isTestingEnvironment {
                    NSApp.activate(ignoringOtherApps: true)
                    panel.makeKeyAndOrderFront(nil)
                }
            }
            return
        }
        
        if model.interactionMode == .spotlightBar && !model.isCompactActive {
            // Fresh spotlight query on intentional open (Point 3)
            model.spotlightQuery = ""
            withAnimation(MorphUniversalAnimation.stateElongation) {
                model.isSpotlightBarActive = true
            }
            expandPanel()
            panel?.ignoresMouseEvents = false
            if !MorphEnvironment.isTestingEnvironment {
                NSApp.activate(ignoringOtherApps: true)
                panel.makeKeyAndOrderFront(nil)
            }
        } else {
            guard !model.isExpanded else {
                model.isHovered = true
                return
            }
            if !model.isCompactActive {
                model.syncExpandedFeatureWithActiveContext()
                withAnimation(MorphUniversalAnimation.stateExpansion) {
                    self.model.isExpanded = true
                }
                expandPanel()
                panel?.ignoresMouseEvents = false
                if !MorphEnvironment.isTestingEnvironment {
                    panel.makeKey()
                }
            }
        }
    }
    
    public func handleMouseExit() {
        if model.isGlassIslandEnabled && (model.isGlassIslandPinned || !model.glassPromptText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || (model.glassIslandState == .music && model.isGlassMusicLoading)) {
            return
        }
        guard !model.isPinned && !model.isCommandBarPresented && !model.calendar.isAddingEvent && !model.calendar.isInlineSignInActive && !model.calendar.isAccountSwitcherOpen && !model.media.isInlineSignInActive && !model.media.isProfileSwitcherOpen && !model.dropShelf.isDraggingOut && !model.dropShelf.isHeldOpen else { return }
        if model.isTimerPopupActive || model.isEditingTimerInPill { return }
        if !MorphEnvironment.isTestingEnvironment && isMouseInsideMorphUI(NSEvent.mouseLocation) {
            model.isHovered = true
            return
        }
        
        collapseWorkItem?.cancel()
        let workItem = DispatchWorkItem { [weak self] in
            guard let self = self else { return }
            if self.model.isGlassIslandEnabled && (self.model.isGlassIslandPinned || !self.model.glassPromptText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || (self.model.glassIslandState == .music && self.model.isGlassMusicLoading)) {
                self.collapseWorkItem = nil
                return
            }
            guard !self.model.isPinned && !self.model.isCommandBarPresented && !self.model.calendar.isAddingEvent && !self.model.calendar.isInlineSignInActive && !self.model.calendar.isAccountSwitcherOpen && !self.model.media.isInlineSignInActive && !self.model.media.isProfileSwitcherOpen && !self.model.dropShelf.isDraggingOut && !self.model.dropShelf.isHeldOpen else { return }
            if self.model.isTimerPopupActive || self.model.isEditingTimerInPill { return }
            
            // Sensitive verification: Is cursor still outside Morph's UI space?
            let currentMouse = NSEvent.mouseLocation
            if self.isMouseInsideMorphUI(currentMouse) {
                self.model.isHovered = true
                self.collapseWorkItem = nil
                return
            }
            
            self.model.isHovered = false
            withAnimation(MorphUniversalAnimation.stealthRetraction) {
                self.model.resetTransientStateOnCollapse()
            }
            self.scheduleWindowShrink()
            self.collapseWorkItem = nil
        }
        self.collapseWorkItem = workItem
        let delay: Double = model.isGlassIslandEnabled ? 0.52 : 0.25
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: workItem)
    }
    
    public func isFileDragActive() -> Bool {
        guard NSEvent.pressedMouseButtons & 1 != 0 else { return false }
        let dragPb = NSPasteboard(name: .drag)
        guard let types = dragPb.types else { return false }
        return types.contains(.fileURL) || types.contains(NSPasteboard.PasteboardType("NSFilenamesPboardType")) || types.contains(.URL)
    }
    
    private var hasActiveGlassIdlePill: Bool {
        model.isGlassIslandEnabled && (
            model.isBackgroundDropActive ||
            model.isBackgroundFormActive ||
            (model.isGlassTimerActive && model.isFeatureEnabled(.timer)) ||
            (model.isMusicSessionActive && model.isFeatureEnabled(.music))
        )
    }
    
    public var shouldIgnoreMouseEvents: Bool {
        if model.dropShelf.isDraggingOverNotch || isFileDragActive() {
            return false
        }
        if model.media.isInlineSignInActive || model.calendar.isInlineSignInActive {
            return false
        }
        if model.isGlassIslandEnabled && model.glassIslandState != .idle {
            return false
        }
        let isResting = (model.islandState == .resting && model.compactHUDMode == .none && !hasActiveGlassIdlePill && !model.isHovered && !model.isSpotlightBarActive)
        return isResting
    }
    
    private func screenDisplayID(_ screen: NSScreen) -> CGDirectDisplayID? {
        screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID
    }
    
    public func updatePanelGeometry(animate: Bool = true) {
        let screen = targetScreen()
        let sid = screenDisplayID(screen)
        let w = model.currentWidth.rounded()
        let h = model.currentHeight.rounded()
        let ignore = shouldIgnoreMouseEvents
        if !animate,
           abs(w - lastAppliedPanelWidth) < 0.5,
           abs(h - lastAppliedPanelHeight) < 0.5,
           abs(panel.frame.width - w) < 0.5,
           abs(panel.frame.height - h) < 0.5,
           sid == lastAppliedPanelScreenID {
            if panel.ignoresMouseEvents != ignore {
                panel.ignoresMouseEvents = ignore
            }
            return
        }
        pendingShrinkTargetWidth = nil
        pendingShrinkTargetHeight = nil
        lastAppliedPanelWidth = w
        lastAppliedPanelHeight = h
        lastAppliedPanelScreenID = sid
        panel.updatePosition(screen: screen, width: w, height: h, animate: animate)
        if panel.ignoresMouseEvents != ignore {
            panel.ignoresMouseEvents = ignore
        }
    }
    
    public func expandPanel() {
        shrinkWorkItem?.cancel()
        shrinkWorkItem = nil
        pendingShrinkTargetWidth = nil
        pendingShrinkTargetHeight = nil
        updatePanelGeometry(animate: false)
    }
    
    public func scheduleWindowShrink() {
        let targetW = model.currentWidth.rounded()
        let targetH = model.currentHeight.rounded()
        if shrinkWorkItem != nil,
           let pw = pendingShrinkTargetWidth,
           let ph = pendingShrinkTargetHeight,
           abs(pw - targetW) < 0.5,
           abs(ph - targetH) < 0.5 {
            let ignore = shouldIgnoreMouseEvents
            if panel.ignoresMouseEvents != ignore {
                panel.ignoresMouseEvents = ignore
            }
            return
        }
        shrinkWorkItem?.cancel()
        pendingShrinkTargetWidth = targetW
        pendingShrinkTargetHeight = targetH
        let workItem = DispatchWorkItem { [weak self] in
            guard let self = self else { return }
            self.pendingShrinkTargetWidth = nil
            self.pendingShrinkTargetHeight = nil
            guard !self.model.isExpanded && !self.model.isSpotlightBarActive && !self.model.isTimerPopupActive && (!self.model.isGlassIslandEnabled || self.model.glassIslandState == .idle) else {
                self.shrinkWorkItem = nil
                return
            }
            self.applyRestingPanelGeometry()
            self.shrinkWorkItem = nil
        }
        self.shrinkWorkItem = workItem
        // Exactly synchronized with the 260ms retraction curve + 20ms buffer
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.28, execute: workItem)
    }
    
    private func resizePanelToRestingState() {
        guard !model.isExpanded && !model.isSpotlightBarActive && !model.isTimerPopupActive && (!model.isGlassIslandEnabled || model.glassIslandState == .idle) else {
            updatePanelGeometry(animate: false)
            return
        }
        let screen = targetScreen()
        let sid = screenDisplayID(screen)
        let w = model.currentWidth.rounded()
        let h = model.currentHeight.rounded()
        let ignore = shouldIgnoreMouseEvents
        if w < panel.frame.width && !model.isExpanded {
            if panel.ignoresMouseEvents != ignore {
                panel.ignoresMouseEvents = ignore
            }
            // Shrinking: give retraction spring buffer so shrinking wings don't get clipped
            scheduleWindowShrink()
        } else {
            guard abs(w - lastAppliedPanelWidth) >= 0.5 ||
                  abs(h - lastAppliedPanelHeight) >= 0.5 ||
                  abs(panel.frame.width - w) >= 0.5 ||
                  abs(panel.frame.height - h) >= 0.5 ||
                  sid != lastAppliedPanelScreenID else {
                if panel.ignoresMouseEvents != ignore {
                    panel.ignoresMouseEvents = ignore
                }
                return
            }
            shrinkWorkItem?.cancel()
            shrinkWorkItem = nil
            pendingShrinkTargetWidth = nil
            pendingShrinkTargetHeight = nil
            applyRestingPanelGeometry()
        }
    }
    
    public func applyRestingPanelGeometry() {
        let screen = targetScreen()
        let sid = screenDisplayID(screen)
        let w = model.currentWidth.rounded()
        let h = model.currentHeight.rounded()
        let ignore = shouldIgnoreMouseEvents
        if abs(w - lastAppliedPanelWidth) < 0.5,
           abs(h - lastAppliedPanelHeight) < 0.5,
           abs(panel.frame.width - w) < 0.5,
           abs(panel.frame.height - h) < 0.5,
           sid == lastAppliedPanelScreenID {
            if panel.ignoresMouseEvents != ignore {
                panel.ignoresMouseEvents = ignore
            }
            return
        }
        pendingShrinkTargetWidth = nil
        pendingShrinkTargetHeight = nil
        lastAppliedPanelWidth = w
        lastAppliedPanelHeight = h
        lastAppliedPanelScreenID = sid
        panel.updatePosition(screen: screen, width: w, height: h, animate: false)
        panel.ignoresMouseEvents = ignore
    }
    
    private func handleScreenChange() {
        let screen = targetScreen()
        currentTargetScreen = screen
        model.detectScreenNotch(for: screen)
        let w = model.currentWidth.rounded()
        let h = model.currentHeight.rounded()
        lastAppliedPanelWidth = w
        lastAppliedPanelHeight = h
        lastAppliedPanelScreenID = screenDisplayID(screen)
        panel.updatePosition(screen: screen, width: w, height: h, animate: false)
    }
    
    /// Tears down observers, monitors, and explicitly orders out the panel
    public func teardown() {
        hoverIntentWorkItem?.cancel()
        hoverIntentWorkItem = nil
        collapseWorkItem?.cancel()
        collapseWorkItem = nil
        shrinkWorkItem?.cancel()
        shrinkWorkItem = nil
        cancellables.removeAll()
        if let gm = globalMonitor {
            NSEvent.removeMonitor(gm)
            globalMonitor = nil
        }
        if let lm = localMonitor {
            NSEvent.removeMonitor(lm)
            localMonitor = nil
        }
        if let cm = clickMonitor {
            NSEvent.removeMonitor(cm)
            clickMonitor = nil
        }
        if let km = keyMonitor {
            NSEvent.removeMonitor(km)
            keyMonitor = nil
        }
        if let sm = scrollMonitor {
            NSEvent.removeMonitor(sm)
            scrollMonitor = nil
        }
        if let aso = appSwitchObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(aso)
            appSwitchObserver = nil
        }
        mousePollTimer?.invalidate()
        mousePollTimer = nil
        DistributedNotificationCenter.default().removeObserver(self)
        NotificationCenter.default.removeObserver(self)
        panel?.orderOut(nil)
    }
}
