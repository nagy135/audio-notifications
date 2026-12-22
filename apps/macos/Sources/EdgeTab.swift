import AppKit
import Combine
import QuartzCore

/// A nonactivating panel so the first click reaches the button while another app is active.
@MainActor final class EdgeTab: NSPanel {
    private let button: WaveformButton
    private let speaker: TabButton
    private let laptop: TabButton
    private let controls: NSView
    private let minimizer: MinimizeButton
    private let strip: StripButton
    // Everything except the strip, so the whole tab slides as one.
    private let body: NSView
    private let listener: Listener
    private let defaults: UserDefaults
    private var observation: AnyCancellable?
    private var hovered = false
    private let listenerWindow: NSWindow
    private var showing = false
    private var minimized: Bool {
        didSet { defaults.set(minimized, forKey: Self.minimizedKey) }
    }

    private static let minimizedKey = "edgeTabMinimized"
    // How far the minimize button reaches out from the waveform, and under it.
    private static let minimizerReach: CGFloat = 22
    private static let minimizerOverlap: CGFloat = 10

    init(window: NSWindow, listener: Listener, defaults: UserDefaults = .standard) {
        self.listener = listener
        self.defaults = defaults
        minimized = defaults.bool(forKey: Self.minimizedKey)
        let frame = NSRect(x: 0, y: 0, width: 22, height: 36)
        listenerWindow = window
        button = WaveformButton(frame: frame)
        body = NSView(frame: frame.offsetBy(dx: frame.width, dy: 0))
        strip = StripButton(frame: NSRect(x: frame.width - StripButton.hoverWidth, y: 0,
                                          width: StripButton.hoverWidth, height: frame.height))
        let minimizerFrame = NSRect(x: -Self.minimizerReach, y: 0,
                                    width: Self.minimizerReach + Self.minimizerOverlap, height: frame.height)
        minimizer = MinimizeButton(frame: NSRect(origin: NSPoint(x: minimizerFrame.width, y: 0), size: minimizerFrame.size))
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
        body.autoresizingMask = [.width, .height]
        clip.addSubview(body)
        strip.autoresizingMask = [.minXMargin]
        strip.isHidden = true
        clip.addSubview(strip)
        button.autoresizingMask = [.minXMargin, .minYMargin]
        button.isBordered = false
        button.title = ""
        button.target = self
        button.action = #selector(showListener)
        button.toolTip = title
        button.setAccessibilityLabel(title)

        // Slides out from under the waveform's rounded left side.
        let sideDrawer = NSView(frame: minimizerFrame)
        sideDrawer.autoresizingMask = [.minXMargin, .minYMargin]
        sideDrawer.wantsLayer = true
        sideDrawer.layer?.masksToBounds = true
        sideDrawer.addSubview(minimizer)
        body.addSubview(sideDrawer)
        body.addSubview(button)
        for (control, label, action) in [(minimizer, "Minimize tab", #selector(minimizeTab)),
                                         (strip, "Restore tab", #selector(restoreTab))] as [(NSButton, String, Selector)] {
            control.isBordered = false
            control.title = ""
            control.target = self
            control.action = action
            control.toolTip = label
            control.setAccessibilityLabel(label)
        }

        // Reveal both controls from behind the waveform, never over it.
        let drawer = NSView(frame: NSRect(x: 0, y: 0, width: frame.width, height: 0))
        drawer.autoresizingMask = [.height, .minXMargin]
        drawer.wantsLayer = true
        drawer.layer?.masksToBounds = true
        body.addSubview(drawer)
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
                let paused = !listening && credentials != nil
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
                self.button.paused = paused
                self.strip.color = paused ? .systemOrange : macOnly && credentials != nil ? TabButton.blue : TabButton.mint
            }
        showStripIfMinimized()
    }

    @objc private func toggleMacOnly() {
        guard hovered else { return }
        listener.macOnly.toggle()
    }

    @objc private func toggleListening() {
        guard hovered else { return }
        listener.toggleListening()
    }

    @objc private func minimizeTab() {
        guard hovered, !minimized else { return }
        clearHover()
        button.setHovered(false)
        minimized = true
        // Nothing is clickable while the tab slides away.
        ignoresMouseEvents = true
        slideBody(to: frame.width, duration: 0.14, timing: .easeIn) { [weak self] in self?.showStripIfMinimized() }
    }

    @objc private func restoreTab() {
        guard minimized, showing, !strip.isHidden else { return }
        clearHover()
        strip.setHovered(false)
        minimized = false
        strip.isHidden = true
        body.isHidden = false
        hasShadow = true
        resize(to: button.frame.size)
        body.setFrameOrigin(NSPoint(x: frame.width, y: 0))
        slideBody(to: 0, duration: 0.18, timing: .easeOut) { [weak self] in self?.finishShowing() }
    }

    private func showStripIfMinimized() {
        guard minimized, strip.isHidden else { return }
        body.isHidden = true
        strip.isHidden = false
        // A shadow would be wider than the strip itself.
        hasShadow = false
        controls.setFrameOrigin(NSPoint(x: 0, y: controls.frame.height))
        minimizer.setFrameOrigin(NSPoint(x: minimizer.frame.width, y: 0))
        resize(to: stripSize(hovered: false))
        ignoresMouseEvents = !showing
    }

    private func finishShowing() {
        guard showing, !minimized else { return }
        invalidateShadow()
        invalidateCursorRects(for: button)
    }

    private func slideBody(to x: CGFloat, duration: TimeInterval, timing: CAMediaTimingFunctionName,
                           completion: @escaping @MainActor () -> Void) {
        let destination = NSPoint(x: x, y: 0)
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            body.setFrameOrigin(destination)
            completion()
            return
        }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = duration
            context.timingFunction = CAMediaTimingFunction(name: timing)
            body.animator().setFrameOrigin(destination)
        } completionHandler: {
            Task { @MainActor in completion() }
        }
    }

    private func stripSize(hovered: Bool) -> NSSize {
        NSSize(width: hovered ? StripButton.hoverWidth : StripButton.idleWidth, height: strip.frame.height)
    }

    /// Keeps the top right corner in place on the screen edge.
    private func resize(to size: NSSize) {
        guard frame.size != size else { return }
        setFrame(NSRect(x: frame.maxX - size.width, y: frame.maxY - size.height,
                        width: size.width, height: size.height), display: true)
    }

    private func resizeDrawer(_ expanded: Bool) {
        var size = button.frame.size
        if expanded {
            size.width += Self.minimizerReach
            size.height += controls.frame.height
        }
        resize(to: size)
    }

    private func clearHover() {
        guard hovered else { return }
        hovered = false
        if NSCursor.current == .pointingHand { NSCursor.arrow.set() }
        BackgroundCursor.setEnabled?(false)
    }

    private func setHovered(_ inside: Bool) {
        if inside {
            guard !ignoresMouseEvents else { return }
            if !hovered { BackgroundCursor.setEnabled?(true) }
            NSCursor.pointingHand.set()
        }
        guard hovered != inside else { return }
        if inside { hovered = true } else { clearHover() }
        if minimized {
            hoverStrip(inside)
            return
        }
        button.setHovered(inside)
        guard speaker.isEnabled else { return }
        if inside { resizeDrawer(true) }
        let destination = NSPoint(x: 0, y: inside ? 0 : controls.frame.height)
        let side = NSPoint(x: inside ? 0 : minimizer.frame.width, y: 0)
        if !showing || NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            controls.setFrameOrigin(destination)
            minimizer.setFrameOrigin(side)
            resizeDrawer(inside)
            return
        }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.15
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            controls.animator().setFrameOrigin(destination)
            minimizer.animator().setFrameOrigin(side)
        } completionHandler: { [weak self] in
            Task { @MainActor in
                guard let self, self.hovered == inside, !self.minimized else { return }
                // Give the desktop its hit area back once the drawer has slid away.
                if !inside { self.resizeDrawer(false) }
                self.invalidateShadow()
            }
        }
    }

    private func hoverStrip(_ inside: Bool) {
        if inside { resize(to: stripSize(hovered: true)) }
        strip.setHovered(inside) { [weak self] in
            guard let self, self.minimized, self.hovered == inside else { return }
            self.resize(to: self.stripSize(hovered: inside))
        }
    }

    private func updateHover(with event: NSEvent) {
        // A panel can receive a final mouseMoved outside its tracking area after mouseExited.
        // While a drawer slides away, only the waveform or the idle strip can reopen it.
        let point = event.locationInWindow
        if minimized {
            let width = stripSize(hovered: hovered).width
            setHovered(NSMouseInRect(point, NSRect(x: frame.width - width, y: 0, width: width, height: frame.height), false))
            return
        }
        // The open tab is L-shaped. Its empty lower left corner belongs to the app below.
        let size = button.frame.size
        let left = frame.width - size.width
        let row = NSRect(x: hovered ? 0 : left, y: frame.height - size.height,
                         width: hovered ? frame.width : size.width, height: size.height)
        let column = NSRect(x: left, y: 0, width: size.width, height: frame.height)
        setHovered(NSMouseInRect(point, row, false) || (hovered && NSMouseInRect(point, column, false)))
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
            if !minimized { resizeDrawer(false) }
        }
        if minimized {
            // Focus can change while the tab is still sliding into the strip.
            showStripIfMinimized()
            if !show {
                resize(to: stripSize(hovered: false))
                orderOut(nil)
            }
            return
        }
        slideBody(to: show ? 0 : frame.width, duration: show ? 0.18 : 0.14,
                  timing: show ? .easeOut : .easeIn) { [weak self] in
            // A quick focus change may already have reversed the slide.
            guard let self, self.showing == show, !self.minimized else { return }
            if show { self.finishShowing() } else { self.orderOut(nil) }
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
    static let mint = NSColor(srgbRed: 0.38, green: 0.95, blue: 0.87, alpha: 1)
    static let blue = NSColor(srgbRed: 0.32, green: 0.70, blue: 1, alpha: 1)
    static let teal = NSColor(srgbRed: 0.025, green: 0.36, blue: 0.38, alpha: 1)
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
        (idle.blended(withFraction: hoverAmount, of: Self.teal) ?? idle).setFill()
        shape.fill()
        NSColor.white.withAlphaComponent(0.22 + 0.34 * hoverAmount).setStroke()
        shape.stroke()
    }

    override func draw(_ dirtyRect: NSRect) {
        drawTab(hoverAmount: isHighlighted ? 1 : 0)
        super.draw(dirtyRect)
    }
}

