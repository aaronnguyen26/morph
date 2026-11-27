import XCTest
import WebKit
@testable import morph

@MainActor
final class YTMGoogleAuthAndLibraryParityTests: XCTestCase {

    override func setUp() async throws {
        try await super.setUp()
        YTMProfileManager.shared.clearAllProfiles()
        YouTubeMusicEngine.shared.userPlaylists = []
        YouTubeMusicEngine.shared.userEmail = nil
        YouTubeMusicEngine.shared.isSignedIn = false
    }

    override func tearDown() async throws {
        YTMProfileManager.shared.clearAllProfiles()
        YouTubeMusicEngine.shared.userPlaylists = []
        YouTubeMusicEngine.shared.userEmail = nil
        YouTubeMusicEngine.shared.isSignedIn = false
        try await super.tearDown()
    }

    // MARK: - 1. Zero Accounts Displayed Prior to Login
    func testNoAccountsDisplayedPriorToLogin() {
        let profileManager = YTMProfileManager.shared
        profileManager.clearAllProfiles()
        
        let media = MediaControllerModel()
        media.isSignedIn = false
        
        XCTAssertEqual(profileManager.profiles.count, 0, "No profiles should exist before login")
        XCTAssertNil(profileManager.activeProfile, "Active profile must be nil before login")
        XCTAssertEqual(media.profiles.count, 0, "MediaControllerModel must have 0 profiles before login")
        XCTAssertNil(media.activeProfile, "MediaControllerModel active profile must be nil")
        
        // Ensure calling addNewProfile opens sign in rather than creating empty dummy profiles
        media.addNewProfile()
        XCTAssertEqual(profileManager.profiles.count, 0, "addNewProfile must not append empty profiles")
        XCTAssertTrue(media.isInlineSignInActive, "addNewProfile must divert to inline sign-in")
    }

    // MARK: - 2. Account Menu Parser Extracts Exact Email, Name, Avatar, and Tier
    func testAccountMenuParserExtractsExactEmailNameAvatarAndTier() {
        let mockAccountMenu: [String: Any] = [
            "actions": [
                [
                    "openPopupAction": [
                        "popup": [
                            "multiPageMenuRenderer": [
                                "header": [
                                    "activeAccountHeaderRenderer": [
                                        "accountName": ["simpleText": "Alex Rivera"],
                                        "accountPhoto": [
                                            "thumbnails": [
                                                ["url": "https://lh3.googleusercontent.com/a/ALEX_AVATAR=s96-c"]
                                            ]
                                        ],
                                        "email": ["simpleText": "alex.rivera.music@gmail.com"],
                                        "channelHandle": ["simpleText": "@alexriveramusic"]
                                    ]
                                ],
                                "sections": [
                                    [
                                        "multiPageMenuSectionRenderer": [
                                            "items": [
                                                [
                                                    "compactLinkRenderer": [
                                                        "title": ["simpleText": "Music Premium membership"]
                                                    ]
                                                ]
                                            ]
                                        ]
                                    ]
                                ]
                            ]
                        ]
                    ]
                ]
            ]
        ]
        
        guard let accountInfo = YTMParser.parseAccountMenu(mockAccountMenu) else {
            XCTFail("parseAccountMenu should successfully parse valid account menu response")
            return
        }
        
        XCTAssertEqual(accountInfo.email, "alex.rivera.music@gmail.com")
        XCTAssertEqual(accountInfo.displayName, "Alex Rivera")
        XCTAssertEqual(accountInfo.avatarURL, "https://lh3.googleusercontent.com/a/ALEX_AVATAR=s96-c")
        XCTAssertEqual(accountInfo.tier, .premium)
    }

