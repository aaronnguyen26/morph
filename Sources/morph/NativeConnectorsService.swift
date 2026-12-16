import EventKit
import Foundation

/// Errors thrown by `NativeConnectorsService` for EventKit permissions, input validation, and Google REST APIs.
public enum NativeConnectorError: LocalizedError, Sendable, Equatable {
    case permissionDenied(String)
    case testingEnvironmentBlocked(String)
    case invalidDate(String)
    case invalidInput(String)
    case httpError(statusCode: Int, message: String)
    case decodingError(String)

    public var errorDescription: String? {
        switch self {
        case .permissionDenied(let message):
            return message
        case .testingEnvironmentBlocked(let message):
            return message
        case .invalidDate(let message):
            return message
        case .invalidInput(let message):
            return message
        case .httpError(let statusCode, let message):
            return "Google API HTTP \(statusCode): \(message)"
        case .decodingError(let message):
            return "Failed to decode response: \(message)"
        }
    }
}

/// Direct native Apple EventKit (Calendar, Reminders) and Google Workspace REST API (Gmail, Calendar, Drive)
/// service so Morph can read and act on user data without opening browser login walls.
public actor NativeConnectorsService {
    public static let shared = NativeConnectorsService()

    private let eventStore = EKEventStore()
    private let session: URLSession

    private struct CalendarEventItem: Sendable {
        let title: String
        let startDate: Date
        let endDate: Date
        let isAllDay: Bool
        let location: String?
        let notes: String?
        let source: String
    }

    private struct ReminderItem: Sendable {
        let title: String
        let isCompleted: Bool
        let dueDate: Date?
        let priority: Int
        let listTitle: String
        let notes: String?
    }

    public init(session: URLSession = .shared) {
        self.session = session
    }

    // MARK: - Apple EventKit Permissions

    /// Requests full access to Apple Calendar events via EventKit.
    public func requestCalendarAccess() async throws -> Bool {
        let status = EKEventStore.authorizationStatus(for: .event)
        switch status {
        case .fullAccess:
            return true
        case .denied, .restricted:
            return false
        case .notDetermined, .writeOnly:
            if MorphEnvironment.isTestingEnvironment {
                throw NativeConnectorError.testingEnvironmentBlocked(
                    "Calendar TCC permission prompt is suppressed in test mode."
                )
            }
            return try await eventStore.requestFullAccessToEvents()
        @unknown default:
            return false
        }
    }

    /// Requests full access to Apple Reminders via EventKit.
    public func requestRemindersAccess() async throws -> Bool {
        let status = EKEventStore.authorizationStatus(for: .reminder)
        switch status {
        case .fullAccess:
            return true
        case .denied, .restricted:
            return false
        case .notDetermined, .writeOnly:
            if MorphEnvironment.isTestingEnvironment {
                throw NativeConnectorError.testingEnvironmentBlocked(
                    "Reminders TCC permission prompt is suppressed in test mode."
                )
            }
            return try await eventStore.requestFullAccessToReminders()
        @unknown default:
            return false
        }
    }

    // MARK: - Calendar (Apple EventKit + Google Calendar Merge)

    /// Lists upcoming calendar events for the next `daysAhead` days.
    /// Merges Apple EventKit events with Google Calendar primary events when `.calendar` is enabled
    /// and a Google OAuth token is present.
    public func listCalendarEvents(daysAhead: Int = 7) async throws -> String {
        let clampedDays = max(1, min(daysAhead, 90))
        let now = Date()
        let endDate = Calendar.current.date(byAdding: .day, value: clampedDays, to: now)
            ?? now.addingTimeInterval(TimeInterval(clampedDays * 86_400))

        var collected: [CalendarEventItem] = []
        var notes: [String] = []

        // 1. Apple EventKit
        do {
            let granted = try await requestCalendarAccess()
            if granted {
                let predicate = eventStore.predicateForEvents(
                    withStart: now,
                    end: endDate,
                    calendars: nil
                )
                let ekEvents = eventStore.events(matching: predicate)
                for event in ekEvents {
                    collected.append(
                        CalendarEventItem(
                            title: event.title ?? "(Untitled Event)",
                            startDate: event.startDate,
                            endDate: event.endDate,
                            isAllDay: event.isAllDay,
                            location: nonEmpty(event.location),
                            notes: nonEmpty(event.notes),
                            source: "Apple Calendar (\(event.calendar.title))"
                        )
                    )
                }
            } else {
                notes.append("Apple Calendar access is denied in System Settings > Privacy & Security > Calendars.")
            }
        } catch {
            notes.append("Apple Calendar unavailable: \(error.localizedDescription)")
        }

        // 2. Google Calendar (merged when .calendar is enabled and Google token is present)
        let calendarEnabled = await ConnectorsStore.shared.isEnabled(.calendar)
        if calendarEnabled && GoogleOAuthConnector.shared.hasStoredTokens() {
            do {
                let googleEvents = try await fetchGoogleCalendarEvents(from: now, to: endDate)
                collected.append(contentsOf: googleEvents)
            } catch {
                notes.append("Google Calendar merge skipped: \(error.localizedDescription)")
            }
        }

        if collected.isEmpty && !notes.isEmpty && EKEventStore.authorizationStatus(for: .event) != .fullAccess {
            throw NativeConnectorError.permissionDenied(notes.joined(separator: " "))
        }

        let merged = deduplicateAndSortEvents(collected)
        if merged.isEmpty {
            let suffix = notes.isEmpty ? "" : "\nNotes: \(notes.joined(separator: " | "))"
            return "No calendar events found in the next \(clampedDays) day(s).\(suffix)"
        }

        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .short

        let dateOnlyFormatter = DateFormatter()
        dateOnlyFormatter.dateStyle = .medium
        dateOnlyFormatter.timeStyle = .none

        var lines: [String] = ["Upcoming Calendar Events (next \(clampedDays) day(s)):"]
        for (index, item) in merged.enumerated() {
            let when: String
            if item.isAllDay {
                when = "\(dateOnlyFormatter.string(from: item.startDate)) (All day)"
            } else {
                when = "\(formatter.string(from: item.startDate)) – \(formatter.string(from: item.endDate))"
            }
            var line = "\(index + 1). \(item.title) | \(when) [\(item.source)]"
            if let location = item.location {
                line += " | Location: \(location)"
            }
            if let itemNotes = item.notes {
                line += " | Notes: \(truncate(itemNotes, maxLength: 140))"
            }
            lines.append(line)
        }
        if !notes.isEmpty {
            lines.append("Notes: \(notes.joined(separator: " | "))")
        }
        return lines.joined(separator: "\n")
    }

    /// Creates a new calendar event in Apple Calendar via EventKit.
    public func createCalendarEvent(
        title: String,
        startISO: String,
        endISO: String,
        notes: String? = nil
    ) async throws -> String {
        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedTitle.isEmpty else {
            throw NativeConnectorError.invalidInput("Calendar event title cannot be empty.")
        }
        guard let startDate = parseISO8601Date(startISO) else {
            throw NativeConnectorError.invalidDate("Invalid startISO date: '\(startISO)'. Use ISO-8601 (e.g. 2026-12-16T10:00:00Z).")
        }
        guard let endDate = parseISO8601Date(endISO) else {
            throw NativeConnectorError.invalidDate("Invalid endISO date: '\(endISO)'. Use ISO-8601 (e.g. 2026-12-16T11:00:00Z).")
        }
        guard endDate >= startDate else {
            throw NativeConnectorError.invalidDate("endISO must be after or equal to startISO.")
        }

        let granted = try await requestCalendarAccess()
        guard granted else {
            throw NativeConnectorError.permissionDenied(
                "Apple Calendar access denied. Enable Calendar access for Morph in System Settings > Privacy & Security > Calendars."
            )
        }

        guard let targetCalendar = eventStore.defaultCalendarForNewEvents else {
            throw NativeConnectorError.permissionDenied("No default writable calendar found in Apple Calendar.")
        }

        let event = EKEvent(eventStore: eventStore)
        event.title = trimmedTitle
        event.startDate = startDate
        event.endDate = endDate
        event.notes = nonEmpty(notes)
        event.calendar = targetCalendar

        try eventStore.save(event, span: .thisEvent, commit: true)

        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        return "Created calendar event '\(trimmedTitle)' on \(formatter.string(from: startDate)) – \(formatter.string(from: endDate)) in '\(targetCalendar.title)'."
    }

    // MARK: - Apple Reminders (EventKit)

    /// Lists Apple Reminders via EventKit.
    public func listReminders(includeCompleted: Bool = false) async throws -> String {
        let granted = try await requestRemindersAccess()
        guard granted else {
            throw NativeConnectorError.permissionDenied(
                "Apple Reminders access denied. Enable Reminders access for Morph in System Settings > Privacy & Security > Reminders."
            )
        }

        let predicate: NSPredicate
        if includeCompleted {
            predicate = eventStore.predicateForReminders(in: nil)
        } else {
            predicate = eventStore.predicateForIncompleteReminders(
                withDueDateStarting: nil,
                ending: nil,
                calendars: nil
            )
        }

        let items: [ReminderItem] = await withCheckedContinuation { continuation in
            eventStore.fetchReminders(matching: predicate) { reminders in
                let mapped = (reminders ?? []).map { reminder in
                    let dueDate = reminder.dueDateComponents.flatMap { Calendar.current.date(from: $0) }
                    return ReminderItem(
                        title: reminder.title ?? "(Untitled Reminder)",
                        isCompleted: reminder.isCompleted,
                        dueDate: dueDate,
                        priority: reminder.priority,
                        listTitle: reminder.calendar?.title ?? "Reminders",
                        notes: nonEmptyValue(reminder.notes)
                    )
                }
                continuation.resume(returning: mapped)
            }
        }

        let sorted = items.sorted { lhs, rhs in
            switch (lhs.dueDate, rhs.dueDate) {
            case let (l?, r?):
                return l < r
            case (_?, nil):
                return true
            case (nil, _?):
                return false
            case (nil, nil):
                return lhs.title.localizedCaseInsensitiveCompare(rhs.title) == .orderedAscending
            }
        }

        if sorted.isEmpty {
            return includeCompleted
                ? "No reminders found."
                : "No incomplete reminders found."
        }

        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .short

        var lines: [String] = ["Reminders (\(sorted.count)):"]
        for (index, item) in sorted.prefix(100).enumerated() {
            let status = item.isCompleted ? "[x]" : "[ ]"
            let dueText = item.dueDate.map { " | Due: \(formatter.string(from: $0))" } ?? ""
            let notesText = item.notes.map { " | Notes: \(truncate($0, maxLength: 120))" } ?? ""
            lines.append("\(index + 1). \(status) \(item.title) [\(item.listTitle)]\(dueText)\(notesText)")
        }
        return lines.joined(separator: "\n")
    }

    /// Creates a new Apple Reminder via EventKit.
    public func createReminder(
        title: String,
        dueISO: String? = nil,
        notes: String? = nil
    ) async throws -> String {
        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedTitle.isEmpty else {
            throw NativeConnectorError.invalidInput("Reminder title cannot be empty.")
        }

        var dueDate: Date?
        if let dueISO = nonEmpty(dueISO) {
            guard let parsed = parseISO8601Date(dueISO) else {
                throw NativeConnectorError.invalidDate("Invalid dueISO date: '\(dueISO)'. Use ISO-8601 (e.g. 2026-12-16T15:00:00Z).")
            }
            dueDate = parsed
        }

        let granted = try await requestRemindersAccess()
        guard granted else {
            throw NativeConnectorError.permissionDenied(
                "Apple Reminders access denied. Enable Reminders access for Morph in System Settings > Privacy & Security > Reminders."
            )
        }

        guard let targetList = eventStore.defaultCalendarForNewReminders() else {
            throw NativeConnectorError.permissionDenied("No default writable Reminders list found.")
        }

        let reminder = EKReminder(eventStore: eventStore)
        reminder.title = trimmedTitle
        reminder.notes = nonEmpty(notes)
        reminder.calendar = targetList
        if let dueDate {
            reminder.dueDateComponents = Calendar.current.dateComponents(
                [.year, .month, .day, .hour, .minute, .second],
                from: dueDate
            )
        }

        try eventStore.save(reminder, commit: true)

        if let dueDate {
            let formatter = DateFormatter()
            formatter.dateStyle = .medium
            formatter.timeStyle = .short
            return "Created reminder '\(trimmedTitle)' due \(formatter.string(from: dueDate)) in '\(targetList.title)'."
        }
        return "Created reminder '\(trimmedTitle)' in '\(targetList.title)'."
    }

    // MARK: - Gmail REST API

    /// Searches Gmail messages using the Gmail REST API (`users/me/messages`).
    public func searchGmail(query: String, limit: Int = 10) async throws -> String {
        let clampedLimit = max(1, min(limit, 25))
        let token = try await GoogleOAuthConnector.shared.validAccessToken(
            forScopes: ["https://www.googleapis.com/auth/gmail.readonly"]
        )

        var components = URLComponents(string: "https://gmail.googleapis.com/gmail/v1/users/me/messages")!
        var queryItems: [URLQueryItem] = [
            URLQueryItem(name: "maxResults", value: String(clampedLimit))
        ]
        let trimmedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedQuery.isEmpty {
            queryItems.append(URLQueryItem(name: "q", value: trimmedQuery))
        }
        components.queryItems = queryItems

        let listData = try await performGoogleGET(url: components.url!, accessToken: token)
        let listResponse = try JSONDecoder().decode(GmailListResponse.self, from: listData)
        let refs = listResponse.messages ?? []
        if refs.isEmpty {
            return trimmedQuery.isEmpty
                ? "No Gmail messages found."
                : "No Gmail messages matched query '\(trimmedQuery)'."
        }

        let limitedRefs = Array(refs.prefix(clampedLimit))
        var summaries: [(index: Int, line: String)] = []
        try await withThrowingTaskGroup(of: (Int, String).self) { group in
            for (index, ref) in limitedRefs.enumerated() {
                group.addTask {
                    let line = try await self.fetchGmailMetadataSummary(id: ref.id, accessToken: token)
                    return (index, line)
                }
            }
            for try await item in group {
                summaries.append(item)
            }
        }

        summaries.sort { $0.index < $1.index }
        var lines: [String] = ["Gmail Search Results (\(summaries.count)):"]
        for (idx, item) in summaries.enumerated() {
            lines.append("\(idx + 1). \(item.line)")
        }
        return lines.joined(separator: "\n")
    }

    /// Reads a full Gmail message by ID (`users/me/messages/{id}`).
    public func readGmailMessage(id: String) async throws -> String {
        let trimmedID = id.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedID.isEmpty else {
            throw NativeConnectorError.invalidInput("Gmail message id cannot be empty.")
        }

        let token = try await GoogleOAuthConnector.shared.validAccessToken(
            forScopes: ["https://www.googleapis.com/auth/gmail.readonly"]
        )
        let encodedID = trimmedID.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? trimmedID
        var components = URLComponents(string: "https://gmail.googleapis.com/gmail/v1/users/me/messages/\(encodedID)")!
        components.queryItems = [URLQueryItem(name: "format", value: "full")]

        let data = try await performGoogleGET(url: components.url!, accessToken: token)
        let message = try JSONDecoder().decode(GmailMessageResponse.self, from: data)

        let headers = message.payload?.headers ?? []
        let subject = headerValue("Subject", in: headers) ?? "(No Subject)"
        let from = headerValue("From", in: headers) ?? "(Unknown Sender)"
        let to = headerValue("To", in: headers)
        let date = headerValue("Date", in: headers) ?? ""

        let body = extractGmailBody(from: message.payload)
            ?? nonEmpty(message.snippet)
            ?? "(No readable body)"

        var lines: [String] = [
            "Message ID: \(message.id)",
            "Subject: \(subject)",
            "From: \(from)"
        ]
        if let to = nonEmpty(to) {
            lines.append("To: \(to)")
        }
        if !date.isEmpty {
            lines.append("Date: \(date)")
        }
        lines.append("")
        lines.append(truncate(body, maxLength: 8_000))
        return lines.joined(separator: "\n")
    }

    // MARK: - Google Drive REST API

    /// Searches Google Drive files using `https://www.googleapis.com/drive/v3/files`.
    public func searchDriveFiles(query: String, limit: Int = 15) async throws -> String {
        let clampedLimit = max(1, min(limit, 50))
        let token = try await GoogleOAuthConnector.shared.validAccessToken(
            forScopes: ["https://www.googleapis.com/auth/drive.readonly"]
        )

        let trimmedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let driveQuery: String
        if trimmedQuery.isEmpty {
            driveQuery = "trashed = false"
        } else if looksLikeRawDriveQuery(trimmedQuery) {
            driveQuery = trimmedQuery
        } else {
            let escaped = trimmedQuery
                .replacingOccurrences(of: "\\", with: "\\\\")
                .replacingOccurrences(of: "'", with: "\\'")
            driveQuery = "(name contains '\(escaped)' or fullText contains '\(escaped)') and trashed = false"
        }

        var components = URLComponents(string: "https://www.googleapis.com/drive/v3/files")!
        components.queryItems = [
            URLQueryItem(name: "q", value: driveQuery),
            URLQueryItem(name: "pageSize", value: String(clampedLimit)),
            URLQueryItem(name: "orderBy", value: "modifiedTime desc"),
            URLQueryItem(name: "fields", value: "files(id,name,mimeType,modifiedTime,webViewLink,owners(displayName,emailAddress))")
        ]

        let data = try await performGoogleGET(url: components.url!, accessToken: token)
        let response = try JSONDecoder().decode(DriveFileListResponse.self, from: data)
        let files = response.files ?? []
        if files.isEmpty {
            return trimmedQuery.isEmpty
                ? "No Google Drive files found."
                : "No Google Drive files matched '\(trimmedQuery)'."
        }

        var lines: [String] = ["Google Drive Files (\(files.count)):"]
        for (index, file) in files.enumerated() {
            var parts = ["\(index + 1). \(file.name) [id: \(file.id)]"]
            if let mime = nonEmpty(file.mimeType) {
                parts.append("Type: \(mime)")
            }
            if let modified = nonEmpty(file.modifiedTime) {
                parts.append("Modified: \(modified)")
            }
            if let owner = file.owners?.first?.displayName ?? file.owners?.first?.emailAddress {
                parts.append("Owner: \(owner)")
            }
            if let link = nonEmpty(file.webViewLink) {
                parts.append("Link: \(link)")
            }
            lines.append(parts.joined(separator: " | "))
        }
        return lines.joined(separator: "\n")
    }

    // MARK: - Google Calendar Helper

    private func fetchGoogleCalendarEvents(from startDate: Date, to endDate: Date) async throws -> [CalendarEventItem] {
        let token = try await GoogleOAuthConnector.shared.validAccessToken(
            forScopes: ["https://www.googleapis.com/auth/calendar.readonly"]
        )

        let isoFormatter = ISO8601DateFormatter()
        isoFormatter.formatOptions = [.withInternetDateTime]

        var components = URLComponents(string: "https://www.googleapis.com/calendar/v3/calendars/primary/events")!
        components.queryItems = [
            URLQueryItem(name: "timeMin", value: isoFormatter.string(from: startDate)),
            URLQueryItem(name: "timeMax", value: isoFormatter.string(from: endDate)),
            URLQueryItem(name: "singleEvents", value: "true"),
            URLQueryItem(name: "orderBy", value: "startTime"),
            URLQueryItem(name: "maxResults", value: "100")
        ]

        let data = try await performGoogleGET(url: components.url!, accessToken: token)
        let response = try JSONDecoder().decode(GoogleCalendarListResponse.self, from: data)

        var items: [CalendarEventItem] = []
        for event in response.items ?? [] {
            let isAllDay = event.start?.date != nil && event.start?.dateTime == nil
            guard let startRaw = event.start?.dateTime ?? event.start?.date,
                  let parsedStart = parseISO8601Date(startRaw) else {
                continue
            }
            let parsedEnd: Date
            if let endRaw = event.end?.dateTime ?? event.end?.date,
               let end = parseISO8601Date(endRaw) {
                parsedEnd = end
            } else {
                parsedEnd = parsedStart.addingTimeInterval(3600)
            }

            items.append(
                CalendarEventItem(
                    title: nonEmpty(event.summary) ?? "(Untitled Event)",
                    startDate: parsedStart,
                    endDate: parsedEnd,
                    isAllDay: isAllDay,
                    location: nonEmpty(event.location),
                    notes: nonEmpty(event.description),
                    source: "Google Calendar"
                )
            )
        }
        return items
    }

    // MARK: - Gmail Metadata & MIME Decoding Helpers

    private func fetchGmailMetadataSummary(id: String, accessToken: String) async throws -> String {
        let encodedID = id.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? id
        var components = URLComponents(string: "https://gmail.googleapis.com/gmail/v1/users/me/messages/\(encodedID)")!
        components.queryItems = [
            URLQueryItem(name: "format", value: "metadata"),
            URLQueryItem(name: "metadataHeaders", value: "Subject"),
            URLQueryItem(name: "metadataHeaders", value: "From"),
            URLQueryItem(name: "metadataHeaders", value: "Date")
        ]

        let data = try await performGoogleGET(url: components.url!, accessToken: accessToken)
        let message = try JSONDecoder().decode(GmailMessageResponse.self, from: data)
        let headers = message.payload?.headers ?? []
        let subject = headerValue("Subject", in: headers) ?? "(No Subject)"
        let from = headerValue("From", in: headers) ?? "(Unknown)"
        let date = headerValue("Date", in: headers) ?? ""
        let snippet = nonEmpty(message.snippet).map { " | Snippet: \(truncate($0, maxLength: 140))" } ?? ""
        let datePart = date.isEmpty ? "" : " | Date: \(date)"
        return "[id: \(message.id)] \(subject) | From: \(from)\(datePart)\(snippet)"
    }

    private func extractGmailBody(from part: GmailMessagePart?) -> String? {
        guard let part else { return nil }

        if part.mimeType == "text/plain",
           let rawData = part.body?.data,
           let decoded = decodeBase64URL(rawData),
           !decoded.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return decoded
        }

        if let subparts = part.parts {
            for sub in subparts {
                if let text = extractGmailBody(from: sub) {
                    return text
                }
            }
        }

        if part.mimeType == "text/html",
           let rawData = part.body?.data,
           let decoded = decodeBase64URL(rawData) {
            let stripped = stripHTMLTags(decoded)
            if !stripped.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return stripped
            }
        }

        if let rawData = part.body?.data,
           let decoded = decodeBase64URL(rawData),
           !decoded.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return decoded
        }

        return nil
    }

    private func decodeBase64URL(_ value: String) -> String? {
        var base64 = value
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        let remainder = base64.count % 4
        if remainder > 0 {
            base64 += String(repeating: "=", count: 4 - remainder)
        }
        guard let data = Data(base64Encoded: base64, options: .ignoreUnknownCharacters) else {
            return nil
        }
        return String(data: data, encoding: .utf8)
    }

    private func stripHTMLTags(_ html: String) -> String {
        let withoutTags = html.replacingOccurrences(
            of: "<[^>]+>",
            with: " ",
            options: .regularExpression
        )
        return withoutTags
            .replacingOccurrences(of: "&nbsp;", with: " ")
            .replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func headerValue(_ name: String, in headers: [GmailHeader]) -> String? {
        headers.first { $0.name.caseInsensitiveCompare(name) == .orderedSame }?.value
    }

    // MARK: - HTTP & Utility Helpers

    private func performGoogleGET(url: URL, accessToken: String) async throws -> Data {
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.timeoutInterval = 20

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw NativeConnectorError.decodingError("Invalid non-HTTP response.")
        }
        guard (200...299).contains(http.statusCode) else {
            let bodyText = String(data: data, encoding: .utf8) ?? ""
            throw NativeConnectorError.httpError(
                statusCode: http.statusCode,
                message: truncate(bodyText, maxLength: 300)
            )
        }
        return data
    }

    private func deduplicateAndSortEvents(_ events: [CalendarEventItem]) -> [CalendarEventItem] {
        let sorted = events.sorted { lhs, rhs in
            if lhs.startDate != rhs.startDate {
                return lhs.startDate < rhs.startDate
            }
            return lhs.title.localizedCaseInsensitiveCompare(rhs.title) == .orderedAscending
        }
        var result: [CalendarEventItem] = []
        for item in sorted {
            let duplicate = result.contains { existing in
                existing.title.caseInsensitiveCompare(item.title) == .orderedSame
                    && abs(existing.startDate.timeIntervalSince(item.startDate)) < 60
            }
            if !duplicate {
                result.append(item)
            }
        }
        return result
    }

    private func parseISO8601Date(_ raw: String) -> Date? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = fractional.date(from: trimmed) {
            return date
        }

        let standard = ISO8601DateFormatter()
        standard.formatOptions = [.withInternetDateTime]
        if let date = standard.date(from: trimmed) {
            return date
        }

        let localDateTime = DateFormatter()
        localDateTime.locale = Locale(identifier: "en_US_POSIX")
        localDateTime.dateFormat = "yyyy-MM-dd'T'HH:mm:ss"
        if let date = localDateTime.date(from: trimmed) {
            return date
        }

        let dateOnly = DateFormatter()
        dateOnly.locale = Locale(identifier: "en_US_POSIX")
        dateOnly.dateFormat = "yyyy-MM-dd"
        return dateOnly.date(from: trimmed)
    }

    private func looksLikeRawDriveQuery(_ query: String) -> Bool {
        let lower = query.lowercased()
        return lower.contains(" contains ")
            || lower.contains(" = ")
            || lower.contains(" in parents")
            || lower.contains("trashed")
    }

    private func nonEmpty(_ value: String?) -> String? {
        nonEmptyValue(value)
    }

    private func truncate(_ text: String, maxLength: Int) -> String {
        guard text.count > maxLength else { return text }
        let idx = text.index(text.startIndex, offsetBy: maxLength)
        return String(text[..<idx]) + "…"
    }
}

