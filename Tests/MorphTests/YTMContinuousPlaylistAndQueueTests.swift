import XCTest
import SwiftUI
@testable import morph

@MainActor
final class YTMContinuousPlaylistAndQueueTests: XCTestCase {
    
    // MARK: - 1. Continuous Entire Playlist Playback Auto-Advance
    func testContinuousEntirePlaylistAutoAdvancementFromFirstToLast() {
        let mockAudio = MockSystemAudioService()
        let engine = YouTubeMusicEngine()
        let media = MediaControllerModel(engine: engine, systemAudio: mockAudio)
        
        let t0 = YTMPlaylistItem(id: "t0", title: "Track Zero", artist: "Artist", duration: "3:00", videoId: "v0")
        let t1 = YTMPlaylistItem(id: "t1", title: "Track One", artist: "Artist", duration: "3:20", videoId: "v1")
        let t2 = YTMPlaylistItem(id: "t2", title: "Track Two", artist: "Artist", duration: "4:00", videoId: "v2")
        let playlist = YTMPlaylist(id: "pl_album", title: "Album Playback", tracks: [t0, t1, t2])
        
        media.selectedPlaylist = playlist
        media.repeatMode = .off
        
        // Start entire playlist playback
        media.playEntireSelectedPlaylist()
        XCTAssertEqual(media.trackTitle, "Track Zero")
        XCTAssertTrue(media.isPlaying)
        XCTAssertEqual(media.selectedPlaylist?.tracks[0].isPlaying, true)
        
        // Track 0 finishes -> auto-advance to Track 1
        media.handleTrackEnded(force: true)
        XCTAssertEqual(media.trackTitle, "Track One", "Must advance to track 1 after track 0 ends")
        XCTAssertTrue(media.isPlaying)
        XCTAssertEqual(media.selectedPlaylist?.tracks[1].isPlaying, true)
        
        // Track 1 finishes -> auto-advance to Track 2
        media.handleTrackEnded(force: true)
        XCTAssertEqual(media.trackTitle, "Track Two", "Must advance to track 2 after track 1 ends")
        XCTAssertTrue(media.isPlaying)
        XCTAssertEqual(media.selectedPlaylist?.tracks[2].isPlaying, true)
        
        // Track 2 (last track) finishes with repeatMode == .off -> stops cleanly
        media.handleTrackEnded(force: true)
        XCTAssertFalse(media.isPlaying, "Must cleanly stop at end of playlist when repeat is off")
    }
    
    // MARK: - 2. Continuous Entire Playlist with Repeat All (Infinite Loop)
    func testContinuousEntirePlaylistAutoAdvancementWithRepeatAll() {
        let mockAudio = MockSystemAudioService()
        let engine = YouTubeMusicEngine()
        let media = MediaControllerModel(engine: engine, systemAudio: mockAudio)
        
        let t0 = YTMPlaylistItem(id: "t0", title: "Track Zero", artist: "Artist", duration: "3:00", videoId: "v0")
        let t1 = YTMPlaylistItem(id: "t1", title: "Track One", artist: "Artist", duration: "3:20", videoId: "v1")
        let playlist = YTMPlaylist(id: "pl_loop", title: "Loop Playlist", tracks: [t0, t1])
        
        media.selectedPlaylist = playlist
        media.repeatMode = .all
        
        media.playEntireSelectedPlaylist()
        XCTAssertEqual(media.trackTitle, "Track Zero")
        
        // Track 0 ends -> Track 1
        media.handleTrackEnded(force: true)
        XCTAssertEqual(media.trackTitle, "Track One")
        
        // Track 1 ends with repeatMode == .all -> Loops back to Track 0
        media.handleTrackEnded(force: true)
        XCTAssertEqual(media.trackTitle, "Track Zero", "Repeat All must wrap back to track 0 when last song ends")
        XCTAssertTrue(media.isPlaying)
    }
    
    // MARK: - 3. Repeat One / Loop Current Track
    func testRepeatOneLoopsCurrentTrackWithoutAdvancing() {
        let mockAudio = MockSystemAudioService()
        let engine = YouTubeMusicEngine()
        let media = MediaControllerModel(engine: engine, systemAudio: mockAudio)
        
        let t0 = YTMPlaylistItem(id: "t0", title: "Solo Track", artist: "Artist", duration: "3:00", videoId: "v0")
        let t1 = YTMPlaylistItem(id: "t1", title: "Next Track", artist: "Artist", duration: "3:00", videoId: "v1")
        media.selectedPlaylist = YTMPlaylist(id: "pl_one", title: "Solo List", tracks: [t0, t1])
        media.repeatMode = .one
        media.trackTitle = "Solo Track"
        media.isPlaying = true
        media.currentTime = 179.8
        media.duration = 180.0
        
        // Song ends in Repeat One
        media.handleTrackEnded(force: true)
        
        XCTAssertEqual(media.trackTitle, "Solo Track", "Repeat One must keep playing the current track")
        XCTAssertEqual(media.currentTime, 0.0, "Current time must reset to 0 for loop")
        XCTAssertTrue(media.isPlaying)
    }
    
    // MARK: - 4. Queue Pick & Play Next Feature
    func testPlayNextInsertsDirectlyAfterPlayingSongAndPlaysNext() {
        let mockAudio = MockSystemAudioService()
        let engine = YouTubeMusicEngine()
        let media = MediaControllerModel(engine: engine, systemAudio: mockAudio)
        
        let songA = YTMPlaylistItem(id: "0", title: "Song A", artist: "Artist", isPlaying: true, videoId: "vA")
        let songB = YTMPlaylistItem(id: "1", title: "Song B", artist: "Artist", videoId: "vB")
        let songC = YTMPlaylistItem(id: "2", title: "Song C", artist: "Artist", videoId: "vC")
        media.playlist = [songA, songB, songC]
        media.trackTitle = "Song A"
        media.isPlaying = true
        
        // User selects "Play Next" on an upcoming or new track
        let chosenTrack = YTMPlaylistItem(id: "chosen", title: "Chosen Next", artist: "Artist", videoId: "vChosen")
        media.playNext(chosenTrack)
        
        // The queue order must now be: Song A (playing) -> Chosen Next -> Song B -> Song C
        XCTAssertEqual(media.playlist.count, 4)
        XCTAssertEqual(media.playlist[0].title, "Song A")
        XCTAssertEqual(media.playlist[1].title, "Chosen Next", "Play Next must insert track right after the playing song")
        XCTAssertEqual(media.playlist[2].title, "Song B")
        XCTAssertEqual(media.playlist[3].title, "Song C")
        
        // When Song A finishes, Chosen Next must be played next!
        media.handleTrackEnded(force: true)
        XCTAssertEqual(media.trackTitle, "Chosen Next", "Next song played must be the 'Play Next' inserted track")
        XCTAssertTrue(media.isPlaying)
    }
    
