import AppKit
import Combine
import QuartzCore

/// Animation timing shared by the tab and its drawers. Tests shorten it and wait for the end.
@MainActor enum Motion {
    static var scale: Double = 1
    static var running = 0
    static func duration(_ seconds: TimeInterval) -> TimeInterval {
        NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0 : seconds * scale
    }
}

/// A nonactivating panel so the first click reaches the button while another app is active.
@MainActor final class EdgeTab: NSPanel {
    private let button: WaveformButton
    private let skip: TabButton
    private let thread: ThreadButton
    private var threadURL: URL?
    private let playingThread: () -> URL?
    private let openURL: (URL) -> Void
    private let topDrawer: NSView
    // Sits on top of whatever is above the waveform. Stays while the playout drawer is open.
    private let historyCell: NSView
    private let history: TabButton
    private let historyDrawer: PlayoutDrawer
    private let badge = QueueBadge()
    private var waitingObservation: AnyCancellable?
    // The badge has its own window, so it hides while the tab slides.
    private var settled = false {
        didSet { placeBadge() }
    }
    private(set) var historyOpen = false
    // How far the playout drawer currently pushes the tab away from the screen edge.
    private var historyReach: CGFloat = 0
    private var historyTimer: Timer? {
        didSet { Motion.running += (historyTimer == nil ? 0 : 1) - (oldValue == nil ? 0 : 1) }
    }
    private let lowerTab: NSView
    private let speaker: TabButton
    private let laptop: TabButton
    private let controls: NSView
    private let minimizer: MinimizeButton
    private let strip: StripButton
    // Everything except the strip, so the whole tab slides as one.
    private let body: NSView
    private let listener: Listener
    private let defaults: UserDefaults
    private let visibleFrame: () -> NSRect?
    private var observation: AnyCancellable?
    private var playbackObservation: AnyCancellable?
    private var playing = false
    private var hovered = false
    private let listenerWindow: NSWindow
    private var showing = false
    private(set) var minimized: Bool {
        didSet { defaults.set(minimized, forKey: Self.minimizedKey) }
    }

    private static let minimizedKey = "edgeTabMinimized"
    // How far the minimize button reaches out from the waveform, and under it.
    private static let minimizerReach: CGFloat = 22
    private static let minimizerOverlap: CGFloat = 10
    // The waveform's distance from the top of the screen, and the playout drawer's.
    private static let topMargin: CGFloat = 96
    private static let historyTopMargin: CGFloat = 36

