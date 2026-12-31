import Combine
import Foundation

@MainActor final class Listener: ObservableObject {
    static let defaultURL = "https://hetzner.tail6650cb.ts.net:8444"
    @Published private(set) var credentials: Credentials?
    @Published private(set) var connection = "Not paired"
    @Published private var playbackActivity = ""
    @Published private var waitingForMicrophone = false
    var activity: String { waitingForMicrophone ? "Paused · Microphone in use" : playbackActivity }
    @Published private(set) var messages = [HistoryMessage]()
    static let playoutLimit = 5
    /// The newest messages spoken on this Mac, including the one playing now. Skipped messages and
    /// silent copies stay out. Receipts are saved before `active` changes, which refreshes the views.
    var playouts: [HistoryMessage] {
        let spoken = receipts?.spokenIDs ?? []
        let colors = HistoryMessage.threadColors(messages)
        let environments = HistoryMessage.threadEnvironments(messages)
        return messages.lazy.filter { $0.id == self.active?.id || spoken.contains($0.id) }
            .prefix(Self.playoutLimit).map { message in
                var message = message
                message.colorIndex = message.threadId.flatMap { colors[$0] }
                message.environmentId = message.environmentId ?? message.threadId.flatMap { environments[$0] }
                return message
            }
    }
    /// Notifications that will play after the current one. The server counts them.
    @Published private(set) var waiting = 0
    @Published private(set) var replayID: String?
    @Published private(set) var replayError = ""
    @Published private(set) var historyError = ""
    @Published private(set) var lastPlayback = ""
    @Published private(set) var listening = false
    @Published private(set) var pairing = false
    @Published var error = ""
    @Published var macOnly: Bool {
        didSet {
            defaults.set(macOnly, forKey: "macOnly")
            publishMode()
        }
    }
    var locked = false {
        didSet { if locked != oldValue { publishMode() } }
    }
    var connected: Bool { connection == "Listening" || connection == "Paused" }
    var mode: String { !listening || locked ? "away" : macOnly ? "mac-only" : "both" }

    private var revision = UUID()

    private struct PlaybackCommand: Decodable {
        let revision: UUID
        let control: String
        let value: Bool
    }

    private func apply(_ command: PlaybackCommand) {
        // The socket may have carried a local edit since the phone last saw us.
        guard command.revision == revision else { publishMode(); return }
        switch command.control {
        case "paused" where command.value == listening:
            if command.value { pause() } else { start() }
        case "macOnly" where command.value != macOnly: macOnly = command.value
        default: publishMode()
        }
    }

    private func publishMode() {
        guard let ws = socket, connected else { return }
        revision = UUID()
        let frame: [String: Any] = [
            "type": "mode", "mode": mode, "revision": revision.uuidString,
            "paused": !listening, "macOnly": macOnly, "locked": locked
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: frame) else { return }
        // URLSession queues these frames in order, even during playback.
        ws.send(.string(String(decoding: data, as: UTF8.self))) { error in
            if error != nil { ws.cancel(with: .goingAway, reason: nil) }
        }
    }

    @Published var useKokoro: Bool {
        didSet { defaults.set(useKokoro, forKey: "useKokoro") }
    }

    let mute: SpeechMute
    private let defaults: UserDefaults
    private let api = API()
    private let output: SpeechOutput
    var playback: AnyPublisher<Bool, Never> { output.isPlaying.removeDuplicates().eraseToAnyPublisher() }
    private let isMicrophoneInUse: @MainActor () async -> Bool
    private let timing: Timing
    private let receiptDirectory: URL?
    private var receipts: ReceiptStore?
    private var history: HistoryStore?
    private var cache: ReplayCache?
    private var socket: URLSessionWebSocketTask?
    private var networkTask: Task<Void, Never>?
    private var playbackTask: Task<Void, Never>?
    private var watchdog: Task<Void, Never>?
    @Published private(set) var active: IncomingMessage?
    private var skipThrough: Double = 0

    struct Timing {
        /// Seconds before the first reconnect. Doubles up to 30.
        var retry: Double = 1
        var microphoneCheck = Duration.milliseconds(80)
        /// Bridges brief gaps during Bluetooth input reconnections.
        var microphoneGap = Duration.milliseconds(500)
    }

    init(credentials: Credentials? = nil, output: SpeechOutput? = nil,
         receiptDirectory: URL? = nil, defaults: UserDefaults = .standard,
         isMicrophoneInUse: @escaping @MainActor () async -> Bool = MicrophoneActivity.isInUse,
         timing: Timing = Timing()) {
        self.timing = timing
        self.isMicrophoneInUse = isMicrophoneInUse
        self.defaults = defaults
        mute = SpeechMute(defaults: defaults)
        self.output = output ?? SpeechPlayer(mute: mute)
        self.receiptDirectory = receiptDirectory
        macOnly = defaults.object(forKey: "macOnly") as? Bool ?? true
        useKokoro = defaults.object(forKey: "useKokoro") as? Bool ?? true
        if let credentials {
            do { try configure(credentials) } catch { self.error = error.localizedDescription }
        }
    }