private func drawChevron(at center: NSPoint, pointing direction: CGFloat, alpha: CGFloat = 1) {
    let chevron = NSBezierPath()
    chevron.lineWidth = 1.8
    chevron.lineCapStyle = .round
    chevron.lineJoinStyle = .round
    chevron.move(to: NSPoint(x: center.x - 2 * direction, y: center.y - 4))
    chevron.line(to: NSPoint(x: center.x + 2 * direction, y: center.y))
    chevron.line(to: NSPoint(x: center.x - 2 * direction, y: center.y + 4))
    NSColor.white.withAlphaComponent(alpha).setStroke()
    chevron.stroke()
}

private final class MinimizeButton: TabButton {
    override func draw(_ dirtyRect: NSRect) {
        drawTab(hoverAmount: isHighlighted ? 1 : 0)
        // Center in the part that the waveform leaves visible.
        drawChevron(at: NSPoint(x: 11.5, y: bounds.midY), pointing: 1)
    }
}

private class HoverButton: TabButton {
    @objc dynamic fileprivate var hoverAmount: CGFloat = 0 {
        didSet { needsDisplay = true }
    }

    override class func defaultAnimation(forKey key: NSAnimatablePropertyKey) -> Any? {
        if key == "hoverAmount" { return CABasicAnimation(keyPath: key) }
        return super.defaultAnimation(forKey: key)
    }

