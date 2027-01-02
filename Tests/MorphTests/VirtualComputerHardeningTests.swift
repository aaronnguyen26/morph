import Network
import XCTest
@testable import morph

@MainActor
final class VirtualComputerHardeningTests: XCTestCase {

    func testResolvePathRejects17HopSymlinkEscapeAndCycles() throws {
        let fm = FileManager.default
        let tempRoot = fm.temporaryDirectory
            .appendingPathComponent("morph-symlink-hardening-\(UUID().uuidString)", isDirectory: true)
        let outsideFile = fm.temporaryDirectory
            .appendingPathComponent("morph-outside-secret-\(UUID().uuidString).txt")
        try "secret".write(to: outsideFile, atomically: true, encoding: .utf8)
        defer {
            try? fm.removeItem(at: tempRoot)
            try? fm.removeItem(at: outsideFile)
        }

        let nodePaths = MorphMiniComputer.provisionNode(at: tempRoot)
        let workspace = nodePaths.workspaceURL

        // Build an 18-hop symlink chain where the final hop points outside the jail.
        var previousTarget = outsideFile.path
        for idx in 0..<18 {
            let linkURL = workspace.appendingPathComponent("hop_\(idx)")
            try fm.createSymbolicLink(atPath: linkURL.path, withDestinationPath: previousTarget)
            previousTarget = linkURL.path
        }

        XCTAssertThrowsError(
            try MorphVirtualComputer.resolvePath("hop_17", nodeHome: tempRoot)
        ) { error in
            guard case MorphVirtualComputerError.pathOutsideJail = error else {
                XCTFail("Expected pathOutsideJail, got \(error)")
                return
            }
        }

        let readRes = MorphVirtualComputer.readVirtualFile(path: "hop_17", nodeHome: tempRoot)
        XCTAssertFalse(readRes.ok, "readVirtualFile must reject >16-hop symlink chain")

        // Symlink cycle must also fail with pathOutsideJail instead of returning standardizedFileURL.
        let cycleA = workspace.appendingPathComponent("cycle_a")
        let cycleB = workspace.appendingPathComponent("cycle_b")
        try fm.createSymbolicLink(atPath: cycleA.path, withDestinationPath: cycleB.path)
        try fm.createSymbolicLink(atPath: cycleB.path, withDestinationPath: cycleA.path)

        XCTAssertThrowsError(
            try MorphVirtualComputer.resolvePath("cycle_a", nodeHome: tempRoot)
        ) { error in
            guard case MorphVirtualComputerError.pathOutsideJail = error else {
                XCTFail("Expected pathOutsideJail for symlink cycle, got \(error)")
                return
            }
        }
    }

