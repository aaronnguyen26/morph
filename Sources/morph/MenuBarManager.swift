import Cocoa
import SwiftUI
import Combine

@MainActor
public final class MenuBarManager: NSObject {
    private var statusItem: NSStatusItem?
    public private(set) var currentMenu: NSMenu?
    private let model: NotchModel
    private let controller: MorphController
    private var cancellables = Set<AnyCancellable>()

    public init(model: NotchModel, controller: MorphController) {
        self.model = model
        self.controller = controller
        super.init()
        setupStatusItem()
        observeModel()
    }

    private func setupStatusItem() {
        if !MorphEnvironment.isTestingEnvironment {
            let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
            self.statusItem = item

            if let button = item.button {
                button.image = NSImage(systemSymbolName: "sparkle", accessibilityDescription: "Morph")
                button.imagePosition = .imageLeft
                button.toolTip = "Morph — Second Brain & Agent (⌘⇧M)"
            }
        }
        // Always build the menu (including in tests) so currentMenu is usable;
        // only the status-bar item itself is suppressed in the test harness.
        rebuildMenu()
    }

    private func observeModel() {
        Publishers.MergeMany([
            model.$isCommandBarPresented.map { _ in () }.eraseToAnyPublisher(),
            model.theme.$mode.map { _ in () }.eraseToAnyPublisher(),
            model.agentRunner.$selectedModel.map { _ in () }.eraseToAnyPublisher(),
            model.agentRunner.$isRunning.map { _ in () }.eraseToAnyPublisher(),
            model.agentRunner.$isOllamaReachable.map { _ in () }.eraseToAnyPublisher()
        ])
        .receive(on: RunLoop.main)
        .sink { [weak self] in
            self?.rebuildMenu()
        }
        .store(in: &cancellables)
    }

    public func rebuildMenu() {
        let menu = NSMenu()

        let titleItem = NSMenuItem(title: "Morph Agent", action: nil, keyEquivalent: "")
        titleItem.isEnabled = false
        menu.addItem(titleItem)

        let statusText: String
        if model.agentRunner.isRunning {
            statusText = "Running"
        } else if model.agentRunner.isOllamaReachable {
            statusText = "Ready"
        } else {
            statusText = "Ollama Offline"
        }
        let modelSummary = model.agentRunner.selectedModel.isEmpty ? "No Model" : model.agentRunner.selectedModel
        let modelStatusItem = NSMenuItem(
            title: "Model: \(modelSummary) • \(statusText)",
            action: nil,
            keyEquivalent: ""
        )
        modelStatusItem.isEnabled = false
        menu.addItem(modelStatusItem)

        menu.addItem(NSMenuItem.separator())

        let isOpen = controller.isAgentPopupOpen
        let openAgentItem = NSMenuItem(
            title: isOpen ? "Hide Morph (⌘⇧M)" : "Open Morph (⌘⇧M)",
            action: #selector(toggleAgentPopup),
            keyEquivalent: ""
        )
        openAgentItem.target = self
        menu.addItem(openAgentItem)

        let settingsItem = NSMenuItem(
            title: "Connectors & Settings...",
            action: #selector(openConnectorsSettings),
            keyEquivalent: ","
        )
        settingsItem.target = self
        menu.addItem(settingsItem)

        let recenterItem = NSMenuItem(
            title: "Recenter Morph",
            action: #selector(recenterSpotlight),
            keyEquivalent: ""
        )
        recenterItem.target = self
        recenterItem.toolTip = "Move the Spotlight bar back to the default centered position"
        menu.addItem(recenterItem)

        menu.addItem(NSMenuItem.separator())

        let themeSubmenu = NSMenu()
        for tMode in MorphThemeMode.allCases {
            let item = NSMenuItem(
                title: tMode.rawValue,
                action: #selector(selectThemeMode(_:)),
                keyEquivalent: ""
            )
            item.state = (tMode == model.theme.mode) ? .on : .off
            item.representedObject = tMode
            item.target = self
            themeSubmenu.addItem(item)
        }
        let themeItem = NSMenuItem(title: "Appearance (\(model.theme.mode.rawValue))", action: nil, keyEquivalent: "")
        themeItem.submenu = themeSubmenu
        menu.addItem(themeItem)

        menu.addItem(NSMenuItem.separator())

        let quitItem = NSMenuItem(title: "Quit Morph", action: #selector(quitApp), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)

        self.currentMenu = menu
        self.statusItem?.menu = menu
    }

    public func teardown() {
        if let item = statusItem {
            NSStatusBar.system.removeStatusItem(item)
            statusItem = nil
        }
        currentMenu = nil
    }

    @objc private func toggleAgentPopup() {
        controller.toggleAgentPopup()
        rebuildMenu()
    }

    @objc private func openConnectorsSettings() {
        controller.presentConnectorsSettings()
    }

    @objc private func recenterSpotlight() {
        controller.recenterSpotlight()
    }

    @objc private func selectThemeMode(_ sender: NSMenuItem) {
        if let mode = sender.representedObject as? MorphThemeMode {
            model.theme.setMode(mode)
        }
    }

    @objc private func quitApp() {
        NSApplication.shared.terminate(nil)
    }
}
