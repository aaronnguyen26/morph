import XCTest
import SwiftUI
@testable import morph

@MainActor
final class UIAndLifecycleHardeningTests: XCTestCase {

    func testAutoHideOnSubmitSyncsFromDefaults() {
        let suiteName = "com.morph.tests.autohide.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let model = NotchModel()
        XCTAssertFalse(model.autoHideOnSubmit)

        defaults.set(true, forKey: "morph.autoHideOnSubmit")
        model.syncAutoHideOnSubmitFromDefaults(defaults)
        XCTAssertTrue(model.autoHideOnSubmit)

        defaults.set(false, forKey: "morph.autoHideOnSubmit")
        model.syncAutoHideOnSubmitFromDefaults(defaults)
        XCTAssertFalse(model.autoHideOnSubmit)

        _ = ConnectorsSettingsView(agentRunner: model.agentRunner, model: model)
        _ = FluidSettingsView(model: model, agentRunner: model.agentRunner, onBack: {}, onClose: {})
    }

    func testPresentConnectorsSettingsRefreshesAgentRunner() {
        let model = NotchModel()
        let controller = MorphController(model: model)
        let initialRunner = model.agentRunner

        controller.presentConnectorsSettings()
        XCTAssertTrue(controller.settingsHostingView?.rootView.boundAgentRunner === initialRunner)

        model.detachToIdleRunner()
        let nextRunner = model.agentRunner
        XCTAssertFalse(nextRunner === initialRunner)

        controller.presentConnectorsSettings()
        XCTAssertTrue(controller.settingsHostingView?.rootView.boundAgentRunner === nextRunner)
        XCTAssertFalse(controller.settingsHostingView?.rootView.boundAgentRunner === initialRunner)
        controller.settingsWindow?.close()
    }

    func testFrameForAnchorClampsLeftWhenVisibleWidthIsNarrowerThanBar() {
        let visible = NSRect(x: 100, y: 50, width: 300, height: 600)
        let anchor = SpotlightAnchor(x: 20, top: 500)

        let frame = NotchPanel.frame(forAnchor: anchor, visible: visible, width: 460, height: 44)
        XCTAssertGreaterThanOrEqual(frame.minX, visible.minX)
        XCTAssertEqual(frame.minX, visible.minX)
    }

    func testDefaultSpotlightFrameDoesNotOverflowTopOnShortVisibleScreen() {
        let tightVisible = NSRect(x: 0, y: 0, width: 1280, height: 630)
        let tightFrame = NotchPanel.defaultSpotlightFrame(visible: tightVisible, width: 680, height: 622)
        XCTAssertLessThanOrEqual(tightFrame.maxY, tightVisible.maxY)
        XCTAssertGreaterThanOrEqual(tightFrame.minY, tightVisible.minY)

        let shortVisible = NSRect(x: 0, y: 0, width: 1280, height: 500)
        let shortFrame = NotchPanel.defaultSpotlightFrame(visible: shortVisible, width: 680, height: 622)
        XCTAssertLessThanOrEqual(shortFrame.maxY, shortVisible.maxY)
        XCTAssertGreaterThanOrEqual(shortFrame.minY, shortVisible.minY)
    }

    func testDeletingConversationPrunesRunnerAndObserver() {
        let model = NotchModel()
        let conversation = model.conversationStore.appendUserTurn("Prune test")
        model.bindActiveRunner(to: conversation.id)
        let boundRunner = model.agentRunner

        XCTAssertNotNil(model.runnersByConversationID[conversation.id])
        XCTAssertTrue(model.runnerCompletionObserverIDs.contains(conversation.id))

        model.conversationStore.deleteConversation(conversation.id)

        XCTAssertNil(model.runnersByConversationID[conversation.id])
        XCTAssertFalse(model.runnerCompletionObserverIDs.contains(conversation.id))
        XCTAssertFalse(model.agentRunner === boundRunner)
    }

    func testMorphThemeSetModeDoesNotMutateUserDefaultsInTestingEnvironment() {
        let key = "MorphThemeMode"
        let previous = UserDefaults.standard.object(forKey: key)
        UserDefaults.standard.removeObject(forKey: key)
        defer {
            if let previous {
                UserDefaults.standard.set(previous, forKey: key)
            } else {
                UserDefaults.standard.removeObject(forKey: key)
            }
        }

        let theme = MorphTheme()
        XCTAssertEqual(theme.mode, .dark)

        theme.setMode(.light)
        XCTAssertEqual(theme.mode, .light)
        XCTAssertNil(UserDefaults.standard.object(forKey: key))
    }