    // MARK: - 5. Queue Picking Any Song Plays It Immediately & Continues Forward
    func testQueuePickAndChoosePlaysSongAndSubsequentSongFollows() {
        let mockAudio = MockSystemAudioService()
        let engine = YouTubeMusicEngine()
        let media = MediaControllerModel(engine: engine, systemAudio: mockAudio)
        
        let q0 = YTMPlaylistItem(id: "0", title: "Queue 0", artist: "Artist", isPlaying: true, videoId: "v0")
        let q1 = YTMPlaylistItem(id: "1", title: "Queue 1", artist: "Artist", videoId: "v1")
        let q2 = YTMPlaylistItem(id: "2", title: "Queue 2", artist: "Artist", videoId: "v2")
        let q3 = YTMPlaylistItem(id: "3", title: "Queue 3", artist: "Artist", videoId: "v3")
        media.playlist = [q0, q1, q2, q3]
        media.trackTitle = "Queue 0"
        media.isPlaying = true
        media.selectedPlaylist = media.nowPlayingQueuePlaylist
        
        // User chooses Queue 2 from the queue view
        media.playSongInSelectedPlaylist(q2)
        XCTAssertEqual(media.trackTitle, "Queue 2", "Picking Queue 2 must immediately play Queue 2")
        XCTAssertTrue(media.isPlaying)
        XCTAssertTrue(media.playlist[2].isPlaying)
        
        // When Queue 2 finishes, Queue 3 must play next automatically!
        media.handleTrackEnded(force: true)
        XCTAssertEqual(media.trackTitle, "Queue 3", "Queue must advance to Queue 3 after Queue 2 finishes")
        XCTAssertTrue(media.isPlaying)
        XCTAssertTrue(media.playlist[3].isPlaying)
    }
    
    // MARK: - 6. Stalled Playback Recovery Watchdog
    func testStalledPlaybackWatchdogTriggersEnsurePlayback() {
        let engine = YouTubeMusicEngine()
        let media = MediaControllerModel(engine: engine)
        media.isTestingSimulation = true
        
        var ensurePlaybackEvaluated = false
        engine.onEvaluate = { script in
            if script.contains("ensureActivePlayback") || script.contains("dismissModalsAndEnableAutoplay") {
                ensurePlaybackEvaluated = true
            }
        }
        
        // Update 1: Stalled at 0s with isPlaying = true
        let stalledData1 = YTMTrackData(
            title: "Stalled Track",
            artist: "Artist",
            albumArtURL: nil,
            isPlaying: true,
            currentTime: 0.0,
            duration: 240.0,
            volume: 1.0,
            isMuted: false,
            isLiked: false,
            isDisliked: false,
            isShuffle: false,
            repeatMode: .off,
            queue: []
        )
        engine.simulateTrackDataUpdate(stalledData1)
        
        // Update 2: Still stalled at 0s
        let stalledData2 = YTMTrackData(
            title: "Stalled Track",
            artist: "Artist",
            albumArtURL: nil,
            isPlaying: true,
            currentTime: 0.0,
            duration: 240.0,
            volume: 1.0,
            isMuted: false,
            isLiked: false,
            isDisliked: false,
            isShuffle: false,
            repeatMode: .off,
            queue: []
        )
        engine.simulateTrackDataUpdate(stalledData2)
        
        XCTAssertTrue(ensurePlaybackEvaluated, "Stalled playback watchdog must evaluate unblocking recovery script")
    }

    // MARK: - 7. Queue Progression Never Hijacked by Browsed Playlist
    func testQueueProgressionContinuesEvenWhenAnotherPlaylistIsSelected() {
        let mockAudio = MockSystemAudioService()
        let engine = YouTubeMusicEngine()
        let media = MediaControllerModel(engine: engine, systemAudio: mockAudio)
        media.isTestingSimulation = true

        let q0 = YTMPlaylistItem(id: "0", title: "Shared Song", artist: "Artist A", isPlaying: true, videoId: "vid_shared")
        let q1 = YTMPlaylistItem(id: "1", title: "Queue Next Song", artist: "Artist B", isPlaying: false, videoId: "vid_qnext")
        media.playlist = [q0, q1]

        // User is browsing a different playlist that also contains "Shared Song"
        let browsedA = YTMPlaylistItem(id: "b0", title: "Shared Song", artist: "Artist A", isPlaying: true, videoId: "vid_shared")
        let browsedB = YTMPlaylistItem(id: "b1", title: "Wrong Browsed Song", artist: "Artist C", isPlaying: false, videoId: "vid_wrong")
        media.selectedPlaylist = YTMPlaylist(id: "PL_browsed", title: "Browsed Playlist", tracks: [browsedA, browsedB])
        media.activePlaybackPlaylist = nil
        media.rightDeckSection = .queue
        media.trackTitle = "Shared Song"
        media.artistName = "Artist A"
        media.isPlaying = true

        var evaluatedScript: String?
        engine.onEvaluate = { script in
            evaluatedScript = script
        }

        media.handleTrackEnded(force: true)

        XCTAssertEqual(media.trackTitle, "Queue Next Song", "End of song must advance to next song in Queue, not browsed playlist")
        XCTAssertTrue(media.isPlaying)
        XCTAssertTrue(evaluatedScript?.contains("vid_qnext") == true, "Engine must be instructed to play the next queue videoId")
    }

    // MARK: - 8. playQueueIndex Fallback Uses loadVideoById Instead of Wrong DOM Index
    func testPlayQueueIndexPrefersVideoIdOverBlindDOMIndex() {
        let engine = YouTubeMusicEngine()
        var evaluatedScript: String?
        engine.onEvaluate = { script in
            evaluatedScript = script
        }

        engine.playQueueIndex(2, videoId: "vid_target_123", title: "Target Song", artist: "Target Artist")

        XCTAssertNotNil(evaluatedScript)
        XCTAssertTrue(evaluatedScript?.contains("!targetItem && !targetVid && !targetTitle") == true,
                      "Must not blindly click DOM item at index when targetVid or targetTitle is known")
        XCTAssertTrue(evaluatedScript?.contains("p.loadVideoById(targetVid)") == true,
                      "Must fall back to loadVideoById(targetVid) when DOM queue lacks the item")
    }

    // MARK: - 9. Single-Track Queue Delegates to Engine Next Instead of Stopping
    func testSingleTrackQueueWithRepeatOffDelegatesToEngineNextInsteadOfStopping() {
        let mockAudio = MockSystemAudioService()
        let engine = YouTubeMusicEngine()
        let media = MediaControllerModel(engine: engine, systemAudio: mockAudio)
        media.isTestingSimulation = true

        let solo = YTMPlaylistItem(id: "0", title: "Single Track", artist: "Artist A", isPlaying: true, videoId: "vid_solo")
        media.playlist = [solo]
        media.activePlaybackPlaylist = nil
        media.repeatMode = .off
        media.trackTitle = "Single Track"
        media.isPlaying = true

        var evaluatedScript: String?
        engine.onEvaluate = { script in
            evaluatedScript = script
        }

        media.handleTrackEnded(force: true)

        XCTAssertTrue(media.isPlaying, "Single-track queue without activePlaybackPlaylist must delegate to engine.nextTrack() and stay active")
        XCTAssertFalse(media.userIntentionallyPaused)
        XCTAssertTrue(evaluatedScript?.contains("next-button") == true, "Must invoke engine.nextTrack() to continue autoplay")
    }

