import Foundation
import Security

struct Credentials: Codable {
    let url: String
    let deviceId: String
    let token: String
}

struct Receipt: Codable {
    let type = "ack"
    enum CodingKeys: String, CodingKey { case type, id, status, error }
    let id: String
    let status: String
    let error: String?
}

enum ClientError: LocalizedError {
    case message(String)
    var errorDescription: String? {
        if case .message(let message) = self { return message }
        return nil
    }
}

enum CredentialStore {
    // Keep the Keychain reader unchanged across UI and listener updates.
    static func withService(_ perform: (PairingAccess) -> Void) throws {
        let connection = NSXPCConnection(serviceName: PairingIdentity.service)
        guard let requirement = PairingIdentity.requirement(for: PairingIdentity.service) else {
            throw ClientError.message("Missing pairing service signing identity.")
        }
        connection.setCodeSigningRequirement(requirement)
        connection.remoteObjectInterface = NSXPCInterface(with: PairingAccess.self)
        connection.resume()
        defer { connection.invalidate() }
        var failure: Error?
        let proxy = connection.synchronousRemoteObjectProxyWithErrorHandler { failure = $0 }
        guard let service = proxy as? PairingAccess else {
            throw ClientError.message("Pairing service unavailable.")
        }
        perform(service)
        if let failure { throw failure }
    }

    static func load() throws -> Credentials? {
        var data: Data?
        var status = errSecInternalComponent
        try withService { service in
            service.load { data = $0; status = $1 }
        }
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data else {
            throw ClientError.message("Could not read pairing from Keychain (\(status)).")
        }
        return try JSONDecoder().decode(Credentials.self, from: data)
    }

    static func save(_ credentials: Credentials) throws {
        let data = try JSONEncoder().encode(credentials)
        var status = errSecInternalComponent
        try withService { service in
            service.save(data) { status = $0 }
        }
        guard status == errSecSuccess else {
            throw ClientError.message("Could not save pairing in Keychain (\(status)).")
        }
    }
}

final class ReceiptStore {
    private let file: URL
    var directory: URL { file.deletingLastPathComponent() }
    private var receipts: [Receipt]

    init(deviceId: String, directory: URL? = nil) throws {
        let root = directory ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Audio Notifications", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        // IDs come from the server; do not allow them to create paths outside our directory.
        guard UUID(uuidString: deviceId) != nil else { throw ClientError.message("Invalid device ID.") }
        file = root.appendingPathComponent("receipts-\(deviceId).json")
        if FileManager.default.fileExists(atPath: file.path) {
            receipts = try JSONDecoder().decode([Receipt].self, from: Data(contentsOf: file))
        } else {
            receipts = []
        }
    }

    func get(_ id: String) -> Receipt? { receipts.first { $0.id == id } }
    var spokenIDs: Set<String> { Set(receipts.lazy.filter { $0.status == "spoken" }.map(\.id)) }

    func save(_ receipt: Receipt) throws {
        var next = receipts.filter { $0.id != receipt.id }
        next.append(receipt)
        next = Array(next.suffix(200))
        try JSONEncoder().encode(next).write(to: file, options: .atomic)
        receipts = next
    }
}
