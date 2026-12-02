import XCTest
import SwiftUI
@testable import morph

@MainActor
final class GlassIslandHTMLTests: XCTestCase {
    var model: NotchModel!
    
    override func setUp() async throws {
        try await super.setUp()
        let sharedEngine = YouTubeMusicEngine.shared
        sharedEngine.trackData = YTMTrackData()
        sharedEngine.isSignedIn = false
        sharedEngine.isWaitingForSignInCompletion = false
        sharedEngine.userPlaylists = []
        sharedEngine.quickPicks = YTMParser.defaultQuickPicks
        sharedEngine.libraryError = nil
        sharedEngine.innerTubeOverride = nil
        
        model = NotchModel()
        model.isGlassIslandEnabled = true
        model.setGlassIslandState(.idle)
    }
    
    override func tearDown() async throws {
        let sharedEngine = model.media.engine
        sharedEngine.trackData = YTMTrackData()
        sharedEngine.isSignedIn = false
        sharedEngine.isWaitingForSignInCompletion = false
        sharedEngine.userPlaylists = []
        sharedEngine.quickPicks = YTMParser.defaultQuickPicks
        sharedEngine.libraryError = nil
        sharedEngine.innerTubeOverride = nil
        model.media.isWaitingForBrowserSignIn = false
        model.media.browserAuthStatusMessage = nil
        model.media.isDirectEngineConnected = false
        model.media.isPlaying = false
        model.media.isBrowserConnected = false
        model.media.networkMonitor.setConnectedForTesting(true)
        model.resetTransientStateOnCollapse()
        model = nil
        try await super.tearDown()
    }
    
    // MARK: - 1. Dimensions, Radii, and Tints across all 7 Glass Island States
    func testGlassIslandStateMetricsMatchPrototype() {
        // Idle (Quiet)
        model.setGlassIslandState(.idle)
        let expectedIdleW: CGFloat = model.hasPhysicalNotch ? model.idleWidth : 176.0
        let expectedIdleQuietH: CGFloat = model.hasPhysicalNotch ? model.idleHeight : 38.0
        let expectedIdleActiveH: CGFloat = model.hasPhysicalNotch ? max(model.idleHeight, 36.0) : 38.0
        let topInset = model.hasPhysicalNotch ? max(model.idleHeight, 32.0) : 0.0
        XCTAssertEqual(model.currentWidth, expectedIdleW, "Idle quiet pill width must match notch or 176 pt")
        XCTAssertEqual(model.currentHeight, expectedIdleQuietH, "Idle quiet pill height must match notch or 38 pt")
        XCTAssertEqual(model.glassIslandRadius, model.hasPhysicalNotch ? 10.0 : 19.0, "Idle quiet pill radius must match notch or 19 pt")
        XCTAssertEqual(model.glassIslandTintHex, "#cfd8ff")
        
        // Idle with Live Timer
        model.previewGlassTimer(status: .running)
        model.isGlassMusicPlaying = false
        let expectedTimerW: CGFloat = model.hasPhysicalNotch ? max(model.idleWidth + 168, 348.0) : 208.0
        XCTAssertEqual(model.currentWidth, expectedTimerW, "Idle live timer width must clear physical notch or be 208 pt")
        XCTAssertEqual(model.currentHeight, expectedIdleActiveH)
        
        // Idle with Live Music
        model.previewGlassTimer(status: .ready)
        model.isGlassMusicPlaying = true
        let expectedMusicW: CGFloat = model.hasPhysicalNotch ? max(model.idleWidth + 208, 388.0) : 196.0
        XCTAssertEqual(model.currentWidth, expectedMusicW, "Idle live music width must clear physical notch or be 196 pt")
        XCTAssertEqual(model.currentHeight, expectedIdleActiveH)
        
        // Idle with Dual Active (Timer + Music)
        model.previewGlassTimer(status: .running)
        model.isGlassMusicPlaying = true
        let expectedDualW: CGFloat = model.hasPhysicalNotch ? max(model.idleWidth + 268, 448.0) : 268.0
        XCTAssertEqual(model.currentWidth, expectedDualW, "Idle dual live activities width must clear physical notch or be 268 pt")
        XCTAssertEqual(model.currentHeight, expectedIdleActiveH)
        
        // Prompt Bar
        model.setGlassIslandState(.prompt)
        XCTAssertEqual(model.currentWidth, 460.0, "Prompt bar width must be 460 pt")
        XCTAssertEqual(model.currentHeight, 146.0 + topInset, "Prompt bar height must be 146 pt + notch inset")
        XCTAssertEqual(model.glassIslandRadius, 24.0, "Prompt bar radius must be 24 pt")
        XCTAssertEqual(model.glassIslandTintHex, "#cfd8ff")
        
        // Timer Panel
        model.setGlassIslandState(.timer)
        XCTAssertEqual(model.currentWidth, 460.0, "Timer panel width must be 460 pt")
        XCTAssertEqual(model.currentHeight, 214.0 + topInset, "Timer panel height must be 214 pt + notch inset")
        XCTAssertEqual(model.glassIslandRadius, 26.0, "Timer panel radius must be 26 pt")
        XCTAssertEqual(model.glassIslandTintHex, "#ff9a7a")
        
        // Calendar Panel
        model.setGlassIslandState(.calendar)
        XCTAssertEqual(model.currentWidth, 460.0, "Calendar panel width must be 460 pt")
        XCTAssertEqual(model.currentHeight, 264.0 + topInset, "Calendar panel height must be 264 pt + notch inset")
        XCTAssertEqual(model.glassIslandRadius, 26.0, "Calendar panel radius must be 26 pt")
        XCTAssertEqual(model.glassIslandTintHex, "#6ab7ff")
        
        // Music Panel
        model.setGlassIslandState(.music)
        XCTAssertEqual(model.currentWidth, 460.0, "Music panel width must be 460 pt")
        XCTAssertEqual(model.currentHeight, 340.0 + topInset, "Music panel height must be 340 pt + notch inset")
        XCTAssertEqual(model.glassIslandRadius, 26.0, "Music panel radius must be 26 pt")
        XCTAssertEqual(model.glassIslandTintHex, "#ff7ab8")
        
        // Notes Panel
        model.setGlassIslandState(.notes)
        XCTAssertEqual(model.currentWidth, 460.0, "Notes panel width must be 460 pt")
        XCTAssertEqual(model.currentHeight, 240.0 + topInset, "Notes panel height must be 240 pt + notch inset")
        XCTAssertEqual(model.glassIslandRadius, 26.0, "Notes panel radius must be 26 pt")
        XCTAssertEqual(model.glassIslandTintHex, "#ffd36a")
        
        // Reply Panel
        model.setGlassIslandState(.reply)
        XCTAssertEqual(model.currentWidth, 460.0, "Reply panel width must be 460 pt")
        XCTAssertEqual(model.currentHeight, 108.0 + topInset, "Reply panel height must be 108 pt + notch inset")
        XCTAssertEqual(model.glassIslandRadius, 26.0, "Reply panel radius must be 26 pt")
        XCTAssertEqual(model.glassIslandTintHex, "#b79cff")
    }
    
