import Foundation
import SQLite3

enum Integration {
    @MainActor static func checkControl(_ listener: Listener, root: URL) async throws {
        let directory = root.appendingPathComponent(".cache/audio-notifications")
        let server = try ControlSocket(directory: directory, handle: listener.control,
                                       quit: { fatalError("Unexpected quit") })
        defer { withExtendedLifetime(server) {} }
        let other = try? ControlSocket(directory: directory, handle: listener.control, quit: {})
        precondition(other == nil)
        let test = Process()
        test.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        let cli = root.appendingPathComponent("audio-notifications")
        try FileManager.default.createSymbolicLink(atPath: cli.path, withDestinationPath: CommandLine.arguments[0])
        test.arguments = ["python3", "apps/macos/Tests/test-control.py"]
        test.environment = ProcessInfo.processInfo.environment.merging(["HOME": root.path]) { _, new in new }
        try test.run()
        while test.isRunning { try await Task.sleep(for: .milliseconds(5)) }
        precondition(test.terminationStatus == 0)
    }

    static func checkHistory(_ root: URL) async throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Berlin")!
        let today = calendar.date(from: DateComponents(year: 2026, month: 3, day: 30))!
        func entry(_ id: String, _ thread: String?, _ days: Int) -> HistoryMessage {
            let message = IncomingMessage(type: "message", id: id, text: "Body \(id)", expiresAt: 0,
                                          threadId: thread, threadTitle: thread == nil ? nil : "Build")
            return HistoryMessage(message, at: calendar.date(byAdding: .day, value: -days, to: today)!)
        }
        func notification(_ text: String, title: String? = "Build") -> HistoryMessage {
            HistoryMessage(IncomingMessage(type: "message", id: "preview", text: text, expiresAt: 0,
                                           threadId: title == nil ? nil : "first", threadTitle: title))
        }
        let item = notification("Build update,  Tests passed.")
        assert(item.displayText == "Tests passed." && item.text == "Build update,  Tests passed.")
        assert(notification(item.text, title: nil).displayText == item.text)
        for text in ["Other update, Tests passed.", "Build again.", "New Build update, ready.", "Build update,"] {
            assert(notification(text).displayText == text)
        }
        print("PASS: history hides only the matching spoken prefix and preserves replay text")

