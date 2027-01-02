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
    public typealias ProcessSpawner = @Sendable (_ binaryURL: URL, _ arguments: [String]) throws -> Int32?
    public typealias ProcessTerminator = @Sendable (_ pid: Int32) -> Void
    public typealias ReadinessProbe = @Sendable () async -> [String]?

    private final class LockedPID: @unchecked Sendable {
        private let lock = NSLock()
        private var value: Int32?

        func set(_ pid: Int32?) {
            lock.lock()
            value = pid
            lock.unlock()
        }

        func get() -> Int32? {
            lock.lock()
            defer { lock.unlock() }
            return value
        }

        func take() -> Int32? {
            lock.lock()
            defer { lock.unlock() }
            let current = value
            value = nil
            return current
        }
    }

    public static let shared = MuseLauncher()

    public static let defaultPollIntervalNanoseconds: UInt64 = 500_000_000
    public static let defaultTimeoutSeconds: TimeInterval = 30.0
    public static let defaultIdleTimeoutSeconds: TimeInterval = 300.0
    public static var defaultLogPath: String {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Logs/Morph/morph-backend.log")
            .path
    }

    public nonisolated let autoStartEnabled: Bool

    private let binaryLocator: BinaryLocator
    private let processSpawner: ProcessSpawner
    private let processTerminator: ProcessTerminator
    private let readinessProbe: ReadinessProbe
    private let pollIntervalNanoseconds: UInt64
    private let timeoutSeconds: TimeInterval
    private let idleTimeoutSeconds: TimeInterval
    private var onIdleShutdown: (@Sendable () -> Void)?

    private var inFlightTask: Task<[String]?, Never>?
    private var inFlightTaskID: UUID?
    private var inFlightWaiters: [UUID: CheckedContinuation<[String]?, Never>] = [:]
    private var spawnedByInFlightTask = false
    private var ownedPID: Int32?
    private let syncOwnedPID = LockedPID()
    private var idleTask: Task<Void, Never>?

    public var hasOwnedProcess: Bool {
        ownedPID != nil && syncOwnedPID.get() != nil
    }

    public static var defaultAutoStartEnabled: Bool {
        !MorphEnvironment.isTestingEnvironment
            && ProcessInfo.processInfo.environment["MORPH_DISABLE_AUTOSTART"] != "1"
    }

    public init(
        autoStartEnabled: Bool = MuseLauncher.defaultAutoStartEnabled,
        binaryLocator: @escaping BinaryLocator = { MuseLauncher.findBinary() },
        processSpawner: @escaping ProcessSpawner = { try MuseLauncher.defaultSpawnProcess(binaryURL: $0, arguments: $1) },
        processTerminator: @escaping ProcessTerminator = { MuseLauncher.defaultTerminateProcess(pid: $0) },
        readinessProbe: @escaping ReadinessProbe = { await MuseLauncher.defaultReadinessProbe() },
        pollIntervalNanoseconds: UInt64 = MuseLauncher.defaultPollIntervalNanoseconds,
        timeoutSeconds: TimeInterval = MuseLauncher.defaultTimeoutSeconds,
        idleTimeoutSeconds: TimeInterval = MuseLauncher.defaultIdleTimeoutSeconds,
        onIdleShutdown: (@Sendable () -> Void)? = nil
    ) {
        self.autoStartEnabled = autoStartEnabled
        self.binaryLocator = binaryLocator
        self.processSpawner = processSpawner
        self.processTerminator = processTerminator
        self.readinessProbe = readinessProbe
        self.pollIntervalNanoseconds = max(1_000_000, pollIntervalNanoseconds)
        self.timeoutSeconds = max(0.01, timeoutSeconds)
        self.idleTimeoutSeconds = max(0.01, idleTimeoutSeconds)
        self.onIdleShutdown = onIdleShutdown
    }

    public func setOnIdleShutdown(_ handler: (@Sendable () -> Void)?) {
        onIdleShutdown = handler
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
    @discardableResult
    public static func defaultSpawnProcess(
        binaryURL: URL,
        arguments: [String] = ["serve"]
    ) throws -> Int32? {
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
        return process.processIdentifier
    }

    /// Gracefully terminates a spawned `magnitude serve` process with `SIGTERM`,
    /// escalating to `SIGKILL` only if it does not exit within 2 seconds.
    public static func defaultTerminateProcess(pid: Int32) {
        guard !MorphEnvironment.isTestingEnvironment else { return }
        guard pid > 0 else { return }
        guard Darwin.kill(pid, SIGTERM) == 0 else { return }

        let deadline = Date().addingTimeInterval(2.0)
        while Date() < deadline {
            if Darwin.kill(pid, 0) != 0 {
                return
            }
            Thread.sleep(forTimeInterval: 0.05)
        }
        if Darwin.kill(pid, 0) == 0 {
            _ = Darwin.kill(pid, SIGKILL)
        }
    }

    static func openLogFileHandle(atPath path: String) -> FileHandle? {
        let fm = FileManager.default
        let parentURL = URL(fileURLWithPath: path).deletingLastPathComponent()
        do {
            try fm.createDirectory(
                at: parentURL,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
        } catch {
            return nil
        }

        let fd = Darwin.open(path, O_WRONLY | O_CREAT | O_APPEND | O_NOFOLLOW, 0o600)
        guard fd >= 0 else {
            return nil
        }
        return FileHandle(fileDescriptor: fd, closeOnDealloc: true)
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
        if Task.isCancelled {
            return nil
        }

        let activeTaskID: UUID
        if let existingID = inFlightTaskID, inFlightTask != nil {
            activeTaskID = existingID
        } else {
            let activeProbe = overrideProbe ?? readinessProbe
            let enabled = autoStartEnabled
            let locator = binaryLocator
            let spawner = processSpawner
            let pollNs = pollIntervalNanoseconds
            let timeout = timeoutSeconds

            let taskID = UUID()
            let task = Task<[String]?, Never> {
                let result: [String]? = await {
                    if let models = await activeProbe(), !models.isEmpty {
                        return models
                    }

                    guard enabled else {
                        return nil
                    }

                    guard let binaryURL = locator() else {
                        return nil
                    }

                    let spawnedPID: Int32?
                    do {
                        spawnedPID = try spawner(binaryURL, ["serve"])
                    } catch {
                        return nil
                    }
                    if let spawnedPID {
                        self.setOwnedPID(spawnedPID, forTaskID: taskID)
                    }

                    let deadline = Date().addingTimeInterval(timeout)
                    while Date() < deadline {
                        if Task.isCancelled {
                            if spawnedPID != nil {
                                self.stopOwnedProcess()
                            }
                            return nil
                        }
                        do {
                            try await Task.sleep(nanoseconds: pollNs)
                        } catch {
                            if spawnedPID != nil {
                                self.stopOwnedProcess()
                            }
                            return nil
                        }
                        if let models = await activeProbe(), !models.isEmpty {
                            return models
                        }
                    }

                    if spawnedPID != nil {
                        self.stopOwnedProcess()
                    }
                    return nil
                }()

                self.finishInFlightTask(id: taskID, result: result)
                return result
            }

            spawnedByInFlightTask = false
            inFlightTask = task
            inFlightTaskID = taskID
            activeTaskID = taskID
        }

        let waiterID = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                if Task.isCancelled {
                    if inFlightWaiters.isEmpty {
                        inFlightTask?.cancel()
                        inFlightTask = nil
                        inFlightTaskID = nil
                        if spawnedByInFlightTask {
                            spawnedByInFlightTask = false
                            stopOwnedProcess()
                        }
                    }
                    continuation.resume(returning: nil)
                    return
                }
                inFlightWaiters[waiterID] = continuation
            }
        } onCancel: {
            Task {
                await self.cancelWaiter(waiterID, taskID: activeTaskID)
            }
        }
    }

    private func cancelWaiter(_ waiterID: UUID, taskID: UUID) {
        guard inFlightTaskID == taskID else { return }
        guard let continuation = inFlightWaiters.removeValue(forKey: waiterID) else { return }
        if inFlightWaiters.isEmpty {
            inFlightTask?.cancel()
            inFlightTask = nil
            inFlightTaskID = nil
            if spawnedByInFlightTask {
                spawnedByInFlightTask = false
                stopOwnedProcess()
            }
        }
        continuation.resume(returning: nil)
    }

    private func finishInFlightTask(id taskID: UUID, result: [String]?) {
        guard inFlightTaskID == taskID else { return }
        let waiters = inFlightWaiters
        inFlightWaiters.removeAll()
        inFlightTask = nil
        inFlightTaskID = nil
        spawnedByInFlightTask = false
        for (_, continuation) in waiters {
            continuation.resume(returning: result)
        }
    }

    private func setOwnedPID(_ pid: Int32, forTaskID taskID: UUID) {
        ownedPID = pid
        syncOwnedPID.set(pid)
        if inFlightTaskID == taskID {
            spawnedByInFlightTask = true
        }
    }

    /// Stops any Morph-spawned `magnitude serve` process and clears the idle timer.
    public func stopOwnedProcess() {
        spawnedByInFlightTask = false
        idleTask?.cancel()
        idleTask = nil
        ownedPID = nil
        guard let pid = syncOwnedPID.take() else { return }
        processTerminator(pid)
    }

    /// Synchronous shutdown hook for `applicationWillTerminate` to reclaim RAM immediately.
    nonisolated public func stopOwnedProcessSync() {
        guard let pid = syncOwnedPID.take() else { return }
        processTerminator(pid)
    }

    /// Resets the idle shutdown timer when Morph owns the running `magnitude` process.
    public func touchActivity(isBusy: @escaping @Sendable () async -> Bool) {
        idleTask?.cancel()
        idleTask = nil

        guard ownedPID != nil else {
            return
        }

        let timeoutNs = UInt64(max(0.01, idleTimeoutSeconds) * 1_000_000_000)
        idleTask = Task { [weak self] in
            do {
                try await Task.sleep(nanoseconds: timeoutNs)
            } catch {
                return
            }
            guard !Task.isCancelled, let self else { return }
            let busy = await isBusy()
            guard !Task.isCancelled, !busy else { return }
            await self.performIdleShutdownIfStillOwned()
        }
    }

    private func performIdleShutdownIfStillOwned() {
        guard ownedPID != nil else { return }
        stopOwnedProcess()
        onIdleShutdown?()
    }
}
