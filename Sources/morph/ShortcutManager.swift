import Cocoa
import Carbon.HIToolbox

/// Minimal global & local shortcut manager for Morph's Spotlight floating bar (`⌘⇧M`).
@MainActor
public final class ShortcutManager: NSObject, ObservableObject {
    public static let shared = ShortcutManager()

    public weak var model: NotchModel?
    public weak var controller: MorphController?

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

    // MARK: - Minimal Main Menu (supports standard text editing in Spotlight bar)

    public func setupMainMenu() {
        let mainMenu = NSMenu(title: "MorphMainMenu")

        let appMenuItem = NSMenuItem()
        let appMenu = NSMenu(title: "Morph")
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

    private func handleLocalKeyDown(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)

        // ⌘⇧M toggles the Spotlight bar
        if event.keyCode == UInt16(kVK_ANSI_M) && flags == [.command, .shift] {
            controller?.toggleAgentPopup()
            return true
        }

        guard let controller = controller, controller.isAgentPopupOpen else {
            return false
        }

        // Esc dismisses
        if event.keyCode == UInt16(kVK_Escape) && flags.isEmpty {
            controller.dismissAgentPopup()
            return true
        }

        // ⌘W dismisses
        if event.keyCode == UInt16(kVK_ANSI_W) && flags == .command {
            controller.dismissAgentPopup()
            return true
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

    @objc private func quitApp() {
        NSApplication.shared.terminate(nil)
    }
}