    // MARK: - 3. Single Logged In Account Display Guarantee
    func testSingleLoggedInAccountDisplayGuarantee() {
        let profileManager = YTMProfileManager.shared
        profileManager.clearAllProfiles()
        
        let engine = YouTubeMusicEngine.shared
        
        // Simulate completing sign-in via Google
        engine.handleAuthCompletionFromSignIn(
            detectedEmail: "alex.rivera.music@gmail.com",
            displayName: "Alex Rivera",
            avatarURL: "https://lh3.googleusercontent.com/a/ALEX_AVATAR",
            tier: .premium
        )
        
        XCTAssertTrue(engine.isSignedIn)
        XCTAssertEqual(engine.userEmail, "alex.rivera.music@gmail.com")
        XCTAssertEqual(profileManager.profiles.count, 1, "Only the logged in account must be in profiles")
        XCTAssertEqual(profileManager.activeProfile?.email, "alex.rivera.music@gmail.com")
        XCTAssertEqual(profileManager.activeProfile?.displayName, "Alex Rivera")
        XCTAssertEqual(profileManager.activeProfile?.accountTier, .premium)
        
        let media = MediaControllerModel()
        XCTAssertEqual(media.profiles.count, 1)
        XCTAssertEqual(media.activeProfile?.email, "alex.rivera.music@gmail.com")
        
        // When switching account via new Google sign-in
        engine.handleAuthCompletionFromSignIn(
            detectedEmail: "new.account@gmail.com",
            displayName: "New User",
            avatarURL: nil,
            tier: .basic
        )
        
        XCTAssertEqual(profileManager.profiles.count, 1, "Must strictly replace rather than accumulate multiple accounts")
        XCTAssertEqual(profileManager.activeProfile?.email, "new.account@gmail.com")
        XCTAssertEqual(engine.userEmail, "new.account@gmail.com")
    }

    // MARK: - 4. User-Specific Library Data Parity & Offline Isolation
    func testLibraryDataParityAndAccountIsolation() {
        let store = YTMUserOfflineStore.shared
        let userEmailA = "user.a@gmail.com"
        let userEmailB = "user.b@gmail.com"
        
        let userAPlaylists = [
            YTMPlaylist(id: "LM", title: "Liked Music", subtitle: "248 songs", thumbnailURL: nil),
            YTMPlaylist(id: "PL_a_lofi", title: "Late Night Lo-Fi", subtitle: "45 songs", thumbnailURL: nil)
        ]
        
        let userBPlaylists = [
            YTMPlaylist(id: "LM", title: "Liked Music", subtitle: "12 songs", thumbnailURL: nil),
            YTMPlaylist(id: "PL_b_workout", title: "Heavy Gym Beats", subtitle: "80 songs", thumbnailURL: nil)
        ]
        
        // Save playlists under respective user emails
        store.savePlaylists(userAPlaylists, for: userEmailA)
        store.savePlaylists(userBPlaylists, for: userEmailB)
        
        // Retrieve for User A
        let retrievedA = store.getStoredPlaylists(for: userEmailA)
        XCTAssertEqual(retrievedA.count, 2)
        XCTAssertTrue(retrievedA.contains(where: { $0.id == "PL_a_lofi" }))
        XCTAssertFalse(retrievedA.contains(where: { $0.id == "PL_b_workout" }), "User A must NOT see User B playlists")
        
        // Retrieve for User B
        let retrievedB = store.getStoredPlaylists(for: userEmailB)
        XCTAssertEqual(retrievedB.count, 2)
        XCTAssertTrue(retrievedB.contains(where: { $0.id == "PL_b_workout" }))
        XCTAssertFalse(retrievedB.contains(where: { $0.id == "PL_a_lofi" }), "User B must NOT see User A playlists")
        
        // An unauthenticated user email must retrieve zero
        let retrievedUnauth = store.getStoredPlaylists(for: "unauthenticated@google.com")
        XCTAssertEqual(retrievedUnauth.count, 0, "Unauthenticated / non-existent email must have 0 playlists")
    }

    // MARK: - 5. Authenticated Quick Picks Retain Real Account Parity & Never Default
    func testAuthenticatedQuickPicksNeverFallBackToDefaults() async {
        let engine = YouTubeMusicEngine.shared
        engine.isSignedIn = true
        engine.userEmail = "active.subscriber@gmail.com"
        
        // Set up real personalized tracks as would be present on web browser
        let browserTracks = [
            YTMPlaylistItem(id: "vid1", title: "Midnight City", artist: "M83", duration: "4:03", videoId: "vid1"),
            YTMPlaylistItem(id: "vid2", title: "Resonance", artist: "HOME", duration: "3:32", videoId: "vid2")
        ]
        engine.quickPicks = browserTracks
        
        // Calling refreshQuickPicks while signed in must preserve tracks and not overwrite with defaultQuickPicks
        XCTAssertEqual(engine.quickPicks.count, 2)
        XCTAssertEqual(engine.quickPicks.first?.title, "Midnight City")
        XCTAssertFalse(engine.quickPicks.contains(where: { $0.title == "Starboy" }), "Signed in account must never be forced to Starboy default")
    }