    init(window: NSWindow, listener: Listener, defaults: UserDefaults = .standard,
         visibleFrame: @escaping () -> NSRect? = { NSScreen.screens.first?.visibleFrame },
         playingThread: (() -> URL?)? = nil, waiting: AnyPublisher<Int, Never>? = nil,
         openURL: @escaping (URL) -> Void = { NSWorkspace.shared.open($0) }) {
        self.listener = listener
        self.playingThread = playingThread ?? { listener.active?.threadURL }
        self.openURL = openURL
        self.defaults = defaults
        self.visibleFrame = visibleFrame
        minimized = defaults.bool(forKey: Self.minimizedKey)
        let frame = NSRect(x: 0, y: 0, width: 28, height: 36)
        listenerWindow = window
        button = WaveformButton(frame: frame)
        body = NSView(frame: frame)
        lowerTab = NSView(frame: frame)
        strip = StripButton(frame: NSRect(x: frame.width - StripButton.hoverWidth, y: 0,
                                          width: StripButton.hoverWidth, height: frame.height))
        let minimizerFrame = NSRect(x: -Self.minimizerReach, y: 0,
                                    width: Self.minimizerReach + Self.minimizerOverlap, height: frame.height)
        minimizer = MinimizeButton(frame: NSRect(origin: NSPoint(x: minimizerFrame.width, y: 0), size: minimizerFrame.size))
        let speakerFrame = NSRect(x: 0, y: 0, width: frame.width, height: 30)
        skip = TabButton(frame: speakerFrame)
        thread = ThreadButton(frame: NSRect(x: 0, y: 0, width: ThreadButton.reach + frame.width, height: speakerFrame.height))
        topDrawer = NSView(frame: speakerFrame.offsetBy(dx: 0, dy: frame.height))
        let historyFrame = NSRect(x: 0, y: 0, width: frame.width, height: 20)
        history = TabButton(frame: historyFrame)
        historyCell = NSView(frame: historyFrame.offsetBy(dx: 0, dy: frame.height))
        historyDrawer = PlayoutDrawer(listener: listener, openURL: openURL)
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
        for view in [body, controls, minimizer, history] { view.wantsLayer = true }
        body.isHidden = true
        clip.addSubview(body)
        body.addSubview(lowerTab)
        topDrawer.wantsLayer = true
        topDrawer.layer?.masksToBounds = true
        topDrawer.isHidden = true
        body.addSubview(topDrawer)
        historyCell.wantsLayer = true
        historyCell.layer?.masksToBounds = true
        historyCell.isHidden = true
        historyCell.addSubview(history)
        body.addSubview(historyCell)
        // The stop button sits on the right end of the thread button's cell.
        topDrawer.addSubview(thread)
        topDrawer.addSubview(skip)
        thread.isHidden = true
        thread.isBordered = false
        thread.title = ""
        thread.target = self
        thread.action = #selector(openThread)
        thread.toolTip = "Open thread in T3 Code"
        thread.setAccessibilityLabel("Open thread in T3 Code")
        strip.isHidden = true
        // Animations start from the last value on screen, so keep the hidden strip clear.
        strip.alphaValue = 0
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
        lowerTab.addSubview(sideDrawer)
        lowerTab.addSubview(button)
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
        lowerTab.addSubview(drawer)
        drawer.addSubview(controls)
        controls.addSubview(speaker)
        controls.addSubview(laptop)
        for control in [skip, history, speaker, laptop] {
            control.contentTintColor = .white
            control.title = ""
            control.isBordered = false
            control.imagePosition = .imageOnly
            control.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 11, weight: .semibold)
            control.target = self
        }
        skip.action = #selector(skipQueue)
        skip.image = NSImage(systemSymbolName: "stop.fill", accessibilityDescription: "Stop")
        skip.contentTintColor = .systemOrange
        let skipLabel = "Skip current and queued notifications"
        skip.toolTip = skipLabel + " (⌥⇧⌘M)"
        skip.setAccessibilityLabel(skipLabel)
        history.action = #selector(toggleHistory)
        updateHistoryButton()
        speaker.action = #selector(toggleListening)
        speaker.image = NSImage(systemSymbolName: "speaker.slash.fill", accessibilityDescription: "Mute")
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
                self.speaker.selected = paused
                self.speaker.toolTip = label
                self.speaker.setAccessibilityLabel(label)
                self.speaker.isEnabled = credentials != nil
                let action = macOnly ? "Turn off Mac only" : "Turn on Mac only"
                self.laptop.isEnabled = credentials != nil
                self.laptop.selected = macOnly
                self.laptop.toolTip = action
                self.laptop.setAccessibilityLabel(action)
                self.button.paused = paused
                self.button.macOnly = macOnly && credentials != nil
                self.strip.color = paused ? .systemOrange : self.button.macOnly ? TabArtwork.blue : TabArtwork.mint
            }
        playbackObservation = listener.playback.sink { [weak self] playing in
            guard let self else { return }
            self.playing = playing
            // Keep the link of the last message while its cell is hidden.
            if playing { self.setThread(self.playingThread()) }
            guard self.showing, !self.minimized else { return }
            // Preserve the lower drawer even if it's halfway through closing.
            self.resize(to: self.lowerTab.frame.size, showSkip: playing, showHistory: !self.historyCell.isHidden)
            self.invalidateShadow()
            if playing {
                for control in [self.thread, self.skip] {
                    self.slide(control, "y", from: -control.frame.height, to: 0, duration: 0.15, timing: .easeOut)
                }
            }
        }
        waitingObservation = (waiting ?? listener.$waiting.eraseToAnyPublisher()).removeDuplicates().sink { [weak self] waiting in
            guard let self else { return }
            self.badge.count = waiting
            self.button.setAccessibilityValue(waiting > 0 ? "\(waiting) waiting" : nil)
            self.placeBadge()
        }
        showStripIfMinimized()
    }

    /// Put the badge on the upper left corner of the waveform, or of the playback buttons above it.
    private func placeBadge() {
        guard badge.count > 0, showing, settled else {
            badge.orderOut(nil)
            return
        }
        let playback = topDrawer.isHidden ? 0 : topDrawer.frame.height
        let width = playback > 0 ? topDrawer.frame.width : minimized ? frame.width : button.frame.width
        badge.place(at: NSPoint(x: frame.maxX - width, y: frame.minY + lowerTab.frame.height + playback))
    }

    private func setThread(_ url: URL?) {
        threadURL = url
        thread.isHidden = url == nil
        skip.embedded = url != nil
        topDrawer.setFrameSize(url == nil ? skip.frame.size : thread.frame.size)
        skip.setFrameOrigin(NSPoint(x: topDrawer.frame.width - skip.frame.width, y: 0))
    }

    @objc private func openThread() {
        guard showing, !minimized, playing, let threadURL else { return }
        openURL(threadURL)
    }

    @objc private func skipQueue() {
        guard showing, !minimized, playing else { return }
        Task { await listener.skipQueue() }
    }

    @objc private func toggleHistory() {
        guard showing, !minimized, hovered || historyOpen else { return }
        setHistoryOpen(!historyOpen)
        if !hovered { resizeDrawer(false) }
    }

    /// From the keyboard, so it needs no hover. Also works from the strip and over the main window.
    func toggleRecentPlayouts() {
        if !showing {
            NSApp.hide(nil)
            setShown(true)
        }
        let appearing = historyCell.isHidden
        setHistoryOpen(!historyOpen)
        guard !minimized, !hovered else { return }
        resizeDrawer(false)
        if appearing { slide(history, "y", from: -history.frame.height, to: 0, duration: 0.15, timing: .easeOut) }
    }

    private func setHistoryOpen(_ open: Bool, animated: Bool = true) {
        guard historyOpen != open else {
            if !animated, historyTimer != nil { slideHistory(animated: false) }
            return
        }
        historyOpen = open
        updateHistoryButton()
        slideHistory(animated: animated)
    }

    private func updateHistoryButton() {
        let label = historyOpen ? "Close recent playouts" : "Recent playouts"
        history.image = NSImage(systemSymbolName: historyOpen ? "xmark" : "clock.arrow.circlepath",
                                accessibilityDescription: label)
        history.toolTip = label
        history.setAccessibilityLabel(label)
    }

    /// Move both windows from one timer so the tab stays attached to the drawer. The tab can still
    /// be resized on the way because every resize keeps its current right edge.
    private func slideHistory(animated: Bool) {
        historyTimer?.invalidate()
        historyTimer = nil
        let start = historyReach, end = historyOpen ? PlayoutDrawer.size.width : 0
        let duration = Motion.duration(0.24)
        guard animated, duration > 0 else {
            finishHistorySlide(at: end)
            return
        }
        let began = CACurrentMediaTime()
        let timer = Timer(timeInterval: 1 / 120, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                let progress = (CACurrentMediaTime() - began) / duration
                guard progress < 1 else {
                    self.finishHistorySlide(at: end)
                    return
                }
                self.placeHistory(reach: (start + (end - start) * (1 - pow(1 - progress, 3))).rounded())
            }
        }
        historyTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    private func finishHistorySlide(at reach: CGFloat) {
        historyTimer?.invalidate()
        historyTimer = nil
        placeHistory(reach: reach)
        historyDrawer.invalidateShadow()
        // The tab may have moved out from under a pointer that is standing still.
        if hovered, !frame.contains(NSEvent.mouseLocation) { setHovered(false) }
    }

    private func placeHistory(reach: CGFloat) {
        historyReach = reach
        guard let visible = visibleFrame() else { return }
        setFrameOrigin(NSPoint(x: visible.maxX - reach - frame.width, y: frame.minY))
        placeBadge()
        guard reach > 0 else {
            historyDrawer.orderOut(nil)
            return
        }
        let height = PlayoutDrawer.size.height
        historyDrawer.setFrame(NSRect(x: visible.maxX - reach, y: visible.maxY - Self.historyTopMargin - height,
                                      width: reach, height: height), display: true)
        if !historyDrawer.isVisible { historyDrawer.orderFrontRegardless() }
    }

    @objc private func toggleMacOnly() {
        guard hovered else { return }
        listener.macOnly.toggle()
    }

    @objc private func toggleListening() {
        guard hovered else { return }
        listener.toggleListening()
    }

    // A command can arrive with the app in front or mid-animation. Settle
    // immediately without requiring a hover or activating the window.
    func setMinimized(_ value: Bool) {
        guard minimized != value else { return }
        setHistoryOpen(false, animated: false)
        clearHover()
        minimized = value
        strip.setHovered(false)
        button.setHovered(false)
        if value {
            showStripIfMinimized()
        } else {
            strip.isHidden = true
            strip.alphaValue = 0
            hideBody()
            closeDrawer()
            body.isHidden = !showing
            ignoresMouseEvents = !showing
            settled = false
            finishShowing()
        }
    }

    @objc private func minimizeTab() {
        guard hovered, !minimized else { return }
        setHistoryOpen(false)
        clearHover()
        strip.setHovered(false)
        minimized = true
        // Nothing is clickable while the tab slides away.
        ignoresMouseEvents = true
        // Slide the open tab behind the screen edge until only its corner is left.
        slideBody(from: 0, to: frame.width - StripButton.idleWidth, duration: 0.4, timing: .easeInEaseOut) { [weak self] in
            self?.replaceCornerWithStrip()
        }
    }

    private func replaceCornerWithStrip() {
        guard minimized, !body.isHidden else { return }
        strip.isHidden = false
        Motion.running += 1
        NSAnimationContext.runAnimationGroup { context in
            context.duration = Motion.duration(0.12)
            strip.animator().alphaValue = 1
            body.animator().alphaValue = 0
        } completionHandler: { [weak self] in
            Task { @MainActor in
                Motion.running -= 1
                self?.showStripIfMinimized()
            }
        }
    }

    @objc private func restoreTab() {
        guard minimized, showing, body.isHidden else { return }
        clearHover()
        minimized = false
        let stripWidth = frame.width
        resizeDrawer(false)
        let start = frame.width - stripWidth
        body.isHidden = false
        // The waveform comes back out from behind the edge while the strip fades.
        slideBody(from: start, to: 0, duration: 0.28, timing: .easeOut) { [weak self] in self?.finishShowing() }
        Motion.running += 1
        NSAnimationContext.runAnimationGroup { context in
            context.duration = Motion.duration(0.12)
            strip.animator().alphaValue = 0
        } completionHandler: { [weak self] in
            Task { @MainActor in
                Motion.running -= 1
                guard let self, !self.minimized else { return }
                self.strip.isHidden = true
                self.strip.setHovered(false)
            }
        }
    }

    private func showStripIfMinimized() {
        guard minimized, !body.isHidden || strip.isHidden else { return }
        hideBody()
        strip.alphaValue = 1
        strip.isHidden = false
        // A shadow would be wider than the strip itself.
        hasShadow = false
        placeDrawer(open: false)
        button.setHovered(false)
        resizeStrip(hovered: false)
        ignoresMouseEvents = !showing
        settled = true
    }

    private func finishShowing() {
        guard showing, !minimized else { return }
        settled = true
        hasShadow = true
        invalidateShadow()
        invalidateCursorRects(for: button)
    }

    private func hideBody() {
        body.isHidden = true
        body.alphaValue = 1
        body.layer?.removeAllAnimations()
    }

    private func slideBody(from start: CGFloat, to end: CGFloat, duration: TimeInterval,
                           timing: CAMediaTimingFunctionName, completion: @escaping @MainActor () -> Void) {
        // A static window shadow would outline the tab's old position.
        hasShadow = false
        settled = false
        slide(body, "x", from: start, to: end, duration: duration, timing: timing, completion: completion)
    }

    /// Moves only the drawn layer. AppKit stops drawing the parts of a view whose frame leaves the
    /// visible area, so animating the frame would blank the buttons before they slide away.
    private func slide(_ view: NSView, _ axis: String, from start: CGFloat, to end: CGFloat, duration: TimeInterval,
                       timing: CAMediaTimingFunctionName, completion: @escaping @MainActor () -> Void = {}) {
        let duration = Motion.duration(duration)
        guard let layer = view.layer, duration > 0 else {
            completion()
            return
        }
        let key = "transform.translation." + axis
        let slide = CABasicAnimation(keyPath: key)
        // Reverse from wherever an unfinished slide has got to.
        slide.fromValue = layer.animation(forKey: key) == nil
            ? start : layer.presentation()?.value(forKeyPath: key) ?? start
        slide.toValue = end
        slide.duration = duration
        slide.timingFunction = CAMediaTimingFunction(name: timing)
        // Hold an offset end position until the completion hides the view.
        slide.fillMode = .forwards
        slide.isRemovedOnCompletion = end == 0
        CATransaction.begin()
        Motion.running += 1
        CATransaction.setCompletionBlock {
            Task { @MainActor in
                Motion.running -= 1
                completion()
            }
        }
        layer.add(slide, forKey: key)
        CATransaction.commit()
    }

    /// Keep the waveform fixed while playback and history controls grow up and hover controls grow down.
    private func resize(to size: NSSize, showSkip: Bool = false, showHistory: Bool = false) {
        // The thread button can make the playback row wider than the row below it.
        let width = showSkip ? max(size.width, topDrawer.frame.width) : size.width
        guard lowerTab.frame.size != size || topDrawer.isHidden == showSkip
                || historyCell.isHidden == showHistory || frame.width != width else { return }
        let anchor = frame.minY + lowerTab.frame.height
        lowerTab.frame = NSRect(origin: NSPoint(x: width - size.width, y: 0), size: size)
        topDrawer.isHidden = !showSkip
        topDrawer.setFrameOrigin(NSPoint(x: width - topDrawer.frame.width, y: size.height))
        let top = size.height + (showSkip ? skip.frame.height : 0)
        historyCell.isHidden = !showHistory
        historyCell.setFrameOrigin(NSPoint(x: width - historyCell.frame.width, y: top))
        strip.setFrameOrigin(NSPoint(x: width - strip.frame.width, y: size.height - strip.frame.height))
        setFrame(NSRect(x: frame.maxX - width, y: anchor - size.height,
                        width: width, height: top + (showHistory ? historyCell.frame.height : 0)), display: true)
        placeBadge()
    }

    private func resizeStrip(hovered: Bool) {
        let width = hovered ? StripButton.hoverWidth : StripButton.idleWidth
        resize(to: NSSize(width: width, height: strip.frame.height))
    }

    private func resizeDrawer(_ expanded: Bool) {
        var size = button.frame.size
        if expanded {
            size.width += Self.minimizerReach
            size.height += controls.frame.height
        }
        resize(to: size, showSkip: playing, showHistory: expanded || historyOpen)
    }

    private func placeDrawer(open: Bool) {
        controls.setFrameOrigin(NSPoint(x: 0, y: open ? 0 : controls.frame.height))
        minimizer.setFrameOrigin(NSPoint(x: open ? 0 : minimizer.frame.width, y: 0))
        if !open {
            for view in [controls, minimizer, history] { view.layer?.removeAllAnimations() }
        }
    }

    private func closeDrawer() {
        placeDrawer(open: false)
        resizeDrawer(false)
    }

    private func clearHover() {
        guard hovered else { return }
        hovered = false
        HandCursor.hide(for: self)
    }

    private func setHovered(_ inside: Bool) {
        if inside {
            guard !ignoresMouseEvents else { return }
            HandCursor.show(for: self)
        }
        guard hovered != inside else { return }
        if inside { hovered = true } else { clearHover() }
        if minimized {
            hoverStrip(inside)
            return
        }
        button.setHovered(inside)
        guard speaker.isEnabled else { return }
        let historyShown = !historyCell.isHidden && history.layer?.animation(forKey: "transform.translation.y") == nil
        if inside {
            resizeDrawer(true)
            placeDrawer(open: true)
        }
        // The buttons stay in place until they have slid back behind the waveform.
        let height = controls.frame.height, width = minimizer.frame.width
        slide(controls, "y", from: inside ? height : 0, to: inside ? 0 : height, duration: 0.15, timing: .easeOut)
        // The close button must not move while the playout drawer is open.
        if !historyOpen, !(inside && historyShown) {
            slide(history, "y", from: inside ? -history.frame.height : 0, to: inside ? 0 : -history.frame.height,
                  duration: 0.15, timing: .easeOut)
        }
        slide(minimizer, "x", from: inside ? width : 0, to: inside ? 0 : width, duration: 0.15, timing: .easeOut) { [weak self] in
            guard let self, self.showing, self.hovered == inside, !self.minimized else { return }
            // Give the desktop its hit area back once the drawer has slid away.
            if !inside { self.closeDrawer() }
            self.invalidateShadow()
        }
    }

    private func hoverStrip(_ inside: Bool) {
        if inside { resizeStrip(hovered: true) }
        strip.setHovered(inside) { [weak self] in
            guard let self, self.minimized, self.hovered == inside else { return }
            self.resizeStrip(hovered: inside)
        }
    }

    private func updateHover(with event: NSEvent) {
        // A panel can receive a final mouseMoved outside its tracking area after mouseExited.
        // While a drawer slides away, only the persistent buttons can reopen it.
        let point = event.locationInWindow
        if minimized {
            let width = hovered ? StripButton.hoverWidth : StripButton.idleWidth
            setHovered(NSMouseInRect(point, NSRect(x: frame.width - width, y: 0, width: width, height: frame.height), false))
            return
        }
        // The empty corners above and below the minimizer aren't buttons.
        let size = button.frame.size
        let left = frame.width - size.width
        let row = NSRect(x: hovered ? lowerTab.frame.minX : left, y: lowerTab.frame.height - size.height,
                         width: hovered ? lowerTab.frame.width : size.width, height: size.height)
        let bottom = hovered ? 0 : row.minY
        let top = frame.height - (hovered || historyOpen || historyCell.isHidden ? 0 : historyCell.frame.height)
        let column = NSRect(x: left, y: bottom, width: size.width, height: top - bottom)
        let overPlayback = !topDrawer.isHidden && NSMouseInRect(point, topDrawer.frame, false)
        setHovered(overPlayback || NSMouseInRect(point, row, false) || NSMouseInRect(point, column, false))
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
        if show, let visible = visibleFrame() {
            setFrameOrigin(NSPoint(x: visible.maxX - historyReach - frame.width,
                                   y: visible.maxY - lowerTab.frame.height - Self.topMargin))
            if historyOpen { placeHistory(reach: historyReach) }
            if !isVisible { orderFrontRegardless() }
        }
        guard showing != show else { return }
        showing = show
        ignoresMouseEvents = !show
        if !show {
            setHistoryOpen(false)
            clearHover()
            button.setHovered(false)
            strip.setHovered(false)
        }
        if minimized {
            // Focus can change while the tab is still sliding into the strip.
            showStripIfMinimized()
            placeBadge()
            if !show {
                resizeStrip(hovered: false)
                orderOut(nil)
            }
            return
        }
        // Leave with the drawer still open, but always come back closed.
        if show { closeDrawer() }
        body.isHidden = false
        slideBody(from: show ? frame.width : 0, to: show ? 0 : frame.width, duration: show ? 0.18 : 0.14,
                  timing: show ? .easeOut : .easeIn) { [weak self] in
            // A quick focus change may already have reversed the slide.
            guard let self, self.showing == show, !self.minimized else { return }
            if show {
                self.finishShowing()
            } else {
                self.orderOut(nil)
                self.hideBody()
                self.closeDrawer()
            }
        }
    }
}

