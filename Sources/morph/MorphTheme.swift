import SwiftUI
import AppKit
import Combine

/// Tactile trackpad haptic feedback engine for macOS Force Touch trackpads.
/// Automatically suppresses hardware actuator calls when running inside the test suite
/// while recording invocation counts for deterministic verification.
@MainActor
public enum MorphHaptics {
    public static private(set) var lastPerformedFeedbackCount: Int = 0
    
    public static func resetTestCounter() {
        lastPerformedFeedbackCount = 0
    }
    
    /// Subtle detent click for rotary dial increments, scrubbers, and alignment snaps.
    public static func alignment() {
        lastPerformedFeedbackCount += 1
        guard !MorphEnvironment.isTestingEnvironment else { return }
        NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .default)
    }
    
    /// Distinct tactile step for tab transitions, mode changes, and pin toggles.
    public static func levelChange() {
        lastPerformedFeedbackCount += 1
        guard !MorphEnvironment.isTestingEnvironment else { return }
        NSHapticFeedbackManager.defaultPerformer.perform(.levelChange, performanceTime: .default)
    }
    
    /// Crisp confirmation tap for completed actions, clipboard copies, and mascot impulses.
    public static func generic() {
        lastPerformedFeedbackCount += 1
        guard !MorphEnvironment.isTestingEnvironment else { return }
        NSHapticFeedbackManager.defaultPerformer.perform(.generic, performanceTime: .default)
    }
}

/// Supported appearance modes for Morph.
public enum MorphThemeMode: String, CaseIterable, Identifiable {
    case dark = "Dark"
    case light = "Light"
    case system = "System"
    
    public var id: String { rawValue }
    
    public var iconName: String {
        switch self {
        case .dark: return "moon.fill"
        case .light: return "sun.max.fill"
        case .system: return "circle.lefthalf.filled"
        }
    }
}

/// Central design system theme provider for Morph, synthesizing Apple macOS Sequoia
/// precision glassmorphism and Google Material 3 tonal elevation across Dark Obsidian
/// and Light Ceramic modes.
@MainActor
public final class MorphTheme: ObservableObject {
    public static let shared = MorphTheme()
    
    private let kThemeModeKey = "MorphThemeMode"
    private let userDefaults: UserDefaults?
    
    @Published public var mode: MorphThemeMode {
        didSet {
            userDefaults?.set(mode.rawValue, forKey: kThemeModeKey)
            updateEffectiveAppearance()
        }
    }
    
    @Published public private(set) var isDark: Bool = true
    
    private var cancellables = Set<AnyCancellable>()
    
    public init(userDefaults: UserDefaults? = MorphEnvironment.isTestingEnvironment ? nil : .standard) {
        self.userDefaults = userDefaults
        let saved = userDefaults?.string(forKey: kThemeModeKey)
        let initialMode = saved.flatMap(MorphThemeMode.init(rawValue:)) ?? .dark
        self.mode = initialMode

        updateEffectiveAppearance()
        observeSystemThemeChanges()
    }
    
    public func toggleTheme() {
        if isDark {
            mode = .light
        } else {
            mode = .dark
        }
        MorphHaptics.levelChange()
    }
    
    public func setMode(_ newMode: MorphThemeMode) {
        mode = newMode
    }
    
    private func updateEffectiveAppearance() {
        switch mode {
        case .dark:
            isDark = true
        case .light:
            isDark = false
        case .system:
            if let appearance = NSApp?.effectiveAppearance ?? NSAppearance.currentDrawing() as NSAppearance? {
                isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            } else {
                isDark = true
            }
        }
    }
    
