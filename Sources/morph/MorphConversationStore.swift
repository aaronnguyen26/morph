import SwiftUI
import Combine

public enum MorphEffortLevel: String, CaseIterable, Codable, Sendable, Equatable {
    case low
    case medium
    case high
    case max

    public var displayName: String {
        switch self {
        case .low: return "Low"
        case .medium: return "Medium"
        case .high: return "High"
        case .max: return "Max"
        }
    }

    public var shortLabel: String {
        switch self {
        case .low: return "Low"
        case .medium: return "Med"
        case .high: return "High"
        case .max: return "Max"
        }
    }

    public var subtitle: String {
        switch self {
        case .low: return "Fast, concise answers"
        case .medium: return "Balanced depth & speed"
        case .high: return "Deeper reasoning & verification"
        case .max: return "Maximum depth & thorough checks"
        }
    }

    public var stepIndex: Int {
        switch self {
        case .low: return 0
        case .medium: return 1
        case .high: return 2
        case .max: return 3
        }
    }

    public static func from(stepIndex: Int) -> MorphEffortLevel {
        switch Swift.min(Swift.max(stepIndex, 0), 3) {
        case 0: return .low
        case 1: return .medium
        case 2: return .high
        default: return .max
        }
    }

    public var enablesThinking: Bool {
        self == .high || self == .max
    }

    public var recommendedMaxSteps: Int {
        switch self {
        case .low: return 6
        case .medium: return 12
        case .high: return 20
        case .max: return 32
        }
    }
}

public enum MorphBotAccent: String, Codable, CaseIterable, Sendable {
    case pearl
    case blue
    case amber
    case cyan
    case coral

    public var color: Color {
        switch self {
        case .pearl: return Color(red: 0.88, green: 0.90, blue: 0.95)
        case .blue: return Color(red: 0.25, green: 0.56, blue: 0.98)
        case .amber: return Color(red: 0.96, green: 0.68, blue: 0.24)
        case .cyan: return Color(red: 0.24, green: 0.78, blue: 0.88)
        case .coral: return Color(red: 0.96, green: 0.42, blue: 0.34)
        }
    }
}

public enum PlushBudStyle: String, Codable, CaseIterable, Sendable {
    case cream
    case denim
    case honeyScarf
    case mintBeanie
    case peachSprout
    case berryEarmuffs
    case sunnyShades
    case terracottaBeret
    case cloudSleepy

    public var label: String {
        switch self {
        case .cream: return "Cream"
        case .denim: return "Denim"
        case .honeyScarf: return "Scarf"
        case .mintBeanie: return "Beanie"
        case .peachSprout: return "Sprout"
        case .berryEarmuffs: return "Earmuffs"
        case .sunnyShades: return "Shades"
        case .terracottaBeret: return "Beret"
        case .cloudSleepy: return "Cloud"
        }
    }

    public var defaultAccent: MorphBotAccent {
        switch self {
        case .cream: return .pearl
        case .denim: return .blue
        case .honeyScarf: return .amber
        case .mintBeanie: return .cyan
        case .peachSprout: return .coral
        case .berryEarmuffs: return .coral
        case .sunnyShades: return .amber
        case .terracottaBeret: return .coral
        case .cloudSleepy: return .blue
        }
    }
}

public enum MorphBotTool: String, Codable, CaseIterable, Identifiable, Sendable {
    case mail = "Mail"
    case calendar = "Calendar"
    case browser = "Browser"
    case files = "Files"
    case terminal = "Terminal"

    public var id: String { rawValue }
}

public struct MorphBot: Identifiable, Codable, Equatable, Sendable {
    public let id: String
    public var name: String
    public var subtitle: String
    public var iconName: String
    public var accent: MorphBotAccent
    public var budStyle: PlushBudStyle
    public var instructions: String
    public var tools: [MorphBotTool]
    public var keepOngoingConversation: Bool
    public var isBuiltIn: Bool

    public var mentionHandle: String {
        name.replacingOccurrences(of: " ", with: "")
    }

    public init(
        id: String = UUID().uuidString,
        name: String,
        subtitle: String = "Custom agent",
        iconName: String = "sparkles",
        accent: MorphBotAccent = .coral,
        budStyle: PlushBudStyle? = nil,
        instructions: String = "",
        tools: [MorphBotTool] = [.browser, .files],
        keepOngoingConversation: Bool = true,
        isBuiltIn: Bool = false
    ) {
        self.id = id
        self.name = name
        self.subtitle = subtitle
        self.iconName = iconName
        self.accent = accent
        self.budStyle = budStyle ?? Self.defaultStyle(for: id, accent: accent)
        self.instructions = instructions
        self.tools = tools
        self.keepOngoingConversation = keepOngoingConversation
        self.isBuiltIn = isBuiltIn
    }

