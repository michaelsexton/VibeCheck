#if canImport(Darwin)
import Foundation
import Security

enum AppleKeychain: SecretStoring {
    private static func query(_ service: String) -> [CFString: Any] { [
        kSecClass: kSecClassGenericPassword,
        kSecAttrService: service,
        kSecAttrAccount: "service-credentials",
    ] }

    static func load(_ service: String) throws -> Data? {
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query(service).merging([kSecReturnData: true]) { $1 } as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data else { throw error(status) }
        return data
    }

    static func save(_ data: Data, for service: String) throws {
        var status = SecItemUpdate(query(service) as CFDictionary, [kSecValueData: data] as CFDictionary)
        if status == errSecItemNotFound {
            status = SecItemAdd(query(service).merging([kSecValueData: data]) { $1 } as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw error(status) }
    }

    private static func error(_ status: OSStatus) -> ServiceError {
        ServiceError("Keychain: \(SecCopyErrorMessageString(status, nil) as String? ?? "error \(status)")")
    }
}
#endif
