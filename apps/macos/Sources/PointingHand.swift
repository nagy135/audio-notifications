import AppKit
import SwiftUI

extension View {
    /// Show the pointing hand over an enabled control. Apply before `disabled`.
    func pointingHand() -> some View { modifier(PointingHand()) }
}

private struct PointingHand: ViewModifier {
    @Environment(\.isEnabled) private var enabled

    func body(content: Content) -> some View {
        content.overlay(HandArea(enabled: enabled).accessibilityHidden(true))
    }
}

private struct HandArea: NSViewRepresentable {
    let enabled: Bool
    func makeNSView(context: Context) -> HandView { HandView() }
    func updateNSView(_ view: HandView, context: Context) { view.enabled = enabled }
}

/// SwiftUI has no pointer style before macOS 15, and none for an inactive app. Clicks pass through.
final class HandView: NSView {
    var enabled = true {
        didSet {
            guard enabled != oldValue else { return }
            if !enabled { HandCursor.hide(for: self) }
            window?.invalidateCursorRects(for: self)
        }
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        // Only the floating drawer takes clicks while another app is active.
        let floating = window?.styleMask.contains(.nonactivatingPanel) == true
        addTrackingArea(NSTrackingArea(rect: .zero, options: [
            .mouseEnteredAndExited, .mouseMoved, .cursorUpdate, .inVisibleRect, floating ? .activeAlways : .activeInActiveApp
        ], owner: self))
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        if enabled { addCursorRect(visibleRect, cursor: .pointingHand) }
    }

    // A button can disappear under the pointer without a mouseExited.
    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        HandCursor.hide(for: self)
    }

    private func show() {
        // A sheet blocks the controls behind it.
        guard enabled, window?.attachedSheet == nil else { return }
        HandCursor.show(for: self)
    }

    override func mouseEntered(with event: NSEvent) { show() }
    override func mouseMoved(with event: NSEvent) { show() }
    override func cursorUpdate(with event: NSEvent) { show() }
    override func mouseExited(with event: NSEvent) { HandCursor.hide(for: self) }
}

/// Shared by the edge tab and every button, so leaving one can't clear the hand of the next.
@MainActor enum HandCursor {
    private static var owners = Set<NSResponder>()

    static func show(for owner: NSResponder) {
        if owners.isEmpty { setInBackground?(true) }
        owners.insert(owner)
        NSCursor.pointingHand.set()
    }

    static func hide(for owner: NSResponder) {
        guard owners.remove(owner) != nil, owners.isEmpty else { return }
        if NSCursor.current == .pointingHand { NSCursor.arrow.set() }
        setInBackground?(false)
    }

    /// A window that closes under the pointer sends no mouseExited.
    static func hide(in window: NSWindow) {
        for owner in owners where (owner as? NSView)?.window === window { hide(for: owner) }
    }

    // AppKit only sets the inactive app's local cursor. Resolve this private
    // WindowServer option at runtime so a missing symbol leaves normal AppKit
    // behavior intact. It affects only this process's connection.
    private typealias MainConnection = @convention(c) () -> Int32
    private typealias SetProperty = @convention(c) (Int32, Int32, CFString, CFBoolean) -> Int32

    private static let setInBackground: ((Bool) -> Void)? = {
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