    private static func defaultStyle(for id: String, accent: MorphBotAccent) -> PlushBudStyle {
        switch id {
        case "morph": return .cream
        case "researcher": return .denim
        case "writer": return .honeyScarf
        case "coder": return .mintBeanie
        default:
            switch accent {
            case .pearl: return .cream
            case .blue: return .denim
            case .amber: return .honeyScarf
            case .cyan: return .mintBeanie
            case .coral: return .peachSprout
            }
        }
    }
}

public struct MorphChatTurn: Identifiable, Codable, Equatable, Sendable {
    public enum Role: String, Codable, Sendable {
        case user
        case assistant
    }

    public let id: UUID
    public let role: Role
    public var text: String
    public let timestamp: Date
    public var stepSummary: String?
    public var quickReplies: [String]
    public let attachments: [MorphChatAttachment]

    private enum CodingKeys: String, CodingKey {
        case id
        case role
        case text
        case timestamp
        case stepSummary
        case quickReplies
        case attachments
    }

    public init(
        id: UUID = UUID(),
        role: Role,
        text: String,
        timestamp: Date = Date(),
        stepSummary: String? = nil,
        quickReplies: [String] = [],
        attachments: [MorphChatAttachment] = []
    ) {
        self.id = id
        self.role = role
        self.text = text
        self.timestamp = timestamp
        self.stepSummary = stepSummary
        self.quickReplies = quickReplies
        self.attachments = attachments
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        role = try container.decode(Role.self, forKey: .role)
        text = try container.decode(String.self, forKey: .text)
        timestamp = try container.decode(Date.self, forKey: .timestamp)
        stepSummary = try container.decodeIfPresent(String.self, forKey: .stepSummary)
        quickReplies = try container.decodeIfPresent([String].self, forKey: .quickReplies) ?? []
        attachments = try container.decodeIfPresent([MorphChatAttachment].self, forKey: .attachments) ?? []
    }
}

public struct MorphConversation: Identifiable, Codable, Equatable, Sendable {
    public let id: UUID
    public var title: String
    public var botID: String
    public var turns: [MorphChatTurn]
    public let createdAt: Date
    public var updatedAt: Date

    public init(
        id: UUID = UUID(),
        title: String = "New Chat",
        botID: String,
        turns: [MorphChatTurn] = [],
        createdAt: Date = Date(),
        updatedAt: Date = Date()
    ) {
        self.id = id
        self.title = title
        self.botID = botID
        self.turns = turns
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }

    public var lastSnippet: String {
        guard let raw = turns.last?.text else { return "No messages yet" }
        let cleaned = MarkdownFormatting.plainText(from: raw)
        return cleaned.isEmpty ? "No messages yet" : cleaned
    }
}

public enum MorphIslandMode: Equatable, Sendable {
    case idle
    case conversation
    case history
    case createBot
    case settings
}

@MainActor
public final class MorphConversationStore: ObservableObject {
    public static let defaultBots: [MorphBot] = [
        MorphBot(
            id: "morph",
            name: "Morph",
            subtitle: "Fast everyday assistant across tasks, schedules, and files",
            iconName: "sparkles",
            accent: .pearl,
            instructions: "Handle everyday questions, quick lookups, and multi-step tasks directly and concisely. Use the user's Second Brain context, local files, browser, or terminal when needed, and verify results before answering. Keep responses short, structured, and free of filler.",
            tools: [.mail, .calendar, .browser, .files, .terminal],
            keepOngoingConversation: true,
            isBuiltIn: true
        ),
        MorphBot(
            id: "researcher",
            name: "Researcher",
            subtitle: "Deep web & file search with sourced findings",
            iconName: "magnifyingglass",
            accent: .blue,
            instructions: "Investigate topics thoroughly using web search, live pages, and local files. Cross-check claims against primary sources, surface exact numbers, dates, and URLs, and organize findings into a scannable summary with clear takeaways. Flag gaps or unverified claims explicitly instead of guessing.",
            tools: [.browser, .files],
            keepOngoingConversation: true,
            isBuiltIn: true
        ),
        MorphBot(
            id: "writer",
            name: "Writer",
            subtitle: "Crisp emails, docs, and rewrites in your voice",
            iconName: "pencil.line",
            accent: .amber,
            instructions: "Draft and edit emails, docs, and messages in clear, natural prose with zero fluff. Match the user's preferred tone from Second Brain and prior context, lead with the main point, and keep sentences short and active. Offer ready-to-send copy without unnecessary preamble.",
            tools: [.mail, .files],
            keepOngoingConversation: true,
            isBuiltIn: true
        ),
        MorphBot(
            id: "coder",
            name: "Coder",
            subtitle: "Codebase debugging, architecture, and Swift helper",
            iconName: "terminal",
            accent: .cyan,
            instructions: "Solve coding and debugging tasks grounded in the active repository. Locate relevant symbols and read only what is needed before proposing or editing code. Keep changes minimal, preserve existing conventions, and verify fixes with real build and test output rather than guessing.",
            tools: [.files, .terminal],
            keepOngoingConversation: true,
            isBuiltIn: true
        )
    ]

