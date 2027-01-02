import Foundation

// MARK: - Memory Models

public enum BrainMemoryKind: String, Codable, Sendable, CaseIterable {
    case fact
    case preference
    case projectNote = "project_note"
    case episodic
}

public struct BrainMemoryEntry: Identifiable, Codable, Sendable, Equatable {
    public let id: UUID
    public var topic: String
    public var content: String
    public var tags: [String]
    public var source: String
    public var kind: BrainMemoryKind
    public let createdAt: Date
    public var updatedAt: Date

    public init(
        id: UUID = UUID(),
        topic: String,
        content: String,
        tags: [String] = [],
        source: String = "agent",
        kind: BrainMemoryKind = .fact,
        createdAt: Date = Date(),
        updatedAt: Date = Date()
    ) {
        self.id = id
        self.topic = topic
        self.content = content
        self.tags = tags
        self.source = source
        self.kind = kind
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }
}

public struct BrainRecallMatch: Sendable, Equatable {
    public let entry: BrainMemoryEntry
    public let score: Double

    public init(entry: BrainMemoryEntry, score: Double) {
        self.entry = entry
        self.score = score
    }
}

// MARK: - SecondBrainStore

/// Thread-safe, persistent local knowledge & episodic memory store under `~/.morph/brain/`.
/// Uses atomic JSON writes so memories survive crashes and restarts cleanly.
public final class SecondBrainStore: @unchecked Sendable {
    public static let defaultDirectoryURL: URL = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(".morph", isDirectory: true)
        .appendingPathComponent("brain", isDirectory: true)

    /// Shared store instance. Automatically uses an isolated temporary directory during `swift test`
    /// so tests never pollute the user's `~/.morph/brain/` directory.
    public static let shared: SecondBrainStore = {
        if MorphEnvironment.isTestingEnvironment {
            let testDir = FileManager.default.temporaryDirectory
                .appendingPathComponent("morph-brain-tests-\(ProcessInfo.processInfo.processIdentifier)", isDirectory: true)
            return SecondBrainStore(directoryURL: testDir)
        }
        return SecondBrainStore(directoryURL: defaultDirectoryURL)
    }()

    public let directoryURL: URL
    public let storeFileURL: URL

    private let lock = NSLock()
    private let maxEntries: Int
    private var memories: [BrainMemoryEntry] = []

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

    public init(directoryURL: URL = SecondBrainStore.defaultDirectoryURL, maxEntries: Int = 500) {
        self.directoryURL = directoryURL
        self.storeFileURL = directoryURL.appendingPathComponent("memories.json", isDirectory: false)
        self.maxEntries = max(1, maxEntries)
        loadFromDiskLocked()
    }

    // MARK: - Public API

    /// Saves a memory/fact/preference/project note.
    /// Non-episodic memories with an existing matching `topic` (case-insensitive) are updated in place
    /// so preferences and facts stay current without stale duplicates.
    @discardableResult
    public func remember(
        topic: String,
        content: String,
        tags: [String] = [],
        source: String = "agent",
        kind: BrainMemoryKind = .fact,
        append: Bool = false,
        now: Date = Date()
    ) -> BrainMemoryEntry {
        let cleanTopic = topic.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanContent = content.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanSource = source.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedTopic = cleanTopic.isEmpty ? "note" : cleanTopic
        let resolvedSource = cleanSource.isEmpty ? "agent" : cleanSource
        let normalizedTags = Self.normalizeTags(tags)

        lock.lock()
        defer { lock.unlock() }

        if kind != .episodic,
           let existingIndex = memories.firstIndex(where: {
               $0.kind != .episodic && $0.topic.caseInsensitiveCompare(resolvedTopic) == .orderedSame
           }) {
            var existing = memories[existingIndex]
            existing.topic = resolvedTopic
            if append {
                if existing.content.isEmpty {
                    existing.content = cleanContent
                } else if !cleanContent.isEmpty {
                    existing.content = existing.content + "\n" + cleanContent
                }
            } else {
                existing.content = cleanContent
            }
            existing.tags = Self.normalizeTags(existing.tags + normalizedTags)
            existing.source = resolvedSource
            existing.kind = kind
            existing.updatedAt = now
            memories[existingIndex] = existing
            persistLocked()
            return existing
        }

        let entry = BrainMemoryEntry(
            topic: resolvedTopic,
            content: cleanContent,
            tags: normalizedTags,
            source: resolvedSource,
            kind: kind,
            createdAt: now,
            updatedAt: now
        )
        memories.append(entry)
        pruneIfNeededLocked()
        persistLocked()
        return entry
    }

