import XCTest
@testable import morph

@MainActor
final class TopBarFeaturesAndContextAwareTests: XCTestCase {
    
    override func setUp() async throws {
        // Clear UserDefaults keys before test
        UserDefaults.standard.removeObject(forKey: "com.morph.top_bar_slot_mode")
        UserDefaults.standard.removeObject(forKey: "com.morph.pinned_feature_slots")
        UserDefaults.standard.removeObject(forKey: "com.morph.feature_usage_counts")
        UserDefaults.standard.removeObject(forKey: "com.morph.drop_context_aware_enabled")
        UserDefaults.standard.removeObject(forKey: "com.morph.form_context_aware_enabled")
    }
    
    override func tearDown() async throws {
        UserDefaults.standard.removeObject(forKey: "com.morph.top_bar_slot_mode")
        UserDefaults.standard.removeObject(forKey: "com.morph.pinned_feature_slots")
        UserDefaults.standard.removeObject(forKey: "com.morph.feature_usage_counts")
        UserDefaults.standard.removeObject(forKey: "com.morph.drop_context_aware_enabled")
        UserDefaults.standard.removeObject(forKey: "com.morph.form_context_aware_enabled")
    }
    
    func testTopBarFeaturesShowsAllNonContextAwareFeatures() {
        let model = NotchModel()
        
        // All non-context-aware features must appear on the top bar without a 3-slot cap
        XCTAssertEqual(model.topBarFeatures, [.timer, .calendar, .music, .notes])
        XCTAssertFalse(model.topBarFeatures.contains(.drops))
        XCTAssertFalse(model.topBarFeatures.contains(.forms))
        
        // activeOrTopBarFeatures matches topBarFeatures when no context-aware feature is open
        model.setGlassIslandState(.prompt)
        XCTAssertEqual(model.activeOrTopBarFeatures, [.timer, .calendar, .music, .notes])
    }
    
    func testActiveOrTopBarFeaturesSurfacesActiveContextAwareFeature() {
        let model = NotchModel()
        
        // Drops is context-aware and not on the default bar
        XCTAssertFalse(model.topBarFeatures.contains(.drops))
        
        // User opens drop shelf (e.g. via drag or context)
        model.setGlassIslandState(.drops)
        
        // activeOrTopBarFeatures surfaces .drops alongside all 4 core features
        let activeBar = model.activeOrTopBarFeatures
        XCTAssertEqual(activeBar, [.timer, .calendar, .music, .notes, .drops])
    }
    
    func testContextAwareDropShelfWorksWhenNotOnBar() {
        let model = NotchModel()
        model.enabledFeatures = Set(MorphGlassFeature.allCases)
        model.setTopBarSlotMode(.auto)
        
        // Drops is not in topBarFeatures
        XCTAssertFalse(model.topBarFeatures.contains(.drops))
        XCTAssertTrue(model.isDropContextAwareEnabled)
        
        // When user drags file over notch, drop shelf activates
        model.dropShelf.isDraggingOverNotch = true
        XCTAssertTrue(model.isBackgroundDropActive)
        
        // When context-aware drop is disabled, it does not activate
        model.setDropContextAwareEnabled(false)
        XCTAssertFalse(model.isDropContextAwareEnabled)
        XCTAssertFalse(model.isBackgroundDropActive)
    }
    
    func testContextAwareFormDetectionWorksWhenNotOnBar() {
        let model = NotchModel()
        model.enabledFeatures = Set(MorphGlassFeature.allCases)
        model.setTopBarSlotMode(.auto)
        
        // Forms is not in topBarFeatures
        XCTAssertFalse(model.topBarFeatures.contains(.forms))
        XCTAssertTrue(model.isFormContextAwareEnabled)
        
        // Simulate form detection
        model.formTracker.isFormDetected = true
        XCTAssertTrue(model.isBackgroundFormActive)
        
        // When context-aware form detection is disabled, it does not activate
        model.setFormContextAwareEnabled(false)
        XCTAssertFalse(model.isFormContextAwareEnabled)
        XCTAssertFalse(model.isBackgroundFormActive)
    }
    
    func testResetFeatureUsageStats() {
        let model = NotchModel()
        for _ in 0..<100 {
            model.recordFeatureUsage(.forms)
        }
        XCTAssertGreaterThan(model.featureUsageCount(for: .forms), 100)
        
        model.resetFeatureUsageStats()
        XCTAssertEqual(model.featureUsageCount(for: .forms), NotchModel.defaultFeatureUsageBaselines[.forms])
        XCTAssertEqual(model.featureUsageCount(for: .timer), NotchModel.defaultFeatureUsageBaselines[.timer])
    }
    
    func testAllFeaturesHaveDistinctDefaultColors() {
        let colors = MorphGlassFeature.allCases.map { $0.tintColorHex.lowercased() }
        let uniqueColors = Set(colors)
        
        // Every single feature must have a unique default color
        XCTAssertEqual(uniqueColors.count, MorphGlassFeature.allCases.count, "Each feature must have its own distinct default color without collision")
        
        // Drops must not collide with Calendar
        XCTAssertNotEqual(MorphGlassFeature.drops.tintColorHex.lowercased(), MorphGlassFeature.calendar.tintColorHex.lowercased())
    }
}
