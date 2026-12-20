import AppKit
import QuartzCore

/// A nonactivating panel so the first click reaches the button while another app is active.
@MainActor final class EdgeTab: NSPanel {
    private let button: WaveformButton
    private let listenerWindow: NSWindow
    private var showing = false

    init(window: NSWindow) {
        let frame = NSRect(x: 0, y: 0, width: 22, height: 36)
        listenerWindow = window
        button = WaveformButton(frame: frame.offsetBy(dx: frame.width, dy: 0))
        super.init(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: false)
        title = "Show Audio Notifications"
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        level = .floating
        hidesOnDeactivate = false
        canHide = false
        acceptsMouseMovedEvents = true
        isReleasedWhenClosed = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]

        // Clip the moving button instead of pushing the panel onto a second display.
        let clip = NSView(frame: frame)
        clip.wantsLayer = true
        clip.layer?.masksToBounds = true
        contentView = clip
        button.isBordered = false
        button.title = ""
        button.target = self
        button.action = #selector(showListener)
        button.toolTip = title
        button.setAccessibilityLabel(title)
        // The panel never becomes key while the user hovers over it.
        button.addTrackingArea(NSTrackingArea(rect: .zero, options: [
            .activeAlways, .inVisibleRect, .mouseEnteredAndExited, .mouseMoved, .cursorUpdate
        ], owner: button, userInfo: nil))
        clip.addSubview(button)
    }

    @objc func showListener() {
        if NSApp.isHidden { NSApp.unhide(nil) }
        if listenerWindow.isMiniaturized { listenerWindow.deminiaturize(nil) }
        NSApp.activate(ignoringOtherApps: true)
        listenerWindow.makeKeyAndOrderFront(nil)
        setShown(false)
    }

    func updateVisibility() {
        setShown(!NSApp.isActive || NSApp.isHidden || listenerWindow.isMiniaturized)
    }

    func setShown(_ show: Bool) {
        if show, let visible = NSScreen.screens.first?.visibleFrame {
            setFrameOrigin(NSPoint(x: visible.maxX - frame.width, y: visible.maxY - frame.height - 15))
            if !isVisible { orderFrontRegardless() }
        }
        guard showing != show else { return }
        showing = show
        ignoresMouseEvents = !show
        if !show { button.setHovered(false) }
        let destination = NSPoint(x: show ? 0 : frame.width, y: 0)
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            button.setFrameOrigin(destination)
            if !show { orderOut(nil) }
            return
        }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = show ? 0.18 : 0.14
            context.timingFunction = CAMediaTimingFunction(name: show ? .easeOut : .easeIn)
            button.animator().setFrameOrigin(destination)
        } completionHandler: { [weak self] in
            Task { @MainActor in
                // A quick focus change may already have reversed the slide.
                guard let self, self.showing == show else { return }
                if show {
                    self.invalidateShadow()
                    self.invalidateCursorRects(for: self.button)
                } else {
                    self.orderOut(nil)
                }
            }
        }
    }
}

// AppKit only sets the inactive app's local cursor. Resolve this private
// WindowServer option at runtime so a missing symbol leaves normal AppKit
// behavior intact. It affects only this process's connection.
@MainActor private enum BackgroundCursor {
    private typealias MainConnection = @convention(c) () -> Int32
    private typealias SetProperty = @convention(c) (Int32, Int32, CFString, CFBoolean) -> Int32

    static let setEnabled: ((Bool) -> Void)? = {
        guard let handle = dlopen(nil, RTLD_LAZY) else { return nil }
        defer { dlclose(handle) }
        guard let getID = dlsym(handle, "CGSMainConnectionID"),
              let setProperty = dlsym(handle, "CGSSetConnectionProperty") else { return nil }
        let connection = unsafeBitCast(getID, to: MainConnection.self)
        let set = unsafeBitCast(setProperty, to: SetProperty.self)
        return { enabled in
            let id = connection()
            _ = set(id, id, "SetsCursorInBackground" as CFString, enabled ? kCFBooleanTrue : kCFBooleanFalse)
        }
    }()
}

private final class WaveformButton: NSButton {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func resetCursorRects() {
        super.resetCursorRects()
        addCursorRect(visibleRect, cursor: .pointingHand)
    }

    private var hovered = false
    @objc dynamic private var hoverAmount: CGFloat = 0 {
        didSet { needsDisplay = true }
    }

    override class func defaultAnimation(forKey key: NSAnimatablePropertyKey) -> Any? {
        if key == "hoverAmount" { return CABasicAnimation(keyPath: key) }
        return super.defaultAnimation(forKey: key)
    }

    func setHovered(_ inside: Bool) {
        if inside {
            guard window?.ignoresMouseEvents == false else { return }
            if !hovered { BackgroundCursor.setEnabled?(true) }
            NSCursor.pointingHand.set()
        } else if hovered {
            if NSCursor.current == .pointingHand { NSCursor.arrow.set() }
            BackgroundCursor.setEnabled?(false)
        }
        guard hovered != inside else { return }
        hovered = inside
        NSAnimationContext.runAnimationGroup { context in
            context.duration = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0 : 0.12
            animator().hoverAmount = inside ? 1 : 0
        }
    }

    override func mouseEntered(with event: NSEvent) { setHovered(true) }
    override func mouseMoved(with event: NSEvent) { setHovered(true) }
    override func cursorUpdate(with event: NSEvent) { setHovered(true) }
    override func mouseExited(with event: NSEvent) { setHovered(false) }

    override func draw(_ dirtyRect: NSRect) {
        // Extend beyond the right edge to leave just the two left corners rounded.
        let shape = NSBezierPath(roundedRect: NSRect(x: 0.5, y: 0.5, width: bounds.width + 10,
                                                     height: bounds.height - 1), xRadius: 10, yRadius: 10)
        let idle = NSColor(srgbRed: 0.05, green: 0.125, blue: 0.185, alpha: 0.94)
        let active = NSColor(srgbRed: 0.025, green: 0.36, blue: 0.38, alpha: 1)
        (idle.blended(withFraction: hoverAmount, of: active) ?? idle).setFill()
        shape.fill()
        NSColor.white.withAlphaComponent(0.22 + 0.34 * hoverAmount).setStroke()
        shape.stroke()

        let wave = NSBezierPath()
        wave.lineWidth = 1.5
        wave.lineCapStyle = .round
        for (index, height) in [3, 8, 12, 6, 3].enumerated() {
            let x = bounds.midX + CGFloat(index - 2) * 2.8
            let halfHeight = CGFloat(height) * (1 + 0.3 * hoverAmount) / 2
            wave.move(to: NSPoint(x: x, y: bounds.midY - halfHeight))
            wave.line(to: NSPoint(x: x, y: bounds.midY + halfHeight))
        }
        (isHighlighted ? NSColor.white : NSColor(srgbRed: 0.38, green: 0.95, blue: 0.87, alpha: 1)).setStroke()
        wave.stroke()
    }
}
