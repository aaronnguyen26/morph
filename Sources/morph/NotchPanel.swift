import Cocoa

/// Non-focus-stealing Spotlight-style floating panel centered horizontally near the top of the screen.
/// Remains hidden when dismissed (no resting notch pill, no hover expansion).
public final class NotchPanel: NSPanel {
    public var onKeyEquivalent: ((NSEvent) -> Bool)?
    /// Invoked once when a user-initiated drag ends (so the controller can
    /// persist the final anchor once, instead of on every mouse event).
    public var onDragEnded: (() -> Void)?

    /// True while a user-initiated drag of the bar is in progress. The
    /// controller skips layout syncs and anchor persistence while this is set,
    /// so a publisher firing mid-drag cannot snap the bar back.
    public private(set) var isDraggingSpotlight: Bool = false

    /// True while `setSpotlightFrame` is applying a programmatic resize/reposition
    /// (including smooth height animations). `windowDidMove` ignores moves while
    /// this is set so animated height changes never drift the persisted anchor.
    public private(set) var isProgrammaticallyUpdatingFrame: Bool = false
    private var frameUpdateGeneration: Int = 0
    private var activeTargetFrame: NSRect?

    /// Movement (points) before a press in a drag zone becomes a drag.
    public static let dragThreshold: CGFloat = 4

    /// Constant height of the command bar at the top of the panel (44pt);
    /// drag zones are measured from the top of the frame within this strip.
    public static let commandBarMaxHeight: CGFloat = 44

    private var dragPressPoint: NSPoint?
    private var dragStartOrigin: NSPoint?

    /// Whether a press at `point` (screen/Cocoa coordinates) sits in the
    /// command bar's chrome: the top/bottom edge strips or the side padding
    /// within the command-bar height. Presses on the text field / buttons in
    /// the middle of the bar are excluded so typing and clicks keep working.
    public static func isDragZone(press point: NSPoint, frame: NSRect, commandBarHeight: CGFloat = commandBarMaxHeight) -> Bool {
        guard frame.contains(point) else { return false }
        let barHeight = min(frame.height, commandBarHeight)
        let barBottom = frame.maxY - barHeight
        guard point.y >= barBottom else { return false }
        let edge: CGFloat = 10
        if point.y >= frame.maxY - edge { return true }   // top strip
        if point.y <= barBottom + edge { return true }    // bottom strip (below the text field)
        if point.x <= frame.minX + 14 { return true }     // left padding
        if point.x >= frame.maxX - 14 { return true }     // right padding
        return false
    }

    public override func mouseDown(with event: NSEvent) {
        dragPressPoint = NSEvent.mouseLocation
        dragStartOrigin = frame.origin
        isDraggingSpotlight = false
        super.mouseDown(with: event)
    }

    public override func mouseDragged(with event: NSEvent) {
        let current = NSEvent.mouseLocation
        if isDraggingSpotlight, let startPoint = dragPressPoint, let startOrigin = dragStartOrigin {
            setFrameOrigin(NotchPanel.draggedOrigin(from: startPoint, to: current, startOrigin: startOrigin))
            return
        }
        if let press = dragPressPoint, let startOrigin = dragStartOrigin,
           abs(current.x - press.x) + abs(current.y - press.y) > Self.dragThreshold,
           Self.isDragZone(press: press, frame: frame) {
            isDraggingSpotlight = true
            setFrameOrigin(NotchPanel.draggedOrigin(from: press, to: current, startOrigin: startOrigin))
            return
        }
        super.mouseDragged(with: event)
    }

    public override func mouseUp(with event: NSEvent) {
        super.mouseUp(with: event)
        let wasDragging = isDraggingSpotlight
        isDraggingSpotlight = false
        dragPressPoint = nil
        dragStartOrigin = nil
        if wasDragging { onDragEnded?() }
    }

