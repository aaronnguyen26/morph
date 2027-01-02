import Foundation

/// Directory layout for Morph's isolated local virtual-computer node (`~/.morph/node/`).
public struct MorphNodePaths: Sendable, Equatable {
    public let homeURL: URL
    public let desktopURL: URL
    public let documentsURL: URL
    public let downloadsURL: URL
    public let tmpURL: URL
    public let workspaceURL: URL
    public let browserSnapshotURL: URL
    public let clipboardURL: URL

    public init(homeURL: URL) {
        self.homeURL = homeURL
        self.desktopURL = homeURL.appendingPathComponent("Desktop", isDirectory: true)
        self.documentsURL = homeURL.appendingPathComponent("Documents", isDirectory: true)
        self.downloadsURL = homeURL.appendingPathComponent("Downloads", isDirectory: true)
        self.tmpURL = homeURL.appendingPathComponent("tmp", isDirectory: true)
        self.workspaceURL = homeURL.appendingPathComponent("workspace", isDirectory: true)
        self.browserSnapshotURL = homeURL.appendingPathComponent("browser_snapshot.png", isDirectory: false)
        self.clipboardURL = homeURL.appendingPathComponent("clipboard.txt", isDirectory: false)
    }
}

/// Provisions and configures Morph's isolated local mini-computer environment (`~/.morph/node/`).
public enum MorphMiniComputer {
    /// Returns `~/.morph/node` in production, or a dedicated temp directory in `MORPH_TEST_MODE=1` / `xctest`.
    public static func nodeHomeURL(
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        isTesting: Bool = MorphEnvironment.isTestingEnvironment
    ) -> URL {
        if isTesting {
            return FileManager.default.temporaryDirectory
                .appendingPathComponent("morph-test-node", isDirectory: true)
        }
        return homeDirectory
            .appendingPathComponent(".morph", isDirectory: true)
            .appendingPathComponent("node", isDirectory: true)
    }

    /// Computes the node directory layout without creating directories on disk.
    public static func paths(at homeURL: URL? = nil) -> MorphNodePaths {
        MorphNodePaths(homeURL: homeURL ?? nodeHomeURL())
    }

    /// Ensures `~/.morph/node/` and its subdirectories (`Desktop`, `Documents`, `Downloads`, `tmp`, `workspace`) exist.
    @discardableResult
    public static func provisionNode(
        at homeURL: URL? = nil,
        fileManager: FileManager = .default
    ) -> MorphNodePaths {
        let nodePaths = paths(at: homeURL)
        let directories = [
            nodePaths.homeURL,
            nodePaths.desktopURL,
            nodePaths.documentsURL,
            nodePaths.downloadsURL,
            nodePaths.tmpURL,
            nodePaths.workspaceURL
        ]
        for dir in directories {
            try? fileManager.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        return nodePaths
    }

    /// Builds a sanitized environment dictionary for commands inside Morph's virtual-computer node.
    public static func shellEnvironment(
        for nodePaths: MorphNodePaths,
        baseEnvironment: [String: String] = ProcessInfo.processInfo.environment
    ) -> [String: String] {
        VirtualTerminalPolicy.sanitizedEnvironment(for: nodePaths, baseEnvironment: baseEnvironment)
    }
}

// MARK: - Virtual Terminal Isolation Policy

/// Enforces secret isolation and deterministic host-screen/GUI escape command blocking
/// for terminal execution inside Morph's Virtual Computer.
public enum VirtualTerminalPolicy {
    public static let blockedSecretPrefixes: [String] = [
        "ANTHROPIC_",
        "MUSE_",
        "OPENAI_",
        "AWS_",
        "NVIDIA_",
        "MORPH_",
        "AZURE_",
        "GCP_",
        "GOOGLE_APPLICATION_",
        "STRIPE_",
        "SLACK_",
        "DISCORD_",
        "TWILIO_",
        "SENDGRID_",
        "SUPABASE_",
        "FIREBASE_",
        "VERCEL_",
        "CLOUDFLARE_",
        "SSH_",
        "GPG_"
    ]