    @Published public var bots: [MorphBot]
    @Published public var selectedBotID: String
    @Published public var conversations: [MorphConversation]
    @Published public var activeConversationID: UUID?
    @Published public var effortLevel: MorphEffortLevel {
        didSet {
            UserDefaults.standard.set(effortLevel.rawValue, forKey: Self.effortLevelDefaultsKey)
        }
    }

    private static let effortLevelDefaultsKey = "morph.effortLevel"
    private let storageDirectoryURL: URL?

    public init(storageDirectoryURL: URL? = nil) {
        if let storageDirectoryURL {
            self.storageDirectoryURL = storageDirectoryURL
        } else if !MorphEnvironment.isTestingEnvironment,
                  let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first {
            self.storageDirectoryURL = appSupport.appendingPathComponent("Morph", isDirectory: true)
        } else {
            self.storageDirectoryURL = nil
        }

        self.bots = Self.defaultBots
        self.selectedBotID = "morph"
        self.conversations = []
        self.activeConversationID = nil
        self.effortLevel = UserDefaults.standard.string(forKey: Self.effortLevelDefaultsKey)
            .flatMap(MorphEffortLevel.init(rawValue:)) ?? .medium

        loadFromDisk()
    }

    public func setEffortLevel(_ level: MorphEffortLevel) {
        guard effortLevel != level else { return }
        effortLevel = level
        MorphHaptics.alignment()
    }

    public var activeBot: MorphBot {
        bots.first(where: { $0.id == selectedBotID }) ?? bots.first ?? Self.defaultBots[0]
    }

    public var activeConversation: MorphConversation? {
        guard let activeConversationID else { return nil }
        return conversations.first(where: { $0.id == activeConversationID })
    }

    public func bot(for id: String) -> MorphBot {
        bots.first(where: { $0.id == id }) ?? bots.first ?? Self.defaultBots[0]
    }

    public func selectBot(_ id: String) {
        guard bots.contains(where: { $0.id == id }) else { return }
        selectedBotID = id
        if let activeID = activeConversationID,
           let index = conversations.firstIndex(where: { $0.id == activeID }),
           conversations[index].turns.isEmpty {
            conversations[index].botID = id
        }
    }

    @discardableResult
    public func startNewConversation(botID: String? = nil) -> MorphConversation {
        let resolvedBotID = botID ?? selectedBotID
        selectedBotID = resolvedBotID
        let conversation = MorphConversation(title: "New Chat", botID: resolvedBotID)
        conversations.insert(conversation, at: 0)
        activeConversationID = conversation.id
        saveToDisk()
        return conversation
    }

    public func selectConversation(_ id: UUID) {
        guard let conversation = conversations.first(where: { $0.id == id }) else { return }
        activeConversationID = id
        selectedBotID = conversation.botID
    }

    public func clearActiveConversation() {
        activeConversationID = nil
    }

    @discardableResult
    public func appendUserTurn(
        _ text: String,
        botID: String? = nil,
        attachments: [MorphChatAttachment] = []
    ) -> MorphConversation {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let targetBotID = botID ?? selectedBotID

        let index: Int
        if let activeID = activeConversationID,
           let existingIndex = conversations.firstIndex(where: { $0.id == activeID }) {
            index = existingIndex
        } else {
            let created = MorphConversation(title: Self.deriveTitle(from: trimmed), botID: targetBotID)
            conversations.insert(created, at: 0)
            activeConversationID = created.id
            index = 0
        }

        if conversations[index].turns.isEmpty || conversations[index].title == "New Chat" || conversations[index].title.hasPrefix("@") {
            conversations[index].title = Self.deriveTitle(from: trimmed)
        }
        conversations[index].botID = targetBotID
        conversations[index].turns.append(MorphChatTurn(role: .user, text: trimmed, attachments: attachments))
        conversations[index].updatedAt = Date()

        let updated = conversations.remove(at: index)
        conversations.insert(updated, at: 0)
        saveToDisk()
        return updated
    }

