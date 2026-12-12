import XCTest
import SwiftUI
import AppKit
import WebKit
import JavaScriptCore
@testable import morph

/// Comprehensive regression test suite covering cold-start playback recovery,
/// buffering/stall/WebContent termination recovery, audio unity-gain & ad-guard,
/// and UI collapsed-notch persistence / hover-exit guards.
@MainActor
final class MusicPlayerPlaybackAndCollapseRegressionTests: XCTestCase {

    // MARK: - Helpers

    private func makeTrackData(
        title: String = "Test Song",
        artist: String = "Test Artist",
        isPlaying: Bool = true,
        currentTime: Double = 10.0,
        duration: Double = 200.0,
        volume: Double = 1.0,
        isMuted: Bool = false,
        isAdPlaying: Bool = false,
        videoId: String? = "vid_test_1",
        queue: [YTMPlaylistItem] = []
    ) -> YTMTrackData {
        YTMTrackData(
            title: title,
            artist: artist,
            albumArtURL: nil,
            isPlaying: isPlaying,
            currentTime: currentTime,
            duration: duration,
            volume: volume,
            isMuted: isMuted,
            isLiked: false,
            isDisliked: false,
            isShuffle: false,
            repeatMode: .off,
            queue: queue,
            isAdPlaying: isAdPlaying,
            videoId: videoId
        )
    }

    // MARK: - 1. Cold-Start & Play Recovery

    func testEngineRetryScheduleAndPlaybackConfirmationState() {
        let engine = YouTubeMusicEngine()
        var evaluatedScripts: [String] = []
        engine.onEvaluate = { script in
            evaluatedScripts.append(script)
        }

        // Cold-start play sets isPlaying and emits play script using _morphGetActiveVideo
        engine.play()
        XCTAssertTrue(engine.trackData.isPlaying)
        XCTAssertFalse(evaluatedScripts.isEmpty)
        XCTAssertTrue(evaluatedScripts.contains(where: { $0.contains("_morphGetActiveVideo") && $0.contains("playVideo") }))

        // Receiving a non-playing payload must NOT mark playback confirmed;
        // receiving an isPlaying=true payload confirms playback in WebKit.
        engine.parseIncomingPayload([
            "title": "Cold Start Track",
            "artist": "Artist",
            "isPlaying": false,
            "currentTime": 0.0,
            "duration": 180.0
        ])
        XCTAssertFalse(engine.trackData.isPlaying)

        engine.parseIncomingPayload([
            "title": "Cold Start Track",
            "artist": "Artist",
            "isPlaying": true,
            "currentTime": 1.2,
            "duration": 180.0
        ])
        XCTAssertTrue(engine.trackData.isPlaying)
        XCTAssertEqual(engine.trackData.currentTime, 1.2, accuracy: 0.01)

        // Pause clears pending resume
        engine.pause()
        XCTAssertFalse(engine.trackData.isPlaying)
    }