    /// Records a completed agent task summary/outcome as episodic memory so Morph learns across tasks.
    @discardableResult
    public func recordTaskOutcome(
        goal: String,
        outcome: String,
        success: Bool,
        stepCount: Int,
        toolsUsed: [String] = [],
        now: Date = Date()
    ) -> BrainMemoryEntry {
        let cleanGoal = goal.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanOutcome = outcome.trimmingCharacters(in: .whitespacesAndNewlines)
        let truncatedGoal = cleanGoal.count > 80
            ? String(cleanGoal.prefix(77)) + "..."
            : cleanGoal
        let truncatedOutcome = cleanOutcome.count > 600
            ? String(cleanOutcome.prefix(597)) + "..."
            : cleanOutcome

        let uniqueTools = Self.normalizeTags(toolsUsed)
        var contentLines = [
            "Goal: \(cleanGoal)",
            "Status: \(success ? "succeeded" : "failed") (\(stepCount) step\(stepCount == 1 ? "" : "s"))"
        ]
        if !uniqueTools.isEmpty {
            contentLines.append("Tools: \(uniqueTools.joined(separator: ", "))")
        }
        if !truncatedOutcome.isEmpty {
            contentLines.append("Outcome: \(truncatedOutcome)")
        }

        let tags = Self.normalizeTags(["task", success ? "succeeded" : "failed"] + uniqueTools)
        return remember(
            topic: "Task: \(truncatedGoal)",
            content: contentLines.joined(separator: "\n"),
            tags: tags,
            source: "agent_task",
            kind: .episodic,
            now: now
        )
    }

    /// Searches and recalls relevant memories scored by keyword, tag, and recency.
    public func recall(
        query: String,
        limit: Int = 5,
        kind: BrainMemoryKind? = nil,
        tags: [String] = [],
        now: Date = Date()
    ) -> [BrainRecallMatch] {
        let effectiveLimit = max(1, limit)
        let trimmedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedFilterTags = Self.normalizeTags(tags)

        lock.lock()
        let snapshot = memories
        lock.unlock()

        let filteredSnapshot = snapshot.filter {
            Self.matchesFilter($0, kind: kind, normalizedTags: normalizedFilterTags)
        }
        guard !filteredSnapshot.isEmpty else { return [] }

        if trimmedQuery.isEmpty {
            return filteredSnapshot
                .sorted { $0.updatedAt > $1.updatedAt }
                .prefix(effectiveLimit)
                .map { BrainRecallMatch(entry: $0, score: Self.recencyScore(updatedAt: $0.updatedAt, now: now)) }
        }

        let lowerQuery = trimmedQuery.lowercased()
        let tokens = Self.tokenize(lowerQuery)

        var matches: [BrainRecallMatch] = []
        matches.reserveCapacity(min(filteredSnapshot.count, effectiveLimit))

        for entry in filteredSnapshot {
            let relevance = Self.relevanceScore(
                entry: entry,
                lowerQuery: lowerQuery,
                tokens: tokens
            )
            guard relevance > 0 else { continue }

            let recency = Self.recencyScore(updatedAt: entry.updatedAt, now: now)
            let kindBonus = entry.kind == .episodic ? 0.0 : 0.25
            let totalScore = relevance + recency + kindBonus
            matches.append(BrainRecallMatch(entry: entry, score: totalScore))
        }

        matches.sort { lhs, rhs in
            if abs(lhs.score - rhs.score) > 0.0001 {
                return lhs.score > rhs.score
            }
            return lhs.entry.updatedAt > rhs.entry.updatedAt
        }

        if matches.count > effectiveLimit {
            return Array(matches.prefix(effectiveLimit))
        }
        return matches
    }

    /// Lists stored memories ordered by most recently updated first.
    public func list(kind: BrainMemoryKind? = nil, tags: [String] = [], limit: Int? = nil) -> [BrainMemoryEntry] {
        let normalizedFilterTags = Self.normalizeTags(tags)

        lock.lock()
        let snapshot = memories
        lock.unlock()

        let filtered = snapshot.filter {
            Self.matchesFilter($0, kind: kind, normalizedTags: normalizedFilterTags)
        }
        let sorted = filtered.sorted { $0.updatedAt > $1.updatedAt }
        if let limit, limit >= 0 {
            return Array(sorted.prefix(limit))
        }
        return sorted
    }

    /// Lists stored memories ordered by most recently updated first.
    public func listMemories(kind: BrainMemoryKind? = nil, tags: [String] = [], limit: Int? = nil) -> [BrainMemoryEntry] {
        list(kind: kind, tags: tags, limit: limit)
    }

    /// Removes a memory by UUID. Returns `true` if a matching memory was removed.
    @discardableResult
    public func forgetMemory(id: UUID) -> Bool {
        lock.lock()
        defer { lock.unlock() }

        guard let index = memories.firstIndex(where: { $0.id == id }) else {
            return false
        }
        memories.remove(at: index)
        persistLocked()
        return true
    }

    /// Removes a memory by UUID string. Returns `true` if a matching memory was removed.
    @discardableResult
    public func forgetMemory(idString: String) -> Bool {
        let trimmed = idString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let uuid = UUID(uuidString: trimmed) else {
            return false
        }
        return forgetMemory(id: uuid)
    }