    func configure(_ credentials: Credentials) throws {
        _ = try API.serverURL(credentials.url)
        let store = try ReceiptStore(deviceId: credentials.deviceId, directory: receiptDirectory)
        stop()
        receipts = store
        skipThrough = defaults.double(forKey: "skipThrough-\(credentials.deviceId)")
        let directory = store.directory.appendingPathComponent("History-\(credentials.deviceId)", isDirectory: true)
        cache = ReplayCache(directory: directory.appendingPathComponent("Audio", isDirectory: true))
        history = nil
        messages = []
        historyError = ""
        lastPlayback = ""
        do {
            let store = try HistoryStore(directory: directory)
            history = store
            messages = try store.all()
        } catch { historyError = error.localizedDescription }
        self.credentials = credentials
        connection = "Ready"
    }

    func pair(url: String, code: String) async {
        guard !pairing else { return }
        pairing = true
        error = ""
        defer { pairing = false }
        do {
            let credentials = try await api.pair(url: url, code: code,
                                                name: String((Host.current().localizedName ?? "Mac").prefix(80)))
            try CredentialStore.save(credentials)
            try configure(credentials)
            start()
        } catch { self.error = error.localizedDescription }
    }

    func toggleListening() {
        if listening { pause() } else { start() }
    }

    func skipQueue() async {
        // The server sends just one delivery at a time. Remember the cutoff
        // per pairing so a reconnect or restart can't play the remaining queue.
        if let credentials {
            skipThrough = Date().timeIntervalSince1970 * 1000
            defaults.set(skipThrough, forKey: "skipThrough-\(credentials.deviceId)")
        }
        waiting = 0
        guard let message = active else { stopReplay(); return }
        playbackTask?.cancel()
        output.stop()
        guard message.createdAt != nil else {
            // Older servers ignore silent acknowledgements for audible deliveries.
            await complete(message, status: "failed", error: "Skipped current notification. Update the server to skip the queue.")
            return
        }
        let saved = history != nil && historyError.isEmpty
        await complete(message, status: saved ? "silent" : "failed",
                       error: saved ? nil : "Could not save history")
    }

    func pause() {
        guard listening else { return }
        listening = false
        cancelPlayback()
        if connected { connection = "Paused" }
        publishMode()
    }

    func start() {
        guard credentials != nil, !listening else { return }
        listening = true
        if connected { connection = "Listening" }
        if networkTask != nil { publishMode(); return }
        connect()
    }

    var maintainingConnection: Bool { networkTask != nil }

    func connect() {
        guard credentials != nil, networkTask == nil else { return }
        connection = "Connecting…"
        error = ""
        networkTask = Task { await connectLoop() }
    }

    func stop() {
        listening = false
        networkTask?.cancel()
        networkTask = nil
        socket?.cancel(with: .goingAway, reason: nil)
        socket = nil
        waiting = 0
        cancelPlayback()
        connection = credentials == nil ? "Not paired" : "Stopped"
    }