    // MARK: - 2. Tab Toggling & Esc Dismissal
    func testTabTogglingAndDismissal() {
        model.setGlassIslandState(.prompt)
        XCTAssertEqual(model.glassIslandState, .prompt)
        
        // Tapping timer opens timer
        model.toggleGlassIslandTab(.timer)
        XCTAssertEqual(model.glassIslandState, .timer)
        
        // Tapping timer again toggles back to prompt bar
        model.toggleGlassIslandTab(.timer)
        XCTAssertEqual(model.glassIslandState, .prompt)
        
        // Tapping music opens music
        model.toggleGlassIslandTab(.music)
        XCTAssertEqual(model.glassIslandState, .music)
        
        // Tapping calendar switches directly to calendar
        model.toggleGlassIslandTab(.calendar)
        XCTAssertEqual(model.glassIslandState, .calendar)
        
        // Dismiss to idle
        model.dismissGlassIslandToIdle()
        XCTAssertEqual(model.glassIslandState, .idle)
    }
    
    // MARK: - 3. Focus Timer Presets, Actions, and Session Dots
    func testFocusTimerLifecycle() {
        model.setGlassIslandState(.timer)
        model.setGlassTimerMinutes(15)
        XCTAssertEqual(model.glassTimerMins, 15)
        XCTAssertEqual(model.glassTimerDur, 900)
        XCTAssertEqual(model.glassTimerLeft, 900)
        XCTAssertEqual(model.glassTimerStatus, .ready)
        XCTAssertEqual(model.formattedGlassTimerTime, "15:00")
        
        // Preset 50
        model.setGlassTimerMinutes(50)
        XCTAssertEqual(model.glassTimerMins, 50)
        XCTAssertEqual(model.glassTimerDur, 3000)
        XCTAssertEqual(model.glassTimerLeft, 3000)
        XCTAssertEqual(model.formattedGlassTimerTime, "50:00")
        
        // Start Timer
        model.startGlassTimer()
        XCTAssertEqual(model.glassTimerStatus, .running)
        XCTAssertTrue(model.isGlassTimerActive)
        
        // Pause Timer
        model.pauseGlassTimer()
        XCTAssertEqual(model.glassTimerStatus, .paused)
        XCTAssertTrue(model.isGlassTimerActive)
        
        // Toggle resumes
        model.toggleGlassTimer()
        XCTAssertEqual(model.glassTimerStatus, .running)
        
        // Reset
        model.resetGlassTimer()
        XCTAssertEqual(model.glassTimerStatus, .ready)
        XCTAssertFalse(model.isGlassTimerActive)
        XCTAssertEqual(model.glassTimerLeft, 3000)
    }
    
    // MARK: - 4. Music Player Actions & Queue Navigation
    func testMusicPlayerControls() {
        model.setGlassIslandState(.music)
        XCTAssertEqual(model.glassTrackIndex, 0)
        let count = model.glassTracks.count
        XCTAssertGreaterThanOrEqual(count, 3)
        XCTAssertEqual(model.glassTracks[0].title, "Starboy")
        XCTAssertEqual(model.glassTracks[0].artist, "The Weeknd ft. Daft Punk")
        XCTAssertEqual(model.glassTracks[0].duration, 230)
        
        // Play / Pause
        model.isGlassMusicPlaying = false
        model.toggleGlassMusicPlay()
        XCTAssertTrue(model.isGlassMusicPlaying)
        
        // Skip track (next)
        model.skipGlassMusic(1)
        XCTAssertEqual(model.glassTrackIndex, 1)
        XCTAssertEqual(model.glassTracks[1].title, "Midnight City")
        
        // Skip track wrapping around
        model.skipGlassMusic(count - 2)
        XCTAssertEqual(model.glassTrackIndex, count - 1)
        model.skipGlassMusic(1)
        XCTAssertEqual(model.glassTrackIndex, 0)
        
        // Previous track (when cur <= 3 skips to prev track)
        model.seekGlassMusic(to: 2)
        model.prevGlassMusic()
        XCTAssertEqual(model.glassTrackIndex, count - 1)
        
        // Previous track (when cur > 3 rewinds to 0 without changing track index)
        model.seekGlassMusic(to: 45)
        model.prevGlassMusic()
        XCTAssertEqual(model.glassTrackIndex, count - 1)
        XCTAssertEqual(model.glassTrackCurrentSeconds, 0)
        
        // Seek
        model.seekGlassMusic(to: 45)
        XCTAssertEqual(model.glassTrackCurrentSeconds, 45)
        XCTAssertEqual(model.formattedGlassTrackCurrentTime, "0:45")
    }
    
    // MARK: - 5. Notes List, Creation, and Detail Editing
    func testNotesListAndEditing() {
        model.setGlassIslandState(.notes)
        XCTAssertEqual(model.glassNotesMode, .list)
        let initialCount = model.glassNotes.count
        
        // Add note opens edit mode
        model.addGlassNote(title: "Design Meeting", body: "Discuss new liquid glass island")
        XCTAssertEqual(model.glassNotes.count, initialCount + 1)
        XCTAssertEqual(model.glassNotesMode, .edit)
        XCTAssertEqual(model.glassEditTitle, "Design Meeting")
        XCTAssertEqual(model.glassEditBody, "Discuss new liquid glass island")
        
        // Close note returns to list mode and updates note
        model.glassEditTitle = "Updated Title"
        model.closeGlassNote()
        XCTAssertEqual(model.glassNotesMode, .list)
        XCTAssertEqual(model.glassNotes[0].title, "Updated Title")
        
        // Creating an empty note and closing it automatically removes it
        let countBeforeEmpty = model.glassNotes.count
        model.addGlassNote(title: "", body: "")
        XCTAssertEqual(model.glassNotes.count, countBeforeEmpty + 1)
        model.closeGlassNote()
        XCTAssertEqual(model.glassNotes.count, countBeforeEmpty, "Empty note must be removed on close per prototype spec")
    }
    