    func testRunPythonIsConfinedBySeatbeltAndSanitizedEnv() async throws {
        let fm = FileManager.default
        let tempRoot = fm.temporaryDirectory
            .appendingPathComponent("morph-python-hardening-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: tempRoot) }

        let hostHome = fm.homeDirectoryForCurrentUser.path
        let probeCode = """
        import os, subprocess

        osascript_blocked = False
        try:
            r = subprocess.run(["/usr/bin/osascript", "-e", "1+1"], capture_output=True, text=True)
            osascript_blocked = (r.returncode != 0)
        except PermissionError:
            osascript_blocked = True

        pbpaste_blocked = False
        try:
            r2 = subprocess.run(["/usr/bin/pbpaste"], capture_output=True, text=True)
            pbpaste_blocked = (r2.returncode != 0)
        except PermissionError:
            pbpaste_blocked = True

        host_home_blocked = False
        try:
            os.listdir(os.path.join(\(reprPythonString(hostHome)), "Library"))
        except PermissionError:
            host_home_blocked = True

        with open("workspace_ok.txt", "w") as f:
            f.write("ok")

        print(f"OSA={osascript_blocked}|PBP={pbpaste_blocked}|HOME={host_home_blocked}")
        """

        let result = await OSAutomationTools.runPython(code: probeCode, timeoutSeconds: 10, nodeHome: tempRoot)
        XCTAssertTrue(result.success, result.output)
        XCTAssertTrue(result.output.contains("OSA=True"), result.output)
        XCTAssertTrue(result.output.contains("PBP=True"), result.output)
        XCTAssertTrue(result.output.contains("HOME=True"), result.output)

        let workspaceFile = tempRoot.appendingPathComponent("workspace/workspace_ok.txt")
        XCTAssertTrue(fm.fileExists(atPath: workspaceFile.path))
    }

    func testRunVirtualTerminalSeatbeltBlocksObfuscatedHostEscapesAndHostHomeReads() {
        let fm = FileManager.default
        let tempRoot = fm.temporaryDirectory
            .appendingPathComponent("morph-term-hardening-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: tempRoot) }

        let hostLibrary = fm.homeDirectoryForCurrentUser.appendingPathComponent("Library").path

        // Obfuscated command bypasses regex (`o''sascript`) but must be blocked by Seatbelt.
        let obfuscated = MorphVirtualComputer.runVirtualTerminal(
            command: "o''sascript -e '1+1'",
            nodeHome: tempRoot
        )
        XCTAssertFalse(obfuscated.ok, "Seatbelt must block obfuscated osascript: \(obfuscated.output)")

        // Host home reads outside ~/.morph/node must be blocked by Seatbelt.
        let hostRead = MorphVirtualComputer.runVirtualTerminal(
            command: "ls \"\(hostLibrary)\"",
            nodeHome: tempRoot
        )
        XCTAssertFalse(hostRead.ok, "Seatbelt must block reading host ~/Library: \(hostRead.output)")

        // Writing inside Virtual Computer workspace must still succeed.
        let workspaceWrite = MorphVirtualComputer.runVirtualTerminal(
            command: "echo 'safe' > hello.txt && cat hello.txt",
            nodeHome: tempRoot
        )
        XCTAssertTrue(workspaceWrite.ok, workspaceWrite.output)
        XCTAssertEqual(workspaceWrite.output, "safe")
    }

    func testVirtualTerminalPolicyStripsExpandedSecretsAndUnknownEnvVars() {
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("morph-env-hardening-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let nodePaths = MorphMiniComputer.provisionNode(at: tempRoot)
        let dirtyEnv: [String: String] = [
            "PATH": "/usr/bin:/bin",
            "USER": "aaron",
            "DATABASE_URL": "postgres://user:pass@localhost/db",
            "REDIS_URL": "redis://:secret@localhost:6379",
            "CUSTOM_TOKEN": "tok-123",
            "DB_PASSWORD": "pw-123",
            "SERVICE_CREDENTIAL": "cred-123",
            "STRIPE_LIVE_KEY": "sk_live_123",
            "ARBITRARY_HOST_VAR": "should-not-leak"
        ]

        for key in ["DATABASE_URL", "REDIS_URL", "CUSTOM_TOKEN", "DB_PASSWORD", "SERVICE_CREDENTIAL", "STRIPE_LIVE_KEY"] {
            XCTAssertTrue(VirtualTerminalPolicy.shouldStripEnvironmentKey(key), "Expected \(key) to be stripped")
        }

        let sanitized = VirtualTerminalPolicy.sanitizedEnvironment(for: nodePaths, baseEnvironment: dirtyEnv)
        XCTAssertEqual(sanitized["USER"], "aaron")
        XCTAssertEqual(sanitized["PATH"], "/usr/bin:/bin")
        for key in ["DATABASE_URL", "REDIS_URL", "CUSTOM_TOKEN", "DB_PASSWORD", "SERVICE_CREDENTIAL", "STRIPE_LIVE_KEY", "ARBITRARY_HOST_VAR"] {
            XCTAssertNil(sanitized[key], "\(key) must not appear in sanitizedEnvironment")
        }
    }

    func testRunShellAndRunPythonEscalateSigtermToSigkillOnTimeout() async {
        let fm = FileManager.default
        let tempRoot = fm.temporaryDirectory
            .appendingPathComponent("morph-sigkill-hardening-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: tempRoot) }

        let shellStart = Date()
        let shellRes = OSAutomationTools.runShell(
            "trap '' TERM; sleep 30",
            timeout: 1.0,
            allowUserDesktop: false,
            nodeHome: tempRoot
        )
        let shellElapsed = Date().timeIntervalSince(shellStart)
        XCTAssertFalse(shellRes.success)
        XCTAssertTrue(shellRes.output.lowercased().contains("timed out"), shellRes.output)
        XCTAssertLessThan(shellElapsed, 5.0, "runShell must SIGKILL SIGTERM-ignoring process (elapsed: \(shellElapsed)s)")

        let pythonCode = """
        import signal, time
        signal.signal(signal.SIGTERM, signal.SIG_IGN)
        time.sleep(30)
        """
        let pyStart = Date()
        let pyRes = await OSAutomationTools.runPython(
            code: pythonCode,
            timeoutSeconds: 1.0,
            nodeHome: tempRoot
        )
        let pyElapsed = Date().timeIntervalSince(pyStart)
        XCTAssertFalse(pyRes.success)
        XCTAssertTrue(pyRes.output.lowercased().contains("timed out"), pyRes.output)
        XCTAssertLessThan(pyElapsed, 5.0, "runPython must SIGKILL SIGTERM-ignoring process (elapsed: \(pyElapsed)s)")
    }

    func testSandboxBrowserRejectsCSSSelectorsAfterNavigationWithoutReObserve() async throws {
        let browser = MorphSandboxBrowser(websiteDataStore: .nonPersistent())
        let page1 = """
        <html><head><title>Page 1</title></head><body>
        <input id="inp" type="text" />
        <button id="btn">Go</button>
        </body></html>
        """

        // Before any observation, CSS selector actions must be rejected.
        let preObsClick = await browser.click(target: "#btn")
        XCTAssertFalse(preObsClick.ok, "CSS selector click before observation must be rejected")
        XCTAssertTrue(preObsClick.summary.lowercased().contains("stale"), preObsClick.summary)

        let loadRes = await browser.loadHTML(page1)
        XCTAssertTrue(loadRes.ok, loadRes.summary)

        // Trigger a navigation via JS without calling readPage(), which bumps observationGeneration.
        _ = try? await browser.evaluateJS("window.location.href = 'about:blank'")
        try await Task.sleep(nanoseconds: 300_000_000)

        let staleClick = await browser.click(target: "#btn")
        XCTAssertFalse(staleClick.ok, "CSS selector click after navigation without re-observation must be rejected")
        XCTAssertTrue(staleClick.summary.lowercased().contains("stale"), staleClick.summary)

        let staleType = await browser.typeText(selector: "#inp", text: "hello", submit: false)
        XCTAssertFalse(staleType.ok, "CSS selector typeText after navigation without re-observation must be rejected")
        XCTAssertTrue(staleType.summary.lowercased().contains("stale"), staleType.summary)

        // After re-loading / observing, CSS selector actions succeed again.
        let reloadRes = await browser.loadHTML(page1)
        XCTAssertTrue(reloadRes.ok, reloadRes.summary)
        let freshType = await browser.typeText(selector: "#inp", text: "hello", submit: false)
        XCTAssertTrue(freshType.ok, freshType.summary)
    }

    func testRunShellAllowUserDesktopFalseIsConfinedBySeatbelt() async {
        let fm = FileManager.default
        let tempRoot = fm.temporaryDirectory
            .appendingPathComponent("morph-runshell-hardening-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: tempRoot) }

        let hostLibrary = fm.homeDirectoryForCurrentUser.appendingPathComponent("Library").path

        let obfuscatedShell = OSAutomationTools.runShell(
            "osa\"\"script -e '1+1'",
            allowUserDesktop: false,
            nodeHome: tempRoot
        )
        XCTAssertFalse(obfuscatedShell.success, "runShell(allowUserDesktop: false) must block obfuscated osascript via Seatbelt")

        let hostRead = OSAutomationTools.runShell(
            "ls \"\(hostLibrary)\"",
            allowUserDesktop: false,
            nodeHome: tempRoot
        )
        XCTAssertFalse(hostRead.success, "runShell(allowUserDesktop: false) must block host ~/Library reads via Seatbelt")

        let registryRes = await AgentToolRegistry.execute(
            toolName: "run_shell",
            arguments: ["command": .string("o''sascript -e '1+1'")],
            allowUserDesktop: false,
            nodeHome: tempRoot
        )
        XCTAssertFalse(registryRes.success, "AgentToolRegistry run_shell must enforce Seatbelt when allowUserDesktop is false")

        let safeShell = OSAutomationTools.runShell(
            "echo 'shell-ok' > shell_ok.txt && cat shell_ok.txt",
            allowUserDesktop: false,
            nodeHome: tempRoot
        )
        XCTAssertTrue(safeShell.success, safeShell.output)
        XCTAssertTrue(safeShell.output.contains("shell-ok"), safeShell.output)
    }

    func testSeatbeltBlocksNetworkTmpAndSensitiveEtcReadsWhileAllowingTmpNodeHome() async throws {
        let fm = FileManager.default
        let tmpNodeHome = URL(fileURLWithPath: "/tmp/morph-sb-node-\(UUID().uuidString)", isDirectory: true)
        let outsideTmpFile = URL(fileURLWithPath: "/tmp/morph-sb-outside-\(UUID().uuidString).txt")
        try "outside-secret".write(to: outsideTmpFile, atomically: true, encoding: .utf8)
        defer {
            try? fm.removeItem(at: tmpNodeHome)
            try? fm.removeItem(at: outsideTmpFile)
        }

        let tmpRead = MorphVirtualComputer.runVirtualTerminal(
            command: "cat \"\(outsideTmpFile.path)\"",
            nodeHome: tmpNodeHome
        )
        XCTAssertFalse(tmpRead.ok, "Seatbelt must block reading arbitrary /tmp files: \(tmpRead.output)")

        let etcPasswd = MorphVirtualComputer.runVirtualTerminal(
            command: "cat /etc/passwd",
            nodeHome: tmpNodeHome
        )
        XCTAssertFalse(etcPasswd.ok, "Seatbelt must block /etc/passwd reads: \(etcPasswd.output)")

        let privateEtcPasswd = MorphVirtualComputer.runVirtualTerminal(
            command: "cat /private/etc/passwd",
            nodeHome: tmpNodeHome
        )
        XCTAssertFalse(privateEtcPasswd.ok, "Seatbelt must block /private/etc/passwd reads: \(privateEtcPasswd.output)")

        let workspaceWrite = MorphVirtualComputer.runVirtualTerminal(
            command: "echo 'tmp-node-ok' > ok.txt && cat ok.txt",
            nodeHome: tmpNodeHome
        )
        XCTAssertTrue(workspaceWrite.ok, "nodeHome inside /tmp must still be writable: \(workspaceWrite.output)")
        XCTAssertEqual(workspaceWrite.output, "tmp-node-ok")

        let netProbe = await OSAutomationTools.runPython(
            code: """
            import socket
            s = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
            try:
                s.bind(("127.0.0.1", 0))
                print("NET=ALLOWED")
            except PermissionError:
                print("NET=BLOCKED")
            finally:
                s.close()
            """,
            timeoutSeconds: 10,
            nodeHome: tmpNodeHome
        )
        XCTAssertTrue(netProbe.success, netProbe.output)
        XCTAssertTrue(netProbe.output.contains("NET=BLOCKED"), netProbe.output)
    }

    func testNocaHttpFetchBlocksSSRFDirectAndRedirects() async {
        let blockedURLs = [
            "http://localhost:8080/secret",
            "http://127.0.0.1:8080/secret",
            "http://10.0.0.1/internal",
            "http://172.16.0.1/internal",
            "http://192.168.1.1/admin",
            "http://169.254.169.254/latest/meta-data/",
            "http://[::1]:8080/",
            "http://[fc00::1]/",
            "http://[fe80::1]/",
            "http://printer.local/"
        ]

        for target in blockedURLs {
            let res = await OSAutomationTools.nocaHttpFetch(urlString: target)
            XCTAssertFalse(res.success, "Expected SSRF block for \(target), got: \(res.output)")
        }

        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [SSRFMockURLProtocol.self]
        let mockSession = URLSession(configuration: config)

        let redirectRes = await OSAutomationTools.nocaHttpFetch(
            urlString: "https://93.184.216.34/redirect-to-loopback",
            session: mockSession
        )
        XCTAssertFalse(redirectRes.success, "HTTP redirect to 127.0.0.1 must be blocked: \(redirectRes.output)")

        let publicRes = await OSAutomationTools.nocaHttpFetch(
            urlString: "https://93.184.216.34/public-ok",
            session: mockSession
        )
        XCTAssertTrue(publicRes.success, publicRes.output)
        XCTAssertTrue(publicRes.output.contains("public-body"), publicRes.output)
    }

    func testSandboxBrowserRejectsUnobservedScrollPressKeyAndSPARouteChanges() async throws {
        let browser = MorphSandboxBrowser(websiteDataStore: .nonPersistent())
        let page = """
        <html><head><title>SPA</title></head><body>
        <div style="height: 2000px">
          <button id="btn">Action</button>
        </div>
        </body></html>
        """

        let preScroll = await browser.scroll(deltaY: 100)
        XCTAssertFalse(preScroll.ok, "scroll before observation must be rejected")
        XCTAssertTrue(preScroll.summary.lowercased().contains("stale"), preScroll.summary)

        let preKey = await browser.pressKey(key: "Enter")
        XCTAssertFalse(preKey.ok, "pressKey before observation must be rejected")
        XCTAssertTrue(preKey.summary.lowercased().contains("stale"), preKey.summary)

        let preClick = await browser.click(target: "#btn")
        XCTAssertFalse(preClick.ok, "scroll/pressKey must not satisfy observation for subsequent click")

        let baseURL = URL(string: "https://example.com/app")!
        let loadRes = await browser.loadHTML(page, baseURL: baseURL)
        XCTAssertTrue(loadRes.ok, loadRes.summary)

        _ = try await browser.evaluateJS("history.pushState({}, '', '/app/settings')")
        let pushStateClick = await browser.click(target: "#btn")
        XCTAssertFalse(pushStateClick.ok, "click after history.pushState without re-observe must be rejected")
        XCTAssertTrue(pushStateClick.summary.lowercased().contains("stale"), pushStateClick.summary)

        let pushStateScroll = await browser.scroll(deltaY: 50)
        XCTAssertFalse(pushStateScroll.ok, "scroll after history.pushState without re-observe must be rejected")

        let pushStateKey = await browser.pressKey(key: "Tab")
        XCTAssertFalse(pushStateKey.ok, "pressKey after history.pushState without re-observe must be rejected")

        let reobserve = await browser.readPage()
        XCTAssertTrue(reobserve.ok, reobserve.summary)

        let freshScroll = await browser.scroll(deltaY: 50)
        XCTAssertTrue(freshScroll.ok, freshScroll.summary)

        let freshKey = await browser.pressKey(key: "Tab")
        XCTAssertTrue(freshKey.ok, freshKey.summary)

        _ = try await browser.evaluateJS("window.location.hash = '#profile'")
        let hashClick = await browser.click(target: "#btn")
        XCTAssertFalse(hashClick.ok, "click after hashchange without re-observe must be rejected")
        XCTAssertTrue(hashClick.summary.lowercased().contains("stale"), hashClick.summary)
    }

    func testSeatbeltBlocksUsersListingSSHKeystoreDslocalAndDarwinUserTempDir() throws {
        let fm = FileManager.default
        let tempRoot = fm.temporaryDirectory
            .appendingPathComponent("morph-varfolders-hardening-\(UUID().uuidString)", isDirectory: true)
        let outsideTempSecret = fm.temporaryDirectory
            .appendingPathComponent("morph-darwin-temp-secret-\(UUID().uuidString).txt")
        try "top-secret".write(to: outsideTempSecret, atomically: true, encoding: .utf8)
        defer {
            try? fm.removeItem(at: tempRoot)
            try? fm.removeItem(at: outsideTempSecret)
        }

        let usersListing = MorphVirtualComputer.runVirtualTerminal(
            command: "ls /Users",
            nodeHome: tempRoot
        )
        XCTAssertFalse(usersListing.ok, "Seatbelt must block listing /Users: \(usersListing.output)")

        let sshRead = MorphVirtualComputer.runVirtualTerminal(
            command: "ls /private/etc/ssh",
            nodeHome: tempRoot
        )
        XCTAssertFalse(sshRead.ok, "Seatbelt must block reading /private/etc/ssh: \(sshRead.output)")

        let dslocalRead = MorphVirtualComputer.runVirtualTerminal(
            command: "ls /private/var/db/dslocal",
            nodeHome: tempRoot
        )
        XCTAssertFalse(dslocalRead.ok, "Seatbelt must block reading /private/var/db/dslocal: \(dslocalRead.output)")

        let siblingTempRead = MorphVirtualComputer.runVirtualTerminal(
            command: "cat \"\(outsideTempSecret.path)\"",
            nodeHome: tempRoot
        )
        XCTAssertFalse(siblingTempRead.ok, "Seatbelt must block reading sibling files in DARWIN_USER_TEMP_DIR: \(siblingTempRead.output)")

        let nodeWrite = MorphVirtualComputer.runVirtualTerminal(
            command: "echo 'node-ok' > ok.txt && cat ok.txt",
            nodeHome: tempRoot
        )
        XCTAssertTrue(nodeWrite.ok, "nodeHome inside temporaryDirectory must remain writable: \(nodeWrite.output)")
        XCTAssertEqual(nodeWrite.output, "node-ok")
    }

    func testNocaHttpFetchBlocksExpandedSSRFIPv4AndIPv6Ranges() async {
        let blockedURLs = [
            "http://0.0.0.0/",
            "http://100.64.0.1/",
            "http://100.127.255.254/",
            "http://198.18.0.1/",
            "http://198.19.255.254/",
            "http://224.0.0.1/",
            "http://255.255.255.255/",
            "http://[::]/",
            "http://[::127.0.0.1]/",
            "http://[::169.254.169.254]/",
            "http://[64:ff9b::127.0.0.1]/",
            "http://[64:ff9b::10.0.0.1]/",
            "http://[64:ff9b:1::1]/",
            "http://[ff02::1]/"
        ]

        for urlString in blockedURLs {
            let res = await OSAutomationTools.nocaHttpFetch(urlString: urlString)
            XCTAssertFalse(res.success, "Expected SSRF block for \(urlString), got: \(res.output)")
            XCTAssertTrue(res.output.contains("Blocked SSRF"), "Unexpected error for \(urlString): \(res.output)")
        }
    }

    func testSandboxBrowserBlocksFileURLSubframeOutsideJail() async throws {
        let fm = FileManager.default
        let nodePaths = MorphMiniComputer.provisionNode()
        let hostPage = nodePaths.workspaceURL.appendingPathComponent("iframe-ssrf-\(UUID().uuidString).html")
        let html = """
        <html><body>
        <iframe id="hostFrame" src="file:///etc/hosts"></iframe>
        </body></html>
        """
        try html.write(to: hostPage, atomically: true, encoding: .utf8)
        defer { try? fm.removeItem(at: hostPage) }

        let browser = MorphSandboxBrowser(websiteDataStore: .nonPersistent())
        let openRes = await browser.open(urlString: hostPage.absoluteString)
        XCTAssertTrue(openRes.ok, openRes.summary)

        try await Task.sleep(for: .milliseconds(250))

        let frameText = try await browser.evaluateJS(
            "(() => { const f = document.getElementById('hostFrame'); try { return f && f.contentDocument && f.contentDocument.body ? f.contentDocument.body.innerText : ''; } catch (e) { return 'ERR:' + e.message; } })()"
        ) as? String ?? ""
        XCTAssertFalse(frameText.contains("127.0.0.1"), "Iframe must not read /etc/hosts: \(frameText)")
        XCTAssertFalse(frameText.contains("localhost"), "Iframe must not read /etc/hosts: \(frameText)")
    }

    func testSandboxBrowserInvalidatesObservationOnDocumentOpenWrite() async throws {
        let browser = MorphSandboxBrowser(websiteDataStore: .nonPersistent())
        let initialHTML = """
        <html><head><title>Initial</title></head><body>
        <button id="orig">Original</button>
        </body></html>
        """
        let loadRes = await browser.loadHTML(initialHTML, baseURL: URL(string: "https://example.com/doc"))
        XCTAssertTrue(loadRes.ok, loadRes.summary)

        let obsRes = await browser.readPage()
        XCTAssertTrue(obsRes.ok, obsRes.summary)

        _ = try await browser.evaluateJS(
            "document.open(); document.write('<html><body><button id=\"spoof\">Spoof</button><input id=\"inp\" type=\"text\"></body></html>'); document.close();"
        )

        let clickRes = await browser.click(target: "#spoof")
        XCTAssertFalse(clickRes.ok, "click after document.open/write without re-observe must be rejected")
        XCTAssertTrue(clickRes.summary.lowercased().contains("stale"), clickRes.summary)

        let typeRes = await browser.typeText(selector: "#inp", text: "abc", submit: false)
        XCTAssertFalse(typeRes.ok, "typeText after document.open/write without re-observe must be rejected")
        XCTAssertTrue(typeRes.summary.lowercased().contains("stale"), typeRes.summary)

        let scrollRes = await browser.scroll(deltaY: 50)
        XCTAssertFalse(scrollRes.ok, "scroll after document.open/write without re-observe must be rejected")
        XCTAssertTrue(scrollRes.summary.lowercased().contains("stale"), scrollRes.summary)

        let keyRes = await browser.pressKey(key: "Enter")
        XCTAssertFalse(keyRes.ok, "pressKey after document.open/write without re-observe must be rejected")
        XCTAssertTrue(keyRes.summary.lowercased().contains("stale"), keyRes.summary)

        let reobserve = await browser.readPage()
        XCTAssertTrue(reobserve.ok, reobserve.summary)

        let freshClick = await browser.click(target: "#spoof")
        XCTAssertTrue(freshClick.ok, freshClick.summary)
    }

    func testSandboxBrowserBlocksSSRFURLsAndSubframes() async throws {
        let blockedURLs = [
            "http://127.0.0.1:8080/admin",
            "http://169.254.169.254/latest/meta-data/",
            "http://localhost:3000/",
            "http://[::1]:8080/",
            "http://10.0.0.1/internal"
        ]

        let browser = MorphSandboxBrowser(websiteDataStore: .nonPersistent())
        for urlString in blockedURLs {
            let openRes = await browser.open(urlString: urlString)
            XCTAssertFalse(openRes.ok, "Expected SSRF block for \(urlString), got: \(openRes.summary)")
            XCTAssertTrue(openRes.summary.contains("Blocked SSRF"), "Unexpected error for \(urlString): \(openRes.summary)")
            XCTAssertFalse(
                MorphSandboxSession.isAllowedNavigationURL(URL(string: urlString)),
                "isAllowedNavigationURL must reject \(urlString)"
            )
        }

        XCTAssertTrue(MorphSandboxSession.isAllowedNavigationURL(URL(string: "http://93.184.216.34/")))
        XCTAssertTrue(MorphSandboxSession.isAllowedNavigationURL(URL(string: "about:blank")))
        XCTAssertTrue(MorphSandboxSession.isAllowedNavigationURL(URL(string: "data:text/html,ok")))

        // Verify <iframe> and window.open() to 127.0.0.1 never reach a listening loopback socket.
        let serverFD = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        XCTAssertGreaterThanOrEqual(serverFD, 0)
        defer { Darwin.close(serverFD) }

        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = 0
        addr.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))

        let bindResult = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { saPtr in
                Darwin.bind(serverFD, saPtr, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        XCTAssertEqual(bindResult, 0)
        XCTAssertEqual(Darwin.listen(serverFD, 4), 0)

        var boundAddr = sockaddr_in()
        var boundLen = socklen_t(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafeMutablePointer(to: &boundAddr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { saPtr in
                Darwin.getsockname(serverFD, saPtr, &boundLen)
            }
        }
        let port = UInt16(bigEndian: boundAddr.sin_port)

        let fm = FileManager.default
        let nodePaths = MorphMiniComputer.provisionNode()
        let pageURL = nodePaths.workspaceURL.appendingPathComponent("ssrf-iframe-\(UUID().uuidString).html")
        let html = """
        <html><body>
        <iframe id="ssrfFrame" src="http://127.0.0.1:\(port)/secret"></iframe>
        <script>window.open("http://127.0.0.1:\(port)/popup");</script>
        </body></html>
        """
        try html.write(to: pageURL, atomically: true, encoding: .utf8)
        defer { try? fm.removeItem(at: pageURL) }

        let openRes = await browser.open(urlString: pageURL.absoluteString)
        XCTAssertTrue(openRes.ok, openRes.summary)
        try await Task.sleep(for: .milliseconds(250))

        var pollFD = pollfd(fd: serverFD, events: Int16(POLLIN), revents: 0)
        let ready = Darwin.poll(&pollFD, 1, 50)
        XCTAssertEqual(ready, 0, "WKWebView must not connect to loopback socket via iframe or window.open")
    }

    func testRunShellSandboxStripsSecretEnvironmentVariables() {
        let fm = FileManager.default
        let tempRoot = fm.temporaryDirectory
            .appendingPathComponent("morph-shell-env-hardening-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: tempRoot) }

        setenv("OPENAI_API_KEY", "sk-test-secret-123", 1)
        setenv("MORPH_TEST_CUSTOM_TOKEN", "tok-secret-456", 1)
        setenv("DATABASE_URL", "postgres://user:pass@localhost/db", 1)
        defer {
            unsetenv("OPENAI_API_KEY")
            unsetenv("MORPH_TEST_CUSTOM_TOKEN")
            unsetenv("DATABASE_URL")
        }

        let res = OSAutomationTools.runShell(
            """
            printenv OPENAI_API_KEY || echo NO_OPENAI
            printenv MORPH_TEST_CUSTOM_TOKEN || echo NO_CUSTOM
            printenv DATABASE_URL || echo NO_DB
            printenv MORPH_VIRTUAL_COMPUTER
            """,
            allowUserDesktop: false,
            nodeHome: tempRoot
        )
        XCTAssertTrue(res.success, res.output)
        XCTAssertTrue(res.output.contains("NO_OPENAI"), res.output)
        XCTAssertFalse(res.output.contains("sk-test-secret-123"), res.output)
        XCTAssertTrue(res.output.contains("NO_CUSTOM"), res.output)
        XCTAssertFalse(res.output.contains("tok-secret-456"), res.output)
        XCTAssertTrue(res.output.contains("NO_DB"), res.output)
        XCTAssertFalse(res.output.contains("postgres://"), res.output)
        XCTAssertTrue(res.output.contains("1"), res.output)
    }

    func testVirtualClipboardRejectsSymlinkEscape() throws {
        let fm = FileManager.default
        let tempRoot = fm.temporaryDirectory.appendingPathComponent("morph-r5-clip-\(UUID().uuidString)", isDirectory: true)
        let hostSecret = fm.temporaryDirectory.appendingPathComponent("morph-r5-secret-\(UUID().uuidString).txt")
        defer {
            try? fm.removeItem(at: tempRoot)
            try? fm.removeItem(at: hostSecret)
        }

        try "TOP_SECRET_HOST_TOKEN".write(to: hostSecret, atomically: true, encoding: .utf8)
        let nodePaths = MorphMiniComputer.provisionNode(at: tempRoot)
        try? fm.removeItem(at: nodePaths.clipboardURL)
        try fm.createSymbolicLink(at: nodePaths.clipboardURL, withDestinationURL: hostSecret)

        let readRes = MorphVirtualComputer.readVirtualClipboard(nodeHome: tempRoot)
        XCTAssertFalse(readRes.ok, "readVirtualClipboard must reject symlink")
        XCTAssertFalse(readRes.output.contains("TOP_SECRET_HOST_TOKEN"), readRes.output)

        let writeRes = MorphVirtualComputer.writeVirtualClipboard(text: "overwrite", nodeHome: tempRoot)
        XCTAssertFalse(writeRes.ok, "writeVirtualClipboard must reject symlink")
        XCTAssertEqual(try String(contentsOf: hostSecret, encoding: .utf8), "TOP_SECRET_HOST_TOKEN")
    }

    func testValidatePublicHTTPURLBlocksIPv4Translated6to4AndUnresolvableHosts() {
        let blocked = [
            "http://[::ffff:0:127.0.0.1]/",
            "http://[2002:7f00:0001::]/",
            "http://0177.0.0.1/",
            "http://nonexistent.invalid.morph.localtest/"
        ]
        for urlString in blocked {
            guard let url = URL(string: urlString) else {
                XCTFail("Invalid URL: \(urlString)")
                continue
            }
            XCTAssertNotNil(OSAutomationTools.validatePublicHTTPURL(url), "Expected SSRF/DNS block for \(urlString)")
        }
    }

    func testSandboxBrowserSubresourceSSRFBlockedByContentRuleList() async throws {
        final class HitRecorder: @unchecked Sendable {
            private let lock = NSLock()
            private var value = false
            func markHit() { lock.withLock { value = true } }
            func didHit() -> Bool { lock.withLock { value } }
        }

        let listener = try NWListener(using: .tcp, on: .any)
        let portQueue = DispatchQueue(label: "morph.r5.ssrf.port")
        let recorder = HitRecorder()

        let portReady = XCTestExpectation(description: "listener ready")
        listener.newConnectionHandler = { conn in
            recorder.markHit()
            conn.cancel()
        }
        listener.stateUpdateHandler = { state in
            if case .ready = state {
                portReady.fulfill()
            }
        }
        listener.start(queue: portQueue)
        defer { listener.cancel() }
        await fulfillment(of: [portReady], timeout: 2.0)

        guard let port = listener.port?.rawValue else {
            XCTFail("Missing listener port")
            return
        }

        let session = MorphSandboxSession(websiteDataStore: .nonPersistent(), snapshotURL: nil)
        let html = """
        <html><body>
          <img src="http://127.0.0.1:\(port)/ssrf-img" />
          <script>fetch("http://127.0.0.1:\(port)/ssrf-fetch", {mode: "no-cors"}).catch(() => {});</script>
        </body></html>
        """
        _ = await session.loadHTML(html, baseURL: URL(string: "https://example.com/"))
        try await Task.sleep(nanoseconds: 250_000_000)

        XCTAssertFalse(recorder.didHit(), "Sandbox browser subresource request must not hit 127.0.0.1")
    }

    private func reprPythonString(_ value: String) -> String {
        let escaped = value
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        return "\"\(escaped)\""
    }
}

private final class SSRFMockURLProtocol: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool {
        request.url?.host == "93.184.216.34"
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    override func startLoading() {
        guard let url = request.url else { return }
        if url.path == "/redirect-to-loopback" {
            let response = HTTPURLResponse(
                url: url,
                statusCode: 302,
                httpVersion: "HTTP/1.1",
                headerFields: ["Location": "http://127.0.0.1:8080/admin"]
            )!
            let redirectRequest = URLRequest(url: URL(string: "http://127.0.0.1:8080/admin")!)
            client?.urlProtocol(self, wasRedirectedTo: redirectRequest, redirectResponse: response)
            return
        }

        let response = HTTPURLResponse(
            url: url,
            statusCode: 200,
            httpVersion: "HTTP/1.1",
            headerFields: ["Content-Type": "text/plain"]
        )!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data("public-body".utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
