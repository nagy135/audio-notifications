import AppKit
import SwiftUI

private enum ReceiverStyle {
    static let blue = Color(red: 0.28, green: 0.49, blue: 0.86)
    static let amber = Color(red: 0.72, green: 0.47, blue: 0.13)
    static let width: CGFloat = 420
}

private struct ListenerCard: View {
    @ObservedObject var listener: Listener
    let showPairing: Bool
    let settings: () -> Void
    @State private var server = Listener.defaultURL
    @State private var code = ""

    private var connected: Bool { listener.connection == "Listening" }
    private var statusColor: Color {
        if !listener.error.isEmpty { return ReceiverStyle.amber }
        return listener.listening ? ReceiverStyle.blue : .secondary
    }
    private var statusTitle: String {
        if showPairing { return "Connect your Mac" }
        if !listener.activity.isEmpty {
            return listener.activity.hasPrefix("Preparing") ? "Preparing audio" : "Speaking"
        }
        if connected { return "Listening" }
        if listener.listening {
            return listener.connection.hasPrefix("Reconnecting") ? "Reconnecting" : "Connecting"
        }
        return listener.connection
    }
    private var statusDetail: String {
        if showPairing { return "Pair once. Hear notifications here." }
        if !listener.activity.isEmpty { return listener.activity }
        if connected { return "Ready for your next message" }
        if listener.connection == "Pair again" { return "Open settings to reconnect this Mac" }
        if listener.connection == "Connected elsewhere" { return "Another listener is using this pairing" }
        if listener.listening { return "Waiting for the notification server" }
        return "Resume to hear incoming messages"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            HStack(alignment: .top, spacing: 14) {
                signal
                VStack(alignment: .leading, spacing: 5) {
                    Text(statusTitle)
                        .font(.system(size: 25, weight: .semibold, design: .rounded))
                        .tracking(-0.5)
                    Text(statusDetail)
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
                Button(action: settings) {
                    Image(systemName: showPairing ? "xmark" : "slider.horizontal.3")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(.secondary)
                        .frame(width: 28, height: 28)
                        .contentShape(RoundedRectangle(cornerRadius: 6))
                }
                .buttonStyle(.borderless)
                .disabled(showPairing && listener.credentials == nil)
                .opacity(showPairing && listener.credentials == nil ? 0 : 1)
                .accessibilityLabel(showPairing ? "Close connection settings" : "Connection settings")
                .help(showPairing ? "Return to notifications" : "Connection settings")
            }

            if showPairing {
                pairingForm
            } else {
                message
                controls
            }

            if !listener.error.isEmpty {
                Label {
                    Text(listener.error).textSelection(.enabled)
                } icon: {
                    Image(systemName: "exclamationmark.triangle.fill")
                }
                .font(.system(size: 12))
                .foregroundStyle(ReceiverStyle.amber)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityElement(children: .combine)
            }
        }
        .padding(24)
        .frame(width: ReceiverStyle.width, alignment: .leading)
        .background(Color(nsColor: .windowBackgroundColor))
        .tint(ReceiverStyle.blue)
        .onChange(of: listener.credentials?.deviceId) { deviceId in
            if deviceId != nil, showPairing { settings() }
        }
    }