    /// Marks the start of a drag initiated by `SpotlightDragHandleView` so
    /// `isDraggingSpotlight` guards both AppKit window drags and chrome handle drags.
    public func beginExternalSpotlightDrag() {
        isDraggingSpotlight = true
    }

    /// Marks the end of a drag initiated by `SpotlightDragHandleView` and
    /// persists the final anchor once via `onDragEnded`.
    public func endExternalSpotlightDrag() {
        let wasDragging = isDraggingSpotlight
        isDraggingSpotlight = false
        if wasDragging {
            onDragEnded?()
        }
    }

    public init(contentRect: NSRect) {
        super.init(
            contentRect: contentRect,
            styleMask: [.borderless, .resizable],
            backing: .buffered,
            defer: false
        )

        self.minSize = NSSize(width: 460, height: 48)
        self.maxSize = NSSize(width: 2400, height: 1600)

        self.isOpaque = false
        self.backgroundColor = .clear
        self.hasShadow = true
        self.level = .floating
        self.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary, .ignoresCycle]
        // Movable so the user can drag the Spotlight bar anywhere. The SwiftUI
        // hosting view swallows most mouse events, so background-drag alone is
        // unreliable: AgentPopupView also installs a SpotlightDragHandle on the
        // command bar's chrome (padding / status icon) which drags the window
        // directly. `isMovableByWindowBackground` remains as a fallback for any
        // other non-interactive chrome. Interactive controls (the text field and
        // buttons) keep handling their own clicks, so typing is unaffected.
        self.isMovable = true
        self.isMovableByWindowBackground = true
        self.acceptsMouseMovedEvents = true
        self.becomesKeyOnlyIfNeeded = true
        self.hidesOnDeactivate = false
        self.titleVisibility = .hidden
        self.titlebarAppearsTransparent = true
        self.standardWindowButton(.closeButton)?.isHidden = true
        self.standardWindowButton(.miniaturizeButton)?.isHidden = true
        self.standardWindowButton(.zoomButton)?.isHidden = true
        self.ignoresMouseEvents = true

