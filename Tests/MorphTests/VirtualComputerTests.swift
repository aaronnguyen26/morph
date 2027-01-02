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
        XCTAssertEqual(MorphController.agentPopupWidth, 460, accuracy: 0.001)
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
        // Default toolset isolates GUI/browser/mouse/keyboard to Virtual Computer while allowing
        // passive screen reading and VirtualTerminalPolicy-guarded run_shell.
        let defaultTools = AgentToolRegistry.ollamaTools()
        let defaultNames = Set(defaultTools.map(\.function.name))
        for allowedTool in [
            "read_screen_vision", "get_screen_context", "run_shell",
            "noca_open", "noca_observe", "noca_click", "noca_type", "noca_snapshot",
            "noca_terminal", "noca_file_read", "noca_clipboard_read"
        ] {
            XCTAssertTrue(defaultNames.contains(allowedTool), "\(allowedTool) must be available by default")
        }
        for gated in [
            "read_browser_page", "compose_email",
            "clipboard_read", "clipboard_write", "noca_drag", "mouse_click", "type_text", "open_url", "open_app"
        ] {
            XCTAssertFalse(defaultNames.contains(gated), "\(gated) must be gated when includeUserDesktop == false")
            XCTAssertTrue(AgentToolRegistry.userDesktopToolNames.contains(gated))
        }
        for legacyDuplicate in ["browser_open", "browser_read", "browser_click", "browser_type", "browser_snapshot"] {
            XCTAssertFalse(defaultNames.contains(legacyDuplicate), "\(legacyDuplicate) must be excluded when includeUserDesktop == false")
        }

        // Explicit includeUserDesktop: true exposes host GUI tools.
        let fullNames = Set(AgentToolRegistry.ollamaTools(includeUserDesktop: true).map(\.function.name))
        for hostTool in ["read_browser_page", "compose_email", "clipboard_write", "noca_drag", "mouse_click", "type_text", "open_url", "open_app"] {
            XCTAssertTrue(fullNames.contains(hostTool), "\(hostTool) must be enabled when includeUserDesktop == true")
        }

        let result = await AgentToolRegistry.execute(
            toolName: "read_browser_page",
            arguments: [:]
        )
        XCTAssertFalse(result.success)
    }

    func testDefaultToolsetContainsOnly21VirtualComputerSecondBrainAndSubtaskTools() async {
        let defaultTools = AgentToolRegistry.ollamaTools(includeUserDesktop: false, includeNOCA: true)
        let defaultNames = Set(defaultTools.map(\.function.name))
        let expected: Set<String> = AgentToolRegistry.nocaVirtualComputerToolNames
            .union([
                "brain_remember", "brain_recall", "brain_list", "brain_forget",
                "delegate_subtask", "run_shell", "read_screen_vision", "get_screen_context",
                "web_search", "schedule_task", "list_schedules", "cancel_schedule", "run_python"
            ])

        XCTAssertEqual(defaultTools.count, 34)
        XCTAssertEqual(defaultNames, expected)

        let allToolsWithDesktop = Set(AgentToolRegistry.ollamaTools(includeUserDesktop: true, includeNOCA: true).map(\.function.name))
        let removedConnectorTools = [
            "browser_history", "browser_bookmarks",
            "calendar_list", "calendar_create",
            "reminders_list", "reminders_create",
            "gmail_search", "gmail_read", "drive_search",
            "ext_list_tabs", "ext_open_tab", "ext_read_tab", "ext_click", "ext_type", "ext_close_tab",
            "notes_search", "notes_create", "contacts_search",
            "find_files"
        ]
        for removed in removedConnectorTools {
            XCTAssertFalse(defaultNames.contains(removed), "Removed tool \(removed) must not be in default toolset")
            XCTAssertFalse(allToolsWithDesktop.contains(removed), "Removed tool \(removed) must not be in desktop toolset")
        }

        let removedExec = await AgentToolRegistry.execute(toolName: "gmail_search", arguments: [:], allowUserDesktop: true)
        XCTAssertFalse(removedExec.success)
        XCTAssertTrue(removedExec.output.contains("Unknown tool"))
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

    func testSandboxBrowserJailsSnapshotAndOpenFileURLs() async throws {
        let browser = MorphSandboxBrowser(websiteDataStore: .nonPersistent())
        _ = await browser.loadHTML("<html><head><title>Jailed</title></head><body>Hello</body></html>")

        // Defect 1: unjailed captureSnapshot paths must be rejected and never written.
        let desktopEscape = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Desktop/morph_jail_escape_\(UUID().uuidString).png")
        let snapDesktop = await browser.captureSnapshot(toPath: "~/Desktop/\(desktopEscape.lastPathComponent)")
        XCTAssertFalse(snapDesktop.ok, "captureSnapshot must reject ~/Desktop paths")
        XCTAssertNil(snapDesktop.path)
        XCTAssertFalse(FileManager.default.fileExists(atPath: desktopEscape.path))

        let snapTmp = await browser.captureSnapshot(toPath: "/tmp/morph_jail_escape_\(UUID().uuidString).png")
        XCTAssertFalse(snapTmp.ok, "captureSnapshot must reject /tmp host paths")

        let snapTraversal = await browser.captureSnapshot(toPath: "../../escape.png")
        XCTAssertFalse(snapTraversal.ok, "captureSnapshot must reject .. traversal")

        let jailedShotName = "jailed_shot_\(UUID().uuidString).png"
        let snapJailed = await browser.captureSnapshot(toPath: jailedShotName)
        XCTAssertTrue(snapJailed.ok, snapJailed.summary)
        if let writtenPath = snapJailed.path {
            defer { try? FileManager.default.removeItem(atPath: writtenPath) }
            let canonicalNode = MorphMiniComputer.nodeHomeURL().resolvingSymlinksInPath().path
            XCTAssertTrue(writtenPath.hasPrefix(canonicalNode), "Jailed snapshot path \(writtenPath) must stay inside \(canonicalNode)")
            XCTAssertTrue(FileManager.default.fileExists(atPath: writtenPath))
        }

        // Defect 2: unjailed file:// URLs and host paths must be rejected in open().
        let openFileEtc = await browser.open(urlString: "file:///etc/passwd")
        XCTAssertFalse(openFileEtc.ok, "open() must reject file:///etc/passwd")
        XCTAssertFalse(openFileEtc.summary.contains("root:"))

        let openRawEtc = await browser.open(urlString: "/etc/passwd")
        XCTAssertFalse(openRawEtc.ok, "open() must reject /etc/passwd")
        XCTAssertFalse(openRawEtc.summary.contains("root:"))

        let openTilde = await browser.open(urlString: "~/Desktop")
        XCTAssertFalse(openTilde.ok, "open() must reject ~/Desktop")

        // Jailed local HTML inside ~/.morph/node/tmp must still load cleanly.
        let jailedHTML = MorphMiniComputer.provisionNode().tmpURL
            .appendingPathComponent("jailed_open_\(UUID().uuidString).html")
        try "<html><head><title>Inside Jail</title></head><body>Safe content</body></html>"
            .write(to: jailedHTML, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: jailedHTML) }

        let openJailed = await browser.open(urlString: jailedHTML.absoluteString)
        XCTAssertTrue(openJailed.ok, openJailed.summary)
        XCTAssertTrue(openJailed.summary.contains("Inside Jail"))
    }

    func testVirtualTerminalTimeoutWithPipeHoldingChildDoesNotHang() {
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("morph-term-timeout-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let start = Date()
        let result = MorphVirtualComputer.runVirtualTerminal(
            command: "echo started; (sleep 30) & sleep 30",
            timeout: 1.0,
            nodeHome: tempRoot
        )
        let elapsed = Date().timeIntervalSince(start)

        XCTAssertFalse(result.ok)
        XCTAssertTrue(result.output.lowercased().contains("timed out"), result.output)
        XCTAssertLessThan(elapsed, 6.0, "Timed-out virtual terminal with pipe-holding child must not hang (elapsed: \(elapsed)s)")
    }

    func testCompleteSignInHandoffRefreshesDOMWhenSignInHandoffURLIsNil() async throws {
        let browser = MorphSandboxBrowser(websiteDataStore: .nonPersistent())
        let loginHTML = """
        <!doctype html>
        <html>
          <head><title>Sign in</title></head>
          <body>
            <form>
              <h1>Sign in to Example</h1>
              <input type="email" placeholder="Email" />
              <input type="password" placeholder="Password" />
              <button type="submit">Sign in</button>
            </form>
          </body>
        </html>
        """
        let loadRes = await browser.loadHTML(loginHTML)
        XCTAssertTrue(loadRes.ok, loadRes.summary)
        XCTAssertTrue(browser.needsUserSignIn, "Login form should set needsUserSignIn")
        XCTAssertNil(browser.signInHandoffURLString, "Direct viewer navigation has nil signInHandoffURLString")

        // Simulate user completing sign-in in-place without calling beginSignInHandoff().
        _ = try await browser.evaluateJS("document.title = 'Dashboard'; document.body.innerHTML = '<h1>Welcome</h1><button>Sign out</button>';")
        let signedIn = await browser.completeSignInHandoff()
        XCTAssertTrue(signedIn, "completeSignInHandoff() must refresh DOM even when signInHandoffURLString is nil")
        XCTAssertFalse(browser.needsUserSignIn)
    }

    func testViewerFrameStaysBelowSpotlightAndDoesNotInflateOnReopen() {
        let styleMask: NSWindow.StyleMask = [.titled, .closable, .miniaturizable, .resizable]
        let visible = NSRect(x: 0, y: 0, width: 1512, height: 945)
        let spotlight = NSRect(x: 476, y: 768, width: 560, height: 99)

        let firstFrame = MorphSandboxBrowser.resolvedInitialViewerFrame(
            visibleFrame: visible,
            spotlightFrame: spotlight,
            savedFrameString: nil
        )
        XCTAssertLessThanOrEqual(firstFrame.maxY, spotlight.minY - 14.0, "Initial viewer outer frame must sit at least 14pt below Spotlight")

        let firstContent = NSWindow.contentRect(forFrameRect: firstFrame, styleMask: styleMask)
        let window1 = NSWindow(contentRect: firstContent, styleMask: styleMask, backing: .buffered, defer: false)
        window1.setFrame(firstFrame, display: false)
        XCTAssertEqual(window1.frame.height, firstFrame.height, accuracy: 0.5)
        XCTAssertLessThanOrEqual(window1.frame.maxY, spotlight.minY - 14.0)

        // Persist outer window.frame and reopen — must NOT grow by +28pt title bar or climb upward.
        let saved = NSStringFromRect(window1.frame)
        let reopenedFrame = MorphSandboxBrowser.resolvedInitialViewerFrame(
            visibleFrame: visible,
            spotlightFrame: spotlight,
            savedFrameString: saved
        )
        let reopenedContent = NSWindow.contentRect(forFrameRect: reopenedFrame, styleMask: styleMask)
        let window2 = NSWindow(contentRect: reopenedContent, styleMask: styleMask, backing: .buffered, defer: false)
        window2.setFrame(reopenedFrame, display: false)

        XCTAssertEqual(window2.frame.origin.x, window1.frame.origin.x, accuracy: 0.5)
        XCTAssertEqual(window2.frame.origin.y, window1.frame.origin.y, accuracy: 0.5)
        XCTAssertEqual(window2.frame.size.width, window1.frame.size.width, accuracy: 0.5)
        XCTAssertEqual(window2.frame.size.height, window1.frame.size.height, accuracy: 0.5)
    }

    func testResolvePathStripsRedundantWorkspacePrefixWhilePreservingJail() throws {
        let fm = FileManager.default
        let tempRoot = fm.temporaryDirectory.appendingPathComponent("morph-workspace-prefix-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: tempRoot) }

        let nodePaths = MorphMiniComputer.provisionNode(at: tempRoot)
        let canonicalWorkspace = nodePaths.workspaceURL.resolvingSymlinksInPath().standardizedFileURL

        let resolvedFile = try MorphVirtualComputer.resolvePath("workspace/noca_check.txt", nodeHome: tempRoot)
        XCTAssertEqual(
            resolvedFile.path,
            canonicalWorkspace.appendingPathComponent("noca_check.txt").path
        )

        let resolvedDotFile = try MorphVirtualComputer.resolvePath("./workspace/nested/check.txt", nodeHome: tempRoot)
        XCTAssertEqual(
            resolvedDotFile.path,
            canonicalWorkspace.appendingPathComponent("nested/check.txt").path
        )

        let resolvedRoot = try MorphVirtualComputer.resolvePath("workspace", nodeHome: tempRoot)
        XCTAssertEqual(resolvedRoot.path, canonicalWorkspace.path)

        let resolvedRootSlash = try MorphVirtualComputer.resolvePath("workspace/", nodeHome: tempRoot)
        XCTAssertEqual(resolvedRootSlash.path, canonicalWorkspace.path)

        // Traversal and host escapes must still be rejected even with a leading workspace/ prefix.
        for badPath in ["workspace/../../etc/passwd", "workspace/../../../tmp/escape", "/etc/passwd"] {
            XCTAssertThrowsError(try MorphVirtualComputer.resolvePath(badPath, nodeHome: tempRoot), "Must reject \(badPath)") { error in
                guard case MorphVirtualComputerError.pathOutsideJail = error else {
                    return XCTFail("Expected pathOutsideJail for \(badPath), got \(error)")
                }
            }
        }
    }

    func testContentEditableTypingAndReadPageValueReporting() async {
        let browser = MorphSandboxBrowser(websiteDataStore: .nonPersistent())
        let html = """
        <!doctype html>
        <html>
          <head><title>Compose Mail</title></head>
          <body>
            <div id="composer" role="textbox" aria-label="Message Body" contenteditable="true" style="width:400px;height:120px;border:1px solid #ccc;">Old draft</div>
            <div id="plainEditor" contenteditable="plaintext-only" aria-label="Notes" style="width:300px;height:60px;"></div>
            <script>
              window.__inputEvents = 0;
              document.getElementById('composer').addEventListener('input', () => { window.__inputEvents += 1; });
            </script>
          </body>
        </html>
        """
        let load = await browser.loadHTML(html)
        XCTAssertTrue(load.ok, load.summary)

        let typeRes = await browser.typeText(selector: "Message Body", text: "Hello from Morph SPA!", submit: false)
        XCTAssertTrue(typeRes.ok, typeRes.summary)
        XCTAssertTrue(typeRes.summary.contains("[observation_id: obs-"), typeRes.summary)

        let readRes = await browser.readPage()
        XCTAssertTrue(readRes.ok, readRes.summary)
        XCTAssertTrue(readRes.summary.contains("contenteditable"), readRes.summary)
        XCTAssertTrue(readRes.summary.contains("value=\"Hello from Morph SPA!\""), readRes.summary)
        XCTAssertFalse(readRes.summary.contains("Old draft"), "Replaced contenteditable text should not retain old text")

        let inputCount = try? await browser.evaluateJS("window.__inputEvents") as? Int
        XCTAssertGreaterThanOrEqual(inputCount ?? 0, 1, "contenteditable typing must dispatch input event")
    }

    func testReadPageViewportFirstOrderingAndScrollMetrics() async {
        let browser = MorphSandboxBrowser(websiteDataStore: .nonPersistent())
        let html = """
        <!doctype html>
        <html>
          <head><title>Viewport Test</title></head>
          <body style="margin:0;padding:0;">
            <div style="position:absolute;top:2400px;left:20px;">
              <button id="offscreenFirst">Offscreen DOM First</button>
            </div>
            <div style="position:fixed;top:20px;left:20px;">
              <button id="visibleSecond" title="Compose Tip" data-tooltip="New Message">Visible Viewport Control</button>
            </div>
            <div style="height:2800px;"></div>
          </body>
        </html>
        """
        let load = await browser.loadHTML(html)
        XCTAssertTrue(load.ok, load.summary)

        let readRes = await browser.readPage()
        XCTAssertTrue(readRes.ok, readRes.summary)
        XCTAssertTrue(readRes.summary.contains("Scroll: Y=0px / total="), readRes.summary)
        XCTAssertTrue(readRes.summary.contains("canScrollDown=true"), readRes.summary)
        XCTAssertTrue(readRes.summary.contains("canScrollUp=false"), readRes.summary)
        XCTAssertTrue(readRes.summary.contains("title=\"Compose Tip\""), readRes.summary)
        XCTAssertTrue(readRes.summary.contains("tooltip=\"New Message\""), readRes.summary)

        guard let elementsHeader = readRes.summary.range(of: "Interactive Elements:") else {
            return XCTFail("Missing Interactive Elements section in \(readRes.summary)")
        }
        let elementsSection = String(readRes.summary[elementsHeader.upperBound...])
        let visibleRange = elementsSection.range(of: "[0] button | text=\"Visible Viewport Control\"")
        let offscreenRange = elementsSection.range(of: "[1] button | text=\"Offscreen DOM First\"")
        XCTAssertNotNil(visibleRange, "Expected Visible Viewport Control at [0], got:\n\(elementsSection)")
        XCTAssertNotNil(offscreenRange, "Expected Offscreen DOM First at [1], got:\n\(elementsSection)")
        if let v = visibleRange, let o = offscreenRange {
            XCTAssertLessThan(v.lowerBound, o.lowerBound, "In-viewport controls must be indexed before offscreen elements")
        }
    }

    func testScrollFallsBackToInnerScrollableContainer() async {
        let browser = MorphSandboxBrowser(websiteDataStore: .nonPersistent())
        let html = """
        <!doctype html>
        <html>
          <head><title>SPA Pane</title></head>
          <body style="margin:0;overflow:hidden;height:100vh;">
            <div id="inboxPane" style="width:900px;height:600px;overflow-y:auto;">
              <div style="height:2400px;">Thread list content</div>
            </div>
          </body>
        </html>
        """
        let load = await browser.loadHTML(html)
        XCTAssertTrue(load.ok, load.summary)

        let scrollRes = await browser.scroll(deltaY: 420)
        XCTAssertTrue(scrollRes.ok, scrollRes.summary)
        XCTAssertTrue(scrollRes.summary.contains("[observation_id: obs-"), scrollRes.summary)
        XCTAssertTrue(scrollRes.summary.contains("target=inner_container"), scrollRes.summary)
        XCTAssertTrue(scrollRes.summary.contains("scrollY=420"), scrollRes.summary)
    }

    func testClickWalksUpFromNestedSpanAndReturnsObservationID() async {
        let browser = MorphSandboxBrowser(websiteDataStore: .nonPersistent())
        let html = """
        <!doctype html>
        <html>
          <head><title>Nested Click</title></head>
          <body>
            <button id="sendBtn" onclick="window.__clicked = true; document.getElementById('status').innerText = 'Sent!';">
              <span id="nestedLabel">Send Mail</span>
            </button>
            <div id="status">Idle</div>
          </body>
        </html>
        """
        let load = await browser.loadHTML(html)
        XCTAssertTrue(load.ok, load.summary)

        let clickRes = await browser.click(target: "#nestedLabel")
        XCTAssertTrue(clickRes.ok, clickRes.summary)
        XCTAssertTrue(clickRes.summary.contains("[observation_id: obs-"), clickRes.summary)
        XCTAssertTrue(clickRes.summary.contains("Clicked button:"), "Clicking nested <span> must walk up to <button>: \(clickRes.summary)")
        XCTAssertTrue(clickRes.summary.contains("Sent!"), "Post-action snippet should include updated text: \(clickRes.summary)")

        let wasClicked = try? await browser.evaluateJS("Boolean(window.__clicked)") as? Bool
        XCTAssertEqual(wasClicked, true)
    }

    func testPressKeySupportsCmdModifierAndReturnsObservationID() async {
        let browser = MorphSandboxBrowser(websiteDataStore: .nonPersistent())
        let html = """
        <!doctype html>
        <html>
          <head><title>Shortcut Test</title></head>
          <body>
            <textarea id="draft"></textarea>
            <script>
              const ta = document.getElementById('draft');
              ta.focus();
              ta.addEventListener('keydown', (e) => {
                if (e.metaKey && e.key === 'Enter') {
                  window.__shortcutFired = 'cmd+enter';
                }
              });
            </script>
          </body>
        </html>
        """
        let load = await browser.loadHTML(html)
        XCTAssertTrue(load.ok, load.summary)

        let keyRes = await browser.pressKey(key: "Cmd+Enter")
        XCTAssertTrue(keyRes.ok, keyRes.summary)
        XCTAssertTrue(keyRes.summary.contains("[observation_id: obs-"), keyRes.summary)
        let fired = try? await browser.evaluateJS("window.__shortcutFired") as? String
        XCTAssertEqual(fired, "cmd+enter")
    }

    func testTwoStepEmailLoginWallAndOnSignInCompletedCallback() async throws {
        let browser = MorphSandboxBrowser(websiteDataStore: .nonPersistent())
        var callbackCount = 0
        browser.onSignInCompleted = {
            callbackCount += 1
        }

        let emailStepHTML = """
        <!doctype html>
        <html>
          <head><title>Sign in — Workspace</title></head>
          <body>
            <main>
              <h1>Sign in</h1>
              <p>Use your Google Account to continue to Gmail</p>
              <form>
                <input type="email" name="identifier" placeholder="Email or phone" />
                <button type="submit">Next</button>
              </form>
            </main>
          </body>
        </html>
        """
        let loadRes = await browser.loadHTML(emailStepHTML)
        XCTAssertTrue(loadRes.ok, loadRes.summary)
        XCTAssertTrue(browser.needsUserSignIn, "Two-step email-only login wall must trigger needsUserSignIn")
        XCTAssertTrue(loadRes.summary.contains("NEEDS_SIGN_IN"), loadRes.summary)

        _ = try await browser.evaluateJS("document.title = 'Inbox'; document.body.innerHTML = '<h1>Inbox</h1><button>Sign out</button>';")
        let signedIn = await browser.completeSignInHandoff()
        XCTAssertTrue(signedIn)
        XCTAssertEqual(callbackCount, 1, "completeSignInHandoff() must invoke onSignInCompleted when signed in")
    }

    func testViewerFrameIgnoresOffscreenSavedFrame() {
        let visible = NSRect(x: 0, y: 0, width: 1512, height: 945)
        let offscreenSaved = NSStringFromRect(NSRect(x: 4000, y: 2000, width: 1080, height: 700))
        let resolved = MorphSandboxBrowser.resolvedInitialViewerFrame(
            visibleFrame: visible,
            spotlightFrame: nil,
            savedFrameString: offscreenSaved
        )
        XCTAssertTrue(visible.intersects(resolved), "Offscreen saved frame must fall back to visible screen frame")
        XCTAssertLessThan(resolved.origin.x, visible.maxX)
    }

    func testActionsReturnCompactObservationAndDOMSettleIsFastOnStaticDOM() async throws {
        let browser = MorphSandboxBrowser(websiteDataStore: .nonPersistent())
        let html = """
        <!doctype html>
        <html>
          <head><title>Action Observation</title></head>
          <body style="margin:0;height:2400px;">
            <form onsubmit="event.preventDefault(); document.getElementById('status').innerText='Submitted:' + document.getElementById('q').value;">
              <input id="q" type="text" placeholder="Search" />
              <button id="go" type="button" onclick="document.getElementById('status').innerText='Clicked'; document.getElementById('next').style.display='inline-block';">Go</button>
              <button id="next" type="button" style="display:none;">Next</button>
            </form>
            <div id="status">Idle</div>
            <div style="margin-top:1400px;"><button id="bottomBtn">Bottom Action</button></div>
          </body>
        </html>
        """
        let jailedHTML = MorphMiniComputer.provisionNode().tmpURL
            .appendingPathComponent("action_obs_\(UUID().uuidString).html")
        try html.write(to: jailedHTML, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: jailedHTML) }

        // 1. open() returns [observation_id: obs-N] and compact [idx] elements directly.
        let openRes = await browser.open(urlString: jailedHTML.absoluteString)
        XCTAssertTrue(openRes.ok, openRes.summary)
        XCTAssertTrue(openRes.summary.contains("[observation_id: obs-"), openRes.summary)
        XCTAssertTrue(openRes.summary.contains("[0]"), openRes.summary)
        XCTAssertTrue(openRes.summary.contains("Interactive Elements:"), openRes.summary)

        // 2. awaitDOMSettle completes quickly (< 400ms) on static/settled DOM.
        let settleStart = ContinuousClock.now
        await browser.awaitDOMSettle(idleMs: 120, maxMs: 600)
        let settleElapsed = settleStart.duration(to: ContinuousClock.now)
        let settleMs = Double(settleElapsed.components.seconds) * 1000.0
            + Double(settleElapsed.components.attoseconds) / 1e15
        XCTAssertLessThan(settleMs, 400.0, "awaitDOMSettle on static DOM took \(settleMs)ms")

        // 3. click() using [idx] returned by open() succeeds without readPage(), and returns new [idx] elements.
        let clickRes = await browser.click(target: "[1]", observationID: browser.currentObservationID)
        XCTAssertTrue(clickRes.ok, clickRes.summary)
        XCTAssertTrue(clickRes.summary.contains("[observation_id: obs-"), clickRes.summary)
        XCTAssertTrue(clickRes.summary.contains("Clicked"), clickRes.summary)
        XCTAssertTrue(clickRes.summary.contains("Next"), clickRes.summary)
        XCTAssertTrue(clickRes.summary.contains("[2]"), clickRes.summary)

        // 4. typeText(submit: true) returns [observation_id: obs-N] and compact [idx] elements directly.
        let typeRes = await browser.typeText(selector: "[0]", text: "fast", submit: true, observationID: browser.currentObservationID)
        XCTAssertTrue(typeRes.ok, typeRes.summary)
        XCTAssertTrue(typeRes.summary.contains("[observation_id: obs-"), typeRes.summary)
        XCTAssertTrue(typeRes.summary.contains("[0]"), typeRes.summary)
        XCTAssertTrue(typeRes.summary.contains("Interactive Elements:"), typeRes.summary)

        // 5. scroll() returns [observation_id: obs-N] and compact [idx] elements directly.
        let scrollRes = await browser.scroll(deltaY: 1200)
        XCTAssertTrue(scrollRes.ok, scrollRes.summary)
        XCTAssertTrue(scrollRes.summary.contains("[observation_id: obs-"), scrollRes.summary)
        XCTAssertTrue(scrollRes.summary.contains("[0]"), scrollRes.summary)
        XCTAssertTrue(scrollRes.summary.contains("Bottom Action"), scrollRes.summary)
    }

    func testSavedViewerFrameOverlappingSpotlightIsRepositionedWithoutOverlap() {
        let visible = NSRect(x: 0, y: 0, width: 1440, height: 840)
        let spotlight = NSRect(x: 490, y: 740, width: 460, height: 90)
        let overlappingSaved = NSStringFromRect(NSRect(x: 180, y: 100, width: 1080, height: 700))

        let resolved = MorphSandboxBrowser.resolvedInitialViewerFrame(
            visibleFrame: visible,
            spotlightFrame: spotlight,
            savedFrameString: overlappingSaved,
            screenFrame: NSRect(x: 0, y: 0, width: 1440, height: 900)
        )
        XCTAssertLessThanOrEqual(resolved.maxY, spotlight.minY - 14.0)
        XCTAssertGreaterThanOrEqual(resolved.minY, visible.minY + 16.0)
    }

    func testViewerFramePlacesAboveSpotlightWhenDraggedLow() {
        let visible = NSRect(x: 0, y: 0, width: 1440, height: 840)
        let lowSpotlight = NSRect(x: 490, y: 30, width: 460, height: 90)

        let resolved = MorphSandboxBrowser.resolvedInitialViewerFrame(
            visibleFrame: visible,
            spotlightFrame: lowSpotlight,
            savedFrameString: nil,
            screenFrame: NSRect(x: 0, y: 0, width: 1440, height: 900)
        )
        XCTAssertGreaterThanOrEqual(resolved.minY, lowSpotlight.maxY + 14.0)
        XCTAssertLessThanOrEqual(resolved.maxY, visible.maxY - 16.0)
    }
}
