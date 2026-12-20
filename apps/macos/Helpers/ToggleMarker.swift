import Foundation

// The app holds the write end of stdin. EOF also arrives after a crash or force quit.
guard CommandLine.arguments.count == 2 else { exit(1) }
let path = CommandLine.arguments[1]
let file = URL(fileURLWithPath: path)
guard file.lastPathComponent == "audio-notify-toggle-enabled" else { exit(1) }
let cache = file.deletingLastPathComponent()
try FileManager.default.createDirectory(at: cache, withIntermediateDirectories: true)
var watcher: DispatchSourceFileSystemObject?

func holdMarker() {
    // Lock on open so a second launch can't remove the first instance's file.
    let fd = open(path, O_CREAT | O_WRONLY | O_NOFOLLOW | O_EXLOCK | O_NONBLOCK, 0o600)
    guard fd >= 0 else {
        perror(path)
        exit(1)
    }
    let source = DispatchSource.makeFileSystemObjectSource(
        fileDescriptor: fd, eventMask: [.delete, .rename], queue: .main
    )
    source.setEventHandler {
        watcher?.cancel()
        holdMarker()
    }
    source.setCancelHandler { close(fd) }
    watcher = source
    source.resume()
}

holdMarker()
let input = DispatchSource.makeReadSource(fileDescriptor: STDIN_FILENO, queue: .main)
input.setEventHandler {
    if unlink(path) != 0 && errno != ENOENT {
        perror(path)
        exit(1)
    }
    exit(0)
}
input.resume()
FileHandle.standardOutput.write(Data([1]))
dispatchMain()