/// The number of waiting notifications. A window of its own can reach past the tab's corner
/// without changing where the tab takes clicks.
@MainActor final class QueueBadge: NSPanel {
    private static let height: CGFloat = 16
    // How far the badge covers the tab, sideways and down. Clear of every icon.
    private static let overlap = NSSize(width: 9, height: 9)
    private let label = BadgeView()
    var count = 0 {
        didSet { label.text = count > 99 ? "99+" : String(count) }
    }

    init() {
        super.init(contentRect: NSRect(x: 0, y: 0, width: Self.height, height: Self.height),
                   styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        title = "Waiting notifications"
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        ignoresMouseEvents = true
        level = .floating
        hidesOnDeactivate = false
        canHide = false
        isReleasedWhenClosed = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        contentView = label
    }

    func place(at corner: NSPoint) {
        // Longer numbers grow away from the tab.
        let width = max(Self.height, (label.textSize.width + 8).rounded(.up))
        setFrame(NSRect(x: corner.x + Self.overlap.width - width, y: corner.y - Self.overlap.height,
                        width: width, height: Self.height), display: true)
        if !isVisible { orderFrontRegardless() }
    }
}

private final class BadgeView: NSView {
    var text = "" {
        didSet { needsDisplay = true }
    }
    private var label: NSAttributedString {
        NSAttributedString(string: text, attributes: [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .bold),
            .foregroundColor: NSColor(white: 0.08, alpha: 1)
        ])
    }
    var textSize: NSSize { label.size() }

