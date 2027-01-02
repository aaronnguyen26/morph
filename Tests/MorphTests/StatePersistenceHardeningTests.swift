import XCTest
@testable import morph

@MainActor
final class StatePersistenceHardeningTests: XCTestCase {
    private var tempDir: URL!

    override func setUp() async throws {
        try await super.setUp()
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("StatePersistenceHardeningTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        if let tempDir {
            try? FileManager.default.removeItem(at: tempDir)
        }
        tempDir = nil
        try await super.tearDown()
    }

    func testScheduleProcessDueItemsPreventsReentrancyAndPreservesConcurrentMutations() async {
        let storageURL = tempDir.appendingPathComponent("schedules.json")
        let store = MorphScheduleStore(storageURL: storageURL)
        let oneShot = store.schedule(
            title: "Original Title",
            kind: .task,
            goalOrMessage: "Run once",
            delaySeconds: 0,
            intervalSeconds: nil
        )
        let recurring = store.schedule(
            title: "Recurring Task",
            kind: .task,
            goalOrMessage: "Run periodically",
            delaySeconds: 0,
            intervalSeconds: 300
        )

        let counter = ExecutionCounter()
        let firstStarted = XCTestExpectation(description: "First task executor started")
        let allowFinish = AsyncGate()

        let firstRun = Task {
            await store.processDueItems(now: Date().addingTimeInterval(5)) { goal in
                await counter.increment(goal: goal)
                if goal == "Run once" {
                    firstStarted.fulfill()
                    await allowFinish.wait()
                }
                return "done:\(goal)"
            }
        }

        await fulfillment(of: [firstStarted], timeout: 2.0)

        let secondRun = await store.processDueItems(now: Date().addingTimeInterval(5)) { goal in
            await counter.increment(goal: goal)
            return "duplicate:\(goal)"
        }
        XCTAssertFalse(secondRun.contains(where: { $0.id == oneShot.id }))

        store.updateTitle("Renamed Title", id: oneShot.id)
        store.setEnabled(false, id: recurring.id)
        await allowFinish.open()
        _ = await firstRun.value

        let oneShotCount = await counter.count(for: "Run once")
        XCTAssertEqual(oneShotCount, 1)

        let updatedOneShot = store.items.first { $0.id == oneShot.id }
        XCTAssertEqual(updatedOneShot?.title, "Renamed Title")
        XCTAssertEqual(updatedOneShot?.isEnabled, false)
        XCTAssertEqual(updatedOneShot?.lastResultSummary, "done:Run once")

        let updatedRecurring = store.items.first { $0.id == recurring.id }
        XCTAssertEqual(updatedRecurring?.isEnabled, false)
    }

    func testScheduleProcessDueItemsDoesNotResurrectCancelledItem() async {
        let storageURL = tempDir.appendingPathComponent("schedules-cancel.json")
        let store = MorphScheduleStore(storageURL: storageURL)
        let item = store.schedule(
            title: "Cancel Me",
            kind: .task,
            goalOrMessage: "cancel-goal",
            delaySeconds: 0
        )

        let started = XCTestExpectation(description: "Executor started")
        let gate = AsyncGate()

        let runTask = Task {
            await store.processDueItems(now: Date().addingTimeInterval(5)) { _ in
                started.fulfill()
                await gate.wait()
                return "completed"
            }
        }

        await fulfillment(of: [started], timeout: 2.0)
        XCTAssertTrue(store.cancel(id: item.id))
        await gate.open()
        let processed = await runTask.value
        XCTAssertTrue(processed.isEmpty)
        XCTAssertFalse(store.items.contains(where: { $0.id == item.id }))
    }

