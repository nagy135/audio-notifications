import Foundation

extension Listener {
    /// Run on the main actor so the UI, routing and reply see the same change.
    func control(_ args: [String]) throws -> [String: Any] {
        switch args {
        case ["status"], ["quit"]: break
        case ["pause"], ["resume"]:
            guard credentials != nil else { throw ClientError.message("Pair this Mac first.") }
            if args[0] == "resume" { start() }
            else if listening { stop() }
        case ["mac-only", "on"], ["mac-only", "off"]:
            let value = args[1] == "on"
            if macOnly != value { macOnly = value }
        case ["kokoro", "on"], ["kokoro", "off"]:
            useKokoro = args[1] == "on"
        case ["mute-others", "on"], ["mute-others", "off"]:
            guard SpeechMute.supported || args[1] == "off" else {
                throw ClientError.message("Muting other apps requires macOS 14.2 or newer.")
            }
            mute.enabled = args[1] == "on"
        case ["stop-replay"]: stopReplay()
        case _ where args.first == "replay" && args.count == 2:
            guard active == nil else { throw ClientError.message("A live notification is playing.") }
            guard let item = args[1] == "latest" ? messages.first : messages.first(where: { $0.id == args[1] }) else {
                throw ClientError.message("Message not found.")
            }
            if replayID != item.id { replay(item) }
        case _ where args.first == "history" && args.count == 2:
            guard let count = Int(args[1]), (1...100).contains(count) else {
                throw ClientError.message("History count must be between 1 and 100.")
            }
            let formatter = ISO8601DateFormatter()
            return ["messages": messages.prefix(count).map { item in
                ["id": item.id, "receivedAt": formatter.string(from: item.receivedAt),
                 "text": item.text, "thread": item.threadTitle ?? "", "project": item.projectName ?? ""]
            }]
        default: throw ClientError.message("Invalid command or arguments. See audio-notifications --help.")
        }
        var state: [String: Any] = [
            "running": true, "pid": getpid(), "paired": credentials != nil,
            "listening": listening, "connected": connection == "Listening", "connection": connection,
            "locked": locked, "macOnly": macOnly, "kokoro": useKokoro,
            "muteOthers": mute.enabled, "mutingOthers": mute.active,
            "activity": activity, "messageCount": messages.count,
            "warnings": [error, mute.warning, historyError, replayError].filter { !$0.isEmpty }
        ]
        if connection == "Listening" { state["mode"] = mode }
        state["replayID"] = replayID
        state["notificationID"] = active?.id
        return state
    }
}
