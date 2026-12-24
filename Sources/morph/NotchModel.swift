import Cocoa
import SwiftUI
import Combine

/// A persisted, user-chosen anchor for the Spotlight floating bar.
///
/// `x` is the bar's left edge and `top` is its top edge, both in Cocoa screen
/// coordinates (origin at bottom-left). We store the *top* edge rather than the
/// frame origin so that the bar's top stays fixed as it expands and collapses
/// vertically when the agent shows execution steps or results.
public struct SpotlightAnchor: Codable, Equatable, Sendable {
    public let x: CGFloat
    public let top: CGFloat

    public init(x: CGFloat, top: CGFloat) {
        self.x = x
        self.top = top
    }
}

/// Minimal state model for Morph's Spotlight-style floating bar and Morph agent runner.
@MainActor
public final class NotchModel: ObservableObject {
    @Published public var isCommandBarPresented: Bool = false
    @Published public var theme: MorphTheme = MorphTheme.shared
    @Published public var agentRunner: AgentRunner = AgentRunner()

    private var cancellables = Set<AnyCancellable>()

    /// User-chosen Spotlight bar position (top-left anchor). `nil` means "use the
    /// default centered-near-top position." Persisted to `UserDefaults` so the bar
    /// stays wherever the user left it across launches.
    private var spotlightAnchor: SpotlightAnchor?
    private static let spotlightAnchorDefaultsKey = "com.morph.spotlight.anchor"

    /// The current anchor, read by the controller when positioning the panel.
    public var spotlightAnchorValue: SpotlightAnchor? { spotlightAnchor }

    public init() {
        agentRunner.objectWillChange
            .sink { [weak self] _ in
                self?.objectWillChange.send()
            }
            .store(in: &cancellables)

        theme.objectWillChange
            .sink { [weak self] _ in
                self?.objectWillChange.send()
            }
            .store(in: &cancellables)

        // Restore a previously dragged position. Suppressed in the test harness so
        // tests start from a clean, centered baseline.
        if !MorphEnvironment.isTestingEnvironment,
           let data = UserDefaults.standard.data(forKey: Self.spotlightAnchorDefaultsKey),
           let anchor = try? JSONDecoder().decode(SpotlightAnchor.self, from: data) {
            spotlightAnchor = anchor
        }
    }

    /// Sets the bar's anchor and (outside the test harness) persists it to `UserDefaults`.
    /// The in-memory value is always updated so callers in tests still observe it.
    public func setSpotlightAnchor(_ anchor: SpotlightAnchor?) {
        spotlightAnchor = anchor
        guard !MorphEnvironment.isTestingEnvironment else { return }
        if let anchor = anchor,
           let data = try? JSONEncoder().encode(anchor) {
            UserDefaults.standard.set(data, forKey: Self.spotlightAnchorDefaultsKey)
        } else {
            UserDefaults.standard.removeObject(forKey: Self.spotlightAnchorDefaultsKey)
        }
    }

    /// Clears a custom position so the bar returns to the default centered layout.
    public func resetSpotlightPosition() {
        setSpotlightAnchor(nil)
    }

    public var isAgentPopupIdle: Bool {
        agentRunner.steps.isEmpty
            && agentRunner.pendingApproval == nil
            && agentRunner.finalAnswer == nil
            && (agentRunner.errorMessage?.isEmpty ?? true)
            && !agentRunner.isRunning
    }

    public var agentPopupHeight: CGFloat {
        isAgentPopupIdle ? 68 : 440
    }

    public func toggleTheme() {
        theme.toggleTheme()
    }

    public func openCommandBar() {
        isCommandBarPresented = true
    }

    public func closeCommandBar() {
        isCommandBarPresented = false
    }

    public func toggleCommandBar() {
        isCommandBarPresented.toggle()
    }
}
