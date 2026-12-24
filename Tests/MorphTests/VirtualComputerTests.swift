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

    func testUserBrowserToolsAreGatedBehindUserDesktopOptIn() async {
        // Default (virtual-computer-only) mode must not offer tools that
        // act on the user's real browser tabs or open main-browser tabs.
        let defaultTools = AgentToolRegistry.ollamaTools()
        let defaultNames = Set(defaultTools.map(\.function.name))
        for gated in ["ext_list_tabs", "ext_open_tab", "ext_read_tab", "ext_click", "ext_type", "ext_close_tab", "read_browser_page", "mouse_click", "type_text", "open_url"] {
            XCTAssertFalse(defaultNames.contains(gated), "\(gated) must be gated by default")
            XCTAssertTrue(AgentToolRegistry.userDesktopToolNames.contains(gated))
        }
        // Virtual-computer tools stay available by default.
        for sandboxTool in ["browser_open", "browser_read", "browser_click", "browser_type", "browser_snapshot"] {
            XCTAssertTrue(defaultNames.contains(sandboxTool), "\(sandboxTool) must be available by default")
        }
        // Opt-in restores user-browser tools.
        let desktopNames = Set(AgentToolRegistry.ollamaTools(includeUserDesktop: true).map(\.function.name))
        XCTAssertTrue(desktopNames.contains("ext_click"))
        XCTAssertTrue(desktopNames.contains("read_browser_page"))
        // Execution is refused without the opt-in.
        let result = await AgentToolRegistry.execute(
            toolName: "ext_click",
            arguments: ["tab_id": .int(1), "target": .string("#go")],
            allowUserDesktop: false
        )
        XCTAssertFalse(result.success)
    }

    func testVirtualComputerHomeScreenIsAComputerNotDebugPage() {
        XCTAssertTrue(MorphSandboxBrowser.virtualComputerHomeHTML.contains("Morph Virtual Computer"))
        XCTAssertTrue(MorphSandboxBrowser.virtualComputerHomeHTML.contains("isolated"))
        XCTAssertFalse(MorphSandboxBrowser.virtualComputerHomeHTML.contains("Sign In & Debug"))
    }

    func testSignInHandoffStateMachineIsSafeInTestMode() async {
        let browser = MorphSandboxBrowser()
        XCTAssertFalse(browser.isSignInHandoffPending)
        // No URL loaded yet: handoff is a no-op, never opens a browser.
        browser.beginSignInHandoff()
        XCTAssertFalse(browser.isSignInHandoffPending)
        // Completing with nothing pending returns current sign-in state.
        let adopted = await browser.completeSignInHandoff()
        XCTAssertFalse(browser.isSignInHandoffPending)
        XCTAssertEqual(adopted, !browser.needsUserSignIn)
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