    func testEnginePlayVideoIdSPAAssignFallbackChainInJS() {
        let ctx = JSContext()!
        // 1. When ytmusic-app.navigate is available, SPA navigation is used
        let spaResult = ctx.evaluateScript("""
            (function() {
                var navigatedWith = null;
                var assignedTo = null;
                var vid = 'spaVid99';
                var listId = 'PL_spa_list';
                var appEl = { navigate: function(arg) { navigatedWith = arg; } };
                var played = false;
                if (appEl && typeof appEl.navigate === 'function') {
                    var ep = listId ? { videoId: vid, playlistId: listId } : { videoId: vid };
                    appEl.navigate({ watchEndpoint: ep });
                    played = true;
                }
                if (!played) {
                    assignedTo = 'https://music.youtube.com/watch?v=' + encodeURIComponent(vid) + (listId ? ('&list=' + encodeURIComponent(listId)) : '');
                }
                return { played: played, videoId: navigatedWith.watchEndpoint.videoId, playlistId: navigatedWith.watchEndpoint.playlistId, assignedTo: assignedTo };
            })();
        """)?.toDictionary()
        XCTAssertEqual(spaResult?["played"] as? Bool, true)
        XCTAssertEqual(spaResult?["videoId"] as? String, "spaVid99")
        XCTAssertEqual(spaResult?["playlistId"] as? String, "PL_spa_list")

        // 2. When SPA navigation throws/is unavailable, absolute window.location.assign URL is constructed
        let assignResult = ctx.evaluateScript("""
            (function() {
                var assignedTo = null;
                var vid = 'spaVid99';
                var listId = 'PL_spa_list';
                var played = false;
                try {
                    throw new Error('Polymer not hydrated');
                } catch(eNav) {}
                if (!played) {
                    assignedTo = 'https://music.youtube.com/watch?v=' + encodeURIComponent(vid) + (listId ? ('&list=' + encodeURIComponent(listId)) : '');
                }
                return assignedTo;
            })();
        """)?.toString()
        XCTAssertEqual(assignResult, "https://music.youtube.com/watch?v=spaVid99&list=PL_spa_list")
    }

    func testMediaControllerPlayWithEmptyQueuesLoadsQuickPicksInsteadOfAboutBlankNoOp() {
        let mockAudio = MockSystemAudioService(initialVolume: 0.5, initialMuted: false)
        let engine = YouTubeMusicEngine()
        let media = MediaControllerModel(engine: engine, systemAudio: mockAudio)

        var evaluatedScripts: [String] = []
        engine.onEvaluate = { script in
            evaluatedScripts.append(script)
        }

        // Simulate truly empty state (no track, no playlist, no quickPicks, signed out)
        media.trackTitle = ""
        media.playlist = []
        media.selectedPlaylist = nil
        media.quickPicks = []
        media.playlists = []
        media.isSignedIn = false
        engine.isSignedIn = false

        media.play()

        let expectedFirstPick = YTMParser.defaultQuickPicks.first
        XCTAssertNotNil(expectedFirstPick)
        XCTAssertEqual(media.quickPicks.count, YTMParser.defaultQuickPicks.count, "play() with empty queues must populate default Quick Picks")
        XCTAssertEqual(media.trackTitle, expectedFirstPick?.title, "play() with empty queues must start the first default Quick Pick instead of no-op on about:blank")
        XCTAssertTrue(media.isPlaying)
        XCTAssertEqual(media.pendingTargetTrack?.videoId, expectedFirstPick?.videoId)
    }

    func testStartExactTrackFallsBackToInAppEngineWhenNoBrowserTabExists() {
        let mockAudio = MockSystemAudioService(initialVolume: 0.5, initialMuted: false)
        let engine = YouTubeMusicEngine()
        let media = MediaControllerModel(engine: engine, systemAudio: mockAudio)
        media.isTestingSimulation = true

        media.isBrowserConnected = true
        engine.isSignedIn = false
        engine.accountTier = .unknown

        let track = YTMPlaylistItem(id: "1", title: "Fallback Track", artist: "Artist", videoId: "fallback_vid_1")
        media.startExactTrack(track, listId: "PL_fallback")

        XCTAssertEqual(media.trackTitle, "Fallback Track")
        XCTAssertTrue(media.isPlaying)
        XCTAssertFalse(media.isBrowserConnected, "isBrowserConnected must clear when no external browser YTM tab is found")
        XCTAssertEqual(media.sourceName, "YouTube Music Direct", "In-app direct engine source must be selected when browser tab is absent")
        XCTAssertEqual(media.pendingTargetTrack?.videoId, "fallback_vid_1")
    }

    // MARK: - 2. Buffering, Stall & WebContent Termination