    func testFrameForAnchorClampsShortAndNarrowVisibleScreen() {
        let visible = NSRect(x: 40, y: 20, width: 320, height: 240)
        let anchor = SpotlightAnchor(x: 10, top: 400)

        let frame = NotchPanel.frame(forAnchor: anchor, visible: visible, width: 680, height: 622)
        XCTAssertGreaterThanOrEqual(frame.minX, visible.minX)
        XCTAssertLessThanOrEqual(frame.maxX, visible.maxX)
        XCTAssertGreaterThanOrEqual(frame.minY, visible.minY)
        XCTAssertLessThanOrEqual(frame.maxY, visible.maxY)
        XCTAssertEqual(frame.width, visible.width)
        XCTAssertEqual(frame.height, visible.height)
    }

    func testAutoHideOnSubmitPersistsWithInjectedDefaults() {
        let suiteName = "com.morph.tests.autohide.persist.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let model = NotchModel(userDefaults: defaults)
        XCTAssertFalse(model.autoHideOnSubmit)

        model.autoHideOnSubmit = true
        XCTAssertTrue(defaults.bool(forKey: "morph.autoHideOnSubmit"))

        let restored = NotchModel(userDefaults: defaults)
        XCTAssertTrue(restored.autoHideOnSubmit)

        defaults.set(false, forKey: "morph.autoHideOnSubmit")
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        XCTAssertFalse(restored.autoHideOnSubmit)
    }

    func testBindActiveRunnerRebindsWithoutDuplicateMappingsOrObserverLeaks() {
        let model = NotchModel()
        let convA = model.conversationStore.appendUserTurn("First")
        _ = model.conversationStore.startNewConversation()
        let convB = model.conversationStore.appendUserTurn("Second")
        let activeRunner = model.agentRunner

        model.bindActiveRunner(to: convA.id)
        XCTAssertTrue(model.runnersByConversationID[convA.id] === activeRunner)
        XCTAssertEqual(model.runnerCompletionObserverIDs, Set([convA.id]))

        model.bindActiveRunner(to: convB.id)
        XCTAssertNil(model.runnersByConversationID[convA.id])
        XCTAssertTrue(model.runnersByConversationID[convB.id] === activeRunner)
        XCTAssertEqual(model.runnerCompletionObserverIDs, Set([convB.id]))

        model.conversationStore.deleteConversation(convA.id)
        XCTAssertTrue(model.agentRunner === activeRunner)
    }

    func testPruneRunnersDoesNotDetachUnboundIdleOrOtherConversationRunner() {
        let model = NotchModel()
        let convA = model.conversationStore.appendUserTurn("Conv A")
        _ = model.runner(for: convA.id)

        model.detachToIdleRunner()
        let idleRunner = model.agentRunner

        model.conversationStore.deleteConversation(convA.id)
        XCTAssertTrue(model.agentRunner === idleRunner)
        XCTAssertNil(model.runnersByConversationID[convA.id])
    }

