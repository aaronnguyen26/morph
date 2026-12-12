import Foundation

public struct CalendarEvent: Identifiable, Codable, Equatable, Sendable {
    public let id: String
    public var title: String
    public var description: String
    public var startTime: Date
    public var endTime: Date
    public var isAllDay: Bool
    public var meetLink: String?
    public var location: String?
    public var attendees: [String]
    public var colorHex: String?
    public var calendarName: String?
    public var accountEmail: String?
    public var calendarId: String?
    public var hasAlerted: Bool
    public var isCompleted: Bool
    public var recurrence: [String]?
    public var reminderMinutes: Int?
    
    private enum CodingKeys: String, CodingKey {
        case id
        case title
        case description
        case startTime
        case endTime
        case isAllDay
        case meetLink
        case location
        case attendees
        case colorHex
        case calendarName
        case accountEmail
        case calendarId
        case hasAlerted
        case isCompleted
        case recurrence
        case reminderMinutes
    }
    
    /// Unique identifier scoped by account email so shared invites across multiple
    /// Gmail accounts never collide in SwiftUI ForEach lists.
    public var uniqueRenderID: String {
        "\(accountEmail?.lowercased() ?? "")|\(id)"
    }
    
    public init(
        id: String = UUID().uuidString,
        title: String,
        description: String = "",
        startTime: Date,
        endTime: Date,
        isAllDay: Bool = false,
        meetLink: String? = nil,
        location: String? = nil,
        attendees: [String] = [],
        colorHex: String? = nil,
        calendarName: String? = nil,
        accountEmail: String? = nil,
        calendarId: String? = nil,
        hasAlerted: Bool = false,
        isCompleted: Bool = false,
        recurrence: [String]? = nil,
        reminderMinutes: Int? = nil
    ) {
        self.id = id
        self.title = title
        self.description = description
        self.startTime = startTime
        self.endTime = endTime
        self.isAllDay = isAllDay
        self.meetLink = meetLink
        self.location = location
        self.attendees = attendees
        self.colorHex = colorHex
        self.calendarName = calendarName
        self.accountEmail = accountEmail
        self.calendarId = calendarId
        self.hasAlerted = hasAlerted
        self.isCompleted = isCompleted
        self.recurrence = recurrence
        self.reminderMinutes = reminderMinutes
    }
    
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try container.decode(String.self, forKey: .id)
        self.title = try container.decode(String.self, forKey: .title)
        self.description = try container.decodeIfPresent(String.self, forKey: .description) ?? ""
        self.startTime = try container.decode(Date.self, forKey: .startTime)
        self.endTime = try container.decode(Date.self, forKey: .endTime)
        self.isAllDay = try container.decodeIfPresent(Bool.self, forKey: .isAllDay) ?? false
        self.meetLink = try container.decodeIfPresent(String.self, forKey: .meetLink)
        self.location = try container.decodeIfPresent(String.self, forKey: .location)
        self.attendees = try container.decodeIfPresent([String].self, forKey: .attendees) ?? []
        self.colorHex = try container.decodeIfPresent(String.self, forKey: .colorHex)
        self.calendarName = try container.decodeIfPresent(String.self, forKey: .calendarName)
        self.accountEmail = try container.decodeIfPresent(String.self, forKey: .accountEmail)
        self.calendarId = try container.decodeIfPresent(String.self, forKey: .calendarId)
        self.hasAlerted = try container.decodeIfPresent(Bool.self, forKey: .hasAlerted) ?? false
        self.isCompleted = try container.decodeIfPresent(Bool.self, forKey: .isCompleted) ?? false
        self.recurrence = try container.decodeIfPresent([String].self, forKey: .recurrence)
        self.reminderMinutes = try container.decodeIfPresent(Int.self, forKey: .reminderMinutes)
    }
    
    public var formattedTimeRange: String {
        if isAllDay {
            return "All Day"
        }
        let formatter = DateFormatter()
        formatter.dateFormat = "h:mm a"
        return "\(formatter.string(from: startTime)) - \(formatter.string(from: endTime))"
    }
    
    public var formattedStartTime: String {
        if isAllDay {
            return "All Day"
        }
        let formatter = DateFormatter()
        formatter.dateFormat = "h:mm a"
        return formatter.string(from: startTime)
    }
    
    public var isStartingSoon: Bool {
        let diff = startTime.timeIntervalSinceNow
        return diff > 0 && diff <= 900 // Within 15 minutes
    }
    
    public var isNow: Bool {
        let now = Date()
        return startTime <= now && endTime >= now
    }
    
    public var minutesUntilStart: Int {
        let diff = startTime.timeIntervalSinceNow
        return max(0, Int(diff / 60))
    }
    
    public var hasMeetLink: Bool {
        guard let link = meetLink?.trimmingCharacters(in: .whitespacesAndNewlines) else { return false }
        return !link.isEmpty
    }
    
    public var isTaskItem: Bool {
        id.hasPrefix("gtask_") || id.hasPrefix("local_gtask_")
    }
    
    public var isRecurring: Bool {
        !(recurrence?.isEmpty ?? true)
    }
}