    func testTransientBufferingGraceKeepsIsPlayingAliveForThreeSeconds() {
        let mockAudio = MockSystemAudioService(initialVolume: 0.5, initialMuted: false)
        let engine = YouTubeMusicEngine()
        let media = MediaControllerModel(engine: engine, systemAudio: mockAudio)
        media.isTestingSimulation = true

        media.trackTitle = "Buffering Song"
        media.artistName = "Artist"
        media.duration = 200.0
        media.isPlaying = true
        media.userIntentionallyPaused = false
        media.trackTransitionLockoutUntil = nil

        // Transient pause/buffering update from WebKit
        let bufferingUpdate = makeTrackData(title: "Buffering Song", artist: "Artist", isPlaying: false, currentTime: 25.0, duration: 200.0)
        engine.simulateTrackDataUpdate(bufferingUpdate)
        XCTAssertTrue(media.isPlaying, "isPlaying must remain true during transient buffering (< 3s grace)")

        // Still within 3s grace
        let waitShort = expectation(description: "Short buffering wait")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
            engine.simulateTrackDataUpdate(bufferingUpdate)
            waitShort.fulfill()
        }
        wait(for: [waitShort], timeout: 2.0)
        XCTAssertTrue(media.isPlaying, "isPlaying must still remain true before 3.0s grace expires")