    public func appendAssistantTurn(
        _ text: String,
        stepSummary: String? = nil,
        conversationID: UUID? = nil
    ) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        guard let targetID = conversationID ?? activeConversationID,
              let index = conversations.firstIndex(where: { $0.id == targetID }) else {
            return
        }

        let lastTurn = conversations[index].turns.last
        if lastTurn?.role == .assistant && lastTurn?.text == trimmed {
            return
        }

        let replies = Self.suggestedFollowUps(for: trimmed, bot: bot(for: conversations[index].botID))
        conversations[index].turns.append(
            MorphChatTurn(
                role: .assistant,
                text: trimmed,
                stepSummary: stepSummary,
                quickReplies: replies
            )
        )
        if conversations[index].title == "New Chat" || conversations[index].title.hasPrefix("@") {
            conversations[index].title = Self.deriveTitle(
                for: conversations[index].turns,
                fallbackAssistantText: trimmed
            )
        }
        conversations[index].updatedAt = Date()
        saveToDisk()
    }

    public func deleteConversation(_ id: UUID) {
        conversations.removeAll { $0.id == id }
        if activeConversationID == id {
            activeConversationID = conversations.first?.id
        }
        saveToDisk()
    }

    public func clearAllConversations() {
        conversations.removeAll()
        activeConversationID = nil
        saveToDisk()
    }

    @discardableResult
    public func createBot(
        name: String,
        subtitle: String = "Custom agent",
        instructions: String,
        iconName: String = "envelope.badge",
        accent: MorphBotAccent = .coral,
        budStyle: PlushBudStyle = .peachSprout,
        tools: [MorphBotTool],
        keepOngoingConversation: Bool
    ) -> MorphBot {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedName = trimmedName.isEmpty ? "Custom Bot" : trimmedName
        let bot = MorphBot(
            name: resolvedName,
            subtitle: subtitle,
            iconName: iconName,
            accent: accent,
            budStyle: budStyle,
            instructions: instructions.trimmingCharacters(in: .whitespacesAndNewlines),
            tools: tools,
            keepOngoingConversation: keepOngoingConversation,
            isBuiltIn: false
        )
        bots.append(bot)
        selectedBotID = bot.id
        saveToDisk()
        return bot
    }

    public func updateBot(
        id: String,
        name: String,
        subtitle: String,
        instructions: String,
        budStyle: PlushBudStyle? = nil
    ) {
        guard let index = bots.firstIndex(where: { $0.id == id }) else { return }
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedName.isEmpty {
            bots[index].name = trimmedName
        }
        let trimmedSubtitle = subtitle.trimmingCharacters(in: .whitespacesAndNewlines)
        bots[index].subtitle = trimmedSubtitle.isEmpty ? "Custom bot" : trimmedSubtitle
        bots[index].instructions = instructions.trimmingCharacters(in: .whitespacesAndNewlines)
        if let budStyle {
            bots[index].budStyle = budStyle
            bots[index].accent = budStyle.defaultAccent
        }
        saveToDisk()
    }

    public func deleteBot(id: String) {
        guard let index = bots.firstIndex(where: { $0.id == id }),
              !bots[index].isBuiltIn else {
            return
        }
        bots.remove(at: index)
        ensureDefaultBotsPresent()
        if selectedBotID == id || !bots.contains(where: { $0.id == selectedBotID }) {
            selectedBotID = bots.first?.id ?? "morph"
        }
        saveToDisk()
    }

    public func mentionQuery(in text: String) -> String? {
        guard let atIndex = text.lastIndex(of: "@") else { return nil }
        if atIndex > text.startIndex {
            let prev = text[text.index(before: atIndex)]
            if !prev.isWhitespace { return nil }
        }
        let afterAt = String(text[text.index(after: atIndex)...])
        if afterAt.contains(where: { $0.isWhitespace }) {
            return nil
        }
        return afterAt
    }

    public func botsMatchingMention(_ query: String) -> [MorphBot] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !trimmed.isEmpty else { return bots }
        return bots.filter {
            $0.name.lowercased().contains(trimmed)
                || $0.mentionHandle.lowercased().contains(trimmed)
        }
    }

    public func applyingMention(_ bot: MorphBot, to text: String) -> String {
        let token = "@\(bot.mentionHandle) "
        guard let atIndex = text.lastIndex(of: "@") else {
            return token + text
        }
        let prefix = String(text[..<atIndex])
        return prefix + token
    }

    public func resolveMentionedBotAndPrompt(from text: String) -> (bot: MorphBot, cleanPrompt: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        for bot in bots {
            let handle = "@\(bot.mentionHandle)"
            var searchStart = trimmed.startIndex
            while searchStart < trimmed.endIndex,
                  let range = trimmed.range(of: handle, options: [.caseInsensitive], range: searchStart..<trimmed.endIndex) {
                let isLeadingBoundary = range.lowerBound == trimmed.startIndex
                    || trimmed[trimmed.index(before: range.lowerBound)].isWhitespace
                let afterMatch = range.upperBound
                let isTrailingBoundary = afterMatch == trimmed.endIndex || trimmed[afterMatch].isWhitespace
                if isLeadingBoundary && isTrailingBoundary {
                    var stripped = trimmed
                    stripped.removeSubrange(range)
                    let clean = stripped
                        .replacingOccurrences(of: "  ", with: " ")
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    return (bot, clean.isEmpty ? trimmed : clean)
                }
                searchStart = range.upperBound
            }
        }
        return (activeBot, trimmed)
    }

    public func buildContextualGoal(for prompt: String, bot: MorphBot? = nil) -> String {
        let active = bot ?? activeBot
        let trimmedPrompt = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedPrompt.isEmpty else { return "" }

        var parts: [String] = []
        if !active.instructions.isEmpty {
            parts.append("Agent role (\(active.name)): \(active.instructions)")
        }

        if active.keepOngoingConversation,
           let conversation = activeConversation,
           !conversation.turns.isEmpty {
            let recentTurns = conversation.turns.suffix(6).map { turn in
                let label = turn.role == .user ? "User" : active.name
                return "\(label): \(turn.text)"
            }
            if !recentTurns.isEmpty {
                parts.append("Conversation so far:\n" + recentTurns.joined(separator: "\n"))
            }
        }

        if parts.isEmpty {
            return trimmedPrompt
        }
        parts.append("Current request: \(trimmedPrompt)")
        return parts.joined(separator: "\n\n")
    }

    public func groupedConversations(
        matching query: String,
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> (today: [MorphConversation], yesterday: [MorphConversation], earlier: [MorphConversation]) {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let filtered = conversations
            .filter { !$0.turns.isEmpty }
            .filter { conv in
                guard !trimmed.isEmpty else { return true }
                if conv.title.lowercased().contains(trimmed) { return true }
                return conv.turns.contains { $0.text.lowercased().contains(trimmed) }
            }
            .sorted { $0.updatedAt > $1.updatedAt }

        var today: [MorphConversation] = []
        var yesterday: [MorphConversation] = []
        var earlier: [MorphConversation] = []

        for conv in filtered {
            if calendar.isDate(conv.updatedAt, inSameDayAs: now) {
                today.append(conv)
            } else if let yday = calendar.date(byAdding: .day, value: -1, to: now),
                      calendar.isDate(conv.updatedAt, inSameDayAs: yday) {
                yesterday.append(conv)
            } else {
                earlier.append(conv)
            }
        }
        return (today, yesterday, earlier)
    }

    public static func deriveTitle(from prompt: String) -> String {
        var words = prompt.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        while let first = words.first, isLeadingMentionToken(first) {
            words.removeFirst()
        }
        guard !words.isEmpty else { return "New Chat" }
        var title = words.prefix(5).joined(separator: " ")
        if let firstChar = title.first, firstChar.isLowercase {
            title = firstChar.uppercased() + title.dropFirst()
        }
        return words.count > 5 ? "\(title)…" : title
    }

    private static func isLeadingMentionToken(_ token: String) -> Bool {
        guard token.hasPrefix("@"), token.count > 1 else { return false }
        return token.dropFirst().allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_") }
    }

    private static func deriveTitle(
        for turns: [MorphChatTurn],
        fallbackAssistantText: String? = nil
    ) -> String {
        if let firstUserText = turns.first(where: { $0.role == .user })?.text {
            let derived = deriveTitle(from: firstUserText)
            if derived != "New Chat" {
                return derived
            }
        }
        if let assistantText = fallbackAssistantText ?? turns.first(where: { $0.role == .assistant })?.text {
            let firstLine = MarkdownFormatting.plainText(from: assistantText)
                .components(separatedBy: .newlines)
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .first(where: { !$0.isEmpty }) ?? ""
            return deriveTitle(from: firstLine)
        }
        return "New Chat"
    }

    public static func suggestedFollowUps(for answer: String, bot: MorphBot) -> [String] {
        switch bot.id {
        case "writer":
            return ["Make it shorter", "More formal", "Turn into bullets"]
        case "coder":
            return ["Explain this", "Add tests", "Simplify"]
        case "researcher":
            return ["Summarize key points", "Compare options", "Dig deeper"]
        default:
            if answer.count > 220 {
                return ["Make it shorter", "Next steps", "Turn into bullets"]
            }
            return ["Tell me more", "Next steps", "Make it shorter"]
        }
    }

    public static func relativeTimestamp(for date: Date, now: Date = Date()) -> String {
        let interval = now.timeIntervalSince(date)
        if !interval.isFinite {
            if interval == .infinity {
                let formatter = DateFormatter()
                formatter.dateFormat = "MMM d"
                let formatted = formatter.string(from: date)
                return formatted.isEmpty ? "Earlier" : formatted
            }
            return "Just now"
        }
        if interval <= 0 { return "Just now" }
        if interval < 172800 {
            let seconds = Int(interval)
            if seconds < 60 { return "Just now" }
            if seconds < 3600 { return "\(seconds / 60)m ago" }
            if seconds < 86400 { return "\(seconds / 3600)h ago" }
            return "Yesterday"
        }
        let formatter = DateFormatter()
        formatter.dateFormat = "MMM d"
        let formatted = formatter.string(from: date)
        return formatted.isEmpty ? "Earlier" : formatted
    }

    // MARK: - Persistence

    private func ensureDefaultBotsPresent() {
        var existingByID: [String: MorphBot] = [:]
        for bot in bots {
            existingByID[bot.id] = bot
        }
        let defaultIDs = Set(Self.defaultBots.map(\.id))
        var merged: [MorphBot] = Self.defaultBots.map { fallback in
            if var loaded = existingByID[fallback.id] {
                loaded.isBuiltIn = true
                return loaded
            }
            return fallback
        }
        for bot in bots where !defaultIDs.contains(bot.id) {
            merged.append(bot)
        }
        bots = merged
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

    private func loadFromDisk() {
        guard let dir = storageDirectoryURL else { return }
        let botsURL = dir.appendingPathComponent("bots.json")
        let convsURL = dir.appendingPathComponent("conversations.json")

        if FileManager.default.fileExists(atPath: botsURL.path) {
            do {
                let data = try Data(contentsOf: botsURL)
                let decoded = try JSONDecoder().decode([MorphBot].self, from: data)
                bots = decoded
            } catch {
                backupCorruptedFile(at: botsURL)
                bots = Self.defaultBots
            }
        }
        ensureDefaultBotsPresent()
        if !bots.contains(where: { $0.id == selectedBotID }) {
            selectedBotID = bots.first?.id ?? "morph"
        }

        if FileManager.default.fileExists(atPath: convsURL.path) {
            do {
                let data = try Data(contentsOf: convsURL)
                conversations = try JSONDecoder().decode([MorphConversation].self, from: data)
                var didUpdateTitles = false
                for index in conversations.indices {
                    let conv = conversations[index]
                    guard !conv.turns.isEmpty,
                          conv.title.hasPrefix("@") || conv.title == "New Chat" else {
                        continue
                    }
                    let updatedTitle = Self.deriveTitle(for: conv.turns)
                    if updatedTitle != conv.title {
                        conversations[index].title = updatedTitle
                        didUpdateTitles = true
                    }
                }
                if didUpdateTitles {
                    saveToDisk()
                }
            } catch {
                backupCorruptedFile(at: convsURL)
                conversations = []
            }
        }
    }

    private func saveToDisk() {
        guard let dir = storageDirectoryURL else { return }
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let botsURL = dir.appendingPathComponent("bots.json")
        let convsURL = dir.appendingPathComponent("conversations.json")

        if let data = try? JSONEncoder().encode(bots) {
            try? data.write(to: botsURL, options: .atomic)
        }
        if let data = try? JSONEncoder().encode(conversations) {
            try? data.write(to: convsURL, options: .atomic)
        }
    }
}
