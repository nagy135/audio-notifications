import Foundation
import Security

@main struct SigningProbe {
    static func main() {
        do {
            try run()
        } catch {
            FileHandle.standardError.write(Data((error.localizedDescription + "\n").utf8))
            exit(1)
        }
    }

    static func run() throws {
        let id = CommandLine.arguments[1]
        if CommandLine.arguments.last == "unauthorized" {
            do {
                _ = try CredentialStore.load()
                exit(4)
            } catch let error as NSError where error.domain == NSCocoaErrorDomain &&
                [NSXPCConnectionInterrupted, NSXPCConnectionInvalid].contains(error.code) {
                return
            }
        }
        if CommandLine.arguments.last == "cleanup" {
            var status = errSecInternalComponent
            try CredentialStore.withService { service in
                service.save(Data()) { status = $0 }
            }
            guard status == errSecSuccess else { exit(1) }
            return
        }
        #if UPDATE
        guard try CredentialStore.load()?.token == id else { exit(2) }
        #else
        try CredentialStore.save(Credentials(url: "https://example.invalid", deviceId: id, token: id))
        #endif
    }
}