    // MARK: - 10. Real parseIncomingPayload isEnded Advances Queue & Updates Collapsed Notch
    func testParseIncomingPayloadTrackEndedAdvancesQueueAndKeepsCollapsedNotchAccurate() {
        let mockAudio = MockSystemAudioService()
        let engine = YouTubeMusicEngine()
        let media = MediaControllerModel(engine: engine, systemAudio: mockAudio)
        media.isTestingSimulation = true

        let model = NotchModel(media: media)
        model.hasPhysicalNotch = true
        model.isGlassIslandEnabled = true
        model.setGlassIslandState(.idle)

        let queuePayload: [[String: Any]] = [
            [
                "id": "0",
                "title": "Song A",
                "artist": "Artist A",
                "duration": "3:00",
                "isPlaying": true,
                "videoId": "vidA",
                "thumbnailURL": "https://example.com/a.jpg"
            ],
            [
                "id": "1",
                "title": "Song B",
                "artist": "Artist B",
                "duration": "3:30",
                "isPlaying": false,
                "videoId": "vidB",
                "thumbnailURL": "https://example.com/b.jpg"
            ]
        ]

        // 1. Song A is actively playing
        engine.parseIncomingPayload([
            "title": "Song A",
            "artist": "Artist A",
            "albumArt": "https://example.com/a.jpg",
            "isPlaying": true,
            "currentTime": 10.0,
            "duration": 180.0,
            "videoId": "vidA",
            "queue": queuePayload
        ])

        XCTAssertEqual(media.trackTitle, "Song A")
        XCTAssertTrue(media.isPlaying)
        XCTAssertTrue(model.isGlassMusicPlaying)
        XCTAssertTrue(model.activeIdleFeatures.contains(.music))

        var evaluatedScripts: [String] = []
        engine.onEvaluate = { script in
            evaluatedScripts.append(script)
        }

        // 2. Song A finishes (isEnded: true, isPlaying: false)
        var endedQueue = queuePayload
        endedQueue[0]["isPlaying"] = false
        engine.parseIncomingPayload([
            "title": "Song A",
            "artist": "Artist A",
            "albumArt": "https://example.com/a.jpg",
            "isPlaying": false,
            "currentTime": 180.0,
            "duration": 180.0,
            "isEnded": true,
            "videoId": "vidA",
            "queue": endedQueue
        ])

        XCTAssertEqual(media.trackTitle, "Song B", "Song A ending must immediately advance to Song B on the queue")
        XCTAssertEqual(media.artistName, "Artist B")
        XCTAssertEqual(media.albumArtURL, "https://example.com/b.jpg")
        XCTAssertTrue(media.isPlaying, "Playback state must remain active without dropping to false")
        XCTAssertTrue(model.isGlassMusicPlaying, "Collapsed notch music indicator must stay active during transition")
        XCTAssertTrue(model.activeIdleFeatures.contains(.music), "Collapsed notch must continue displaying music ear with Song B")
        XCTAssertTrue(evaluatedScripts.contains(where: { $0.contains("vidB") }), "Engine must be instructed to play Song B")

        let collapsedView = CollapsedNotchView(model: model, notchBlindWidth: 180)
        XCTAssertNotNil(collapsedView.body)
    }

    // MARK: - 11. Play Next Honored Even When Active Playlist Is Playing
    func testPlayNextHonoredEvenWhenActivePlaybackPlaylistIsSet() {
        let mockAudio = MockSystemAudioService()
        let engine = YouTubeMusicEngine()
        let media = MediaControllerModel(engine: engine, systemAudio: mockAudio)

        let p0 = YTMPlaylistItem(id: "p0", title: "Playlist Song 1", artist: "Artist", duration: "3:00", videoId: "vp0")
        let p1 = YTMPlaylistItem(id: "p1", title: "Playlist Song 2", artist: "Artist", duration: "3:00", videoId: "vp1")
        let pl = YTMPlaylist(id: "PL_test", title: "My Playlist", tracks: [p0, p1])
        media.selectedPlaylist = pl
        media.playEntireSelectedPlaylist()
        XCTAssertEqual(media.trackTitle, "Playlist Song 1")

        let manualNext = YTMPlaylistItem(id: "m1", title: "Manual Up Next", artist: "Guest Artist", duration: "2:45", videoId: "vm1")
        media.playNext(manualNext)

        // Finish Playlist Song 1 -> must play Manual Up Next first
        media.handleTrackEnded(force: true)
        XCTAssertEqual(media.trackTitle, "Manual Up Next", "Manual Play Next item must take priority over activePlaybackPlaylist")
        XCTAssertTrue(media.isPlaying)

        // Finish Manual Up Next -> must resume Playlist Song 2
        media.handleTrackEnded(force: true)
        XCTAssertEqual(media.trackTitle, "Playlist Song 2", "After Manual Up Next finishes, activePlaybackPlaylist must continue")
    }

    // MARK: - 12. Picking Song in Queue Clears Active Playlist & Advances in Queue
    func testPickingSongInQueueClearsActivePlaybackPlaylistAndAdvancesInQueue() {
        let mockAudio = MockSystemAudioService()
        let engine = YouTubeMusicEngine()
        let media = MediaControllerModel(engine: engine, systemAudio: mockAudio)

        let p0 = YTMPlaylistItem(id: "p0", title: "Playlist Song", artist: "Artist", duration: "3:00", videoId: "vp0")
        let p1 = YTMPlaylistItem(id: "p1", title: "Other Playlist Song", artist: "Artist", duration: "3:00", videoId: "vp1")
        let pl = YTMPlaylist(id: "PL_old", title: "Old Playlist", tracks: [p0, p1])
        media.selectedPlaylist = pl
        media.playEntireSelectedPlaylist()
        XCTAssertNotNil(media.activePlaybackPlaylist)

        let q0 = YTMPlaylistItem(id: "0", title: "Queue Track 0", artist: "QA", videoId: "vq0")
        let q1 = YTMPlaylistItem(id: "1", title: "Queue Track 1", artist: "QB", videoId: "vq1")
        let q2 = YTMPlaylistItem(id: "2", title: "Queue Track 2", artist: "QC", videoId: "vq2")
        media.playlist = [q0, q1, q2]
        media.selectedPlaylist = media.nowPlayingQueuePlaylist

        media.playSongInSelectedPlaylist(q1)
        XCTAssertNil(media.activePlaybackPlaylist, "Picking a song from Queue must clear previous activePlaybackPlaylist")
        XCTAssertEqual(media.trackTitle, "Queue Track 1")

        media.handleTrackEnded(force: true)
        XCTAssertEqual(media.trackTitle, "Queue Track 2", "Next song after Queue Track 1 must be Queue Track 2")
    }

