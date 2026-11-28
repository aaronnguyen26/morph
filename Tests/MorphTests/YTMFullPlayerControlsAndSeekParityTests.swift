import XCTest
import AppKit
import Combine
@testable import morph

@MainActor
final class YTMFullPlayerControlsAndSeekParityTests: XCTestCase {
    private var model: NotchModel!
    private var engine: YouTubeMusicEngine!
    private var cancellables: Set<AnyCancellable> = []

    override func setUp() async throws {
        try await super.setUp()
        engine = YouTubeMusicEngine()
        let media = MediaControllerModel(engine: engine)
        model = NotchModel(media: media)
        model.isGlassIslandEnabled = true
        YTMProfileManager.shared.clearAllProfiles()
    }

    override func tearDown() async throws {
        cancellables.removeAll()
        YTMProfileManager.shared.clearAllProfiles()
        model.media.clearCatalogSearch()
        model.resetTransientStateOnCollapse()
        model = nil
        engine = nil
        try await super.tearDown()
    }

    // MARK: - 1. Seek & Progress Bar Synchronization

    func testBackwardAndForwardSeekAndFormattedTimeDoNotTrapStaleTimestamp() async throws {
        engine.parseIncomingPayload([
            "title": "Midnight City",
            "artist": "M83",
            "duration": 243.0,
            "currentTime": 95.0,
            "isPlaying": true,
            "isSignedIn": true
        ])
        await Task.yield()

        XCTAssertEqual(model.media.currentTime, 95.0, accuracy: 0.5)
        XCTAssertEqual(model.glassTrackCurrentSeconds, 95)
        XCTAssertEqual(model.formattedGlassTrackCurrentTime, "1:35")

        // Backward seek from 95s -> 18s (must NOT be clamped to max(95, 18))
        model.seekGlassMusic(toSeconds: 18.0)
        XCTAssertEqual(model.media.currentTime, 18.0, accuracy: 0.5)
        XCTAssertEqual(model.glassTrackCurrentSeconds, 18)
        XCTAssertEqual(model.formattedGlassTrackCurrentTime, "0:18")
        XCTAssertEqual(model.media.activeSeekTarget ?? -1, 18.0, accuracy: 0.1)

        // Stale pre-seek DOM poll during lockout must NOT snap progress back to 95s
        engine.parseIncomingPayload([
            "title": "Midnight City",
            "artist": "M83",
            "duration": 243.0,
            "currentTime": 95.0,
            "isPlaying": true,
            "isSignedIn": true
        ])
        await Task.yield()
        XCTAssertEqual(model.media.currentTime, 18.0, accuracy: 0.5)
        XCTAssertEqual(model.formattedGlassTrackCurrentTime, "0:18")

        // Forward seek from 18s -> 140s
        model.seekGlassMusic(to: 140)
        XCTAssertEqual(model.media.currentTime, 140.0, accuracy: 0.5)
        XCTAssertEqual(model.glassTrackCurrentSeconds, 140)
        XCTAssertEqual(model.formattedGlassTrackCurrentTime, "2:20")
    }

    func testZeroSecondAndPausedSeeksArePreservedAndNotDropped() async throws {
        engine.parseIncomingPayload([
            "title": "Blinding Lights",
            "artist": "The Weeknd",
            "duration": 200.0,
            "currentTime": 64.0,
            "isPlaying": false,
            "isSignedIn": true
        ])
        model.media.userIntentionallyPaused = true
        await Task.yield()

        // Seek to 0:00 while paused must update currentTime, formatted time, and lockout target = 0.0
        model.media.seek(toSeconds: 0.0)
        XCTAssertEqual(model.media.currentTime, 0.0, accuracy: 0.1)
        XCTAssertEqual(model.media.activeSeekTarget ?? -1, 0.0, accuracy: 0.1)
        XCTAssertEqual(model.glassTrackCurrentSeconds, 0)
        XCTAssertEqual(model.formattedGlassTrackCurrentTime, "0:00")

        // Scrubbing while duration == 0 must still update currentTime instead of dropping seek
        model.media.duration = 0
        model.media.seek(toSeconds: 42.0)
        XCTAssertEqual(model.media.currentTime, 42.0, accuracy: 0.1)
        XCTAssertEqual(model.glassTrackCurrentSeconds, 42)
    }

