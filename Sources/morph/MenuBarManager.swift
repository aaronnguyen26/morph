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
                button.imagePosition = .imageLeft
                button.toolTip = "Morph — Virtual Computer Agent (⌘J)"
            }
        }
        // Always build the menu (including in tests) so currentMenu is usable;
        // only the status-bar item itself is suppressed in the test harness.
        rebuildMenu()
    }

    private func observeModel() {
        let activeRunnerChanges = model.$agentRunner
            .map { runner in
                Publishers.MergeMany([
                    Just(()).eraseToAnyPublisher(),
                    runner.$backendState.map { _ in () }.eraseToAnyPublisher(),
                    runner.$isOllamaReachable.map { _ in () }.eraseToAnyPublisher(),
                    runner.$isRunning.map { _ in () }.eraseToAnyPublisher(),
                    runner.$isAwaitingSignIn.map { _ in () }.eraseToAnyPublisher()
                ])
            }
            .switchToLatest()
            .eraseToAnyPublisher()

        Publishers.MergeMany([
            model.$isCommandBarPresented.map { _ in () }.eraseToAnyPublisher(),
            model.$hasUnreadCompletion.map { _ in () }.eraseToAnyPublisher(),
            model.theme.$mode.map { _ in () }.eraseToAnyPublisher(),
            activeRunnerChanges,
            MorphSandboxBrowser.shared.$isVirtualComputerVisible.map { _ in () }.eraseToAnyPublisher()
        ])
        .receive(on: RunLoop.main)
        .sink { [weak self] in
            self?.rebuildMenu()
        }
        .store(in: &cancellables)
    }

    public func rebuildMenu() {
        updateStatusButton()

        let menu = NSMenu()

        let titleItem = NSMenuItem(title: "Morph — Virtual Computer Agent", action: nil, keyEquivalent: "")
        titleItem.isEnabled = false
        menu.addItem(titleItem)

        let statusText: String
        if model.agentRunner.isAwaitingSignIn {
            statusText = "Morph • Sign In Required"
        } else if model.agentRunner.isRunning {
            statusText = "Morph • Working"
        } else if model.hasUnreadCompletion {
            statusText = "Morph • Done"
        } else {
            switch model.agentRunner.backendState {
            case .ready:
                statusText = "Morph • Ready"
            case .checking, .starting:
                statusText = "Morph • Starting..."
            case .offline:
                statusText = "Morph • Offline"
            case .unknown:
                statusText = model.agentRunner.isOllamaReachable ? "Morph • Ready" : "Morph • Offline"
            }
        }
        let statusItem = NSMenuItem(
            title: statusText,
            action: nil,
            keyEquivalent: ""
        )
        statusItem.isEnabled = false
        menu.addItem(statusItem)

        menu.addItem(NSMenuItem.separator())

        let isOpen = controller.isAgentPopupOpen
        let openAgentItem = NSMenuItem(
            title: isOpen ? "Hide Morph (⌘J)" : "Open Morph (⌘J)",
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

        menu.addItem(NSMenuItem.separator())

        let quickWorkflows: [(title: String, prompt: String)] = [
            ("Summarize Current Page", "Summarize the current page in Virtual Computer."),
            ("Research & Compare", "Research and compare the top options on this topic."),
            ("Check Email / Inbox", "Check my inbox for unread or important emails.")
        ]
        for workflow in quickWorkflows {
            let item = NSMenuItem(
                title: workflow.title,
                action: #selector(runQuickWorkflow(_:)),
                keyEquivalent: ""
            )
            item.representedObject = workflow.prompt
            item.target = self
            menu.addItem(item)
        }

        menu.addItem(NSMenuItem.separator())

        let settingsItem = NSMenuItem(
            title: "Settings...",
            action: #selector(openConnectorsSettings),
            keyEquivalent: ","
        )
        settingsItem.target = self
        menu.addItem(settingsItem)

        let recenterItem = NSMenuItem(
            title: "Reset Bar Position",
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

    private func updateStatusButton() {
        guard let button = statusItem?.button else { return }
        if model.agentRunner.isAwaitingSignIn {
            button.image = NSImage(systemSymbolName: "lock.circle", accessibilityDescription: "Morph — Sign In Required")
            button.title = " Sign In"
        } else if model.agentRunner.isRunning {
            button.image = NSImage(systemSymbolName: "ellipsis.circle", accessibilityDescription: "Morph — Working")
            button.title = " Working"
        } else if model.hasUnreadCompletion {
            button.image = NSImage(systemSymbolName: "checkmark.circle", accessibilityDescription: "Morph — Done")
            button.title = " Done"
        } else {
            button.image = NSImage(systemSymbolName: "sparkles", accessibilityDescription: "Morph")
            button.title = ""
        }
    }

    public func teardown() {
        cancellables.removeAll()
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

    @objc private func runQuickWorkflow(_ sender: NSMenuItem) {
        guard let prompt = sender.representedObject as? String, !prompt.isEmpty else { return }
        controller.presentAgentPopup()
        _ = model.agentRunner.submit(goal: prompt)
        rebuildMenu()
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
