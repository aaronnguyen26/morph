import Cocoa
import WebKit
import SwiftUI
import Combine
import CryptoKit

public enum YTMRepeatMode: String, Codable, CaseIterable {
    case off
    case all
    case one
    
    public var iconName: String {
        switch self {
        case .off: return "repeat"
        case .all: return "repeat"
        case .one: return "repeat.1"
        }
    }
    
    public var displayTitle: String {
        switch self {
        case .off: return "Repeat Off"
        case .all: return "Repeat All"
        case .one: return "Repeat One"
        }
    }
    
    public var hudTitle: String {
        switch self {
        case .off: return "Repeat Off"
        case .all: return "Loop All"
        case .one: return "Loop 1"
        }
    }
    
    public var next: YTMRepeatMode {
        switch self {
        case .off: return .all
        case .all: return .one
        case .one: return .off
        }
    }
}

/// Represents the subscription tier of a YouTube Music account.
/// Distinguishes between paid ad-free subscribers and free ad-supported accounts.
public enum YTMAccountTier: String, Codable, CaseIterable, Equatable, Sendable {
    case basic = "basic"
    case premium = "premium"
    case unknown = "unknown"
    
    public var isPremium: Bool {
        return self == .premium
    }
    
    public var displayTitle: String {
        switch self {
        case .premium: return "YouTube Music Premium"
        case .basic: return "YouTube Music Free"
        case .unknown: return "Direct Stream"
        }
    }
    
    public var shortTitle: String {
        switch self {
        case .premium: return "Premium"
        case .basic: return "Basic"
        case .unknown: return "Free"
        }
    }
    
    public var badgeTitle: String {
        switch self {
        case .premium: return "PRO"
        case .basic: return "BASIC"
        case .unknown: return "GUEST"
        }
    }
    
    public var hasAds: Bool {
        switch self {
        case .premium: return false
        case .basic: return true
        case .unknown: return true
        }
    }
}

public struct YTMPlaylistItem: Identifiable, Codable, Equatable {
    public var id: String
    public var title: String
    public var artist: String
    public var duration: String
    public var isPlaying: Bool
    /// Real YouTube video id (set for tracks fetched through InnerTube). Enables direct playback.
    public var videoId: String?
    public var thumbnailURL: String?
    
    public var durationSeconds: Int {
        let parts = duration.split(separator: ":").compactMap { Int($0) }
        if parts.count == 2 {
            return parts[0] * 60 + parts[1]
        } else if parts.count == 3 {
            return parts[0] * 3600 + parts[1] * 60 + parts[2]
        }
        return 180
    }
    
    public init(id: String = UUID().uuidString, title: String, artist: String, duration: String = "", isPlaying: Bool = false, videoId: String? = nil, thumbnailURL: String? = nil) {
        self.id = id
        self.title = title
        self.artist = artist
        self.duration = duration
        self.isPlaying = isPlaying
        self.videoId = videoId
        self.thumbnailURL = thumbnailURL
    }
    
    /// Returns the tracks with adjacent duplicates collapsed (same videoId, or same title and matching artist).
    public static func deduplicateAdjacent(_ tracks: [YTMPlaylistItem]) -> [YTMPlaylistItem] {
        var result: [YTMPlaylistItem] = []
        for track in tracks {
            if let last = result.last {
                let sameVideoId = (track.videoId != nil && !track.videoId!.isEmpty && track.videoId == last.videoId)
                let cleanTitle1 = track.title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                let cleanTitle2 = last.title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                let sameTitle = !cleanTitle1.isEmpty && cleanTitle1 == cleanTitle2
                
                let cleanArtist1 = track.artist.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                let cleanArtist2 = last.artist.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                let sameArtist = cleanArtist1 == cleanArtist2 || cleanArtist1.isEmpty || cleanArtist2.isEmpty
                
                if sameVideoId || (sameTitle && sameArtist) {
                    continue
                }
            }
            result.append(track)
        }
        return result
    }
    
    /// Matches artist strings even if names are permuted or contain feat/ft variations
    /// (e.g. "Low G & JustaTee" matches "JustaTee & Low G", "Wren Evans (ft. itsnk)" matches "itsnk & Wren Evans")
    public static func areArtistsMatching(_ a1: String, _ a2: String) -> Bool {
        let clean1 = a1.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let clean2 = a2.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if clean1.isEmpty || clean2.isEmpty || clean1 == clean2 { return true }
        if clean1.contains(clean2) || clean2.contains(clean1) { return true }
        
        let separators = CharacterSet(charactersIn: ",&+•/()[]")
        func extractTokens(_ raw: String) -> Set<String> {
            let sanitized = raw
                .replacingOccurrences(of: "feat.", with: ",")
                .replacingOccurrences(of: "feat", with: ",")
                .replacingOccurrences(of: "ft.", with: ",")
                .replacingOccurrences(of: "ft", with: ",")
                .replacingOccurrences(of: " and ", with: ",")
            let parts = sanitized.components(separatedBy: separators)
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            return Set(parts)
        }
        
        let set1 = extractTokens(clean1)
        let set2 = extractTokens(clean2)
        if !set1.isEmpty && !set2.isEmpty && (set1 == set2 || !set1.isDisjoint(with: set2)) {
            return true
        }
        return false
    }
    
    /// Returns the tracks with ALL duplicate entries eliminated across the entire playlist,
    /// deduplicating by videoId (if available) and normalized title + artist.
    public static func deduplicate(_ tracks: [YTMPlaylistItem]) -> [YTMPlaylistItem] {
        var result: [YTMPlaylistItem] = []
        var videoIdIndex: [String: Int] = [:]
        var titleArtistIndex: [String: Int] = [:]
        var titleOnlyIndex: [String: Int] = [:]
        
        for track in tracks {
            let vid = track.videoId?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let cleanTitle = MediaControllerModel.normalizeTitle(track.title)
            let rawTitle = track.title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let cleanArtist = track.artist.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let titleArtistKey = "\(cleanTitle)|\(cleanArtist)"
            
            var existingIdx: Int?
            
            // 1. Check videoId duplication
            if !vid.isEmpty, let idx = videoIdIndex[vid] {
                existingIdx = idx
            }
            // 2. Check title + artist duplication
            else if !cleanTitle.isEmpty && !cleanArtist.isEmpty, let idx = titleArtistIndex[titleArtistKey] {
                existingIdx = idx
            }
            // 3. Check normalized title duplication if artists match / overlap
            else if !cleanTitle.isEmpty, let idx = titleOnlyIndex[cleanTitle] {
                let existingArtist = result[idx].artist.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                if areArtistsMatching(cleanArtist, existingArtist) {
                    existingIdx = idx
                }
            }
            // 4. Raw title check fallback
            else if !rawTitle.isEmpty, let idx = titleOnlyIndex[rawTitle] {
                let existingArtist = result[idx].artist.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                if areArtistsMatching(cleanArtist, existingArtist) {
                    existingIdx = idx
                }
            }
            
            if let idx = existingIdx {
                // Enrich existing item if new item has richer metadata
                if result[idx].artist.isEmpty && !track.artist.isEmpty {
                    result[idx].artist = track.artist
                }
                if (result[idx].videoId == nil || result[idx].videoId!.isEmpty) && track.videoId != nil {
                    result[idx].videoId = track.videoId
                }
                if result[idx].duration.isEmpty && !track.duration.isEmpty {
                    result[idx].duration = track.duration
                }
                if result[idx].thumbnailURL == nil && track.thumbnailURL != nil {
                    result[idx].thumbnailURL = track.thumbnailURL
                }
                if !result[idx].isPlaying && track.isPlaying {
                    result[idx].isPlaying = true
                }
                continue
            }
            
            let newIdx = result.count
            if !vid.isEmpty {
                videoIdIndex[vid] = newIdx
            }
            if !cleanTitle.isEmpty && !cleanArtist.isEmpty {
                titleArtistIndex[titleArtistKey] = newIdx
            }
            if !cleanTitle.isEmpty {
                titleOnlyIndex[cleanTitle] = newIdx
            }
            if !rawTitle.isEmpty {
                titleOnlyIndex[rawTitle] = newIdx
            }
            result.append(track)
        }
        return result
    }
}

public enum YTMPlaylistKind: String, Codable, Equatable {
    case playlist, artist, album, queue
}

public struct YTMPlaylist: Identifiable, Codable, Equatable {
    public var id: String
    public var title: String
    public var subtitle: String
    public var thumbnailURL: String?
    public var trackCount: Int?
    public var tracks: [YTMPlaylistItem]
    public var browseId: String?
    public var kind: YTMPlaylistKind
    /// Playlist id to pass as `list=` when starting playback (nil for artists → plain radio playback).
    public var playbackListId: String?
    /// Date when the playlist was most recently played or accessed.
    public var lastPlayedDate: Date?
    /// Number of times songs from this playlist have been played.
    public var playCount: Int
    
    enum CodingKeys: String, CodingKey {
        case id, title, subtitle, thumbnailURL, trackCount, tracks, browseId, kind, playbackListId, lastPlayedDate, playCount
    }
    
    public init(
        id: String = UUID().uuidString,
        title: String,
        subtitle: String = "",
        thumbnailURL: String? = nil,
        trackCount: Int? = nil,
        tracks: [YTMPlaylistItem] = [],
        browseId: String? = nil,
        kind: YTMPlaylistKind = .playlist,
        playbackListId: String? = nil,
        lastPlayedDate: Date? = nil,
        playCount: Int = 0
    ) {
        self.id = id
        self.title = title
        self.subtitle = subtitle
        self.thumbnailURL = thumbnailURL
        self.trackCount = trackCount
        self.tracks = tracks
        self.browseId = browseId
        self.kind = kind
        self.playbackListId = playbackListId
        self.lastPlayedDate = lastPlayedDate
        self.playCount = playCount
    }
    
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try c.decode(String.self, forKey: .id)
        self.title = try c.decode(String.self, forKey: .title)
        self.subtitle = (try? c.decode(String.self, forKey: .subtitle)) ?? ""
        self.thumbnailURL = try? c.decode(String.self, forKey: .thumbnailURL)
        self.trackCount = try? c.decode(Int.self, forKey: .trackCount)
        self.tracks = (try? c.decode([YTMPlaylistItem].self, forKey: .tracks)) ?? []
        self.browseId = try? c.decode(String.self, forKey: .browseId)
        self.kind = (try? c.decode(YTMPlaylistKind.self, forKey: .kind)) ?? .playlist
        self.playbackListId = try? c.decode(String.self, forKey: .playbackListId)
        self.lastPlayedDate = try? c.decode(Date.self, forKey: .lastPlayedDate)
        self.playCount = (try? c.decode(Int.self, forKey: .playCount)) ?? 0
    }
}

public struct YTMTrackData: Codable, Equatable {
    public var title: String
    public var artist: String
    public var albumArtURL: String?
    public var isPlaying: Bool
    public var currentTime: Double
    public var duration: Double
    public var volume: Double
    public var isMuted: Bool
    public var isLiked: Bool
    public var isDisliked: Bool
    public var isShuffle: Bool
    public var repeatMode: YTMRepeatMode
    public var queue: [YTMPlaylistItem]
    public var playlists: [YTMPlaylist]
    public var isSignedIn: Bool
    public var userEmail: String?
    public var accountTier: YTMAccountTier
    public var isAdPlaying: Bool
    public var adSuppressedCount: Int
    public var videoId: String?
    
    public init(
        title: String = "",
        artist: String = "",
        albumArtURL: String? = nil,
        isPlaying: Bool = false,
        currentTime: Double = 0,
        duration: Double = 0,
        volume: Double = 1.0,
        isMuted: Bool = false,
        isLiked: Bool = false,
        isDisliked: Bool = false,
        isShuffle: Bool = false,
        repeatMode: YTMRepeatMode = .off,
        queue: [YTMPlaylistItem] = [],
        playlists: [YTMPlaylist] = [],
        isSignedIn: Bool = false,
        userEmail: String? = nil,
        accountTier: YTMAccountTier = .unknown,
        isAdPlaying: Bool = false,
        adSuppressedCount: Int = 0,
        videoId: String? = nil
    ) {
        self.title = title
        self.artist = artist
        self.albumArtURL = albumArtURL
        self.isPlaying = isPlaying
        self.currentTime = currentTime
        self.duration = duration
        self.volume = volume
        self.isMuted = isMuted
        self.isLiked = isLiked
        self.isDisliked = isDisliked
        self.isShuffle = isShuffle
        self.repeatMode = repeatMode
        self.queue = queue
        self.playlists = playlists
        self.isSignedIn = isSignedIn
        self.userEmail = userEmail
        self.accountTier = accountTier
        self.isAdPlaying = isAdPlaying
        self.adSuppressedCount = adSuppressedCount
        self.videoId = videoId
    }
}

// MARK: - Specialized Interactive Authentication WKWebView
public final class MorphAuthWebView: WKWebView {
    public override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        return true
    }
    
    public override var needsPanelToBecomeKey: Bool {
        return true
    }
    
    public override var acceptsFirstResponder: Bool {
        return true
    }
    
    public override func becomeFirstResponder() -> Bool {
        return super.becomeFirstResponder()
    }
    
    public override func mouseDown(with event: NSEvent) {
        NSApp.activate(ignoringOtherApps: true)
        if let window = self.window, !window.isKeyWindow {
            window.makeKeyAndOrderFront(nil)
        }
        self.window?.makeFirstResponder(self)
        super.mouseDown(with: event)
    }
    
    public override func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        return hit ?? self
    }
}

// MARK: - Isolated Authentication Navigation Delegate
final class YTMAuthNavigationDelegate: NSObject, WKNavigationDelegate, WKUIDelegate {
    private weak var engine: YouTubeMusicEngine?
    
    init(engine: YouTubeMusicEngine) {
        self.engine = engine
        super.init()
    }
    
    @MainActor
    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction, decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void) {
        decisionHandler(.allow)
    }
    
    @MainActor
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard let engine = engine else { return }
        
        if let url = webView.url?.absoluteString, url.contains("music.youtube.com") && !url.contains("accounts.google.com") {
            var urlHintEmail: String?
            if let query = webView.url?.query {
                for p in query.components(separatedBy: "&") {
                    let parts = p.components(separatedBy: "=")
                    if parts.count == 2 {
                        let k = parts[0].lowercased()
                        let v = parts[1].removingPercentEncoding ?? parts[1]
                        if (k == "authuser" || k == "email" || k == "login_hint") && v.contains("@") {
                            urlHintEmail = v
                            break
                        }
                    }
                }
            }
            let fetchScript = """
            (async function() {
                try {
                    var cfg = (window.ytcfg && typeof window.ytcfg.get === 'function') ? window.ytcfg : null;
                    var key = cfg ? cfg.get('INNERTUBE_API_KEY') : null;
                    var ctx = cfg ? cfg.get('INNERTUBE_CONTEXT') : null;
                    var accUrl = '/youtubei/v1/account/account_menu?prettyPrint=false' + (key ? ('&key=' + key) : '');
                    var hdrs = {
                        'Content-Type': 'application/json',
                        'X-Origin': 'https://music.youtube.com',
                        'X-Goog-AuthUser': '0',
                        'X-Youtube-Client-Name': String((cfg && cfg.get('INNERTUBE_CONTEXT_CLIENT_NAME')) || 67),
                        'X-Youtube-Client-Version': String((cfg && cfg.get('INNERTUBE_CONTEXT_CLIENT_VERSION')) || '1.20250310.01.00')
                    };
                    if (typeof swiftAuth === 'string' && swiftAuth.length > 0) {
                        hdrs['Authorization'] = swiftAuth;
                    } else if (window.crypto && window.crypto.subtle) {
                        var ts = Math.floor(Date.now() / 1000);
                        var schemes = [
                            ['SAPISID', 'SAPISIDHASH'],
                            ['__Secure-1PAPISID', 'SAPISID1PHASH'],
                            ['__Secure-3PAPISID', 'SAPISID3PHASH']
                        ];
                        var tokens = [];
                        for (var si = 0; si < schemes.length; si++) {
                            var re = new RegExp('(?:^|;\\\\s*)' + schemes[si][0] + '=([^;]+)');
                            var cm = (document.cookie || '').match(re);
                            if (cm) {
                                var dig = await window.crypto.subtle.digest('SHA-1', new TextEncoder().encode(ts + ' ' + cm[1] + ' https://music.youtube.com'));
                                var hex = Array.from(new Uint8Array(dig)).map(function(b) { return b.toString(16).padStart(2, '0'); }).join('');
                                tokens.push(schemes[si][1] + ' ' + ts + '_' + hex);
                            }
                        }
                        if (tokens.length > 0) hdrs['Authorization'] = tokens.join(' ');
                    }
                    var res = await fetch(accUrl, {
                        method: 'POST',
                        headers: hdrs,
                        body: JSON.stringify({ context: ctx || { client: { clientName: 'WEB_REMIX', clientVersion: '1.20250310.01.00' } } }),
                        credentials: 'include'
                    });
                    if (res.ok) { return await res.text(); }
                } catch(e) {}
                return '';
            })();
            """
            Task { @MainActor in
                let cookies = await WKWebsiteDataStore.default().httpCookieStore.allCookies()
                let swiftAuthHeader = YouTubeMusicEngine.buildSAPISIDAuthorizationHeader(from: cookies) ?? ""
                let authNames: Set<String> = ["SAPISID", "__Secure-3PAPISID", "__Secure-1PAPISID", "SID", "__Secure-3PSID"]
                let now = Date()
                let hasValidCookie = cookies.contains { cookie in
                    let domain = cookie.domain.lowercased()
                    guard domain.contains("youtube.com") || domain.contains("google.com") else { return false }
                    guard authNames.contains(cookie.name), !cookie.value.isEmpty else { return false }
                    if let expires = cookie.expiresDate, expires < now { return false }
                    return true
                }
                var parsedEmail: String? = urlHintEmail
                var parsedName: String?
                var parsedAvatar: String?
                var parsedTier: YTMAccountTier = .unknown
                var parsedMenuAccount = false
                if let res = try? await webView.callAsyncJavaScript(fetchScript, arguments: ["swiftAuth": swiftAuthHeader], in: nil, contentWorld: .page),
                   let jsonStr = res as? String, !jsonStr.isEmpty,
                   let data = jsonStr.data(using: .utf8),
                   let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                   let accountInfo = YTMParser.parseAccountMenu(dict) {
                    parsedMenuAccount = true
                    if !accountInfo.email.isEmpty { parsedEmail = accountInfo.email }
                    parsedName = accountInfo.displayName
                    parsedAvatar = accountInfo.avatarURL
                    parsedTier = accountInfo.tier
                }
                if parsedMenuAccount || hasValidCookie {
                    engine.handleAuthCompletionFromSignIn(detectedEmail: parsedEmail, displayName: parsedName, avatarURL: parsedAvatar, tier: parsedTier)
                }
            }
        } else {
            if let window = webView.window {
                NSApp.activate(ignoringOtherApps: true)
                window.makeKeyAndOrderFront(nil)
                window.makeFirstResponder(webView)
            }
        }
    }
    
    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if navigationAction.targetFrame == nil {
            webView.load(navigationAction.request)
        }
        return nil
    }
}

@MainActor
public final class YouTubeMusicEngine: NSObject, ObservableObject, WKScriptMessageHandler, WKNavigationDelegate, WKUIDelegate {
    public static let shared = YouTubeMusicEngine()
    
    @Published public var trackData: YTMTrackData = YTMTrackData()
    @Published public var userPlaylists: [YTMPlaylist] = []
    @Published public var isSignedIn: Bool = false
    @Published public var userEmail: String? = nil
    @Published public var accountTier: YTMAccountTier = .unknown
    @Published public var isAdPlaying: Bool = false
    @Published public var adSuppressedCount: Int = 0
    
    public var isAccountPremium: Bool {
        return accountTier == .premium
    }
    
    public var hasAds: Bool {
        return accountTier.hasAds
    }
    
    public var effectiveUserEmail: String? {
        if let mail = userEmail, !mail.isEmpty { return mail }
        if let mail = activeProfile?.email, !mail.isEmpty { return mail }
        return nil
    }
    @Published public var isEngineLoaded: Bool = false
    @Published public var isPlayerWindowVisible: Bool = false
    @Published public var isAuthSuccessShowing: Bool = false
    @Published public var isWaitingForSignInCompletion: Bool = false
    @Published public var currentURLString: String = "https://music.youtube.com"
    @Published public var connectionState: String = "Connecting..."
    @Published public var canGoBack: Bool = false
    @Published public var canGoForward: Bool = false
    @Published public var isOffline: Bool = false
    @Published public var libraryError: String? = nil
    @Published public var isLoadingLibrary: Bool = false
    private var lastLibrarySync: Date?
    public var lastLibrarySyncTime: Date? { lastLibrarySync }
    
    @Published public var quickPicks: [YTMPlaylistItem] = []
    @Published public var isLoadingQuickPicks: Bool = false
    @Published public var quickPicksError: String? = nil
    private var lastQuickPicksSync: Date?
    
    public let trackEndedPublisher = PassthroughSubject<Void, Never>()
    public private(set) var lastEndedTrackTitle: String = ""
    
    public var lastEvaluatedScript: String?
    public var onEvaluate: ((String) -> Void)?
    
    public func simulateTrackDataUpdate(_ data: YTMTrackData) {
        self.trackData = data
    }
    
    private var _webView: WKWebView?
    public var hasActiveWebView: Bool { _webView != nil }
    public var webView: WKWebView {
        ensureWebView()
    }
    private var playerWindow: NSWindow?
    private var windowDelegate: PlayerWindowDelegate?
    private var resumeRetryWorkItems: [DispatchWorkItem] = []
    private var isResumeRequested: Bool = false
    private var isPlaybackConfirmedInWebKit: Bool = false
    private var pendingTerminationResumeTime: Double? = nil
    private var lastEnsurePlaybackAt: Date = .distantPast
    @Published public var activeProfile: YTMProfile? = nil
    
    private let kHandlerName = "morphYTM"
    private let kYTMURL = "https://music.youtube.com"
    // Modern Desktop Chrome User Agent on macOS to ensure standard browser classification
    private let kCustomUserAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36"
    
    public override init() {
        super.init()
        self.quickPicks = YTMParser.defaultQuickPicks
        self.activeProfile = YTMProfileManager.shared.activeProfile
        if let initialEmail = self.activeProfile?.email, initialEmail.contains("@") {
            self.userEmail = initialEmail
        }
        if let initialTier = self.activeProfile?.accountTier, initialTier != .unknown {
            self.accountTier = initialTier
        }
        let stored = YTMUserOfflineStore.shared.getStoredPlaylists(for: self.userEmail)
        if !stored.isEmpty && !MorphEnvironment.isTestingEnvironment {
            self.userPlaylists = stored
        }
    }
    
    // MARK: - Declarative WebKit Content Blocking (Zero Ad Guarantee)
    public static var compiledAdBlockRuleList: WKContentRuleList?
    public static let adBlockRuleListIdentifier = "MorphYTMAdBlockRulesV2"
    public static let declarativeAdBlockRulesJSON: String = """
    [
        { "trigger": { "url-filter": "googleads" }, "action": { "type": "block" } },
        { "trigger": { "url-filter": "doubleclick" }, "action": { "type": "block" } },
        { "trigger": { "url-filter": "googlesyndication" }, "action": { "type": "block" } },
        { "trigger": { "url-filter": "pagead" }, "action": { "type": "block" } },
        { "trigger": { "url-filter": "/api/stats/ads" }, "action": { "type": "block" } },
        { "trigger": { "url-filter": "/ptracking" }, "action": { "type": "block" } },
        { "trigger": { "url-filter": "adformat=" }, "action": { "type": "block" } },
        { "trigger": { "url-filter": "/get_midroll_info" }, "action": { "type": "block" } },
        { "trigger": { "url-filter": "ad_break" }, "action": { "type": "block" } },
        {
            "trigger": { "url-filter": ".*" },
            "action": {
                "type": "css-display-none",
                "selector": ".ytp-ad-module, .video-ads, ytmusic-mealbar-promo-renderer, ytmusic-upsell-dialog-renderer, .ytp-ad-player-overlay, .ytp-ad-preview-text, .ytp-ad-text, .ytp-ad-skip-button-slot, tp-yt-paper-dialog.ytmusic-upsell-dialog-renderer"
            }
        }
    ]
    """
    
    public func applyDeclarativeAdBlocking(to contentController: WKUserContentController) {
        guard !MorphEnvironment.isTestingEnvironment else { return }
        if let cached = Self.compiledAdBlockRuleList {
            contentController.add(cached)
            return
        }
        
        guard let store = WKContentRuleListStore.default() else { return }
        
        store.lookUpContentRuleList(forIdentifier: Self.adBlockRuleListIdentifier) { [weak contentController] list, error in
            if let list = list {
                Self.compiledAdBlockRuleList = list
                contentController?.add(list)
            } else {
                store.compileContentRuleList(forIdentifier: Self.adBlockRuleListIdentifier, encodedContentRuleList: Self.declarativeAdBlockRulesJSON) { [weak contentController] compiledList, compileError in
                    if let compiledList = compiledList {
                        Self.compiledAdBlockRuleList = compiledList
                        contentController?.add(compiledList)
                    }
                }
            }
        }
    }
    
    @discardableResult
    public func ensureWebView(for profile: YTMProfile? = nil) -> WKWebView {
        if let existing = _webView {
            return existing
        }
        setupWebView(for: profile ?? self.activeProfile)
        return _webView!
    }

    public func setupWebView(for profile: YTMProfile? = nil) {
        if let existing = _webView {
            existing.stopLoading()
            existing.configuration.userContentController.removeScriptMessageHandler(forName: kHandlerName)
            existing.removeFromSuperview()
            _webView = nil
        }
        let contentController = WKUserContentController()
        contentController.add(self, name: kHandlerName)
        
        // 1. Injected at Document Start: Chrome Stealth Fingerprint & Player Ad Neutralizer
        // Satisfies Google Botguard checks on accounts.google.com and strips ads from player responses before execution
        let stealthScript = WKUserScript(
            source: chromeStealthJavaScript,
            injectionTime: .atDocumentStart,
            forMainFrameOnly: false
        )
        contentController.addUserScript(stealthScript)
        
        // 2. Injected at Document End: YouTube Music Player Observers & Event Bridge
        let bridgeScript = WKUserScript(
            source: injectedPlayerObserverJavaScript,
            injectionTime: .atDocumentEnd,
            forMainFrameOnly: false
        )
        contentController.addUserScript(bridgeScript)
        
        // 3. Declarative Content Blocking: Native WebKit-level blocking of ad servers and ad video requests
        applyDeclarativeAdBlocking(to: contentController)
        
        let config = WKWebViewConfiguration()
        config.userContentController = contentController
        
        let target = profile ?? YTMProfileManager.shared.activeProfile
        self.activeProfile = target
        config.websiteDataStore = WKWebsiteDataStore.default() // Persistent cookies across restarts
        config.mediaTypesRequiringUserActionForPlayback = [] // Allow background auto-playback
        config.allowsAirPlayForMediaPlayback = true
        
        // Enable popup window handling required for Google OAuth authorization
        let preferences = WKPreferences()
        preferences.javaScriptCanOpenWindowsAutomatically = true
        config.preferences = preferences
        
        // Initialize web view with standard desktop dimensions
        let rect = NSRect(x: 0, y: 0, width: 1080, height: 720)
        let wv = WKWebView(frame: rect, configuration: config)
        wv.customUserAgent = kCustomUserAgent
        wv.navigationDelegate = self
        wv.uiDelegate = self
        self._webView = wv
        
        // In modern Morph architecture, webView is hosted directly within Morph's active notch panel (attachToHostingView),
        // completely eliminating any ghost/invisible NSWindow on the user's desktop screen.
        // Lazy-load music.youtube.com when Music is opened or playback is requested to avoid idle WebKit energy drain.
    }

    public func ensureHomeLoadedIfNeeded() {
        if self._webView?.url == nil && !MorphEnvironment.isTestingEnvironment {
            loadHome(for: self.activeProfile)
        }
    }
    