    private func observeSystemThemeChanges() {
        DistributedNotificationCenter.default().publisher(for: Notification.Name("AppleInterfaceThemeChangedNotification"))
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                guard let self = self, self.mode == .system else { return }
                self.updateEffectiveAppearance()
            }
            .store(in: &cancellables)
    }
    
    // MARK: - Semantic Color System (Monochrome Obsidian & Smoked Graphite)
    
    /// Canvas root background
    public var canvasBackground: Color {
        isDark ? Color(red: 0.039, green: 0.039, blue: 0.047) // #0A0A0C Obsidian
               : Color(red: 0.969, green: 0.969, blue: 0.976) // #F7F7F9 Alabaster
    }
    
    /// Secondary container background (Smoked Graphite)
    public var canvasSecondary: Color {
        isDark ? Color(red: 0.075, green: 0.075, blue: 0.086) // #131316
               : Color(red: 0.937, green: 0.937, blue: 0.953) // #EFEFF3
    }
    
    /// Standard card / panel surface
    public var cardBackground: Color {
        isDark ? Color.white.opacity(0.16)
               : Color.white.opacity(0.24)
    }
    
    /// Subtle card surface for secondary controls
    public var cardBackgroundSubtle: Color {
        isDark ? Color.white.opacity(0.10)
               : Color.white.opacity(0.14)
    }
    
    /// Elevated surface for focused / hovered elements
    public var cardBackgroundElevated: Color {
        isDark ? Color.white.opacity(0.22)
               : Color.white.opacity(0.32)
    }
    
    /// Specular perimeter hairline border
    public var hairlineBorder: Color {
        isDark ? Color.white.opacity(0.12)
               : Color(red: 0.08, green: 0.085, blue: 0.11).opacity(0.10)
    }
    
    /// Inset separator hairline
    public var hairlineSubtle: Color {
        isDark ? Color.white.opacity(0.055)
               : Color.black.opacity(0.055)
    }
    
    /// Active element perimeter highlight
    public var activeBorder: Color {
        isDark ? Color.white.opacity(0.24)
               : Color.black.opacity(0.22)
    }
    
    /// Primary high-contrast text
    public var textPrimary: Color {
        isDark ? Color.white.opacity(0.94)
               : Color(red: 0.07, green: 0.07, blue: 0.09)
    }
    
    /// Secondary descriptive text
    public var textSecondary: Color {
        isDark ? Color.white.opacity(0.60)
               : Color(red: 0.07, green: 0.07, blue: 0.09).opacity(0.68)
    }
    
    /// Tertiary / placeholder / unit label text
    public var textTertiary: Color {
        isDark ? Color.white.opacity(0.50)
               : Color(red: 0.07, green: 0.07, blue: 0.09).opacity(0.56)
    }
    
    /// Active pill button fill (high-contrast monochrome)
    public var activePillBackground: Color {
        isDark ? Color.white
               : Color(red: 0.08, green: 0.08, blue: 0.10)
    }
    
    /// Active pill button text
    public var activePillText: Color {
        isDark ? Color(red: 0.04, green: 0.04, blue: 0.05)
               : Color.white
    }
    
    /// Inactive pill button fill
    public var inactivePillBackground: Color {
        isDark ? Color.white.opacity(0.06)
               : Color.black.opacity(0.055)
    }
    
    /// Inactive pill button text
    public var inactivePillText: Color {
        isDark ? Color.white.opacity(0.68)
               : Color(red: 0.07, green: 0.07, blue: 0.09).opacity(0.70)
    }
    
    /// Ambient window shadow color
    public var windowShadow: Color {
        isDark ? Color.black.opacity(0.65)
               : Color.black.opacity(0.16)
    }
    
    /// Monochromatic badge surface for status pills and extension tags
    public var badgeBackground: Color {
        isDark ? Color.white.opacity(0.10)
               : Color.black.opacity(0.07)
    }
    
    /// High-legibility monochromatic badge label color
    public var badgeText: Color {
        isDark ? Color.white.opacity(0.90)
               : Color(red: 0.07, green: 0.07, blue: 0.09).opacity(0.90)
    }
    
    /// Interactive hover highlight surface
    public var elevatedHoverBackground: Color {
        isDark ? Color.white.opacity(0.14)
               : Color.black.opacity(0.10)
    }
    
    /// Crisp focus ring border for active text inputs and command palettes
    public var focusRingBorder: Color {
        isDark ? Color.white.opacity(0.36)
               : Color.black.opacity(0.32)
    }
    
    /// Recessed well background for text editors and search inputs
    public var surfaceInset: Color {
        isDark ? Color.black.opacity(0.34)
               : Color.black.opacity(0.04)
    }

    /// Dynamic Notch Island continuous corner radius
    public let spotlightCornerRadius: CGFloat = 22

    /// Spotlight glass tint opacity over NSVisualEffectView vibrancy (deep notch-matched obsidian in dark mode)
    public var spotlightGlassOverlayOpacity: Double {
        isDark ? 0.76 : 0.70
    }

    /// Subtle 1pt top-edge specular inner highlight for Apple-style glass panels
    public var spotlightSpecularHighlight: LinearGradient {
        LinearGradient(
            colors: [
                isDark ? Color.white.opacity(0.28) : Color.white.opacity(0.75),
                Color.clear,
                Color.clear
            ],
            startPoint: .top,
            endPoint: .bottom
        )
    }

    /// Muted semantic warning tint (permissions / sign-in prompts only)
    public var semanticWarning: Color {
        isDark ? Color(red: 0.90, green: 0.63, blue: 0.05)
               : Color(red: 0.76, green: 0.49, blue: 0.02)
    }

    /// Muted semantic error tint (failures only)
    public var semanticError: Color {
        isDark ? Color(red: 0.90, green: 0.28, blue: 0.30)
               : Color(red: 0.80, green: 0.18, blue: 0.20)
    }

    // MARK: - Liquid Glass Island Tokens

    /// Vertical padding for rows inside the Dynamic Island and settings cards.
    public let rowVerticalPadding: CGFloat = 9

    /// Strictly monochrome/neutral surface tint for the Dynamic Island.
    public var islandSurfaceColor: Color {
        isDark ? Color(red: 0.075, green: 0.082, blue: 0.118)
               : Color(red: 0.96, green: 0.965, blue: 0.98)
    }

    /// Opacity of the Dynamic Island glass surface overlay.
    public var islandBlurOpacity: Double {
        isDark ? 0.18 : 0.24
    }

    /// Monochrome live-activity pulse indicator color.
    public var liveActivityPulseColor: Color {
        isDark ? Color.white.opacity(0.85)
               : Color.black.opacity(0.75)
    }

    /// Subtle inner top-edge glass sheen without milky haze.
    public var islandTopSheen: LinearGradient {
        LinearGradient(
            stops: [
                .init(color: Color.white.opacity(isDark ? 0.02 : 0.06), location: 0.0),
                .init(color: .clear, location: 0.25)
            ],
            startPoint: .top,
            endPoint: .bottom
        )
    }

    /// Subtle liquid-glass specular rim gradient for the Dynamic Island perimeter.
    public var islandSpecularRim: LinearGradient {
        LinearGradient(
            colors: [
                Color.white.opacity(isDark ? 0.36 : 0.75),
                Color.white.opacity(isDark ? 0.12 : 0.25),
                isDark ? Color.white.opacity(0.06) : Color.black.opacity(0.08)
            ],
            startPoint: .top,
            endPoint: .bottom
        )
    }
}