    public static let blockedSecretNames: Set<String> = [
        "GH_TOKEN",
        "GITHUB_TOKEN",
        "GITLAB_TOKEN",
        "HF_TOKEN",
        "HUGGINGFACE_TOKEN",
        "NPM_TOKEN",
        "NPM_CONFIG_TOKEN",
        "PYPI_TOKEN",
        "GEMINI_API_KEY",
        "GOOGLE_API_KEY",
        "DATABASE_URL",
        "REDIS_URL",
        "POSTGRES_URL",
        "MYSQL_URL",
        "MONGO_URL",
        "MONGODB_URL",
        "BEARER_TOKEN",
        "JWT_SECRET",
        "SESSION_SECRET",
        "COOKIE_SECRET",
        "ENCRYPTION_KEY",
        "SIGNING_KEY",
        "MASTER_KEY",
        "PASSWORD",
        "SECRET",
        "TOKEN",
        "API_KEY",
        "PRIVATE_KEY",
        "ACCESS_KEY",
        "AUTH_TOKEN",
        "CLIENT_SECRET",
        "WEBHOOK_SECRET",
        "DOCKER_PASSWORD",
        "SSH_AUTH_SOCK",
        "PGPASSWORD",
        "MYSQL_PWD"
    ]

    public static let blockedSecretSuffixes: [String] = [
        "_API_KEY",
        "_SECRET",
        "_SECRET_KEY",
        "_ACCESS_KEY",
        "_PRIVATE_KEY",
        "_PUBLIC_KEY",
        "_SIGNING_KEY",
        "_ENCRYPTION_KEY",
        "_AUTH_TOKEN",
        "_TOKEN",
        "_PASSWORD",
        "_PASSWD",
        "_PWD",
        "_CREDENTIAL",
        "_CREDENTIALS",
        "_DSN",
        "_COOKIE",
        "_BEARER",
        "_CLIENT_SECRET"
    ]

    private static let allowedEnvironmentKeys: Set<String> = [
        "PATH",
        "LANG",
        "LC_ALL",
        "LC_CTYPE",
        "LC_NUMERIC",
        "LC_TIME",
        "LC_COLLATE",
        "LC_MONETARY",
        "LC_MESSAGES",
        "TERM",
        "TZ",
        "SHELL",
        "USER",
        "LOGNAME",
        "COLORTERM",
        "NO_COLOR",
        "CLICOLOR",
        "FORCE_COLOR",
        "PYTHONIOENCODING",
        "PYTHONUTF8",
        "SSL_CERT_FILE",
        "SSL_CERT_DIR"
    ]

    /// Commands that must never appear in any position inside the Virtual Computer terminal.
    private static let alwaysBlockedTokens: [String] = [
        "osascript",
        "screencapture",
        "pbcopy",
        "pbpaste",
        "cliclick",
        "tccutil",
        "launchctl"
    ]

    /// Host GUI/audio commands blocked whenever invoked in command position (or via explicit path).
    private static let commandPositionBlockedBinaries: [String] = [
        "open",
        "say"
    ]

    /// Returns `true` when an environment variable key looks like a host secret or credential.
    public static func shouldStripEnvironmentKey(_ key: String) -> Bool {
        let upper = key.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        guard !upper.isEmpty else { return true }
        if blockedSecretNames.contains(upper) {
            return true
        }
        if blockedSecretPrefixes.contains(where: { upper.hasPrefix($0) }) {
            return true
        }
        if blockedSecretSuffixes.contains(where: { upper.hasSuffix($0) }) {
            return true
        }
        return false
    }