    override func draw(_ dirtyRect: NSRect) {
        let shape = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5),
                                 xRadius: bounds.height / 2 - 0.5, yRadius: bounds.height / 2 - 0.5)
        NSColor(srgbRed: 1, green: 0.8, blue: 0.1, alpha: 1).setFill()
        shape.fill()
        // Keeps the edge visible on bright content.
        NSColor(white: 0, alpha: 0.35).setStroke()
        shape.stroke()
        let size = textSize
        label.draw(at: NSPoint(x: bounds.midX - size.width / 2, y: bounds.midY - size.height / 2))
    }
}

private class TabButton: NSButton {
    static let teal = TabArtwork.teal
    var selected = false {
        didSet { needsDisplay = true }
    }
    /// Part of a wider cell that draws the background.
    var embedded = false {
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
        let idle = selected ? NSColor.systemBlue : TabArtwork.idle
        (idle.blended(withFraction: hoverAmount, of: Self.teal) ?? idle).setFill()
        shape.fill()
        NSColor.white.withAlphaComponent(0.22 + 0.34 * hoverAmount).setStroke()
        shape.stroke()
    }

    override func draw(_ dirtyRect: NSRect) {
        if !embedded {
            drawTab(hoverAmount: isHighlighted ? 1 : 0)
        } else if isHighlighted {
            drawKey(in: bounds.insetBy(dx: 3, dy: 3), color: Self.teal)
        }
        super.draw(dirtyRect)
    }
}