        let rows = [entry("4", "first", 0), entry("3", "second", 0), entry("2", "first", 0),
                    entry("1", nil, 0), entry("0", nil, 0), entry("y", "first", 1), entry("old", "first", 14)]
        func timeline(_ query: String) -> [HistoryDay] {
            HistoryDay.timeline(rows, query: query, mode: .thread, calendar: calendar)
        }
        let days = timeline("")
        assert(days.map { $0.age(on: today, calendar: calendar) } == ["Today", "Yesterday", "2 weeks ago"])
        assert(days[0].groups.map { $0.messages.map(\.id) } == [["4", "2"], ["3"], ["1"], ["0"]])
        assert(days[0].groups[0].messages[0].colorIndex == days[2].groups[0].messages[0].colorIndex)
        assert(timeline(" SECOND ")[0].groups[0].messages[0].id == "3")
        assert(timeline("build")[0].groups.count == 2 && timeline("body old").count == 1)
        var tagged = rows
        tagged[0].projectId = "p1"
        tagged[0].projectName = "Audio"
        tagged[1].projectName = "Other"
        tagged[3].projectName = "Audio"
        tagged[3].projectId = "p1"
        let grouped = HistoryDay.timeline(tagged, query: "", mode: .project, calendar: calendar)
        assert(grouped[0].groups.map { $0.messages.map(\.id) } == [["4", "2", "1"], ["3"], ["0"]])
        assert(grouped[0].groups[0].messages[1].projectName == "Audio")
        let arrival = HistoryDay.timeline(tagged, query: "", mode: .arrival, calendar: calendar)
        assert(arrival[0].groups.flatMap { $0.messages.map(\.id) } == ["4", "3", "2", "1", "0"])
        assert(HistoryDay.timeline(tagged, query: "audio", mode: .thread, calendar: calendar).count == 3)
        let legacy = root.appendingPathComponent("legacy")
        try FileManager.default.createDirectory(at: legacy, withIntermediateDirectories: true)
        var handle: OpaquePointer?
        let opened = sqlite3_open(legacy.appendingPathComponent("messages.sqlite").path, &handle)
        assert(opened == SQLITE_OK)
        let written = sqlite3_exec(handle, """
            CREATE TABLE messages (seq INTEGER PRIMARY KEY, id TEXT UNIQUE NOT NULL, received_at REAL NOT NULL,
                                   body TEXT NOT NULL, thread_id TEXT, thread_title TEXT);
            INSERT INTO messages VALUES(1, 'old', 0, 'Saved', 'first', 'Build');
            """, nil, nil, nil)
        sqlite3_close(handle)
        assert(written == SQLITE_OK)
        let migrated = try HistoryStore(directory: legacy)
        _ = try migrated.insert(tagged[0])
        let savedRows = try HistoryStore(directory: legacy).all()
        assert(savedRows.map(\.id) == ["4", "old"] && savedRows[1].text == "Saved")
        assert(savedRows[0].projectId == "p1" && savedRows[0].projectName == "Audio" && savedRows[1].projectName == nil)
        assert(savedRows.allSatisfy { $0.environmentId == nil && $0.threadURL == nil })
        // A later delivery supplies the environment for the whole thread, and only for that thread.
        var linked = rows
        linked[0].environmentId = "mac:1"
        let reopened = try HistoryStore(directory: root.appendingPathComponent("linked"))
        for row in linked.reversed() { _ = try reopened.insert(row) }
        let links = HistoryDay.timeline(try reopened.all(), query: "", mode: .arrival, calendar: calendar)
            .flatMap(\.groups).flatMap(\.messages).map { $0.threadURL?.absoluteString }
        let first = "t3code://threads/mac%3A1/first"
        assert(links == [first, nil, first, nil, nil, first, first])
        print("PASS: history migration, thread links, project search, project grouping and arrival order")

        let store = try HistoryStore(directory: root)
        for index in 0..<205 { _ = try store.insert(entry(String(index), nil, 0)) }
        let duplicate = try store.insert(entry("1", "second", 1))
        let result = try store.all()
        assert(!duplicate && result.count == 205 && result.first?.id == "204" && result.last?.id == "0")
        print("PASS: day boundaries across DST, interleaved threads, search, history beyond receipt retention")