        if MorphEnvironment.isTestingEnvironment {
            self.alphaValue = 0.0
        }
    }

    public override func orderFrontRegardless() {
        guard !MorphEnvironment.isTestingEnvironment else { return }
        super.orderFrontRegardless()
    }

    public override func orderFront(_ sender: Any?) {
        guard !MorphEnvironment.isTestingEnvironment else { return }
        super.orderFront(sender)
    }

    public override func makeKeyAndOrderFront(_ sender: Any?) {
        guard !MorphEnvironment.isTestingEnvironment else { return }
        super.makeKeyAndOrderFront(sender)
    }

    public override func makeKey() {
        guard !MorphEnvironment.isTestingEnvironment else { return }
        super.makeKey()
    }

    public override func order(_ place: NSWindow.OrderingMode, relativeTo otherWin: Int) {
        guard !MorphEnvironment.isTestingEnvironment else { return }
        super.order(place, relativeTo: otherWin)
    }

    public override var canBecomeKey: Bool { true }
    public override var acceptsFirstResponder: Bool { true }
    public override var canBecomeMain: Bool { true }

    public override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if let handled = onKeyEquivalent?(event), handled {
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    /// Default top-center Dynamic Notch Island frame directly beneath the menu bar / MacBook notch.
    /// Pure function of the visible and screen frames so it is easy to test without a real screen.
    public static func defaultSpotlightFrame(
        visible: NSRect,
        screenFrame: NSRect? = nil,
        width: CGFloat,
        height: CGFloat
    ) -> NSRect {
        let anchorFrame = screenFrame ?? visible
        let rawX = floor(anchorFrame.midX - (width / 2))
        let x = min(max(rawX, visible.minX), max(visible.minX, visible.maxX - width))
        let effectiveHeight = min(height, max(0, visible.height))
        let topGap = min(max(18, floor(visible.height * 0.213)), max(18, visible.height - effectiveHeight - 16))
        let rawY = floor(visible.maxY - effectiveHeight - topGap)
        let y = min(max(visible.minY + 16, rawY), floor(visible.maxY - effectiveHeight))
        return NSRect(x: x.rounded(), y: y.rounded(), width: width.rounded(), height: effectiveHeight.rounded())
    }

    /// Resolves a user-chosen top-left anchor to a concrete frame, clamped to the
    /// visible area so a bar dragged off-screen (e.g. after an external display is
    /// unplugged) is pulled back on-screen while keeping the user's chosen spot.
    public static func frame(forAnchor anchor: SpotlightAnchor, visible: NSRect, width: CGFloat, height: CGFloat) -> NSRect {
        guard anchor.isFinite else {
            return defaultSpotlightFrame(visible: visible, width: width, height: height)
        }
        let maxVisibleWidth = max(0, visible.width)
        let maxVisibleHeight = max(0, visible.height)
        let effectiveWidth = min(width, maxVisibleWidth)
        let effectiveHeight = min(height, maxVisibleHeight)
        let finalWidth = min(effectiveWidth.rounded(), maxVisibleWidth)
        let finalHeight = min(effectiveHeight.rounded(), maxVisibleHeight)
        let x = min(max(anchor.x, visible.minX), max(visible.minX, visible.maxX - finalWidth))
        let top = min(max(anchor.top, visible.minY + finalHeight), visible.maxY)
        let finalX = min(max(x.rounded(), visible.minX), max(visible.minX, visible.maxX - finalWidth))
        let finalY = min(max((top - finalHeight).rounded(), visible.minY), max(visible.minY, visible.maxY - finalHeight))
        return NSRect(x: finalX, y: finalY, width: finalWidth, height: finalHeight)
    }

    /// Builds a top-left anchor from a concrete frame (used when the user drags the bar).
    public static func anchor(from frame: NSRect) -> SpotlightAnchor {
        SpotlightAnchor(x: frame.minX.rounded(), top: frame.maxY.rounded())
    }

    /// Returns `true` when the anchor's top-left corner lies within `screenFrame`.
    public static func isAnchor(_ anchor: SpotlightAnchor, onScreen screenFrame: NSRect) -> Bool {
        anchor.x >= screenFrame.minX
            && anchor.x < screenFrame.maxX
            && anchor.top > screenFrame.minY
            && anchor.top <= screenFrame.maxY
    }

    /// New window origin after dragging the bar from `startPoint` to `currentPoint`
    /// (both in Cocoa screen coordinates), starting from `startOrigin`. Pure so the
    /// drag behaviour is unit-testable without a real screen or mouse.
    public static func draggedOrigin(from startPoint: NSPoint, to currentPoint: NSPoint, startOrigin: NSPoint) -> NSPoint {
        NSPoint(
            x: (startOrigin.x + (currentPoint.x - startPoint.x)).rounded(),
            y: (startOrigin.y + (currentPoint.y - startPoint.y)).rounded()
        )
    }

    /// Places the Spotlight bar at an explicit frame (already resolved and clamped by
    /// the controller). Animates the move/resize while the bar is visible.
    public func setSpotlightFrame(_ frame: NSRect, animate: Bool = false) {
        if isProgrammaticallyUpdatingFrame && activeTargetFrame == frame {
            return
        }
        let unchanged = abs(self.frame.origin.x - frame.origin.x) < 0.5
            && abs(self.frame.origin.y - frame.origin.y) < 0.5
            && abs(self.frame.size.width - frame.size.width) < 0.5
            && abs(self.frame.size.height - frame.size.height) < 0.5
        guard !unchanged else { return }
        frameUpdateGeneration += 1
        let generation = frameUpdateGeneration
        isProgrammaticallyUpdatingFrame = true
        activeTargetFrame = frame

        if animate && self.isVisible && !MorphEnvironment.isTestingEnvironment {
            NSAnimationContext.runAnimationGroup({ context in
                context.duration = 0.24
                context.timingFunction = CAMediaTimingFunction(controlPoints: 0.22, 1.0, 0.36, 1.0)
                context.allowsImplicitAnimation = true
                self.animator().setFrame(frame, display: true)
            }, completionHandler: { [weak self] in
                Task { @MainActor [weak self] in
                    guard let self, self.frameUpdateGeneration == generation else { return }
                    self.isProgrammaticallyUpdatingFrame = false
                    self.activeTargetFrame = nil
                }
            })
        } else {
            self.setFrame(frame, display: true)
            if self.frameUpdateGeneration == generation {
                self.isProgrammaticallyUpdatingFrame = false
                self.activeTargetFrame = nil
            }
        }
    }

    public func presentForTyping() {
        self.becomesKeyOnlyIfNeeded = false
        self.ignoresMouseEvents = false
        guard !MorphEnvironment.isTestingEnvironment else { return }
        NSRunningApplication.current.activate(options: [.activateAllWindows])
        self.makeKeyAndOrderFront(nil)
        self.orderFrontRegardless()
        if let contentView = self.contentView,
           !(self.firstResponder is NSTextView || self.firstResponder is NSTextField) {
            self.makeFirstResponder(contentView)
        }
    }

    public func dismissToBackground() {
        isDraggingSpotlight = false
        dragPressPoint = nil
        dragStartOrigin = nil
        self.becomesKeyOnlyIfNeeded = true
        self.ignoresMouseEvents = true
        self.orderOut(nil)
    }
}