private func drawKey(in rect: NSRect, color: NSColor) {
    color.setFill()
    NSBezierPath(roundedRect: rect, xRadius: 7, yRadius: 7).fill()
}

/// A wider playback cell with a T3 key on the left. The stop button covers its right end.
private final class ThreadButton: TabButton {
    static let reach: CGFloat = 38
    private static let label = NSAttributedString(string: "T3", attributes: [
        .font: NSFont.systemFont(ofSize: 12, weight: .semibold),
        .foregroundColor: NSColor(srgbRed: 0.95, green: 0.96, blue: 0.97, alpha: 1)
    ])

    override func draw(_ dirtyRect: NSRect) {
        drawTab(hoverAmount: 0)
        let key = NSRect(x: 3, y: 3, width: Self.reach - 4, height: bounds.height - 6)
        drawKey(in: key, color: isHighlighted ? Self.teal.blended(withFraction: 0.25, of: .white) ?? Self.teal : Self.teal)
        let size = Self.label.size()
        Self.label.draw(at: NSPoint(x: key.midX - size.width / 2, y: key.midY - size.height / 2))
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
        Motion.running += 1
        NSAnimationContext.runAnimationGroup { context in
            context.duration = Motion.duration(0.12)
            animator().hoverAmount = inside ? 1 : 0
        } completionHandler: {
            Task { @MainActor in
                Motion.running -= 1
                completion?()
            }
        }
    }
}