    func testUserScrubbingProtectsCurrentTimeFromIncomingPolls() async throws {
        engine.parseIncomingPayload([
            "title": "Starboy",
            "artist": "The Weeknd",
            "duration": 230.0,
            "currentTime": 30.0,
            "isPlaying": true,
            "isSignedIn": true
        ])
        await Task.yield()

        model.setGlassMusicScrubbing(true)
        XCTAssertTrue(model.media.isUserScrubbing)
        model.media.currentTime = 120.0
        model.glassTrackCurrentSeconds = 120

        // Incoming 31s poll while user finger is dragging knob must not overwrite 120s
        engine.parseIncomingPayload([
            "title": "Starboy",
            "artist": "The Weeknd",
            "duration": 230.0,
            "currentTime": 31.0,
            "isPlaying": true,
            "isSignedIn": true
        ])
        await Task.yield()

        XCTAssertEqual(model.media.currentTime, 120.0, accuracy: 0.5)
        XCTAssertEqual(model.glassTrackCurrentSeconds, 120)

        model.setGlassMusicScrubbing(false)
        XCTAssertFalse(model.media.isUserScrubbing)
    }

    // MARK: - 2. Transport Controls, Like Lockout, Shuffle & Repeat

    func testLikeAndDislikeOptimisticToggleProtectedByLockout() async throws {
        engine.parseIncomingPayload([
            "title": "Levitating",
            "artist": "Dua Lipa",
            "duration": 203.0,
            "currentTime": 10.0,
            "isPlaying": true,
            "isLiked": false,
            "isDisliked": false,
            "isSignedIn": true
        ])
        await Task.yield()

        model.media.toggleLike()
        XCTAssertTrue(model.media.isLiked)
        XCTAssertFalse(model.media.isDisliked)

        // Immediate stale DOM poll still reporting isLiked: false must NOT overwrite optimistic Like
        engine.parseIncomingPayload([
            "title": "Levitating",
            "artist": "Dua Lipa",
            "duration": 203.0,
            "currentTime": 11.0,
            "isPlaying": true,
            "isLiked": false,
            "isDisliked": false,
            "isSignedIn": true
        ])
        await Task.yield()
        XCTAssertTrue(model.media.isLiked)

        model.media.toggleDislike()
        XCTAssertTrue(model.media.isDisliked)
        XCTAssertFalse(model.media.isLiked)
    }

    func testPlayFallsBackToQueueOrPlaylistWhenTrackTitleIsEmpty() {
        let track = YTMPlaylistItem(id: "t1", title: "Fallback Song", artist: "Artist A", duration: "3:10", isPlaying: false, videoId: "dQw4w9WgXcQ")
        model.media.trackTitle = ""
        model.media.playlist = [track]

        model.media.play()

        XCTAssertEqual(model.media.trackTitle, "Fallback Song")
        XCTAssertTrue(model.media.isPlaying)
    }

    func testPlayGlassSelectedPlaylistAllWithShuffleEnabledDoesNotTurnShuffleOff() {
        let pl = YTMPlaylist(
            id: "PLshuffle",
            title: "Shuffle Test",
            tracks: [
                YTMPlaylistItem(id: "v1", title: "Song 1", artist: "Artist 1", duration: "3:00", isPlaying: false, videoId: "vid1"),
                YTMPlaylistItem(id: "v2", title: "Song 2", artist: "Artist 2", duration: "3:15", isPlaying: false, videoId: "vid2")
            ],
            browseId: "VLPLshuffle",
            kind: .playlist
        )
        model.media.playlists = [pl]
        model.selectGlassPlaylist(pl)
        model.media.isShuffle = true

        model.playGlassSelectedPlaylistAll(shuffle: true)

        XCTAssertTrue(model.media.isShuffle, "Shuffle Play All must keep shuffle ON instead of toggling it OFF")
        XCTAssertEqual(model.media.playlist.count, 2)
    }