    // MARK: - 13. Non-empty Queue Advances to First Item Even When Direct Engine Connected and Current Track Missing
    func testMissingCurrentTrackInQueueAdvancesToFirstQueuedSong() {
        let mockAudio = MockSystemAudioService()
        let engine = YouTubeMusicEngine()
        let media = MediaControllerModel(engine: engine, systemAudio: mockAudio)
        media.isDirectEngineConnected = true

        let q0 = YTMPlaylistItem(id: "0", title: "Queued Next", artist: "Artist B", videoId: "vq0")
        let q1 = YTMPlaylistItem(id: "1", title: "Queued After", artist: "Artist C", videoId: "vq1")
        media.playlist = [q0, q1]
        media.trackTitle = "Finished Live Song"
        media.isPlaying = true

        media.handleTrackEnded(force: true)
        XCTAssertEqual(media.trackTitle, "Queued Next", "Must advance to first queued item even when direct engine is connected")
        XCTAssertTrue(media.isPlaying)
    }

    // MARK: - 14. Stale isPlaying Flag Never Hijacks Next or Previous Track
    func testStaleIsPlayingFlagOnEarlierTrackDoesNotBreakNextOrPreviousTrack() {
        let mockAudio = MockSystemAudioService()
        let engine = YouTubeMusicEngine()
        let media = MediaControllerModel(engine: engine, systemAudio: mockAudio)

        let q0 = YTMPlaylistItem(id: "0", title: "Song A", artist: "Artist A", isPlaying: true, videoId: "vA")
        let q1 = YTMPlaylistItem(id: "1", title: "Song B", artist: "Artist B", isPlaying: false, videoId: "vB")
        let q2 = YTMPlaylistItem(id: "2", title: "Song C", artist: "Artist C", isPlaying: false, videoId: "vC")
        media.playlist = [q0, q1, q2]
        media.trackTitle = "Song B"
        media.artistName = "Artist B"
        media.isPlaying = true
        media.currentTime = 1.0

        media.nextTrack()
        XCTAssertEqual(media.trackTitle, "Song C", "nextTrack must resolve active song B and advance to Song C even if Song A had stale isPlaying")

        media.currentTime = 1.0
        media.previousTrack()
        XCTAssertEqual(media.trackTitle, "Song B", "previousTrack must step back from Song C to Song B")

        media.currentTime = 1.0
        media.previousTrack()
        XCTAssertEqual(media.trackTitle, "Song A", "previousTrack must step back from Song B to Song A")
    }

    // MARK: - 15. Previous Track Falls Back to Playback History at Index 0
    func testPreviousTrackFallsBackToPlaybackHistoryWhenAtStartOfQueue() {
        let mockAudio = MockSystemAudioService()
        let engine = YouTubeMusicEngine()
        let media = MediaControllerModel(engine: engine, systemAudio: mockAudio)

        let songX = YTMPlaylistItem(id: "x0", title: "Prior Song X", artist: "Artist X", duration: "3:00", videoId: "vX")
        media.startExactTrack(songX)
        XCTAssertEqual(media.trackTitle, "Prior Song X")

        let q0 = YTMPlaylistItem(id: "0", title: "New Queue Song Y", artist: "Artist Y", isPlaying: true, videoId: "vY")
        let q1 = YTMPlaylistItem(id: "1", title: "New Queue Song Z", artist: "Artist Z", isPlaying: false, videoId: "vZ")
        media.playlist = [q0, q1]
        media.playQueueTrack(q0)
        XCTAssertEqual(media.trackTitle, "New Queue Song Y")
        media.currentTime = 1.0
        media.repeatMode = .off

        media.previousTrack()
        XCTAssertEqual(media.trackTitle, "Prior Song X", "At index 0 with repeat off, previousTrack must return to prior song in playbackHistory")
        XCTAssertTrue(media.isPlaying)
    }

    // MARK: - 16. playQueueIndex Includes Play Sequence Token and Normalized Title Matcher
    func testPlayQueueIndexIncludesPlaySequenceTokenAndNormalizedTitleMatcher() {
        let engine = YouTubeMusicEngine()
        var evaluatedScript: String?
        engine.onEvaluate = { script in
            evaluatedScript = script
        }

        engine.playQueueIndex(1, videoId: "vid_123", title: "Track Title (Official Video)", artist: "Artist")

        XCTAssertNotNil(evaluatedScript)
        XCTAssertTrue(evaluatedScript?.contains("window._morphPlaySeq") == true, "Must stamp a play sequence token to cancel stale fallback timers")
        XCTAssertTrue(evaluatedScript?.contains("window._morphPlaySeq !== mySeq") == true, "Must guard delayed loadVideoById fallback with mySeq")
        XCTAssertTrue(evaluatedScript?.contains("cleanTitle(") == true, "Must normalize DOM queue item titles when matching")
    }

    // MARK: - 17. Multi-Song Queue End With Repeat Off Delegates to Engine Next Instead of Stopping
    func testMultiSongQueueEndWithRepeatOffDelegatesToEngineNextInsteadOfStopping() {
        let mockAudio = MockSystemAudioService()
        let engine = YouTubeMusicEngine()
        let media = MediaControllerModel(engine: engine, systemAudio: mockAudio)
        media.isTestingSimulation = true

        let q0 = YTMPlaylistItem(id: "0", title: "Queue Song 1", artist: "Artist A", isPlaying: false, videoId: "vq1")
        let q1 = YTMPlaylistItem(id: "1", title: "Queue Song 2", artist: "Artist B", isPlaying: true, videoId: "vq2")
        media.playlist = [q0, q1]
        media.activePlaybackPlaylist = nil
        media.repeatMode = .off
        media.trackTitle = "Queue Song 2"
        media.isPlaying = true

        var evaluatedScript: String?
        engine.onEvaluate = { script in
            evaluatedScript = script
        }

        media.handleTrackEnded(force: true)

        XCTAssertTrue(media.isPlaying, "Reaching end of scraped DOM queue without activePlaybackPlaylist must delegate to engine.nextTrack() and never stop")
        XCTAssertFalse(media.userIntentionallyPaused)
        XCTAssertTrue(evaluatedScript?.contains("next-button") == true, "Must invoke engine.nextTrack() to continue YouTube Music autoplay")
    }

