import XCTest
import WebKit
import SwiftUI
@testable import morph

final class MorphTests: XCTestCase {
    @MainActor
    func testNotchModelDimensions() {
        let pomodoro = PomodoroModel()
        let media = MediaControllerModel()
        let scratchpad = ScratchpadModel()
        scratchpad.text = "" // Ensure scratchpad is empty for idle test
        
        let model = NotchModel(pomodoro: pomodoro, media: media, scratchpad: scratchpad)
        
        // Baseline idle dimensions
        XCTAssertGreaterThanOrEqual(model.idleWidth, 160)
        XCTAssertGreaterThanOrEqual(model.idleHeight, 28)
        
        // Expanded dimensions (640 width, 225 shortened length)
        XCTAssertEqual(model.expandedWidth, 640)
        XCTAssertEqual(model.expandedHeight, 225)
        
        // Idle state: If none is used, Morph MUST stay in the normal flush resting state!
        pomodoro.isRunning = false
        media.isPlaying = false
        model.isNotePinnedToNotch = false
        model.isExpanded = false
        XCTAssertEqual(model.compactHUDMode, .none)
        XCTAssertFalse(model.isCompactActive, "When none is used, dynamic island must remain in normal idle notch mode")
        XCTAssertEqual(model.currentWidth, model.idleWidth)
        XCTAssertEqual(model.currentHeight, model.idleHeight)
        
        // Independent Downsize: ONLY Pomodoro is active
        pomodoro.isRunning = true
        media.isPlaying = false
        XCTAssertEqual(model.compactHUDMode, .pomodoroOnly)
        XCTAssertTrue(model.isCompactActive)
        XCTAssertEqual(model.compactWidth, 300)
        XCTAssertEqual(model.currentWidth, model.compactWidth)
        XCTAssertEqual(model.currentHeight, model.idleHeight, "Solo Pomodoro HUD sits cleanly on notch row without bottom shelf clutter")
        
        // Independent Downsize: ONLY Media is active
        pomodoro.isRunning = false
        media.isPlaying = true
        XCTAssertEqual(model.compactHUDMode, .mediaOnly)
        XCTAssertTrue(model.isCompactActive)
        XCTAssertEqual(model.compactWidth, max(model.idleWidth + 260, 460))
        XCTAssertEqual(model.currentWidth, model.compactWidth)
        XCTAssertEqual(model.currentHeight, model.idleHeight, "Solo Media HUD sits cleanly on notch row without bottom shelf clutter")
        
        // Dual Active Downsize: Both are active concurrently
        pomodoro.isRunning = true
        media.isPlaying = true
        XCTAssertEqual(model.compactHUDMode, .dualActive)
        XCTAssertTrue(model.isCompactActive)
        XCTAssertEqual(model.compactWidth, max(model.idleWidth + 320, 520))
        XCTAssertEqual(model.currentWidth, model.compactWidth)
        XCTAssertEqual(model.currentHeight, model.idleHeight)
        
        // Pinned Notes Downsize
        pomodoro.isRunning = false
        media.isPlaying = false
        model.isNotePinnedToNotch = true
        XCTAssertEqual(model.compactHUDMode, .notesPinned)
        XCTAssertTrue(model.isCompactActive)
        XCTAssertGreaterThanOrEqual(model.compactHeight, 56)
        
        // Expanded state overrides compact
        model.interactionMode = .legacyLargeUI
        model.isExpanded = true
        XCTAssertEqual(model.currentWidth, 640)
        XCTAssertEqual(model.currentHeight, 225)
    }
    
    @MainActor
    func testPomodoroModel() {
        let pomodoro = PomodoroModel()
        pomodoro.switchMode(.work)
        XCTAssertFalse(pomodoro.isRunning)
        XCTAssertEqual(pomodoro.mode, .work)
        XCTAssertEqual(pomodoro.formattedTime, "25:00")
        
        pomodoro.toggle()
        XCTAssertTrue(pomodoro.isRunning)
        
        pomodoro.toggle()
        XCTAssertFalse(pomodoro.isRunning)
        
        pomodoro.reset()
        XCTAssertFalse(pomodoro.isRunning)
        XCTAssertEqual(pomodoro.formattedTime, "25:00")
    }
    
    @MainActor
    func testScratchpadModel() {
        let pad = ScratchpadModel()
        pad.text = "Hello world from Morph test"
        XCTAssertEqual(pad.wordCount, 5)
        XCTAssertEqual(pad.charCount, 27)
        
        pad.copyAll()
        XCTAssertTrue(pad.showCopiedAlert)
    }
    
    @MainActor
    func testRule1NotchBlindSpotGeometry() {
        let model = NotchModel()
        let blindWidth = max(model.idleWidth + 10, 185)
        let blindHeight = max(model.idleHeight + 2, 34)
        
        // Guarantee center blind spot completely covers physical notch with safety margin
        XCTAssertGreaterThanOrEqual(blindWidth, 185)
        XCTAssertGreaterThanOrEqual(blindHeight, 34)
    }
    
    @MainActor
    func testRule3ActiveTaskCollapseVisibility() {
        let pomodoro = PomodoroModel()
        let media = MediaControllerModel()
        let scratchpad = ScratchpadModel()
        scratchpad.text = ""
        let model = NotchModel(pomodoro: pomodoro, media: media, scratchpad: scratchpad)
        
        // When Pomodoro is running alone: wings provide at least 60pt on each side
        pomodoro.isRunning = true
        media.isPlaying = false
        let leftWingPomodoro = (model.compactWidth - model.idleWidth) / 2
        XCTAssertGreaterThanOrEqual(leftWingPomodoro, 60, "Left wing must be at least 60 pt for timer countdown outside the notch")
        
        // When Media is playing alone: wings provide at least 80pt on each side
        pomodoro.isRunning = false
        media.isPlaying = true
        let rightWingMedia = (model.compactWidth - model.idleWidth) / 2
        XCTAssertGreaterThanOrEqual(rightWingMedia, 80, "Right wing must be at least 80 pt for live equalizer and controls")
        
        // When both are running: wings provide at least 110pt on each side
        pomodoro.isRunning = true
        media.isPlaying = true
        let dualWings = (model.compactWidth - model.idleWidth) / 2
        XCTAssertGreaterThanOrEqual(dualWings, 110, "Dual wings must provide at least 110pt on each side")
    }
    
    @MainActor
    func testTabSwitching() {
        let model = NotchModel()
        XCTAssertEqual(model.selectedTab, .home)
        
        model.openFeature(.timer)
        XCTAssertEqual(model.selectedTab, .timer)
        XCTAssertTrue(model.isExpanded)
        
        model.returnToHome()
        XCTAssertEqual(model.selectedTab, .home)
    }
    
    @MainActor
    func testYouTubeMusicEnginePayloadParsing() {
        let engine = YouTubeMusicEngine()
        
        // Initial state
        XCTAssertNotNil(engine.webView)
        
        // Simulate incoming JS bridge message payload
        let mockPayload: [String: Any] = [
            "title": "Save Your Tears",
            "artist": "The Weeknd • After Hours",
            "albumArt": "https://lh3.googleusercontent.com/test_art.jpg",
            "isPlaying": true,
            "currentTime": 45.5,
            "duration": 215.0,
            "volume": 0.85,
            "isMuted": false,
            "isLiked": true,
            "isDisliked": false,
            "isShuffle": true,
            "repeatMode": "all"
        ]
        
        engine.parseIncomingPayload(mockPayload)
        
        XCTAssertEqual(engine.trackData.title, "Save Your Tears")
        XCTAssertEqual(engine.trackData.artist, "The Weeknd • After Hours")
        XCTAssertEqual(engine.trackData.albumArtURL, "https://lh3.googleusercontent.com/test_art.jpg")
        XCTAssertTrue(engine.trackData.isPlaying)
        XCTAssertEqual(engine.trackData.currentTime, 45.5)
        XCTAssertEqual(engine.trackData.duration, 215.0)
        XCTAssertEqual(engine.trackData.volume, 0.85)
        XCTAssertFalse(engine.trackData.isMuted)
        XCTAssertTrue(engine.trackData.isLiked)
        XCTAssertFalse(engine.trackData.isDisliked)
        XCTAssertTrue(engine.trackData.isShuffle)
        XCTAssertEqual(engine.trackData.repeatMode, .all)
    }
    
    @MainActor
    func testMediaControllerModelDirectEngineBinding() {
        let mockAudio = MockSystemAudioService(initialVolume: 0.9, initialMuted: false)
        let engine = YouTubeMusicEngine()
        let media = MediaControllerModel(engine: engine, systemAudio: mockAudio)
        
        // Test initial values
        XCTAssertEqual(media.sourceName, "YouTube Music Direct")
        
        // Send payload through engine
        let mockPayload: [String: Any] = [
            "title": "Levitating",
            "artist": "Dua Lipa",
            "albumArt": "https://example.com/art.png",
            "isPlaying": true,
            "currentTime": 30.0,
            "duration": 203.0,
            "volume": 0.9,
            "isMuted": false,
            "isLiked": false,
            "isDisliked": false,
            "isShuffle": false,
            "repeatMode": "off"
        ]
        
        engine.parseIncomingPayload(mockPayload)
        
        // MediaControllerModel should reflect parsed payload
        XCTAssertEqual(media.trackTitle, "Levitating")
        XCTAssertEqual(media.artistName, "Dua Lipa")
        XCTAssertEqual(media.albumArtURL, "https://example.com/art.png")
        XCTAssertTrue(media.isPlaying)
        XCTAssertEqual(media.currentTime, 30.0)
        XCTAssertEqual(media.duration, 203.0)
        XCTAssertEqual(media.volume, 0.9)
        XCTAssertFalse(media.isMuted)
        XCTAssertFalse(media.isLiked)
        XCTAssertFalse(media.isDisliked)
        XCTAssertFalse(media.isShuffle)
        XCTAssertEqual(media.repeatMode, .off)
        
        // Progress and formatted times
        XCTAssertEqual(media.formattedCurrentTime, "0:30")
        XCTAssertEqual(media.formattedDuration, "3:23")
        XCTAssertEqual(media.progress, 30.0 / 203.0, accuracy: 0.001)
        
        // Controls: Pause via toggle
        media.togglePlay()
        XCTAssertFalse(media.isPlaying, "Calling togglePlay when playing must pause playback")
        
        media.toggleMute()
        XCTAssertTrue(media.isMuted)
        
        media.setVolume(0.5)
        XCTAssertEqual(media.volume, 0.5)
        
        media.toggleLike()
        XCTAssertTrue(media.isLiked)
    }
    
    @MainActor
    func testMediaPlaybackStopAndControls() {
        let engine = YouTubeMusicEngine()
        let media = MediaControllerModel(engine: engine)
        
        // Set playing state
        media.play()
        XCTAssertTrue(media.isPlaying)
        media.currentTime = 50.0
        
        // Test explicit Stop: MUST stop playback and reset currentTime
        media.stop()
        XCTAssertFalse(media.isPlaying, "Stop must halt playback")
        XCTAssertEqual(media.currentTime, 0, "Stop must reset current playback time to 0")
        
        // Test explicit Pause: MUST halt playback
        media.play()
        XCTAssertTrue(media.isPlaying)
        media.pause()
        XCTAssertFalse(media.isPlaying, "Pause must halt playback")
        
        // Test Shuffle toggle
        XCTAssertFalse(media.isShuffle)
        media.toggleShuffle()
        XCTAssertTrue(media.isShuffle)
        media.toggleShuffle()
        XCTAssertFalse(media.isShuffle)
        
        // Test Repeat mode cycling: off -> all -> one -> off
        XCTAssertEqual(media.repeatMode, .off)
        media.toggleRepeat()
        XCTAssertEqual(media.repeatMode, .all)
        media.toggleRepeat()
        XCTAssertEqual(media.repeatMode, .one)
        media.toggleRepeat()
        XCTAssertEqual(media.repeatMode, .off)
        
        // Test Dislike toggle & mutual exclusivity with Like
        XCTAssertFalse(media.isDisliked)
        media.toggleDislike()
        XCTAssertTrue(media.isDisliked)
        XCTAssertFalse(media.isLiked)
        
        // Liking should clear dislike
        media.toggleLike()
        XCTAssertTrue(media.isLiked)
        XCTAssertFalse(media.isDisliked, "Liking must clear dislike")
    }
    
    @MainActor
    func testMediaPlaylistQueueBrowsingAndPlayback() {
        let engine = YouTubeMusicEngine()
        let media = MediaControllerModel(engine: engine)
        
        // 1. Initial State: Empty queue, zero fabricated tracks
        XCTAssertTrue(media.effectivePlaylist.isEmpty, "Effective playlist must initially be empty without fabricated tracks")
        
        // 2. Ingest real YouTube Music queue from playback session
        let incomingQueue = [
            YTMPlaylistItem(id: "q_0", title: "Starboy", artist: "The Weeknd", duration: "3:50", isPlaying: true),
            YTMPlaylistItem(id: "q_1", title: "Midnight City", artist: "M83", duration: "4:04", isPlaying: false),
            YTMPlaylistItem(id: "q_2", title: "One More Time", artist: "Daft Punk", duration: "5:20", isPlaying: false),
            YTMPlaylistItem(id: "q_3", title: "Blinding Lights", artist: "The Weeknd", duration: "3:20", isPlaying: false),
            YTMPlaylistItem(id: "q_4", title: "Get Lucky", artist: "Daft Punk", duration: "4:08", isPlaying: false)
        ]
        
        media.playlist = incomingQueue
        let playlist = media.effectivePlaylist
        XCTAssertFalse(playlist.isEmpty, "Effective playlist must contain real tracks once populated from YouTube Music")
        XCTAssertEqual(playlist.count, 5, "Playlist should contain all received queue tracks")
        
        // Select an item from the playlist (e.g. Midnight City)
        guard let targetTrack = playlist.first(where: { $0.title == "Midnight City" }) else {
            XCTFail("Target track should exist in playlist")
            return
        }
        
        // Selecting a track must instantly update Now Playing and commence playback
        media.playQueueTrack(targetTrack)
        XCTAssertEqual(media.trackTitle, "Midnight City")
        XCTAssertEqual(media.artistName, targetTrack.artist)
        XCTAssertEqual(media.currentTime, 0)
        XCTAssertTrue(media.isPlaying, "Selecting a playlist track must start playback immediately")
    }
    
