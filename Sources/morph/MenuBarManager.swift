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
                button.toolTip = "Morph — Virtual Computer Agent (⌘⇧M)"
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
            model.agentRunner.$selectedModelDisplayName.map { _ in () }.eraseToAnyPublisher(),
            model.agentRunner.$activeBackendName.map { _ in () }.eraseToAnyPublisher(),
            model.agentRunner.$backendState.map { _ in () }.eraseToAnyPublisher(),
            model.agentRunner.$isRunning.map { _ in () }.eraseToAnyPublisher(),
            MorphSandboxBrowser.shared.$isVirtualComputerVisible.map { _ in () }.eraseToAnyPublisher()
        ])
        .receive(on: RunLoop.main)
        .sink { [weak self] in
            self?.rebuildMenu()
        }
        .store(in: &cancellables)
    }

    public func rebuildMenu() {
        let menu = NSMenu()

        let titleItem = NSMenuItem(title: "Morph — Virtual Computer Agent", action: nil, keyEquivalent: "")
        titleItem.isEnabled = false
        menu.addItem(titleItem)

        let backendName = model.agentRunner.activeBackendName.isEmpty ? "Muse" : model.agentRunner.activeBackendName
        let statusText: String
        if model.agentRunner.isRunning {
            statusText = "\(backendName) • Running"
        } else {
            switch model.agentRunner.backendState {
            case .ready(let readyBackend, _, _):
                let name = readyBackend.isEmpty ? backendName : readyBackend
                statusText = "\(name) • Ready"
            case .checking:
                statusText = "\(backendName) • Checking..."
            case .starting:
                statusText = "\(backendName) • Starting..."
            case .offline(let offlineBackend, _, _):
                let name = offlineBackend.isEmpty ? backendName : offlineBackend
                statusText = "\(name) • Offline"
            case .unknown:
                statusText = model.agentRunner.isOllamaReachable ? "\(backendName) • Ready" : "\(backendName) • Offline"
            }
        }
        let shortModel = model.agentRunner.selectedModelDisplayName.isEmpty
            ? MuseBackend.formatDisplayName(model.agentRunner.selectedModel)
            : model.agentRunner.selectedModelDisplayName
        let modelStatusTitle = shortModel.isEmpty ? statusText : "\(statusText) · \(shortModel)"
        let modelStatusItem = NSMenuItem(
            title: modelStatusTitle,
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

        let isVirtualComputerVisible = MorphSandboxBrowser.shared.isVirtualComputerVisible
        let virtualComputerItem = NSMenuItem(
            title: isVirtualComputerVisible ? "Hide Virtual Computer" : "Show Virtual Computer",
            action: #selector(toggleVirtualComputer),
            keyEquivalent: ""
        )
        virtualComputerItem.target = self
        menu.addItem(virtualComputerItem)

        let settingsItem = NSMenuItem(
            title: "Settings...",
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

    @objc private func toggleVirtualComputer() {
        MorphSandboxBrowser.shared.setVirtualComputerVisible(!MorphSandboxBrowser.shared.isVirtualComputerVisible)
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
