import XCTest
import AppKit
import SwiftUI
import Carbon.HIToolbox
@testable import morph

@MainActor
final class SpotlightBarTests: XCTestCase {
    func testNotchModelInitialSpotlightState() {
        let model = NotchModel()
        XCTAssertFalse(model.isCommandBarPresented)
        XCTAssertTrue(model.isAgentPopupIdle)
        XCTAssertTrue(model.isBrowserPreviewExpanded)
        XCTAssertEqual(model.agentPopupHeight, 44)
        XCTAssertEqual(NotchModel.compactPopupHeight, 44)
        XCTAssertEqual(NotchModel.agentPopupIdleHeight, 44)
        XCTAssertEqual(MorphController.agentPopupCompactHeight, 44)
        XCTAssertEqual(MorphController.agentPopupCollapsedHeight, 44)
        XCTAssertEqual(NotchPanel.commandBarMaxHeight, 44)
    }

    func testMorphControllerTogglePresentAndDismiss() {
        let model = NotchModel()
        let controller = MorphController(model: model)
        defer { controller.teardown() }

        XCTAssertFalse(controller.isAgentPopupOpen)
        XCTAssertTrue(controller.panel.ignoresMouseEvents)
        XCTAssertTrue(controller.panel.becomesKeyOnlyIfNeeded)

        controller.presentAgentPopup()
        XCTAssertTrue(controller.isAgentPopupOpen)
        XCTAssertTrue(model.isCommandBarPresented)
        XCTAssertFalse(controller.panel.ignoresMouseEvents)
        XCTAssertFalse(controller.panel.becomesKeyOnlyIfNeeded)
        XCTAssertEqual(controller.panel.frame.width, MorphController.agentPopupWidth)
        XCTAssertEqual(controller.panel.frame.height, MorphController.agentPopupCompactHeight)

        controller.dismissAgentPopup()
        XCTAssertFalse(controller.isAgentPopupOpen)
        XCTAssertFalse(model.isCommandBarPresented)
        XCTAssertTrue(controller.panel.ignoresMouseEvents)
        XCTAssertTrue(controller.panel.becomesKeyOnlyIfNeeded)

        controller.toggleAgentPopup()
        XCTAssertTrue(controller.isAgentPopupOpen)
        controller.toggleAgentPopup()
        XCTAssertFalse(controller.isAgentPopupOpen)
    }

    func testMenuBarManagerBuildsSpotlightMenuWithMorphStatusAndVirtualComputerToggle() {
        let model = NotchModel()
        let controller = MorphController(model: model)
        let menuBar = MenuBarManager(model: model, controller: controller)
        defer {
            menuBar.teardown()
            controller.teardown()
        }

        let menu = menuBar.currentMenu
        XCTAssertNotNil(menu)
        let titles = menu?.items.map(\.title) ?? []
        XCTAssertTrue(titles.contains("Open Morph (⌘J)"))
        XCTAssertTrue(titles.contains("Show Virtual Computer"))
        XCTAssertTrue(titles.contains("Quit Morph"))
        XCTAssertFalse(titles.contains { $0.contains("Ollama Offline") })
        XCTAssertFalse(titles.contains { $0.contains("Muse") })
        XCTAssertTrue(titles.contains("Morph • Offline"))

        // Virtual Computer toggle sits directly below Open Morph
        if let openIndex = titles.firstIndex(of: "Open Morph (⌘J)"),
           let vcIndex = titles.firstIndex(of: "Show Virtual Computer") {
            XCTAssertEqual(vcIndex, openIndex + 1)
        } else {
            XCTFail("Expected Show Virtual Computer right below Open Morph (⌘J)")
        }

        // Starting state displays Morph • Starting...
        model.agentRunner.backendState = .starting
        menuBar.rebuildMenu()
        let startingTitles = menuBar.currentMenu?.items.map(\.title) ?? []
        XCTAssertTrue(startingTitles.contains("Morph • Starting..."))

        // Ready state displays Morph • Ready with zero backend/model jargon
        model.agentRunner.selectedModel = "anthropic-local/hf:meta-models/Muse-Glimmer-1.5-30B-GGUF/Muse-Glimmer-1.5-30B-INT4-Q4_K.gguf"
        model.agentRunner.backendState = .ready(
            backendName: "Muse",
            modelDisplayName: "Muse Glimmer 1.5 30B",
            baseURL: MuseBackend.defaultBaseURL.absoluteString
        )
        menuBar.rebuildMenu()
        let readyTitles = menuBar.currentMenu?.items.map(\.title) ?? []
        XCTAssertTrue(readyTitles.contains("Morph • Ready"))
        XCTAssertFalse(readyTitles.contains { $0.contains("Muse") || $0.contains("Glimmer") })

        // Running state displays Morph • Working
        model.agentRunner.isRunning = true
        menuBar.rebuildMenu()
        let workingTitles = menuBar.currentMenu?.items.map(\.title) ?? []
        XCTAssertTrue(workingTitles.contains("Morph • Working"))
        model.agentRunner.isRunning = false

        controller.presentAgentPopup()
        menuBar.rebuildMenu()
        let openTitles = menuBar.currentMenu?.items.map(\.title) ?? []
        XCTAssertTrue(openTitles.contains("Hide Morph (⌘J)"))
    }

    func testShortcutManagerConfigureMainMenuAndRemove() {
        let model = NotchModel()
        let controller = MorphController(model: model)
        defer { controller.teardown() }

        ShortcutManager.shared.configure(model: model, controller: controller)
        XCTAssertTrue(ShortcutManager.shared.model === model)
        XCTAssertTrue(ShortcutManager.shared.controller === controller)

        let mainMenu = ShortcutManager.shared.mainMenu
        XCTAssertNotNil(mainMenu)
        let allSubmenuItems = mainMenu?.items.compactMap(\.submenu).flatMap(\.items) ?? []
        XCTAssertTrue(allSubmenuItems.contains { $0.title == "Settings..." && $0.keyEquivalent == "," })
        XCTAssertTrue(allSubmenuItems.contains { $0.title == "Close Window" && $0.keyEquivalent == "w" })

        ShortcutManager.shared.removeMonitors()
    }

    // MARK: - Keyboard Shortcut Routing (⌘, / ⌘W / ⌘. / Esc)

