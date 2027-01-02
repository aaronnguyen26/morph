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
    private var inFlightItemIDs: Set<UUID> = []

    private static let maxScheduleSeconds: TimeInterval = 3_153_600_000

    private static func boundedDelaySeconds(_ value: TimeInterval) -> TimeInterval {
        if value == .infinity { return maxScheduleSeconds }
        guard value.isFinite else { return 0 }
        return min(max(0, value), maxScheduleSeconds)
    }

    private static func boundedIntervalSeconds(_ value: TimeInterval?) -> TimeInterval? {
        guard let value, value > 0 else { return nil }
        if value == .infinity { return maxScheduleSeconds }
        guard value.isFinite else { return nil }
        return min(value, maxScheduleSeconds)
    }

    private static func safeClampedInt(_ value: Double) -> Int {
        guard value.isFinite else {
            return value == .infinity ? Int.max : 0
        }
        if value >= Double(Int.max) { return Int.max }
        if value <= Double(Int.min) { return Int.min }
        return Int(value)
    }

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
        let resolvedInterval = Self.boundedIntervalSeconds(intervalSeconds)
        let nextRunAt = Date().addingTimeInterval(Self.boundedDelaySeconds(delaySeconds))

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
            let fallbackInterval = Self.boundedIntervalSeconds(items[index].intervalSeconds) ?? 60
            items[index].nextRunAt = Date().addingTimeInterval(fallbackInterval)
        }
        persist()
    }

    public static func relativeNextRunLabel(for date: Date, now: Date = Date()) -> String {
        let delta = date.timeIntervalSince(now)
        if !delta.isFinite {
            return delta == .infinity ? "in \(Int.max)d" : "Due now"
        }
        if delta <= 0 {
            return "Due now"
        }
        if delta < 3600 {
            let minutes = max(1, safeClampedInt(delta / 60))
            return "in \(minutes)m"
        }
        if delta < 86400 {
            let hours = max(1, safeClampedInt(delta / 3600))
            return "in \(hours)h"
        }
        let days = max(1, safeClampedInt(delta / 86400))
        return "in \(days)d"
    }

    public static func intervalLabel(for seconds: TimeInterval?) -> String? {
        guard let bounded = boundedIntervalSeconds(seconds) else {
            return nil
        }
        if bounded < 3600 {
            let minutes = max(1, safeClampedInt(bounded / 60))
            return "Every \(minutes)m"
        }
        if bounded == 86400 {
            return "Daily"
        }
        if bounded < 86400 {
            let hours = max(1, safeClampedInt(bounded / 3600))
            return "Every \(hours)h"
        }
        let days = max(1, safeClampedInt(bounded / 86400))
        return "Every \(days)d"
    }

    public enum DailyBucket: String, CaseIterable, Sendable {
        case morning = "MORNING"
        case afternoon = "AFTERNOON"
        case evening = "EVENING"
    }

    public static func dailyBucket(for date: Date, calendar: Calendar = .current) -> DailyBucket {
        let hour = calendar.component(.hour, from: date)
        if hour < 12 {
            return .morning
        }
        if hour < 17 {
            return .afternoon
        }
        return .evening
    }

    public static func clockTimeLabel(for date: Date) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "h:mm a"
        return formatter.string(from: date)
    }

    public func updateTitle(_ newTitle: String, id: UUID) {
        let cleaned = newTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty,
              let index = items.firstIndex(where: { $0.id == id }) else {
            return
        }
        items[index].title = cleaned
        persist()
    }

    public func runNow(
        id: UUID,
        taskExecutor: (@Sendable (String) async -> String)? = nil
    ) async {
        guard !inFlightItemIDs.contains(id),
              let index = items.firstIndex(where: { $0.id == id }) else {
            return
        }
        let snapshot = items[index]
        if await executeSingleItem(
            id: id,
            snapshot: snapshot,
            now: Date(),
            taskExecutor: taskExecutor
        ) != nil {
            persist()
        }
    }

    @discardableResult
    public func scheduleFromNaturalLanguage(
        _ input: String,
        goalOverride: String? = nil,
        recentConversationTitles: [String] = [],
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> ScheduledItem? {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedGoal = (goalOverride ?? trimmed).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty || !resolvedGoal.isEmpty else { return nil }

        let parseSource = trimmed.isEmpty ? resolvedGoal : trimmed
        let parsed = Self.parseNaturalLanguageSchedule(
            parseSource,
            recentConversationTitles: recentConversationTitles,
            now: now,
            calendar: calendar
        )
        let item = ScheduledItem(
            title: parsed.title,
            kind: parsed.kind,
            goalOrMessage: resolvedGoal.isEmpty ? trimmed : resolvedGoal,
            nextRunAt: parsed.nextRunAt,
            intervalSeconds: parsed.intervalSeconds,
            isEnabled: true
        )
        items.append(item)
        persist()
        return item
    }

    public static func recommendedEffortLevel(for goal: String) -> MorphEffortLevel {
        let lower = goal.lowercased()
        let complexMarkers = [
            "analyze", "research", "compare", "debug", "implement",
            "refactor", "audit", "deep dive", "multi-step", "report"
        ]
        if complexMarkers.contains(where: { lower.contains($0) }) || goal.count > 240 {
            return .medium
        }
        return .low
    }

    public static func parseNaturalLanguageSchedule(
        _ input: String,
        recentConversationTitles: [String] = [],
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> (title: String, kind: ScheduledItem.Kind, nextRunAt: Date, intervalSeconds: TimeInterval?) {
        let lower = input.lowercased()
        let kind: ScheduledItem.Kind = (lower.contains("remind me") || lower.hasPrefix("reminder")) ? .reminder : .task
        let intervalSeconds = parseIntervalSeconds(from: lower)
        let nextRunAt = parseNextRunDate(from: lower, now: now, calendar: calendar)
        let title = deriveSmartTitle(from: input, recentConversationTitles: recentConversationTitles)
        return (title, kind, nextRunAt, intervalSeconds)
    }

    public static func deriveSmartTitle(
        from input: String,
        recentConversationTitles: [String] = []
    ) -> String {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "Scheduled Task" }

        let lower = trimmed.lowercased()
        let shortcuts: [(keywords: [String], title: String)] = [
            (["calendar", "summar"], "Calendar Summary"),
            (["pull request", "summar"], "PR Summary"),
            (["pr", "summar"], "PR Summary"),
            (["pr", "triage"], "PR Triage"),
            (["email", "summar"], "Inbox Summary"),
            (["inbox", "summar"], "Inbox Summary"),
            (["morning brief"], "Morning Brief"),
            (["morning", "update"], "Morning Update"),
            (["healthcheck"], "Repo Healthcheck"),
            (["health check"], "Health Check"),
            (["repo", "health"], "Repo Healthcheck"),
            (["standup"], "Standup Summary"),
            (["wrap-up"], "Wrap-up Reminder"),
            (["wrap up"], "Wrap-up Reminder"),
            (["expense"], "Expense Report"),
            (["weather"], "Weather Brief")
        ]
        for rule in shortcuts where rule.keywords.allSatisfy({ lower.contains($0) }) {
            return rule.title
        }

        var cleaned = trimmed
        let stripPatterns = [
            #"(?i)\bevery\s+(?:day|morning|afternoon|evening|weekday|hour)\b"#,
            #"(?i)\bevery\s+\d+\s*(?:s|sec|secs|second|seconds|m|min|mins|minute|minutes|h|hr|hrs|hour|hours|d|day|days)\b"#,
            #"(?i)\b(?:daily|hourly|tomorrow|today|tonight)\b"#,
            #"(?i)\b(?:at|around|by)\s+\d{1,2}(?::\d{2})?\s*(?:a\.?m\.?|p\.?m\.?)?\b"#,
            #"(?i)\b\d{1,2}(?::\d{2})?\s*(?:a\.?m\.?|p\.?m\.?)\b"#,
            #"(?i)\bin\s+\d+\s*(?:s|sec|secs|second|seconds|m|min|mins|minute|minutes|h|hr|hrs|hour|hours)\b"#,
            #"(?i)\bin\s+the\s+(?:morning|afternoon|evening)\b"#,
            #"(?i)\b(?:ok|okay|hey|hi|morph|sure|alright)\b"#,
            #"(?i)\b(?:i\s+want\s+you\s+to|i\s+need\s+you\s+to|could\s+you|can\s+you|would\s+you|please|remind\s+me\s+to|help\s+me|pull\s+up\s+my|check\s+my|look\s+at\s+my|give\s+me|tell\s+me|show\s+me|send\s+me)\b"#,
            #"(?i)\bwhat\s+i\s+have\s+done(?:\s+for\s+today)?\b"#
        ]
        for pattern in stripPatterns {
            if let regex = try? NSRegularExpression(pattern: pattern) {
                let range = NSRange(cleaned.startIndex..<cleaned.endIndex, in: cleaned)
                cleaned = regex.stringByReplacingMatches(in: cleaned, range: range, withTemplate: " ")
            }
        }

        let stopWords: Set<String> = [
            "a", "an", "and", "are", "as", "at", "be", "by", "do", "for", "from",
            "get", "give", "have", "i", "in", "into", "is", "it", "make", "me", "my",
            "of", "ok", "okay", "on", "or", "our", "put", "run", "schedule", "send",
            "set", "show", "so", "tell", "that", "the", "this", "to", "up", "what",
            "with", "you", "your", "am", "pm"
        ]
        let words = cleaned
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
            .filter { $0.rangeOfCharacter(from: .letters) != nil }
            .filter { !stopWords.contains($0.lowercased()) }

        let chosen = Array(words.prefix(3))
        if chosen.isEmpty {
            if let recentTitle = recentConversationTitles.first(where: {
                !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && $0 != "New Chat"
            }) {
                let shortRecent = recentTitle.split(separator: " ").prefix(3).joined(separator: " ")
                if !shortRecent.isEmpty {
                    return shortRecent
                }
            }
            if lower.contains("morning") { return "Morning Check-in" }
            if lower.contains("afternoon") { return "Afternoon Check-in" }
            if lower.contains("evening") { return "Evening Check-in" }
            return lower.contains("remind") ? "Scheduled Reminder" : "Scheduled Task"
        }
        return chosen.map { word in
            if word.count <= 3 && word == word.uppercased() {
                return word
            }
            return word.prefix(1).uppercased() + word.dropFirst().lowercased()
        }.joined(separator: " ")
    }

    private static func parseIntervalSeconds(from lower: String) -> TimeInterval? {
        if lower.contains("daily") || lower.contains("every day") || lower.contains("every morning")
            || lower.contains("every afternoon") || lower.contains("every evening") || lower.contains("every weekday") {
            return 86400
        }
        if lower.contains("hourly") || lower.contains("every hour") {
            return 3600
        }
        let pattern = #"every\s+(\d+)\s*(s|sec|secs|second|seconds|m|min|mins|minute|minutes|h|hr|hrs|hour|hours|d|day|days)\b"#
        if let regex = try? NSRegularExpression(pattern: pattern),
           let match = regex.firstMatch(in: lower, range: NSRange(lower.startIndex..<lower.endIndex, in: lower)),
           let numRange = Range(match.range(at: 1), in: lower),
           let unitRange = Range(match.range(at: 2), in: lower),
           let value = Double(lower[numRange]) {
            let unit = String(lower[unitRange])
            let rawSeconds: TimeInterval?
            if unit.hasPrefix("s") { rawSeconds = value.isFinite ? max(5, value) : maxScheduleSeconds }
            else if unit.hasPrefix("m") { rawSeconds = value.isFinite ? value * 60 : maxScheduleSeconds }
            else if unit.hasPrefix("h") { rawSeconds = value.isFinite ? value * 3600 : maxScheduleSeconds }
            else if unit.hasPrefix("d") { rawSeconds = value.isFinite ? value * 86400 : maxScheduleSeconds }
            else { rawSeconds = nil }
            if let rawSeconds {
                return boundedIntervalSeconds(rawSeconds)
            }
        }
        return nil
    }

    private static func parseNextRunDate(from lower: String, now: Date, calendar: Calendar) -> Date {
        let relPattern = #"\bin\s+(\d+)\s*(s|sec|secs|second|seconds|m|min|mins|minute|minutes|h|hr|hrs|hour|hours)\b"#
        if let regex = try? NSRegularExpression(pattern: relPattern),
           let match = regex.firstMatch(in: lower, range: NSRange(lower.startIndex..<lower.endIndex, in: lower)),
           let numRange = Range(match.range(at: 1), in: lower),
           let unitRange = Range(match.range(at: 2), in: lower),
           let value = Double(lower[numRange]) {
            let unit = String(lower[unitRange])
            if unit.hasPrefix("s") {
                return now.addingTimeInterval(boundedDelaySeconds(value.isFinite ? max(5, value) : maxScheduleSeconds))
            }
            if unit.hasPrefix("m") {
                return now.addingTimeInterval(boundedDelaySeconds(value.isFinite ? value * 60 : maxScheduleSeconds))
            }
            if unit.hasPrefix("h") {
                return now.addingTimeInterval(boundedDelaySeconds(value.isFinite ? value * 3600 : maxScheduleSeconds))
            }
        }

        let clockPattern = #"(?:at\s+)?(\d{1,2})(?::(\d{2}))?\s*(a\.?m\.?|p\.?m\.?)?\b"#
        if let regex = try? NSRegularExpression(pattern: clockPattern) {
            let matches = regex.matches(in: lower, range: NSRange(lower.startIndex..<lower.endIndex, in: lower))
            for match in matches {
                let fullRange = Range(match.range(at: 0), in: lower)
                let matchedText = fullRange.map { String(lower[$0]) } ?? ""
                let hasColon = match.range(at: 2).location != NSNotFound
                let hasAmPm = match.range(at: 3).location != NSNotFound
                let hasAt = matchedText.hasPrefix("at")
                guard hasColon || hasAmPm || hasAt else { continue }

                guard let hourRange = Range(match.range(at: 1), in: lower),
                      var hour = Int(lower[hourRange]) else { continue }
                let minute: Int
                if let minRange = Range(match.range(at: 2), in: lower) {
                    minute = Int(lower[minRange]) ?? 0
                } else {
                    minute = 0
                }
                if hasAmPm, let amPmRange = Range(match.range(at: 3), in: lower) {
                    let marker = lower[amPmRange].replacingOccurrences(of: ".", with: "")
                    if marker == "pm" && hour < 12 { hour += 12 }
                    if marker == "am" && hour == 12 { hour = 0 }
                }
                guard (0...23).contains(hour), (0...59).contains(minute) else { continue }

                var components = calendar.dateComponents([.year, .month, .day], from: now)
                components.hour = hour
                components.minute = minute
                components.second = 0
                if var candidate = calendar.date(from: components) {
                    if lower.contains("tomorrow") {
                        candidate = calendar.date(byAdding: .day, value: 1, to: candidate) ?? candidate
                    } else if candidate <= now {
                        candidate = calendar.date(byAdding: .day, value: 1, to: candidate) ?? candidate
                    }
                    return candidate
                }
            }
        }

        if lower.contains("morning") {
            return nextDateForHour(8, minute: 0, now: now, calendar: calendar)
        }
        if lower.contains("afternoon") {
            return nextDateForHour(14, minute: 0, now: now, calendar: calendar)
        }
        if lower.contains("evening") || lower.contains("tonight") {
            return nextDateForHour(18, minute: 30, now: now, calendar: calendar)
        }
        return now.addingTimeInterval(900)
    }

    private static func nextDateForHour(_ hour: Int, minute: Int, now: Date, calendar: Calendar) -> Date {
        var components = calendar.dateComponents([.year, .month, .day], from: now)
        components.hour = hour
        components.minute = minute
        components.second = 0
        guard let candidate = calendar.date(from: components) else {
            return now.addingTimeInterval(3600)
        }
        if candidate <= now {
            return calendar.date(byAdding: .day, value: 1, to: candidate) ?? candidate
        }
        return candidate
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
            .filter { $0.isEnabled && $0.nextRunAt <= now && !inFlightItemIDs.contains($0.id) }
            .map(\.id)

        guard !dueIDs.isEmpty else { return [] }

        var processed: [ScheduledItem] = []
        processed.reserveCapacity(dueIDs.count)

        for id in dueIDs {
            guard !inFlightItemIDs.contains(id),
                  let index = items.firstIndex(where: { $0.id == id }) else {
                continue
            }
            let snapshot = items[index]
            guard snapshot.isEnabled && snapshot.nextRunAt <= now else { continue }

            if let updated = await executeSingleItem(
                id: id,
                snapshot: snapshot,
                now: now,
                taskExecutor: taskExecutor
            ) {
                processed.append(updated)
            }
        }

        if !processed.isEmpty {
            persist()
        }
        return processed
    }

    private func executeSingleItem(
        id: UUID,
        snapshot: ScheduledItem,
        now: Date,
        taskExecutor: (@Sendable (String) async -> String)?
    ) async -> ScheduledItem? {
        guard !inFlightItemIDs.contains(id) else { return nil }
        inFlightItemIDs.insert(id)
        defer { inFlightItemIDs.remove(id) }

        let resultSummary: String
        switch snapshot.kind {
        case .reminder:
            let summary = snapshot.goalOrMessage.isEmpty ? snapshot.title : snapshot.goalOrMessage
            MorphNotificationManager.shared.notifyTaskCompleted(summary: summary)
            resultSummary = "Reminder: \(summary)"

        case .task:
            if let taskExecutor {
                resultSummary = await taskExecutor(snapshot.goalOrMessage)
            } else {
                resultSummary = "No task executor configured"
            }
        }

        guard let currentIndex = items.firstIndex(where: { $0.id == id }) else {
            return nil
        }

        items[currentIndex].lastResultSummary = resultSummary
        items[currentIndex].lastRunAt = now
        if let interval = Self.boundedIntervalSeconds(items[currentIndex].intervalSeconds) {
            items[currentIndex].nextRunAt = now.addingTimeInterval(interval)
        } else {
            items[currentIndex].isEnabled = false
        }

        return items[currentIndex]
    }

    // MARK: - Persistence

    private func loadFromDisk() {
        guard FileManager.default.fileExists(atPath: storageURL.path) else {
            items = []
            return
        }
        do {
            let data = try Data(contentsOf: storageURL)
            let decoded = try Self.decoder.decode([ScheduledItem].self, from: data)
            items = decoded.map { item in
                var sanitized = item
                sanitized.intervalSeconds = Self.boundedIntervalSeconds(item.intervalSeconds)
                return sanitized
            }
        } catch {
            backupCorruptedFile(at: storageURL)
            items = []
        }
    }

    private func backupCorruptedFile(at url: URL) {
        let fm = FileManager.default
        guard fm.fileExists(atPath: url.path) else { return }
        let stem = url.deletingPathExtension().lastPathComponent
        let ext = url.pathExtension.isEmpty ? "json" : url.pathExtension
        let timestamp = Int64(Date().timeIntervalSince1970 * 1000)
        let uniqueSuffix = UUID().uuidString.prefix(8).lowercased()
        let backupURL = url.deletingLastPathComponent()
            .appendingPathComponent("\(stem).corrupt.\(timestamp)-\(uniqueSuffix).\(ext)")
        do {
            try fm.moveItem(at: url, to: backupURL)
        } catch {
            try? fm.copyItem(at: url, to: backupURL)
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
