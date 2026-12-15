import Cocoa

/// Non-focus-stealing Spotlight-style floating panel centered horizontally near the top of the screen.
/// Remains hidden when dismissed (no resting notch pill, no hover expansion).
public final class NotchPanel: NSPanel {
    public var onKeyEquivalent: ((NSEvent) -> Bool)?

    public init(contentRect: NSRect) {
        super.init(
            contentRect: contentRect,
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )

        self.isOpaque = false
        self.backgroundColor = .clear
        self.hasShadow = true
        self.level = .floating
        self.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary, .ignoresCycle]
        self.isMovable = false
        self.isMovableByWindowBackground = false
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

    /// Positions the Spotlight floating bar centered horizontally near the top of the screen's visible frame.
    public func updateSpotlightPosition(screen: NSScreen, width: CGFloat, height: CGFloat, animate: Bool = false) {
        let visible = screen.visibleFrame
        let x = floor(visible.midX - (width / 2))
        let topOffset = min(140, max(48, floor(visible.height * 0.14)))
        let y = max(visible.minY + 16, floor(visible.maxY - topOffset - height))
        let newFrame = NSRect(x: x, y: y, width: width.rounded(), height: height.rounded())

        if self.frame != newFrame {
            if animate && self.isVisible && !MorphEnvironment.isTestingEnvironment {
                NSAnimationContext.runAnimationGroup { context in
                    context.duration = 0.18
                    context.timingFunction = CAMediaTimingFunction(controlPoints: 0.22, 1.0, 0.36, 1.0)
                    context.allowsImplicitAnimation = true
                    self.animator().setFrame(newFrame, display: true)
                }
            } else {
                self.setFrame(newFrame, display: true)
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
        self.becomesKeyOnlyIfNeeded = true
        self.ignoresMouseEvents = true
        self.orderOut(nil)
    }
}