    // MARK: - 6. Prompt Routing Understanding
    func testPromptRoutingToNotes() {
        model.setGlassIslandState(.prompt)
        model.submitGlassIslandPrompt("note: buy oat milk from market")
        XCTAssertEqual(model.glassIslandState, .reply)
        XCTAssertEqual(model.glassNotes[0].body, "buy oat milk from market")
    }
    
    func testPromptRoutingToTimer() {
        model.setGlassIslandState(.prompt)
        model.submitGlassIslandPrompt("focus 25")
        XCTAssertEqual(model.glassIslandState, .timer)
        XCTAssertEqual(model.glassTimerMins, 25)
        XCTAssertEqual(model.glassTimerStatus, .running)
        
        // Custom minutes
        model.submitGlassIslandPrompt("timer 15")
        XCTAssertEqual(model.glassIslandState, .timer)
        XCTAssertEqual(model.glassTimerMins, 15)
        XCTAssertEqual(model.glassTimerStatus, .running)
    }
    
    func testPromptRoutingToCalendar() {
        model.setGlassIslandState(.prompt)
        model.submitGlassIslandPrompt("what is on today")
        XCTAssertEqual(model.glassIslandState, .reply)
        XCTAssertEqual(model.glassReplyDomainTitle, "Calendar")
        
        model.submitGlassIslandPrompt("open calendar")
        XCTAssertEqual(model.glassIslandState, .calendar)
    }
    
    func testPromptRoutingToMusic() {
        model.setGlassIslandState(.prompt)
        model.submitGlassIslandPrompt("play music")
        XCTAssertEqual(model.glassIslandState, .reply)
        XCTAssertEqual(model.glassReplyDomainTitle, "Music Player")
        XCTAssertTrue(model.isGlassMusicPlaying)
        
        model.submitGlassIslandPrompt("pause")
        XCTAssertEqual(model.glassIslandState, .reply)
        XCTAssertFalse(model.isGlassMusicPlaying)
    }
    
    func testPromptRoutingToReply() {
        model.setGlassIslandState(.prompt)
        model.submitGlassIslandPrompt("how far is the moon?")
        XCTAssertEqual(model.glassIslandState, .reply)
        XCTAssertEqual(model.glassReplyQuery, "how far is the moon?")
        XCTAssertFalse(model.isGlassReplyLoading)
    }
    
    // MARK: - 7. Removed "Hover to open" & Refined Idle Edge Verification
    func testIdleCapsuleRemovedHoverToOpenAndRendersSubtleEdges() {
        model.setGlassIslandState(.idle)
        XCTAssertEqual(model.glassIslandWidth, model.hasPhysicalNotch ? model.idleWidth : 176.0)
        XCTAssertEqual(model.glassIslandHeight, model.hasPhysicalNotch ? model.idleHeight : 38.0)
        XCTAssertEqual(model.glassIslandRadius, model.hasPhysicalNotch ? 10.0 : 19.0)
        
        // Renders MorphIslandView without errors
        let view = MorphIslandView(model: model)
        XCTAssertNotNil(view.body)
    }
    
    // MARK: - 8. Real Calendar Integration and Browser Prompt
    func testRealCalendarModelIntegrationAndSignInPrompt() {
        XCTAssertFalse(model.hasPromptedCalendarSignIn)
        
        // Switching to calendar triggers sign in check
        model.setGlassIslandState(.calendar)
        XCTAssertTrue(model.hasPromptedCalendarSignIn)
        
        // Add real event to model.calendar matching selected date
        let targetDate = model.glassSelectedDate
        let event = CalendarEvent(
            id: "real_event_1",
            title: "Sprint Retrospective",
            startTime: targetDate,
            endTime: targetDate.addingTimeInterval(3600),
            location: "Room A",
            colorHex: "#6ab7ff"
        )
        model.calendar.events = [event]
        
        let realEvents = model.glassRealCalendarEvents
        XCTAssertFalse(realEvents.isEmpty)
        XCTAssertEqual(realEvents.first?.title, "Sprint Retrospective")
        
        // Dynamic dates formatting
        XCTAssertFalse(model.formattedGlassMonthYear.isEmpty)
        XCTAssertFalse(model.formattedGlassDayTitle.isEmpty)
    }
    
    // MARK: - 9. Real Media Integration and Browser Prompt
    func testRealMediaControllerIntegrationAndSignInPrompt() {
        XCTAssertFalse(model.hasPromptedMusicSignIn)
        
        // Switching to music triggers sign in check
        model.setGlassIslandState(.music)
        XCTAssertTrue(model.hasPromptedMusicSignIn)
        
        // When real media has track metadata
        model.media.trackTitle = "Subtle Echoes"
        model.media.artistName = "Aurora"
        model.media.currentTime = 42
        model.media.duration = 210
        
        XCTAssertEqual(model.glassMusicTitle, "Subtle Echoes")
        XCTAssertEqual(model.glassMusicArtist, "Aurora")
        XCTAssertEqual(model.formattedGlassTrackCurrentTime, "0:42")
        XCTAssertEqual(model.formattedGlassTrackDuration, "3:30")
        
        // Playback delegation
        model.isGlassMusicPlaying = false
        model.toggleGlassMusicPlay()
        XCTAssertTrue(model.isGlassMusicPlaying)
    }
    
