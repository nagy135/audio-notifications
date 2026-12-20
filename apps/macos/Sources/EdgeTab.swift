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
        // An inactive panel still needs cursor updates over its visible portion.
        button.addTrackingArea(NSTrackingArea(rect: .zero, options: [.activeAlways, .inVisibleRect, .cursorUpdate],
                                              owner: button, userInfo: nil))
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

private final class WaveformButton: NSButton {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func resetCursorRects() {
        super.resetCursorRects()
        addCursorRect(visibleRect, cursor: .pointingHand)
    }

    override func cursorUpdate(with event: NSEvent) { NSCursor.pointingHand.set() }

    override func draw(_ dirtyRect: NSRect) {
        // Extend beyond the right edge to leave just the two left corners rounded.
        let shape = NSBezierPath(roundedRect: NSRect(x: 0.5, y: 0.5, width: bounds.width + 10,
                                                     height: bounds.height - 1), xRadius: 10, yRadius: 10)
        NSColor(srgbRed: 0.05, green: 0.125, blue: 0.185, alpha: 0.94).setFill()
        shape.fill()
        NSColor.white.withAlphaComponent(0.22).setStroke()
        shape.stroke()

        let wave = NSBezierPath()
        wave.lineWidth = 1.5
        wave.lineCapStyle = .round
        for (index, height) in [3, 8, 12, 6, 3].enumerated() {
            let x = bounds.midX + CGFloat(index - 2) * 2.8
            wave.move(to: NSPoint(x: x, y: bounds.midY - CGFloat(height) / 2))
            wave.line(to: NSPoint(x: x, y: bounds.midY + CGFloat(height) / 2))
        }
        (isHighlighted ? NSColor.white : NSColor(srgbRed: 0.38, green: 0.95, blue: 0.87, alpha: 1)).setStroke()
        wave.stroke()
    }
}