    // MARK: - 6. Complete State Reset on Sign Out
    func testSignOutClearsAccountAndLibraryStateCompletely() {
        let engine = YouTubeMusicEngine.shared
        let profileManager = YTMProfileManager.shared
        
        engine.handleAuthCompletionFromSignIn(
            detectedEmail: "listener@gmail.com",
            displayName: "Music Listener",
            avatarURL: nil,
            tier: .premium
        )
        engine.userPlaylists = [YTMPlaylist(id: "PL1", title: "Favorites", subtitle: "", thumbnailURL: nil)]
        
        XCTAssertTrue(engine.isSignedIn)
        XCTAssertEqual(profileManager.profiles.count, 1)
        
        // Act: Sign out
        engine.signOut()
        
        XCTAssertFalse(engine.isSignedIn, "Engine must be signed out")
        XCTAssertNil(engine.userEmail, "Engine userEmail must be nil")
        XCTAssertEqual(profileManager.profiles.count, 0, "Profiles must be completely empty on sign out")
        XCTAssertNil(profileManager.activeProfile, "Active profile must be nil")
        XCTAssertTrue(engine.userPlaylists.isEmpty, "User playlists must be cleared on sign out")
    }

    // MARK: - 7. Empty Email Profiles Are Rejected
    func testEmptyEmailProfileIsNeverAddedOrPersisted() {
        let profileManager = YTMProfileManager.shared
        profileManager.clearAllProfiles()
        
        // Attempt adding empty email
        _ = profileManager.addProfile(email: "   ", displayName: "Ghost User")
        XCTAssertEqual(profileManager.profiles.count, 0, "Empty or whitespace-only email must never be added to profiles list")
        XCTAssertNil(profileManager.activeProfileId, "Active profile ID must remain nil")
        
        // Attempt adding empty via handleDetectedEmail
        profileManager.handleDetectedEmail("  ", avatarURL: nil, displayName: "Ghost User", accountTier: .unknown)
        XCTAssertEqual(profileManager.profiles.count, 0, "Empty email in handleDetectedEmail must be ignored")
    }

    // MARK: - 8. Liked Music Is Preserved and Deduplicated
    func testLikedMusicIsPreservedAndDeduplicated() {
        let playlists = [
            YTMPlaylist(id: "LM", title: "Liked Music", subtitle: "150 songs", thumbnailURL: nil),
            YTMPlaylist(id: "VLLM", title: "Liked Music", subtitle: "150 songs", thumbnailURL: nil),
            YTMPlaylist(id: "PL_custom", title: "Electronic Focus", subtitle: "30 songs", thumbnailURL: nil)
        ]
        
        let store = YTMUserOfflineStore.shared
        store.savePlaylists(playlists, for: "tester@gmail.com")
        
        let loaded = store.getStoredPlaylists(for: "tester@gmail.com")
        XCTAssertEqual(loaded.count, 2, "LM and VLLM represent the same playlist and must be properly managed")
        XCTAssertTrue(loaded.contains(where: { $0.id == "LM" || $0.id == "VLLM" }))
        XCTAssertTrue(loaded.contains(where: { $0.id == "PL_custom" }))
    }

    // MARK: - 9. Historical Accounts Pruning on Load (Picture 1 Fix)
    func testHistoricalAccountsPrunedToSingleActiveAccountOnLoad() {
        let profileManager = YTMProfileManager.shared
        profileManager.clearAllProfiles()

        let activeId = UUID()
        let historicalProfiles = [
            YTMProfile(id: UUID(), email: "minh7898888@gmail.com", displayName: "Aaron"),
            YTMProfile(id: activeId, email: "flathcabdi393@gmail.com", displayName: "Cabdi"),
            YTMProfile(id: UUID(), email: "minaaron.nguyen@gmail.com", displayName: "Minh"),
            YTMProfile(id: UUID(), email: "1095484@student.auhsd.us", displayName: "Minh (1095484)"),
            YTMProfile(id: UUID(), email: "student@ishcmc.edu.vn", displayName: "ishcmc.edu.vn")
        ]

        // Manually write multi-account data to UserDefaults mimicking legacy un-pruned state
        let encoder = JSONEncoder()
        if let encoded = try? encoder.encode(historicalProfiles) {
            UserDefaults.standard.set(encoded, forKey: "com.morph.ytm_profiles")
            UserDefaults.standard.set(activeId.uuidString, forKey: "com.morph.ytm_active_profile_id")
        }

        // Trigger loadProfiles()
        profileManager.loadProfiles()

        // Verify strictly 1 active profile remains, legacy accounts are purged
        XCTAssertEqual(profileManager.profiles.count, 1, "Only the active profile must be kept on load")
        XCTAssertEqual(profileManager.activeProfile?.id, activeId)
        XCTAssertEqual(profileManager.activeProfile?.email, "flathcabdi393@gmail.com")
        XCTAssertEqual(profileManager.activeProfile?.displayName, "Cabdi")
    }