public enum CalendarRecurrenceRule: String, CaseIterable, Identifiable, Codable, Sendable {
    case none = "Does not repeat"
    case daily = "Daily"
    case weekdays = "Every weekday (Mon-Fri)"
    case weekly = "Weekly"
    case monthly = "Monthly"
    case yearly = "Yearly"
    
    public var id: String { rawValue }
    
    public var rrule: String? {
        switch self {
        case .none: return nil
        case .daily: return "RRULE:FREQ=DAILY"
        case .weekdays: return "RRULE:FREQ=WEEKLY;BYDAY=MO,TU,WE,TH,FR"
        case .weekly: return "RRULE:FREQ=WEEKLY"
        case .monthly: return "RRULE:FREQ=MONTHLY"
        case .yearly: return "RRULE:FREQ=YEARLY"
        }
    }
    
    public var recurrenceArray: [String]? {
        guard let r = rrule else { return nil }
        return [r]
    }
    
    public static func from(recurrence: [String]?) -> CalendarRecurrenceRule {
        guard let first = recurrence?.first?.uppercased() else { return .none }
        if first.contains("FREQ=DAILY") { return .daily }
        if first.contains("FREQ=WEEKLY") && first.contains("BYDAY=MO,TU,WE,TH,FR") { return .weekdays }
        if first.contains("FREQ=WEEKLY") { return .weekly }
        if first.contains("FREQ=MONTHLY") { return .monthly }
        if first.contains("FREQ=YEARLY") { return .yearly }
        return .none
    }
}

public struct GoogleCalendarColor: Identifiable, Hashable, Equatable, Sendable {
    public let id: String
    public let name: String
    public let hex: String
    
    public init(id: String, name: String, hex: String) {
        self.id = id
        self.name = name
        self.hex = hex
    }
    
    public static let standardPalette: [GoogleCalendarColor] = [
        GoogleCalendarColor(id: "1", name: "Lavender", hex: "#7986cb"),
        GoogleCalendarColor(id: "2", name: "Sage", hex: "#33b679"),
        GoogleCalendarColor(id: "3", name: "Grape", hex: "#8e24aa"),
        GoogleCalendarColor(id: "4", name: "Flamingo", hex: "#e67c73"),
        GoogleCalendarColor(id: "5", name: "Banana", hex: "#f6bf26"),
        GoogleCalendarColor(id: "6", name: "Tangerine", hex: "#f4511e"),
        GoogleCalendarColor(id: "7", name: "Peacock", hex: "#039be5"),
        GoogleCalendarColor(id: "8", name: "Graphite", hex: "#616161"),
        GoogleCalendarColor(id: "9", name: "Blueberry", hex: "#3f51b5"),
        GoogleCalendarColor(id: "10", name: "Basil", hex: "#0b8043"),
        GoogleCalendarColor(id: "11", name: "Tomato", hex: "#d50000")
    ]
    
    public static func hexForColorId(_ colorId: String?) -> String? {
        guard let id = colorId else { return nil }
        return standardPalette.first(where: { $0.id == id })?.hex
    }
    