private func nonEmptyValue(_ value: String?) -> String? {
    guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
        return nil
    }
    return trimmed
}

// MARK: - Google REST Codable Payloads

private struct GmailListResponse: Decodable {
    let messages: [GmailMessageRef]?
}

private struct GmailMessageRef: Decodable {
    let id: String
    let threadId: String?
}

private struct GmailMessageResponse: Decodable {
    let id: String
    let snippet: String?
    let payload: GmailMessagePart?
}

private struct GmailMessagePart: Decodable {
    let mimeType: String?
    let headers: [GmailHeader]?
    let body: GmailMessageBody?
    let parts: [GmailMessagePart]?
}

private struct GmailHeader: Decodable {
    let name: String
    let value: String
}

private struct GmailMessageBody: Decodable {
    let data: String?
}

private struct DriveFileListResponse: Decodable {
    let files: [DriveFileItem]?
}

private struct DriveFileItem: Decodable {
    let id: String
    let name: String
    let mimeType: String?
    let modifiedTime: String?
    let webViewLink: String?
    let owners: [DriveOwner]?
}

private struct DriveOwner: Decodable {
    let displayName: String?
    let emailAddress: String?
}

private struct GoogleCalendarListResponse: Decodable {
    let items: [GoogleCalendarEvent]?
}

private struct GoogleCalendarEvent: Decodable {
    let summary: String?
    let description: String?
    let location: String?
    let start: GoogleCalendarDateTime?
    let end: GoogleCalendarDateTime?
}

private struct GoogleCalendarDateTime: Decodable {
    let dateTime: String?
    let date: String?
}