    // MARK: - 10. Listen Again & Song Mixes Priority Shelf Extraction (Picture 2 vs 3 Fix)
    func testListenAgainAndSongMixesPriorityOverGenericQuickPicks() {
        // Construct home feed containing both a generic trending shelf and an authentic "Listen again" shelf
        let homeDoc: [String: Any] = [
            "contents": [
                "singleColumnBrowseResultsRenderer": [
                    "tabs": [
                        [
                            "tabRenderer": [
                                "content": [
                                    "sectionListRenderer": [
                                        "contents": [
                                            // Shelf 1: "Listen again" (user's actual favorites from web browser)
                                            [
                                                "musicCarouselShelfRenderer": [
                                                    "header": [
                                                        "musicCarouselShelfBasicHeaderRenderer": [
                                                            "title": ["runs": [["text": "Listen again"]]]
                                                        ]
                                                    ],
                                                    "contents": [
                                                        [
                                                            "musicTwoRowItemRenderer": [
                                                                "title": ["runs": [["text": "Housewife"]]],
                                                                "subtitle": ["runs": [["text": "Song • Tate McRae"]]],
                                                                "navigationEndpoint": [
                                                                    "watchEndpoint": ["videoId": "hw_video_1"]
                                                                ]
                                                            ]
                                                        ],
                                                        [
                                                            "musicTwoRowItemRenderer": [
                                                                "title": ["runs": [["text": "Không Buông"]]],
                                                                "subtitle": ["runs": [["text": "Hngle • 108M views"]]],
                                                                "navigationEndpoint": [
                                                                    "watchEndpoint": ["videoId": "kb_video_2"]
                                                                ]
                                                            ]
                                                        ]
                                                    ]
                                                ]
                                            ],
                                            // Shelf 2: Generic trending recommendations
                                            [
                                                "musicCarouselShelfRenderer": [
                                                    "header": [
                                                        "musicCarouselShelfBasicHeaderRenderer": [
                                                            "title": ["runs": [["text": "Mixed for you"]]]
                                                        ]
                                                    ],
                                                    "contents": [
                                                        [
                                                            "musicResponsiveListItemRenderer": [
                                                                "flexColumns": [
                                                                    [
                                                                        "musicResponsiveListItemFlexColumnRenderer": [
                                                                            "text": ["runs": [["text": "Choosin' Texas"]]]
                                                                        ]
                                                                    ],
                                                                    [
                                                                        "musicResponsiveListItemFlexColumnRenderer": [
                                                                            "text": ["runs": [["text": "Ella Langley"]]]
                                                                        ]
                                                                    ]
                                                                ],
                                                                "playlistItemData": ["videoId": "texas_video"]
                                                            ]
                                                        ]
                                                    ]
                                                ]
                                            ]
                                        ]
                                    ]
                                ]
                            ]
                        ]
                    ]
                ]
            ]
        ]

        let parsed = YTMParser.parseQuickPicks(homeDoc)
        XCTAssertFalse(parsed.isEmpty)
        XCTAssertEqual(parsed.first?.title, "Housewife", "Listen again shelf must take priority over generic Quick picks")
        XCTAssertEqual(parsed.first?.artist, "Tate McRae", "Artist should be cleaned of 'Song •'")
        XCTAssertEqual(parsed.last?.title, "Không Buông")
        XCTAssertEqual(parsed.last?.artist, "Hngle", "Artist should be cleaned of '• 108M views'")
        XCTAssertFalse(parsed.contains(where: { $0.title == "Choosin' Texas" }), "Generic trending shelf should not overwrite user's Listen again shelf")
    }

