import Foundation
import SQLite3

/// Reads unencrypted, user-accessible local browser history and bookmarks
/// (e.g. Polar, Google Chrome, Arc, Brave, Edge, Vivaldi, Dia, Opera) via standard
/// file APIs without bypassing Keychain/TCC or touching/switching user windows.
public enum MorphBrowserDataBridge {

    public struct BrowserDataRoot: Sendable, Equatable {
        public let browserName: String
        public let directoryURL: URL

        public init(browserName: String, directoryURL: URL) {
            self.browserName = browserName
            self.directoryURL = directoryURL
        }
    }

    public struct BrowserProfile: Sendable, Equatable {
        public let browserName: String
        public let directoryName: String
        public let displayName: String
        public let directoryURL: URL
        public let isLastActive: Bool

        public init(
            browserName: String,
            directoryName: String,
            displayName: String,
            directoryURL: URL,
            isLastActive: Bool
        ) {
            self.browserName = browserName
            self.directoryName = directoryName
            self.displayName = displayName
            self.directoryURL = directoryURL
            self.isLastActive = isLastActive
        }
    }

    public struct HistoryEntry: Sendable, Equatable {
        public let browserName: String
        public let profileName: String
        public let profileDirectory: String
        public let url: String
        public let title: String
        public let visitCount: Int
        public let lastVisitDate: Date?

        public init(
            browserName: String,
            profileName: String,
            profileDirectory: String,
            url: String,
            title: String,
            visitCount: Int,
            lastVisitDate: Date?
        ) {
            self.browserName = browserName
            self.profileName = profileName
            self.profileDirectory = profileDirectory
            self.url = url
            self.title = title
            self.visitCount = visitCount
            self.lastVisitDate = lastVisitDate
        }
    }

    public struct BookmarkEntry: Sendable, Equatable {
        public let browserName: String
        public let profileName: String
        public let profileDirectory: String
        public let folderPath: String
        public let title: String
        public let url: String

        public init(
            browserName: String,
            profileName: String,
            profileDirectory: String,
            folderPath: String,
            title: String,
            url: String
        ) {
            self.browserName = browserName
            self.profileName = profileName
            self.profileDirectory = profileDirectory
            self.folderPath = folderPath
            self.title = title
            self.url = url
        }
    }

    /// Seconds between Windows/Chromium epoch (1601-01-01T00:00:00Z) and Unix epoch (1970-01-01T00:00:00Z).
    private static let chromiumEpochOffsetSeconds: Double = 11_644_473_600.0

    public static func defaultChromiumRoots(
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> [BrowserDataRoot] {
        let appSupport = homeDirectory
            .appendingPathComponent("Library", isDirectory: true)
            .appendingPathComponent("Application Support", isDirectory: true)

        let known: [(String, String)] = [
            ("Polar", "com.polar.browser.host"),
            ("Google Chrome", "Google/Chrome"),
            ("Arc", "Arc/User Data"),
            ("Brave Browser", "BraveSoftware/Brave-Browser"),
            ("Microsoft Edge", "Microsoft Edge"),
            ("Vivaldi", "Vivaldi"),
            ("Dia", "Dia/User Data"),
            ("Opera", "com.operasoftware.Opera")
        ]

        return known.map { name, relativePath in
            let dir = relativePath.split(separator: "/").reduce(appSupport) { acc, part in
                acc.appendingPathComponent(String(part), isDirectory: true)
            }
            return BrowserDataRoot(browserName: name, directoryURL: dir)
        }
    }

    /// Discovers readable profiles for the given browser data roots.
    public static func discoverProfiles(
        roots: [BrowserDataRoot] = defaultChromiumRoots(),
        browserFilter: String? = nil,
        profileFilter: String? = nil
    ) -> [BrowserProfile] {
        let fm = FileManager.default
        let normalizedBrowser = browserFilter?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let normalizedProfile = profileFilter?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

        var discovered: [BrowserProfile] = []

        for root in roots {
            if let normalizedBrowser, !normalizedBrowser.isEmpty,
               !root.browserName.lowercased().contains(normalizedBrowser) {
                continue
            }

            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: root.directoryURL.path, isDirectory: &isDir),
                  isDir.boolValue,
                  fm.isReadableFile(atPath: root.directoryURL.path) else {
                continue
            }

            let localState = parseLocalState(at: root.directoryURL.appendingPathComponent("Local State"))
            var seenDirs: Set<String> = []
            var candidateDirs: [String] = []

            for dir in localState.lastActiveProfiles where !seenDirs.contains(dir) {
                seenDirs.insert(dir)
                candidateDirs.append(dir)
            }
            for dir in localState.profileNames.keys.sorted() where !seenDirs.contains(dir) {
                seenDirs.insert(dir)
                candidateDirs.append(dir)
            }

            if let items = try? fm.contentsOfDirectory(at: root.directoryURL, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]) {
                for item in items.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
                    let name = item.lastPathComponent
                    guard !seenDirs.contains(name) else { continue }
                    let isProfileDir = name == "Default" || name.hasPrefix("Profile ")
                    guard isProfileDir else { continue }
                    var subIsDir: ObjCBool = false
                    if fm.fileExists(atPath: item.path, isDirectory: &subIsDir), subIsDir.boolValue {
                        seenDirs.insert(name)
                        candidateDirs.append(name)
                    }
                }
            }

