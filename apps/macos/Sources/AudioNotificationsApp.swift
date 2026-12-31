import AppKit
import Carbon.HIToolbox
import SwiftUI

private enum ReceiverStyle {
    static let blue = Color(red: 0.28, green: 0.49, blue: 0.86)
    static let amber = Color(red: 0.72, green: 0.47, blue: 0.13)
}

struct ListenerCard: View {
    @ObservedObject var listener: Listener

    var body: some View {
        Group {
            if listener.credentials == nil {
                PairingView(listener: listener) {}
            } else {
                VStack(spacing: 0) {
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(listener.connection)
                                .font(.system(size: 19, weight: .semibold, design: .rounded))
                            Text(statusDetail).font(.system(size: 12)).foregroundStyle(.secondary)
                        }
                        Spacer()
                        ListenerControls(listener: listener)
                    }
                    .padding(.horizontal, 20).padding(.top, 8).padding(.bottom, 14)
                    HistoryView(listener: listener)
                    ListenerWarnings(listener: listener, mute: listener.mute)
                }
                .frame(minWidth: 480, idealWidth: 560, minHeight: 420, idealHeight: 660)
            }
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .tint(ReceiverStyle.blue)
    }

    private var statusDetail: String {
        if !listener.activity.isEmpty { return listener.activity }
        if !listener.listening {
            return listener.macOnly ? "Mac only on resume" : "Mac and Android on resume"
        }
        return listener.macOnly ? "Mac only while unlocked" : "Mac and Android"
    }
}

private struct ListenerWarnings: View {
    @ObservedObject var listener: Listener
    @ObservedObject var mute: SpeechMute

    var body: some View {
        let warnings = [listener.replayError, listener.historyError, listener.error, mute.warning]
        if warnings.contains(where: { !$0.isEmpty }) {
            Divider()
            VStack {
                ForEach(warnings.indices, id: \.self) { index in
                    if !warnings[index].isEmpty { warning(warnings[index]) }
                }
            }.padding(.bottom, 12)
        }
    }
}

private func warning(_ text: String) -> some View {
    Label(text, systemImage: "exclamationmark.triangle.fill")
        .font(.system(size: 12)).foregroundStyle(ReceiverStyle.amber)
        .fixedSize(horizontal: false, vertical: true)
        .textSelection(.enabled).padding(.horizontal, 20).padding(.top, 8)
}

private struct SettingsButton: View {
    @ObservedObject var listener: Listener
    @State private var showSettings = false
    @State private var showPairing = false

    var body: some View {
        Button { showSettings.toggle() } label: {
            Image(systemName: "slider.horizontal.3").frame(width: 28, height: 24)
        }
        .buttonStyle(.borderless)
        .pointingHand()
        .accessibilityLabel("Playback and connection settings")
        .help("Playback and connection settings")
        .disabled(listener.credentials == nil)
        .popover(isPresented: $showSettings, arrowEdge: .bottom) {
            PlaybackSettings(listener: listener, mute: listener.mute) {
                showSettings = false
                showPairing = true
            }
        }
        .sheet(isPresented: $showPairing) {
            PairingView(listener: listener) { showPairing = false }
        }
        .frame(width: 44, height: 26)
    }
}

private struct PlaybackSettings: View {
    @ObservedObject var listener: Listener
    @ObservedObject var mute: SpeechMute
    let connect: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Playback").font(.headline)
            row("Use Kokoro", isOn: $listener.useKokoro)
                .help("Use the Kokoro Sarah voice, with macOS speech as a fallback")
            row("Mute other apps while speaking", isOn: $mute.enabled)
                .disabled(!SpeechMute.supported)
                .help("Temporarily silence other apps during speech and replay. Media keeps playing.")
            if mute.enabled || !SpeechMute.supported {
                Text(SpeechMute.supported
                    ? "macOS may request system audio recording access. Other apps’ audio is discarded immediately."
                    : "Muting other apps requires macOS 14.2 or later.")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Divider()
            Button(action: connect) {
                HStack {
                    Text("Connection settings")
                    Spacer()
                    Image(systemName: "chevron.right").foregroundStyle(.secondary)
                }.contentShape(Rectangle())
            }.buttonStyle(.plain).pointingHand()
        }
        .toggleStyle(.switch).controlSize(.small)
        .padding(16).frame(width: 300)
    }

    /// Only the switch takes clicks, so only the switch gets the hand.
    private func row(_ title: String, isOn: Binding<Bool>) -> some View {
        HStack {
            Text(title).accessibilityHidden(true)
            Spacer()
            Toggle(title, isOn: isOn).labelsHidden().pointingHand()
        }
    }
}