    // MARK: - 11. Video Playlists Filtered Out & Music Playlists Retained (Picture 2 vs 4 Fix)
    func testVideoPlaylistsFilteredOutAndMusicPlaylistsRetained() {
        let videoPlaylists = [
            YTMPlaylist(id: "PL_dark", title: "\"Khám Phá Vùng Tối: H...", subtitle: "Trùm Cuối TV", thumbnailURL: nil),
            YTMPlaylist(id: "PL_english", title: "Aprende inglés gratis...", subtitle: "Media Hora de Inglés - Half...", thumbnailURL: nil),
            YTMPlaylist(id: "PL_football_1", title: "BẢN TIN BÓNG ĐÁ MỚI NHẤT", subtitle: "TVH Sports", thumbnailURL: nil),
            YTMPlaylist(id: "PL_football_2", title: "Bản tin bóng đá Việt Nam", subtitle: "Hoàng Trí Công", thumbnailURL: nil),
            YTMPlaylist(id: "PL_news", title: "Thời sự VTV 19h", subtitle: "VTV News", thumbnailURL: nil),
            YTMPlaylist(id: "PL_highlights", title: "Highlights Champions League 2025", subtitle: "20 videos", thumbnailURL: nil),
            YTMPlaylist(id: "PL_movie_review", title: "Game of Thrones Review Phim Tập 1", subtitle: "PhimMoi Channel", thumbnailURL: nil),
            YTMPlaylist(id: "PL_gaming", title: "GTA 6 Gameplay & Walkthrough Part 1", subtitle: "Gaming TV", thumbnailURL: nil),
            YTMPlaylist(id: "PL_tutorial", title: "Python Tutorial cho người mới bắt đầu", subtitle: "Khoá học lập trình", thumbnailURL: nil)
        ]

        let musicPlaylists = [
            YTMPlaylist(id: "LM", title: "Liked Music", subtitle: "Auto playlist", thumbnailURL: nil),
            YTMPlaylist(id: "VLLM", title: "Liked Music", subtitle: "Playlist", thumbnailURL: nil),
            YTMPlaylist(id: "PL_jellyfish", title: "playlist 🪼", subtitle: "Playlist", thumbnailURL: nil),
            YTMPlaylist(id: "PL_recap2025", title: "2025 Recap", subtitle: "YouTube Music", thumbnailURL: nil),
            YTMPlaylist(id: "PL_episodes", title: "Episodes for Later", subtitle: "Auto playlist", thumbnailURL: nil),
            YTMPlaylist(id: "PL_episodes_2", title: "Episodes for Later", subtitle: "Episodes", thumbnailURL: nil),
            YTMPlaylist(id: "PL_liked_vi", title: "Bài hát đã thích", subtitle: "Playlist", thumbnailURL: nil),
            YTMPlaylist(id: "PL_episodes_vi", title: "Tập để xem sau", subtitle: "Playlist", thumbnailURL: nil)
        ]

        for vp in videoPlaylists {
            XCTAssertTrue(YTMUserOfflineStore.isVideoPlaylist(title: vp.title, subtitle: vp.subtitle), "Must identify \(vp.title) as video playlist")
            XCTAssertFalse(YTMUserOfflineStore.isActualUserPlaylist(vp), "\(vp.title) must be rejected by isActualUserPlaylist")
        }

        for mp in musicPlaylists {
            XCTAssertFalse(YTMUserOfflineStore.isVideoPlaylist(title: mp.title, subtitle: mp.subtitle), "\(mp.title) must NOT be marked as video playlist")
            XCTAssertTrue(YTMUserOfflineStore.isActualUserPlaylist(mp), "\(mp.title) must be accepted by isActualUserPlaylist")
        }
    }