    /// Builds a sanitized environment rooted inside `nodePaths` with all host secrets stripped.
    public static func sanitizedEnvironment(
        for nodePaths: MorphNodePaths,
        baseEnvironment: [String: String] = ProcessInfo.processInfo.environment
    ) -> [String: String] {
        var env: [String: String] = [:]
        for (key, value) in baseEnvironment {
            let upper = key.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
            guard allowedEnvironmentKeys.contains(upper), !shouldStripEnvironmentKey(key) else {
                continue
            }
            env[key] = value
        }
        if env["PATH"]?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty != false {
            env["PATH"] = "/usr/bin:/bin:/usr/sbin:/sbin:/usr/local/bin:/opt/homebrew/bin"
        }
        env["HOME"] = nodePaths.homeURL.path
        env["TMPDIR"] = nodePaths.tmpURL.path
        env["MORPH_NODE_HOME"] = nodePaths.homeURL.path
        env["MORPH_NODE_WORKSPACE"] = nodePaths.workspaceURL.path
        env["MORPH_VIRTUAL_COMPUTER"] = "1"
        return env
    }

    public static let sandboxExecPath = "/usr/bin/sandbox-exec"

    /// Builds a macOS Seatbelt profile that confines Virtual Computer processes to `nodePaths.homeURL`,
    /// blocks reads/writes in the host user's home directory, and denies AppleEvents, screen capture,
    /// and host pasteboard access.
    public static func seatbeltProfile(
        for nodePaths: MorphNodePaths,
        fileManager: FileManager = .default
    ) -> String {
        let hostHome = fileManager.homeDirectoryForCurrentUser.path
        let resolvedHostHome = fileManager.homeDirectoryForCurrentUser.resolvingSymlinksInPath().path
        let hostHomePaths = Array(Set([hostHome, resolvedHostHome])).sorted()

        let nodeHome = nodePaths.homeURL.path
        let resolvedNodeHome = nodePaths.homeURL.resolvingSymlinksInPath().path
        var nodeHomeSet = Set([nodeHome, resolvedNodeHome])
        for path in [nodeHome, resolvedNodeHome] {
            if path.hasPrefix("/tmp/") || path.hasPrefix("/var/folders/") {
                nodeHomeSet.insert("/private" + path)
            } else if path.hasPrefix("/private/tmp/") || path.hasPrefix("/private/var/folders/") {
                nodeHomeSet.insert(String(path.dropFirst("/private".count)))
            }
        }
        let nodeHomePaths = Array(nodeHomeSet).sorted()

        let hostHomeSubpaths = hostHomePaths.map { "(subpath \"\(escapeSBPL($0))\")" }.joined(separator: " ")
        let hostHomeLiterals = hostHomePaths.map { "(literal \"\(escapeSBPL($0))\")" }.joined(separator: " ")
        let nodeHomeSubpaths = nodeHomePaths.map { "(subpath \"\(escapeSBPL($0))\")" }.joined(separator: " ")
        let nodeHomeExclusion = nodeHomePaths.map { "(require-not (subpath \"\(escapeSBPL($0))\"))" }.joined(separator: " ")

        return """
        (version 1)
        (allow default)
        (deny network*)
        (deny appleevent-send)
        (deny process-exec
            (literal "/usr/bin/osascript")
            (literal "/usr/sbin/screencapture")
            (literal "/usr/bin/pbcopy")
            (literal "/usr/bin/pbpaste")
            (literal "/usr/bin/open")
            (literal "/usr/bin/say")
            (literal "/usr/bin/tccutil")
            (literal "/bin/launchctl"))
        (deny mach-lookup
            (global-name "com.apple.pasteboard.1")
            (global-name "com.apple.pboard")
            (global-name-prefix "com.apple.screencapture"))
        (deny file-write*
            (require-all
                (require-any
                    (subpath "/Users")
                    (subpath "/Applications")
                    (subpath "/Library")
                    (subpath "/System")
                    (subpath "/etc")
                    (subpath "/private/etc")
                    (subpath "/usr")
                    (subpath "/bin")
                    (subpath "/sbin")
                    (subpath "/opt"))
                \(nodeHomeExclusion)))
        (deny file-read-data
            (literal "/Users"))
        (allow file-read-metadata
            (literal "/Users"))
        (deny file-read*
            (literal "/private/etc/passwd")
            (literal "/private/etc/master.passwd")
            (literal "/private/etc/sudoers")
            (literal "/etc/passwd")
            (subpath "/private/etc/ssh")
            (subpath "/private/var/db/dslocal"))
        (deny file-read* file-write*
            (require-all
                (require-any
                    (subpath "/private/tmp")
                    (subpath "/tmp")
                    (subpath "/private/var/tmp")
                    (subpath "/private/var/folders")
                    (subpath "/var/folders"))
                \(nodeHomeExclusion)))
        (allow file-read*
            (literal "/tmp")
            (literal "/var/folders"))
        (allow file-read-metadata
            (literal "/private/tmp")
            (literal "/private/var/tmp")
            (literal "/private/var/folders"))
        (deny file-read* file-write*
            (require-all
                (require-any \(hostHomeSubpaths))
                \(nodeHomeExclusion)))
        (allow file-read-metadata \(hostHomeLiterals))
        (allow file-read* file-write* \(nodeHomeSubpaths) (subpath "/dev"))
        """
    }

