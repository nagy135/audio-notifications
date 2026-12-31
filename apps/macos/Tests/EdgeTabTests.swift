import AppKit
import SwiftUI

// Run in a Mac login session. This uses a test window and no real pairing.
@main struct EdgeTabTests {
    /// Save six spoken messages and a silent copy. Returns the IDs the drawer should list.
    @MainActor static func seedPlayouts(device: String, directory: URL) -> [String] {
        let history = try! HistoryStore(directory: directory.appendingPathComponent("History-\(device)"))
        let receipts = try! ReceiptStore(deviceId: device, directory: directory)
        let rows = [("old", "Search index", "The oldest message."),
                    ("a", "Search index", "The rebuild finished in four minutes and search returns the new articles."),
                    ("b", "Release notes", "The draft is ready. Two entries need your decision before I can publish it."),
                    ("c", "Checkout tests", "I found the failing test and I'm checking whether the banner was removed on purpose."),
                    ("silent", "Other", "Played on the phone."),
                    ("d", "Image upload", "Uploads over ten megabytes work again."),
                    ("e", "Checkout tests", "All 48 tests pass now. The flaky one was waiting for a banner that no longer exists, so I removed that step.")]
        for (index, (id, thread, text)) in rows.enumerated() {
            let message = IncomingMessage(type: "message", id: id, text: text, expiresAt: 0, threadId: id == "d" ? "uploads" : thread,
                                          threadTitle: thread, environmentId: ["c", "d"].contains(id) ? "mac" : nil)
            _ = try! history.insert(HistoryMessage(message, at: Date().addingTimeInterval(Double(index - 7) * 900)))
            if id != "silent" { try! receipts.save(Receipt(id: id, status: "spoken", error: nil)) }
        }
        return ["e", "d", "c", "b", "a"]
    }