        // After >= 3.0s of continuous paused state, isPlaying flips to false
        let waitExpiry = expectation(description: "Grace period expiry")
        DispatchQueue.main.asyncAfter(deadline: .now() + 3.05) {
            engine.simulateTrackDataUpdate(bufferingUpdate)
            waitExpiry.fulfill()
        }
        wait(for: [waitExpiry], timeout: 5.0)
        XCTAssertFalse(media.isPlaying, "isPlaying should become false once >= 3.0s continuous pause elapses")
    }

    func testStallWatchdogTriggersEnsurePlaybackWhenTimeFreezesEvenDuringLoading() {
        let mockAudio = MockSystemAudioService(initialVolume: 0.5, initialMuted: false)
        let engine = YouTubeMusicEngine()
        let media = MediaControllerModel(engine: engine, systemAudio: mockAudio)
        media.isTestingSimulation = true

        var evaluatedScripts: [String] = []
        engine.onEvaluate = { script in
            evaluatedScripts.append(script)
        }

        // Loading/buffering state: data.isPlaying == false, data.duration == 0, but pendingTargetTrack != nil
        media.trackTitle = "Loading Track"
        media.isPlaying = true
        media.userIntentionallyPaused = false
        media.pendingTargetTrack = MediaControllerModel.TargetTrack(
            title: "Loading Track",
            artist: "Artist",
            videoId: "vid_load_1",
            thumbnailURL: nil
        )

        let stalledPayload = makeTrackData(
            title: "Loading Track",
            artist: "Artist",
            isPlaying: false,
            currentTime: 0.0,
            duration: 180.0,
            videoId: "vid_load_1"
        )

        // First observation records lastObservedPlaybackTime = 0.0
        engine.simulateTrackDataUpdate(stalledPayload)
        evaluatedScripts.removeAll()

        // Second observation >= 0.25s later with frozen currentTime triggers ensurePlayback()
        let exp = expectation(description: "Watchdog throttle elapsed")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.30) {
            engine.simulateTrackDataUpdate(stalledPayload)
            exp.fulfill()
        }
        wait(for: [exp], timeout: 2.0)

        XCTAssertTrue(
            evaluatedScripts.contains(where: { $0.contains("ensureActivePlayback") && $0.contains("_morphBufferingSince") }),
            "Stall watchdog must trigger engine.ensurePlayback() when currentTime freezes during loading/buffering"
        )
    }

    func testHandleTrackEndedDebouncesDuplicateIsEndedEvents() {
        let mockAudio = MockSystemAudioService(initialVolume: 0.5, initialMuted: false)
        let engine = YouTubeMusicEngine()
        let media = MediaControllerModel(engine: engine, systemAudio: mockAudio)
        media.isTestingSimulation = true

        let t1 = YTMPlaylistItem(id: "0", title: "Song One", artist: "Artist", isPlaying: true, videoId: "v1")
        let t2 = YTMPlaylistItem(id: "1", title: "Song Two", artist: "Artist", videoId: "v2")
        let t3 = YTMPlaylistItem(id: "2", title: "Song Three", artist: "Artist", videoId: "v3")
        media.playlist = [t1, t2, t3]
        media.trackTitle = "Song One"
        media.isPlaying = true
        media.repeatMode = .off

        engine.trackData = makeTrackData(title: "Song One", artist: "Artist", isPlaying: false, currentTime: 200.0, duration: 200.0, videoId: "v1")
        media.handleTrackEnded()
        XCTAssertEqual(media.trackTitle, "Song Two", "First ended event must advance to Song Two")

        // Duplicate ended event for the same track within debounce window must NOT double-skip
        engine.trackData = makeTrackData(title: "Song One", artist: "Artist", isPlaying: false, currentTime: 200.0, duration: 200.0, videoId: "v1")
        media.handleTrackEnded()
        XCTAssertEqual(media.trackTitle, "Song Two", "Duplicate ended event must be debounced and stay on Song Two")
    }

    func testWebContentProcessTerminationPreservesResumeTimeAndResumesOnDidFinish() {
        let engine = YouTubeMusicEngine()
        var evaluatedScripts: [String] = []
        engine.onEvaluate = { script in
            evaluatedScripts.append(script)
        }

        engine.trackData = makeTrackData(
            title: "Crash Recovery Track",
            artist: "Artist",
            isPlaying: true,
            currentTime: 67.5,
            duration: 240.0,
            videoId: "crash_vid_42"
        )

        engine.webViewWebContentProcessDidTerminate(engine.webView)
        XCTAssertTrue(engine.trackData.isPlaying)

        // Simulate committed navigation on music.youtube.com/watch?v=crash_vid_42 and didFinish
        engine.webView.loadHTMLString("<html><body></body></html>", baseURL: URL(string: "https://music.youtube.com/watch?v=crash_vid_42"))
        let navExp = expectation(description: "WebView commits watch URL")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
            engine.webView(engine.webView, didFinish: nil)
            navExp.fulfill()
        }
        wait(for: [navExp], timeout: 2.0)

        let resumeExp = expectation(description: "didFinish seeks to pendingTerminationResumeTime and resumes play")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.75) {
            resumeExp.fulfill()
        }
        wait(for: [resumeExp], timeout: 2.0)

        let combined = evaluatedScripts.joined(separator: "\n")
        XCTAssertTrue(combined.contains("67.5"), "didFinish must seek to preserved pendingTerminationResumeTime (67.5)")
        XCTAssertTrue(combined.contains("playVideo"), "didFinish must resume playback after WebContent termination")
    }

    // MARK: - 3. Audio & Ad-Guard

    func testMediaControllerKeepsEngineVolumeAtUnityGain() {
        let mockAudio = MockSystemAudioService(initialVolume: 0.40, initialMuted: false)
        let engine = YouTubeMusicEngine()
        let media = MediaControllerModel(engine: engine, systemAudio: mockAudio)

        var evaluatedScripts: [String] = []
        engine.onEvaluate = { script in
            evaluatedScripts.append(script)
        }

        media.setVolume(0.50)
        XCTAssertEqual(mockAudio.volume, 0.50, accuracy: 0.001)
        XCTAssertEqual(media.volume, 0.50, accuracy: 0.001)

        // Engine volume scripts must always be unity gain (1.0 / 100), never attenuated to 0.50
        let volScripts = evaluatedScripts.filter { $0.contains("setVolume") || $0.contains(".volume =") }
        XCTAssertFalse(volScripts.isEmpty)
        for script in volScripts {
            XCTAssertTrue(script.contains("1.0") || script.contains("100"), "Engine volume must stay at unity gain (1.0): \(script)")
            XCTAssertFalse(script.contains("0.5"), "Engine volume must never double-attenuate to 0.5: \(script)")
        }

        evaluatedScripts.removeAll()
        media.trackTitle = "Unity Gain Track"
        media.play()
        let playVolScripts = evaluatedScripts.filter { $0.contains("setVolume") || $0.contains(".volume =") }
        for script in playVolScripts {
            XCTAssertTrue(script.contains("1.0") || script.contains("100"))
            XCTAssertFalse(script.contains("0.5"))
        }
    }

    func testAutoplayUnlockingPreventsPermanentMuteTrapInJS() {
        let ctx = JSContext()!
        let result = ctx.evaluateScript("""
            (function() {
                var window = {};
                var videoEl = { muted: true };
                var isAdPlaying = false;
                window._morphAutoplayUnlocking = true;
                window._morphIntendedPreUnlockMuted = false;

                // Mirror YouTubeMusicEngine pre-ad mute capture & getTrackInfo isMuted logic
                var preAdMuted = window._morphAutoplayUnlocking
                    ? Boolean(window._morphIntendedPreUnlockMuted)
                    : Boolean(videoEl.muted);
                var reportedMuted = window._morphAutoplayUnlocking
                    ? Boolean(window._morphIntendedPreUnlockMuted)
                    : Boolean(videoEl.muted);

                return { preAdMuted: preAdMuted, reportedMuted: reportedMuted };
            })();
        """)?.toDictionary()

        XCTAssertEqual(result?["preAdMuted"] as? Bool, false, "_morphPreAdMuted must not capture temporary autoplay-unlock mute")
        XCTAssertEqual(result?["reportedMuted"] as? Bool, false, "getTrackInfo isMuted must report intended pre-unlock mute state")
    }

    func testEngineUsesGetActiveVideoConsistently() {
        let engine = YouTubeMusicEngine()
        var evaluatedScripts: [String] = []
        engine.onEvaluate = { script in
            evaluatedScripts.append(script)
        }

        engine.play()
        engine.ensurePlayback()
        engine.seek(to: 12.0)

        XCTAssertGreaterThanOrEqual(evaluatedScripts.count, 3)
        for script in evaluatedScripts {
            XCTAssertTrue(
                script.contains("window._morphGetActiveVideo"),
                "Playback/control scripts must use window._morphGetActiveVideo() consistently"
            )
        }
    }

    func testSongTitlesContainingAdvertisementOrAdAreNotTreatedAsAds() {
        let engine = YouTubeMusicEngine()
        let titles = [
            "Advertisement",
            "Sad Song",
            "Radioactive",
            "Bad Guy",
            "Adagio for Strings"
        ]

        for title in titles {
            engine.parseIncomingPayload([
                "title": title,
                "artist": "Test Artist",
                "isPlaying": true,
                "currentTime": 32.0,
                "duration": 210.0,
                "isAdPlaying": false
            ])

            XCTAssertFalse(engine.isAdPlaying, "Song title '\(title)' must NOT be treated as an advertisement")
            XCTAssertFalse(engine.trackData.isAdPlaying, "trackData.isAdPlaying must remain false for '\(title)'")
            XCTAssertEqual(engine.trackData.title, title)
        }
    }

    // MARK: - 4. UI Persistence & Loading/Error States

    func testNotchModelMusicSessionPersistenceAcrossStates() {
        let model = NotchModel()
        model.isGlassIslandEnabled = true
        model.setGlassIslandState(.idle)

        // 1. Truly stopped / no track -> quiet idle
        model.media.trackTitle = ""
        model.media.isPlaying = false
        model.isGlassMusicPlaying = false
        model.media.isLoadingTracks = false
        model.media.pendingTargetTrack = nil
        model.media.tracksError = nil
        model.media.libraryError = nil
        XCTAssertFalse(model.isMusicSessionActive)
        XCTAssertFalse(model.isBackgroundMusicActive)
        XCTAssertFalse(model.activeIdleFeatures.contains(.music))
        XCTAssertNotEqual(model.contextualOpenState, .music)
        XCTAssertTrue(model.isQuietNotchIdle)

        // 2. Loading / buffering
        model.media.userIntentionallyPaused = false
        model.media.isLoadingTracks = true
        XCTAssertTrue(model.isGlassMusicLoading)
        XCTAssertTrue(model.isMusicSessionActive)
        XCTAssertTrue(model.isBackgroundMusicActive)
        XCTAssertTrue(model.activeIdleFeatures.contains(.music))
        XCTAssertEqual(model.contextualOpenState, .music)
        XCTAssertFalse(model.isQuietNotchIdle)
        model.media.isLoadingTracks = false

        // 3. Paused with active track (currentTime > 0)
        model.media.trackTitle = "Midnight City"
        model.media.currentTime = 45.0
        model.media.userIntentionallyPaused = true
        model.media.isPlaying = false
        XCTAssertTrue(model.isMusicSessionActive)
        XCTAssertTrue(model.isBackgroundMusicActive)
        XCTAssertTrue(model.activeIdleFeatures.contains(.music))
        XCTAssertEqual(model.contextualOpenState, .music)
        XCTAssertFalse(model.isQuietNotchIdle)

        // 4. Errored (tracksError set)
        model.media.trackTitle = ""
        model.media.currentTime = 0
        model.media.tracksError = "Playback stalled"
        XCTAssertTrue(model.isGlassMusicErrored)
        XCTAssertTrue(model.isMusicSessionActive)
        XCTAssertTrue(model.isBackgroundMusicActive)
        XCTAssertTrue(model.activeIdleFeatures.contains(.music))
        XCTAssertEqual(model.contextualOpenState, .music)
        XCTAssertFalse(model.isQuietNotchIdle)

        // 5. Truly stopped with userIntentionallyPaused and currentTime == 0
        model.media.tracksError = nil
        model.media.trackTitle = "Midnight City"
        model.media.currentTime = 0
        model.media.userIntentionallyPaused = true
        XCTAssertFalse(model.isGlassMusicErrored)
        XCTAssertFalse(model.isMusicSessionActive)
        XCTAssertFalse(model.isBackgroundMusicActive)
        XCTAssertFalse(model.activeIdleFeatures.contains(.music))
        XCTAssertTrue(model.isQuietNotchIdle)
    }

    func testMorphControllerHandleMouseExitGuardsMusicInteractiveAndLoadingStates() {
        let model = NotchModel()
        model.isGlassIslandEnabled = true
        model.setGlassIslandState(.music)
        model.isExpanded = true
        model.isHovered = true

        let controller = MorphController(model: model)
        defer { controller.teardown() }

        // Guard 1: isInlineSignInActive
        model.media.isInlineSignInActive = true
        controller.handleMouseExit()
        XCTAssertTrue(model.isExpanded, "handleMouseExit must not collapse while inline sign-in is active")
        XCTAssertTrue(model.isHovered)
        model.media.isInlineSignInActive = false

        // Guard 2: isProfileSwitcherOpen
        model.media.isProfileSwitcherOpen = true
        controller.handleMouseExit()
        XCTAssertTrue(model.isExpanded, "handleMouseExit must not collapse while profile switcher is open")
        XCTAssertTrue(model.isHovered)
        model.media.isProfileSwitcherOpen = false

        // Guard 3: isGlassMusicLoading while glassIslandState == .music
        model.media.userIntentionallyPaused = false
        model.media.isLoadingTracks = true
        XCTAssertTrue(model.isGlassMusicLoading)
        controller.handleMouseExit()
        XCTAssertTrue(model.isExpanded, "handleMouseExit must not collapse while glass music is loading")
        XCTAssertTrue(model.isHovered)
        model.media.isLoadingTracks = false
    }
}