    private static func escapeSBPL(_ value: String) -> String {
        value
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
    }

    /// Deterministically checks whether `command` attempts a host-screen, host-GUI,
    /// host-clipboard, or TCC/launchd escape from Morph's Virtual Computer.
    public static func validateCommand(_ command: String) -> (allowed: Bool, reason: String?) {
        let trimmed = command.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return (false, "Virtual terminal command cannot be empty.")
        }

        let lowered = trimmed.lowercased()

        // Block AppleScript UI automation patterns.
        if lowered.contains("tell application") || lowered.contains("tell process") {
            return (false, "Blocked host GUI escape pattern ('tell application') in Morph Virtual Computer terminal.")
        }

        // Block explicit `/usr/bin/open` anywhere.
        if lowered.contains("/usr/bin/open") {
            return (false, "Blocked host GUI command ('/usr/bin/open') in Morph Virtual Computer terminal.")
        }

        // Block dedicated host-GUI / screen / clipboard / TCC / launchd binaries anywhere as tokens.
        for token in alwaysBlockedTokens {
            let pattern = "(?i)(?:^|[^a-z0-9_.-])(?:/[^\\s;&|)`\"']*/)?\(token)(?=$|[^a-z0-9_.-])"
            if trimmed.range(of: pattern, options: .regularExpression) != nil {
                return (false, "Blocked host-control command '\(token)' in Morph Virtual Computer terminal.")
            }
        }

        // Block `open` and `say` when invoked as commands (start of line, after shell separators,
        // subshells, wrapper utilities, or `sh -c "..."`).
        let binGroup = commandPositionBlockedBinaries.joined(separator: "|")
        let commandPositionPattern =
            "(?i)(?:^|[;&|\\n]|\\$\\(|\\(|`|\\b(?:env|command|exec|nohup|sudo|time|xargs|builtin)\\s+|-c\\s*[\"']\\s*)\\s*(?:/[^\\s;&|)`\"']*/)?(\(binGroup))(?=$|[\\s;&|)`\"'])"
        if let matchRange = trimmed.range(of: commandPositionPattern, options: .regularExpression) {
            let matched = String(trimmed[matchRange]).trimmingCharacters(in: .whitespacesAndNewlines)
            return (false, "Blocked host GUI/audio command ('\(matched)') in Morph Virtual Computer terminal.")
        }

        return (true, nil)
    }
}

// MARK: - Virtual Computer Core (Jailed Files, Terminal, Clipboard)

