import SwiftUI

struct ListenerControls: View {
    @ObservedObject var listener: Listener
    @State private var playing = false
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        HStack(spacing: 6) {
            if playing {
                Button { Task { await listener.skipQueue() } } label: {
                    tile("Skip") {
                        Image(systemName: "stop.fill").foregroundStyle(Color(nsColor: .systemOrange))
                    }
                }
                .pointingHand()
                .accessibilityLabel("Skip current and queued notifications")
                .help("Skip current and queued notifications (⌥⇧⌘M)")
            }

            tile("Status", button: false) {
                Image(nsImage: waveform)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Status")
            .accessibilityValue(status)
            .help(status)

            Button(action: listener.toggleListening) {
                tile(listener.listening ? "Pause" : "Resume", selected: !listener.listening) {
                    Image(systemName: "speaker.slash.fill")
                }
            }
            .pointingHand()
            .keyboardShortcut("p", modifiers: [.command, .shift])
            .accessibilityLabel(listener.listening ? "Pause listening" : "Resume listening")
            .help(listener.listening ? "Pause listening (⇧⌘P)" : "Resume listening (⇧⌘P)")

            Button { listener.macOnly.toggle() } label: {
                tile("Mac only", selected: listener.macOnly) {
                    Image(systemName: "laptopcomputer")
                }
            }
            .pointingHand()
            .accessibilityLabel("Mac only")
            .accessibilityValue(listener.macOnly ? "On" : "Off")
            .help(listener.macOnly ? "Turn off Mac only" : "Turn on Mac only")
        }
        .buttonStyle(.plain)
        .fixedSize()
        .onReceive(listener.playback) { playing = $0 }
    }

    private var status: String {
        let count = listener.messages.count
        let total = count == 1 ? "1 message" : "\(count) messages"
        let last = listener.lastPlayback.isEmpty ? "" : " · Last played with \(listener.lastPlayback)"
        return "\(listener.connection) · \(total)\(last)"
    }

    private var waveform: NSImage {
        let paused = !listener.listening, macOnly = listener.macOnly, light = colorScheme == .light
        return NSImage(size: NSSize(width: 26, height: 26), flipped: true) { bounds in
            TabArtwork.drawWaveform(in: bounds, macOnly: macOnly, paused: paused, lightBackground: light)
            return true
        }
    }

    private func tile(_ title: String, selected: Bool = false, button: Bool = true,
                      @ViewBuilder icon: () -> some View) -> some View {
        VStack(spacing: 4) {
            icon()
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 46, height: 32)
                .background {
                    if button {
                        RoundedRectangle(cornerRadius: 10)
                            .fill(Color(nsColor: selected ? .systemBlue : TabArtwork.idle))
                            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(.white.opacity(0.22)))
                    }
                }
            Text(title).font(.system(size: 11, weight: .medium))
        }
        .frame(width: 52)
        .contentShape(Rectangle())
    }
}