    @MainActor static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        app.finishLaunching()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 140, height: 70),
                              styleMask: [.titled, .miniaturizable], backing: .buffered, defer: false)
        window.title = "Edge tab test"
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let suite = "edge-tests-" + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let speech = FakeSpeech()
        speech.hold = true
        let listener = Listener(output: speech, receiptDirectory: directory, defaults: defaults,
                                isMicrophoneInUse: { false })
        var threadURL: URL?
        var opened = [URL]()
        let tab = EdgeTab(window: window, listener: listener, defaults: defaults,
                          playingThread: { threadURL }, openURL: { opened.append($0) })
        func find(_ label: String, in view: NSView) -> NSButton? {
            if let button = view as? NSButton, button.toolTip == label { return button }
            return view.subviews.lazy.compactMap { find(label, in: $0) }.first
        }
        let button = find("Show Audio Notifications", in: tab.contentView!)!
        let skip = find("Skip current and queued notifications (⌥⇧⌘M)", in: tab.contentView!)!
        let minimizer = find("Minimize tab", in: tab.contentView!)!
        let strip = find("Restore tab", in: tab.contentView!)!
        /// The waveform's left edge within the panel.
        var offset: CGFloat { button.convert(button.bounds, to: nil).minX }
        /// A point on the waveform's column, whichever way the panel has grown.
        func column(_ y: CGFloat) -> NSPoint { NSPoint(x: tab.frame.width - 14, y: y) }
        func wait(_ seconds: TimeInterval) {
            RunLoop.main.run(until: Date().addingTimeInterval(seconds))
        }

        tab.setShown(true)
        wait(0.35)
        precondition(tab.isVisible && !tab.ignoresMouseEvents)
        precondition(tab.frame.size == NSSize(width: 28, height: 36))
        precondition(tab.frame.maxX == NSScreen.screens.first!.visibleFrame.maxX)
        precondition(offset == 0 && button.acceptsFirstMouse(for: nil))
        precondition(tab.acceptsMouseMovedEvents && !tab.isKeyWindow)
        precondition(tab.contentView!.trackingAreas.contains {
            $0.options.contains([.cursorUpdate, .activeAlways, .inVisibleRect, .mouseEnteredAndExited, .mouseMoved])
        })

        func image(of button: NSButton = button) -> Data {
            let bitmap = button.bitmapImageRepForCachingDisplay(in: button.bounds)!
            button.cacheDisplay(in: button.bounds, to: bitmap)
            return bitmap.tiffRepresentation!
        }
        func crossing(_ type: NSEvent.EventType, at point: NSPoint) -> NSEvent {
            NSEvent.enterExitEvent(with: type, location: point, modifierFlags: [], timestamp: 0,
                                   windowNumber: tab.windowNumber, context: nil, eventNumber: 0,
                                   trackingNumber: 0, userData: nil)!
        }
        func move(to point: NSPoint) {
            tab.mouseMoved(with: NSEvent.mouseEvent(with: .mouseMoved, location: point, modifierFlags: [],
                timestamp: 0, windowNumber: tab.windowNumber, context: nil, eventNumber: 0, clickCount: 0, pressure: 0)!)
        }
        // NSCursor.current is process-local. Check the cursor WindowServer displays
        // while a different application owns keyboard focus.
        func systemShowsHand() -> Bool {
            guard let visible = NSCursor.currentSystem else {
                fatalError("Cannot inspect the system cursor in this login session")
            }
            let hand = NSCursor.pointingHand
            return visible.hotSpot == hand.hotSpot && visible.image.size == hand.image.size
        }
        var enter: NSEvent { crossing(.mouseEntered, at: column(tab.frame.height - 18)) }
        let exit = crossing(.mouseExited, at: NSPoint(x: -1, y: 15))
        let collapsed = tab.frame
        tab.mouseEntered(with: enter)
        wait(0.2)
        precondition(tab.frame == collapsed, "Unpaired tab should only open the app")
        tab.mouseExited(with: exit)
        let device = UUID().uuidString
        let spoken = seedPlayouts(device: device, directory: directory)
        try! listener.configure(Credentials(url: "http://127.0.0.1:1", deviceId: device, token: "test"))
        precondition(listener.playouts.map(\.id) == spoken)
        listener.start()
        wait(0.2)
        // Read what WindowServer shows. View geometry and layers can claim that a button is
        // visible after AppKit has stopped drawing it. Capturing our own window needs no permission.
        typealias Capture = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
        let capture = unsafeBitCast(dlsym(dlopen(nil, RTLD_LAZY), "CGWindowListCreateImage")!, to: Capture.self)
        /// Width in points of the opaque part of one row of the panel.
        func drawnWidth(fromTop y: CGFloat) -> CGFloat {
            let row = CGRect(x: tab.frame.minX, y: NSScreen.screens.first!.frame.maxY - tab.frame.maxY + y,
                             width: tab.frame.width, height: 1)
            guard let shot = capture(row, 8, UInt32(tab.windowNumber), 0)?.takeRetainedValue() else { return 0 }
            let bitmap = NSBitmapImageRep(cgImage: shot)
            let opaque = (0..<bitmap.pixelsWide).filter { bitmap.colorAt(x: $0, y: 0)!.alphaComponent > 0.8 }.count
            return CGFloat(opaque) * tab.frame.width / CGFloat(bitmap.pixelsWide)
        }
        let idle = image()
        listener.macOnly = false
        let normal = image()
        listener.stop()
        let paused = image()
        listener.macOnly = true
        let pausedMacOnly = image()
        precondition(Set([normal, idle, paused, pausedMacOnly]).count == 4,
                     "The collapsed waveform must distinguish listening and routing independently")
        listener.start()
        precondition(image() == idle)
        tab.mouseEntered(with: enter)
        // Check immediately, before real pointer movement in the foreground
        // application can supersede this test's synthetic mouse entry.
        precondition(!app.isActive && NSCursor.current == .pointingHand)
        precondition(systemShowsHand(), "The inactive app did not change the visible cursor")
        wait(0.2)
        precondition(image() != idle && !tab.isKeyWindow)
        precondition(tab.frame.maxY == collapsed.maxY + 20 && tab.frame.height > collapsed.height)
        let clip = tab.contentView!
        precondition(clip.hitTest(column(78)) === button)
        precondition(tab.frame.maxX == collapsed.maxX && tab.frame.size == NSSize(width: 50, height: 116))
        precondition(clip.hitTest(NSPoint(x: 11, y: 78)) === minimizer && minimizer.acceptsFirstMouse(for: nil))
        let speaker = clip.hitTest(column(45)) as! NSButton
        precondition(speaker !== button && speaker.acceptsFirstMouse(for: nil))
        let laptop = clip.hitTest(column(15)) as! NSButton
        precondition(laptop !== speaker && laptop.image != nil && laptop.acceptsFirstMouse(for: nil))
        precondition(listener.macOnly && laptop.toolTip == "Turn off Mac only")
        let laptopIcon = laptop.image
        let selectedLaptop = image(of: laptop)
        let framedWaveform = image()
        laptop.performClick(nil)
        precondition(image() != framedWaveform)
        precondition(laptop.image === laptopIcon && image(of: laptop) != selectedLaptop)
        precondition(!listener.macOnly && laptop.toolTip == "Turn on Mac only")
        precondition(!Listener(defaults: defaults).macOnly && !app.isActive && !tab.isKeyWindow)
        listener.macOnly = true
        precondition(laptop.toolTip == "Turn off Mac only")
        let expanded = tab.frame
        let outsideWaveform = NSPoint(x: -1, y: 78)
        tab.mouseExited(with: crossing(.mouseExited, at: outsideWaveform))
        move(to: outsideWaveform)
        if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            wait(0.03)
            precondition(drawnWidth(fromTop: 65) > 20, "The buttons must slide back behind the waveform")
        }
        wait(0.25)
        precondition(tab.frame == collapsed, "Leaving the waveform must close the drawer")
        tab.mouseEntered(with: enter)
        wait(0.2)
        move(to: column(15))
        wait(0.2)
        precondition(tab.frame == expanded, "Moving down to the speaker must keep the drawer open")
        move(to: NSPoint(x: 11, y: 78))
        wait(0.2)
        precondition(tab.frame == expanded, "Moving left to the minimize button must keep the drawer open")
        move(to: NSPoint(x: 11, y: 30))
        wait(0.25)
        precondition(tab.frame == collapsed, "The empty corner beside the speaker must close the drawer")
        tab.mouseEntered(with: enter)
        wait(0.2)
        precondition(speaker.toolTip == "Pause listening" && speaker.image != nil)
        let pauseIcon = speaker.image
        let unselectedSpeaker = image(of: speaker)
        let listeningWaveform = image()
        speaker.performClick(nil)
        precondition(!listener.listening && speaker.toolTip == "Resume listening" && speaker.image != nil)
        precondition(image() != listeningWaveform)
        precondition(speaker.image === pauseIcon && image(of: speaker) != unselectedSpeaker)
        precondition(!app.isActive && !window.isVisible && !tab.isKeyWindow)
        speaker.performClick(nil)
        precondition(listener.listening && speaker.toolTip == "Pause listening")
        precondition(image() == listeningWaveform && image(of: speaker) == unselectedSpeaker)
        listener.stop()
        precondition(speaker.toolTip == "Resume listening")
        listener.start()
        precondition(speaker.toolTip == "Pause listening")
        tab.mouseExited(with: exit)
        wait(0.04)
        tab.mouseEntered(with: crossing(.mouseEntered, at: column(106)))
        precondition(NSCursor.current != .pointingHand, "The history button must not reopen the drawer while sliding away")
        tab.mouseEntered(with: crossing(.mouseEntered, at: column(78)))
        wait(0.25)
        precondition(clip.hitTest(column(45)) === speaker)
        tab.mouseExited(with: exit)
        move(to: exit.locationInWindow)
        // Re-entering from the side during collapse must not reopen the speaker.
        tab.mouseEntered(with: crossing(.mouseEntered, at: column(15)))
        precondition(NSCursor.current != .pointingHand)
        wait(0.2)
        precondition(image() == idle && tab.frame == collapsed)
        tab.mouseEntered(with: enter)

        tab.setShown(false)
        precondition(NSCursor.current != .pointingHand)
        wait(0.04)
        tab.setShown(true)
        wait(0.35)
        precondition(tab.isVisible && !tab.ignoresMouseEvents && offset == 0 && tab.frame == collapsed)

        // Playback grows upward without requiring hover or moving any existing button.
        let record = HistoryMessage(IncomingMessage(type: "message", id: "test", text: "Test", expiresAt: 0,
                                                    threadId: nil, threadTitle: nil))
        precondition(skip.isHiddenOrHasHiddenAncestor)
        listener.replay(record)
        wait(0.3)
        let playing = tab.frame
        precondition(playing == NSRect(x: collapsed.minX, y: collapsed.minY, width: 28, height: 66))
        precondition(drawnWidth(fromTop: 15) > 24 && clip.hitTest(column(51)) === skip)
        precondition(skip.image != nil && skip.acceptsFirstMouse(for: nil) && clip.hitTest(column(18)) === button)
        tab.mouseEntered(with: enter)
        wait(0.2)
        precondition(tab.frame.height == 146 && tab.frame.minY == expanded.minY)
        precondition(clip.hitTest(column(111)) === skip && clip.hitTest(column(78)) === button)
        precondition(clip.hitTest(column(45)) === speaker && clip.hitTest(column(15)) === laptop)
        move(to: NSPoint(x: 11, y: 111))
        wait(0.25)
        precondition(tab.frame == playing, "The empty corner beside skip must close the hover drawer")
        speech.pause()
        precondition(tab.frame == collapsed && skip.isHiddenOrHasHiddenAncestor)
        speech.resume()
        wait(0.2)
        precondition(tab.frame == playing)
        tab.setMinimized(true)
        precondition(tab.frame.size == NSSize(width: 4, height: 36) && tab.frame.maxY == collapsed.maxY)
        tab.setMinimized(false)
        precondition(tab.frame == playing)
        tab.setShown(false)
        wait(0.25)
        tab.setShown(true)
        wait(0.3)
        precondition(tab.frame == playing)
        tab.mouseEntered(with: enter)
        wait(0.2)
        skip.performClick(nil)
        wait(0.2)
        precondition(listener.replayID == nil && speech.pending == nil && listener.listening && listener.macOnly)
        precondition(defaults.double(forKey: "skipThrough-" + listener.credentials!.deviceId) > 0)
        precondition(!app.isActive && !window.isVisible && !tab.isKeyWindow && skip.isHiddenOrHasHiddenAncestor)
        tab.mouseExited(with: exit)
        wait(0.25)
        precondition(tab.frame == collapsed)
        tab.mouseEntered(with: enter)
        wait(0.2)
        listener.replay(record)
        wait(0.25)
        precondition(tab.frame.height == 146 && clip.hitTest(column(45)) === speaker)
        speech.release()
        wait(0.2)
        precondition(tab.frame == expanded && listener.replayID == nil)
        tab.mouseExited(with: exit)
        wait(0.25)
        precondition(tab.frame == collapsed)
        print("PASS: playback-only skip button, upward expansion, pause, restore, completion and skip without focus")

        // A message from a T3 thread widens the playback cell to the left, never the row below it.
        let thread = find("Open thread in T3 Code", in: tab.contentView!)!
        precondition(thread.isHiddenOrHasHiddenAncestor)
        threadURL = URL(string: "t3code://threads/mac/one")
        listener.replay(record)
        wait(0.3)
        let linked = tab.frame
        precondition(linked == NSRect(x: collapsed.maxX - 66, y: collapsed.minY, width: 66, height: 66))
        precondition(drawnWidth(fromTop: 15) > 62 && (24...30).contains(drawnWidth(fromTop: 48)))
        precondition(clip.hitTest(NSPoint(x: 20, y: 51)) === thread && thread.acceptsFirstMouse(for: nil))
        precondition(clip.hitTest(column(51)) === skip && clip.hitTest(column(18)) === button && offset == 38)
        if let path = ProcessInfo.processInfo.environment["EDGE_TAB_SHOT"] {
            let view = tab.contentView!
            let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds)!
            view.cacheDisplay(in: view.bounds, to: bitmap)
            try! bitmap.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: path))
        }
        move(to: NSPoint(x: 20, y: 18))
        wait(0.2)
        precondition(tab.frame == linked, "The empty corner under the T3 key must not open the drawer")
        tab.mouseEntered(with: crossing(.mouseEntered, at: NSPoint(x: 20, y: 51)))
        wait(0.2)
        precondition(tab.frame.size == NSSize(width: 66, height: 146) && tab.frame.maxX == linked.maxX)
        precondition(clip.hitTest(NSPoint(x: 27, y: 78)) === minimizer && clip.hitTest(column(45)) === speaker)
        precondition(clip.hitTest(NSPoint(x: 20, y: 111)) === thread && clip.hitTest(column(111)) === skip)
        thread.performClick(nil)
        precondition(opened == [threadURL!] && listener.replayID != nil && !app.isActive && !tab.isKeyWindow)
        tab.setMinimized(true)
        precondition(tab.frame.size == NSSize(width: 4, height: 36) && tab.frame.maxX == linked.maxX)
        strip.performClick(nil)
        wait(0.35)
        precondition(tab.frame == linked && !tab.minimized)
        speech.release()
        wait(0.25)
        precondition(tab.frame == collapsed && offset == 0 && thread.isHiddenOrHasHiddenAncestor)
        thread.performClick(nil)
        precondition(opened.count == 1, "The key must not respond after playback")
        threadURL = nil
        listener.replay(record)
        wait(0.3)
        precondition(tab.frame == playing && thread.isHidden, "A message without a thread keeps the plain stop button")
        speech.release()
        wait(0.25)
        precondition(tab.frame == collapsed)
        print("PASS: T3 key geometry, hover, thread link, minimize while playing and plain fallback")

        // The history button opens a drawer that pushes the tab away from the screen edge.
        let history = find("Recent playouts", in: tab.contentView!)!
        let drawer = app.windows.first { $0 is PlayoutDrawer }!
        let edge = collapsed.maxX
        history.performClick(nil)
        precondition(history.isHiddenOrHasHiddenAncestor && !tab.historyOpen, "A covered history button must not respond")
        tab.mouseEntered(with: enter)
        wait(0.2)
        precondition(clip.hitTest(column(106)) === history && history.acceptsFirstMouse(for: nil))
        precondition(drawnWidth(fromTop: 10) > 24)
        move(to: column(106))
        precondition(tab.frame == expanded, "Moving up to the history button must keep the drawer open")
        let clock = image(of: history)
        history.performClick(nil)
        precondition(tab.historyOpen && history.toolTip == "Close recent playouts" && image(of: history) != clock)
        if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            wait(0.08)
            precondition(drawer.isVisible && (1..<300).contains(drawer.frame.width))
            precondition(tab.frame.maxX == drawer.frame.minX && drawer.frame.maxX == edge, "The tab must stay attached to the drawer")
        }
        wait(0.4)
        tab.mouseExited(with: exit)
        wait(0.25)
        precondition(drawer.frame.size == NSSize(width: 300, height: 330) && drawer.frame.maxX == edge)
        precondition(tab.frame == NSRect(x: collapsed.minX - 300, y: collapsed.minY, width: 28, height: 56),
                     "The close button must stay above the waveform without hover")
        precondition(clip.hitTest(column(46)) === history && clip.hitTest(column(18)) === button)
        precondition(drawnWidth(fromTop: 10) > 24 && !app.isActive && !tab.isKeyWindow && !drawer.isKeyWindow)
        precondition(drawer.frame.maxY > tab.frame.maxY + 30 && drawer.frame.minY < tab.frame.minY - 60)
        listener.replay(listener.playouts[0])
        wait(0.3)
        precondition(tab.frame.size == NSSize(width: 28, height: 86) && tab.frame.maxX == drawer.frame.minX)
        precondition(clip.hitTest(column(76)) === history && clip.hitTest(column(51)) === skip)
        if let path = ProcessInfo.processInfo.environment["HISTORY_SHOT"] {
            for (panel, name) in [(tab as NSWindow, "tab"), (drawer, "drawer")] {
                let shot = capture(.null, 8, UInt32(panel.windowNumber), 1)!.takeRetainedValue()
                try! NSBitmapImageRep(cgImage: shot).representation(using: .png, properties: [:])!
                    .write(to: URL(fileURLWithPath: path + "-" + name + ".png"))
            }
        }
        speech.release()
        wait(0.25)
        precondition(tab.frame.height == 56 && listener.playouts.map(\.id) == spoken, "Replay must not change the list")
        // The first click on a row's play button must work while another app is active.
        func click(_ point: NSPoint) {
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                drawer.sendEvent(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: drawer.windowNumber, context: nil,
                    eventNumber: 0, clickCount: 1, pressure: 1)!)
                wait(0.05)
            }
        }
        let target = drawer.contentView!.hitTest(NSPoint(x: 277, y: 231))!
        precondition(target.acceptsFirstMouse(for: nil))
        click(NSPoint(x: 277, y: 231))
        wait(0.2)
        precondition(listener.replayID == "d" && !app.isActive && !drawer.isKeyWindow)
        click(NSPoint(x: 277, y: 231))
        wait(0.2)
        precondition(listener.replayID == nil)
        // The T3 key sits left of the play button on rows with a known T3 thread.
        opened = []
        click(NSPoint(x: 241, y: 231))
        click(NSPoint(x: 241, y: 297))
        click(NSPoint(x: 241, y: 99))
        precondition(opened.map(\.absoluteString) == ["t3code://threads/mac/uploads", "t3code://threads/mac/Checkout%20tests"],
                     "Older and newer messages share their thread's link, others have none")
        precondition(listener.replayID == nil && tab.historyOpen && !app.isActive && !drawer.isKeyWindow)
        // Every drawer button shows the hand while another app is active, even next to the tab.
        func hands(in view: NSView) -> [HandView] {
            (view as? HandView).map { [$0] } ?? view.subviews.flatMap(hands)
        }
        let areas = hands(in: drawer.contentView!)
        precondition(areas.count == 8, "Five play buttons and three T3 keys")
        for area in areas {
            area.mouseEntered(with: enter)
            precondition(NSCursor.current == .pointingHand && systemShowsHand())
            area.mouseExited(with: exit)
            precondition(NSCursor.current != .pointingHand)
        }
        tab.mouseEntered(with: enter)
        areas[0].mouseEntered(with: enter)
        tab.mouseExited(with: exit)
        precondition(NSCursor.current == .pointingHand, "Leaving the tab must not clear the drawer's hand")
        areas[0].enabled = false
        precondition(NSCursor.current != .pointingHand)
        areas[0].mouseMoved(with: enter)
        precondition(NSCursor.current != .pointingHand, "Disabled buttons keep the arrow")
        areas[0].enabled = true
        wait(0.25)
        history.performClick(nil)
        wait(0.4)
        precondition(!drawer.isVisible && tab.frame == collapsed && history.toolTip == "Recent playouts" && image(of: history) == clock)
        func openHistory() {
            tab.mouseEntered(with: enter)
            wait(0.2)
            history.performClick(nil)
            wait(0.4)
            precondition(drawer.isVisible && tab.historyOpen)
        }
        openHistory()
        tab.setShown(false)
        wait(0.4)
        precondition(!drawer.isVisible && !tab.isVisible && !tab.historyOpen)
        tab.setShown(true)
        wait(0.35)
        precondition(tab.frame == collapsed)
        openHistory()
        tab.setMinimized(true)
        precondition(!drawer.isVisible && tab.frame.size == NSSize(width: 4, height: 36) && tab.frame.maxX == edge)
        tab.setMinimized(false)
        precondition(tab.frame == collapsed)
        openHistory()
        tab.mouseExited(with: exit)
        wait(0.2)
        tab.mouseEntered(with: crossing(.mouseEntered, at: column(18)))
        wait(0.2)
        minimizer.performClick(nil)
        wait(0.8)
        precondition(!drawer.isVisible && tab.frame.size == NSSize(width: 4, height: 36) && tab.frame.maxX == edge)
        strip.performClick(nil)
        wait(0.35)
        precondition(tab.frame == collapsed && !tab.historyOpen)
        print("PASS: playout drawer slide, close button, replay without focus, app switch and minimize")

        // Minimize to a strip that takes only its own four points from the app below.
        minimizer.performClick(nil)
        precondition(strip.isHidden, "A covered minimize button must not respond")
        tab.mouseEntered(with: enter)
        wait(0.2)
        minimizer.performClick(nil)
        precondition(tab.ignoresMouseEvents && NSCursor.current != .pointingHand)
        let animated = !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        if animated {
            wait(0.12)
            precondition(tab.frame == expanded && !button.isHiddenOrHasHiddenAncestor)
            precondition(drawnWidth(fromTop: 38) > 26 && drawnWidth(fromTop: 101) > 10,
                         "The whole tab, not just its corner, must slide away")
        }
        wait(0.6)
        let sliver = tab.frame
        precondition(sliver.size == NSSize(width: 4, height: 36))
        precondition(sliver.maxX == collapsed.maxX && sliver.maxY == collapsed.maxY)
        precondition(!strip.isHidden && button.isHiddenOrHasHiddenAncestor && !tab.hasShadow && !tab.ignoresMouseEvents)
        precondition(clip.hitTest(NSPoint(x: 2, y: 18)) === strip && strip.acceptsFirstMouse(for: nil))
        precondition(listener.listening && !app.isActive && !tab.isKeyWindow)
        listener.macOnly = false
        let mintStrip = image(of: strip)
        listener.macOnly = true
        let blueStrip = image(of: strip)
        listener.stop()
        let orangeStrip = image(of: strip)
        precondition(Set([mintStrip, blueStrip, orangeStrip]).count == 3, "The strip must show the listening state")
        listener.start()
        precondition(image(of: strip) == blueStrip)
        tab.mouseEntered(with: crossing(.mouseEntered, at: NSPoint(x: 2, y: 18)))
        precondition(NSCursor.current == .pointingHand)
        wait(0.25)
        precondition(tab.frame.size == NSSize(width: 14, height: 36) && tab.frame.maxX == collapsed.maxX)
        precondition(image(of: strip) != blueStrip)
        tab.mouseExited(with: exit)
        wait(0.25)
        precondition(tab.frame == sliver && image(of: strip) == blueStrip && NSCursor.current != .pointingHand)
        tab.setShown(false)
        precondition(!tab.isVisible && tab.ignoresMouseEvents)
        tab.setShown(true)
        precondition(tab.isVisible && !tab.ignoresMouseEvents && tab.frame == sliver, "Switching apps must keep the tab minimized")
        let relaunched = EdgeTab(window: window, listener: listener, defaults: defaults)
        relaunched.setShown(true)
        precondition(relaunched.frame == sliver, "Relaunching must keep the tab minimized")
        relaunched.setShown(false)
        tab.mouseEntered(with: crossing(.mouseEntered, at: NSPoint(x: 2, y: 18)))
        wait(0.2)
        strip.performClick(nil)
        if animated {
            wait(0.08)
            precondition((6..<28).contains(drawnWidth(fromTop: 18)), "Restoring must slide the waveform back out")
        }
        wait(0.35)
        precondition(tab.frame == collapsed && offset == 0 && button.frame.size == collapsed.size && strip.isHidden)
        precondition(tab.hasShadow && !button.isHiddenOrHasHiddenAncestor && image() == idle)
        precondition(!defaults.bool(forKey: "edgeTabMinimized") && !window.isVisible && !app.isActive)
        tab.mouseEntered(with: enter)
        wait(0.2)
        precondition(tab.frame == expanded && clip.hitTest(column(45)) === speaker)
        // Losing the tab halfway through the slide must still end minimized.
        minimizer.performClick(nil)
        wait(0.04)
        tab.setShown(false)
        wait(0.4)
        precondition(!tab.isVisible && !strip.isHidden)
        tab.setShown(true)
        precondition(tab.frame == sliver && !tab.ignoresMouseEvents)
        strip.performClick(nil)
        wait(0.35)
        precondition(tab.frame == collapsed && offset == 0)
        tab.setMinimized(true)
        precondition(tab.frame == sliver && !strip.isHidden && tab.minimized)
        tab.setMinimized(false)
        precondition(tab.frame == collapsed && !button.isHiddenOrHasHiddenAncestor && !tab.minimized)
        button.performClick(nil)
        wait(0.35)
        precondition(window.isVisible && !tab.isVisible && tab.ignoresMouseEvents)
        precondition(button.isHiddenOrHasHiddenAncestor)
        tab.setMinimized(true)
        precondition(tab.minimized && !tab.isVisible)
        tab.setMinimized(false)
        precondition(!tab.minimized && !tab.isVisible)
        // Exercise the same listener through the window's labeled SwiftUI controls.
        let controls = NSHostingView(rootView: ListenerControls(listener: listener))
        window.contentView = controls
        wait(0.2)
        func tile(_ label: String) -> AnyObject? {
            controls.accessibilityChildren()?.first {
                ($0 as AnyObject).accessibilityLabel?() == label
            } as AnyObject?
        }
        func press(_ label: String) {
            precondition(tile(label)?.accessibilityPerformPress?() == true, "Missing button: \(label)")
            wait(0.2)
        }
        let skipLabel = "Skip current and queued notifications"
        precondition(tile("Status") != nil && tile(skipLabel) == nil)
        press("Pause listening")
        precondition(!listener.listening && speaker.toolTip == "Resume listening")
        press("Resume listening")
        precondition(listener.listening)
        press("Mac only")
        precondition(!listener.macOnly && laptop.toolTip == "Turn on Mac only")
        listener.replay(record)
        wait(0.25)
        precondition(tile(skipLabel) != nil)
        speech.pause()
        wait(0.2)
        precondition(tile(skipLabel) == nil)
        speech.resume()
        wait(0.2)
        press(skipLabel)
        precondition(listener.replayID == nil && tile(skipLabel) == nil && listener.listening && !listener.macOnly)
        print("PASS: window status, pause/resume, Mac only and playback-only skip")
        listener.stop()
        window.orderOut(nil)
        print("PASS: tab geometry, hover drawer, pause/resume without focus, system hand cursor while inactive, rapid reversal, minimize and restore, and click to show listener")
    }
}
