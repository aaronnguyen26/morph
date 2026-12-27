import AppKit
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
        let defaultTools = AgentToolRegistry.ollamaTools()
        let defaultNames = Set(defaultTools.map(\.function.name))
        for gated in [
            "ext_list_tabs", "ext_open_tab", "ext_read_tab", "ext_click", "ext_type", "ext_close_tab",
            "read_browser_page", "read_screen_vision", "get_screen_context", "compose_email",
            "clipboard_read", "clipboard_write", "noca_drag", "mouse_click", "type_text", "open_url"
        ] {
            XCTAssertFalse(defaultNames.contains(gated), "\(gated) must be gated by default")
            XCTAssertTrue(AgentToolRegistry.userDesktopToolNames.contains(gated))
        }
        for nocaTool in ["noca_open", "noca_observe", "noca_click", "noca_type", "noca_snapshot", "noca_terminal", "noca_file_read", "noca_clipboard_read"] {
            XCTAssertTrue(defaultNames.contains(nocaTool), "\(nocaTool) must be available by default")
        }
        for legacyDuplicate in ["browser_open", "browser_read", "browser_click", "browser_type", "browser_snapshot", "run_shell"] {
            XCTAssertFalse(defaultNames.contains(legacyDuplicate), "\(legacyDuplicate) must be excluded from default NOCA toolset")
        }
        let desktopNames = Set(AgentToolRegistry.ollamaTools(includeUserDesktop: true).map(\.function.name))
        XCTAssertTrue(desktopNames.contains("ext_click"))
        XCTAssertTrue(desktopNames.contains("read_browser_page"))
        let result = await AgentToolRegistry.execute(
            toolName: "ext_click",
            arguments: ["tab_id": .int(1), "target": .string("#go")],
            allowUserDesktop: false
        )
        XCTAssertFalse(result.success)
    }

    func testVirtualComputerHomeScreenSupportsLightAndDarkAndIsNotDebugPage() {
        XCTAssertTrue(MorphSandboxBrowser.virtualComputerHomeHTML.contains("Morph Virtual Computer"))
        XCTAssertTrue(MorphSandboxBrowser.virtualComputerHomeHTML.contains("isolated"))
        XCTAssertTrue(MorphSandboxBrowser.virtualComputerHomeHTML.contains("prefers-color-scheme"))
        XCTAssertFalse(MorphSandboxBrowser.virtualComputerHomeHTML.contains("Sign In & Debug"))
    }

    func testHomeScreenDoesNotPolluteSnapshotsAndNeverShowsAboutBlank() async {
        let browser = MorphSandboxBrowser(websiteDataStore: .nonPersistent())
        let res = await browser.loadHTML(MorphSandboxBrowser.virtualComputerHomeHTML)
        XCTAssertTrue(res.ok)
        XCTAssertTrue(browser.isShowingHomeScreen)
        XCTAssertNil(browser.lastSnapshotImage, "Home screen must not pollute Spotlight preview snapshots")
        XCTAssertEqual(browser.displayURLString, "", "Home screen must never display 'about:blank'")
    }

    func testClearPreviewResetsSnapshotAndSessionIndicators() async {
        let browser = MorphSandboxBrowser(websiteDataStore: .nonPersistent())
        let html = "<!doctype html><html><head><title>Preview Page</title></head><body><h1>Hello</h1></body></html>"
        let load = await browser.loadHTML(html)
        XCTAssertTrue(load.ok)
        XCTAssertNotNil(browser.lastSnapshotImage)
        browser.liveStatusText = "NOCA: Observing..."

        browser.clearPreview()
        XCTAssertNil(browser.lastSnapshotImage)
        XCTAssertNil(browser.lastSnapshotPath)
        XCTAssertNil(browser.currentURL)
        XCTAssertNil(browser.pageTitle)
        XCTAssertFalse(browser.needsUserSignIn)
        XCTAssertFalse(browser.isSignInHandoffPending)
        XCTAssertEqual(browser.liveStatusText, "")
    }

    func testSignInHandoffIsOneStepInsideVirtualComputerWithZeroHostBrowserOpen() async throws {
        // Verify source file contains zero NSWorkspace.shared.open calls.
        let sourceURL = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Sources/morph/MorphSandboxBrowser.swift")
        let source = try String(contentsOf: sourceURL, encoding: .utf8)
        XCTAssertFalse(source.contains("NSWorkspace.shared.open"), "MorphSandboxBrowser must never open the user's host browser")

        let browser = MorphSandboxBrowser(websiteDataStore: .nonPersistent())
        XCTAssertFalse(browser.isSignInHandoffPending)
        // No URL loaded yet: handoff is a safe no-op.
        browser.beginSignInHandoff()
        XCTAssertFalse(browser.isSignInHandoffPending)
        XCTAssertFalse(browser.isVirtualComputerVisible)

        let adopted = await browser.completeSignInHandoff()
        XCTAssertFalse(browser.isSignInHandoffPending)
        XCTAssertEqual(adopted, !browser.needsUserSignIn)
    }

    func testObservationBoundActionsRejectStaleObservationIDAndStaleIndicesAfterNavigation() async {
        let browser = MorphSandboxBrowser(websiteDataStore: .nonPersistent())
        let page1 = """
        <!doctype html><html><head><title>Page 1</title></head><body>
          <input id="q" type="text" placeholder="Search" />
          <button id="go" onclick="document.title='Clicked 1'">Go</button>
        </body></html>
        """
        let page2 = """
        <!doctype html><html><head><title>Page 2</title></head><body>
          <button id="other" onclick="document.title='Clicked 2'">Other</button>
        </body></html>
        """

        let load1 = await browser.loadHTML(page1)
        XCTAssertTrue(load1.ok)
        XCTAssertTrue(load1.summary.contains("[observation_id: obs-"), load1.summary)

        let read1 = await browser.readPage()
        XCTAssertTrue(read1.ok)
        let obs1 = browser.currentObservationID
        XCTAssertTrue(read1.summary.contains("[observation_id: \(obs1)]"), read1.summary)

        // Fresh observation_id and fresh [idx] succeed.
        let typed = await browser.typeText(selector: "[0]", text: "hello", submit: false, observationID: obs1)
        XCTAssertTrue(typed.ok, typed.summary)

        // Wrong observation_id is rejected immediately.
        let wrongObs = await browser.click(target: "[1]", observationID: "obs-999999")
        XCTAssertFalse(wrongObs.ok)
        XCTAssertTrue(wrongObs.summary.lowercased().contains("stale"))

        // Navigate to page 2 -> observationGeneration bumps.
        let load2 = await browser.loadHTML(page2)
        XCTAssertTrue(load2.ok)
        XCTAssertNotEqual(browser.currentObservationID, obs1)

        // Stale [0] without calling readPage() after navigation MUST be rejected.
        let staleIdxClick = await browser.click(target: "[0]")
        XCTAssertFalse(staleIdxClick.ok)
        XCTAssertTrue(staleIdxClick.summary.lowercased().contains("stale"))

        // Stale observation_id from page 1 MUST be rejected even with CSS selector.
        let staleObsClick = await browser.click(target: "#other", observationID: obs1)
        XCTAssertFalse(staleObsClick.ok)
        XCTAssertTrue(staleObsClick.summary.lowercased().contains("stale"))

        // Re-observing page 2 refreshes indices and succeeds.
        let read2 = await browser.readPage()
        XCTAssertTrue(read2.ok)
        let freshClick = await browser.click(target: "[0]", observationID: browser.currentObservationID)
        XCTAssertTrue(freshClick.ok, freshClick.summary)
        XCTAssertTrue(freshClick.summary.contains("Clicked 2"))
    }

    func testPathJailBlocksTraversalHostPathsAndSymlinkEscapes() throws {
        let fm = FileManager.default
        let tempRoot = fm.temporaryDirectory.appendingPathComponent("morph-jail-test-\(UUID().uuidString)", isDirectory: true)
        let outsideDir = fm.temporaryDirectory.appendingPathComponent("morph-outside-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: outsideDir, withIntermediateDirectories: true)
        defer {
            try? fm.removeItem(at: tempRoot)
            try? fm.removeItem(at: outsideDir)
        }

        let nodePaths = MorphMiniComputer.provisionNode(at: tempRoot)
        let outsideSecret = outsideDir.appendingPathComponent("secret.txt")
        try "top-secret".write(to: outsideSecret, atomically: true, encoding: .utf8)

        // Valid relative path inside workspace.
        let valid = try MorphVirtualComputer.resolvePath("notes/todo.txt", nodeHome: tempRoot)
        XCTAssertTrue(valid.path.hasPrefix(nodePaths.homeURL.resolvingSymlinksInPath().path))

        // Direct host paths and traversal attempts must be rejected.
        for badPath in ["/etc/passwd", "../../etc/passwd", "../../../tmp/escape", "~/.ssh/id_rsa", outsideSecret.path] {
            XCTAssertThrowsError(try MorphVirtualComputer.resolvePath(badPath, nodeHome: tempRoot), "Must reject \(badPath)") { error in
                guard case MorphVirtualComputerError.pathOutsideJail = error else {
                    return XCTFail("Expected pathOutsideJail for \(badPath), got \(error)")
                }
            }
        }

        // Symlink inside workspace pointing outside the jail must be rejected (both existing & non-existing child).
        let escapeLink = nodePaths.workspaceURL.appendingPathComponent("escape_dir")
        try fm.createSymbolicLink(at: escapeLink, withDestinationURL: outsideDir)
        XCTAssertThrowsError(try MorphVirtualComputer.resolvePath("escape_dir/secret.txt", nodeHome: tempRoot))
        XCTAssertThrowsError(try MorphVirtualComputer.resolvePath("escape_dir/new_file.txt", nodeHome: tempRoot))

        // Dangling symlink pointing outside jail must also be rejected.
        let danglingLink = nodePaths.workspaceURL.appendingPathComponent("dangling_out")
        try fm.createSymbolicLink(atPath: danglingLink.path, withDestinationPath: "/tmp/nonexistent-outside-morph-\(UUID().uuidString)")
        XCTAssertThrowsError(try MorphVirtualComputer.resolvePath("dangling_out", nodeHome: tempRoot))

        // Read/write/list virtual files inside jail succeed and reject escapes.
        let writeOK = MorphVirtualComputer.writeVirtualFile(path: "hello.txt", content: "virtual-ok", nodeHome: tempRoot)
        XCTAssertTrue(writeOK.ok, writeOK.output)
        let readOK = MorphVirtualComputer.readVirtualFile(path: "hello.txt", nodeHome: tempRoot)
        XCTAssertTrue(readOK.ok)
        XCTAssertEqual(readOK.output, "virtual-ok")
        let listOK = MorphVirtualComputer.listVirtualFiles(path: ".", nodeHome: tempRoot)
        XCTAssertTrue(listOK.ok)
        XCTAssertTrue(listOK.output.contains("hello.txt"))

        let escapeWrite = MorphVirtualComputer.writeVirtualFile(path: "escape_dir/pwn.txt", content: "nope", nodeHome: tempRoot)
        XCTAssertFalse(escapeWrite.ok)
        XCTAssertFalse(fm.fileExists(atPath: outsideDir.appendingPathComponent("pwn.txt").path))
    }

    func testVirtualTerminalPolicyStripsSecretsAndBlocksHostGUICommands() {
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("morph-term-policy-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }
        let nodePaths = MorphMiniComputer.provisionNode(at: tempRoot)

        let dirtyEnv: [String: String] = [
            "PATH": "/usr/bin:/bin",
            "USER": "aaron",
            "OPENAI_API_KEY": "sk-secret",
            "ANTHROPIC_API_KEY": "sk-ant-secret",
            "ANTHROPIC_AUTH_TOKEN": "tok-secret",
            "MUSE_LOCAL_BASE_URL": "http://127.0.0.1:10100",
            "MUSE_LOCAL_MODEL": "muse-30b",
            "GH_TOKEN": "ghp_secret",
            "GITHUB_TOKEN": "ghp_secret2",
            "AWS_SECRET_ACCESS_KEY": "aws-secret",
            "CUSTOM_API_KEY": "custom-secret",
            "HOME": "/Users/real-user"
        ]

        let sanitized = VirtualTerminalPolicy.sanitizedEnvironment(for: nodePaths, baseEnvironment: dirtyEnv)
        XCTAssertEqual(sanitized["HOME"], nodePaths.homeURL.path)
        XCTAssertEqual(sanitized["TMPDIR"], nodePaths.tmpURL.path)
        XCTAssertEqual(sanitized["MORPH_NODE_HOME"], nodePaths.homeURL.path)
        XCTAssertEqual(sanitized["MORPH_NODE_WORKSPACE"], nodePaths.workspaceURL.path)
        XCTAssertEqual(sanitized["USER"], "aaron")
        for secret in ["OPENAI_API_KEY", "ANTHROPIC_API_KEY", "ANTHROPIC_AUTH_TOKEN", "MUSE_LOCAL_BASE_URL", "MUSE_LOCAL_MODEL", "GH_TOKEN", "GITHUB_TOKEN", "AWS_SECRET_ACCESS_KEY", "CUSTOM_API_KEY"] {
            XCTAssertNil(sanitized[secret], "Secret \(secret) must be stripped from Virtual Computer terminal env")
        }

        // Blocked host-screen / GUI / clipboard / TCC / launchd commands.
        let blockedCommands = [
            "open https://example.com",
            "/usr/bin/open -a Safari",
            "echo hi && open .",
            "env open /Applications/Mail.app",
            "sh -c 'open https://evil.test'",
            "osascript -e 'tell application \"Finder\" to activate'",
            "screencapture /tmp/screen.png",
            "echo x | pbcopy",
            "pbpaste",
            "cliclick c:100,100",
            "say hello",
            "tccutil reset All",
            "launchctl list"
        ]
        for cmd in blockedCommands {
            let check = VirtualTerminalPolicy.validateCommand(cmd)
            XCTAssertFalse(check.allowed, "Expected command to be blocked: \(cmd)")
        }

        // Safe commands must stay allowed.
        let allowedCommands = [
            "ls -la",
            "echo 'hello virtual computer'",
            "cat open_notes.txt",
            "python3 -c \"print(open('notes.txt').read())\"",
            "grep -i 'say hello' report.txt"
        ]
        for cmd in allowedCommands {
            let check = VirtualTerminalPolicy.validateCommand(cmd)
            XCTAssertTrue(check.allowed, "Expected safe command to be allowed: \(cmd) (reason: \(check.reason ?? ""))")
        }

        // Real execution runs inside workspace with stripped secrets.
        let execResult = MorphVirtualComputer.runVirtualTerminal(
            command: "printf '%s|%s|%s' \"$HOME\" \"${OPENAI_API_KEY:-STRIPPED}\" \"${GH_TOKEN:-STRIPPED}\"",
            nodeHome: tempRoot,
            baseEnvironment: dirtyEnv
        )
        XCTAssertTrue(execResult.ok, execResult.output)
        XCTAssertEqual(execResult.output, "\(nodePaths.homeURL.path)|STRIPPED|STRIPPED")
    }

    func testVirtualClipboardIsIsolatedFromHostPasteboard() {
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("morph-clip-test-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let hostBefore = NSPasteboard.general.string(forType: .string)
        let marker = "morph-virtual-clipboard-\(UUID().uuidString)"

        let writeRes = MorphVirtualComputer.writeVirtualClipboard(text: marker, nodeHome: tempRoot)
        XCTAssertTrue(writeRes.ok, writeRes.output)

        let readRes = MorphVirtualComputer.readVirtualClipboard(nodeHome: tempRoot)
        XCTAssertTrue(readRes.ok)
        XCTAssertEqual(readRes.output, marker)

        // Confirm host NSPasteboard.general was NOT touched.
        let hostAfter = NSPasteboard.general.string(forType: .string)
        XCTAssertEqual(hostAfter, hostBefore)
        XCTAssertNotEqual(hostAfter, marker)
    }

    func testNOCASandboxActionsStayInsideVirtualComputer() async {
        let click = NOCAAction(kind: .click, target: .virtualBrowser, selector: "#go")
        XCTAssertEqual(click.toolCall()?.toolName, "browser_click")
        let type = NOCAAction(kind: .type, target: .virtualBrowser, selector: "#q", text: "hi")
        XCTAssertEqual(type.toolCall()?.toolName, "browser_type")
        let observe = NOCAAction(kind: .observe, target: .virtualBrowser)
        XCTAssertEqual(observe.toolCall()?.toolName, "browser_read")
        let drag = NOCAAction(kind: .drag, target: .virtualBrowser, x: 1, y: 2, toX: 3, toY: 4)
        XCTAssertNil(drag.toolCall())
    }
}
