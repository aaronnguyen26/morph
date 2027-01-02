import AppKit
import ApplicationServices
import CoreGraphics
import Darwin
import Foundation
import ImageIO
import Security
import ScreenCaptureKit
import UniformTypeIdentifiers
import Vision

/// Result of executing a desktop automation tool.
public struct AgentToolResult: Sendable, Equatable {
    public let success: Bool
    public let output: String
    public let images: [String]?

    public init(success: Bool, output: String, images: [String]? = nil) {
        self.success = success
        self.output = output
        self.images = images
    }
}

/// Snapshot of the current macOS screen, frontmost application, and pointer state.
public struct ScreenContextInfo: Sendable, Equatable {
    public let frontmostAppName: String?
    public let frontmostBundleID: String?
    public let screenBounds: CGRect
    public let mouseX: Double
    public let mouseY: Double
    public let accessibilityTrusted: Bool
    public let screenCaptureTrusted: Bool

    public init(
        frontmostAppName: String?,
        frontmostBundleID: String?,
        screenBounds: CGRect,
        mouseX: Double,
        mouseY: Double,
        accessibilityTrusted: Bool,
        screenCaptureTrusted: Bool = false
    ) {
        self.frontmostAppName = frontmostAppName
        self.frontmostBundleID = frontmostBundleID
        self.screenBounds = screenBounds
        self.mouseX = mouseX
        self.mouseY = mouseY
        self.accessibilityTrusted = accessibilityTrusted
        self.screenCaptureTrusted = screenCaptureTrusted
    }

    public var formattedSummary: String {
        let app = frontmostAppName ?? "Unknown"
        let bundle = frontmostBundleID ?? "unknown"
        return """
        frontmost_app: \(app) (\(bundle))
        screen_bounds: x=\(OSAutomationTools.safeInt(screenBounds.origin.x)), y=\(OSAutomationTools.safeInt(screenBounds.origin.y)), width=\(OSAutomationTools.safeInt(screenBounds.size.width)), height=\(OSAutomationTools.safeInt(screenBounds.size.height))
        mouse_position: x=\(OSAutomationTools.safeInt(mouseX)), y=\(OSAutomationTools.safeInt(mouseY))
        accessibility_trusted: \(accessibilityTrusted)
        screen_capture_trusted: \(screenCaptureTrusted)
        """
    }
}

/// Abstraction for macOS TCC Accessibility & Screen Recording checks/prompts so unit tests
/// can verify one-time prompt and probe-caching behavior without touching live system TCC.
public protocol PermissionProbeBackend: Sendable {
    func isAccessibilityTrusted() -> Bool
    @discardableResult
    func requestAccessibilityPrompt() -> Bool
    func preflightScreenCapture() -> Bool
    @discardableResult
    func requestScreenCapturePrompt() -> Bool
    func probeShareableContent() async -> Bool
}

/// Live macOS TCC backend using Accessibility and ScreenCaptureKit APIs.
public struct LivePermissionProbeBackend: PermissionProbeBackend {
    public init() {}

    public func isAccessibilityTrusted() -> Bool {
        guard !MorphEnvironment.isTestingEnvironment else { return false }
        return AXIsProcessTrusted()
    }

    @discardableResult
    public func requestAccessibilityPrompt() -> Bool {
        guard !MorphEnvironment.isTestingEnvironment else { return false }
        let options = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
        return AXIsProcessTrustedWithOptions(options)
    }

    public func preflightScreenCapture() -> Bool {
        guard !MorphEnvironment.isTestingEnvironment else { return false }
        return CGPreflightScreenCaptureAccess()
    }

    @discardableResult
    public func requestScreenCapturePrompt() -> Bool {
        guard !MorphEnvironment.isTestingEnvironment else { return false }
        return CGRequestScreenCaptureAccess()
    }

    public func probeShareableContent() async -> Bool {
        guard !MorphEnvironment.isTestingEnvironment else { return false }
        do {
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            return !content.displays.isEmpty
        } catch {
            return false
        }
    }
}

/// Coordinates Accessibility and Screen Recording permission detection, cached ScreenCaptureKit
/// probing, and one-time prompt gating so Morph never repeatedly prompts once granted.
public final class MorphPermissionCoordinator: @unchecked Sendable {
    public static let shared = MorphPermissionCoordinator()

    private static let screenCapturePromptedSignatureKey = "morph.permissions.promptedScreenCaptureSignature"
    private static let accessibilityPromptedSignatureKey = "morph.permissions.promptedAccessibilitySignature"

    private let backend: PermissionProbeBackend
    private let defaults: UserDefaults?
    private let signingRequirementProvider: @Sendable () -> String?
    private let lock = NSLock()
    private var cachedScreenCaptureTrusted: Bool?
    private var didPromptScreenCaptureInMemory = false
    private var didPromptAccessibilityInMemory = false

    public init(
        backend: PermissionProbeBackend = LivePermissionProbeBackend(),
        defaults: UserDefaults? = MorphEnvironment.isTestingEnvironment ? nil : .standard,
        signingRequirementProvider: @escaping @Sendable () -> String? = MorphPermissionCoordinator.liveSigningRequirement
    ) {
        self.backend = backend
        self.defaults = defaults
        self.signingRequirementProvider = signingRequirementProvider
    }

    /// Returns the running binary's designated code-signing requirement string so one-time
    /// prompt tokens remain stable across rebuilds with the same certificate while resetting
    /// cleanly if the app transitions from ad-hoc signing to a certificate-backed identity.
    public static func liveSigningRequirement() -> String? {
        guard !MorphEnvironment.isTestingEnvironment else { return nil }
        var code: SecCode?
        guard SecCodeCopySelf(SecCSFlags(), &code) == errSecSuccess, let code else {
            return nil
        }
        var staticCode: SecStaticCode?
        guard SecCodeCopyStaticCode(code, SecCSFlags(), &staticCode) == errSecSuccess, let staticCode else {
            return nil
        }
        var requirement: SecRequirement?
        guard SecCodeCopyDesignatedRequirement(staticCode, SecCSFlags(), &requirement) == errSecSuccess, let requirement else {
            return nil
        }
        var reqString: CFString?
        guard SecRequirementCopyString(requirement, SecCSFlags(), &reqString) == errSecSuccess, let reqString else {
            return nil
        }
        return reqString as String
    }

    private func currentSigningToken() -> String {
        signingRequirementProvider() ?? "default"
    }

    public func isAccessibilityTrusted() -> Bool {
        backend.isAccessibilityTrusted()
    }

    /// Triggers the macOS Accessibility prompt at most once when Accessibility is truly ungranted.
    /// Returns `true` if Accessibility is already trusted, or `false` if still ungranted.
    @discardableResult
    public func requestAccessibilityIfNeeded() -> Bool {
        if backend.isAccessibilityTrusted() {
            return true
        }

        let signatureToken = currentSigningToken()
        let shouldPrompt: Bool = {
            lock.lock()
            defer { lock.unlock() }
            let persistedToken = defaults?.string(forKey: Self.accessibilityPromptedSignatureKey)
            let alreadyPrompted = didPromptAccessibilityInMemory || (persistedToken == signatureToken)
            guard !alreadyPrompted else { return false }
            didPromptAccessibilityInMemory = true
            defaults?.set(signatureToken, forKey: Self.accessibilityPromptedSignatureKey)
            return true
        }()

        if shouldPrompt {
            return backend.requestAccessibilityPrompt()
        }
        return false
    }

    private func getCachedScreenCaptureTrusted() -> Bool? {
        lock.lock()
        defer { lock.unlock() }
        return cachedScreenCaptureTrusted
    }

    private func consumeScreenCapturePromptToken() -> Bool {
        let signatureToken = currentSigningToken()
        lock.lock()
        defer { lock.unlock() }
        let persistedToken = defaults?.string(forKey: Self.screenCapturePromptedSignatureKey)
        let alreadyPrompted = didPromptScreenCaptureInMemory || (persistedToken == signatureToken)
        guard !alreadyPrompted else { return false }
        didPromptScreenCaptureInMemory = true
        defaults?.set(signatureToken, forKey: Self.screenCapturePromptedSignatureKey)
        return true
    }

    /// Returns the best synchronously known Screen Recording trust state (cached probe or CG preflight).
    public func currentCachedScreenCaptureTrusted() -> Bool {
        if let cached = getCachedScreenCaptureTrusted() {
            return cached
        }
        return backend.preflightScreenCapture()
    }

    /// Updates the cached Screen Recording verification state (e.g. after a real ScreenCaptureKit capture).
    public func setScreenCaptureVerified(_ trusted: Bool) {
        lock.lock()
        cachedScreenCaptureTrusted = trusted
        lock.unlock()
    }

    /// Verifies Screen Recording access using a real `SCShareableContent` probe rather than
    /// trusting `CGPreflightScreenCaptureAccess()` blindly. Caches positive results for the process.
    public func verifyScreenCaptureAccess(forceRefresh: Bool = false) async -> Bool {
        if !forceRefresh, getCachedScreenCaptureTrusted() == true {
            return true
        }

        if await backend.probeShareableContent() {
            setScreenCaptureVerified(true)
            return true
        }

        if backend.preflightScreenCapture() {
            setScreenCaptureVerified(true)
            return true
        }

        setScreenCaptureVerified(false)
        return false
    }

    /// Triggers `CGRequestScreenCaptureAccess()` at most once when Screen Recording is truly ungranted
    /// (verified via `SCShareableContent` probe). Never prompts once granted.
    @discardableResult
    public func requestScreenCaptureIfNeeded() async -> Bool {
        if await verifyScreenCaptureAccess(forceRefresh: true) {
            return true
        }

        if consumeScreenCapturePromptToken() {
            _ = backend.requestScreenCapturePrompt()
        }
        return false
    }
}

/// Abstraction for posting CGEvents so unit tests can verify without moving the real cursor.
public protocol CGEventPosting: Sendable {
    func post(_ event: CGEvent)
}

/// Default live CGEvent poster targeting the HID event tap.
public struct LiveCGEventPoster: CGEventPosting {
    public init() {}

    public func post(_ event: CGEvent) {
        guard !MorphEnvironment.isTestingEnvironment else { return }
        event.post(tap: .cghidEventTap)
    }
}

/// macOS desktop automation primitives (mouse, keyboard, apps, browser, email, shell, clipboard, screen context).
/// All CGEvent posting is guarded against `MorphEnvironment.isTestingEnvironment` so `swift test` never moves the cursor.
public enum OSAutomationTools {
    // MARK: - Mouse & Trackpad (CGEvent)

    private final class TargetAppState: @unchecked Sendable {
        private let lock = NSLock()
        private var pid: pid_t?

        func set(_ pid: pid_t?) {
            lock.lock()
            self.pid = pid
            lock.unlock()
        }

        func get() -> pid_t? {
            lock.lock()
            defer { lock.unlock() }
            return pid
        }
    }

    private static let lastTargetApp = TargetAppState()

    @discardableResult
    public static func activateLastTargetAppIfNeeded() -> Bool {
        guard !MorphEnvironment.isTestingEnvironment else { return false }
        guard let pid = lastTargetApp.get(),
              pid != ProcessInfo.processInfo.processIdentifier,
              let app = NSRunningApplication(processIdentifier: pid),
              !app.isTerminated else {
            return false
        }
        app.unhide()
        return app.activate()
    }

    private static func findRunningApplication(named name: String) -> NSRunningApplication? {
        let lower = name.lowercased()
        let selfPID = ProcessInfo.processInfo.processIdentifier
        let candidates = NSWorkspace.shared.runningApplications.filter {
            $0.processIdentifier != selfPID && !$0.isTerminated
        }
        if let exact = candidates.first(where: {
            $0.localizedName?.lowercased() == lower ||
            $0.bundleURL?.deletingPathExtension().lastPathComponent.lowercased() == lower
        }) {
            return exact
        }
        return candidates.first(where: {
            $0.localizedName?.lowercased().contains(lower) == true ||
            $0.bundleURL?.deletingPathExtension().lastPathComponent.lowercased().contains(lower) == true
        })
    }

    private static func smoothMoveCursor(
        to target: CGPoint,
        button: CGMouseButton = .left,
        poster: CGEventPosting
    ) -> Bool {
        if MorphEnvironment.isTestingEnvironment {
            guard let event = CGEvent(
                mouseEventSource: nil,
                mouseType: .mouseMoved,
                mouseCursorPosition: target,
                mouseButton: button
            ) else {
                return false
            }
            poster.post(event)
            return true
        }

        let start = CGEvent(source: nil)?.location ?? target
        let distance = hypot(target.x - start.x, target.y - start.y)
        if distance <= 2.0 {
            guard let event = CGEvent(
                mouseEventSource: nil,
                mouseType: .mouseMoved,
                mouseCursorPosition: target,
                mouseButton: button
            ) else {
                return false
            }
            poster.post(event)
            return true
        }

        let steps = 9
        let stepInterval: TimeInterval = 0.011
        for step in 1...steps {
            let t = Double(step) / Double(steps)
            let eased = t * t * (3.0 - 2.0 * t)
            let point = CGPoint(
                x: start.x + (target.x - start.x) * eased,
                y: start.y + (target.y - start.y) * eased
            )
            guard let event = CGEvent(
                mouseEventSource: nil,
                mouseType: .mouseMoved,
                mouseCursorPosition: point,
                mouseButton: button
            ) else {
                return false
            }
            poster.post(event)
            if step < steps {
                Thread.sleep(forTimeInterval: stepInterval)
            }
        }
        return true
    }

    /// Moves the mouse cursor to `(x, y)` in global display coordinates.
    public static func moveMouse(
        x: Double,
        y: Double,
        poster: CGEventPosting = LiveCGEventPoster()
    ) -> AgentToolResult {
        if MorphEnvironment.isTestingEnvironment && poster is LiveCGEventPoster {
            return AgentToolResult(success: true, output: "[TestMode] Moved mouse to (\(x), \(y))")
        }

        let point = CGPoint(x: x, y: y)
        guard smoothMoveCursor(to: point, button: .left, poster: poster) else {
            return AgentToolResult(success: false, output: "Failed to create mouseMoved CGEvent for (\(x), \(y)).")
        }

        return AgentToolResult(success: true, output: "Moved mouse to (\(safeInt(x)), \(safeInt(y))).")
    }

    /// Clicks the mouse at `(x, y)` with `button` (`left` or `right`) and `clickCount` (`1` or `2`).
    public static func clickMouse(
        x: Double,
        y: Double,
        button: String = "left",
        clickCount: Int = 1,
        poster: CGEventPosting = LiveCGEventPoster()
    ) -> AgentToolResult {
        let normalizedButton = button.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let cgButton: CGMouseButton
        let downType: CGEventType
        let upType: CGEventType

        switch normalizedButton {
        case "", "left", "primary":
            cgButton = .left
            downType = .leftMouseDown
            upType = .leftMouseUp
        case "right", "secondary":
            cgButton = .right
            downType = .rightMouseDown
            upType = .rightMouseUp
        default:
            return AgentToolResult(success: false, output: "Unsupported mouse button '\(button)'. Use 'left' or 'right'.")
        }

        let clampedCount = max(1, min(clickCount, 3))

        if MorphEnvironment.isTestingEnvironment && poster is LiveCGEventPoster {
            return AgentToolResult(
                success: true,
                output: "[TestMode] Clicked \(normalizedButton.isEmpty ? "left" : normalizedButton) x\(clampedCount) at (\(x), \(y))"
            )
        }

        if !MorphEnvironment.isTestingEnvironment,
           NSWorkspace.shared.frontmostApplication?.processIdentifier == ProcessInfo.processInfo.processIdentifier {
            _ = activateLastTargetAppIfNeeded()
        }

        let point = CGPoint(x: x, y: y)
        _ = smoothMoveCursor(to: point, button: cgButton, poster: poster)

        for clickState in 1...clampedCount {
            guard let downEvent = CGEvent(
                mouseEventSource: nil,
                mouseType: downType,
                mouseCursorPosition: point,
                mouseButton: cgButton
            ),
            let upEvent = CGEvent(
                mouseEventSource: nil,
                mouseType: upType,
                mouseCursorPosition: point,
                mouseButton: cgButton
            ) else {
                return AgentToolResult(success: false, output: "Failed to create mouse click CGEvent at (\(x), \(y)).")
            }

            downEvent.setIntegerValueField(.mouseEventClickState, value: Int64(clickState))
            upEvent.setIntegerValueField(.mouseEventClickState, value: Int64(clickState))
            poster.post(downEvent)
            poster.post(upEvent)
        }

        return AgentToolResult(
            success: true,
            output: "Clicked \(normalizedButton.isEmpty ? "left" : normalizedButton) button (count: \(clampedCount)) at (\(safeInt(x)), \(safeInt(y)))."
        )
    }

