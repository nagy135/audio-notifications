import AppKit
import Combine
import QuartzCore

/// A nonactivating panel so the first click reaches the button while another app is active.
@MainActor final class EdgeTab: NSPanel {
    private let button: WaveformButton
    private let speaker: TabButton
    private let laptop: TabButton
    private let controls: NSView
    private let listener: Listener
    private var observation: AnyCancellable?
    private var hovered = false
    private let listenerWindow: NSWindow
    private var showing = false

    init(window: NSWindow, listener: Listener) {
        self.listener = listener
        let frame = NSRect(x: 0, y: 0, width: 22, height: 36)
        listenerWindow = window
        button = WaveformButton(frame: frame.offsetBy(dx: frame.width, dy: 0))
        let speakerFrame = NSRect(x: 0, y: 0, width: frame.width, height: 30)
        speaker = TabButton(frame: speakerFrame.offsetBy(dx: 0, dy: speakerFrame.height))
        laptop = TabButton(frame: speakerFrame)
        let height = 2 * speakerFrame.height
        controls = NSView(frame: NSRect(x: 0, y: height, width: frame.width, height: height))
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
        button.autoresizingMask = [.minYMargin]
        button.isBordered = false
        button.title = ""
        button.target = self
        button.action = #selector(showListener)
        button.toolTip = title
        button.setAccessibilityLabel(title)
        clip.addSubview(button)

        // Reveal both controls from behind the waveform, never over it.
        let drawer = NSView(frame: NSRect(x: 0, y: 0, width: frame.width, height: 0))
        drawer.autoresizingMask = [.height]
        drawer.wantsLayer = true
        drawer.layer?.masksToBounds = true
        clip.addSubview(drawer)
        drawer.addSubview(controls)
        for control in [speaker, laptop] {
            control.contentTintColor = .white
            control.title = ""
            control.isBordered = false
            control.imagePosition = .imageOnly
            control.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 11, weight: .semibold)
            control.target = self
            controls.addSubview(control)
        }
        speaker.action = #selector(toggleListening)
        laptop.action = #selector(toggleMacOnly)
        laptop.image = NSImage(systemSymbolName: "laptopcomputer", accessibilityDescription: "Mac only")

        // Track the whole drawer so crossing a seam keeps it open.
        clip.addTrackingArea(NSTrackingArea(rect: .zero, options: [
            .activeAlways, .inVisibleRect, .mouseEnteredAndExited, .mouseMoved, .cursorUpdate
        ], owner: self, userInfo: nil))
        observation = listener.$listening.combineLatest(listener.$credentials, listener.$macOnly)
            .sink { [weak self] listening, credentials, macOnly in
                guard let self else { return }
                let label = listening ? "Pause listening" : "Resume listening"
                self.speaker.image = NSImage(systemSymbolName: listening ? "speaker.slash.fill" : "speaker.wave.2.fill",
                                             accessibilityDescription: label)
                self.speaker.toolTip = label
                self.speaker.setAccessibilityLabel(label)
                self.speaker.isEnabled = credentials != nil
                let action = macOnly ? "Turn off Mac only" : "Turn on Mac only"
                self.laptop.isEnabled = credentials != nil
                self.laptop.selected = macOnly
                self.laptop.toolTip = action
                self.laptop.setAccessibilityLabel(action)
                self.button.paused = !listening && credentials != nil
            }
    }

    @objc private func toggleMacOnly() {
        guard hovered else { return }
        listener.macOnly.toggle()
    }

    @objc private func toggleListening() {
        guard hovered else { return }
        listener.toggleListening()
    }

    private func resizeDrawer(_ expanded: Bool) {
        var rect = frame
        let height = button.frame.height + (expanded ? controls.frame.height : 0)
        guard rect.height != height else { return }
        rect.origin.y = rect.maxY - height
        rect.size.height = height
        setFrame(rect, display: true)
    }

    private func setHovered(_ inside: Bool) {
        if inside {
            guard showing else { return }
            if !hovered { BackgroundCursor.setEnabled?(true) }
            NSCursor.pointingHand.set()
        } else if hovered {
            if NSCursor.current == .pointingHand { NSCursor.arrow.set() }
            BackgroundCursor.setEnabled?(false)
        }
        guard hovered != inside else { return }
        hovered = inside
        button.setHovered(inside)
        guard speaker.isEnabled else { return }
        if inside { resizeDrawer(true) }
        let destination = NSPoint(x: 0, y: inside ? 0 : controls.frame.height)
        if !showing || NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            controls.setFrameOrigin(destination)
            resizeDrawer(inside)
            return
        }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.15
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            controls.animator().setFrameOrigin(destination)
        } completionHandler: { [weak self] in
            Task { @MainActor in
                guard let self, self.hovered == inside else { return }
                // Give the desktop its hit area back once the drawer has slid away.
                if !inside { self.resizeDrawer(false) }
                self.invalidateShadow()
            }
        }
    }

    private func updateHover(with event: NSEvent) {
        // A panel can receive a final mouseMoved outside its tracking area after mouseExited.
        // While the drawer slides away, only the waveform can reopen it.
        let height = hovered ? frame.height : button.frame.height
        let region = NSRect(x: 0, y: frame.height - height, width: frame.width, height: height)
        setHovered(NSMouseInRect(event.locationInWindow, region, false))
    }

    override func mouseEntered(with event: NSEvent) { updateHover(with: event) }
    override func mouseMoved(with event: NSEvent) { updateHover(with: event) }
    override func cursorUpdate(with event: NSEvent) { updateHover(with: event) }
    override func mouseExited(with event: NSEvent) { setHovered(false) }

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
            setFrameOrigin(NSPoint(x: visible.maxX - frame.width, y: visible.maxY - frame.height - 96))
            if !isVisible { orderFrontRegardless() }
        }
        guard showing != show else { return }
        showing = show
        ignoresMouseEvents = !show
        if !show {
            setHovered(false)
            // Focus can change while the drawer is already sliding closed.
            resizeDrawer(false)
        }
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

