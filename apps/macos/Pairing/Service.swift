import Foundation
import Security

@main final class PairingService: NSObject, NSXPCListenerDelegate, PairingAccess {
    static func main() {
        #if PAIRING_TEST
        guard SecKeychainSetUserInteractionAllowed(false) == errSecSuccess else { exit(3) }
        #endif
        let service = PairingService()
        let listener = NSXPCListener.service()
        listener.delegate = service
        withExtendedLifetime(service) { listener.resume() }
    }

    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection connection: NSXPCConnection) -> Bool {
        guard let requirement = PairingIdentity.requirement(for: PairingIdentity.app) else { return false }
        connection.setCodeSigningRequirement(requirement)
        connection.exportedInterface = NSXPCInterface(with: PairingAccess.self)
        connection.exportedObject = self
        connection.resume()
        return true
    }

    #if PAIRING_TEST
    private static let account = Bundle.main.object(forInfoDictionaryKey: "TestAccount") as! String
    #else
    private static let account = "paired-device"
    #endif

    private let query: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: PairingIdentity.app,
        kSecAttrAccount as String: PairingService.account
    ]

    func load(reply: @escaping (Data?, Int32) -> Void) {
        var request = query
        request[kSecReturnData as String] = true
        request[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(request as CFDictionary, &result)
        reply(result as? Data, status)
    }

    func save(_ data: Data, reply: @escaping (Int32) -> Void) {
        #if PAIRING_TEST
        if data.isEmpty {
            reply(SecItemDelete(query as CFDictionary))
            return
        }
        #endif
        var status = SecItemUpdate(query as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if status == errSecItemNotFound {
            var item = query
            item[kSecValueData as String] = data
            item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            status = SecItemAdd(item as CFDictionary, nil)
        }
        reply(status)
    }
}