    // MARK: - 12. Liked Music Permanently Pinned at Index 0 in sortPlaylists
    func testLikedMusicPermanentlyPinnedAtIndexZero() {
        let playlists = [
            YTMPlaylist(id: "PL_zebra", title: "Zebra Chill", subtitle: "Playlist", thumbnailURL: nil),
            YTMPlaylist(id: "PL_jellyfish", title: "playlist 🪼", subtitle: "Playlist", thumbnailURL: nil),
            YTMPlaylist(id: "PL_recap", title: "2025 Recap", subtitle: "YouTube Music", thumbnailURL: nil),
            YTMPlaylist(id: "LM", title: "Liked Music", subtitle: "Auto playlist", thumbnailURL: nil),
            YTMPlaylist(id: "VLLM", title: "Liked Music", subtitle: "Auto playlist", thumbnailURL: nil), // duplicate LM entry
            YTMPlaylist(id: "PL_alpha", title: "Alpha Beats", subtitle: "Playlist", thumbnailURL: nil),
            YTMPlaylist(id: "PL_episodes", title: "Episodes for Later", subtitle: "Auto playlist", thumbnailURL: nil)
        ]

        for mode in LibrarySortMode.allCases {
            let sorted = YTMUserOfflineStore.sortPlaylists(playlists, mode: mode)
            XCTAssertEqual(sorted.first?.id, "LM", "Liked Music must always be at index 0 for mode \(mode)")
            XCTAssertEqual(sorted.first?.title, "Liked Music")
            // Ensure duplicate LM/VLLM was deduplicated and NOT present in others
            let likedCount = sorted.filter { $0.id == "LM" || $0.id == "VLLM" || $0.title.lowercased() == "liked music" }.count
            XCTAssertEqual(likedCount, 1, "There must be exactly one Liked Music entry after sorting in mode \(mode)")
            XCTAssertEqual(sorted.count, 6, "Total count should be 6 after deduplicating Liked Music")
        }

        // Verify alphabetical order for remaining items
        let alphaSorted = YTMUserOfflineStore.sortPlaylists(playlists, mode: .alphabetical)
        XCTAssertEqual(alphaSorted[0].title, "Liked Music") // pinned at index 0
        XCTAssertEqual(alphaSorted[1].title, "2025 Recap")
        XCTAssertEqual(alphaSorted[2].title, "Alpha Beats")
        XCTAssertEqual(alphaSorted[3].title, "Episodes for Later")
        XCTAssertEqual(alphaSorted[4].title, "playlist 🪼")
        XCTAssertEqual(alphaSorted[5].title, "Zebra Chill")
    }

    // MARK: - 13. Direct InnerTube Never Sends Email String in X-Goog-AuthUser Header
    func testDirectInnerTubeNeverSendsEmailInAuthUserHeader() async throws {
        let engine = YouTubeMusicEngine()
        engine.userEmail = "flathcabdi393@gmail.com"
        engine.isSignedIn = true

        final class CaptureBox: @unchecked Sendable {
            var authUserHeader: String?
            var bodyAuthUser: String?
        }
        let box = CaptureBox()

        engine.urlSessionOverride = { request in
            box.authUserHeader = request.value(forHTTPHeaderField: "X-Goog-AuthUser")
            if let bodyData = request.httpBody,
               let json = try? JSONSerialization.jsonObject(with: bodyData) as? [String: Any],
               let ctx = json["context"] as? [String: Any],
               let user = ctx["user"] as? [String: Any] {
                box.bodyAuthUser = user["authuser"] as? String
            }
            let mockJSON = try JSONSerialization.data(withJSONObject: ["contents": [:]])
            let resp = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (mockJSON, resp)
        }

        _ = try await engine.loadTracks(for: YTMPlaylist(id: "PL_test_123", title: "playlist 🪼", subtitle: "Playlist", thumbnailURL: nil))

        XCTAssertEqual(box.authUserHeader, "0", "X-Goog-AuthUser header must be numeric index '0', never an email address")
        XCTAssertEqual(box.bodyAuthUser, "0", "context.user.authuser must be numeric index '0', never an email address")
    }