private class TabButton: NSButton {
    var selected = false {
        didSet { needsDisplay = true }
    }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func resetCursorRects() {
        super.resetCursorRects()
        addCursorRect(visibleRect, cursor: .pointingHand)
    }

    func drawTab(hoverAmount: CGFloat) {
        // Extend beyond the right edge to leave just the two left corners rounded.
        let shape = NSBezierPath(roundedRect: NSRect(x: 0.5, y: 0.5, width: bounds.width + 10,
                                                     height: bounds.height - 1), xRadius: 10, yRadius: 10)
        let idle = selected ? NSColor.systemBlue : NSColor(srgbRed: 0.05, green: 0.125, blue: 0.185, alpha: 0.94)
        let active = NSColor(srgbRed: 0.025, green: 0.36, blue: 0.38, alpha: 1)
        (idle.blended(withFraction: hoverAmount, of: active) ?? idle).setFill()
        shape.fill()
        NSColor.white.withAlphaComponent(0.22 + 0.34 * hoverAmount).setStroke()
        shape.stroke()
    }

    override func draw(_ dirtyRect: NSRect) {
        drawTab(hoverAmount: isHighlighted ? 1 : 0)
        super.draw(dirtyRect)
    }
}

private final class WaveformButton: TabButton {
    var paused = false {
        didSet { needsDisplay = true }
    }
    @objc dynamic private var hoverAmount: CGFloat = 0 {
        didSet { needsDisplay = true }
    }

    override class func defaultAnimation(forKey key: NSAnimatablePropertyKey) -> Any? {
        if key == "hoverAmount" { return CABasicAnimation(keyPath: key) }
        return super.defaultAnimation(forKey: key)
    }

    func setHovered(_ inside: Bool) {
        NSAnimationContext.runAnimationGroup { context in
            context.duration = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0 : 0.12
            animator().hoverAmount = inside ? 1 : 0
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        drawTab(hoverAmount: hoverAmount)
        let wave = NSBezierPath()
        wave.lineWidth = 1.5
        wave.lineCapStyle = .round
        for (index, height) in [3, 8, 12, 6, 3].enumerated() {
            let x = bounds.midX + CGFloat(index - 2) * 2.8
            let halfHeight = CGFloat(height) * (1 + 0.3 * hoverAmount) / 2
            wave.move(to: NSPoint(x: x, y: bounds.midY - halfHeight))
            wave.line(to: NSPoint(x: x, y: bounds.midY + halfHeight))
        }
        let mint = NSColor(srgbRed: 0.38, green: 0.95, blue: 0.87, alpha: 1)
        (paused ? NSColor.systemOrange : isHighlighted ? .white : mint).setStroke()
        wave.stroke()

        if paused {
            let slash = NSBezierPath()
            slash.lineWidth = 1.75
            slash.lineCapStyle = .round
            slash.move(to: NSPoint(x: bounds.midX - 7, y: bounds.midY - 7))
            slash.line(to: NSPoint(x: bounds.midX + 7, y: bounds.midY + 7))
            NSColor.white.setStroke()
            slash.stroke()
        }
    }
}
