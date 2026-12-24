import XCTest
@testable import morph

@MainActor
final class VirtualComputerTests: XCTestCase {
    func testLivePreviewIntervalIsSubSecondToTwoSeconds() {
        XCTAssertGreaterThanOrEqual(MorphSandboxBrowser.livePreviewInterval, 0.5)
        XCTAssertLessThanOrEqual(MorphSandboxBrowser.livePreviewInterval, 2.0)
    }

    func testSpotlightBarIsNarrowerThanBefore() {
        XCTAssertEqual(MorphController.agentPopupWidth, 560, accuracy: 0.001)
        XCTAssertLessThan(MorphController.agentPopupWidth, 640)
    }

    func testVirtualComputerVisibilityToggle() {
        let browser = MorphSandboxBrowser()
        XCTAssertFalse(browser.isVirtualComputerVisible)
        XCTAssertFalse(browser.isInteractiveWindowPresented)

        browser.setVirtualComputerVisible(true)
        XCTAssertTrue(browser.isVirtualComputerVisible)
        XCTAssertTrue(browser.isInteractiveWindowPresented)

        browser.setVirtualComputerVisible(false)
        XCTAssertFalse(browser.isVirtualComputerVisible)
        XCTAssertFalse(browser.isInteractiveWindowPresented)
    }

    func testLivePreviewRequestIsSafeInTestMode() {
        let browser = MorphSandboxBrowser()
        XCTAssertFalse(browser.isLivePreviewActive)
        // Test mode must not spawn snapshot polling (deterministic tests),
        // and toggling must never crash.
        browser.setLivePreviewEnabled(true)
        XCTAssertFalse(browser.isLivePreviewActive)
        browser.setLivePreviewEnabled(false)
        XCTAssertFalse(browser.isLivePreviewActive)
    }

    func testSandboxBrowserStaysOffscreenByDefault() {
        let browser = MorphSandboxBrowser()
        XCTAssertFalse(browser.isAttachedToWindow)
        XCTAssertFalse(browser.isVirtualComputerVisible)
    }

    func testNOCASandboxActionsStayInsideVirtualComputer() async {
        // The virtual-computer (sandbox) target must never map to a
        // host-desktop executor, with or without user-desktop access.
        let click = NOCAAction(kind: .click, target: .sandboxBrowser, selector: "#go")
        XCTAssertEqual(click.toolCall()?.toolName, "browser_click")
        let type = NOCAAction(kind: .type, target: .sandboxBrowser, selector: "#q", text: "hi")
        XCTAssertEqual(type.toolCall()?.toolName, "browser_type")
        let observe = NOCAAction(kind: .observe, target: .sandboxBrowser)
        XCTAssertEqual(observe.toolCall()?.toolName, "browser_read")
        // Sandbox drags have no mapping — desktop is the only drag target.
        let drag = NOCAAction(kind: .drag, target: .sandboxBrowser, x: 1, y: 2, toX: 3, toY: 4)
        XCTAssertNil(drag.toolCall())
    }
}