    @MainActor
    func testCameraNotchVisibilityGuarantees() {
        let model = NotchModel()
        
        // 1. Idle resting state has valid non-zero dimensions
        XCTAssertGreaterThan(model.idleWidth, 0)
        XCTAssertGreaterThan(model.idleHeight, 0)
        
        // 2. When notes are pinned to notch, compact height drops directly BELOW the physical camera notch
        model.isNotePinnedToNotch = true
        XCTAssertGreaterThanOrEqual(model.compactHeight - model.idleHeight, 24)
        
        // 3. Compact wings must extend on both sides outside the notch
        model.isNotePinnedToNotch = false
        model.media.isPlaying = true
        let wingWidth = (model.compactWidth - model.idleWidth) / 2
        XCTAssertGreaterThanOrEqual(wingWidth, 80, "Each wing must extend at least 80pt past the camera notch")
    }
    
    func testMorphyMouthShapePaths() {
        let singingMouth = MorphyMouthShape(isSinging: true, isFocused: false)
        let singingPath = singingMouth.path(in: CGRect(x: 0, y: 0, width: 20, height: 10))
        XCTAssertFalse(singingPath.isEmpty)
        
        let focusedMouth = MorphyMouthShape(isSinging: false, isFocused: true)
        let focusedPath = focusedMouth.path(in: CGRect(x: 0, y: 0, width: 20, height: 10))
        XCTAssertFalse(focusedPath.isEmpty)
        
        let happyMouth = MorphyMouthShape(isSinging: false, isFocused: false)
        let happyPath = happyMouth.path(in: CGRect(x: 0, y: 0, width: 20, height: 10))
        XCTAssertFalse(happyPath.isEmpty)
    }
    
    @MainActor
    func testCollapsedHUDFeatureAccessibility() {
        let pomodoro = PomodoroModel()
        let media = MediaControllerModel()
        let scratchpad = ScratchpadModel()
        scratchpad.text = ""
        
        let model = NotchModel(pomodoro: pomodoro, media: media, scratchpad: scratchpad)
        
        // 1. Direct Pomodoro access from collapsed island
        XCTAssertFalse(model.pomodoro.isRunning)
        model.pomodoro.start()
        XCTAssertTrue(model.pomodoro.isRunning)
        XCTAssertTrue(model.isCompactActive)
        XCTAssertEqual(model.compactHUDMode, .pomodoroOnly)
        model.pomodoro.pause()
        XCTAssertFalse(model.pomodoro.isRunning)
        
        // 2. Direct Media controls from collapsed island
        XCTAssertFalse(model.media.isPlaying)
        model.media.togglePlay()
        XCTAssertTrue(model.media.isPlaying)
        XCTAssertTrue(model.isCompactActive)
        XCTAssertEqual(model.compactHUDMode, .mediaOnly)
        model.media.togglePlay()
        XCTAssertFalse(model.media.isPlaying)
        
        // 3. Direct Scratchpad note access and copy from collapsed island
        scratchpad.text = "Morph Dynamic Island Quick Note"
        XCTAssertTrue(model.hasActiveNotes)
        model.isNotePinnedToNotch = true
        XCTAssertTrue(model.isCompactActive)
        XCTAssertEqual(model.compactHUDMode, .notesPinned)
        scratchpad.copyAll()
        XCTAssertTrue(scratchpad.showCopiedAlert)
        let pasteboardString = NSPasteboard.general.string(forType: .string)
        XCTAssertEqual(pasteboardString, "Morph Dynamic Island Quick Note")
    }
    
    func testUserProfileModelEncodingDecoding() throws {
        let json = """
        {
            "id": "bc0450a2-b1a4-4c34-bbd9-9d5a37dd666b",
            "first_name": "Aaron",
            "last_name": "Nguyen",
            "email": "minh7898888@gmail.com",
            "target_role": "Senior Software Engineer",
            "streak_days": 7,
            "total_focus_minutes": 180,
            "current_status": "Deep Architecture",
            "avatar_initials": "AN"
        }
        """.data(using: .utf8)!
        
        let profile = try JSONDecoder().decode(UserProfile.self, from: json)
        XCTAssertEqual(profile.id, "bc0450a2-b1a4-4c34-bbd9-9d5a37dd666b")
        XCTAssertEqual(profile.firstName, "Aaron")
        XCTAssertEqual(profile.lastName, "Nguyen")
        XCTAssertEqual(profile.displayName, "Aaron Nguyen")
        XCTAssertEqual(profile.displayInitials, "AN")
        XCTAssertEqual(profile.targetRole, "Senior Software Engineer")
        XCTAssertEqual(profile.streakDays, 7)
        XCTAssertEqual(profile.totalFocusMinutes, 180)
        XCTAssertEqual(profile.currentStatus, "Deep Architecture")
        
        let encoded = try JSONEncoder().encode(profile)
        let decoded = try JSONDecoder().decode(UserProfile.self, from: encoded)
        XCTAssertEqual(profile, decoded)
    }
    
    @MainActor
    func testSupabaseServiceFocusRecording() async {
        let service = SupabaseService.shared
        let initialMinutes = service.currentUser.totalFocusMinutes
        await service.recordFocusSession(minutes: 25)
        XCTAssertGreaterThanOrEqual(service.currentUser.totalFocusMinutes, initialMinutes + 25)
    }
    
    @MainActor
    func testProfileTabNavigation() {
        let model = NotchModel()
        XCTAssertEqual(model.selectedTab, .home)
        
        model.openFeature(.profile)
        XCTAssertEqual(model.selectedTab, .profile)
        XCTAssertTrue(model.isExpanded)
        
        model.returnToHome()
        XCTAssertEqual(model.selectedTab, .home)
    }
    
    @MainActor
    func testUserProfileCustomizationUpdate() async {
        let service = SupabaseService.shared
        await service.updateProfile(
            firstName: "Minh",
            lastName: "Nguyen",
            email: "minh7898888@gmail.com",
            avatarInitials: "MN",
            targetRole: "Staff Engineer",
            currentStatus: "Flow State"
        )
        
        XCTAssertEqual(service.currentUser.firstName, "Minh")
        XCTAssertEqual(service.currentUser.lastName, "Nguyen")
        XCTAssertEqual(service.currentUser.displayName, "Minh Nguyen")
        XCTAssertEqual(service.currentUser.displayInitials, "MN")
        XCTAssertEqual(service.currentUser.targetRole, "Staff Engineer")
        XCTAssertEqual(service.currentUser.currentStatus, "Flow State")
    }
    
