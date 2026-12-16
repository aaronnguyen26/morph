import Contacts
import Foundation

/// Zero-API-key bridge for local macOS data (Apple Notes, Apple Contacts, and Apple Mail if configured).
///
/// All operations run out-of-process or via native frameworks without calling `activate` or stealing
/// focus from the user's active application, and all TCC / Automation prompts are suppressed when
/// `MorphEnvironment.isTestingEnvironment` (`MORPH_TEST_MODE=1` / `xctest`) is active.
public actor NativeLocalDataBridge {
    public static let shared = NativeLocalDataBridge()

    private let contactStore = CNContactStore()

    public init() {}

    // MARK: - Apple Notes (via osascript without activate)

    /// Searches Apple Notes by title or body text without activating `Notes.app`.
    /// When `query` is empty, returns the most recent notes up to `limit`.
    public func searchNotes(query: String, limit: Int = 10) async -> (ok: Bool, output: String) {
        let clampedLimit = max(1, min(limit, 50))
        let trimmedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)

        if MorphEnvironment.isTestingEnvironment {
            return (false, "Notes AppleScript access is suppressed in test mode.")
        }

        let queryLiteral = Self.appleScriptStringLiteral(trimmedQuery)
        let recordSep = "character id 30"
        let fieldSep = "character id 31"

        let script = """
        set searchQuery to \(queryLiteral)
        set maxResults to \(clampedLimit)
        set maxScan to 250
        set recSep to \(recordSep)
        set fldSep to \(fieldSep)
        try
            tell application "Notes"
                set allNotes to every note
                set totalCount to count of allNotes
                if totalCount is 0 then
                    return "NO_NOTES"
                end if
                set scanned to 0
                set matchedRecords to {}
                repeat with n in allNotes
                    set scanned to scanned + 1
                    if scanned > maxScan then exit repeat
                    set noteName to ""
                    set noteBody to ""
                    set folderName to ""
                    set modDateStr to ""
                    try
                        set noteName to name of n as text
                    end try
                    try
                        set noteBody to plaintext of n as text
                    end try
                    set isMatch to false
                    if searchQuery is "" then
                        set isMatch to true
                    else
                        ignoring case
                            if noteName contains searchQuery or noteBody contains searchQuery then
                                set isMatch to true
                            end if
                        end ignoring
                    end if
                    if isMatch then
                        try
                            set folderName to name of container of n as text
                        end try
                        try
                            set modDateStr to (modification date of n) as text
                        end try
                        if (length of noteBody) > 280 then
                            set noteBody to text 1 thru 280 of noteBody
                        end if
                        set rec to noteName & fldSep & folderName & fldSep & modDateStr & fldSep & noteBody
                        set end of matchedRecords to rec
                        if (count of matchedRecords) >= maxResults then exit repeat
                    end if
                end repeat
                if (count of matchedRecords) is 0 then
                    return "NO_MATCHES"
                end if
                set AppleScript's text item delimiters to recSep
                set outText to matchedRecords as text
                set AppleScript's text item delimiters to ""
                return outText
            end tell
        on error errMsg number errNum
            return "ERROR:" & (errNum as text) & ":" & errMsg
        end try
        """

        let raw = await Task.detached(priority: .userInitiated) {
            MorphAppleScriptRunner.run(script, timeout: 8.0)
        }.value

        guard let raw else {
            return (false, "Failed to query Apple Notes (timed out or Automation permission denied). Check System Settings → Privacy & Security → Automation.")
        }

        if raw == "NO_NOTES" {
            return (true, "No notes found in Apple Notes.")
        }
        if raw == "NO_MATCHES" {
            return (true, "No Apple Notes matched '\(trimmedQuery)'.")
        }
        if raw.hasPrefix("ERROR:") {
            return (false, "Apple Notes query failed: \(raw.dropFirst(6))")
        }

        let records = raw.components(separatedBy: "\u{001E}")
        var lines: [String] = []
        lines.reserveCapacity(records.count + 1)
        let header = trimmedQuery.isEmpty
            ? "Recent Apple Notes (\(records.count)):"
            : "Apple Notes matching '\(trimmedQuery)' (\(records.count)):"
        lines.append(header)

        for (index, record) in records.enumerated() {
            let fields = record.components(separatedBy: "\u{001F}")
            let title = fields.indices.contains(0) ? fields[0].trimmingCharacters(in: .whitespacesAndNewlines) : "Untitled"
            let folder = fields.indices.contains(1) ? fields[1].trimmingCharacters(in: .whitespacesAndNewlines) : ""
            let modified = fields.indices.contains(2) ? fields[2].trimmingCharacters(in: .whitespacesAndNewlines) : ""
            let rawSnippet = fields.indices.contains(3) ? fields[3] : ""
            let snippet = Self.normalizeSnippet(rawSnippet, maxLength: 220)

            var meta: [String] = []
            if !folder.isEmpty { meta.append("folder: \(folder)") }
            if !modified.isEmpty { meta.append("modified: \(modified)") }
            let metaSuffix = meta.isEmpty ? "" : " (\(meta.joined(separator: ", ")))"

            if snippet.isEmpty {
                lines.append("\(index + 1). \(title)\(metaSuffix)")
            } else {
                lines.append("\(index + 1). \(title)\(metaSuffix)\n   \(snippet)")
            }
        }

        return (true, lines.joined(separator: "\n"))
    }

    /// Creates a new note in Apple Notes without activating `Notes.app`.
    public func createNote(title: String, body: String) async -> (ok: Bool, output: String) {
        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedBody = body.trimmingCharacters(in: .whitespacesAndNewlines)

        if trimmedTitle.isEmpty && trimmedBody.isEmpty {
            return (false, "Cannot create an empty note: provide a title or body.")
        }

        if MorphEnvironment.isTestingEnvironment {
            return (false, "Notes AppleScript access is suppressed in test mode.")
        }

        let effectiveTitle = trimmedTitle.isEmpty ? "Untitled Note" : trimmedTitle
        let escapedHTMLTitle = Self.escapeHTML(effectiveTitle)
        let escapedHTMLBody = Self.escapeHTML(trimmedBody)
            .replacingOccurrences(of: "\r\n", with: "<br>")
            .replacingOccurrences(of: "\n", with: "<br>")
            .replacingOccurrences(of: "\r", with: "<br>")

        let htmlPayload = trimmedBody.isEmpty
            ? "<h1>\(escapedHTMLTitle)</h1>"
            : "<h1>\(escapedHTMLTitle)</h1><br>\(escapedHTMLBody)"

        let htmlLiteral = Self.appleScriptStringLiteral(htmlPayload)

        let script = """
        set noteHTML to \(htmlLiteral)
        try
            tell application "Notes"
                try
                    set targetFolder to default folder of default account
                    make new note at targetFolder with properties {body:noteHTML}
                on error
                    make new note with properties {body:noteHTML}
                end try
                return "OK"
            end tell
        on error errMsg number errNum
            return "ERROR:" & (errNum as text) & ":" & errMsg
        end try
        """

        let raw = await Task.detached(priority: .userInitiated) {
            MorphAppleScriptRunner.run(script, timeout: 8.0)
        }.value

        guard let raw else {
            return (false, "Failed to create Apple Note (timed out or Automation permission denied). Check System Settings → Privacy & Security → Automation.")
        }

        if raw == "OK" {
            return (true, "Created Apple Note '\(effectiveTitle)'.")
        }
        if raw.hasPrefix("ERROR:") {
            return (false, "Apple Notes create failed: \(raw.dropFirst(6))")
        }
        return (false, "Unexpected Apple Notes response: \(raw)")
    }

    // MARK: - Apple Contacts (via CNContactStore)

    /// Searches Apple Contacts by name, organization, email, or phone number.
    /// Guarded in `MORPH_TEST_MODE=1` / `xctest` so no TCC modal permission prompt appears.
    public func searchContacts(query: String, limit: Int = 10) async -> (ok: Bool, output: String) {
        let clampedLimit = max(1, min(limit, 50))
        let trimmedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)

        if trimmedQuery.isEmpty {
            return (false, "Please provide a non-empty contact search query.")
        }

        let status = CNContactStore.authorizationStatus(for: .contacts)
        switch status {
        case .authorized:
            break
        case .denied, .restricted:
            return (false, "Contacts access is denied. Enable Morph in System Settings → Privacy & Security → Contacts.")
        case .notDetermined:
            if MorphEnvironment.isTestingEnvironment {
                return (false, "Contacts TCC permission prompt is suppressed in test mode.")
            }
            do {
                let granted = try await contactStore.requestAccess(for: .contacts)
                if !granted {
                    return (false, "Contacts access was not granted.")
                }
            } catch {
                return (false, "Contacts permission request failed: \(error.localizedDescription)")
            }
        @unknown default:
            return (false, "Contacts access is unavailable due to an unknown authorization status.")
        }

        let lowerQuery = trimmedQuery.lowercased()

        do {
            let matches: [String] = try await Task.detached(priority: .userInitiated) {
                let localStore = CNContactStore()
                let keys: [CNKeyDescriptor] = [
                    CNContactGivenNameKey as CNKeyDescriptor,
                    CNContactFamilyNameKey as CNKeyDescriptor,
                    CNContactMiddleNameKey as CNKeyDescriptor,
                    CNContactOrganizationNameKey as CNKeyDescriptor,
                    CNContactJobTitleKey as CNKeyDescriptor,
                    CNContactEmailAddressesKey as CNKeyDescriptor,
                    CNContactPhoneNumbersKey as CNKeyDescriptor
                ]
                let request = CNContactFetchRequest(keysToFetch: keys)
                var results: [String] = []

                try localStore.enumerateContacts(with: request) { contact, stop in
                    let fullName = [
                        contact.givenName,
                        contact.middleName,
                        contact.familyName
                    ]
                    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .filter { !$0.isEmpty }
                    .joined(separator: " ")

                    let org = contact.organizationName.trimmingCharacters(in: .whitespacesAndNewlines)
                    let job = contact.jobTitle.trimmingCharacters(in: .whitespacesAndNewlines)
                    let emails = contact.emailAddresses.map { String($0.value) }
                    let phones = contact.phoneNumbers.map { $0.value.stringValue }

                    let searchable = ([fullName, org, job] + emails + phones)
                        .joined(separator: " ")
                        .lowercased()

                    guard searchable.contains(lowerQuery) else {
                        return
                    }

                    let displayName = fullName.isEmpty ? (org.isEmpty ? "(No Name)" : org) : fullName
                    var parts: [String] = [displayName]
                    if !org.isEmpty && org != displayName {
                        parts.append(job.isEmpty ? org : "\(job) @ \(org)")
                    } else if !job.isEmpty {
                        parts.append(job)
                    }
                    if !emails.isEmpty {
                        parts.append("email: \(emails.joined(separator: ", "))")
                    }
                    if !phones.isEmpty {
                        parts.append("phone: \(phones.joined(separator: ", "))")
                    }

                    results.append("\(results.count + 1). \(parts.joined(separator: " | "))")
                    if results.count >= clampedLimit {
                        stop.pointee = true
                    }
                }
                return results
            }.value

            if matches.isEmpty {
                return (true, "No contacts matched '\(trimmedQuery)'.")
            }
            return (true, "Apple Contacts matching '\(trimmedQuery)' (\(matches.count)):\n" + matches.joined(separator: "\n"))
        } catch {
            return (false, "Contacts search failed: \(error.localizedDescription)")
        }
    }

    // MARK: - Apple Mail (optional, if configured, without activate)

    /// Searches recent messages in Apple Mail if Mail.app has configured accounts, without activating `Mail.app`.
    public func searchMail(query: String, limit: Int = 10) async -> (ok: Bool, output: String) {
        let clampedLimit = max(1, min(limit, 30))
        let trimmedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)

        if MorphEnvironment.isTestingEnvironment {
            return (false, "Apple Mail AppleScript access is suppressed in test mode.")
        }

        let queryLiteral = Self.appleScriptStringLiteral(trimmedQuery)
        let recordSep = "character id 30"
        let fieldSep = "character id 31"

        let script = """
        set searchQuery to \(queryLiteral)
        set maxResults to \(clampedLimit)
        set maxScan to 150
        set recSep to \(recordSep)
        set fldSep to \(fieldSep)
        try
            tell application "Mail"
                if (count of accounts) is 0 then
                    return "NO_ACCOUNTS"
                end if
                set inboxMsgs to messages of inbox
                set totalCount to count of inboxMsgs
                if totalCount is 0 then
                    return "NO_MESSAGES"
                end if
                set scanned to 0
                set matchedRecords to {}
                repeat with m in inboxMsgs
                    set scanned to scanned + 1
                    if scanned > maxScan then exit repeat
                    set msgSubj to ""
                    set msgSender to ""
                    set msgDate to ""
                    try
                        set msgSubj to subject of m as text
                    end try
                    try
                        set msgSender to sender of m as text
                    end try
                    set isMatch to false
                    if searchQuery is "" then
                        set isMatch to true
                    else
                        ignoring case
                            if msgSubj contains searchQuery or msgSender contains searchQuery then
                                set isMatch to true
                            end if
                        end ignoring
                    end if
                    if isMatch then
                        try
                            set msgDate to (date received of m) as text
                        end try
                        set rec to msgSubj & fldSep & msgSender & fldSep & msgDate
                        set end of matchedRecords to rec
                        if (count of matchedRecords) >= maxResults then exit repeat
                    end if
                end repeat
                if (count of matchedRecords) is 0 then
                    return "NO_MATCHES"
                end if
                set AppleScript's text item delimiters to recSep
                set outText to matchedRecords as text
                set AppleScript's text item delimiters to ""
                return outText
            end tell
        on error errMsg number errNum
            return "ERROR:" & (errNum as text) & ":" & errMsg
        end try
        """

        let raw = await Task.detached(priority: .userInitiated) {
            MorphAppleScriptRunner.run(script, timeout: 8.0)
        }.value

        guard let raw else {
            return (false, "Failed to query Apple Mail (timed out or Automation permission denied).")
        }

        if raw == "NO_ACCOUNTS" {
            return (false, "Apple Mail has no configured accounts.")
        }
        if raw == "NO_MESSAGES" {
            return (true, "Apple Mail inbox is empty.")
        }
        if raw == "NO_MATCHES" {
            return (true, "No Apple Mail inbox messages matched '\(trimmedQuery)'.")
        }
        if raw.hasPrefix("ERROR:") {
            return (false, "Apple Mail query failed: \(raw.dropFirst(6))")
        }

        let records = raw.components(separatedBy: "\u{001E}")
        var lines: [String] = ["Apple Mail inbox results (\(records.count)):"]
        for (index, record) in records.enumerated() {
            let fields = record.components(separatedBy: "\u{001F}")
            let subject = fields.indices.contains(0) ? fields[0].trimmingCharacters(in: .whitespacesAndNewlines) : "(No Subject)"
            let sender = fields.indices.contains(1) ? fields[1].trimmingCharacters(in: .whitespacesAndNewlines) : ""
            let dateStr = fields.indices.contains(2) ? fields[2].trimmingCharacters(in: .whitespacesAndNewlines) : ""
            lines.append("\(index + 1). \(subject) | from: \(sender) | \(dateStr)")
        }
        return (true, lines.joined(separator: "\n"))
    }

    // MARK: - Helpers

    /// Converts a Swift string into a safe AppleScript string expression with no injection surface.
    private static func appleScriptStringLiteral(_ value: String) -> String {
        var parts: [String] = []
        var current = ""

        for scalar in value.unicodeScalars {
            switch scalar {
            case "\\":
                current.append("\\\\")
            case "\"":
                current.append("\\\"")
            case "\n":
                parts.append("\"\(current)\"")
                parts.append("linefeed")
                current = ""
            case "\r":
                parts.append("\"\(current)\"")
                parts.append("return")
                current = ""
            case "\t":
                parts.append("\"\(current)\"")
                parts.append("tab")
                current = ""
            default:
                current.unicodeScalars.append(scalar)
            }
        }
        parts.append("\"\(current)\"")
        return parts.joined(separator: " & ")
    }

    private static func escapeHTML(_ value: String) -> String {
        value
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
    }

    private static func normalizeSnippet(_ raw: String, maxLength: Int) -> String {
        let collapsed = raw
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard collapsed.count > maxLength else {
            return collapsed
        }
        let endIdx = collapsed.index(collapsed.startIndex, offsetBy: maxLength)
        return String(collapsed[..<endIdx]) + "…"
    }
}
