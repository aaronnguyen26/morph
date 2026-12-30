import Foundation

/// Transparent, single-flight background launcher for Morph's local AI backend.
///
/// Discovers the local `magnitude` binary, launches `magnitude serve` detached
/// (with output redirected to `/tmp/morph-backend.log`), and polls readiness
/// until models are available or the timeout expires.
///
/// Concurrent callers coalesce onto a single in-flight launch+poll task so
/// duplicate server processes are never spawned. In test environments (or when
/// `MORPH_DISABLE_AUTOSTART=1`), `autoStartEnabled` defaults to `false`.
public actor MuseLauncher {
    public typealias BinaryLocator = @Sendable () -> URL?
    public typealias ProcessSpawner = @Sendable (_ binaryURL: URL, _ arguments: [String]) throws -> Void
    public typealias ReadinessProbe = @Sendable () async -> [String]?

    public static let shared = MuseLauncher()

    public static let defaultPollIntervalNanoseconds: UInt64 = 500_000_000
    public static let defaultTimeoutSeconds: TimeInterval = 30.0
    public static let defaultLogPath = "/tmp/morph-backend.log"

    public nonisolated let autoStartEnabled: Bool

    private let binaryLocator: BinaryLocator
    private let processSpawner: ProcessSpawner
    private let readinessProbe: ReadinessProbe
    private let pollIntervalNanoseconds: UInt64
    private let timeoutSeconds: TimeInterval

    private var inFlightTask: Task<[String]?, Never>?
    private var inFlightTaskID: UUID?

    public static var defaultAutoStartEnabled: Bool {
        !MorphEnvironment.isTestingEnvironment
            && ProcessInfo.processInfo.environment["MORPH_DISABLE_AUTOSTART"] != "1"
    }

    public init(
        autoStartEnabled: Bool = MuseLauncher.defaultAutoStartEnabled,
        binaryLocator: @escaping BinaryLocator = { MuseLauncher.findBinary() },
        processSpawner: @escaping ProcessSpawner = { try MuseLauncher.defaultSpawnProcess(binaryURL: $0, arguments: $1) },
        readinessProbe: @escaping ReadinessProbe = { await MuseLauncher.defaultReadinessProbe() },
        pollIntervalNanoseconds: UInt64 = MuseLauncher.defaultPollIntervalNanoseconds,
        timeoutSeconds: TimeInterval = MuseLauncher.defaultTimeoutSeconds
    ) {
        self.autoStartEnabled = autoStartEnabled
        self.binaryLocator = binaryLocator
        self.processSpawner = processSpawner
        self.readinessProbe = readinessProbe
        self.pollIntervalNanoseconds = max(1_000_000, pollIntervalNanoseconds)
        self.timeoutSeconds = max(0.01, timeoutSeconds)
    }

    /// Discovers the local `magnitude` executable in priority order:
    /// 1. `MORPH_MAGNITUDE_BIN` environment variable
    /// 2. `/Applications/Magnitude.app/Contents/Resources/magnitude`
    /// 3. `~/.magnitude/bin/magnitude`
    /// 4. `/usr/local/bin/magnitude`
    /// 5. `/opt/homebrew/bin/magnitude`
    public static func findBinary(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        fileManager: FileManager = .default
    ) -> URL? {
        var candidates: [String] = []
        if let envPath = environment["MORPH_MAGNITUDE_BIN"]?.trimmingCharacters(in: .whitespacesAndNewlines),
           !envPath.isEmpty {
            let expanded = (envPath as NSString).expandingTildeInPath
            candidates.append(expanded)
        }
        candidates.append(contentsOf: [
            "/Applications/Magnitude.app/Contents/Resources/magnitude",
            homeDirectory.appendingPathComponent(".magnitude/bin/magnitude").path,
            "/usr/local/bin/magnitude",
            "/opt/homebrew/bin/magnitude"
        ])

        for path in candidates {
            if fileManager.isExecutableFile(atPath: path) {
                return URL(fileURLWithPath: path)
            }
        }
        return nil
    }

    /// Default readiness probe: checks `GET /v1/models` on the configured local backend.
    public static func defaultReadinessProbe() async -> [String]? {
        let backend = LocalModelDiscovery.museBackend()
        if let models = try? await backend.listModels(), !models.isEmpty {
            return models
        }
        return nil
    }

    /// Launches `magnitude serve` detached from Morph's lifecycle, redirecting
    /// stdout/stderr to `/tmp/morph-backend.log` (falling back to `.nullDevice`).
    public static func defaultSpawnProcess(
        binaryURL: URL,
        arguments: [String] = ["serve"]
    ) throws {
        let process = Process()
        process.executableURL = binaryURL
        process.arguments = arguments
        process.currentDirectoryURL = FileManager.default.homeDirectoryForCurrentUser

        var env = ProcessInfo.processInfo.environment
        let requiredPaths = ["/usr/local/bin", "/opt/homebrew/bin", "/usr/bin", "/bin"]
        let existingParts = (env["PATH"] ?? "")
            .split(separator: ":")
            .map(String.init)
            .filter { !$0.isEmpty }
        var mergedParts = existingParts
        for path in requiredPaths where !mergedParts.contains(path) {
            mergedParts.append(path)
        }
        env["PATH"] = mergedParts.joined(separator: ":")
        process.environment = env

        process.standardInput = FileHandle.nullDevice
        let logHandle = openLogFileHandle(atPath: defaultLogPath) ?? FileHandle.nullDevice
        process.standardOutput = logHandle
        process.standardError = logHandle

        try process.run()
    }

    private static func openLogFileHandle(atPath path: String) -> FileHandle? {
        let fm = FileManager.default
        if !fm.fileExists(atPath: path) {
            guard fm.createFile(atPath: path, contents: nil) else {
                return nil
            }
        }
        guard let handle = FileHandle(forWritingAtPath: path) else {
            return nil
        }
        _ = try? handle.seekToEnd()
        return handle
    }

    /// Ensures the local backend is running and ready to serve requests.
    ///
    /// - If a readiness probe succeeds immediately, returns the discovered models
    ///   without spawning any process.
    /// - If multiple callers invoke `ensureRunning` concurrently, all callers
    ///   coalesce onto the single in-flight launch+poll task.
    /// - Returns discovered model IDs on success, or `nil` if auto-start is
    ///   disabled, the binary is missing, spawning fails, or readiness times out.
    public func ensureRunning(
        probe overrideProbe: ReadinessProbe? = nil
    ) async -> [String]? {
        if let existing = inFlightTask {
            return await existing.value
        }

        let activeProbe = overrideProbe ?? readinessProbe
        let enabled = autoStartEnabled
        let locator = binaryLocator
        let spawner = processSpawner
        let pollNs = pollIntervalNanoseconds
        let timeout = timeoutSeconds

        let taskID = UUID()
        let task = Task<[String]?, Never> {
            // 1. Check if already running before spawning anything.
            if let models = await activeProbe(), !models.isEmpty {
                return models
            }

            guard enabled else {
                return nil
            }

            guard let binaryURL = locator() else {
                return nil
            }

            do {
                try spawner(binaryURL, ["serve"])
            } catch {
                return nil
            }

            // 2. Poll until ready or timeout expires.
            let deadline = Date().addingTimeInterval(timeout)
            while Date() < deadline {
                if Task.isCancelled {
                    return nil
                }
                do {
                    try await Task.sleep(nanoseconds: pollNs)
                } catch {
                    return nil
                }
                if let models = await activeProbe(), !models.isEmpty {
                    return models
                }
            }

            return nil
        }

        inFlightTask = task
        inFlightTaskID = taskID

        let result = await task.value
        if inFlightTaskID == taskID {
            inFlightTask = nil
            inFlightTaskID = nil
        }
        return result
    }
}
