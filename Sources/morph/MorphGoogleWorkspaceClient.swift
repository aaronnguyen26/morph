import Foundation

public enum MorphGoogleWorkspaceError: Error, LocalizedError, Equatable {
    case missingAccessToken
    case invalidResponse
    case httpError(Int, String)

    public var errorDescription: String? {
        switch self {
        case .missingAccessToken:
            return "Google access token is missing or expired. Re-connect your Google account once in Settings."
        case .invalidResponse:
            return "Invalid response from Google Workspace API."
        case .httpError(let code, let body):
            return "Google API HTTP \(code): \(body)"
        }
    }
}

public final class MorphGoogleWorkspaceClient: Sendable {
    private let transport: MorphSupabaseHTTPTransport

    public init(
        transport: @escaping MorphSupabaseHTTPTransport = { request in
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse else {
                throw MorphGoogleWorkspaceError.invalidResponse
            }
            return (data, http)
        }
    ) {
        self.transport = transport
    }

    public func fetchCalendarEvents(
        accessToken: String,
        maxResults: Int = 15,
        timeMin: Date = Date()
    ) async throws -> String {
        guard !accessToken.isEmpty else { throw MorphGoogleWorkspaceError.missingAccessToken }
        var components = URLComponents(string: "https://www.googleapis.com/calendar/v3/calendars/primary/events")!
        let iso = ISO8601DateFormatter()
        components.queryItems = [
            URLQueryItem(name: "singleEvents", value: "true"),
            URLQueryItem(name: "orderBy", value: "startTime"),
            URLQueryItem(name: "timeMin", value: iso.string(from: timeMin)),
            URLQueryItem(name: "maxResults", value: String(max(1, min(50, maxResults))))
        ]

        var request = URLRequest(url: components.url!)
        request.httpMethod = "GET"
        request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")

        let (data, response) = try await transport(request)
        if response.statusCode == 401 {
            throw MorphGoogleWorkspaceError.missingAccessToken
        }
        guard (200...299).contains(response.statusCode) else {
            throw MorphGoogleWorkspaceError.httpError(response.statusCode, String(data: data, encoding: .utf8) ?? "")
        }

        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw MorphGoogleWorkspaceError.invalidResponse
        }
        let items = (json["items"] as? [[String: Any]]) ?? []
        if items.isEmpty {
            return "No upcoming Google Calendar events found."
        }
        let lines: [String] = items.map { item in
            let summary = (item["summary"] as? String) ?? "(Untitled event)"
            let startDict = item["start"] as? [String: Any]
            let startStr = (startDict?["dateTime"] as? String) ?? (startDict?["date"] as? String) ?? "unknown time"
            let location = (item["location"] as? String).flatMap { $0.isEmpty ? nil : " @ \($0)" } ?? ""
            return "- \(summary) (\(startStr))\(location)"
        }
        return "Upcoming Google Calendar events:\n" + lines.joined(separator: "\n")
    }

    public func fetchGmailMessages(
        accessToken: String,
        query: String? = nil,
        maxResults: Int = 10
    ) async throws -> String {
        guard !accessToken.isEmpty else { throw MorphGoogleWorkspaceError.missingAccessToken }
        var components = URLComponents(string: "https://gmail.googleapis.com/gmail/v1/users/me/messages")!
        var items = [URLQueryItem(name: "maxResults", value: String(max(1, min(25, maxResults))))]
        if let query = query?.trimmingCharacters(in: .whitespacesAndNewlines), !query.isEmpty {
            items.append(URLQueryItem(name: "q", value: query))
        }
        components.queryItems = items

        var listRequest = URLRequest(url: components.url!)
        listRequest.httpMethod = "GET"
        listRequest.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")

        let (listData, listResponse) = try await transport(listRequest)
        if listResponse.statusCode == 401 {
            throw MorphGoogleWorkspaceError.missingAccessToken
        }
        guard (200...299).contains(listResponse.statusCode) else {
            throw MorphGoogleWorkspaceError.httpError(listResponse.statusCode, String(data: listData, encoding: .utf8) ?? "")
        }

        guard let listJSON = try JSONSerialization.jsonObject(with: listData) as? [String: Any] else {
            throw MorphGoogleWorkspaceError.invalidResponse
        }
        let messages = (listJSON["messages"] as? [[String: Any]]) ?? []
        if messages.isEmpty {
            return "No matching Gmail messages found."
        }

        var summaries: [String] = []
        for msg in messages.prefix(10) {
            guard let id = msg["id"] as? String,
                  Self.isValidGmailMessageID(id),
                  var detailComponents = URLComponents(string: "https://gmail.googleapis.com/gmail/v1/users/me/messages/\(id)") else {
                continue
            }
            detailComponents.queryItems = [
                URLQueryItem(name: "format", value: "metadata"),
                URLQueryItem(name: "metadataHeaders", value: "Subject"),
                URLQueryItem(name: "metadataHeaders", value: "From"),
                URLQueryItem(name: "metadataHeaders", value: "Date")
            ]
            guard let detailURL = detailComponents.url else { continue }
            var detailReq = URLRequest(url: detailURL)
            detailReq.httpMethod = "GET"
            detailReq.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
            guard let (detailData, detailResp) = try? await transport(detailReq),
                  (200...299).contains(detailResp.statusCode),
                  let detailJSON = try? JSONSerialization.jsonObject(with: detailData) as? [String: Any] else {
                continue
            }
            let snippet = (detailJSON["snippet"] as? String) ?? ""
            let payload = detailJSON["payload"] as? [String: Any]
            let headers = (payload?["headers"] as? [[String: Any]]) ?? []
            var subject = "(No subject)"
            var from = ""
            for h in headers {
                let name = (h["name"] as? String)?.lowercased()
                let value = (h["value"] as? String) ?? ""
                if name == "subject" { subject = value }
                if name == "from" { from = value }
            }
            summaries.append("- \(subject) — From: \(from)\(snippet.isEmpty ? "" : " | \(snippet)")")
        }
        if summaries.isEmpty {
            return "Found \(messages.count) Gmail message(s), but could not load metadata."
        }
        return "Recent Gmail messages:\n" + summaries.joined(separator: "\n")
    }

    public func fetchDriveFiles(
        accessToken: String,
        query: String? = nil,
        maxResults: Int = 15
    ) async throws -> String {
        guard !accessToken.isEmpty else { throw MorphGoogleWorkspaceError.missingAccessToken }
        var components = URLComponents(string: "https://www.googleapis.com/drive/v3/files")!
        var items = [
            URLQueryItem(name: "pageSize", value: String(max(1, min(50, maxResults)))),
            URLQueryItem(name: "fields", value: "files(id,name,mimeType,modifiedTime,webViewLink)")
        ]
        if let query = query?.trimmingCharacters(in: .whitespacesAndNewlines), !query.isEmpty {
            let escaped = Self.escapeDriveQueryLiteral(query)
            items.append(URLQueryItem(name: "q", value: "name contains '\(escaped)' and trashed = false"))
        } else {
            items.append(URLQueryItem(name: "q", value: "trashed = false"))
        }
        components.queryItems = items

        var request = URLRequest(url: components.url!)
        request.httpMethod = "GET"
        request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")

        let (data, response) = try await transport(request)
        if response.statusCode == 401 {
            throw MorphGoogleWorkspaceError.missingAccessToken
        }
        guard (200...299).contains(response.statusCode) else {
            throw MorphGoogleWorkspaceError.httpError(response.statusCode, String(data: data, encoding: .utf8) ?? "")
        }

        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw MorphGoogleWorkspaceError.invalidResponse
        }
        let files = (json["files"] as? [[String: Any]]) ?? []
        if files.isEmpty {
            return "No matching Google Drive files found."
        }
        let lines: [String] = files.map { file in
            let name = (file["name"] as? String) ?? "(Untitled)"
            let modified = (file["modifiedTime"] as? String) ?? ""
            let link = (file["webViewLink"] as? String).flatMap { $0.isEmpty ? nil : " — \($0)" } ?? ""
            return "- \(name)\(modified.isEmpty ? "" : " (modified \(modified))")\(link)"
        }
        return "Google Drive files:\n" + lines.joined(separator: "\n")
    }

    static func isValidGmailMessageID(_ id: String) -> Bool {
        !id.isEmpty && id.range(of: "^[A-Za-z0-9_-]+$", options: .regularExpression) != nil
    }

    static func escapeDriveQueryLiteral(_ query: String) -> String {
        query
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "'", with: "\\'")
    }
}