    /// Clears all stored memories and persists the empty state.
    public func clearAll() {
        lock.lock()
        defer { lock.unlock() }
        memories.removeAll()
        persistLocked()
    }

    /// Formats a concise context block of relevant memories for injection into Morph's prompt.
    public func formattedContextBlock(for query: String, limit: Int = 5) -> String? {
        let matches = recall(query: query, limit: limit)
        guard !matches.isEmpty else { return nil }

        let lines = matches.map { match -> String in
            let entry = match.entry
            let singleLineContent = entry.content
                .replacingOccurrences(of: "\n", with: " | ")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let clippedContent = singleLineContent.count > 240
                ? String(singleLineContent.prefix(237)) + "..."
                : singleLineContent
            let tagSuffix = entry.tags.isEmpty ? "" : " [tags: \(entry.tags.joined(separator: ", "))]"
            return "- [\(entry.kind.rawValue)] \(entry.topic): \(clippedContent)\(tagSuffix)"
        }

        return """
        Relevant Second Brain Memories (from ~/.morph/brain/):
        \(lines.joined(separator: "\n"))
        """
    }

    // MARK: - Persistence

    private func loadFromDiskLocked() {
        guard FileManager.default.fileExists(atPath: storeFileURL.path) else {
            memories = []
            return
        }
        do {
            let data = try Data(contentsOf: storeFileURL)
            memories = try Self.decoder.decode([BrainMemoryEntry].self, from: data)
        } catch {
            backupCorruptedFileLocked(at: storeFileURL)
            memories = []
        }
    }

    private func backupCorruptedFileLocked(at url: URL) {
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

    private func persistLocked() {
        do {
            try FileManager.default.createDirectory(at: directoryURL, withIntermediateDirectories: true)
            let data = try Self.encoder.encode(memories)
            try data.write(to: storeFileURL, options: [.atomic])
        } catch {
            // Best-effort local persistence; keep in-memory state consistent.
        }
    }

    private func pruneIfNeededLocked() {
        guard memories.count > maxEntries else { return }
        // Prefer pruning oldest episodic memories first before evicting facts/preferences.
        while memories.count > maxEntries {
            if let oldestEpisodicIndex = memories
                .enumerated()
                .filter({ $0.element.kind == .episodic })
                .min(by: { $0.element.updatedAt < $1.element.updatedAt })?
                .offset {
                memories.remove(at: oldestEpisodicIndex)
            } else if let oldestIndex = memories
                .enumerated()
                .min(by: { $0.element.updatedAt < $1.element.updatedAt })?
                .offset {
                memories.remove(at: oldestIndex)
            } else {
                break
            }
        }
    }

    // MARK: - Scoring & Normalization

    private static func matchesFilter(
        _ entry: BrainMemoryEntry,
        kind: BrainMemoryKind?,
        normalizedTags: [String]
    ) -> Bool {
        if let kind, entry.kind != kind {
            return false
        }
        if !normalizedTags.isEmpty {
            let entryTags = Set(normalizeTags(entry.tags))
            if !normalizedTags.allSatisfy({ entryTags.contains($0) }) {
                return false
            }
        }
        return true
    }

    private static func normalizeTags(_ tags: [String]) -> [String] {
        var seen = Set<String>()
        var result: [String] = []
        for tag in tags {
            let normalized = tag
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .lowercased()
            guard !normalized.isEmpty, seen.insert(normalized).inserted else { continue }
            result.append(normalized)
        }
        return result
    }

    private static func tokenize(_ text: String) -> [String] {
        let rawTokens = text
            .lowercased()
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
        let meaningful = rawTokens.filter { $0.count >= 2 }
        return meaningful.isEmpty ? rawTokens : meaningful
    }

    private static func relevanceScore(
        entry: BrainMemoryEntry,
        lowerQuery: String,
        tokens: [String]
    ) -> Double {
        let lowerTopic = entry.topic.lowercased()
        let lowerContent = entry.content.lowercased()
        let lowerTags = entry.tags.map { $0.lowercased() }

        var score = 0.0

        if lowerTopic == lowerQuery {
            score += 6.0
        } else if lowerTopic.contains(lowerQuery) {
            score += 3.5
        }

        if lowerContent.contains(lowerQuery) {
            score += 2.5
        }

        for tag in lowerTags {
            if tag == lowerQuery {
                score += 4.0
            } else if tag.contains(lowerQuery) {
                score += 2.0
            }
        }

        for token in tokens {
            if lowerTopic.contains(token) {
                score += 2.0
            }
            if lowerTags.contains(where: { $0 == token }) {
                score += 2.5
            } else if lowerTags.contains(where: { $0.contains(token) }) {
                score += 1.2
            }
            if lowerContent.contains(token) {
                score += 1.5
            }
        }

        return score
    }

    private static func recencyScore(updatedAt: Date, now: Date) -> Double {
        let ageSeconds = max(0, now.timeIntervalSince(updatedAt))
        let ageDays = ageSeconds / 86_400.0
        return 1.5 / (1.0 + ageDays / 7.0)
    }
}
