import AppKit

@MainActor enum ControlCLI {
    static var arguments: [String]? {
        let args = CommandLine.arguments
        if args.dropFirst().first == "--cli" { return Array(args.dropFirst(2)) }
        if (args[0] as NSString).lastPathComponent == "audio-notifications" {
            return Array(args.dropFirst())
        }
        return nil
    }

    private static let usage = """
    Usage: audio-notifications COMMAND [VALUE]

      status                  Read state without launching the app (default)
      start                   Launch in the background if stopped
      quit                    Quit and wait for the process to exit
      pause | resume          Stop or start listening
      mac-only on|off         Route broadcasts to this Mac alone while unlocked
      kokoro on|off           Use Kokoro or the built-in voice
      mute-others on|off      Silence other apps during speech
      edge-tab minimize|restore
      edge-tab history        Open or close the recent playouts
      show | hide             Show or hide the main window
      history [1-100]         Return recent messages, newest first (default 10)
      replay latest|ID        Play a saved message
      stop-replay             Stop a replay without interrupting live speech

    Prints JSON. Only start launches the app. The three switches and edge-tab
    minimize|restore can also be set while stopped. Pause lasts until resume or the next launch.
    """

    static func run(_ args: [String], directory: URL = ControlSocket.directory) -> Never {
        if [["help"], ["--help"], ["-h"]].contains(args) {
            print(usage)
            exit(0)
        }
        do {
            var command = args.isEmpty ? ["status"] : args
            if command == ["history"] { command.append("10") }
            var result = try execute(command, directory: directory)
            if result["running"] != nil {
                let marker = directory.deletingLastPathComponent().appendingPathComponent("audio-notify-toggle-enabled")
                result["automaticNotifications"] = FileManager.default.fileExists(atPath: marker.path)
            }
            let data = try JSONSerialization.data(withJSONObject: result, options: [.prettyPrinted, .sortedKeys])
            print(String(decoding: data, as: UTF8.self))
            exit(0)
        } catch {
            FileHandle.standardError.write(Data("audio-notifications: \(error.localizedDescription)\n".utf8))
            exit(1)
        }
    }

    private static let identifier = "local.audio-notifications.macos"

    private static func execute(_ args: [String], directory: URL) throws -> [String: Any] {
        let starting = args == ["start"]
        let command = starting ? ["status"] : args
        var reply = try ControlSocket.request(command, directory: directory)
        if reply == nil {
            let running = NSRunningApplication.runningApplications(withBundleIdentifier: identifier)
                .contains { $0.processIdentifier != getpid() }
            if !running && !starting { return try stopped(args) }
            if !running {
                let launch = Process()
                launch.executableURL = URL(fileURLWithPath: "/usr/bin/open")
                launch.arguments = ["-gj", "/Applications/Audio Notifications.app", "--args", "--background"]
                try launch.run()
                launch.waitUntilExit()
                guard launch.terminationStatus == 0 else { throw ClientError.message("Launch failed.") }
            }
            for _ in 0..<100 {
                Thread.sleep(forTimeInterval: 0.05)
                reply = try ControlSocket.request(command, directory: directory)
                if reply != nil { break }
            }
        }
        guard let reply else {
            throw ClientError.message("App control unavailable. Check the installed version and login session.")
        }
        // AppKit finishes hiding and unhiding after the main actor yields.
        // Wait on the client so the GUI remains free to process those events.
        if args == ["show"] || args == ["hide"] {
            let visible = args == ["show"]
            var state = reply
            for _ in 0..<80 {
                if state["windowVisible"] as? Bool == visible { return state }
                Thread.sleep(forTimeInterval: 0.025)
                guard let next = try ControlSocket.request(["status"], directory: directory) else { break }
                state = next
            }
            throw ClientError.message("Could not confirm the requested window visibility.")
        }
        if args == ["quit"], let pid = reply["pid"] as? Int32 {
            for _ in 0..<100 {
                if kill(pid, 0) != 0 && errno == ESRCH { return try stopped(["status"]) }
                Thread.sleep(forTimeInterval: 0.05)
            }
            throw ClientError.message("Timed out waiting for Audio Notifications to quit.")
        }
        return reply
    }

    /// The CLI has no window, Keychain access or listener of its own.
    private static func stopped(_ args: [String]) throws -> [String: Any] {
        // Launching via a symlink can hide the enclosing bundle from Foundation.
        let inBundle = Bundle.main.bundleIdentifier == identifier
        guard let defaults = inBundle ? UserDefaults.standard : UserDefaults(suiteName: identifier) else {
            throw ClientError.message("Cannot read the app preferences.")
        }
        switch args {
        case ["status"], ["quit"]: break
        case ["mac-only", "on"], ["mac-only", "off"]: defaults.set(args[1] == "on", forKey: "macOnly")
        case ["kokoro", "on"], ["kokoro", "off"]: defaults.set(args[1] == "on", forKey: "useKokoro")
        case ["mute-others", "on"], ["mute-others", "off"]:
            guard SpeechMute.supported || args[1] == "off" else {
                throw ClientError.message("Muting other apps requires macOS 14.2 or newer.")
            }
            defaults.set(args[1] == "on", forKey: "muteOtherAudio")
        case ["edge-tab", "minimize"], ["edge-tab", "restore"]:
            defaults.set(args[1] == "minimize", forKey: "edgeTabMinimized")
        default: throw ClientError.message("App stopped. Run audio-notifications start or see --help.")
        }
        return ["running": false, "listening": false, "connected": false, "connection": "Stopped",
                "macOnly": defaults.object(forKey: "macOnly") as? Bool ?? true,
                "kokoro": defaults.object(forKey: "useKokoro") as? Bool ?? true,
                "muteOthers": defaults.bool(forKey: "muteOtherAudio"),
                "edgeTabMinimized": defaults.bool(forKey: "edgeTabMinimized")]
    }
}
