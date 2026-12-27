import Cocoa
import Carbon.HIToolbox

/// Minimal global & local shortcut manager for Morph's Spotlight floating bar (`⌘⇧M`).
@MainActor
public final class ShortcutManager: NSObject, ObservableObject {
    public static let shared = ShortcutManager()

    public weak var model: NotchModel?
    public weak var controller: MorphController?
    public private(set) var mainMenu: NSMenu?

    private var localKeyMonitor: Any?
    private var hotKeyHandlerRef: EventHandlerRef?
    private var primaryHotKeyRef: EventHotKeyRef?
    private var secondaryHotKeyRef: EventHotKeyRef?

    public override init() {
        super.init()
    }

    public func configure(model: NotchModel, controller: MorphController? = nil) {
        self.model = model
        self.controller = controller
        setupMainMenu()
        setupKeyboardMonitors()
        setupCarbonHotKeys()
    }

    public func removeMonitors() {
        if let local = localKeyMonitor {
            NSEvent.removeMonitor(local)
            localKeyMonitor = nil
        }
        removeCarbonHotKeys()
    }

    // MARK: - Minimal Main Menu (supports standard text editing & window shortcuts)

    public func setupMainMenu() {
        let mainMenu = NSMenu(title: "MorphMainMenu")

        let appMenuItem = NSMenuItem()
        let appMenu = NSMenu(title: "Morph")
        let settingsItem = NSMenuItem(title: "Settings...", action: #selector(openSettings), keyEquivalent: ",")
        settingsItem.target = self
        appMenu.addItem(settingsItem)
        appMenu.addItem(NSMenuItem.separator())
        let quitItem = NSMenuItem(title: "Quit Morph", action: #selector(quitApp), keyEquivalent: "q")
        quitItem.target = self
        appMenu.addItem(quitItem)
        appMenuItem.submenu = appMenu
        mainMenu.addItem(appMenuItem)

        let editMenuItem = NSMenuItem()
        let editMenu = NSMenu(title: "Edit")
        editMenu.addItem(withTitle: "Undo", action: NSSelectorFromString("undo:"), keyEquivalent: "z")
        let redoItem = NSMenuItem(title: "Redo", action: NSSelectorFromString("redo:"), keyEquivalent: "Z")
        redoItem.keyEquivalentModifierMask = [.command, .shift]
        editMenu.addItem(redoItem)
        editMenu.addItem(NSMenuItem.separator())
        editMenu.addItem(withTitle: "Cut", action: NSSelectorFromString("cut:"), keyEquivalent: "x")
        editMenu.addItem(withTitle: "Copy", action: NSSelectorFromString("copy:"), keyEquivalent: "c")
        editMenu.addItem(withTitle: "Paste", action: NSSelectorFromString("paste:"), keyEquivalent: "v")
        editMenu.addItem(withTitle: "Select All", action: NSSelectorFromString("selectAll:"), keyEquivalent: "a")
        editMenuItem.submenu = editMenu
        mainMenu.addItem(editMenuItem)

        let windowMenuItem = NSMenuItem()
        let windowMenu = NSMenu(title: "Window")
        let closeItem = NSMenuItem(title: "Close Window", action: #selector(closeActiveWindow), keyEquivalent: "w")
        closeItem.target = self
        windowMenu.addItem(closeItem)
        windowMenuItem.submenu = windowMenu
        mainMenu.addItem(windowMenuItem)

        self.mainMenu = mainMenu
        if !MorphEnvironment.isTestingEnvironment {
            NSApp.mainMenu = mainMenu
        }
    }

    // MARK: - Local Key Monitor

    private func setupKeyboardMonitors() {
        guard !MorphEnvironment.isTestingEnvironment else { return }
        if let existing = localKeyMonitor {
            NSEvent.removeMonitor(existing)
        }
        localKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self = self else { return event }
            return self.handleLocalKeyDown(event) ? nil : event
        }
    }

    /// Routes local keyboard shortcuts across Spotlight, Settings, and the Virtual Computer window.
    /// `keyWindow` is injectable for deterministic unit testing.
    public func handleLocalKeyDown(_ event: NSEvent, keyWindow: NSWindow? = NSApp?.keyWindow) -> Bool {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)

        // ⌘⇧M toggles the Spotlight bar
        if event.keyCode == UInt16(kVK_ANSI_M) && flags == [.command, .shift] {
            controller?.toggleAgentPopup()
            return true
        }

        // ⌘, opens Settings
        if event.keyCode == UInt16(kVK_ANSI_Comma) && flags == .command {
            controller?.presentConnectorsSettings()
            return true
        }

        // ⌘. stops an active run
        if event.keyCode == UInt16(kVK_ANSI_Period) && flags == .command {
            if let runner = controller?.model.agentRunner, runner.isRunning {
                runner.cancel()
                return true
            }
            return false
        }

        // ⌘W closes whichever Morph window is currently key
        if event.keyCode == UInt16(kVK_ANSI_W) && flags == .command {
            if let controller = controller, controller.isAgentPopupOpen, keyWindow === controller.panel {
                controller.dismissAgentPopup()
                return true
            }
            if let keyWindow {
                keyWindow.performClose(nil)
                return true
            }
            if let controller = controller, controller.isAgentPopupOpen {
                controller.dismissAgentPopup()
                return true
            }
            return false
        }

        // Esc only dismisses Spotlight when the Spotlight panel itself is the key window
        if event.keyCode == UInt16(kVK_Escape) && flags.isEmpty {
            if let controller = controller, controller.isAgentPopupOpen, keyWindow === controller.panel {
                controller.dismissAgentPopup()
                return true
            }
            return false
        }

        return false
    }

    // MARK: - Global Carbon Hotkeys (⌘⇧M and ⌥Space)

    private func setupCarbonHotKeys() {
        guard !MorphEnvironment.isTestingEnvironment else { return }
        removeCarbonHotKeys()

        var eventType = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )

        let status = InstallEventHandler(
            GetApplicationEventTarget(),
            { (_, event, userData) -> OSStatus in
                guard let userData = userData, let event = event else { return OSStatus(eventNotHandledErr) }
                var hotKeyID = EventHotKeyID()
                let err = GetEventParameter(
                    event,
                    EventParamName(kEventParamDirectObject),
                    EventParamType(typeEventHotKeyID),
                    nil,
                    MemoryLayout<EventHotKeyID>.size,
                    nil,
                    &hotKeyID
                )
                guard err == noErr else { return err }

                let manager = Unmanaged<ShortcutManager>.fromOpaque(userData).takeUnretainedValue()
                Task { @MainActor in
                    manager.handleHotKey(id: hotKeyID.id)
                }
                return noErr
            },
            1,
            &eventType,
            Unmanaged.passUnretained(self).toOpaque(),
            &hotKeyHandlerRef
        )

        guard status == noErr else { return }

        // Primary: ⌘⇧M
        let primaryID = EventHotKeyID(signature: OSType(0x4D525048), id: 1) // 'MRPH'
        RegisterEventHotKey(
            UInt32(kVK_ANSI_M),
            UInt32(cmdKey | shiftKey),
            primaryID,
            GetApplicationEventTarget(),
            0,
            &primaryHotKeyRef
        )

        // Secondary: ⌥Space
        let secondaryID = EventHotKeyID(signature: OSType(0x4D525048), id: 2)
        RegisterEventHotKey(
            UInt32(kVK_Space),
            UInt32(optionKey),
            secondaryID,
            GetApplicationEventTarget(),
            0,
            &secondaryHotKeyRef
        )
    }

    private func handleHotKey(id: UInt32) {
        if id == 1 || id == 2 {
            controller?.toggleAgentPopup()
        }
    }

    private func removeCarbonHotKeys() {
        if let ref = primaryHotKeyRef {
            UnregisterEventHotKey(ref)
            primaryHotKeyRef = nil
        }
        if let ref = secondaryHotKeyRef {
            UnregisterEventHotKey(ref)
            secondaryHotKeyRef = nil
        }
        if let handler = hotKeyHandlerRef {
            RemoveEventHandler(handler)
            hotKeyHandlerRef = nil
        }
    }

    @objc private func openSettings() {
        controller?.presentConnectorsSettings()
    }

    @objc private func closeActiveWindow() {
        let keyWindow = NSApp?.keyWindow
        if let controller = controller, controller.isAgentPopupOpen, keyWindow === controller.panel {
            controller.dismissAgentPopup()
            return
        }
        keyWindow?.performClose(nil)
    }

    @objc private func quitApp() {
        NSApplication.shared.terminate(nil)
    }
}
