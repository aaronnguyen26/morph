import Foundation

// MARK: - Models

public enum YTMSearchKind: String, Codable, CaseIterable {
    case song, video, artist, album, playlist
    
    public var sectionTitle: String {
        switch self {
        case .song: return "Songs"
        case .video: return "Videos"
        case .artist: return "Artists"
        case .album: return "Albums"
        case .playlist: return "Playlists"
        }
    }
    
    public var iconName: String {
        switch self {
        case .song: return "music.note"
        case .video: return "play.rectangle.fill"
        case .artist: return "person.fill"
        case .album: return "square.stack.fill"
        case .playlist: return "music.note.list"
        }
    }
}

public struct YTMSearchResult: Identifiable, Equatable {
    public var id: String
    public var kind: YTMSearchKind
    public var title: String
    public var subtitle: String
    public var thumbnailURL: String?
    /// Set for songs / videos.
    public var videoId: String?
    /// Set for artists / albums / playlists (the InnerTube browseId).
    public var browseId: String?
    
    public init(id: String, kind: YTMSearchKind, title: String, subtitle: String = "", thumbnailURL: String? = nil, videoId: String? = nil, browseId: String? = nil) {
        self.id = id
        self.kind = kind
        self.title = title
        self.subtitle = subtitle
        self.thumbnailURL = thumbnailURL
        self.videoId = videoId
        self.browseId = browseId
    }
    
    /// Track representation for song / video results.
    public var asTrack: YTMPlaylistItem? {
        guard let videoId = videoId else { return nil }
        return YTMPlaylistItem(id: id, title: title, artist: subtitle, videoId: videoId, thumbnailURL: thumbnailURL)
    }
    
    /// Browsable container representation for artist / album / playlist results.
    public var asPlaylist: YTMPlaylist? {
        guard let browseId = browseId else { return nil }
        let plKind: YTMPlaylistKind
        switch kind {
        case .artist: plKind = .artist
        case .album: plKind = .album
        default: plKind = .playlist
        }
        let plId = (plKind == .playlist && browseId.hasPrefix("VL")) ? String(browseId.dropFirst(2)) : browseId
        return YTMPlaylist(id: plId, title: title, subtitle: subtitle, thumbnailURL: thumbnailURL, browseId: browseId, kind: plKind)
    }
}

public struct YTMTrackPage: Equatable {
    public var tracks: [YTMPlaylistItem] = []
    public var continuation: String? = nil
    /// Playlist id usable for `watch?v=…&list=…` playback (albums, playlists).
    public var playbackListId: String? = nil
    /// Browse id of the full track list (artist "Top songs" → full playlist).
    public var moreBrowseId: String? = nil
    
    public init(tracks: [YTMPlaylistItem] = [], continuation: String? = nil, playbackListId: String? = nil, moreBrowseId: String? = nil) {
        self.tracks = tracks
        self.continuation = continuation
        self.playbackListId = playbackListId
        self.moreBrowseId = moreBrowseId
    }
}

// MARK: - Parser

public enum YTMParser {
    // MARK: JSON helpers
    static func dict(_ any: Any?) -> [String: Any]? { any as? [String: Any] }
    static func array(_ any: Any?) -> [[String: Any]] { (any as? [[String: Any]]) ?? [] }
    
    /// Pre-order walk over every dictionary in the tree (arrays keep their order).
    static func walk(_ node: Any?, _ visit: ([String: Any]) -> Void) {
        if let d = node as? [String: Any] {
            visit(d)
            for (_, v) in d { walk(v, visit) }
        } else if let a = node as? [Any] {
            for v in a { walk(v, visit) }
        }
    }
    
    /// All dictionary values stored under `key` anywhere in the tree, in document order for arrays.
    static func collect(_ node: Any?, key: String) -> [[String: Any]] {
        var out: [[String: Any]] = []
        func rec(_ n: Any?) {
            if let d = n as? [String: Any] {
                if let hit = d[key] as? [String: Any] { out.append(hit) }
                for (k, v) in d where k != key { rec(v) }
                if let hit = d[key] as? [String: Any] { rec(hit) }
            } else if let a = n as? [Any] {
                for v in a { rec(v) }
            }
        }
        rec(node)
        return out
    }
    
    static func firstString(in node: Any?, key: String) -> String? {
        var result: String?
        walk(node) { d in
            if result == nil, let s = d[key] as? String, !s.isEmpty { result = s }
        }
        return result
    }
    
    static func runs(_ text: Any?) -> [[String: Any]] {
        array(dict(text)?["runs"])
    }
    
    static func text(_ text: Any?) -> String {
        if let s = text as? String {
            return s
        }
        guard let d = dict(text) else { return "" }
        if let s = d["simpleText"] as? String, !s.isEmpty {
            return s
        }
        let r = runs(d)
        if !r.isEmpty {
            let joined = r.compactMap { $0["text"] as? String }.joined()
            if !joined.isEmpty { return joined }
        }
        if let s = d["text"] as? String, !s.isEmpty {
            return s
        }
        if let s = d["content"] as? String, !s.isEmpty {
            return s
        }
        if let first = firstString(in: d, key: "simpleText"), !first.isEmpty {
            return first
        }
        if let first = firstString(in: d, key: "text"), !first.isEmpty {
            return first
        }
        return ""
    }
    
