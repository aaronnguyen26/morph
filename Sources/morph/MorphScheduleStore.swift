import Combine
import Foundation

@MainActor
public final class MorphScheduleStore: ObservableObject {
    public struct ScheduledItem: Identifiable, Codable, Equatable, Sendable {
        public enum Kind: String, Codable, Sendable, Equatable, CaseIterable {
            case reminder
            case task
        }

        public let id: UUID
        public var title: String
        public var kind: Kind
        public var goalOrMessage: String
        public var nextRunAt: Date
        public var intervalSeconds: TimeInterval?
        public var isEnabled: Bool
        public var lastRunAt: Date?
        public var lastResultSummary: String?

        public init(
            id: UUID = UUID(),
            title: String,
            kind: Kind,
            goalOrMessage: String,
            nextRunAt: Date,
            intervalSeconds: TimeInterval? = nil,
            isEnabled: Bool = true,
            lastRunAt: Date? = nil,
            lastResultSummary: String? = nil
        ) {
            self.id = id
            self.title = title
            self.kind = kind
            self.goalOrMessage = goalOrMessage
            self.nextRunAt = nextRunAt
            self.intervalSeconds = intervalSeconds
            self.isEnabled = isEnabled
            self.lastRunAt = lastRunAt
            self.lastResultSummary = lastResultSummary
        }
    }

    public static let defaultStorageURL: URL = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(".morph", isDirectory: true)
        .appendingPathComponent("schedules.json", isDirectory: false)

    public static let shared: MorphScheduleStore = {
        if MorphEnvironment.isTestingEnvironment {
            let testURL = FileManager.default.temporaryDirectory
                .appendingPathComponent("morph-schedules-tests-\(ProcessInfo.processInfo.processIdentifier).json", isDirectory: false)
            return MorphScheduleStore(storageURL: testURL)
        }
        return MorphScheduleStore(storageURL: defaultStorageURL)
    }()

    @Published public private(set) var items: [ScheduledItem] = []

    public var hasActiveSchedules: Bool {
        items.contains(where: \.isEnabled)
    }

    public let storageURL: URL
    private var schedulerTask: Task<Void, Never>?

    private static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }()

    private static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()

    public init(storageURL: URL = MorphScheduleStore.defaultStorageURL) {
        self.storageURL = storageURL
        loadFromDisk()
    }

    @discardableResult
    public func schedule(
        title: String,
        kind: ScheduledItem.Kind,
        goalOrMessage: String,
        delaySeconds: TimeInterval,
        intervalSeconds: TimeInterval? = nil
    ) -> ScheduledItem {
        let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanGoalOrMessage = goalOrMessage.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedTitle = cleanTitle.isEmpty ? (kind == .reminder ? "Reminder" : "Scheduled Task") : cleanTitle
        let resolvedInterval = intervalSeconds.flatMap { $0 > 0 ? $0 : nil }
        let nextRunAt = Date().addingTimeInterval(max(0, delaySeconds))

        let item = ScheduledItem(
            title: resolvedTitle,
            kind: kind,
            goalOrMessage: cleanGoalOrMessage,
            nextRunAt: nextRunAt,
            intervalSeconds: resolvedInterval,
            isEnabled: true
        )
        items.append(item)
        persist()
        return item
    }

    @discardableResult
    public func cancel(id: UUID) -> Bool {
        guard let index = items.firstIndex(where: { $0.id == id }) else {
            return false
        }
        items.remove(at: index)
        persist()
        return true
    }

    public func setEnabled(_ isEnabled: Bool, id: UUID) {
        guard let index = items.firstIndex(where: { $0.id == id }) else {
            return
        }
        items[index].isEnabled = isEnabled
        if isEnabled && items[index].nextRunAt < Date() {
            items[index].nextRunAt = Date().addingTimeInterval(items[index].intervalSeconds ?? 60)
        }
        persist()
    }

    public static func relativeNextRunLabel(for date: Date, now: Date = Date()) -> String {
        let delta = date.timeIntervalSince(now)
        if delta <= 0 {
            return "Due now"
        }
        if delta < 3600 {
            let minutes = max(1, Int(delta / 60))
            return "in \(minutes)m"
        }
        if delta < 86400 {
            let hours = max(1, Int(delta / 3600))
            return "in \(hours)h"
        }
        let days = max(1, Int(delta / 86400))
        return "in \(days)d"
    }

    public static func intervalLabel(for seconds: TimeInterval?) -> String? {
        guard let seconds, seconds > 0 else {
            return nil
        }
        if seconds < 3600 {
            let minutes = max(1, Int(seconds / 60))
            return "Every \(minutes)m"
        }
        if seconds == 86400 {
            return "Daily"
        }
        if seconds < 86400 {
            let hours = max(1, Int(seconds / 3600))
            return "Every \(hours)h"
        }
        let days = max(1, Int(seconds / 86400))
        return "Every \(days)d"
    }

    public func listItems() -> [ScheduledItem] {
        items.sorted { $0.nextRunAt < $1.nextRunAt }
    }

    public func startScheduler(taskExecutor: (@Sendable (String) async -> String)? = nil) {
        schedulerTask?.cancel()
        schedulerTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 15_000_000_000)
                guard !Task.isCancelled, let self else { break }
                _ = await self.processDueItems(now: Date(), taskExecutor: taskExecutor)
            }
        }
    }

    public func stopScheduler() {
        schedulerTask?.cancel()
        schedulerTask = nil
    }

    @discardableResult
    public func processDueItems(
        now: Date = Date(),
        taskExecutor: (@Sendable (String) async -> String)? = nil
    ) async -> [ScheduledItem] {
        let dueIDs = items
            .filter { $0.isEnabled && $0.nextRunAt <= now }
            .map(\.id)

        guard !dueIDs.isEmpty else { return [] }

        var processed: [ScheduledItem] = []
        processed.reserveCapacity(dueIDs.count)

        for id in dueIDs {
            guard let index = items.firstIndex(where: { $0.id == id }) else { continue }
            var item = items[index]
            guard item.isEnabled && item.nextRunAt <= now else { continue }

            switch item.kind {
            case .reminder:
                let summary = item.goalOrMessage.isEmpty ? item.title : item.goalOrMessage
                MorphNotificationManager.shared.notifyTaskCompleted(summary: summary)
                item.lastResultSummary = "Reminder: \(summary)"

            case .task:
                if let taskExecutor {
                    let result = await taskExecutor(item.goalOrMessage)
                    item.lastResultSummary = result
                } else {
                    item.lastResultSummary = "No task executor configured"
                }
            }

            item.lastRunAt = now
            if let interval = item.intervalSeconds, interval > 0 {
                item.nextRunAt = now.addingTimeInterval(interval)
            } else {
                item.isEnabled = false
            }

            if let currentIndex = items.firstIndex(where: { $0.id == id }) {
                items[currentIndex] = item
            }
            processed.append(item)
        }

        if !processed.isEmpty {
            persist()
        }
        return processed
    }

    // MARK: - Persistence

    private func loadFromDisk() {
        guard FileManager.default.fileExists(atPath: storageURL.path) else {
            items = []
            return
        }
        do {
            let data = try Data(contentsOf: storageURL)
            items = try Self.decoder.decode([ScheduledItem].self, from: data)
        } catch {
            items = []
        }
    }

    private func persist() {
        do {
            let directory = storageURL.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let data = try Self.encoder.encode(items)
            try data.write(to: storageURL, options: [.atomic])
        } catch {
            // Best-effort local persistence; keep in-memory state consistent.
        }
    }
}