/// The minimized tab: a translucent sliver that widens into a restore button.
private final class StripButton: HoverButton {
    static let idleWidth: CGFloat = 4
    static let hoverWidth: CGFloat = 14
    var color = TabArtwork.mint {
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
    var macOnly = false {
        didSet { needsDisplay = true }
    }
    var paused = false {
        didSet { needsDisplay = true }
    }

    override func draw(_ dirtyRect: NSRect) {
        drawTab(hoverAmount: hoverAmount)
        TabArtwork.drawWaveform(in: bounds, macOnly: macOnly, paused: paused,
                                hoverAmount: hoverAmount, highlighted: isHighlighted)
    }
}

/// Shared by the screen-edge tab and the window's status tile.
enum TabArtwork {
    static let mint = NSColor(srgbRed: 0.38, green: 0.95, blue: 0.87, alpha: 1)
    static let blue = NSColor(srgbRed: 0.32, green: 0.70, blue: 1, alpha: 1)
    static let teal = NSColor(srgbRed: 0.025, green: 0.36, blue: 0.38, alpha: 1)
    static let idle = NSColor(srgbRed: 0.05, green: 0.125, blue: 0.185, alpha: 0.94)

    private static func drawLaptop(around center: NSPoint, color: NSColor) {
        color.setStroke()
        let screen = NSRect(x: center.x - 8.4, y: center.y - 7.25, width: 16.8, height: 14.5)
        let frame = NSBezierPath(roundedRect: screen, xRadius: 2, yRadius: 2)
        frame.lineWidth = 1.5
        frame.stroke()

        let base = NSBezierPath()
        base.lineWidth = 1.9
        base.lineCapStyle = .round
        base.move(to: NSPoint(x: center.x - 9.8, y: screen.maxY))
        base.line(to: NSPoint(x: center.x + 9.8, y: screen.maxY))
        base.stroke()
    }

