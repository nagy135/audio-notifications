import AppKit
import SwiftUI

/// Slides out of the screen edge next to the tab and lists the last messages spoken on this Mac.
@MainActor final class PlayoutDrawer: NSPanel {
    static let size = NSSize(width: 300, height: CGFloat(Listener.playoutLimit) * PlayoutList.rowHeight)

    init(listener: Listener, openURL: @escaping (URL) -> Void) {
        super.init(contentRect: NSRect(origin: .zero, size: Self.size), styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: false)
        title = "Recent playouts"
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        level = .floating
        hidesOnDeactivate = false
        canHide = false
        allowsToolTipsWhenApplicationIsInactive = true
        isReleasedWhenClosed = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        // The panel grows from the screen edge and uncovers content of a fixed size, so nothing
        // is ever drawn on a display to the right.
        let clip = NSView(frame: NSRect(origin: .zero, size: Self.size))
        let list = FirstClickHostingView(rootView: PlayoutList(listener: listener, openURL: openURL))
        list.sizingOptions = []
        list.autoresizingMask = []
        list.frame = clip.bounds
        clip.addSubview(list)
        contentView = clip
    }

    override func orderOut(_ sender: Any?) {
        super.orderOut(sender)
        HandCursor.hide(in: self)
    }
}

/// The first click must reach a button while another app is active.
private final class FirstClickHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

private struct PlayoutList: View {
    static let rowHeight: CGFloat = 66
    @ObservedObject var listener: Listener
    let openURL: (URL) -> Void

    var body: some View {
        let playouts = listener.playouts
        // Run past the right edge to leave just the two left corners rounded.
        let shape = RoundedRectangle(cornerRadius: 10).inset(by: 0.5)
        VStack(spacing: 0) {
            if playouts.isEmpty {
                Text("Nothing spoken on this Mac yet")
                    .font(.system(size: 13)).foregroundStyle(.white.opacity(0.65))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ForEach(playouts) { message in
                    row(message)
                        .overlay(alignment: .top) {
                            if message.id != playouts.first?.id {
                                Rectangle().fill(.white.opacity(0.08)).frame(height: 1)
                            }
                        }
                }
                Spacer(minLength: 0)
            }
        }
        .frame(width: PlayoutDrawer.size.width, height: PlayoutDrawer.size.height)
        .background(alignment: .leading) {
            shape.fill(Color(nsColor: TabArtwork.idle))
                .overlay(shape.stroke(.white.opacity(0.22)))
                .frame(width: PlayoutDrawer.size.width + 12)
        }
        .environment(\.colorScheme, .dark)
        .environment(\.openURL, OpenURLAction { openURL($0); return .handled })
    }

    private func row(_ message: HistoryMessage) -> some View {
        let color = ink(message.colorIndex, .dark)
        let replaying = listener.replayID == message.id
        return HStack(spacing: 4) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(message.threadTitle ?? "Message")
                        .font(.system(size: 12, weight: .semibold)).foregroundStyle(color).lineLimit(1)
                    Spacer(minLength: 0)
                    Text(message.receivedAt, format: time(message.receivedAt))
                        .font(.system(size: 11).monospacedDigit()).foregroundStyle(.white.opacity(0.65)).fixedSize()
                }
                Text(message.displayText)
                    .font(.system(size: 13)).foregroundStyle(.white).lineLimit(2)
                    .help(message.displayText)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if let url = message.threadURL { ThreadLinkButton(url: url) }
            if listener.active?.id == message.id {
                Image(systemName: "waveform").foregroundStyle(color).frame(width: 34, height: 34)
                    .accessibilityLabel("Playing notification")
            } else {
                Button { listener.toggleReplay(message) } label: {
                    Image(systemName: replaying ? "stop.fill" : "play.fill")
                        .foregroundStyle(replaying ? Color(nsColor: .systemOrange) : .white.opacity(0.75))
                        .frame(width: 34, height: 34).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .pointingHand()
                .disabled(listener.active != nil)
                .accessibilityLabel(replaying ? "Stop replay" : "Replay message")
                .help(replaying ? "Stop replay" : "Replay message")
            }
        }
        .padding(.leading, 14).padding(.trailing, 6)
        .frame(height: Self.rowHeight)
        .background(color.opacity(replaying || listener.active?.id == message.id ? 0.12 : 0))
    }

    private func time(_ date: Date) -> Date.FormatStyle {
        let time = Date.FormatStyle.dateTime.hour(.twoDigits(amPM: .omitted)).minute(.twoDigits)
        return Calendar.current.isDateInToday(date) ? time : time.weekday(.abbreviated)
    }
}
