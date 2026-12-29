import Foundation
import Security

public struct Credentials: Codable, Sendable, Equatable {
    public struct LastFM: Codable, Sendable, Equatable {
        public var apiKey = ""
        public var secret = ""
        public var sessionKey: String?
        public var username: String?
        public init() {}
    }

    public struct MusicBrainz: Codable, Sendable, Equatable {
        public var clientID = ""
        public var clientSecret = ""
        public var accessToken: String?
        public var refreshToken: String?
        public var expires: Date?
        public var username: String?
        public init() {}
    }

    public var lastFM = LastFM()
    public var musicBrainz = MusicBrainz()
    public init() {}
}

public enum Keychain {
    private static let service = "VibeCheck", earlierService = "MusicLibrary"

    private static func query(_ service: String = service) -> [CFString: Any] { [
        kSecClass: kSecClassGenericPassword,
        kSecAttrService: service,
        kSecAttrAccount: "service-credentials",
    ] }

    public static func load() throws -> Credentials {
        if let found = try load(service) { return found }
        // From before the app was renamed.
        guard let earlier = try load(earlierService) else { return Credentials() }
        try save(earlier)
        return earlier
    }

    private static func load(_ service: String) throws -> Credentials? {
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query(service).merging([kSecReturnData: true]) { $1 } as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data else { throw error(status) }
        return try JSONDecoder().decode(Credentials.self, from: data)
    }

    public static func save(_ credentials: Credentials) throws {
        let data = try JSONEncoder().encode(credentials)
        var status = SecItemUpdate(query() as CFDictionary, [kSecValueData: data] as CFDictionary)
        if status == errSecItemNotFound {
            status = SecItemAdd(query().merging([kSecValueData: data]) { $1 } as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw error(status) }
    }

    private static func error(_ status: OSStatus) -> ServiceError {
        ServiceError("Keychain: \(SecCopyErrorMessageString(status, nil) as String? ?? "error \(status)")")
    }
}
