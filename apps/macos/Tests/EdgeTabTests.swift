import AppKit

// Run in a Mac login session. This uses a blank test window and no pairing.
@main struct EdgeTabTests {
    @MainActor static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        app.finishLaunching()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 140, height: 70),
                              styleMask: [.titled, .miniaturizable], backing: .buffered, defer: false)
        window.title = "Edge tab test"
        let tab = EdgeTab(window: window)
        let button = tab.contentView!.subviews.first as! NSButton
        func wait(_ seconds: TimeInterval) {
            RunLoop.main.run(until: Date().addingTimeInterval(seconds))
        }

        tab.setShown(true)
        wait(0.35)
        precondition(tab.isVisible && !tab.ignoresMouseEvents)
        precondition(tab.frame.size == NSSize(width: 22, height: 36))
        precondition(tab.frame.maxX == NSScreen.screens.first!.visibleFrame.maxX)
        precondition(button.frame.minX == 0 && button.acceptsFirstMouse(for: nil))
        precondition(tab.acceptsMouseMovedEvents && !tab.isKeyWindow)
        precondition(button.trackingAreas.contains {
            $0.options.contains([.cursorUpdate, .activeAlways, .inVisibleRect, .mouseEnteredAndExited, .mouseMoved])
        })

        func image() -> Data {
            let bitmap = button.bitmapImageRepForCachingDisplay(in: button.bounds)!
            button.cacheDisplay(in: button.bounds, to: bitmap)
            return bitmap.tiffRepresentation!
        }
        func crossing(_ type: NSEvent.EventType) -> NSEvent {
            NSEvent.enterExitEvent(with: type, location: .zero, modifierFlags: [], timestamp: 0,
                                   windowNumber: tab.windowNumber, context: nil, eventNumber: 0,
                                   trackingNumber: 0, userData: nil)!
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
        let enter = crossing(.mouseEntered)
        let exit = crossing(.mouseExited)
        button.mouseExited(with: exit)
        wait(0.2)
        let idle = image()
        button.mouseEntered(with: enter)
        // Check immediately, before real pointer movement in the foreground
        // application can supersede this test's synthetic mouse entry.
        precondition(!app.isActive && NSCursor.current == .pointingHand)
        precondition(systemShowsHand(), "The inactive app did not change the visible cursor")
        wait(0.2)
        precondition(image() != idle && !tab.isKeyWindow)
        button.mouseExited(with: exit)
        precondition(NSCursor.current != .pointingHand)
        wait(0.2)
        precondition(image() == idle)
        button.mouseEntered(with: enter)

        tab.setShown(false)
        precondition(NSCursor.current != .pointingHand)
        wait(0.04)
        tab.setShown(true)
        wait(0.35)
        precondition(tab.isVisible && !tab.ignoresMouseEvents && button.frame.minX == 0)
        button.performClick(nil)
        wait(0.35)
        precondition(window.isVisible && !tab.isVisible && tab.ignoresMouseEvents)
        precondition(button.frame.minX == tab.frame.width)
        window.orderOut(nil)
        print("PASS: tab geometry, hover appearance, system hand cursor while inactive, rapid reversal and click to show listener")
    }
}
