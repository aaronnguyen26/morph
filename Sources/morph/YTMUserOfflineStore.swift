import Foundation

/// Persistent offline cache storing the user's actual YouTube Music tracks.
/// Whenever the user listens to music, loads playlists (e.g. Liked Music), or receives
/// algorithmic recommendations, tracks are automatically cached here so they are
/// instantly available for zero-latency offline playback when disconnected from Wi-Fi.
public final class YTMUserOfflineStore: @unchecked Sendable {
    public static let shared = YTMUserOfflineStore()
    
    private let userDefaultsKey = "com.morph.ytm_user_offline_tracks"
    private let userPlaylistsBaseKey = "com.morph.ytm_user_library_playlists"
    private let queue = DispatchQueue(label: "com.morph.ytm.offline_store", qos: .utility)
    private let maxCachedTracks = 100
    private let maxStoredPlaylists = 40
    private let maxTracksPerPlaylist = 100
    
    public init() {}
    
    private func playlistsStorageKey(for userEmail: String?) -> String {
        guard let email = userEmail?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), !email.isEmpty else {
            return userPlaylistsBaseKey
        }
        return "\(userPlaylistsBaseKey)_\(email)"
    }
    
    /// Detects whether a playlist is a non-music YouTube video playlist (e.g. news, sports, tutorial videos, TV channels).
    public static func isVideoPlaylist(title: String, subtitle: String) -> Bool {
        let t = title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let s = subtitle.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        
        // 1. Protected System & Official YouTube Music Playlists (Always Allowed)
        let protectedMusicTitles = [
            "liked music", "bài hát đã thích", "episodes for later", "tập để xem sau",
            "2025 recap", "2024 recap", "2023 recap",
            "my supermix", "discover mix", "new release mix"
        ]
        if protectedMusicTitles.contains(t) {
            return false
        }
        
        // 2. Strong Non-Music Video Keywords (Immediate Rejection)
        let videoKeywords = [
            // Sports & Football
            "bản tin bóng đá", "bản tin thể thao", "bóng đá", "football", "soccer",
            "premier league", "v-league", "champions league", "tvh sports", "hoàng trí công",
            "highlight bóng đá", "highlights", "nhận định", "bình luận bóng đá",
            // News & Current Affairs
            "bản tin", "tin tức", "thời sự", "tin nóng", "tin mới nhất", "breaking news",
            // Education, Tutorials & Courses
            "aprende inglés", "media hora de inglés", "tiếng anh", "học tiếng",
            "bài giảng", "khóa học", "khoá học", "tutorial", "tutorials", "how to",
            "course", "lecture", "lesson", "grammar",
            // Documentary, Mystery, True Crime & Storytelling
            "khám phá vùng tối", "khám phá", "trùm cuối tv", "trùm cuối", "vùng tối",
            "kể chuyện", "vụ án", "bí ẩn", "documentary", "true crime",
            // Entertainment, Gaming, Reviews & Vlogs
            "tóm tắt phim", "review phim", "phimmoi", "gameplay", "walkthrough",
            "playthrough", "vlog", "unboxing", "reaction"
        ]
        for vk in videoKeywords {
            if t.contains(vk) || s.contains(vk) {
                return true
            }
        }
        
        // 3. Channel Name & Media Markers in Subtitle
        let channelMarkers = [
            " tv", " sports", " channel", " official channel", " network",
            " studio", " news", " official", " media", " daily"
        ]
        for cm in channelMarkers {
            if s.hasSuffix(cm) || s.contains(cm + " ") || s == cm.trimmingCharacters(in: .whitespaces) {
                return true
            }
        }
        if s.contains("video") || s.contains("videos") {
            return true
        }
        
        // 4. Positive Music Words (Notice: "playlist" is EXCLUDED so generic subtitles don't bypass checks)
        let musicWords = [
            "music", "song", "songs", "track", "tracks", "bài hát", "ca khúc",
            "nhạc", "soundtrack", "ost", "album", "recap", "remix", "remixes",
            "audio", "lo-fi", "lofi", "chillhop", "acoustic", "instrumental",
            "symphony", "orchestra", "beat", "beats", "dance", "electronic",
            "edm", "pop", "rock", "jazz", "classical", "hip hop", "rap", "r&b"
        ]
        for mw in musicWords {
            if t.contains(mw) || (s.contains(mw) && s != "playlist") {
                return false
            }
        }
        
        return false
    }

    /// Normalizes a playlist identifier by stripping any leading `"VL"` browse prefix.
    public static func normalizedPlaylistId(_ id: String) -> String {
        let trimmed = id.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.hasPrefix("VL") ? String(trimmed.dropFirst(2)) : trimmed
    }

    private static func isNonPlaylistContainerId(_ cleanId: String) -> Bool {
        cleanId.isEmpty
            || cleanId == "pl_queue"
            || cleanId == "pl_quickpicks"
            || cleanId.hasPrefix("RD")
            || cleanId.hasPrefix("MPRE")
            || cleanId.hasPrefix("OLAK")
            || cleanId.hasPrefix("UC")
            || cleanId.hasPrefix("MPAD")
            || cleanId.hasPrefix("MPED")
            || cleanId.hasPrefix("MPSP")
    }

    private static func mergedPlaylist(_ incoming: YTMPlaylist, with existing: YTMPlaylist) -> YTMPlaylist {
        var updated = incoming
        if updated.tracks.isEmpty && !existing.tracks.isEmpty {
            updated.tracks = existing.tracks
        }
        if updated.playbackListId == nil {
            updated.playbackListId = existing.playbackListId
        }
        if updated.thumbnailURL == nil && existing.thumbnailURL != nil {
            updated.thumbnailURL = existing.thumbnailURL
        }
        if updated.trackCount == nil {
            updated.trackCount = existing.trackCount ?? (updated.tracks.isEmpty ? nil : updated.tracks.count)
        }
        updated.playCount = max(updated.playCount, existing.playCount)
        if let oldDate = existing.lastPlayedDate {
            if let newDate = updated.lastPlayedDate {
                updated.lastPlayedDate = max(oldDate, newDate)
            } else {
                updated.lastPlayedDate = oldDate
            }
        }
        return updated
    }

    /// Validates whether a playlist item represents an actual user playlist (not an individual song, radio, album, artist, podcast, or non-music video playlist).
    public static func isActualUserPlaylist(_ pl: YTMPlaylist) -> Bool {
        guard pl.kind == .playlist else { return false }
        let id = pl.id
        let cleanId = normalizedPlaylistId(id)
        if isNonPlaylistContainerId(cleanId) { return false }
        let title = pl.title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let isEpisodesForLater = title == "episodes for later" || title == "tập để xem sau"
        let sub = pl.subtitle.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if !isEpisodesForLater && (sub.contains("podcast") || (sub.contains("episode") && !sub.contains("auto playlist")) || sub.contains("show")) { return false }
        if !isEpisodesForLater && (title.contains("podcast") || title.contains("episode")) { return false }
        if isVideoPlaylist(title: pl.title, subtitle: pl.subtitle) { return false }
        return cleanId.hasPrefix("PL") || cleanId == "LM" || cleanId == "LL" || cleanId == "WL" || cleanId == "SE" || cleanId.hasPrefix("FL") || id.hasPrefix("VL") || pl.kind == .playlist
    }
    
    /// Retrieves all stored library playlists for the specified user or current session.
    public func getStoredPlaylists(for userEmail: String? = nil) -> [YTMPlaylist] {
        return queue.sync {
            let key = playlistsStorageKey(for: userEmail)
            if let data = UserDefaults.standard.data(forKey: key),
               let items = try? JSONDecoder().decode([YTMPlaylist].self, from: data) {
                let valid = items.filter { Self.isActualUserPlaylist($0) }
                if !valid.isEmpty { return valid }
            }
            // Only fall back to base key if no specific user email was provided
            if userEmail == nil || userEmail?.isEmpty == true {
                if let data = UserDefaults.standard.data(forKey: userPlaylistsBaseKey),
                   let items = try? JSONDecoder().decode([YTMPlaylist].self, from: data) {
                    let valid = items.filter { Self.isActualUserPlaylist($0) }
                    if !valid.isEmpty { return valid }
                }
            }
            return []
        }
    }
    
    /// Persists the user's library playlists fetched from the music provider.
    public func savePlaylists(_ playlists: [YTMPlaylist], for userEmail: String? = nil) {
        let rawClean = playlists.filter { Self.isActualUserPlaylist($0) }
        guard !rawClean.isEmpty else { return }
        
        // Deduplicate normalized playlist IDs (e.g. LM vs VLLM, or repeated items)
        var seenIds = Set<String>()
        var cleanPlaylists: [YTMPlaylist] = []
        for pl in rawClean {
            let normId = pl.id.hasPrefix("VL") ? String(pl.id.dropFirst(2)) : pl.id
            if seenIds.insert(normId).inserted {
                cleanPlaylists.append(pl)
            }
        }
        queue.sync {
            let key = playlistsStorageKey(for: userEmail)
            
            // Merge with existing playlists so already-loaded tracks are not dropped
            var existing: [YTMPlaylist] = []
            if let data = UserDefaults.standard.data(forKey: key),
               let items = try? JSONDecoder().decode([YTMPlaylist].self, from: data) {
                existing = items.filter { Self.isActualUserPlaylist($0) }
            }
            
            // Base on newly fetched cleanPlaylists, enriching with any existing tracks/counts
            var combined: [YTMPlaylist] = []
            for pl in cleanPlaylists.prefix(maxStoredPlaylists) {
                let normPlId = Self.normalizedPlaylistId(pl.id)
                if let old = existing.first(where: { Self.normalizedPlaylistId($0.id) == normPlId || $0.id == pl.id }) {
                    var merged = Self.mergedPlaylist(pl, with: old)
                    if merged.tracks.count > maxTracksPerPlaylist {
                        merged.tracks = Array(merged.tracks.prefix(maxTracksPerPlaylist))
                    }
                    combined.append(merged)
                } else {
                    var capped = pl
                    if capped.tracks.count > maxTracksPerPlaylist {
                        capped.tracks = Array(capped.tracks.prefix(maxTracksPerPlaylist))
                    }
                    combined.append(capped)
                }
            }
            
            if let data = try? JSONEncoder().encode(combined) {
                UserDefaults.standard.set(data, forKey: key)
                if let email = userEmail, !email.isEmpty {
                    UserDefaults.standard.set(data, forKey: userPlaylistsBaseKey)
                }
            }
        }
    }
    
    /// Records an interaction or play of a playlist to keep recent activity and play counts accurate.
    public func recordPlaylistUsage(id: String, email: String? = nil) {
        let normTarget = Self.normalizedPlaylistId(id)
        guard !Self.isNonPlaylistContainerId(normTarget) else { return }
        queue.sync {
            let key = playlistsStorageKey(for: email)
            var existing: [YTMPlaylist] = []
            var resolvedKey = key
            if let data = UserDefaults.standard.data(forKey: key),
               let items = try? JSONDecoder().decode([YTMPlaylist].self, from: data) {
                existing = items
            } else if let email = email, !email.isEmpty,
                      let data = UserDefaults.standard.data(forKey: userPlaylistsBaseKey),
                      let items = try? JSONDecoder().decode([YTMPlaylist].self, from: data) {
                existing = items
                resolvedKey = userPlaylistsBaseKey
            }
            if let idx = existing.firstIndex(where: {
                Self.normalizedPlaylistId($0.id) == normTarget || $0.id == id
            }) {
                existing[idx].playCount += 1
                existing[idx].lastPlayedDate = Date()
                if let data = try? JSONEncoder().encode(existing) {
                    UserDefaults.standard.set(data, forKey: resolvedKey)
                    if let email = email, !email.isEmpty {
                        UserDefaults.standard.set(data, forKey: userPlaylistsBaseKey)
                    }
                }
            }
        }
    }
    
    /// Sorts playlists by Recent Activity, Most Played, or Alphabetical.
    /// Liked Music (LM / VLLM) is permanently pinned at index 0 as YouTube Music's foundational library playlist.
    public static func sortPlaylists(_ list: [YTMPlaylist], mode: LibrarySortMode) -> [YTMPlaylist] {
        var likedMusic: YTMPlaylist?
        var others: [YTMPlaylist] = []
        for pl in list {
            let normId = pl.id.hasPrefix("VL") ? String(pl.id.dropFirst(2)) : pl.id
            let isLM = normId == "LM" || pl.id == "LM" || pl.id == "VLLM" || pl.title.lowercased() == "liked music" || pl.title.lowercased() == "bài hát đã thích"
            if isLM {
                if likedMusic == nil {
                    likedMusic = pl
                }
            } else {
                others.append(pl)
            }
        }
        
        let sortedOthers: [YTMPlaylist]
        switch mode {
        case .recentActivity:
            sortedOthers = others.sorted { a, b in
                if let dateA = a.lastPlayedDate, let dateB = b.lastPlayedDate {
                    if dateA != dateB { return dateA > dateB }
                } else if a.lastPlayedDate != nil {
                    return true
                } else if b.lastPlayedDate != nil {
                    return false
                }
                if a.playCount != b.playCount {
                    return a.playCount > b.playCount
                }
                return a.title.localizedCaseInsensitiveCompare(b.title) == .orderedAscending
            }
        case .mostPlayed:
            sortedOthers = others.sorted { a, b in
                if a.playCount != b.playCount {
                    return a.playCount > b.playCount
                }
                if let dateA = a.lastPlayedDate, let dateB = b.lastPlayedDate {
                    if dateA != dateB { return dateA > dateB }
                } else if a.lastPlayedDate != nil {
                    return true
                } else if b.lastPlayedDate != nil {
                    return false
                }
                return a.title.localizedCaseInsensitiveCompare(b.title) == .orderedAscending
            }
        case .alphabetical:
            sortedOthers = others.sorted {
                $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending
            }
        }
        
        if let lm = likedMusic {
            return [lm] + sortedOthers
        }
        return sortedOthers
    }
    
    /// Retrieves stored playlists sorted according to the requested library sort mode.
    public func getSortedPlaylists(for userEmail: String? = nil, mode: LibrarySortMode = .recentActivity) -> [YTMPlaylist] {
        let list = getStoredPlaylists(for: userEmail)
        return Self.sortPlaylists(list, mode: mode)
    }
    
    /// Saves or updates a single playlist (e.g. after loading its songs) without dropping other stored playlists.
    public func savePlaylist(_ playlist: YTMPlaylist, for userEmail: String? = nil) {
        guard Self.isActualUserPlaylist(playlist) else { return }
        let normId = Self.normalizedPlaylistId(playlist.id)
        queue.sync {
            let key = playlistsStorageKey(for: userEmail)
            var existing: [YTMPlaylist] = []
            if let data = UserDefaults.standard.data(forKey: key),
               let items = try? JSONDecoder().decode([YTMPlaylist].self, from: data) {
                existing = items.filter { Self.isActualUserPlaylist($0) }
            }
            if let idx = existing.firstIndex(where: {
                Self.normalizedPlaylistId($0.id) == normId || $0.id == playlist.id
            }) {
                existing[idx] = Self.mergedPlaylist(playlist, with: existing[idx])
            } else {
                existing.append(playlist)
            }
            if let data = try? JSONEncoder().encode(existing) {
                UserDefaults.standard.set(data, forKey: key)
                if let email = userEmail, !email.isEmpty {
                    UserDefaults.standard.set(data, forKey: userPlaylistsBaseKey)
                }
            }
        }
    }
    
    /// Retrieves all cached tracks for a specific playlist.
    public func getStoredTracks(forPlaylist playlistId: String, email: String? = nil) -> [YTMPlaylistItem] {
        let cleanId = Self.normalizedPlaylistId(playlistId)
        var playlists = getStoredPlaylists(for: email)
        if let found = playlists.first(where: {
            let c = Self.normalizedPlaylistId($0.id)
            return c == cleanId || $0.id == playlistId
        }), !found.tracks.isEmpty {
            return found.tracks
        }
        if email != nil {
            playlists = getStoredPlaylists(for: nil)
            if let found = playlists.first(where: {
                let c = Self.normalizedPlaylistId($0.id)
                return c == cleanId || $0.id == playlistId
            }), !found.tracks.isEmpty {
                return found.tracks
            }
        }
        return []
    }
    
    /// Saves loaded tracks directly into a specific playlist in the persistent store.
    /// Non-playlist containers (`.artist`, `.album`, `UC...`, `MPRE...`, `OLAK...`, `RD...`, etc.) are ignored so browsing them never pollutes the user's Library.
    public func savePlaylistTracks(_ tracks: [YTMPlaylistItem], forPlaylist playlistId: String, email: String? = nil, kind: YTMPlaylistKind? = nil) {
        guard !tracks.isEmpty else { return }
        if let kind = kind, kind != .playlist { return }
        let cleanId = Self.normalizedPlaylistId(playlistId)
        guard !Self.isNonPlaylistContainerId(cleanId) else { return }
        
        queue.sync {
            let key = playlistsStorageKey(for: email)
            var existing: [YTMPlaylist] = []
            if let data = UserDefaults.standard.data(forKey: key),
               let items = try? JSONDecoder().decode([YTMPlaylist].self, from: data) {
                existing = items.filter { Self.isActualUserPlaylist($0) }
            }
            if let idx = existing.firstIndex(where: {
                let c = Self.normalizedPlaylistId($0.id)
                return c == cleanId || $0.id == playlistId
            }) {
                existing[idx].tracks = Array(tracks.prefix(maxTracksPerPlaylist))
                existing[idx].trackCount = tracks.count
                if let data = try? JSONEncoder().encode(existing) {
                    UserDefaults.standard.set(data, forKey: key)
                    if let email = email, !email.isEmpty {
                        UserDefaults.standard.set(data, forKey: userPlaylistsBaseKey)
                    }
                }
            } else if cleanId.hasPrefix("PL") || cleanId == "LM" || cleanId == "LL" || cleanId == "WL" || cleanId == "SE" || cleanId.hasPrefix("FL") {
                let browse = playlistId.hasPrefix("VL") ? playlistId : "VL\(cleanId)"
                let newPl = YTMPlaylist(id: cleanId, title: "Playlist", subtitle: "Playlist", trackCount: tracks.count, tracks: tracks, browseId: browse, kind: .playlist)
                existing.append(newPl)
                if let data = try? JSONEncoder().encode(existing) {
                    UserDefaults.standard.set(data, forKey: key)
                    if let email = email, !email.isEmpty {
                        UserDefaults.standard.set(data, forKey: userPlaylistsBaseKey)
                    }
                }
            }
        }
    }
    
    /// Retrieves all cached YouTube Music tracks of the user.
    public func getOfflineTracks() -> [YTMPlaylistItem] {
        return queue.sync {
            guard let data = UserDefaults.standard.data(forKey: userDefaultsKey),
                  let items = try? JSONDecoder().decode([YTMPlaylistItem].self, from: data) else {
                return []
            }
            return items
        }
    }
    
    /// Replaces the offline tracks cache with the provided items.
    public func saveOfflineTracks(_ tracks: [YTMPlaylistItem]) {
        queue.sync {
            let deduplicated = YTMPlaylistItem.deduplicate(tracks)
            let trimmed = Array(deduplicated.prefix(maxCachedTracks))
            if let data = try? JSONEncoder().encode(trimmed) {
                UserDefaults.standard.set(data, forKey: userDefaultsKey)
            }
        }
    }
    
    /// Records an active or played YouTube Music track into the user's offline downloads.
    public func recordTrack(_ track: YTMPlaylistItem) {
        guard !track.title.isEmpty else { return }
        queue.sync {
            var existing = [YTMPlaylistItem]()
            if let data = UserDefaults.standard.data(forKey: userDefaultsKey),
               let items = try? JSONDecoder().decode([YTMPlaylistItem].self, from: data) {
                existing = items
            }
            
            // Move or insert track at the beginning
            existing.removeAll { $0.id == track.id || ($0.title.lowercased() == track.title.lowercased() && $0.artist.lowercased() == track.artist.lowercased()) }
            existing.insert(track, at: 0)
            
            let trimmed = Array(existing.prefix(maxCachedTracks))
            if let data = try? JSONEncoder().encode(trimmed) {
                UserDefaults.standard.set(data, forKey: userDefaultsKey)
            }
        }
    }
    
    /// Batches multiple YouTube Music tracks from the user's queue or library playlists.
    public func recordTracks(_ tracks: [YTMPlaylistItem]) {
        let valid = tracks.filter { !$0.title.isEmpty }
        guard !valid.isEmpty else { return }
        queue.sync {
            var existing = [YTMPlaylistItem]()
            if let data = UserDefaults.standard.data(forKey: userDefaultsKey),
               let items = try? JSONDecoder().decode([YTMPlaylistItem].self, from: data) {
                existing = items
            }
            
            var seen = Set(existing.map { "\($0.title.lowercased())___\($0.artist.lowercased())" })
            for track in valid {
                let key = "\(track.title.lowercased())___\(track.artist.lowercased())"
                if !seen.contains(key) {
                    seen.insert(key)
                    existing.append(track)
                }
            }
            
            let trimmed = Array(existing.prefix(maxCachedTracks))
            if let data = try? JSONEncoder().encode(trimmed) {
                UserDefaults.standard.set(data, forKey: userDefaultsKey)
            }
        }
    }
    
    /// Clears cached offline tracks and playlists (useful for unit testing).
    public func clear(for userEmail: String? = nil) {
        queue.sync {
            UserDefaults.standard.removeObject(forKey: userDefaultsKey)
            UserDefaults.standard.removeObject(forKey: userPlaylistsBaseKey)
            if let email = userEmail?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), !email.isEmpty {
                UserDefaults.standard.removeObject(forKey: "\(userPlaylistsBaseKey)_\(email)")
            } else {
                let dict = UserDefaults.standard.dictionaryRepresentation()
                for key in dict.keys where key.hasPrefix(userPlaylistsBaseKey) {
                    UserDefaults.standard.removeObject(forKey: key)
                }
            }
        }
    }
}