            for dirName in candidateDirs {
                let profileDir = root.directoryURL.appendingPathComponent(dirName, isDirectory: true)
                var subIsDir: ObjCBool = false
                guard fm.fileExists(atPath: profileDir.path, isDirectory: &subIsDir), subIsDir.boolValue else {
                    continue
                }

                let hasData = fm.fileExists(atPath: profileDir.appendingPathComponent("History").path)
                    || fm.fileExists(atPath: profileDir.appendingPathComponent("Bookmarks").path)
                    || fm.fileExists(atPath: profileDir.appendingPathComponent("AccountBookmarks").path)
                guard hasData else { continue }

                let displayName = localState.profileNames[dirName] ?? dirName
                if let normalizedProfile, !normalizedProfile.isEmpty {
                    let matchesDir = dirName.lowercased().contains(normalizedProfile)
                    let matchesDisplay = displayName.lowercased().contains(normalizedProfile)
                    guard matchesDir || matchesDisplay else { continue }
                }

                discovered.append(BrowserProfile(
                    browserName: root.browserName,
                    directoryName: dirName,
                    displayName: displayName,
                    directoryURL: profileDir,
                    isLastActive: localState.lastActiveProfiles.contains(dirName)
                ))
            }
        }

        return discovered
    }

    /// Reads browser history across readable profiles, copying SQLite `History` to a temp directory
    /// so open browsers never cause database-lock errors.
    public static func readHistory(
        query: String? = nil,
        browser: String? = nil,
        profile: String? = nil,
        limit: Int = 25,
        roots: [BrowserDataRoot] = defaultChromiumRoots()
    ) -> [HistoryEntry] {
        let clampedLimit = max(1, min(limit, 100))
        let trimmedQuery = query?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let profiles = discoverProfiles(roots: roots, browserFilter: browser, profileFilter: profile)

        var allEntries: [HistoryEntry] = []
        for prof in profiles {
            let historyURL = prof.directoryURL.appendingPathComponent("History")
            guard FileManager.default.isReadableFile(atPath: historyURL.path) else { continue }
            let entries = readSQLiteHistory(
                historyFileURL: historyURL,
                profile: prof,
                query: trimmedQuery,
                limit: clampedLimit
            )
            allEntries.append(contentsOf: entries)
        }

        allEntries.sort { lhs, rhs in
            let lDate = lhs.lastVisitDate ?? .distantPast
            let rDate = rhs.lastVisitDate ?? .distantPast
            if lDate != rDate {
                return lDate > rDate
            }
            return lhs.visitCount > rhs.visitCount
        }

        if allEntries.count > clampedLimit {
            return Array(allEntries.prefix(clampedLimit))
        }
        return allEntries
    }

    /// Reads browser bookmarks (`AccountBookmarks` and `Bookmarks` JSON) across readable profiles.
    public static func readBookmarks(
        query: String? = nil,
        browser: String? = nil,
        profile: String? = nil,
        limit: Int = 50,
        roots: [BrowserDataRoot] = defaultChromiumRoots()
    ) -> [BookmarkEntry] {
        let clampedLimit = max(1, min(limit, 200))
        let trimmedQuery = query?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
        let profiles = discoverProfiles(roots: roots, browserFilter: browser, profileFilter: profile)

        var results: [BookmarkEntry] = []
        var seenKeys: Set<String> = []

        for prof in profiles {
            for filename in ["AccountBookmarks", "Bookmarks"] {
                let fileURL = prof.directoryURL.appendingPathComponent(filename)
                guard FileManager.default.isReadableFile(atPath: fileURL.path),
                      let data = try? Data(contentsOf: fileURL),
                      let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                      let rootsDict = json["roots"] as? [String: Any] else {
                    continue
                }

                for (rootKey, rootValue) in rootsDict.sorted(by: { $0.key < $1.key }) {
                    guard let rootNode = rootValue as? [String: Any] else { continue }
                    let rootTitle = (rootNode["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
                    let baseFolder = (rootTitle?.isEmpty == false ? rootTitle! : rootKey)
                    collectBookmarks(
                        node: rootNode,
                        folderPath: baseFolder,
                        profile: prof,
                        queryLower: trimmedQuery,
                        seenKeys: &seenKeys,
                        into: &results,
                        limit: clampedLimit
                    )
                    if results.count >= clampedLimit {
                        return results
                    }
                }
            }
        }

        return results
    }

    /// Formats `readHistory` results as a tool output for `browser_history`.
    public static func formatHistoryToolResult(
        query: String? = nil,
        browser: String? = nil,
        profile: String? = nil,
        limit: Int = 25,
        roots: [BrowserDataRoot] = defaultChromiumRoots()
    ) -> AgentToolResult {
        let entries = readHistory(query: query, browser: browser, profile: profile, limit: limit, roots: roots)
        if entries.isEmpty {
            let filterDesc = [query, browser, profile]
                .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
                .joined(separator: ", ")
            let suffix = filterDesc.isEmpty ? "" : " matching (\(filterDesc))"
            return AgentToolResult(success: true, output: "No readable local browser history found\(suffix).")
        }

        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]

        let lines = entries.enumerated().map { idx, entry in
            let titleText = entry.title.isEmpty ? "(untitled)" : entry.title
            let dateText = entry.lastVisitDate.map { formatter.string(from: $0) } ?? "unknown"
            return "\(idx + 1). [\(entry.browserName) / \(entry.profileName)] \(titleText)\n   URL: \(entry.url)\n   Visits: \(entry.visitCount) | Last visited: \(dateText)"
        }

        return AgentToolResult(
            success: true,
            output: "Browser history (\(entries.count) entries):\n" + lines.joined(separator: "\n")
        )
    }

    /// Formats `readBookmarks` results as a tool output for `browser_bookmarks`.
    public static func formatBookmarksToolResult(
        query: String? = nil,
        browser: String? = nil,
        profile: String? = nil,
        limit: Int = 50,
        roots: [BrowserDataRoot] = defaultChromiumRoots()
    ) -> AgentToolResult {
        let entries = readBookmarks(query: query, browser: browser, profile: profile, limit: limit, roots: roots)
        if entries.isEmpty {
            let filterDesc = [query, browser, profile]
                .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
                .joined(separator: ", ")
            let suffix = filterDesc.isEmpty ? "" : " matching (\(filterDesc))"
            return AgentToolResult(success: true, output: "No readable local browser bookmarks found\(suffix).")
        }

        let lines = entries.enumerated().map { idx, entry in
            let titleText = entry.title.isEmpty ? "(untitled)" : entry.title
            return "\(idx + 1). [\(entry.browserName) / \(entry.profileName) / \(entry.folderPath)] \(titleText)\n   URL: \(entry.url)"
        }

        return AgentToolResult(
            success: true,
            output: "Browser bookmarks (\(entries.count) entries):\n" + lines.joined(separator: "\n")
        )
    }

    // MARK: - Private Helpers

    private struct LocalStateInfo {
        var profileNames: [String: String] = [:]
        var lastActiveProfiles: [String] = []
    }

    private static func parseLocalState(at url: URL) -> LocalStateInfo {
        guard let data = try? Data(contentsOf: url),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let profileDict = json["profile"] as? [String: Any] else {
            return LocalStateInfo()
        }

        var info = LocalStateInfo()
        if let lastActive = profileDict["last_active_profiles"] as? [String] {
            info.lastActiveProfiles = lastActive
        }
        if let infoCache = profileDict["info_cache"] as? [String: Any] {
            for (dirName, rawMeta) in infoCache {
                if let meta = rawMeta as? [String: Any],
                   let name = meta["name"] as? String,
                   !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    info.profileNames[dirName] = name
                }
            }
        }
        return info
    }

    private static func readSQLiteHistory(
        historyFileURL: URL,
        profile: BrowserProfile,
        query: String,
        limit: Int
    ) -> [HistoryEntry] {
        let fm = FileManager.default
        let tempDir = fm.temporaryDirectory.appendingPathComponent("morph-browser-history-\(UUID().uuidString)", isDirectory: true)
        do {
            try fm.createDirectory(at: tempDir, withIntermediateDirectories: true)
        } catch {
            return []
        }
        defer { try? fm.removeItem(at: tempDir) }

        let tempDB = tempDir.appendingPathComponent("History")
        do {
            try fm.copyItem(at: historyFileURL, to: tempDB)
        } catch {
            return []
        }

        // Copy WAL/SHM sidecars if present so recent uncommitted visits are included safely.
        for suffix in ["-wal", "-shm"] {
            let sidecar = URL(fileURLWithPath: historyFileURL.path + suffix)
            if fm.fileExists(atPath: sidecar.path) {
                let tempSidecar = URL(fileURLWithPath: tempDB.path + suffix)
                try? fm.copyItem(at: sidecar, to: tempSidecar)
            }
        }

        var db: OpaquePointer?
        guard sqlite3_open_v2(tempDB.path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK, let db else {
            if let db { sqlite3_close(db) }
            return []
        }
        defer { sqlite3_close(db) }

        let sql: String
        if query.isEmpty {
            sql = """
            SELECT url, title, visit_count, last_visit_time
            FROM urls
            ORDER BY last_visit_time DESC
            LIMIT ?1
            """
        } else {
            sql = """
            SELECT url, title, visit_count, last_visit_time
            FROM urls
            WHERE LOWER(url) LIKE ?1 OR LOWER(title) LIKE ?1
            ORDER BY last_visit_time DESC
            LIMIT ?2
            """
        }

        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            return []
        }
        defer { sqlite3_finalize(stmt) }

        let sqliteTransient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        if query.isEmpty {
            sqlite3_bind_int(stmt, 1, Int32(limit))
        } else {
            let pattern = "%\(query.lowercased())%"
            sqlite3_bind_text(stmt, 1, pattern, -1, sqliteTransient)
            sqlite3_bind_int(stmt, 2, Int32(limit))
        }

        var entries: [HistoryEntry] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            let url = sqlite3_column_text(stmt, 0).map { String(cString: $0) } ?? ""
            guard !url.isEmpty else { continue }
            let title = sqlite3_column_text(stmt, 1).map { String(cString: $0) } ?? ""
            let visitCount = Int(sqlite3_column_int64(stmt, 2))
            let chromiumMicros = sqlite3_column_int64(stmt, 3)

            entries.append(HistoryEntry(
                browserName: profile.browserName,
                profileName: profile.displayName,
                profileDirectory: profile.directoryName,
                url: url,
                title: title,
                visitCount: visitCount,
                lastVisitDate: dateFromChromiumMicroseconds(chromiumMicros)
            ))
        }

        return entries
    }

    public static func dateFromChromiumMicroseconds(_ micros: Int64) -> Date? {
        guard micros > 0 else { return nil }
        let unixSeconds = (Double(micros) / 1_000_000.0) - chromiumEpochOffsetSeconds
        guard unixSeconds > 0 else { return nil }
        return Date(timeIntervalSince1970: unixSeconds)
    }

    private static func collectBookmarks(
        node: [String: Any],
        folderPath: String,
        profile: BrowserProfile,
        queryLower: String,
        seenKeys: inout Set<String>,
        into results: inout [BookmarkEntry],
        limit: Int
    ) {
        if results.count >= limit { return }

        let nodeType = (node["type"] as? String)?.lowercased()
        let name = (node["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

        if nodeType == "url", let url = node["url"] as? String, !url.isEmpty {
            let matchesQuery = queryLower.isEmpty
                || url.lowercased().contains(queryLower)
                || name.lowercased().contains(queryLower)
                || folderPath.lowercased().contains(queryLower)
            if matchesQuery {
                let dedupKey = "\(profile.browserName)|\(profile.directoryName)|\(url)"
                if !seenKeys.contains(dedupKey) {
                    seenKeys.insert(dedupKey)
                    results.append(BookmarkEntry(
                        browserName: profile.browserName,
                        profileName: profile.displayName,
                        profileDirectory: profile.directoryName,
                        folderPath: folderPath,
                        title: name,
                        url: url
                    ))
                }
            }
            return
        }

        if let children = node["children"] as? [[String: Any]] {
            let nextFolder: String
            if nodeType == "folder", !name.isEmpty {
                nextFolder = folderPath.isEmpty ? name : "\(folderPath)/\(name)"
            } else {
                nextFolder = folderPath
            }
            for child in children {
                collectBookmarks(
                    node: child,
                    folderPath: nextFolder,
                    profile: profile,
                    queryLower: queryLower,
                    seenKeys: &seenKeys,
                    into: &results,
                    limit: limit
                )
                if results.count >= limit { return }
            }
        }
    }
}
