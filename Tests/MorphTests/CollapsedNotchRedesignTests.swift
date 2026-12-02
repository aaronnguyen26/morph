import XCTest
import SwiftUI
@testable import morph

@MainActor
final class CollapsedNotchRedesignTests: XCTestCase {
    var model: NotchModel!

    override func setUp() async throws {
        try await super.setUp()
        model = NotchModel()
        model.isGlassIslandEnabled = true
        model.setGlassIslandState(.idle)
        model.hasPhysicalNotch = true
        model.idleWidth = 186
        model.idleHeight = 32
    }

    override func tearDown() async throws {
        model.resetTransientStateOnCollapse()
        model = nil
        try await super.tearDown()
    }

    // MARK: - 1. Quiet Idle
    func testQuietIdleFitsPhysicalNotch() {
        XCTAssertTrue(model.isQuietNotchIdle)
        XCTAssertTrue(model.activeIdleFeatures.isEmpty)
        XCTAssertNil(model.idleEarAssignment.left)
        XCTAssertNil(model.idleEarAssignment.right)
        XCTAssertTrue(model.idleEarAssignment.overflow.isEmpty)
        XCTAssertEqual(model.glassIslandWidth, 186)
        XCTAssertEqual(model.glassIslandHeight, 32)
    }

    // MARK: - 2. All 6 Individual Features Clear Physical Camera Notch
    func testAllSingleFeaturesClearPhysicalNotchWithoutDownwardIntrusion() {
        // 1) Focus Timer
        model.previewGlassTimer(status: .running)
        XCTAssertEqual(model.activeIdleFeatures, [.timer])
        XCTAssertGreaterThanOrEqual(model.glassIslandWidth, model.idleWidth + 160)
        XCTAssertEqual(model.glassIslandHeight, 36)
        XCTAssertTrue(model.idleEarAssignment.overflow.isEmpty)
        model.previewGlassTimer(status: .ready)

        // 2) Music Player
        model.isGlassMusicPlaying = true
        XCTAssertEqual(model.activeIdleFeatures, [.music])
        XCTAssertGreaterThanOrEqual(model.glassIslandWidth, model.idleWidth + 160)
        XCTAssertEqual(model.glassIslandHeight, 36)
        model.isGlassMusicPlaying = false

        // 3) Calendar Alert
        model.calendar.showNotchAlert = true
        XCTAssertEqual(model.activeIdleFeatures, [.calendar])
        XCTAssertGreaterThanOrEqual(model.glassIslandWidth, model.idleWidth + 160)
        XCTAssertEqual(model.glassIslandHeight, 36)
        XCTAssertEqual(model.contextualOpenState, .calendar)
        model.calendar.showNotchAlert = false

        // 4) Notes Pinned
        model.isNotePinnedToNotch = true
        XCTAssertEqual(model.activeIdleFeatures, [.notes])
        XCTAssertGreaterThanOrEqual(model.glassIslandWidth, model.idleWidth + 160)
        XCTAssertEqual(model.glassIslandHeight, 36)
        XCTAssertEqual(model.contextualOpenState, .notes)
        model.isNotePinnedToNotch = false

        // 5) Form Assistant
        model.isFormContextAwareEnabled = true
        model.formTracker.isFormDetected = true
        XCTAssertEqual(model.activeIdleFeatures, [.forms])
        XCTAssertGreaterThanOrEqual(model.glassIslandWidth, model.idleWidth + 160)
        XCTAssertEqual(model.glassIslandHeight, 36)
        model.formTracker.isFormDetected = false

        // 6) Drop Shelf
        model.isDropContextAwareEnabled = true
        model.dropShelf.stageFile(url: URL(fileURLWithPath: "/tmp/spec.pdf"))
        XCTAssertEqual(model.activeIdleFeatures, [.drops])
        XCTAssertGreaterThanOrEqual(model.glassIslandWidth, model.idleWidth + 160)
        XCTAssertEqual(model.glassIslandHeight, 36)
        model.dropShelf.clearAll()
    }