public enum MorphVirtualComputerError: Error, LocalizedError, Equatable, Sendable {
    case emptyPath
    case pathOutsideJail(String)
    case blockedCommand(String)
    case ioError(String)

    public var errorDescription: String? {
        switch self {
        case .emptyPath:
            return "Virtual Computer path cannot be empty."
        case .pathOutsideJail(let path):
            return "Path '\(path)' resolves outside Morph's Virtual Computer jail (~/.morph/node/)."
        case .blockedCommand(let reason):
            return reason
        case .ioError(let detail):
            return "Virtual Computer I/O error: \(detail)"
        }
    }
}

/// Airtight Virtual Computer operations confined strictly inside `~/.morph/node/`:
/// canonicalized symlink-safe path jail, sanitized virtual terminal, jailed files,
/// and isolated virtual clipboard (`~/.morph/node/clipboard.txt`, never `NSPasteboard.general`).
public enum MorphVirtualComputer {
    /// Resolves `rawPath` inside `nodeHome` (defaulting to `MorphMiniComputer.nodeHomeURL()`),
    /// canonicalizing `..` and following all symlinks (including dangling symlinks and symlinks
    /// on parent directories) and rejecting any path that escapes the Virtual Computer jail.
    public static func resolvePath(
        _ rawPath: String,
        nodeHome: URL? = nil,
        defaultSubdirectory: String = "workspace",
        fileManager: FileManager = .default
    ) throws -> URL {
        let nodePaths = MorphMiniComputer.provisionNode(at: nodeHome, fileManager: fileManager)
        let canonicalRoot = try canonicalizeURL(nodePaths.homeURL, fileManager: fileManager)

        let trimmed = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
        let baseDir: URL
        if defaultSubdirectory.isEmpty {
            baseDir = canonicalRoot
        } else {
            baseDir = canonicalRoot.appendingPathComponent(defaultSubdirectory, isDirectory: true)
        }

        let candidate: URL
        if trimmed.isEmpty || trimmed == "." {
            candidate = baseDir
        } else if trimmed.hasPrefix("~") {
            let expanded = (trimmed as NSString).expandingTildeInPath
            candidate = URL(fileURLWithPath: expanded)
        } else if trimmed.hasPrefix("/") {
            candidate = URL(fileURLWithPath: trimmed)
        } else {
            var relative = trimmed
            if defaultSubdirectory == "workspace" {
                if relative == "workspace" || relative == "./workspace" || relative == "workspace/" || relative == "./workspace/" {
                    relative = "."
                } else if relative.hasPrefix("./workspace/") {
                    relative = String(relative.dropFirst("./workspace/".count))
                } else if relative.hasPrefix("workspace/") {
                    relative = String(relative.dropFirst("workspace/".count))
                }
            }
            candidate = (relative.isEmpty || relative == ".")
                ? baseDir
                : baseDir.appendingPathComponent(relative)
        }

        let canonicalTarget = try canonicalizeURL(candidate, fileManager: fileManager)
        guard isContained(canonicalTarget, within: canonicalRoot) else {
            throw MorphVirtualComputerError.pathOutsideJail(rawPath)
        }
        return canonicalTarget
    }