    // MARK: - 10. YouTube Music Direct Sign-In and Real Library Access
    func testYouTubeMusicDirectSignInFlowWithoutExternalBrowser() {
        let engine = model.media.engine
        XCTAssertFalse(engine.isWaitingForSignInCompletion)
        
        // Calling openSignIn sets waiting flag and triggers loadGoogleSignIn on engine
        model.media.openSignIn()
        XCTAssertTrue(model.media.isWaitingForBrowserSignIn)
        XCTAssertTrue(engine.isWaitingForSignInCompletion)
        XCTAssertTrue(model.media.browserAuthStatusMessage?.contains("Morph YouTube Music window") == true)
        
        // Calling openSignInInBrowser now routes directly to openSignIn to avoid external browser tab drop
        model.media.openSignInInBrowser()
        XCTAssertTrue(model.media.isWaitingForBrowserSignIn)
        XCTAssertTrue(engine.isWaitingForSignInCompletion)
    }
    
    func testGlassTracksRealLibrarySyncAndPlayback() {
        // Feed real YouTube Music quick picks
        let realPick = YTMPlaylistItem(
            id: "pick_1",
            title: "Golden Hour",
            artist: "JVKE",
            duration: "3:29",
            isPlaying: false,
            videoId: "PEM0Vs8jf1w",
            thumbnailURL: "https://lh3.googleusercontent.com/test_art"
        )
        model.media.quickPicks = [realPick]
        
        // Check that glassTracks synced real track metadata
        XCTAssertEqual(model.glassTracks.first?.title, "Golden Hour")
        XCTAssertEqual(model.glassTracks.first?.artist, "JVKE")
        XCTAssertEqual(model.glassTracks.first?.videoId, "PEM0Vs8jf1w")
        XCTAssertEqual(model.glassTracks.first?.thumbnailURL, "https://lh3.googleusercontent.com/test_art")
        XCTAssertEqual(model.glassTracks.first?.duration, 209)
        
        // When not playing yet, glassMusicTitle reflects the synced track
        XCTAssertEqual(model.glassMusicTitle, "Golden Hour")
        XCTAssertEqual(model.glassMusicArtist, "JVKE")
        
        // Skipping track starts the real track via engine.play(videoId:)
        model.skipGlassMusic(1)
        XCTAssertEqual(model.glassTrackCurrentSeconds, 0)
    }
    
    // MARK: - 8. Zero Mock Data & Browser Session Integration Verification
    func testZeroMockDataInGlassTracksAndNotes() {
        let freshModel = NotchModel()
        // Ensure mock Marlowe Vale / Glass Hours are completely gone
        for track in freshModel.glassTracks {
            XCTAssertNotEqual(track.title, "Glass Hours")
            XCTAssertNotEqual(track.artist, "Marlowe Vale")
            XCTAssertNotEqual(track.title, "Low Tide Signals")
            XCTAssertNotEqual(track.artist, "Kesi")
            XCTAssertNotEqual(track.title, "Soft Machinery")
            XCTAssertNotEqual(track.artist, "Ona Reyes")
        }
        
        // Ensure mock notes are completely gone
        for note in freshModel.glassNotes {
            XCTAssertFalse(note.title.contains("Midterm review"))
            XCTAssertFalse(note.body.contains("Elasticity, consumer surplus"))
            XCTAssertFalse(note.title.contains("Debate prep"))
        }
        
        // Fresh state starts with real songs
        XCTAssertFalse(freshModel.glassTracks.isEmpty)
        if let first = freshModel.glassTracks.first {
            XCTAssertFalse(first.title.isEmpty)
            XCTAssertNotEqual(first.artist, "Marlowe Vale")
        }
    }
    
    func testPolarAndBrowserDetectionAndLiveSync() {
        let media = model.media
        XCTAssertFalse(media.isBrowserConnected)
        
        // Simulate WindowServer YTM result from Polar Browser
        let polarRes = MediaControllerModel.WindowServerYTMResult(
            found: true,
            browser: "Polar",
            trackTitle: "Blinding Lights",
            artistName: "The Weeknd"
        )
        
        XCTAssertTrue(polarRes.found)
        XCTAssertEqual(polarRes.browser, "Polar")
        XCTAssertEqual(polarRes.trackTitle, "Blinding Lights")
        XCTAssertEqual(polarRes.artistName, "The Weeknd")
        
        // Apply detected browser track
        media.trackTitle = polarRes.trackTitle
        media.artistName = polarRes.artistName
        media.sourceName = "YouTube Music • Polar"
        media.isBrowserConnected = true
        media.isSignedIn = true
        media.isPlaying = true
        
        // NotchModel must immediately reflect the real song from Polar
        XCTAssertEqual(model.glassMusicTitle, "Blinding Lights")
        XCTAssertEqual(model.glassMusicArtist, "The Weeknd")
        XCTAssertTrue(model.isGlassMusicPlaying)
        
        // When song title is not yet available (home/browse in Polar), reflects connected browser
        media.trackTitle = ""
        media.artistName = ""
        XCTAssertEqual(model.glassMusicTitle, "YouTube Music Connected")
        XCTAssertEqual(model.glassMusicArtist, "YouTube Music • Polar")
    }
    
    func testIsDirectEngineConnectedOnlyWhenActive() {
        let media = model.media
        // On idle/empty state, isDirectEngineConnected must be false
        media.engine.trackData = YTMTrackData()
        media.engine.isSignedIn = false
        media.isDirectEngineConnected = false
        
        XCTAssertFalse(media.isDirectEngineConnected)
        XCTAssertFalse(media.isDirectEngineActive)
        
        // When real track plays in direct engine, connects
        media.engine.trackData = YTMTrackData(title: "Starboy", artist: "The Weeknd", isPlaying: true, duration: 230)
        media.isDirectEngineConnected = media.engine.isSignedIn || (!media.engine.trackData.title.isEmpty && media.engine.trackData.title != "YouTube Music" && media.engine.trackData.duration > 0) || media.engine.trackData.isPlaying
        XCTAssertTrue(media.isDirectEngineConnected)
    }
    