    // MARK: - 3. Simultaneous 2-Feature Combinations
    func testTwoFeatureSemanticEarAssignmentsAndDimensions() {
        // Timer (Left) + Music (Right)
        model.previewGlassTimer(status: .running)
        model.isGlassMusicPlaying = true
        XCTAssertEqual(model.activeIdleFeatures, [.timer, .music])
        XCTAssertEqual(model.idleEarAssignment.left, .timer)
        XCTAssertEqual(model.idleEarAssignment.right, .music)
        XCTAssertTrue(model.idleEarAssignment.overflow.isEmpty)
        XCTAssertGreaterThanOrEqual(model.glassIslandWidth, 448)
        XCTAssertEqual(model.glassIslandHeight, 36)
        model.previewGlassTimer(status: .ready)
        model.isGlassMusicPlaying = false

        // Calendar (Left) + Forms (Right)
        model.calendar.showNotchAlert = true
        model.isFormContextAwareEnabled = true
        model.formTracker.isFormDetected = true
        XCTAssertEqual(model.idleEarAssignment.left, .calendar)
        XCTAssertEqual(model.idleEarAssignment.right, .forms)
        XCTAssertGreaterThanOrEqual(model.glassIslandWidth, 456)
        XCTAssertEqual(model.glassIslandHeight, 36)
        model.calendar.showNotchAlert = false
        model.formTracker.isFormDetected = false

        // Drops (Left) + Notes (Right)
        model.isDropContextAwareEnabled = true
        model.dropShelf.stageFile(url: URL(fileURLWithPath: "/tmp/resume.pdf"))
        model.isNotePinnedToNotch = true
        XCTAssertEqual(model.idleEarAssignment.left, .drops)
        XCTAssertEqual(model.idleEarAssignment.right, .notes)
        XCTAssertGreaterThanOrEqual(model.glassIslandWidth, 436)
        XCTAssertEqual(model.glassIslandHeight, 36)
        model.dropShelf.clearAll()
        model.isNotePinnedToNotch = false
    }

    // MARK: - 4. Simultaneous 3+ Feature Combinations (Overflow Chin)
    func testThreeAndSixFeatureOverflowChinActivation() {
        model.previewGlassTimer(status: .running)
        model.isGlassMusicPlaying = true
        model.isFormContextAwareEnabled = true
        model.formTracker.isFormDetected = true

        XCTAssertEqual(model.activeIdleFeatures, [.timer, .music, .forms])
        XCTAssertEqual(model.idleEarAssignment.left, .timer)
        XCTAssertEqual(model.idleEarAssignment.right, .music)
        XCTAssertEqual(model.idleEarAssignment.overflow, [.forms])
        XCTAssertGreaterThanOrEqual(model.glassIslandWidth, 456)
        XCTAssertEqual(model.glassIslandHeight, 62, "3+ active features must reveal the 26 pt under-notch overflow chin")

        // Activate all 6 simultaneously
        model.isDropContextAwareEnabled = true
        model.dropShelf.stageFile(url: URL(fileURLWithPath: "/tmp/a.pdf"))
        model.calendar.showNotchAlert = true
        model.isNotePinnedToNotch = true

        XCTAssertEqual(model.activeIdleFeatures.count, 6)
        XCTAssertEqual(model.idleEarAssignment.overflow.count, 4)
        XCTAssertEqual(model.glassIslandHeight, 62)

        // Verify view instantiates cleanly
        let view = CollapsedNotchView(model: model, notchBlindWidth: 198)
        XCTAssertNotNil(view.body)
    }

    // MARK: - 5. Non-Notch External Display Adaptation
    func testNonNotchExternalDisplayLayout() {
        model.hasPhysicalNotch = false
        XCTAssertEqual(model.glassIslandWidth, 176)
        XCTAssertEqual(model.glassIslandHeight, 38)

        model.calendar.showNotchAlert = true
        XCTAssertEqual(model.glassIslandWidth, 240)
        XCTAssertEqual(model.glassIslandHeight, 38)

        model.previewGlassTimer(status: .running)
        model.isGlassMusicPlaying = true
        XCTAssertEqual(model.activeIdleFeatures.count, 3)
        XCTAssertEqual(model.glassIslandHeight, 64)
    }
}