    // MARK: - 18. Track Ended During Transition Lockout Only Ignores Stale Previous Title
    func testTrackEndedDuringTransitionLockoutOnlyIgnoredForStalePreviousTitle() {
        let mockAudio = MockSystemAudioService()
        let engine = YouTubeMusicEngine()
        let media = MediaControllerModel(engine: engine, systemAudio: mockAudio)
        media.isTestingSimulation = true

        let q0 = YTMPlaylistItem(id: "0", title: "Song A", artist: "Artist A", isPlaying: false, videoId: "vA")
        let q1 = YTMPlaylistItem(id: "1", title: "Song B", artist: "Artist B", isPlaying: true, videoId: "vB")
        let q2 = YTMPlaylistItem(id: "2", title: "Song C", artist: "Artist C", isPlaying: false, videoId: "vC")
        media.playlist = [q0, q1, q2]
        media.trackTitle = "Song A"
        media.isPlaying = true

        // Advance to Song B (sets trackTransitionLockoutUntil and stalePreviousTitle = "song a")
        media.nextTrack()
        XCTAssertEqual(media.trackTitle, "Song B")
        XCTAssertNotNil(media.trackTransitionLockoutUntil)

        // Stale ended event from Song A must be ignored
        engine.parseIncomingPayload([
            "title": "Song A",
            "artist": "Artist A",
            "isPlaying": false,
            "currentTime": 180.0,
            "duration": 180.0,
            "isEnded": true,
            "videoId": "vA"
        ])
        XCTAssertEqual(media.trackTitle, "Song B", "Stale ended event from Song A must be ignored during transition lockout")

        // Genuine ended event from Song B (e.g. short track) must NOT be ignored and must advance to Song C
        engine.parseIncomingPayload([
            "title": "Song B",
            "artist": "Artist B",
            "isPlaying": false,
            "currentTime": 180.0,
            "duration": 180.0,
            "isEnded": true,
            "videoId": "vB"
        ])
        XCTAssertEqual(media.trackTitle, "Song C", "Ended event for current track Song B must advance to Song C")
    }