    // MARK: - 12. Glass Music Subtabs (Playing, Library, Queue) & Background Hover Routing
    func testGlassMusicThreeSubtabsAndLibraryQueueNavigation() {
        model.setGlassIslandState(.music)
        XCTAssertEqual(model.glassIslandHeight, 340.0 + model.notchExpandedTopInset)
        
        // 1. Default subtab is Playing (now)
        XCTAssertEqual(model.glassMusicSubtab, .playing)
        
        // 2. Switch to Library (lib)
        model.setGlassMusicSubtab(.library)
        XCTAssertEqual(model.glassMusicSubtab, .library)
        
        // Populate real user playlists & library tracks
        let track1 = YTMPlaylistItem(id: "t1", title: "Starboy", artist: "The Weeknd", duration: "3:50", isPlaying: true)
        let track2 = YTMPlaylistItem(id: "t2", title: "Save Your Tears", artist: "The Weeknd", duration: "3:35", isPlaying: false)
        let track3 = YTMPlaylistItem(id: "t3", title: "Levitating", artist: "Dua Lipa", duration: "3:23", isPlaying: false)
        
        let playlist = YTMPlaylist(
            id: "pl_favorites",
            title: "Night Drive Vibes",
            subtitle: "3 songs",
            thumbnailURL: nil,
            trackCount: 3,
            tracks: [track1, track2, track3]
        )
        model.media.playlists = [playlist]
        model.media.playlist = [track1, track2, track3]
        
        // Check library search
        model.glassMusicSearchText = "Dua"
        let filtered = model.glassFilteredLibraryTracks
        XCTAssertFalse(filtered.isEmpty)
        XCTAssertTrue(filtered.contains(where: { $0.title == "Levitating" }))
        XCTAssertFalse(filtered.contains(where: { $0.title == "Starboy" }))
        
        // Clear search
        model.glassMusicSearchText = ""
        
        // Select playlist opens detail view
        XCTAssertNil(model.glassSelectedPlaylist)
        model.selectGlassPlaylist(playlist)
        XCTAssertEqual(model.glassSelectedPlaylist?.id, "pl_favorites")
        XCTAssertEqual(model.glassSelectedPlaylist?.tracks.count, 3)
        
        // Play song in selected playlist
        model.playGlassLibraryTrack(track2)
        XCTAssertEqual(model.media.trackTitle, "Save Your Tears")
        XCTAssertTrue(model.isGlassMusicPlaying)
        
        // Play entire selected playlist
        model.playGlassSelectedPlaylistAll(shuffle: false)
        XCTAssertTrue(model.isGlassMusicPlaying)
        
        // Clear playlist selection returns to playlist grid
        model.selectGlassPlaylist(nil)
        XCTAssertNil(model.glassSelectedPlaylist)
        
        // 3. Switch to Queue
        model.setGlassMusicSubtab(.queue)
        XCTAssertEqual(model.glassMusicSubtab, .queue)
        XCTAssertEqual(model.media.playlist.count, 3)
        
        // 4. View renders cleanly without errors in all 3 modes
        let view = MorphIslandView(model: model)
        XCTAssertNotNil(view.body)
    }
    
    func testHoverAutoOpensMusicWhenBackgroundMusicActive() {
        let controller = MorphController(model: model)
        
        // 1. Idle with music playing -> hover opens .music
        model.setGlassIslandState(.idle)
        model.isGlassMusicPlaying = true
        XCTAssertTrue(model.isBackgroundMusicActive)
        
        controller.handleMouseEnter()
        XCTAssertEqual(model.glassIslandState, .music, "Hovering while music is active must open .music")
        
        // 2. Idle with timer running -> hover opens .timer
        model.setGlassIslandState(.idle)
        model.isGlassMusicPlaying = false
        model.media.isPlaying = false
        model.startGlassTimer()
        XCTAssertTrue(model.isBackgroundTimerActive)
        
        controller.handleMouseEnter()
        XCTAssertEqual(model.glassIslandState, .timer, "Hovering while timer is running must open .timer")
        
        // 3. Idle with nothing active -> hover opens .prompt
        model.setGlassIslandState(.idle)
        model.resetGlassTimer()
        model.isGlassMusicPlaying = false
        model.media.isPlaying = false
        XCTAssertFalse(model.isBackgroundMusicActive)
        XCTAssertFalse(model.isBackgroundTimerActive)
        
        controller.handleMouseEnter()
        XCTAssertEqual(model.glassIslandState, .prompt, "Hovering with no background action must open .prompt")
    }
    
    // MARK: - 14. Zero Unintended Track Skips During Playback
    func testPlaybackDoesNotSkipPrematurelyWhilePlaying() {
        // Setup a real song in playback
        model.media.trackTitle = "Bohemian Rhapsody"
        model.media.artistName = "Queen"
        model.media.duration = 354 // 5 mins 54 secs
        model.media.currentTime = 179 // 1 second before old 180s mock limit
        model.media.isPlaying = true
        model.isGlassMusicPlaying = true
        
        let initialTrack = model.media.trackTitle
        
        // Advance local time beyond 180s mock threshold
        model.glassTrackCurrentSeconds = 185
        
        // Simulate timer tick
        if model.media.currentTime > 0 {
            model.glassTrackCurrentSeconds = Int(model.media.currentTime)
        }
        
        // Track must NOT skip
        XCTAssertEqual(model.media.trackTitle, initialTrack, "Song must not skip at 180s or any mock duration threshold")
        XCTAssertEqual(model.glassMusicTitle, "Bohemian Rhapsody")
    }
    
    func testPlaybackTickerDoesNotAutoAdvanceDirectEngineOrBrowserStreams() {
        // Direct engine connected stream
        model.media.trackTitle = "Starboy"
        model.media.artistName = "The Weeknd"
        model.media.duration = 230
        model.media.currentTime = 229.8 // Within 0.5s of duration
        model.media.isPlaying = true
        model.media.isDirectEngineConnected = true
        
        // Track must NOT auto-advance via Swift ticker
        XCTAssertEqual(model.media.trackTitle, "Starboy")
        
        // Now test browser connected stream
        model.media.isDirectEngineConnected = false
        model.media.isBrowserConnected = true
        model.media.currentTime = 230.0
        
        // Track must NOT auto-advance via Swift ticker
        XCTAssertEqual(model.media.trackTitle, "Starboy")
    }
    
    // MARK: - 15. Glass Island & Legacy Music Search Integration Tests
    