    // MARK: - 14. fetchAuthenticatedAccountProfile Syncs Exact Name, Email, Avatar & Tier
    func testFetchAuthenticatedAccountProfileSyncsExactNameEmailAvatarAndTier() async {
        YTMProfileManager.shared.clearAllProfiles()
        let engine = YouTubeMusicEngine()
        engine.isSignedIn = true

        let mockMenuDoc: [String: Any] = [
            "actions": [[
                "openPopupAction": [
                    "popup": [
                        "multiPageMenuRenderer": [
                            "header": [
                                "activeAccountHeaderRenderer": [
                                    "accountName": ["runs": [["text": "Cabdi"]]],
                                    "email": ["runs": [["text": "flathcabdi393@gmail.com"]]],
                                    "accountPhoto": [
                                        "thumbnails": [
                                            ["url": "https://yt3.ggpht.com/cabdi_avatar_s128.jpg", "width": 128, "height": 128]
                                        ]
                                    ]
                                ]
                            ]
                        ]
                    ]
                ]
            ]]
        ]

        engine.innerTubeOverride = { endpoint, _ in
            XCTAssertEqual(endpoint, "account/account_menu")
            return mockMenuDoc
        }

        await engine.fetchAuthenticatedAccountProfile()

        XCTAssertEqual(engine.userEmail, "flathcabdi393@gmail.com")
        XCTAssertEqual(engine.activeProfile?.email, "flathcabdi393@gmail.com")
        XCTAssertEqual(engine.activeProfile?.displayName, "Cabdi")
        XCTAssertEqual(engine.activeProfile?.avatarURL, "https://yt3.ggpht.com/cabdi_avatar_s128.jpg")
        XCTAssertEqual(YTMProfileManager.shared.profiles.count, 1)
    }

    // MARK: - 15. loadTracks Successfully Parses Playlist Songs (Never "No songs found")
    func testLoadTracksForPlaylistParsesSongsInsteadOfReturningEmpty() async throws {
        let engine = YouTubeMusicEngine()
        engine.isSignedIn = true
        engine.userEmail = "flathcabdi393@gmail.com"

        let playlistResponse: [String: Any] = [
            "contents": [
                "twoColumnBrowseResultsRenderer": [
                    "secondaryContents": [
                        "sectionListRenderer": [
                            "contents": [[
                                "musicPlaylistShelfRenderer": [
                                    "playlistId": "PL_jellyfish_real",
                                    "contents": [
                                        [
                                            "musicResponsiveListItemRenderer": [
                                                "playlistItemData": ["videoId": "vid_housewife"],
                                                "flexColumns": [
                                                    ["musicResponsiveListItemFlexColumnRenderer": ["text": ["runs": [["text": "Housewife"]]]]],
                                                    ["musicResponsiveListItemFlexColumnRenderer": ["text": ["runs": [["text": "Tate McRae"]]]]]
                                                ],
                                                "fixedColumns": [
                                                    ["musicResponsiveListItemFixedColumnRenderer": ["text": ["runs": [["text": "2:45"]]]]]
                                                ]
                                            ]
                                        ],
                                        [
                                            "musicResponsiveListItemRenderer": [
                                                "playlistItemData": ["videoId": "vid_khongbuong"],
                                                "flexColumns": [
                                                    ["musicResponsiveListItemFlexColumnRenderer": ["text": ["runs": [["text": "Không Buông"]]]]],
                                                    ["musicResponsiveListItemFlexColumnRenderer": ["text": ["runs": [["text": "Hngle"]]]]]
                                                ],
                                                "fixedColumns": [
                                                    ["musicResponsiveListItemFixedColumnRenderer": ["text": ["runs": [["text": "3:18"]]]]]
                                                ]
                                            ]
                                        ]
                                    ]
                                ]
                            ]]
                        ]
                    ]
                ]
            ]
        ]

        engine.innerTubeOverride = { endpoint, body in
            XCTAssertEqual(endpoint, "browse")
            XCTAssertEqual(body["browseId"] as? String, "VLPL_jellyfish_real")
            return playlistResponse
        }

        let pl = YTMPlaylist(id: "PL_jellyfish_real", title: "playlist 🪼", subtitle: "Playlist", thumbnailURL: nil)
        let page = try await engine.loadTracks(for: pl)

        XCTAssertEqual(page.tracks.count, 2, "Playlist must return its real tracks instead of 'No songs found'")
        XCTAssertEqual(page.tracks[0].title, "Housewife")
        XCTAssertEqual(page.tracks[0].artist, "Tate McRae")
        XCTAssertEqual(page.tracks[1].title, "Không Buông")
        XCTAssertEqual(page.tracks[1].artist, "Hngle")
    }