private struct PairingView: View {
    @ObservedObject var listener: Listener
    let settings: () -> Void
    @State private var server = Listener.defaultURL
    @State private var code = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Label("Connect your Mac", systemImage: "antenna.radiowaves.left.and.right")
                .font(.system(size: 22, weight: .semibold, design: .rounded))
            pairingForm
            if !listener.error.isEmpty { warning(listener.error) }
        }
        .padding(24).frame(width: 420)
        .onChange(of: listener.credentials?.deviceId) { if $0 != nil { settings() } }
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
                    Button("Cancel", action: settings).keyboardShortcut(.cancelAction).pointingHand()
                }
                Spacer()
                Button(listener.pairing ? "Pairing…" : "Pair & listen", action: pair)
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                    .pointingHand()
                    .disabled(code.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || listener.pairing)
            }
        }
        .textFieldStyle(.roundedBorder)
        .controlSize(.large)
        .onAppear {
            let saved = listener.credentials?.url
            server = saved == "https://nixpi.tail6650cb.ts.net:8444" ? Listener.defaultURL : saved ?? Listener.defaultURL
        }
    }

    private func pair() {
        guard !listener.pairing, !code.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        let pairingCode = code
        code = ""
        Task { await listener.pair(url: server, code: pairingCode) }
    }
}