    private func makeKeyEvent(keyCode: UInt16, modifiers: NSEvent.ModifierFlags, characters: String = "") -> NSEvent {
        NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: modifiers,
            timestamp: 0,
            windowNumber: 0,
            context: nil,
            characters: characters,
            charactersIgnoringModifiers: characters,
            isARepeat: false,
            keyCode: keyCode
        )!
    }

    private final class MockCloseTrackingWindow: NSWindow {
        var didPerformClose = false

        override func performClose(_ sender: Any?) {
            didPerformClose = true
        }
    }

    func testHandleLocalKeyDownCmdJTogglesSpotlightAndCmdShiftMDoesNot() {
        let model = NotchModel()
        let controller = MorphController(model: model)
        defer {
            ShortcutManager.shared.removeMonitors()
            controller.teardown()
        }

        ShortcutManager.shared.configure(model: model, controller: controller)
        XCTAssertFalse(controller.isAgentPopupOpen)

        let cmdShiftM = makeKeyEvent(
            keyCode: UInt16(kVK_ANSI_M),
            modifiers: [.command, .shift],
            characters: "M"
        )
        XCTAssertFalse(ShortcutManager.shared.handleLocalKeyDown(cmdShiftM, keyWindow: controller.panel))
        XCTAssertFalse(controller.isAgentPopupOpen)

        let cmdJ = makeKeyEvent(
            keyCode: UInt16(kVK_ANSI_J),
            modifiers: .command,
            characters: "j"
        )
        XCTAssertTrue(ShortcutManager.shared.handleLocalKeyDown(cmdJ, keyWindow: controller.panel))
        XCTAssertTrue(controller.isAgentPopupOpen)
        XCTAssertTrue(ShortcutManager.shared.handleLocalKeyDown(cmdJ, keyWindow: controller.panel))
        XCTAssertFalse(controller.isAgentPopupOpen)
    }

    func testShortcutRoutingCommandCommaOpensSettings() {
        let model = NotchModel()
        let controller = MorphController(model: model)
        defer {
            ShortcutManager.shared.removeMonitors()
            controller.teardown()
        }

        ShortcutManager.shared.configure(model: model, controller: controller)
        XCTAssertNil(controller.settingsWindow)

        let event = makeKeyEvent(keyCode: UInt16(kVK_ANSI_Comma), modifiers: .command, characters: ",")
        let handled = ShortcutManager.shared.handleLocalKeyDown(event, keyWindow: controller.panel)
        XCTAssertTrue(handled)
        XCTAssertNotNil(controller.settingsWindow)
        XCTAssertEqual(controller.settingsWindow?.title, "Morph Settings")
    }

    func testShortcutRoutingCommandWRoutesToFocusedWindow() {
        let model = NotchModel()
        let controller = MorphController(model: model)
        defer {
            ShortcutManager.shared.removeMonitors()
            controller.teardown()
        }

        ShortcutManager.shared.configure(model: model, controller: controller)
        controller.presentAgentPopup()
        XCTAssertTrue(controller.isAgentPopupOpen)

        // When another window (e.g. Settings or Virtual Computer) is key, ⌘W closes that window and leaves Spotlight alone
        let otherWindow = MockCloseTrackingWindow(
            contentRect: NSRect(x: 0, y: 0, width: 300, height: 200),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        let cmdW = makeKeyEvent(keyCode: UInt16(kVK_ANSI_W), modifiers: .command, characters: "w")
        XCTAssertTrue(ShortcutManager.shared.handleLocalKeyDown(cmdW, keyWindow: otherWindow))
        XCTAssertTrue(otherWindow.didPerformClose)
        XCTAssertTrue(controller.isAgentPopupOpen)

        // When Spotlight panel is key, ⌘W dismisses Spotlight
        XCTAssertTrue(ShortcutManager.shared.handleLocalKeyDown(cmdW, keyWindow: controller.panel))
        XCTAssertFalse(controller.isAgentPopupOpen)
    }

    func testShortcutRoutingEscapeOnlyDismissesWhenPanelIsKeyWindow() {
        let model = NotchModel()
        let controller = MorphController(model: model)
        defer {
            ShortcutManager.shared.removeMonitors()
            controller.teardown()
        }

        ShortcutManager.shared.configure(model: model, controller: controller)
        controller.presentAgentPopup()
        XCTAssertTrue(controller.isAgentPopupOpen)

        let otherWindow = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 300, height: 200),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        let esc = makeKeyEvent(keyCode: UInt16(kVK_Escape), modifiers: [], characters: "\u{1B}")

        // Esc when another window is key must NOT dismiss Spotlight
        XCTAssertFalse(ShortcutManager.shared.handleLocalKeyDown(esc, keyWindow: otherWindow))
        XCTAssertTrue(controller.isAgentPopupOpen)

        // Esc when Spotlight panel is key dismisses Spotlight
        XCTAssertTrue(ShortcutManager.shared.handleLocalKeyDown(esc, keyWindow: controller.panel))
        XCTAssertFalse(controller.isAgentPopupOpen)
    }

    func testShortcutRoutingCommandPeriodCancelsActiveRun() {
        let model = NotchModel()
        let controller = MorphController(model: model)
        defer {
            ShortcutManager.shared.removeMonitors()
            controller.teardown()
        }

        ShortcutManager.shared.configure(model: model, controller: controller)
        let cmdPeriod = makeKeyEvent(keyCode: UInt16(kVK_ANSI_Period), modifiers: .command, characters: ".")

        // Not running -> ignored
        XCTAssertFalse(ShortcutManager.shared.handleLocalKeyDown(cmdPeriod, keyWindow: controller.panel))

        // Running -> cancels run
        model.agentRunner.isRunning = true
        XCTAssertTrue(ShortcutManager.shared.handleLocalKeyDown(cmdPeriod, keyWindow: controller.panel))
        XCTAssertFalse(model.agentRunner.isRunning)
    }

    // MARK: - NOCA Tool Presentation Metadata

    func testToolPresentationCoversAll17NOCAToolsWithHumanLabels() {
        let allNOCATools = [
            "noca_open", "noca_observe", "noca_click", "noca_type", "noca_key",
            "noca_scroll", "noca_back", "noca_forward", "noca_wait", "noca_snapshot",
            "noca_terminal", "noca_file_read", "noca_file_write", "noca_file_list",
            "noca_clipboard_read", "noca_clipboard_write", "noca_drag"
        ]

        XCTAssertEqual(allNOCATools.count, 17)
        for tool in allNOCATools {
            let meta = ToolPresentation.metadata(for: tool)
            XCTAssertFalse(meta.label.isEmpty, "Empty label for \(tool)")
            XCTAssertFalse(meta.label.contains("_"), "Raw snake_case label '\(meta.label)' for \(tool)")
            XCTAssertNotEqual(meta.label, tool, "Unmapped label for \(tool)")
            XCTAssertNotEqual(meta.icon, "wrench.and.screwdriver", "Generic fallback icon for \(tool)")
        }

        // Future noca_* tool also avoids raw snake_case fallback
        let unknownNOCA = ToolPresentation.metadata(for: "noca_future_action")
        XCTAssertFalse(unknownNOCA.label.contains("_"))
        XCTAssertEqual(unknownNOCA.icon, "desktopcomputer")
    }

    // MARK: - Status Banner Height & State Handling

    func testStatusBannerAdjustsCompactHeightForStartingAndOfflineCleanly() {
        let model = NotchModel()
        let controller = MorphController(model: model)
        defer { controller.teardown() }

        XCTAssertFalse(model.shouldShowOfflineBanner)
        XCTAssertFalse(model.shouldShowStatusBanner)
        XCTAssertEqual(controller.currentAgentPopupHeight, MorphController.agentPopupCompactHeight)

        model.agentRunner.backendState = .starting
        XCTAssertTrue(model.shouldShowOfflineBanner)
        XCTAssertTrue(model.shouldShowStatusBanner)
        XCTAssertEqual(
            controller.currentAgentPopupHeight,
            MorphController.agentPopupCompactHeight + MorphController.agentPopupOfflineBannerHeight
        )

        model.agentRunner.backendState = .offline(
            backendName: "Muse",
            baseURL: MuseBackend.defaultBaseURL.absoluteString,
            guidance: MuseBackend.offlineGuidance()
        )
        XCTAssertTrue(model.shouldShowOfflineBanner)
        XCTAssertTrue(model.shouldShowStatusBanner)
        XCTAssertEqual(
            controller.currentAgentPopupHeight,
            MorphController.agentPopupCompactHeight + MorphController.agentPopupOfflineBannerHeight
        )

        model.agentRunner.backendState = .ready(
            backendName: "Muse",
            modelDisplayName: "Muse Glimmer",
            baseURL: MuseBackend.defaultBaseURL.absoluteString
        )
        XCTAssertFalse(model.shouldShowOfflineBanner)
        XCTAssertFalse(model.shouldShowStatusBanner)
        XCTAssertEqual(controller.currentAgentPopupHeight, MorphController.agentPopupCompactHeight)
    }

    // MARK: - Unified Virtual Computer Preview Predicate

    func testHasVirtualComputerPreviewIgnoresHomeScreenAndCoversNOCASteps() {
        let dummyImage = NSImage(size: NSSize(width: 10, height: 10))
        let nocaStep = AgentStepReceipt(
            stepNumber: 1,
            toolName: "noca_open",
            argumentsSummary: "https://example.com",
            status: .succeeded
        )
        let browserStep = AgentStepReceipt(
            stepNumber: 1,
            toolName: "browser_open",
            argumentsSummary: "https://example.com",
            status: .succeeded
        )

        // Home screen snapshot must NOT trigger preview
        XCTAssertFalse(
            NotchModel.hasVirtualComputerPreview(
                steps: [],
                lastSnapshotImage: dummyImage,
                isShowingHomeScreen: true,
                isBusy: false,
                currentURL: "about:blank",
                needsUserSignIn: false,
                isSignInHandoffPending: false,
                isInteractiveWindowPresented: false
            )
        )

        // Non-home snapshot DOES trigger preview
        XCTAssertTrue(
            NotchModel.hasVirtualComputerPreview(
                steps: [],
                lastSnapshotImage: dummyImage,
                isShowingHomeScreen: false,
                isBusy: false,
                currentURL: "https://example.com",
                needsUserSignIn: false,
                isSignInHandoffPending: false,
                isInteractiveWindowPresented: false
            )
        )

        // NOCA step with valid non-home URL triggers preview
        XCTAssertTrue(
            NotchModel.hasVirtualComputerPreview(
                steps: [nocaStep],
                lastSnapshotImage: nil,
                isShowingHomeScreen: false,
                isBusy: false,
                currentURL: "https://example.com",
                needsUserSignIn: false,
                isSignInHandoffPending: false,
                isInteractiveWindowPresented: false
            )
        )

        // Legacy browser_* step with valid non-home URL also triggers preview
        XCTAssertTrue(
            NotchModel.hasVirtualComputerPreview(
                steps: [browserStep],
                lastSnapshotImage: nil,
                isShowingHomeScreen: false,
                isBusy: false,
                currentURL: "https://example.com",
                needsUserSignIn: false,
                isSignInHandoffPending: false,
                isInteractiveWindowPresented: false
            )
        )

        // Sign-in prompt triggers preview
        XCTAssertTrue(
            NotchModel.hasVirtualComputerPreview(
                steps: [],
                lastSnapshotImage: nil,
                isShowingHomeScreen: false,
                isBusy: false,
                currentURL: nil,
                needsUserSignIn: true,
                isSignInHandoffPending: false,
                isInteractiveWindowPresented: false
            )
        )

        // Interactive viewer window presented triggers preview
        XCTAssertTrue(
            NotchModel.hasVirtualComputerPreview(
                steps: [],
                lastSnapshotImage: nil,
                isShowingHomeScreen: true,
                isBusy: false,
                currentURL: "about:blank",
                needsUserSignIn: false,
                isSignInHandoffPending: false,
                isInteractiveWindowPresented: true
            )
        )
    }

    func testCollapsingBrowserPreviewShrinksSpotlightHeight() {
        let model = NotchModel()
        let controller = MorphController(model: model)
        defer {
            MorphSandboxBrowser.shared.clearPreview()
            controller.teardown()
        }

        // Simulate active step + Virtual Computer viewer presented
        model.agentRunner.steps = [
            AgentStepReceipt(
                stepNumber: 1,
                toolName: "noca_observe",
                argumentsSummary: "virtual_browser",
                status: .succeeded
            )
        ]
        MorphSandboxBrowser.shared.setVirtualComputerVisible(true)
        defer { MorphSandboxBrowser.shared.setVirtualComputerVisible(false) }

        XCTAssertTrue(controller.hasVirtualComputerPreview)
        model.isBrowserPreviewExpanded = true
        XCTAssertEqual(controller.currentAgentPopupHeight, MorphController.agentPopupBrowserExpandedHeight)

        model.isBrowserPreviewExpanded = false
        XCTAssertEqual(controller.currentAgentPopupHeight, MorphController.agentPopupBrowserCollapsedHeight)
        XCTAssertLessThan(MorphController.agentPopupBrowserCollapsedHeight, MorphController.agentPopupBrowserExpandedHeight)
    }

    // MARK: - Movable Spotlight Bar

    func testDefaultSpotlightFrameIsCenteredNearTop() {
        let visible = NSRect(x: 0, y: 0, width: 1920, height: 1080)
        let frame = NotchPanel.defaultSpotlightFrame(visible: visible, width: 460, height: 44)
        XCTAssertEqual(frame.width, 460, accuracy: 1)
        XCTAssertEqual(frame.height, 44, accuracy: 1)
        // Horizontally centered: (1920 - 460) / 2 = 730.
        XCTAssertEqual(frame.minX, 730, accuracy: 2)
        // Dynamic Notch Island: anchored ~21.3% below visible.maxY (1080 - 44 - 230 = 806).
        XCTAssertEqual(frame.minY, 806, accuracy: 2)
        XCTAssertEqual(frame.maxY, 850, accuracy: 2)
    }

    func testDefaultSpotlightFrameCentersOnScreenFrameMidXWithMenuBarAndDock() {
        let screenFrame = NSRect(x: 0, y: 0, width: 1512, height: 982)
        // Left-side Dock (72pt) + top menu bar / notch (38pt).
        let visible = NSRect(x: 72, y: 0, width: 1440, height: 944)
        let frame = NotchPanel.defaultSpotlightFrame(
            visible: visible,
            screenFrame: screenFrame,
            width: 460,
            height: 44
        )
        // Centered on screenFrame.midX (756 - 230 = 526), not shifted right by the left Dock.
        XCTAssertEqual(frame.minX, 526, accuracy: 1)
        // Anchored ~21.3% below visible.maxY (944 - 44 - 201 = 699, maxY = 743).
        XCTAssertEqual(frame.minY, 699, accuracy: 1)
        XCTAssertEqual(frame.maxY, 743, accuracy: 1)
    }

    func testAnchorFrameIsClampedToVisible() {
        let visible = NSRect(x: 0, y: 0, width: 1920, height: 1080)
        // Anchor far off the right edge and above the top edge.
        let offscreen = SpotlightAnchor(x: 9999, top: 9999)
        let frame = NotchPanel.frame(forAnchor: offscreen, visible: visible, width: 460, height: 44)
        // x clamped to visible.maxX - width = 1460.
        XCTAssertEqual(frame.minX, 1460, accuracy: 1)
        // top clamped to visible.maxY = 1080, so y = 1080 - 44 = 1036.
        XCTAssertEqual(frame.maxY, 1080, accuracy: 1)
        XCTAssertEqual(frame.minY, 1036, accuracy: 1)
    }

    func testAnchorFrameClampsToBottomWhenTooLow() {
        let visible = NSRect(x: 0, y: 0, width: 1920, height: 1080)
        // Anchor with a top edge below the minimum (visible.minY + height).
        let low = SpotlightAnchor(x: 0, top: 10)
        let frame = NotchPanel.frame(forAnchor: low, visible: visible, width: 460, height: 44)
        XCTAssertEqual(frame.minY, 0, accuracy: 1)
    }

    func testAnchorFromFrameRoundTripsTopLeft() {
        let frame = NSRect(x: 100, y: 500, width: 460, height: 44)
        let anchor = NotchPanel.anchor(from: frame)
        XCTAssertEqual(anchor.x, 100, accuracy: 1)
        XCTAssertEqual(anchor.top, 544, accuracy: 1)
    }

    func testSpotlightAnchorUpdatesInMemoryAndResets() {
        let model = NotchModel()
        XCTAssertNil(model.spotlightAnchorValue)
        model.setSpotlightAnchor(SpotlightAnchor(x: 10, top: 20))
        XCTAssertEqual(model.spotlightAnchorValue!.x, 10, accuracy: 0.001)
        XCTAssertEqual(model.spotlightAnchorValue!.top, 20, accuracy: 0.001)
        model.resetSpotlightPosition()
        XCTAssertNil(model.spotlightAnchorValue)
    }

    func testRecenterClearsPersistedAnchor() {
        let model = NotchModel()
        model.setSpotlightAnchor(SpotlightAnchor(x: 12, top: 34))
        let controller = MorphController(model: model)
        defer { controller.teardown() }

        controller.recenterSpotlight()
        XCTAssertNil(model.spotlightAnchorValue)
    }

    func testDraggedOriginMovesWithCursorDelta() {
        let origin = NotchPanel.draggedOrigin(
            from: NSPoint(x: 700, y: 900),
            to: NSPoint(x: 450, y: 300),
            startOrigin: NSPoint(x: 640, y: 882)
        )
        XCTAssertEqual(origin.x, 390, accuracy: 0.001)
        XCTAssertEqual(origin.y, 282, accuracy: 0.001)
    }

    func testDraggedOriginRoundsToWholePoints() {
        let origin = NotchPanel.draggedOrigin(
            from: NSPoint(x: 10.4, y: 10.4),
            to: NSPoint(x: 19.6, y: 19.6),
            startOrigin: NSPoint(x: 0.4, y: 0.4)
        )
        XCTAssertEqual(origin.x, 10, accuracy: 0.001)
        XCTAssertEqual(origin.y, 10, accuracy: 0.001)
    }

    func testPanelIsMovableAndExternalDragUpdatesState() {
        let model = NotchModel()
        let controller = MorphController(model: model)
        defer { controller.teardown() }

        XCTAssertTrue(controller.panel.isMovable)
        XCTAssertTrue(controller.panel.isMovableByWindowBackground)

        var dragEndedCount = 0
        controller.panel.onDragEnded = { dragEndedCount += 1 }
        XCTAssertFalse(controller.panel.isDraggingSpotlight)

        controller.panel.beginExternalSpotlightDrag()
        XCTAssertTrue(controller.panel.isDraggingSpotlight)

        controller.panel.endExternalSpotlightDrag()
        XCTAssertFalse(controller.panel.isDraggingSpotlight)
        XCTAssertEqual(dragEndedCount, 1)
    }

    func testDragZoneCoversChromeButNotTextFieldMiddle() {
        // Idle bar: 460x44 at (730, 896). Text field occupies the middle band.
        let frame = NSRect(x: 730, y: 896, width: 460, height: 44)
        XCTAssertTrue(NotchPanel.isDragZone(press: NSPoint(x: 960, y: 936), frame: frame)) // top strip
        XCTAssertTrue(NotchPanel.isDragZone(press: NSPoint(x: 960, y: 900), frame: frame)) // bottom strip
        XCTAssertTrue(NotchPanel.isDragZone(press: NSPoint(x: 735, y: 918), frame: frame)) // left padding
        XCTAssertTrue(NotchPanel.isDragZone(press: NSPoint(x: 1185, y: 918), frame: frame)) // right padding
        XCTAssertFalse(NotchPanel.isDragZone(press: NSPoint(x: 960, y: 918), frame: frame)) // middle = text field
        XCTAssertFalse(NotchPanel.isDragZone(press: NSPoint(x: 960, y: 880), frame: frame)) // outside frame
    }

    func testDragZoneBelowCommandBarIsNotDraggable() {
        // Expanded bar: activeContent lives below the 44pt command bar.
        let frame = NSRect(x: 730, y: 524, width: 460, height: 416)
        XCTAssertTrue(NotchPanel.isDragZone(press: NSPoint(x: 960, y: 935), frame: frame)) // top strip
        XCTAssertFalse(NotchPanel.isDragZone(press: NSPoint(x: 960, y: 700), frame: frame)) // step rows
    }

    func testErrorOnlySpotlightUsesCompactErrorHeightInsteadOfExpandedVoid() {
        let model = NotchModel()
        let controller = MorphController(model: model)
        defer { controller.teardown() }

        model.agentRunner.backendState = .offline(
            backendName: "Muse",
            baseURL: MuseBackend.defaultBaseURL.absoluteString,
            guidance: MuseBackend.offlineGuidance()
        )
        model.agentRunner.errorMessage = MuseBackend.offlineGuidance()
        model.agentRunner.steps = []
        model.agentRunner.finalAnswer = nil
        model.agentRunner.isRunning = false

        XCTAssertFalse(controller.isAgentPopupIdle)
        XCTAssertEqual(
            controller.currentAgentPopupHeight,
            MorphController.agentPopupErrorCompactHeight,
            "Error-only Spotlight state must use compact error height instead of 416pt void"
        )
        XCTAssertLessThan(controller.currentAgentPopupHeight, MorphController.agentPopupExpandedHeight)
    }

    // MARK: - Dots / Claude Duet Mini-Computer & Sign-In Pause State

    func testAwaitingSignInPreventsIdleAndShowsVirtualComputerPreview() {
        MorphSandboxBrowser.shared.setVirtualComputerVisible(false)
        MorphSandboxBrowser.shared.clearPreview()

        let model = NotchModel()
        let controller = MorphController(model: model)
        defer {
            MorphSandboxBrowser.shared.setVirtualComputerVisible(false)
            MorphSandboxBrowser.shared.clearPreview()
            controller.teardown()
        }

        // Idle baseline: compact 58pt, no preview
        XCTAssertTrue(model.isAgentPopupIdle)
        XCTAssertFalse(model.hasVirtualComputerPreview)
        XCTAssertEqual(controller.currentAgentPopupHeight, MorphController.agentPopupCompactHeight)

        // Pure static predicate check for isAwaitingSignIn
        XCTAssertTrue(
            NotchModel.hasVirtualComputerPreview(
                steps: [],
                lastSnapshotImage: nil,
                isShowingHomeScreen: true,
                isBusy: false,
                currentURL: nil,
                needsUserSignIn: false,
                isSignInHandoffPending: false,
                isInteractiveWindowPresented: false,
                isAwaitingSignIn: true
            )
        )

        // Live model state: paused awaiting sign-in must NOT collapse to idle and MUST expand to mini-computer + sign-in banner height
        model.agentRunner.isAwaitingSignIn = true
        XCTAssertFalse(model.isAgentPopupIdle)
        XCTAssertTrue(model.hasVirtualComputerPreview)
        XCTAssertEqual(
            controller.currentAgentPopupHeight,
            MorphController.agentPopupBrowserExpandedHeight + MorphController.agentPopupSignInBannerHeight
        )

        // Collapsing preview while awaiting sign-in uses collapsed browser + sign-in banner height
        model.isBrowserPreviewExpanded = false
        XCTAssertEqual(
            controller.currentAgentPopupHeight,
            MorphController.agentPopupBrowserCollapsedHeight + MorphController.agentPopupSignInBannerHeight
        )

        // Clearing sign-in wait returns to compact 58pt idle bar
        model.agentRunner.isAwaitingSignIn = false
        model.isBrowserPreviewExpanded = true
        XCTAssertTrue(model.isAgentPopupIdle)
        XCTAssertFalse(model.hasVirtualComputerPreview)
        XCTAssertEqual(controller.currentAgentPopupHeight, MorphController.agentPopupCompactHeight)
    }

    func testCompactIdleHeightExpandsForRunningAndAwaitingSignIn() {
        MorphSandboxBrowser.shared.setVirtualComputerVisible(false)
        MorphSandboxBrowser.shared.clearPreview()

        let model = NotchModel()
        let controller = MorphController(model: model)
        defer {
            MorphSandboxBrowser.shared.setVirtualComputerVisible(false)
            MorphSandboxBrowser.shared.clearPreview()
            controller.teardown()
        }

        // Idle: 44pt
        XCTAssertEqual(controller.currentAgentPopupHeight, 44)

        // Running direct-answer task: shows compact direct-answer status strip without Virtual Computer preview
        model.agentRunner.taskExecutionMode = .directAnswer
        model.agentRunner.isRunning = true
        XCTAssertFalse(model.isAgentPopupIdle)
        XCTAssertFalse(model.hasVirtualComputerPreview)
        XCTAssertTrue(model.shouldShowDirectAnswerRunningRow)
        XCTAssertEqual(
            controller.currentAgentPopupHeight,
            MorphController.agentPopupCompactHeight + MorphController.agentPopupDirectRunningHeight
        )

        // Running Virtual Computer task (even before first snapshot arrives): shows compact mini-computer height (no 416pt empty void)
        model.agentRunner.taskExecutionMode = .virtualComputer
        XCTAssertFalse(model.isAgentPopupIdle)
        XCTAssertTrue(model.hasVirtualComputerPreview)
        XCTAssertEqual(controller.currentAgentPopupHeight, MorphController.agentPopupBrowserExpandedHeight)
        XCTAssertLessThan(controller.currentAgentPopupHeight, MorphController.agentPopupExpandedHeight)

        // Recording internal steps does NOT inflate Spotlight height into a step-list void
        model.agentRunner.steps = [
            AgentStepReceipt(stepNumber: 1, toolName: "noca_open", argumentsSummary: "https://example.com", status: .succeeded),
            AgentStepReceipt(stepNumber: 2, toolName: "noca_observe", argumentsSummary: "virtual_browser", status: .succeeded),
            AgentStepReceipt(stepNumber: 3, toolName: "noca_click", argumentsSummary: "button", status: .succeeded)
        ]
        XCTAssertEqual(controller.currentAgentPopupHeight, MorphController.agentPopupBrowserExpandedHeight)

        // Eye toggle opens and hides the larger Virtual Computer cleanly, auto-collapsing Spotlight preview
        MorphSandboxBrowser.shared.setVirtualComputerVisible(true)
        XCTAssertTrue(MorphSandboxBrowser.shared.isVirtualComputerVisible)
        XCTAssertTrue(model.hasVirtualComputerPreview)
        XCTAssertEqual(controller.currentAgentPopupHeight, MorphController.agentPopupBrowserCollapsedHeight)

        MorphSandboxBrowser.shared.setVirtualComputerVisible(false)
        XCTAssertFalse(MorphSandboxBrowser.shared.isVirtualComputerVisible)

        // Paused awaiting sign-in (even if viewer is hidden): stays at mini-computer + sign-in banner height
        model.agentRunner.isRunning = false
        model.agentRunner.isAwaitingSignIn = true
        XCTAssertTrue(model.hasVirtualComputerPreview)
        XCTAssertEqual(
            controller.currentAgentPopupHeight,
            MorphController.agentPopupBrowserExpandedHeight + MorphController.agentPopupSignInBannerHeight
        )

        // Back to idle: 44pt
        model.agentRunner.isAwaitingSignIn = false
        model.agentRunner.steps = []
        XCTAssertTrue(model.isAgentPopupIdle)
        XCTAssertEqual(controller.currentAgentPopupHeight, 44)
    }

    func testHasVirtualComputerPreviewIncludesActiveRun() {
        XCTAssertTrue(
            NotchModel.hasVirtualComputerPreview(
                steps: [],
                lastSnapshotImage: nil,
                isShowingHomeScreen: true,
                isBusy: false,
                currentURL: nil,
                needsUserSignIn: false,
                isSignInHandoffPending: false,
                isInteractiveWindowPresented: false,
                isAwaitingSignIn: false,
                isRunning: true
            )
        )
    }

    // MARK: - Background Execution, Unread Completion & Safe Notifications

    func testBackgroundCompletionSetsUnreadAndClearsOnPresent() {
        let model = NotchModel()
        let controller = MorphController(model: model)
        defer { controller.teardown() }

        XCTAssertFalse(model.hasUnreadCompletion)
        XCTAssertFalse(model.autoHideOnSubmit)

        // Start a run while Spotlight is presented, then send to background.
        controller.presentAgentPopup()
        model.agentRunner.taskExecutionMode = .virtualComputer
        model.agentRunner.isRunning = true
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
        XCTAssertFalse(model.hasUnreadCompletion)

        controller.sendToBackground()
        XCTAssertFalse(controller.isAgentPopupOpen)
        XCTAssertTrue(model.agentRunner.isRunning)

        // Finish run while hidden -> marks hasUnreadCompletion = true.
        model.agentRunner.finalAnswer = "Finished summarizing your notes."
        model.agentRunner.isRunning = false
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
        XCTAssertTrue(model.hasUnreadCompletion)

        // Reopening Spotlight clears hasUnreadCompletion.
        controller.presentAgentPopup()
        XCTAssertFalse(model.hasUnreadCompletion)
    }

    func testAutoHideOnSubmitDismissesSpotlightWhenRunStarts() {
        let model = NotchModel()
        let controller = MorphController(model: model)
        defer { controller.teardown() }

        model.autoHideOnSubmit = true
        controller.presentAgentPopup()
        XCTAssertTrue(controller.isAgentPopupOpen)

        model.agentRunner.isRunning = true
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))

        XCTAssertFalse(controller.isAgentPopupOpen)
        XCTAssertFalse(model.isCommandBarPresented)
        model.agentRunner.isRunning = false
    }

    func testMenuBarManagerShowsDoneAndSignInRequiredStates() {
        let model = NotchModel()
        let controller = MorphController(model: model)
        let menuBar = MenuBarManager(model: model, controller: controller)
        defer {
            menuBar.teardown()
            controller.teardown()
        }

        model.agentRunner.backendState = .ready(
            backendName: "Muse",
            modelDisplayName: "Muse Glimmer",
            baseURL: MuseBackend.defaultBaseURL.absoluteString
        )
        menuBar.rebuildMenu()
        XCTAssertTrue((menuBar.currentMenu?.items.map(\.title) ?? []).contains("Morph • Ready"))

        // Unread completion shows Morph • Done
        model.hasUnreadCompletion = true
        menuBar.rebuildMenu()
        XCTAssertTrue((menuBar.currentMenu?.items.map(\.title) ?? []).contains("Morph • Done"))

        // Awaiting sign-in takes precedence and shows Morph • Sign In Required
        model.agentRunner.isAwaitingSignIn = true
        menuBar.rebuildMenu()
        XCTAssertTrue((menuBar.currentMenu?.items.map(\.title) ?? []).contains("Morph • Sign In Required"))

        // Clearing both returns to Morph • Ready
        model.agentRunner.isAwaitingSignIn = false
        model.hasUnreadCompletion = false
        menuBar.rebuildMenu()
        XCTAssertTrue((menuBar.currentMenu?.items.map(\.title) ?? []).contains("Morph • Ready"))
    }

    func testMorphNotificationManagerIsSafeInTestEnvironment() {
        // Must never crash when UNUserNotificationCenter.current() is unavailable in xctest.
        MorphNotificationManager.shared.configureDelegate()
        MorphNotificationManager.shared.requestAuthorizationIfNeeded()
        MorphNotificationManager.shared.notifyTaskCompleted(summary: "All done.\n\nSecond line.")
        MorphNotificationManager.shared.notifyTaskFailed(error: "Something went wrong.")
        MorphNotificationManager.shared.notifySignInRequired()

        XCTAssertEqual(
            MorphNotificationManager.formattedBody("  Line 1\n  Line 2  ", fallback: "Fallback"),
            "Line 1 Line 2"
        )
        XCTAssertEqual(
            MorphNotificationManager.formattedBody("   \n ", fallback: "Fallback"),
            "Fallback"
        )

        let longText = String(repeating: "a", count: 200)
        let truncated = MorphNotificationManager.formattedBody(longText, fallback: "Fallback")
        XCTAssertEqual(truncated.count, 160)
        XCTAssertTrue(truncated.hasSuffix("..."))

        // Notification activation opens Spotlight (and Virtual Computer when isSignIn is true).
        let model = NotchModel()
        let controller = MorphController(model: model)
        defer {
            MorphSandboxBrowser.shared.setVirtualComputerVisible(false)
            controller.teardown()
        }

        XCTAssertFalse(controller.isAgentPopupOpen)
        MorphNotificationManager.shared.onNotificationActivated?(false)
        XCTAssertTrue(controller.isAgentPopupOpen)
        controller.dismissAgentPopup(restorePreviousApp: false)

        MorphNotificationManager.shared.onNotificationActivated?(true)
        XCTAssertTrue(MorphSandboxBrowser.shared.isVirtualComputerVisible)
        XCTAssertFalse(controller.isAgentPopupOpen)
    }

    func testCompletionNotificationsPreferenceDefaultAndGating() {
        let key = MorphNotificationManager.completionNotificationsEnabledKey
        let previous = UserDefaults.standard.object(forKey: key)
        defer {
            if let previous {
                UserDefaults.standard.set(previous, forKey: key)
            } else {
                UserDefaults.standard.removeObject(forKey: key)
            }
        }

        // Defaults to true when unset.
        UserDefaults.standard.removeObject(forKey: key)
        XCTAssertTrue(MorphNotificationManager.isCompletionNotificationsEnabled)

        // Setting false disables completion/sign-in notifications cleanly.
        UserDefaults.standard.set(false, forKey: key)
        XCTAssertFalse(MorphNotificationManager.isCompletionNotificationsEnabled)
        MorphNotificationManager.shared.notifyTaskCompleted(summary: "Done")
        MorphNotificationManager.shared.notifyTaskFailed(error: "Failed")
        MorphNotificationManager.shared.notifySignInRequired()

        // Re-enabling restores true.
        UserDefaults.standard.set(true, forKey: key)
        XCTAssertTrue(MorphNotificationManager.isCompletionNotificationsEnabled)
    }

    func testOpeningVirtualComputerAutoCollapsesPreviewAndRestoresOnClose() async {
        let model = NotchModel()
        let controller = MorphController(model: model)
        defer {
            MorphSandboxBrowser.shared.setVirtualComputerVisible(false)
            MorphSandboxBrowser.shared.clearPreview()
            controller.teardown()
        }

        XCTAssertTrue(model.isBrowserPreviewExpanded)
        MorphSandboxBrowser.shared.setVirtualComputerVisible(true)
        XCTAssertFalse(model.isBrowserPreviewExpanded)

        // Allow RunLoop.main Combine sink to sync transition state
        try? await Task.sleep(nanoseconds: 30_000_000)

        MorphSandboxBrowser.shared.setVirtualComputerVisible(false)
        try? await Task.sleep(nanoseconds: 30_000_000)
        XCTAssertTrue(model.isBrowserPreviewExpanded)
    }

    func testSettingsRestoresSpotlightOnCloseOnlyWhenPreviouslyOpen() {
        let model = NotchModel()
        let controller = MorphController(model: model)
        defer { controller.teardown() }

        // Spotlight open -> Settings collapses it -> closing Settings restores Spotlight.
        controller.presentAgentPopup()
        XCTAssertTrue(controller.isAgentPopupOpen)

        controller.presentConnectorsSettings()
        XCTAssertFalse(controller.isAgentPopupOpen)
        XCTAssertNotNil(controller.settingsWindow)
        XCTAssertTrue(controller.settingsWindow?.styleMask.contains(.closable) == true)
        XCTAssertTrue(controller.settingsWindow?.styleMask.contains(.miniaturizable) == true)
        XCTAssertEqual(controller.settingsWindow?.level, .floating)
        XCTAssertTrue(controller.settingsWindow?.collectionBehavior.contains(.moveToActiveSpace) == true)
        let closeBtn = controller.settingsWindow?.standardWindowButton(.closeButton)
        let minBtn = controller.settingsWindow?.standardWindowButton(.miniaturizeButton)
        XCTAssertTrue(closeBtn?.isEnabled == true)
        XCTAssertTrue(minBtn?.isEnabled == true)

        // Verify contentView is an NSVisualEffectView hosting NSHostingView (never click-blocking glass)
        let rootView = controller.settingsWindow?.contentView
        XCTAssertTrue(rootView is NSVisualEffectView)
        XCTAssertFalse(rootView?.subviews.isEmpty ?? true)
        if let rootBounds = rootView?.bounds {
            let centerHit = rootView?.hitTest(NSPoint(x: rootBounds.midX, y: rootBounds.midY))
            XCTAssertNotNil(centerHit)
        }

        closeBtn?.performClick(nil)
        XCTAssertTrue(controller.isAgentPopupOpen)

        // Spotlight closed -> Settings opens -> closing Settings does NOT open Spotlight.
        controller.dismissAgentPopup()
        XCTAssertFalse(controller.isAgentPopupOpen)

        controller.presentConnectorsSettings()
        XCTAssertFalse(controller.isAgentPopupOpen)

        controller.settingsWindow?.close()
        XCTAssertFalse(controller.isAgentPopupOpen)
    }

    func testMultiMonitorTargetScreenAndResolvedSpotlightFrame() throws {
        let primaryScreen = NSRect(x: 0, y: 0, width: 1512, height: 982)
        let primaryVisible = NSRect(x: 0, y: 0, width: 1512, height: 944)
        let secondaryScreen = NSRect(x: 1512, y: 0, width: 2560, height: 1440)
        let secondaryVisible = NSRect(x: 1512, y: 0, width: 2560, height: 1415)

        // Mouse on secondary monitor selects secondary screen index.
        XCTAssertEqual(
            MorphController.screenIndex(
                forMouseLocation: NSPoint(x: 2000, y: 800),
                in: [primaryScreen, secondaryScreen]
            ),
            1
        )
        XCTAssertEqual(
            MorphController.screenIndex(
                forMouseLocation: NSPoint(x: 500, y: 500),
                in: [primaryScreen, secondaryScreen]
            ),
            0
        )

        // Anchor saved on primary monitor must center on secondary monitor instead of clamping to left edge.
        let primaryResolution = MorphController.resolvedSpotlightFrame(
            anchor: nil,
            visible: primaryVisible,
            screenFrame: primaryScreen,
            width: MorphController.agentPopupWidth,
            height: MorphController.agentPopupCompactHeight
        )
        let primaryAnchor = try XCTUnwrap(primaryResolution.updatedAnchor)
        XCTAssertTrue(NotchPanel.isAnchor(primaryAnchor, onScreen: primaryScreen))
        XCTAssertFalse(NotchPanel.isAnchor(primaryAnchor, onScreen: secondaryScreen))

        let secondaryResolution = MorphController.resolvedSpotlightFrame(
            anchor: primaryAnchor,
            visible: secondaryVisible,
            screenFrame: secondaryScreen,
            width: MorphController.agentPopupWidth,
            height: MorphController.agentPopupCompactHeight
        )
        // Centered on secondaryScreen: 1512 + (2560 - 460) / 2 = 2562, NOT clamped to 1512.
        // Anchored ~21.3% below secondaryVisible.maxY (1415 - floor(1415 * 0.213) = 1114).
        XCTAssertEqual(secondaryResolution.frame.minX, 2562, accuracy: 1)
        XCTAssertEqual(secondaryResolution.frame.maxY, 1114, accuracy: 1)
        XCTAssertNotNil(secondaryResolution.updatedAnchor)
    }

    // MARK: - Liquid Glass Specular Dynamic Island Actions

    func testTypingSubmitTriggersRunningLiveActivityAndClearResetsIdle() {
        MorphSandboxBrowser.shared.setVirtualComputerVisible(false)
        MorphSandboxBrowser.shared.clearPreview()

        let model = NotchModel()
        let controller = MorphController(model: model)
        defer {
            model.agentRunner.clear()
            MorphSandboxBrowser.shared.setVirtualComputerVisible(false)
            MorphSandboxBrowser.shared.clearPreview()
            controller.teardown()
        }

        model.agentRunner.backendState = .ready(
            backendName: "Muse",
            modelDisplayName: "Muse Glimmer",
            baseURL: MuseBackend.defaultBaseURL.absoluteString
        )
        controller.presentAgentPopup()
        XCTAssertTrue(controller.isAgentPopupOpen)
        XCTAssertTrue(model.isAgentPopupIdle)
        XCTAssertEqual(controller.currentAgentPopupHeight, MorphController.agentPopupCompactHeight)

        let workflow = NotchModel.defaultQuickWorkflows[0]
        let prefill = model.applyQuickWorkflow(workflow)
        XCTAssertEqual(model.selectedWorkflowID, workflow.id)
        let typedGoal = prefill + "top AI news today"

        _ = model.agentRunner.submit(goal: typedGoal)
        XCTAssertTrue(model.agentRunner.isRunning)
        XCTAssertEqual(model.agentRunner.currentPhaseLabel, "Thinking")
        XCTAssertFalse(model.agentRunner.formattedElapsedTime.isEmpty)
        XCTAssertTrue(model.liveActivityElapsedText.hasPrefix("Thinking · "))
        XCTAssertFalse(model.isAgentPopupIdle)
        XCTAssertFalse(controller.isAgentPopupIdle)
        XCTAssertFalse(controller.hasVirtualComputerPreview)
        XCTAssertEqual(
            controller.currentAgentPopupHeight,
            MorphController.agentPopupCompactHeight + MorphController.agentPopupDirectRunningHeight
        )

        model.agentRunner.clear()
        XCTAssertFalse(model.agentRunner.isRunning)
        XCTAssertEqual(model.agentRunner.currentPhaseLabel, "")
        XCTAssertTrue(model.isAgentPopupIdle)
        XCTAssertEqual(controller.currentAgentPopupHeight, 44)
    }

    func testStepProgressionCompactHeightStabilityCompletionAndClear() {
        MorphSandboxBrowser.shared.setVirtualComputerVisible(false)
        MorphSandboxBrowser.shared.clearPreview()

        let model = NotchModel()
        let controller = MorphController(model: model)
        defer {
            model.agentRunner.clear()
            MorphSandboxBrowser.shared.setVirtualComputerVisible(false)
            MorphSandboxBrowser.shared.clearPreview()
            controller.teardown()
        }

        model.agentRunner.backendState = .ready(
            backendName: "Muse",
            modelDisplayName: "Muse Glimmer",
            baseURL: MuseBackend.defaultBaseURL.absoluteString
        )
        controller.presentAgentPopup()
        model.agentRunner.taskExecutionMode = .virtualComputer
        model.agentRunner.isRunning = true

        let stepsToRun = [
            AgentStepReceipt(stepNumber: 1, toolName: "noca_open", argumentsSummary: "https://example.com", status: .succeeded),
            AgentStepReceipt(stepNumber: 2, toolName: "noca_browser_extract", argumentsSummary: "main_article", status: .succeeded),
            AgentStepReceipt(stepNumber: 3, toolName: "noca_file_write", argumentsSummary: "summary.md", status: .succeeded)
        ]

        for step in stepsToRun {
            model.agentRunner.steps.append(step)
            XCTAssertFalse(model.isAgentPopupIdle)
            XCTAssertEqual(controller.currentAgentPopupHeight, MorphController.agentPopupBrowserExpandedHeight)
            XCTAssertLessThan(controller.currentAgentPopupHeight, MorphController.agentPopupExpandedHeight)
        }

        model.agentRunner.finalAnswer = "Extracted the article and wrote summary.md."
        model.agentRunner.isRunning = false
        XCTAssertFalse(model.isAgentPopupIdle)
        XCTAssertNotNil(model.agentRunner.finalAnswer)
        XCTAssertGreaterThan(controller.currentAgentPopupHeight, MorphController.agentPopupCompactHeight)

        model.agentRunner.clear()
        XCTAssertTrue(model.agentRunner.steps.isEmpty)
        XCTAssertNil(model.agentRunner.finalAnswer)
        XCTAssertNil(model.agentRunner.errorMessage)
        XCTAssertFalse(model.agentRunner.isRunning)
        XCTAssertTrue(model.isAgentPopupIdle)
        XCTAssertEqual(controller.currentAgentPopupHeight, 44)
    }

    func testSignInHandoffTransitionsToCompletionAndClear() {
        MorphSandboxBrowser.shared.setVirtualComputerVisible(false)
        MorphSandboxBrowser.shared.clearPreview()

        let model = NotchModel()
        let controller = MorphController(model: model)
        defer {
            model.agentRunner.clear()
            MorphSandboxBrowser.shared.setVirtualComputerVisible(false)
            MorphSandboxBrowser.shared.clearPreview()
            controller.teardown()
        }

        model.agentRunner.backendState = .ready(
            backendName: "Muse",
            modelDisplayName: "Muse Glimmer",
            baseURL: MuseBackend.defaultBaseURL.absoluteString
        )
        controller.presentAgentPopup()
        model.agentRunner.taskExecutionMode = .virtualComputer
        model.agentRunner.isRunning = true
        model.agentRunner.isAwaitingSignIn = true

        XCTAssertFalse(model.isAgentPopupIdle)
        XCTAssertTrue(controller.hasVirtualComputerPreview)
        XCTAssertEqual(
            controller.currentAgentPopupHeight,
            MorphController.agentPopupBrowserExpandedHeight + MorphController.agentPopupSignInBannerHeight
        )

        model.isBrowserPreviewExpanded = false
        XCTAssertEqual(
            controller.currentAgentPopupHeight,
            MorphController.agentPopupBrowserCollapsedHeight + MorphController.agentPopupSignInBannerHeight
        )

        model.isBrowserPreviewExpanded = true
        model.agentRunner.resumeAfterSignIn()
        XCTAssertFalse(model.agentRunner.isAwaitingSignIn)

        model.agentRunner.finalAnswer = "Signed in and finished checking inbox."
        model.agentRunner.isRunning = false
        XCTAssertFalse(model.isAgentPopupIdle)
        XCTAssertEqual(model.agentRunner.finalAnswer, "Signed in and finished checking inbox.")

        model.agentRunner.clear()
        XCTAssertTrue(model.isAgentPopupIdle)
        XCTAssertEqual(controller.currentAgentPopupHeight, 44)
    }

    func testErrorStateCompactHeightAndRetryClearsError() {
        MorphSandboxBrowser.shared.setVirtualComputerVisible(false)
        MorphSandboxBrowser.shared.clearPreview()

        let model = NotchModel()
        let controller = MorphController(model: model)
        defer {
            model.agentRunner.clear()
            MorphSandboxBrowser.shared.setVirtualComputerVisible(false)
            MorphSandboxBrowser.shared.clearPreview()
            controller.teardown()
        }

        model.agentRunner.backendState = .ready(
            backendName: "Muse",
            modelDisplayName: "Muse Glimmer",
            baseURL: MuseBackend.defaultBaseURL.absoluteString
        )
        controller.presentAgentPopup()

        _ = model.agentRunner.submit(goal: "Check calendar")
        model.agentRunner.cancel()
        model.agentRunner.steps = []
        model.agentRunner.finalAnswer = nil
        model.agentRunner.errorMessage = "Request timed out."

        XCTAssertFalse(model.isAgentPopupIdle)
        XCTAssertEqual(controller.currentAgentPopupHeight, MorphController.agentPopupErrorCompactHeight)
        XCTAssertLessThan(controller.currentAgentPopupHeight, MorphController.agentPopupExpandedHeight)

        model.agentRunner.retryLastGoal()
        XCTAssertNil(model.agentRunner.errorMessage)
        XCTAssertTrue(model.agentRunner.isRunning)
        XCTAssertEqual(model.agentRunner.currentPhaseLabel, "Thinking")
        XCTAssertFalse(model.isAgentPopupIdle)
        XCTAssertFalse(controller.hasVirtualComputerPreview)
        XCTAssertEqual(
            controller.currentAgentPopupHeight,
            MorphController.agentPopupCompactHeight + MorphController.agentPopupDirectRunningHeight
        )
    }

    func testHostingViewDisablesWindowResizingAndPanelFrameStaysStableDuringSteps() {
        MorphSandboxBrowser.shared.setVirtualComputerVisible(false)
        MorphSandboxBrowser.shared.clearPreview()

        let model = NotchModel()
        let controller = MorphController(model: model)
        defer {
            model.agentRunner.clear()
            MorphSandboxBrowser.shared.setVirtualComputerVisible(false)
            MorphSandboxBrowser.shared.clearPreview()
            controller.teardown()
        }

        XCTAssertEqual(controller.hostingView.sizingOptions, [])

        model.agentRunner.backendState = .ready(
            backendName: "Muse",
            modelDisplayName: "Muse Glimmer",
            baseURL: MuseBackend.defaultBaseURL.absoluteString
        )
        controller.presentAgentPopup()
        let initialTop = controller.panel.frame.maxY

        model.agentRunner.taskExecutionMode = .virtualComputer
        model.agentRunner.isRunning = true
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
        let runningFrame = controller.panel.frame
        XCTAssertEqual(runningFrame.maxY, initialTop, accuracy: 0.5)
        XCTAssertEqual(runningFrame.height, MorphController.agentPopupBrowserExpandedHeight, accuracy: 0.5)

        for i in 1...4 {
            model.agentRunner.steps.append(
                AgentStepReceipt(stepNumber: i, toolName: "noca_click", argumentsSummary: "item_\(i)", status: .succeeded)
            )
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.02))
            XCTAssertEqual(controller.panel.frame, runningFrame)
        }
    }

    func testEscapeStopsRunningTaskThenSecondEscapeDismisses() {
        let model = NotchModel()
        let controller = MorphController(model: model)
        defer {
            ShortcutManager.shared.removeMonitors()
            model.agentRunner.clear()
            controller.teardown()
        }

        ShortcutManager.shared.configure(model: model, controller: controller)
        controller.presentAgentPopup()
        model.agentRunner.taskExecutionMode = .virtualComputer
        model.agentRunner.isRunning = true

        let esc = makeKeyEvent(keyCode: UInt16(kVK_Escape), modifiers: [], characters: "\u{1B}")

        // First Esc stops the running task without dismissing the panel
        XCTAssertTrue(ShortcutManager.shared.handleLocalKeyDown(esc, keyWindow: controller.panel))
        XCTAssertFalse(model.agentRunner.isRunning)
        XCTAssertTrue(controller.isAgentPopupOpen)

        // Second Esc dismisses the panel (when no steps/answer/preview remain)
        XCTAssertTrue(ShortcutManager.shared.handleLocalKeyDown(esc, keyWindow: controller.panel))
        XCTAssertFalse(controller.isAgentPopupOpen)
    }

    func testEscapeCollapsesCompletedAnswerAndVirtualComputerToDynamicIslandAlone() {
        MorphSandboxBrowser.shared.setVirtualComputerVisible(false)
        MorphSandboxBrowser.shared.clearPreview()

        let model = NotchModel()
        let controller = MorphController(model: model)
        defer {
            ShortcutManager.shared.removeMonitors()
            MorphSandboxBrowser.shared.setVirtualComputerVisible(false)
            MorphSandboxBrowser.shared.clearPreview()
            model.agentRunner.clear()
            controller.teardown()
        }

        ShortcutManager.shared.configure(model: model, controller: controller)
        controller.presentAgentPopup()

        model.agentRunner.steps = [
            AgentStepReceipt(stepNumber: 1, toolName: "noca_open", argumentsSummary: "https://calendar.google.com", status: .succeeded)
        ]
        model.agentRunner.finalAnswer = "Your Google Calendar is open."
        XCTAssertFalse(model.isAgentPopupIdle)
        XCTAssertGreaterThan(controller.currentAgentPopupHeight, MorphController.agentPopupCompactHeight)

        let esc = makeKeyEvent(keyCode: UInt16(kVK_Escape), modifiers: [], characters: "\u{1B}")

        // First Esc clears the answer and Virtual Computer preview back to Dynamic Island alone (44pt)
        XCTAssertTrue(ShortcutManager.shared.handleLocalKeyDown(esc, keyWindow: controller.panel))
        XCTAssertTrue(controller.isAgentPopupOpen)
        XCTAssertTrue(model.isAgentPopupIdle)
        XCTAssertFalse(controller.hasVirtualComputerPreview)
        XCTAssertEqual(controller.currentAgentPopupHeight, MorphController.agentPopupCompactHeight)

        // Second Esc dismisses the Dynamic Island
        XCTAssertTrue(ShortcutManager.shared.handleLocalKeyDown(esc, keyWindow: controller.panel))
        XCTAssertFalse(controller.isAgentPopupOpen)
    }

    func testNotificationActionsAndAuthorizationHelpersAreSafeInTestEnvironment() {
        MorphNotificationManager.shared.refreshAuthorizationStatus()
        MorphNotificationManager.shared.requestAuthorization()
        MorphNotificationManager.shared.sendTestNotification()
        MorphNotificationManager.shared.openSystemNotificationSettings()

        let model = NotchModel()
        let controller = MorphController(model: model)
        defer {
            MorphSandboxBrowser.shared.setVirtualComputerVisible(false)
            controller.teardown()
        }

        controller.dismissAgentPopup(restorePreviousApp: false)
        XCTAssertFalse(controller.isAgentPopupOpen)

        MorphNotificationManager.shared.onNotificationAction?(
            MorphNotificationManager.viewResultActionIdentifier,
            false
        )
        XCTAssertTrue(controller.isAgentPopupOpen)

        controller.dismissAgentPopup(restorePreviousApp: false)
        MorphNotificationManager.shared.onNotificationAction?(
            MorphNotificationManager.openVirtualComputerActionIdentifier,
            false
        )
        XCTAssertTrue(MorphSandboxBrowser.shared.isVirtualComputerVisible)
        XCTAssertFalse(controller.isAgentPopupOpen)
    }

    func testBackgroundCompletionDeliversTopRightBannerAndTestNotificationWorks() {
        let visible = NSRect(x: 0, y: 0, width: 1512, height: 944)
        let bannerFrame = MorphNotificationManager.bannerFrame(forVisible: visible)
        XCTAssertEqual(bannerFrame.maxX, visible.maxX - 16, accuracy: 0.5)
        XCTAssertEqual(bannerFrame.maxY, visible.maxY - 16, accuracy: 0.5)
        XCTAssertEqual(bannerFrame.width, MorphNotificationManager.bannerWidth, accuracy: 0.5)
        XCTAssertEqual(bannerFrame.height, MorphNotificationManager.bannerHeight, accuracy: 0.5)

        MorphNotificationManager.shared.dismissFloatingBanner()
        MorphNotificationManager.shared.sendTestNotification()
        XCTAssertTrue(MorphNotificationManager.shared.isFloatingBannerPresented)
        XCTAssertEqual(MorphNotificationManager.shared.lastDeliveredNotificationTitle, "Morph — Task Completed")
        XCTAssertEqual(
            MorphNotificationManager.shared.lastDeliveredNotificationBody,
            "Your task has been completed. Click to view in Morph."
        )
        MorphNotificationManager.shared.dismissFloatingBanner()
        XCTAssertFalse(MorphNotificationManager.shared.isFloatingBannerPresented)

        let model = NotchModel()
        model.autoHideOnSubmit = true
        let controller = MorphController(model: model)
        defer {
            MorphNotificationManager.shared.dismissFloatingBanner()
            model.agentRunner.clear()
            controller.teardown()
        }

        controller.presentAgentPopup()
        model.agentRunner.taskExecutionMode = .virtualComputer
        model.agentRunner.isRunning = true
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.03))
        XCTAssertFalse(controller.isAgentPopupOpen)

        model.agentRunner.finalAnswer = "Sent the summary email."
        model.agentRunner.isRunning = false
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.03))

        XCTAssertTrue(model.hasUnreadCompletion)
        XCTAssertTrue(MorphNotificationManager.shared.isFloatingBannerPresented)
        XCTAssertEqual(MorphNotificationManager.shared.lastDeliveredNotificationTitle, "Morph — Task Completed")
        XCTAssertTrue(
            MorphNotificationManager.shared.lastDeliveredNotificationBody?.contains("Sent the summary email.") ?? false
        )
    }

    func testExpandingVirtualComputerHidesDynamicIslandAndClosingRestoresIt() async {
        MorphSandboxBrowser.shared.setVirtualComputerVisible(false)
        MorphSandboxBrowser.shared.clearPreview()

        let model = NotchModel()
        let controller = MorphController(model: model)
        defer {
            MorphSandboxBrowser.shared.setVirtualComputerVisible(false)
            MorphSandboxBrowser.shared.clearPreview()
            controller.teardown()
        }

        controller.presentAgentPopup()
        XCTAssertTrue(controller.isAgentPopupOpen)
        XCTAssertTrue(model.isBrowserPreviewExpanded)

        MorphSandboxBrowser.shared.setVirtualComputerVisible(true)
        try? await Task.sleep(nanoseconds: 30_000_000)
        XCTAssertTrue(MorphSandboxBrowser.shared.isVirtualComputerVisible)
        XCTAssertFalse(controller.isAgentPopupOpen)

        MorphSandboxBrowser.shared.setVirtualComputerVisible(false)
        try? await Task.sleep(nanoseconds: 30_000_000)
        XCTAssertFalse(MorphSandboxBrowser.shared.isVirtualComputerVisible)
        XCTAssertTrue(controller.isAgentPopupOpen)
        XCTAssertTrue(model.isBrowserPreviewExpanded)

        // If Dynamic Island was closed before opening Virtual Computer, closing Virtual Computer keeps it closed.
        controller.dismissAgentPopup(restorePreviousApp: false)
        XCTAssertFalse(controller.isAgentPopupOpen)
        MorphSandboxBrowser.shared.setVirtualComputerVisible(true)
        try? await Task.sleep(nanoseconds: 30_000_000)
        MorphSandboxBrowser.shared.setVirtualComputerVisible(false)
        try? await Task.sleep(nanoseconds: 30_000_000)
        XCTAssertFalse(controller.isAgentPopupOpen)
    }

    func testFullUIFlowAndCaptureVerificationArtifacts() async throws {
        MorphSandboxBrowser.shared.setVirtualComputerVisible(false)
        MorphSandboxBrowser.shared.clearPreview()

        let model = NotchModel()
        let controller = MorphController(model: model)
        defer {
            ShortcutManager.shared.removeMonitors()
            MorphNotificationManager.shared.dismissFloatingBanner()
            MorphSandboxBrowser.shared.setVirtualComputerVisible(false)
            MorphSandboxBrowser.shared.clearPreview()
            model.agentRunner.clear()
            controller.teardown()
        }

        ShortcutManager.shared.configure(model: model, controller: controller)
        controller.presentAgentPopup()

        let captureDir = ProcessInfo.processInfo.environment["MORPH_UI_CAPTURE_DIR"]
        func saveSnapshot<V: View>(_ view: V, size: CGSize, name: String) {
            guard let dir = captureDir, !dir.isEmpty else { return }
            let dirURL = URL(fileURLWithPath: dir, isDirectory: true)
            try? FileManager.default.createDirectory(at: dirURL, withIntermediateDirectories: true)
            if let data = MorphSnapshotRenderer.renderPNG(view, size: size, colorScheme: .dark) {
                try? data.write(to: dirURL.appendingPathComponent(name))
            }
        }

        // 1. Idle Dynamic Island (44pt, only forward + settings buttons)
        XCTAssertTrue(controller.isAgentPopupOpen)
        XCTAssertEqual(controller.currentAgentPopupHeight, MorphController.agentPopupCompactHeight)
        saveSnapshot(
            controller.hostingView.rootView,
            size: CGSize(width: MorphController.agentPopupWidth, height: controller.currentAgentPopupHeight),
            name: "01_idle_dynamic_island.png"
        )

        // 2. Running task with Virtual Computer underneath same Dynamic Island (rock-solid 304pt)
        model.agentRunner.taskExecutionMode = .virtualComputer
        model.agentRunner.isRunning = true
        let initialTop = controller.panel.frame.maxY
        try? await Task.sleep(nanoseconds: 30_000_000)
        XCTAssertEqual(controller.panel.frame.height, MorphController.agentPopupBrowserExpandedHeight, accuracy: 0.5)
        XCTAssertEqual(controller.panel.frame.maxY, initialTop, accuracy: 0.5)
        saveSnapshot(
            controller.hostingView.rootView,
            size: CGSize(width: MorphController.agentPopupWidth, height: controller.currentAgentPopupHeight),
            name: "02_running_with_virtual_computer.png"
        )

        // 3. Background completion notification (top-right Liquid Glass banner)
        controller.dismissAgentPopup(restorePreviousApp: false)
        model.agentRunner.finalAnswer = "Your Google Calendar is open — 2 all-day events this week (Thu Dec 31: New Year's Eve, Fri Jan 1: New Year's Day)."
        model.agentRunner.isRunning = false
        try? await Task.sleep(nanoseconds: 30_000_000)
        XCTAssertTrue(MorphNotificationManager.shared.isFloatingBannerPresented)
        XCTAssertEqual(MorphNotificationManager.shared.lastDeliveredNotificationTitle, "Morph — Task Completed")
        let bannerView = MorphNotificationBannerView(
            title: MorphNotificationManager.shared.lastDeliveredNotificationTitle ?? "Morph — Task Completed",
            body: MorphNotificationManager.shared.lastDeliveredNotificationBody ?? ""
        )
        saveSnapshot(
            bannerView,
            size: CGSize(width: MorphNotificationManager.bannerWidth, height: MorphNotificationManager.bannerHeight),
            name: "03_notification_banner.png"
        )

        // 4. Clicking notification opens completed answer + Virtual Computer
        MorphNotificationManager.shared.onNotificationActivated?(false)
        XCTAssertTrue(controller.isAgentPopupOpen)
        saveSnapshot(
            controller.hostingView.rootView,
            size: CGSize(width: MorphController.agentPopupWidth, height: controller.currentAgentPopupHeight),
            name: "04_completed_answer_and_preview.png"
        )

        // 5. Expanding Virtual Computer hides Dynamic Island; closing restores it
        MorphSandboxBrowser.shared.setVirtualComputerVisible(true)
        try? await Task.sleep(nanoseconds: 30_000_000)
        XCTAssertFalse(controller.isAgentPopupOpen)
        MorphSandboxBrowser.shared.setVirtualComputerVisible(false)
        try? await Task.sleep(nanoseconds: 30_000_000)
        XCTAssertTrue(controller.isAgentPopupOpen)

        // 6. Pressing ESC collapses back to Dynamic Island alone; second ESC dismisses
        let esc = makeKeyEvent(keyCode: UInt16(kVK_Escape), modifiers: [], characters: "\u{1B}")
        XCTAssertTrue(ShortcutManager.shared.handleLocalKeyDown(esc, keyWindow: controller.panel))
        XCTAssertTrue(controller.isAgentPopupOpen)
        XCTAssertTrue(model.isAgentPopupIdle)
        XCTAssertFalse(controller.hasVirtualComputerPreview)
        XCTAssertEqual(controller.currentAgentPopupHeight, MorphController.agentPopupCompactHeight)
        saveSnapshot(
            controller.hostingView.rootView,
            size: CGSize(width: MorphController.agentPopupWidth, height: controller.currentAgentPopupHeight),
            name: "05_after_esc_dynamic_island_alone.png"
        )

        XCTAssertTrue(ShortcutManager.shared.handleLocalKeyDown(esc, keyWindow: controller.panel))
        XCTAssertFalse(controller.isAgentPopupOpen)
    }

    // MARK: - Task Classification & Direct-Answer Routing

    func testTaskClassifierRoutesTechnicalAndDirectQueriesToDirectAnswer() {
        let directQueries = [
            "What is the time complexity of quicksort?",
            "Explain how Swift actors prevent data races",
            "Write a Python function to parse JSONL",
            "Compare REST vs GraphQL",
            "Run git status in my repo",
            "Remember that my local API port is 8080",
            "Draft a technical RFC for caching",
            "Summarize the CAP theorem"
        ]
        for query in directQueries {
            XCTAssertEqual(
                TaskClassifier.classify(goal: query),
                .directAnswer,
                "Expected directAnswer for: \(query)"
            )
        }
    }

    func testTaskClassifierRoutesWebAndVirtualComputerQueriesToVirtualComputer() {
        let virtualComputerQueries = [
            "Open https://example.com and summarize it",
            "Open the virtual computer",
            "Navigate to localhost:3000",
            "Fill out the form on example.org",
            "Browse github.com/apple/swift"
        ]
        for query in virtualComputerQueries {
            XCTAssertEqual(
                TaskClassifier.classify(goal: query),
                .virtualComputer,
                "Expected virtualComputer for: \(query)"
            )
        }

        let backgroundQueries = [
            "Check my Gmail inbox",
            "Research top AI news today",
            "Summarize https://example.com",
            "Search the web for Swift 6 concurrency changes"
        ]
        for query in backgroundQueries {
            XCTAssertEqual(
                TaskClassifier.classify(goal: query),
                .backgroundVirtualComputer,
                "Expected backgroundVirtualComputer for: \(query)"
            )
        }
    }

    func testDirectAnswerRunHidesVirtualComputerUnlessEscalated() {
        MorphSandboxBrowser.shared.setVirtualComputerVisible(false)
        MorphSandboxBrowser.shared.clearPreview()

        let model = NotchModel()
        let controller = MorphController(model: model)
        defer {
            model.agentRunner.clear()
            MorphSandboxBrowser.shared.setVirtualComputerVisible(false)
            MorphSandboxBrowser.shared.clearPreview()
            controller.teardown()
        }

        model.agentRunner.backendState = .ready(
            backendName: "Muse",
            modelDisplayName: "Muse Glimmer",
            baseURL: MuseBackend.defaultBaseURL.absoluteString
        )
        controller.presentAgentPopup()

        _ = model.agentRunner.submit(goal: "Check my Gmail inbox")
        XCTAssertEqual(model.agentRunner.taskExecutionMode, .backgroundVirtualComputer)
        XCTAssertFalse(controller.hasVirtualComputerPreview)
        XCTAssertTrue(model.shouldShowDirectAnswerRunningRow)
        XCTAssertEqual(
            controller.currentAgentPopupHeight,
            MorphController.agentPopupCompactHeight + MorphController.agentPopupDirectRunningHeight
        )

        // Background noca_open steps must NOT pop up the Virtual Computer UI unless sign-in is required
        model.agentRunner.steps.append(
            AgentStepReceipt(stepNumber: 1, toolName: "noca_open", argumentsSummary: "https://mail.google.com", status: .succeeded)
        )
        XCTAssertFalse(controller.hasVirtualComputerPreview)

        // Once finished, only the notch + Answer are shown (no Virtual Computer card)
        model.agentRunner.finalAnswer = "You have 1 new security alert email."
        model.agentRunner.isRunning = false
        XCTAssertFalse(controller.hasVirtualComputerPreview)
        XCTAssertFalse(model.shouldShowDirectAnswerRunningRow)

        // If sign-in IS required, Virtual Computer UI appears so the user can authenticate
        model.agentRunner.isAwaitingSignIn = true
        XCTAssertTrue(controller.hasVirtualComputerPreview)
    }

    func testPhaseLabelsAndSystemPromptReflectTaskExecutionMode() {
        XCTAssertEqual(AgentRunner.phaseLabel(forToolName: "run_shell"), "Running Command")
        XCTAssertEqual(AgentRunner.phaseLabel(forToolName: "brain_recall"), "Searching Memory")
        XCTAssertEqual(AgentRunner.phaseLabel(forToolName: "brain_remember"), "Updating Memory")
        XCTAssertEqual(AgentRunner.phaseLabel(forToolName: "read_screen_vision"), "Verifying")
        XCTAssertEqual(AgentRunner.phaseLabel(forToolName: "noca_open"), "Using Virtual Computer")

        let prompt = AgentRunner.systemPrompt(allowUserDesktop: false)
        XCTAssertTrue(prompt.contains("Direct Answer tasks"))
        XCTAssertTrue(prompt.contains("Answer section"))
        XCTAssertTrue(prompt.contains("Virtual Computer tools remain available"))
    }

    // MARK: - Profile & Multi-Account Sign-In

    func testProfileStoreSupportsMultiAccountSignInAndDirectBrowserUpdate() {
        let store = MorphProfileStore(loadPersisted: false)
        defer { store.resetForTesting() }

        XCTAssertFalse(store.hasSignedInAccount)
        XCTAssertNil(store.activeAccount)

        // Invalid email rejected cleanly
        XCTAssertNil(store.beginBrowserSignIn(email: "not-an-email", openBrowser: false))
        XCTAssertNotNil(store.lastErrorMessage)

        // Sign in first account
        let first = store.beginBrowserSignIn(email: "User.One@Gmail.com", openBrowser: false)
        XCTAssertNotNil(first)
        XCTAssertEqual(first?.email, "user.one@gmail.com")
        XCTAssertEqual(first?.isSignedIn, false)
        XCTAssertTrue(store.isSigningInInBrowser)

        // Browser completes sign-in -> updates Morph directly
        let completedFirst = store.completePendingBrowserSignIn(
            detectedEmail: "user.one@gmail.com",
            detectedDisplayName: "User One"
        )
        XCTAssertEqual(completedFirst?.isSignedIn, true)
        XCTAssertEqual(completedFirst?.displayName, "User One")
        XCTAssertFalse(store.isSigningInInBrowser)
        XCTAssertTrue(store.hasSignedInAccount)
        XCTAssertEqual(store.activeAccount?.email, "user.one@gmail.com")

        // Add second account (multi-account support)
        let second = store.beginBrowserSignIn(email: "work@outlook.com", openBrowser: false)
        XCTAssertNotNil(second)
        XCTAssertEqual(store.accounts.count, 2)
        let completedSecond = store.completePendingBrowserSignIn(detectedEmail: "work@outlook.com")
        XCTAssertEqual(completedSecond?.isSignedIn, true)
        XCTAssertEqual(store.activeAccount?.email, "work@outlook.com")

        // Switch active account, sign out, and remove
        if let firstID = first?.id {
            store.setActiveAccount(firstID)
            XCTAssertEqual(store.activeAccount?.id, firstID)

            store.signOutAccount(firstID)
            XCTAssertEqual(store.accounts.first(where: { $0.id == firstID })?.isSignedIn, false)

            store.removeAccount(firstID)
            XCTAssertEqual(store.accounts.count, 1)
            XCTAssertEqual(store.activeAccount?.email, "work@outlook.com")
        }

        // Provider URLs route appropriately
        XCTAssertEqual(
            MorphProfileStore.signInURL(forEmail: "a@gmail.com").host,
            "accounts.google.com"
        )
        XCTAssertEqual(
            MorphProfileStore.signInURL(forEmail: "a@outlook.com").host,
            "login.live.com"
        )
        XCTAssertEqual(
            MorphProfileStore.inboxURL(forEmail: "a@gmail.com").host,
            "mail.google.com"
        )
    }

    func testGoogleSignInFlowAndMultiAccountDeduplication() {
        let store = MorphProfileStore(loadPersisted: false)
        defer { store.resetForTesting() }

        XCTAssertEqual(
            MorphProfileStore.googleSignInURL(addingAnotherAccount: false).path,
            "/ServiceLogin"
        )
        XCTAssertEqual(
            MorphProfileStore.googleSignInURL(addingAnotherAccount: true).path,
            "/AddSession"
        )

        // First Google Sign-In without pre-typing an email
        let pending1 = store.beginGoogleBrowserSignIn(openBrowser: false)
        XCTAssertEqual(pending1.email, "Google Account")
        XCTAssertFalse(pending1.isSignedIn)
        XCTAssertTrue(store.isSigningInInBrowser)

        let signed1 = store.completePendingBrowserSignIn(
            detectedEmail: "aaron@gmail.com",
            detectedDisplayName: "Aaron"
        )
        XCTAssertEqual(signed1?.email, "aaron@gmail.com")
        XCTAssertEqual(signed1?.displayName, "Aaron")
        XCTAssertEqual(signed1?.isSignedIn, true)

        // Adding a second Google account resolves cleanly; re-authenticating same email deduplicates
        _ = store.beginGoogleBrowserSignIn(openBrowser: false)
        let deduped = store.completePendingBrowserSignIn(
            detectedEmail: "aaron@gmail.com",
            detectedDisplayName: "Aaron Nguyen"
        )
        XCTAssertEqual(store.accounts.count, 1)
        XCTAssertEqual(deduped?.displayName, "Aaron Nguyen")

        // Adding a distinct second Google account keeps both accounts
        _ = store.beginGoogleBrowserSignIn(openBrowser: false)
        let signed2 = store.completePendingBrowserSignIn(
            detectedEmail: "work@gmail.com",
            detectedDisplayName: "Work"
        )
        XCTAssertEqual(store.accounts.count, 2)
        XCTAssertEqual(signed2?.email, "work@gmail.com")
        XCTAssertEqual(store.activeAccount?.email, "work@gmail.com")
    }

    func testSupabaseBackendAndOAuthCallbackSyncProfileDirectly() async {
        let config = MorphSupabaseConfig(
            url: URL(string: "https://demo-project.supabase.co")!,
            anonKey: "anon-test-key"
        )
        var capturedPaths: [String] = []
        let backend = MorphSupabaseBackend(config: config) { request in
            let path = request.url?.path ?? ""
            await MainActor.run {
                capturedPaths.append(path)
            }
            let http = HTTPURLResponse(
                url: request.url!,
                statusCode: 200,
                httpVersion: nil,
                headerFields: ["Content-Type": "application/json"]
            )!
            if path.hasSuffix("/auth/v1/user") {
                let body = """
                {"id":"user-123","email":"aaron@gmail.com","user_metadata":{"full_name":"Aaron Nguyen"}}
                """
                return (Data(body.utf8), http)
            }
            if path.hasSuffix("/rest/v1/morph_google_accounts") {
                let body = """
                [{"user_id":"user-123","email":"aaron@gmail.com","display_name":"Aaron Nguyen","is_active":true}]
                """
                return (Data(body.utf8), http)
            }
            return (Data("{}".utf8), http)
        }

        let authURL = backend.googleAuthorizeURL(
            redirectTo: URL(string: "http://127.0.0.1:54321/auth/callback")!
        )
        XCTAssertEqual(authURL?.host, "demo-project.supabase.co")
        XCTAssertTrue(authURL?.absoluteString.contains("provider=google") == true)

        let payload = MorphLoopbackCallbackServer.parsePayload(
            fromPathAndQuery: "/auth/fragment?access_token=tok_abc&refresh_token=ref_xyz"
        )
        XCTAssertEqual(payload.accessToken, "tok_abc")
        XCTAssertEqual(payload.refreshToken, "ref_xyz")

        let store = MorphProfileStore(loadPersisted: false, supabaseBackend: backend)
        defer { store.resetForTesting() }

        _ = store.beginGoogleBrowserSignIn(openBrowser: false)
        await store.handleOAuthCallback(payload)

        XCTAssertEqual(store.accounts.count, 1)
        XCTAssertEqual(store.activeAccount?.email, "aaron@gmail.com")
        XCTAssertEqual(store.activeAccount?.displayName, "Aaron Nguyen")
        XCTAssertEqual(store.activeAccount?.isSignedIn, true)
        XCTAssertEqual(store.supabaseSession?.userID, "user-123")
        XCTAssertTrue(capturedPaths.contains("/auth/v1/user"))
        XCTAssertTrue(capturedPaths.contains("/rest/v1/morph_google_accounts"))
    }

    func testDirectGooglePKCEAndUnconfiguredGuard() {
        let pkce = MorphSupabaseBackend.generatePKCE()
        XCTAssertFalse(pkce.verifier.isEmpty)
        XCTAssertFalse(pkce.challenge.isEmpty)
        XCTAssertNotEqual(pkce.verifier, pkce.challenge)

        let directConfig = MorphSupabaseConfig(
            url: nil,
            anonKey: "",
            googleClientID: "test-client-id.apps.googleusercontent.com"
        )
        XCTAssertTrue(directConfig.isAnyAuthConfigured)
        let directBackend = MorphSupabaseBackend(config: directConfig)
        let googleAuthURL = directBackend.directGoogleAuthorizeURL(
            redirectTo: URL(string: "http://127.0.0.1:54321/auth/callback")!,
            codeChallenge: pkce.challenge
        )
        XCTAssertEqual(googleAuthURL?.host, "accounts.google.com")
        XCTAssertEqual(googleAuthURL?.path, "/o/oauth2/v2/auth")
        XCTAssertTrue(googleAuthURL?.absoluteString.contains("prompt=select_account") == true)
        XCTAssertTrue(googleAuthURL?.absoluteString.contains("code_challenge_method=S256") == true)

        let codePayload = MorphLoopbackCallbackServer.parsePayload(
            fromPathAndQuery: "/auth/callback?code=4/abc123"
        )
        XCTAssertEqual(codePayload.code, "4/abc123")

        let unconfiguredBackend = MorphSupabaseBackend(
            config: MorphSupabaseConfig(url: nil, anonKey: "")
        )
        let store = MorphProfileStore(loadPersisted: false, supabaseBackend: unconfiguredBackend)
        defer { store.resetForTesting() }
        XCTAssertFalse(store.isCloudAuthConfigured)
        _ = store.beginGoogleBrowserSignIn(openBrowser: true)
        XCTAssertNotNil(store.lastErrorMessage)
        XCTAssertFalse(store.isSigningInInBrowser)
    }

    func testTwoEmailAccountsSwitchCalendarURLsIsolatedBrowserSessionsAndAgentRunner() async {
        let store = MorphProfileStore.shared
        store.resetForTesting()
        defer { store.resetForTesting() }

        // Connect two distinct Gmail accounts
        _ = store.beginGoogleBrowserSignIn(openBrowser: false)
        let email1 = store.completePendingBrowserSignIn(
            detectedEmail: "email1@gmail.com",
            detectedDisplayName: "Email One"
        )!

        _ = store.beginGoogleBrowserSignIn(openBrowser: false)
        let email2 = store.completePendingBrowserSignIn(
            detectedEmail: "email2@gmail.com",
            detectedDisplayName: "Email Two"
        )!

        XCTAssertEqual(store.accounts.count, 2)
        XCTAssertEqual(store.activeAccount?.id, email2.id)

        // Switching active account to email1 routes calendar & mail to email1
        store.setActiveAccount(email1.id)
        XCTAssertEqual(store.resolveAccount(forGoal: "Open my calendar")?.email, "email1@gmail.com")
        XCTAssertEqual(
            MorphProfileStore.applyActiveGoogleAccountIfNeeded(
                to: "https://calendar.google.com",
                accountID: email1.id,
                store: store
            ),
            "https://calendar.google.com?authuser=email1@gmail.com"
        )

        // Switching active account to email2 routes calendar & mail to email2
        store.setActiveAccount(email2.id)
        XCTAssertEqual(store.resolveAccount(forGoal: "Open my calendar")?.email, "email2@gmail.com")
        XCTAssertEqual(
            MorphProfileStore.applyActiveGoogleAccountIfNeeded(
                to: "https://calendar.google.com",
                accountID: email2.id,
                store: store
            ),
            "https://calendar.google.com?authuser=email2@gmail.com"
        )

        // Explicitly naming email1 in a prompt overrides active email2
        XCTAssertEqual(
            store.resolveAccount(forGoal: "Check calendar for email1@gmail.com")?.email,
            "email1@gmail.com"
        )

        // Per-account isolated browser sessions
        let browser = MorphSandboxBrowser()
        browser.setActiveAccount(email1.id)
        let session1 = browser.activeSession
        _ = await browser.loadHTML("<html><title>Calendar One</title><body>Email 1</body></html>")
        XCTAssertEqual(browser.currentTitle, "Calendar One")

        browser.setActiveAccount(email2.id)
        let session2 = browser.activeSession
        XCTAssertTrue(session1 !== session2)
        XCTAssertNotEqual(browser.currentTitle, "Calendar One")

        // AgentRunner conducts task on the selected active account
        store.setActiveAccount(email1.id)
        var capturedUserMessage: String?
        let backend = MuseBackend(
            baseURL: URL(string: "http://127.0.0.1:10100/inference")!,
            defaultModel: "muse-local",
            transport: { request in
                if let body = request.httpBody,
                   let json = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
                   let msgs = json["messages"] as? [[String: Any]],
                   let firstUser = msgs.first(where: { ($0["role"] as? String) == "user" }) {
                    let content = firstUser["content"] as? String
                    await MainActor.run {
                        capturedUserMessage = content
                    }
                }
                let reply = #"{"id":"m1","model":"muse-local","content":[{"type":"text","text":"Checked email1 calendar."}],"stop_reason":"end_turn"}"#
                let http = HTTPURLResponse(
                    url: request.url!,
                    statusCode: 200,
                    httpVersion: nil,
                    headerFields: ["Content-Type": "application/json"]
                )!
                return (Data(reply.utf8), http)
            }
        )
        let runner = AgentRunner(backend: backend)
        runner.selectedModel = "muse-local"
        await runner.submit(goal: "Check my calendar").value
        XCTAssertTrue(capturedUserMessage?.contains("[Active Google account: email1@gmail.com") == true)
    }

    func testGoogleWorkspaceClientAndProviderTokenCaptureAvoidVirtualComputerSignIn() async throws {
        let config = MorphSupabaseConfig(
            url: URL(string: "https://demo-project.supabase.co")!,
            anonKey: "anon-test-key"
        )
        let backend = MorphSupabaseBackend(config: config) { request in
            let path = request.url?.path ?? ""
            let http = HTTPURLResponse(
                url: request.url!,
                statusCode: 200,
                httpVersion: nil,
                headerFields: ["Content-Type": "application/json"]
            )!
            if path.hasSuffix("/auth/v1/user") {
                return (Data(#"{"id":"u1","email":"minaaron.nguyen@gmail.com","user_metadata":{"full_name":"Aaron"}}"#.utf8), http)
            }
            return (Data("[]".utf8), http)
        }

        let authURL = backend.googleAuthorizeURL(
            redirectTo: URL(string: "http://127.0.0.1:54321/auth/callback")!
        )
        XCTAssertTrue(authURL?.absoluteString.contains("calendar.readonly") == true)
        XCTAssertTrue(authURL?.absoluteString.contains("gmail.readonly") == true)
        XCTAssertTrue(authURL?.absoluteString.contains("access_type=offline") == true)

        let payload = MorphLoopbackCallbackServer.parsePayload(
            fromPathAndQuery: "/auth/fragment?access_token=supa_tok&provider_token=goog_tok_123&provider_refresh_token=goog_ref_456"
        )
        XCTAssertEqual(payload.providerToken, "goog_tok_123")
        XCTAssertEqual(payload.providerRefreshToken, "goog_ref_456")

        let store = MorphProfileStore(loadPersisted: false, supabaseBackend: backend)
        defer { store.resetForTesting() }
        _ = store.beginGoogleBrowserSignIn(openBrowser: false)
        await store.handleOAuthCallback(payload)

        XCTAssertEqual(store.activeAccount?.email, "minaaron.nguyen@gmail.com")
        XCTAssertEqual(store.activeAccount?.googleAccessToken, "goog_tok_123")
        XCTAssertEqual(store.activeAccount?.googleRefreshToken, "goog_ref_456")

        let workspaceClient = MorphGoogleWorkspaceClient { request in
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer goog_tok_123")
            let http = HTTPURLResponse(
                url: request.url!,
                statusCode: 200,
                httpVersion: nil,
                headerFields: ["Content-Type": "application/json"]
            )!
            if request.url?.host == "www.googleapis.com" {
                let calBody = #"{"items":[{"summary":"Team Sync","start":{"dateTime":"2027-01-01T11:00:00-07:00"}}]}"#
                return (Data(calBody.utf8), http)
            }
            if request.url?.path.hasSuffix("/messages") == true {
                return (Data(#"{"messages":[{"id":"msg1"}]}"#.utf8), http)
            }
            let msgBody = #"{"snippet":"Security alert","payload":{"headers":[{"name":"Subject","value":"Security alert"},{"name":"From","value":"Google"}]}}"#
            return (Data(msgBody.utf8), http)
        }

        let calOutput = try await workspaceClient.fetchCalendarEvents(accessToken: "goog_tok_123")
        XCTAssertTrue(calOutput.contains("Team Sync"))

        let gmailOutput = try await workspaceClient.fetchGmailMessages(accessToken: "goog_tok_123")
        XCTAssertTrue(gmailOutput.contains("Security alert"))
    }
}
