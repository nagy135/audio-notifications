import Foundation

@objc protocol PairingAccess {
    func load(reply: @escaping (Data?, Int32) -> Void)
    func save(_ data: Data, reply: @escaping (Int32) -> Void)
}

enum PairingIdentity {
    #if PAIRING_TEST
    static let app = "local.audio-notifications.signing-test"
    #else
    static let app = "local.audio-notifications.macos"
    #endif
    static let service = app + ".pairing"

    // Each peer gets the certificate fingerprint from its own signed bundle.
    static func requirement(for identifier: String) -> String? {
        guard let pin = Bundle.main.object(forInfoDictionaryKey: "PairingSigner") as? String,
              pin.count == 40, pin.allSatisfy({ $0.isHexDigit }) else {
            return nil
        }
        return "identifier \"\(identifier)\" and certificate leaf = H\"\(pin)\""
    }
}