    func testSwitchingAwayFromRunningRunnerDoesNotTriggerFalseCompletion() {
        let model = NotchModel()
        _ = MorphController(model: model)
        model.isCommandBarPresented = false

        model.agentRunner.isRunning = true
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))

        model.detachToIdleRunner()
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))

        XCTAssertFalse(model.hasUnreadCompletion)
    }

    func testMenuBarManagerTracksSwitchedAgentRunner() {
        let model = NotchModel()
        let controller = MorphController(model: model)
        let menuBar = MenuBarManager(model: model, controller: controller)

        model.detachToIdleRunner()
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))

        model.agentRunner.isRunning = true
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        XCTAssertEqual(menuBar.currentMenu?.items[1].title, "Morph • Working")

        model.agentRunner.isAwaitingSignIn = true
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        XCTAssertEqual(menuBar.currentMenu?.items[1].title, "Morph • Sign In Required")
    }

    func testSpotlightAnchorRejectsNonFiniteValuesAndReadsFromDefaults() {
        let visible = NSRect(x: 0, y: 0, width: 1280, height: 800)
        let expectedDefault = NotchPanel.defaultSpotlightFrame(visible: visible, width: 460, height: 44)
        XCTAssertEqual(
            NotchPanel.frame(forAnchor: SpotlightAnchor(x: .nan, top: 400), visible: visible, width: 460, height: 44),
            expectedDefault
        )
        XCTAssertEqual(
            NotchPanel.frame(forAnchor: SpotlightAnchor(x: 100, top: .infinity), visible: visible, width: 460, height: 44),
            expectedDefault
        )

        let suiteName = "com.morph.tests.anchor.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let model = NotchModel(userDefaults: defaults)
        let validAnchor = SpotlightAnchor(x: 120, top: 640)
        model.setSpotlightAnchor(validAnchor)
        XCTAssertEqual(model.spotlightAnchorValue, validAnchor)

        model.setSpotlightAnchor(SpotlightAnchor(x: .nan, top: 640))
        XCTAssertEqual(model.spotlightAnchorValue, validAnchor)

        model.setSpotlightAnchor(SpotlightAnchor(x: 120, top: .infinity))
        XCTAssertEqual(model.spotlightAnchorValue, validAnchor)

        let restored = NotchModel(userDefaults: defaults)
        XCTAssertEqual(restored.spotlightAnchorValue, validAnchor)

        defaults.set(Data("{\"x\":1e999,\"top\":100}".utf8), forKey: "com.morph.spotlight.anchor")
        let rejected = NotchModel(userDefaults: defaults)
        XCTAssertNil(rejected.spotlightAnchorValue)
    }

    func testHandleRunningTransitionReadsFromTransitioningRunnerAfterSameTurnDetach() {
        let model = NotchModel()
        _ = MorphController(model: model)
        model.isCommandBarPresented = false

        let oldRunner = model.agentRunner
        oldRunner.isRunning = true
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))

        oldRunner.errorMessage = "Transitioning runner failed"
        oldRunner.isRunning = false
        model.detachToIdleRunner()
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))

        XCTAssertTrue(model.hasUnreadCompletion)
        XCTAssertEqual(MorphNotificationManager.shared.lastDeliveredNotificationTitle, "Morph Couldn't Complete")
        XCTAssertEqual(MorphNotificationManager.shared.lastDeliveredNotificationBody?.contains("Transitioning runner failed"), true)
    }

    func testBackgroundConversationRunnerCompletionSetsUnreadAndNotifies() {
        let model = NotchModel()
        _ = MorphController(model: model)
        model.isCommandBarPresented = true

        let conv = model.conversationStore.appendUserTurn("Background goal")
        let bgRunner = model.runner(for: conv.id)
        XCTAssertFalse(bgRunner === model.agentRunner)

        bgRunner.isRunning = true
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))

        bgRunner.finalAnswer = "Background answer ready"
        bgRunner.isRunning = false
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))

        XCTAssertTrue(model.hasUnreadCompletion)
        XCTAssertEqual(MorphNotificationManager.shared.lastDeliveredNotificationTitle, "Morph — Task Completed")
        XCTAssertEqual(MorphNotificationManager.shared.lastDeliveredNotificationBody?.contains("Background answer ready"), true)

        model.hasUnreadCompletion = false
        bgRunner.finalAnswer = nil
        bgRunner.isRunning = true
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))

        bgRunner.errorMessage = "Background task failed"
        bgRunner.isRunning = false
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))

        XCTAssertTrue(model.hasUnreadCompletion)
        XCTAssertEqual(MorphNotificationManager.shared.lastDeliveredNotificationTitle, "Morph Couldn't Complete")
        XCTAssertEqual(MorphNotificationManager.shared.lastDeliveredNotificationBody?.contains("Background task failed"), true)
    }

    func testRecenterSpotlightClearsFullScreenAndPreservesConversationWidth() {
        let model = NotchModel()
        let controller = MorphController(model: model)

        model.islandMode = .conversation
        model.isFullScreenExpanded = true
        controller.recenterSpotlight()

        XCTAssertFalse(model.isFullScreenExpanded)
        if controller.targetScreen() != nil {
            XCTAssertEqual(controller.panel.frame.width, MorphController.agentPopupConversationWidth)
        }
    }

    func testMenuBarManagerTeardownCancelsSubscriptions() {
        let model = NotchModel()
        let controller = MorphController(model: model)
        let menuBar = MenuBarManager(model: model, controller: controller)

        XCTAssertNotNil(menuBar.currentMenu)
        menuBar.teardown()
        XCTAssertNil(menuBar.currentMenu)

        model.agentRunner.isRunning = true
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        XCTAssertNil(menuBar.currentMenu)
    }

    func testDismissToBackgroundResetsDragState() {
        let model = NotchModel()
        let controller = MorphController(model: model)

        controller.panel.beginExternalSpotlightDrag()
        XCTAssertTrue(controller.panel.isDraggingSpotlight)

        controller.panel.dismissToBackground()
        XCTAssertFalse(controller.panel.isDraggingSpotlight)

        controller.panel.endExternalSpotlightDrag()
        XCTAssertFalse(controller.panel.isDraggingSpotlight)

        model.islandMode = .conversation
        controller.recenterSpotlight()
        if controller.targetScreen() != nil {
            XCTAssertEqual(controller.panel.frame.width, MorphController.agentPopupConversationWidth)
        }
    }

    func testResolvedSpotlightFramePreservesLeftEdgeAnchorWhenExpanding() {
        let screenFrame = NSRect(x: 0, y: 0, width: 1440, height: 900)
        let visible = NSRect(x: 0, y: 0, width: 1440, height: 875)
        let leftEdgeAnchor = SpotlightAnchor(x: 0, top: 700)
        let widthDelta = MorphController.agentPopupConversationWidth - MorphController.agentPopupWidth

        let resolution = MorphController.resolvedSpotlightFrame(
            anchor: leftEdgeAnchor,
            visible: visible,
            screenFrame: screenFrame,
            width: MorphController.agentPopupConversationWidth,
            height: 622,
            widthDelta: widthDelta
        )

        XCTAssertNil(resolution.updatedAnchor)
        XCTAssertEqual(resolution.frame.minX, visible.minX)
        XCTAssertEqual(resolution.frame.maxY, 700)
        XCTAssertEqual(resolution.frame.width, MorphController.agentPopupConversationWidth)

        let secondaryScreen = NSRect(x: 1512, y: 0, width: 2560, height: 1440)
        let secondaryVisible = NSRect(x: 1512, y: 0, width: 2560, height: 1415)
        let secondaryLeftAnchor = SpotlightAnchor(x: 1520, top: 1000)

        let secondaryResolution = MorphController.resolvedSpotlightFrame(
            anchor: secondaryLeftAnchor,
            visible: secondaryVisible,
            screenFrame: secondaryScreen,
            width: MorphController.agentPopupConversationWidth,
            height: 622,
            widthDelta: widthDelta
        )

        XCTAssertNil(secondaryResolution.updatedAnchor)
        XCTAssertEqual(secondaryResolution.frame.minX, secondaryVisible.minX)
        XCTAssertEqual(secondaryResolution.frame.maxY, 1000)

        let offScreenAnchor = SpotlightAnchor(x: -10, top: 700)
        let fallbackResolution = MorphController.resolvedSpotlightFrame(
            anchor: offScreenAnchor,
            visible: visible,
            screenFrame: screenFrame,
            width: MorphController.agentPopupConversationWidth,
            height: 622,
            widthDelta: widthDelta
        )

        XCTAssertNotNil(fallbackResolution.updatedAnchor)
        XCTAssertEqual(
            fallbackResolution.frame,
            NotchPanel.defaultSpotlightFrame(
                visible: visible,
                screenFrame: screenFrame,
                width: MorphController.agentPopupConversationWidth,
                height: 622
            )
        )
    }

    func testBotSwitcherAndMentionHeightExpandsWhenIdleModeHasErrorOrRunningState() {
        let model = NotchModel()
        let controller = MorphController(model: model)

        model.islandMode = .idle
        model.agentRunner.errorMessage = "Network error"
        model.isBotSwitcherPresented = true

        XCTAssertGreaterThanOrEqual(
            controller.currentAgentPopupHeight,
            MorphController.agentPopupBotSwitcherHeight
        )

        model.isBotSwitcherPresented = false
        model.activeMentionQuery = "co"

        XCTAssertGreaterThanOrEqual(
            controller.currentAgentPopupHeight,
            MorphController.agentPopupBotSwitcherHeight
        )
    }
}