    /// Executes a command inside Morph's Virtual Computer workspace (`~/.morph/node/workspace`)
    /// using `VirtualTerminalPolicy` (secret-stripped environment + GUI-escape command block).
    public static func runVirtualTerminal(
        command: String,
        timeout: TimeInterval = 30.0,
        nodeHome: URL? = nil,
        baseEnvironment: [String: String] = ProcessInfo.processInfo.environment
    ) -> (ok: Bool, output: String) {
        let check = VirtualTerminalPolicy.validateCommand(command)
        guard check.allowed else {
            return (false, check.reason ?? "Command blocked by Virtual Computer policy.")
        }

        let nodePaths = MorphMiniComputer.provisionNode(at: nodeHome)
        let env = VirtualTerminalPolicy.sanitizedEnvironment(for: nodePaths, baseEnvironment: baseEnvironment)
        let clampedTimeout = max(1.0, min(timeout, 60.0))

        let process = Process()
        if FileManager.default.isExecutableFile(atPath: VirtualTerminalPolicy.sandboxExecPath) {
            process.executableURL = URL(fileURLWithPath: VirtualTerminalPolicy.sandboxExecPath)
            process.arguments = ["-p", VirtualTerminalPolicy.seatbeltProfile(for: nodePaths), "/bin/zsh", "-c", command]
        } else {
            process.executableURL = URL(fileURLWithPath: "/bin/zsh")
            process.arguments = ["-c", command]
        }
        process.currentDirectoryURL = nodePaths.workspaceURL
        process.environment = env

        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe

        let finishedSemaphore = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in
            finishedSemaphore.signal()
        }

        do {
            try process.run()
        } catch {
            return (false, "Failed to run virtual terminal command: \(error.localizedDescription)")
        }

