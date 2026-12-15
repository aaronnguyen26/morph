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
}
