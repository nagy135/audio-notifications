import Foundation

/// One JSON argument array and one reply per connection. Only the Mac user's
/// processes (including SSH sessions) can enter the socket directory.
final class ControlSocket {
    typealias Handler = @MainActor ([String]) throws -> [String: Any]
    private let source: DispatchSourceRead
    private let path: String
    private let lock: Int32

    static let directory = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(".cache/audio-notifications")

    private static func address(_ path: String) throws -> sockaddr_un {
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        guard path.utf8.count < MemoryLayout.size(ofValue: address.sun_path) else {
            throw ClientError.message("Control socket path is too long.")
        }
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: path.utf8) }

        return address
    }

    private static func stream(_ fd: Int32, timeout seconds: Int) throws -> FileHandle {
        var timeout = timeval(tv_sec: seconds, tv_usec: 0)
        var one: Int32 = 1
        let size = socklen_t(MemoryLayout<timeval>.size)
        guard fcntl(fd, F_SETFL, 0) == 0,
              setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size)) == 0,
              setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, size) == 0,
              setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &timeout, size) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        return FileHandle(fileDescriptor: fd, closeOnDealloc: false)
    }

    private static func sameUser(_ fd: Int32) -> Bool {
        var uid: uid_t = 0, gid: gid_t = 0
        return getpeereid(fd, &uid, &gid) == 0 && uid == geteuid()
    }

    /// nil means no listener. Never retry a command after sending any bytes.
    static func request(_ args: [String], directory: URL) throws -> [String: Any]? {
        var address = try address(directory.appendingPathComponent("control.sock").path)
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        defer { close(fd) }
        let stream = try stream(fd, timeout: 5)
        let result = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        if result != 0 {
            if errno == ENOENT || errno == ECONNREFUSED { return nil }
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        guard sameUser(fd) else { throw POSIXError(.EACCES) }
        try stream.write(contentsOf: JSONEncoder().encode(args))
        shutdown(fd, SHUT_WR)
        guard let data = try stream.readToEnd(),
              let reply = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw ClientError.message("App closed the connection without a reply.")
        }
        if let message = reply["error"] as? String { throw ClientError.message(message) }
        return reply
    }

    init(directory: URL, handle: @escaping Handler, quit: @escaping @MainActor () -> Void) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        var info = stat()
        guard lstat(directory.path, &info) == 0, info.st_uid == geteuid(),
              info.st_mode & S_IFMT == S_IFDIR, info.st_mode & 0o077 == 0 else {
            throw ClientError.message("Control directory must be private and owned by you.")
        }
        let path = directory.appendingPathComponent("control.sock").path
        var address = try Self.address(path)

        // Only the lock owner may replace a stale socket after a crash.
        let lock = open(directory.appendingPathComponent("lock").path,
                        O_WRONLY | O_CREAT | O_NOFOLLOW | O_EXLOCK | O_NONBLOCK | O_CLOEXEC, 0o600)
        guard lock >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        do {
            guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
            if lstat(path, &info) == 0 {
                guard info.st_mode & S_IFMT == S_IFSOCK else { throw POSIXError(.EEXIST) }
                unlink(path)
            }
            let bound = withUnsafePointer(to: &address) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
                }
            }
            guard bound == 0, fcntl(fd, F_SETFL, O_NONBLOCK) == 0, listen(fd, 16) == 0 else {
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
        } catch {
            if fd >= 0 { close(fd) }
            close(lock)
            throw error
        }
        self.path = path
        self.lock = lock
        let queue = DispatchQueue(label: "local.audio-notifications.control")
        source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        source.setCancelHandler { close(fd) }
        source.setEventHandler {
            let client = accept(fd, nil, nil)
            guard client >= 0 else { return }
            defer { close(client) }
            guard Self.sameUser(client) else { return }
            Self.serve(client, handle: handle, quit: quit)
        }
        source.resume()
    }

    deinit {
        source.cancel()
        unlink(path)
        close(lock)
    }

    // Bound a stalled or malformed client without ever blocking the UI thread.
    private static func serve(_ client: Int32, handle: Handler, quit: @escaping @MainActor () -> Void) {
        guard let stream = try? stream(client, timeout: 2) else { return }
        var shouldQuit = false
        let reply: [String: Any]
        do {
            var data = Data()
            while let chunk = try stream.read(upToCount: 4096), !chunk.isEmpty {
                data.append(chunk)
                guard data.count <= 4096 else { throw ClientError.message("Request too large.") }
            }
            let args = try JSONDecoder().decode([String].self, from: data)
            reply = try DispatchQueue.main.sync { try handle(args) }
            shouldQuit = args == ["quit"]
        } catch {
            reply = ["error": error.localizedDescription]
        }
        if let data = try? JSONSerialization.data(withJSONObject: reply) {
            try? stream.write(contentsOf: data)
        }
        if shouldQuit { DispatchQueue.main.async { quit() } }
    }
}