    func testProfileStoreSignOutClearsOAuthTokensAndScrubsDefaultsCopy() {
        let store = MorphProfileStore(loadPersisted: false)
        _ = store.beginGoogleBrowserSignIn(openBrowser: false)
        let account = store.completePendingBrowserSignIn(
            detectedEmail: "user@example.com",
            detectedDisplayName: "Test User",
            googleAccessToken: "secret-access-token",
            googleRefreshToken: "secret-refresh-token"
        )
        XCTAssertNotNil(account)
        XCTAssertEqual(store.accounts.first?.googleAccessToken, "secret-access-token")
        XCTAssertEqual(store.accounts.first?.googleRefreshToken, "secret-refresh-token")

        let scrubbed = MorphProfileStore.scrubbedAccountsForDefaults(store.accounts)
        XCTAssertNil(scrubbed.first?.googleAccessToken)
        XCTAssertNil(scrubbed.first?.googleRefreshToken)
        XCTAssertEqual(scrubbed.first?.email, "user@example.com")

        if let id = account?.id {
            store.signOutAccount(id)
        }
        XCTAssertEqual(store.accounts.first?.isSignedIn, false)
        XCTAssertNil(store.accounts.first?.googleAccessToken)
        XCTAssertNil(store.accounts.first?.googleRefreshToken)
        XCTAssertNil(store.supabaseSession)
    }