@MainActor final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private let marker = NotificationMarker()
    private var controlSocket: ControlSocket?
    private var edgeTab: EdgeTab?
    private var listener: Listener!
    private var window: NSWindow!
    private var listeningBeforeSleep: Bool?
    private static let skipKey = EventHotKeyID(signature: 0x414E4F54, id: 1) // ANOT
    private var skipHotKey: EventHotKeyRef?
    private var skipHandler: EventHandlerRef?

    func applicationDidFinishLaunching(_ notification: Notification) {
        marker.start { message in
            let alert = NSAlert()
            alert.messageText = "Audio Notifications"
            alert.informativeText = message
            alert.runModal()
        }
        listener = Listener()
        let distributed = DistributedNotificationCenter.default()
        distributed.addObserver(self, selector: #selector(screenLocked),
                                name: Notification.Name("com.apple.screenIsLocked"), object: nil,
                                suspensionBehavior: .deliverImmediately)
        distributed.addObserver(self, selector: #selector(screenUnlocked),
                                name: Notification.Name("com.apple.screenIsUnlocked"), object: nil,
                                suspensionBehavior: .deliverImmediately)
        refreshLockState()
        do {
            if let credentials = try CredentialStore.load() { try listener.configure(credentials) }
        } catch { listener.error = error.localizedDescription }
        installMenu()
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 560, height: 660),
                          styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        window.delegate = self
        window.title = "Audio Notifications"
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: ListenerCard(listener: listener))
        let settings = NSTitlebarAccessoryViewController()
        settings.layoutAttribute = .right
        settings.view = NSHostingView(rootView: SettingsButton(listener: listener))
        settings.view.setFrameSize(settings.view.fittingSize)
        window.addTitlebarAccessoryViewController(settings)
        window.center()
        window.setFrameAutosaveName("AudioNotificationsWindow")
        edgeTab = EdgeTab(window: window, listener: listener)
        if CommandLine.arguments.contains("--background") {
            NSApp.hide(nil)
            edgeTab?.updateVisibility()
        } else {
            edgeTab?.showListener()
        }
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(willSleep),
                                                          name: NSWorkspace.willSleepNotification, object: nil)
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(wokeUp),
                                                          name: NSWorkspace.didWakeNotification, object: nil)
        listener.start()
        installSkipHotKey()
        do {
            controlSocket = try ControlSocket(directory: ControlSocket.directory, handle: { [weak self] args in
                guard let self else { throw ClientError.message("App is quitting.") }
                return try self.control(args)
            }, quit: { NSApp.terminate(nil) })
        } catch {
            NSLog("Could not start command interface: %@", error.localizedDescription)
        }
    }

    private func control(_ args: [String]) throws -> [String: Any] {
        var command = ["status"]
        switch args {
        case ["show"]: edgeTab?.showListener()
        case ["hide"]: NSApp.hide(nil)
        case ["edge-tab", "minimize"], ["edge-tab", "restore"]:
            edgeTab?.setMinimized(args[1] == "minimize")
        case ["edge-tab", "history"]: edgeTab?.toggleRecentPlayouts()
        default: command = args
        }
        var result = try listener.control(command)
        if command.first != "history" {
            result["edgeTabMinimized"] = edgeTab?.minimized
            result["edgeTabHistoryOpen"] = edgeTab?.historyOpen
            result["windowVisible"] = window.isVisible && !window.isMiniaturized && !NSApp.isHidden
        }
        return result
    }

    @objc private func screenLocked() { listener.locked = true }
    @objc private func screenUnlocked() { listener.locked = false }

    private func refreshLockState() {
        guard let session = CGSessionCopyCurrentDictionary() as? [String: Any] else { return }
        listener.locked = session["CGSSessionScreenIsLocked"] as? Bool ?? false
    }

    @objc private func willSleep() {
        if listener.maintainingConnection {
            listeningBeforeSleep = listener.listening
            listener.stop()
        } else { listener.stopReplay() }
    }

    @objc private func wokeUp() {
        refreshLockState()
        guard let resume = listeningBeforeSleep else { return }
        listeningBeforeSleep = nil
        if resume { listener.start() } else { listener.connect() }
    }

    @objc private func skipQueue() {
        Task { await listener.skipQueue() }
    }

    private func installSkipHotKey() {
        let target = GetApplicationEventTarget()
        var type = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let installed = InstallEventHandler(target, { _, event, _ in
            var key = EventHotKeyID()
            guard GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                                    nil, MemoryLayout<EventHotKeyID>.size, nil, &key) == noErr,
                  key.signature == AppDelegate.skipKey.signature, key.id == AppDelegate.skipKey.id
            else { return OSStatus(eventNotHandledErr) }
            MainActor.assumeIsolated { (NSApp.delegate as? AppDelegate)?.skipQueue() }
            return noErr
        }, 1, &type, nil, &skipHandler)
        guard installed == noErr,
              RegisterEventHotKey(UInt32(kVK_ANSI_M), UInt32(cmdKey | optionKey | shiftKey),
                                  Self.skipKey, target, UInt32(kEventHotKeyExclusive), &skipHotKey) == noErr else {
            listener.error = "Could not register ⌥⇧⌘M. Use Skip Current and Queued Notifications in the app menu."
            return
        }
    }

    private func installMenu() {
        let menu = NSMenu()
        let item = NSMenuItem()
        let appMenu = NSMenu()
        let skip = appMenu.addItem(withTitle: "Skip Current and Queued Notifications", action: #selector(skipQueue), keyEquivalent: "m")
        skip.target = self
        skip.keyEquivalentModifierMask = [.command, .option, .shift]
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Quit Audio Notifications", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        item.submenu = appMenu
        menu.addItem(item)
        let edit = NSMenu(title: "Edit")
        edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        let editItem = NSMenuItem()
        editItem.submenu = edit
        menu.addItem(editItem)
        NSApp.mainMenu = menu
    }

    func applicationDidBecomeActive(_ notification: Notification) { edgeTab?.updateVisibility() }
    func applicationDidResignActive(_ notification: Notification) { edgeTab?.updateVisibility() }
    func applicationDidHide(_ notification: Notification) { edgeTab?.updateVisibility() }
    func applicationDidUnhide(_ notification: Notification) { edgeTab?.updateVisibility() }
    func applicationDidChangeScreenParameters(_ notification: Notification) { edgeTab?.updateVisibility() }
    func windowDidMiniaturize(_ notification: Notification) { edgeTab?.updateVisibility() }
    func windowDidDeminiaturize(_ notification: Notification) { edgeTab?.updateVisibility() }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        edgeTab?.showListener()
        return true
    }

    // The floating tab must never keep the listener alive after the main window closes.
    func windowWillClose(_ notification: Notification) { NSApp.terminate(nil) }

    func applicationWillTerminate(_ notification: Notification) {
        if let skipHotKey { UnregisterEventHotKey(skipHotKey) }
        if let skipHandler { RemoveEventHandler(skipHandler) }
        controlSocket = nil
        marker.stop()
        listener?.stop()
    }
}

@main struct AudioNotificationsApp {
    @MainActor static func main() {
        if let args = ControlCLI.arguments { ControlCLI.run(args) }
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