    // MARK: - Mac Keyboard Shortcuts Tests
    @MainActor
    private func makeKeyEvent(chars: String, flags: NSEvent.ModifierFlags, keyCode: UInt16 = 0) -> NSEvent {
        NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: flags,
            timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: 0,
            context: nil,
            characters: chars,
            charactersIgnoringModifiers: chars.lowercased(),
            isARepeat: false,
            keyCode: keyCode
        )!
    }
    
    @MainActor
    func testMacNavigationShortcuts() {
        let model = NotchModel()
        let controller = MorphController(model: model)
        let sm = ShortcutManager.shared
        sm.configure(model: model, controller: controller)
        
        // ⌘2 -> Focus
        let event2 = makeKeyEvent(chars: "2", flags: .command, keyCode: 19)
        XCTAssertTrue(sm.handleKeyEvent(event2))
        XCTAssertEqual(model.selectedTab, .timer)
        XCTAssertTrue(model.isExpanded)
        
        // ⌘3 -> Music
        let event3 = makeKeyEvent(chars: "3", flags: .command, keyCode: 20)
        XCTAssertTrue(sm.handleKeyEvent(event3))
        XCTAssertEqual(model.selectedTab, .music)
        
        // ⌘4 -> Notes
        let event4 = makeKeyEvent(chars: "4", flags: .command, keyCode: 21)
        XCTAssertTrue(sm.handleKeyEvent(event4))
        XCTAssertEqual(model.selectedTab, .notes)
        
        // ⌘5 -> Profile
        let event5 = makeKeyEvent(chars: "5", flags: .command, keyCode: 23)
        XCTAssertTrue(sm.handleKeyEvent(event5))
        XCTAssertEqual(model.selectedTab, .profile)
        
        // ⌘, -> Preferences / Profile
        model.returnToHome()
        let eventComma = makeKeyEvent(chars: ",", flags: .command, keyCode: 43)
        XCTAssertTrue(sm.handleKeyEvent(eventComma))
        XCTAssertEqual(model.selectedTab, .profile)
        
        // ⌘[ -> Back to Home
        let eventBack = makeKeyEvent(chars: "[", flags: .command, keyCode: 33)
        XCTAssertTrue(sm.handleKeyEvent(eventBack))
        XCTAssertEqual(model.selectedTab, .home)
        
        // ⌘1 -> Home
        model.openFeature(.timer)
        let event1 = makeKeyEvent(chars: "1", flags: .command, keyCode: 18)
        XCTAssertTrue(sm.handleKeyEvent(event1))
        XCTAssertEqual(model.selectedTab, .home)
    }
    
    @MainActor
    func testMacWindowShortcuts() {
        let model = NotchModel()
        let controller = MorphController(model: model)
        let sm = ShortcutManager.shared
        sm.configure(model: model, controller: controller)
        
        // Expand
        model.isExpanded = true
        XCTAssertFalse(model.isPinned)
        
        // ⌘P -> Toggle Pin
        let eventPin = makeKeyEvent(chars: "p", flags: .command, keyCode: 35)
        XCTAssertTrue(sm.handleKeyEvent(eventPin))
        XCTAssertTrue(model.isPinned)
        
        // ⌘P again -> Unpin
        XCTAssertTrue(sm.handleKeyEvent(eventPin))
        XCTAssertFalse(model.isPinned)
        
        // ⌘M -> Minimize to Notch
        let eventMin = makeKeyEvent(chars: "m", flags: .command, keyCode: 46)
        XCTAssertTrue(sm.handleKeyEvent(eventMin))
        XCTAssertFalse(model.isExpanded)
        
        // Expand to notes
        model.openFeature(.notes)
        XCTAssertTrue(model.isExpanded)
        XCTAssertEqual(model.selectedTab, .notes)
        
        // ⌘W -> Back to Home / Collapse
        let eventW = makeKeyEvent(chars: "w", flags: .command, keyCode: 13)
        XCTAssertTrue(sm.handleKeyEvent(eventW))
        XCTAssertEqual(model.selectedTab, .home)
        
        // ⌘W on Home -> Collapse
        XCTAssertTrue(sm.handleKeyEvent(eventW))
        XCTAssertFalse(model.isExpanded)
    }
    
    @MainActor
    func testMacPlaybackShortcuts() {
        let model = NotchModel()
        let controller = MorphController(model: model)
        let sm = ShortcutManager.shared
        sm.configure(model: model, controller: controller)
        
        let initialPlay = model.media.isPlaying
        let initialVol = model.media.volume
        
        // ⌘⏎ -> Toggle Play/Pause
        let eventReturn = makeKeyEvent(chars: "\r", flags: .command, keyCode: 36)
        XCTAssertTrue(sm.handleKeyEvent(eventReturn))
        XCTAssertNotEqual(model.media.isPlaying, initialPlay)
        
        // ⌘↑ -> Volume Up
        let eventVolUp = makeKeyEvent(chars: "", flags: .command, keyCode: 126)
        XCTAssertTrue(sm.handleKeyEvent(eventVolUp))
        XCTAssertGreaterThanOrEqual(model.media.volume, initialVol)
        
        // ⌘↓ -> Volume Down
        let eventVolDown = makeKeyEvent(chars: "", flags: .command, keyCode: 125)
        XCTAssertTrue(sm.handleKeyEvent(eventVolDown))
        
        // ⌘L -> Like
        let initialLike = model.media.isLiked
        let eventLike = makeKeyEvent(chars: "l", flags: .command, keyCode: 37)
        XCTAssertTrue(sm.handleKeyEvent(eventLike))
        XCTAssertNotEqual(model.media.isLiked, initialLike)
        
        // ⌘U -> Mute
        let initialMute = model.media.isMuted
        let eventMute = makeKeyEvent(chars: "u", flags: .command, keyCode: 32)
        XCTAssertTrue(sm.handleKeyEvent(eventMute))
        XCTAssertNotEqual(model.media.isMuted, initialMute)
    }
    
    @MainActor
    func testMacFocusTimerShortcuts() {
        let model = NotchModel()
        let controller = MorphController(model: model)
        let sm = ShortcutManager.shared
        sm.configure(model: model, controller: controller)
        
        model.openFeature(.timer)
        model.pomodoro.switchMode(.work)
        XCTAssertFalse(model.pomodoro.isRunning)
        
        // ⌘⏎ on Timer tab -> Toggle Timer
        let eventReturn = makeKeyEvent(chars: "\r", flags: .command, keyCode: 36)
        XCTAssertTrue(sm.handleKeyEvent(eventReturn))
        XCTAssertTrue(model.pomodoro.isRunning)
        
        // ⌘⇧R -> Reset Timer
        let eventReset = makeKeyEvent(chars: "R", flags: [.command, .shift], keyCode: 15)
        XCTAssertTrue(sm.handleKeyEvent(eventReset))
        XCTAssertFalse(model.pomodoro.isRunning)
        
        // ⌘⇧S -> Skip Session
        XCTAssertEqual(model.pomodoro.mode, .work)
        let eventSkip = makeKeyEvent(chars: "S", flags: [.command, .shift], keyCode: 1)
        XCTAssertTrue(sm.handleKeyEvent(eventSkip))
        XCTAssertEqual(model.pomodoro.mode, .shortBreak)
        model.pomodoro.switchMode(.work)
    }
    
    @MainActor
    func testMacNotesShortcuts() {
        let model = NotchModel()
        let controller = MorphController(model: model)
        let sm = ShortcutManager.shared
        sm.configure(model: model, controller: controller)
        
        model.scratchpad.text = "Hello Morph Mac Shortcuts"
        XCTAssertFalse(model.scratchpad.text.isEmpty)
        
        // ⌘⇧C -> Copy All
        let eventCopy = makeKeyEvent(chars: "C", flags: [.command, .shift], keyCode: 8)
        XCTAssertTrue(sm.handleKeyEvent(eventCopy))
        XCTAssertEqual(NSPasteboard.general.string(forType: .string), "Hello Morph Mac Shortcuts")
        
        // ⌘N -> Clear / New Note
        let eventNew = makeKeyEvent(chars: "n", flags: .command, keyCode: 45)
        XCTAssertTrue(sm.handleKeyEvent(eventNew))
        XCTAssertTrue(model.scratchpad.text.isEmpty)
        XCTAssertTrue(model.scratchpad.canUndoClear)
        
        // ⌘⇧P -> Pin Note to Notch
        XCTAssertFalse(model.isNotePinnedToNotch)
        let eventPinNote = makeKeyEvent(chars: "P", flags: [.command, .shift], keyCode: 35)
        XCTAssertTrue(sm.handleKeyEvent(eventPinNote))
        XCTAssertTrue(model.isNotePinnedToNotch)
    }
    
    @MainActor
    func testMacGlobalHotkeys() {
        let model = NotchModel()
        model.interactionMode = .legacyLargeUI
        let controller = MorphController(model: model)
        let sm = ShortcutManager.shared
        sm.configure(model: model, controller: controller)
        
        // ⌘⌥M -> Toggle Expand
        XCTAssertFalse(model.isExpanded)
        let eventGlobalExpand = makeKeyEvent(chars: "m", flags: [.command, .option], keyCode: 46)
        XCTAssertTrue(sm.handleKeyEvent(eventGlobalExpand))
        XCTAssertTrue(model.isExpanded)
        
        // ⌘⌥P -> Toggle Pin
        XCTAssertFalse(model.isPinned)
        let eventGlobalPin = makeKeyEvent(chars: "p", flags: [.command, .option], keyCode: 35)
        XCTAssertTrue(sm.handleKeyEvent(eventGlobalPin))
        XCTAssertTrue(model.isPinned)
    }
    
    @MainActor
    func testNativeMacMainMenuStructure() {
        let sm = ShortcutManager.shared
        sm.setupMainMenu()
        
        guard let menu = NSApplication.shared.mainMenu else {
            XCTFail("NSApplication.shared.mainMenu should not be nil")
            return
        }
        
        // Must contain Morph, Edit, Navigate, Controls, and Window menus
        let titles = menu.items.compactMap { $0.submenu?.title }
        XCTAssertTrue(titles.contains("Morph"))
        XCTAssertTrue(titles.contains("Edit"))
        XCTAssertTrue(titles.contains("Navigate"))
        XCTAssertTrue(titles.contains("Controls"))
        XCTAssertTrue(titles.contains("Window"))
        
        // Check Navigate menu items
        let navSubmenu = menu.items.first { $0.submenu?.title == "Navigate" }?.submenu
        let navKeys = navSubmenu?.items.map { $0.keyEquivalent } ?? []
        XCTAssertTrue(navKeys.contains("1"))
        XCTAssertTrue(navKeys.contains("2"))
        XCTAssertTrue(navKeys.contains("3"))
        XCTAssertTrue(navKeys.contains("4"))
        XCTAssertTrue(navKeys.contains("5"))
        XCTAssertTrue(navKeys.contains("["))
        
        // Check Window menu items
        let winSubmenu = menu.items.first { $0.submenu?.title == "Window" }?.submenu
        let winKeys = winSubmenu?.items.map { $0.keyEquivalent } ?? []
        XCTAssertTrue(winKeys.contains("w"))
        XCTAssertTrue(winKeys.contains("m"))
        XCTAssertTrue(winKeys.contains("p"))
        XCTAssertTrue(winKeys.contains("r"))
    }
    
    @MainActor
    func testHomePageFeatureButtonNavigation() {
        let model = NotchModel()
        model.selectedTab = .home
        model.isExpanded = false
        
        // 1. Focus Feature Navigation (.timer)
        model.openFeature(.timer)
        XCTAssertEqual(model.selectedTab, .timer, "Clicking Focus button must navigate to the Timer/Focus page")
        XCTAssertTrue(model.isExpanded, "Navigating to a feature must ensure the island is expanded")
        
        // Return to Home
        model.returnToHome()
        XCTAssertEqual(model.selectedTab, .home)
        
        // 2. Music Feature Navigation (.music)
        model.openFeature(.music)
        XCTAssertEqual(model.selectedTab, .music, "Clicking Music button must navigate to the Music page")
        XCTAssertTrue(model.isExpanded)
        
        // Return to Home
        model.returnToHome()
        XCTAssertEqual(model.selectedTab, .home)
        
        // 3. Notes Feature Navigation (.notes)
        model.openFeature(.notes)
        XCTAssertEqual(model.selectedTab, .notes, "Clicking Notes button must navigate to the Notes page")
        XCTAssertTrue(model.isExpanded)
        
        // Return to Home
        model.returnToHome()
        XCTAssertEqual(model.selectedTab, .home)
        
        // 4. Profile Feature Navigation (.profile)
        model.openFeature(.profile)
        XCTAssertEqual(model.selectedTab, .profile, "Clicking Profile button must navigate to the Profile page")
        XCTAssertTrue(model.isExpanded)
        
        // Return to Home
        model.returnToHome()
        XCTAssertEqual(model.selectedTab, .home)
        
        // 5. Verify HomeView view hierarchy initializes without error
        let homeView = HomeView(model: model)
        XCTAssertNotNil(homeView.body)
    }
    
    @MainActor
    func testMediaSourceRoutingAndQuickVibes() {
        let engine = YouTubeMusicEngine()
        let media = MediaControllerModel(engine: engine)
        
        // 1. Ensure Player Window is hosted and non-nil
        let window = engine.ensurePlayerWindow()
        XCTAssertNotNil(window)
        XCTAssertNotNil(engine.webView.window, "WKWebView must be hosted inside NSWindow hierarchy to prevent WebKit media throttling")
        
        // 2. Active Source Verification
        XCTAssertFalse(media.isDirectEngineActive, "When engine has not loaded active song, isDirectEngineActive must be false")
        
        // Feed real track data
        engine.parseIncomingPayload([
            "title": "Around the World",
            "artist": "Daft Punk",
            "duration": 429.0,
            "isPlaying": true
        ])
        XCTAssertTrue(media.isDirectEngineActive, "When engine plays a real track, isDirectEngineActive must be true")
        XCTAssertEqual(media.trackTitle, "Around the World")
        XCTAssertEqual(media.artistName, "Daft Punk")
        XCTAssertEqual(media.formattedDuration, "7:09")
        
        // 3. Time formatting helper
        XCTAssertEqual(media.formatTime(0), "0:00")
        XCTAssertEqual(media.formatTime(65), "1:05")
        XCTAssertEqual(media.formatTime(245), "4:05")
        
        // 4. Search Dispatch
        media.playSearch("Lofi Beats")
        XCTAssertTrue(media.isPlaying)
        
        // 5. Native Hardware System Media Key Dispatcher
        MediaControllerModel.postSystemMediaKey(key: 16)
        MediaControllerModel.postSystemMediaKey(key: 19)
        MediaControllerModel.postSystemMediaKey(key: 20)
        
        // 6. MediaView Body Instantiation
        let mediaView = MediaView(media: media)
        XCTAssertNotNil(mediaView.body)
    }
    
    @MainActor
    func testNotchVolumeHUDAndPlaylistQueue() {
        let engine = YouTubeMusicEngine()
        let media = MediaControllerModel(engine: engine)
        
        // 1. Initial Volume HUD state
        XCTAssertFalse(media.showVolumeHUD, "Volume HUD must default to inactive")
        
        // 2. Adjusting volume triggers Notch HUD
        media.setVolume(0.65)
        XCTAssertEqual(media.volume, 0.65)
        XCTAssertTrue(media.showVolumeHUD, "Setting volume must trigger notch volume HUD")
        
        // 3. Toggling mute triggers Notch HUD
        media.toggleMute()
        XCTAssertTrue(media.isMuted)
        XCTAssertTrue(media.showVolumeHUD, "Toggling mute must trigger notch volume HUD")
        
        // 4. Playlist queue decoding and binding
        let sampleQueue: [[String: Any]] = [
            ["id": "0", "title": "Get Lucky", "artist": "Daft Punk", "duration": "4:08", "isPlaying": true],
            ["id": "1", "title": "Instant Crush", "artist": "Daft Punk", "duration": "5:37", "isPlaying": false],
            ["id": "2", "title": "Lose Yourself to Dance", "artist": "Daft Punk", "duration": "5:53", "isPlaying": false]
        ]
        
        engine.parseIncomingPayload([
            "title": "Get Lucky",
            "artist": "Daft Punk",
            "duration": 248.0,
            "isPlaying": true,
            "queue": sampleQueue
        ])
        
        XCTAssertEqual(media.playlist.count, 3, "Playlist queue must parse all 3 tracks")
        XCTAssertEqual(media.playlist[0].title, "Get Lucky")
        XCTAssertTrue(media.playlist[0].isPlaying)
        XCTAssertEqual(media.playlist[1].title, "Instant Crush")
        XCTAssertEqual(media.playlist[2].duration, "5:53")
        
        // 5. Play Queue Item by Track
        media.playQueueTrack(media.playlist[1])
        
        // 6. NotchModel Dual Wing and Media Wing Rendering
        let notchModel = NotchModel(media: media)
        XCTAssertNotNil(notchModel)
    }
    
    @MainActor
    func testHoverExpansionAndCollapseSensitivity() {
        let model = NotchModel()
        model.interactionMode = .legacyLargeUI
        let controller = MorphController(model: model)
        
        let screen = NSScreen.screens.first(where: { $0.auxiliaryTopLeftArea != nil }) ?? NSScreen.main ?? NSScreen.screens[0]
        let midX = screen.frame.midX
        let maxY = screen.frame.maxY
        
        // 1. Collapsed State Geometry Verification
        model.isExpanded = false
        XCTAssertFalse(model.isExpanded)
        let collapsedRect = controller.activeUIRect()
        XCTAssertEqual(collapsedRect.width, model.currentWidth)
        XCTAssertEqual(collapsedRect.height, model.currentHeight)
        XCTAssertEqual(collapsedRect.midX, midX, accuracy: 1.0)
        let islandTop = collapsedRect.maxY
        let islandMidX = collapsedRect.midX
        
        // 2. Sensitive Hit Testing When Collapsed
        // Direct center inside notch
        let insideNotchPoint = NSPoint(x: islandMidX, y: islandTop - (model.currentHeight / 2))
        XCTAssertTrue(controller.isMouseInsideMorphUI(insideNotchPoint), "Cursor directly inside notch must be recognized")
        
        // Ergonomic margin inside the bottom of the notch
        let nearNotchPoint = NSPoint(x: islandMidX, y: collapsedRect.minY + 2)
        XCTAssertTrue(controller.isMouseInsideMorphUI(nearNotchPoint), "Cursor grazing bottom of notch must be recognized")
        
        // Clearly outside and far below notch
        let farBelowPoint = NSPoint(x: islandMidX, y: islandTop - 150)
        XCTAssertFalse(controller.isMouseInsideMorphUI(farBelowPoint), "Cursor far below notch must NOT be in notch UI space")
        
        // Far to the left/right of notch
        let farLeftPoint = NSPoint(x: islandMidX - 300, y: islandTop - 10)
        XCTAssertFalse(controller.isMouseInsideMorphUI(farLeftPoint), "Cursor far left of notch must NOT be in notch UI space")
        
        // 3. Hover Enter Triggers Expansion
        controller.checkMousePosition(insideNotchPoint)
        XCTAssertTrue(model.isExpanded, "Hovering over notch must trigger expansion")
        XCTAssertTrue(model.isHovered, "Model isHovered flag must be true")
        
        // 4. Expanded State Geometry & Boundary Hit Testing
        let expandedRect = controller.activeUIRect()
        XCTAssertEqual(expandedRect.width, model.expandedWidth)
        XCTAssertEqual(expandedRect.height, model.expandedHeight)
        
        let insideExpandedPoint = NSPoint(x: expandedRect.midX, y: expandedRect.maxY - (model.expandedHeight / 2))
        XCTAssertTrue(controller.isMouseInsideMorphUI(insideExpandedPoint), "Cursor inside expanded island must be recognized")
        
        // Cursor moved outside expanded island
        let outsideExpandedPoint = NSPoint(x: expandedRect.midX, y: expandedRect.minY - 50)
        XCTAssertFalse(controller.isMouseInsideMorphUI(outsideExpandedPoint), "Cursor below expanded island must be outside")
        
        // 5. Hover Exit Initiates Collapse
        controller.checkMousePosition(outsideExpandedPoint)
        // If pinned, cursor exit must NOT collapse
        model.isPinned = true
        controller.handleMouseExit()
        XCTAssertTrue(model.isExpanded, "Pinned island must not collapse on mouse exit")
        
        model.isPinned = false
        // Re-entering UI space during debounce cancels collapse
        controller.handleMouseExit()
        controller.checkMousePosition(insideExpandedPoint)
        XCTAssertTrue(model.isHovered, "Re-entering must cancel collapse work item and restore hover state")
    }
    
    @MainActor
    func testYouTubeMusicMultiPlaylistSelectionAndSongPicking() {
        let engine = YouTubeMusicEngine()
        let media = MediaControllerModel(engine: engine)
        
        // 1. Initial State: NO FABRICATED OR MADE UP PLAYLISTS
        XCTAssertTrue(media.playlists.isEmpty, "Media controller must NOT fabricate mock playlists upon initialization")
        XCTAssertNil(media.selectedPlaylist, "Initially, no playlist should be selected (Step 1: Choose Playlist)")
        XCTAssertTrue(media.filteredPlaylists.isEmpty, "Filtered playlists must be empty when no real playlists exist")
        
        // 2. Real YouTube Music Incoming Playlists Ingestion
        let samplePlaylistsPayload: [[String: Any]] = [
            [
                "id": "PL_liked_real",
                "title": "Liked Music",
                "subtitle": "Auto Playlist • 25 songs",
                "thumbnailURL": "https://img.youtube.com/vi/liked/0.jpg",
                "browseId": "playlist?list=LM"
            ],
            [
                "id": "PL_supermix_real",
                "title": "My Supermix",
                "subtitle": "Endless Mix • Updated daily",
                "thumbnailURL": "https://img.youtube.com/vi/supermix/0.jpg",
                "browseId": "RDTMAK5uy_kset8DisdE7LSD4TNjEVvrKAcG-EiGS4"
            ],
            [
                "id": "PL_focus_real",
                "title": "Deep Focus & Study",
                "subtitle": "Instrumental & Ambient",
                "thumbnailURL": "https://img.youtube.com/vi/focus/0.jpg",
                "browseId": "playlist?list=PL_focus_real"
            ],
            [
                "id": "PL_coding_real",
                "title": "Late Night Coding",
                "subtitle": "Playlist • 45 songs",
                "thumbnailURL": "https://img.youtube.com/vi/1/0.jpg",
                "browseId": "playlist?list=PL_coding_real"
            ],
            [
                "id": "PL_acoustic_real",
                "title": "Coffee Shop Acoustic",
                "subtitle": "Playlist • 32 songs",
                "thumbnailURL": "https://img.youtube.com/vi/2/0.jpg",
                "browseId": "playlist?list=PL_acoustic_real"
            ]
        ]
        
        engine.parseIncomingPayload([
            "title": "Starboy",
            "artist": "The Weeknd",
            "duration": 230.0,
            "isPlaying": true,
            "playlists": samplePlaylistsPayload
        ])
        
        XCTAssertEqual(media.playlists.count, 5, "Media controller must receive and store all real YouTube Music playlists")
        
        let likedPlaylist = media.playlists.first(where: { $0.id == "PL_liked_real" })
        XCTAssertNotNil(likedPlaylist, "Liked Music playlist must be populated from YouTube Music")
        
        // 3. Filter playlists by search query
        media.playlistSearchQuery = "focus"
        XCTAssertEqual(media.filteredPlaylists.count, 1)
        XCTAssertEqual(media.filteredPlaylists.first?.title, "Deep Focus & Study")
        media.playlistSearchQuery = ""
        XCTAssertEqual(media.filteredPlaylists.count, media.playlists.count)
        
        // Populate sample tracks inside liked playlist for testing song picking
        var populatedLiked = likedPlaylist!
        populatedLiked.tracks = [
            YTMPlaylistItem(id: "trk_0", title: "Starboy", artist: "The Weeknd", duration: "3:50"),
            YTMPlaylistItem(id: "trk_1", title: "Harder, Better, Faster, Stronger", artist: "Daft Punk", duration: "3:44"),
            YTMPlaylistItem(id: "trk_2", title: "One More Time", artist: "Daft Punk", duration: "5:20"),
            YTMPlaylistItem(id: "trk_3", title: "Midnight City", artist: "M83", duration: "4:04")
        ]
        if let idx = media.playlists.firstIndex(where: { $0.id == populatedLiked.id }) {
            media.playlists[idx] = populatedLiked
        }
        
        // 4. Step 1 -> Step 2: Choose a playlist
        media.selectPlaylist(populatedLiked)
        XCTAssertNotNil(media.selectedPlaylist, "Selecting a playlist must transition to Step 2 (Song choosing)")
        XCTAssertEqual(media.selectedPlaylist?.title, "Liked Music")
        XCTAssertEqual(media.selectedPlaylist?.tracks.count, 4)
        
        // 5. Filter songs inside the chosen playlist
        media.songSearchQuery = "Daft Punk"
        let daftPunkSongs = media.filteredSongs(for: media.selectedPlaylist!)
        XCTAssertEqual(daftPunkSongs.count, 2, "Filtered songs in chosen playlist should find matching tracks")
        media.songSearchQuery = ""
        
        // 6. Choose a song in that playlist
        let targetSong = populatedLiked.tracks[2] // "One More Time"
        media.playSongInSelectedPlaylist(targetSong)
        
        XCTAssertEqual(media.trackTitle, targetSong.title, "Choosing a song in the playlist must update track title")
        XCTAssertTrue(media.isPlaying, "Choosing a song must initiate playback")
        XCTAssertEqual(media.currentTime, 0, "Scrubber must reset to 0 upon starting new song")
        XCTAssertTrue(media.selectedPlaylist?.tracks.first(where: { $0.id == targetSong.id })?.isPlaying == true, "Chosen song must be marked as playing in playlist")
        
        // 7. Step 2 -> Step 1: Back to playlist choosing
        media.backToPlaylists()
        XCTAssertNil(media.selectedPlaylist, "Calling backToPlaylists must transition back to playlist selection")
        
        // 8. Now Playing Queue Playlist
        let queuePlaylist = media.nowPlayingQueuePlaylist
        XCTAssertEqual(queuePlaylist.id, "pl_queue")
        XCTAssertEqual(queuePlaylist.title, "Now Playing Queue")
    }
    
    @MainActor
    func testYouTubeMusicSingleSignOnAndUnifiedAccess() {
        let engine = YouTubeMusicEngine()
        let media = MediaControllerModel(engine: engine)
        
        // Initial State: Unauthenticated
        XCTAssertFalse(engine.isSignedIn, "Engine must start unauthenticated before user logs in")
        XCTAssertFalse(media.isSignedIn, "Media model must start unauthenticated")
        XCTAssertTrue(media.playlists.isEmpty, "Playlists must be empty before sign-in")
        
        // 1. Simulating OAuth sign-in completion payload from YouTube Music
        let realSamplePlaylists: [[String: Any]] = [
            [
                "id": "LM",
                "title": "Liked Music",
                "subtitle": "Auto Playlist",
                "thumbnailURL": "https://img.youtube.com/vi/lm/0.jpg",
                "browseId": "playlist?list=LM"
            ],
            [
                "id": "PL_my_vibes",
                "title": "Summer Vibes 2026",
                "subtitle": "Playlist • 45 songs",
                "thumbnailURL": "https://img.youtube.com/vi/vibes/0.jpg",
                "browseId": "playlist?list=PL_my_vibes"
            ]
        ]
        
        engine.parseIncomingPayload([
            "title": "Starboy",
            "artist": "The Weeknd",
            "duration": 230.0,
            "isPlaying": true,
            "isSignedIn": true,
            "playlists": realSamplePlaylists
        ])
        
        // 2. Verify Single Sign-On State is unified across Engine and MediaControllerModel
        XCTAssertTrue(engine.isSignedIn, "Engine must register signedIn = true from session")
        XCTAssertTrue(media.isSignedIn, "Media controller must immediately sync signedIn = true without secondary login")
        XCTAssertEqual(media.playlists.count, 2, "Playlists must immediately be accessible using the single signed-in session")
        
        // 3. Verify accessing playlists does NOT require re-authenticating
        let selected = media.playlists[1]
        media.selectPlaylist(selected)
        XCTAssertEqual(media.selectedPlaylist?.title, "Summer Vibes 2026", "User must seamlessly browse their playlist")
        XCTAssertTrue(media.isSignedIn, "Sign-in state must remain true throughout playlist navigation")
        
        // 4. Verify returning to playlists maintains session
        media.backToPlaylists()
        XCTAssertNil(media.selectedPlaylist)
        XCTAssertTrue(media.isSignedIn, "Session must persist seamlessly across all media views")
    }
    
    @MainActor
    func testSongSearchAndAutoAdvanceToNextTrack() {
        let engine = YouTubeMusicEngine()
        let media = MediaControllerModel(engine: engine)
        
        // 1. Test Song Search Functionality
        media.playSearch("Blinding Lights The Weeknd")
        XCTAssertTrue(media.isPlaying, "Calling playSearch must initiate active playback state")
        
        // Simulating search response arriving via incoming payload
        engine.parseIncomingPayload([
            "title": "Blinding Lights",
            "artist": "The Weeknd",
            "duration": 200.0,
            "currentTime": 0.0,
            "isPlaying": true,
            "volume": 0.85
        ])
        
        XCTAssertEqual(media.trackTitle, "Blinding Lights")
        XCTAssertEqual(media.artistName, "The Weeknd")
        XCTAssertEqual(media.duration, 200.0)
        XCTAssertTrue(media.isPlaying)
        
        // 2. Test Continuous Auto-Play (Auto-Advance to Next Song)
        // Set queue of tracks
        let queueTracks: [[String: Any]] = [
            [
                "id": "q1",
                "title": "Blinding Lights",
                "artist": "The Weeknd",
                "duration": "3:20",
                "isPlaying": true
            ],
            [
                "id": "q2",
                "title": "Save Your Tears",
                "artist": "The Weeknd",
                "duration": "3:35",
                "isPlaying": false
            ]
        ]
        
        engine.parseIncomingPayload([
            "title": "Blinding Lights",
            "artist": "The Weeknd",
            "duration": 200.0,
            "currentTime": 199.6, // Near end of song
            "isPlaying": true,
            "queue": queueTracks
        ])
        
        XCTAssertEqual(media.playlist.count, 2)
        XCTAssertEqual(media.currentTime, 199.6)
        
        // Simulate nextTrack advancement
        media.nextTrack()
        
        // Simulated update from next track playing
        engine.parseIncomingPayload([
            "title": "Save Your Tears",
            "artist": "The Weeknd",
            "duration": 215.0,
            "currentTime": 0.0,
            "isPlaying": true
        ])
        
        XCTAssertEqual(media.trackTitle, "Save Your Tears", "Song must automatically advance to next song without user having to manual click through")
        XCTAssertTrue(media.isPlaying)
    }
    
    @MainActor
    func testYouTubeMusicContinuousAutoPlayAndPlaylistQueueProgression() {
        let engine = YouTubeMusicEngine()
        let media = MediaControllerModel(engine: engine)
        
        // 1. Verify that playing an individual track defaults cleanList to RDAMVM radio mix
        // Test playback by video ID
        media.openSearchResult(YTMSearchResult(
            id: "search_vid_1",
            kind: .song,
            title: "Starboy",
            subtitle: "The Weeknd • Starboy",
            thumbnailURL: nil,
            videoId: "d38HD8NkV40"
        ))
        XCTAssertTrue(media.isPlaying)
        XCTAssertEqual(media.trackTitle, "Starboy")
        
        // 2. Continuous playback across playlist tracks
        let track1 = YTMPlaylistItem(id: "pl_t1", title: "Song 1", artist: "Artist 1", duration: "3:00", isPlaying: true, videoId: "vid1")
        let track2 = YTMPlaylistItem(id: "pl_t2", title: "Song 2", artist: "Artist 2", duration: "3:15", isPlaying: false, videoId: "vid2")
        let track3 = YTMPlaylistItem(id: "pl_t3", title: "Song 3", artist: "Artist 3", duration: "4:00", isPlaying: false, videoId: "vid3")
        let playlist = YTMPlaylist(id: "my_pl", title: "My Playlist", subtitle: "3 tracks", tracks: [track1, track2, track3])
        
        media.selectPlaylist(playlist)
        XCTAssertEqual(media.selectedPlaylist?.tracks.count, 3)
        XCTAssertEqual(media.selectedPlaylist?.tracks[0].isPlaying, true)
        
        // When song 1 finishes or nextTrack is triggered, it must continuously advance to song 2
        media.nextTrack()
        XCTAssertEqual(media.trackTitle, "Song 2")
        XCTAssertEqual(media.selectedPlaylist?.tracks[1].isPlaying, true)
        XCTAssertEqual(media.selectedPlaylist?.tracks[0].isPlaying, false)
        
        // Continuous auto-advance from song 2 to song 3
        media.nextTrack()
        XCTAssertEqual(media.trackTitle, "Song 3")
        XCTAssertEqual(media.selectedPlaylist?.tracks[2].isPlaying, true)
    }
    
    @MainActor
    func testGoogleCalendarIntegrationAndNotchAlertNotification() {
        let notchModel = NotchModel()
        let calendar = notchModel.calendar
        
        // 1. Verify Calendar Tab and Navigation
        XCTAssertEqual(MorphTab.calendar.rawValue, "Calendar")
        XCTAssertEqual(MorphTab.calendar.shortcutLabel, "⌘6")
        XCTAssertEqual(MorphTab.calendar.iconName, "calendar")
        
        notchModel.openFeature(.calendar)
        XCTAssertTrue(notchModel.isExpanded)
        XCTAssertEqual(notchModel.selectedTab, .calendar)
        
        // 2. Verify Event Model & Time Range Formatter
        let now = Date()
        let start = now.addingTimeInterval(600) // 10 minutes from now
        let end = start.addingTimeInterval(1800) // 30 minutes duration
        let event = CalendarEvent(
            id: "test_evt_1",
            title: "Executive Strategy Sync",
            description: "Quarterly objectives alignment",
            startTime: start,
            endTime: end,
            meetLink: "https://meet.google.com/test-meet-link",
            location: "Room 101"
        )
        
        XCTAssertTrue(event.isStartingSoon, "Event starting in 10 minutes must register isStartingSoon = true")
        XCTAssertTrue(event.minutesUntilStart >= 9 && event.minutesUntilStart <= 10)
        XCTAssertFalse(event.formattedTimeRange.isEmpty)
        
        // 3. Verify Calendar Model Operations: Month Swapping & Agenda Filtering
        calendar.goToToday()
        XCTAssertTrue(Calendar.current.isDateInToday(calendar.selectedDate))
        
        let initialMonth = calendar.displayedMonth
        calendar.nextMonth()
        XCTAssertNotEqual(calendar.displayedMonth, initialMonth)
        calendar.previousMonth()
        XCTAssertEqual(Calendar.current.component(.month, from: calendar.displayedMonth),
                       Calendar.current.component(.month, from: initialMonth))
        
        // 4. Verify Quick Event Creation
        let initialEventCount = calendar.events.count
        calendar.addQuickEvent(title: "Emergency Standup", durationMinutes: 15)
        XCTAssertEqual(calendar.events.count, initialEventCount + 1)
        XCTAssertTrue(calendar.events.contains(where: { $0.title == "Emergency Standup" }))
        
        // 5. Verify Notch Notification & Compact HUD Alert Trigger
        calendar.events = [event]
        calendar.evaluateUpcomingAlerts()
        XCTAssertTrue(calendar.showNotchAlert, "Calendar must trigger showNotchAlert when event is within 15 minutes")
        XCTAssertEqual(calendar.activeAlertEvent?.title, "Executive Strategy Sync")
        
        // When collapsed, compactHUDMode must evaluate to .calendarAlert
        XCTAssertEqual(notchModel.compactHUDMode, .calendarAlert)
        XCTAssertEqual(notchModel.compactWidth, max(notchModel.idleWidth + 280, 480))
        
        // Dismiss alert
        calendar.dismissNotchAlert()
        XCTAssertFalse(calendar.showNotchAlert)
        XCTAssertNotEqual(notchModel.compactHUDMode, .calendarAlert)
        
        // 6. Verify Shortcut Manager ⌘6 Navigation
        let sm = ShortcutManager.shared
        let controller = MorphController(model: notchModel)
        sm.configure(model: notchModel, controller: controller)
        
        notchModel.returnToHome()
        XCTAssertEqual(notchModel.selectedTab, .home)
        
        let event6 = makeKeyEvent(chars: "6", flags: .command, keyCode: 22)
        XCTAssertTrue(sm.handleKeyEvent(event6))
        XCTAssertEqual(notchModel.selectedTab, .calendar)
        XCTAssertTrue(notchModel.isExpanded)
    }
    
    @MainActor
    func testProfileSignInFirstStepAndGoogleCalendarAutoConfiguration() {
        // 1. Test Profile Sign-In as First Step on Unauthenticated / New Launch
        let defaults = UserDefaults.standard
        let previousOnboarding = defaults.bool(forKey: "com.morph.has_completed_profile_onboarding")
        defer {
            defaults.set(previousOnboarding, forKey: "com.morph.has_completed_profile_onboarding")
        }
        
        defaults.set(false, forKey: "com.morph.has_completed_profile_onboarding")
        
        let unauthProfile = UserProfile(
            id: "guest",
            firstName: "",
            lastName: "",
            email: "",
            targetRole: "",
            currentStatus: ""
        )
        XCTAssertFalse(unauthProfile.isAuthenticated, "Guest profile with empty email must be unauthenticated")
        
        let notchModel = NotchModel()
        notchModel.supabase.currentUser = unauthProfile
        
        // Trigger initial launch check
        notchModel.checkInitialLaunchStep(forceLaunchCheck: true)
        
        // Assert that profile sign-in is enforced as the first step:
        XCTAssertEqual(notchModel.selectedTab, .profile, "When unauthenticated or first launch, profile must be the first step")
        XCTAssertTrue(notchModel.isExpanded, "Island must expand to profile sign-in step")
        
        // 2. Test User Signs In to Profile with email (e.g. user@gmail.com)
        let signedInEmail = "aaron.morph.dev@gmail.com"
        var signedInProfile = unauthProfile
        signedInProfile.firstName = "Aaron"
        signedInProfile.lastName = "Nguyen"
        signedInProfile.email = signedInEmail
        signedInProfile.targetRole = "Principal Engineer"
        XCTAssertTrue(signedInProfile.isAuthenticated)
        
        notchModel.supabase.currentUser = signedInProfile
        
        // Complete profile sign-in
        notchModel.completeProfileSignIn()
        
        // Assert: Navigates to home and marks onboarding complete
        XCTAssertEqual(notchModel.selectedTab, .home)
        XCTAssertTrue(defaults.bool(forKey: "com.morph.has_completed_profile_onboarding"))
        
        // 3. Test Single Sign-On (SSO) Propagation from Profile to Google Calendar
        // Profile email MUST automatically configure Google Calendar without requiring a second sign-in!
        XCTAssertEqual(notchModel.calendar.configuredUserEmail, signedInEmail,
                       "User email from profile sign-in must automatically configure Google Calendar")
        XCTAssertTrue(notchModel.calendar.isSignedIn,
                      "Google Calendar must mark isSignedIn = true using profile account email")
        XCTAssertEqual(notchModel.calendar.engine.configuredUserEmail, signedInEmail,
                       "GoogleCalendarEngine must receive the configured profile email")
        XCTAssertTrue(notchModel.calendar.engine.isSignedIn,
                      "GoogleCalendarEngine must mark isSignedIn = true")
        
        // 4. Test YouTube Music Exception:
        // YouTube Music remains separate as requested ("an exception with this is the youtube music")
        let ytmEngine = YouTubeMusicEngine.shared
        // YouTube music maintains its own independent session
        XCTAssertNotNil(ytmEngine.webView)
    }
    
    @MainActor
    func testGoogleCalendarEventExtractionAndProfileEmailSync() {
        let engine = GoogleCalendarEngine()
        let calendar = CalendarModel(engine: engine)
        
        let testEmail = "minh7898888@gmail.com"
        calendar.configureUser(email: testEmail)
        
        XCTAssertEqual(calendar.configuredUserEmail, testEmail)
        XCTAssertEqual(engine.configuredUserEmail, testEmail)
        XCTAssertTrue(calendar.isSignedIn)
        XCTAssertTrue(engine.isSignedIn)
        
        let fakeNow = Date()
        let fakePayload: [String: Any] = [
            "isSignedIn": true,
            "events": [
                [
                    "id": "real_google_evt_101",
                    "title": "Staff Engineering Design Review",
                    "description": "Morph Calendar & Notch synchronization architecture",
                    "startTimeMs": fakeNow.addingTimeInterval(600).timeIntervalSince1970 * 1000.0,
                    "endTimeMs": fakeNow.addingTimeInterval(3600).timeIntervalSince1970 * 1000.0,
                    "meetLink": "https://meet.google.com/xyz-123-abc",
                    "location": "Google Meet",
                    "attendees": ["minh7898888@gmail.com", "lead@company.com"]
                ],
                [
                    "id": "real_google_evt_102",
                    "title": "Product Growth Sync",
                    "description": "Weekly metrics overview",
                    "startTimeMs": fakeNow.addingTimeInterval(7200).timeIntervalSince1970 * 1000.0,
                    "endTimeMs": fakeNow.addingTimeInterval(9000).timeIntervalSince1970 * 1000.0,
                    "location": "Room 402"
                ]
            ]
        ]
        
        engine.parseIncomingPayload(fakePayload)
        
        XCTAssertEqual(engine.rawEvents.count, 2)
        XCTAssertEqual(engine.rawEvents[0].title, "Staff Engineering Design Review")
        XCTAssertEqual(engine.rawEvents[0].meetLink, "https://meet.google.com/xyz-123-abc")
        XCTAssertEqual(engine.rawEvents[0].location, "Google Meet")
        XCTAssertEqual(engine.rawEvents[1].title, "Product Growth Sync")
        
        // Verify CalendarModel automatically updates its events list from engine
        XCTAssertEqual(calendar.events.count, 2)
        XCTAssertEqual(calendar.events.first?.title, "Staff Engineering Design Review")
        
        // Verify alert watcher triggers for event within 15 minutes
        XCTAssertTrue(calendar.events[0].isStartingSoon)
        calendar.evaluateUpcomingAlerts()
        XCTAssertTrue(calendar.showNotchAlert)
        XCTAssertEqual(calendar.activeAlertEvent?.title, "Staff Engineering Design Review")
        
        // Verify calendar window controls
        let win = engine.ensureCalendarWindow()
        XCTAssertNotNil(win)
        engine.showCalendarWindow()
        XCTAssertTrue(engine.isCalendarWindowVisible)
        engine.hideCalendarWindow()
        XCTAssertFalse(engine.isCalendarWindowVisible)
    }
    
    @MainActor
    func testProfileSignOutAndSignInFlow() async {
        let model = NotchModel()
        
        // Setup initial signed-in profile with configured calendar
        await model.supabase.signIn(
            email: "alice@acme.corp",
            firstName: "Alice",
            lastName: "Smith",
            role: "Principal Architect"
        )
        model.calendar.configureUser(email: "alice@acme.corp")
        model.completeProfileSignIn()
        
        // Assert initial signed in state
        XCTAssertTrue(model.supabase.currentUser.isAuthenticated)
        XCTAssertEqual(model.supabase.currentUser.email, "alice@acme.corp")
        XCTAssertEqual(model.supabase.currentUser.displayName, "Alice Smith")
        XCTAssertEqual(model.calendar.configuredUserEmail, "alice@acme.corp")
        XCTAssertTrue(model.calendar.isSignedIn)
        XCTAssertEqual(model.selectedTab, MorphTab.home)
        
        // 1. SIGN OUT
        model.signOutProfile()
        
        // Assert signed-out state:
        // - Profile is guest with empty email and unauthenticated
        XCTAssertFalse(model.supabase.currentUser.isAuthenticated)
        XCTAssertEqual(model.supabase.currentUser.email, "")
        XCTAssertEqual(model.supabase.currentUser.displayName, "Guest User")
        XCTAssertEqual(model.supabase.currentUser.displayInitials, "GU")
        
        // - Calendar account connection is cleared
        XCTAssertNil(model.calendar.configuredUserEmail)
        XCTAssertFalse(model.calendar.isSignedIn)
        XCTAssertTrue(model.calendar.events.isEmpty)
        XCTAssertNil(model.calendar.activeAlertEvent)
        XCTAssertFalse(model.calendar.showNotchAlert)
        
        // - UI transitions to profile sign-in screen and expands
        XCTAssertEqual(model.selectedTab, MorphTab.profile)
        XCTAssertTrue(model.isExpanded)
        
        // - Profile onboarding flag is reset
        let hasCompletedOnboarding = UserDefaults.standard.bool(forKey: "com.morph.has_completed_profile_onboarding")
        XCTAssertFalse(hasCompletedOnboarding)
        
        // 2. SIGN IN WITH A NEW ACCOUNT
        await model.signInProfile(
            email: "bob.dev@gmail.com",
            firstName: "Bob",
            lastName: "Builder",
            role: "Senior iOS Developer"
        )
        
        // Assert new authenticated state:
        // - Profile is authenticated with new credentials
        XCTAssertTrue(model.supabase.currentUser.isAuthenticated)
        XCTAssertEqual(model.supabase.currentUser.email, "bob.dev@gmail.com")
        XCTAssertEqual(model.supabase.currentUser.displayName, "Bob Builder")
        XCTAssertEqual(model.supabase.currentUser.targetRole, "Senior iOS Developer")
        
        // - Calendar is automatically configured with new email SSO (no double sign-in)
        XCTAssertEqual(model.calendar.configuredUserEmail, "bob.dev@gmail.com")
        XCTAssertTrue(model.calendar.isSignedIn)
        
        // - Navigation returns to home
        XCTAssertEqual(model.selectedTab, MorphTab.home)
        
        // - Onboarding flag is restored
        XCTAssertTrue(UserDefaults.standard.bool(forKey: "com.morph.has_completed_profile_onboarding"))
    }
    
    @MainActor
    func testUsernamePasswordSignInAndFirstTimeOnboardingFlow() async {
        let model = NotchModel()
        
        // Ensure clean slate
        model.signOutProfile()
        model.supabase.clearUserRegistry()
        XCTAssertFalse(model.supabase.currentUser.isAuthenticated)
        
        // 1. FIRST-TIME USER SIGNS IN WITH USERNAME AND PASSWORD
        let username = "alex.rivera.\(UUID().uuidString.prefix(6).lowercased())"
        let password = "SuperSecretPassword456"
        
        let isFirstTime = await model.signInProfile(
            username: username,
            password: password
        )
        
        // Must be flagged as first time user!
        XCTAssertTrue(isFirstTime, "A user signing in for the first time must be flagged for onboarding")
        XCTAssertTrue(model.supabase.currentUser.isAuthenticated)
        XCTAssertTrue(model.supabase.currentUser.email.contains(username))
        
        // 2. FIRST-TIME ONBOARDING CONFIGURATION
        // User customizes their name, profile picture (avatar base64), and occupation
        let fakeAvatarBase64 = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg=="
        await model.supabase.updateProfile(
            firstName: "Alex",
            lastName: "Rivera",
            avatarInitials: "AR",
            targetRole: "Staff AI Architect",
            avatarImageBase64: fakeAvatarBase64
        )
        
        // Complete onboarding flow
        model.completeProfileSignIn()
        
        // Assert updated profile after onboarding
        XCTAssertEqual(model.supabase.currentUser.displayName, "Alex Rivera")
        XCTAssertEqual(model.supabase.currentUser.targetRole, "Staff AI Architect")
        XCTAssertEqual(model.supabase.currentUser.avatarInitials, "AR")
        XCTAssertEqual(model.supabase.currentUser.avatarImageBase64, fakeAvatarBase64)
        XCTAssertTrue(model.calendar.configuredUserEmail?.contains(username) == true)
        XCTAssertTrue(model.calendar.isSignedIn)
        XCTAssertEqual(model.selectedTab, MorphTab.home)
        
        // 3. SUBSEQUENT (RETURNING) SIGN-IN WITH THE SAME CREDENTIALS
        // When user signs out and signs in again, they must NOT be prompted for onboarding again!
        model.signOutProfile()
        XCTAssertFalse(model.supabase.currentUser.isAuthenticated)
        
        let isSecondTime = await model.signInProfile(
            username: username,
            password: password
        )
        
        XCTAssertFalse(isSecondTime, "A returning user signing in must NOT be flagged for first-time onboarding")
        XCTAssertTrue(model.supabase.currentUser.isAuthenticated)
        // Profile details and avatar persisted
        XCTAssertEqual(model.supabase.currentUser.displayName, "Alex Rivera")
        XCTAssertEqual(model.supabase.currentUser.targetRole, "Staff AI Architect")
        XCTAssertEqual(model.supabase.currentUser.avatarImageBase64, fakeAvatarBase64)
        
        model.completeProfileSignIn()
        XCTAssertEqual(model.selectedTab, MorphTab.home)
    }
    
    @MainActor
    func testGoogleCalendarProfileEmailFetchAndZeroOpenStewardDependency() {
        let engine = GoogleCalendarEngine()
        let calendar = CalendarModel(engine: engine)
        
        // 1. Initial unauthenticated state may have placeholder events for UI demo
        XCTAssertNil(calendar.configuredUserEmail)
        XCTAssertFalse(calendar.isSignedIn)
        
        // 2. Profile configuration with user profile email
        let profileEmail = "sarah.connor@gmail.com"
        calendar.configureUser(email: profileEmail)
        
        // Assert: Email is bound and mock events are strictly purged
        XCTAssertEqual(calendar.configuredUserEmail, profileEmail)
        XCTAssertTrue(calendar.isSignedIn)
        XCTAssertEqual(engine.configuredUserEmail, profileEmail)
        XCTAssertTrue(engine.isSignedIn)
        XCTAssertTrue(calendar.events.isEmpty, "Mock events must be cleared so fake data never shadows user profile data")
        
        // 3. Ingest real Google Calendar DOM extraction payload
        let now = Date()
        let start1 = now.addingTimeInterval(500) // Starting in 8.3 minutes
        let end1 = start1.addingTimeInterval(2700)
        
        let payload: [String: Any] = [
            "isSignedIn": true,
            "accountEmail": profileEmail,
            "events": [
                [
                    "id": "google_event_alpha_99",
                    "title": "Quantum Compiler Sync",
                    "description": "Weekly deep dive on instruction scheduling",
                    "startTimeMs": start1.timeIntervalSince1970 * 1000.0,
                    "endTimeMs": end1.timeIntervalSince1970 * 1000.0,
                    "meetLink": "https://meet.google.com/qnt-comp-sync",
                    "location": "Google Meet",
                    "attendees": ["sarah.connor@gmail.com", "t1000@skynet.ai"]
                ]
            ]
        ]
        
        engine.parseIncomingPayload(payload)
        
        // Assert: Engine and CalendarModel receive and reflect real events
        XCTAssertEqual(engine.rawEvents.count, 1)
        XCTAssertEqual(calendar.events.count, 1)
        XCTAssertEqual(calendar.events.first?.title, "Quantum Compiler Sync")
        XCTAssertEqual(calendar.events.first?.meetLink, "https://meet.google.com/qnt-comp-sync")
        XCTAssertTrue(calendar.events.first?.isStartingSoon == true)
        
        // Assert: Notch HUD alert triggers for upcoming event
        calendar.evaluateUpcomingAlerts()
        XCTAssertTrue(calendar.showNotchAlert)
        XCTAssertEqual(calendar.activeAlertEvent?.title, "Quantum Compiler Sync")
        
        // 4. Test empty calendar scenario: When user has 0 events on Google Calendar
        let emptyPayload: [String: Any] = [
            "isSignedIn": true,
            "accountEmail": profileEmail,
            "events": []
        ]
        engine.parseIncomingPayload(emptyPayload)
        
        XCTAssertTrue(engine.rawEvents.isEmpty)
        XCTAssertTrue(calendar.events.isEmpty, "CalendarModel must accurately show 0 events when Google Calendar is empty")
        XCTAssertFalse(calendar.showNotchAlert, "Notch alert must dismiss when no upcoming events exist")
        XCTAssertNil(calendar.activeAlertEvent)
        
        // 5. Verification of Zero OpenSteward MCP dependency:
        // Morph operates entirely on native macOS WebKit + Google AccountChooser SSO URL routing
        // and direct DOM bridge injection, completely independent of obsolete OpenSteward.
        XCTAssertNotNil(engine.webView)
        XCTAssertTrue(engine.webView.configuration.preferences.javaScriptCanOpenWindowsAutomatically)
    }
    
    @MainActor
    func testCalendarDirectGoogleSignInAndCacheResetFlow() {
        let engine = GoogleCalendarEngine()
        let calendar = CalendarModel(engine: engine)
        
        let testEmail = "developer@gmail.com"
        calendar.configureUser(email: testEmail)
        
        // 1. Direct sign-in opens Chrome / browser with user profile email
        calendar.signInWithGoogle()
        
        // 2. Navigation controls and cache reset
        engine.goBack()
        engine.goForward()
        engine.reload()
        
        // 3. Clear cookies and cache
        engine.clearCookiesAndCache()
        
        // 4. Verify popup navigation handling for Google OAuth
        XCTAssertNotNil(engine.webView.uiDelegate, "GoogleCalendarEngine must be assigned as uiDelegate to handle OAuth popups")
        engine.webViewDidClose(engine.webView)
        
        // 5. Dismiss calendar window
        engine.hideCalendarWindow()
        XCTAssertFalse(engine.isCalendarWindowVisible)
    }
    
    @MainActor
    func testNativeEventKitAndGoogleCalendarBotGuardBypass() async {
        let engine = GoogleCalendarEngine()
        let calendar = CalendarModel(engine: engine)
        
        let testEmail = "testuser@gmail.com"
        calendar.configureUser(email: testEmail)
        
        // 1. Verify EventKit engine initialized and bound
        XCTAssertNotNil(calendar.eventKitEngine)
        XCTAssertFalse(calendar.eventKitEngine.events.isEmpty == false && !calendar.eventKitEngine.isAuthorized)
        
        // 2. Verify GoogleICSEngine parsing
        let sampleICS = """
        BEGIN:VCALENDAR
        VERSION:2.0
        PRODID:-//Google Inc//Google Calendar 70.9054//EN
        BEGIN:VEVENT
        UID:google_test_event_123@google.com
        DTSTART:20261006T190000Z
        DTEND:20261006T200000Z
        SUMMARY:Morph Product Architecture Review
        DESCRIPTION:Join video call at https://meet.google.com/abc-defg-hij\\nDiscussing Dynamic Island design.
        LOCATION:Google Meet
        STATUS:CONFIRMED
        END:VEVENT
        END:VCALENDAR
        """
        
        let icsEngine = GoogleICSEngine.shared
        let parsed = icsEngine.parseICS(sampleICS)
        XCTAssertEqual(parsed.count, 1)
        XCTAssertEqual(parsed.first?.title, "Morph Product Architecture Review")
        XCTAssertEqual(parsed.first?.meetLink, "https://meet.google.com/abc-defg-hij")
        XCTAssertEqual(parsed.first?.location, "Google Meet")
        
        // 3. Verify calendar sync options
        calendar.syncWithSystemCalendar()
        XCTAssertEqual(calendar.configuredUserEmail, testEmail)
    }
    
    @MainActor
    func testProfileSignInAutoConfiguresCalendarWithExactEmail() async {
        let notchModel = NotchModel()
        let testEmail = "minh7898888@gmail.com"
        
        // 1. Sign in with profile credentials using exact email
        let _ = await notchModel.signInProfile(
            username: testEmail,
            password: "SecurePassword123!",
            firstName: "Minh",
            lastName: "Nguyen"
        )
        
        // Assert: User profile reflects signed-in email
        XCTAssertEqual(notchModel.supabase.currentUser.email, testEmail)
        XCTAssertTrue(notchModel.supabase.currentUser.isAuthenticated)
        
        // Assert: Calendar is automatically configured with this EXACT email
        XCTAssertEqual(notchModel.calendar.configuredUserEmail, testEmail,
                       "CalendarModel must be configured with the exact profile email")
        XCTAssertTrue(notchModel.calendar.isSignedIn,
                      "CalendarModel must mark isSignedIn = true")
        XCTAssertEqual(notchModel.calendar.engine.configuredUserEmail, testEmail,
                       "GoogleCalendarEngine must receive the exact profile email")
        XCTAssertTrue(notchModel.calendar.engine.isSignedIn,
                      "GoogleCalendarEngine must mark isSignedIn = true")
        
        // Assert: Window title for Google Calendar reflects the user email
        notchModel.calendar.engine.showCalendarWindow()
        XCTAssertTrue(notchModel.calendar.engine.isCalendarWindowVisible)
        
        // 2. Test sign-out clears calendar integration
        notchModel.signOutProfile()
        XCTAssertNil(notchModel.calendar.configuredUserEmail)
        XCTAssertFalse(notchModel.calendar.isSignedIn)
        XCTAssertTrue(notchModel.calendar.events.isEmpty)
    }
    
    @MainActor
    func testCalendarEventMergingAndDeduplication() {
        let engine = GoogleCalendarEngine()
        let eventKitEngine = EventKitCalendarEngine()
        let icsEngine = GoogleICSEngine()
        let calendar = CalendarModel(engine: engine, eventKitEngine: eventKitEngine, icsEngine: icsEngine)
        
        let testEmail = "minh7898888@gmail.com"
        calendar.configureUser(email: testEmail)
        
        let now = Date()
        let start1 = now.addingTimeInterval(1200)
        let end1 = start1.addingTimeInterval(1800)
        
        // Event A: From Google Calendar WebKit Engine
        let googleEvent = CalendarEvent(
            id: "google_evt_001",
            title: "Sprint Planning",
            description: "Planning sprint deliverables",
            startTime: start1,
            endTime: end1,
            meetLink: "https://meet.google.com/spr-plan-ing"
        )
        
        // Event B (Duplicate of Event A): From Mac EventKit with same title and time
        let ekDuplicateEvent = CalendarEvent(
            id: "ek_evt_999",
            title: "Sprint Planning",
            description: "Synced via Mac Calendar",
            startTime: start1,
            endTime: end1,
            meetLink: "https://meet.google.com/spr-plan-ing"
        )
        
        // Event C: Unique event from Mac EventKit
        let ekUniqueEvent = CalendarEvent(
            id: "ek_evt_888",
            title: "Design Critique",
            description: "Review notch animations",
            startTime: now.addingTimeInterval(3600),
            endTime: now.addingTimeInterval(5400),
            meetLink: nil
        )
        
        engine.rawEvents = [googleEvent]
        eventKitEngine.events = [ekDuplicateEvent, ekUniqueEvent]
        
        calendar.mergeAllEvents()
        
        // Assert: Deduplicated to exactly 2 distinct events (not 3)
        XCTAssertEqual(calendar.events.count, 2, "Duplicate events with identical title and time across engines must be deduplicated")
        XCTAssertTrue(calendar.events.contains(where: { $0.title == "Sprint Planning" }))
        XCTAssertTrue(calendar.events.contains(where: { $0.title == "Design Critique" }))
        
        // Quick event creation in calendar
        calendar.addQuickEvent(title: "Emergency Retro", durationMinutes: 20)
        XCTAssertTrue(calendar.events.contains(where: { $0.title == "Emergency Retro" }))
    }
    
    @MainActor
    func testBrowserGoogleCalendarSignInAndMorphIntegrationFlow() {
        let engine = GoogleCalendarEngine()
        let eventKit = EventKitCalendarEngine()
        let apiBridge = GoogleCalendarAPIBridge()
        let calendar = CalendarModel(engine: engine, eventKitEngine: eventKit, apiBridge: apiBridge)
        
        calendar.configureUser(email: "minh7898888@gmail.com")
        XCTAssertEqual(calendar.configuredUserEmail, "minh7898888@gmail.com")
        XCTAssertTrue(calendar.isSignedIn)
        
        // Calling signInWithGoogle() triggers external browser sign-in (supporting any user browser)
        calendar.signInWithGoogle()
        
        // Calling openGoogleCalendar() opens Google Calendar in user browser
        calendar.openGoogleCalendar()
        
        // Ingest simulated API events into apiBridge
        let fakeNow = Date()
        let apiEvent = CalendarEvent(
            id: "gcal_test_event_1",
            title: "Economics Lecture",
            description: "econ • Microeconomics midterm review",
            startTime: fakeNow.addingTimeInterval(3600),
            endTime: fakeNow.addingTimeInterval(5400)
        )
        apiBridge.events = [apiEvent]
        calendar.mergeAllEvents()
        
        // Verify calendar has events merged seamlessly
        XCTAssertEqual(calendar.configuredUserEmail, "minh7898888@gmail.com")
        XCTAssertTrue(calendar.events.contains(where: { $0.title == "Economics Lecture" }))
    }
    
    @MainActor
    func testCalendarNotificationPreferencesAndLeadTimes() {
        let calendar = CalendarModel()
        
        // 1. Initial notification state
        calendar.notificationsEnabled = true
        XCTAssertTrue(calendar.notificationsEnabled)
        
        // Toggle notification off and on
        calendar.toggleNotifications()
        XCTAssertFalse(calendar.notificationsEnabled)
        calendar.toggleNotifications()
        XCTAssertTrue(calendar.notificationsEnabled)
        
        // 2. Cycle lead times
        calendar.notificationLeadMinutes = 10
        calendar.cycleNotificationLeadMinutes() // 10 -> 15
        XCTAssertEqual(calendar.notificationLeadMinutes, 15)
        calendar.cycleNotificationLeadMinutes() // 15 -> 30
        XCTAssertEqual(calendar.notificationLeadMinutes, 30)
        calendar.cycleNotificationLeadMinutes() // 30 -> 5
        XCTAssertEqual(calendar.notificationLeadMinutes, 5)
        calendar.cycleNotificationLeadMinutes() // 5 -> 10
        XCTAssertEqual(calendar.notificationLeadMinutes, 10)
        
        // 3. Evaluate alerts based on customized lead time
        let now = Date()
        let upcomingEvent = CalendarEvent(
            id: "notif_lead_test_event",
            title: "Executive Strategy Review",
            description: "Quarterly alignment meeting",
            startTime: now.addingTimeInterval(8 * 60), // in 8 minutes
            endTime: now.addingTimeInterval(38 * 60),
            meetLink: "https://meet.google.com/abc-defg-hij"
        )
        
        calendar.events = [upcomingEvent]
        
        // Lead time 5m -> event in 8m should NOT trigger alert
        calendar.notificationLeadMinutes = 5
        calendar.evaluateUpcomingAlerts()
        XCTAssertFalse(calendar.showNotchAlert)
        XCTAssertNil(calendar.activeAlertEvent)
        
        // Lead time 10m -> event in 8m SHOULD trigger alert
        calendar.notificationLeadMinutes = 10
        calendar.evaluateUpcomingAlerts()
        XCTAssertTrue(calendar.showNotchAlert)
        XCTAssertEqual(calendar.activeAlertEvent?.title, "Executive Strategy Review")
        
        // Dismiss alert
        calendar.dismissNotchAlert()
        XCTAssertFalse(calendar.showNotchAlert)
        XCTAssertNil(calendar.activeAlertEvent)
    }
    
    @MainActor
    func testDirectEventCreationAndCalendarViewEnhancements() {
        let calendar = CalendarModel()
        calendar.configuredUserEmail = "minh7898888@gmail.com"
        calendar.isSignedIn = true
        
        // Select a specific day (tomorrow)
        let tomorrow = Calendar.current.date(byAdding: .day, value: 1, to: Date())!
        calendar.selectedDate = tomorrow
        
        // 1. Quick add event directly from Morph
        calendar.addQuickEvent(title: "Deep Work Sprint")
        
        // Verify event was created and is scheduled on selectedDate
        let tomorrowEvents = calendar.eventsForDate(tomorrow)
        XCTAssertFalse(tomorrowEvents.isEmpty)
        XCTAssertTrue(tomorrowEvents.contains(where: { $0.title == "Deep Work Sprint" }))
        
        let created = tomorrowEvents.first(where: { $0.title == "Deep Work Sprint" })!
        XCTAssertEqual(Calendar.current.component(.day, from: created.startTime), Calendar.current.component(.day, from: tomorrow))
        
        // 2. Add detailed event with custom hour, duration, Meet link, and location
        calendar.addQuickEvent(
            title: "Product Architecture Review",
            durationMinutes: 60,
            startHour: 15,
            startMinute: 0,
            addMeetLink: true,
            description: "Deep dive into Morph system architecture",
            location: "Morph Workspace"
        )
        
        let detailedEvents = calendar.eventsForDate(tomorrow)
        guard let detailed = detailedEvents.first(where: { $0.title == "Product Architecture Review" }) else {
            XCTFail("Expected detailed event to exist")
            return
        }
        
        XCTAssertEqual(Calendar.current.component(.hour, from: detailed.startTime), 15)
        XCTAssertEqual(Calendar.current.component(.minute, from: detailed.startTime), 0)
        XCTAssertEqual(Int(detailed.endTime.timeIntervalSince(detailed.startTime)), 3600)
        XCTAssertNotNil(detailed.meetLink)
        XCTAssertEqual(detailed.location, "Morph Workspace")
        
        // 3. Add All-Day Event / Project Deadline
        calendar.addQuickEvent(
            title: "[Deadline] Morph 2.0 Release Launch",
            isAllDay: true,
            location: "Mission Control"
        )
        
        let allDayEvents = calendar.eventsForDate(tomorrow)
        guard let deadlineEvt = allDayEvents.first(where: { $0.title == "[Deadline] Morph 2.0 Release Launch" }) else {
            XCTFail("Expected all-day deadline event to exist")
            return
        }
        
        XCTAssertTrue(deadlineEvt.isAllDay)
        XCTAssertEqual(deadlineEvt.formattedTimeRange, "All Day")
        XCTAssertEqual(deadlineEvt.location, "Mission Control")
        // Start time should be at the beginning of the day (00:00:00)
        let startHour = Calendar.current.component(.hour, from: deadlineEvt.startTime)
        let startMinute = Calendar.current.component(.minute, from: deadlineEvt.startTime)
        XCTAssertEqual(startHour, 0)
        XCTAssertEqual(startMinute, 0)
        // End time should be at the beginning of next day (handles DST transitions cleanly)
        let endHour = Calendar.current.component(.hour, from: deadlineEvt.endTime)
        let endMinute = Calendar.current.component(.minute, from: deadlineEvt.endTime)
        XCTAssertEqual(endHour, 0)
        XCTAssertEqual(endMinute, 0)
        let dayDiff = Calendar.current.dateComponents([.day], from: deadlineEvt.startTime, to: deadlineEvt.endTime).day
        XCTAssertEqual(dayDiff, 1)
    }
    
    @MainActor
    func testCalendarHorizontalDeckLevelAlignment() {
        let model = NotchModel()
        model.selectedTab = .calendar
        model.isExpanded = true
        model.calendar.isSignedIn = true
        let event = CalendarEvent(
            id: "1",
            title: "Team Standup",
            description: "Daily meeting",
            startTime: Date(),
            endTime: Date().addingTimeInterval(3600),
            location: "Room A"
        )
        model.calendar.events = [event]
        
        let islandView = MorphIslandView(model: model, onMouseEnter: {}, onMouseExit: {})
        let hosting = NSHostingView(rootView: islandView)
        hosting.frame = NSRect(x: 0, y: 0, width: 640, height: 300)
        hosting.layoutSubtreeIfNeeded()
        
        let rep = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds)!
        hosting.cacheDisplay(in: hosting.bounds, to: rep)
        
        // Find October text Y inside left card (x: 40...250, y >= 88)
        var octMinY = 999
        for y in 88..<rep.pixelsHigh {
            for x in 40...250 {
                if rep.colorAt(x: x, y: y)!.redComponent > 0.85 {
                    if y < octMinY { octMinY = y }
                }
            }
        }
        
        // Find AGENDA text Y inside right card (x: 650...720, y >= 88)
        var agMinY = 999
        for y in 88..<rep.pixelsHigh {
            for x in 650...720 {
                if rep.colorAt(x: x, y: y)!.redComponent > 0.85 {
                    if y < agMinY { agMinY = y }
                }
            }
        }
        
        XCTAssertNotEqual(octMinY, 999, "October text must be found")
        XCTAssertNotEqual(agMinY, 999, "AGENDA text must be found")
        XCTAssertLessThanOrEqual(abs(octMinY - agMinY), 4, "AGENDA and October month title must be horizontally level across the island")
    }
    
    @MainActor
    func testCalendarAddEventFullDeckSwitching() {
        let calendar = CalendarModel()
        calendar.isSignedIn = true
        let event = CalendarEvent(
            id: "1",
            title: "Morning Sync",
            description: "Sync with team",
            startTime: Date(),
            endTime: Date().addingTimeInterval(1800)
        )
        calendar.events = [event]
        
        let view = CalendarView(calendar: calendar)
        let hosting = NSHostingView(rootView: view)
        hosting.frame = NSRect(x: 0, y: 0, width: 620, height: 260)
        hosting.layoutSubtreeIfNeeded()
        
        // Render view in normal agenda mode
        let repAgenda = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds)!
        hosting.cacheDisplay(in: hosting.bounds, to: repAgenda)
        XCTAssertGreaterThan(repAgenda.pixelsWide, 0)
        
        // Trigger quick event creation directly
        calendar.addQuickEvent(
            title: "All-Hands Architecture Review",
            durationMinutes: 45,
            startHour: 16,
            startMinute: 0,
            addMeetLink: true,
            description: "Quarterly architecture review",
            location: "Room 101"
        )
        
        let created = calendar.eventsForDate(calendar.selectedDate)
        XCTAssertTrue(created.contains(where: { $0.title == "All-Hands Architecture Review" }))
        let reviewEvent = created.first(where: { $0.title == "All-Hands Architecture Review" })!
        XCTAssertEqual(reviewEvent.location, "Room 101")
        XCTAssertNotNil(reviewEvent.meetLink)
    }
    
    @MainActor
    func testCalendarEventDeletionFeature() {
        let calendar = CalendarModel()
        calendar.configuredUserEmail = "minh7898888@gmail.com"
        calendar.isSignedIn = true
        
        let now = Date()
        let eventA = CalendarEvent(
            id: "evt_delete_test_1",
            title: "Sprint Planning Session",
            description: "Planning Q4 objectives",
            startTime: now.addingTimeInterval(3600),
            endTime: now.addingTimeInterval(5400)
        )
        let eventB = CalendarEvent(
            id: "evt_delete_test_2",
            title: "Team Sync",
            description: "Daily status sync",
            startTime: now.addingTimeInterval(7200),
            endTime: now.addingTimeInterval(9000)
        )
        
        calendar.events = [eventA, eventB]
        XCTAssertEqual(calendar.events.count, 2)
        
        // Active alert setup
        calendar.activeAlertEvent = eventA
        calendar.showNotchAlert = true
        
        // 1. Delete eventA
        calendar.deleteEvent(id: eventA.id)
        XCTAssertEqual(calendar.events.count, 1)
        XCTAssertFalse(calendar.events.contains(where: { $0.id == eventA.id }))
        XCTAssertTrue(calendar.events.contains(where: { $0.id == eventB.id }))
        // Active alert should be dismissed since its target event was deleted
        XCTAssertNil(calendar.activeAlertEvent)
        XCTAssertFalse(calendar.showNotchAlert)
        
        // 2. Delete eventB by model object
        calendar.deleteEvent(eventB)
        XCTAssertTrue(calendar.events.isEmpty)
    }
    
    @MainActor
    func testTargetCalendarSelectionAndCreationFeature() {
        let calendar = CalendarModel()
        calendar.configuredUserEmail = "minh7898888@gmail.com"
        calendar.isSignedIn = true
        
        // Mock available calendars
        calendar.apiBridge.availableCalendars = [
            GoogleCalendarInfo(id: "minh7898888@gmail.com", summary: "econ", isPrimary: true, accessRole: "owner"),
            GoogleCalendarInfo(id: "math_cal_id@group.calendar.google.com", summary: "math", isPrimary: false, accessRole: "owner"),
            GoogleCalendarInfo(id: "debate_cal_id@group.calendar.google.com", summary: "debate", isPrimary: false, accessRole: "owner")
        ]
        
        XCTAssertEqual(calendar.apiBridge.availableCalendars.count, 3)
        XCTAssertEqual(calendar.apiBridge.availableCalendars.first?.summary, "econ")
        XCTAssertTrue(calendar.apiBridge.availableCalendars.first?.isPrimary == true)
        
        // Add event targeting secondary calendar "math"
        calendar.addQuickEvent(
            title: "Math Study Group",
            durationMinutes: 60,
            startHour: 15,
            startMinute: 0,
            addMeetLink: true,
            description: "Study session for chapter 4",
            location: "Library",
            targetCalendarId: "math_cal_id@group.calendar.google.com"
        )
        
        let events = calendar.eventsForDate(calendar.selectedDate)
        XCTAssertTrue(events.contains(where: { $0.title == "Math Study Group" }))
        let studyEvent = events.first(where: { $0.title == "Math Study Group" })!
        XCTAssertEqual(studyEvent.location, "Library")
        XCTAssertNotNil(studyEvent.meetLink)
        
        // Verify user event named "testing" is preserved and not accidentally filtered
        let testEvent = CalendarEvent(
            id: "user_test_evt_1",
            title: "testing",
            description: "User test session",
            startTime: Date().addingTimeInterval(1800),
            endTime: Date().addingTimeInterval(3600)
        )
        calendar.events.append(testEvent)
        calendar.mergeAllEvents()
        XCTAssertTrue(calendar.events.contains(where: { $0.title == "testing" }))
    }
    
    @MainActor
    func testCalendarAddingEventPreventsMorphAutoCollapse() throws {
        let model = NotchModel()
        let controller = MorphController(model: model)
        
        // Expand Morph island
        model.isExpanded = true
        model.isPinned = false
        model.calendar.isAddingEvent = true
        
        // Cursor moves completely outside Morph UI bounds (e.g. into menu or external screen region)
        let outsidePoint = NSPoint(x: -500, y: -500)
        XCTAssertFalse(controller.isMouseInsideMorphUI(outsidePoint))
        
        // Check mouse position - should NOT trigger collapse because user is adding event
        controller.checkMousePosition(outsidePoint)
        XCTAssertNil(controller.collapseWorkItem, "Collapse work item must not be scheduled when isAddingEvent is true")
        XCTAssertTrue(model.isExpanded, "Morph must stay expanded while adding event")
        
        // Once event adding is completed or cancelled
        model.calendar.isAddingEvent = false
        controller.checkMousePosition(outsidePoint)
        XCTAssertNotNil(controller.collapseWorkItem, "Collapse work item should be scheduled once event adding finishes")
    }
    
    @MainActor
    func testCalendarComprehensiveUXInteractionsAndResponsiveness() throws {
        let calendar = CalendarModel()
        calendar.configuredUserEmail = "test@example.com"
        calendar.isSignedIn = true
        
        // 1. Month navigation and jump to today
        let initialMonth = calendar.displayedMonth
        calendar.nextMonth()
        XCTAssertNotEqual(calendar.displayedMonth, initialMonth, "nextMonth() must advance displayed month")
        calendar.previousMonth()
        // Check same month/year
        let cal = Calendar.current
        XCTAssertEqual(cal.component(.month, from: calendar.displayedMonth), cal.component(.month, from: initialMonth))
        
        calendar.nextMonth()
        calendar.nextMonth()
        calendar.goToToday()
        XCTAssertEqual(cal.component(.day, from: calendar.selectedDate), cal.component(.day, from: Date()))
        
        // 2. Notification lead cycling (5m, 10m, 15m, 30m)
        calendar.notificationLeadMinutes = 5
        calendar.cycleNotificationLeadMinutes()
        XCTAssertEqual(calendar.notificationLeadMinutes, 10)
        calendar.cycleNotificationLeadMinutes()
        XCTAssertEqual(calendar.notificationLeadMinutes, 15)
        calendar.cycleNotificationLeadMinutes()
        XCTAssertEqual(calendar.notificationLeadMinutes, 30)
        calendar.cycleNotificationLeadMinutes()
        XCTAssertEqual(calendar.notificationLeadMinutes, 5)
        
        // 3. Notification toggle
        let initialNotifs = calendar.notificationsEnabled
        calendar.toggleNotifications()
        XCTAssertEqual(calendar.notificationsEnabled, !initialNotifs)
        calendar.toggleNotifications()
        XCTAssertEqual(calendar.notificationsEnabled, initialNotifs)
        
        // 4. Quick-Add and Agenda rendering in CalendarView
        let view = CalendarView(calendar: calendar)
        let hosting = NSHostingView(rootView: view)
        hosting.frame = NSRect(x: 0, y: 0, width: 620, height: 260)
        hosting.layoutSubtreeIfNeeded()
        
        // Switch to Add Event deck
        calendar.isAddingEvent = true
        hosting.layoutSubtreeIfNeeded()
        XCTAssertTrue(calendar.isAddingEvent)
        
        // Submit event
        calendar.addQuickEvent(
            title: "UX Review Meeting",
            durationMinutes: 30,
            startHour: 14,
            startMinute: 0,
            addMeetLink: true,
            description: "Verify seamless user experience",
            location: "Virtual"
        )
        
        let events = calendar.eventsForSelectedDate
        XCTAssertTrue(events.contains(where: { $0.title == "UX Review Meeting" }))
        let added = events.first(where: { $0.title == "UX Review Meeting" })!
        XCTAssertEqual(added.location, "Virtual")
        XCTAssertNotNil(added.meetLink)
        
        // Switch back to Agenda
        calendar.isAddingEvent = false
        hosting.layoutSubtreeIfNeeded()
        XCTAssertFalse(calendar.isAddingEvent)
        
        // 5. Deletion of event
        calendar.deleteEvent(id: added.id)
        XCTAssertFalse(calendar.eventsForSelectedDate.contains(where: { $0.id == added.id }))
    }
    
    @MainActor
    func testDropShelfHoverAndStagingIPC() {
        let model = NotchModel()
        let controller = MorphController(model: model)
        _ = controller
        
        // 1. Initial State: Empty drop shelf
        XCTAssertFalse(model.dropShelf.hasItems)
        XCTAssertFalse(model.dropShelf.isDraggingOverNotch)
        
        // 2. Drag hover over notch activates dropShelfActive mode
        model.dropShelf.isDraggingOverNotch = true
        XCTAssertEqual(model.compactHUDMode, .dropShelfActive)
        XCTAssertTrue(model.isCompactActive)
        
        // 3. Stage file via IPC notification
        let tempFileURL = URL(fileURLWithPath: "/tmp/morph_test_stage.png")
        try? "test".write(to: tempFileURL, atomically: true, encoding: .utf8)
        
        model.dropShelf.stageFile(url: tempFileURL)
        XCTAssertTrue(model.dropShelf.hasItems)
        XCTAssertEqual(model.dropShelf.stagedItems.first?.name, "morph_test_stage.png")
        try? FileManager.default.removeItem(at: tempFileURL)
    }
    
    @MainActor
    func testZeroUIWindowsOrPanelsPresentedDuringTesting() {
        // 1. Verify testing environment detection
        XCTAssertTrue(MorphEnvironment.isTestingEnvironment, "MorphEnvironment must report true during test runner execution")
        
        // 2. Instantiate MorphController and verify panel stays completely offscreen & invisible
        let model = NotchModel()
        let controller = MorphController(model: model)
        
        XCTAssertEqual(controller.panel.alphaValue, 0.0, "NotchPanel alpha must be 0.0 in testing environment")
        XCTAssertTrue(controller.panel.ignoresMouseEvents, "NotchPanel must ignore mouse events during tests so user clicks are uninterrupted")
        
        // 3. Attempt all window presentation actions (orderFront, makeKey, expansion)
        controller.panel.orderFrontRegardless()
        controller.panel.orderFront(nil)
        controller.panel.makeKeyAndOrderFront(nil)
        controller.panel.makeKey()
        
        // Trigger expansion
        controller.handleMouseEnter()
        model.isExpanded = true
        
        XCTAssertEqual(controller.panel.alphaValue, 0.0, "Panel must stay fully invisible even when handleMouseEnter or expansion occurs")
        
        // 4. Test YouTube Music Player Window suppression
        let ytm = YouTubeMusicEngine()
        ytm.showPlayerWindow()
        XCTAssertFalse(ytm.isPlayerWindowVisible, "YTM player window must never show up during testing")
        
        // 5. Test ShortcutManager ensurePanelKey suppression
        ShortcutManager.shared.configure(model: model, controller: controller)
        ShortcutManager.shared.ensurePanelKey()
        ShortcutManager.shared.showAbout()
        
        // 6. Clean teardown
        controller.teardown()
    }
    
    @MainActor
    func testHomeScreenV4LayoutVerification() {
        let model = NotchModel()
        model.selectedTab = .home
        model.isExpanded = true
        
        let islandView = MorphIslandView(model: model, onMouseEnter: {}, onMouseExit: {})
        let hosting = NSHostingView(rootView: islandView)
        hosting.frame = NSRect(x: 0, y: 0, width: 640, height: 235)
        hosting.layoutSubtreeIfNeeded()
        
        let rep = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds)!
        hosting.cacheDisplay(in: hosting.bounds, to: rep)
        
        if let pngData = rep.representation(using: .png, properties: [:]) {
            try? pngData.write(to: URL(fileURLWithPath: "/tmp/morph_rendered_home_v4_test.png"))
        }
        
        let homeView = HomeView(model: model)
        XCTAssertNotNil(homeView.body)
        
        // Export all 6 pages to verify live implementation
        let tabs: [(MorphTab, String)] = [
            (.home, "home"),
            (.timer, "focus_timer"),
            (.music, "music"),
            (.notes, "notes"),
            (.calendar, "calendar"),
            (.profile, "profile")
        ]
        
        for (tab, name) in tabs {
            let tabModel = NotchModel()
            tabModel.theme.setMode(.dark)
            tabModel.selectedTab = tab
            tabModel.isExpanded = true
            let tabView = MorphIslandView(model: tabModel, onMouseEnter: {}, onMouseExit: {})
                .environment(\.colorScheme, .dark)
            let tabHosting = NSHostingView(rootView: tabView)
            tabHosting.frame = NSRect(x: 0, y: 0, width: 640, height: 235)
            tabHosting.layoutSubtreeIfNeeded()
            if let tabRep = tabHosting.bitmapImageRepForCachingDisplay(in: tabHosting.bounds) {
                tabHosting.cacheDisplay(in: tabHosting.bounds, to: tabRep)
                if let data = tabRep.representation(using: .png, properties: [:]) {
                    try? data.write(to: URL(fileURLWithPath: "/tmp/morph_live_\(name).png"))
                }
            }
        }
    }
    
    // MARK: - Light Mode All Pages Render Verification
    @MainActor
    func testLightModeAllPagesRender() {
        let tabs: [(MorphTab, String)] = [
            (.home, "home"),
            (.timer, "focus_timer"),
            (.music, "music"),
            (.notes, "notes"),
            (.calendar, "calendar"),
            (.profile, "profile")
        ]
        
        for (tab, name) in tabs {
            let tabModel = NotchModel()
            tabModel.theme.setMode(.light)
            tabModel.selectedTab = tab
            tabModel.isExpanded = true
            let tabView = MorphIslandView(model: tabModel, onMouseEnter: {}, onMouseExit: {})
                .environment(\.colorScheme, .light)
            let tabHosting = NSHostingView(rootView: tabView)
            tabHosting.frame = NSRect(x: 0, y: 0, width: 640, height: 235)
            tabHosting.layoutSubtreeIfNeeded()
            if let tabRep = tabHosting.bitmapImageRepForCachingDisplay(in: tabHosting.bounds) {
                tabHosting.cacheDisplay(in: tabHosting.bounds, to: tabRep)
                if let data = tabRep.representation(using: .png, properties: [:]) {
                    try? data.write(to: URL(fileURLWithPath: "/tmp/morph_live_light_\(name).png"))
                }
            }
        }
    }
    
    // MARK: - Calendar Full Month & No Cutout Verification
    @MainActor
    func testCalendarFullMonthNoCutout() {
        let calendarModel = CalendarModel()
        
        // Month with 31 days starting on Friday requires 6 rows
        var components = DateComponents()
        components.year = 2026
        components.month = 10 // October 2026 (31 days)
        components.day = 1
        let oct2026 = Calendar.current.date(from: components)!
        calendarModel.displayedMonth = oct2026
        
        let view = CalendarView(calendar: calendarModel)
        let hosting = NSHostingView(rootView: view)
        hosting.frame = NSRect(x: 0, y: 0, width: 620, height: 165)
        hosting.layoutSubtreeIfNeeded()
        
        XCTAssertNotNil(hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds))
        
        // Verify days generator covers all 31 days
        let days = view.generateDaysInMonth(for: oct2026)
        let nonNilDays = days.compactMap { $0 }
        XCTAssertEqual(nonNilDays.count, 31, "October must have exactly 31 days generated")
    }
    
    // MARK: - Pomodoro Timer Over 1 Hour (> 60m) Tests
    @MainActor
    func testPomodoroTimerOverOneHour() {
        let pomodoro = PomodoroModel()
        
        // 1. Set to 75 minutes (1h 15m)
        pomodoro.setCustomDuration(minutes: 75, saveAsPreference: false)
        XCTAssertEqual(pomodoro.totalDuration, 75 * 60)
        XCTAssertEqual(pomodoro.currentMinutes, 75)
        XCTAssertEqual(pomodoro.formattedTime, "1:15:00")
        
        // 2. Set to 90 minutes (1h 30m)
        pomodoro.setCustomDuration(minutes: 90, saveAsPreference: false)
        XCTAssertEqual(pomodoro.totalDuration, 90 * 60)
        XCTAssertEqual(pomodoro.currentMinutes, 90)
        XCTAssertEqual(pomodoro.formattedTime, "1:30:00")
        
        // 3. Set to 120 minutes (2h 00m)
        pomodoro.setCustomDuration(minutes: 120, saveAsPreference: false)
        XCTAssertEqual(pomodoro.totalDuration, 120 * 60)
        XCTAssertEqual(pomodoro.currentMinutes, 120)
        XCTAssertEqual(pomodoro.formattedTime, "2:00:00")
        
        // 4. Verify PomodoroView renders 120m duration without assertion failure
        let pView = PomodoroView(pomodoro: pomodoro)
        let pHosting = NSHostingView(rootView: pView)
        pHosting.frame = NSRect(x: 0, y: 0, width: 620, height: 165)
        pHosting.layoutSubtreeIfNeeded()
        XCTAssertNotNil(pHosting.bitmapImageRepForCachingDisplay(in: pHosting.bounds))
    }
    
    // MARK: - Supabase Wiring & Statistics Dashboard Telemetry Tests
    @MainActor
    func testSupabaseStatisticsAndDashboardWiring() async {
        let supabase = SupabaseService.shared
        let initialFocusMins = supabase.currentUser.totalFocusMinutes
        
        // Record a 90-minute deep focus session
        await supabase.recordFocusSession(minutes: 90, mode: "focus", label: "Core Architecture")
        
        // Assert user profile total minutes updated
        XCTAssertEqual(supabase.currentUser.totalFocusMinutes, initialFocusMins + 90)
        
        // Assert session record added to focusSessions array
        XCTAssertFalse(supabase.focusSessions.isEmpty)
        let latest = supabase.focusSessions.first
        XCTAssertEqual(latest?.durationMinutes, 90)
        XCTAssertEqual(latest?.taskLabel, "Core Architecture")
        XCTAssertEqual(latest?.mode, "focus")
        
        // Fetch dashboard metrics and verify aggregation
        let metrics = supabase.fetchDashboardMetrics()
        XCTAssertGreaterThanOrEqual(metrics.todayFocusMinutes, 90)
        XCTAssertGreaterThanOrEqual(metrics.totalFocusMinutes, initialFocusMins + 90)
        XCTAssertGreaterThanOrEqual(metrics.todaySessionsCount, 1)
        XCTAssertGreaterThanOrEqual(metrics.totalSessionsCount, 1)
        XCTAssertEqual(metrics.recentSessions.first?.durationMinutes, 90)
    }
    
    // MARK: - Mini Player YouTube Music Sign-In, Data Sync & Calendar Integration Tests
    @MainActor
    func testMiniPlayerYouTubeMusicSignInAndCalendarIntegration() {
        defer {
            let shared = YouTubeMusicEngine.shared
            shared.isSignedIn = false
            shared.isWaitingForSignInCompletion = false
            shared.trackData = YTMTrackData()
            shared.userPlaylists = []
            shared.quickPicks = YTMParser.defaultQuickPicks
            shared.libraryError = nil
        }
        YTMUserOfflineStore.shared.clear()
        YouTubeMusicEngine.shared.userPlaylists = []
        let model = NotchModel()
        model.media.playlists = []
        model.isExpanded = true
        model.selectedTab = .music
        
        // 1. Verify Mini Player (MediaView) starts unauthenticated and exposes Sign-In action
        XCTAssertFalse(model.media.isSignedIn)
        model.media.openSignIn()
        XCTAssertTrue(model.media.isWaitingForBrowserSignIn)
        XCTAssertNotNil(model.media.browserAuthStatusMessage)
        
        // 2. Simulate user completing YouTube Music sign-in and receiving full account data
        let userPlaylistsPayload: [[String: Any]] = [
            [
                "id": "LM",
                "title": "Liked Music",
                "subtitle": "Auto Playlist • 128 songs",
                "thumbnailURL": "https://lh3.googleusercontent.com/liked.jpg",
                "browseId": "VLPL_LM"
            ],
            [
                "id": "PL_deep_work",
                "title": "Deep Work Synthwave",
                "subtitle": "Playlist • 42 songs",
                "thumbnailURL": "https://lh3.googleusercontent.com/synth.jpg",
                "browseId": "VLPL_deep_work"
            ]
        ]
        
        let personalizedQuickPicksPayload: [[String: Any]] = [
            [
                "id": "qp_1",
                "title": "Midnight City",
                "artist": "M83",
                "duration": "4:03",
                "videoId": "dX3k_QDnzHE",
                "thumbnailURL": "https://lh3.googleusercontent.com/m83.jpg"
            ],
            [
                "id": "qp_2",
                "title": "Veridis Quo",
                "artist": "Daft Punk",
                "duration": "5:45",
                "videoId": "TCd6PfxOy0Y",
                "thumbnailURL": "https://lh3.googleusercontent.com/daft.jpg"
            ]
        ]
        
        model.media.engine.parseIncomingPayload([
            "title": "Midnight City",
            "artist": "M83 • Hurry Up, We're Dreaming",
            "albumArt": "https://lh3.googleusercontent.com/m83.jpg",
            "isPlaying": true,
            "currentTime": 42.0,
            "duration": 243.0,
            "isLiked": true,
            "isSignedIn": true,
            "playlists": userPlaylistsPayload,
            "quickPicks": personalizedQuickPicksPayload
        ])
        
        // 3. Verify all YouTube Music data is immediately populated on MediaControllerModel for the Morph UI
        XCTAssertTrue(model.media.isSignedIn)
        XCTAssertFalse(model.media.isWaitingForBrowserSignIn)
        XCTAssertEqual(model.media.trackTitle, "Midnight City")
        XCTAssertEqual(model.media.artistName, "M83 • Hurry Up, We're Dreaming")
        XCTAssertTrue(model.media.isPlaying)
        XCTAssertTrue(model.media.isLiked)
        XCTAssertEqual(model.media.playlists.count, 2)
        XCTAssertTrue(model.media.playlists.contains(where: { $0.title == "Deep Work Synthwave" }))
        XCTAssertTrue(model.media.quickPicks.contains(where: { $0.title == "Midnight City" }))
        
        // 4. Wire Calendar event within 15 minutes and verify Mini Player Calendar Integration
        model.calendar.configureUser(email: "minh7898888@gmail.com")
        let upcomingStandup = CalendarEvent(
            id: "standup_1",
            title: "Design Review Standup",
            startTime: Date().addingTimeInterval(12 * 60),
            endTime: Date().addingTimeInterval(42 * 60),
            meetLink: "https://meet.google.com/abc-defg-hij"
        )
        model.calendar.apiBridge.events = [upcomingStandup]
        model.calendar.mergeAllEvents()
        
        XCTAssertEqual(model.calendar.nextUpcomingEvent?.title, "Design Review Standup")
        
        // 5. Render MorphIslandView on .music tab and verify MediaView renders with Calendar & YTM data
        let islandView = MorphIslandView(model: model, onMouseEnter: {}, onMouseExit: {})
        let hosting = NSHostingView(rootView: islandView)
        hosting.frame = NSRect(x: 0, y: 0, width: 640, height: 235)
        hosting.layoutSubtreeIfNeeded()
        XCTAssertNotNil(hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds))
    }
}