    func testConversationStoreRestoresDefaultBotsWhenDiskHasEmptyOrCustomOnlyBots() throws {
        let dir = tempDir.appendingPathComponent("conv-empty-bots", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let botsURL = dir.appendingPathComponent("bots.json")
        try Data("[]".utf8).write(to: botsURL)

        let store = MorphConversationStore(storageDirectoryURL: dir)
        XCTAssertFalse(store.bots.isEmpty)
        XCTAssertEqual(store.activeBot.id, "morph")
        XCTAssertEqual(store.bot(for: "missing").id, "morph")

        let custom = store.createBot(
            name: "Helper",
            subtitle: "Custom",
            instructions: "Help",
            tools: [.files],
            keepOngoingConversation: true
        )
        store.deleteBot(id: custom.id)
        XCTAssertTrue(store.bots.contains(where: { $0.isBuiltIn }))

        store.bots = []
        XCTAssertEqual(store.activeBot.id, "morph")
        XCTAssertEqual(store.bot(for: "coder").id, "morph")
    }

    func testScheduleStoreBoundsOverflowAndInfinityWithoutCrashing() {
        let storageURL = tempDir.appendingPathComponent("schedules-overflow.json")
        let store = MorphScheduleStore(storageURL: storageURL)

        let hugeDigits = String(repeating: "9", count: 400)
        let parsed = store.scheduleFromNaturalLanguage(
            "remind me in \(hugeDigits) hours every \(hugeDigits) days"
        )
        XCTAssertNotNil(parsed)
        XCTAssertTrue(parsed?.intervalSeconds?.isFinite ?? false)
        XCTAssertLessThanOrEqual(parsed?.intervalSeconds ?? 0, 3_153_600_000)

        let infItem = store.schedule(
            title: "Inf Test",
            kind: .task,
            goalOrMessage: "Check",
            delaySeconds: .infinity,
            intervalSeconds: .infinity
        )
        XCTAssertTrue(infItem.intervalSeconds?.isFinite ?? false)
        XCTAssertLessThanOrEqual(infItem.intervalSeconds ?? 0, 3_153_600_000)

        let reloaded = MorphScheduleStore(storageURL: storageURL)
        XCTAssertEqual(reloaded.items.count, 2)

        XCTAssertFalse(MorphScheduleStore.relativeNextRunLabel(for: .distantFuture, now: .distantPast).isEmpty)
        XCTAssertFalse(MorphScheduleStore.relativeNextRunLabel(for: Date(timeIntervalSinceNow: 1e20)).isEmpty)
        XCTAssertNotNil(MorphScheduleStore.intervalLabel(for: .infinity))
        XCTAssertNotNil(MorphScheduleStore.intervalLabel(for: 1e20))
        XCTAssertNil(MorphScheduleStore.intervalLabel(for: .nan))
    }

    func testConversationStoreRelativeTimestampHandlesExtremeDatesWithoutOverflow() {
        XCTAssertFalse(MorphConversationStore.relativeTimestamp(for: .distantPast, now: .distantFuture).isEmpty)
        XCTAssertFalse(MorphConversationStore.relativeTimestamp(for: Date(timeIntervalSince1970: -1e20), now: Date()).isEmpty)
        XCTAssertEqual(MorphConversationStore.relativeTimestamp(for: Date().addingTimeInterval(300), now: Date()), "Just now")
        XCTAssertEqual(MorphConversationStore.relativeTimestamp(for: Date().addingTimeInterval(-90_000), now: Date()), "Yesterday")
    }

    func testCorruptedJSONFilesAreBackedUpBeforeReset() throws {
        let scheduleURL = tempDir.appendingPathComponent("schedules.json")
        try Data("{not valid json".utf8).write(to: scheduleURL)
        let scheduleStore = MorphScheduleStore(storageDirectoryURLFallback: scheduleURL)
        XCTAssertTrue(scheduleStore.items.isEmpty)
        let scheduleBackups = try FileManager.default.contentsOfDirectory(atPath: tempDir.path)
            .filter { $0.hasPrefix("schedules.corrupt.") && $0.hasSuffix(".json") }
        XCTAssertEqual(scheduleBackups.count, 1)

        let brainDir = tempDir.appendingPathComponent("brain", isDirectory: true)
        try FileManager.default.createDirectory(at: brainDir, withIntermediateDirectories: true)
        let brainURL = brainDir.appendingPathComponent("memories.json")
        try Data("{corrupt brain".utf8).write(to: brainURL)
        let brainStore = SecondBrainStore(directoryURL: brainDir)
        XCTAssertTrue(brainStore.listMemories().isEmpty)
        let brainBackups = try FileManager.default.contentsOfDirectory(atPath: brainDir.path)
            .filter { $0.hasPrefix("memories.corrupt.") && $0.hasSuffix(".json") }
        XCTAssertEqual(brainBackups.count, 1)

        let convDir = tempDir.appendingPathComponent("conv", isDirectory: true)
        try FileManager.default.createDirectory(at: convDir, withIntermediateDirectories: true)
        try Data("{corrupt bots".utf8).write(to: convDir.appendingPathComponent("bots.json"))
        try Data("{corrupt convs".utf8).write(to: convDir.appendingPathComponent("conversations.json"))
        let convStore = MorphConversationStore(storageDirectoryURL: convDir)
        XCTAssertFalse(convStore.bots.isEmpty)
        XCTAssertTrue(convStore.conversations.isEmpty)
        let convFiles = try FileManager.default.contentsOfDirectory(atPath: convDir.path)
        XCTAssertEqual(convFiles.filter { $0.hasPrefix("bots.corrupt.") && $0.hasSuffix(".json") }.count, 1)
        XCTAssertEqual(convFiles.filter { $0.hasPrefix("conversations.corrupt.") && $0.hasSuffix(".json") }.count, 1)
    }

    func testMorphSecretsDoesNotLoadFromCurrentWorkingDirectory() {
        let fakeHome = tempDir.appendingPathComponent("home", isDirectory: true)
        let candidates = MorphSecrets.dotEnvCandidates(homeDirectory: fakeHome)
        XCTAssertEqual(candidates, [fakeHome.appendingPathComponent(".config/morph/.env")])
        let cwdEnv = URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent(".env")
        XCTAssertFalse(candidates.contains(cwdEnv))
    }

    func testProfileStorePreservesTokensInDefaultsWhenKeychainSaveFails() throws {
        let suiteName = "StatePersistenceHardeningTests.\(UUID().uuidString)"
        guard let isolatedDefaults = UserDefaults(suiteName: suiteName) else {
            XCTFail("Failed to create isolated UserDefaults suite")
            return
        }
        defer {
            isolatedDefaults.removePersistentDomain(forName: suiteName)
        }

        let store = MorphProfileStore(loadPersisted: false)
        _ = store.beginGoogleBrowserSignIn(openBrowser: false)
        let account = store.completePendingBrowserSignIn(
            detectedEmail: "user@example.com",
            detectedDisplayName: "Test User",
            googleAccessToken: "secret-access-token",
            googleRefreshToken: "secret-refresh-token"
        )
        XCTAssertNotNil(account)

        store.persistToDefaults(
            defaults: isolatedDefaults,
            saveKeychainData: { _, _, _ in false },
            deleteKeychainData: { _, _ in }
        )

        let failedSaveData = try XCTUnwrap(isolatedDefaults.data(forKey: "com.morph.profile.accounts"))
        let failedAccounts = try JSONDecoder().decode([MorphProfileAccount].self, from: failedSaveData)
        XCTAssertEqual(failedAccounts.first?.googleAccessToken, "secret-access-token")
        XCTAssertEqual(failedAccounts.first?.googleRefreshToken, "secret-refresh-token")

        store.persistToDefaults(
            defaults: isolatedDefaults,
            saveKeychainData: { _, _, _ in true },
            deleteKeychainData: { _, _ in }
        )

        let succeededSaveData = try XCTUnwrap(isolatedDefaults.data(forKey: "com.morph.profile.accounts"))
        let succeededAccounts = try JSONDecoder().decode([MorphProfileAccount].self, from: succeededSaveData)
        XCTAssertNil(succeededAccounts.first?.googleAccessToken)
        XCTAssertNil(succeededAccounts.first?.googleRefreshToken)
    }

    func testScheduleRunNowPreventsReentrancyAndMergesLiveMutations() async {
        let storageURL = tempDir.appendingPathComponent("schedules-runnow.json")
        let store = MorphScheduleStore(storageURL: storageURL)
        let item = store.schedule(
            title: "Original RunNow",
            kind: .task,
            goalOrMessage: "run-now-goal",
            delaySeconds: 600,
            intervalSeconds: nil
        )

        let counter = ExecutionCounter()
        let started = XCTestExpectation(description: "runNow executor started")
        let gate = AsyncGate()

        let firstRun = Task {
            await store.runNow(id: item.id) { goal in
                await counter.increment(goal: goal)
                started.fulfill()
                await gate.wait()
                return "first-done"
            }
        }

        await fulfillment(of: [started], timeout: 2.0)

        await store.runNow(id: item.id) { goal in
            await counter.increment(goal: goal)
            return "duplicate-done"
        }
        store.updateTitle("Renamed During RunNow", id: item.id)

        await gate.open()
        await firstRun.value

        let countAfterFirst = await counter.count(for: "run-now-goal")
        XCTAssertEqual(countAfterFirst, 1)

        let updated = store.items.first { $0.id == item.id }
        XCTAssertEqual(updated?.title, "Renamed During RunNow")
        XCTAssertEqual(updated?.lastResultSummary, "first-done")
        XCTAssertEqual(updated?.isEnabled, false)

        await store.runNow(id: item.id) { goal in
            await counter.increment(goal: goal)
            return "second-done"
        }
        let countAfterSecond = await counter.count(for: "run-now-goal")
        XCTAssertEqual(countAfterSecond, 2)
        XCTAssertEqual(store.items.first { $0.id == item.id }?.lastResultSummary, "second-done")
    }

    func testAttachmentRejectsNonRegularFilesAndOversizedFiles() throws {
        let devZero = URL(fileURLWithPath: "/dev/zero")
        XCTAssertNil(MorphAttachmentProcessor.validatedFileSize(at: devZero))
        let devZeroLoaded = MorphAttachmentProcessor.loadAttachment(from: devZero)
        XCTAssertEqual(devZeroLoaded.kind, .other)
        XCTAssertEqual(devZeroLoaded.fileSizeBytes, 0)
        XCTAssertNil(devZeroLoaded.extractedText)

        XCTAssertNil(MorphAttachmentProcessor.validatedFileSize(at: tempDir))
        let dirLoaded = MorphAttachmentProcessor.loadAttachment(from: tempDir)
        XCTAssertEqual(dirLoaded.kind, .other)
        XCTAssertEqual(dirLoaded.fileSizeBytes, 0)
        XCTAssertNil(dirLoaded.extractedText)

        let fifoURL = tempDir.appendingPathComponent("pipe.txt")
        XCTAssertEqual(mkfifo(fifoURL.path, 0o600), 0)
        XCTAssertNil(MorphAttachmentProcessor.validatedFileSize(at: fifoURL))
        let fifoLoaded = MorphAttachmentProcessor.loadAttachment(from: fifoURL)
        XCTAssertEqual(fifoLoaded.kind, .other)
        XCTAssertNil(fifoLoaded.extractedText)

        let oversizedURL = tempDir.appendingPathComponent("oversized.txt")
        FileManager.default.createFile(atPath: oversizedURL.path, contents: nil)
        let handle = try FileHandle(forWritingTo: oversizedURL)
        try handle.truncate(atOffset: UInt64(MorphAttachmentProcessor.maxFileSizeBytes) + 1)
        try handle.close()
        XCTAssertNil(MorphAttachmentProcessor.validatedFileSize(at: oversizedURL))
        let oversizedLoaded = MorphAttachmentProcessor.loadAttachment(from: oversizedURL)
        XCTAssertEqual(oversizedLoaded.kind, .other)
        XCTAssertNil(oversizedLoaded.extractedText)

        let validURL = tempDir.appendingPathComponent("small.txt")
        try Data("hello morph".utf8).write(to: validURL)
        XCTAssertEqual(MorphAttachmentProcessor.validatedFileSize(at: validURL), 11)
        let validLoaded = MorphAttachmentProcessor.loadAttachment(from: validURL)
        XCTAssertEqual(validLoaded.kind, .text)
        XCTAssertEqual(validLoaded.fileSizeBytes, 11)
        XCTAssertEqual(validLoaded.extractedText, "hello morph")
    }

    func testCorruptedFileBackupNeverCollidesWithinSameSecond() throws {
        let scheduleURL = tempDir.appendingPathComponent("schedules-collision.json")
        try Data("{bad1".utf8).write(to: scheduleURL)
        _ = MorphScheduleStore(storageURL: scheduleURL)
        try Data("{bad2".utf8).write(to: scheduleURL)
        _ = MorphScheduleStore(storageURL: scheduleURL)
        let scheduleBackups = try FileManager.default.contentsOfDirectory(atPath: tempDir.path)
            .filter { $0.hasPrefix("schedules-collision.corrupt.") && $0.hasSuffix(".json") }
        XCTAssertEqual(scheduleBackups.count, 2)

        let brainDir = tempDir.appendingPathComponent("brain-collision", isDirectory: true)
        try FileManager.default.createDirectory(at: brainDir, withIntermediateDirectories: true)
        let brainURL = brainDir.appendingPathComponent("memories.json")
        try Data("{bad1".utf8).write(to: brainURL)
        _ = SecondBrainStore(directoryURL: brainDir)
        try Data("{bad2".utf8).write(to: brainURL)
        _ = SecondBrainStore(directoryURL: brainDir)
        let brainBackups = try FileManager.default.contentsOfDirectory(atPath: brainDir.path)
            .filter { $0.hasPrefix("memories.corrupt.") && $0.hasSuffix(".json") }
        XCTAssertEqual(brainBackups.count, 2)

        let convDir = tempDir.appendingPathComponent("conv-collision", isDirectory: true)
        try FileManager.default.createDirectory(at: convDir, withIntermediateDirectories: true)
        let convURL = convDir.appendingPathComponent("conversations.json")
        try Data("{bad1".utf8).write(to: convURL)
        _ = MorphConversationStore(storageDirectoryURL: convDir)
        try Data("{bad2".utf8).write(to: convURL)
        _ = MorphConversationStore(storageDirectoryURL: convDir)
        let convBackups = try FileManager.default.contentsOfDirectory(atPath: convDir.path)
            .filter { $0.hasPrefix("conversations.corrupt.") && $0.hasSuffix(".json") }
        XCTAssertEqual(convBackups.count, 2)
    }

    func testPStackBoundaryValidatorBlocksPathTraversalAndWorkspaceEscape() throws {
        XCTAssertNotNil(
            PStackBoundaryValidator.validateToolCall(
                name: "noca_file_read",
                arguments: ["path": .string("../../etc/passwd")]
            )
        )
        XCTAssertNotNil(
            PStackBoundaryValidator.validateToolCall(
                name: "noca_file_write",
                arguments: ["path": .string("sub/../../escape.txt")]
            )
        )

        let workspace = tempDir.appendingPathComponent("workspace", isDirectory: true)
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)

        XCTAssertNotNil(PStackBoundaryValidator.resolveSafePath("notes/todo.md", within: workspace))
        XCTAssertNil(PStackBoundaryValidator.resolveSafePath("../outside.txt", within: workspace))
        XCTAssertNil(PStackBoundaryValidator.resolveSafePath("/etc/passwd", within: workspace))

        let outsideDir = tempDir.appendingPathComponent("outside", isDirectory: true)
        try FileManager.default.createDirectory(at: outsideDir, withIntermediateDirectories: true)
        let symlinkURL = workspace.appendingPathComponent("escape-link")
        try FileManager.default.createSymbolicLink(at: symlinkURL, withDestinationURL: outsideDir)
        XCTAssertNil(PStackBoundaryValidator.resolveSafePath("escape-link/secret.txt", within: workspace))

        let danglingAbs = workspace.appendingPathComponent("dangling-abs")
        try FileManager.default.createSymbolicLink(
            at: danglingAbs,
            withDestinationURL: outsideDir.appendingPathComponent("pwned.txt")
        )
        XCTAssertNil(PStackBoundaryValidator.resolveSafePath("dangling-abs", within: workspace))

        let danglingRel = workspace.appendingPathComponent("dangling-rel")
        try FileManager.default.createSymbolicLink(
            atPath: danglingRel.path,
            withDestinationPath: "../outside/pwned-rel.txt"
        )
        XCTAssertNil(PStackBoundaryValidator.resolveSafePath("dangling-rel", within: workspace))

        let outsideSubDir = outsideDir.appendingPathComponent("sub", isDirectory: true)
        try FileManager.default.createDirectory(at: outsideSubDir, withIntermediateDirectories: true)
        let subLink = workspace.appendingPathComponent("sub-link")
        try FileManager.default.createSymbolicLink(at: subLink, withDestinationURL: outsideSubDir)
        XCTAssertNil(PStackBoundaryValidator.resolveSafePath("sub-link/../secret.txt", within: workspace))

        let loopA = workspace.appendingPathComponent("loop-a")
        let loopB = workspace.appendingPathComponent("loop-b")
        try FileManager.default.createSymbolicLink(atPath: loopA.path, withDestinationPath: "loop-b")
        try FileManager.default.createSymbolicLink(atPath: loopB.path, withDestinationPath: "loop-a")
        XCTAssertNil(PStackBoundaryValidator.resolveSafePath("loop-a", within: workspace))

        let insideTarget = workspace.appendingPathComponent("notes/todo.md")
        try FileManager.default.createDirectory(at: insideTarget.deletingLastPathComponent(), withIntermediateDirectories: true)
        let goodLink = workspace.appendingPathComponent("good-link")
        try FileManager.default.createSymbolicLink(atPath: goodLink.path, withDestinationPath: "notes/todo.md")
        XCTAssertNotNil(PStackBoundaryValidator.resolveSafePath("good-link", within: workspace))

        XCTAssertNotNil(
            PStackBoundaryValidator.validateToolCall(
                name: "noca_file_write",
                arguments: ["path": .string(outsideDir.appendingPathComponent("pwn.txt").path)],
                workspaceRoot: workspace
            )
        )
        XCTAssertNil(
            PStackBoundaryValidator.validateToolCall(
                name: "noca_file_read",
                arguments: ["path": .string("notes.txt")],
                workspaceRoot: workspace
            )
        )
    }