    static func thumbnail(_ node: Any?) -> String? {
        var best: String?
        walk(node) { d in
            if best == nil, let thumbs = d["thumbnails"] as? [[String: Any]], let url = thumbs.last?["url"] as? String {
                best = url
            }
        }
        return best
    }
    
    // MARK: Byline cleanup
    private static let typeWords: Set<String> = ["song", "video", "single", "ep", "album", "artist", "playlist", "podcast", "episode", "profile", "bài hát", "ca khúc", "tập"]
    
    static func isDuration(_ s: String) -> Bool {
        s.range(of: #"^\d{1,2}(:\d{2}){1,2}$"#, options: .regularExpression) != nil
    }
    
    static func isPlayCount(_ s: String) -> Bool {
        s.range(of: #"(?i)^[\d.,]+\s*[KMB]?\s*(plays|views|listeners|monthly audience|subscribers)$"#, options: .regularExpression) != nil
            || s.range(of: #"(?i)^[\d.,]+[KMB]$"#, options: .regularExpression) != nil
    }
    
    /// Splits a " • " separated byline into segments.
    static func segments(_ raw: String) -> [String] {
        raw.components(separatedBy: " • ")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }
    
    // MARK: Track items
    static func flexText(_ item: [String: Any], _ index: Int) -> [String: Any]? {
        let cols = array(item["flexColumns"])
        guard index < cols.count else { return nil }
        return dict(cols[index]["musicResponsiveListItemFlexColumnRenderer"])?["text"] as? [String: Any]
    }
    
    static func videoId(of item: [String: Any]) -> String? {
        if let v = dict(item["playlistItemData"])?["videoId"] as? String, !v.isEmpty { return v }
        if let overlay = dict(item["overlay"]),
           let v = firstString(in: overlay, key: "videoId"), !v.isEmpty { return v }
        if let r = runs(flexText(item, 0)).first,
           let v = dict(dict(r["navigationEndpoint"])?["watchEndpoint"])?["videoId"] as? String, !v.isEmpty { return v }
        if let r = runs(item["title"]).first,
           let v = dict(dict(r["navigationEndpoint"])?["watchEndpoint"])?["videoId"] as? String, !v.isEmpty { return v }
        if let v = dict(dict(item["navigationEndpoint"])?["watchEndpoint"])?["videoId"] as? String, !v.isEmpty { return v }
        if let v = dict(dict(item["playNavigationEndpoint"])?["watchEndpoint"])?["videoId"] as? String, !v.isEmpty { return v }
        if let v = dict(dict(item["onTap"])?["watchEndpoint"])?["videoId"] as? String, !v.isEmpty { return v }
        if let v = firstString(in: item, key: "videoId"), !v.isEmpty { return v }
        if let v = firstString(in: item, key: "encryptedVideoId"), !v.isEmpty { return v }
        return nil
    }
    
    static func musicVideoType(of item: [String: Any]) -> String? {
        firstString(in: item["overlay"], key: "musicVideoType")
            ?? firstString(in: item, key: "musicVideoType")
    }
    
    /// Parses one `musicResponsiveListItemRenderer` or `musicMultiRowListItemRenderer` into a playable track.
    static func track(from item: [String: Any], index: Int) -> YTMPlaylistItem? {
        let vid = videoId(of: item)
        var title = text(flexText(item, 0)).trimmingCharacters(in: .whitespacesAndNewlines)
        if title.isEmpty {
            title = text(item["headline"]).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if title.isEmpty {
            title = text(item["title"]).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard !title.isEmpty else { return nil }
        
        var artist = ""
        var duration = ""
        let byline = text(flexText(item, 1))
        for seg in segments(byline) {
            if isDuration(seg) { duration = seg; continue }
            if typeWords.contains(seg.lowercased()) { continue }
            if isPlayCount(seg) { continue }
            if artist.isEmpty { artist = seg }
        }
        if artist.isEmpty {
            let secondTitle = text(item["secondTitle"]).trimmingCharacters(in: .whitespacesAndNewlines)
            if !secondTitle.isEmpty {
                for seg in segments(secondTitle) {
                    if isDuration(seg) { if duration.isEmpty { duration = seg }; continue }
                    if typeWords.contains(seg.lowercased()) { continue }
                    if isPlayCount(seg) { continue }
                    if artist.isEmpty { artist = seg }
                }
            }
        }
        if artist.isEmpty || duration.isEmpty {
            let subtitleText = text(item["subtitle"]).trimmingCharacters(in: .whitespacesAndNewlines)
            if !subtitleText.isEmpty {
                for seg in segments(subtitleText) {
                    if isDuration(seg) {
                        if duration.isEmpty { duration = seg }
                        continue
                    }
                    if seg.range(of: #"(?i)^\d+\s*(min|mins|hr|hrs|sec|secs)$"#, options: .regularExpression) != nil {
                        if duration.isEmpty { duration = seg }
                        continue
                    }
                    if typeWords.contains(seg.lowercased()) { continue }
                    if isPlayCount(seg) { continue }
                    if artist.isEmpty { artist = seg }
                }
            }
        }
        
        let fixed = array(item["fixedColumns"])
        if let first = fixed.first,
           let t = dict(first["musicResponsiveListItemFixedColumnRenderer"])?["text"] {
            let d = text(t)
            if !d.isEmpty { duration = d }
        }
        if duration.isEmpty {
            for candidate in [item["durationText"], item["lengthText"]] {
                let d = text(candidate).trimmingCharacters(in: .whitespacesAndNewlines)
                if !d.isEmpty { duration = d; break }
            }
        }
        if duration.isEmpty, let prog = dict(item["playbackProgress"])?["musicPlaybackProgressRenderer"] as? [String: Any] {
            let d = text(prog["playbackDurationText"] ?? prog["durationText"]).trimmingCharacters(in: .whitespacesAndNewlines)
            if !d.isEmpty { duration = d }
        }
        
        let setId = dict(item["playlistItemData"])?["playlistSetVideoId"] as? String
        let fallbackId = "\(index)_\(abs(title.hashValue))"
        let effectiveId = setId ?? (vid.map { "\($0)#\(index)" } ?? fallbackId)
        
        return YTMPlaylistItem(
            id: effectiveId,
            title: title,
            artist: artist,
            duration: duration,
            isPlaying: false,
            videoId: vid,
            thumbnailURL: thumbnail(item["thumbnail"]) ?? thumbnail(item["thumbnails"])
        )
    }
    
    // MARK: Continuations
    static func continuation(in node: Any?) -> String? {
        var token: String?
        walk(node) { d in
            guard token == nil else { return }
            if let n = dict(d["nextContinuationData"])?["continuation"] as? String {
                token = n
            } else if let c = dict(d["continuationCommand"])?["token"] as? String {
                token = c
            }
        }
        return token
    }
    
    // MARK: Tracks (playlist / album / artist / continuation / episodes pages)
    public static func parseTrackPage(_ doc: [String: Any], startIndex: Int = 0) -> YTMTrackPage {
        var shelves: [[String: Any]] = collect(doc, key: "musicPlaylistShelfRenderer")
        shelves += collect(doc, key: "musicPlaylistShelfContinuation")
        shelves += collect(doc, key: "musicShelfContinuation")
        shelves += collect(doc, key: "appendContinuationItemsAction")
        
        var usedFallbackShelf = false
        if shelves.isEmpty {
            // Albums / artists / MPAD / Episodes for Later: first music shelf that contains playable items.
            for shelf in collect(doc, key: "musicShelfRenderer") {
                let items = collect(shelf, key: "musicResponsiveListItemRenderer") + collect(shelf, key: "musicMultiRowListItemRenderer")
                if items.contains(where: { videoId(of: $0) != nil }) {
                    shelves = [shelf]
                    usedFallbackShelf = true
                    break
                }
            }
        }
        
        var page = YTMTrackPage()
        var idx = startIndex
        for shelf in shelves {
            let shelfItems = collect(shelf, key: "musicResponsiveListItemRenderer") + collect(shelf, key: "musicMultiRowListItemRenderer")
            for item in shelfItems {
                if let t = track(from: item, index: idx) {
                    page.tracks.append(t)
                    idx += 1
                }
            }
            if page.continuation == nil { page.continuation = continuation(in: shelf) }
            if usedFallbackShelf, page.moreBrowseId == nil {
                let headerMoreEndpoint = dict(dict(dict(dict(shelf["header"])?["musicShelfBasicHeaderRenderer"])?["moreContentButton"])?["buttonRenderer"])?["navigationEndpoint"]
                page.moreBrowseId = (dict(dict(shelf["bottomEndpoint"])?["browseEndpoint"])?["browseId"] as? String)
                    ?? (dict(dict(runs(shelf["title"]).first?["navigationEndpoint"])?["browseEndpoint"])?["browseId"] as? String)
                    ?? (dict(dict(headerMoreEndpoint)?["browseEndpoint"])?["browseId"] as? String)
            }
        }
        
        // Direct fallback: if no tracks parsed from shelves, scan all responsive and multi-row items in document
        if page.tracks.isEmpty {
            let fallbackItems = collect(doc, key: "musicResponsiveListItemRenderer") + collect(doc, key: "musicMultiRowListItemRenderer")
            for item in fallbackItems {
                if let t = track(from: item, index: idx) {
                    page.tracks.append(t)
                    idx += 1
                }
            }
            if page.continuation == nil, !page.tracks.isEmpty {
                page.continuation = continuation(in: doc)
            }
        }
        
        // First-page playlist / MPAD / single-shelf responses keep the continuation on the enclosing sectionListRenderer.
        let allowSectionContinuation = !usedFallbackShelf || (shelves.count == 1 && collect(doc, key: "musicCarouselShelfRenderer").isEmpty)
        if page.continuation == nil, allowSectionContinuation, !shelves.isEmpty {
            for section in collect(doc, key: "sectionListRenderer") {
                if let c = continuation(in: section["continuations"]) ?? continuation(in: collect(section, key: "continuationItemRenderer")) {
                    page.continuation = c
                    break
                }
            }
        }
        
        // Playback list id from the page header (albums expose their audio playlist here).
        for key in ["musicResponsiveHeaderRenderer", "musicDetailHeaderRenderer", "musicEditablePlaylistDetailHeaderRenderer"] {
            if let header = collect(doc, key: key).first, let pid = firstString(in: header, key: "playlistId") {
                page.playbackListId = pid
                break
            }
        }
        if page.playbackListId == nil, let shelf = shelves.first, !usedFallbackShelf,
           let pid = shelf["playlistId"] as? String {
            page.playbackListId = pid
        }
        page.tracks = YTMPlaylistItem.deduplicate(page.tracks)
        return page
    }
    
    // MARK: Up Next Queue (/youtubei/v1/next)
    public static func parseUpNextQueue(_ doc: [String: Any]) -> [YTMPlaylistItem] {
        let renderers = collect(doc, key: "playlistPanelVideoRenderer")
        var out: [YTMPlaylistItem] = []
        for (idx, item) in renderers.enumerated() {
            let navVid = dict(dict(item["navigationEndpoint"])?["watchEndpoint"])?["videoId"] as? String
            let vid = (item["videoId"] as? String) ?? navVid ?? videoId(of: item)
            let title = text(item["title"]).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !title.isEmpty else { continue }
            
            var artist = ""
            let byline = text(item["longBylineText"] ?? item["shortBylineText"])
            for seg in segments(byline) {
                if isDuration(seg) || isPlayCount(seg) || typeWords.contains(seg.lowercased()) { continue }
                artist = seg
                break
            }
            let duration = text(item["lengthText"]).trimmingCharacters(in: .whitespacesAndNewlines)
            let thumb = thumbnail(item["thumbnail"]) ?? thumbnail(item["thumbnails"])
            let setId = item["playlistSetVideoId"] as? String
            let isSelected = (item["selected"] as? Bool) ?? false
            let effectiveId = setId ?? (vid.map { "\($0)#\(idx)" } ?? "\(idx)_\(abs(title.hashValue))")
            
            out.append(YTMPlaylistItem(
                id: effectiveId,
                title: title,
                artist: artist,
                duration: duration,
                isPlaying: isSelected,
                videoId: vid,
                thumbnailURL: thumb
            ))
        }
        return YTMPlaylistItem.deduplicate(out)
    }
    
    // MARK: Library playlists
    public static func parseLibraryPlaylists(_ doc: [String: Any]) -> (playlists: [YTMPlaylist], continuation: String?) {
        var out: [YTMPlaylist] = []
        var seen = Set<String>()
        
        func add(browseId: String, title: String, subtitle: String, thumb: String?) {
            let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
            let trimmedBid = browseId.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !cleanTitle.isEmpty, !trimmedBid.isEmpty else { return }
            // Eliminate individual song mixes, radios (RD...), albums (MPRE, OLAK), podcasts, and non-playlists
            let cleanBid = trimmedBid.hasPrefix("VL") ? String(trimmedBid.dropFirst(2)) : trimmedBid
            guard !cleanBid.hasPrefix("RD") && !cleanBid.hasPrefix("MPRE") && !cleanBid.hasPrefix("OLAK") else { return }
            let lowerSub = subtitle.lowercased()
            let lowerTitle = cleanTitle.lowercased()
            let isEpisodesForLater = lowerTitle == "episodes for later" || lowerTitle == "tập để xem sau"
            if !isEpisodesForLater && (lowerSub.contains("podcast") || (lowerSub.contains("episode") && !lowerSub.contains("auto playlist")) || lowerSub.contains("show")) { return }
            if !isEpisodesForLater && (lowerTitle.contains("podcast") || lowerTitle.contains("episode")) { return }
            guard !YTMUserOfflineStore.isVideoPlaylist(title: cleanTitle, subtitle: subtitle) else { return }
            let isUserPlaylist = trimmedBid.hasPrefix("PL") || trimmedBid.hasPrefix("VLPL") || trimmedBid.hasPrefix("VL") || trimmedBid.hasPrefix("FL") || trimmedBid == "LM" || trimmedBid == "VLLM" || trimmedBid == "LL" || trimmedBid == "WL" || trimmedBid == "VLLL" || trimmedBid == "VLWL" || trimmedBid == "SE" || trimmedBid == "VLSE"
            guard isUserPlaylist else { return }
            
            let cleanBrowseId: String
            let id: String
            if trimmedBid.hasPrefix("VL") {
                cleanBrowseId = trimmedBid
                id = String(trimmedBid.dropFirst(2))
            } else if trimmedBid.hasPrefix("FE") || trimmedBid.hasPrefix("UC") {
                cleanBrowseId = trimmedBid
                id = trimmedBid
            } else {
                cleanBrowseId = "VL" + trimmedBid
                id = trimmedBid
            }
            guard !id.isEmpty, seen.insert(id).inserted else { return }
            var parsedTrackCount: Int? = nil
            let lowerSubtitle = subtitle.lowercased()
            if let match = lowerSubtitle.range(of: #"(\d+)\s*(?:song|track|item)"#, options: .regularExpression) {
                let seg = String(lowerSubtitle[match])
                let digits = seg.filter { $0.isNumber }
                parsedTrackCount = Int(digits)
            }
            out.append(YTMPlaylist(id: id, title: cleanTitle, subtitle: subtitle, thumbnailURL: thumb, trackCount: parsedTrackCount, browseId: cleanBrowseId, kind: .playlist))
        }
        
        for card in collect(doc, key: "musicTwoRowItemRenderer") {
            let bid = dict(dict(card["navigationEndpoint"])?["browseEndpoint"])?["browseId"] as? String
                ?? dict(dict(card["navigationEndpoint"])?["watchPlaylistEndpoint"])?["playlistId"] as? String
                ?? dict(dict(card["navigationEndpoint"])?["watchEndpoint"])?["playlistId"] as? String
                ?? firstString(in: card, key: "playlistId")
                ?? ""
            add(browseId: bid, title: text(card["title"]), subtitle: text(card["subtitle"]), thumb: thumbnail(card["thumbnailRenderer"]) ?? thumbnail(card["thumbnail"]))
        }
        for item in collect(doc, key: "musicResponsiveListItemRenderer") {
            let bid = dict(dict(item["navigationEndpoint"])?["browseEndpoint"])?["browseId"] as? String
                ?? dict(dict(item["navigationEndpoint"])?["watchPlaylistEndpoint"])?["playlistId"] as? String
                ?? dict(dict(item["navigationEndpoint"])?["watchEndpoint"])?["playlistId"] as? String
                ?? firstString(in: item, key: "playlistId")
                ?? ""
            let title = text(flexText(item, 0)).trimmingCharacters(in: .whitespacesAndNewlines)
            let effectiveTitle = title.isEmpty ? text(item["title"]) : title
            add(browseId: bid, title: effectiveTitle, subtitle: text(flexText(item, 1)), thumb: thumbnail(item["thumbnail"]) ?? thumbnail(item["thumbnails"]))
        }
        var listToken: String? = nil
        for key in ["gridRenderer", "musicShelfRenderer", "musicPlaylistShelfRenderer", "sectionListRenderer"] {
            for container in collect(doc, key: key) {
                if let c = continuation(in: container["continuations"]) ?? continuation(in: collect(container, key: "continuationItemRenderer")) {
                    listToken = c
                    break
                }
            }
            if listToken != nil { break }
        }
        return (out, listToken ?? continuation(in: doc))
    }
    
    // MARK: Catalog search
    static func kind(forPageType pageType: String?) -> YTMSearchKind? {
        guard let p = pageType else { return nil }
        if p.contains("ARTIST") || p == "MUSIC_PAGE_TYPE_USER_CHANNEL" { return .artist }
        if p.contains("ALBUM") { return .album }
        if p.contains("PLAYLIST") { return .playlist }
        return nil
    }
    
    static func inferredKind(forBrowseId browseId: String) -> YTMSearchKind? {
        if browseId.hasPrefix("UC") { return .artist }
        if browseId.hasPrefix("MPREb") || browseId.hasPrefix("MPRE") || browseId.hasPrefix("OLAK") { return .album }
        if browseId.hasPrefix("VL") || browseId.hasPrefix("PL") { return .playlist }
        return nil
    }
    
    static func pageType(of endpoint: Any?) -> String? {
        let browse = dict(dict(endpoint)?["browseEndpoint"])
        return dict(dict(browse?["browseEndpointContextSupportedConfigs"])?["browseEndpointContextMusicConfig"])?["pageType"] as? String
    }
    
    static func cleanedSubtitle(_ raw: String) -> String {
        segments(raw).filter { !typeWords.contains($0.lowercased()) }.joined(separator: " • ")
    }
    
    static func searchResult(fromItem item: [String: Any], index: Int) -> YTMSearchResult? {
        let title = text(flexText(item, 0)).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return nil }
        let rawByline = text(flexText(item, 1))
        let bylineSegments = segments(rawByline)
        let subtitle = cleanedSubtitle(rawByline)
        let thumb = thumbnail(item["thumbnail"])
        let leadingType = bylineSegments.first?.lowercased() ?? ""
        if leadingType == "episode" || leadingType == "podcast" { return nil }
        
        if let nav = dict(item["navigationEndpoint"]) ?? dict(item["onTap"]),
           let bid = dict(nav["browseEndpoint"])?["browseId"] as? String,
           let k = kind(forPageType: pageType(of: nav)) ?? inferredKind(forBrowseId: bid) {
            return YTMSearchResult(id: "\(k.rawValue):\(bid)", kind: k, title: title, subtitle: subtitle, thumbnailURL: thumb, browseId: bid)
        }
        
        let mvt = musicVideoType(of: item) ?? ""
        if mvt.contains("PODCAST") { return nil }
        guard let vid = videoId(of: item) else { return nil }
        let isSong = mvt.isEmpty ? (leadingType != "video") : mvt.contains("ATV")
        // Songs show "Artist • Album • 3:45"; keep artist + album and drop durations / play counts.
        let cleaned = bylineSegments.filter { !typeWords.contains($0.lowercased()) && !isDuration($0) && !isPlayCount($0) }
        let sub = cleaned.prefix(2).joined(separator: " • ")
        return YTMSearchResult(id: "\(isSong ? "song" : "video"):\(vid)", kind: isSong ? .song : .video, title: title, subtitle: sub, thumbnailURL: thumb, videoId: vid)
    }
    
    static func searchResult(fromCard card: [String: Any]) -> YTMSearchResult? {
        let header = dict(dict(card["header"])?["musicCardShelfHeaderBasicRenderer"])
        let titleNode = card["title"] ?? header?["title"]
        let subtitleNode = card["subtitle"] ?? header?["subtitle"]
        let title = text(titleNode).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return nil }
        let subtitleRaw = text(subtitleNode)
        let subtitle = cleanedSubtitle(subtitleRaw)
        let thumb = thumbnail(card["thumbnail"])
        let nav = dict(runs(titleNode).first?["navigationEndpoint"]) ?? dict(card["onTap"])
        if let nav = nav, let bid = dict(nav["browseEndpoint"])?["browseId"] as? String {
            let k = kind(forPageType: pageType(of: nav)) ?? inferredKind(forBrowseId: bid) ?? .playlist
            return YTMSearchResult(id: "\(k.rawValue):\(bid)", kind: k, title: title, subtitle: subtitle, thumbnailURL: thumb, browseId: bid)
        }
        let cardOverlay = card["thumbnailOverlay"] ?? card["overlay"]
        let mvt = firstString(in: nav, key: "musicVideoType")
            ?? firstString(in: cardOverlay, key: "musicVideoType")
            ?? ""
        let leadingType = segments(subtitleRaw).first?.lowercased() ?? ""
        if mvt.contains("PODCAST") || leadingType == "episode" || leadingType == "podcast" { return nil }
        if let vid = (dict(nav?["watchEndpoint"])?["videoId"] as? String)
            ?? firstString(in: nav, key: "videoId")
            ?? firstString(in: cardOverlay, key: "videoId") {
            let isSong = mvt.isEmpty ? (leadingType != "video") : mvt.contains("ATV")
            let cleaned = segments(subtitleRaw).filter { !typeWords.contains($0.lowercased()) && !isDuration($0) && !isPlayCount($0) }
            let sub = cleaned.prefix(2).joined(separator: " • ")
            return YTMSearchResult(id: "\(isSong ? "song" : "video"):\(vid)", kind: isSong ? .song : .video, title: title, subtitle: sub, thumbnailURL: thumb, videoId: vid)
        }
        return nil
    }
    
    /// Parses a search response. The top-result card (if any) comes first, then every result in page order.
    public static func parseSearch(_ doc: [String: Any]) -> [YTMSearchResult] {
        var results: [YTMSearchResult] = []
        var seen = Set<String>()
        func push(_ r: YTMSearchResult?) {
            if let r = r, seen.insert(r.id).inserted { results.append(r) }
        }
        var idx = 0
        if let card = collect(doc, key: "musicCardShelfRenderer").first {
            let topCard = searchResult(fromCard: card)
            push(topCard)
            for item in collect(card["contents"], key: "musicResponsiveListItemRenderer") {
                if var parsed = searchResult(fromItem: item, index: idx) {
                    if let artistCard = topCard, artistCard.kind == .artist,
                       (parsed.kind == .song || parsed.kind == .video), parsed.subtitle.isEmpty {
                        parsed.subtitle = artistCard.title
                    }
                    push(parsed)
                }
                idx += 1
            }
        }
        for item in collect(doc, key: "musicResponsiveListItemRenderer") {
            push(searchResult(fromItem: item, index: idx))
            idx += 1
        }
        return results
    }
    
    /// Parses search suggestions from InnerTube music/get_search_suggestions response
    public static func parseSearchSuggestions(_ doc: [String: Any]) -> [String] {
        var suggestions: [String] = []
        var seen = Set<String>()
        for item in collect(doc, key: "searchSuggestionRenderer") {
            if let suggestionNode = item["suggestion"] {
                let t = text(suggestionNode).trimmingCharacters(in: .whitespacesAndNewlines)
                if !t.isEmpty && seen.insert(t.lowercased()).inserted {
                    suggestions.append(t)
                }
            }
        }
        return Array(suggestions.prefix(6))
    }
    
    // MARK: - Quick Picks (Home Algorithmic Recommendations)
    
    static func cardTrack(from card: [String: Any], index: Int) -> YTMPlaylistItem? {
        guard let vid = videoId(of: card) else { return nil }
        let title = text(card["title"]).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return nil }
        let subtitle = text(card["subtitle"]).trimmingCharacters(in: .whitespacesAndNewlines)
        var artist = ""
        var duration = ""
        for seg in segments(subtitle) {
            if isDuration(seg) { duration = seg; continue }
            if typeWords.contains(seg.lowercased()) { continue }
            if isPlayCount(seg) { continue }
            if artist.isEmpty { artist = seg }
        }
        let thumb = thumbnail(card["thumbnailRenderer"]) ?? thumbnail(card["thumbnail"])
        return YTMPlaylistItem(
            id: "\(vid)#\(index)",
            title: title,
            artist: artist.isEmpty ? subtitle : artist,
            duration: duration,
            isPlaying: false,
            videoId: vid,
            thumbnailURL: thumb
        )
    }
    
    /// Extracts the full composite header text from a carousel or list shelf
    static func shelfHeaderText(_ shelf: [String: Any]) -> String {
        var collected: [String] = []
        if let h = dict(shelf["header"]) {
            let headerRenderer = dict(h["musicCarouselShelfBasicHeaderRenderer"])
                ?? dict(h["musicShelfBasicHeaderRenderer"])
                ?? h
            let t = text(headerRenderer["title"])
            if !t.isEmpty { collected.append(t) }
            let s = text(headerRenderer["strapline"])
            if !s.isEmpty { collected.append(s) }
        }
        let t = text(shelf["title"])
        if !t.isEmpty { collected.append(t) }
        return collected.joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }
    
    /// Parses the YouTube Music Home feed (`FEmusic_home`) and extracts the algorithmic Quick Picks shelf.
    /// Prioritizes authenticated personalized user shelves: "Listen again" ("Nghe lại") and "Song mixes" ("Danh sách bài hát kết hợp").
    public static func parseQuickPicks(_ doc: [String: Any]) -> [YTMPlaylistItem] {
        var candidateShelves: [[String: Any]] = []
        candidateShelves += collect(doc, key: "musicCarouselShelfRenderer")
        candidateShelves += collect(doc, key: "musicShelfRenderer")
        
        let listenAgainKeywords = [
            "listen again", "nghe lại", "song mixes", "danh sách bài hát", "danh sách bài hát kết hợp"
        ]
        let recommendationKeywords = [
            "start radio", "mixed for you", "mixed for", "dành cho bạn", "forgotten favorite",
            "favorites", "recommend", "picks", "similar to", "deep cuts", "from your library"
        ]
        
        func extractTracks(from shelf: [String: Any]) -> [YTMPlaylistItem] {
            var tracks: [YTMPlaylistItem] = []
            var idx = 0
            for item in collect(shelf, key: "musicResponsiveListItemRenderer") {
                if let t = track(from: item, index: idx) {
                    tracks.append(t)
                    idx += 1
                }
            }
            if tracks.isEmpty {
                for card in collect(shelf, key: "musicTwoRowItemRenderer") {
                    if let t = cardTrack(from: card, index: idx) {
                        tracks.append(t)
                        idx += 1
                    }
                }
            }
            return tracks
        }
        
        // 1. Explicit Quick Picks shelf (highest priority when explicitly labeled)
        for shelf in candidateShelves {
            let headerText = shelfHeaderText(shelf)
            if headerText.contains("quick pick") || headerText.contains("lựa chọn nhanh") {
                let tracks = extractTracks(from: shelf)
                if !tracks.isEmpty {
                    return YTMPlaylistItem.deduplicate(tracks)
                }
            }
        }
        
        // 2. Personalized "Listen again" / "Song mixes" shelf (from signed-in user feed)
        for shelf in candidateShelves {
            let headerText = shelfHeaderText(shelf)
            if listenAgainKeywords.contains(where: { headerText.contains($0) }) {
                let tracks = extractTracks(from: shelf)
                if !tracks.isEmpty {
                    return YTMPlaylistItem.deduplicate(tracks)
                }
            }
        }
        
        // 3. Other algorithmic recommendation shelves
        for shelf in candidateShelves {
            let headerText = shelfHeaderText(shelf)
            if recommendationKeywords.contains(where: { headerText.contains($0) }) {
                let tracks = extractTracks(from: shelf)
                if !tracks.isEmpty {
                    return YTMPlaylistItem.deduplicate(tracks)
                }
            }
        }
        
        // 3. Fallback: First shelf with at least 2 playable songs
        for shelf in candidateShelves {
            let tracks = extractTracks(from: shelf)
            if tracks.count >= 2 {
                return YTMPlaylistItem.deduplicate(tracks)
            }
        }
        
        return []
    }
    
    // MARK: Account Menu & User Profile Parsing
    /// Parses YouTube Music InnerTube `account/account_menu` response to extract the signed-in
    /// Google account's email, display name, avatar URL, and subscription tier.
    public static func parseAccountMenu(_ doc: [String: Any]) -> (email: String, displayName: String, avatarURL: String?, tier: YTMAccountTier)? {
        // 1. Try activeAccountHeaderRenderer
        let headers = collect(doc, key: "activeAccountHeaderRenderer")
        for header in headers {
            var email = text(header["email"]).trimmingCharacters(in: .whitespacesAndNewlines)
            if email.isEmpty {
                let channelHandle = text(header["channelHandle"]).trimmingCharacters(in: .whitespacesAndNewlines)
                if channelHandle.contains("@") {
                    email = channelHandle
                }
            }
            let name = text(header["accountName"]).trimmingCharacters(in: .whitespacesAndNewlines)
            let channelHandle = text(header["channelHandle"]).trimmingCharacters(in: .whitespacesAndNewlines)
            var thumb = thumbnail(header["avatar"]) ?? thumbnail(header["accountPhoto"]) ?? thumbnail(header["thumbnail"])
            if let t = thumb, t.hasPrefix("//") { thumb = "https:\(t)" }
            
            // Check tier
            var tier: YTMAccountTier = .unknown
            if let isSub = header["isSubscriptionUser"] as? Bool, isSub {
                tier = .premium
            }
            let manageTitle = text(header["manageAccountTitle"]).lowercased()
            if manageTitle.contains("premium") {
                tier = .premium
            }
            
            // Scan document for membership indicators
            if tier == .unknown {
                let docStr = String(describing: doc).lowercased()
                if docStr.contains("youtube music premium") || docStr.contains("music premium member") || docStr.contains("thành viên premium") {
                    tier = .premium
                } else if docStr.contains("get music premium") || docStr.contains("mua music premium") {
                    tier = .basic
                }
            }
            
            if !email.isEmpty && email.contains("@") {
                let effectiveName = !name.isEmpty ? name : (email.components(separatedBy: "@").first ?? "Google User")
                return (email: email, displayName: effectiveName, avatarURL: thumb, tier: tier)
            }
            if !name.isEmpty || thumb != nil {
                let fallbackIdentifier = !channelHandle.isEmpty ? channelHandle : (!name.isEmpty ? name : "YouTube Music")
                let effectiveName = !name.isEmpty ? name : fallbackIdentifier
                return (email: fallbackIdentifier, displayName: effectiveName, avatarURL: thumb, tier: tier)
            }
        }
        
        // 2. Fallback: Search all text runs and values for an email address
        var foundEmail: String?
        var foundName: String?
        var foundAvatar: String?
        
        walk(doc) { d in
            if foundEmail == nil {
                for (k, v) in d {
                    if let s = v as? String, s.contains("@"), s.contains(".") {
                        let trimmed = s.trimmingCharacters(in: .whitespacesAndNewlines)
                        if trimmed.range(of: #"^[a-zA-Z0-9._%+-]+@[a-zA-Z0-9.-]+\.[a-zA-Z]{2,}$"#, options: .regularExpression) != nil {
                            foundEmail = trimmed
                            if k.lowercased().contains("name") {
                                foundName = trimmed
                            }
                            break
                        }
                    }
                }
            }
            if foundEmail == nil, let runsList = d["runs"] as? [[String: Any]] {
                for r in runsList {
                    if let s = r["text"] as? String, s.contains("@"), s.contains(".") {
                        let trimmed = s.trimmingCharacters(in: .whitespacesAndNewlines)
                        if trimmed.range(of: #"^[a-zA-Z0-9._%+-]+@[a-zA-Z0-9.-]+\.[a-zA-Z]{2,}$"#, options: .regularExpression) != nil {
                            foundEmail = trimmed
                            break
                        }
                    }
                }
            }
            if foundAvatar == nil, let thumbs = d["thumbnails"] as? [[String: Any]], let url = thumbs.last?["url"] as? String, url.contains("googleusercontent.com") {
                foundAvatar = url
            }
        }
        
        if let email = foundEmail, !email.isEmpty {
            let name = foundName ?? (email.components(separatedBy: "@").first ?? "Google User")
            return (email: email, displayName: name, avatarURL: foundAvatar, tier: .unknown)
        }
        
        return nil
    }

    /// Curated algorithmic starting picks for instant offline playback & guest experience.
    public static var defaultQuickPicks: [YTMPlaylistItem] {
        return [
            YTMPlaylistItem(
                id: "qp_starboy",
                title: "Starboy",
                artist: "The Weeknd ft. Daft Punk",
                duration: "3:50",
                videoId: "34Na4j8AVgA",
                thumbnailURL: "https://i.ytimg.com/vi/34Na4j8AVgA/hqdefault.jpg"
            ),
            YTMPlaylistItem(
                id: "qp_midnight_city",
                title: "Midnight City",
                artist: "M83",
                duration: "4:04",
                videoId: "dX3k_QDnzHE",
                thumbnailURL: "https://i.ytimg.com/vi/dX3k_QDnzHE/hqdefault.jpg"
            ),
            YTMPlaylistItem(
                id: "qp_resonance",
                title: "Resonance",
                artist: "HOME",
                duration: "3:32",
                videoId: "8GW6sLrK40k",
                thumbnailURL: "https://i.ytimg.com/vi/8GW6sLrK40k/hqdefault.jpg"
            ),
            YTMPlaylistItem(
                id: "qp_after_dark",
                title: "After Dark",
                artist: "Mr.Kitty",
                duration: "4:18",
                videoId: "waAlgFq9Xq8",
                thumbnailURL: "https://i.ytimg.com/vi/waAlgFq9Xq8/hqdefault.jpg"
            ),
            YTMPlaylistItem(
                id: "qp_nightcall",
                title: "Nightcall",
                artist: "Kavinsky",
                duration: "4:19",
                videoId: "MV_3Dpw-BRY",
                thumbnailURL: "https://i.ytimg.com/vi/MV_3Dpw-BRY/hqdefault.jpg"
            ),
            YTMPlaylistItem(
                id: "qp_something_about_us",
                title: "Something About Us",
                artist: "Daft Punk",
                duration: "3:52",
                videoId: "em0MknB6wFo",
                thumbnailURL: "https://i.ytimg.com/vi/em0MknB6wFo/hqdefault.jpg"
            ),
            YTMPlaylistItem(
                id: "qp_blinding_lights",
                title: "Blinding Lights",
                artist: "The Weeknd",
                duration: "3:20",
                videoId: "4NRXx6U8ABQ",
                thumbnailURL: "https://i.ytimg.com/vi/4NRXx6U8ABQ/hqdefault.jpg"
            ),
            YTMPlaylistItem(
                id: "qp_get_lucky",
                title: "Get Lucky",
                artist: "Daft Punk ft. Pharrell Williams",
                duration: "4:08",
                videoId: "5NV6Rdv1a3I",
                thumbnailURL: "https://i.ytimg.com/vi/5NV6Rdv1a3I/hqdefault.jpg"
            )
        ]
    }
}