// MARK: - Spotlight Drag Handle

import SwiftUI

/// AppKit view that drags its window when pressed. Installed as the *background*
/// of the Spotlight command bar, so hit-testing reaches it only where no
/// interactive control (text field, buttons) sits on top of it — dragging the
/// bar's chrome moves the whole panel, dragging a control still uses the control.
/// Moving the window fires `windowDidMove`, which the controller persists, so the
/// bar stays wherever the user left it.
public final class SpotlightDragHandleView: NSView {
    private var dragStartPoint: NSPoint?
    private var dragStartOrigin: NSPoint?
    private var didStartDrag: Bool = false

    public override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
    }

    public override var mouseDownCanMoveWindow: Bool { true }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    public override func mouseDown(with event: NSEvent) {
        guard let window else { return }
        dragStartPoint = NSEvent.mouseLocation
        dragStartOrigin = window.frame.origin
        didStartDrag = false
        NSCursor.closedHand.set()
    }

    public override func mouseDragged(with event: NSEvent) {
        guard let startPoint = dragStartPoint, let startOrigin = dragStartOrigin, let window else { return }
        if !didStartDrag {
            didStartDrag = true
            (window as? NotchPanel)?.beginExternalSpotlightDrag()
        }
        window.setFrameOrigin(
            NotchPanel.draggedOrigin(from: startPoint, to: NSEvent.mouseLocation, startOrigin: startOrigin)
        )
    }

    public override func mouseUp(with event: NSEvent) {
        let wasDragging = didStartDrag
        dragStartPoint = nil
        dragStartOrigin = nil
        didStartDrag = false
        NSCursor.arrow.set()
        if wasDragging {
            (window as? NotchPanel)?.endExternalSpotlightDrag()
        }
    }

    public override func cursorUpdate(with event: NSEvent) {
        NSCursor.openHand.set()
    }
}

/// SwiftUI wrapper for `SpotlightDragHandleView`; renders nothing itself.
public struct SpotlightDragHandle: NSViewRepresentable {
    public init() {}

    public func makeNSView(context: Context) -> SpotlightDragHandleView {
        SpotlightDragHandleView()
    }

    public func updateNSView(_ nsView: SpotlightDragHandleView, context: Context) {}
}