    // MARK: - 3. Queue Suppression, Metadata & InnerTube Parsing

    func testClearQueueSuppressesIdenticalDOMQueueResurrectionUntilTrackChanges() async throws {
        let queuePayload: [[String: Any]] = [
            ["id": "0", "title": "Song One", "artist": "Artist 1", "duration": "3:00", "isPlaying": true, "videoId": "vid00000001"],
            ["id": "1", "title": "Song Two", "artist": "Artist 2", "duration": "3:20", "isPlaying": false, "videoId": "vid00000002"]
        ]
        engine.parseIncomingPayload([
            "title": "Song One",
            "artist": "Artist 1",
            "duration": 180.0,
            "currentTime": 12.0,
            "isPlaying": true,
            "isSignedIn": true,
            "videoId": "vid00000001",
            "queue": queuePayload
        ])
        await Task.yield()
        XCTAssertEqual(model.media.playlist.count, 2)
        XCTAssertEqual(model.media.playlist[1].videoId, "vid00000002")

        // Clearing queue must suppress the identical incoming DOM queue payload
        model.media.clearQueue()
        XCTAssertTrue(model.media.playlist.isEmpty)

        engine.parseIncomingPayload([
            "title": "Song One",
            "artist": "Artist 1",
            "duration": 180.0,
            "currentTime": 14.0,
            "isPlaying": true,
            "isSignedIn": true,
            "videoId": "vid00000001",
            "queue": queuePayload
        ])
        await Task.yield()
        XCTAssertTrue(model.media.playlist.isEmpty, "Immediate identical DOM poll must not resurrect cleared queue")

        // New track with different queue re-enables queue population
        let nextQueuePayload: [[String: Any]] = [
            ["id": "0", "title": "Fresh Track", "artist": "Artist 3", "duration": "2:50", "isPlaying": true, "videoId": "vid00000003"]
        ]
        engine.parseIncomingPayload([
            "title": "Fresh Track",
            "artist": "Artist 3",
            "duration": 170.0,
            "currentTime": 2.0,
            "isPlaying": true,
            "isSignedIn": true,
            "videoId": "vid00000003",
            "queue": nextQueuePayload
        ])
        await Task.yield()
        XCTAssertEqual(model.media.playlist.count, 1)
        XCTAssertEqual(model.media.playlist.first?.title, "Fresh Track")
    }

    func testOfflineStoreDoesNotCreateFakePlaylistForArtistOrAlbum() {
        let email = "artist_guard_test@gmail.com"
        YTMUserOfflineStore.shared.savePlaylists([], for: email)
        let tracks = [YTMPlaylistItem(id: "t1", title: "Hit Song", artist: "Artist", duration: "3:05", isPlaying: false, videoId: "hit00000001")]

        YTMUserOfflineStore.shared.savePlaylistTracks(tracks, forPlaylist: "UC1234567890", email: email, kind: .artist)
        YTMUserOfflineStore.shared.savePlaylistTracks(tracks, forPlaylist: "MPREb_album123", email: email, kind: .album)

        let storedPlaylists = YTMUserOfflineStore.shared.getStoredPlaylists(for: email)
        XCTAssertTrue(storedPlaylists.isEmpty, "Browsing artist/album must never insert fake Playlist entries into Library")
    }