    /// Drags the mouse from `(fromX, fromY)` to `(toX, toY)` using interpolated drag events.
    public static func dragMouse(
        fromX: Double,
        fromY: Double,
        toX: Double,
        toY: Double,
        poster: CGEventPosting = LiveCGEventPoster()
    ) -> AgentToolResult {
        if MorphEnvironment.isTestingEnvironment && poster is LiveCGEventPoster {
            return AgentToolResult(
                success: true,
                output: "[TestMode] Dragged mouse from (\(fromX), \(fromY)) to (\(toX), \(toY))"
            )
        }

        let start = CGPoint(x: fromX, y: fromY)
        let end = CGPoint(x: toX, y: toY)

        guard let moveEvent = CGEvent(
            mouseEventSource: nil,
            mouseType: .mouseMoved,
            mouseCursorPosition: start,
            mouseButton: .left
        ),
        let downEvent = CGEvent(
            mouseEventSource: nil,
            mouseType: .leftMouseDown,
            mouseCursorPosition: start,
            mouseButton: .left
        ),
        let upEvent = CGEvent(
            mouseEventSource: nil,
            mouseType: .leftMouseUp,
            mouseCursorPosition: end,
            mouseButton: .left
        ) else {
            return AgentToolResult(success: false, output: "Failed to create drag CGEvent sequence.")
        }

        poster.post(moveEvent)
        poster.post(downEvent)

        let steps = 10
        for step in 1...steps {
            let t = Double(step) / Double(steps)
            let intermediate = CGPoint(
                x: fromX + (toX - fromX) * t,
                y: fromY + (toY - fromY) * t
            )
            if let dragEvent = CGEvent(
                mouseEventSource: nil,
                mouseType: .leftMouseDragged,
                mouseCursorPosition: intermediate,
                mouseButton: .left
            ) {
                poster.post(dragEvent)
            }
        }

        poster.post(upEvent)
        return AgentToolResult(
            success: true,
            output: "Dragged mouse from (\(safeInt(fromX)), \(safeInt(fromY))) to (\(safeInt(toX)), \(safeInt(toY)))."
        )
    }

    /// Scrolls by `(deltaX, deltaY)` pixels, optionally moving the cursor to `(x, y)` first.
    public static func scroll(
        deltaX: Int32,
        deltaY: Int32,
        x: Double? = nil,
        y: Double? = nil,
        poster: CGEventPosting = LiveCGEventPoster()
    ) -> AgentToolResult {
        if MorphEnvironment.isTestingEnvironment && poster is LiveCGEventPoster {
            return AgentToolResult(
                success: true,
                output: "[TestMode] Scrolled deltaX=\(deltaX), deltaY=\(deltaY)"
            )
        }

        if let x, let y {
            _ = moveMouse(x: x, y: y, poster: poster)
        }

        guard let scrollEvent = CGEvent(
            scrollWheelEvent2Source: nil,
            units: .pixel,
            wheelCount: 2,
            wheel1: deltaY,
            wheel2: deltaX,
            wheel3: 0
        ) else {
            return AgentToolResult(success: false, output: "Failed to create scroll CGEvent.")
        }

        poster.post(scrollEvent)
        return AgentToolResult(success: true, output: "Scrolled (deltaX: \(deltaX), deltaY: \(deltaY)).")
    }

    // MARK: - Keyboard (CGEvent)

    /// Types arbitrary Unicode text using `CGEventKeyboardSetUnicodeString`.
    public static func typeText(
        _ text: String,
        poster: CGEventPosting = LiveCGEventPoster()
    ) -> AgentToolResult {
        guard !text.isEmpty else {
            return AgentToolResult(success: false, output: "Cannot type empty text.")
        }

        if MorphEnvironment.isTestingEnvironment && poster is LiveCGEventPoster {
            return AgentToolResult(success: true, output: "[TestMode] Typed \(text.count) characters.")
        }

        if !MorphEnvironment.isTestingEnvironment,
           NSWorkspace.shared.frontmostApplication?.processIdentifier == ProcessInfo.processInfo.processIdentifier {
            _ = activateLastTargetAppIfNeeded()
            Thread.sleep(forTimeInterval: 0.05)
        }

        let utf16 = Array(text.utf16)
        let chunkSize = 20
        var offset = 0

        while offset < utf16.count {
            let end = min(offset + chunkSize, utf16.count)
            var chunk = Array(utf16[offset..<end])

            guard let downEvent = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: true),
                  let upEvent = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: false) else {
                return AgentToolResult(success: false, output: "Failed to create keyboard CGEvent for typing.")
            }

            downEvent.keyboardSetUnicodeString(stringLength: chunk.count, unicodeString: &chunk)
            upEvent.keyboardSetUnicodeString(stringLength: chunk.count, unicodeString: &chunk)
            poster.post(downEvent)
            poster.post(upEvent)