#if compiler(>=6.2)
@available(macOS 26.0, *)
private final class NonInteractiveGlassEffectView: NSGlassEffectView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
#endif

private final class NonInteractiveVisualEffectView: NSVisualEffectView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

public struct MorphVisualEffectBlur: NSViewRepresentable {
    public let material: NSVisualEffectView.Material
    public let blendingMode: NSVisualEffectView.BlendingMode
    public let isDark: Bool
    public let cornerRadius: CGFloat
    public let preferLightweight: Bool

    public init(
        material: NSVisualEffectView.Material = .underWindowBackground,
        blendingMode: NSVisualEffectView.BlendingMode = .behindWindow,
        isDark: Bool,
        cornerRadius: CGFloat = 22,
        preferLightweight: Bool = false
    ) {
        self.material = material
        self.blendingMode = blendingMode
        self.isDark = isDark
        self.cornerRadius = cornerRadius
        self.preferLightweight = preferLightweight
    }

    public func makeNSView(context: Context) -> NSView {
        #if compiler(>=6.2)
        if !preferLightweight, #available(macOS 26.0, *) {
            let glassView = NonInteractiveGlassEffectView()
            glassView.style = .clear
            glassView.tintColor = isDark
                ? NSColor(red: 0.075, green: 0.082, blue: 0.118, alpha: 0.52)
                : NSColor(white: 0.98, alpha: 0.45)
            glassView.cornerRadius = cornerRadius
            glassView.appearance = NSAppearance(named: isDark ? .darkAqua : .aqua)
            return glassView
        }
        #endif
        let view = NonInteractiveVisualEffectView()
        view.material = material
        view.blendingMode = blendingMode
        view.state = .active
        view.alphaValue = preferLightweight ? 0.65 : 0.42
        view.appearance = NSAppearance(named: isDark ? .darkAqua : .aqua)
        return view
    }

    public func updateNSView(_ nsView: NSView, context: Context) {
        #if compiler(>=6.2)
        if !preferLightweight, #available(macOS 26.0, *), let glassView = nsView as? NSGlassEffectView {
            glassView.style = .clear
            glassView.tintColor = isDark
                ? NSColor(red: 0.075, green: 0.082, blue: 0.118, alpha: 0.52)
                : NSColor(white: 0.98, alpha: 0.45)
            glassView.cornerRadius = cornerRadius
            glassView.appearance = NSAppearance(named: isDark ? .darkAqua : .aqua)
            return
        }
        #endif
        if let effectView = nsView as? NSVisualEffectView {
            effectView.material = material
            effectView.blendingMode = blendingMode
            effectView.state = .active
            effectView.alphaValue = preferLightweight ? 0.65 : 0.42
            effectView.appearance = NSAppearance(named: isDark ? .darkAqua : .aqua)
        }
    }
}

/// Offscreen SwiftUI-to-PNG snapshot renderer for headless visual verification.
/// Renders via `NSHostingView` and `cacheDisplay(in:to:)` without creating or ordering an `NSWindow`.
public enum MorphSnapshotRenderer {
    @MainActor
    public static func renderPNG<V: View>(
        _ view: V,
        size: CGSize,
        colorScheme: ColorScheme? = nil
    ) -> Data? {
        guard size.width > 0, size.height > 0 else { return nil }

        let wrappedView: AnyView
        if let colorScheme {
            wrappedView = AnyView(view.preferredColorScheme(colorScheme))
        } else {
            wrappedView = AnyView(view)
        }

        let hostingView = NSHostingView(rootView: wrappedView)
        hostingView.frame = NSRect(origin: .zero, size: size)
        if let colorScheme {
            hostingView.appearance = NSAppearance(named: colorScheme == .dark ? .darkAqua : .aqua)
        }
        hostingView.layoutSubtreeIfNeeded()

        let bounds = hostingView.bounds
        guard let rep = hostingView.bitmapImageRepForCachingDisplay(in: bounds) else {
            return nil
        }
        hostingView.cacheDisplay(in: bounds, to: rep)
        return rep.representation(using: .png, properties: [:])
    }
}