    func testYTMParserParsesMultiRowEpisodeItemsAndEpisodesForLaterPlaylist() {
        let doc: [String: Any] = [
            "contents": [
                "twoColumnBrowseResultsRenderer": [
                    "secondaryContents": [
                        "sectionListRenderer": [
                            "contents": [
                                [
                                    "musicShelfRenderer": [
                                        "contents": [
                                            [
                                                "musicMultiRowListItemRenderer": [
                                                    "title": [
                                                        "runs": [[
                                                            "text": "Episode 101",
                                                            "navigationEndpoint": [
                                                                "watchEndpoint": ["videoId": "epVideo0001"]
                                                            ]
                                                        ]]
                                                    ],
                                                    "secondTitle": ["runs": [["text": "Show Host"]]],
                                                    "subtitle": ["runs": [["text": "24:15"]]]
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

        let page = YTMParser.parseTrackPage(doc)
        XCTAssertEqual(page.tracks.count, 1)
        XCTAssertEqual(page.tracks.first?.title, "Episode 101")
        XCTAssertEqual(page.tracks.first?.videoId, "epVideo0001")

        let libDoc: [String: Any] = [
            "contents": [
                "singleColumnBrowseResultsRenderer": [
                    "tabs": [[
                        "tabRenderer": [
                            "content": [
                                "sectionListRenderer": [
                                    "contents": [[
                                        "gridRenderer": [
                                            "items": [[
                                                "musicTwoRowItemRenderer": [
                                                    "title": ["runs": [["text": "Episodes for Later"]]],
                                                    "subtitle": ["runs": [["text": "Auto playlist"]]],
                                                    "navigationEndpoint": [
                                                        "browseEndpoint": ["browseId": "VLSE"]
                                                    ]
                                                ]
                                            ]]
                                        ]
                                    ]]
                                ]
                            ]
                        ]
                    ]]
                ]
            ]
        ]
        let (playlists, _) = YTMParser.parseLibraryPlaylists(libDoc)
        XCTAssertEqual(playlists.first?.id, "SE")
        XCTAssertEqual(playlists.first?.title, "Episodes for Later")
    }

    // MARK: - 4. Auth, Profile Metadata, Ad Guards & Shortcuts

    func testSignOutResetsTierActiveProfileAndSwitcher() {
        YTMProfileManager.shared.handleDetectedEmail("user@gmail.com", avatarURL: "https://example.com/a.jpg", displayName: "User", accountTier: .premium)
        engine.isSignedIn = true
        model.media.isSignedIn = true
        model.media.accountTier = .premium
        model.media.isProfileSwitcherOpen = true
        model.media.playlist = [YTMPlaylistItem(id: "q1", title: "Queued", artist: "Artist", duration: "2:00", isPlaying: false, videoId: "q1")]

        model.media.signOut()

        XCTAssertFalse(model.media.isSignedIn)
        XCTAssertFalse(engine.isSignedIn)
        XCTAssertNil(engine.activeProfile)
        XCTAssertEqual(model.media.accountTier, .unknown)
        XCTAssertFalse(model.media.isProfileSwitcherOpen)
        XCTAssertTrue(model.media.playlist.isEmpty)
    }

    func testHandleDetectedProfileMetadataDoesNotLeakDisplayNameIntoEmail() {
        YTMProfileManager.shared.handleDetectedProfileMetadata(
            displayName: "Cabdi Display Name",
            avatarURL: "https://example.com/pfp.jpg",
            accountTier: .basic
        )
        XCTAssertEqual(YTMProfileManager.shared.activeProfile?.displayName, "Cabdi Display Name")
        XCTAssertEqual(YTMProfileManager.shared.activeProfile?.email, "")
    }

    func testAdEndedPayloadDoesNotTriggerTrackEndedPublisher() {
        final class CounterBox: @unchecked Sendable { var count = 0 }
        let box = CounterBox()
        engine.trackEndedPublisher
            .sink { box.count += 1 }
            .store(in: &cancellables)

        // During an ad, isEnded must NOT advance the user's real track
        engine.parseIncomingPayload([
            "title": "Real Song",
            "artist": "Real Artist",
            "duration": 200.0,
            "currentTime": 15.0,
            "isPlaying": false,
            "isEnded": true,
            "isAdPlaying": true,
            "isSignedIn": true
        ])
        XCTAssertEqual(box.count, 0)

        // When real track ends (isAdPlaying == false), trackEndedPublisher fires
        engine.parseIncomingPayload([
            "title": "Real Song",
            "artist": "Real Artist",
            "duration": 200.0,
            "currentTime": 200.0,
            "isPlaying": false,
            "isEnded": true,
            "isAdPlaying": false,
            "isSignedIn": true
        ])
        XCTAssertEqual(box.count, 1)
    }

    func testShortcutsRetainPausedMorphOwnershipAndEscapeClearsMusicSearchBeforeCollapse() {
        let sm = ShortcutManager.shared
        sm.configure(model: model, controller: nil)

        // Glass Music state open keeps F7/F8/F9 ownership and clears search/playlist on Escape before collapsing to .idle
        model.setGlassIslandState(.music)
        XCTAssertTrue(sm.hasControllableMediaSession(for: model))

        model.glassMusicSearchText = "lofi"
        let escEvent = NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: 0,
            context: nil,
            characters: "\u{1b}",
            charactersIgnoringModifiers: "\u{1b}",
            isARepeat: false,
            keyCode: 53
        )!

        // 1st Escape clears search without collapsing Glass Island
        XCTAssertTrue(sm.handleKeyEvent(escEvent))
        XCTAssertEqual(model.glassMusicSearchText, "")
        XCTAssertEqual(model.glassIslandState, .music)

        // Paused direct-engine track retains controllable media session
        model.setGlassIslandState(.idle)
        model.media.trackTitle = "Paused Track"
        model.media.duration = 210.0
        model.media.userIntentionallyPaused = true
        model.media.isDirectEngineConnected = true
        XCTAssertTrue(sm.hasControllableMediaSession(for: model))
    }

    func testJavaScriptObserverInvariantsAndZeroHoistedMutedBug() {
        let js = engine.injectedPlayerObserverJavaScript
        XCTAssertTrue(js.contains("_morphPendingSeek"))
        XCTAssertTrue(js.contains("isFinite("))
        XCTAssertTrue(js.contains("_morphPreAdMuted"))
        XCTAssertFalse(js.contains("if (window._morphWasAdPlaying) { window._morphWasAdPlaying = false; try { videoEl.muted = (isMuted === true)"))
        XCTAssertTrue(js.contains("Boolean(window._morphTargetShuffle)"))
    }

    func testSubmitSearchClearsSuggestionsAndHandlesDirectYouTubeURL() {
        model.media.searchSuggestions = ["lofi beats", "lofi hip hop"]
        model.glassMusicSearchText = "https://music.youtube.com/watch?v=dQw4w9WgXcQ"

        model.submitGlassMusicSearch()

        XCTAssertTrue(model.media.searchSuggestions.isEmpty, "Submitting search must dismiss autocomplete suggestions so results/player stay visible")
        XCTAssertEqual(model.media.activeTrackVideoId, "dQw4w9WgXcQ")
    }

    func testActiveBoundsNeverExceedHostingViewBounds() {
        let controller = MorphController(model: model)
        controller.hostingView.frame = NSRect(x: 0, y: 0, width: 520, height: 380)
        model.setGlassIslandState(.idle)

        let active = controller.hostingView.getActiveBounds?() ?? .zero
        XCTAssertGreaterThan(active.width, 0)
        XCTAssertLessThanOrEqual(active.maxX, controller.hostingView.bounds.maxX)
        XCTAssertLessThanOrEqual(active.maxY, controller.hostingView.bounds.maxY)
        XCTAssertGreaterThanOrEqual(active.minX, 0)
        XCTAssertGreaterThanOrEqual(active.minY, 0)
    }

    func testSeekToEndNeverExtendsDurationAndTrackChangeResetsProgressBarState() {
        // 1. Song A (4:15 = 255s): seeking to end must clamp to 255s and not extend duration
        engine.parseIncomingPayload([
            "title": "Song Alpha",
            "artist": "Artist A",
            "duration": 255.0,
            "currentTime": 10.0,
            "isPlaying": true,
            "videoId": "vid_alpha",
            "isSignedIn": true
        ])
        XCTAssertEqual(model.media.duration, 255.0)
        XCTAssertEqual(model.formattedGlassTrackDuration, "4:15")

        model.setGlassMusicScrubbing(true)
        model.seekGlassMusic(toSeconds: 271.0) // Attempted scrub past 4:15 (e.g. 4:31)
        model.setGlassMusicScrubbing(false)

        XCTAssertEqual(model.media.duration, 255.0, "Scrubbing to/past end must never extend song duration")
        XCTAssertEqual(model.media.currentTime, 255.0, "Scrubbed time must clamp at song duration (255s)")
        XCTAssertEqual(model.formattedGlassTrackDuration, "4:15")

        // 2. Song changes to Song Beta (3:10 = 190s) at 0:00: old seek lockout must clear immediately
        engine.parseIncomingPayload([
            "title": "Song Beta",
            "artist": "Artist B",
            "duration": 190.0,
            "currentTime": 0.0,
            "isPlaying": true,
            "videoId": "vid_beta",
            "isSignedIn": true
        ])

        XCTAssertEqual(model.media.trackTitle, "Song Beta")
        XCTAssertEqual(model.media.duration, 190.0, "New song must use its own duration (3:10), not Song Alpha's")
        XCTAssertEqual(model.media.currentTime, 0.0, "New song must reset progress bar to 0:00 instead of inheriting old activeSeekTarget")
        XCTAssertNil(model.media.activeSeekTarget)
        XCTAssertFalse(model.media.isUserScrubbing)
        XCTAssertEqual(model.formattedGlassTrackDuration, "3:10")
        XCTAssertEqual(model.glassTrackCurrentSeconds, 0)
    }

    func testSeekScriptPrefersPlayerGetDurationOverMSEVideoDurationAndClearsPendingSeekOnTrackChange() {
        let observerJS = engine.injectedPlayerObserverJavaScript
        XCTAssertTrue(observerJS.contains("playerEl.getDuration()"), "Observer must prefer playerEl.getDuration() over MSE video.duration")
        XCTAssertTrue(observerJS.contains("if (duration > 0 && currentTime > duration)"), "Observer must clamp currentTime to duration")
        XCTAssertTrue(observerJS.contains("window._morphPendingSeek = null;"), "Observer must clear _morphPendingSeek when track changes")

        var seekScript: String?
        engine.onEvaluate = { script in
            seekScript = script
        }
        engine.seek(to: 255.0)

        XCTAssertNotNil(seekScript)
        XCTAssertTrue(seekScript?.contains("p.getDuration()") == true)
        XCTAssertTrue(seekScript?.contains("else if (v)") == true, "Must not overwrite MSE v.currentTime when p.seekTo is available")
    }

    func testNextTrackWithoutDurationResetsPreviousSongDuration() {
        let t0 = YTMPlaylistItem(id: "0", title: "Long Song", artist: "Artist A", duration: "5:25", isPlaying: true, videoId: "vid_long")
        let t1 = YTMPlaylistItem(id: "1", title: "Zero Duration Song", artist: "Artist B", duration: "0:00", isPlaying: false, videoId: "vid_next")
        model.media.playlist = [t0, t1]
        model.media.trackTitle = "Long Song"
        model.media.duration = 325.0
        model.media.currentTime = 245.0
        model.media.isPlaying = true
        model.media.isDirectEngineConnected = true

        model.media.nextTrack()

        XCTAssertEqual(model.media.trackTitle, "Zero Duration Song")
        XCTAssertEqual(model.media.currentTime, 0.0)
        XCTAssertEqual(model.media.duration, 0.0, "Switching to a queue item without a known duration must reset previous song's duration instead of keeping 5:25")
    }
}