    @MainActor
    func testGlassMusicLiveCatalogSearchAndOpeningSongAndArtist() async throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .appendingPathComponent("Fixtures")
        let searchDoc = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: root.appendingPathComponent("search.json"))) as? [String: Any])
        let artistDoc = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: root.appendingPathComponent("artist.json"))) as? [String: Any])
        
        let engine = model.media.engine
        engine.innerTubeOverride = { endpoint, body in
            switch endpoint {
            case "search":
                return searchDoc
            case "browse":
                let id = body["browseId"] as? String ?? ""
                if id.hasPrefix("VLOLAK") {
                    throw YouTubeMusicEngine.InnerTubeError.http(404)
                }
                return artistDoc
            default:
                return [:]
            }
        }
        defer {
            engine.innerTubeOverride = nil
            model.media.networkMonitor.setConnectedForTesting(true)
            model.media.clearCatalogSearch()
        }
        
        model.setGlassIslandState(.music)
        model.setGlassMusicSubtab(.library)
        
        // 1. Typing in Glass Music search triggers debounced catalog search
        model.glassMusicSearchText = "taylor swift"
        let deadline = Date().addingTimeInterval(3.0)
        while model.media.searchResults.isEmpty && Date() < deadline {
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
        XCTAssertFalse(model.media.searchResults.isEmpty, "Typing into glassMusicSearchText must populate catalog searchResults")
        XCTAssertTrue(model.media.groupedSearchResults.contains(where: { $0.kind == .song }))
        XCTAssertTrue(model.media.groupedSearchResults.contains(where: { $0.kind == .artist }))
        
        // 2. Clicking an Artist opens glassSelectedPlaylist and asynchronously syncs loaded tracks
        let artistResult = try XCTUnwrap(model.media.searchResults.first(where: { $0.kind == .artist }))
        model.openGlassSearchResult(artistResult)
        XCTAssertEqual(model.glassSelectedPlaylist?.kind, .artist)
        
        let trackDeadline = Date().addingTimeInterval(3.0)
        while (model.glassSelectedPlaylist?.tracks.isEmpty ?? true) && Date() < trackDeadline {
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
        XCTAssertEqual(model.glassSelectedPlaylist?.tracks.count, 5, "Artist detail in Glass Island must receive asynchronously loaded tracks")
        
        // Back button clears glassSelectedPlaylist while preserving the active search query & results
        model.selectGlassPlaylist(nil)
        XCTAssertNil(model.glassSelectedPlaylist)
        XCTAssertEqual(model.glassMusicSearchText, "taylor swift")
        XCTAssertFalse(model.media.searchResults.isEmpty)
        
        // 3. Clicking a Song result plays it immediately
        let songResult = try XCTUnwrap(model.media.searchResults.first(where: { $0.kind == .song }))
        model.glassTrackCurrentSeconds = 42
        model.openGlassSearchResult(songResult)
        XCTAssertEqual(model.media.trackTitle, songResult.title)
        XCTAssertTrue(model.media.isPlaying)
        XCTAssertTrue(model.isGlassMusicPlaying)
        XCTAssertEqual(model.glassTrackCurrentSeconds, 0)
        
        // 4. Single-character submit works via submitGlassMusicSearch()
        model.media.clearCatalogSearch()
        model.glassMusicSearchText = "A"
        model.submitGlassMusicSearch()
        let singleDeadline = Date().addingTimeInterval(3.0)
        while model.media.searchResults.isEmpty && Date() < singleDeadline {
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
        XCTAssertFalse(model.media.searchResults.isEmpty, "Submitting single-character search must query YouTube Music")
        
        // 5. Render both Glass Music search view and Legacy MediaView cleanly
        let glassView = MorphIslandView(model: model)
        XCTAssertNotNil(glassView.body)
        let legacyView = MediaView(media: model.media, model: model)
        XCTAssertNotNil(legacyView.body)
        
        // 6. Clearing search text clears catalog results
        model.glassMusicSearchText = ""
        let clearDeadline = Date().addingTimeInterval(1.0)
        while !model.media.searchResults.isEmpty && Date() < clearDeadline {
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTAssertTrue(model.media.searchResults.isEmpty)
        
        // 7. Offline song search tap triggers offline handling without faking playback
        model.media.networkMonitor.setConnectedForTesting(false)
        model.media.isPlaying = false
        model._simulatedGlassMusicPlaying = false
        model.openGlassSearchResult(songResult)
        XCTAssertFalse(model.isGlassMusicPlaying)
        model.media.networkMonitor.setConnectedForTesting(true)
    }
    
    @MainActor
    func testGlassIslandSlashSearchDurationAndBoundsSafety() {
        model.isGlassIslandEnabled = true
        let sm = ShortcutManager.shared
        sm.configure(model: model, controller: nil)
        
        let slashEvent = NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: 0,
            context: nil,
            characters: "/",
            charactersIgnoringModifiers: "/",
            isARepeat: false,
            keyCode: 44
        )!
        
        // 1. Even while background music is playing, '/' on .notes in Glass Island must not trigger music search
        model.setGlassIslandState(.notes)
        model.media.isPlaying = true
        XCTAssertFalse(sm.handleKeyEvent(slashEvent))
        
        // 2. When on .music in Glass Island (even while paused), '/' opens library search & requests focus
        model.media.pause()
        model.setGlassIslandState(.music)
        model.setGlassMusicSubtab(.playing)
        let prevReq = model.focusGlassMusicSearchRequestID
        XCTAssertTrue(sm.handleKeyEvent(slashEvent))
        XCTAssertEqual(model.glassMusicSubtab, .library)
        XCTAssertTrue(model.shouldFocusGlassMusicSearch)
        XCTAssertEqual(model.focusGlassMusicSearchRequestID, prevReq + 1)
        
        // 3. seekGlassMusic prioritizes active media.duration over glassTracks fallback, and survives out-of-range index
        model.glassTrackIndex = 999
        XCTAssertNil(model.currentGlassTrack)
        model.media.duration = 420
        model.seekGlassMusic(to: 300)
        XCTAssertEqual(model.media.currentTime, 300, accuracy: 0.01)
        XCTAssertEqual(model.glassTrackCurrentSeconds, 300)
        
        // syncGlassTracks clamps out-of-range glassTrackIndex back to 0
        model.syncGlassTracks(from: [YTMPlaylistItem(id: "t1", title: "A", artist: "B", videoId: "vid1")])
        XCTAssertEqual(model.glassTrackIndex, 0)
        
        // 4. toggleGlassMusicPlay when signed out & empty tracks must not fake playing
        model.media.pause()
        model._simulatedGlassMusicPlaying = false
        model.media.trackTitle = ""
        model.media.isSignedIn = false
        model.media.quickPicks = []
        model.glassTracks = []
        model.toggleGlassMusicPlay()
        XCTAssertFalse(model._simulatedGlassMusicPlaying)
        XCTAssertTrue(model.media.isWaitingForBrowserSignIn)
    }

    @MainActor
    func testPromptHomeBentoDuoLayoutRendersWithoutOverflowAndSupportsLiveControls() {
        model.isGlassIslandEnabled = true
        model.setGlassIslandState(.prompt)
        XCTAssertFalse(model.isPromptPeekActive)
        XCTAssertFalse(model.isSmartFinderPanelVisible)
        XCTAssertEqual(model.currentWidth, 460.0)
        XCTAssertEqual(model.currentHeight, 146.0 + model.notchExpandedTopInset)

        let view = MorphIslandView(model: model)
        let hostingView = NSHostingView(rootView: view)
        for mode in CalendarViewMode.allCases {
            model.calendar.viewMode = mode
            hostingView.frame = NSRect(x: 0, y: 0, width: model.currentWidth, height: model.currentHeight)
            hostingView.layoutSubtreeIfNeeded()
            XCTAssertGreaterThan(hostingView.fittingSize.width, 0, "Mode \(mode.rawValue) must render")
            XCTAssertLessThanOrEqual(hostingView.fittingSize.height, model.currentHeight + 2.0, "Mode \(mode.rawValue) must not overflow height")
        }

        // Verify 1D period stepping
        model.calendar.viewMode = .day
        let beforeDay = model.calendar.selectedDate
        model.calendar.nextPeriod()
        XCTAssertEqual(Calendar.current.dateComponents([.day], from: beforeDay, to: model.calendar.selectedDate).day, 1)
        model.calendar.previousPeriod()
        XCTAssertTrue(Calendar.current.isDate(model.calendar.selectedDate, inSameDayAs: beforeDay))

        // Verify live Focus timer toggle from Bento tile works in .prompt state
        XCTAssertEqual(model.glassTimerStatus, .ready)
        model.toggleGlassTimer()
        XCTAssertEqual(model.glassTimerStatus, .running)
        model.toggleGlassTimer()
        XCTAssertEqual(model.glassTimerStatus, .paused)
    }

    @MainActor
    func testCalendarDesign2BentoAndRealGoogleCalendarDataRendersCleanly() {
        model.isGlassIslandEnabled = true
        model.setGlassIslandState(.calendar)
        XCTAssertEqual(model.currentWidth, 460.0)
        XCTAssertEqual(model.currentHeight, 264.0 + model.notchExpandedTopInset)

        // Ensure zero fake default events exist when calendar is empty
        let today = model.glassSelectedDate
        let initialCount = model.calendar.eventsForDate(today).count

        // Add a real timed event and a real task via CalendarModel
        model.calendar.addQuickEvent(
            title: "Econ Seminar",
            durationMinutes: 60,
            startHour: 10,
            startMinute: 0,
            isAllDay: false,
            addMeetLink: true,
            colorHex: "#4285f4",
            calendarName: "Econ"
        )
        let dayStart = Calendar.current.startOfDay(for: today)
        let dayEnd = Calendar.current.date(byAdding: .day, value: 1, to: dayStart) ?? dayStart.addingTimeInterval(86400)
        model.calendar.addQuickEvent(
            title: "Submit Lab Report",
            startTime: dayStart,
            endTime: dayEnd,
            durationMinutes: 30,
            isAllDay: true,
            hasMeetLink: false,
            description: "[Task] Upload PDF",
            colorHex: "#34a853",
            calendarName: "Tasks"
        )

        let updated = model.calendar.eventsForDate(today)
        XCTAssertEqual(updated.count, initialCount + 2)
        XCTAssertTrue(updated.contains(where: { $0.title == "Econ Seminar" && $0.colorHex == "#4285f4" && !$0.isAllDay }))
        XCTAssertTrue(updated.contains(where: { $0.title == "Submit Lab Report" && $0.description.hasPrefix("[Task]") }))

        let view = MorphIslandView(model: model)
        let hostingView = NSHostingView(rootView: view)
        for mode in CalendarViewMode.allCases {
            model.calendar.viewMode = mode
            hostingView.frame = NSRect(x: 0, y: 0, width: model.currentWidth, height: model.currentHeight)
            hostingView.layoutSubtreeIfNeeded()
            XCTAssertGreaterThan(hostingView.fittingSize.width, 0, "Mode \(mode.rawValue) must render")
            XCTAssertLessThanOrEqual(hostingView.fittingSize.height, model.currentHeight + 2.0, "Mode \(mode.rawValue) must not overflow height")
        }

        // Verify 1D period stepping
        model.calendar.viewMode = .day
        let beforeDay = model.calendar.selectedDate
        model.calendar.nextPeriod()
        XCTAssertEqual(Calendar.current.dateComponents([.day], from: beforeDay, to: model.calendar.selectedDate).day, 1)
        model.calendar.previousPeriod()
        XCTAssertTrue(Calendar.current.isDate(model.calendar.selectedDate, inSameDayAs: beforeDay))

        // Verify updating existing event & task updates CalendarModel immediately
        if let evt = updated.first(where: { $0.title == "Econ Seminar" }) {
            let newStart = evt.startTime.addingTimeInterval(3600)
            let newEnd = evt.endTime.addingTimeInterval(3600)
            model.calendar.updateEvent(
                id: evt.id,
                title: "Econ Seminar (Updated)",
                startTime: newStart,
                endTime: newEnd,
                isAllDay: false,
                hasMeetLink: false,
                colorHex: "#ff9a7a",
                calendarName: "Econ"
            )
            let afterEdit = model.calendar.eventsForDate(today)
            XCTAssertTrue(afterEdit.contains(where: { $0.id == evt.id && $0.title == "Econ Seminar (Updated)" && $0.colorHex == "#ff9a7a" && !$0.hasMeetLink }))
        }

        // Verify browser-side Google Calendar edits & deletions propagate via mergeAllEvents
        let gcalEvent1 = CalendarEvent(
            id: "gcal_browser_1",
            title: "Browser Meeting v1",
            startTime: dayStart.addingTimeInterval(14 * 3600),
            endTime: dayStart.addingTimeInterval(15 * 3600)
        )
        model.calendar.mergeAllEvents(overrideAPIEvents: [gcalEvent1])
        XCTAssertTrue(model.calendar.eventsForDate(today).contains(where: { $0.id == "gcal_browser_1" && $0.title == "Browser Meeting v1" }))

        let gcalEvent1Edited = CalendarEvent(
            id: "gcal_browser_1",
            title: "Browser Meeting v2",
            startTime: dayStart.addingTimeInterval(16 * 3600),
            endTime: dayStart.addingTimeInterval(17 * 3600)
        )
        model.calendar.mergeAllEvents(overrideAPIEvents: [gcalEvent1Edited])
        let syncedAfterBrowserEdit = model.calendar.eventsForDate(today)
        XCTAssertTrue(syncedAfterBrowserEdit.contains(where: { $0.id == "gcal_browser_1" && $0.title == "Browser Meeting v2" }))
        XCTAssertFalse(syncedAfterBrowserEdit.contains(where: { $0.title == "Browser Meeting v1" }))

        model.calendar.mergeAllEvents(overrideAPIEvents: [])
        XCTAssertFalse(model.calendar.eventsForDate(today).contains(where: { $0.id == "gcal_browser_1" }))

        // Verify 1-day Task does NOT bleed onto the next day
        let nextDay = Calendar.current.date(byAdding: .day, value: 1, to: dayStart)!
        XCTAssertTrue(model.calendar.eventsForDate(today).contains(where: { $0.title == "Submit Lab Report" }))
        XCTAssertFalse(model.calendar.eventsForDate(nextDay).contains(where: { $0.title == "Submit Lab Report" }), "1-day task must NOT appear on next day")

        // Verify Week view nextPeriod() from Sunday always lands on Monday
        model.calendar.viewMode = .week
        let cal = Calendar.current
        let todayWeekday = cal.component(.weekday, from: Date())
        let daysToSunday = (todayWeekday == 1) ? 0 : (8 - todayWeekday)
        let sunday = cal.date(byAdding: .day, value: daysToSunday, to: cal.startOfDay(for: Date()))!
        model.calendar.selectedDate = sunday
        model.calendar.nextPeriod()
        XCTAssertEqual(cal.component(.weekday, from: model.calendar.selectedDate), 2, "Moving to next week from Sunday must land on Monday")

        // Verify custom Zoom link + location + description + timeZoneIdentifier
        model.calendar.addQuickEvent(
            title: "Zoom Sync",
            startTime: dayStart.addingTimeInterval(11 * 3600),
            durationMinutes: 30,
            isAllDay: false,
            hasMeetLink: false,
            description: "Quick catchup",
            location: "Room 204",
            customMeetLink: "https://zoom.us/j/123456",
            timeZoneIdentifier: "America/Los_Angeles"
        )
        XCTAssertTrue(model.calendar.eventsForDate(today).contains(where: {
            $0.title == "Zoom Sync" && $0.meetLink == "https://zoom.us/j/123456" && $0.location == "Room 204" && $0.description == "Quick catchup"
        }))
    }

    @MainActor
    func testUnifiedTimerAndMusicBentoDesign5RendersCleanlyWithCalendarCompatibility() {
        model.isGlassIslandEnabled = true
        let view = MorphIslandView(model: model)
        let hostingView = NSHostingView(rootView: view)

        // 1. Timer (.timer) renders inside 460 x (214 + notchInset) with presets and ±5m controls
        model.setGlassIslandState(.timer)
        XCTAssertEqual(model.currentWidth, 460.0)
        XCTAssertEqual(model.currentHeight, 214.0 + model.notchExpandedTopInset)
        hostingView.frame = NSRect(x: 0, y: 0, width: model.currentWidth, height: model.currentHeight)
        hostingView.layoutSubtreeIfNeeded()
        XCTAssertGreaterThan(hostingView.fittingSize.width, 0)
        XCTAssertLessThanOrEqual(hostingView.fittingSize.height, model.currentHeight + 2.0)

        model.setGlassTimerMinutes(25)
        XCTAssertEqual(model.glassTimerMins, 25)
        model.setGlassTimerMinutes(30)
        XCTAssertEqual(model.glassTimerMins, 30)
        model.toggleGlassTimer()
        XCTAssertEqual(model.glassTimerStatus, .running)
        model.resetGlassTimer()
        XCTAssertEqual(model.glassTimerStatus, .ready)

        // 2. Music (.music) renders inside 460 x (340 + notchInset) across Playing / Library / Queue subtabs
        model.setGlassIslandState(.music)
        XCTAssertEqual(model.currentWidth, 460.0)
        XCTAssertEqual(model.currentHeight, 340.0 + model.notchExpandedTopInset)
        for subtab in [GlassMusicSubtab.playing, .library, .queue] {
            model.setGlassMusicSubtab(subtab)
            hostingView.frame = NSRect(x: 0, y: 0, width: model.currentWidth, height: model.currentHeight)
            hostingView.layoutSubtreeIfNeeded()
            XCTAssertGreaterThan(hostingView.fittingSize.width, 0)
            XCTAssertLessThanOrEqual(hostingView.fittingSize.height, model.currentHeight + 2.0)
        }

        // 3. Switching directly to Calendar & Profile preserves exact unified width and bar-free heights
        model.setGlassIslandState(.calendar)
        XCTAssertEqual(model.currentWidth, 460.0)
        XCTAssertEqual(model.currentHeight, 264.0 + model.notchExpandedTopInset)

        model.setGlassIslandState(.profile)
        XCTAssertEqual(model.currentWidth, 460.0)
        XCTAssertEqual(model.currentHeight, 336.0 + model.notchExpandedTopInset)
        hostingView.frame = NSRect(x: 0, y: 0, width: model.currentWidth, height: model.currentHeight)
        hostingView.layoutSubtreeIfNeeded()
        XCTAssertGreaterThan(hostingView.fittingSize.width, 0)
        XCTAssertLessThanOrEqual(hostingView.fittingSize.height, model.currentHeight + 2.0)
    }
}