    func testConversationStoreResolveMentionedBotRequiresLeadingWhitespaceBoundary() throws {
        let dir = tempDir.appendingPathComponent("conv-mention-boundary", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let store = MorphConversationStore(storageDirectoryURL: dir)
        XCTAssertEqual(store.activeBot.id, "morph")

        let emailResult = store.resolveMentionedBotAndPrompt(from: "send report to alice@coder please")
        XCTAssertEqual(emailResult.bot.id, "morph")
        XCTAssertEqual(emailResult.cleanPrompt, "send report to alice@coder please")

        let leadingResult = store.resolveMentionedBotAndPrompt(from: "@coder refactor this")
        XCTAssertEqual(leadingResult.bot.id, "coder")
        XCTAssertEqual(leadingResult.cleanPrompt, "refactor this")

        let midWhitespaceResult = store.resolveMentionedBotAndPrompt(from: "email alice@coder and @coder review")
        XCTAssertEqual(midWhitespaceResult.bot.id, "coder")
        XCTAssertEqual(midWhitespaceResult.cleanPrompt, "email alice@coder and review")
    }
}

private extension MorphScheduleStore {
    convenience init(storageDirectoryURLFallback url: URL) {
        self.init(storageURL: url)
    }
}

private actor ExecutionCounter {
    private var counts: [String: Int] = [:]

    func increment(goal: String) {
        counts[goal, default: 0] += 1
    }

    func count(for goal: String) -> Int {
        counts[goal, default: 0]
    }
}

private actor AsyncGate {
    private var isOpen = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func wait() async {
        if isOpen { return }
        await withCheckedContinuation { continuation in
            waiters.append(continuation)
        }
    }

    func open() {
        isOpen = true
        let pending = waiters
        waiters.removeAll()
        for waiter in pending {
            waiter.resume()
        }
    }
}
