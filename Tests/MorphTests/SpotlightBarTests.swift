import XCTest
import AppKit
@testable import morph

@MainActor
final class SpotlightBarTests: XCTestCase {
    func testNotchModelInitialSpotlightState() {
        let model = NotchModel()
        XCTAssertFalse(model.isCommandBarPresented)
        XCTAssertTrue(model.isAgentPopupIdle)
        XCTAssertEqual(model.agentPopupHeight, 68)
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

    func testMenuBarManagerBuildsSpotlightMenu() {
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
        XCTAssertTrue(titles.contains("Open Morph (⌘⇧M)"))
        XCTAssertTrue(titles.contains("Quit Morph"))

        controller.presentAgentPopup()
        menuBar.rebuildMenu()
        let openTitles = menuBar.currentMenu?.items.map(\.title) ?? []
        XCTAssertTrue(openTitles.contains("Hide Morph (⌘⇧M)"))
    }

    func testShortcutManagerConfigureAndRemove() {
        let model = NotchModel()
        let controller = MorphController(model: model)
        defer { controller.teardown() }

        ShortcutManager.shared.configure(model: model, controller: controller)
        XCTAssertTrue(ShortcutManager.shared.model === model)
        XCTAssertTrue(ShortcutManager.shared.controller === controller)
        ShortcutManager.shared.removeMonitors()
    }

    // MARK: - Movable Spotlight Bar

    func testDefaultSpotlightFrameIsCenteredNearTop() {
        let visible = NSRect(x: 0, y: 0, width: 1920, height: 1080)
        let frame = NotchPanel.defaultSpotlightFrame(visible: visible, width: 560, height: 58)
        XCTAssertEqual(frame.width, 560, accuracy: 1)
        XCTAssertEqual(frame.height, 58, accuracy: 1)
        // Horizontally centered: (1920 - 560) / 2 = 680.
        XCTAssertEqual(frame.minX, 680, accuracy: 2)
        // Near the top: topOffset clamped to 140, so y = 1080 - 140 - 58 = 882.
        XCTAssertEqual(frame.minY, 882, accuracy: 2)
        XCTAssertEqual(frame.maxY, 940, accuracy: 2)
    }

    func testAnchorFrameIsClampedToVisible() {
        let visible = NSRect(x: 0, y: 0, width: 1920, height: 1080)
        // Anchor far off the right edge and above the top edge.
        let offscreen = SpotlightAnchor(x: 9999, top: 9999)
        let frame = NotchPanel.frame(forAnchor: offscreen, visible: visible, width: 560, height: 58)
        // x clamped to visible.maxX - width = 1360.
        XCTAssertEqual(frame.minX, 1360, accuracy: 1)
        // top clamped to visible.maxY = 1080, so y = 1080 - 58 = 1022.
        XCTAssertEqual(frame.maxY, 1080, accuracy: 1)
        XCTAssertEqual(frame.minY, 1022, accuracy: 1)
    }

    func testAnchorFrameClampsToBottomWhenTooLow() {
        let visible = NSRect(x: 0, y: 0, width: 1920, height: 1080)
        // Anchor with a top edge below the minimum (visible.minY + height).
        let low = SpotlightAnchor(x: 0, top: 10)
        let frame = NotchPanel.frame(forAnchor: low, visible: visible, width: 560, height: 58)
        XCTAssertEqual(frame.minY, 0, accuracy: 1)
    }

    func testAnchorFromFrameRoundTripsTopLeft() {
        let frame = NSRect(x: 100, y: 500, width: 560, height: 58)
        let anchor = NotchPanel.anchor(from: frame)
        XCTAssertEqual(anchor.x, 100, accuracy: 1)
        XCTAssertEqual(anchor.top, 558, accuracy: 1)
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

    func testPanelIsMovable() {
        let model = NotchModel()
        let controller = MorphController(model: model)
        defer { controller.teardown() }

        XCTAssertTrue(controller.panel.isMovable)
        XCTAssertTrue(controller.panel.isMovableByWindowBackground)
    }

    func testDragZoneCoversChromeButNotTextFieldMiddle() {
        // Idle bar: 560x58 at (680, 882). Text field occupies the middle band.
        let frame = NSRect(x: 680, y: 882, width: 560, height: 58)
        XCTAssertTrue(NotchPanel.isDragZone(press: NSPoint(x: 960, y: 936), frame: frame)) // top strip
        XCTAssertTrue(NotchPanel.isDragZone(press: NSPoint(x: 960, y: 886), frame: frame)) // bottom strip
        XCTAssertTrue(NotchPanel.isDragZone(press: NSPoint(x: 685, y: 911), frame: frame)) // left padding
        XCTAssertTrue(NotchPanel.isDragZone(press: NSPoint(x: 1235, y: 911), frame: frame)) // right padding
        XCTAssertFalse(NotchPanel.isDragZone(press: NSPoint(x: 960, y: 911), frame: frame)) // middle = text field
        XCTAssertFalse(NotchPanel.isDragZone(press: NSPoint(x: 960, y: 870), frame: frame)) // outside frame
    }

    func testDragZoneBelowCommandBarIsNotDraggable() {
        // Expanded bar: activeContent lives below the 58pt command bar.
        let frame = NSRect(x: 680, y: 524, width: 560, height: 416)
        XCTAssertTrue(NotchPanel.isDragZone(press: NSPoint(x: 960, y: 935), frame: frame)) // top strip
        XCTAssertFalse(NotchPanel.isDragZone(press: NSPoint(x: 960, y: 700), frame: frame)) // step rows
    }
}