            offset = end
        }

        return AgentToolResult(success: true, output: "Typed \(text.count) characters.")
    }

    /// Presses a key with optional modifier keys (`cmd`, `shift`, `opt`/`alt`, `ctrl`).
    public static func pressKey(
        key: String,
        modifiers: [String] = [],
        poster: CGEventPosting = LiveCGEventPoster()
    ) -> AgentToolResult {
        guard let keyCode = keyCode(for: key) else {
            return AgentToolResult(success: false, output: "Unsupported key '\(key)'.")
        }

        let flags = modifierFlags(for: modifiers)

        if MorphEnvironment.isTestingEnvironment && poster is LiveCGEventPoster {
            let modSummary = modifiers.isEmpty ? "none" : modifiers.joined(separator: "+")
            return AgentToolResult(
                success: true,
                output: "[TestMode] Pressed key '\(key)' (keyCode=\(keyCode)) with modifiers=\(modSummary)"
            )
        }

        guard let downEvent = CGEvent(keyboardEventSource: nil, virtualKey: keyCode, keyDown: true),
              let upEvent = CGEvent(keyboardEventSource: nil, virtualKey: keyCode, keyDown: false) else {
            return AgentToolResult(success: false, output: "Failed to create CGEvent for key '\(key)'.")
        }

        downEvent.flags = flags
        upEvent.flags = flags
        poster.post(downEvent)
        poster.post(upEvent)

        let modLabel = modifiers.isEmpty ? "" : "\(modifiers.joined(separator: "+"))+"
        return AgentToolResult(success: true, output: "Pressed \(modLabel)\(key).")
    }

    /// Maps a list of modifier names (`cmd`, `shift`, `opt`/`alt`, `ctrl`) to `CGEventFlags`.
    public static func modifierFlags(for modifiers: [String]) -> CGEventFlags {
        var flags: CGEventFlags = []
        for raw in modifiers {
            switch raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
            case "cmd", "command", "super", "meta":
                flags.insert(.maskCommand)
            case "shift":
                flags.insert(.maskShift)
            case "opt", "option", "alt":
                flags.insert(.maskAlternate)
            case "ctrl", "control":
                flags.insert(.maskControl)
            case "fn", "function":
                flags.insert(.maskSecondaryFn)
            default:
                break
            }
        }
        return flags
    }

    /// Maps named keys, letters, and digits to macOS virtual `CGKeyCode`.
    public static func keyCode(for key: String) -> CGKeyCode? {
        let normalized = key.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if let code = namedKeyCodes[normalized] {
            return code
        }
        return nil
    }

    private static let namedKeyCodes: [String: CGKeyCode] = [
        // Letters (ANSI US layout)
        "a": 0x00, "s": 0x01, "d": 0x02, "f": 0x03, "h": 0x04, "g": 0x05, "z": 0x06,
        "x": 0x07, "c": 0x08, "v": 0x09, "b": 0x0B, "q": 0x0C, "w": 0x0D, "e": 0x0E,
        "r": 0x0F, "y": 0x10, "t": 0x11, "o": 0x1F, "u": 0x20, "i": 0x22, "p": 0x23,
        "l": 0x25, "j": 0x26, "k": 0x28, "n": 0x2D, "m": 0x2E,

        // Digits
        "1": 0x12, "2": 0x13, "3": 0x14, "4": 0x15, "6": 0x16, "5": 0x17,
        "9": 0x19, "7": 0x1A, "8": 0x1C, "0": 0x1D,

        // Punctuation
        "=": 0x18, "-": 0x1B, "]": 0x1E, "[": 0x21, "'": 0x27, ";": 0x29,
        "\\": 0x2A, ",": 0x2B, "/": 0x2C, ".": 0x2F, "`": 0x32,

        // Special & navigation keys
        "return": 0x24, "enter": 0x24,
        "tab": 0x30,
        "space": 0x31, " ": 0x31,
        "delete": 0x33, "backspace": 0x33,
        "escape": 0x35, "esc": 0x35,
        "forwarddelete": 0x75, "del": 0x75,
        "left": 0x7B, "leftarrow": 0x7B,
        "right": 0x7C, "rightarrow": 0x7C,
        "down": 0x7D, "downarrow": 0x7D,
        "up": 0x7E, "uparrow": 0x7E,
        "home": 0x73,
        "end": 0x77,
        "pageup": 0x74,
        "pagedown": 0x79,

        // Function keys
        "f1": 0x7A, "f2": 0x78, "f3": 0x63, "f4": 0x76,
        "f5": 0x60, "f6": 0x61, "f7": 0x62, "f8": 0x64,
        "f9": 0x65, "f10": 0x6D, "f11": 0x67, "f12": 0x6F
    ]

    // MARK: - Apps, Browser & Email

    /// Opens a macOS application by name (e.g. `"Notes"`, `"Terminal"`, `"Google Chrome"`).
    public static func openApp(name: String) -> AgentToolResult {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return AgentToolResult(success: false, output: "Application name cannot be empty.")
        }

        if MorphEnvironment.isTestingEnvironment {
            return AgentToolResult(success: true, output: "[TestMode] Would open application '\(trimmed)'.")
        }

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        proc.arguments = ["-a", trimmed]
        let errPipe = Pipe()
        proc.standardError = errPipe

        do {
            try proc.run()
            proc.waitUntilExit()
            if proc.terminationStatus == 0 {
                var targetApp = findRunningApplication(named: trimmed)
                if targetApp == nil {
                    for _ in 0..<6 {
                        Thread.sleep(forTimeInterval: 0.05)
                        if let found = findRunningApplication(named: trimmed) {
                            targetApp = found
                            break
                        }
                    }
                }
                if let app = targetApp {
                    lastTargetApp.set(app.processIdentifier)
                    app.unhide()
                    app.activate()
                    if NSWorkspace.shared.frontmostApplication?.processIdentifier != app.processIdentifier {
                        Thread.sleep(forTimeInterval: 0.08)
                        app.activate()
                    }
                }
                return AgentToolResult(success: true, output: "Opened application '\(trimmed)'.")
            } else {
                let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
                let errText = String(data: errData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                return AgentToolResult(
                    success: false,
                    output: "Failed to open '\(trimmed)' (exit \(proc.terminationStatus)): \(errText)"
                )
            }
        } catch {
            return AgentToolResult(success: false, output: "Failed to launch '\(trimmed)': \(error.localizedDescription)")
        }
    }

    /// Opens a URL in the user's main browser (preferring a background tab without stealing focus
    /// when supported) using `mainBrowserOpenTab`.
    public static func openURL(_ urlString: String) -> AgentToolResult {
        mainBrowserOpenTab(urlString, appName: nil, background: true)
    }

    /// Opens an http, https, mailto, or file URL in the user's main browser.
    /// For http/https URLs when a Chromium or Safari browser is running, opens a new tab via
    /// AppleScript without calling `activate` so focus is not stolen. Otherwise uses `/usr/bin/open -g`
    /// (background launch) with `NSWorkspace.shared.open` fallback.
    public static func mainBrowserOpenTab(
        _ urlString: String,
        appName: String? = nil,
        background: Bool = true
    ) -> AgentToolResult {
        let trimmed = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(),
              ["http", "https", "mailto", "file"].contains(scheme) else {
            return AgentToolResult(
                success: false,
                output: "Invalid or unsupported URL '\(urlString)'. Expected http, https, mailto, or file URL."
            )
        }

        if MorphEnvironment.isTestingEnvironment {
            return AgentToolResult(success: true, output: "[TestMode] Would open URL '\(url.absoluteString)'.")
        }

        if background && (scheme == "http" || scheme == "https") {
            let env: (frontmostApp: BrowserCandidate?, defaultBrowser: BrowserCandidate?, runningApps: [BrowserCandidate])
            if Thread.isMainThread {
                env = MainActor.assumeIsolated { liveBrowserEnvironment() }
            } else {
                env = DispatchQueue.main.sync {
                    MainActor.assumeIsolated { liveBrowserEnvironment() }
                }
            }

            if case .success(let target) = resolveBrowserTarget(
                appName: appName,
                frontmostApp: env.frontmostApp,
                defaultBrowser: env.defaultBrowser,
                runningApps: env.runningApps
            ), let script = browserOpenTabAppleScript(for: target, urlString: url.absoluteString),
               MorphAppleScriptRunner.run(script, timeout: 4.0) == "ok" {
                return AgentToolResult(
                    success: true,
                    output: "Opened URL in background tab of \(target.appName): \(url.absoluteString)"
                )
            }
        }

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        proc.arguments = background ? ["-g", url.absoluteString] : [url.absoluteString]
        do {
            try proc.run()
            proc.waitUntilExit()
            if proc.terminationStatus == 0 {
                return AgentToolResult(success: true, output: "Opened URL: \(url.absoluteString)")
            }
        } catch {
            // Fall through to NSWorkspace.shared.open
        }

        if NSWorkspace.shared.open(url) {
            return AgentToolResult(success: true, output: "Opened URL: \(url.absoluteString)")
        }

        return AgentToolResult(success: false, output: "Failed to open URL '\(url.absoluteString)'.")
    }

    /// Composes an email draft via AppleScript Mail.app or `mailto:` URL fallback.
    /// Always creates a draft safely unless `send` is explicitly `true` (which requires prior approval).
    public static func composeEmail(
        to: String,
        subject: String,
        body: String,
        send: Bool = false
    ) -> AgentToolResult {
        let trimmedTo = to.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedTo.isEmpty else {
            return AgentToolResult(success: false, output: "Recipient email address ('to') cannot be empty.")
        }

        if MorphEnvironment.isTestingEnvironment {
            let mode = send ? "send" : "draft"
            return AgentToolResult(
                success: true,
                output: "[TestMode] Composed email \(mode) to \(trimmedTo) with subject '\(subject)'."
            )
        }

        let script = appleScriptForEmail(to: trimmedTo, subject: subject, body: body, send: send)
        if MorphAppleScriptRunner.run(script, timeout: 6.0) != nil {
            let actionLabel = send ? "Sent" : "Drafted"
            return AgentToolResult(
                success: true,
                output: "\(actionLabel) email in Mail.app to \(trimmedTo) (subject: \"\(subject)\")."
            )
        }

        if send {
            return AgentToolResult(
                success: false,
                output: "Failed to send email via Mail.app to \(trimmedTo)."
            )
        }

        // Fallback to mailto: for drafts only
        guard let mailto = mailtoURL(to: trimmedTo, subject: subject, body: body) else {
            return AgentToolResult(success: false, output: "Failed to create Mail.app draft or mailto URL.")
        }

        if NSWorkspace.shared.open(mailto) {
            return AgentToolResult(
                success: true,
                output: "Opened mailto draft to \(trimmedTo) (subject: \"\(subject)\")."
            )
        }

        return AgentToolResult(success: false, output: "Failed to open email client for \(trimmedTo).")
    }

    /// Builds an escaped AppleScript string for creating (and optionally sending) a Mail.app message.
    public static func appleScriptForEmail(
        to: String,
        subject: String,
        body: String,
        send: Bool = false
    ) -> String {
        let escapedTo = escapeAppleScriptString(to)
        let escapedSubject = escapeAppleScriptString(subject)
        let escapedBody = escapeAppleScriptString(body)
        let activateLine = send ? "\n    activate" : ""
        let sendLine = send ? "\n    send newMessage" : ""

        return """
        tell application "Mail"\(activateLine)
            set newMessage to make new outgoing message with properties {subject:"\(escapedSubject)", content:"\(escapedBody)", visible:true}
            tell newMessage
                make new to recipient at end of to recipients with properties {address:"\(escapedTo)"}
            end tell\(sendLine)
            return "ok"
        end tell
        """
    }

    static func safeInt(_ value: Double) -> Int {
        guard value.isFinite else { return 0 }
        let rounded = value.rounded()
        if rounded >= Double(Int.max) { return Int.max }
        if rounded <= Double(Int.min) { return Int.min }
        return Int(rounded)
    }

    /// Builds a properly percent-encoded `mailto:` URL for email fallback.
    public static func mailtoURL(to: String, subject: String, body: String) -> URL? {
        var components = URLComponents()
        components.scheme = "mailto"
        components.path = to
        var items: [URLQueryItem] = []
        if !subject.isEmpty {
            items.append(URLQueryItem(name: "subject", value: subject))
        }
        if !body.isEmpty {
            items.append(URLQueryItem(name: "body", value: body))
        }
        components.queryItems = items.isEmpty ? nil : items
        return components.url
    }

    private static func escapeAppleScriptString(_ value: String) -> String {
        value
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\n", with: "\\n")
    }

    // MARK: - Shell, Clipboard & Screen Context

    private final class DataBuffer: @unchecked Sendable {
        private let lock = NSLock()
        private var data = Data()

        func set(_ newData: Data) {
            lock.lock()
            data = newData
            lock.unlock()
        }

        func get() -> Data {
            lock.lock()
            let copy = data
            lock.unlock()
            return copy
        }
    }

    /// Returns Morph's isolated mini-computer workspace directory (`~/.morph/node/workspace` in production,
    /// or a temporary directory in test mode), provisioning `Desktop`, `Documents`, `Downloads`, `tmp`, and `workspace`.
    public static func ensureSandboxDirectory() -> URL {
        MorphMiniComputer.provisionNode().workspaceURL
    }

    /// Executes a shell command with a bounded timeout and returns exit code + stdout/stderr.
    /// In Virtual Computer mode (`allowUserDesktop == false`), enforces `VirtualTerminalPolicy`
    /// command validation and host-secret environment sanitization as defense-in-depth.
    public static func runShell(
        _ command: String,
        timeout: TimeInterval = 15,
        allowUserDesktop: Bool = false,
        nodeHome: URL? = nil
    ) -> AgentToolResult {
        let trimmed = command.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return AgentToolResult(success: false, output: "Shell command cannot be empty.")
        }

        if !allowUserDesktop {
            let validation = VirtualTerminalPolicy.validateCommand(trimmed)
            if !validation.allowed {
                return AgentToolResult(
                    success: false,
                    output: "Command blocked in Morph Virtual Computer: \(validation.reason ?? "host desktop or GUI automation command is not allowed")."
                )
            }
        }

        let nodePaths = MorphMiniComputer.provisionNode(at: nodeHome)
        let proc = Process()
        if !allowUserDesktop && FileManager.default.isExecutableFile(atPath: VirtualTerminalPolicy.sandboxExecPath) {
            proc.executableURL = URL(fileURLWithPath: VirtualTerminalPolicy.sandboxExecPath)
            proc.arguments = ["-p", VirtualTerminalPolicy.seatbeltProfile(for: nodePaths), "/bin/zsh", "-c", command]
        } else {
            proc.executableURL = URL(fileURLWithPath: "/bin/zsh")
            proc.arguments = allowUserDesktop ? ["-lc", command] : ["-c", command]
        }
        proc.currentDirectoryURL = nodePaths.workspaceURL
        proc.environment = allowUserDesktop
            ? MorphMiniComputer.shellEnvironment(for: nodePaths)
            : VirtualTerminalPolicy.sanitizedEnvironment(for: nodePaths)

        let outPipe = Pipe()
        let errPipe = Pipe()
        proc.standardOutput = outPipe
        proc.standardError = errPipe

        let semaphore = DispatchSemaphore(value: 0)
        proc.terminationHandler = { _ in
            semaphore.signal()
        }

        do {
            try proc.run()
        } catch {
            return AgentToolResult(success: false, output: "Failed to execute shell command: \(error.localizedDescription)")
        }

        let stdoutBuffer = DataBuffer()
        let stderrBuffer = DataBuffer()
        let readGroup = DispatchGroup()

        readGroup.enter()
        DispatchQueue.global(qos: .utility).async {
            stdoutBuffer.set(outPipe.fileHandleForReading.readDataToEndOfFile())
            readGroup.leave()
        }

        readGroup.enter()
        DispatchQueue.global(qos: .utility).async {
            stderrBuffer.set(errPipe.fileHandleForReading.readDataToEndOfFile())
            readGroup.leave()
        }

        let boundedTimeout = max(0.1, min(timeout, 120))
        let waitResult = semaphore.wait(timeout: .now() + boundedTimeout)
        if waitResult == .timedOut {
            terminateProcessGracefully(proc, semaphore: semaphore)
            _ = readGroup.wait(timeout: .now() + 0.5)
            let partialOut = String(data: stdoutBuffer.get(), encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let partialErr = String(data: stderrBuffer.get(), encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return AgentToolResult(
                success: false,
                output: "Command timed out after \(boundedTimeout)s.\nstdout: \(partialOut)\nstderr: \(partialErr)"
            )
        }

        _ = readGroup.wait(timeout: .now() + 0.5)
        let stdout = String(data: stdoutBuffer.get(), encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let stderr = String(data: stderrBuffer.get(), encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let exitCode = proc.terminationStatus

        var parts = ["exit_code: \(exitCode)"]
        if !stdout.isEmpty {
            parts.append("stdout:\n\(truncateOutput(stdout, limit: 8000))")
        }
        if !stderr.isEmpty {
            parts.append("stderr:\n\(truncateOutput(stderr, limit: 4000))")
        }
        return AgentToolResult(success: exitCode == 0, output: parts.joined(separator: "\n"))
    }

    private static func truncateOutput(_ text: String, limit: Int) -> String {
        guard text.count > limit else { return text }
        let prefix = String(text.prefix(limit))
        return "\(prefix)\n... [truncated \(text.count - limit) chars]"
    }

    /// Reads the current plain-text contents of `NSPasteboard.general`.
    public static func readClipboard() -> AgentToolResult {
        if let text = NSPasteboard.general.string(forType: .string) {
            return AgentToolResult(success: true, output: text)
        }
        return AgentToolResult(success: true, output: "")
    }

    /// Writes plain text to `NSPasteboard.general`.
    public static func writeClipboard(_ text: String) -> AgentToolResult {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        let ok = pasteboard.setString(text, forType: .string)
        if ok {
            return AgentToolResult(success: true, output: "Wrote \(text.count) characters to clipboard.")
        }
        return AgentToolResult(success: false, output: "Failed to write to clipboard.")
    }

    /// Collects current frontmost app, screen bounds, mouse coordinates, and Accessibility/Screen Recording trust status.
    @MainActor
    public static func currentScreenContext(screenCaptureTrusted: Bool? = nil) -> ScreenContextInfo {
        let frontApp = NSWorkspace.shared.frontmostApplication
        let screen = NSScreen.main ?? NSScreen.screens.first
        let bounds = screen?.frame ?? .zero
        let mouseLocation = NSEvent.mouseLocation
        let trusted = MorphPermissionCoordinator.shared.isAccessibilityTrusted()
        let screenTrusted = screenCaptureTrusted ?? (
            MorphEnvironment.isTestingEnvironment ? false : MorphPermissionCoordinator.shared.currentCachedScreenCaptureTrusted()
        )

        return ScreenContextInfo(
            frontmostAppName: frontApp?.localizedName,
            frontmostBundleID: frontApp?.bundleIdentifier,
            screenBounds: bounds,
            mouseX: Double(mouseLocation.x),
            mouseY: Double(mouseLocation.y),
            accessibilityTrusted: trusted,
            screenCaptureTrusted: screenTrusted
        )
    }

    /// Returns a formatted summary of the current macOS screen context, verifying Screen Recording
    /// via a real `SCShareableContent` probe (cached once granted) rather than trusting `CGPreflightScreenCaptureAccess()` alone.
    public static func getScreenContext() async -> AgentToolResult {
        let screenTrusted = MorphEnvironment.isTestingEnvironment
            ? false
            : await MorphPermissionCoordinator.shared.verifyScreenCaptureAccess()
        let info = await MainActor.run {
            currentScreenContext(screenCaptureTrusted: screenTrusted)
        }
        return AgentToolResult(success: true, output: info.formattedSummary)
    }

    /// Inspects visible interactive UI elements (buttons, text fields, links, menu items)
    /// of the frontmost or named application with their screen `(x, y)` center coordinates.
    /// When Accessibility permission is not granted, automatically falls back to browser page
    /// reading (if a browser is active) and silent screen vision analysis.
    public static func inspectUIElements(appName: String? = nil, maxElements: Int = 60) async -> AgentToolResult {
        if MorphEnvironment.isTestingEnvironment {
            let target = appName?.trimmingCharacters(in: .whitespacesAndNewlines)
            return AgentToolResult(
                success: true,
                output: "[TestMode] Inspected UI elements for \(target?.isEmpty == false ? target! : "frontmost app")."
            )
        }

        guard MorphPermissionCoordinator.shared.isAccessibilityTrusted() else {
            MorphPermissionCoordinator.shared.requestAccessibilityIfNeeded()
            return await fallbackInspectWithoutAccessibility(appName: appName)
        }

        let axResult = await MainActor.run {
            inspectUIElementsWithAccessibility(appName: appName, maxElements: maxElements)
        }
        if axResult.success && !axResult.output.contains("(no interactive elements found)") {
            return axResult
        }

        let fallback = await fallbackInspectWithoutAccessibility(appName: appName)
        if fallback.success {
            return fallback
        }
        return axResult
    }

    // MARK: - Browser Page Reader & Silent Screen Vision (No Accessibility Required)

    public enum BrowserAutomationKind: String, Sendable, Equatable {
        case safari
        case chromium
        case fallbackOnly
    }

    public struct BrowserCandidate: Sendable, Equatable {
        public let appName: String
        public let bundleIdentifier: String?

        public init(appName: String, bundleIdentifier: String? = nil) {
            self.appName = appName
            self.bundleIdentifier = bundleIdentifier
        }
    }

    public struct BrowserTarget: Sendable, Equatable {
        public let appName: String
        public let bundleIdentifier: String?
        public let kind: BrowserAutomationKind

        public init(appName: String, bundleIdentifier: String?, kind: BrowserAutomationKind) {
            self.appName = appName
            self.bundleIdentifier = bundleIdentifier
            self.kind = kind
        }
    }

    public enum BrowserResolutionError: Error, Sendable, Equatable {
        case unsupportedBrowser(requested: String)
        case noRunningBrowser(defaultBrowserName: String?)

        public var message: String {
            switch self {
            case .unsupportedBrowser(let requested):
                return "Unsupported browser '\(requested)'. Supported browsers: Google Chrome, Arc, Brave Browser, Microsoft Edge, Dia, Vivaldi, Opera, Safari, Firefox, Zen."
            case .noRunningBrowser(let defaultBrowserName):
                if let defaultBrowserName, !defaultBrowserName.isEmpty {
                    return "No supported browser is currently running (configured default browser: \(defaultBrowserName))."
                }
                return "No supported browser is currently running."
            }
        }
    }

    private struct BrowserDescriptor: Sendable {
        let appName: String
        let bundleIdentifiers: [String]
        let aliases: [String]
        let kind: BrowserAutomationKind
    }

    private static let knownBrowsers: [BrowserDescriptor] = [
        BrowserDescriptor(
            appName: "Google Chrome",
            bundleIdentifiers: ["com.google.chrome"],
            aliases: ["google chrome", "chrome"],
            kind: .chromium
        ),
        BrowserDescriptor(
            appName: "Google Chrome Canary",
            bundleIdentifiers: ["com.google.chrome.canary"],
            aliases: ["google chrome canary", "chrome canary"],
            kind: .chromium
        ),
        BrowserDescriptor(
            appName: "Arc",
            bundleIdentifiers: ["company.thebrowser.browser"],
            aliases: ["arc"],
            kind: .chromium
        ),
        BrowserDescriptor(
            appName: "Dia",
            bundleIdentifiers: ["company.thebrowser.dia"],
            aliases: ["dia"],
            kind: .chromium
        ),
        BrowserDescriptor(
            appName: "Brave Browser",
            bundleIdentifiers: ["com.brave.browser"],
            aliases: ["brave browser", "brave"],
            kind: .chromium
        ),
        BrowserDescriptor(
            appName: "Microsoft Edge",
            bundleIdentifiers: ["com.microsoft.edgemac"],
            aliases: ["microsoft edge", "edge"],
            kind: .chromium
        ),
        BrowserDescriptor(
            appName: "Vivaldi",
            bundleIdentifiers: ["com.vivaldi.vivaldi"],
            aliases: ["vivaldi"],
            kind: .chromium
        ),
        BrowserDescriptor(
            appName: "Opera",
            bundleIdentifiers: ["com.operasoftware.opera"],
            aliases: ["opera"],
            kind: .chromium
        ),
        BrowserDescriptor(
            appName: "Chromium",
            bundleIdentifiers: ["org.chromium.chromium"],
            aliases: ["chromium"],
            kind: .chromium
        ),
        BrowserDescriptor(
            appName: "Safari",
            bundleIdentifiers: ["com.apple.safari"],
            aliases: ["safari"],
            kind: .safari
        ),
        BrowserDescriptor(
            appName: "Safari Technology Preview",
            bundleIdentifiers: ["com.apple.safaritechnologypreview"],
            aliases: ["safari technology preview"],
            kind: .safari
        ),
        BrowserDescriptor(
            appName: "Firefox",
            bundleIdentifiers: ["org.mozilla.firefox"],
            aliases: ["firefox"],
            kind: .fallbackOnly
        ),
        BrowserDescriptor(
            appName: "Firefox Developer Edition",
            bundleIdentifiers: ["org.mozilla.firefoxdeveloperedition"],
            aliases: ["firefox developer edition"],
            kind: .fallbackOnly
        ),
        BrowserDescriptor(
            appName: "Zen",
            bundleIdentifiers: ["app.zen-browser.zen"],
            aliases: ["zen", "zen browser"],
            kind: .fallbackOnly
        ),
        BrowserDescriptor(
            appName: "Orion",
            bundleIdentifiers: ["com.kagi.kagimacos"],
            aliases: ["orion"],
            kind: .fallbackOnly
        ),
        BrowserDescriptor(
            appName: "Polar",
            bundleIdentifiers: ["com.polar.browser"],
            aliases: ["polar", "polar browser"],
            kind: .fallbackOnly
        )
    ]

    /// Extracts a `BrowserCandidate` from an application bundle URL returned by `NSWorkspace.urlForApplication(toOpen:)`.
    public static func browserCandidate(fromApplicationURL appURL: URL) -> BrowserCandidate? {
        let bundle = Bundle(url: appURL)
        let bundleID = bundle?.bundleIdentifier
        let infoName = (bundle?.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String)
            ?? (bundle?.object(forInfoDictionaryKey: "CFBundleName") as? String)
        let fallbackName = appURL.deletingPathExtension().lastPathComponent
        let rawName = (infoName?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false)
            ? infoName!
            : fallbackName
        let trimmed = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return BrowserCandidate(appName: trimmed, bundleIdentifier: bundleID)
    }

    /// Resolves the user's configured default web browser via `NSWorkspace.shared.urlForApplication(toOpen:)`.
    public static func defaultBrowserCandidate(
        appURLProvider: () -> URL? = {
            guard let probeURL = URL(string: "https://example.com") else { return nil }
            return NSWorkspace.shared.urlForApplication(toOpen: probeURL)
        }
    ) -> BrowserCandidate? {
        guard let appURL = appURLProvider() else { return nil }
        return browserCandidate(fromApplicationURL: appURL)
    }

    private static func matchKnownBrowser(named name: String?) -> BrowserDescriptor? {
        guard let raw = name?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return nil
        }
        let lower = raw.lowercased()
        for browser in knownBrowsers {
            if browser.appName.lowercased() == lower
                || browser.bundleIdentifiers.contains(lower)
                || browser.aliases.contains(lower) {
                return browser
            }
        }
        for browser in knownBrowsers {
            if browser.bundleIdentifiers.contains(where: { lower.contains($0) })
                || browser.aliases.contains(where: { lower.contains($0) })
                || lower.contains(browser.appName.lowercased()) {
                return browser
            }
        }
        return nil
    }

    private static func matchKnownBrowser(candidate: BrowserCandidate) -> BrowserDescriptor? {
        if let bundleID = candidate.bundleIdentifier,
           let byBundle = matchKnownBrowser(named: bundleID) {
            return byBundle
        }
        return matchKnownBrowser(named: candidate.appName)
    }

    private static func candidatesMatch(_ lhs: BrowserCandidate, _ rhs: BrowserCandidate) -> Bool {
        if let lBundle = lhs.bundleIdentifier?.lowercased(),
           let rBundle = rhs.bundleIdentifier?.lowercased(),
           !lBundle.isEmpty, lBundle == rBundle {
            return true
        }
        return lhs.appName.compare(rhs.appName, options: .caseInsensitive) == .orderedSame
    }

    private static func target(from candidate: BrowserCandidate) -> BrowserTarget {
        if let known = matchKnownBrowser(candidate: candidate) {
            return BrowserTarget(
                appName: known.appName,
                bundleIdentifier: candidate.bundleIdentifier ?? known.bundleIdentifiers.first,
                kind: known.kind
            )
        }
        return BrowserTarget(
            appName: candidate.appName,
            bundleIdentifier: candidate.bundleIdentifier,
            kind: .fallbackOnly
        )
    }

    /// Resolves which browser `read_browser_page` should target:
    /// 1) Explicit `appName` if provided,
    /// 2) Frontmost application if it is a known browser or the user's configured default browser,
    /// 3) The user's configured default browser if it is currently running,
    /// 4) Any other currently running known browser.
    public static func resolveBrowserTarget(
        appName: String? = nil,
        frontmostApp: BrowserCandidate?,
        defaultBrowser: BrowserCandidate?,
        runningApps: [BrowserCandidate]
    ) -> Result<BrowserTarget, BrowserResolutionError> {
        if let requested = appName?.trimmingCharacters(in: .whitespacesAndNewlines), !requested.isEmpty {
            if let known = matchKnownBrowser(named: requested) {
                return .success(BrowserTarget(
                    appName: known.appName,
                    bundleIdentifier: known.bundleIdentifiers.first,
                    kind: known.kind
                ))
            }
            if let defaultBrowser,
               (defaultBrowser.appName.compare(requested, options: .caseInsensitive) == .orderedSame
                || defaultBrowser.bundleIdentifier?.compare(requested, options: .caseInsensitive) == .orderedSame) {
                return .success(target(from: defaultBrowser))
            }
            return .failure(.unsupportedBrowser(requested: requested))
        }

        if let frontmostApp {
            if let knownFront = matchKnownBrowser(candidate: frontmostApp) {
                return .success(BrowserTarget(
                    appName: knownFront.appName,
                    bundleIdentifier: frontmostApp.bundleIdentifier ?? knownFront.bundleIdentifiers.first,
                    kind: knownFront.kind
                ))
            }
            if let defaultBrowser, candidatesMatch(frontmostApp, defaultBrowser) {
                return .success(target(from: frontmostApp))
            }
        }

        if let defaultBrowser,
           runningApps.contains(where: { candidatesMatch($0, defaultBrowser) }) {
            return .success(target(from: defaultBrowser))
        }

        for running in runningApps {
            if let known = matchKnownBrowser(candidate: running) {
                return .success(BrowserTarget(
                    appName: known.appName,
                    bundleIdentifier: running.bundleIdentifier ?? known.bundleIdentifiers.first,
                    kind: known.kind
                ))
            }
        }

        return .failure(.noRunningBrowser(defaultBrowserName: defaultBrowser?.appName))
    }

    @MainActor
    private static func liveBrowserEnvironment() -> (
        frontmostApp: BrowserCandidate?,
        defaultBrowser: BrowserCandidate?,
        runningApps: [BrowserCandidate]
    ) {
        let front = NSWorkspace.shared.frontmostApplication.flatMap { app -> BrowserCandidate? in
            let name = app.localizedName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard !name.isEmpty || app.bundleIdentifier != nil else { return nil }
            return BrowserCandidate(appName: name.isEmpty ? (app.bundleIdentifier ?? "") : name, bundleIdentifier: app.bundleIdentifier)
        }
        let defaultCandidate = defaultBrowserCandidate()
        let running = NSWorkspace.shared.runningApplications
            .filter { !$0.isTerminated }
            .compactMap { app -> BrowserCandidate? in
                let name = app.localizedName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                guard !name.isEmpty || app.bundleIdentifier != nil else { return nil }
                return BrowserCandidate(appName: name.isEmpty ? (app.bundleIdentifier ?? "") : name, bundleIdentifier: app.bundleIdentifier)
            }
        return (front, defaultCandidate, running)
    }

    private static let browserPageFieldSeparator = "---MORPH_PAGE_FIELD---"

    /// Builds the AppleScript used to read the active tab for Safari or Chromium-based browsers.
    public static func browserReadAppleScript(for target: BrowserTarget) -> String? {
        switch target.kind {
        case .safari:
            return """
            tell application "\(target.appName)"
                if (count of windows) = 0 then return "__NO_WINDOW__"
                set tabURL to ""
                set tabTitle to ""
                set tabText to ""
                try
                    set tabURL to URL of current tab of front window
                end try
                try
                    set tabTitle to name of current tab of front window
                end try
                try
                    set tabText to text of current tab of front window
                end try
                return tabURL & linefeed & "\(browserPageFieldSeparator)" & linefeed & tabTitle & linefeed & "\(browserPageFieldSeparator)" & linefeed & tabText
            end tell
            """
        case .chromium:
            return """
            tell application "\(target.appName)"
                if (count of windows) = 0 then return "__NO_WINDOW__"
                set tabURL to ""
                set tabTitle to ""
                set tabText to ""
                try
                    set tabURL to URL of active tab of front window
                end try
                try
                    set tabTitle to title of active tab of front window
                end try
                try
                    set tabText to execute active tab of front window javascript "document.body ? document.body.innerText : ''"
                end try
                return tabURL & linefeed & "\(browserPageFieldSeparator)" & linefeed & tabTitle & linefeed & "\(browserPageFieldSeparator)" & linefeed & tabText
            end tell
            """
        case .fallbackOnly:
            return nil
        }
    }

    /// Reads the active tab's URL, title, and visible page text from the frontmost or default main browser
    /// (Chrome, Arc, Brave, Edge, Dia, Vivaldi, Opera, Safari, Firefox, etc.), falling back to Accessibility
    /// and screen reading when AppleScript JS is unsupported or unavailable.
    public static func readBrowserPage(appName: String? = nil) async -> AgentToolResult {
        if MorphEnvironment.isTestingEnvironment {
            let target = appName?.trimmingCharacters(in: .whitespacesAndNewlines)
            return AgentToolResult(
                success: true,
                output: "[TestMode] Read browser page for \(target?.isEmpty == false ? target! : "active browser")."
            )
        }

        let env = await MainActor.run { liveBrowserEnvironment() }
        return await readBrowserPage(
            appName: appName,
            frontmostApp: env.frontmostApp,
            defaultBrowser: env.defaultBrowser,
            runningApps: env.runningApps,
            appleScriptRunner: { script in
                await Task.detached(priority: .userInitiated) {
                    MorphAppleScriptRunner.run(script, timeout: 4.0)
                }.value
            },
            fallbackReader: { browserName in
                await fallbackReadBrowserWithoutAppleScript(browserName: browserName)
            }
        )
    }

    /// Testable core implementation of `readBrowserPage` with injectable browser environment,
    /// AppleScript runner, and AX/screen-reading fallback.
    public static func readBrowserPage(
        appName: String? = nil,
        frontmostApp: BrowserCandidate?,
        defaultBrowser: BrowserCandidate?,
        runningApps: [BrowserCandidate],
        appleScriptRunner: @Sendable (String) async -> String?,
        fallbackReader: @Sendable (String) async -> AgentToolResult
    ) async -> AgentToolResult {
        let resolution = resolveBrowserTarget(
            appName: appName,
            frontmostApp: frontmostApp,
            defaultBrowser: defaultBrowser,
            runningApps: runningApps
        )

        let target: BrowserTarget
        switch resolution {
        case .success(let resolved):
            target = resolved
        case .failure(let error):
            return AgentToolResult(success: false, output: error.message)
        }

        guard let script = browserReadAppleScript(for: target) else {
            return await fallbackReader(target.appName)
        }

        guard let output = await appleScriptRunner(script) else {
            let fallback = await fallbackReader(target.appName)
            if fallback.success {
                return fallback
            }
            return AgentToolResult(
                success: false,
                output: "Failed to read active tab from \(target.appName) via AppleScript."
            )
        }

        let trimmed = output.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed == "__NO_WINDOW__" {
            return AgentToolResult(success: false, output: "\(target.appName) has no open windows.")
        }

        let parts = output.components(separatedBy: "\n\(browserPageFieldSeparator)\n")
        let url = (parts.indices.contains(0) ? parts[0] : "").trimmingCharacters(in: .whitespacesAndNewlines)
        let title = (parts.indices.contains(1) ? parts[1] : "").trimmingCharacters(in: .whitespacesAndNewlines)
        let rawText = (parts.indices.contains(2) ? parts[2] : "").trimmingCharacters(in: .whitespacesAndNewlines)
        let textSection: String
        if rawText.isEmpty {
            if target.kind == .safari {
                textSection = "(no visible text returned)"
            } else {
                textSection = "(visible text unavailable — enable View > Developer > Allow JavaScript from Apple Events for full DOM text)"
            }
        } else {
            textSection = truncateOutput(rawText, limit: 8000)
        }

        return AgentToolResult(
            success: true,
            output: """
            browser: \(target.appName)
            url: \(url.isEmpty ? "(unknown)" : url)
            title: \(title.isEmpty ? "(untitled)" : title)
            text:
            \(textSection)
            """
        )
    }

    /// Escapes a string for embedding inside an AppleScript double-quoted string literal.
    private static func escapeForAppleScriptString(_ raw: String) -> String {
        raw
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
            .replacingOccurrences(of: "\r", with: "\\r")
            .replacingOccurrences(of: "\n", with: "\\n")
    }

    /// Escapes a string for embedding inside a JavaScript single-quoted string literal.
    private static func escapeForJSString(_ raw: String) -> String {
        raw
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "'", with: "\\'")
            .replacingOccurrences(of: "\r", with: "\\r")
            .replacingOccurrences(of: "\n", with: "\\n")
    }

    /// Builds an AppleScript that opens `urlString` in a new tab of `target` without calling `activate`.
    public static func browserOpenTabAppleScript(for target: BrowserTarget, urlString: String) -> String? {
        let escaped = escapeForAppleScriptString(urlString)
        switch target.kind {
        case .safari:
            return """
            tell application "\(target.appName)"
                try
                    if (count of windows) = 0 then
                        make new document with properties {URL:"\(escaped)"}
                    else
                        tell front window to make new tab with properties {URL:"\(escaped)"}
                    end if
                    return "ok"
                on error
                    return "err"
                end try
            end tell
            """
        case .chromium:
            return """
            tell application "\(target.appName)"
                try
                    if (count of windows) = 0 then
                        make new window
                        set URL of active tab of front window to "\(escaped)"
                    else
                        tell front window to make new tab with properties {URL:"\(escaped)"}
                    end if
                    return "ok"
                on error
                    return "err"
                end try
            end tell
            """
        case .fallbackOnly:
            return nil
        }
    }

    /// Builds an AppleScript that executes `javascript` in the active tab of `target` without calling `activate`.
    public static func browserExecuteJSAppleScript(for target: BrowserTarget, javascript: String) -> String? {
        let escapedJS = escapeForAppleScriptString(javascript)
        switch target.kind {
        case .safari:
            return """
            tell application "\(target.appName)"
                if (count of windows) = 0 then return "__NO_WINDOW__"
                try
                    set jsResult to do JavaScript "\(escapedJS)" in current tab of front window
                    if jsResult is missing value then return ""
                    return jsResult as text
                on error errMsg number errNum
                    return "__JS_ERROR__:" & errNum & ":" & errMsg
                end try
            end tell
            """
        case .chromium:
            return """
            tell application "\(target.appName)"
                if (count of windows) = 0 then return "__NO_WINDOW__"
                try
                    set jsResult to execute active tab of front window javascript "\(escapedJS)"
                    if jsResult is missing value then return ""
                    return jsResult as text
                on error errMsg number errNum
                    return "__JS_ERROR__:" & errNum & ":" & errMsg
                end try
            end tell
            """
        case .fallbackOnly:
            return nil
        }
    }

    /// Clicks an element (by CSS selector or visible text/label) in the active tab of the user's main browser
    /// via sanctioned AppleScript JavaScript execution without stealing focus.
    public static func mainBrowserClick(
        target selectorOrText: String,
        appName: String? = nil
    ) async -> AgentToolResult {
        let trimmed = selectorOrText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return AgentToolResult(success: false, output: "Missing non-empty 'target' for main_browser_click.")
        }
        if MorphEnvironment.isTestingEnvironment {
            return AgentToolResult(success: true, output: "[TestMode] Clicked '\(trimmed)' in main browser.")
        }

        let env = await MainActor.run { liveBrowserEnvironment() }
        return await mainBrowserClick(
            target: trimmed,
            appName: appName,
            frontmostApp: env.frontmostApp,
            defaultBrowser: env.defaultBrowser,
            runningApps: env.runningApps,
            appleScriptRunner: { script in
                await Task.detached(priority: .userInitiated) {
                    MorphAppleScriptRunner.run(script, timeout: 4.0)
                }.value
            }
        )
    }

    /// Testable core implementation of `mainBrowserClick`.
    public static func mainBrowserClick(
        target selectorOrText: String,
        appName: String? = nil,
        frontmostApp: BrowserCandidate?,
        defaultBrowser: BrowserCandidate?,
        runningApps: [BrowserCandidate],
        appleScriptRunner: @Sendable (String) async -> String?
    ) async -> AgentToolResult {
        let trimmed = selectorOrText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return AgentToolResult(success: false, output: "Missing non-empty 'target' for main_browser_click.")
        }

        let escapedTarget = escapeForJSString(trimmed)
        let js = """
        (function() {
            var q = '\(escapedTarget)';
            var el = null;
            try { el = document.querySelector(q); } catch (e) {}
            if (!el) {
                var lower = q.toLowerCase();
                var candidates = Array.from(document.querySelectorAll('a, button, [role="button"], input[type="submit"], input[type="button"], [tabindex]'));
                el = candidates.find(function(c) {
                    var txt = (c.innerText || c.textContent || c.getAttribute('aria-label') || c.getAttribute('title') || c.value || '').trim().toLowerCase();
                    return txt === lower;
                }) || candidates.find(function(c) {
                    var txt = (c.innerText || c.textContent || c.getAttribute('aria-label') || c.getAttribute('title') || c.value || '').trim().toLowerCase();
                    return txt.indexOf(lower) !== -1;
                });
            }
            if (!el) return '__NOT_FOUND__';
            if (typeof el.scrollIntoView === 'function') el.scrollIntoView({block: 'center', inline: 'center'});
            if (typeof el.focus === 'function') el.focus();
            el.click();
            var label = (el.innerText || el.getAttribute('aria-label') || el.tagName || '').trim().slice(0, 60);
            return 'clicked:' + el.tagName.toLowerCase() + ':' + label;
        })();
        """

        return await runMainBrowserJS(
            javascript: js,
            appName: appName,
            frontmostApp: frontmostApp,
            defaultBrowser: defaultBrowser,
            runningApps: runningApps,
            appleScriptRunner: appleScriptRunner,
            onResult: { result, target in
                if result == "__NOT_FOUND__" {
                    return AgentToolResult(success: false, output: "No matching element '\(trimmed)' found in \(target.appName) active tab.")
                }
                return AgentToolResult(success: true, output: "Clicked '\(trimmed)' in \(target.appName) (\(result)).")
            }
        )
    }

    /// Types text into an input/textarea/contenteditable element in the active tab of the user's main browser
    /// via sanctioned AppleScript JavaScript execution without stealing focus.
    public static func mainBrowserType(
        selector: String,
        text: String,
        submit: Bool = false,
        appName: String? = nil
    ) async -> AgentToolResult {
        let trimmedSelector = selector.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedSelector.isEmpty else {
            return AgentToolResult(success: false, output: "Missing non-empty 'selector' for main_browser_type.")
        }
        if MorphEnvironment.isTestingEnvironment {
            return AgentToolResult(success: true, output: "[TestMode] Typed into '\(trimmedSelector)' in main browser (submit: \(submit)).")
        }

        let env = await MainActor.run { liveBrowserEnvironment() }
        return await mainBrowserType(
            selector: trimmedSelector,
            text: text,
            submit: submit,
            appName: appName,
            frontmostApp: env.frontmostApp,
            defaultBrowser: env.defaultBrowser,
            runningApps: env.runningApps,
            appleScriptRunner: { script in
                await Task.detached(priority: .userInitiated) {
                    MorphAppleScriptRunner.run(script, timeout: 4.0)
                }.value
            }
        )
    }

    /// Testable core implementation of `mainBrowserType`.
    public static func mainBrowserType(
        selector: String,
        text: String,
        submit: Bool = false,
        appName: String? = nil,
        frontmostApp: BrowserCandidate?,
        defaultBrowser: BrowserCandidate?,
        runningApps: [BrowserCandidate],
        appleScriptRunner: @Sendable (String) async -> String?
    ) async -> AgentToolResult {
        let trimmedSelector = selector.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedSelector.isEmpty else {
            return AgentToolResult(success: false, output: "Missing non-empty 'selector' for main_browser_type.")
        }

        let escapedSel = escapeForJSString(trimmedSelector)
        let escapedText = escapeForJSString(text)
        let submitLiteral = submit ? "true" : "false"
        let js = """
        (function() {
            var q = '\(escapedSel)';
            var val = '\(escapedText)';
            var shouldSubmit = \(submitLiteral);
            var el = null;
            try { el = document.querySelector(q); } catch (e) {}
            if (!el) {
                var lower = q.toLowerCase();
                var inputs = Array.from(document.querySelectorAll('input, textarea, [contenteditable="true"]'));
                el = inputs.find(function(c) {
                    var attrs = [c.getAttribute('placeholder'), c.getAttribute('aria-label'), c.getAttribute('name'), c.id].filter(Boolean).join(' ').toLowerCase();
                    return attrs.indexOf(lower) !== -1;
                });
            }
            if (!el) return '__NOT_FOUND__';
            if (typeof el.focus === 'function') el.focus();
            if (el.isContentEditable) {
                el.textContent = val;
                el.dispatchEvent(new Event('input', { bubbles: true }));
            } else {
                var proto = el.tagName === 'TEXTAREA' ? window.HTMLTextAreaElement.prototype : window.HTMLInputElement.prototype;
                var desc = proto ? Object.getOwnPropertyDescriptor(proto, 'value') : null;
                if (desc && typeof desc.set === 'function') {
                    desc.set.call(el, val);
                } else {
                    el.value = val;
                }
                el.dispatchEvent(new Event('input', { bubbles: true }));
                el.dispatchEvent(new Event('change', { bubbles: true }));
            }
            if (shouldSubmit) {
                el.dispatchEvent(new KeyboardEvent('keydown', { key: 'Enter', code: 'Enter', keyCode: 13, which: 13, bubbles: true }));
                el.dispatchEvent(new KeyboardEvent('keyup', { key: 'Enter', code: 'Enter', keyCode: 13, which: 13, bubbles: true }));
                if (el.form && typeof el.form.requestSubmit === 'function') {
                    el.form.requestSubmit();
                } else if (el.form && typeof el.form.submit === 'function') {
                    el.form.submit();
                }
            }
            return 'typed:' + el.tagName.toLowerCase();
        })();
        """

        return await runMainBrowserJS(
            javascript: js,
            appName: appName,
            frontmostApp: frontmostApp,
            defaultBrowser: defaultBrowser,
            runningApps: runningApps,
            appleScriptRunner: appleScriptRunner,
            onResult: { result, target in
                if result == "__NOT_FOUND__" {
                    return AgentToolResult(success: false, output: "No matching input element '\(trimmedSelector)' found in \(target.appName) active tab.")
                }
                return AgentToolResult(success: true, output: "Typed into '\(trimmedSelector)' in \(target.appName) (\(result), submit: \(submit)).")
            }
        )
    }

    private static func runMainBrowserJS(
        javascript: String,
        appName: String?,
        frontmostApp: BrowserCandidate?,
        defaultBrowser: BrowserCandidate?,
        runningApps: [BrowserCandidate],
        appleScriptRunner: @Sendable (String) async -> String?,
        onResult: (String, BrowserTarget) -> AgentToolResult
    ) async -> AgentToolResult {
        let resolution = resolveBrowserTarget(
            appName: appName,
            frontmostApp: frontmostApp,
            defaultBrowser: defaultBrowser,
            runningApps: runningApps
        )

        let target: BrowserTarget
        switch resolution {
        case .success(let resolved):
            target = resolved
        case .failure(let error):
            return AgentToolResult(success: false, output: error.message)
        }

        guard let script = browserExecuteJSAppleScript(for: target, javascript: javascript) else {
            return AgentToolResult(
                success: false,
                output: "Direct JavaScript automation is not supported for \(target.appName) (no AppleScript JavaScript dictionary). Use Safari or a Chromium browser (Chrome, Arc, Brave, Edge, Dia, Vivaldi, Opera) with 'Allow JavaScript from Apple Events' enabled, or use MorphSandboxBrowser (`browser_open` / `browser_click` / `browser_type`)."
            )
        }

        guard let output = await appleScriptRunner(script) else {
            return AgentToolResult(
                success: false,
                output: "Failed to run JavaScript in \(target.appName) via AppleScript."
            )
        }

        let trimmed = output.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed == "__NO_WINDOW__" {
            return AgentToolResult(success: false, output: "\(target.appName) has no open windows.")
        }
        if trimmed.hasPrefix("__JS_ERROR__:") {
            let detail = String(trimmed.dropFirst("__JS_ERROR__:".count))
            let lower = detail.lowercased()
            if lower.contains("allow javascript from apple events")
                || lower.contains("apple events")
                || lower.contains("not allowed")
                || lower.contains("-1728")
                || lower.contains("-10004") {
                if target.kind == .safari {
                    return AgentToolResult(
                        success: false,
                        output: "JavaScript from Apple Events is disabled in Safari. Enable Develop > Allow JavaScript from Apple Events in Safari and retry."
                    )
                }
                return AgentToolResult(
                    success: false,
                    output: "JavaScript from Apple Events is disabled in \(target.appName). Enable View > Developer > Allow JavaScript from Apple Events in \(target.appName) and retry."
                )
            }
            return AgentToolResult(success: false, output: "JavaScript error in \(target.appName): \(detail)")
        }

        return onResult(trimmed, target)
    }

    private static func fallbackReadBrowserWithoutAppleScript(browserName: String) async -> AgentToolResult {
        var sections: [String] = []
        if MorphPermissionCoordinator.shared.isAccessibilityTrusted() {
            let axRes = await MainActor.run {
                inspectUIElementsWithAccessibility(appName: browserName, maxElements: 40)
            }
            if axRes.success {
                sections.append("[Accessibility]\n\(axRes.output)")
            }
        }

        let visionRes = await readScreenVision(
            question: "Read the active URL, page title, and visible page content for \(browserName).",
            includeVision: false
        )
        if visionRes.success {
            sections.append("[Screen Reading]\n\(visionRes.output)")
        }

        guard !sections.isEmpty else {
            return AgentToolResult(
                success: false,
                output: "Could not read \(browserName) via Accessibility or screen reading: \(visionRes.output)"
            )
        }

        return AgentToolResult(
            success: true,
            output: """
            browser: \(browserName)
            method: fallback (accessibility/screen reading)
            \(sections.joined(separator: "\n\n"))
            """
        )
    }

    /// Captures a silent screenshot of the main display via ScreenCaptureKit, extracts visible window
    /// metadata and on-device Vision OCR text in < 1s by default, and optionally summarizes with local
    /// Muse vision when `includeVision` is true (downscaled to 768px with a tight timeout cap).
    public static func readScreenVision(
        question: String = "Describe what is currently visible on the screen, including any text, profile details, and interactive UI elements.",
        includeVision: Bool = false,
        visionTimeoutSeconds: TimeInterval = 15
    ) async -> AgentToolResult {
        let startTime = DispatchTime.now().uptimeNanoseconds
        let trimmedQuestion = question.trimmingCharacters(in: .whitespacesAndNewlines)
        let promptText = trimmedQuestion.isEmpty
            ? "Describe what is currently visible on the screen, including any text, profile details, and interactive UI elements."
            : trimmedQuestion

        if MorphEnvironment.isTestingEnvironment {
            let modeLabel = includeVision ? "vision" : "fast"
            return AgentToolResult(
                success: true,
                output: "[TestMode] Screen vision analysis (mode: \(modeLabel)) for question: \(promptText)"
            )
        }

        let capture: (image: CGImage, windowsSummary: String, windowCount: Int)
        do {
            capture = try await captureMainDisplayWithScreenCaptureKit()
            MorphPermissionCoordinator.shared.setScreenCaptureVerified(true)
        } catch {
            MorphPermissionCoordinator.shared.setScreenCaptureVerified(false)
            _ = await MorphPermissionCoordinator.shared.requestScreenCaptureIfNeeded()
            return AgentToolResult(
                success: false,
                output: screenCapturePermissionErrorMessage(detail: error.localizedDescription)
            )
        }

        let ocrStart = DispatchTime.now().uptimeNanoseconds
        let ocrText = await Task.detached(priority: .userInitiated) {
            recognizeText(in: capture.image, recognitionLevel: .fast)
        }.value
        let ocrMs = Int((DispatchTime.now().uptimeNanoseconds - ocrStart) / 1_000_000)

        var visionSummary: String?
        var visionError: String?
        if includeVision {
            let clampedTimeout = max(1.0, min(visionTimeoutSeconds, 30.0))
            if let jpegData = encodeJPEGData(from: capture.image, maxDimension: 768, quality: 0.72) {
                let base64Image = jpegData.base64EncodedString()
                let visionPrompt = capture.windowsSummary.isEmpty
                    ? promptText
                    : "Visible windows:\n\(capture.windowsSummary)\n\nQuestion: \(promptText)"
                let message = OllamaChatMessage(
                    role: "user",
                    content: visionPrompt,
                    images: [base64Image]
                )

                do {
                    visionSummary = try await runWithTimeout(seconds: clampedTimeout) {
                        let muse = MuseBackend(timeoutInterval: clampedTimeout)
                        guard let discovered = await LocalModelDiscovery.discover(museBackend: muse) else {
                            throw MuseBackendError.unreachable(MuseBackend.displayEndpoint(for: muse.baseURL))
                        }
                        let visionModel = resolveVisionModel(from: discovered.models)
                        let response = try await discovered.backend.chat(
                            model: visionModel,
                            messages: [message],
                            tools: nil,
                            think: false
                        )
                        let content = response.message.content.trimmingCharacters(in: .whitespacesAndNewlines)
                        if content.isEmpty {
                            throw NSError(
                                domain: "MorphScreenVision",
                                code: 2,
                                userInfo: [NSLocalizedDescriptionKey: "Vision model '\(visionModel)' returned an empty response."]
                            )
                        }
                        return content
                    }
                } catch {
                    visionError = error.localizedDescription
                }
            } else {
                visionError = "Failed to encode captured screen image as JPEG."
            }
        }

        let totalMs = Int((DispatchTime.now().uptimeNanoseconds - startTime) / 1_000_000)
        let metadata = "capture: \(capture.image.width)x\(capture.image.height), visible_windows: \(capture.windowCount), ocr_ms: \(ocrMs), total_ms: \(totalMs), mode: \(includeVision ? "vision" : "fast")"

        let report = assembleScreenVisionReport(
            windowsSummary: capture.windowsSummary,
            ocrText: ocrText,
            visionAnalysis: visionSummary,
            visionError: visionError,
            screenMetadata: metadata
        )
        let hasUsableContent = !capture.windowsSummary.isEmpty || !ocrText.isEmpty || (visionSummary?.isEmpty == false)
        return AgentToolResult(success: hasUsableContent, output: report)
    }

    /// Formats an actionable error explaining macOS TCC Screen Recording requirements and stale ad-hoc CDHash entries.
    public static func screenCapturePermissionErrorMessage(detail: String) -> String {
        return "Screen Recording permission is not active for this Morph build (\(detail)). " +
            "Enable Morph in System Settings > Privacy & Security > Screen & System Audio Recording. " +
            "If Morph is already toggled ON from an earlier ad-hoc build, remove it with '-' and re-add it (or run `tccutil reset ScreenCapture com.morph.notch`) so macOS binds the grant to the current signing certificate."
    }

    /// Captures the main display in memory via ScreenCaptureKit, excluding Morph's own windows.
    private static func captureMainDisplayWithScreenCaptureKit() async throws -> (image: CGImage, windowsSummary: String, windowCount: Int) {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        let mainDisplayID = CGMainDisplayID()
        guard let display = content.displays.first(where: { $0.displayID == mainDisplayID }) ?? content.displays.first else {
            throw NSError(domain: "MorphScreenCapture", code: 1, userInfo: [NSLocalizedDescriptionKey: "No active display found"])
        }

        let ownBundleID = Bundle.main.bundleIdentifier
        let ownPID = ProcessInfo.processInfo.processIdentifier
        let excludedApps = content.applications.filter { app in
            if app.processID == ownPID { return true }
            if let ownBundleID, app.bundleIdentifier == ownBundleID { return true }
            return false
        }

        let visibleWindows = content.windows.filter { window in
            guard window.isOnScreen, window.windowLayer == 0 else { return false }
            guard window.frame.width >= 40, window.frame.height >= 40 else { return false }
            if let ownerPID = window.owningApplication?.processID, ownerPID == ownPID { return false }
            if let ownBundleID, window.owningApplication?.bundleIdentifier == ownBundleID { return false }
            return true
        }

        let windowsSummary = visibleWindows.prefix(15).map { window in
            let appName = window.owningApplication?.applicationName ?? "Unknown"
            let title = (window.title ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let w = safeInt(Double(window.frame.width))
            let h = safeInt(Double(window.frame.height))
            let x = safeInt(Double(window.frame.origin.x))
            let y = safeInt(Double(window.frame.origin.y))
            if title.isEmpty {
                return "- \(appName) (\(w)x\(h) at \(x),\(y))"
            }
            return "- \(appName): \"\(title)\" (\(w)x\(h) at \(x),\(y))"
        }.joined(separator: "\n")

        let filter = SCContentFilter(display: display, excludingApplications: excludedApps, exceptingWindows: [])
        let config = SCStreamConfiguration()
        let maxCaptureDimension = 2048.0
        let displayWidth = Double(display.width)
        let displayHeight = Double(display.height)
        let scale = min(1.0, maxCaptureDimension / max(displayWidth, displayHeight, 1.0))
        config.width = max(1, Int((displayWidth * scale).rounded()))
        config.height = max(1, Int((displayHeight * scale).rounded()))
        config.showsCursor = true
        config.capturesAudio = false

        let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
        return (image, windowsSummary, visibleWindows.count)
    }

    /// Runs on-device Apple Vision OCR on a `CGImage` and returns top-to-bottom recognized text.
    /// Defaults to `.fast` recognition (~100ms) so screen reading stays sub-second.
    public static func recognizeText(
        in image: CGImage,
        maxCharacters: Int = 6000,
        recognitionLevel: VNRequestTextRecognitionLevel = .fast
    ) -> String {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = recognitionLevel
        request.usesLanguageCorrection = (recognitionLevel == .accurate)

        let handler = VNImageRequestHandler(cgImage: image, options: [:])
        do {
            try handler.perform([request])
        } catch {
            return ""
        }

        guard let observations = request.results, !observations.isEmpty else {
            return ""
        }

        // Vision bounding boxes use bottom-left origin; sort top-to-bottom, then left-to-right.
        let sorted = observations.sorted { lhs, rhs in
            let yDiff = abs(lhs.boundingBox.origin.y - rhs.boundingBox.origin.y)
            if yDiff > 0.015 {
                return lhs.boundingBox.origin.y > rhs.boundingBox.origin.y
            }
            return lhs.boundingBox.origin.x < rhs.boundingBox.origin.x
        }

        var lines: [String] = []
        for observation in sorted {
            if let candidate = observation.topCandidates(1).first {
                let text = candidate.string.trimmingCharacters(in: .whitespacesAndNewlines)
                if !text.isEmpty {
                    lines.append(text)
                }
            }
        }
        return truncateOutput(lines.joined(separator: "\n"), limit: maxCharacters)
    }

    /// Downscales a `CGImage` to `maxDimension` and encodes it as JPEG data for fast local VLM inference.
    public static func encodeJPEGData(
        from image: CGImage,
        maxDimension: CGFloat = 1280,
        quality: CGFloat = 0.75
    ) -> Data? {
        let width = CGFloat(image.width)
        let height = CGFloat(image.height)
        guard width > 0, height > 0 else { return nil }

        let scale = min(1.0, maxDimension / max(width, height))
        let targetWidth = max(1, Int((width * scale).rounded()))
        let targetHeight = max(1, Int((height * scale).rounded()))

        let outputImage: CGImage
        if targetWidth == image.width && targetHeight == image.height {
            outputImage = image
        } else {
            let colorSpace = image.colorSpace ?? CGColorSpaceCreateDeviceRGB()
            guard let context = CGContext(
                data: nil,
                width: targetWidth,
                height: targetHeight,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: colorSpace,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else {
                return nil
            }
            context.interpolationQuality = .high
            context.draw(image, in: CGRect(x: 0, y: 0, width: targetWidth, height: targetHeight))
            guard let scaled = context.makeImage() else { return nil }
            outputImage = scaled
        }

        let mutableData = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            mutableData,
            UTType.jpeg.identifier as CFString,
            1,
            nil
        ) else {
            return nil
        }
        let options: [CFString: Any] = [
            kCGImageDestinationLossyCompressionQuality: min(max(quality, 0.1), 1.0)
        ]
        CGImageDestinationAddImage(destination, outputImage, options as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return mutableData as Data
    }

    /// Combines visible window metadata, OCR text, and optional local vision AI output into a structured report.
    public static func assembleScreenVisionReport(
        windowsSummary: String,
        ocrText: String,
        visionAnalysis: String?,
        visionError: String?,
        screenMetadata: String? = nil
    ) -> String {
        var sections: [String] = []
        if let meta = screenMetadata?.trimmingCharacters(in: .whitespacesAndNewlines), !meta.isEmpty {
            sections.append("[Screen Metadata]\n\(meta)")
        }

        let trimmedWindows = windowsSummary.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedWindows.isEmpty {
            sections.append("[Visible Windows]\n\(trimmedWindows)")
        }

        let trimmedOCR = ocrText.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedOCR.isEmpty {
            sections.append("[Screen Text (OCR)]\n\(trimmedOCR)")
        }

        if let analysis = visionAnalysis?.trimmingCharacters(in: .whitespacesAndNewlines), !analysis.isEmpty {
            sections.append("[Screen Vision]\n\(analysis)")
        } else if let error = visionError?.trimmingCharacters(in: .whitespacesAndNewlines), !error.isEmpty {
            sections.append("[Screen Vision]\n(unavailable: \(error))")
        }

        if sections.isEmpty {
            return "Screen capture succeeded, but no visible windows, text, or vision analysis were produced."
        }
        return sections.joined(separator: "\n\n")
    }

    /// Runs an async operation with a hard wall-clock timeout so VLM calls can never stall indefinitely.
    public static func runWithTimeout<T: Sendable>(
        seconds: TimeInterval,
        operation: @escaping @Sendable () async throws -> T
    ) async throws -> T {
        let timeoutNs = UInt64(max(0.05, seconds) * 1_000_000_000)
        return try await withThrowingTaskGroup(of: T.self) { group in
            group.addTask {
                try await operation()
            }
            group.addTask {
                try await Task.sleep(nanoseconds: timeoutNs)
                throw NSError(
                    domain: "MorphScreenVision",
                    code: 408,
                    userInfo: [NSLocalizedDescriptionKey: "Vision analysis timed out after \(Int(seconds.rounded()))s; returning windows and OCR text."]
                )
            }
            let result = try await group.next()!
            group.cancelAll()
            return result
        }
    }

    private static func resolveVisionModel(from models: [String]) -> String {
        guard !models.isEmpty else {
            return MuseBackend.environmentModel ?? ""
        }
        if let envModel = MuseBackend.environmentModel,
           let match = models.first(where: { $0.caseInsensitiveCompare(envModel) == .orderedSame }) {
            return match
        }
        let preferredVisionModels = ["muse", "anthropic-local", "gemma4:12b", "gemma4", "qwen3.8:27b", "qwen3.8"]
        for candidate in preferredVisionModels {
            if let exact = models.first(where: { $0.caseInsensitiveCompare(candidate) == .orderedSame }) {
                return exact
            }
            if let prefix = models.first(where: { $0.lowercased().hasPrefix(candidate) }) {
                return prefix
            }
            if let contains = models.first(where: { $0.lowercased().contains(candidate) }) {
                return contains
            }
        }
        return models[0]
    }

    private static func fallbackInspectWithoutAccessibility(appName: String?) async -> AgentToolResult {
        let env = await MainActor.run { liveBrowserEnvironment() }
        let requestedTarget: BrowserTarget? = {
            guard let requested = appName?.trimmingCharacters(in: .whitespacesAndNewlines), !requested.isEmpty else {
                return nil
            }
            if case .success(let resolved) = resolveBrowserTarget(
                appName: requested,
                frontmostApp: env.frontmostApp,
                defaultBrowser: env.defaultBrowser,
                runningApps: env.runningApps
            ) {
                return resolved
            }
            return nil
        }()

        let frontmostBrowserTarget: BrowserTarget? = {
            guard appName?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty != false,
                  let frontmost = env.frontmostApp else {
                return nil
            }
            if matchKnownBrowser(candidate: frontmost) != nil
                || (env.defaultBrowser != nil && candidatesMatch(frontmost, env.defaultBrowser!)) {
                return target(from: frontmost)
            }
            return nil
        }()

        let browserTarget = requestedTarget ?? frontmostBrowserTarget

        let visionQuestion = "List the visible content, profile details, and interactive UI elements with approximate positions"

        if let browser = browserTarget, browser.kind != .fallbackOnly {
            async let browserResult = readBrowserPage(appName: browser.appName)
            async let visionResult = readScreenVision(question: visionQuestion)
            let (bRes, vRes) = await (browserResult, visionResult)

            var sections: [String] = []
            if bRes.success {
                sections.append("[Browser Page]\n\(bRes.output)")
            }
            if vRes.success {
                sections.append("[Screen Vision]\n\(vRes.output)")
            }

            if !sections.isEmpty {
                return AgentToolResult(
                    success: true,
                    output: "Accessibility permission not granted; inspected via browser & screen vision:\n\n" + sections.joined(separator: "\n\n")
                )
            }

            return AgentToolResult(
                success: false,
                output: "Accessibility permission not granted, and fallback inspection failed.\nBrowser: \(bRes.output)\nVision: \(vRes.output)"
            )
        }

        let vRes = await readScreenVision(question: visionQuestion)
        if vRes.success {
            return AgentToolResult(
                success: true,
                output: "Accessibility permission not granted; inspected via screen vision:\n\n[Screen Vision]\n\(vRes.output)"
            )
        }

        return AgentToolResult(
            success: false,
            output: "Accessibility permission not granted, and screen vision fallback failed: \(vRes.output)"
        )
    }

    @MainActor
    private static func inspectUIElementsWithAccessibility(appName: String?, maxElements: Int) -> AgentToolResult {

        let targetApp: NSRunningApplication?
        if let requested = appName?.trimmingCharacters(in: .whitespacesAndNewlines), !requested.isEmpty {
            let lower = requested.lowercased()
            targetApp = NSWorkspace.shared.runningApplications.first { app in
                (app.localizedName?.lowercased() == lower) ||
                (app.localizedName?.lowercased().contains(lower) == true)
            }
        } else {
            targetApp = NSWorkspace.shared.frontmostApplication
        }

        guard let app = targetApp else {
            let name = appName ?? "frontmost application"
            return AgentToolResult(success: false, output: "Could not find running application '\(name)'.")
        }

        let appElement = AXUIElementCreateApplication(app.processIdentifier)
        let interactiveRoles: Set<String> = [
            kAXButtonRole as String,
            kAXTextFieldRole as String,
            kAXTextAreaRole as String,
            "AXSearchField",
            "AXSecureTextField",
            kAXComboBoxRole as String,
            kAXPopUpButtonRole as String,
            kAXCheckBoxRole as String,
            kAXRadioButtonRole as String,
            "AXLink",
            kAXMenuItemRole as String,
            "AXTabButton"
        ]

        var roots: [AXUIElement] = []
        if let focusedWindow = axElementAttribute(appElement, attribute: kAXFocusedWindowAttribute as String) {
            roots.append(focusedWindow)
        } else if let windows = axElementArrayAttribute(appElement, attribute: kAXWindowsAttribute as String), !windows.isEmpty {
            roots.append(windows[0])
        }
        if let menuBar = axElementAttribute(appElement, attribute: kAXMenuBarAttribute as String) {
            roots.append(menuBar)
        }

        if roots.isEmpty {
            roots.append(appElement)
        }

        var lines: [String] = []
        var queue: [(element: AXUIElement, depth: Int)] = roots.map { ($0, 0) }
        var index = 0
        let maxDepth = 8
        let maxVisited = 600

        while index < queue.count && lines.count < maxElements && index < maxVisited {
            let current = queue[index]
            index += 1

            let role = axStringAttribute(current.element, attribute: kAXRoleAttribute as String) ?? ""
            if interactiveRoles.contains(role),
               let center = axCenterPoint(current.element) {
                let label = axLabel(current.element)
                let shortRole = role.hasPrefix("AX") ? String(role.dropFirst(2)) : role
                let x = safeInt(Double(center.x))
                let y = safeInt(Double(center.y))
                if label.isEmpty {
                    lines.append("[\(shortRole)] at (\(x), \(y))")
                } else {
                    lines.append("[\(shortRole)] \"\(label)\" at (\(x), \(y))")
                }
            }

            if current.depth < maxDepth,
               let children = axElementArrayAttribute(current.element, attribute: kAXChildrenAttribute as String) {
                for child in children {
                    queue.append((child, current.depth + 1))
                }
            }
        }

        let header = "UI elements for \(app.localizedName ?? "App") (\(lines.count) found):"
        if lines.isEmpty {
            return AgentToolResult(success: true, output: "\(header)\n(no interactive elements found)")
        }
        return AgentToolResult(success: true, output: "\(header)\n" + lines.joined(separator: "\n"))
    }

    private static func axElementAttribute(_ element: AXUIElement, attribute: String) -> AXUIElement? {
        var value: CFTypeRef?
        let err = AXUIElementCopyAttributeValue(element, attribute as CFString, &value)
        guard err == .success, let value, CFGetTypeID(value) == AXUIElementGetTypeID() else {
            return nil
        }
        return (value as! AXUIElement)
    }

    private static func axElementArrayAttribute(_ element: AXUIElement, attribute: String) -> [AXUIElement]? {
        var value: CFTypeRef?
        let err = AXUIElementCopyAttributeValue(element, attribute as CFString, &value)
        guard err == .success, let array = value as? [AXUIElement] else {
            return nil
        }
        return array
    }

    private static func axStringAttribute(_ element: AXUIElement, attribute: String) -> String? {
        var value: CFTypeRef?
        let err = AXUIElementCopyAttributeValue(element, attribute as CFString, &value)
        guard err == .success else { return nil }
        return value as? String
    }

    private static func axLabel(_ element: AXUIElement) -> String {
        let candidates = [
            axStringAttribute(element, attribute: kAXTitleAttribute as String),
            axStringAttribute(element, attribute: kAXDescriptionAttribute as String),
            axStringAttribute(element, attribute: kAXValueAttribute as String)
        ]
        for candidate in candidates {
            if let text = candidate?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty {
                let single = text.replacingOccurrences(of: "\n", with: " ")
                return single.count > 48 ? String(single.prefix(45)) + "..." : single
            }
        }
        return ""
    }

    private static func axCenterPoint(_ element: AXUIElement) -> CGPoint? {
        var posRef: CFTypeRef?
        var sizeRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXPositionAttribute as CFString, &posRef) == .success,
              AXUIElementCopyAttributeValue(element, kAXSizeAttribute as CFString, &sizeRef) == .success,
              let posVal = posRef, CFGetTypeID(posVal) == AXValueGetTypeID(),
              let sizeVal = sizeRef, CFGetTypeID(sizeVal) == AXValueGetTypeID() else {
            return nil
        }
        var point = CGPoint.zero
        var size = CGSize.zero
        guard AXValueGetValue(posVal as! AXValue, .cgPoint, &point),
              AXValueGetValue(sizeVal as! AXValue, .cgSize, &size),
              size.width > 0, size.height > 0 else {
            return nil
        }
        return CGPoint(x: point.x + size.width / 2.0, y: point.y + size.height / 2.0)
    }

    // MARK: - Extended Virtual Computer Tools (NOCA)

    public static func nocaFileEdit(
        path: String,
        target: String,
        replacement: String,
        nodeHome: URL? = nil,
        fileManager: FileManager = .default
    ) -> AgentToolResult {
        let trimmedPath = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedPath.isEmpty else {
            return AgentToolResult(success: false, output: MorphVirtualComputerError.emptyPath.localizedDescription)
        }
        guard !target.isEmpty else {
            return AgentToolResult(success: false, output: "Target text for noca_file_edit cannot be empty.")
        }
        do {
            let resolved = try MorphVirtualComputer.resolvePath(trimmedPath, nodeHome: nodeHome, fileManager: fileManager)
            var isDir: ObjCBool = false
            guard fileManager.fileExists(atPath: resolved.path, isDirectory: &isDir) else {
                return AgentToolResult(success: false, output: "Virtual file not found: \(trimmedPath)")
            }
            guard !isDir.boolValue else {
                return AgentToolResult(success: false, output: "'\(trimmedPath)' is a directory.")
            }
            let content = try String(contentsOf: resolved, encoding: .utf8)
            var ranges: [Range<String.Index>] = []
            var searchStart = content.startIndex
            while searchStart < content.endIndex,
                  let found = content.range(of: target, range: searchStart..<content.endIndex) {
                ranges.append(found)
                searchStart = found.upperBound
            }
            guard !ranges.isEmpty else {
                return AgentToolResult(success: false, output: "Target text not found in \(trimmedPath).")
            }
            guard ranges.count == 1 else {
                return AgentToolResult(
                    success: false,
                    output: "Target text matched \(ranges.count) times in \(trimmedPath); provide a more specific target."
                )
            }
            var updated = content
            updated.replaceSubrange(ranges[0], with: replacement)
            try Data(updated.utf8).write(to: resolved, options: .atomic)
            return AgentToolResult(
                success: true,
                output: "Edited \(resolved.path) (replaced \(target.count) chars with \(replacement.count) chars)."
            )
        } catch {
            return AgentToolResult(success: false, output: error.localizedDescription)
        }
    }

    public static func nocaFileSearch(
        query: String,
        path: String? = nil,
        nodeHome: URL? = nil,
        fileManager: FileManager = .default
    ) -> AgentToolResult {
        let trimmedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedQuery.isEmpty else {
            return AgentToolResult(success: false, output: "Search query cannot be empty.")
        }
        let targetPath = (path?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 } ?? "."
        do {
            let resolved = try MorphVirtualComputer.resolvePath(targetPath, nodeHome: nodeHome, fileManager: fileManager)
            var isDir: ObjCBool = false
            guard fileManager.fileExists(atPath: resolved.path, isDirectory: &isDir) else {
                return AgentToolResult(success: false, output: "Virtual path not found: \(targetPath)")
            }

            let loweredQuery = trimmedQuery.lowercased()
            var matches: [String] = []
            let maxMatches = 50

            let candidateFiles: [URL]
            if isDir.boolValue {
                let enumerator = fileManager.enumerator(
                    at: resolved,
                    includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey],
                    options: [.skipsHiddenFiles]
                )
                var collected: [URL] = []
                while let next = enumerator?.nextObject() as? URL {
                    let values = try? next.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
                    if values?.isRegularFile == true {
                        collected.append(next)
                    }
                }
                candidateFiles = collected.sorted { $0.path < $1.path }
            } else {
                candidateFiles = [resolved]
            }

            let basePath = isDir.boolValue ? resolved.path : resolved.deletingLastPathComponent().path
            for fileURL in candidateFiles {
                guard matches.count < maxMatches else { break }
                let relPath: String
                if fileURL.path.hasPrefix(basePath + "/") {
                    relPath = String(fileURL.path.dropFirst(basePath.count + 1))
                } else {
                    relPath = fileURL.lastPathComponent
                }
                if relPath.lowercased().contains(loweredQuery) {
                    matches.append("[file] \(relPath)")
                }
                let size = (try? fileURL.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
                guard size <= 512 * 1024,
                      let data = try? Data(contentsOf: fileURL),
                      let text = String(data: data, encoding: .utf8) else {
                    continue
                }
                let lines = text.components(separatedBy: .newlines)
                for (index, line) in lines.enumerated() {
                    if line.lowercased().contains(loweredQuery) {
                        let clipped = line.trimmingCharacters(in: .whitespacesAndNewlines)
                        let display = clipped.count > 140 ? String(clipped.prefix(137)) + "..." : clipped
                        matches.append("\(relPath):\(index + 1): \(display)")
                        if matches.count >= maxMatches { break }
                    }
                }
            }

            if matches.isEmpty {
                return AgentToolResult(success: true, output: "No matches for '\(trimmedQuery)' in \(targetPath).")
            }
            return AgentToolResult(success: true, output: matches.joined(separator: "\n"))
        } catch {
            return AgentToolResult(success: false, output: error.localizedDescription)
        }
    }

    @MainActor
    public static func nocaBrowserExtract(
        mode: String = "text",
        selector: String? = nil
    ) async -> AgentToolResult {
        let normalizedMode = mode.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let allowedModes: Set<String> = ["links", "tables", "headings", "text"]
        let resolvedMode = allowedModes.contains(normalizedMode) ? normalizedMode : "text"

        let selectorJSON: String
        if let selector = selector?.trimmingCharacters(in: .whitespacesAndNewlines), !selector.isEmpty,
           let encoded = try? JSONSerialization.data(withJSONObject: [selector]),
           let str = String(data: encoded, encoding: .utf8) {
            selectorJSON = "\(str)[0]"
        } else {
            selectorJSON = "null"
        }

        let script = """
        (() => {
            const mode = "\(resolvedMode)";
            const sel = \(selectorJSON);
            const root = sel ? document.querySelector(sel) : document.body;
            if (!root) return "Selector not found: " + sel;
            if (mode === "links") {
                const links = Array.from(root.querySelectorAll("a[href]")).slice(0, 40).map(a => {
                    const text = (a.innerText || a.getAttribute("aria-label") || "").replace(/\\s+/g, " ").trim().slice(0, 80);
                    return `[${text || "link"}](${a.href})`;
                });
                return links.length ? links.join("\\n") : "(no links found)";
            }
            if (mode === "headings") {
                const heads = Array.from(root.querySelectorAll("h1,h2,h3,h4,h5,h6")).slice(0, 40).map(h => {
                    const level = Number(h.tagName.slice(1)) || 1;
                    const text = (h.innerText || "").replace(/\\s+/g, " ").trim();
                    return `${"#".repeat(level)} ${text}`;
                }).filter(Boolean);
                return heads.length ? heads.join("\\n") : "(no headings found)";
            }
            if (mode === "tables") {
                const rows = Array.from(root.querySelectorAll("table tr")).slice(0, 30).map(tr => {
                    const cells = Array.from(tr.querySelectorAll("th,td")).map(c => (c.innerText || "").replace(/\\s+/g, " ").trim());
                    return "| " + cells.join(" | ") + " |";
                });
                return rows.length ? rows.join("\\n") : "(no tables found)";
            }
            const text = (root.innerText || "").replace(/\\n{3,}/g, "\\n\\n").trim();
            return text.length > 4000 ? text.slice(0, 3980) + "\\n...[truncated]" : (text || "(empty)");
        })();
        """

        do {
            let value = try await MorphSandboxBrowser.shared.evaluateJS(script)
            let output = (value as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return AgentToolResult(success: true, output: output.isEmpty ? "(empty)" : output)
        } catch {
            return AgentToolResult(success: false, output: "Browser extract failed: \(error.localizedDescription)")
        }
    }

    public static func webSearch(
        query: String,
        maxResults: Int = 5,
        session: URLSession? = nil
    ) async -> AgentToolResult {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return AgentToolResult(success: false, output: "Search query cannot be empty.")
        }

        let cappedMax = max(1, min(maxResults, 10))
        var components = URLComponents(string: "https://html.duckduckgo.com/html/")
        components?.queryItems = [URLQueryItem(name: "q", value: trimmed)]
        guard let url = components?.url else {
            return AgentToolResult(success: false, output: "Failed to encode search query.")
        }

        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 12)
        request.httpMethod = "GET"
        request.setValue(
            "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/124.0.0.0 Safari/537.36",
            forHTTPHeaderField: "User-Agent"
        )
        request.setValue("text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8", forHTTPHeaderField: "Accept")
        request.setValue("en-US,en;q=0.9", forHTTPHeaderField: "Accept-Language")

        let activeSession: URLSession
        if let session {
            activeSession = session
        } else {
            let config = URLSessionConfiguration.ephemeral
            config.httpCookieStorage = nil
            config.httpShouldSetCookies = false
            config.timeoutIntervalForRequest = 12
            config.timeoutIntervalForResource = 15
            activeSession = URLSession(configuration: config)
        }

        do {
            let (data, response) = try await activeSession.data(for: request)
            guard let http = response as? HTTPURLResponse else {
                return AgentToolResult(success: false, output: "Non-HTTP response from search provider.")
            }
            guard (200..<400).contains(http.statusCode) else {
                return AgentToolResult(success: false, output: "Search request failed with HTTP \(http.statusCode).")
            }
            let html = String(decoding: data, as: UTF8.self)
            let results = parseDuckDuckGoHTML(html, maxResults: cappedMax)
            if results.isEmpty {
                return AgentToolResult(success: true, output: "No search results found for \"\(trimmed)\".")
            }
            let formatted = results.enumerated().map { idx, item in
                var lines = ["\(idx + 1). \(item.title)", "   URL: \(item.url)"]
                if !item.snippet.isEmpty {
                    lines.append("   \(item.snippet)")
                }
                return lines.joined(separator: "\n")
            }.joined(separator: "\n\n")
            return AgentToolResult(success: true, output: formatted)
        } catch {
            return AgentToolResult(success: false, output: "Web search failed: \(error.localizedDescription)")
        }
    }

    public static func nocaHttpFetch(
        urlString: String,
        method: String = "GET",
        headers: [String: String]? = nil,
        body: String? = nil,
        extractText: Bool = true,
        maxBytes: Int = 32_768,
        session: URLSession? = nil
    ) async -> AgentToolResult {
        let trimmed = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https" else {
            return AgentToolResult(success: false, output: "Invalid URL for noca_http_fetch (only http/https supported).")
        }

        if let ssrfError = validatePublicHTTPURL(url) {
            return AgentToolResult(success: false, output: ssrfError)
        }

        let normalizedMethod = method.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        let allowedMethods: Set<String> = ["GET", "POST", "PUT", "PATCH", "DELETE"]
        guard allowedMethods.contains(normalizedMethod) else {
            return AgentToolResult(
                success: false,
                output: "Unsupported HTTP method '\(method)' for noca_http_fetch. Allowed: GET, POST, PUT, PATCH, DELETE."
            )
        }

        let cappedBytes = max(1024, min(maxBytes, 262_144))
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        request.httpMethod = normalizedMethod
        request.setValue("MorphVirtualComputer/1.0", forHTTPHeaderField: "User-Agent")
        if let headers {
            for (key, value) in headers where !VirtualTerminalPolicy.shouldStripEnvironmentKey(key) {
                request.setValue(value, forHTTPHeaderField: key)
            }
        }
        if let body, !body.isEmpty {
            request.httpBody = Data(body.utf8)
        }
        // Strip any secret-like headers if present.
        if let allHeaders = request.allHTTPHeaderFields {
            for key in allHeaders.keys where VirtualTerminalPolicy.shouldStripEnvironmentKey(key) {
                request.setValue(nil, forHTTPHeaderField: key)
            }
        }

        let activeSession: URLSession
        if let session {
            activeSession = session
        } else {
            let config = URLSessionConfiguration.ephemeral
            config.httpCookieStorage = nil
            config.httpShouldSetCookies = false
            config.timeoutIntervalForRequest = 15
            config.timeoutIntervalForResource = 15
            activeSession = URLSession(configuration: config)
        }
        defer {
            if session == nil {
                activeSession.finishTasksAndInvalidate()
            }
        }

        let redirectDelegate = SSRFRedirectDelegate()

        do {
            let (data, response) = try await activeSession.data(for: request, delegate: redirectDelegate)
            if let blockedReason = redirectDelegate.blockedReason {
                return AgentToolResult(success: false, output: blockedReason)
            }
            guard let http = response as? HTTPURLResponse else {
                return AgentToolResult(success: false, output: "Non-HTTP response from \(trimmed).")
            }
            guard (200..<400).contains(http.statusCode) else {
                return AgentToolResult(success: false, output: "HTTP \(http.statusCode) from \(trimmed).")
            }

            let contentType = (http.value(forHTTPHeaderField: "Content-Type") ?? "").lowercased()
            let rawSliceForDetection = String(decoding: data.prefix(512), as: UTF8.self)
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .lowercased()
            let looksLikeHTML = contentType.contains("text/html")
                || contentType.contains("application/xhtml+xml")
                || rawSliceForDetection.hasPrefix("<!doctype html")
                || rawSliceForDetection.hasPrefix("<html")

            if extractText && looksLikeHTML {
                let rawHTML = String(decoding: data.prefix(512_000), as: UTF8.self)
                let extracted = stripHTMLToText(rawHTML)
                let extractedData = Data(extracted.utf8)
                let clipped = extractedData.prefix(cappedBytes)
                let textBody = String(decoding: clipped, as: UTF8.self)
                let suffix = extractedData.count > cappedBytes
                    ? "\n... [truncated at \(cappedBytes) of \(extractedData.count) bytes]"
                    : ""
                return AgentToolResult(success: true, output: "HTTP \(http.statusCode) (\(url.absoluteString))\n\(textBody)\(suffix)")
            }

            let slice = data.prefix(cappedBytes)
            let responseBody = String(decoding: slice, as: UTF8.self)
            let suffix = data.count > cappedBytes ? "\n... [truncated at \(cappedBytes) of \(data.count) bytes]" : ""
            return AgentToolResult(success: true, output: "HTTP \(http.statusCode) (\(url.absoluteString))\n\(responseBody)\(suffix)")
        } catch {
            if let blockedReason = redirectDelegate.blockedReason {
                return AgentToolResult(success: false, output: blockedReason)
            }
            return AgentToolResult(success: false, output: "HTTP fetch failed: \(error.localizedDescription)")
        }
    }

    private final class SSRFRedirectDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
        private let lock = NSLock()
        private var _blockedReason: String?

        var blockedReason: String? {
            lock.lock()
            defer { lock.unlock() }
            return _blockedReason
        }

        func urlSession(
            _ session: URLSession,
            task: URLSessionTask,
            willPerformHTTPRedirection response: HTTPURLResponse,
            newRequest request: URLRequest,
            completionHandler: @escaping (URLRequest?) -> Void
        ) {
            guard let redirectURL = request.url else {
                lock.lock()
                _blockedReason = "Blocked HTTP redirect to missing URL."
                lock.unlock()
                completionHandler(nil)
                return
            }
            if let reason = OSAutomationTools.validatePublicHTTPURL(redirectURL) {
                lock.lock()
                _blockedReason = reason
                lock.unlock()
                completionHandler(nil)
                return
            }
            completionHandler(request)
        }
    }

    public static func validatePublicHTTPURL(_ url: URL) -> String? {
        guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else {
            return "Blocked URL with unsupported scheme '\(url.scheme ?? "")' (only http/https supported)."
        }
        guard let rawHost = url.host, !rawHost.isEmpty else {
            return "Blocked URL without a valid host."
        }

        var host = rawHost
            .trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
            .lowercased()
        while host.hasSuffix(".") {
            host.removeLast()
        }
        guard !host.isEmpty else {
            return "Blocked URL without a valid host."
        }

        if host == "localhost" || host.hasSuffix(".localhost") || host == "local" || host.hasSuffix(".local") {
            return "Blocked SSRF target host '\(host)'."
        }

        let labels = host.split(separator: ".", omittingEmptySubsequences: false)
        if !labels.isEmpty && labels.allSatisfy({ label in
            guard !label.isEmpty else { return false }
            if label.hasPrefix("0x") || label.hasPrefix("0X") {
                return label.dropFirst(2).allSatisfy(\.isHexDigit)
            }
            return label.allSatisfy(\.isNumber)
        }) {
            if labels.count != 4 || labels.contains(where: { $0.count > 1 && $0.hasPrefix("0") }) {
                return "Blocked non-canonical numeric IP host '\(host)'."
            }
        }

        var ipv4 = in_addr()
        if inet_pton(AF_INET, host, &ipv4) == 1 {
            if isBlockedIPv4(ipv4) {
                return "Blocked SSRF target private/loopback IPv4 '\(host)'."
            }
            return nil
        }

        var ipv6 = in6_addr()
        if inet_pton(AF_INET6, host, &ipv6) == 1 {
            if isBlockedIPv6(ipv6) {
                return "Blocked SSRF target private/loopback IPv6 '\(host)'."
            }
            return nil
        }

        var hints = addrinfo(
            ai_flags: AI_ADDRCONFIG,
            ai_family: AF_UNSPEC,
            ai_socktype: SOCK_STREAM,
            ai_protocol: 0,
            ai_addrlen: 0,
            ai_canonname: nil,
            ai_addr: nil,
            ai_next: nil
        )
        var results: UnsafeMutablePointer<addrinfo>?
        let status = getaddrinfo(host, nil, &hints, &results)
        guard status == 0, let first = results else {
            return "Blocked SSRF target host '\(host)' (DNS resolution failed)."
        }
        defer { freeaddrinfo(first) }
        var resolvedAnyAddress = false
        var current: UnsafeMutablePointer<addrinfo>? = first
        while let entry = current {
            if let addr = entry.pointee.ai_addr {
                if entry.pointee.ai_family == AF_INET {
                    resolvedAnyAddress = true
                    let sin = addr.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee }
                    if isBlockedIPv4(sin.sin_addr) {
                        return "Blocked SSRF target host '\(host)' resolving to private/loopback IPv4."
                    }
                } else if entry.pointee.ai_family == AF_INET6 {
                    resolvedAnyAddress = true
                    let sin6 = addr.withMemoryRebound(to: sockaddr_in6.self, capacity: 1) { $0.pointee }
                    if isBlockedIPv6(sin6.sin6_addr) {
                        return "Blocked SSRF target host '\(host)' resolving to private/loopback IPv6."
                    }
                }
            }
            current = entry.pointee.ai_next
        }

        if !resolvedAnyAddress {
            return "Blocked SSRF target host '\(host)' (no valid IPv4/IPv6 addresses resolved)."
        }

        return nil
    }

    private static func isBlockedIPv4(_ addr: in_addr) -> Bool {
        let value = UInt32(bigEndian: addr.s_addr)
        let b0 = UInt8((value >> 24) & 0xFF)
        let b1 = UInt8((value >> 16) & 0xFF)

        if b0 == 0 { return true }
        if b0 == 10 { return true }
        if b0 == 100 && (64...127).contains(b1) { return true }
        if b0 == 127 { return true }
        if b0 == 169 && b1 == 254 { return true }
        if b0 == 172 && (16...31).contains(b1) { return true }
        if b0 == 192 && b1 == 168 { return true }
        if b0 == 198 && (b1 == 18 || b1 == 19) { return true }
        if b0 >= 224 { return true }
        return false
    }

    private static func isBlockedIPv6(_ addr: in6_addr) -> Bool {
        let bytes = withUnsafeBytes(of: addr) { Array($0) }
        guard bytes.count == 16 else { return true }

        let isUnspecified = bytes.allSatisfy { $0 == 0 }
        if isUnspecified { return true }

        let isLoopback = bytes[0..<15].allSatisfy { $0 == 0 } && bytes[15] == 1
        if isLoopback { return true }

        let embeddedIPv4: () -> in_addr = {
            let raw = (UInt32(bytes[12]) << 24)
                | (UInt32(bytes[13]) << 16)
                | (UInt32(bytes[14]) << 8)
                | UInt32(bytes[15])
            return in_addr(s_addr: raw.bigEndian)
        }

        let isIPv4Mapped = bytes[0..<10].allSatisfy { $0 == 0 } && bytes[10] == 0xFF && bytes[11] == 0xFF
        if isIPv4Mapped {
            return isBlockedIPv4(embeddedIPv4())
        }

        let isIPv4Translated = bytes[0..<8].allSatisfy { $0 == 0 }
            && bytes[8] == 0xFF && bytes[9] == 0xFF
            && bytes[10] == 0x00 && bytes[11] == 0x00
        if isIPv4Translated {
            return isBlockedIPv4(embeddedIPv4())
        }

        let is6to4 = bytes[0] == 0x20 && bytes[1] == 0x02
        if is6to4 {
            let raw = (UInt32(bytes[2]) << 24)
                | (UInt32(bytes[3]) << 16)
                | (UInt32(bytes[4]) << 8)
                | UInt32(bytes[5])
            if isBlockedIPv4(in_addr(s_addr: raw.bigEndian)) {
                return true
            }
        }

        let isIPv4Compatible = bytes[0..<12].allSatisfy { $0 == 0 }
        if isIPv4Compatible {
            return isBlockedIPv4(embeddedIPv4())
        }

        let isNAT64WellKnown = bytes[0] == 0x00 && bytes[1] == 0x64
            && bytes[2] == 0xFF && bytes[3] == 0x9B
            && bytes[4..<12].allSatisfy { $0 == 0 }
        if isNAT64WellKnown {
            return isBlockedIPv4(embeddedIPv4())
        }

        let isNAT64Local = bytes[0] == 0x00 && bytes[1] == 0x64
            && bytes[2] == 0xFF && bytes[3] == 0x9B
            && bytes[4] == 0x00 && bytes[5] == 0x01
        if isNAT64Local { return true }

        if (bytes[0] & 0xFE) == 0xFC { return true }
        if bytes[0] == 0xFE && (bytes[1] & 0xC0) == 0x80 { return true }
        if bytes[0] == 0xFF { return true }
        return false
    }

    public static func runPython(
        code: String,
        timeoutSeconds: Double = 30,
        nodeHome: URL? = nil,
        allowUserDesktop: Bool = false
    ) async -> AgentToolResult {
        let trimmed = code.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return AgentToolResult(success: false, output: "Python code cannot be empty.")
        }

        let boundedTimeout = max(1.0, min(timeoutSeconds, 60.0))
        let nodePaths = MorphMiniComputer.provisionNode(at: nodeHome)

        return await Task.detached(priority: .userInitiated) {
            runPythonSync(
                code: code,
                boundedTimeout: boundedTimeout,
                nodePaths: nodePaths,
                allowUserDesktop: allowUserDesktop
            )
        }.value
    }

    private static func terminateProcessGracefully(_ proc: Process, semaphore: DispatchSemaphore) {
        guard proc.isRunning else { return }
        proc.terminate()
        if semaphore.wait(timeout: .now() + 0.5) == .timedOut, proc.isRunning {
            kill(proc.processIdentifier, SIGKILL)
            _ = semaphore.wait(timeout: .now() + 0.25)
        }
    }

    private static func runPythonSync(
        code: String,
        boundedTimeout: Double,
        nodePaths: MorphNodePaths,
        allowUserDesktop: Bool
    ) -> AgentToolResult {
        let workspaceURL = nodePaths.workspaceURL
        let fm = FileManager.default
        do {
            try fm.createDirectory(at: workspaceURL, withIntermediateDirectories: true)
        } catch {
            return AgentToolResult(success: false, output: "Failed to prepare workspace directory: \(error.localizedDescription)")
        }

        let scriptURL = workspaceURL.appendingPathComponent(".morph_run_\(UUID().uuidString).py")
        let trackedExtensions: Set<String> = ["png", "jpg", "jpeg", "csv", "json"]
        let beforeTimestamps = snapshotWorkspaceArtifacts(in: workspaceURL, extensions: trackedExtensions, fileManager: fm)

        do {
            try code.write(to: scriptURL, atomically: true, encoding: .utf8)
        } catch {
            return AgentToolResult(success: false, output: "Failed to write temporary Python script: \(error.localizedDescription)")
        }
        defer {
            try? fm.removeItem(at: scriptURL)
        }

        let proc = Process()
        if !allowUserDesktop && fm.isExecutableFile(atPath: VirtualTerminalPolicy.sandboxExecPath) {
            proc.executableURL = URL(fileURLWithPath: VirtualTerminalPolicy.sandboxExecPath)
            proc.arguments = [
                "-p",
                VirtualTerminalPolicy.seatbeltProfile(for: nodePaths),
                "/usr/bin/env",
                "python3",
                scriptURL.path
            ]
        } else {
            proc.executableURL = URL(fileURLWithPath: "/usr/bin/env")
            proc.arguments = ["python3", scriptURL.path]
        }
        proc.currentDirectoryURL = workspaceURL
        proc.environment = allowUserDesktop
            ? ProcessInfo.processInfo.environment
            : VirtualTerminalPolicy.sanitizedEnvironment(for: nodePaths)

        let outPipe = Pipe()
        let errPipe = Pipe()
        proc.standardOutput = outPipe
        proc.standardError = errPipe

        let semaphore = DispatchSemaphore(value: 0)
        proc.terminationHandler = { _ in
            semaphore.signal()
        }

        do {
            try proc.run()
        } catch {
            return AgentToolResult(success: false, output: "Failed to launch python3: \(error.localizedDescription)")
        }

        let stdoutBuffer = DataBuffer()
        let stderrBuffer = DataBuffer()
        let readGroup = DispatchGroup()

        readGroup.enter()
        DispatchQueue.global(qos: .utility).async {
            stdoutBuffer.set(outPipe.fileHandleForReading.readDataToEndOfFile())
            readGroup.leave()
        }

        readGroup.enter()
        DispatchQueue.global(qos: .utility).async {
            stderrBuffer.set(errPipe.fileHandleForReading.readDataToEndOfFile())
            readGroup.leave()
        }

        let waitResult = semaphore.wait(timeout: .now() + boundedTimeout)
        if waitResult == .timedOut {
            terminateProcessGracefully(proc, semaphore: semaphore)
            _ = readGroup.wait(timeout: .now() + 0.5)
            let partialOut = String(data: stdoutBuffer.get(), encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let partialErr = String(data: stderrBuffer.get(), encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return AgentToolResult(
                success: false,
                output: "Python execution timed out after \(boundedTimeout)s.\nstdout: \(partialOut)\nstderr: \(partialErr)"
            )
        }

        _ = readGroup.wait(timeout: .now() + 0.5)
        let stdout = String(data: stdoutBuffer.get(), encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let stderr = String(data: stderrBuffer.get(), encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let exitCode = proc.terminationStatus

        let afterTimestamps = snapshotWorkspaceArtifacts(in: workspaceURL, extensions: trackedExtensions, fileManager: fm)
        let newFiles = afterTimestamps.compactMap { path, modDate -> URL? in
            if let previous = beforeTimestamps[path], modDate <= previous {
                return nil
            }
            return URL(fileURLWithPath: path)
        }.sorted { $0.lastPathComponent < $1.lastPathComponent }

        var parts = ["exit_code: \(exitCode)"]
        if !stdout.isEmpty {
            parts.append("stdout:\n\(truncateOutput(stdout, limit: 8000))")
        }
        if !stderr.isEmpty {
            parts.append("stderr:\n\(truncateOutput(stderr, limit: 4000))")
        }
        if !newFiles.isEmpty {
            let fileLines = newFiles.map { $0.absoluteString }.joined(separator: "\n")
            parts.append("created_files:\n\(fileLines)")
        }
        return AgentToolResult(success: exitCode == 0, output: parts.joined(separator: "\n"))
    }

    private struct WebSearchItem {
        let title: String
        let url: String
        let snippet: String
    }

    private static func parseDuckDuckGoHTML(_ html: String, maxResults: Int) -> [WebSearchItem] {
        guard let linkRegex = try? NSRegularExpression(
            pattern: #"<a[^>]*class="[^"]*result__a[^"]*"[^>]*href="([^"]+)"[^>]*>([\s\S]*?)</a>"#,
            options: [.caseInsensitive]
        ) else {
            return []
        }
        let snippetRegex = try? NSRegularExpression(
            pattern: #"<(?:a|div|span)[^>]*class="[^"]*result__snippet[^"]*"[^>]*>([\s\S]*?)</(?:a|div|span)>"#,
            options: [.caseInsensitive]
        )

        let nsHTML = html as NSString
        let linkMatches = linkRegex.matches(in: html, range: NSRange(location: 0, length: nsHTML.length))
        var results: [WebSearchItem] = []

        for (index, match) in linkMatches.enumerated() {
            if results.count >= maxResults { break }
            guard match.numberOfRanges >= 3 else { continue }

            let rawHref = decodeHTMLEntities(nsHTML.substring(with: match.range(at: 1)))
            let resolvedURL = resolveDuckDuckGoURL(rawHref)
            guard !resolvedURL.isEmpty,
                  !resolvedURL.contains("duckduckgo.com/y.js"),
                  !resolvedURL.contains("ad_domain=") else {
                continue
            }

            let rawTitle = nsHTML.substring(with: match.range(at: 2))
            let title = cleanInlineHTMLText(rawTitle)
            guard !title.isEmpty else { continue }

            let sliceStart = match.range.location + match.range.length
            let sliceEnd = (index + 1 < linkMatches.count)
                ? linkMatches[index + 1].range.location
                : nsHTML.length
            var snippet = ""
            if sliceEnd > sliceStart, let snippetRegex {
                let sliceRange = NSRange(location: sliceStart, length: sliceEnd - sliceStart)
                if let snippetMatch = snippetRegex.firstMatch(in: html, range: sliceRange),
                   snippetMatch.numberOfRanges >= 2 {
                    snippet = cleanInlineHTMLText(nsHTML.substring(with: snippetMatch.range(at: 1)))
                }
            }

            results.append(WebSearchItem(title: title, url: resolvedURL, snippet: snippet))
        }
        return results
    }

    private static func resolveDuckDuckGoURL(_ rawHref: String) -> String {
        let trimmed = rawHref.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        let normalized: String
        if trimmed.hasPrefix("//") {
            normalized = "https:" + trimmed
        } else if trimmed.hasPrefix("/") {
            normalized = "https://duckduckgo.com" + trimmed
        } else {
            normalized = trimmed
        }
        if let components = URLComponents(string: normalized),
           let uddg = components.queryItems?.first(where: { $0.name == "uddg" })?.value,
           !uddg.isEmpty {
            return uddg
        }
        return normalized
    }

    private static func cleanInlineHTMLText(_ raw: String) -> String {
        let noTags = raw.replacingOccurrences(of: #"<[^>]+>"#, with: " ", options: .regularExpression)
        let decoded = decodeHTMLEntities(noTags)
        return decoded
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func decodeHTMLEntities(_ text: String) -> String {
        var result = text
        let replacements: [(String, String)] = [
            ("&amp;", "&"),
            ("&lt;", "<"),
            ("&gt;", ">"),
            ("&quot;", "\""),
            ("&#39;", "'"),
            ("&apos;", "'"),
            ("&nbsp;", " ")
        ]
        for (entity, value) in replacements {
            result = result.replacingOccurrences(of: entity, with: value)
        }
        return result
    }

    private static func stripHTMLToText(_ html: String) -> String {
        var text = html
        let blockPatterns = [
            #"(?is)<script\b[^>]*>[\s\S]*?</script>"#,
            #"(?is)<style\b[^>]*>[\s\S]*?</style>"#,
            #"(?is)<noscript\b[^>]*>[\s\S]*?</noscript>"#
        ]
        for pattern in blockPatterns {
            text = text.replacingOccurrences(of: pattern, with: "", options: .regularExpression)
        }
        text = text.replacingOccurrences(
            of: #"(?i)<(?:br\s*/?|/p|/div|/li|/tr|/h[1-6])>"#,
            with: "\n",
            options: .regularExpression
        )
        text = text.replacingOccurrences(of: #"<[^>]+>"#, with: " ", options: .regularExpression)
        text = decodeHTMLEntities(text)
        let lines = text
            .components(separatedBy: .newlines)
            .map {
                $0.replacingOccurrences(of: #"[ \t]+"#, with: " ", options: .regularExpression)
                    .trimmingCharacters(in: .whitespaces)
            }
        var collapsed: [String] = []
        var previousBlank = false
        for line in lines {
            if line.isEmpty {
                if !previousBlank && !collapsed.isEmpty {
                    collapsed.append("")
                    previousBlank = true
                }
            } else {
                collapsed.append(line)
                previousBlank = false
            }
        }
        while collapsed.last == "" {
            collapsed.removeLast()
        }
        return collapsed.joined(separator: "\n")
    }

    private static func snapshotWorkspaceArtifacts(
        in directory: URL,
        extensions: Set<String>,
        fileManager: FileManager
    ) -> [String: Date] {
        guard let items = try? fileManager.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.contentModificationDateKey, .isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else {
            return [:]
        }
        var result: [String: Date] = [:]
        for url in items {
            let ext = url.pathExtension.lowercased()
            guard extensions.contains(ext) else { continue }
            let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .isRegularFileKey])
            guard values?.isRegularFile == true else { continue }
            result[url.standardizedFileURL.path] = values?.contentModificationDate ?? .distantPast
        }
        return result
    }

    public static func nocaScratchpad(
        action: String,
        key: String? = nil,
        value: String? = nil,
        nodeHome: URL? = nil,
        fileManager: FileManager = .default
    ) -> AgentToolResult {
        let normalizedAction = action.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        do {
            let scratchpadURL = try MorphVirtualComputer.resolvePath(
                ".morph_scratchpad.json",
                nodeHome: nodeHome,
                fileManager: fileManager
            )
            var store: [String: String] = [:]
            if fileManager.fileExists(atPath: scratchpadURL.path),
               let data = try? Data(contentsOf: scratchpadURL),
               let decoded = try? JSONDecoder().decode([String: String].self, from: data) {
                store = decoded
            }

            switch normalizedAction {
            case "write":
                guard let k = key?.trimmingCharacters(in: .whitespacesAndNewlines), !k.isEmpty,
                      let v = value else {
                    return AgentToolResult(success: false, output: "Missing required 'key' and 'value' for noca_scratchpad write.")
                }
                store[k] = v
                let encoded = try JSONEncoder().encode(store)
                try encoded.write(to: scratchpadURL, options: .atomic)
                return AgentToolResult(success: true, output: "Saved scratchpad key '\(k)' (\(v.count) chars).")

            case "read":
                guard let k = key?.trimmingCharacters(in: .whitespacesAndNewlines), !k.isEmpty else {
                    return AgentToolResult(success: false, output: "Missing required 'key' for noca_scratchpad read.")
                }
                guard let v = store[k] else {
                    return AgentToolResult(success: false, output: "Scratchpad key '\(k)' not found.")
                }
                return AgentToolResult(success: true, output: v)

            case "list":
                if store.isEmpty {
                    return AgentToolResult(success: true, output: "(scratchpad empty)")
                }
                let lines = store.keys.sorted().map { k in
                    let v = store[k] ?? ""
                    let clipped = v.count > 120 ? String(v.prefix(117)) + "..." : v
                    return "\(k): \(clipped)"
                }
                return AgentToolResult(success: true, output: lines.joined(separator: "\n"))

            default:
                return AgentToolResult(success: false, output: "Unsupported noca_scratchpad action '\(action)'. Use 'write', 'read', or 'list'.")
            }
        } catch {
            return AgentToolResult(success: false, output: error.localizedDescription)
        }
    }
}
