import Cocoa
import SwiftUI
import Combine

/// Minimal state model for Morph's Spotlight-style floating bar and Polar agent runner.
@MainActor
public final class NotchModel: ObservableObject {
    @Published public var isCommandBarPresented: Bool = false
    @Published public var theme: MorphTheme = MorphTheme.shared
    @Published public var agentRunner: AgentRunner = AgentRunner()

    private var cancellables = Set<AnyCancellable>()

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