    private func connectLoop() async {
        var retry = timing.retry
        while !Task.isCancelled, let credentials {
            var current: URLSessionWebSocketTask?
            var heartbeat: Task<Void, Never>?
            do {
                connection = "Connecting…"
                var components = URLComponents(url: try API.serverURL(credentials.url), resolvingAgainstBaseURL: false)!
                components.scheme = components.scheme == "https" ? "wss" : "ws"
                components.path = "/v1/listen"
                var request = URLRequest(url: components.url!)
                request.setValue("Bearer \(credentials.token)", forHTTPHeaderField: "Authorization")
                request.setValue(mode, forHTTPHeaderField: "X-Audio-Mode")
                request.setValue("1", forHTTPHeaderField: "X-Audio-Queue")
                if !listening { request.setValue("true", forHTTPHeaderField: "X-Audio-Paused") }
                request.timeoutInterval = 15
                let ws = api.session.webSocketTask(with: request)
                ws.maximumMessageSize = 16 * 1024
                current = ws
                socket = ws
                ws.resume()
                heartbeat = Task {
                    while !Task.isCancelled {
                        do {
                            try await Task.sleep(nanoseconds: 20_000_000_000)
                            try Task.checkCancellation()
                            try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, Error>) in
                                ws.sendPing { error in
                                    if let error { done.resume(throwing: error) } else { done.resume() }
                                }
                            }
                        } catch {
                            if !Task.isCancelled { ws.cancel(with: .goingAway, reason: nil) }
                            return
                        }
                    }
                }
                while !Task.isCancelled {
                    let frame = try await ws.receive()
                    guard socket === ws else { break }
                    let data: Data
                    switch frame {
                    case .string(let text): data = Data(text.utf8)
                    case .data(let bytes): data = bytes
                    @unknown default: continue
                    }
                    struct Envelope: Decodable { let type: String }
                    let envelope = try JSONDecoder().decode(Envelope.self, from: data)
                    if envelope.type == "ready" {
                        connection = listening ? "Listening" : "Paused"
                        publishMode()
                        retry = timing.retry
                    } else if envelope.type == "set-playback" {
                        if let command = try? JSONDecoder().decode(PlaybackCommand.self, from: data) {
                            apply(command)
                        }
                    } else if envelope.type == "queue" {
                        struct Queue: Decodable { let waiting: Int }
                        waiting = max(0, try JSONDecoder().decode(Queue.self, from: data).waiting)
                    } else if envelope.type == "message" {
                        let message = try JSONDecoder().decode(IncomingMessage.self, from: data)
                        guard !message.id.isEmpty, !message.text.isEmpty, message.text.count <= 2000,
                              message.expiresAt.isFinite else { throw ClientError.message("Invalid server message.") }
                        try await receive(message, socket: ws)
                    }
                }
            } catch {
                guard !Task.isCancelled, socket === current else {
                    heartbeat?.cancel()
                    return
                }
                let code = current?.closeCode.rawValue
                let httpStatus = (current?.response as? HTTPURLResponse)?.statusCode
                if httpStatus == 401 || code == 4001 || code == 4000 {
                    listening = false
                    networkTask = nil
                    connection = code == 4000 ? "Connected elsewhere" : "Pair again"
                    self.error = code == 4000 ? "Another listener replaced this connection. Quit it before resuming." : "Device pairing was revoked. Enter a new pairing code."
                } else {
                    connection = "Reconnecting — check Tailscale"
                }
            }
            heartbeat?.cancel()
            current?.cancel(with: .goingAway, reason: nil)
            if socket === current { socket = nil; waiting = 0 }
            guard !Task.isCancelled, networkTask != nil else { return }
            do { try await Task.sleep(nanoseconds: UInt64(retry * 1_000_000_000)) } catch { return }
            retry = min(retry * 2, 30)
        }
    }

    private func receive(_ message: IncomingMessage, socket: URLSessionWebSocketTask) async throws {
        if let saved = receipts?.get(message.id) {
            try await send(saved, socket: socket)
            return
        }
        if active?.id == message.id { return }
        guard active == nil else { throw ClientError.message("Server sent overlapping messages.") }
        let record = HistoryMessage(message)
        do {
            if try history?.insert(record) == true { messages.insert(record, at: 0) }
            if history != nil { historyError = "" }
        } catch { historyError = error.localizedDescription }
        if message.silent == true || (message.createdAt ?? .infinity) <= skipThrough {
            // The history database deduplicates by ID if this ack is lost.
            let saved = history != nil && historyError.isEmpty
            try await send(Receipt(id: message.id, status: saved ? "silent" : "failed",
                                   error: saved ? nil : "Could not save history"), socket: socket)
            return
        }
        // An audible frame can cross the pause request. It stays queued on the server.
        guard listening else { return }
        stopReplay()
        active = message
        watchPlayback(message)
        playbackTask = Task {
            do {
                try Task.checkCancellation()
                guard !message.expired else { await complete(message, status: "expired"); return }
                var played = false
                if useKokoro, let credentials {
                    playbackActivity = "Preparing Kokoro…"
                    do {
                        let audio = try await api.audio(message, credentials: credentials)
                        try Task.checkCancellation()
                        playbackActivity = "Speaking · Kokoro"
                        try await play { try await output.playAudio(audio) }
                        try Task.checkCancellation()
                        if let cache { Task { await cache.save(audio, for: message.id) } }
                        lastPlayback = "Kokoro · Sarah"
                        played = true
                    } catch is DeliveryExpired {
                        await complete(message, status: "expired")
                        return
                    } catch {
                        try Task.checkCancellation()
                    }
                }
                if !played {
                    try Task.checkCancellation()
                    playbackActivity = "Speaking · macOS"
                    try await play { try await output.speak(message.text) }
                    try Task.checkCancellation()
                    lastPlayback = useKokoro ? "macOS fallback" : "macOS"
                }
                try Task.checkCancellation()
                await complete(message, status: "spoken")
            } catch {
                // Quit/pause leaves the server delivery queued for the next launch.
                guard !Task.isCancelled else { return }
                if error is DeliveryExpired { await complete(message, status: "expired"); return }
                await complete(message, status: "failed", error: "macOS speech failed.")
            }
        }
    }

    private struct DeliveryExpired: Error {}

    // Check again after downloads, cache reads and fallback. Never start a voice
    // while waiting for the next watchdog tick.
    private func play(_ start: () async throws -> Void) async throws {
        while true {
            let recording = waitingForMicrophone ? true : await isMicrophoneInUse()
            try Task.checkCancellation()
            if active?.expired == true { throw DeliveryExpired() }
            if recording || waitingForMicrophone {
                try await Task.sleep(for: timing.microphoneCheck)
                continue
            }
            do {
                try await start()
                return
            } catch is CancellationError {
                // A failed speech pause/resume stops the utterance. Only retry
                // if the listener itself hasn't been stopped or replaced.
                try Task.checkCancellation()
            }
        }
    }

    private func watchPlayback(_ message: IncomingMessage?) {
        watchdog = Task {
            var remaining = Duration.seconds(150)
            var last = ContinuousClock.now
            var lastInput: ContinuousClock.Instant?
            while !Task.isCancelled {
                let inputActive = await isMicrophoneInUse()
                guard !Task.isCancelled else { return }
                let now = ContinuousClock.now
                if !waitingForMicrophone { remaining -= now - last }
                last = now
                if inputActive { lastInput = now }
                let recording = lastInput.map { now - $0 < timing.microphoneGap } ?? false
                let expired = (recording || waitingForMicrophone) && message?.expired == true
                if expired || remaining <= .zero {
                    if let message {
                        playbackTask?.cancel()
                        output.stop()
                        if expired { await complete(message, status: "expired") }
                        else { await complete(message, status: "failed", error: "Speech timed out.") }
                    } else {
                        stopReplay()
                        replayError = "Replay timed out."
                    }
                    return
                }
                if recording != waitingForMicrophone {
                    waitingForMicrophone = recording
                    if recording { output.pause() } else { output.resume() }
                }
                do { try await Task.sleep(for: timing.microphoneCheck) } catch { return }
            }
        }
    }

    private func stopWatching() {
        watchdog?.cancel()
        watchdog = nil
        waitingForMicrophone = false
    }

    func toggleReplay(_ record: HistoryMessage) {
        if replayID == record.id { stopReplay() } else { replay(record) }
    }

    // Local playback never enters the delivery or acknowledgement path.
    func replay(_ record: HistoryMessage) {
        guard active == nil else { return }
        stopReplay()
        replayError = ""
        replayID = record.id
        watchPlayback(nil)
        playbackTask = Task {
            defer {
                if !Task.isCancelled {
                    stopWatching()
                    replayID = nil
                    playbackActivity = ""
                }
            }
            do {
                try Task.checkCancellation()
                if useKokoro, let data = await cache?.audio(for: record.id) {
                    try Task.checkCancellation()
                    playbackActivity = "Replaying · Kokoro"
                    do {
                        try await play { try await output.playAudio(data) }
                        return
                    } catch { try Task.checkCancellation() }
                }
                try Task.checkCancellation()
                playbackActivity = "Replaying · macOS"
                try await play { try await output.speak(record.text) }
            } catch {
                if !Task.isCancelled { replayError = "Could not replay this message." }
            }
        }
    }

    func stopReplay() {
        replayError = ""
        if replayID != nil { cancelPlayback() }
    }

    private func complete(_ message: IncomingMessage, status: String, error: String? = nil) async {
        guard active?.id == message.id else { return }
        let receipt = Receipt(id: message.id, status: status, error: error)
        do {
            // Persist before sending so reconnect/relaunch can acknowledge without repeating speech.
            try receipts?.save(receipt)
        } catch {
            self.error = "Could not save delivery receipt. Check available disk space."
            stop()
            return
        }
        active = nil
        playbackActivity = ""
        stopWatching()
        if status == "failed" { self.error = error ?? "Speech failed." }
        if let ws = socket {
            do { try await send(receipt, socket: ws) }
            catch { ws.cancel(with: .goingAway, reason: nil) }
        }
    }

    private func send(_ receipt: Receipt, socket: URLSessionWebSocketTask) async throws {
        let data = try JSONEncoder().encode(receipt)
        try await socket.send(.string(String(decoding: data, as: UTF8.self)))
    }

    private func cancelPlayback() {
        playbackTask?.cancel()
        playbackTask = nil
        stopWatching()
        active = nil
        replayID = nil
        output.stop()
        playbackActivity = ""
    }
}