    public func switchProfile(to profile: YTMProfile) {
        self.activeProfile = profile
        self.userEmail = profile.email
        if profile.accountTier != .unknown {
            self.accountTier = profile.accountTier
        }
        YTMProfileManager.shared.switchProfile(to: profile.id)
        
        // Load stored library for this profile immediately
        let cached = YTMUserOfflineStore.shared.getStoredPlaylists(for: profile.email)
        self.userPlaylists = cached
        self.quickPicks = []
        self.isLoadingLibrary = cached.isEmpty
        self.isLoadingQuickPicks = true
        
        guard !MorphEnvironment.isTestingEnvironment else { return }
        
        // Sync any cookies from active browser tabs
        syncSessionFromBrowser()
        
        // Load YouTube Music with Google's multi-account authuser parameter
        loadHome(for: profile)
        checkAuthCookies()
        
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 800_000_000)
            guard let self = self else { return }
            self.fetchRealUserPlaylists()
            self.fetchQuickPicks()
        }
    }
    
    public func loadHome(for profile: YTMProfile? = nil) {
        guard !MorphEnvironment.isTestingEnvironment else { return }
        let target = profile ?? self.activeProfile
        let targetEmail = target?.email ?? self.effectiveUserEmail
        var urlStr = kYTMURL
        if let email = targetEmail, !email.isEmpty {
            let encoded = email.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? email
            urlStr = "\(kYTMURL)/?authuser=\(encoded)"
        }
        if let url = URL(string: urlStr) {
            let request = URLRequest(url: url)
            self.webView.load(request)
        }
    }
    
    // MARK: - Isolated Authentication WebKit Engine (Zero-Tampering & Security-Approved)
    public private(set) var authWebView: WKWebView?
    private var authNavigationDelegate: YTMAuthNavigationDelegate?
    
    public var effectiveAuthWebView: WKWebView {
        return authWebView ?? ensureAuthWebView()
    }
    
    @discardableResult
    public func ensureAuthWebView() -> WKWebView {
        if let existing = self.authWebView {
            return existing
        }
        let config = WKWebViewConfiguration()
        // Shared persistent cookie storage with main webView
        config.websiteDataStore = WKWebsiteDataStore.default()
        let prefs = WKPreferences()
        prefs.javaScriptCanOpenWindowsAutomatically = true
        config.preferences = prefs
        // Strictly empty userContentController: no script message handlers, no stealth scripts, no adblockers
        // This ensures `typeof window.webkit` is undefined and prototypes are completely untouched
        config.userContentController = WKUserContentController()
        
        let wv = MorphAuthWebView(frame: NSRect(x: 0, y: 0, width: 480, height: 600), configuration: config)
        // Authentic Desktop Safari User Agent without WebKit or embedded webview flags
        wv.customUserAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.2 Safari/605.1.15"
        let delegate = YTMAuthNavigationDelegate(engine: self)
        self.authNavigationDelegate = delegate
        wv.navigationDelegate = delegate
        wv.uiDelegate = delegate
        self.authWebView = wv
        return wv
    }
    
    @MainActor
    public func handleAuthCompletionFromSignIn(detectedEmail: String? = nil, displayName: String? = nil, avatarURL: String? = nil, tier: YTMAccountTier = .unknown) {
        self.isWaitingForSignInCompletion = false
        self.isAuthSuccessShowing = true
        self.isSignedIn = true
        
        if let email = detectedEmail, !email.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let cleanEmail = email.trimmingCharacters(in: .whitespacesAndNewlines)
            self.userEmail = cleanEmail
            YTMProfileManager.shared.handleDetectedEmail(
                cleanEmail,
                avatarURL: avatarURL,
                displayName: displayName,
                accountTier: tier
            )
            self.activeProfile = YTMProfileManager.shared.activeProfile
            if tier != .unknown {
                self.accountTier = tier
            }
        }
        
        // 1. Immediately reload home on main webView using the newly committed cookies from WKWebsiteDataStore.default()
        self.loadHome(for: self.activeProfile)
        
        // 2. Fetch account info if not already detected, then fetch real user playlists and quick picks
        Task { @MainActor [weak self] in
            guard let self = self else { return }
            if self.userEmail == nil || self.userEmail?.isEmpty == true {
                _ = await self.fetchAccountInfo()
            }
            try? await Task.sleep(nanoseconds: 600_000_000)
            self.fetchRealUserPlaylists()
            self.fetchQuickPicks()
        }
        
        // 3. Trigger haptics
        MorphHaptics.levelChange()
        
        // 4. Cleanly dismiss inline sign-in after user sees the success state
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in
            guard let self = self else { return }
            self.isAuthSuccessShowing = false
            NotificationCenter.default.post(name: Notification.Name("MorphYTMAuthDidComplete"), object: nil)
        }
    }
    
    public func loadGoogleSignInInline(for email: String? = nil) {
        self.isWaitingForSignInCompletion = true
        self.isAuthSuccessShowing = false
        guard !MorphEnvironment.isTestingEnvironment else { return }
        let wv = ensureAuthWebView()
        
        var signInURLString = "https://accounts.google.com/ServiceLogin?service=youtube&continue=https%3A%2F%2Fmusic.youtube.com%2F&prompt=login"
        if let explicitEmail = email?.trimmingCharacters(in: .whitespacesAndNewlines),
           !explicitEmail.isEmpty,
           explicitEmail.contains("@") {
            let encoded = explicitEmail.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? explicitEmail
            signInURLString += "&Email=\(encoded)"
        }
        guard let url = URL(string: signInURLString) else { return }
        
        // Purge accounts.google.com cookies before loading to prevent automated account bypass
        let store = wv.configuration.websiteDataStore.httpCookieStore
        Task { @MainActor in
            let cookies = await store.allCookies()
            for cookie in cookies where cookie.domain.contains("accounts.google.com") {
                await store.deleteCookie(cookie)
            }
            wv.load(URLRequest(url: url))
        }
    }
    
    public func loadGoogleSignIn(for email: String? = nil) {
        loadGoogleSignInInline(for: email)
    }
    
    public func goBack() {
        if let auth = authWebView, auth.canGoBack {
            auth.goBack()
        } else if webView.canGoBack {
            webView.goBack()
        }
    }
    
    public func goForward() {
        if let auth = authWebView, auth.canGoForward {
            auth.goForward()
        } else if webView.canGoForward {
            webView.goForward()
        }
    }
    
    public func reload() {
        if let auth = authWebView {
            auth.reload()
        } else {
            webView.reload()
        }
    }
    
    public func clearCookiesAndCache() {
        signOut()
    }
    
    public func signOut() {
        self.isSignedIn = false
        self.isWaitingForSignInCompletion = false
        self.isAuthSuccessShowing = false
        self.userEmail = nil
        self.activeProfile = nil
        self.accountTier = .unknown
        self.isAdPlaying = false
        self.adSuppressedCount = 0
        self.userPlaylists = []
        self.quickPicks = YTMParser.defaultQuickPicks
        self.trackData = YTMTrackData()
        self.lastLibrarySync = nil
        self.lastQuickPicksSync = nil
        self.libraryError = nil
        self.quickPicksError = nil
        self.authWebView?.load(URLRequest(url: URL(string: "about:blank")!))
        self.authWebView = nil
        self.authNavigationDelegate = nil
        YTMProfileManager.shared.clearAllProfiles()
        
        guard !MorphEnvironment.isTestingEnvironment else {
            return
        }
        
        // Clear local storage, cookies, and JS observer caches before wiping dataStore
        let script = """
        (function() {
            try {
                window._morphAccountMenuJson = null;
                window._morphTargetShuffle = false;
                window._morphTargetRepeatMode = 'off';
                window._morphPreAdMuted = null;
                window._morphWasAdPlaying = false;
                document.cookie.split(";").forEach(function(c) {
                    document.cookie = c.replace(/^ +/, "").replace(/=.*/, "=;expires=" + new Date().toUTCString() + ";path=/;domain=.youtube.com");
                    document.cookie = c.replace(/^ +/, "").replace(/=.*/, "=;expires=" + new Date().toUTCString() + ";path=/");
                });
                localStorage.clear();
                sessionStorage.clear();
            } catch(e) {}
        })();
        """
        if _webView != nil {
            evaluate(script)
        }
        
        let dataStore = WKWebsiteDataStore.default()
        let types = WKWebsiteDataStore.allWebsiteDataTypes()
        let dateFrom = Date(timeIntervalSince1970: 0)
        Task { @MainActor [weak self] in
            let cookies = await dataStore.httpCookieStore.allCookies()
            for cookie in cookies where cookie.domain.contains("youtube.com") || cookie.domain.contains("google.com") {
                await dataStore.httpCookieStore.deleteCookie(cookie)
            }
            await dataStore.removeData(ofTypes: types, modifiedSince: dateFrom)
            guard let self = self, !self.isSignedIn else { return }
            if self._webView != nil {
                self.loadHome()
            }
        }
    }
    
    // MARK: - Script Message Handler
    public func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.name == kHandlerName, let body = message.body as? [String: Any] else { return }
        
        self.parseIncomingPayload(body)
    }
    
    public func parseIncomingPayload(_ body: [String: Any]) {
        let title = (body["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let artist = (body["artist"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let art = body["albumArt"] as? String
        let playing = (body["isPlaying"] as? Bool) ?? false
        let time = (body["currentTime"] as? Double) ?? 0
        let dur = (body["duration"] as? Double) ?? 0
        let vol = (body["volume"] as? Double) ?? 1.0
        let muted = (body["isMuted"] as? Bool) ?? false
        let liked = (body["isLiked"] as? Bool) ?? false
        let disliked = (body["isDisliked"] as? Bool) ?? false
        let shuffle = (body["isShuffle"] as? Bool) ?? false
        let repStr = (body["repeatMode"] as? String) ?? "off"
        let repeatMode = YTMRepeatMode(rawValue: repStr) ?? .off
        let signedIn = (body["isSignedIn"] as? Bool) ?? false
        let isEnded = (body["isEnded"] as? Bool) ?? false
        let rawTier = (body["accountTier"] as? String)?.lowercased() ?? "unknown"
        let detectedTier = YTMAccountTier(rawValue: rawTier) ?? .unknown
        let isAd = (body["isAdPlaying"] as? Bool) ?? false
        let adCount = (body["adSuppressedCount"] as? Int) ?? 0
        let incomingVideoId = (body["videoId"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        
        if isEnded && !isAd {
            self.lastEndedTrackTitle = title
            self.trackEndedPublisher.send()
        }
        
        var parsedQueue: [YTMPlaylistItem] = []
        if let rawQueue = body["queue"] as? [[String: Any]] {
            for (idx, item) in rawQueue.enumerated() {
                let qTitle = (item["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let qArtist = (item["artist"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let qDuration = (item["duration"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let qIsPlaying = (item["isPlaying"] as? Bool) ?? false
                let qId = (item["id"] as? String) ?? "\(idx)"
                let qVideoId = (item["videoId"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
                let qThumb = (item["thumbnailURL"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
                if !qTitle.isEmpty {
                    parsedQueue.append(YTMPlaylistItem(
                        id: qId,
                        title: qTitle,
                        artist: qArtist,
                        duration: qDuration,
                        isPlaying: qIsPlaying,
                        videoId: (qVideoId?.isEmpty == false ? qVideoId : nil),
                        thumbnailURL: (qThumb?.isEmpty == false ? qThumb : nil)
                    ))
                }
            }
            parsedQueue = YTMPlaylistItem.deduplicate(parsedQueue)
            
            // Synchronize current playing song with queue
            if !title.isEmpty && title != "YouTube Music" {
                let normCurrent = MediaControllerModel.normalizeTitle(title)
                let normVid = (incomingVideoId?.isEmpty == false) ? incomingVideoId : nil
                var matchedIdx = -1
                if let vid = normVid {
                    matchedIdx = parsedQueue.firstIndex(where: { $0.videoId == vid }) ?? -1
                }
                if matchedIdx < 0 {
                    for (qIdx, qItem) in parsedQueue.enumerated() {
                        let normItem = MediaControllerModel.normalizeTitle(qItem.title)
                        if normItem == normCurrent || (!normItem.isEmpty && (normCurrent.contains(normItem) || normItem.contains(normCurrent))) {
                            matchedIdx = qIdx
                            break
                        }
                    }
                }
                
                if matchedIdx >= 0 {
                    for i in 0..<parsedQueue.count {
                        parsedQueue[i].isPlaying = (i == matchedIdx && playing)
                    }
                } else if playing {
                    let currentItem = YTMPlaylistItem(
                        id: "current_live_track",
                        title: title,
                        artist: artist,
                        duration: "",
                        isPlaying: true,
                        videoId: normVid,
                        thumbnailURL: art
                    )
                    for i in 0..<parsedQueue.count {
                        parsedQueue[i].isPlaying = false
                    }
                    parsedQueue.insert(currentItem, at: 0)
                }
            } else {
                var seenPlaying = false
                for i in 0..<parsedQueue.count {
                    if parsedQueue[i].isPlaying {
                        if !seenPlaying {
                            seenPlaying = true
                        } else {
                            parsedQueue[i].isPlaying = false
                        }
                    }
                }
            }
        }
        
        var parsedPlaylists: [YTMPlaylist] = []
        if let rawPlaylists = body["playlists"] as? [[String: Any]] {
            for (idx, item) in rawPlaylists.enumerated() {
                let rawId = (item["id"] as? String) ?? ""
                let pBrowse = item["browseId"] as? String
                let pId: String = {
                    if !rawId.isEmpty { return rawId }
                    if let b = pBrowse, !b.isEmpty {
                        if b.hasPrefix("VL") {
                            return String(b.dropFirst(2))
                        } else if let match = b.range(of: "list=([a-zA-Z0-9_-]+)", options: .regularExpression) {
                            return String(b[match]).replacingOccurrences(of: "list=", with: "")
                        }
                        return b
                    }
                    return "\(idx)"
                }()
                let pTitle = (item["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let pSub = (item["subtitle"] as? String) ?? "Playlist"
                let pThumb = item["thumbnailURL"] as? String
                // Strictly require actual user playlist: PL, LM, LL, WL, VL, FL (reject single song radios and albums)
                guard pId.hasPrefix("PL") || pId == "LM" || pId == "LL" || pId == "WL" || pId.hasPrefix("VL") || pId.hasPrefix("FL") else { continue }
                guard !pId.contains("RD") && !pId.contains("MPRE") && !pId.contains("OLAK") else { continue }
                if !pTitle.isEmpty {
                    parsedPlaylists.append(YTMPlaylist(
                        id: pId,
                        title: pTitle,
                        subtitle: pSub,
                        thumbnailURL: pThumb,
                        browseId: pBrowse
                    ))
                }
            }
        }
        if !parsedPlaylists.isEmpty {
            var combined = self.userPlaylists
            for pl in parsedPlaylists {
                if let idx = combined.firstIndex(where: { $0.id == pl.id }) {
                    if combined[idx].tracks.isEmpty && !pl.tracks.isEmpty {
                        combined[idx].tracks = pl.tracks
                    }
                    if combined[idx].thumbnailURL == nil {
                        combined[idx].thumbnailURL = pl.thumbnailURL
                    }
                } else {
                    combined.append(pl)
                }
            }
            self.userPlaylists = combined
            YTMUserOfflineStore.shared.savePlaylists(combined, for: self.userEmail)
        }
        
        if let rawPicks = body["quickPicks"] as? [[String: Any]], !rawPicks.isEmpty {
            var parsedPicks: [YTMPlaylistItem] = []
            for (idx, item) in rawPicks.enumerated() {
                let pTitle = (item["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                guard !pTitle.isEmpty else { continue }
                let pArtist = (item["artist"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let pDuration = (item["duration"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let pVideoId = item["videoId"] as? String
                let pThumb = item["thumbnailURL"] as? String
                let pId = (item["id"] as? String) ?? (pVideoId ?? "qp_\(idx)")
                parsedPicks.append(YTMPlaylistItem(
                    id: pId,
                    title: pTitle,
                    artist: pArtist,
                    duration: pDuration,
                    videoId: pVideoId,
                    thumbnailURL: pThumb
                ))
            }
            if !parsedPicks.isEmpty {
                let deduped = YTMPlaylistItem.deduplicate(parsedPicks)
                // Only publish a new quickPicks array when the content actually changed.
                // The JS payload fires every ~1s; without this guard every poll replaces the
                // entire array, causing SwiftUI to re-render every Quick Picks row (flickering).
                let newIds = deduped.map { $0.videoId ?? $0.id }
                let oldIds = self.quickPicks.map { $0.videoId ?? $0.id }
                if newIds != oldIds {
                    self.quickPicks = deduped
                    self.lastQuickPicksSync = Date()
                }
            }
        }
        
        let previousSignedIn = self.isSignedIn
        if signedIn {
            self.isSignedIn = true
        } else if !self.currentURLString.contains("accounts.google.com") && !self.isWaitingForSignInCompletion && !(MorphEnvironment.isTestingEnvironment && self.isSignedIn) {
            self.isSignedIn = false
        }
        
        let extractedEmail = (body["userEmail"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let extractedAvatarURL = (body["userAvatarURL"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let extractedDisplayName = (body["userDisplayName"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        
        if let email = extractedEmail, !email.isEmpty {
            self.userEmail = email
            YTMProfileManager.shared.handleDetectedEmail(
                email,
                avatarURL: (extractedAvatarURL?.isEmpty == false ? extractedAvatarURL : nil),
                displayName: (extractedDisplayName?.isEmpty == false ? extractedDisplayName : nil),
                accountTier: detectedTier
            )
            self.activeProfile = YTMProfileManager.shared.activeProfile
        } else if self.isSignedIn && ((extractedAvatarURL?.isEmpty == false) || (extractedDisplayName?.isEmpty == false)) {
            YTMProfileManager.shared.handleDetectedProfileMetadata(
                displayName: (extractedDisplayName?.isEmpty == false ? extractedDisplayName : nil),
                avatarURL: (extractedAvatarURL?.isEmpty == false ? extractedAvatarURL : nil),
                accountTier: detectedTier
            )
            self.activeProfile = YTMProfileManager.shared.activeProfile
        } else if !self.isSignedIn {
            self.userEmail = nil
        }
        
        if detectedTier != .unknown {
            self.accountTier = detectedTier
            if let prof = self.activeProfile {
                YTMProfileManager.shared.updateProfileTier(id: prof.id, tier: detectedTier)
                self.activeProfile = YTMProfileManager.shared.activeProfile
            }
        }
        self.isAdPlaying = isAd
        self.adSuppressedCount = adCount
        
        let safeTitle: String
        let safeArtist: String
        let safeArt: String?
        let safeTime: Double
        let safeDuration: Double
        let safeVideoId: String?
        if isAd {
            let hasPriorTrack = !self.trackData.title.isEmpty && self.trackData.title != "YouTube Music"
            safeTitle = !title.isEmpty ? title : (hasPriorTrack ? self.trackData.title : "YouTube Music")
            safeArtist = !artist.isEmpty ? artist : (hasPriorTrack ? self.trackData.artist : "Ready to play")
            safeArt = art ?? (hasPriorTrack ? self.trackData.albumArtURL : nil)
            safeTime = hasPriorTrack ? self.trackData.currentTime : 0
            safeDuration = hasPriorTrack ? self.trackData.duration : 0
            safeVideoId = (incomingVideoId?.isEmpty == false) ? incomingVideoId : (hasPriorTrack ? self.trackData.videoId : nil)
        } else {
            safeTitle = title.isEmpty ? "YouTube Music" : title
            safeArtist = artist.isEmpty ? "Ready to play" : artist
            safeArt = art
            safeTime = time.isFinite ? max(0, time) : 0
            safeDuration = dur.isFinite ? max(0, dur) : 0
            safeVideoId = (incomingVideoId?.isEmpty ?? true) ? nil : incomingVideoId
        }
        
        self.trackData = YTMTrackData(
            title: safeTitle,
            artist: safeArtist,
            albumArtURL: safeArt,
            isPlaying: playing,
            currentTime: safeTime,
            duration: safeDuration,
            volume: vol,
            isMuted: muted,
            isLiked: liked,
            isDisliked: disliked,
            isShuffle: shuffle,
            repeatMode: repeatMode,
            queue: parsedQueue,
            playlists: parsedPlaylists.isEmpty ? self.userPlaylists : parsedPlaylists,
            isSignedIn: self.isSignedIn,
            userEmail: self.userEmail,
            accountTier: self.accountTier,
            isAdPlaying: self.isAdPlaying,
            adSuppressedCount: self.adSuppressedCount,
            videoId: safeVideoId
        )
        if playing {
            self.isResumeRequested = false
            self.isPlaybackConfirmedInWebKit = true
        } else {
            self.isPlaybackConfirmedInWebKit = false
        }
        
        // Auto-sync playlists and quick picks immediately when transitioning from not signed in to signed in
        if self.isSignedIn && !previousSignedIn {
            self.lastLibrarySync = nil
            self.lastQuickPicksSync = nil
            self.libraryError = nil
            Task { @MainActor [weak self] in
                await self?.fetchAuthenticatedAccountProfile()
            }
            fetchRealUserPlaylists()
            fetchQuickPicks()
            
            // If the user was signing in via Morph's dedicated window, show Morph success UI before dismissing
            if self.isWaitingForSignInCompletion || (self.isPlayerWindowVisible && self.currentURLString.contains("music.youtube.com")) {
                self.triggerAuthSuccessAnimation()
            }
        }
        
        if !title.isEmpty && title != "YouTube Music" {
            self.connectionState = "Connected • Direct WebKit"
        }
    }
    
    /// Checks WebKit's persistent cookie store for valid YouTube / Google session cookies
    /// (`SAPISID`, `__Secure-3PAPISID`, `SID`, `__Secure-3PSID`) so `isSignedIn` transitions immediately upon login.
    public func checkAuthCookies(completion: (@MainActor @Sendable (Bool) -> Void)? = nil) {
        guard !MorphEnvironment.isTestingEnvironment else {
            completion?(self.isSignedIn)
            return
        }
        WKWebsiteDataStore.default().httpCookieStore.getAllCookies { [weak self] cookies in
            let authNames: Set<String> = ["SAPISID", "__Secure-3PAPISID", "__Secure-1PAPISID", "SID", "__Secure-3PSID"]
            let now = Date()
            let hasValidAuthCookie = cookies.contains { cookie in
                let domain = cookie.domain.lowercased()
                guard domain.contains("youtube.com") || domain.contains("google.com") else { return false }
                guard authNames.contains(cookie.name), !cookie.value.isEmpty else { return false }
                if let expires = cookie.expiresDate, expires < now { return false }
                return true
            }
            Task { @MainActor [weak self] in
                guard let self = self else { return }
                if hasValidAuthCookie && !self.currentURLString.contains("accounts.google.com/ServiceLogin") {
                    let prev = self.isSignedIn
                    self.isSignedIn = true
                    let needsProfileSync = (self.activeProfile == nil || self.activeProfile?.avatarURL == nil || self.userEmail == nil || self.userEmail?.contains("@") == false)
                    if !prev || needsProfileSync {
                        Task { @MainActor [weak self] in
                            _ = await self?.fetchAccountInfo()
                        }
                    }
                    if !prev {
                        self.lastLibrarySync = nil
                        self.lastQuickPicksSync = nil
                        self.libraryError = nil
                        self.fetchRealUserPlaylists()
                        self.fetchQuickPicks()
                    }
                }
                completion?(self.isSignedIn)
            }
        }
    }
    
    // MARK: - WKNavigationDelegate
    public func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        updateNavigationState()
    }
    
    public func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        self.isEngineLoaded = true
        updateNavigationState()
        self.connectionState = "YouTube Music Loaded"
        injectPeriodicObserver()
        self.isOffline = false
        
        // Inspect and flush persistent auth cookies
        checkAuthCookies { [weak self] signedIn in
            guard let self = self else { return }
            if signedIn && (self.isWaitingForSignInCompletion || (self.isPlayerWindowVisible && self.currentURLString.contains("music.youtube.com"))) {
                self.triggerAuthSuccessAnimation()
            }
        }
        
        // Auto-detect if user just returned from Google Sign-In or arrived at YouTube Music
        if let url = webView.url?.absoluteString {
            if url.contains("music.youtube.com") {
                // Force an immediate DOM state scrape so Morph UI updates without waiting
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
                    self?.evaluate("if (typeof window.morphSendUpdate === 'function') window.morphSendUpdate(true);")
                }
                // If watch URL was loaded directly or a play was requested before page finished loading, start playback once Polymer mounts
                if url.contains("/watch") || self.isResumeRequested {
                    let resumeAt = self.pendingTerminationResumeTime
                    self.pendingTerminationResumeTime = nil
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
                        guard let self = self else { return }
                        if let resumeAt = resumeAt, resumeAt > 1.0 {
                            self.seek(to: resumeAt)
                        }
                        if url.contains("/watch") || self.isResumeRequested {
                            self.play()
                        }
                    }
                }
                // Automatically fetch real library playlists and personalized quick picks
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.9) { [weak self] in
                    guard let self = self else { return }
                    self.evaluate("if (typeof window.morphSendUpdate === 'function') window.morphSendUpdate(true);")
                    if self.isSignedIn && (self.activeProfile == nil || self.activeProfile?.avatarURL == nil || self.userEmail == nil || self.userEmail?.contains("@") == false) {
                        Task { @MainActor [weak self] in
                            _ = await self?.fetchAccountInfo()
                        }
                    }
                    if self.userPlaylists.isEmpty || Date().timeIntervalSince(self.lastLibrarySync ?? .distantPast) > 300 {
                        self.fetchRealUserPlaylists()
                    }
                    if self.quickPicks.isEmpty || self.quickPicks == YTMParser.defaultQuickPicks || Date().timeIntervalSince(self.lastQuickPicksSync ?? .distantPast) > 300 {
                        self.fetchQuickPicks()
                    }
                }
            }
        }
    }
    
    public func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        updateNavigationState()
        let nsError = error as NSError
        if nsError.domain == NSURLErrorDomain && (nsError.code == NSURLErrorNotConnectedToInternet || nsError.code == NSURLErrorCannotFindHost || nsError.code == NSURLErrorNetworkConnectionLost) {
            self.isOffline = true
            self.connectionState = "Offline: No internet connection"
        } else {
        self.connectionState = Self.friendlyErrorMessage(error)
        }
    }
    
    public func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        updateNavigationState()
        let nsError = error as NSError
        if nsError.domain == NSURLErrorDomain && (nsError.code == NSURLErrorNotConnectedToInternet || nsError.code == NSURLErrorCannotFindHost || nsError.code == NSURLErrorNetworkConnectionLost) {
            self.isOffline = true
            self.connectionState = "Offline: No internet connection"
        } else {
            self.connectionState = Self.friendlyErrorMessage(error)
        }
    }
    
    public func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction, decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void) {
        updateNavigationState()
        decisionHandler(.allow)
    }
    
    private func updateNavigationState() {
        self.canGoBack = webView.canGoBack
        self.canGoForward = webView.canGoForward
        if let url = webView.url?.absoluteString {
            self.currentURLString = url
        }
    }

    public func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        let shouldResume = isResumeRequested || trackData.isPlaying
        let activeVid = trackData.videoId?.trimmingCharacters(in: .whitespacesAndNewlines)
        let savedTime = trackData.currentTime
        isPlaybackConfirmedInWebKit = false
        if let vid = activeVid, !vid.isEmpty,
           let url = URL(string: "https://music.youtube.com/watch?v=\(vid)") {
            if shouldResume {
                isResumeRequested = true
                if savedTime.isFinite && savedTime > 1.0 {
                    pendingTerminationResumeTime = savedTime
                }
            }
            webView.load(URLRequest(url: url))
            if shouldResume {
                scheduleResumeRetries()
            }
        } else if webView.url != nil {
            if shouldResume {
                isResumeRequested = true
                if savedTime.isFinite && savedTime > 1.0 {
                    pendingTerminationResumeTime = savedTime
                }
            }
            webView.reload()
            if shouldResume {
                scheduleResumeRetries()
            }
        } else {
            loadHome(for: self.activeProfile)
        }
    }
    
    // MARK: - WKUIDelegate (Handles Google Sign-in Popups & Window Open)
    public func webView(
        _ webView: WKWebView,
        createWebViewWith configuration: WKWebViewConfiguration,
        for navigationAction: WKNavigationAction,
        windowFeatures: WKWindowFeatures
    ) -> WKWebView? {
        // When Google Sign-in or YouTube opens a popup or target=_blank, load it directly in this webview
        if navigationAction.targetFrame == nil || !navigationAction.targetFrame!.isMainFrame {
            webView.load(navigationAction.request)
        }
        return nil
    }
    
    public func webViewDidClose(_ webView: WKWebView) {
        // If a Google sign-in popup calls window.close() upon auth completion, navigate back to YouTube Music home
        if let url = webView.url?.absoluteString, url.contains("accounts.google.com") {
            loadHome()
        }
    }
    
    // MARK: - Direct Playback Commands
    private func cancelResumeRetries() {
        for item in resumeRetryWorkItems {
            item.cancel()
        }
        resumeRetryWorkItems.removeAll()
    }
    
    private func scheduleResumeRetries() {
        cancelResumeRetries()
        isResumeRequested = true
        guard !MorphEnvironment.isTestingEnvironment else { return }
        for delay in [0.12, 0.40, 0.90, 1.80, 2.80, 3.60] {
            let workItem = DispatchWorkItem { [weak self] in
                Task { @MainActor [weak self] in
                    guard let self = self, self.isResumeRequested, !self.isPlaybackConfirmedInWebKit else { return }
                    self.ensurePlaybackAndSync()
                }
            }
            resumeRetryWorkItems.append(workItem)
            DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: workItem)
        }
    }
    
    public func ensurePlaybackAndSync() {
        ensurePlayback()
        evaluate("if (typeof window.morphSendUpdate === 'function') { window.morphSendUpdate(true); }")
    }
    
    public func play() {
        ensureHomeLoadedIfNeeded()
        isResumeRequested = true
        isPlaybackConfirmedInWebKit = false
        trackData.isPlaying = true
        let script = """
        (function() {
            window._morphUserPaused = false;
            window._morphPauseLockoutUntil = 0;
            window._morphResumeLockoutUntil = Date.now() + 1400;
            if (typeof dismissModalsAndEnableAutoplay === 'function') {
                dismissModalsAndEnableAutoplay();
            }
            if (typeof window._morphResumeAudioContexts === 'function') {
                window._morphResumeAudioContexts();
            }
            var p = document.getElementById('movie_player') || document.querySelector('#movie_player');
            if (p && typeof p.playVideo === 'function') {
                try {
                    p.playVideo();
                } catch(e) {}
            }
            var v = (typeof window._morphGetActiveVideo === 'function') ? window._morphGetActiveVideo() : (document.querySelector('#movie_player video, .html5-video-player video') || document.querySelector('video'));
            if (v && (v.paused || v.ended)) {
                if (!window._morphWasAdPlaying) {
                    var wasMuted = v.muted;
                    window._morphIntendedPreUnlockMuted = wasMuted;
                    window._morphAutoplayUnlocking = true;
                    var playPromise = v.play();
                    if (playPromise !== undefined) {
                        playPromise.then(function() {
                            window._morphAutoplayUnlocking = false;
                        }).catch(function() {
                            // WebKit autoplay rejection: unlock via muted autoplay then restore mute state
                            v.muted = true;
                            v.play().then(function() {
                                setTimeout(function() {
                                    if (!window._morphWasAdPlaying) {
                                        v.muted = wasMuted;
                                    }
                                    window._morphAutoplayUnlocking = false;
                                }, 150);
                            }).catch(function(){
                                window._morphAutoplayUnlocking = false;
                            });
                        });
                    } else {
                        window._morphAutoplayUnlocking = false;
                    }
                } else {
                    var adPr = v.play();
                    if (adPr && typeof adPr.catch === 'function') { adPr.catch(function(){}); }
                }
            }
            // Only click player-bar play button if playback genuinely did not start and the control says Play (never click a Pause button)
            var isActuallyPlaying = (v && !v.paused && !v.ended) || (p && typeof p.getPlayerState === 'function' && p.getPlayerState() === 1);
            if (!isActuallyPlaying) {
                var btn = document.querySelector('ytmusic-player-bar #play-pause-button') ||
                          document.querySelector('#play-pause-button') ||
                          document.querySelector('ytmusic-player-bar tp-yt-paper-icon-button#play-pause-button') ||
                          document.querySelector('ytmusic-player-bar [aria-label*="Play" i]') ||
                          document.querySelector('ytmusic-player-bar [aria-label*="Phát" i]');
                if (btn) {
                    var innerBtn = btn.querySelector('button, #button') || btn;
                    var label = (btn.getAttribute('aria-label') || btn.getAttribute('title') || innerBtn.getAttribute('aria-label') || innerBtn.getAttribute('title') || '').toLowerCase();
                    var saysPause = label.indexOf('pause') !== -1 || label.indexOf('tạm dừng') !== -1 || label.indexOf('stop') !== -1;
                    var saysPlay = label.indexOf('play') !== -1 || label.indexOf('phát') !== -1 || label.indexOf('resume') !== -1;
                    if (saysPlay && !saysPause) {
                        (innerBtn || btn).click();
                    }
                }
            }
            // If neither has started, start the first playable item / supermix on page
            if ((!p || typeof p.playVideo !== 'function') && (!v || !v.src)) {
                var firstPlay = document.querySelector('ytmusic-responsive-list-item-renderer #play-button, ytmusic-two-row-item-renderer #play-button, ytmusic-play-button-renderer #button, #play-button');
                if (firstPlay) {
                    firstPlay.click();
                }
            }
            if (typeof window._morphStartTransitionWatchdog === 'function') {
                window._morphStartTransitionWatchdog();
            } else if (typeof startTransitionWatchdog === 'function') {
                startTransitionWatchdog();
            }
            if (navigator.mediaSession) {
                navigator.mediaSession.playbackState = 'playing';
            }
            if (typeof window.morphSendUpdate === 'function') {
                window.morphSendUpdate(true);
                setTimeout(function() { window.morphSendUpdate(true); }, 50);
            }
        })();
        """
        evaluate(script)
        scheduleResumeRetries()
        if !MorphEnvironment.isTestingEnvironment,
           let vid = trackData.videoId?.trimmingCharacters(in: .whitespacesAndNewlines),
           !vid.isEmpty {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) { [weak self] in
                guard let self = self, self.isResumeRequested, !self.isPlaybackConfirmedInWebKit else { return }
                if let currentVid = self.trackData.videoId, currentVid == vid {
                    self.play(videoId: vid, listId: nil)
                }
            }
        }
    }
    
    public func pause() {
        isResumeRequested = false
        isPlaybackConfirmedInWebKit = false
        cancelResumeRetries()
        trackData.isPlaying = false
        let script = """
        (function() {
            window._morphUserPaused = true;
            window._morphResumeLockoutUntil = 0;
            window._morphPauseLockoutUntil = Date.now() + 1400;
            _morphTransitionPending = false;
            _morphWasPlayingBeforeTransition = false;
            if (typeof _morphTransitionTimer !== 'undefined' && _morphTransitionTimer) {
                clearTimeout(_morphTransitionTimer);
                _morphTransitionTimer = null;
            }
            var p = document.getElementById('movie_player') || document.querySelector('#movie_player');
            if (p && typeof p.pauseVideo === 'function') {
                try {
                    p.pauseVideo();
                } catch(e) {}
            }
            var videos = document.querySelectorAll('video, audio');
            for (var i = 0; i < videos.length; i++) {
                try {
                    if (!videos[i].paused) {
                        videos[i].pause();
                    }
                } catch(e) {}
            }
            if (navigator.mediaSession) {
                navigator.mediaSession.playbackState = 'paused';
            }
            if (typeof window.morphSendUpdate === 'function') {
                window.morphSendUpdate(true);
            }
        })();
        """
        evaluate(script)
        if #available(macOS 11.3, *) {
            webView.pauseAllMediaPlayback()
        }
    }
    
    public func stop() {
        isResumeRequested = false
        isPlaybackConfirmedInWebKit = false
        cancelResumeRetries()
        trackData.isPlaying = false
        trackData.currentTime = 0
        let script = """
        (function() {
            window._morphUserPaused = true;
            window._morphResumeLockoutUntil = 0;
            window._morphPauseLockoutUntil = Date.now() + 1400;
            _morphTransitionPending = false;
            _morphWasPlayingBeforeTransition = false;
            if (typeof _morphTransitionTimer !== 'undefined' && _morphTransitionTimer) {
                clearTimeout(_morphTransitionTimer);
                _morphTransitionTimer = null;
            }
            var p = document.getElementById('movie_player') || document.querySelector('#movie_player');
            if (p && typeof p.stopVideo === 'function') {
                try { p.stopVideo(); } catch(e) {}
            }
            var videos = document.querySelectorAll('video, audio');
            for (var i = 0; i < videos.length; i++) {
                try {
                    videos[i].pause();
                    videos[i].currentTime = 0;
                } catch(e) {}
            }
            if (navigator.mediaSession) {
                navigator.mediaSession.playbackState = 'none';
            }
            if (typeof window.morphSendUpdate === 'function') {
                setTimeout(function() { window.morphSendUpdate(true); }, 50);
            }
        })();
        """
        evaluate(script)
        if #available(macOS 11.3, *) {
            webView.pauseAllMediaPlayback()
        }
    }
    
    public func togglePlay() {
        if trackData.isPlaying {
            pause()
        } else {
            play()
        }
    }
    
    public func ensurePlayback() {
        let now = Date()
        if !MorphEnvironment.isTestingEnvironment && now.timeIntervalSince(lastEnsurePlaybackAt) < 0.05 {
            return
        }
        lastEnsurePlaybackAt = now
        let script = """
        (function() {
            if (window._morphUserPaused) return;
            try {
                if (typeof window._morphResumeAudioContexts === 'function') {
                    window._morphResumeAudioContexts();
                }
                if (typeof dismissModalsAndEnableAutoplay === 'function') {
                    dismissModalsAndEnableAutoplay();
                }
                if (typeof ensureActivePlayback === 'function') {
                    ensureActivePlayback();
                }
                var p = document.getElementById('movie_player') || document.querySelector('#movie_player');
                var v = (typeof window._morphGetActiveVideo === 'function') ? window._morphGetActiveVideo() : (document.querySelector('#movie_player video, .html5-video-player video') || document.querySelector('video'));
                var pState = (p && typeof p.getPlayerState === 'function') ? p.getPlayerState() : -1;
                if (p && typeof p.getPlayerState === 'function') {
                    if (pState === 1 || pState === 3) {
                        if (pState === 1 && v && !v.paused && !v.ended) {
                            window._morphBufferingSince = 0;
                            return;
                        }
                        if (pState === 3) {
                            var nowBuf = Date.now();
                            if (!window._morphBufferingSince) {
                                window._morphBufferingSince = nowBuf;
                                return;
                            }
                            if (nowBuf - window._morphBufferingSince < 4500) {
                                return;
                            }
                            // Buffering stalled >= 4.5s: nudge player to recover stream
                            window._morphBufferingSince = nowBuf;
                            if (v && isFinite(v.currentTime) && typeof p.seekTo === 'function') {
                                try { p.seekTo(v.currentTime, true); } catch(eSeekBuf) {}
                            }
                            if (typeof p.playVideo === 'function') {
                                try { p.playVideo(); } catch(ePlayBuf) {}
                            }
                        }
                    } else {
                        window._morphBufferingSince = 0;
                    }
                    if ((pState === -1 || pState === 2 || pState === 5) && typeof p.playVideo === 'function') {
                        p.playVideo();
                    }
                }
                if (v && v.paused && !v.ended && pState !== 1) {
                    if (!window._morphWasAdPlaying) {
                        var wasMuted = v.muted;
                        window._morphIntendedPreUnlockMuted = wasMuted;
                        window._morphAutoplayUnlocking = true;
                        var promise = v.play();
                        if (promise !== undefined) {
                            promise.then(function() {
                                window._morphAutoplayUnlocking = false;
                            }).catch(function() {
                                v.muted = true;
                                v.play().then(function() {
                                    setTimeout(function() {
                                        if (!window._morphWasAdPlaying) {
                                            v.muted = wasMuted;
                                        }
                                        window._morphAutoplayUnlocking = false;
                                    }, 100);
                                }).catch(function(){
                                    window._morphAutoplayUnlocking = false;
                                });
                            });
                        } else {
                            window._morphAutoplayUnlocking = false;
                        }
                    } else {
                        var adPr2 = v.play();
                        if (adPr2 && typeof adPr2.catch === 'function') { adPr2.catch(function(){}); }
                    }
                }
            } catch(e) {}
        })();
        """
        evaluate(script)
    }
    
    public func nextTrack() {
        self.trackData.currentTime = 0.0
        let script = """
        (function() {
            try {
                window._morphPlaySeq = (window._morphPlaySeq || 0) + 1;
                var vReset = (typeof window._morphGetActiveVideo === 'function') ? window._morphGetActiveVideo() : document.querySelector('video');
                if (vReset) { vReset._morphEndedNotified = false; }
                if (window._morphEndedFallbackTimer) {
                    clearTimeout(window._morphEndedFallbackTimer);
                    window._morphEndedFallbackTimer = null;
                }
                // 1. Dismiss any "Still watching" popups
                var confirmButtons = document.querySelectorAll(
                    'ytmusic-you-there-renderer #confirm-button, ' +
                    'tp-yt-paper-dialog #confirm-button, ' +
                    'yt-confirm-dialog-renderer #confirm-button, ' +
                    '.ytmusic-you-there-renderer button, ' +
                    'ytmusic-dialog-renderer button'
                );
                for (var i = 0; i < confirmButtons.length; i++) {
                    var cb = confirmButtons[i];
                    if (cb && (cb.offsetParent !== null || cb.offsetWidth > 0)) {
                        cb.click();
                    }
                }

                // 2. Primary: Click Next Button on player bar (click once, no duplicate dispatch)
                var btn = document.querySelector('ytmusic-player-bar .next-button') || 
                          document.querySelector('#left-controls .next-button') || 
                          document.querySelector('.next-button.ytmusic-player-bar') ||
                          document.querySelector('tp-yt-paper-icon-button.next-button') ||
                          document.querySelector('.next-button') ||
                          document.querySelector('ytmusic-player-bar [aria-label*="Next" i]') ||
                          document.querySelector('ytmusic-player-bar [aria-label*="tiếp" i]');
                var advanced = false;
                if (btn && !(btn.disabled || btn.getAttribute('aria-disabled') === 'true')) {
                    var inner = btn.querySelector('button, #button');
                    (inner || btn).click();
                    advanced = true;
                }

                // 3. Fallback 1: DOM Queue item fallback
                if (!advanced) {
                    var queueItems = document.querySelectorAll('ytmusic-player-queue-item');
                    if (queueItems && queueItems.length > 1) {
                        for (var qi = 0; qi < queueItems.length - 1; qi++) {
                            var item = queueItems[qi];
                            if (item.hasAttribute('selected') || item.classList.contains('selected') || item.getAttribute('play-state') === 'playing') {
                                var nextItem = queueItems[qi + 1];
                                var playTarget = nextItem.querySelector('#play-button, .play-button, ytmusic-play-button-renderer') || nextItem;
                                var innerTarget = playTarget.querySelector('button, #button');
                                (innerTarget || playTarget).click();
                                advanced = true;
                                break;
                            }
                        }
                    }
                }

                // 4. Fallback 2: Player API
                if (!advanced) {
                    var p = document.getElementById('movie_player') || document.querySelector('#movie_player');
                    if (p && typeof p.nextVideo === 'function') {
                        try {
                            p.nextVideo();
                            advanced = true;
                        } catch(e) {}
                    }
                }

                // 5. Fallback 3: Native Shift+N KeyboardEvent (single target dispatch)
                if (!advanced) {
                    var shiftN = new KeyboardEvent('keydown', {
                        key: 'N',
                        code: 'KeyN',
                        keyCode: 78,
                        which: 78,
                        shiftKey: true,
                        bubbles: true,
                        cancelable: true
                    });
                    var targetEl = document.querySelector('ytmusic-player-bar') || document;
                    targetEl.dispatchEvent(shiftN);
                }

                // 6. Ensure active video playback only if player is not already playing/buffering
                var pNext = document.getElementById('movie_player') || document.querySelector('#movie_player');
                var nextState = (pNext && typeof pNext.getPlayerState === 'function') ? pNext.getPlayerState() : -1;
                var v = (typeof window._morphGetActiveVideo === 'function') ? window._morphGetActiveVideo() : document.querySelector('video');
                if (v && v.paused && !v.ended && nextState !== 1 && nextState !== 3 && !window._morphWasAdPlaying) {
                    var wasMuted = v.muted;
                    window._morphIntendedPreUnlockMuted = wasMuted;
                    window._morphAutoplayUnlocking = true;
                    var playPromise = v.play();
                    if (playPromise !== undefined) {
                        playPromise.then(function() {
                            window._morphAutoplayUnlocking = false;
                        }).catch(function() {
                            v.muted = true;
                            v.play().then(function() {
                                setTimeout(function() {
                                    if (!window._morphWasAdPlaying) {
                                        v.muted = wasMuted;
                                    }
                                    window._morphAutoplayUnlocking = false;
                                }, 150);
                            }).catch(function(){
                                window._morphAutoplayUnlocking = false;
                            });
                        });
                    } else {
                        window._morphAutoplayUnlocking = false;
                    }
                }
            } catch(e) {}
            if (typeof window.morphSendUpdate === 'function') {
                setTimeout(function() { window.morphSendUpdate(true); }, 80);
            }
        })();
        """
        evaluate(script)
    }
    
    public func previousTrack(forcePreviousTrack: Bool = false) {
        let script = """
        (function() {
            try {
                window._morphPlaySeq = (window._morphPlaySeq || 0) + 1;
                var vReset = (typeof window._morphGetActiveVideo === 'function') ? window._morphGetActiveVideo() : document.querySelector('video');
                if (vReset) { vReset._morphEndedNotified = false; }
                if (window._morphEndedFallbackTimer) {
                    clearTimeout(window._morphEndedFallbackTimer);
                    window._morphEndedFallbackTimer = null;
                }
                var force = \(forcePreviousTrack ? "true" : "false");
                var p = document.getElementById('movie_player') || document.querySelector('#movie_player');
                var hasNativePrev = false;
                if (p && typeof p.getPlaylist === 'function' && typeof p.getPlaylistIndex === 'function') {
                    var pl = p.getPlaylist();
                    var plIdx = p.getPlaylistIndex();
                    if (Array.isArray(pl) && pl.length > 1 && plIdx > 0) {
                        hasNativePrev = true;
                    }
                }
                if (force && hasNativePrev && p && typeof p.previousVideo === 'function') {
                    p.previousVideo();
                    if (typeof window._morphStartTransitionWatchdog === 'function') {
                        window._morphStartTransitionWatchdog();
                    }
                    if (typeof window.morphSendUpdate === 'function') {
                        setTimeout(function() { window.morphSendUpdate(true); }, 80);
                    }
                    return;
                }
                // 1. Primary: Click Previous Button on player bar
                var btn = document.querySelector('ytmusic-player-bar .previous-button') || 
                          document.querySelector('#left-controls .previous-button') || 
                          document.querySelector('.previous-button.ytmusic-player-bar') ||
                          document.querySelector('tp-yt-paper-icon-button.previous-button') ||
                          document.querySelector('.previous-button') ||
                          document.querySelector('ytmusic-player-bar [aria-label*="Previous" i]') ||
                          document.querySelector('ytmusic-player-bar [aria-label*="trước" i]');
                var clicked = false;
                if (btn && !(btn.disabled || btn.getAttribute('aria-disabled') === 'true')) {
                    var innerBtn = btn.querySelector('button, #button');
                    (innerBtn || btn).click();
                    clicked = true;
                }

                // 2. Fallback 1: DOM Queue item fallback
                if (!clicked) {
                    var queueItems = document.querySelectorAll('ytmusic-player-queue-item');
                    if (queueItems && queueItems.length > 1) {
                        for (var qi = 1; qi < queueItems.length; qi++) {
                            var item = queueItems[qi];
                            if (item.hasAttribute('selected') || item.classList.contains('selected') || item.getAttribute('play-state') === 'playing') {
                                var prevItem = queueItems[qi - 1];
                                var playTarget = prevItem.querySelector('#play-button, .play-button, ytmusic-play-button-renderer') || prevItem;
                                var innerTarget = playTarget.querySelector('button, #button');
                                (innerTarget || playTarget).click();
                                clicked = true;
                                break;
                            }
                        }
                    }
                }

                // 3. Fallback 2: Player API
                if (!clicked && p && typeof p.previousVideo === 'function') {
                    try {
                        p.previousVideo();
                        clicked = true;
                    } catch(e) {}
                }

                // 4. Fallback 3: Native Shift+P KeyboardEvent
                if (!clicked) {
                    var shiftP = new KeyboardEvent('keydown', {
                        key: 'P',
                        code: 'KeyP',
                        keyCode: 80,
                        which: 80,
                        shiftKey: true,
                        bubbles: true,
                        cancelable: true
                    });
                    var targetEl = document.querySelector('ytmusic-player-bar') || document;
                    targetEl.dispatchEvent(shiftP);
                }

                // 5. Ensure video playback
                var v = (typeof window._morphGetActiveVideo === 'function') ? window._morphGetActiveVideo() : document.querySelector('video');
                if (v && v.paused && !window._morphWasAdPlaying) {
                    var wasMuted = v.muted;
                    window._morphIntendedPreUnlockMuted = wasMuted;
                    window._morphAutoplayUnlocking = true;
                    var prevPromise = v.play();
                    if (prevPromise !== undefined) {
                        prevPromise.then(function() {
                            window._morphAutoplayUnlocking = false;
                        }).catch(function() {
                            v.muted = true;
                            v.play().then(function() {
                                setTimeout(function() {
                                    if (!window._morphWasAdPlaying) {
                                        v.muted = wasMuted;
                                    }
                                    window._morphAutoplayUnlocking = false;
                                }, 150);
                            }).catch(function(){
                                window._morphAutoplayUnlocking = false;
                            });
                        });
                    } else {
                        window._morphAutoplayUnlocking = false;
                    }
                }
            } catch(e) {}
            if (typeof window.morphSendUpdate === 'function') {
                setTimeout(function() { window.morphSendUpdate(true); }, 350);
            }
        })();
        """
        evaluate(script)
    }
    
    public func seek(to seconds: Double) {
        let clampedSeconds = seconds.isFinite ? max(0, seconds) : 0
        let script = """
        (function() {
            var target = \(clampedSeconds);
            if (!isFinite(target) || target < 0) target = 0;
            var p = document.getElementById('movie_player') || document.querySelector('#movie_player');
            var v = (typeof window._morphGetActiveVideo === 'function') ? window._morphGetActiveVideo() : document.querySelector('video');
            var knownDur = 0;
            if (p && typeof p.getDuration === 'function') {
                var pd = p.getDuration();
                if (isFinite(pd) && pd > 0) knownDur = pd;
            }
            if (knownDur <= 0 && v && isFinite(v.duration) && v.duration > 0) {
                knownDur = v.duration;
            }
            if (knownDur > 0 && target > knownDur) {
                target = knownDur;
            }
            window._morphPendingSeek = { target: target, ts: Date.now() };
            if (p && typeof p.seekTo === 'function') {
                try { p.seekTo(target, true); } catch(e) {}
            } else if (v) {
                try {
                    v.currentTime = target;
                    v.dispatchEvent(new Event('seeking'));
                    v.dispatchEvent(new Event('seeked'));
                } catch(e) {}
            }
            if (typeof window.morphSendUpdate === 'function') {
                window.morphSendUpdate(true);
                setTimeout(function() { window.morphSendUpdate(true); }, 120);
            }
        })();
        """
        evaluate(script)
    }
    
    public func setVolume(_ volume: Double) {
        let clamped = max(0, min(1, volume))
        self.trackData.volume = clamped
        let script = """
        (function() {
            var vol = \(clamped);
            var p = document.getElementById('movie_player') || document.querySelector('#movie_player');
            if (p && typeof p.setVolume === 'function') {
                p.setVolume(Math.round(vol * 100));
                if (!window._morphWasAdPlaying && vol > 0 && typeof p.unMute === 'function') {
                    p.unMute();
                }
            }
            var v = (typeof window._morphGetActiveVideo === 'function') ? window._morphGetActiveVideo() : document.querySelector('video');
            if (v) {
                v.volume = vol;
                if (window._morphWasAdPlaying) {
                    window._morphPreAdMuted = (vol <= 0);
                } else if (v.muted && vol > 0) {
                    v.muted = false;
                }
            }
            if (typeof window.morphSendUpdate === 'function') {
                window.morphSendUpdate(true);
            }
        })();
        """
        evaluate(script)
    }
    
    public func toggleMute() {
        let script = """
        (function() {
            var p = document.getElementById('movie_player') || document.querySelector('#movie_player');
            var v = (typeof window._morphGetActiveVideo === 'function') ? window._morphGetActiveVideo() : document.querySelector('video');
            var nextMuted = false;
            if (window._morphWasAdPlaying) {
                nextMuted = !(window._morphPreAdMuted === true);
                window._morphPreAdMuted = nextMuted;
                if (p) {
                    if (nextMuted && typeof p.mute === 'function') { p.mute(); }
                    else if (!nextMuted && typeof p.unMute === 'function') { p.unMute(); }
                }
                if (v) { v.muted = true; }
            } else {
                if (p && typeof p.isMuted === 'function') {
                    nextMuted = !p.isMuted();
                    if (nextMuted && typeof p.mute === 'function') { p.mute(); }
                    else if (!nextMuted && typeof p.unMute === 'function') { p.unMute(); }
                } else if (v) {
                    nextMuted = !v.muted;
                }
                if (v) {
                    v.muted = nextMuted;
                }
            }
            if (typeof window.morphSendUpdate === 'function') {
                window.morphSendUpdate(true);
            }
        })();
        """
        evaluate(script)
    }
    
    public func setMuted(_ muted: Bool) {
        self.trackData.isMuted = muted
        let script = """
        (function() {
            var shouldMute = \(muted);
            var p = document.getElementById('movie_player') || document.querySelector('#movie_player');
            if (p) {
                if (shouldMute && typeof p.mute === 'function') {
                    p.mute();
                } else if (!shouldMute && !window._morphWasAdPlaying && typeof p.unMute === 'function') {
                    p.unMute();
                }
            }
            var v = (typeof window._morphGetActiveVideo === 'function') ? window._morphGetActiveVideo() : document.querySelector('video');
            if (v) {
                if (window._morphWasAdPlaying) {
                    window._morphPreAdMuted = shouldMute;
                    v.muted = true;
                } else {
                    v.muted = shouldMute;
                }
            }
            if (typeof window.morphSendUpdate === 'function') {
                window.morphSendUpdate(true);
            }
        })();
        """
        evaluate(script)
    }
    
    public func setShuffle(_ enable: Bool) {
        trackData.isShuffle = enable
        let script = """
        (function() {
            window._morphTargetShuffle = \(enable);
            window._morphShuffleLockoutUntil = Date.now() + 2500;
            var btn = document.querySelector('ytmusic-player-bar .shuffle') || 
                      document.querySelector('#right-controls .shuffle') || 
                      document.querySelector('.shuffle.ytmusic-player-bar') ||
                      document.querySelector('tp-yt-paper-icon-button.shuffle') ||
                      document.querySelector('ytmusic-player-bar [aria-label*="Shuffle" i]') ||
                      document.querySelector('ytmusic-player-bar [aria-label*="xáo trộn" i]');
            if (btn && !(btn.disabled || btn.getAttribute('aria-disabled') === 'true')) {
                var inner = btn.querySelector('button, #button') || (btn.shadowRoot && btn.shadowRoot.querySelector('button, #button')) || btn;
                var sTitle = (btn.getAttribute('title') || btn.getAttribute('aria-label') || inner.getAttribute('aria-label') || '').toLowerCase();
                var explicitOff = /\\b(turn\\s+on\\s+shuffle|shuffle\\s+off)\\b/i.test(sTitle) || sTitle.indexOf('bật') !== -1;
                var explicitOn = !explicitOff && (/\\b(turn\\s+off\\s+shuffle|shuffle\\s+(is\\s+)?on)\\b/i.test(sTitle) || sTitle.indexOf('tắt') !== -1);
                var currentPressed = btn.getAttribute('aria-pressed') === 'true' || 
                                     inner.getAttribute('aria-pressed') === 'true' || 
                                     btn.classList.contains('active') ||
                                     explicitOn;
                var target = \(enable);
                if (currentPressed !== target) {
                    (inner || btn).click();
                }
            }
            if (typeof window.morphSendUpdate === 'function') {
                setTimeout(function() { window.morphSendUpdate(true); }, 200);
            }
        })();
        """
        evaluate(script)
    }

    public func toggleShuffle() {
        setShuffle(!trackData.isShuffle)
    }
    
    public func setRepeatMode(_ mode: YTMRepeatMode) {
        trackData.repeatMode = mode
        let script = """
        (function() {
            var target = '\(mode.rawValue)';
            window._morphTargetRepeatMode = '\(mode.rawValue)';
            window._morphRepeatLockoutUntil = Date.now() + 3000;
            window._morphUserSetRepeatMode = true;
            var vRep = document.querySelector('video');
            if (vRep) { vRep.loop = (target === 'one'); }
            var repeatBtn = document.querySelector('ytmusic-player-bar .repeat') || 
                            document.querySelector('#right-controls .repeat') || 
                            document.querySelector('.repeat.ytmusic-player-bar') ||
                            document.querySelector('tp-yt-paper-icon-button.repeat') ||
                            document.querySelector('ytmusic-player-bar [aria-label*="Repeat" i]') ||
                            document.querySelector('ytmusic-player-bar [aria-label*="lặp lại" i]');
            var isBtnEnabled = repeatBtn && !(repeatBtn.disabled || repeatBtn.getAttribute('aria-disabled') === 'true');
            var neededClicks = 0;
            if (isBtnEnabled) {
                var inner = repeatBtn.querySelector('button, #button') || (repeatBtn.shadowRoot && repeatBtn.shadowRoot.querySelector('button, #button')) || repeatBtn;
                function currentYTMMode() {
                    var rText = ((repeatBtn.getAttribute('aria-label') || '') + ' ' + 
                                 (repeatBtn.getAttribute('title') || '') + ' ' + 
                                 (inner.getAttribute('aria-label') || '') + ' ' + 
                                 (inner.getAttribute('title') || '') + ' ' + 
                                 (repeatBtn.innerText || '')).toLowerCase();
                    var rPressed = repeatBtn.getAttribute('aria-pressed') === 'true' || 
                                   inner.getAttribute('aria-pressed') === 'true' ||
                                   repeatBtn.classList.contains('active');
                    if ((/\\brepeat\\s*(one|1)\\b/i.test(rText) || /\\b(one|1)\\b/i.test(rText) || rText.indexOf('một') !== -1) && !/\\bnone\\b/i.test(rText)) {
                        return 'one';
                    } else if (/\\ball\\b/i.test(rText) || rText.indexOf('tất cả') !== -1 || (rPressed && !/\\b(off|none)\\b/i.test(rText))) {
                        return 'all';
                    } else {
                        return 'off';
                    }
                }
                var cur = currentYTMMode();
                if (cur !== target) {
                    if (cur === 'off') {
                        neededClicks = (target === 'all' ? 1 : 2);
                    } else if (cur === 'all') {
                        neededClicks = (target === 'one' ? 1 : 2);
                    } else if (cur === 'one') {
                        neededClicks = (target === 'off' ? 1 : 2);
                    }
                }
                for (var c = 0; c < neededClicks; c++) {
                    (function(delay) {
                        setTimeout(function() {
                            (inner || repeatBtn).click();
                        }, delay);
                    })(c * 150);
                }
            }
            if (typeof window.morphSendUpdate === 'function') {
                setTimeout(function() { window.morphSendUpdate(true); }, (neededClicks * 150) + 150);
            }
        })();
        """
        evaluate(script)
    }
    
    public func toggleRepeat() {
        let nextMode = trackData.repeatMode.next
        setRepeatMode(nextMode)
    }
    
    public func toggleLike() {
        let script = """
        (function() {
            var likeScope = document.querySelector('ytmusic-player-bar ytmusic-like-button-renderer') ||
                            document.querySelector('ytmusic-like-button-renderer');
            var btn = null;
            if (likeScope) {
                btn = likeScope.querySelector('#button-shape-like button') ||
                      likeScope.querySelector('#button-shape-like') ||
                      likeScope.querySelector('#like-button button') ||
                      likeScope.querySelector('#like-button') ||
                      likeScope.querySelector('.like button') ||
                      likeScope.querySelector('.like');
                if (!btn) {
                    var btns = likeScope.querySelectorAll('button');
                    for (var i = 0; i < btns.length; i++) {
                        var lbl = (btns[i].getAttribute('aria-label') || '').toLowerCase();
                        if (lbl && lbl.indexOf('dislike') === -1 && lbl.indexOf('không thích') === -1 &&
                            (/\\blike\\b|\\bunlike\\b|remove like|thích/i.test(lbl))) {
                            btn = btns[i];
                            break;
                        }
                    }
                }
            }
            if (!btn) {
                btn = document.querySelector('#like-button-renderer yt-icon-button.like button, #like-button-renderer yt-icon-button.like');
            }
            if (btn) {
                var target = (btn.tagName && btn.tagName.toLowerCase() === 'button') ? btn : (btn.querySelector('button, #button') || btn);
                target.click();
            }
            if (typeof window.morphSendUpdate === 'function') {
                setTimeout(function() { window.morphSendUpdate(true); }, 250);
            }
        })();
        """
        evaluate(script)
    }
    
    public func toggleDislike() {
        let script = """
        (function() {
            var likeScope = document.querySelector('ytmusic-player-bar ytmusic-like-button-renderer') ||
                            document.querySelector('ytmusic-like-button-renderer');
            var btn = null;
            if (likeScope) {
                btn = likeScope.querySelector('#button-shape-dislike button') ||
                      likeScope.querySelector('#button-shape-dislike') ||
                      likeScope.querySelector('#dislike-button button') ||
                      likeScope.querySelector('#dislike-button') ||
                      likeScope.querySelector('.dislike button') ||
                      likeScope.querySelector('.dislike');
                if (!btn) {
                    var btns = likeScope.querySelectorAll('button');
                    for (var i = 0; i < btns.length; i++) {
                        var lbl = (btns[i].getAttribute('aria-label') || '').toLowerCase();
                        if (lbl && (/dislike|không thích|remove dislike/i.test(lbl))) {
                            btn = btns[i];
                            break;
                        }
                    }
                }
            }
            if (!btn) {
                btn = document.querySelector('#like-button-renderer yt-icon-button.dislike button, #like-button-renderer yt-icon-button.dislike');
            }
            if (btn) {
                var target = (btn.tagName && btn.tagName.toLowerCase() === 'button') ? btn : (btn.querySelector('button, #button') || btn);
                target.click();
            }
            if (typeof window.morphSendUpdate === 'function') {
                setTimeout(function() { window.morphSendUpdate(true); }, 250);
            }
        })();
        """
        evaluate(script)
    }
    
    public func playQueueIndex(_ index: Int, videoId: String? = nil, title: String? = nil, artist: String? = nil) {
        ensureHomeLoadedIfNeeded()
        isResumeRequested = true
        isPlaybackConfirmedInWebKit = false
        let cleanVid = videoId?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let vid = cleanVid, !vid.isEmpty,
           !(webView.url?.host?.hasSuffix("music.youtube.com") ?? false),
           !MorphEnvironment.isTestingEnvironment,
           let url = URL(string: "https://music.youtube.com/watch?v=\(vid)") {
            webView.load(URLRequest(url: url))
            scheduleResumeRetries()
            return
        }
        let vidArg = cleanVid.map { "'\($0.replacingOccurrences(of: "'", with: "\\'"))'" } ?? "null"
        let titleArg = title.map { "'\($0.replacingOccurrences(of: "'", with: "\\'"))'" } ?? "null"
        let artistArg = artist.map { "'\($0.replacingOccurrences(of: "'", with: "\\'"))'" } ?? "null"
        
        let script = """
        (function() {
            window._morphPlaySeq = (window._morphPlaySeq || 0) + 1;
            var mySeq = window._morphPlaySeq;
            var vReset = (typeof window._morphGetActiveVideo === 'function') ? window._morphGetActiveVideo() : document.querySelector('video');
            if (vReset) { vReset._morphEndedNotified = false; }
            window._morphUserPaused = false;
            window._morphPauseLockoutUntil = 0;
            window._morphResumeLockoutUntil = Date.now() + 2500;
            if (window._morphEndedFallbackTimer) {
                clearTimeout(window._morphEndedFallbackTimer);
                window._morphEndedFallbackTimer = null;
            }
            var targetIdx = \(index);
            var targetVid = \(vidArg);
            var targetTitle = \(titleArg);
            var targetArtist = \(artistArg);
            
            var p = document.getElementById('movie_player') || document.querySelector('#movie_player');
            var played = false;
            
            // 0. Fast Path: if targetVid matches YouTube Music's pre-buffered next or previous track,
            // use native nextVideo()/previousVideo() so MSE plays immediately with minimal silence.
            if (targetVid && p && typeof p.getPlaylist === 'function' && typeof p.getPlaylistIndex === 'function') {
                try {
                    var nPl = p.getPlaylist();
                    var nIdx = p.getPlaylistIndex();
                    if (Array.isArray(nPl) && nIdx >= 0) {
                        if (nIdx + 1 < nPl.length && nPl[nIdx + 1] === targetVid && typeof p.nextVideo === 'function') {
                            p.nextVideo();
                            played = true;
                        } else if (nIdx - 1 >= 0 && nPl[nIdx - 1] === targetVid && typeof p.previousVideo === 'function') {
                            p.previousVideo();
                            played = true;
                        }
                    }
                } catch(eFast) {}
            }
            
            // 1. Prefer DOM Queue Item matching by videoId, then title, then index (single click)
            var items = !played ? document.querySelectorAll('ytmusic-player-queue-item, ytmusic-player-queue #contents ytmusic-player-queue-item') : null;
            if (items && items.length > 0) {
                var targetItem = null;
                if (targetVid) {
                    for (var vIdx = 0; vIdx < items.length; vIdx++) {
                        var vIt = items[vIdx];
                        var itemVid = (vIt.data && vIt.data.playlistItemData && vIt.data.playlistItemData.videoId) ? vIt.data.playlistItemData.videoId : '';
                        if (!itemVid) {
                            var vLink = vIt.querySelector('a[href*="watch?v="], a[href*="v="]');
                            if (vLink) {
                                var vm = (vLink.getAttribute('href') || '').match(/[?&]v=([a-zA-Z0-9_-]{11})/);
                                if (vm) itemVid = vm[1];
                            }
                        }
                        if (itemVid === targetVid) {
                            targetItem = vIt;
                            break;
                        }
                    }
                }
                if (!targetItem && targetTitle) {
                    function cleanTitle(s) {
                        return (s || '').replace(/\\((?:official\\s+(?:music\\s+|lyric\\s+)?video|official\\s+audio|visualizer|lyrics?|audio)\\)|\\[(?:official\\s+(?:music\\s+|lyric\\s+)?video|official\\s+audio|visualizer|lyrics?|audio)\\]/gi, '').trim().toLowerCase();
                    }
                    var normTarget = cleanTitle(targetTitle);
                    for (var i = 0; i < items.length; i++) {
                        var it = items[i];
                        var tEl = it.querySelector('.song-title') || it.querySelector('.title') || it.querySelector('yt-formatted-string.song-title');
                        var itTitle = cleanTitle(tEl ? (tEl.innerText || tEl.textContent || '') : '');
                        if (itTitle && normTarget && (itTitle === normTarget || itTitle.indexOf(normTarget) !== -1 || normTarget.indexOf(itTitle) !== -1)) {
                            targetItem = it;
                            break;
                        }
                    }
                }
                if (!targetItem && !targetVid && !targetTitle && targetIdx >= 0 && targetIdx < items.length) {
                    targetItem = items[targetIdx];
                }
                if (targetItem) {
                    var playBtn = targetItem.querySelector('#play-button, .play-button, ytmusic-play-button-renderer') || targetItem;
                    var inner = playBtn.querySelector('button, #button');
                    (inner || playBtn).click();
                    played = true;
                    if (p && typeof p.loadVideoById === 'function') {
                        setTimeout(function() {
                            if (window._morphPlaySeq !== mySeq || window._morphUserPaused) return;
                            try {
                                var vd = (typeof p.getVideoData === 'function') ? p.getVideoData() : null;
                                var curVid = vd && vd.video_id ? vd.video_id : '';
                                var vChk = (typeof window._morphGetActiveVideo === 'function') ? window._morphGetActiveVideo() : document.querySelector('video');
                                var st = (typeof p.getPlayerState === 'function') ? p.getPlayerState() : -1;
                                if (targetVid) {
                                    if (curVid !== targetVid && st !== 1 && st !== 3) {
                                        p.loadVideoById(targetVid);
                                        if (typeof p.playVideo === 'function') { p.playVideo(); }
                                    }
                                } else if ((vChk && (vChk.ended || vChk.paused)) && st !== 1 && st !== 3) {
                                    if (typeof p.playVideoAt === 'function' && targetIdx >= 0) {
                                        try { p.playVideoAt(targetIdx); } catch(ep) {}
                                    }
                                    if (typeof p.playVideo === 'function') { try { p.playVideo(); } catch(ep2) {} }
                                    if (vChk && vChk.paused && !vChk.ended) {
                                        try { var prQ = vChk.play(); if (prQ && prQ.catch) { prQ.catch(function(){}); } } catch(ep3) {}
                                    }
                                }
                            } catch(ev) {}
                        }, 450);
                    }
                }
            }
            
            // 2. Fallback: movie_player API loadVideoById (preferred when targetVid is known) or playVideoAt
            if (!played && p) {
                if (targetVid && typeof p.loadVideoById === 'function') {
                    try {
                        p.loadVideoById(targetVid);
                        if (typeof p.playVideo === 'function') { p.playVideo(); }
                        played = true;
                    } catch(e2) {}
                }
                if (!played && typeof p.playVideoAt === 'function' && targetIdx >= 0) {
                    try {
                        p.playVideoAt(\(index));
                        played = true;
                    } catch(e) {}
                }
            }
            if (!played && targetVid) {
                try {
                    var watchPath = '/watch?v=' + encodeURIComponent(targetVid);
                    var appEl = document.querySelector('ytmusic-app');
                    if (appEl && typeof appEl.navigate === 'function') {
                        appEl.navigate({ watchEndpoint: { videoId: targetVid } });
                        played = true;
                    } else {
                        var link = document.createElement('a');
                        link.className = 'yt-simple-endpoint';
                        link.href = watchPath;
                        if (appEl) {
                            appEl.appendChild(link);
                        } else {
                            document.body.appendChild(link);
                        }
                        link.click();
                        link.remove();
                        played = true;
                    }
                } catch(eNav) {
                    window.location.assign('https://music.youtube.com/watch?v=' + encodeURIComponent(targetVid));
                }
            }
            
            // 3. WebKit Autoplay Unblocker & Watchdog Kickoff (only if not already playing or buffering)
            var pPost = document.getElementById('movie_player') || document.querySelector('#movie_player');
            var pPostState = (pPost && typeof pPost.getPlayerState === 'function') ? pPost.getPlayerState() : -1;
            var v = (typeof window._morphGetActiveVideo === 'function') ? window._morphGetActiveVideo() : document.querySelector('video');
            if (v && v.paused && !v.ended && pPostState !== 1 && pPostState !== 3 && !window._morphWasAdPlaying) {
                var wasMuted = v.muted;
                window._morphIntendedPreUnlockMuted = wasMuted;
                window._morphAutoplayUnlocking = true;
                var promise = v.play();
                if (promise !== undefined) {
                    promise.then(function() {
                        window._morphAutoplayUnlocking = false;
                    }).catch(function() {
                        v.muted = true;
                        v.play().then(function() {
                            setTimeout(function() {
                                if (!window._morphWasAdPlaying) {
                                    v.muted = wasMuted;
                                }
                                window._morphAutoplayUnlocking = false;
                            }, 150);
                        }).catch(function(){
                            window._morphAutoplayUnlocking = false;
                        });
                    });
                } else {
                    window._morphAutoplayUnlocking = false;
                }
            }
            if (typeof window._morphStartTransitionWatchdog === 'function') {
                window._morphStartTransitionWatchdog();
            } else if (typeof startTransitionWatchdog === 'function') {
                startTransitionWatchdog();
            }
            if (typeof window.morphSendUpdate === 'function') {
                setTimeout(function() { window.morphSendUpdate(true); }, 80);
            }
        })();
        """
        evaluate(script)
        scheduleResumeRetries()
        if !MorphEnvironment.isTestingEnvironment,
           let vid = trackData.videoId?.trimmingCharacters(in: .whitespacesAndNewlines),
           !vid.isEmpty {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) { [weak self] in
                guard let self = self, self.isResumeRequested, !self.isPlaybackConfirmedInWebKit else { return }
                if let currentVid = self.trackData.videoId, currentVid == vid {
                    self.play(videoId: vid, listId: nil)
                }
            }
        }
    }
    
    // MARK: - Account Information & Single-Profile Sync
    @discardableResult
    public func fetchAccountInfo() async -> (email: String, displayName: String, avatarURL: String?, tier: YTMAccountTier)? {
        // 1. Query InnerTube account/account_menu using authenticated session
        do {
            let doc = try await publicInnerTube("account/account_menu", body: [:])
            if var info = YTMParser.parseAccountMenu(doc) {
                if info.avatarURL == nil || info.avatarURL?.isEmpty == true,
                   let domInfo = await scrapeAccountInfoFromDOM() {
                    info = (
                        email: info.email.isEmpty ? domInfo.email : info.email,
                        displayName: info.displayName.isEmpty ? domInfo.displayName : info.displayName,
                        avatarURL: domInfo.avatarURL ?? info.avatarURL,
                        tier: info.tier != .unknown ? info.tier : domInfo.tier
                    )
                }
                applyAccountInfo(info)
                return info
            }
        } catch {
            print("[Morph YTM] account/account_menu failed: \(error.localizedDescription)")
        }
        
        // 2. Scrape from DOM if webView is active
        if let info = await scrapeAccountInfoFromDOM() {
            applyAccountInfo(info)
            return info
        }
        
        return nil
    }
    
    public func applyAccountInfo(_ info: (email: String, displayName: String, avatarURL: String?, tier: YTMAccountTier)) {
        let cleanEmail = info.email.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanEmail.isEmpty || !info.displayName.isEmpty || info.avatarURL != nil else { return }
        if cleanEmail.contains("@") {
            self.userEmail = cleanEmail
        }
        self.isSignedIn = true
        if info.tier != .unknown {
            self.accountTier = info.tier
        }
        if !cleanEmail.isEmpty && cleanEmail.contains("@") {
            YTMProfileManager.shared.handleDetectedEmail(
                cleanEmail,
                avatarURL: info.avatarURL,
                displayName: info.displayName,
                accountTier: info.tier
            )
        } else {
            YTMProfileManager.shared.handleDetectedProfileMetadata(
                displayName: info.displayName.isEmpty ? cleanEmail : info.displayName,
                avatarURL: info.avatarURL,
                accountTier: info.tier
            )
        }
        self.activeProfile = YTMProfileManager.shared.activeProfile
    }
    
    public func scrapeAccountInfoFromDOM() async -> (email: String, displayName: String, avatarURL: String?, tier: YTMAccountTier)? {
        guard let wv = self._webView else { return nil }
        return await withCheckedContinuation { continuation in
            let js = """
            (function() {
                var email = '';
                var name = '';
                var avatar = '';
                var tier = 'unknown';
                try {
                    if (window.ytcfg && typeof window.ytcfg.get === 'function') {
                        var em = window.ytcfg.get('USER_EMAIL');
                        if (em && typeof em === 'string' && em.indexOf('@') !== -1) email = em.trim();
                        var nm = window.ytcfg.get('USER_NAME');
                        if (nm && typeof nm === 'string') name = nm.trim();
                        var ctx = window.ytcfg.get('INNERTUBE_CONTEXT');
                        if (!email && ctx && ctx.user && ctx.user.email) email = ctx.user.email.trim();
                        if (ctx && ctx.user && (ctx.user.isSubscriptionUser === true || ctx.user.hasActiveSubscription === true)) tier = 'premium';
                        if (tier === 'unknown' && (window.ytcfg.get('USER_IS_PREMIUM') === true || window.ytcfg.get('IS_PREMIUM') === true)) tier = 'premium';
                    }
                    if (!email) {
                        var m = window.location.href.match(/[?&]authuser=([^&]+)/);
                        if (m) {
                            var dec = decodeURIComponent(m[1]).trim();
                            if (dec.indexOf('@') !== -1) email = dec;
                        }
                    }
                    var avatarBtn = document.querySelector('button#avatar-btn, img#avatar-btn, tp-yt-paper-icon-button#avatar-btn, ytmusic-settings-button, button[aria-label*="@"]');
                    if (avatarBtn) {
                        var aria = avatarBtn.getAttribute('aria-label') || avatarBtn.getAttribute('alt') || avatarBtn.getAttribute('title') || '';
                        if (!email) {
                            var emMatch = aria.match(/([a-zA-Z0-9._%+-]+@[a-zA-Z0-9.-]+\\.[a-zA-Z]{2,})/);
                            if (emMatch) email = emMatch[1];
                        }
                        if (!name) {
                            var nMatch = aria.match(/(?:Account:\\s*|Profile:\\s*)([^(\\n]+)/i);
                            if (nMatch) name = nMatch[1].trim();
                        }
                    }
                    var avatarImg = document.querySelector('button#avatar-btn img, #avatar-btn img, img#avatar-btn, yt-img-shadow#avatar img, ytmusic-settings-button img, yt-icon-button#avatar-btn img');
                    if (avatarImg && avatarImg.src && (avatarImg.src.indexOf('http') === 0 || avatarImg.src.indexOf('//') === 0)) {
                        avatar = avatarImg.src.indexOf('//') === 0 ? ('https:' + avatarImg.src) : avatarImg.src;
                    }
                    if (!email) {
                        var el = document.querySelector('ytd-active-account-header-renderer #email, ytmusic-active-account-header-renderer #email, #account-name + #email');
                        if (el) {
                            var txt = (el.innerText || el.textContent || '').trim();
                            if (txt.indexOf('@') !== -1) email = txt;
                        }
                    }
                    if (!name) {
                        var nmEl = document.querySelector('ytd-active-account-header-renderer #account-name, ytmusic-active-account-header-renderer #account-name');
                        if (nmEl) { name = (nmEl.innerText || nmEl.textContent || '').trim(); }
                    }
                } catch(e) {}
                
                if (email || name || avatar) {
                    return JSON.stringify({ email: email, name: name, avatar: avatar, tier: tier });
                }
                return '';
            })()
            """
            wv.evaluateJavaScript(js) { res, _ in
                guard let jsonStr = res as? String, !jsonStr.isEmpty,
                      let data = jsonStr.data(using: .utf8),
                      let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                    continuation.resume(returning: nil)
                    return
                }
                let em = ((dict["email"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                let rawName = ((dict["name"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                let rawAv = ((dict["avatar"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                let av: String? = rawAv.isEmpty ? nil : (rawAv.hasPrefix("//") ? "https:\(rawAv)" : rawAv)
                guard !em.isEmpty || !rawName.isEmpty || av != nil else {
                    continuation.resume(returning: nil)
                    return
                }
                let nm = !rawName.isEmpty ? rawName : (em.contains("@") ? (em.components(separatedBy: "@").first ?? "Google User") : (!em.isEmpty ? em : "YouTube Music"))
                let effectiveId = !em.isEmpty ? em : nm
                let rawTier = (dict["tier"] as? String) ?? "unknown"
                let t = YTMAccountTier(rawValue: rawTier) ?? .unknown
                continuation.resume(returning: (email: effectiveId, displayName: nm, avatarURL: av, tier: t))
            }
        }
    }
    
    // MARK: - Native InnerTube Client (authenticated through the signed-in WebKit session)
    public enum InnerTubeError: LocalizedError {
        case notReady
        case http(Int)
        case invalidResponse
        
        public var errorDescription: String? {
            switch self {
            case .notReady:
                return "YouTube Music is still connecting. Please wait a moment and try again."
            case .http(let code):
                if code == 401 || code == 403 {
                    return "Your YouTube Music session expired. Please sign in again."
                }
                return "Couldn't load this from YouTube Music right now. Please try again."
            case .invalidResponse:
                return "YouTube Music didn't respond as expected. Please try again."
            }
        }
    }

    /// Maps any raw networking, HTTP, or decoding error into a user-friendly message
    /// so technical codes like "HTTP 400" or "NSURLErrorDomain" never surface in the UI.
    public static func friendlyErrorMessage(_ error: Error) -> String {
        if let ytErr = error as? InnerTubeError, let desc = ytErr.errorDescription {
            return desc
        }
        if let urlErr = error as? URLError {
            switch urlErr.code {
            case .notConnectedToInternet, .networkConnectionLost, .cannotFindHost, .cannotConnectToHost, .timedOut, .internationalRoamingOff, .dataNotAllowed, .dnsLookupFailed:
                return "Unable to reach YouTube Music. Check your internet connection and try again."
            default:
                break
            }
        }
        let nsErr = error as NSError
        if nsErr.domain == NSURLErrorDomain && (
            nsErr.code == NSURLErrorNotConnectedToInternet ||
            nsErr.code == NSURLErrorNetworkConnectionLost ||
            nsErr.code == NSURLErrorCannotFindHost ||
            nsErr.code == NSURLErrorCannotConnectToHost ||
            nsErr.code == NSURLErrorTimedOut
        ) {
            return "Unable to reach YouTube Music. Check your internet connection and try again."
        }
        let lower = error.localizedDescription.lowercased()
        if lower.contains("401") || lower.contains("403") || lower.contains("unauthorized") || lower.contains("forbidden") || lower.contains("sign in") {
            return "Your YouTube Music session expired. Please sign in again."
        }
        if lower.contains("429") || lower.contains("rate limit") || lower.contains("too many requests") {
            return "YouTube Music is busy right now. Please try again in a moment."
        }
        if lower.contains("offline") || lower.contains("internet") || lower.contains("network") || lower.contains("timed out") {
            return "Unable to reach YouTube Music. Check your internet connection and try again."
        }
        return "Couldn't load this from YouTube Music right now. Please try again."
    }
    
    /// Test seam: when set, replaces the WebKit-backed network call.
    public var innerTubeOverride: (@MainActor @Sendable (String, [String: Any]) async throws -> [String: Any])?
    /// Test seam: when set, replaces URLSession for direct HTTP InnerTube calls.
    public var urlSessionOverride: (@Sendable (URLRequest) async throws -> (Data, URLResponse))?
    
    private var isWebViewReadyForInnerTube: Bool {
        guard let host = webView.url?.host else { return false }
        return host.hasSuffix("music.youtube.com")
    }
    
    private func waitUntilReady(timeout: TimeInterval = 12) async throws {
        if MorphEnvironment.isTestingEnvironment && innerTubeOverride == nil && !isWebViewReadyForInnerTube {
            throw InnerTubeError.notReady
        }
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if isWebViewReadyForInnerTube {
                return
            }
            try? await Task.sleep(nanoseconds: 300_000_000)
        }
        throw InnerTubeError.notReady
    }
    
    /// Calls `https://music.youtube.com/youtubei/v1/<endpoint>` from inside the page (same origin, with the user's
    /// cookies and a freshly computed SAPISIDHASH `Authorization` header — without it YouTube answers as if logged out,
    /// which is why the library used to come back empty).
    public static func buildSAPISIDAuthorizationHeader(from cookies: [HTTPCookie]) -> String? {
        let now = Date()
        var byName: [String: HTTPCookie] = [:]
        for cookie in cookies {
            if let exp = cookie.expiresDate, exp < now { continue }
            let d = cookie.domain.lowercased()
            guard d == "music.youtube.com" || d == ".music.youtube.com" || d == ".youtube.com" || d == "youtube.com" else { continue }
            if byName[cookie.name] == nil || d.contains("music.youtube.com") {
                byName[cookie.name] = cookie
            }
        }
        let ts = Int(now.timeIntervalSince1970)
        let mappings: [(cookie: String, scheme: String)] = [
            ("SAPISID", "SAPISIDHASH"),
            ("__Secure-1PAPISID", "SAPISID1PHASH"),
            ("__Secure-3PAPISID", "SAPISID3PHASH")
        ]
        var parts: [String] = []
        for entry in mappings {
            if let val = byName[entry.cookie]?.value, !val.isEmpty {
                let digest = Insecure.SHA1.hash(data: Data("\(ts) \(val) https://music.youtube.com".utf8))
                let hex = digest.map { String(format: "%02x", $0) }.joined()
                parts.append("\(entry.scheme) \(ts)_\(hex)")
            }
        }
        return parts.isEmpty ? nil : parts.joined(separator: " ")
    }

    public func innerTube(_ endpoint: String, body: [String: Any]) async throws -> [String: Any] {
        if let override = innerTubeOverride {
            return try await override(endpoint, body)
        }
        try await waitUntilReady()
        let bodyData = try JSONSerialization.data(withJSONObject: body)
        let bodyJSON = String(decoding: bodyData, as: UTF8.self)
        
        // Compute SAPISIDHASH / SAPISID1PHASH / SAPISID3PHASH in Swift from WebKit's YouTube cookie store
        var swiftAuthHeader = ""
        if urlSessionOverride == nil && !MorphEnvironment.isTestingEnvironment {
            let allCookies = await webView.configuration.websiteDataStore.httpCookieStore.allCookies()
            if let auth = Self.buildSAPISIDAuthorizationHeader(from: allCookies) {
                swiftAuthHeader = auth
            }
        }
        
        let js = """
        const cfg = (window.ytcfg && typeof window.ytcfg.get === 'function') ? window.ytcfg : null;
        let context = cfg ? cfg.get('INNERTUBE_CONTEXT') : null;
        if (!context) { context = { client: { clientName: 'WEB_REMIX', clientVersion: '1.20250310.01.00', hl: 'en', gl: 'US' } }; }
        const apiKey = cfg ? cfg.get('INNERTUBE_API_KEY') : null;
        const payload = JSON.parse(bodyJSON);
        payload.context = context;
        const urlParams = new URLSearchParams(window.location.search);
        let urlAuth = urlParams.get('authuser') || '';
        let ctxAuth = (context && context.user && typeof context.user.authuser !== 'undefined') ? String(context.user.authuser) : '';
        let targetAuth = /^[0-9]+$/.test(ctxAuth) ? ctxAuth : (/^[0-9]+$/.test(urlAuth) ? urlAuth : '0');
        payload.context.user = payload.context.user || {};
        payload.context.user.authuser = targetAuth;
        const headers = { 'Content-Type': 'application/json', 'X-Goog-AuthUser': targetAuth, 'X-Origin': 'https://music.youtube.com' };
        headers['X-Youtube-Client-Name'] = String((cfg && cfg.get('INNERTUBE_CONTEXT_CLIENT_NAME')) || 67);
        headers['X-Youtube-Client-Version'] = String((cfg && cfg.get('INNERTUBE_CONTEXT_CLIENT_VERSION')) || context.client.clientVersion);
        const visitor = cfg ? cfg.get('VISITOR_DATA') : null;
        if (visitor) { headers['X-Goog-Visitor-Id'] = visitor; }
        
        let authH = (typeof swiftAuth === 'string' && swiftAuth.length > 0) ? swiftAuth : '';
        if (!authH) {
            const m = document.cookie.match(/(?:^|;\\s*)(?:SAPISID|__Secure-3PAPISID|__Secure-1PAPISID)=([^;]+)/);
            if (m) {
                const ts = Math.floor(Date.now() / 1000);
                const data = new TextEncoder().encode(ts + ' ' + m[1] + ' https://music.youtube.com');
                const digest = await crypto.subtle.digest('SHA-1', data);
                const hex = Array.from(new Uint8Array(digest)).map(function(b) { return b.toString(16).padStart(2, '0'); }).join('');
                authH = 'SAPISIDHASH ' + ts + '_' + hex;
            }
        }
        if (authH) {
            headers['Authorization'] = authH;
        }
        const url = '/youtubei/v1/' + endpoint + '?prettyPrint=false' + (apiKey ? ('&key=' + apiKey) : '');
        const res = await fetch(url, { method: 'POST', headers: headers, body: JSON.stringify(payload), credentials: 'include' });
        if (!res.ok) { throw new Error('HTTP ' + res.status); }
        return await res.text();
        """
        let result: Any?
        do {
            result = try await webView.callAsyncJavaScript(js, arguments: ["endpoint": endpoint, "bodyJSON": bodyJSON, "swiftAuth": swiftAuthHeader], in: nil, contentWorld: .page)
        } catch {
            let nsErr = error as NSError
            let jsMsg = (nsErr.userInfo["WKJavaScriptExceptionMessage"] as? String) ?? ""
            let msg = jsMsg.isEmpty ? error.localizedDescription : "\(jsMsg) \(error.localizedDescription)"
            if let range = msg.range(of: #"HTTP (\d{3})"#, options: .regularExpression),
               let code = Int(msg[range].dropFirst(5)) {
                throw InnerTubeError.http(code)
            }
            throw error
        }
        guard let text = result as? String,
              let data = text.data(using: .utf8),
              let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw InnerTubeError.invalidResponse
        }
        return json
    }
    
    /// Calls InnerTube directly via URLSession with WEB_REMIX headers (and WebKit session cookies if signed in)
    /// so catalog search and public browse work immediately even when WKWebView has not finished booting.
    private func directInnerTubeHTTP(_ endpoint: String, body: [String: Any]) async throws -> [String: Any] {
        let apiKey = MorphEnvironment.isTestingEnvironment
            ? nil
            : MorphSecrets.value(env: "MORPH_YTM_API_KEY", plistKey: "MORPH_YTM_API_KEY")
        let urlString = if let apiKey {
            "https://music.youtube.com/youtubei/v1/\(endpoint)?prettyPrint=false&key=\(apiKey)"
        } else {
            "https://music.youtube.com/youtubei/v1/\(endpoint)?prettyPrint=false"
        }
        guard let url = URL(string: urlString) else {
            throw InnerTubeError.invalidResponse
        }
        // Google InnerTube requires numeric session index (e.g. "0"), never an email string in X-Goog-AuthUser.
        let intendedAuth = "0"
        var payload = body
        payload["context"] = [
            "client": [
                "clientName": "WEB_REMIX",
                "clientVersion": "1.20250310.01.00",
                "hl": "en",
                "gl": "US"
            ],
            "user": [
                "authuser": intendedAuth
            ]
        ]
        var request = URLRequest(url: url, timeoutInterval: 10)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("https://music.youtube.com", forHTTPHeaderField: "Origin")
        request.setValue("https://music.youtube.com/", forHTTPHeaderField: "Referer")
        request.setValue("67", forHTTPHeaderField: "X-Youtube-Client-Name")
        request.setValue("1.20250310.01.00", forHTTPHeaderField: "X-Youtube-Client-Version")
        request.setValue(intendedAuth, forHTTPHeaderField: "X-Goog-AuthUser")
        request.setValue(kCustomUserAgent, forHTTPHeaderField: "User-Agent")
        request.httpBody = try JSONSerialization.data(withJSONObject: payload)
        
        if urlSessionOverride == nil && !MorphEnvironment.isTestingEnvironment {
            let allCookies = await webView.configuration.websiteDataStore.httpCookieStore.allCookies()
            let now = Date()
            // Strictly scope to YouTube domains and deduplicate by name (never mix .google.com SAPISID with .youtube.com)
            let ytCookiesRaw = allCookies.filter { cookie in
                if let exp = cookie.expiresDate, exp < now { return false }
                let d = cookie.domain.lowercased()
                return d == "music.youtube.com" || d == ".music.youtube.com" || d == ".youtube.com" || d == "youtube.com"
            }
            var dedupCookies: [String: HTTPCookie] = [:]
            for c in ytCookiesRaw {
                if dedupCookies[c.name] == nil || c.domain.lowercased().contains("music.youtube.com") {
                    dedupCookies[c.name] = c
                }
            }
            let ytmCookies = Array(dedupCookies.values)
            if !ytmCookies.isEmpty {
                request.setValue(ytmCookies.map { "\($0.name)=\($0.value)" }.joined(separator: "; "), forHTTPHeaderField: "Cookie")
                if let authHeader = Self.buildSAPISIDAuthorizationHeader(from: ytmCookies) {
                    request.setValue(authHeader, forHTTPHeaderField: "Authorization")
                }
            }
        }
        
        let (data, response): (Data, URLResponse)
        if let override = urlSessionOverride {
            (data, response) = try await override(request)
        } else if MorphEnvironment.isTestingEnvironment {
            throw InnerTubeError.notReady
        } else {
            // Retry once on transient network blips or 429/5xx responses so playback & browsing stay seamless.
            var lastNetworkError: Error?
            var fetched: (Data, URLResponse)?
            for attempt in 0..<2 {
                do {
                    let result = try await URLSession.shared.data(for: request)
                    if let http = result.1 as? HTTPURLResponse,
                       (http.statusCode == 429 || (500...599).contains(http.statusCode)),
                       attempt == 0 {
                        try? await Task.sleep(nanoseconds: 300_000_000)
                        continue
                    }
                    fetched = result
                    break
                } catch let urlErr as URLError where attempt == 0 && (urlErr.code == .timedOut || urlErr.code == .networkConnectionLost) {
                    lastNetworkError = urlErr
                    try? await Task.sleep(nanoseconds: 300_000_000)
                } catch {
                    throw error
                }
            }
            if let fetched {
                (data, response) = fetched
            } else if let lastNetworkError {
                throw lastNetworkError
            } else {
                throw InnerTubeError.invalidResponse
            }
        }
        if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            throw InnerTubeError.http(http.statusCode)
        }
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw InnerTubeError.invalidResponse
        }
        return json
    }
    
    /// Curates YouTube Music's "UP NEXT" queue for a chosen song via InnerTube `/youtubei/v1/next`.
    public func fetchUpNextQueue(videoId: String, playlistId: String? = nil) async -> [YTMPlaylistItem] {
        let vid = videoId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !vid.isEmpty else { return [] }
        var cleanList = playlistId?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let l = cleanList, l.hasPrefix("VL") {
            cleanList = String(l.dropFirst(2))
        }
        let effectivePlaylistId = (cleanList?.isEmpty == false) ? cleanList! : "RDAMVM\(vid)"
        let body: [String: Any] = [
            "videoId": vid,
            "playlistId": effectivePlaylistId,
            "isAudioOnly": true
        ]
        if let doc = try? await innerTube("next", body: body) {
            let parsed = YTMParser.parseUpNextQueue(doc)
            if !parsed.isEmpty {
                return parsed
            }
        }
        if let doc = try? await directInnerTubeHTTP("next", body: body) {
            return YTMParser.parseUpNextQueue(doc)
        }
        return []
    }
    
    /// Uses WebKit when ready on music.youtube.com, otherwise calls direct HTTP immediately (and falls back on error)
    /// so searches and browsing never block for 12s waiting on WKWebView.
    private func publicInnerTube(_ endpoint: String, body: [String: Any]) async throws -> [String: Any] {
        if let override = innerTubeOverride {
            return try await override(endpoint, body)
        }
        if urlSessionOverride != nil || !isWebViewReadyForInnerTube {
            return try await directInnerTubeHTTP(endpoint, body: body)
        }
        do {
            return try await innerTube(endpoint, body: body)
        } catch {
            return try await directInnerTubeHTTP(endpoint, body: body)
        }
    }
    
    // MARK: Authenticated Account Profile Fetch
    /// Fetches the exact signed-in Google account profile (name, email, avatar, tier) via InnerTube `account/account_menu`
    /// so Morph's displayed profile always matches the active web browser session.
    public func fetchAuthenticatedAccountProfile() async {
        guard innerTubeOverride != nil || !MorphEnvironment.isTestingEnvironment else { return }
        do {
            let doc = try await publicInnerTube("account/account_menu", body: [:])
            if let info = YTMParser.parseAccountMenu(doc), !info.email.isEmpty {
                self.userEmail = info.email
                if info.tier != .unknown {
                    self.accountTier = info.tier
                }
                YTMProfileManager.shared.handleDetectedEmail(
                    info.email,
                    avatarURL: info.avatarURL,
                    displayName: info.displayName,
                    accountTier: info.tier
                )
                self.activeProfile = YTMProfileManager.shared.activeProfile
                print("[Morph YTM] ✅ Verified signed-in profile: \(info.displayName) <\(info.email)>")
            }
        } catch {
            print("[Morph YTM] account/account_menu fallback failed: \(error.localizedDescription)")
        }
    }

    // MARK: Library playlists
    public func fetchRealUserPlaylists() {
        Task { @MainActor [weak self] in
            await self?.refreshLibraryPlaylists()
        }
    }
    
    /// Scrapes playlists directly from the YouTube Music DOM if the engine's WKWebView has loaded the guide or library page.
    public func scrapePlaylistsFromDOM() async -> [YTMPlaylist] {
        guard let wv = self._webView else { return [] }
        return await withCheckedContinuation { continuation in
            let js = """
            (function() {
                var out = [];
                var seen = {};
                function cleanId(raw) {
                    if (!raw) return '';
                    var m = raw.match(/[?&]list=([a-zA-Z0-9_-]+)/);
                    if (m) return m[1];
                    if (raw.indexOf('browse/VL') !== -1) return raw.split('browse/VL')[1].split('/')[0];
                    return raw;
                }
                function isVideoPlaylist(title, subtitle) {
                    var t = (title || '').toLowerCase().trim();
                    var s = (subtitle || '').toLowerCase().trim();
                    if (t === 'liked music' || t === 'bài hát đã thích' || t === 'episodes for later' || t === 'tập để xem sau' || t.indexOf('recap') !== -1) {
                        return false;
                    }
                    var videoKeywords = [
                        'bản tin bóng đá', 'bản tin thể thao', 'bóng đá', 'football', 'soccer',
                        'premier league', 'v-league', 'champions league', 'tvh sports', 'hoàng trí công',
                        'highlight bóng đá', 'highlights', 'nhận định', 'bình luận',
                        'bản tin', 'tin tức', 'thời sự', 'tin nóng', 'breaking news',
                        'aprende inglés', 'media hora de inglés', 'tiếng anh', 'học tiếng',
                        'bài giảng', 'khóa học', 'khoá học', 'tutorial', 'tutorials', 'how to',
                        'course', 'lecture', 'lesson', 'grammar',
                        'khám phá vùng tối', 'khám phá', 'trùm cuối tv', 'trùm cuối', 'vùng tối',
                        'kể chuyện', 'vụ án', 'bí ẩn', 'documentary', 'true crime',
                        'tóm tắt phim', 'review phim', 'phimmoi', 'gameplay', 'walkthrough',
                        'playthrough', 'vlog', 'unboxing', 'reaction'
                    ];
                    for (var v = 0; v < videoKeywords.length; v++) {
                        if (t.indexOf(videoKeywords[v]) !== -1 || s.indexOf(videoKeywords[v]) !== -1) return true;
                    }
                    if (s.indexOf(' tv') !== -1 || s.indexOf(' sports') !== -1 || s.indexOf(' channel') !== -1 || s.indexOf(' official') !== -1) return true;
                    if (s.indexOf('video') !== -1 || s.indexOf('videos') !== -1) return true;
                    var musicWords = ['music', 'song', 'songs', 'track', 'tracks', 'bài hát', 'ca khúc', 'nhạc', 'soundtrack', 'ost', 'album', 'recap', 'remix', 'audio'];
                    for (var m = 0; m < musicWords.length; m++) {
                        if (t.indexOf(musicWords[m]) !== -1 || (s.indexOf(musicWords[m]) !== -1 && s !== 'playlist')) return false;
                    }
                    return false;
                }
                var entries = document.querySelectorAll('ytmusic-guide-entry-renderer, tp-yt-paper-item');
                for (var i = 0; i < entries.length; i++) {
                    var el = entries[i];
                    var a = el.querySelector('a[href*="list="], a[href*="browse/VL"]');
                    if (!a) continue;
                    var href = a.getAttribute('href') || '';
                    if (href.indexOf('watch?v=') !== -1) continue;
                    var id = cleanId(href);
                    if (!id || id.indexOf('RD') === 0 || id.indexOf('MPRE') === 0 || id.indexOf('OLAK') === 0) continue;
                    var titleEl = el.querySelector('yt-formatted-string') || el.querySelector('.title') || a;
                    var title = titleEl ? (titleEl.innerText || titleEl.textContent || '').trim() : '';
                    var gImg = el.querySelector('img');
                    var gThumb = gImg ? gImg.src : null;
                    if (title && !seen[id] && !isVideoPlaylist(title, "Playlist")) {
                        seen[id] = true;
                        var clean = id.indexOf('VL') === 0 ? id.substring(2) : id;
                        seen[clean] = true;
                        var bId = id.indexOf('VL') === 0 ? id : ('VL' + id);
                        out.push({ id: clean, title: title, subtitle: "Playlist", thumbnailURL: gThumb, browseId: bId, playbackListId: clean });
                    }
                }
                var cards = document.querySelectorAll('ytmusic-two-row-item-renderer');
                for (var j = 0; j < cards.length; j++) {
                    var c = cards[j];
                    var ca = c.querySelector('a[href*="list="], a[href*="browse/VL"]');
                    if (!ca) continue;
                    var chref = ca.getAttribute('href') || '';
                    if (chref.indexOf('watch?v=') !== -1) continue;
                    var cid = cleanId(chref);
                    if (!cid || cid.indexOf('RD') === 0 || cid.indexOf('MPRE') === 0 || cid.indexOf('OLAK') === 0) continue;
                    var ctitleEl = c.querySelector('.title a') || c.querySelector('.title') || c.querySelector('yt-formatted-string.title');
                    var ctitle = ctitleEl ? (ctitleEl.innerText || ctitleEl.textContent || '').trim() : '';
                    var csubEl = c.querySelector('.subtitle');
                    var csub = csubEl ? (csubEl.innerText || csubEl.textContent || '').trim() : 'Playlist';
                    var isEpLater = ctitle.toLowerCase() === 'episodes for later' || ctitle.toLowerCase() === 'tập để xem sau';
                    if (!isEpLater && (csub.toLowerCase().indexOf('podcast') !== -1 || csub.toLowerCase().indexOf('episode') !== -1 || ctitle.toLowerCase().indexOf('podcast') !== -1)) continue;
                    if (isVideoPlaylist(ctitle, csub)) continue;
                    var cimg = c.querySelector('img');
                    var cthumb = cimg ? cimg.src : null;
                    var cleanCid = cid.indexOf('VL') === 0 ? cid.substring(2) : cid;
                    var bCid = cid.indexOf('VL') === 0 ? cid : ('VL' + cid);
                    if (seen[cid] || seen[cleanCid]) {
                        for (var k = 0; k < out.length; k++) {
                            if (out[k].id === cleanCid || out[k].id === cid) {
                                if (cthumb && !out[k].thumbnailURL) out[k].thumbnailURL = cthumb;
                                if (csub && out[k].subtitle === 'Playlist') out[k].subtitle = csub;
                            }
                        }
                    } else if (ctitle) {
                        seen[cid] = true;
                        seen[cleanCid] = true;
                        out.push({ id: cleanCid, title: ctitle, subtitle: csub, thumbnailURL: cthumb, browseId: bCid, playbackListId: cleanCid });
                    }
                }
                return JSON.stringify(out);
            })()
            """
            wv.evaluateJavaScript(js) { res, _ in
                guard let jsonStr = res as? String,
                      let data = jsonStr.data(using: .utf8),
                      let arr = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
                    continuation.resume(returning: [])
                    return
                }
                var parsed: [YTMPlaylist] = []
                for dict in arr {
                    guard let id = dict["id"] as? String, !id.isEmpty,
                          let title = dict["title"] as? String, !title.isEmpty else { continue }
                    let sub = (dict["subtitle"] as? String) ?? "Playlist"
                    let thumb = dict["thumbnailURL"] as? String
                    let bId = dict["browseId"] as? String
                    let playId = dict["playbackListId"] as? String
                    parsed.append(YTMPlaylist(id: id, title: title, subtitle: sub, thumbnailURL: thumb, browseId: bId, kind: .playlist, playbackListId: playId))
                }
                continuation.resume(returning: parsed)
            }
        }
    }
    
    public func refreshLibraryPlaylists() async {
        isLoadingLibrary = true
        libraryError = nil
        defer { isLoadingLibrary = false }
        do {
            var all: [YTMPlaylist] = []
            var seenIds = Set<String>()
            
            // 1. Scrape directly from DOM if WKWebView is loaded
            let domPlaylists = await scrapePlaylistsFromDOM()
            for p in domPlaylists where seenIds.insert(p.id).inserted {
                all.append(p)
            }
            
            // 2. Query valid InnerTube browse endpoints
            // Prefer FEmusic_liked_playlists (dedicated Playlists section of user library)
            let targets = ["FEmusic_liked_playlists", "FEmusic_library_landing"]
            var lastError: Error?
            for target in targets {
                // If we already obtained real playlists from FEmusic_liked_playlists, do not pollute with library landing
                if !all.isEmpty && target == "FEmusic_library_landing" {
                    break
                }
                do {
                    let doc = try await publicInnerTube("browse", body: ["browseId": target])
                    var parsed = YTMParser.parseLibraryPlaylists(doc)
                    for p in parsed.playlists where seenIds.insert(p.id).inserted {
                        all.append(p)
                    }
                    var token = parsed.continuation
                    var lastToken: String?
                    var pages = 0
                    while let t = token, t != lastToken, pages < 10 {
                        lastToken = t
                        if let nextDoc = try? await publicInnerTube("browse", body: ["continuation": t]) {
                            parsed = YTMParser.parseLibraryPlaylists(nextDoc)
                            for p in parsed.playlists where seenIds.insert(p.id).inserted {
                                all.append(p)
                            }
                            token = parsed.continuation
                            pages += 1
                        } else {
                            break
                        }
                    }
                } catch {
                    lastError = error
                }
            }
            
            if all.isEmpty, let err = lastError {
                throw err
            }
            let cleanFiltered = all.filter { YTMUserOfflineStore.isActualUserPlaylist($0) }
            var finalized = cleanFiltered
            if !finalized.contains(where: { $0.id == "LM" || $0.id == "VLLM" }) && (isSignedIn || !finalized.isEmpty) {
                finalized.insert(YTMPlaylist(id: "LM", title: "Liked Music", subtitle: "Auto playlist", browseId: "VLLM", kind: .playlist, playbackListId: "LM"), at: 0)
            }
            finalized = YTMUserOfflineStore.sortPlaylists(finalized, mode: .recentActivity)
            if finalized.isEmpty {
                libraryError = isSignedIn ? nil : "Sign in to YouTube Music to see your playlists."
                let cached = YTMUserOfflineStore.shared.getStoredPlaylists(for: self.effectiveUserEmail)
                if !cached.isEmpty {
                    userPlaylists = cached
                }
            } else {
                userPlaylists = finalized
                lastLibrarySync = Date()
                YTMUserOfflineStore.shared.savePlaylists(finalized, for: self.effectiveUserEmail)
            }
        } catch {
            libraryError = Self.friendlyErrorMessage(error)
            let cached = YTMUserOfflineStore.shared.getStoredPlaylists(for: self.effectiveUserEmail)
            if !cached.isEmpty && self.userPlaylists.isEmpty {
                self.userPlaylists = cached
            }
        }
    }
    
    // MARK: Quick Picks
    public func fetchQuickPicks() {
        Task { @MainActor [weak self] in
            await self?.refreshQuickPicks()
        }
    }
    
    /// Scrapes real Home quick picks / recommendations directly from the YouTube Music web page DOM.
    /// This reflects the exact recommendations and songs visible on the user's web browser home page!
    public func scrapeQuickPicksFromDOM() async -> [YTMPlaylistItem] {
        guard let wv = self._webView else { return [] }
        let js = """
        (function() {
            var out = [];
            var seen = {};
            function cleanText(el) {
                return el ? (el.innerText || el.textContent || '').trim() : '';
            }
            function extractVideoId(el) {
                if (!el) return null;
                if (el.data && el.data.playlistItemData && el.data.playlistItemData.videoId) {
                    return el.data.playlistItemData.videoId;
                }
                var a = el.querySelector('a[href*="watch?v="], ytmusic-play-button-renderer [href*="watch?v="]');
                if (a) {
                    var m = (a.getAttribute('href') || '').match(/[?&]v=([a-zA-Z0-9_-]{11})/);
                    if (m) return m[1];
                }
                var nav = el.getAttribute('data-video-id') || el.getAttribute('video-id');
                if (nav) return nav;
                return null;
            }
            
            function cleanArtist(sub) {
                if (!sub) return 'YouTube Music';
                var segs = sub.split('•');
                var good = [];
                for (var i = 0; i < segs.length; i++) {
                    var s = segs[i].trim();
                    var lower = s.toLowerCase();
                    if (lower === 'song' || lower === 'bài hát' || lower === 'video' || lower === 'single' || lower === 'album' || lower === 'episode' || lower === 'podcast') continue;
                    if (/^[0-9.,]+\\s*[kmbtr.]*\\s*(views|plays|lượt xem|lượt nghe|lượt phát|người đăng ký|subscribers|listeners)/i.test(lower)) continue;
                    if (/^[0-9.,]+\\s*(triệu|tr\\.|k|m|b)/i.test(lower)) continue;
                    if (/^[0-9.,]+[kmb]$/i.test(lower)) continue;
                    if (/^\\d{1,2}(:\\d{2}){1,2}$/.test(s)) continue;
                    if (/^(19|20)\\d{2}$/.test(s)) continue;
                    good.push(s);
                }
                return good.length > 0 ? good[0] : 'YouTube Music';
            }
            
            // Strategy 1: Home page shelves (priority shelves first: "Listen again", "Quick picks", "Song mixes")
            var shelves = Array.from(document.querySelectorAll('ytmusic-carousel-shelf-renderer, ytmusic-shelf-renderer'));
            function shelfScore(shelf) {
                var headerEl = shelf.querySelector('.header, yt-formatted-string.title, .title, .title-text');
                var hText = (cleanText(headerEl)).toLowerCase();
                if (hText.indexOf('listen again') !== -1 || hText.indexOf('nghe lại') !== -1) return 100;
                if (hText.indexOf('quick pick') !== -1 || hText.indexOf('lựa chọn nhanh') !== -1) return 90;
                if (hText.indexOf('song mixes') !== -1 || hText.indexOf('danh sách bài hát kết hợp') !== -1 || hText.indexOf('danh sách bài hát') !== -1) return 85;
                if (hText.indexOf('mixed for') !== -1 || hText.indexOf('dành cho bạn') !== -1 || hText.indexOf('favorites') !== -1) return 70;
                if (hText.indexOf('recommend') !== -1 || hText.indexOf('start radio') !== -1 || hText.indexOf('similar to') !== -1) return 60;
                return 10;
            }

            shelves.sort(function(a, b) {
                return shelfScore(b) - shelfScore(a);
            });
            
            for (var s = 0; s < shelves.length; s++) {
                var shelf = shelves[s];
                var items = shelf.querySelectorAll('ytmusic-responsive-list-item-renderer, ytmusic-two-row-item-renderer');
                for (var i = 0; i < items.length; i++) {
                    var item = items[i];
                    var titleEl = item.querySelector('.title a, .title, yt-formatted-string.title');
                    var title = cleanText(titleEl);
                    if (!title || title.toLowerCase() === 'advertisement') continue;
                    
                    var subEl = item.querySelector('.subtitle, .byline, yt-formatted-string.byline');
                    var subtitle = cleanText(subEl);
                    var artist = cleanArtist(subtitle);
                    
                    var vid = extractVideoId(item);
                    var img = item.querySelector('img');
                    var thumb = img ? (img.getAttribute('src') || img.src) : null;
                    if (thumb && thumb.indexOf('data:') === 0) thumb = null;
                    
                    var key = (vid || title + '_' + artist).toLowerCase();
                    if (!seen[key]) {
                        seen[key] = true;
                        out.push({
                            id: vid ? 'dom_' + vid : 'dom_item_' + out.length,
                            title: title,
                            artist: artist.length > 0 ? artist : 'YouTube Music',
                            duration: '3:00',
                            videoId: vid,
                            thumbnailURL: thumb
                        });
                    }
                }
                if (out.length >= 15) break;
            }

            // Strategy 2: If on a /watch?v= player tab or if home shelves returned empty, extract from player queue & playing track
            if (out.length === 0) {
                var playerBar = document.querySelector('ytmusic-player-bar');
                if (playerBar) {
                    var pbTitleEl = playerBar.querySelector('.title, yt-formatted-string.title');
                    var pbTitle = cleanText(pbTitleEl);
                    var pbBylineEl = playerBar.querySelector('.byline, yt-formatted-string.byline');
                    var pbArtist = cleanArtist(cleanText(pbBylineEl));
                    var pbImg = playerBar.querySelector('img.image, .thumbnail img');
                    var pbThumb = pbImg ? (pbImg.getAttribute('src') || pbImg.src) : null;
                    if (pbThumb && pbThumb.indexOf('data:') === 0) pbThumb = null;
                    
                    var pbVid = null;
                    var pbMatch = window.location.href.match(/[?&]v=([a-zA-Z0-9_-]{11})/);
                    if (pbMatch) pbVid = pbMatch[1];
                    
                    if (pbTitle && pbTitle.toLowerCase() !== 'youtube music') {
                        var pbKey = (pbVid || (pbTitle + '_' + pbArtist)).toLowerCase();
                        seen[pbKey] = true;
                        out.push({
                            id: pbVid ? 'dom_' + pbVid : 'dom_item_' + out.length,
                            title: pbTitle,
                            artist: pbArtist.length > 0 ? pbArtist : 'YouTube Music',
                            duration: '3:00',
                            videoId: pbVid,
                            thumbnailURL: pbThumb
                        });
                    }
                }

                var queueItems = document.querySelectorAll('ytmusic-player-queue-item, ytmusic-playlist-panel-video-renderer');
                for (var q = 0; q < queueItems.length; q++) {
                    var qItem = queueItems[q];
                    var qTitleEl = qItem.querySelector('.song-title, .title, yt-formatted-string.title');
                    var qTitle = cleanText(qTitleEl);
                    if (!qTitle) continue;
                    
                    var qBylineEl = qItem.querySelector('.byline, yt-formatted-string.byline, .author');
                    var qArtist = cleanArtist(cleanText(qBylineEl));
                    var qVid = extractVideoId(qItem);
                    var qImg = qItem.querySelector('img');
                    var qThumb = qImg ? (qImg.getAttribute('src') || qImg.src) : null;
                    if (qThumb && qThumb.indexOf('data:') === 0) qThumb = null;
                    
                    var qKey = (qVid || (qTitle + '_' + qArtist)).toLowerCase();
                    if (!seen[qKey]) {
                        seen[qKey] = true;
                        out.push({
                            id: qVid ? 'dom_' + qVid : 'dom_item_' + out.length,
                            title: qTitle,
                            artist: qArtist.length > 0 ? qArtist : 'YouTube Music',
                            duration: '3:00',
                            videoId: qVid,
                            thumbnailURL: qThumb
                        });
                    }
                    if (out.length >= 15) break;
                }
            }
            return out;
        })();
        """
        do {
            let result = try await wv.callAsyncJavaScript(js, arguments: [:], in: nil, contentWorld: .page)
            guard let arr = result as? [[String: Any]] else { return [] }
            var tracks: [YTMPlaylistItem] = []
            for d in arr {
                let id = (d["id"] as? String) ?? UUID().uuidString
                let t = (d["title"] as? String) ?? ""
                let a = (d["artist"] as? String) ?? ""
                let dur = (d["duration"] as? String) ?? "3:00"
                let v = d["videoId"] as? String
                let thumb = d["thumbnailURL"] as? String
                if !t.isEmpty {
                    tracks.append(YTMPlaylistItem(
                        id: id,
                        title: t,
                        artist: a,
                        duration: dur,
                        isPlaying: false,
                        videoId: v,
                        thumbnailURL: thumb
                    ))
                }
            }
            return tracks
        } catch {
            return []
        }
    }
    
    public func refreshQuickPicks() async {
        isLoadingQuickPicks = true
        quickPicksError = nil
        defer { isLoadingQuickPicks = false }
        do {
            // 1. Scrape real personalized quick picks directly from WKWebView DOM if available
            let domTracks = await scrapeQuickPicksFromDOM()
            if !domTracks.isEmpty {
                self.quickPicks = domTracks
                self.lastQuickPicksSync = Date()
            }
            
            // 2. Query InnerTube browse endpoint for Home
            let doc = try await publicInnerTube("browse", body: ["browseId": "FEmusic_home"])
            let parsed = YTMParser.parseQuickPicks(doc)
            if !parsed.isEmpty {
                if domTracks.isEmpty {
                    self.quickPicks = parsed
                    self.lastQuickPicksSync = Date()
                } else {
                    // Merge parsed with domTracks, preserving DOM priority and enriching
                    var combined = domTracks
                    var seen = Set(domTracks.map { $0.videoId ?? $0.id })
                    for p in parsed {
                        let key = p.videoId ?? p.id
                        if seen.insert(key).inserted {
                            combined.append(p)
                        }
                    }
                    self.quickPicks = YTMPlaylistItem.deduplicate(combined)
                    self.lastQuickPicksSync = Date()
                }
            }
            
            // Only fall back to defaultQuickPicks if completely unauthenticated AND quickPicks is empty
            if self.quickPicks.isEmpty && !self.isSignedIn {
                self.quickPicks = YTMParser.defaultQuickPicks
            }
        } catch {
            self.quickPicksError = Self.friendlyErrorMessage(error)
            if self.quickPicks.isEmpty && !self.isSignedIn {
                self.quickPicks = YTMParser.defaultQuickPicks
            }
        }
    }
    
    // MARK: Tracks of a playlist / album / artist
    private func browseId(for playlist: YTMPlaylist) -> String {
        switch playlist.kind {
        case .artist, .album:
            let raw = playlist.browseId ?? playlist.id
            return raw.replacingOccurrences(of: "/channel/", with: "")
        default:
            var raw = playlist.browseId ?? playlist.id
            if let range = raw.range(of: "list=") {
                raw = String(raw[range.upperBound...])
                if let amp = raw.firstIndex(of: "&") {
                    raw = String(raw[..<amp])
                }
            }
            if raw.hasPrefix("VL") { return raw }
            if raw.hasPrefix("FE") || raw.hasPrefix("UC") || raw.hasPrefix("MPRE") { return raw }
            return "VL\(raw)"
        }
    }
    
    private func loadAllPages(browseId: String, maxTracks: Int = 1500) async throws -> YTMTrackPage {
        print("[Morph YTM] loadAllPages requesting browseId: '\(browseId)'")
        let doc = try await publicInnerTube("browse", body: ["browseId": browseId])
        var page = YTMParser.parseTrackPage(doc)
        var token = page.continuation
        var lastToken: String?
        var guardCount = 0
        while let t = token, t != lastToken, page.tracks.count < maxTracks, guardCount < 40 {
            lastToken = t
            guardCount += 1
            let next = YTMParser.parseTrackPage(try await publicInnerTube("browse", body: ["continuation": t]), startIndex: page.tracks.count)
            if next.tracks.isEmpty { break }
            page.tracks += next.tracks
            token = next.continuation
        }
        page.tracks = YTMPlaylistItem.deduplicate(page.tracks)
        page.continuation = nil
        print("[Morph YTM] loadAllPages parsed \(page.tracks.count) tracks for browseId: '\(browseId)'")
        return page
    }
    
    /// Loads the real tracks of a playlist, album or artist. For artists this returns the full "Top songs" list
    /// (falling back to the handful of songs shown on the artist page).
    public func loadTracks(for playlist: YTMPlaylist) async throws -> YTMTrackPage {
        let isLikedPlaylist = (playlist.id == "LM" || playlist.id == "VLLM" || playlist.title.lowercased() == "liked music")
        let bId = isLikedPlaylist ? "FEmusic_liked_videos" : browseId(for: playlist)
        print("[Morph YTM] loadTracks for playlist: '\(playlist.title)' (id: '\(playlist.id)', kind: \(playlist.kind), browseId: '\(bId)')")
        var page = YTMTrackPage()
        var primaryError: Error?
        do {
            page = try await loadAllPages(browseId: bId)
        } catch {
            primaryError = error
        }
        
        // Liked Music endpoint fallback: if FEmusic_liked_videos returned 0 tracks or failed, also try VLLM
        if page.tracks.isEmpty && isLikedPlaylist {
            do {
                let vllmPage = try await loadAllPages(browseId: "VLLM")
                if !vllmPage.tracks.isEmpty {
                    page = vllmPage
                }
            } catch {
                if primaryError == nil { primaryError = error }
            }
        }
        
        // If 0 tracks returned with current browseId for a playlist, attempt alternate browseId (toggle VL prefix)
        if page.tracks.isEmpty && playlist.kind == .playlist && !isLikedPlaylist {
            let altId = bId.hasPrefix("VL") ? String(bId.dropFirst(2)) : "VL\(bId)"
            do {
                let altPage = try await loadAllPages(browseId: altId)
                if !altPage.tracks.isEmpty {
                    page = altPage
                }
            } catch {
                if primaryError == nil { primaryError = error }
            }
        }
        
        // Liked Music endpoint fallback: if Liked Music has 0 tracks with VLLM/LM, query FEmusic_liked_videos
        if page.tracks.isEmpty && (playlist.id == "LM" || playlist.id == "VLLM" || playlist.title.lowercased().contains("liked")) {
            do {
                let likedPage = try await loadAllPages(browseId: "FEmusic_liked_videos")
                if !likedPage.tracks.isEmpty {
                    page = likedPage
                }
            } catch {
                if primaryError == nil { primaryError = error }
            }
        }
        
        // In-page authenticated WKWebView fetch fallback if direct HTTP returned empty
        if page.tracks.isEmpty && !MorphEnvironment.isTestingEnvironment && isWebViewReadyForInnerTube {
            let candidates: [String] = playlist.kind == .playlist
                ? [bId, bId.hasPrefix("VL") ? String(bId.dropFirst(2)) : "VL\(bId)"]
                : [bId]
            for candidateId in candidates {
                do {
                    let doc = try await innerTube("browse", body: ["browseId": candidateId])
                    let parsed = YTMParser.parseTrackPage(doc)
                    if !parsed.tracks.isEmpty {
                        page = parsed
                        break
                    }
                } catch {
                    if primaryError == nil { primaryError = error }
                }
            }
        }
        
        // If still 0 tracks, fall back to locally stored tracks for this playlist
        if page.tracks.isEmpty {
            let cached = YTMUserOfflineStore.shared.getStoredTracks(forPlaylist: playlist.id, email: self.effectiveUserEmail)
            if !cached.isEmpty {
                page.tracks = cached
            }
        }
        
        if playlist.kind == .artist, let more = page.moreBrowseId, (more.hasPrefix("VL") || more.hasPrefix("MPAD")) {
            print("[Morph YTM] Fetching full top songs for artist via moreBrowseId: '\(more)'")
            if let full = try? await loadAllPages(browseId: more), full.tracks.count > page.tracks.count {
                page.tracks = full.tracks
            }
        }
        if page.playbackListId == nil, playlist.kind == .playlist {
            page.playbackListId = playlist.playbackListId ?? (playlist.id.hasPrefix("VL") ? String(playlist.id.dropFirst(2)) : playlist.id)
        }
        
        // Persist loaded tracks only for actual user playlists (never pollute Library with fake "Playlist" for artists/albums)
        if !page.tracks.isEmpty && playlist.kind == .playlist {
            YTMUserOfflineStore.shared.savePlaylistTracks(page.tracks, forPlaylist: playlist.id, email: self.effectiveUserEmail)
        }
        
        if page.tracks.isEmpty, let err = primaryError {
            throw err
        }
        
        return page
    }
    
    // MARK: Catalog search (songs, artists, albums, playlists)
    public func searchCatalog(_ query: String) async throws -> [YTMSearchResult] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return [] }
        let doc = try await publicInnerTube("search", body: ["query": q])
        return YTMParser.parseSearch(doc)
    }
    
    // MARK: Live Search Suggestions / Autocomplete
    public func fetchSearchSuggestions(_ query: String) async -> [String] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard q.count >= 2 else { return [] }
        if let encoded = q.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
           let url = URL(string: "https://suggestqueries.google.com/complete/search?client=firefox&ds=yt&q=\(encoded)") {
            var req = URLRequest(url: url)
            req.timeoutInterval = 2.5
            req.setValue("Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/128.0.0.0 Safari/537.36", forHTTPHeaderField: "User-Agent")
            if let (data, resp) = try? await URLSession.shared.data(for: req),
               let http = resp as? HTTPURLResponse, http.statusCode == 200,
               let json = try? JSONSerialization.jsonObject(with: data) as? [Any], json.count > 1,
               let list = json[1] as? [String], !list.isEmpty {
                return Array(list.prefix(6))
            }
        }
        
        // Fallback: InnerTube music/get_search_suggestions
        if let doc = try? await publicInnerTube("music/get_search_suggestions", body: ["input": q]) {
            return YTMParser.parseSearchSuggestions(doc)
        }
        return []
    }
    
    // MARK: Direct playback by video id
    public func play(videoId: String, listId: String? = nil, fallbackToRadio: Bool = false) {
        guard !MorphEnvironment.isTestingEnvironment else { return }
        let vid = videoId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !vid.isEmpty else { return }
        
        // Normalize listId: strip "VL" browse prefix if present (YouTube watch requires "PL..." or "LM", not "VLPL...")
        var cleanList: String? = listId?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let l = cleanList, l.hasPrefix("VL") {
            cleanList = String(l.dropFirst(2))
        }
        
        // Continuous Playback: Only fallback to radio if explicitly requested
        if (cleanList == nil || cleanList?.isEmpty == true) && fallbackToRadio {
            cleanList = "RDAMVM\(vid)"
        }
        
        // 1. Try immediate in-page playback via movie_player API (seamless, zero full-page reload, preserves WebKit session)
        let listArg = cleanList.map { "'\($0)'" } ?? "null"
        let script = """
        (function() {
            window._morphPlaySeq = (window._morphPlaySeq || 0) + 1;
            var mySeq = window._morphPlaySeq;
            var vReset = (typeof window._morphGetActiveVideo === 'function') ? window._morphGetActiveVideo() : document.querySelector('video');
            if (vReset) { vReset._morphEndedNotified = false; }
            window._morphUserPaused = false;
            window._morphPauseLockoutUntil = 0;
            window._morphResumeLockoutUntil = Date.now() + 2500;
            if (window._morphEndedFallbackTimer) {
                clearTimeout(window._morphEndedFallbackTimer);
                window._morphEndedFallbackTimer = null;
            }
            if (typeof window._morphResumeAudioContexts === 'function') {
                window._morphResumeAudioContexts();
            }
            var vid = '\(vid)';
            var listId = \(listArg);
            
            var p = document.getElementById('movie_player') || document.querySelector('#movie_player');
            var played = false;
            if (p) {
                try {
                    if (typeof p.loadVideoById === 'function') {
                        // Direct Song Guarantee: never let RDAMVM automix radio hijack or reorder the first song played!
                        if (listId && listId.length > 0 && listId.indexOf('RDAMVM') === -1) {
                            try {
                                p.loadVideoById({ videoId: vid, list: listId });
                            } catch(e1) {
                                p.loadVideoById(vid);
                            }
                        } else {
                            p.loadVideoById(vid);
                        }
                        played = true;
                    } else if (typeof p.loadVideoByPlayerVars === 'function') {
                        if (listId && listId.length > 0 && listId.indexOf('RDAMVM') === -1) {
                            p.loadVideoByPlayerVars({ videoId: vid, list: listId });
                        } else {
                            p.loadVideoByPlayerVars({ videoId: vid });
                        }
                        played = true;
                    }
                    if (typeof p.playVideo === 'function') {
                        p.playVideo();
                    }
                    var v = (typeof window._morphGetActiveVideo === 'function') ? window._morphGetActiveVideo() : document.querySelector('video');
                    if (v && v.paused && !window._morphWasAdPlaying) {
                        var wasMuted = v.muted;
                        window._morphIntendedPreUnlockMuted = wasMuted;
                        window._morphAutoplayUnlocking = true;
                        var pr = v.play();
                        if (pr !== undefined) {
                            pr.then(function() {
                                window._morphAutoplayUnlocking = false;
                            }).catch(function() {
                                v.muted = true;
                                v.play().then(function() {
                                    setTimeout(function() {
                                        if (!window._morphWasAdPlaying) { v.muted = wasMuted; }
                                        window._morphAutoplayUnlocking = false;
                                    }, 150);
                                }).catch(function() {
                                    window._morphAutoplayUnlocking = false;
                                });
                            });
                        } else {
                            window._morphAutoplayUnlocking = false;
                        }
                    }
                    if (vid && typeof p.loadVideoById === 'function') {
                        setTimeout(function() {
                            if (window._morphPlaySeq !== mySeq || window._morphUserPaused) return;
                            try {
                                var vd = (typeof p.getVideoData === 'function') ? p.getVideoData() : null;
                                var curVid = vd && vd.video_id ? vd.video_id : '';
                                if (curVid !== vid) {
                                    p.loadVideoById(vid);
                                    if (typeof p.playVideo === 'function') { p.playVideo(); }
                                }
                            } catch(ev) {}
                        }, 450);
                    }
                    if (typeof window._morphStartTransitionWatchdog === 'function') {
                        window._morphStartTransitionWatchdog();
                    }
                    if (typeof window.morphSendUpdate === 'function') {
                        setTimeout(function() { window.morphSendUpdate(true); }, 250);
                    }
                    return true;
                } catch(e) {}
            }
            
            // 2. Fallback: Trigger Polymer client-side link navigation if movie_player API is not yet loaded
            if (!played) {
                try {
                    var watchPath = '/watch?v=' + encodeURIComponent(vid) + (listId ? ('&list=' + encodeURIComponent(listId)) : '');
                    var appEl = document.querySelector('ytmusic-app');
                    if (appEl && typeof appEl.navigate === 'function') {
                        var ep = listId ? { videoId: vid, playlistId: listId } : { videoId: vid };
                        appEl.navigate({ watchEndpoint: ep });
                        played = true;
                    } else {
                        var link = document.createElement('a');
                        link.className = 'yt-simple-endpoint';
                        link.href = watchPath;
                        if (appEl) {
                            appEl.appendChild(link);
                        } else {
                            document.body.appendChild(link);
                        }
                        link.click();
                        link.remove();
                        played = true;
                    }
                } catch(eNav) {}
            }
            if (!played) {
                // Fallback inside page: navigate to absolute canonical URL (never relative, which throws SyntaxError in WebKit)
                var target = 'https://music.youtube.com/watch?v=' + encodeURIComponent(vid) + (listId ? ('&list=' + encodeURIComponent(listId)) : '');
                window.location.assign(target);
            }
            return false;
        })();
        """
        
        // If webView is already on music.youtube.com, evaluate the script
        isResumeRequested = true
        isPlaybackConfirmedInWebKit = false
        trackData.isPlaying = true
        if let host = webView.url?.host, host.hasSuffix("music.youtube.com") {
            evaluate(script)
            scheduleResumeRetries()
        } else {
            // Initial cold load: construct full watch URL and schedule retries for Polymer hydration
            var comps = URLComponents(string: "https://music.youtube.com/watch")!
            var items = [URLQueryItem(name: "v", value: vid)]
            if let l = cleanList, !l.isEmpty {
                items.append(URLQueryItem(name: "list", value: l))
            }
            comps.queryItems = items
            if let url = comps.url {
                webView.load(URLRequest(url: url))
                scheduleResumeRetries()
            }
        }
    }
    

    public func playPlaylistSong(index: Int) {
        trackData.isPlaying = true
        let script = """
        (function() {
            window._morphPlaySeq = (window._morphPlaySeq || 0) + 1;
            var mySeq = window._morphPlaySeq;
            var vReset = (typeof window._morphGetActiveVideo === 'function') ? window._morphGetActiveVideo() : document.querySelector('video');
            if (vReset) { vReset._morphEndedNotified = false; }
            window._morphUserPaused = false;
            window._morphPauseLockoutUntil = 0;
            window._morphResumeLockoutUntil = Date.now() + 2500;
            if (window._morphEndedFallbackTimer) {
                clearTimeout(window._morphEndedFallbackTimer);
                window._morphEndedFallbackTimer = null;
            }
            if (typeof window._morphResumeAudioContexts === 'function') {
                window._morphResumeAudioContexts();
            }
            var items = document.querySelectorAll('ytmusic-responsive-list-item-renderer');
            if (items && items.length > \(index)) {
                var target = items[\(index)];
                var playBtn = target.querySelector('#play-button, .play-button, ytmusic-play-button-renderer') || target;
                var inner = playBtn.querySelector('button, #button');
                (inner || playBtn).click();
                target.dispatchEvent(new MouseEvent('click', { bubbles: true, cancelable: true }));
            }
            if (typeof window.morphSendUpdate === 'function') {
                setTimeout(function() { window.morphSendUpdate(true); }, 350);
            }
        })();
        """
        evaluate(script)
        scheduleResumeRetries()
    }
    
    public func playEntirePlaylist() {
        trackData.isPlaying = true
        let script = """
        (function() {
            window._morphPlaySeq = (window._morphPlaySeq || 0) + 1;
            var mySeq = window._morphPlaySeq;
            var vReset = (typeof window._morphGetActiveVideo === 'function') ? window._morphGetActiveVideo() : document.querySelector('video');
            if (vReset) { vReset._morphEndedNotified = false; }
            window._morphUserPaused = false;
            window._morphPauseLockoutUntil = 0;
            window._morphResumeLockoutUntil = Date.now() + 2500;
            if (window._morphEndedFallbackTimer) {
                clearTimeout(window._morphEndedFallbackTimer);
                window._morphEndedFallbackTimer = null;
            }
            if (typeof window._morphResumeAudioContexts === 'function') {
                window._morphResumeAudioContexts();
            }
            var playBtn = document.querySelector('ytmusic-play-button-renderer #button, ytmusic-responsive-header-renderer #play-button, #play-button, tp-yt-paper-button.play-button');
            if (playBtn) {
                var inner = playBtn.querySelector('button, #button');
                (inner || playBtn).click();
            } else {
                var firstTrack = document.querySelector('ytmusic-responsive-list-item-renderer');
                if (firstTrack) {
                    var pBtn = firstTrack.querySelector('#play-button, .play-button');
                    (pBtn || firstTrack).click();
                }
            }
            if (typeof window.morphSendUpdate === 'function') {
                setTimeout(function() { window.morphSendUpdate(true); }, 350);
            }
        })();
        """
        evaluate(script)
        scheduleResumeRetries()
    }
    
    public func playSearch(query: String) {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let encoded = trimmed.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
              let url = URL(string: "https://music.youtube.com/search?q=\(encoded)") else { return }
        
        trackData.isPlaying = true
        self.webView.load(URLRequest(url: url))
        
        // Auto-click the first playable track or album in search results
        let autoPlayScript = """
        window._morphUserPaused = false;
        window._morphPauseLockoutUntil = 0;
        window._morphResumeLockoutUntil = Date.now() + 1400;
        var checkCount = 0;
        var checkInterval = setInterval(function() {
            checkCount++;
            var firstPlay = document.querySelector('ytmusic-responsive-list-item-renderer #play-button, ytmusic-shelf-renderer #play-button, ytmusic-two-row-item-renderer #play-button, ytmusic-play-button-renderer #button');
            if (firstPlay) {
                clearInterval(checkInterval);
                var inner = firstPlay.querySelector('button, #button');
                (inner || firstPlay).click();
            }
            if (checkCount > 30) {
                clearInterval(checkInterval);
            }
        }, 250);
        """
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in
            self?.evaluate(autoPlayScript)
        }
    }
    
    public func playVibe(_ vibe: String) {
        let query: String
        switch vibe.lowercased() {
        case "supermix", "my mix":
            query = "My Supermix"
        case "chill":
            query = "Chill Vibes"
        case "focus":
            query = "Deep Focus Study"
        case "lofi":
            query = "Lofi Hip Hop Beats"
        case "hits", "top hits":
            query = "Top Hits Today"
        default:
            query = vibe
        }
        playSearch(query: query)
    }
    
    public func evaluate(_ js: String) {
        self.lastEvaluatedScript = js
        self.onEvaluate?(js)
        let safeJS = js + "\n; true;"
        webView.evaluateJavaScript(safeJS) { _, error in
            if let error = error {
                let nsErr = error as NSError
                let detail = nsErr.userInfo["WKJavaScriptExceptionMessage"] as? String
                    ?? nsErr.userInfo["WKJavaScriptExceptionSourceURL"] as? String
                    ?? error.localizedDescription
                let line = nsErr.userInfo["WKJavaScriptExceptionLineNumber"] as? Int
                if let line = line {
                    print("[Morph YTM Engine Error]: \(detail) (line \(line))")
                } else {
                    print("[Morph YTM Engine Error]: \(detail)")
                }
            }
        }
    }
    
    private func injectPeriodicObserver() {
        guard let url = webView.url?.absoluteString, url.contains("music.youtube.com") else { return }
        let script = """
        if (!window._morphObserverInstalled) {
            window._morphObserverInstalled = true;
            setInterval(function() {
                var v = document.querySelector('video');
                if (v && !v.paused && typeof window.morphSendUpdate === 'function') {
                    window.morphSendUpdate();
                }
            }, 2000);
        }
        """
        evaluate(script)
    }
    
    // MARK: - NotchPanel View Hierarchy Attachment (Zero Ghost Windows)
    
    /// Attaches the engine's background webView to a hosting view (e.g. Morph's NotchPanel hostingView).
    /// This establishes webView.window != nil within Morph's actual UI window hierarchy,
    /// completely eliminating the need for an invisible, ghost NSWindow on the user's desktop screen.
    public func attachToHostingView(_ containerView: NSView) {
        self.webView.isHidden = false
        self.webView.alphaValue = 0.01
        if self.webView.superview !== containerView {
            self.webView.removeFromSuperview()
            // Keep webView inside the visible window bounds behind the opaque notch UI so macOS WebKit
            // never triggers offscreen/occluded "video low power mode restriction" or EnteringBackground suspension.
            self.webView.frame = NSRect(x: 0, y: 0, width: 120, height: 24)
            self.webView.autoresizingMask = []
            if let first = containerView.subviews.first {
                containerView.addSubview(self.webView, positioned: .below, relativeTo: first)
            } else {
                containerView.addSubview(self.webView)
            }
        }
    }
    
    // MARK: - Browser-Based Authentication & Tab Management
    
    public private(set) var didOpenBrowserForSignIn: Bool = false
    
    /// Opens the Google / YouTube Music sign-in page in the user's external web browser.
    /// Once signed in, the user can close the browser tab, and Morph will wire YouTube Music directly.
    public func openSignInInBrowser() {
        let signInURLString = "https://accounts.google.com/ServiceLogin?service=youtube&passive=true&continue=https%3A%2F%2Fmusic.youtube.com%2F"
        guard let url = URL(string: signInURLString) else { return }
        didOpenBrowserForSignIn = true
        openInSystemBrowser(url: url)
    }
    
    /// Closes any `music.youtube.com` or `accounts.google.com` tab in a running browser
    /// (Chrome, Brave, Edge, Arc, or Safari) that was opened for Morph's browser sign-in flow.
    public func closeBrowserSignInTabIfOpened() {
        guard didOpenBrowserForSignIn else { return }
        didOpenBrowserForSignIn = false
        guard !MorphEnvironment.isTestingEnvironment else { return }
        
        let chromiumBrowsers: [(bundleId: String, appName: String)] = [
            ("com.google.Chrome", "Google Chrome"),
            ("com.brave.Browser", "Brave Browser"),
            ("com.microsoft.edgemac", "Microsoft Edge"),
            ("company.thebrowser.Browser", "Arc")
        ].filter { !NSRunningApplication.runningApplications(withBundleIdentifier: $0.bundleId).isEmpty }
        
        for browser in chromiumBrowsers {
            let script = """
            tell application "\(browser.appName)"
                repeat with w in windows
                    repeat with t in tabs of w
                        set theURL to (URL of t as text)
                        if theURL contains "music.youtube.com" or theURL contains "accounts.google.com" then
                            close t
                            return true
                        end if
                    end repeat
                end repeat
                return false
            end tell
            """
            if MorphAppleScriptRunner.runBoolean(script, timeout: 2.5) {
                return
            }
        }
        
        let safariRunning = !NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.Safari").isEmpty
        if safariRunning {
            let safariScript = """
            tell application "Safari"
                repeat with w in windows
                    repeat with t in tabs of w
                        set theURL to (URL of t as text)
                        if theURL contains "music.youtube.com" or theURL contains "accounts.google.com" then
                            close t
                            return true
                        end if
                    end repeat
                end repeat
                return false
            end tell
            """
            _ = MorphAppleScriptRunner.runBoolean(safariScript, timeout: 2.5)
        }
    }
    
    /// Opens YouTube Music directly in the external web browser.
    public func openYouTubeMusicInBrowser() {
        guard let url = URL(string: kYTMURL) else { return }
        openInSystemBrowser(url: url)
    }
    
    private func openInSystemBrowser(url: URL) {
        guard !MorphEnvironment.isTestingEnvironment else { return }
        
        // Reuse existing browser tab if one is already open to decrease tab clutter
        if reuseExistingBrowserTabIfPossible(targetURL: url) {
            return
        }
        
        if let defaultBrowserAppURL = NSWorkspace.shared.urlForApplication(toOpen: url) {
            let config = NSWorkspace.OpenConfiguration()
            config.activates = false
            NSWorkspace.shared.open([url], withApplicationAt: defaultBrowserAppURL, configuration: config, completionHandler: nil)
        } else {
            NSWorkspace.shared.open(url)
        }
    }
    
    @discardableResult
    private func reuseExistingBrowserTabIfPossible(targetURL: URL) -> Bool {
        // 1. Google Chrome
        let chromeScript = """
        tell application "Google Chrome"
            repeat with w in windows
                set tabIndex to 1
                repeat with t in tabs of w
                    set theURL to (URL of t as text)
                    if theURL contains "music.youtube.com" or theURL contains "accounts.google.com" then
                        set URL of t to "\(targetURL.absoluteString)"
                        set active tab index of w to tabIndex
                        set index of w to 1
                        activate
                        return true
                    end if
                    set tabIndex to tabIndex + 1
                end repeat
            end repeat
            return false
        end tell
        """
        
        if MorphAppleScriptRunner.runBoolean(chromeScript, timeout: 2.5) {
            return true
        }
        
        // 2. Safari
        let safariScript = """
        tell application "Safari"
            repeat with w in windows
                set tabIndex to 1
                repeat with t in tabs of w
                    set theURL to (URL of t as text)
                    if theURL contains "music.youtube.com" or theURL contains "accounts.google.com" then
                        set URL of t to "\(targetURL.absoluteString)"
                        set current tab of w to t
                        set index of w to 1
                        activate
                        return true
                    end if
                    set tabIndex to tabIndex + 1
                end repeat
            end repeat
            return false
        end tell
        """
        
        if MorphAppleScriptRunner.runBoolean(safariScript, timeout: 2.5) {
            return true
        }
        
        return false
    }
    
    /// Synchronizes cookies and session state from an active YouTube Music tab in Chrome or Safari,
    /// injecting them into Morph's WKWebsiteDataStore so the user can close their browser tab
    /// and control YouTube Music directly from Morph itself.
    public func syncSessionFromBrowser() {
        guard !MorphEnvironment.isTestingEnvironment else { return }
        
        let chromiumBrowsers: [(bundleId: String, appName: String)] = [
            ("com.google.Chrome", "Google Chrome"),
            ("com.brave.Browser", "Brave Browser"),
            ("com.microsoft.edgemac", "Microsoft Edge"),
            ("company.thebrowser.Browser", "Arc")
        ].filter { !NSRunningApplication.runningApplications(withBundleIdentifier: $0.bundleId).isEmpty }
        let safariRunning = !NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.Safari").isEmpty
        
        guard !chromiumBrowsers.isEmpty || safariRunning else { return }
        
        Task.detached(priority: .utility) { [weak self] in
            guard let self = self else { return }
            
            let accountEmailJS = "(function() { try { var el = document.querySelector('button#avatar-btn, img#avatar-btn'); var aria = el ? (el.getAttribute('aria-label')||'') : ''; var m = aria.match(/[a-zA-Z0-9._%+-]+@[a-zA-Z0-9.-]+\\\\.[a-zA-Z]{2,}/); if (m) return m[0]; if (window.ytcfg && typeof window.ytcfg.get === 'function') { var em = window.ytcfg.get('USER_EMAIL'); if (em && em.indexOf('@') !== -1) return em; } var urlM = window.location.href.match(/[?&]authuser=([^&]+)/); if (urlM) { var d = decodeURIComponent(urlM[1]); if (d.indexOf('@') !== -1) return d; } } catch(e){} return ''; })()"
            
            var rawCookies = ""
            var browserEmail = ""
            
            // Check running Chromium-based browsers (Chrome, Brave, Edge, Arc)
            for browser in chromiumBrowsers {
                let cookieScript = """
                tell application "\(browser.appName)"
                    repeat with w in windows
                        repeat with t in tabs of w
                            if (URL of t) contains "music.youtube.com" then
                                try
                                    return execute t javascript "document.cookie"
                                end try
                            end if
                        end repeat
                    end repeat
                    return ""
                end tell
                """
                let cookies = MorphAppleScriptRunner.run(cookieScript, timeout: 2.5) ?? ""
                if !cookies.isEmpty {
                    rawCookies = cookies
                    let emailScript = """
                    tell application "\(browser.appName)"
                        repeat with w in windows
                            repeat with t in tabs of w
                                if (URL of t) contains "music.youtube.com" then
                                    try
                                        return execute t javascript "\(accountEmailJS)"
                                    end try
                                end if
                            end repeat
                        end repeat
                        return ""
                    end tell
                    """
                    browserEmail = (MorphAppleScriptRunner.run(emailScript, timeout: 2.0) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                    break
                }
            }
            
            // Check Safari if no Chromium browser had cookies
            if rawCookies.isEmpty && safariRunning {
                let safariCookieScript = """
                tell application "Safari"
                    repeat with w in windows
                        repeat with t in tabs of w
                            if (URL of t) contains "music.youtube.com" then
                                try
                                    return do JavaScript "document.cookie" in t
                                end try
                            end if
                        end repeat
                    end repeat
                    return ""
                end tell
                """
                rawCookies = MorphAppleScriptRunner.run(safariCookieScript, timeout: 2.5) ?? ""
                if !rawCookies.isEmpty {
                    let safariAccountScript = """
                    tell application "Safari"
                        repeat with w in windows
                            repeat with t in tabs of w
                                if (URL of t) contains "music.youtube.com" then
                                    try
                                        return do JavaScript "\(accountEmailJS)" in t
                                    end try
                                end if
                            end repeat
                        end repeat
                        return ""
                    end tell
                    """
                    browserEmail = (MorphAppleScriptRunner.run(safariAccountScript, timeout: 2.0) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                }
            }
            
            guard !rawCookies.isEmpty else { return }
            
            // Parse cookies string ("key=value; key2=val2")
            let cookiePairs = rawCookies.components(separatedBy: ";")
            let cookieStore = await MainActor.run { WKWebsiteDataStore.default().httpCookieStore }
            var hasRealAuthCookie = false
            
            for pair in cookiePairs {
                let parts = pair.components(separatedBy: "=")
                guard parts.count >= 2 else { continue }
                let name = parts[0].trimmingCharacters(in: .whitespacesAndNewlines)
                let value = parts.dropFirst().joined(separator: "=").trimmingCharacters(in: .whitespacesAndNewlines)
                guard !name.isEmpty, !value.isEmpty else { continue }
                
                if name == "SAPISID" || name == "__Secure-3PAPISID" || name == "__Secure-1PAPISID" || name == "SSID" || name == "LOGIN_INFO" {
                    hasRealAuthCookie = true
                }
                
                let domain = name.hasPrefix("__Host-") ? "music.youtube.com" : ".youtube.com"
                let props: [HTTPCookiePropertyKey: Any] = [
                    .name: name,
                    .value: value,
                    .domain: domain,
                    .path: "/",
                    .secure: "TRUE"
                ]
                if let cookie = HTTPCookie(properties: props) {
                    await cookieStore.setCookie(cookie)
                }
            }
            
            await MainActor.run {
                if hasRealAuthCookie {
                    self.isSignedIn = true
                    if !browserEmail.isEmpty && browserEmail.contains("@") {
                        self.userEmail = browserEmail
                        YTMProfileManager.shared.handleDetectedEmail(browserEmail)
                        self.activeProfile = YTMProfileManager.shared.activeProfile
                    }
                    Task { @MainActor [weak self] in
                        guard let self = self else { return }
                        if self.userEmail == nil || self.userEmail?.isEmpty == true {
                            _ = await self.fetchAccountInfo()
                        }
                        self.loadHome(for: self.activeProfile)
                        try? await Task.sleep(nanoseconds: 600_000_000)
                        self.fetchRealUserPlaylists()
                        self.fetchQuickPicks()
                    }
                } else {
                    // If HttpOnly credentials were not returned by document.cookie, check existing WK website data store cookies
                    self.checkAuthCookies()
                }
            }
        }
    }
    
    // MARK: - Dedicated YouTube Music Authentication Window (Compact, Modern & Native)
    @discardableResult
    public func ensurePlayerWindow() -> NSWindow {
        if let win = playerWindow {
            return win
        }
        let win = NSWindow(
            contentRect: NSRect(x: 100, y: 100, width: 540, height: 720),
            styleMask: [.titled, .closable, .miniaturizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        win.title = "Connect YouTube Music — Morph"
        win.titlebarAppearsTransparent = true
        win.titleVisibility = .hidden
        win.isReleasedWhenClosed = false
        win.isMovableByWindowBackground = true
        // Guarantee the sign-in modal floats ABOVE Morph Island (.popUpMenu is 101, so level 103 ensures it is never trapped behind Morph)
        win.level = NSWindow.Level(rawValue: NSWindow.Level.popUpMenu.rawValue + 2)
        win.backgroundColor = NSColor(red: 0.08, green: 0.07, blue: 0.12, alpha: 1.0)
        win.hasShadow = true
        
        let delegate = PlayerWindowDelegate { [weak self] in
            self?.hidePlayerWindow()
        }
        self.windowDelegate = delegate
        win.delegate = delegate
        
        // Build Container with Top Auth Toolbar + Web View + Liquid Glass Backdrop
        let container = NSView(frame: NSRect(x: 0, y: 0, width: 540, height: 720))
        container.autoresizingMask = [.width, .height]
        container.wantsLayer = true
        container.layer?.cornerRadius = 18
        container.layer?.masksToBounds = true
        
        // Liquid glass backdrop effect
        let visualEffect = NSVisualEffectView(frame: NSRect(x: 0, y: 0, width: 540, height: 720))
        visualEffect.autoresizingMask = [.width, .height]
        visualEffect.material = .hudWindow
        visualEffect.blendingMode = .behindWindow
        visualEffect.state = .active
        container.addSubview(visualEffect)
        
        // Auth Toolbar Hosting View (Height: 52 pt)
        let toolbarView = NSHostingView(rootView: MorphMusicAuthToolbarView(engine: self, onClose: { [weak self] in
            self?.hidePlayerWindow()
        }))
        toolbarView.frame = NSRect(x: 0, y: 720 - 52, width: 540, height: 52)
        toolbarView.autoresizingMask = [.width, .minYMargin]
        
        // Web View (Height: 668 pt)
        self.webView.alphaValue = 1.0
        self.webView.isHidden = false
        self.webView.frame = NSRect(x: 0, y: 0, width: 540, height: 720 - 52)
        self.webView.autoresizingMask = [.width, .height]
        
        container.addSubview(self.webView)
        container.addSubview(toolbarView)
        
        // Morph Liquid Glass Success Overlay (540 x 720)
        let successHosting = NSHostingView(rootView: MorphAuthSuccessContainerView(engine: self, onDismiss: { [weak self] in
            self?.completeSignInDismissal()
        }))
        successHosting.frame = NSRect(x: 0, y: 0, width: 540, height: 720)
        successHosting.autoresizingMask = [.width, .height]
        container.addSubview(successHosting)
        
        win.contentView = container
        win.center()
        
        win.alphaValue = 1.0
        win.ignoresMouseEvents = false
        
        self.playerWindow = win
        return win
    }
    
    public func showPlayerWindow() {
        guard !MorphEnvironment.isTestingEnvironment else { return }
        self.isAuthSuccessShowing = false
        self.webView.alphaValue = 1.0
        self.webView.isHidden = false
        let win = ensurePlayerWindow()
        // Ensure frontmost z-order above Morph Island
        win.level = NSWindow.Level(rawValue: NSWindow.Level.popUpMenu.rawValue + 2)
        win.center()
        win.ignoresMouseEvents = false
        win.alphaValue = 1.0
        win.makeKeyAndOrderFront(nil)
        win.orderFrontRegardless()
        NSApp.activate(ignoringOtherApps: true)
        self.isPlayerWindowVisible = true
        // Smoothly collapse Morph Island so the user's attention is focused on the login window
        MorphController.shared?.model.setGlassIslandState(.idle)
    }
    
    public func hidePlayerWindow() {
        if let win = playerWindow {
            win.orderOut(nil)
            // Re-attach webView back to NotchPanel offscreen so background playback continues seamlessly
            if let hostingView = MorphController.shared?.hostingView {
                attachToHostingView(hostingView)
            }
        }
        self.isPlayerWindowVisible = false
        self.isAuthSuccessShowing = false
    }
    
    /// Triggers an Apple-grade Liquid Glass success screen inside the sign-in modal before smoothly closing
    public func triggerAuthSuccessAnimation() {
        guard !isAuthSuccessShowing else { return }
        self.isWaitingForSignInCompletion = false
        withAnimation(.spring(response: 0.38, dampingFraction: 0.8)) {
            self.isAuthSuccessShowing = true
        }
        MorphHaptics.levelChange()
        
        // Ensure fresh data is immediately fetched from YouTube Music
        self.lastLibrarySync = nil
        self.lastQuickPicksSync = nil
        self.fetchRealUserPlaylists()
        self.fetchQuickPicks()
        
        // Hold Morph success confirmation screen for 2.0s before smoothly dismissing
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) { [weak self] in
            guard let self = self, self.isAuthSuccessShowing else { return }
            self.completeSignInDismissal()
        }
    }
    
    /// Completes the sign-in flow by closing the modal and opening Morph Island directly to Music
    public func completeSignInDismissal() {
        hidePlayerWindow()
        self.isAuthSuccessShowing = false
        if let ctrl = MorphController.shared {
            attachToHostingView(ctrl.hostingView)
            ctrl.model.media.isInlineSignInActive = false
            ctrl.model.openFeature(.music)
        }
    }
    
    public func togglePlayerWindow() {
        if isPlayerWindowVisible {
            hidePlayerWindow()
        } else {
            showPlayerWindow()
        }
    }
    
    // MARK: - Chrome Stealth Fingerprint Script (Injected at .atDocumentStart)
    var chromeStealthJavaScript: String {
        return """
        (function() {
            var host = (window.location && window.location.hostname) ? window.location.hostname : '';
            if (!host.endsWith('youtube.com') && !host.endsWith('googlevideo.com') && host !== 'youtube.com') {
                return;
            }
            // 1. Emulate standard window.chrome namespace
            if (!window.chrome) {
                window.chrome = {
                    app: {
                        isInstalled: false,
                        InstallState: { DISABLED: 'disabled', INSTALLED: 'installed', NOT_INSTALLED: 'not_installed' },
                        RunningState: { CANNOT_RUN: 'cannot_run', READY_TO_RUN: 'ready_to_run', RUNNING: 'running' }
                    },
                    runtime: {
                        OnInstalledReason: {},
                        OnRestartRequiredReason: {},
                        PlatformArch: { ARM: 'arm', X86_64: 'x86_64' },
                        PlatformNaclArch: {},
                        PlatformOs: { MAC: 'mac' },
                        RequestUpdateCheckStatus: {}
                    },
                    loadTimes: function() {
                        return {
                            requestTime: performance.now() / 1000,
                            startLoadTime: performance.now() / 1000,
                            commitLoadTime: performance.now() / 1000,
                            finishDocumentLoadTime: performance.now() / 1000,
                            firstPaintTime: performance.now() / 1000,
                            finishLoadTime: performance.now() / 1000,
                            wasFetchedViaSpdy: true,
                            wasNpnNegotiated: true,
                            npnNegotiatedProtocol: 'h2',
                            wasAlternateProtocolAvailable: false,
                            connectionInfo: 'h2'
                        };
                    },
                    csi: function() {
                        return {
                            startE: Date.now(),
                            onloadT: Date.now(),
                            pageT: performance.now(),
                            tran: 15
                        };
                    }
                };
            }
            
            // 2. Set vendor to 'Google Inc.'
            try {
                Object.defineProperty(navigator, 'vendor', {
                    get: function() { return 'Google Inc.'; },
                    configurable: true
                });
            } catch(e) {}
            
            // 3. Ensure webdriver is false (not automated)
            try {
                Object.defineProperty(navigator, 'webdriver', {
                    get: function() { return false; },
                    configurable: true
                });
            } catch(e) {}
            
            // 4. Emulate navigator.userAgentData client hints
            try {
                if (!navigator.userAgentData) {
                    Object.defineProperty(navigator, 'userAgentData', {
                        get: function() {
                            return {
                                brands: [
                                    { brand: 'Chromium', version: '131' },
                                    { brand: 'Google Chrome', version: '131' },
                                    { brand: 'Not_A Brand', version: '24' }
                                ],
                                mobile: false,
                                platform: 'macOS',
                                getHighEntropyValues: function(hints) {
                                    return Promise.resolve({
                                        architecture: 'arm',
                                        bitness: '64',
                                        brands: [
                                            { brand: 'Chromium', version: '131' },
                                            { brand: 'Google Chrome', version: '131' },
                                            { brand: 'Not_A Brand', version: '24' }
                                        ],
                                        mobile: false,
                                        model: '',
                                        platform: 'macOS',
                                        platformVersion: '15.0.0',
                                        uaFullVersion: '131.0.6778.86'
                                    });
                                }
                            };
                        },
                        configurable: true
                    });
                }
            } catch(e) {}
            
            // 5. Emulate standard Chrome plugins
            try {
                if (!navigator.plugins || navigator.plugins.length === 0) {
                    var fakePlugins = [
                        { name: 'Chrome PDF Plugin', filename: 'internal-pdf-viewer', description: 'Portable Document Format' },
                        { name: 'Chrome PDF Viewer', filename: 'mhjfbmdgcfjbbpaeojofohoefgiehjai', description: '' }
                    ];
                    fakePlugins.item = function(i) { return this[i]; };
                    fakePlugins.namedItem = function(name) {
                        for (var i = 0; i < this.length; i++) {
                            if (this[i].name === name) return this[i];
                        }
                        return null;
                    };
                    fakePlugins.refresh = function() {};
                    Object.defineProperty(navigator, 'plugins', {
                        get: function() { return fakePlugins; },
                        configurable: true
                    });
                }
            } catch(e) {}
            
            // 6. Track Web Audio API AudioContexts so Morph can resume suspended contexts on F8 resume
            try {
                window._morphAudioContexts = window._morphAudioContexts || [];
                window._morphResumeAudioContexts = function() {
                    try {
                        var list = window._morphAudioContexts || [];
                        for (var i = 0; i < list.length; i++) {
                            var ctx = list[i];
                            if (ctx && ctx.state === 'suspended' && typeof ctx.resume === 'function') {
                                ctx.resume().catch(function(){});
                            }
                        }
                    } catch(e) {}
                };
                var _morphWrapAudioCtx = function(OrigCtor) {
                    if (!OrigCtor || OrigCtor._morphWrapped) return OrigCtor;
                    var Wrapped = function() {
                        var instance = Reflect.construct(OrigCtor, arguments, new.target || Wrapped);
                        try {
                            if (window._morphAudioContexts.length > 8) {
                                window._morphAudioContexts.shift();
                            }
                            window._morphAudioContexts.push(instance);
                        } catch(e) {}
                        return instance;
                    };
                    Wrapped.prototype = OrigCtor.prototype;
                    try { Object.setPrototypeOf(Wrapped, OrigCtor); } catch(e) {}
                    Wrapped._morphWrapped = true;
                    return Wrapped;
                };
                if (typeof window.AudioContext === 'function') {
                    window.AudioContext = _morphWrapAudioCtx(window.AudioContext);
                }
                if (typeof window.webkitAudioContext === 'function') {
                    window.webkitAudioContext = _morphWrapAudioCtx(window.webkitAudioContext);
                }
            } catch(e) {}
            
            // 7. Ensure document is never considered hidden by YouTube background tab throttling
            try {
                Object.defineProperty(document, 'hidden', {
                    get: function() { return false; },
                    configurable: true
                });
                Object.defineProperty(document, 'visibilityState', {
                    get: function() { return 'visible'; },
                    configurable: true
                });
            } catch(e) {}
            
            // 8. Zero-Ad Guarantee: YouTube Music API Player Response Sanitizer & Fast-Forward
            try {
                function sanitizePlayerResponse(obj) {
                    if (!obj || typeof obj !== 'object') return obj;
                    try {
                        if (obj.adPlacements) delete obj.adPlacements;
                        if (obj.adSlots) delete obj.adSlots;
                        if (obj.playerAds) delete obj.playerAds;
                        if (obj.adBreakHeartbeatParams) delete obj.adBreakHeartbeatParams;
                        if (obj.playbackTracking && obj.playbackTracking.videostatsPlaybackUrl) {
                            delete obj.playbackTracking.videostatsPlaybackUrl;
                        }
                    } catch(e) {}
                    return obj;
                }

                // Monkeypatch window.fetch for /youtubei/v1/player
                if (typeof window.fetch === 'function') {
                    var origFetch = window.fetch;
                    window.fetch = function() {
                        var url = arguments[0];
                        var urlStr = (typeof url === 'string') ? url : (url && url.url ? url.url : '');
                        if (urlStr && urlStr.indexOf('/youtubei/v1/player') !== -1) {
                            return origFetch.apply(this, arguments).then(function(res) {
                                try {
                                    return res.clone().json().then(function(json) {
                                        sanitizePlayerResponse(json);
                                        return new Response(JSON.stringify(json), {
                                            status: res.status,
                                            statusText: res.statusText,
                                            headers: res.headers
                                        });
                                    }).catch(function() { return res; });
                                } catch(e) {
                                    return res;
                                }
                            });
                        }
                        return origFetch.apply(this, arguments);
                    };
                }

                // Monkeypatch XMLHttpRequest for /youtubei/v1/player
                if (typeof window.XMLHttpRequest === 'function') {
                    var origOpen = XMLHttpRequest.prototype.open;
                    var origSend = XMLHttpRequest.prototype.send;
                    XMLHttpRequest.prototype.open = function(method, url) {
                        this._morphReqUrl = url;
                        return origOpen.apply(this, arguments);
                    };
                    XMLHttpRequest.prototype.send = function() {
                        if (this._morphReqUrl && typeof this._morphReqUrl === 'string' && this._morphReqUrl.indexOf('/youtubei/v1/player') !== -1) {
                            var self = this;
                            var origGetter = Object.getOwnPropertyDescriptor(XMLHttpRequest.prototype, 'responseText');
                            if (origGetter && origGetter.get) {
                                Object.defineProperty(self, 'responseText', {
                                    get: function() {
                                        var raw = origGetter.get.call(self);
                                        try {
                                            var parsed = JSON.parse(raw);
                                            sanitizePlayerResponse(parsed);
                                            return JSON.stringify(parsed);
                                        } catch(e) {
                                            return raw;
                                        }
                                    },
                                    configurable: true
                                });
                            }
                            var origRespGetter = Object.getOwnPropertyDescriptor(XMLHttpRequest.prototype, 'response');
                            if (origRespGetter && origRespGetter.get) {
                                Object.defineProperty(self, 'response', {
                                    get: function() {
                                        var rawResp = origRespGetter.get.call(self);
                                        try {
                                            if (typeof rawResp === 'string') {
                                                var parsedStr = JSON.parse(rawResp);
                                                sanitizePlayerResponse(parsedStr);
                                                return JSON.stringify(parsedStr);
                                            } else if (rawResp && typeof rawResp === 'object') {
                                                sanitizePlayerResponse(rawResp);
                                                return rawResp;
                                            }
                                        } catch(e) {}
                                        return rawResp;
                                    },
                                    configurable: true
                                });
                            }
                        }
                        return origSend.apply(this, arguments);
                    };
                }

                // Intercept window.ytInitialPlayerResponse
                var _morphInitialResponse = window.ytInitialPlayerResponse;
                try {
                    Object.defineProperty(window, 'ytInitialPlayerResponse', {
                        get: function() { return _morphInitialResponse; },
                        set: function(val) {
                            _morphInitialResponse = sanitizePlayerResponse(val);
                        },
                        configurable: true
                    });
                } catch(e) {}

                // Active 0ms Video Fast-Forward & Audio Mute on HTMLMediaElement.prototype.play
                if (typeof HTMLMediaElement === 'function' && HTMLMediaElement.prototype) {
                    var origPlay = HTMLMediaElement.prototype.play;
                    HTMLMediaElement.prototype.play = function() {
                        try {
                            var moviePlayer = document.getElementById('movie_player') || document.querySelector('#movie_player, .html5-video-player');
                            var isAd = (moviePlayer && (moviePlayer.classList.contains('ad-showing') || moviePlayer.classList.contains('ad-interrupting'))) ||
                                       (this.src && (this.src.indexOf('&adformat=') !== -1 || this.src.indexOf('adformat=') !== -1 || this.src.indexOf('/pagead/') !== -1));
                            if (!isAd) {
                                var adShowingEl = document.querySelector('.ad-showing, .ad-interrupting');
                                if (adShowingEl && (adShowingEl.offsetParent !== null || adShowingEl.offsetWidth > 0)) {
                                    isAd = true;
                                }
                            }
                            if (isAd) {
                                if (window._morphPreAdMuted === null || window._morphPreAdMuted === undefined) {
                                    window._morphPreAdMuted = Boolean(this.muted);
                                }
                                this.muted = true;
                                this.playbackRate = 16.0;
                                if (isFinite(this.duration) && this.duration > 0) {
                                    this.currentTime = this.duration;
                                }
                                var skip = document.querySelector('.ytp-ad-skip-button, .ytp-ad-skip-button-modern, button.ytp-ad-skip-button, .ytp-skip-ad-button, .ytp-ad-skip-button-slot button');
                                if (skip) {
                                    try { skip.click(); } catch(se) {}
                                }
                            }
                        } catch(e) {}
                        return origPlay.apply(this, arguments);
                    };
                }
            } catch(e) {}
        })();
        """
    }
    
    // MARK: - Injected Player Observer JavaScript Code (.atDocumentEnd)
    var injectedPlayerObserverJavaScript: String {
        return """
        (function() {
            var host = (window.location && window.location.hostname) ? window.location.hostname : '';
            if (!host.endsWith('youtube.com') && host !== 'youtube.com') {
                return;
            }
            var _morphCachedPlaylists = [];
            var _morphCachedQuickPicks = [];
            var _morphLastHeavyScanTime = 0;
            var _morphLastPathname = '';
            var _morphLastValidTrackTitle = '';
            var _morphLastValidTrackArtist = '';
            var _morphLastValidTrackArt = null;
            var _morphLastValidTrackTime = 0;
            var _morphLastValidTrackDuration = 0;
            var _morphLastValidTrackVideoId = '';
            var _morphWasAdPlaying = false;
            window._morphWasAdPlaying = false;
            if (typeof window._morphPreAdMuted === 'undefined') window._morphPreAdMuted = null;
            var _morphAdSuppressedCount = 0;
            var _morphLastKnownAccountTier = 'unknown';

            window._morphGetActiveVideo = function() {
                var playerVideo = document.querySelector('#movie_player video, .html5-video-player video');
                if (playerVideo) return playerVideo;
                var all = document.querySelectorAll('video');
                for (var i = 0; i < all.length; i++) {
                    var cand = all[i];
                    if ((cand.src && cand.src.indexOf('blob:') === 0) || cand.readyState > 0 || (isFinite(cand.duration) && cand.duration > 0)) {
                        return cand;
                    }
                }
                return all.length > 0 ? all[0] : null;
            };

            function getTrackInfo(force) {
                var title = '';
                var artist = '';
                var art = null;
                
                // 1. First priority: navigator.mediaSession.metadata (Official, rock-solid)
                if (navigator.mediaSession && navigator.mediaSession.metadata) {
                    var m = navigator.mediaSession.metadata;
                    if (m.title) title = m.title;
                    if (m.artist) artist = m.artist;
                    if (m.artwork && m.artwork.length > 0) {
                        art = m.artwork[m.artwork.length - 1].src;
                    }
                }
                
                // 2. DOM fallback for title & artist
                if (!title) {
                    var titleEl = document.querySelector('ytmusic-player-bar .title') || 
                                  document.querySelector('.title.ytmusic-player-bar') ||
                                  document.querySelector('ytmusic-player-bar yt-formatted-string.title') ||
                                  document.querySelector('.middle-controls .title');
                    if (titleEl) title = (titleEl.innerText || titleEl.textContent || '').trim();
                }
                
                if (!artist) {
                    var bylineEl = document.querySelector('ytmusic-player-bar .byline') || 
                                   document.querySelector('.byline.ytmusic-player-bar') ||
                                   document.querySelector('ytmusic-player-bar yt-formatted-string.byline') ||
                                   document.querySelector('.middle-controls .byline');
                    if (bylineEl) artist = (bylineEl.innerText || bylineEl.textContent || '').trim();
                }
                
                if (!art) {
                    var imgEl = document.querySelector('ytmusic-player-bar .thumbnail img') || 
                                document.querySelector('#song-image img') || 
                                document.querySelector('ytmusic-player-bar img#img') ||
                                document.querySelector('ytmusic-player-bar .image img');
                    if (imgEl && imgEl.src && imgEl.src.indexOf('data:') !== 0) art = imgEl.src;
                }
                
                var videoEl = (typeof window._morphGetActiveVideo === 'function') ? window._morphGetActiveVideo() : document.querySelector('video');
                var playerEl = document.getElementById('movie_player') || document.querySelector('#movie_player');
                
                var videoId = '';
                try {
                    if (playerEl && typeof playerEl.getVideoData === 'function') {
                        var vd = playerEl.getVideoData();
                        if (vd && vd.video_id) videoId = vd.video_id;
                    }
                    if (!videoId) {
                        var mHref = window.location.href.match(/[?&]v=([a-zA-Z0-9_-]{11})/);
                        if (mHref) videoId = mHref[1];
                    }
                    if (!videoId) {
                        var qPlaying = document.querySelector('ytmusic-player-queue-item[selected], ytmusic-player-queue-item[play-state="playing"]');
                        if (qPlaying && qPlaying.data && qPlaying.data.playlistItemData) {
                            videoId = qPlaying.data.playlistItemData.videoId || '';
                        }
                    }
                } catch(ve) {}
                
                // Zero-Ad Guarantee: Detect if an advertisement is playing or interrupting
                var isAdPlaying = false;
                try {
                    var moviePlayer = playerEl || document.getElementById('movie_player') || document.querySelector('#movie_player, .html5-video-player');
                    if (moviePlayer) {
                        if (moviePlayer.classList.contains('ad-showing') || moviePlayer.classList.contains('ad-interrupting')) {
                            isAdPlaying = true;
                        }
                    }
                    if (!isAdPlaying && videoEl && videoEl.src) {
                        if (videoEl.src.indexOf('adformat=') !== -1 || videoEl.src.indexOf('&oad=') !== -1 || videoEl.src.indexOf('/pagead/') !== -1) {
                            isAdPlaying = true;
                        }
                    }
                    if (!isAdPlaying) {
                        var adOverlay = document.querySelector('ytmusic-player[ad-showing], .ad-showing, .ad-interrupting');
                        if (adOverlay && (adOverlay.offsetParent !== null || adOverlay.offsetWidth > 0)) {
                            isAdPlaying = true;
                        }
                    }
                    if (!isAdPlaying) {
                        var adText = document.querySelector('.ytp-ad-preview-text, .ytp-ad-text, .ytp-ad-text-overlay');
                        if (adText && ((adText.offsetParent !== null || adText.offsetWidth > 0) || ((adText.textContent || '').trim().length > 0 && moviePlayer && (moviePlayer.classList.contains('ad-showing') || moviePlayer.classList.contains('ad-interrupting'))))) {
                            isAdPlaying = true;
                        }
                    }
                    if (!isAdPlaying && playerEl && typeof playerEl.getAdState === 'function') {
                        try {
                            if (playerEl.getAdState() === 1) { isAdPlaying = true; }
                        } catch(eAdSt) {}
                    }
                } catch(e) {}
                
                if (isAdPlaying) {
                    // 1. Audio Mute: Capture pre-ad mute state once before muting so we never lose user mute state
                    if (!window._morphWasAdPlaying && (window._morphPreAdMuted === null || window._morphPreAdMuted === undefined)) {
                        window._morphPreAdMuted = window._morphAutoplayUnlocking
                            ? Boolean(window._morphIntendedPreUnlockMuted)
                            : (videoEl ? Boolean(videoEl.muted) : (playerEl && typeof playerEl.isMuted === 'function' ? Boolean(playerEl.isMuted()) : false));
                    }
                    if (videoEl && !videoEl.muted) {
                        videoEl.muted = true;
                    }
                    
                    // 2. Click skip button immediately if available
                    var skipBtn = document.querySelector('.ytp-ad-skip-button, .ytp-ad-skip-button-modern, button.ytp-ad-skip-button, .ytp-skip-ad-button, .ytp-ad-skip-button-container button, .ytp-ad-skip-button-slot button');
                    if (skipBtn) {
                        try { skipBtn.click(); } catch(se) {}
                    }
                    
                    // 3. Fast-forward video to finish the ad instantly
                    if (videoEl) {
                        try {
                            if (isFinite(videoEl.duration) && videoEl.duration > 0) {
                                videoEl.currentTime = videoEl.duration;
                            }
                            videoEl.playbackRate = 16.0;
                        } catch(fe) {}
                    }
                    
                    // 4. Auto-dismiss upsell/promo modals
                    var upsellDismiss = document.querySelectorAll(
                        'ytmusic-mealbar-promo-renderer #dismiss-button, ' +
                        'ytmusic-upsell-dialog-renderer #dismiss-button, ' +
                        'yt-mealbar-promo-renderer #dismiss-button, ' +
                        '.ytp-ad-overlay-close-button, ' +
                        'tp-yt-paper-dialog #dismiss-button'
                    );
                    for (var d = 0; d < upsellDismiss.length; d++) {
                        var ub = upsellDismiss[d];
                        if (ub && (ub.offsetParent !== null || ub.offsetWidth > 0)) {
                            var innerB = ub.querySelector('button, #button') || ub;
                            try { innerB.click(); } catch(de) {}
                        }
                    }
                    
                    // 5. Track metadata protection: preserve real song info (or clear for pre-roll ads)
                    title = _morphLastValidTrackTitle || '';
                    artist = _morphLastValidTrackArtist || '';
                    art = _morphLastValidTrackArt || null;
                    videoId = _morphLastValidTrackTitle ? (_morphLastValidTrackVideoId || '') : '';
                } else {
                    if (window._morphWasAdPlaying) {
                        if (videoEl) {
                            videoEl.muted = (window._morphPreAdMuted === true);
                            videoEl.playbackRate = 1.0;
                        }
                        window._morphPreAdMuted = null;
                        _morphAdSuppressedCount++;
                    }
                    if (title && title !== 'YouTube Music' && !/advertisement/i.test(title) && !/^\\s*ad\\s*$/i.test(title)) {
                        _morphLastValidTrackTitle = title;
                        _morphLastValidTrackArtist = artist;
                        _morphLastValidTrackArt = art;
                        if (videoId) _morphLastValidTrackVideoId = videoId;
                    }
                }
                _morphWasAdPlaying = isAdPlaying;
                window._morphWasAdPlaying = isAdPlaying;
                
                var isPlaying = false;
                if (window._morphUserPaused) {
                    isPlaying = false;
                } else if (playerEl && typeof playerEl.getPlayerState === 'function' && playerEl.getPlayerState() === 1) {
                    isPlaying = true;
                } else if (videoEl && !videoEl.paused && !videoEl.ended) {
                    isPlaying = true;
                } else if (navigator.mediaSession && navigator.mediaSession.playbackState) {
                    isPlaying = (navigator.mediaSession.playbackState === 'playing');
                }
                
                if (title && title !== 'YouTube Music') {
                    if (_morphLastKnownTitle && title !== _morphLastKnownTitle) {
                        window._morphPendingSeek = null;
                        if (_morphWasPlayingBeforeTransition || _morphTransitionPending) {
                            startTransitionWatchdog();
                            ensureActivePlayback();
                        }
                    }
                    _morphLastKnownTitle = title;
                }
                if (videoId) {
                    if (window._morphLastKnownVideoId && videoId !== window._morphLastKnownVideoId) {
                        window._morphPendingSeek = null;
                    }
                    window._morphLastKnownVideoId = videoId;
                }
                if (isPlaying && (videoEl ? videoEl.currentTime > 0 : true)) {
                    _morphWasPlayingBeforeTransition = true;
                    _morphTransitionPending = false;
                }
                
                var rawTime = (videoEl && isFinite(videoEl.currentTime) && videoEl.currentTime >= 0) ? videoEl.currentTime : NaN;
                if (!isFinite(rawTime) && playerEl && typeof playerEl.getCurrentTime === 'function') {
                    rawTime = playerEl.getCurrentTime();
                }
                var currentTime = (isFinite(rawTime) && rawTime >= 0) ? rawTime : 0;
                
                var rawDur = NaN;
                if (playerEl && typeof playerEl.getDuration === 'function') {
                    var pd = playerEl.getDuration();
                    if (isFinite(pd) && pd > 0) rawDur = pd;
                }
                if (!isFinite(rawDur) && videoEl && isFinite(videoEl.duration) && videoEl.duration > 0) {
                    rawDur = videoEl.duration;
                }
                var duration = (isFinite(rawDur) && rawDur > 0) ? rawDur : 0;
                if (duration > 0 && currentTime > duration) {
                    currentTime = duration;
                }
                
                if (isAdPlaying) {
                    currentTime = _morphLastValidTrackTitle ? _morphLastValidTrackTime : 0;
                    duration = _morphLastValidTrackTitle ? _morphLastValidTrackDuration : 0;
                } else {
                    if (window._morphPendingSeek) {
                        var ps = window._morphPendingSeek;
                        var psAge = Date.now() - (ps.ts || 0);
                        if (psAge < 2500) {
                            var diff = Math.abs(currentTime - ps.target);
                            if (diff <= 0.25 || (psAge > 250 && diff <= 1.5)) {
                                window._morphPendingSeek = null;
                            } else {
                                currentTime = ps.target;
                            }
                        } else {
                            window._morphPendingSeek = null;
                        }
                    }
                    if (title && title !== 'YouTube Music' && !/advertisement/i.test(title)) {
                        if (isFinite(currentTime) && currentTime >= 0) _morphLastValidTrackTime = currentTime;
                        if (isFinite(duration) && duration > 0) _morphLastValidTrackDuration = duration;
                    }
                }
                
                var rawVol = (videoEl && isFinite(videoEl.volume)) ? videoEl.volume : (playerEl && typeof playerEl.getVolume === 'function' ? (playerEl.getVolume() / 100) : 1.0);
                var volume = isFinite(rawVol) ? rawVol : 1.0;
                var isMuted = window._morphAutoplayUnlocking
                    ? Boolean(window._morphIntendedPreUnlockMuted)
                    : (isAdPlaying
                        ? (window._morphPreAdMuted === true)
                        : (videoEl ? Boolean(videoEl.muted) : (playerEl && typeof playerEl.isMuted === 'function' ? Boolean(playerEl.isMuted()) : false)));
                
                // Like / Dislike detection (exact selectors, never match Dislike as Like)
                var likeRenderer = document.querySelector('ytmusic-player-bar ytmusic-like-button-renderer') ||
                                   document.querySelector('ytmusic-like-button-renderer');
                var likeStatusAttr = likeRenderer ? (likeRenderer.getAttribute('like-status') || '').toUpperCase() : '';
                var likeBtn = likeRenderer
                    ? (likeRenderer.querySelector('#button-shape-like button') ||
                       likeRenderer.querySelector('#button-shape-like') ||
                       likeRenderer.querySelector('#like-button button') ||
                       likeRenderer.querySelector('#like-button') ||
                       likeRenderer.querySelector('.like button') ||
                       likeRenderer.querySelector('.like'))
                    : document.querySelector('#like-button-renderer yt-icon-button.like');
                if (!likeBtn && likeRenderer) {
                    var lrBtns = likeRenderer.querySelectorAll('button');
                    for (var lbi = 0; lbi < lrBtns.length; lbi++) {
                        var lLbl = (lrBtns[lbi].getAttribute('aria-label') || '').toLowerCase();
                        if (lLbl && lLbl.indexOf('dislike') === -1 && lLbl.indexOf('không thích') === -1 &&
                            (/\\blike\\b|\\bunlike\\b|remove like|thích/i.test(lLbl))) {
                            likeBtn = lrBtns[lbi];
                            break;
                        }
                    }
                }
                var dislikeBtn = likeRenderer
                    ? (likeRenderer.querySelector('#button-shape-dislike button') ||
                       likeRenderer.querySelector('#button-shape-dislike') ||
                       likeRenderer.querySelector('#dislike-button button') ||
                       likeRenderer.querySelector('#dislike-button') ||
                       likeRenderer.querySelector('.dislike button') ||
                       likeRenderer.querySelector('.dislike'))
                    : document.querySelector('#like-button-renderer yt-icon-button.dislike');
                if (!dislikeBtn && likeRenderer) {
                    var drBtns = likeRenderer.querySelectorAll('button');
                    for (var dbi = 0; dbi < drBtns.length; dbi++) {
                        var dLbl = (drBtns[dbi].getAttribute('aria-label') || '').toLowerCase();
                        if (dLbl && (/dislike|không thích|remove dislike/i.test(dLbl))) {
                            dislikeBtn = drBtns[dbi];
                            break;
                        }
                    }
                }
                
                var isLiked = (likeStatusAttr === 'LIKE');
                if (!likeStatusAttr && likeBtn) {
                    var innerLikeBtn = likeBtn.querySelector('button') || likeBtn;
                    isLiked = (likeBtn.getAttribute('aria-pressed') === 'true' || 
                               innerLikeBtn.getAttribute('aria-pressed') === 'true' ||
                               likeBtn.classList.contains('active') ||
                               likeBtn.getAttribute('aria-checked') === 'true');
                }
                
                var isDisliked = (likeStatusAttr === 'DISLIKE');
                if (!likeStatusAttr && dislikeBtn) {
                    var innerDislikeBtn = dislikeBtn.querySelector('button') || dislikeBtn;
                    isDisliked = (dislikeBtn.getAttribute('aria-pressed') === 'true' || 
                                  innerDislikeBtn.getAttribute('aria-pressed') === 'true' ||
                                  dislikeBtn.classList.contains('active') ||
                                  dislikeBtn.getAttribute('aria-checked') === 'true');
                }
                
                // Shuffle detection
                var shuffleBtn = document.querySelector('ytmusic-player-bar .shuffle') || 
                                 document.querySelector('#right-controls .shuffle') || 
                                 document.querySelector('.shuffle.ytmusic-player-bar') ||
                                 document.querySelector('tp-yt-paper-icon-button.shuffle') ||
                                 document.querySelector('ytmusic-player-bar [aria-label*="Shuffle" i]') ||
                                 document.querySelector('ytmusic-player-bar [aria-label*="xáo trộn" i]');
                var shuffleEnabled = shuffleBtn && !(shuffleBtn.disabled || shuffleBtn.getAttribute('aria-disabled') === 'true');
                var isShuffle = false;
                if (shuffleBtn) {
                    var innerShuffle = shuffleBtn.querySelector('button, #button') || (shuffleBtn.shadowRoot && shuffleBtn.shadowRoot.querySelector('button, #button')) || shuffleBtn;
                    var sTitle = (shuffleBtn.getAttribute('title') || shuffleBtn.getAttribute('aria-label') || innerShuffle.getAttribute('aria-label') || '').toLowerCase();
                    var sExplicitOff = /\\b(turn\\s+on\\s+shuffle|shuffle\\s+off)\\b/i.test(sTitle) || sTitle.indexOf('bật') !== -1;
                    var sExplicitOn = !sExplicitOff && (/\\b(turn\\s+off\\s+shuffle|shuffle\\s+(is\\s+)?on)\\b/i.test(sTitle) || sTitle.indexOf('tắt') !== -1);
                    isShuffle = (shuffleBtn.getAttribute('aria-pressed') === 'true' || 
                                 innerShuffle.getAttribute('aria-pressed') === 'true' ||
                                 shuffleBtn.classList.contains('active') ||
                                 sExplicitOn);
                }
                if (typeof window._morphTargetShuffle === 'boolean' && Date.now() < (window._morphShuffleLockoutUntil || 0)) {
                    isShuffle = window._morphTargetShuffle;
                } else if (shuffleEnabled) {
                    window._morphTargetShuffle = isShuffle;
                } else if (typeof window._morphTargetShuffle === 'boolean') {
                    isShuffle = window._morphTargetShuffle;
                } else {
                    window._morphTargetShuffle = isShuffle;
                }
                
                // Repeat detection
                var repeatBtn = document.querySelector('ytmusic-player-bar .repeat') || 
                                document.querySelector('#right-controls .repeat') || 
                                document.querySelector('.repeat.ytmusic-player-bar') ||
                                document.querySelector('tp-yt-paper-icon-button.repeat') ||
                                document.querySelector('ytmusic-player-bar [aria-label*="Repeat" i]') ||
                                document.querySelector('ytmusic-player-bar [aria-label*="lặp lại" i]');
                var repeatEnabled = repeatBtn && !(repeatBtn.disabled || repeatBtn.getAttribute('aria-disabled') === 'true');
                var repeatMode = 'off';
                if (repeatBtn) {
                    var innerRepeat = repeatBtn.querySelector('button, #button') || (repeatBtn.shadowRoot && repeatBtn.shadowRoot.querySelector('button, #button')) || repeatBtn;
                    var rText = ((repeatBtn.getAttribute('aria-label') || '') + ' ' + 
                                 (repeatBtn.getAttribute('title') || '') + ' ' + 
                                 (innerRepeat.getAttribute('aria-label') || '') + ' ' + 
                                 (innerRepeat.getAttribute('title') || '') + ' ' + 
                                 (repeatBtn.innerText || '')).toLowerCase();
                    var rPressed = repeatBtn.getAttribute('aria-pressed') === 'true' || 
                                   innerRepeat.getAttribute('aria-pressed') === 'true' ||
                                   repeatBtn.classList.contains('active');
                    if ((/\\brepeat\\s*(one|1)\\b/i.test(rText) || /\\b(one|1)\\b/i.test(rText) || rText.indexOf('một') !== -1) && !/\\bnone\\b/i.test(rText)) {
                        repeatMode = 'one';
                    } else if (/\\ball\\b/i.test(rText) || rText.indexOf('tất cả') !== -1 || (rPressed && !/\\b(off|none)\\b/i.test(rText))) {
                        repeatMode = 'all';
                    } else {
                        repeatMode = 'off';
                    }
                }
                if (window._morphTargetRepeatMode && Date.now() < (window._morphRepeatLockoutUntil || 0)) {
                    repeatMode = window._morphTargetRepeatMode;
                } else if (repeatEnabled) {
                    if (window._morphLastDomRepeatMode === undefined || repeatMode !== window._morphLastDomRepeatMode) {
                        window._morphLastDomRepeatMode = repeatMode;
                        window._morphTargetRepeatMode = repeatMode;
                        window._morphUserSetRepeatMode = false;
                    } else if (window._morphTargetRepeatMode) {
                        repeatMode = window._morphTargetRepeatMode;
                    }
                } else if (window._morphTargetRepeatMode) {
                    repeatMode = window._morphTargetRepeatMode;
                } else {
                    window._morphTargetRepeatMode = repeatMode;
                }
                
                // Playlist Queue extraction
                var queue = [];
                var seenQ = {};
                try {
                    var qItems = document.querySelectorAll('ytmusic-player-queue-item');
                    if (!qItems || qItems.length === 0) {
                        qItems = document.querySelectorAll('ytmusic-player-queue #contents ytmusic-player-queue-item');
                    }
                    if (qItems && qItems.length > 0) {
                        for (var i = 0; i < Math.min(qItems.length, 65); i++) {
                            var it = qItems[i];
                            var qSelected = it.hasAttribute('selected') || it.getAttribute('aria-selected') === 'true' || it.classList.contains('selected');
                            var qTitleEl = it.querySelector('.song-title') || it.querySelector('.title') || it.querySelector('yt-formatted-string.song-title');
                            var qArtistEl = it.querySelector('.byline') || it.querySelector('.artist') || it.querySelector('yt-formatted-string.byline');
                            var qDurEl = it.querySelector('.duration') || it.querySelector('yt-formatted-string.duration');
                            var qTitle = qTitleEl ? (qTitleEl.innerText || qTitleEl.textContent || '').trim() : '';
                            var qArtist = qArtistEl ? (qArtistEl.innerText || qArtistEl.textContent || '').trim() : '';
                            var qDur = qDurEl ? (qDurEl.innerText || qDurEl.textContent || '').trim() : '';
                            var qVid = '';
                            if (it.data && it.data.playlistItemData && it.data.playlistItemData.videoId) {
                                qVid = it.data.playlistItemData.videoId;
                            } else if (it.data && it.data.playlistPanelVideoRenderer && it.data.playlistPanelVideoRenderer.videoId) {
                                qVid = it.data.playlistPanelVideoRenderer.videoId;
                            } else if (it.__data && it.__data.data && it.__data.data.playlistPanelVideoRenderer && it.__data.data.playlistPanelVideoRenderer.videoId) {
                                qVid = it.__data.data.playlistPanelVideoRenderer.videoId;
                            }
                            if (!qVid) {
                                var qLink = it.querySelector('a[href*="watch?v="], a[href*="v="]');
                                if (qLink) {
                                    var qm = (qLink.getAttribute('href') || '').match(/[?&]v=([a-zA-Z0-9_-]{11})/);
                                    if (qm) qVid = qm[1];
                                }
                            }
                            if (!qVid) {
                                qVid = it.getAttribute('data-video-id') || it.getAttribute('video-id') || '';
                            }
                            var qImg = it.querySelector('img');
                            var qThumb = qImg ? (qImg.getAttribute('src') || qImg.src || null) : null;
                            if (qThumb && qThumb.indexOf('data:') === 0) qThumb = null;
                            if (qTitle) {
                                var normKey = qVid ? ('vid_' + qVid) : qTitle.toLowerCase().replace(/\\(.*\\)|\\[.*\\]/g, '').trim();
                                if (!seenQ[normKey]) {
                                    seenQ[normKey] = true;
                                    queue.push({
                                        id: '' + i,
                                        title: qTitle,
                                        artist: qArtist,
                                        duration: qDur,
                                        isPlaying: qSelected,
                                        videoId: qVid || null,
                                        thumbnailURL: qThumb
                                    });
                                }
                            }
                        }
                    }
                } catch(qe) {}
                
                // User Playlists extraction (Sidebar Guide + Page Shelves)
                var nowScan = Date.now();
                var pathChanged = (window.location.pathname !== _morphLastPathname);
                var shouldScanShelves = force || pathChanged || (nowScan - _morphLastHeavyScanTime > 30000) || (_morphCachedPlaylists.length === 0);
                
                var playlists = _morphCachedPlaylists;
                var quickPicks = _morphCachedQuickPicks;
                
                if (shouldScanShelves) {
                    _morphLastHeavyScanTime = nowScan;
                    _morphLastPathname = window.location.pathname;
                    var newPlaylists = [];
                    var newQuickPicks = [];
                    var seenPlaylists = {};
                    try {
                        // 1. Sidebar Guide Entries (strictly user playlists, never watch/video links)
                        var guideEntries = document.querySelectorAll('ytmusic-guide-entry-renderer, tp-yt-paper-item');
                        for (var g = 0; g < guideEntries.length; g++) {
                            var gel = guideEntries[g];
                            var gLink = gel.querySelector('a[href*="playlist?list="], a[href*="browse/VL"]') || gel.querySelector('a') || gel;
                            var gHref = gLink.getAttribute('href') || '';
                            if (gHref.indexOf('watch?v=') !== -1) continue;
                            var gTitleEl = gel.querySelector('yt-formatted-string.title') || gel.querySelector('.title') || gel.querySelector('tp-yt-paper-item') || gel;
                            var gTitle = gTitleEl ? (gTitleEl.innerText || gTitleEl.textContent || '').trim() : '';
                            
                            if (gHref.indexOf('playlist?list=') !== -1 || gHref.indexOf('browse/VL') !== -1) {
                                var gId = '';
                                var gMatch = gHref.match(/[?&]list=([^&]+)/);
                                if (gMatch) gId = gMatch[1];
                                else if (gHref.indexOf('browse/VL') !== -1) gId = gHref.split('browse/VL')[1].split('/')[0];
                                
                                // Eliminate radios, albums, and single songs
                                if (gId.indexOf('RD') === 0 || gId.indexOf('MPRE') === 0 || gId.indexOf('OLAK') === 0) continue;
                                if (gId.indexOf('PL') !== 0 && gId !== 'LM' && gId !== 'LL' && gId !== 'WL' && gId !== 'SE' && gId !== 'VLSE' && gId.indexOf('VLPL') !== 0 && gId !== 'VLLM') continue;
                                
                                var gImg = gel.querySelector('img');
                                var gThumb = gImg ? gImg.src : null;
                                
                                if (gTitle && gId && !seenPlaylists[gId]) {
                                    seenPlaylists[gId] = true;
                                    var bId = gId.indexOf('VL') === 0 ? gId : ('VL' + gId);
                                    newPlaylists.push({
                                        id: gId,
                                        title: gTitle,
                                        subtitle: 'Playlist',
                                        thumbnailURL: gThumb,
                                        browseId: bId
                                    });
                                }
                            }
                        }
                        
                        // 2. Playlists on page grids / shelves (strictly user playlists, never songs/radios)
                        var gridItems = document.querySelectorAll('ytmusic-two-row-item-renderer');
                        for (var gi = 0; gi < gridItems.length; gi++) {
                            var gEl = gridItems[gi];
                            var aEl = gEl.querySelector('a[href*="playlist?list="], a[href*="browse/VLPL"], a[href*="browse/VLLM"], a[href*="browse/VLSE"]');
                            if (!aEl) continue;
                            var aHref = aEl.getAttribute('href') || '';
                            if (aHref.indexOf('watch?v=') !== -1) continue;
                            var tEl = gEl.querySelector('.title a') || gEl.querySelector('.title') || gEl.querySelector('yt-formatted-string.title');
                            var tText = tEl ? (tEl.innerText || tEl.textContent || '').trim() : '';
                            var imgEl = gEl.querySelector('img');
                            var imgThumb = imgEl ? imgEl.src : null;
                            
                            var plId = '';
                            var plMatch = aHref.match(/[?&]list=([^&]+)/);
                            if (plMatch) plId = plMatch[1];
                            else if (aHref.indexOf('browse/VL') !== -1) plId = aHref.split('browse/VL')[1].split('/')[0];
                            
                            if (plId.indexOf('RD') === 0 || plId.indexOf('MPRE') === 0 || plId.indexOf('OLAK') === 0) continue;
                            if (plId.indexOf('PL') !== 0 && plId !== 'LM' && plId !== 'LL' && plId !== 'WL' && plId !== 'SE' && plId !== 'VLSE' && plId.indexOf('VLPL') !== 0 && plId !== 'VLLM') continue;
                            
                            if (plId && tText && !seenPlaylists[plId]) {
                                seenPlaylists[plId] = true;
                                var bId = plId.indexOf('VL') === 0 ? plId : ('VL' + plId);
                                newPlaylists.push({
                                    id: plId,
                                    title: tText,
                                    subtitle: 'Playlist',
                                    thumbnailURL: imgThumb,
                                    browseId: bId
                                });
                            }
                        }

                        // 3. Quick Picks extraction from Home feed
                        try {
                            var shelves = document.querySelectorAll('ytmusic-carousel-shelf-renderer, ytmusic-shelf-renderer');
                            var targetShelf = null;
                            // Pass 1: Prioritize explicit Quick Picks / Lựa chọn nhanh shelf
                            for (var s = 0; s < shelves.length; s++) {
                                var sh = shelves[s];
                                var headerEl = sh.querySelector('ytmusic-carousel-shelf-basic-header-renderer, ytmusic-shelf-basic-header-renderer, .header, #header') || sh;
                                var shHeaderText = (headerEl ? (headerEl.innerText || headerEl.textContent || '') : '').toLowerCase();
                                if (shHeaderText.indexOf('quick pick') !== -1 || shHeaderText.indexOf('lựa chọn nhanh') !== -1) {
                                    targetShelf = sh;
                                    break;
                                }
                            }
                            // Pass 2: If no explicit Quick Picks shelf, fallback only on home page root ('/')
                            if (!targetShelf && window.location.pathname === '/' && shelves.length > 0) {
                                for (var s2 = 0; s2 < shelves.length; s2++) {
                                    var sh2 = shelves[s2];
                                    var headerEl2 = sh2.querySelector('ytmusic-carousel-shelf-basic-header-renderer, ytmusic-shelf-basic-header-renderer, .header, #header') || sh2;
                                    var shHeaderText2 = (headerEl2 ? (headerEl2.innerText || headerEl2.textContent || '') : '').toLowerCase();
                                    if (shHeaderText2.indexOf('listen again') !== -1 || shHeaderText2.indexOf('start radio') !== -1 || s2 === 0) {
                                        targetShelf = sh2;
                                        break;
                                    }
                                }
                            }
                            if (targetShelf) {
                                var items = targetShelf.querySelectorAll('ytmusic-responsive-list-item-renderer, ytmusic-two-row-item-renderer');
                                for (var itIdx = 0; itIdx < Math.min(items.length, 25); itIdx++) {
                                    var itEl = items[itIdx];
                                    var tEl = itEl.querySelector('.title a') || itEl.querySelector('.title') || itEl.querySelector('yt-formatted-string.title');
                                    var aEl = itEl.querySelector('.subtitle a') || itEl.querySelector('.byline a') || itEl.querySelector('.subtitle') || itEl.querySelector('.byline');
                                    var dEl = itEl.querySelector('.fixed-column') || itEl.querySelector('.duration');
                                    var itTitle = tEl ? (tEl.innerText || tEl.textContent || '').trim() : '';
                                    var itArtist = aEl ? (aEl.innerText || aEl.textContent || '').trim() : '';
                                    var itDur = dEl ? (dEl.innerText || dEl.textContent || '').trim() : '';
                                    var linkEl = itEl.querySelector('a[href*="watch?v="]') || itEl.querySelector('a[href*="/watch"]') || itEl.querySelector('a[href*="v="]');
                                    var vId = '';
                                    if (linkEl) {
                                        var href = linkEl.getAttribute('href') || '';
                                        var vMatch = href.match(/[?&]v=([^&]+)/);
                                        if (vMatch) vId = vMatch[1];
                                    }
                                    if (!vId && itEl.data && itEl.data.playlistItemData && itEl.data.playlistItemData.videoId) {
                                        vId = itEl.data.playlistItemData.videoId;
                                    }
                                    var imgEl = itEl.querySelector('img');
                                    var thumb = imgEl ? imgEl.src : null;
                                    if (itTitle) {
                                        newQuickPicks.push({
                                            id: vId ? vId : ('qp_' + itIdx),
                                            title: itTitle,
                                            artist: itArtist,
                                            duration: itDur,
                                            videoId: vId ? vId : null,
                                            thumbnailURL: thumb
                                        });
                                    }
                                }
                            }
                        } catch(qpe) {}

                        // 4. Ensure Liked Music if link is present
                        if (!seenPlaylists['LM']) {
                            var lEl = document.querySelector('a[href*="list=LM"]');
                            if (lEl) {
                                seenPlaylists['LM'] = true;
                                newPlaylists.unshift({
                                    id: 'LM',
                                    title: 'Liked Music',
                                    subtitle: 'Auto Playlist',
                                    thumbnailURL: null,
                                    browseId: 'VLLM'
                                });
                            }
                        }
                    } catch(pe) {}
                    if (newPlaylists.length > 0) _morphCachedPlaylists = newPlaylists;
                    if (newQuickPicks.length > 0) _morphCachedQuickPicks = newQuickPicks;
                    playlists = _morphCachedPlaylists;
                    quickPicks = _morphCachedQuickPicks;
                }
                    
                    // 5. User Signed-In State & Email Detection
                    var isSignedIn = false;
                    var userEmail = '';
                    var userAvatarURL = '';
                    var userDisplayName = '';
                    try {
                        if (window.ytcfg && typeof window.ytcfg.get === 'function') {
                            var yLoggedIn = window.ytcfg.get('LOGGED_IN');
                            if (typeof yLoggedIn === 'boolean') {
                                isSignedIn = yLoggedIn;
                            }
                            var email = window.ytcfg.get('USER_EMAIL');
                            if (email && typeof email === 'string' && email.indexOf('@') !== -1) {
                                userEmail = email.trim();
                            }
                            var uName = window.ytcfg.get('USER_NAME');
                            if (uName && typeof uName === 'string') {
                                userDisplayName = uName.trim();
                            }
                            var ctx = window.ytcfg.get('INNERTUBE_CONTEXT');
                            if (!userEmail && ctx && ctx.user && ctx.user.email) {
                                userEmail = ctx.user.email.trim();
                            }
                        }
                        if (!userEmail) {
                            var urlMatch = window.location.href.match(/[?&]authuser=([^&]+)/);
                            if (urlMatch) {
                                var decodedAuth = decodeURIComponent(urlMatch[1]).trim();
                                if (decodedAuth.indexOf('@') !== -1) {
                                    userEmail = decodedAuth;
                                }
                            }
                        }
                        if (!isSignedIn) {
                            var hasAvatar = document.querySelector('button#avatar-btn, img#avatar-btn, ytmusic-settings-button, tp-yt-paper-icon-button#avatar-btn, ytmusic-sign-in-button[hidden]');
                            var signInBtn = document.querySelector('ytmusic-sign-in-button:not([hidden]), a[href*="accounts.google.com/ServiceLogin"]:not([hidden])');
                            var hasAuthCookie = /(?:^|;\\s*)(?:SAPISID|__Secure-3PAPISID|__Secure-1PAPISID)=([^;]+)/.test(document.cookie || '');
                            if ((hasAvatar || hasAuthCookie) && !signInBtn) {
                                isSignedIn = true;
                            }
                        }
                        var avatarImg = document.querySelector('button#avatar-btn img, #avatar-btn img, img#avatar-btn, yt-img-shadow#avatar img, ytmusic-settings-button img, yt-icon-button#avatar-btn img');
                        if (avatarImg && avatarImg.src && avatarImg.src.indexOf('http') === 0) {
                            userAvatarURL = avatarImg.src;
                        }
                        var avatarBtn = document.querySelector('button#avatar-btn, img#avatar-btn, tp-yt-paper-icon-button#avatar-btn, ytmusic-settings-button, yt-icon-button#avatar-btn, button[aria-label*="@"]');
                        if (avatarBtn) {
                            var aria = avatarBtn.getAttribute('aria-label') || avatarBtn.getAttribute('alt') || avatarBtn.getAttribute('title') || '';
                            if (!userEmail) {
                                var emailMatch = aria.match(/([a-zA-Z0-9._%+-]+@[a-zA-Z0-9.-]+\\.[a-zA-Z]{2,})/);
                                if (emailMatch) {
                                    userEmail = emailMatch[1];
                                }
                            }
                            if (!userDisplayName) {
                                var nameMatch = aria.match(/(?:Account:\\s*|Profile:\\s*)([^(\\n]+)/i);
                                if (nameMatch) {
                                    userDisplayName = nameMatch[1].trim();
                                }
                            }
                        }
                        if (!userEmail) {
                            var accountEmailEl = document.querySelector('ytd-active-account-header-renderer #email, ytmusic-active-account-header-renderer #email, #account-name + #email, #email.ytd-active-account-header-renderer');
                            if (accountEmailEl) {
                                var em = (accountEmailEl.innerText || accountEmailEl.textContent || '').trim();
                                if (em.indexOf('@') !== -1) userEmail = em;
                            }
                        }
                        if (!userEmail && (isSignedIn || hasAvatar || hasAuthCookie)) {
                            var nowTs = Date.now();
                            if (!window._morphFetchingAccountMenu && (!window._morphAccountMenuRetryAt || nowTs > window._morphAccountMenuRetryAt)) {
                                window._morphFetchingAccountMenu = true;
                                window._morphAccountMenuRetryAt = nowTs + 4000;
                                try {
                                    var cfg = (window.ytcfg && typeof window.ytcfg.get === 'function') ? window.ytcfg : null;
                                    var key = cfg ? cfg.get('INNERTUBE_API_KEY') : null;
                                    var accUrl = '/youtubei/v1/account/account_menu?prettyPrint=false' + (key ? ('&key=' + key) : '');
                                    var accHeaders = {
                                        'Content-Type': 'application/json',
                                        'X-Origin': 'https://music.youtube.com',
                                        'X-Goog-AuthUser': '0',
                                        'X-Youtube-Client-Name': String((cfg && cfg.get('INNERTUBE_CONTEXT_CLIENT_NAME')) || 67),
                                        'X-Youtube-Client-Version': String((cfg && cfg.get('INNERTUBE_CONTEXT_CLIENT_VERSION')) || '1.20250310.01.00')
                                    };
                                    var sendAccFetch = function(hdrs) {
                                        fetch(accUrl, {
                                            method: 'POST',
                                            headers: hdrs,
                                            body: JSON.stringify({ context: (cfg && cfg.get('INNERTUBE_CONTEXT')) || { client: { clientName: 'WEB_REMIX', clientVersion: '1.20250310.01.00' } } }),
                                            credentials: 'include'
                                        }).then(function(r) {
                                            if (r.ok) return r.json();
                                            return null;
                                        }).then(function(json) {
                                            window._morphFetchingAccountMenu = false;
                                            if (json) {
                                                window._morphAccountMenuJson = json;
                                                if (typeof window.morphSendUpdate === 'function') {
                                                    window.morphSendUpdate(true);
                                                }
                                            }
                                        }).catch(function() {
                                            window._morphFetchingAccountMenu = false;
                                        });
                                    };
                                    if (window.crypto && window.crypto.subtle) {
                                        (async function() {
                                            try {
                                                var tsAcc = Math.floor(Date.now() / 1000);
                                                var schemes = [
                                                    ['SAPISID', 'SAPISIDHASH'],
                                                    ['__Secure-1PAPISID', 'SAPISID1PHASH'],
                                                    ['__Secure-3PAPISID', 'SAPISID3PHASH']
                                                ];
                                                var tokens = [];
                                                for (var si = 0; si < schemes.length; si++) {
                                                    var re = new RegExp('(?:^|;\\\\s*)' + schemes[si][0] + '=([^;]+)');
                                                    var cm = (document.cookie || '').match(re);
                                                    if (cm) {
                                                        var dig = await window.crypto.subtle.digest('SHA-1', new TextEncoder().encode(tsAcc + ' ' + cm[1] + ' https://music.youtube.com'));
                                                        var hex = Array.from(new Uint8Array(dig)).map(function(b) { return b.toString(16).padStart(2, '0'); }).join('');
                                                        tokens.push(schemes[si][1] + ' ' + tsAcc + '_' + hex);
                                                    }
                                                }
                                                if (tokens.length > 0) accHeaders['Authorization'] = tokens.join(' ');
                                            } catch(e) {}
                                            sendAccFetch(accHeaders);
                                        })();
                                    } else {
                                        sendAccFetch(accHeaders);
                                    }
                                } catch(ae) {
                                    window._morphFetchingAccountMenu = false;
                                }
                            }
                            if (window._morphAccountMenuJson) {
                                try {
                                    var accStr = JSON.stringify(window._morphAccountMenuJson);
                                    var mEmail = accStr.match(/[a-zA-Z0-9._%+-]+@[a-zA-Z0-9.-]+\\.[a-zA-Z]{2,}/);
                                    if (mEmail) {
                                        userEmail = mEmail[0];
                                    }
                                    var hdr = window._morphAccountMenuJson.actions && window._morphAccountMenuJson.actions[0] &&
                                              window._morphAccountMenuJson.actions[0].openPopupAction &&
                                              window._morphAccountMenuJson.actions[0].openPopupAction.popup &&
                                              window._morphAccountMenuJson.actions[0].openPopupAction.popup.multiPageMenuRenderer &&
                                              window._morphAccountMenuJson.actions[0].openPopupAction.popup.multiPageMenuRenderer.header &&
                                              window._morphAccountMenuJson.actions[0].openPopupAction.popup.multiPageMenuRenderer.header.activeAccountHeaderRenderer;
                                    if (hdr) {
                                        if (!userDisplayName && hdr.accountName) {
                                            userDisplayName = (hdr.accountName.simpleText || (hdr.accountName.runs && hdr.accountName.runs[0] && hdr.accountName.runs[0].text) || '').trim();
                                        }
                                        if (!userAvatarURL && hdr.accountPhoto && hdr.accountPhoto.thumbnails && hdr.accountPhoto.thumbnails.length > 0) {
                                            userAvatarURL = hdr.accountPhoto.thumbnails[hdr.accountPhoto.thumbnails.length - 1].url || '';
                                        }
                                        if (!userAvatarURL && hdr.avatar && hdr.avatar.thumbnails && hdr.avatar.thumbnails.length > 0) {
                                            userAvatarURL = hdr.avatar.thumbnails[hdr.avatar.thumbnails.length - 1].url || '';
                                        }
                                    }
                                } catch(e) {}
                            }
                        }
                    } catch(ie) {}
                    
                    // 6. Account Tier (Pro/Premium vs Basic/Free) Detection
                    var accountTier = 'unknown';
                    try {
                        if (window.ytcfg && typeof window.ytcfg.get === 'function') {
                            var ctx = window.ytcfg.get('INNERTUBE_CONTEXT');
                            if (ctx && ctx.user) {
                                if (ctx.user.isSubscriptionUser === true || ctx.user.hasActiveSubscription === true) {
                                    accountTier = 'premium';
                                }
                            }
                            if (accountTier === 'unknown') {
                                if (window.ytcfg.get('USER_IS_PREMIUM') === true || window.ytcfg.get('IS_PREMIUM') === true) {
                                    accountTier = 'premium';
                                }
                            }
                        }
                        
                        if (accountTier === 'unknown') {
                            var logoEl = document.querySelector('ytmusic-logo, ytmusic-nav-bar ytmusic-logo, #logo, #logo-icon, a.ytmusic-logo');
                            if (logoEl) {
                                var aria = (logoEl.getAttribute('aria-label') || logoEl.getAttribute('title') || logoEl.innerText || logoEl.textContent || '');
                                if (/premium/i.test(aria)) {
                                    accountTier = 'premium';
                                }
                            }
                            if (accountTier === 'unknown') {
                                var premSelector = document.querySelector('ytmusic-logo [aria-label*="Premium" i], a[title*="Premium" i], [aria-label*="YouTube Music Premium" i]');
                                if (premSelector) {
                                    accountTier = 'premium';
                                }
                            }
                        }
                        
                        if (accountTier === 'unknown') {
                            var upgradeLink = document.querySelector(
                                'ytmusic-pivot-bar-item-renderer[tab-id="FEmusic_upgrade"], ' +
                                'ytmusic-pivot-bar-renderer a[href*="/upgrade"], ' +
                                'ytmusic-pivot-bar-renderer a[href*="/musicpremium"], ' +
                                'a[href*="/musicpremium"], ' +
                                'ytmusic-guide-entry-renderer a[href*="/musicpremium"], ' +
                                'ytmusic-guide-entry-renderer a[href*="/upgrade"], ' +
                                'a[aria-label*="Upgrade" i], ' +
                                'a[aria-label*="Get Music Premium" i]'
                            );
                            if (upgradeLink) {
                                accountTier = 'basic';
                            }
                        }
                        
                        if (accountTier === 'unknown') {
                            var paidMem = document.querySelector('a[href*="/paid_memberships"], ytmusic-guide-entry-renderer a[href*="/paid_memberships"]');
                            if (paidMem) {
                                accountTier = 'premium';
                            }
                        }
                        
                        if (accountTier !== 'unknown') {
                            _morphLastKnownAccountTier = accountTier;
                        } else if (_morphLastKnownAccountTier !== 'unknown') {
                            accountTier = _morphLastKnownAccountTier;
                        }
                    } catch(te) {}
                
                return {
                    title: title,
                    artist: artist,
                    albumArt: art,
                    isPlaying: isPlaying,
                    currentTime: (isFinite(currentTime) && currentTime >= 0) ? currentTime : 0,
                    duration: (isFinite(duration) && duration > 0) ? duration : 0,
                    volume: isFinite(volume) ? volume : 1.0,
                    isMuted: isMuted,
                    isLiked: isLiked,
                    isDisliked: isDisliked,
                    isShuffle: isShuffle,
                    repeatMode: repeatMode,
                    queue: queue,
                    playlists: playlists,
                    quickPicks: quickPicks,
                    isSignedIn: isSignedIn,
                    userEmail: userEmail,
                    userAvatarURL: userAvatarURL,
                    userDisplayName: userDisplayName,
                    accountTier: accountTier,
                    isAdPlaying: isAdPlaying,
                    adSuppressedCount: _morphAdSuppressedCount,
                    videoId: videoId
                };
            }
            
            var _morphLastSendTime = 0;
            var _morphSendPendingTimeout = null;
            var _morphSentPausedState = false;
            var _morphLastSentTimePos = -1;
            var _morphLastSentDur = -1;
            
            window.morphSendUpdate = function(force, isEnded) {
                try {
                    var now = Date.now();
                    if (!force && (now - _morphLastSendTime) < 350) {
                        if (!_morphSendPendingTimeout) {
                            _morphSendPendingTimeout = setTimeout(function() {
                                _morphSendPendingTimeout = null;
                                window.morphSendUpdate(false);
                            }, 350 - (now - _morphLastSendTime));
                        }
                        return;
                    }
                    if (_morphSendPendingTimeout) {
                        clearTimeout(_morphSendPendingTimeout);
                        _morphSendPendingTimeout = null;
                    }
                    _morphLastSendTime = now;
                    var data = getTrackInfo(force);
                    var vCheck = (typeof window._morphGetActiveVideo === 'function') ? window._morphGetActiveVideo() : document.querySelector('video');
                    var detectedMissedEnd = false;
                    if (!isEnded && vCheck && vCheck.ended && !vCheck._morphEndedNotified && !data.isAdPlaying && !window._morphUserPaused && window._morphTargetRepeatMode !== 'one') {
                        vCheck._morphEndedNotified = true;
                        detectedMissedEnd = true;
                    }
                    if ((isEnded || detectedMissedEnd) && !data.isAdPlaying) {
                        data.isEnded = true;
                    }
                    var pausedDelta = Math.abs((data.currentTime || 0) - _morphLastSentTimePos) > 0.25 ||
                                      Math.abs((data.duration || 0) - _morphLastSentDur) > 0.5;
                    if (data.isPlaying) {
                        _morphSentPausedState = false;
                        _morphLastSentTimePos = data.currentTime || 0;
                        _morphLastSentDur = data.duration || 0;
                        window.webkit.messageHandlers.\(kHandlerName).postMessage(data);
                    } else if (force || isEnded || detectedMissedEnd || !_morphSentPausedState || pausedDelta) {
                        _morphSentPausedState = true;
                        _morphLastSentTimePos = data.currentTime || 0;
                        _morphLastSentDur = data.duration || 0;
                        window.webkit.messageHandlers.\(kHandlerName).postMessage(data);
                    }
                } catch(e) {}
            };
            
            function dismissModalsAndEnableAutoplay() {
                try {
                    // 1. Dismiss "Still watching?" / "Video paused. Continue watching?" popups
                    var confirmButtons = document.querySelectorAll(
                        'ytmusic-you-there-renderer #confirm-button, ' +
                        'tp-yt-paper-dialog #confirm-button, ' +
                        'yt-confirm-dialog-renderer #confirm-button, ' +
                        '.ytmusic-you-there-renderer button, ' +
                        'ytmusic-dialog-renderer button'
                    );
                    var dismissed = false;
                    for (var i = 0; i < confirmButtons.length; i++) {
                        var cb = confirmButtons[i];
                        if (cb && (cb.offsetParent !== null || cb.offsetWidth > 0)) {
                            var inner = cb.querySelector('button, #button, yt-button-shape');
                            (inner || cb).click();
                            dismissed = true;
                        }
                    }
                    if (dismissed && !window._morphUserPaused) {
                        ensureActivePlayback();
                    }
                } catch(e) {}
            }

            var _morphLastKnownTitle = '';
            var _morphWasPlayingBeforeTransition = false;
            var _morphTransitionPending = false;
            var _morphTransitionTimer = null;

            function ensureActivePlayback() {
                if (window._morphUserPaused) return;
                try {
                    if (typeof window._morphResumeAudioContexts === 'function') {
                        window._morphResumeAudioContexts();
                    }
                    dismissModalsAndEnableAutoplay();
                    var p = document.getElementById('movie_player') || document.querySelector('#movie_player');
                    var v = (typeof window._morphGetActiveVideo === 'function') ? window._morphGetActiveVideo() : document.querySelector('video');
                    if (p && typeof p.getPlayerState === 'function') {
                        var state = p.getPlayerState();
                        if (state === 1 && v && !v.paused && !v.ended) {
                            window._morphBufferingSince = 0;
                            return;
                        }
                        if (state === 3) {
                            var nowBuf = Date.now();
                            if (!window._morphBufferingSince) {
                                window._morphBufferingSince = nowBuf;
                            } else if (nowBuf - window._morphBufferingSince >= 4500) {
                                window._morphBufferingSince = nowBuf;
                                if (v && isFinite(v.currentTime) && typeof p.seekTo === 'function') {
                                    try { p.seekTo(v.currentTime, true); } catch(eSB) {}
                                }
                                if (typeof p.playVideo === 'function') {
                                    try { p.playVideo(); } catch(ePB) {}
                                }
                            }
                        } else {
                            window._morphBufferingSince = 0;
                        }
                        // State -1: unstarted, 2: paused, 5: cued
                        if ((state === -1 || state === 2 || state === 5) && typeof p.playVideo === 'function') {
                            try { p.playVideo(); } catch(eP) {}
                        }
                    }
                    if (v && v.paused && !v.ended) {
                        try {
                            if (!window._morphWasAdPlaying) {
                                var wasMuted = v.muted;
                                window._morphIntendedPreUnlockMuted = wasMuted;
                                window._morphAutoplayUnlocking = true;
                                var pr = v.play();
                                if (pr && typeof pr.then === 'function') {
                                    pr.then(function() {
                                        window._morphAutoplayUnlocking = false;
                                    }).catch(function() {
                                        v.muted = true;
                                        var pr2 = v.play();
                                        if (pr2 && typeof pr2.then === 'function') {
                                            pr2.then(function() {
                                                if (!window._morphWasAdPlaying) { v.muted = wasMuted; }
                                                window._morphAutoplayUnlocking = false;
                                            }).catch(function(){
                                                if (!window._morphWasAdPlaying) { v.muted = wasMuted; }
                                                window._morphAutoplayUnlocking = false;
                                            });
                                        } else {
                                            window._morphAutoplayUnlocking = false;
                                        }
                                    });
                                } else {
                                    window._morphAutoplayUnlocking = false;
                                }
                            } else {
                                var prAd = v.play();
                                if (prAd && typeof prAd.catch === 'function') { prAd.catch(function(){}); }
                            }
                        } catch(ve) {}
                    }
                } catch(e) {}
            }

            function startTransitionWatchdog() {
                if (window._morphUserPaused) return;
                _morphTransitionPending = true;
                if (_morphTransitionTimer) clearTimeout(_morphTransitionTimer);
                [100, 300, 700, 1300, 2000, 3200, 4500].forEach(function(d) {
                    setTimeout(function() {
                        if (_morphTransitionPending && !window._morphUserPaused) {
                            ensureActivePlayback();
                            var v = document.querySelector('video');
                            var p = document.getElementById('movie_player') || document.querySelector('#movie_player');
                            var isNowPlaying = (v && !v.paused && !v.ended && v.currentTime > 0) || (p && typeof p.getPlayerState === 'function' && p.getPlayerState() === 1);
                            if (isNowPlaying) {
                                _morphTransitionPending = false;
                                _morphWasPlayingBeforeTransition = true;
                            }
                        }
                    }, d);
                });
            }

            window._morphEnsureActivePlayback = ensureActivePlayback;
            window._morphStartTransitionWatchdog = startTransitionWatchdog;

            function triggerNextVideo() {
                try {
                    if (window._morphWasAdPlaying) {
                        return;
                    }
                    dismissModalsAndEnableAutoplay();

                    var v = (typeof window._morphGetActiveVideo === 'function') ? window._morphGetActiveVideo() : document.querySelector('video');
                    // Repeat One: replay current video seamlessly
                    if (window._morphTargetRepeatMode === 'one' || (v && v.loop)) {
                        if (v) {
                            v.currentTime = 0;
                            var p = document.getElementById('movie_player') || document.querySelector('#movie_player');
                            if (p && typeof p.seekTo === 'function') {
                                p.seekTo(0, true);
                            }
                            if (p && typeof p.playVideo === 'function') {
                                p.playVideo();
                            }
                            if (!window._morphWasAdPlaying) {
                                var wasMuted = v.muted;
                                window._morphIntendedPreUnlockMuted = wasMuted;
                                window._morphAutoplayUnlocking = true;
                                var promise = v.play();
                                if (promise !== undefined) {
                                    promise.then(function() {
                                        window._morphAutoplayUnlocking = false;
                                    }).catch(function() {
                                        v.muted = true;
                                        v.play().then(function() {
                                            setTimeout(function() {
                                                if (!window._morphWasAdPlaying) {
                                                    v.muted = wasMuted;
                                                }
                                                window._morphAutoplayUnlocking = false;
                                            }, 100);
                                        }).catch(function(){
                                            window._morphAutoplayUnlocking = false;
                                        });
                                    });
                                } else {
                                    window._morphAutoplayUnlocking = false;
                                }
                            }
                        }
                        return;
                    }

                    var p = document.getElementById('movie_player') || document.querySelector('#movie_player');
                    var advanced = false;

                    // Fallback / Continuous Queue Check
                    var queueItems = document.querySelectorAll('ytmusic-player-queue-item');
                    var isAtQueueEnd = false;
                    var currentQueueIdx = -1;
                    if (queueItems && queueItems.length > 0) {
                        for (var qi = 0; qi < queueItems.length; qi++) {
                            var qIt = queueItems[qi];
                            if (qIt.hasAttribute('selected') || qIt.classList.contains('selected') || qIt.getAttribute('play-state') === 'playing') {
                                currentQueueIdx = qi;
                                break;
                            }
                        }
                        if (currentQueueIdx === queueItems.length - 1) {
                            isAtQueueEnd = true;
                        }
                    }

                    // If repeatMode is 'all' and we are at the queue end, loop back infinitely to item 0!
                    if (isAtQueueEnd && window._morphTargetRepeatMode === 'all' && queueItems && queueItems.length > 0) {
                        var firstItem = queueItems[0];
                        var playTarget = firstItem.querySelector('#play-button, .play-button, ytmusic-play-button-renderer') || firstItem;
                        var innerTarget = playTarget.querySelector('button, #button');
                        (innerTarget || playTarget).click();
                        advanced = true;
                    }

                    var btn = document.querySelector('ytmusic-player-bar .next-button') || 
                              document.querySelector('#right-controls .next-button') || 
                              document.querySelector('.next-button') ||
                              document.querySelector('ytmusic-player-bar [aria-label*="Next" i]') ||
                              document.querySelector('ytmusic-player-bar [aria-label*="tiếp" i]');
                    if (!advanced && btn && !(btn.disabled || btn.getAttribute('aria-disabled') === 'true')) {
                        var inner = btn.querySelector('button, #button');
                        (inner || btn).click();
                        advanced = true;
                    }

                    // Fallback: If player has no next video in queue, play next item in DOM queue
                    if (!advanced && queueItems && queueItems.length > 1) {
                        if (Boolean(window._morphTargetShuffle)) {
                            var candIdx = Math.floor(Math.random() * queueItems.length);
                            if (candIdx === currentQueueIdx && queueItems.length > 1) {
                                candIdx = (candIdx + 1) % queueItems.length;
                            }
                            var randItem = queueItems[candIdx];
                            if (randItem) {
                                var playTargetRand = randItem.querySelector('#play-button, .play-button, ytmusic-play-button-renderer') || randItem;
                                var innerTargetRand = playTargetRand.querySelector('button, #button');
                                (innerTargetRand || playTargetRand).click();
                                advanced = true;
                            }
                        } else if (currentQueueIdx !== -1 && currentQueueIdx < queueItems.length - 1) {
                            var nextItem = queueItems[currentQueueIdx + 1];
                            if (nextItem) {
                                var playTargetNext = nextItem.querySelector('#play-button, .play-button, ytmusic-play-button-renderer') || nextItem;
                                var innerTargetNext = playTargetNext.querySelector('button, #button');
                                (innerTargetNext || playTargetNext).click();
                                advanced = true;
                            }
                        } else if (window._morphTargetRepeatMode === 'all' && queueItems.length > 0) {
                            var firstItem2 = queueItems[0];
                            var playTarget2 = firstItem2.querySelector('#play-button, .play-button, ytmusic-play-button-renderer') || firstItem2;
                            var innerTarget2 = playTarget2.querySelector('button, #button');
                            (innerTarget2 || playTarget2).click();
                            advanced = true;
                        }
                    }

                    if (!advanced && p && typeof p.nextVideo === 'function') {
                        try {
                            var pl = (typeof p.getPlaylist === 'function') ? p.getPlaylist() : null;
                            if (pl && pl.length > 1) {
                                p.nextVideo();
                                advanced = true;
                            }
                        } catch(pe) {}
                    }

                    // Never click random shelf items or recommendations (prevents jumping to random songs!)
                    ensureActivePlayback();
                } catch(e) {}
            }
            
            function attachVideoListeners() {
                if (navigator.mediaSession && typeof navigator.mediaSession.setActionHandler === 'function' && !navigator.mediaSession._morphIntercepted) {
                    navigator.mediaSession._morphIntercepted = true;
                    var _origSet = navigator.mediaSession.setActionHandler.bind(navigator.mediaSession);
                    navigator.mediaSession.setActionHandler = function(action, handler) {
                        return _origSet(action, function(details) {
                            if (action === 'play' && (window._morphUserPaused || Date.now() < (window._morphPauseLockoutUntil || 0))) {
                                return; // Suppress web-level unpause if Morph user intentionally paused
                            }
                            if ((action === 'pause' || action === 'stop') && !window._morphUserPaused && Date.now() < (window._morphResumeLockoutUntil || 0)) {
                                return; // Suppress OS/WebKit.GPU TogglePlayPause bounce right after Morph resumed playback
                            }
                            if (typeof handler === 'function') {
                                handler(details);
                            }
                        });
                    };
                }
                var v = (typeof window._morphGetActiveVideo === 'function') ? window._morphGetActiveVideo() : document.querySelector('video');
                if (v && !v._morphListeners) {
                    v._morphListeners = true;
                    ['loadstart', 'play', 'pause', 'timeupdate', 'ended', 'durationchange', 'volumechange', 'loadedmetadata', 'canplay', 'seeking', 'seeked', 'stalled', 'waiting', 'error'].forEach(function(evt) {
                        v.addEventListener(evt, function() {
                            dismissModalsAndEnableAutoplay();
                            
                            // Instant ad fast-forward & mute on any media event
                            var isAdNow = false;
                            try {
                                var pAd = document.getElementById('movie_player') || document.querySelector('#movie_player, .html5-video-player');
                                isAdNow = (pAd && (pAd.classList.contains('ad-showing') || pAd.classList.contains('ad-interrupting'))) ||
                                          (v.src && (v.src.indexOf('adformat=') !== -1 || v.src.indexOf('/pagead/') !== -1 || v.src.indexOf('&oad=') !== -1));
                                if (!isAdNow) {
                                    var adShowingEl = document.querySelector('.ad-showing, .ad-interrupting');
                                    if (adShowingEl && (adShowingEl.offsetParent !== null || adShowingEl.offsetWidth > 0)) {
                                        isAdNow = true;
                                    }
                                }
                                if (isAdNow) {
                                    if (window._morphPreAdMuted === null || window._morphPreAdMuted === undefined) {
                                        window._morphPreAdMuted = window._morphAutoplayUnlocking
                                            ? Boolean(window._morphIntendedPreUnlockMuted)
                                            : Boolean(v.muted);
                                    }
                                    window._morphWasAdPlaying = true;
                                    v.muted = true;
                                    v.playbackRate = 16.0;
                                    if (isFinite(v.duration) && v.duration > 0) {
                                        v.currentTime = v.duration;
                                    }
                                    var skip = document.querySelector('.ytp-ad-skip-button, .ytp-ad-skip-button-modern, button.ytp-ad-skip-button, .ytp-skip-ad-button, .ytp-ad-skip-button-slot button');
                                    if (skip) {
                                        try { skip.click(); } catch(se) {}
                                    }
                                } else {
                                    if (v.playbackRate > 1.0) {
                                        v.playbackRate = 1.0;
                                    }
                                }
                            } catch(eAd) {}
                            if (evt === 'play' || evt === 'loadstart') {
                                v._morphEndedNotified = false;
                            }
                            if (evt === 'play' && (window._morphUserPaused || Date.now() < (window._morphPauseLockoutUntil || 0))) {
                                try {
                                    v.pause();
                                    var pLock = document.getElementById('movie_player') || document.querySelector('#movie_player');
                                    if (pLock && typeof pLock.pauseVideo === 'function') {
                                        pLock.pauseVideo();
                                    }
                                } catch(e) {}
                                window.morphSendUpdate(true);
                                return;
                            }
                            if (evt === 'play' && window._morphEndedFallbackTimer) {
                                clearTimeout(window._morphEndedFallbackTimer);
                                window._morphEndedFallbackTimer = null;
                            }
                            if (evt === 'pause' && !window._morphUserPaused && (Date.now() < (window._morphResumeLockoutUntil || 0) || (document.visibilityState === 'hidden' && !v.ended))) {
                                ensureActivePlayback();
                                return;
                            }
                            if ((evt === 'stalled' || evt === 'waiting') && !window._morphUserPaused && !v.ended) {
                                ensureActivePlayback();
                            }
                            if (evt === 'error' && !window._morphUserPaused && !v.ended) {
                                ensureActivePlayback();
                            }
                            if (!isAdNow && (evt === 'loadedmetadata' || evt === 'canplay' || evt === 'durationchange') && window._morphPendingSeek) {
                                var ps = window._morphPendingSeek;
                                if ((Date.now() - (ps.ts || 0)) < 5000 && v.readyState >= 1 && isFinite(v.duration) && v.duration > 0) {
                                    var seekTarget = Math.max(0, Math.min(v.duration, ps.target));
                                    if (Math.abs(v.currentTime - seekTarget) > 0.75) {
                                        try {
                                            var pSeek = document.getElementById('movie_player') || document.querySelector('#movie_player');
                                            if (pSeek && typeof pSeek.seekTo === 'function') {
                                                pSeek.seekTo(seekTarget, true);
                                            }
                                            v.currentTime = seekTarget;
                                        } catch(eSeek) {}
                                    }
                                }
                            }
                            if (evt === 'seeked' && window._morphPendingSeek && Math.abs(v.currentTime - window._morphPendingSeek.target) <= 1.5) {
                                window._morphPendingSeek = null;
                            }
                            if ((evt === 'loadedmetadata' || evt === 'canplay') && _morphTransitionPending && !window._morphUserPaused) {
                                ensureActivePlayback();
                            }
                            var forceEvt = (evt === 'play' || evt === 'pause' || (evt === 'ended' && !isAdNow && !window._morphWasAdPlaying) || evt === 'seeked' || evt === 'loadedmetadata' || evt === 'durationchange');
                            window.morphSendUpdate(forceEvt);
                        });
                    });
                    
                    // Auto-advance or seamless repeat when current track ends
                    v.addEventListener('ended', function(e) {
                        var pEndAd = document.getElementById('movie_player') || document.querySelector('#movie_player, .html5-video-player');
                        var endedDuringAd = window._morphWasAdPlaying ||
                            (pEndAd && (pEndAd.classList.contains('ad-showing') || pEndAd.classList.contains('ad-interrupting'))) ||
                            (v.src && (v.src.indexOf('adformat=') !== -1 || v.src.indexOf('/pagead/') !== -1 || v.src.indexOf('&oad=') !== -1));
                        if (endedDuringAd) {
                            if (v) { v.playbackRate = 1.0; }
                            window.morphSendUpdate(true, false);
                            return;
                        }
                        if (window._morphTargetRepeatMode === 'one') {
                            if (e) {
                                e.stopPropagation();
                                e.stopImmediatePropagation();
                            }
                            try {
                                v.currentTime = 0;
                                var p = document.getElementById('movie_player') || document.querySelector('#movie_player');
                                if (p && typeof p.seekTo === 'function') {
                                    p.seekTo(0, true);
                                }
                                if (p && typeof p.playVideo === 'function') {
                                    p.playVideo();
                                }
                                if (!window._morphWasAdPlaying) {
                                    var wasMuted = v.muted;
                                    window._morphIntendedPreUnlockMuted = wasMuted;
                                    window._morphAutoplayUnlocking = true;
                                    var promise = v.play();
                                    if (promise !== undefined) {
                                        promise.then(function() {
                                            window._morphAutoplayUnlocking = false;
                                        }).catch(function() {
                                            v.muted = true;
                                            v.play().then(function() {
                                                setTimeout(function() {
                                                    if (!window._morphWasAdPlaying) {
                                                        v.muted = wasMuted;
                                                    }
                                                    window._morphAutoplayUnlocking = false;
                                                }, 100);
                                            }).catch(function(){
                                                window._morphAutoplayUnlocking = false;
                                            });
                                        });
                                    } else {
                                        window._morphAutoplayUnlocking = false;
                                    }
                                }
                            } catch(e) {}
                            _morphWasPlayingBeforeTransition = true;
                            startTransitionWatchdog();
                            setTimeout(function() {
                                if (typeof window.morphSendUpdate === 'function') {
                                    window.morphSendUpdate(true, false);
                                }
                            }, 150);
                            return;
                        }
                        
                        v._morphEndedNotified = true;
                        var endedPlaySeq = window._morphPlaySeq || 0;
                        window.morphSendUpdate(true, true);
                        _morphWasPlayingBeforeTransition = true;
                        startTransitionWatchdog();
                        
                        // If Swift handleTrackEnded or YouTube Music native player has not begun advancing after 700ms, gently nudge forward
                        if (window._morphEndedFallbackTimer) {
                            clearTimeout(window._morphEndedFallbackTimer);
                        }
                        window._morphEndedFallbackTimer = setTimeout(function() {
                            window._morphEndedFallbackTimer = null;
                            if ((window._morphPlaySeq || 0) !== endedPlaySeq) {
                                return;
                            }
                            var vNow = (typeof window._morphGetActiveVideo === 'function') ? window._morphGetActiveVideo() : document.querySelector('video');
                            if (!window._morphWasAdPlaying && window._morphTargetRepeatMode !== 'one' && vNow && vNow.ended && !window._morphUserPaused) {
                                triggerNextVideo();
                                if (typeof window.morphSendUpdate === 'function') {
                                    window.morphSendUpdate(true, true);
                                }
                            }
                        }, 700);
                    }, true);
                    
                    // Continuous playback: dismiss any "Still watching?" modals and keep autoplay active
                    v.addEventListener('timeupdate', function() {
                        dismissModalsAndEnableAutoplay();
                        if (_morphTransitionPending && !window._morphUserPaused) {
                            ensureActivePlayback();
                        }
                        // Seamless Repeat One: loop back to 0 well before YTM gapless advance / MSE ended state
                        if (window._morphTargetRepeatMode === 'one' && !window._morphUserPaused && !window._morphWasAdPlaying) {
                            if (!v.loop) { v.loop = true; }
                            if (isFinite(v.duration) && v.duration > 1.5 && v.currentTime >= v.duration - 0.25) {
                                var nowLoop = Date.now();
                                if (!window._morphLastRepeatOneLoopAt || (nowLoop - window._morphLastRepeatOneLoopAt) > 1200) {
                                    window._morphLastRepeatOneLoopAt = nowLoop;
                                    try {
                                        var pLoop = document.getElementById('movie_player') || document.querySelector('#movie_player');
                                        if (pLoop && typeof pLoop.seekTo === 'function') {
                                            pLoop.seekTo(0, true);
                                        }
                                        v.currentTime = 0;
                                        if (pLoop && typeof pLoop.playVideo === 'function') {
                                            pLoop.playVideo();
                                        }
                                        ensureActivePlayback();
                                        if (typeof window.morphSendUpdate === 'function') {
                                            window.morphSendUpdate(true, false);
                                        }
                                    } catch(eLoop) {}
                                }
                            }
                        } else if (!v._morphEndedNotified && !window._morphUserPaused && !window._morphWasAdPlaying) {
                            if (v.ended || (isFinite(v.duration) && v.duration > 1.5 && v.currentTime >= v.duration - 0.15)) {
                                v._morphEndedNotified = true;
                                _morphWasPlayingBeforeTransition = true;
                                startTransitionWatchdog();
                                if (typeof window.morphSendUpdate === 'function') {
                                    window.morphSendUpdate(true, true);
                                }
                            }
                        }
                    });
                }
            }
            
            var _morphMutationTimeout = null;
            var observer = new MutationObserver(function() {
                attachVideoListeners();
                if (_morphTransitionPending && !window._morphUserPaused) {
                    ensureActivePlayback();
                }
                if (!_morphMutationTimeout) {
                    _morphMutationTimeout = setTimeout(function() {
                        _morphMutationTimeout = null;
                        window.morphSendUpdate(false);
                    }, 400);
                }
            });
            
            observer.observe(document.body || document.documentElement, {
                childList: true,
                subtree: true
            });
            
            document.addEventListener('DOMContentLoaded', function() {
                attachVideoListeners();
                window.morphSendUpdate(true);
            });
            document.addEventListener('visibilitychange', function() {
                if (!window._morphUserPaused && _morphWasPlayingBeforeTransition) {
                    setTimeout(function() {
                        if (!window._morphUserPaused && typeof ensureActivePlayback === 'function') {
                            ensureActivePlayback();
                        }
                    }, 80);
                }
            });
            
            var _morphIntervalTick = 0;
            setInterval(function() {
                _morphIntervalTick++;
                var v = (typeof window._morphGetActiveVideo === 'function') ? window._morphGetActiveVideo() : document.querySelector('video');
                if (v && !v._morphEndedNotified && !window._morphUserPaused && !window._morphWasAdPlaying && window._morphTargetRepeatMode !== 'one') {
                    var atNaturalEnd = v.ended || (v.paused && isFinite(v.duration) && v.duration > 1.5 && v.currentTime >= v.duration - 0.15);
                    if (atNaturalEnd) {
                        v._morphEndedNotified = true;
                        window.morphSendUpdate(true, true);
                        _morphWasPlayingBeforeTransition = true;
                        startTransitionWatchdog();
                        return;
                    }
                }
                if (_morphIntervalTick % 4 !== 0) {
                    return;
                }
                var isPlaying = v && !v.paused && !v.ended;
                if (!isPlaying && !_morphTransitionPending) {
                    return;
                }
                attachVideoListeners();
                dismissModalsAndEnableAutoplay();
                if (_morphTransitionPending && !window._morphUserPaused) {
                    ensureActivePlayback();
                }
                window.morphSendUpdate(false);
            }, 500);
        })();
        """
    }
}

// MARK: - Player Window Toolbar (Back, Forward, Reload, Direct Sign-in, Home)
public struct PlayerWindowProfileMenuView: View {
    @ObservedObject var engine: YouTubeMusicEngine
    
    public init(engine: YouTubeMusicEngine) {
        self.engine = engine
    }
    
    public var body: some View {
        Menu {
            if YTMProfileManager.shared.profiles.isEmpty {
                Section("Google Account") {
                    Button(action: {
                        engine.loadGoogleSignIn()
                    }) {
                        Label("Sign In with Google...", systemImage: "person.crop.circle.badge.plus")
                    }
                }
            } else {
                Section("Connected Account") {
                    ForEach(YTMProfileManager.shared.profiles) { p in
                        Button(action: {
                            engine.switchProfile(to: p)
                        }) {
                            HStack {
                                Text(p.displayName.isEmpty ? p.email : "\(p.displayName) (\(p.email))")
                                if p.id == YTMProfileManager.shared.activeProfileId {
                                    Image(systemName: "checkmark")
                                }
                            }
                        }
                    }
                }
                
                Section {
                    Button(action: {
                        engine.loadGoogleSignIn()
                    }) {
                        Label("Switch Google Account...", systemImage: "arrow.triangle.2.circlepath")
                    }
                    
                    if engine.isSignedIn {
                        Button(action: {
                            engine.signOut()
                        }) {
                            Label("Sign Out", systemImage: "rectangle.portrait.and.arrow.right")
                        }
                    }
                }
            }
        } label: {
            HStack(spacing: 5) {
                MorphAvatarView(
                    image: engine.activeProfile?.avatarImage,
                    imageURL: engine.activeProfile?.avatarURL,
                    initials: engine.activeProfile?.displayName.isEmpty == false ? engine.activeProfile!.displayName : (engine.userEmail ?? "U"),
                    size: 14
                )
                Text(engine.activeProfile?.displayName.isEmpty == false ? engine.activeProfile!.displayName : (engine.userEmail ?? "Profile"))
                    .font(.system(size: 10, weight: .semibold))
                    .lineLimit(1)
                Image(systemName: "chevron.down")
                    .font(.system(size: 7, weight: .bold))
            }
            .foregroundColor(.white)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(Color.white.opacity(0.12))
            .clipShape(Capsule())
        }
        .menuStyle(.borderlessButton)
    }
}

// MARK: - Redesigned YouTube Music Auth Window Header
public struct MorphMusicAuthToolbarView: View {
    @ObservedObject var engine: YouTubeMusicEngine
    var onClose: () -> Void
    
    public init(engine: YouTubeMusicEngine, onClose: @escaping () -> Void = {}) {
        self.engine = engine
        self.onClose = onClose
    }
    
    public var body: some View {
        HStack(spacing: 12) {
            // YouTube Music Brand Icon + Title
            HStack(spacing: 9) {
                ZStack {
                    Circle()
                        .fill(
                            LinearGradient(
                                colors: [Color(hex: "#ff0055"), Color(hex: "#ff7ab8")],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )
                        .frame(width: 28, height: 28)
                        .shadow(color: Color(hex: "#ff0055").opacity(0.45), radius: 6, y: 1)
                    
                    Image(systemName: "play.fill")
                        .font(.system(size: 11.5, weight: .bold))
                        .foregroundColor(.white)
                }
                
                VStack(alignment: .leading, spacing: 1) {
                    Text("Connect YouTube Music")
                        .font(.system(size: 13, weight: .bold, design: .rounded))
                        .foregroundColor(.white)
                    
                    Text("Direct In-App Playback Control")
                        .font(.system(size: 10, weight: .medium, design: .rounded))
                        .foregroundColor(Color.white.opacity(0.65))
                }
            }
            
            // Web navigation helper controls
            if engine.webView.canGoBack {
                Button(action: {
                    engine.goBack()
                }) {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundColor(Color.white.opacity(0.85))
                        .frame(width: 24, height: 24)
                        .background(Circle().fill(Color.white.opacity(0.12)))
                }
                .buttonStyle(.plain)
                .help("Go Back")
            }
            
            Button(action: {
                engine.reload()
            }) {
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundColor(Color.white.opacity(0.70))
                    .frame(width: 24, height: 24)
                    .background(Circle().fill(Color.white.opacity(0.08)))
            }
            .buttonStyle(.plain)
            .help("Reload Sign-In Page")
            
            Spacer()
            
            // Google Accounts Security Badge
            HStack(spacing: 5) {
                Image(systemName: "lock.shield.fill")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundColor(Color(hex: "#10b981"))
                Text("Google Accounts")
                    .font(.system(size: 11, weight: .semibold, design: .rounded))
                    .foregroundColor(Color.white.opacity(0.90))
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 4.5)
            .background(
                Capsule()
                    .fill(Color.white.opacity(0.09))
                    .overlay(Capsule().stroke(Color.white.opacity(0.20), lineWidth: 0.8))
            )
            
            // Sleek frosted close button
            Button(action: {
                onClose()
            }) {
                Image(systemName: "xmark")
                    .font(.system(size: 10.5, weight: .bold))
                    .foregroundColor(Color.white.opacity(0.80))
                    .frame(width: 26, height: 26)
                    .background(
                        Circle()
                            .fill(Color.white.opacity(0.14))
                            .overlay(Circle().stroke(Color.white.opacity(0.25), lineWidth: 0.8))
                    )
            }
            .buttonStyle(.plain)
            .help("Close Sign-In Window")
        }
        .padding(.horizontal, 16)
        .frame(height: 52)
        .background(
            Color(hex: "#14111d").opacity(0.96)
                .overlay(
                    Rectangle()
                        .frame(height: 1)
                        .foregroundColor(Color.white.opacity(0.10)),
                    alignment: .bottom
                )
        )
    }
}

// Backward-compatibility wrapper for any legacy callers
public struct PlayerWindowToolbarView: View {
    @ObservedObject var engine: YouTubeMusicEngine
    
    public init(engine: YouTubeMusicEngine) {
        self.engine = engine
    }
    
    public var body: some View {
        MorphMusicAuthToolbarView(engine: engine, onClose: {
            engine.hidePlayerWindow()
        })
    }
}

// Window delegate to track when the player window is closed/hidden
private final class PlayerWindowDelegate: NSObject, NSWindowDelegate {
    private let onClose: () -> Void
    
    init(onClose: @escaping () -> Void) {
        self.onClose = onClose
    }
    
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        // Intercept close button (red traffic light / Cmd+W) to keep background audio pipeline alive
        YouTubeMusicEngine.shared.hidePlayerWindow()
        return false
    }
    
    func windowWillClose(_ notification: Notification) {
        onClose()
    }
}

// MARK: - Morph Auth Success Container & View (Modal Morph UI)
public struct MorphAuthSuccessContainerView: View {
    @ObservedObject var engine: YouTubeMusicEngine
    public let onDismiss: () -> Void
    
    public init(engine: YouTubeMusicEngine, onDismiss: @escaping () -> Void) {
        self.engine = engine
        self.onDismiss = onDismiss
    }
    
    public var body: some View {
        Group {
            if engine.isAuthSuccessShowing {
                MorphAuthSuccessView(engine: engine, onDismiss: onDismiss)
                    .transition(.opacity)
            } else {
                Color.clear
                    .allowsHitTesting(false)
            }
        }
        .animation(.easeInOut(duration: 0.3), value: engine.isAuthSuccessShowing)
    }
}

public struct MorphAuthSuccessView: View {
    @ObservedObject var engine: YouTubeMusicEngine
    public let onDismiss: () -> Void
    
    @State private var checkmarkScale: CGFloat = 0.4
    @State private var checkmarkOpacity: Double = 0.0
    @State private var contentOpacity: Double = 0.0
    
    public init(engine: YouTubeMusicEngine, onDismiss: @escaping () -> Void) {
        self.engine = engine
        self.onDismiss = onDismiss
    }
    
    public var body: some View {
        ZStack {
            // Liquid Glass Dark Frosted Canvas
            Color(hex: "#0e0c15").opacity(0.96)
                .background(.ultraThinMaterial)
                .ignoresSafeArea()
            
            VStack(spacing: 22) {
                Spacer()
                
                // Animated Glowing Checkmark Emblem
                ZStack {
                    Circle()
                        .fill(
                            RadialGradient(
                                colors: [Color(hex: "#10b981").opacity(0.35), Color.clear],
                                center: .center,
                                startRadius: 0,
                                endRadius: 65
                            )
                        )
                        .frame(width: 130, height: 130)
                    
                    Circle()
                        .fill(
                            LinearGradient(
                                colors: [Color(hex: "#10b981"), Color(hex: "#059669")],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )
                        .frame(width: 72, height: 72)
                        .overlay(
                            Circle()
                                .stroke(Color.white.opacity(0.40), lineWidth: 1.5)
                        )
                        .shadow(color: Color(hex: "#10b981").opacity(0.60), radius: 18, y: 4)
                    
                    Image(systemName: "checkmark")
                        .font(.system(size: 32, weight: .bold))
                        .foregroundColor(.white)
                }
                .scaleEffect(checkmarkScale)
                .opacity(checkmarkOpacity)
                
                VStack(spacing: 6) {
                    Text("Connected to YouTube Music")
                        .font(.system(size: 22, weight: .bold, design: .rounded))
                        .foregroundColor(.white)
                    
                    let email = engine.userEmail ?? engine.activeProfile?.email ?? "Google Account"
                    Text("Signed in as \(email)")
                        .font(.system(size: 13.5, weight: .medium, design: .rounded))
                        .foregroundColor(Color.white.opacity(0.80))
                        .lineLimit(1)
                }
                .opacity(contentOpacity)
                
                // Feature Sync Confirmation Badges
                HStack(spacing: 10) {
                    featureBadge(icon: "music.note.list", text: "Library Synced")
                    featureBadge(icon: "sparkles", text: "Direct Audio")
                    featureBadge(icon: "slider.horizontal.3", text: "In-Notch Controls")
                }
                .opacity(contentOpacity)
                
                Spacer()
                
                // Bottom Transition Status & Done Button
                VStack(spacing: 12) {
                    HStack(spacing: 6) {
                        ProgressView()
                            .scaleEffect(0.65)
                            .frame(width: 14, height: 14)
                        Text("Opening Morph Music Player...")
                            .font(.system(size: 12, weight: .medium, design: .rounded))
                            .foregroundColor(Color.white.opacity(0.60))
                    }
                    
                    Button(action: {
                        MorphHaptics.levelChange()
                        onDismiss()
                    }) {
                        Text("Done")
                            .font(.system(size: 13, weight: .semibold, design: .rounded))
                            .foregroundColor(.white)
                            .padding(.horizontal, 32)
                            .padding(.vertical, 8)
                            .background(
                                Capsule()
                                    .fill(Color.white.opacity(0.16))
                                    .overlay(Capsule().stroke(Color.white.opacity(0.30), lineWidth: 1.0))
                            )
                    }
                    .buttonStyle(.plain)
                }
                .opacity(contentOpacity)
                .padding(.bottom, 32)
            }
            .padding(.horizontal, 32)
        }
        .onAppear {
            withAnimation(.spring(response: 0.5, dampingFraction: 0.65)) {
                checkmarkScale = 1.0
                checkmarkOpacity = 1.0
            }
            withAnimation(.easeOut(duration: 0.4).delay(0.2)) {
                contentOpacity = 1.0
            }
        }
    }
    
    private func featureBadge(icon: String, text: String) -> some View {
        HStack(spacing: 5) {
            Image(systemName: icon)
                .font(.system(size: 11, weight: .semibold))
                .foregroundColor(Color(hex: "#10b981"))
            Text(text)
                .font(.system(size: 11, weight: .medium, design: .rounded))
                .foregroundColor(Color.white.opacity(0.85))
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color.white.opacity(0.08))
                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(Color.white.opacity(0.16), lineWidth: 0.8))
        )
    }
}