    public static func labelName(for hex: String?) -> String? {
        guard let h = hex?.lowercased() else { return nil }
        return standardPalette.first(where: { $0.hex.lowercased() == h })?.name
    }
}

public struct CalendarLabelOption: Identifiable, Hashable, Equatable, Sendable {
    public let id: String
    public let name: String
    public let colorHex: String
    public let isPrimary: Bool
    public let accountEmail: String?
    
    public init(id: String, name: String, colorHex: String, isPrimary: Bool = false, accountEmail: String? = nil) {
        self.id = id
        self.name = name
        self.colorHex = colorHex
        self.isPrimary = isPrimary
        self.accountEmail = accountEmail
    }
}

public struct GoogleTaskListInfo: Identifiable, Hashable, Equatable, Sendable {
    public let id: String
    public let title: String
    public let accountEmail: String?
    
    public init(id: String, title: String, accountEmail: String? = nil) {
        self.id = id
        self.title = title
        self.accountEmail = accountEmail
    }
}

public struct CalendarAccount: Identifiable, Codable, Equatable, Hashable, Sendable {
    public let id: String
    public var email: String
    public var displayName: String
    public var avatarURL: String?
    public var colorHex: String
    public var isVisible: Bool
    public var isAuthenticated: Bool
    public var tokenFilePath: String?
    public var lastSyncDate: Date?
    
    public static let accountPalette: [String] = [
        "#4285f4", // Google Blue
        "#34a853", // Google Green
        "#a142f4", // Purple
        "#f4511e", // Tangerine
        "#039be5", // Peacock
        "#f6bf26"  // Banana
    ]
    
    private enum CodingKeys: String, CodingKey {
        case id
        case email
        case displayName
        case avatarURL
        case colorHex
        case isVisible
        case isAuthenticated
        case tokenFilePath
        case lastSyncDate
    }
    
    public init(
        email: String,
        displayName: String? = nil,
        avatarURL: String? = nil,
        colorHex: String? = nil,
        isVisible: Bool = true,
        isAuthenticated: Bool = false,
        tokenFilePath: String? = nil,
        lastSyncDate: Date? = nil
    ) {
        let normalized = email.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        self.id = normalized
        self.email = normalized
        let localPart = normalized.components(separatedBy: "@").first ?? normalized
        let trimmedName = displayName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        self.displayName = trimmedName.isEmpty ? localPart : trimmedName
        let trimmedAvatar = avatarURL?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.avatarURL = (trimmedAvatar?.isEmpty == false) ? trimmedAvatar : nil
        self.colorHex = colorHex ?? Self.accountPalette[0]
        self.isVisible = isVisible
        self.isAuthenticated = isAuthenticated
        self.tokenFilePath = tokenFilePath
        self.lastSyncDate = lastSyncDate
    }
    
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let rawEmail = try container.decode(String.self, forKey: .email)
        let normalized = rawEmail.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        self.id = try container.decodeIfPresent(String.self, forKey: .id) ?? normalized
        self.email = normalized
        let localPart = normalized.components(separatedBy: "@").first ?? normalized
        let decodedName = try container.decodeIfPresent(String.self, forKey: .displayName)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        self.displayName = decodedName.isEmpty ? localPart : decodedName
        let decodedAvatar = try container.decodeIfPresent(String.self, forKey: .avatarURL)?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.avatarURL = (decodedAvatar?.isEmpty == false) ? decodedAvatar : nil
        self.colorHex = try container.decodeIfPresent(String.self, forKey: .colorHex) ?? Self.accountPalette[0]
        self.isVisible = try container.decodeIfPresent(Bool.self, forKey: .isVisible) ?? true
        self.isAuthenticated = try container.decodeIfPresent(Bool.self, forKey: .isAuthenticated) ?? false
        self.tokenFilePath = try container.decodeIfPresent(String.self, forKey: .tokenFilePath)
        self.lastSyncDate = try container.decodeIfPresent(Date.self, forKey: .lastSyncDate)
    }
    
    public var shortLabel: String {
        if !displayName.isEmpty {
            return displayName
        }
        return email.components(separatedBy: "@").first ?? email
    }
}
