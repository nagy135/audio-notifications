import Foundation

/// The helper owns the file until this process closes the pipe, even on a crash.
@MainActor final class NotificationMarker {
    private let helper = Process()
    private let lifetime = Pipe()
    private let path = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(".cache/audio-notify-toggle-enabled").path
    private var stopping = false

    func start(onFailure: @escaping (String) -> Void) {
        guard let executable = Bundle.main.url(forAuxiliaryExecutable: "ToggleMarker") else {
            onFailure("The notification marker helper is missing.")
            return
        }
        let ready = Pipe()
        helper.executableURL = executable
        helper.arguments = [path]
        helper.standardInput = lifetime
        helper.standardOutput = ready
        do {
            try helper.run()
            guard ready.fileHandleForReading.readData(ofLength: 1) == Data([1]) else {
                onFailure("Could not enable automatic notifications. Check for another instance or a problem writing to ~/.cache.")
                return
            }
        } catch {
            onFailure(error.localizedDescription)
            return
        }
        helper.terminationHandler = { [weak self] _ in
            DispatchQueue.main.async {
                guard let self, !self.stopping else { return }
                // A failed helper may leave a file. Never unlink another instance's locked marker.
                let fd = open(self.path, O_WRONLY | O_NOFOLLOW | O_EXLOCK | O_NONBLOCK)
                if fd >= 0 {
                    unlink(self.path)
                    close(fd)
                }
                onFailure("Automatic notifications stopped. Reopen Audio Notifications to enable them again.")
            }
        }
    }

    func stop() {
        stopping = true
        lifetime.fileHandleForWriting.closeFile()
        if helper.isRunning { helper.waitUntilExit() }
    }
}