        // Read pipe output asynchronously on a background queue to avoid deadlocking if output > pipe buffer.
        final class DataBox: @unchecked Sendable {
            private let lock = NSLock()
            private var storage = Data()
            func append(_ chunk: Data) {
                lock.lock()
                storage.append(chunk)
                lock.unlock()
            }
            func snapshot() -> Data {
                lock.lock()
                defer { lock.unlock() }
                return storage
            }
        }
        let box = DataBox()
        let readGroup = DispatchGroup()
        let readHandle = pipe.fileHandleForReading
        readGroup.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            while true {
                let chunk = readHandle.availableData
                if chunk.isEmpty { break }
                box.append(chunk)
            }
            readGroup.leave()
        }

        let waitResult = finishedSemaphore.wait(timeout: .now() + clampedTimeout)
        if waitResult == .timedOut {
            process.terminate()
            if finishedSemaphore.wait(timeout: .now() + 0.5) == .timedOut, process.isRunning {
                kill(process.processIdentifier, SIGKILL)
                _ = finishedSemaphore.wait(timeout: .now() + 0.25)
            }
            _ = readGroup.wait(timeout: .now() + 0.5)
            let partial = String(decoding: box.snapshot(), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            let suffix = partial.isEmpty ? "" : "\nPartial output:\n\(truncateOutput(partial))"
            return (false, "Virtual terminal command timed out after \(Int(clampedTimeout))s.\(suffix)")
        }

        _ = readGroup.wait(timeout: .now() + 0.5)
        let rawOutput = String(decoding: box.snapshot(), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        let output = rawOutput.isEmpty ? "(no output)" : truncateOutput(rawOutput)
        let exitCode = process.terminationStatus
        if exitCode == 0 {
            return (true, output)
        }
        return (false, "Command exited with status \(exitCode):\n\(output)")
    }

    /// Reads a UTF-8 text file strictly inside Morph's Virtual Computer jail.
    public static func readVirtualFile(
        path: String,
        nodeHome: URL? = nil,
        maxBytes: Int = 256 * 1024,
        fileManager: FileManager = .default
    ) -> (ok: Bool, output: String) {
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return (false, MorphVirtualComputerError.emptyPath.localizedDescription)
        }
        do {
            let resolved = try resolvePath(trimmed, nodeHome: nodeHome, fileManager: fileManager)
            var isDir: ObjCBool = false
            guard fileManager.fileExists(atPath: resolved.path, isDirectory: &isDir) else {
                return (false, "Virtual file not found: \(trimmed)")
            }
            if isDir.boolValue {
                return (false, "'\(trimmed)' is a directory. Use noca_file_list instead.")
            }
            let data = try Data(contentsOf: resolved)
            if data.count > maxBytes {
                let prefix = String(decoding: data.prefix(maxBytes), as: UTF8.self)
                return (true, "\(prefix)\n... [truncated at \(maxBytes) bytes of \(data.count) total]")
            }
            return (true, String(decoding: data, as: UTF8.self))
        } catch {
            return (false, error.localizedDescription)
        }
    }

    /// Writes UTF-8 text to a file strictly inside Morph's Virtual Computer jail.
    public static func writeVirtualFile(
        path: String,
        content: String,
        nodeHome: URL? = nil,
        fileManager: FileManager = .default
    ) -> (ok: Bool, output: String) {
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return (false, MorphVirtualComputerError.emptyPath.localizedDescription)
        }
        do {
            let resolved = try resolvePath(trimmed, nodeHome: nodeHome, fileManager: fileManager)
            let parentDir = resolved.deletingLastPathComponent()
            let nodePaths = MorphMiniComputer.provisionNode(at: nodeHome, fileManager: fileManager)
            let canonicalRoot = try canonicalizeURL(nodePaths.homeURL, fileManager: fileManager)
            guard isContained(try canonicalizeURL(parentDir, fileManager: fileManager), within: canonicalRoot) else {
                return (false, MorphVirtualComputerError.pathOutsideJail(trimmed).localizedDescription)
            }
            try fileManager.createDirectory(at: parentDir, withIntermediateDirectories: true)
            let data = Data(content.utf8)
            try data.write(to: resolved, options: .atomic)
            return (true, "Wrote \(data.count) bytes to \(resolved.path)")
        } catch {
            return (false, error.localizedDescription)
        }
    }

    /// Lists entries inside a directory strictly within Morph's Virtual Computer jail.
    public static func listVirtualFiles(
        path: String? = nil,
        nodeHome: URL? = nil,
        fileManager: FileManager = .default
    ) -> (ok: Bool, output: String) {
        do {
            let targetRaw = (path?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 } ?? "."
            let resolved = try resolvePath(targetRaw, nodeHome: nodeHome, fileManager: fileManager)
            var isDir: ObjCBool = false
            guard fileManager.fileExists(atPath: resolved.path, isDirectory: &isDir) else {
                return (false, "Virtual directory not found: \(targetRaw)")
            }
            guard isDir.boolValue else {
                return (true, resolved.lastPathComponent)
            }
            let items = try fileManager.contentsOfDirectory(
                at: resolved,
                includingPropertiesForKeys: [.isDirectoryKey, .fileSizeKey],
                options: []
            ).sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }

            if items.isEmpty {
                return (true, "(empty directory: \(resolved.path))")
            }
            let lines = items.map { item -> String in
                let values = try? item.resourceValues(forKeys: [.isDirectoryKey, .fileSizeKey])
                if values?.isDirectory == true {
                    return "\(item.lastPathComponent)/"
                }
                let size = values?.fileSize ?? 0
                return "\(item.lastPathComponent) (\(size) bytes)"
            }
            return (true, lines.joined(separator: "\n"))
        } catch {
            return (false, error.localizedDescription)
        }
    }

    /// Reads Morph's isolated Virtual Computer clipboard (`~/.morph/node/clipboard.txt`).
    /// Never accesses the host macOS `NSPasteboard.general`.
    public static func readVirtualClipboard(
        nodeHome: URL? = nil,
        fileManager: FileManager = .default
    ) -> (ok: Bool, output: String) {
        let nodePaths = MorphMiniComputer.provisionNode(at: nodeHome, fileManager: fileManager)
        do {
            let resolved = try resolvePath(
                nodePaths.clipboardURL.lastPathComponent,
                nodeHome: nodePaths.homeURL,
                defaultSubdirectory: "",
                fileManager: fileManager
            )
            let resourceValues = try? nodePaths.clipboardURL.resourceValues(forKeys: [.isSymbolicLinkKey])
            if resourceValues?.isSymbolicLink == true {
                return (false, "Refused to read virtual clipboard: symbolic link is not allowed.")
            }
            guard fileManager.fileExists(atPath: resolved.path) else {
                return (true, "")
            }
            let text = try String(contentsOf: resolved, encoding: .utf8)
            return (true, text)
        } catch {
            return (false, "Failed to read virtual clipboard: \(error.localizedDescription)")
        }
    }

    /// Writes text to Morph's isolated Virtual Computer clipboard (`~/.morph/node/clipboard.txt`).
    /// Never writes to the host macOS `NSPasteboard.general`.
    public static func writeVirtualClipboard(
        text: String,
        nodeHome: URL? = nil,
        fileManager: FileManager = .default
    ) -> (ok: Bool, output: String) {
        let nodePaths = MorphMiniComputer.provisionNode(at: nodeHome, fileManager: fileManager)
        do {
            let resolved = try resolvePath(
                nodePaths.clipboardURL.lastPathComponent,
                nodeHome: nodePaths.homeURL,
                defaultSubdirectory: "",
                fileManager: fileManager
            )
            let resourceValues = try? nodePaths.clipboardURL.resourceValues(forKeys: [.isSymbolicLinkKey])
            if resourceValues?.isSymbolicLink == true {
                return (false, "Refused to write virtual clipboard: symbolic link is not allowed.")
            }
            try Data(text.utf8).write(to: resolved, options: .atomic)
            return (true, "Wrote \(text.count) chars to Morph Virtual Computer clipboard.")
        } catch {
            return (false, "Failed to write virtual clipboard: \(error.localizedDescription)")
        }
    }

    // MARK: - Canonicalization Helpers

    /// Resolves symlinks (including intermediate and dangling symlinks) and `..` components
    /// even when trailing path components do not yet exist on disk.
    private static func canonicalizeURL(
        _ url: URL,
        fileManager: FileManager,
        depth: Int = 0
    ) throws -> URL {
        guard depth < 16 else {
            throw MorphVirtualComputerError.pathOutsideJail(url.path)
        }
        let standardized = url.standardizedFileURL
        var trailing: [String] = []
        var cursor = standardized

        while true {
            let path = cursor.path
            // Check symlink directly first (handles dangling symlinks where fileExists == false).
            if let dest = try? fileManager.destinationOfSymbolicLink(atPath: path) {
                let targetURL: URL
                if dest.hasPrefix("/") {
                    targetURL = URL(fileURLWithPath: dest)
                } else {
                    targetURL = cursor.deletingLastPathComponent().appendingPathComponent(dest)
                }
                var rebuilt = targetURL
                for component in trailing.reversed() {
                    rebuilt.appendPathComponent(component)
                }
                return try canonicalizeURL(rebuilt, fileManager: fileManager, depth: depth + 1)
            }

            if fileManager.fileExists(atPath: path) {
                var resolved = cursor.resolvingSymlinksInPath().standardizedFileURL
                for component in trailing.reversed() {
                    resolved.appendPathComponent(component)
                }
                return resolved.standardizedFileURL
            }

            let parent = cursor.deletingLastPathComponent()
            if parent.path == cursor.path {
                var resolved = cursor.standardizedFileURL
                for component in trailing.reversed() {
                    resolved.appendPathComponent(component)
                }
                return resolved.standardizedFileURL
            }
            trailing.append(cursor.lastPathComponent)
            cursor = parent
        }
    }

    private static func isContained(_ candidate: URL, within root: URL) -> Bool {
        let rootPath = root.standardizedFileURL.path
        let candidatePath = candidate.standardizedFileURL.path
        if candidatePath == rootPath {
            return true
        }
        let prefix = rootPath.hasSuffix("/") ? rootPath : rootPath + "/"
        return candidatePath.hasPrefix(prefix)
    }

    private static func truncateOutput(_ text: String, maxChars: Int = 32_000) -> String {
        guard text.count > maxChars else { return text }
        return String(text.prefix(maxChars)) + "\n... [output truncated]"
    }
}