    func setHovered(_ inside: Bool, completion: (@MainActor () -> Void)? = nil) {
        NSAnimationContext.runAnimationGroup { context in
            context.duration = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0 : 0.12
            animator().hoverAmount = inside ? 1 : 0
        } completionHandler: {
            Task { @MainActor in completion?() }
        }
    }
}

/// The minimized tab: a translucent sliver that widens into a restore button.
private final class StripButton: HoverButton {
    static let idleWidth: CGFloat = 4
    static let hoverWidth: CGFloat = 14
    var color = TabButton.mint {
        didSet { needsDisplay = true }
    }

    override func draw(_ dirtyRect: NSRect) {
        let width = Self.idleWidth + (Self.hoverWidth - Self.idleWidth) * hoverAmount
        let radius = 3 + 5 * hoverAmount
        let shape = NSBezierPath(roundedRect: NSRect(x: bounds.maxX - width + 0.5, y: 0.5, width: width + 10,
                                                     height: bounds.height - 1), xRadius: radius, yRadius: radius)
        let idle = color.withAlphaComponent(0.55)
        (idle.blended(withFraction: hoverAmount, of: Self.teal) ?? idle).setFill()
        shape.fill()
        // A dark outline keeps the idle strip visible over bright content.
        let outline = NSColor(white: 0, alpha: 0.35)
        (outline.blended(withFraction: hoverAmount, of: NSColor(white: 1, alpha: 0.56)) ?? outline).setStroke()
        shape.stroke()
        drawChevron(at: NSPoint(x: bounds.maxX - width / 2 + 0.5, y: bounds.midY), pointing: -1, alpha: hoverAmount)
    }
}

private final class WaveformButton: HoverButton {
    var paused = false {
        didSet { needsDisplay = true }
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
        (paused ? NSColor.systemOrange : isHighlighted ? .white : Self.mint).setStroke()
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
