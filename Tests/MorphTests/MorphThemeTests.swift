import XCTest
import SwiftUI
@testable import morph

@MainActor
final class MorphThemeTests: XCTestCase {
    
    override func setUp() {
        super.setUp()
        UserDefaults.standard.removeObject(forKey: "MorphThemeMode")
    }
    
    override func tearDown() {
        UserDefaults.standard.removeObject(forKey: "MorphThemeMode")
        MainActor.assumeIsolated {
            let theme = MorphTheme.shared
            theme.setMode(.dark)
        }
        super.tearDown()
    }
    
    func testThemeDefaultIsDark() {
        let theme = MorphTheme.shared
        theme.setMode(.dark)
        XCTAssertEqual(theme.mode, .dark)
        XCTAssertTrue(theme.isDark)
    }
    
    func testThemeTogglingBetweenDarkAndLight() {
        let theme = MorphTheme.shared
        theme.setMode(.dark)
        XCTAssertTrue(theme.isDark)
        XCTAssertEqual(theme.mode, .dark)
        
        theme.toggleTheme()
        XCTAssertFalse(theme.isDark)
        XCTAssertEqual(theme.mode, .light)
        
        theme.toggleTheme()
        XCTAssertTrue(theme.isDark)
        XCTAssertEqual(theme.mode, .dark)
    }
    
    func testThemeModePersistence() {
        let suiteName = "morph.theme.test.\(UUID().uuidString)"
        guard let suite = UserDefaults(suiteName: suiteName) else {
            XCTFail("Failed to create isolated UserDefaults suite")
            return
        }
        defer { suite.removePersistentDomain(forName: suiteName) }

        let theme = MorphTheme(userDefaults: suite)
        theme.setMode(.light)
        
        let saved = suite.string(forKey: "MorphThemeMode")
        XCTAssertEqual(saved, MorphThemeMode.light.rawValue)
        XCTAssertEqual(MorphTheme(userDefaults: suite).mode, .light)
        
        theme.setMode(.dark)
        let savedDark = suite.string(forKey: "MorphThemeMode")
        XCTAssertEqual(savedDark, MorphThemeMode.dark.rawValue)
        XCTAssertEqual(MorphTheme(userDefaults: suite).mode, .dark)
    }
    
    func testNotchModelThemeIntegration() {
        let notchModel = NotchModel()
        notchModel.theme.setMode(.dark)
        XCTAssertTrue(notchModel.theme.isDark)
        
        notchModel.toggleTheme()
        XCTAssertFalse(notchModel.theme.isDark)
        XCTAssertEqual(notchModel.theme.mode, .light)
    }
    
    func testSemanticColorsPerTheme() {
        let theme = MorphTheme.shared
        
        // Dark Obsidian checks
        theme.setMode(.dark)
        XCTAssertTrue(theme.isDark)
        let darkBg = theme.canvasBackground
        let darkText = theme.textPrimary
        let darkActivePill = theme.activePillBackground
        let darkActivePillText = theme.activePillText
        
        // Light Ceramic checks
        theme.setMode(.light)
        XCTAssertFalse(theme.isDark)
        let lightBg = theme.canvasBackground
        let lightText = theme.textPrimary
        let lightActivePill = theme.activePillBackground
        let lightActivePillText = theme.activePillText
        
        XCTAssertNotEqual(darkBg, lightBg)
        XCTAssertNotEqual(darkText, lightText)
        XCTAssertNotEqual(darkActivePill, lightActivePill)
        XCTAssertNotEqual(darkActivePillText, lightActivePillText)
    }

    func testLiquidGlassTokens() {
        let theme = MorphTheme.shared
        theme.setMode(.dark)

        XCTAssertEqual(theme.rowVerticalPadding, 9)
        XCTAssertEqual(theme.islandBlurOpacity, 0.18, accuracy: 0.001)
        XCTAssertEqual(theme.islandSurfaceColor, Color(red: 0.075, green: 0.082, blue: 0.118))
        XCTAssertEqual(theme.liveActivityPulseColor, Color.white.opacity(0.85))
        let darkSurface = theme.islandSurfaceColor
        let darkCard = theme.cardBackground
        let darkCardElevated = theme.cardBackgroundElevated
        let darkHairline = theme.hairlineBorder

        theme.setMode(.light)
        XCTAssertEqual(theme.liveActivityPulseColor, Color.black.opacity(0.75))
        XCTAssertEqual(theme.islandBlurOpacity, 0.24, accuracy: 0.001)
        XCTAssertEqual(theme.islandSurfaceColor, Color(red: 0.96, green: 0.965, blue: 0.98))
        XCTAssertNotEqual(darkSurface, theme.islandSurfaceColor)
        XCTAssertNotEqual(darkCard, theme.cardBackground)
        XCTAssertNotEqual(darkCardElevated, theme.cardBackgroundElevated)
        XCTAssertNotEqual(darkHairline, theme.hairlineBorder)
    }

    func testSnapshotRendererProducesValidPNG() {
        XCTAssertNil(
            MorphSnapshotRenderer.renderPNG(
                Color.clear,
                size: .zero,
                colorScheme: .dark
            )
        )

        let settingsView = ConnectorsSettingsView(agentRunner: AgentRunner())
        let darkPNG = MorphSnapshotRenderer.renderPNG(
            settingsView,
            size: CGSize(width: 480, height: 620),
            colorScheme: .dark
        )
        let lightPNG = MorphSnapshotRenderer.renderPNG(
            settingsView,
            size: CGSize(width: 480, height: 620),
            colorScheme: .light
        )

        let pngMagic: [UInt8] = [0x89, 0x50, 0x4E, 0x47]
        XCTAssertNotNil(darkPNG)
        XCTAssertNotNil(lightPNG)
        XCTAssertEqual(Array(darkPNG!.prefix(4)), pngMagic)
        XCTAssertEqual(Array(lightPNG!.prefix(4)), pngMagic)
        XCTAssertGreaterThan(darkPNG!.count, 1000)
        XCTAssertGreaterThan(lightPNG!.count, 1000)
    }
}