        let cache = ReplayCache(directory: root.appendingPathComponent("cache"), limit: 8)
        let a = UUID().uuidString, b = UUID().uuidString
        let audio = Data(repeating: 1, count: 6)
        await cache.save(audio, for: a)
        await cache.save(audio, for: b)
        let evicted = await cache.audio(for: a)
        let saved = await cache.audio(for: b)
        assert(evicted == nil && saved == audio)
        print("PASS: audio cache eviction")
    }

    @MainActor static func main() async throws {
        let config = try JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[2]))) as! [String: String]
        let url = config["url"]!
        let token = config["token"]!
        let root = URL(fileURLWithPath: CommandLine.arguments[3])
        func post(_ path: String, _ body: [String: Any]) async throws -> [String: Any] {
            var request = URLRequest(url: URL(string: url + path)!)
            request.httpMethod = "POST"
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
            let (data, response) = try await URLSession.shared.data(for: request)
            guard (response as! HTTPURLResponse).statusCode < 300 else { throw ClientError.message("Test HTTP failure") }
            return try JSONSerialization.jsonObject(with: data) as! [String: Any]
        }
        func status(_ id: String) async throws -> String {
            var request = URLRequest(url: URL(string: url + "/v1/messages/" + id)!)
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            let (data, _) = try await URLSession.shared.data(for: request)
            let result = try JSONSerialization.jsonObject(with: data) as! [String: Any]
            return (result["deliveries"] as! [[String: Any]])[0]["status"] as! String
        }
        func wait(_ label: String, _ condition: () async throws -> Bool) async throws {
            let deadline = Date().addingTimeInterval(12)
            // Back off so a long wait stays under the server's request limit.
            var pause = 5
            while !(try await condition()) {
                if Date() > deadline { throw ClientError.message("Timed out: \(label)") }
                try await Task.sleep(for: .milliseconds(pause))
                pause = min(pause * 2, 50)
            }
        }
        let code = try await post("/v1/pairing", [:])["code"] as! String
        let credentials = try await API().pair(url: url, code: code, name: "Mac integration test")
        let settings = UserDefaults(suiteName: "audio-macos-tests-\(UUID().uuidString)")!
        let speech = FakeSpeech()
        let timing = Listener.Timing(retry: 0.1, microphoneCheck: .milliseconds(10), microphoneGap: .milliseconds(80))
        // Our mute tap (10) and a helper reporting input with no device (15)
        // stay active throughout playback, even while the actual mics are idle.
        let processes: [UInt32] = [10, 15, 20, 30]
        let inputs: [UInt32: [UInt32]] = [10: [100], 15: [], 20: [200, 201], 30: [300]]
        var runningDevices: Set<UInt32> = [100, 300]
        var recording: Set<UInt32> = [10, 15]
        func externalInput() -> Bool {
            MicrophoneActivity.hasExternalInput(processes, excluding: 10, isRecording: recording.contains,
                                                inputDevices: { inputs[$0] ?? [] }, isRunning: runningDevices.contains)
        }
        assert(!externalInput())
        recording.insert(20)
        assert(!externalInput(), "An unrelated running device must not confirm an idle input")
        runningDevices.insert(201)
        assert(externalInput())
        recording.insert(30)
        recording.remove(20)
        assert(externalInput())
        recording.remove(30)
        assert(!externalInput())
        print("PASS: ignore our tap, device-less helpers and idle inputs, and detect any running input on a recording process")

        var listener = Listener(credentials: credentials, output: speech, receiptDirectory: root, defaults: settings,
                                isMicrophoneInUse: externalInput, timing: timing)
        listener.start()
        try await wait("initial connection") { listener.connection == "Listening" }
        func send(_ text: String, ttl: Int = 60) async throws -> String {
            try await post("/v1/messages", ["text": text, "deviceId": credentials.deviceId, "ttlSeconds": ttl])["id"] as! String
        }

        let fallback = try await send("Fallback speech")
        try await wait("fallback receipt") { try await status(fallback) == "spoken" }
        assert(speech.spoken == ["Fallback speech"] && speech.audioCount == 0)
        print("PASS: pairing, authenticated WebSocket, Kokoro failure → macOS completion receipt")

        _ = try await post("/test/mode", ["mode": "valid"])
        var links = [URL]()
        let linkObserver = listener.$active.sink { if let url = $0?.threadURL { links.append(url) } }
        let kokoro = try await post("/v1/messages", ["text": "Kokoro speech", "deviceId": credentials.deviceId,
                                                    "threadId": "thread-1", "threadTitle": "Mac build", "environmentId": "mac:1",
                                                    "projectId": "p1", "projectName": "Audio"])["id"] as! String
        try await wait("Kokoro receipt") { try await status(kokoro) == "spoken" }
        linkObserver.cancel()
        assert(links.map(\.absoluteString) == ["t3code://threads/mac%3A1/thread-1"])
        assert(speech.audioCount == 1 && speech.spoken.count == 1)
        speech.failAudio = true
        let decodeFailure = try await send("Playback fallback")
        try await wait("playback fallback") { try await status(decodeFailure) == "spoken" }
        assert(speech.spoken.last == "Playback fallback")
        speech.failAudio = false
        _ = try await post("/test/mode", ["mode": "invalid"])
        let invalid = try await send("Invalid audio fallback")
        try await wait("invalid WAV fallback") { try await status(invalid) == "spoken" }
        assert(speech.spoken.last == "Invalid audio fallback")
        print("PASS: Kokoro WAV playback, invalid audio and playback-error fallback")

        listener.useKokoro = false
        speech.hold = true
        let interrupted = try await send("Keep playing during reconnect")
        try await wait("speech started") { speech.pending != nil }
        let statusDuringPlayback = try await status(interrupted)
        assert(statusDuringPlayback == "queued")
        let countBeforeDrop = speech.spoken.count
        _ = try await post("/test/drop", [:])
        try await wait("network disconnect") { listener.connection != "Listening" }
        try await wait("automatic reconnect") { listener.connection == "Listening" }
        assert(speech.spoken.count == countBeforeDrop)
        speech.release()
        try await wait("receipt after reconnect") { try await status(interrupted) == "spoken" }
        print("PASS: no early acknowledgement; reconnect during playback does not repeat speech")

        let paused = try await send("Replay after pause")
        try await wait("speech before pause") { speech.pending != nil }
        assert(listener.messages.first?.id == paused)
        listener.pause()
        assert(listener.connected && !listener.listening && listener.mode == "away")
        let statusAfterPause = try await status(paused)
        assert(statusAfterPause == "queued")
        speech.hold = false
        listener.start()
        try await wait("replay after resume") { try await status(paused) == "spoken" }
        print("PASS: pause cancels playback and retains queued delivery for resume")

        listener.stop()
        _ = try await post("/test/requeue", ["id": paused, "deviceId": credentials.deviceId])
        let speechAfterRelaunch = FakeSpeech()
        listener = Listener(credentials: credentials, output: speechAfterRelaunch, receiptDirectory: root, defaults: settings,
                            isMicrophoneInUse: externalInput, timing: timing)
        listener.start()
        try await wait("durable receipt replay") { try await status(paused) == "spoken" }
        assert(speechAfterRelaunch.spoken.isEmpty && speechAfterRelaunch.audioCount == 0)
        print("PASS: persisted receipts suppress repeated playback after relaunch")

        _ = try await post("/test/clock", ["offset": -10000])
        let expired = try await send("Expired at the client", ttl: 1)
        try await wait("expiry receipt") { try await status(expired) == "expired" }
        assert(speechAfterRelaunch.spoken.isEmpty)
        _ = try await post("/test/clock", ["offset": 0])
        speechAfterRelaunch.failSpeech = true
        let failed = try await send("Fail macOS speech")
        try await wait("failed receipt") { try await status(failed) == "failed" }
        print("PASS: expired messages are skipped; speech failures produce failed receipts")

        listener.stop()
        let originalIDs = listener.messages.map(\.id)
        assert(originalIDs == [failed, expired, paused, interrupted, invalid, decodeFailure, kokoro, fallback])
        let recorded = listener.messages.first { $0.id == kokoro }!
        assert(recorded.projectId == "p1" && recorded.projectName == "Audio")
        assert(recorded.threadTitle == "Mac build" && recorded.threadId == "thread-1")
        assert(recorded.threadURL?.absoluteString == "t3code://threads/mac%3A1/thread-1", "Links must survive a relaunch")
        assert(listener.historyError.isEmpty && !listener.mute.enabled)
        speechAfterRelaunch.failSpeech = false
        listener.useKokoro = true
        listener.replay(recorded)
        try await wait("offline cached replay") { listener.replayID == nil }
        assert(speechAfterRelaunch.audioCount == 1 && speechAfterRelaunch.spoken.count == 1)
        speechAfterRelaunch.failAudio = true
        listener.replay(recorded)
        try await wait("damaged cache fallback") { listener.replayID == nil }
        assert(speechAfterRelaunch.spoken.last == recorded.text)
        listener.replay(listener.messages[0])
        try await wait("replay failed delivery") { listener.replayID == nil }
        let unchanged = try await status(failed)
        assert(unchanged == "failed" && speechAfterRelaunch.spoken.last == "Fail macOS speech")
        assert(listener.messages.map(\.id) == originalIDs && !listener.listening)
        print("PASS: persisted metadata, no duplicate rows, paused replay, cache fallback, unchanged receipts")

        listener.useKokoro = false
        speechAfterRelaunch.hold = true
        listener.toggleReplay(recorded)
        try await wait("replay started") { speechAfterRelaunch.pending != nil }
        assert(listener.replayID == recorded.id)
        let other = listener.messages[0]
        listener.toggleReplay(other)
        try await wait("switch replay") { speechAfterRelaunch.pending != nil }
        assert(listener.replayID == other.id && speechAfterRelaunch.spoken.last == other.text)
        listener.toggleReplay(other)
        assert(listener.replayID == nil && speechAfterRelaunch.pending == nil)
        listener.replay(recorded)
        try await wait("second replay started") { speechAfterRelaunch.pending != nil }
        listener.start()
        let priority = try await send("Incoming takes priority")
        try await wait("live preemption") { speechAfterRelaunch.spoken.last == "Incoming takes priority" }
        assert(listener.replayID == nil && listener.active?.id == priority)
        assert(listener.playouts.map(\.id) == [priority, paused, interrupted, invalid, decodeFailure],
               "Playouts must hold the live message and leave out failed and expired ones")
        listener.replay(recorded)
        listener.stopReplay()
        assert(listener.replayID == nil && speechAfterRelaunch.pending != nil)
        speechAfterRelaunch.release()
        try await wait("preemption receipt") { try await status(priority) == "spoken" }
        assert(listener.messages.map(\.id) == [priority] + originalIDs)
        print("PASS: stop replay, live notifications take priority, closing details preserves live speech")
        func serverMode() async throws -> String? {
            var request = URLRequest(url: URL(string: url + "/v1/devices")!)
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            let (data, _) = try await URLSession.shared.data(for: request)
            let result = try JSONSerialization.jsonObject(with: data) as! [String: Any]
            return (result["devices"] as! [[String: Any]]).first?["mode"] as? String
        }
        try await wait("default Mac only") { try await serverMode() == "mac-only" }
        listener.macOnly = false
        try await wait("both speakers") { try await serverMode() == "both" }
        listener.macOnly = true
        try await wait("restore Mac only") { try await serverMode() == "mac-only" }
        try await checkControl(listener, root: root)
        try await wait("both speakers after CLI resume") { try await serverMode() == "both" }
        listener.macOnly = true
        listener.locked = true
        try await wait("lock handoff") { try await serverMode() == "away" }
        let count = speechAfterRelaunch.spoken.count
        let locked = try await post("/v1/messages", ["text": "While locked"])["id"] as! String
        try await wait("silent history receipt") { try await status(locked) == "silent" }
        assert(listener.messages.first?.id == locked && speechAfterRelaunch.spoken.count == count)
        listener.stop()
        try await wait("offline") { try await serverMode() == nil }
        let asleep = try await post("/v1/messages", ["text": "During sleep"])["id"] as! String
        listener.start()
        try await wait("still locked after wake") { try await serverMode() == "away" }
        try await wait("history on wake") { try await status(asleep) == "silent" }
        listener.locked = false
        try await wait("unlock restores Mac only") { try await serverMode() == "mac-only" }
        assert(listener.messages.first?.id == asleep && speechAfterRelaunch.spoken.count == count)
        speechAfterRelaunch.hold = false
        let back = try await post("/v1/messages", ["text": "Back at desk"])["id"] as! String
        try await wait("speaker restored") { try await status(back) == "spoken" }
        assert(speechAfterRelaunch.spoken.count == count + 1)
        print("PASS: live routing, lock, silent history, sleep, wake and unlock")

        recording.insert(20)
        speechAfterRelaunch.hold = true
        let waiting = try await send("Wait for microphone")
        try await wait("wait for microphone") { listener.active?.id == waiting && listener.activity.contains("Microphone in use") }
        let queued = try await status(waiting)
        assert(queued == "queued" && listener.messages.first?.id == waiting)
        assert(speechAfterRelaunch.spoken.count == count + 1)
        recording.remove(20)
        try await wait("start after recording") { speechAfterRelaunch.pending != nil }
        recording.insert(20)
        try await wait("pause macOS voice") { speechAfterRelaunch.paused }
        let midSpeech = try await status(waiting)
        assert(midSpeech == "queued")
        recording.insert(30)
        recording.remove(20)
        // Longer than the gap that ends a recording.
        try await Task.sleep(for: .milliseconds(200))
        assert(speechAfterRelaunch.paused)
        recording.remove(30)
        try await wait("resume macOS voice") { !speechAfterRelaunch.paused }
        assert(speechAfterRelaunch.spoken.count == count + 2)
        speechAfterRelaunch.release()
        try await wait("receipt after recording") { try await status(waiting) == "spoken" }

        listener.useKokoro = true
        _ = try await post("/test/mode", ["mode": "valid"])
        speechAfterRelaunch.failAudio = false
        let audioBefore = speechAfterRelaunch.audioCount
        let duringAudio = try await send("Pause Kokoro")
        try await wait("start Kokoro") { speechAfterRelaunch.pending != nil }
        recording.insert(20)
        try await wait("pause Kokoro") { speechAfterRelaunch.paused }
        recording.remove(20)
        try await wait("resume Kokoro") { !speechAfterRelaunch.paused }
        speechAfterRelaunch.release()
        try await wait("Kokoro after recording") { try await status(duringAudio) == "spoken" }
        assert(speechAfterRelaunch.audioCount == audioBefore + 1)

        recording.insert(20)
        _ = try await post("/test/clock", ["offset": -800])
        let stale = try await send("Expire during recording", ttl: 1)
        _ = try await post("/test/clock", ["offset": 0])
        try await wait("expiry during recording") { try await status(stale) == "expired" }
        assert(speechAfterRelaunch.audioCount == audioBefore + 1 && speechAfterRelaunch.spoken.count == count + 2)
        listener.replay(recorded)
        try await wait("replay waiting") { listener.activity.contains("Microphone in use") }
        listener.stopReplay()
        recording.remove(20)
        assert(listener.replayID == nil && speechAfterRelaunch.pending == nil)
        print("PASS: microphone use delays, pauses and resumes both voices, preserves receipts, skips expiry and allows replay cancellation")

        let current = try await send("Skip now", ttl: 300)
        try await wait("Kokoro playing") { speechAfterRelaunch.pending != nil }
        assert(listener.waiting == 0, "The current message must not count")
        let next = try await send("Skip next", ttl: 30)
        let last = try await send("Skip last", ttl: 600)
        try await wait("queue count") { listener.waiting == 2 }
        let started = speechAfterRelaunch.audioCount
        let spoken = speechAfterRelaunch.spoken
        await listener.skipQueue()
        assert(listener.active == nil && listener.activity.isEmpty && speechAfterRelaunch.pending == nil)
        try await wait("skip empties the queue") { listener.waiting == 0 }
        assert(listener.listening && listener.connection == "Listening" && listener.macOnly)
        speechAfterRelaunch.hold = false
        // Server timestamps have millisecond precision.
        try await Task.sleep(for: .milliseconds(2))
        let fresh = try await send("Play after skip")
        try await wait("new audio after skip") { try await status(fresh) == "spoken" }
        for id in [current, next, last] {
            let receipt = try await status(id)
            assert(receipt == "silent")
        }
        assert(listener.messages.prefix(4).map(\.id) == [fresh, last, next, current])
        assert(speechAfterRelaunch.audioCount == started + 1 && speechAfterRelaunch.spoken == spoken)
        let playouts = listener.playouts.map(\.id)
        assert(playouts == [fresh, duringAudio, waiting, back, priority], "Playouts must leave out skipped and silent messages")
        print("PASS: skip stops Kokoro, drains mixed TTLs to history, and leaves new speech enabled")

        recording.insert(20)
        let blocked = try await send("Skip while recording")
        try await wait("speech held for input") { listener.activity.contains("Microphone in use") }
        let backlog = try await send("Queued across reconnect")
        _ = try await post("/test/drop", [:])
        try await wait("offline before skip") { listener.connection != "Listening" }
        assert(listener.waiting == 0)
        try await wait("queue count after reconnect") { listener.waiting == 1 }
        await listener.skipQueue()
        assert(listener.activity.isEmpty && listener.listening)
        listener.stop()
        recording.remove(20)
        listener = Listener(credentials: credentials, output: speechAfterRelaunch, receiptDirectory: root, defaults: settings,
                            isMicrophoneInUse: externalInput, timing: timing)
        listener.start()
        for id in [blocked, backlog] {
            try await wait("skip survives relaunch") { try await status(id) == "silent" }
        }
        assert(speechAfterRelaunch.audioCount == started + 1 && speechAfterRelaunch.spoken == spoken)
        listener.stop()
        speechAfterRelaunch.hold = true
        listener.replay(recorded)
        try await wait("replay while paused") { speechAfterRelaunch.pending != nil }
        await listener.skipQueue()
        assert(!listener.listening && listener.replayID == nil && speechAfterRelaunch.pending == nil)
        print("PASS: skip during microphone use and disconnect survives restart, and stops manual replay while paused")
        let phoneCode = try await post("/v1/pairing", [:])["code"] as! String
        let phone = try await API().pair(url: url, code: phoneCode, name: "Phone")
        _ = try await post("/test/playback", ["mac": credentials.deviceId, "phone": phone.deviceId])
        var request = URLRequest(url: URL(string: url.replacingOccurrences(of: "http:", with: "ws:") + "/v1/listen")!)
        request.setValue("Bearer \(phone.token)", forHTTPHeaderField: "Authorization")
        request.setValue("android", forHTTPHeaderField: "X-Audio-Mode")
        request.setValue("1", forHTTPHeaderField: "X-Audio-Controls")
        let remote = URLSession.shared.webSocketTask(with: request)
        remote.resume()
        func snapshot() async throws -> [String: Any] {
            while case .string(let frame) = try await remote.receive() {
                let state = try JSONSerialization.jsonObject(with: Data(frame.utf8)) as! [String: Any]
                if state["type"] as? String == "playback-state" && state["online"] as? Bool == true { return state }
            }
            throw ClientError.message("Expected a text frame")
        }
        func change(_ control: String, _ value: Bool, _ state: [String: Any]) async throws -> [String: Any] {
            let frame: [String: Any] = ["type": "set-playback", "revision": state["revision"]!, "control": control, "value": value]
            let data = try JSONSerialization.data(withJSONObject: frame)
            try await remote.send(.string(String(decoding: data, as: UTF8.self)))
            return try await snapshot()
        }
        listener.start()
        let initial = try await snapshot()
        let stopped = try await change("paused", true, initial)
        assert(stopped["paused"] as? Bool == true && !listener.listening && listener.connected)
        let shared = try await change("macOnly", false, stopped)
        assert(!listener.macOnly && shared["macOnly"] as? Bool == false && listener.mode == "away")
        let resumed = try await change("paused", false, shared)
        assert(listener.listening && listener.mode == "both" && resumed["paused"] as? Bool == false)
        listener.macOnly = true
        let local = try await snapshot()
        assert(local["macOnly"] as? Bool == true)
        listener.pause()
        _ = try await snapshot()
        _ = try await post("/test/drop", [:])
        try await wait("paused socket drops") { !listener.connected }
        try await wait("paused socket reconnects") { listener.connected }
        assert(!listener.listening && listener.mode == "away")
        listener.stop()
        remote.cancel(with: .goingAway, reason: nil)
        print("PASS: live phone pause, Mac only, resume, local change and paused reconnect")
        try await checkHistory(root)

        let store = try ReceiptStore(deviceId: UUID().uuidString, directory: root)
        for index in 0..<205 { try store.save(Receipt(id: "\(index)", status: "spoken", error: nil)) }
        assert(store.get("0") == nil && store.get("204") != nil)
        for invalidURL in ["http://example.com", "https://user:secret@example.com", "https://example.com/path", "https://example.com?token=secret"] {
            do { _ = try API.serverURL(invalidURL); fatalError("Accepted invalid URL") } catch {}
        }
        print("PASS: receipt retention and server URL validation")
        print("All macOS integration checks passed.")
    }
}