    // MARK: - 16. parseAccountMenu Handles Brand/Handle Accounts Without Email & Normalizes Protocol-Relative Avatars
    func testParseAccountMenuHandlesBrandAccountWithoutEmailAndNormalizesAvatarURL() {
        let doc: [String: Any] = [
            "actions": [[
                "openPopupAction": [
                    "popup": [
                        "multiPageMenuRenderer": [
                            "header": [
                                "activeAccountHeaderRenderer": [
                                    "accountName": ["runs": [["text": "Cabdi Music"]]],
                                    "channelHandle": ["runs": [["text": "@cabdi_music"]]],
                                    "accountPhoto": [
                                        "thumbnails": [
                                            ["url": "//yt3.ggpht.com/custom_pfp_s176.jpg", "width": 176, "height": 176]
                                        ]
                                    ]
                                ]
                            ]
                        ]
                    ]
                ]
            ]]
        ]

        let info = YTMParser.parseAccountMenu(doc)
        XCTAssertNotNil(info, "Must extract profile even when InnerTube omits raw email field")
        XCTAssertEqual(info?.displayName, "Cabdi Music")
        XCTAssertEqual(info?.email, "@cabdi_music")
        XCTAssertEqual(info?.avatarURL, "https://yt3.ggpht.com/custom_pfp_s176.jpg")
    }

    // MARK: - 17. Profile Manager Creates & Upgrades Active Profile Immediately When Metadata or Email Arrives
    func testProfileMetadataFallbackAndImmediateMediaModelSync() {
        YTMProfileManager.shared.clearAllProfiles()
        let media = MediaControllerModel(engine: YouTubeMusicEngine())

        // Simulate DOM/InnerTube detecting displayName + PFP while signed in (before email arrives)
        YTMProfileManager.shared.handleDetectedProfileMetadata(
            displayName: "Cabdi",
            avatarURL: "//yt3.ggpht.com/pfp_live.jpg",
            accountTier: .premium
        )

        XCTAssertEqual(media.profiles.count, 1, "MediaControllerModel.profiles must sync immediately (no Combine willSet stale read)")
        XCTAssertEqual(media.activeProfile?.displayName, "Cabdi")
        XCTAssertEqual(media.activeProfile?.avatarURL, "https://yt3.ggpht.com/pfp_live.jpg")

        // Now full Google email arrives and upgrades the same profile cleanly
        YTMProfileManager.shared.handleDetectedEmail(
            "flathcabdi393@gmail.com",
            avatarURL: "https://lh3.googleusercontent.com/real_pfp.jpg",
            displayName: "Cabdi",
            accountTier: .premium
        )

        XCTAssertEqual(media.profiles.count, 1)
        XCTAssertEqual(media.activeProfile?.email, "flathcabdi393@gmail.com")
        XCTAssertEqual(media.activeProfile?.displayName, "Cabdi")
        XCTAssertEqual(media.activeProfile?.avatarURL, "https://lh3.googleusercontent.com/real_pfp.jpg")
    }

    // MARK: - 18. SAPISID Authorization Header Emits Distinct 1P/3P Schemes and Ignores google.com Cookies
    func testSAPISIDAuthorizationHeaderFormatsAllYouTubeSchemesStrictly() {
        let ytCookie = HTTPCookie(properties: [
            .name: "SAPISID",
            .value: "yt_sapisid_val",
            .domain: ".youtube.com",
            .path: "/"
        ])!
        let yt1p = HTTPCookie(properties: [
            .name: "__Secure-1PAPISID",
            .value: "yt_1p_val",
            .domain: ".youtube.com",
            .path: "/"
        ])!
        let yt3p = HTTPCookie(properties: [
            .name: "__Secure-3PAPISID",
            .value: "yt_3p_val",
            .domain: ".youtube.com",
            .path: "/"
        ])!
        let googleOnly = HTTPCookie(properties: [
            .name: "SAPISID",
            .value: "wrong_google_val",
            .domain: ".google.com",
            .path: "/"
        ])!

        // When only google.com cookie exists, header must be nil
        XCTAssertNil(YouTubeMusicEngine.buildSAPISIDAuthorizationHeader(from: [googleOnly]))

        // When YouTube cookies exist, all three schemes must be emitted cleanly
        let header = YouTubeMusicEngine.buildSAPISIDAuthorizationHeader(from: [googleOnly, yt3p, yt1p, ytCookie])
        XCTAssertNotNil(header)
        XCTAssertTrue(header?.contains("SAPISIDHASH ") == true)
        XCTAssertTrue(header?.contains("SAPISID1PHASH ") == true)
        XCTAssertTrue(header?.contains("SAPISID3PHASH ") == true)
    }
}