    // MARK: - 19. Choosing a Different Song Curates a Fresh UP NEXT Queue
    func testChoosingNewSongCuratesFreshUpNextQueueAndReplacesOldQueue() async throws {
        let mockAudio = MockSystemAudioService()
        let engine = YouTubeMusicEngine()
        let media = MediaControllerModel(engine: engine, systemAudio: mockAudio)
        media.isTestingSimulation = true

        // 1. Existing queue from previous song
        let old1 = YTMPlaylistItem(id: "old1", title: "Old Song 1", artist: "Old Artist", isPlaying: true, videoId: "vOld1")
        let old2 = YTMPlaylistItem(id: "old2", title: "Old Song 2", artist: "Old Artist", isPlaying: false, videoId: "vOld2")
        media.playlist = [old1, old2]
        media.selectedPlaylist = media.nowPlayingQueuePlaylist

        // Mock InnerTube /next endpoint returning a curated UP NEXT queue for vChosen
        var capturedEndpoint: String?
        var capturedPlaylistId: String?
        engine.innerTubeOverride = { endpoint, body in
            capturedEndpoint = endpoint
            capturedPlaylistId = body["playlistId"] as? String
            return [
                "contents": [
                    "singleColumnMusicWatchNextResultsRenderer": [
                        "tabbedRenderer": [
                            "watchNextTabbedResultsRenderer": [
                                "tabs": [
                                    [
                                        "tabRenderer": [
                                            "content": [
                                                "musicQueueRenderer": [
                                                    "content": [
                                                        "playlistPanelRenderer": [
                                                            "contents": [
                                                                [
                                                                    "playlistPanelVideoRenderer": [
                                                                        "videoId": "vChosen",
                                                                        "title": ["runs": [["text": "Chosen Song"]]],
                                                                        "longBylineText": ["runs": [["text": "Chosen Artist"], ["text": " • "], ["text": "3:15"]]],
                                                                        "lengthText": ["runs": [["text": "3:15"]]],
                                                                        "selected": true
                                                                    ]
                                                                ],
                                                                [
                                                                    "playlistPanelVideoRenderer": [
                                                                        "videoId": "vNext1",
                                                                        "title": ["runs": [["text": "Curated Up Next 1"]]],
                                                                        "longBylineText": ["runs": [["text": "Artist 1"]]],
                                                                        "lengthText": ["runs": [["text": "3:40"]]],
                                                                        "selected": false
                                                                    ]
                                                                ],
                                                                [
                                                                    "playlistPanelVideoRenderer": [
                                                                        "videoId": "vNext2",
                                                                        "title": ["runs": [["text": "Curated Up Next 2"]]],
                                                                        "longBylineText": ["runs": [["text": "Artist 2"]]],
                                                                        "lengthText": ["runs": [["text": "4:05"]]],
                                                                        "selected": false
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
            ]
        }

        // 2. User chooses a completely different song
        let chosen = YTMPlaylistItem(id: "c0", title: "Chosen Song", artist: "Chosen Artist", duration: "3:15", videoId: "vChosen")
        media.startExactTrack(chosen)

        // Immediately clears old queue so Old Song 1/2 never linger
        XCTAssertEqual(media.playlist.map(\.title), ["Chosen Song"], "Old queue must be cleared immediately when choosing a new song")

        // Stale WebKit DOM queue from old song must NOT overwrite the newly curated queue
        engine.parseIncomingPayload([
            "title": "Chosen Song",
            "artist": "Chosen Artist",
            "isPlaying": true,
            "currentTime": 1.0,
            "duration": 195.0,
            "videoId": "vChosen",
            "queue": [
                ["id": "0", "title": "Old Song 1", "artist": "Old Artist", "duration": "3:00", "isPlaying": false, "videoId": "vOld1"],
                ["id": "1", "title": "Old Song 2", "artist": "Old Artist", "duration": "3:10", "isPlaying": false, "videoId": "vOld2"]
            ]
        ])
        XCTAssertFalse(media.playlist.contains(where: { $0.videoId == "vOld1" }), "Stale DOM queue must not overwrite curated queue")

        // Allow async fetchUpNextQueue Task to complete
        try await Task.sleep(nanoseconds: 150_000_000)

        XCTAssertEqual(capturedEndpoint, "next")
        XCTAssertEqual(capturedPlaylistId, "RDAMVMvChosen")
        XCTAssertEqual(media.playlist.map(\.title), ["Chosen Song", "Curated Up Next 1", "Curated Up Next 2"])
        XCTAssertEqual(media.selectedPlaylist?.tracks.map(\.title), ["Chosen Song", "Curated Up Next 1", "Curated Up Next 2"])

        // Finishing Chosen Song must advance to Curated Up Next 1
        media.handleTrackEnded(force: true)
        XCTAssertEqual(media.trackTitle, "Curated Up Next 1")
    }

    // MARK: - 20. Redesigned 2-Section YT Music Glass UI Renders Across All States
    func testRedesignedMusicGlassUIRendersAcrossPlayingLibraryAndOfflineStates() {
        let mockAudio = MockSystemAudioService()
        let engine = YouTubeMusicEngine()
        let media = MediaControllerModel(engine: engine, systemAudio: mockAudio)
        let model = NotchModel(media: media)
        model.hasPhysicalNotch = true
        model.isGlassIslandEnabled = true
        model.media.isSignedIn = true
        model.setGlassIslandState(.music)

        let t0 = YTMPlaylistItem(id: "0", title: "Live Track", artist: "Real Artist", duration: "3:20", isPlaying: true, videoId: "vLive")
        let t1 = YTMPlaylistItem(id: "1", title: "Up Next Track", artist: "Next Artist", duration: "2:55", isPlaying: false, videoId: "vNext")
        model.media.playlist = [t0, t1]
        model.media.quickPicks = [t0, t1]
        model.media.trackTitle = "Live Track"
        model.media.artistName = "Real Artist"
        model.media.isPlaying = true

        // Playing + Queue section
        model.setGlassMusicSubtab(.playing)
        let islandPlaying = MorphIslandView(model: model)
        XCTAssertNotNil(islandPlaying.body)

        // Library section (online)
        model.setGlassMusicSubtab(.library)
        let islandLibrary = MorphIslandView(model: model)
        XCTAssertNotNil(islandLibrary.body)

        // Library section (offline / downloads)
        model.media.isOffline = true
        model.media.downloadedTracks = [t0]
        let islandOffline = MorphIslandView(model: model)
        XCTAssertNotNil(islandOffline.body)

        // Exact Morph .music dimensions preserved (460 pt width, topInset + 340 pt height)
        XCTAssertEqual(model.glassIslandWidth, 460)
        XCTAssertEqual(model.glassIslandHeight, model.notchExpandedTopInset + 340)
    }

    func testStartSongInHostingViewDoesNotCrashOrFloodJS() {
        let mockAudio = MockSystemAudioService()
        let engine = YouTubeMusicEngine()
        var evalCount = 0
        engine.onEvaluate = { _ in evalCount += 1 }
        let media = MediaControllerModel(engine: engine, systemAudio: mockAudio)
        media.isTestingSimulation = true
        let model = NotchModel(media: media)
        model.hasPhysicalNotch = true
        model.isGlassIslandEnabled = true
        model.media.isSignedIn = true
        model.setGlassIslandState(.music)
        model.setGlassMusicSubtab(.playing)

        let t0 = YTMPlaylistItem(id: "0", title: "Last Christmas", artist: "Wham!", duration: "4:23", isPlaying: false, videoId: "vWham", thumbnailURL: "https://example.com/art1.jpg")
        let t1 = YTMPlaylistItem(id: "1", title: "Up Next Track", artist: "Next Artist", duration: "2:55", isPlaying: false, videoId: "vNext", thumbnailURL: "https://example.com/art2.jpg")
        model.media.playlist = [t0, t1]
        model.media.quickPicks = [t0, t1]
        model.media.playlists = [YTMPlaylist(id: "pl1", title: "My Mix", subtitle: "2 songs", tracks: [t0, t1])]

        let view = MorphIslandView(model: model)
        let hosting = NSHostingView(rootView: view)
        let win = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 500, height: 420),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        win.isReleasedWhenClosed = false
        win.contentView = hosting
        hosting.frame = NSRect(x: 0, y: 0, width: 500, height: 420)
        hosting.layoutSubtreeIfNeeded()

        evalCount = 0
        model.toggleGlassMusicPlay()
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        hosting.layoutSubtreeIfNeeded()

        model.setGlassMusicSubtab(.library)
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        hosting.layoutSubtreeIfNeeded()

        model.media.playQuickPick(t0, startRadio: true)
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        hosting.layoutSubtreeIfNeeded()

        model.playGlassLibraryTrack(t1)
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        hosting.layoutSubtreeIfNeeded()

        model.media.playQueueTrack(t0)
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        hosting.layoutSubtreeIfNeeded()

        // Simulate trackUpdate arriving from WebKit
        engine.simulateTrackDataUpdate(YTMTrackData(
            title: "Up Next Track",
            artist: "Next Artist",
            albumArtURL: "https://example.com/art2.jpg",
            isPlaying: true,
            currentTime: 1.0,
            duration: 175.0,
            volume: 0.7,
            isMuted: false,
            queue: [t0, t1],
            videoId: "vNext"
        ))
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        hosting.layoutSubtreeIfNeeded()

        // Also render CollapsedNotchView with active playing track
        let collapsedHosting = NSHostingView(rootView: CollapsedNotchView(model: model, notchBlindWidth: 180))
        collapsedHosting.frame = NSRect(x: 0, y: 0, width: 420, height: 44)
        collapsedHosting.layoutSubtreeIfNeeded()

        XCTAssertLessThan(evalCount, 50, "Starting a song must not flood evaluateJavaScript (got \(evalCount))")
        win.close()
    }

    func testTrackDataSinkDoesNotReenterOrFloodEnsurePlayback() {
        let mockAudio = MockSystemAudioService()
        let engine = YouTubeMusicEngine()
        var evalCount = 0
        engine.onEvaluate = { _ in
            evalCount += 1
        }
        let media = MediaControllerModel(engine: engine, systemAudio: mockAudio)
        media.isTestingSimulation = true

        let track = YTMPlaylistItem(id: "0", title: "Test Track", artist: "Test Artist", duration: "3:20", isPlaying: false, videoId: "vTest")
        media.startExactTrack(track, listId: nil)
        evalCount = 0

        // Burst 30 paused trackData updates during resume lockout: ensurePlayback must be throttled, not flooded 30x
        for i in 0..<30 {
            engine.simulateTrackDataUpdate(YTMTrackData(
                title: "Test Track",
                artist: "Test Artist",
                isPlaying: false,
                currentTime: Double(i) * 0.01,
                duration: 200.0,
                volume: 0.0,
                isMuted: true,
                queue: [track],
                videoId: "vTest"
            ))
        }
        RunLoop.main.run(until: Date().addingTimeInterval(0.15))

        XCTAssertLessThanOrEqual(evalCount, 3, "trackData sink burst must not flood evaluateJavaScript (got \(evalCount))")
    }

    func testUpNextPlayQueueTrackClearsPausedStateAndRendersActiveIndicatorWithoutGaps() {
        let mockAudio = MockSystemAudioService()
        let engine = YouTubeMusicEngine()
        var evaluatedScripts: [String] = []
        engine.onEvaluate = { js in
            evaluatedScripts.append(js)
        }
        let media = MediaControllerModel(engine: engine, systemAudio: mockAudio)
        let model = NotchModel(media: media)
        model.hasPhysicalNotch = true
        model.isGlassIslandEnabled = true
        model.media.isSignedIn = true
        model.setGlassIslandState(.music)
        model.setGlassMusicSubtab(.playing)

        let t0 = YTMPlaylistItem(id: "set_0", title: "Để Ý", artist: "Wren Evans", duration: "2:39", isPlaying: true, videoId: "vDeY")
        let emptyItem = YTMPlaylistItem(id: "empty_1", title: "   ", artist: "", duration: "", isPlaying: false, videoId: nil)
        let t1 = YTMPlaylistItem(id: "set_1", title: "Cho phép tôi mời anh một ly", artist: "VƯƠNG BÌNH", duration: "3:40", isPlaying: false, videoId: "vChoPhep")
        media.playlist = [t0, emptyItem, t1]
        engine.simulateTrackDataUpdate(YTMTrackData(
            title: "Để Ý",
            artist: "Wren Evans",
            isPlaying: false,
            currentTime: 15.0,
            duration: 159.0,
            queue: [t0, emptyItem, t1],
            videoId: "vDeY"
        ))
        media.userIntentionallyPaused = true
        media.isPlaying = false

        // Render paused state with active track + blank item filtered out
        let view = MorphIslandView(model: model)
        let hosting = NSHostingView(rootView: view)
        let win = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 500, height: 420),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        win.isReleasedWhenClosed = false
        win.contentView = hosting
        hosting.frame = NSRect(x: 0, y: 0, width: 500, height: 420)
        hosting.layoutSubtreeIfNeeded()

        // Clicking an Up Next track while paused must resume playback and target that exact videoId
        evaluatedScripts.removeAll()
        media.playQueueTrack(t1)
        XCTAssertFalse(media.userIntentionallyPaused)
        XCTAssertTrue(media.isPlaying)
        XCTAssertEqual(media.trackTitle, "Cho phép tôi mời anh một ly")
        XCTAssertEqual(media.activeTrackVideoId, "vChoPhep")
        XCTAssertNotNil(media.trackTransitionLockoutUntil)
        XCTAssertTrue(evaluatedScripts.contains(where: { $0.contains("vChoPhep") }), "playQueueTrack must dispatch target videoId to engine")

        win.close()
    }

    func testQueuePreservesPreviousTracksWhenDOMShiftsForwardAndSyncsBackAndForthArtwork() {
        let mockAudio = MockSystemAudioService()
        let engine = YouTubeMusicEngine()
        let media = MediaControllerModel(engine: engine, systemAudio: mockAudio)
        media.isTestingSimulation = true

        let t0 = YTMPlaylistItem(id: "0", title: "Song One", artist: "Artist 1", duration: "3:00", isPlaying: true, videoId: "v1", thumbnailURL: "https://example.com/1.jpg")
        let t1 = YTMPlaylistItem(id: "1", title: "Song Two", artist: "Artist 2", duration: "3:10", isPlaying: false, videoId: "v2", thumbnailURL: "https://example.com/2.jpg")
        let t2 = YTMPlaylistItem(id: "2", title: "Song Three", artist: "Artist 3", duration: "3:20", isPlaying: false, videoId: "v3", thumbnailURL: "https://example.com/3.jpg")
        media.playlist = [t0, t1, t2]
        media.trackTitle = "Song One"
        media.artistName = "Artist 1"
        media.albumArtURL = "https://example.com/1.jpg"

        // Advance to Song Two
        media.nextTrack()
        XCTAssertEqual(media.trackTitle, "Song Two")
        XCTAssertEqual(media.albumArtURL, "https://example.com/2.jpg")
        XCTAssertEqual(media.activeTrackVideoId, "v2")

        // Simulate WebKit DOM queue shifting forward and dropping Song One
        engine.simulateTrackDataUpdate(YTMTrackData(
            title: "Song Two",
            artist: "Artist 2",
            albumArtURL: "https://example.com/2.jpg",
            isPlaying: true,
            currentTime: 2.0,
            duration: 190.0,
            queue: [t1, t2],
            videoId: "v2"
        ))

        // Song One must remain in the queue so user can move back and forth
        XCTAssertEqual(media.playlist.map(\.title), ["Song One", "Song Two", "Song Three"])

        // Moving back to Song One updates title and cover picture immediately
        media.previousTrack()
        XCTAssertEqual(media.trackTitle, "Song One")
        XCTAssertEqual(media.albumArtURL, "https://example.com/1.jpg")
        XCTAssertEqual(media.activeTrackVideoId, "v1")
    }

    func testRepeatOneGuardsAgainstStrayNextTrackUpdate() {
        let mockAudio = MockSystemAudioService()
        let engine = YouTubeMusicEngine()
        var evaluatedScripts: [String] = []
        engine.onEvaluate = { js in evaluatedScripts.append(js) }
        let media = MediaControllerModel(engine: engine, systemAudio: mockAudio)
        media.isTestingSimulation = true

        let t0 = YTMPlaylistItem(id: "0", title: "Looped Song", artist: "Artist A", duration: "3:00", isPlaying: true, videoId: "vLoop")
        let t1 = YTMPlaylistItem(id: "1", title: "Next Song", artist: "Artist B", duration: "3:15", isPlaying: false, videoId: "vNext")
        media.playlist = [t0, t1]
        engine.simulateTrackDataUpdate(YTMTrackData(
            title: "Looped Song",
            artist: "Artist A",
            isPlaying: true,
            currentTime: 179.0,
            duration: 180.0,
            repeatMode: .one,
            queue: [t0, t1],
            videoId: "vLoop"
        ))
        media.setRepeatMode(.one)

        // Stray update from YTM Polymer auto-advancing to Next Song while Repeat One is active
        evaluatedScripts.removeAll()
        engine.simulateTrackDataUpdate(YTMTrackData(
            title: "Next Song",
            artist: "Artist B",
            isPlaying: true,
            currentTime: 0.5,
            duration: 195.0,
            repeatMode: .one,
            queue: [t0, t1],
            videoId: "vNext"
        ))

        XCTAssertEqual(media.trackTitle, "Looped Song", "Repeat One must reject stray auto-advance to Next Song")
    }

    func testWebViewRemainsInVisibleBoundsAndRecoversFromWebContentTermination() {
        let engine = YouTubeMusicEngine()
        let container = NSView(frame: NSRect(x: 0, y: 0, width: 460, height: 340))
        let child = NSView(frame: container.bounds)
        container.addSubview(child)

        engine.attachToHostingView(container)

        XCTAssertTrue(engine.webView.superview === container)
        XCTAssertFalse(engine.webView.isHidden)
        XCTAssertGreaterThanOrEqual(engine.webView.frame.origin.x, 0)
        XCTAssertGreaterThanOrEqual(engine.webView.frame.origin.y, 0)
        XCTAssertGreaterThan(engine.webView.alphaValue, 0)

        // Observer JS must target active #movie_player video and recover from stalled/visibilitychange interruptions
        let js = engine.injectedPlayerObserverJavaScript
        XCTAssertTrue(js.contains("_morphGetActiveVideo"))
        XCTAssertTrue(js.contains("visibilitychange"))
        XCTAssertTrue(js.contains("stalled"))

        // WebContent termination handler must reload the active track cleanly
        engine.simulateTrackDataUpdate(YTMTrackData(
            title: "Active Song",
            artist: "Artist",
            isPlaying: true,
            currentTime: 42.0,
            duration: 200.0,
            videoId: "vActive123"
        ))
        engine.webViewWebContentProcessDidTerminate(engine.webView)
        XCTAssertTrue(engine.trackData.isPlaying)
    }

    func testSkipAndEnsurePlaybackAvoidDoubleLoadAndBufferingMuteGap() {
        let engine = YouTubeMusicEngine()
        var scripts: [String] = []
        engine.onEvaluate = { js in scripts.append(js) }

        engine.playQueueIndex(1, videoId: "vNextFast", title: "Next Song", artist: "Artist")
        let queueJS = scripts.last ?? ""
        XCTAssertTrue(queueJS.contains("p.nextVideo()"), "playQueueIndex must fast-path to p.nextVideo() when next track is pre-buffered")
        XCTAssertTrue(queueJS.contains("p.previousVideo()"), "playQueueIndex must fast-path to p.previousVideo() when previous track is pre-buffered")
        XCTAssertTrue(queueJS.contains("st !== 1 && st !== 3"), "playQueueIndex must not double-load while player is buffering or playing")
        XCTAssertTrue(queueJS.contains("setTimeout(function() { window.morphSendUpdate(true); }, 80)"), "playQueueIndex must sync UI in 80ms")

        scripts.removeAll()
        engine.ensurePlayback()
        let ensureJS = scripts.last ?? ""
        XCTAssertTrue(ensureJS.contains("pState === 1 || pState === 3"), "ensurePlayback must not interrupt or mute-unlock while actively buffering")

        scripts.removeAll()
        engine.nextTrack()
        let nextJS = scripts.last ?? ""
        XCTAssertTrue(nextJS.contains("setTimeout(function() { window.morphSendUpdate(true); }, 80)"), "nextTrack must sync UI in 80ms")
    }

    func testFriendlyYouTubeErrorMessagesHideRawHTTPCodesAndLikedMusicUsesValidBrowseId() async throws {
        let err400 = YouTubeMusicEngine.InnerTubeError.http(400).localizedDescription
        let err401 = YouTubeMusicEngine.InnerTubeError.http(401).localizedDescription
        XCTAssertFalse(err400.contains("HTTP"), "User-facing error must never expose raw HTTP codes: \(err400)")
        XCTAssertFalse(err401.contains("HTTP"), "User-facing error must never expose raw HTTP codes: \(err401)")
        XCTAssertTrue(err401.lowercased().contains("sign in"))

        let wrapped = NSError(domain: NSURLErrorDomain, code: -1009, userInfo: [NSLocalizedDescriptionKey: "Request failed with HTTP 503"])
        let friendly = MediaControllerModel.friendlyYouTubeErrorMessage(wrapped)
        XCTAssertFalse(friendly.contains("HTTP"))

        let engine = YouTubeMusicEngine()
        var requestedBrowseIds: [String] = []
        engine.innerTubeOverride = { endpoint, body in
            if endpoint == "browse", let bid = body["browseId"] as? String {
                requestedBrowseIds.append(bid)
            }
            return [:]
        }
        let liked = YTMPlaylist(id: "LM", title: "Liked Music", subtitle: "Auto playlist", browseId: "playlist?list=LM", kind: .playlist)
        _ = try? await engine.loadTracks(for: liked)
        XCTAssertTrue(requestedBrowseIds.contains("FEmusic_liked_videos"))
        XCTAssertFalse(requestedBrowseIds.contains("playlist?list=LM"))
    }

    func testAbstractedErrorsNeverLeakRawHTTPOrTechnicalDetails() async {
        let raw400 = NSError(domain: "TestHTTP", code: 400, userInfo: [NSLocalizedDescriptionKey: "Bad request: HTTP 400 from endpoint"])
        let msg400 = YouTubeMusicEngine.friendlyErrorMessage(raw400)
        XCTAssertFalse(msg400.contains("400"))
        XCTAssertFalse(msg400.contains("HTTP"))

        let raw429 = NSError(domain: "TestHTTP", code: 429, userInfo: [NSLocalizedDescriptionKey: "Too many requests (429)"])
        let msg429 = YouTubeMusicEngine.friendlyErrorMessage(raw429)
        XCTAssertFalse(msg429.contains("429"))
        XCTAssertTrue(msg429.lowercased().contains("busy"))

        let timeoutErr = URLError(.timedOut)
        let msgTimeout = MediaControllerModel.friendlyYouTubeErrorMessage(timeoutErr)
        XCTAssertFalse(msgTimeout.contains("NSURLError"))
        XCTAssertTrue(msgTimeout.lowercased().contains("internet connection"))

        let opaqueErr = NSError(domain: "NSCocoaErrorDomain", code: 3840, userInfo: [NSLocalizedDescriptionKey: "JSON text did not start with array or object"])
        let msgOpaque = MediaControllerModel.friendlyYouTubeErrorMessage(opaqueErr)
        XCTAssertFalse(msgOpaque.contains("JSON"))
        XCTAssertFalse(msgOpaque.contains("3840"))

        let engine = YouTubeMusicEngine()
        engine.innerTubeOverride = { _, _ in
            throw YouTubeMusicEngine.InnerTubeError.http(400)
        }
        await engine.refreshLibraryPlaylists()
        XCTAssertNotNil(engine.libraryError)
        XCTAssertFalse(engine.libraryError?.contains("400") ?? true)
        XCTAssertFalse(engine.libraryError?.contains("HTTP") ?? true)

        await engine.refreshQuickPicks()
        XCTAssertNotNil(engine.quickPicksError)
        XCTAssertFalse(engine.quickPicksError?.contains("400") ?? true)
        XCTAssertFalse(engine.quickPicksError?.contains("HTTP") ?? true)
    }

    func testMidTrackStallWatchdogTriggersEnsurePlayback() {
        let engine = YouTubeMusicEngine()
        var evaluatedScripts: [String] = []
        engine.onEvaluate = { js in
            evaluatedScripts.append(js)
        }
        let media = MediaControllerModel(engine: engine)
        media.isTestingSimulation = true

        // First observation at 42.0s mid-track
        engine.trackData = YTMTrackData(
            title: "Test Track",
            artist: "Test Artist",
            isPlaying: true,
            currentTime: 42.0,
            duration: 210.0
        )
        let countAfterFirst = evaluatedScripts.count

        // Second observation still frozen at 42.0s mid-track -> watchdog must call ensurePlayback()
        engine.trackData = YTMTrackData(
            title: "Test Track",
            artist: "Test Artist",
            isPlaying: true,
            currentTime: 42.02,
            duration: 210.0
        )
        XCTAssertGreaterThan(evaluatedScripts.count, countAfterFirst, "Mid-track freeze must trigger ensurePlayback() watchdog")
    }
}
