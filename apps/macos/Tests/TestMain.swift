import Foundation

/// One binary for every suite, so the shared sources compile once.
@main struct TestMain {
    @MainActor static func main() async throws {
        if let args = ControlCLI.arguments {
            let root = URL(fileURLWithPath: ProcessInfo.processInfo.environment["HOME"]!)
            ControlCLI.run(args, directory: root.appendingPathComponent(".cache/audio-notifications"))
        }
        setvbuf(stdout, nil, _IOLBF, 0)
        switch CommandLine.arguments[1] {
        case "tab": EdgeTabTests.main()
        case "screen": ScreenTests.main()
        case "listener": try await Integration.main()
        default: fatalError("Unknown suite")
        }
    }
}