    private var signal: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 15, style: .continuous)
                .fill(statusColor.opacity(0.12))
            if showPairing {
                Image(systemName: "antenna.radiowaves.left.and.right")
                    .font(.system(size: 22, weight: .medium))
            } else if !listener.listening {
                Image(systemName: "pause.fill")
                    .font(.system(size: 20, weight: .medium))
            } else {
                HStack(spacing: 3) {
                    ForEach(Array([10.0, 22, 32, 18, 10].enumerated()), id: \.offset) { _, height in
                        Capsule().frame(width: 4, height: height)
                    }
                }
            }
        }
        .foregroundStyle(statusColor)
        .frame(width: 52, height: 52)
        .accessibilityHidden(true)
    }

    private var message: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Latest message")
                    .font(.system(size: 11, weight: .medium))
                Spacer()
                if !listener.lastPlayback.isEmpty {
                    Text(listener.lastPlayback).font(.system(size: 11))
                }
            }
            .foregroundStyle(.secondary)
            Text(listener.lastText.isEmpty ? "Incoming notifications will appear here and play aloud." : listener.lastText)
                .font(.system(size: 14))
                .foregroundStyle(listener.lastText.isEmpty ? .secondary : .primary)
                .lineSpacing(3)
                .lineLimit(4)
                .help(listener.lastText)
                .frame(maxWidth: .infinity, minHeight: 48, alignment: .topLeading)
                .textSelection(.enabled)
        }
        .padding(16)
        .background(Color(nsColor: .textBackgroundColor).opacity(0.65),
                    in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(.primary.opacity(0.06), lineWidth: 1)
        }
    }

    private var controls: some View {
        VStack(spacing: 18) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Voice").font(.system(size: 13, weight: .medium))
                    Text(listener.useKokoro ? "Sarah, with macOS fallback" : "Built-in macOS speech")
                        .font(.system(size: 11)).foregroundStyle(.secondary)
                }
                Spacer(minLength: 8)
                Toggle("Kokoro", isOn: $listener.useKokoro)
                    .toggleStyle(.switch)
                    .font(.system(size: 12))
                    .fixedSize()
                    .help("Use the Kokoro Sarah voice, with macOS speech as a fallback")
            }
            HStack {
                HStack(spacing: 6) {
                    Circle().fill(statusColor).frame(width: 6, height: 6)
                    Text(connected ? "Connected" : listener.listening ? "Connecting" : listener.connection == "Paused" ? "Paused" : "Not connected")
                        .font(.system(size: 11)).foregroundStyle(.secondary)
                }
                Spacer()
                Button {
                    if listener.listening { listener.stop() } else { listener.start() }
                } label: {
                    Label(listener.listening ? "Pause listening" : "Resume listening",
                          systemImage: listener.listening ? "pause.fill" : "play.fill")
                }
                .controlSize(.regular)
                .keyboardShortcut("p", modifiers: [.command, .shift])
            }
        }
    }

    private var pairingForm: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Connect to Tailscale, then enter a one-use pairing code from your notification server.")
                .font(.system(size: 13)).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            VStack(alignment: .leading, spacing: 6) {
                Text("Server address").font(.system(size: 12, weight: .medium))
                TextField("https://server:8444", text: $server)
                    .accessibilityLabel("Server address")
            }
            VStack(alignment: .leading, spacing: 6) {
                Text("Pairing code").font(.system(size: 12, weight: .medium))
                SecureField("One-use code", text: $code)
                    .accessibilityLabel("Pairing code")
                    .onSubmit { pair() }
            }
            HStack {
                if listener.credentials != nil {
                    Button("Cancel", action: settings).keyboardShortcut(.cancelAction)
                }
                Spacer()
                Button(listener.pairing ? "Pairing…" : "Pair & listen", action: pair)
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(code.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || listener.pairing)
            }
        }
        .textFieldStyle(.roundedBorder)
        .controlSize(.large)
        .onAppear { server = listener.credentials?.url ?? Listener.defaultURL }
    }

    private func pair() {
        guard !listener.pairing, !code.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        let pairingCode = code
        code = ""
        Task { await listener.pair(url: server, code: pairingCode) }
    }
}

@MainActor final class AppDelegate: NSObject, NSApplicationDelegate {
    private var listener: Listener!
    private var window: NSWindow!
    private var showPairing = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        listener = Listener()
        do {
            if let credentials = try CredentialStore.load() { try listener.configure(credentials) }
        } catch { listener.error = error.localizedDescription }
        showPairing = listener.credentials == nil
        installMenu()
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: ReceiverStyle.width, height: 340),
                          styleMask: [.titled, .closable, .miniaturizable], backing: .buffered, defer: false)
        window.title = "Audio Notifications"
        window.isReleasedWhenClosed = false
        refreshWindow()
        window.center()
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(wokeUp),
                                                          name: NSWorkspace.didWakeNotification, object: nil)
        listener.start()
    }

    private func refreshWindow() {
        let hostingView = NSHostingView(rootView: ListenerCard(listener: listener, showPairing: showPairing) { [weak self] in
            guard let self else { return }
            self.showPairing = self.listener.credentials == nil || !self.showPairing
            self.refreshWindow()
        })
        // Follow the content's natural height, including long messages and errors.
        window.contentView = hostingView
        window.setContentSize(hostingView.fittingSize)
    }

    @objc private func wokeUp() {
        guard listener.listening else { return }
        listener.stop()
        listener.start()
    }

    private func installMenu() {
        let menu = NSMenu()
        let item = NSMenuItem()
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "Quit Audio Notifications", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        item.submenu = appMenu
        menu.addItem(item)
        NSApp.mainMenu = menu
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        window.makeKeyAndOrderFront(nil)
        return true
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func applicationWillTerminate(_ notification: Notification) { listener.stop() }
}

@main struct AudioNotificationsApp {
    @MainActor static func main() {
        if CommandLine.arguments.contains("--pair-stdin") {
            // Local provisioning helper: a one-use code arrives on stdin, never in argv.
            let data = FileHandle.standardInput.readDataToEndOfFile()
            Task {
                do {
                    struct PairInput: Decodable { let url: String; let code: String }
                    let input = try JSONDecoder().decode(PairInput.self, from: data)
                    let credentials = try await API().pair(url: input.url, code: input.code,
                        name: String((Host.current().localizedName ?? "Mac").prefix(80)))
                    try CredentialStore.save(credentials)
                    print("Paired Mac device: \(credentials.deviceId)")
                    exit(0)
                } catch {
                    FileHandle.standardError.write(Data("Pairing failed: \(error.localizedDescription)\n".utf8))
                    exit(1)
                }
            }
            RunLoop.main.run()
            return
        }
        let application = NSApplication.shared
        let delegate = AppDelegate()
        application.delegate = delegate
        application.setActivationPolicy(.regular)
        withExtendedLifetime(delegate) { application.run() }
    }
}
