import AppKit

/// The few checks that need a visible tab: its place on the real display and the system cursor.
enum ScreenTests {
    @MainActor static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        app.finishLaunching()
        let suite = "screen-tests-" + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let device = UUID().uuidString
        _ = EdgeTabTests.seedPlayouts(device: device, directory: directory)
        let listener = Listener(credentials: Credentials(url: "http://127.0.0.1:1", deviceId: device, token: "test"),
                                output: FakeSpeech(), receiptDirectory: directory, defaults: defaults,
                                isMicrophoneInUse: { false })
        let tab = EdgeTab(window: NSWindow(), listener: listener, defaults: defaults)
        tab.setShown(true)
        EdgeTabTests.settle()
        precondition(tab.frame.maxX == NSScreen.screens.first!.visibleFrame.maxX)
        precondition(tab.isVisible && tab.frame.size == NSSize(width: 28, height: 36) && !app.isActive)
        precondition(EdgeTabTests.drawnWidth(tab, fromTop: 18) > 24)
        let shown = CGWindowListCopyWindowInfo(.optionOnScreenOnly, kCGNullWindowID) as! [[String: Any]]
        precondition(shown.contains { $0[kCGWindowNumber as String] as? Int == tab.windowNumber })

        // NSCursor.current is process-local. Check the cursor WindowServer displays while a
        // different application owns keyboard focus. Moving the real pointer sets another cursor.
        func hand() -> Bool {
            guard let visible = NSCursor.currentSystem else {
                fatalError("Cannot inspect the system cursor in this login session")
            }
            return visible.hotSpot == NSCursor.pointingHand.hotSpot && visible.image.size == NSCursor.pointingHand.image.size
        }
        func crossing(_ type: NSEvent.EventType) -> NSEvent {
            NSEvent.enterExitEvent(with: type, location: NSPoint(x: 14, y: 18), modifierFlags: [], timestamp: 0,
                                   windowNumber: tab.windowNumber, context: nil, eventNumber: 0, trackingNumber: 0, userData: nil)!
        }
        func checkHand(_ name: String, _ view: NSResponder) {
            for _ in 0..<20 {
                view.mouseExited(with: crossing(.mouseExited))
                view.mouseEntered(with: crossing(.mouseEntered))
                if hand() { return }
                RunLoop.main.run(until: Date().addingTimeInterval(0.05))
            }
            fatalError("The inactive app did not change the visible cursor: \(name)")
        }
        checkHand("tab", tab)
        EdgeTabTests.settle()
        func button(_ label: String, in view: NSView) -> NSButton? {
            if let button = view as? NSButton, button.toolTip == label { return button }
            return view.subviews.lazy.compactMap { button(label, in: $0) }.first
        }
        button("Recent playouts", in: tab.contentView!)!.performClick(nil)
        EdgeTabTests.settle()
        tab.mouseExited(with: crossing(.mouseExited))
        let drawer = app.windows.first { $0 is PlayoutDrawer }!
        let areas = EdgeTabTests.hands(in: drawer.contentView!)
        precondition(drawer.isVisible && areas.count == 8)
        for area in areas {
            checkHand("drawer button", area)
            area.mouseExited(with: crossing(.mouseExited))
        }
        precondition(!app.isActive)
        tab.setShown(false)
        EdgeTabTests.settle()
        precondition(!tab.isVisible)
        print("PASS: tab at the edge of the real display, and system hand cursor while inactive")
    }
}