    static func drawWaveform(in bounds: NSRect, macOnly: Bool, paused: Bool,
                             hoverAmount: CGFloat = 0, highlighted: Bool = false, lightBackground: Bool = false) {
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        if macOnly {
            let center = NSPoint(x: bounds.midX, y: bounds.midY - 0.35)
            drawLaptop(around: center, color: lightBackground ? .systemBlue : blue)
            // Keep the waveform and slash inside the screen as the bars grow on hover.
            let transform = NSAffineTransform()
            transform.translateX(by: center.x, yBy: center.y)
            transform.scale(by: 0.72 - 0.07 * hoverAmount)
            transform.translateX(by: -bounds.midX, yBy: -bounds.midY)
            transform.concat()
        }
        let wave = NSBezierPath()
        wave.lineWidth = 1.5
        wave.lineCapStyle = .round
        for (index, height) in [3, 8, 12, 6, 3].enumerated() {
            let x = bounds.midX + CGFloat(index - 2) * 2.8
            let halfHeight = CGFloat(height) * (1 + 0.3 * hoverAmount) / 2
            wave.move(to: NSPoint(x: x, y: bounds.midY - halfHeight))
            wave.line(to: NSPoint(x: x, y: bounds.midY + halfHeight))
        }
        let listeningColor = lightBackground ? NSColor(srgbRed: 0.02, green: 0.47, blue: 0.43, alpha: 1) : mint
        (paused ? NSColor.systemOrange : highlighted ? .white : listeningColor).setStroke()
        wave.stroke()

        if paused {
            let slash = NSBezierPath()
            slash.lineWidth = 1.75
            slash.lineCapStyle = .round
            slash.move(to: NSPoint(x: bounds.midX - 7, y: bounds.midY - 7))
            slash.line(to: NSPoint(x: bounds.midX + 7, y: bounds.midY + 7))
            (lightBackground ? NSColor.black : .white).setStroke()
            slash.stroke()
        }
    }
}
