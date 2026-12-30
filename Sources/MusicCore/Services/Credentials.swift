import Foundation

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

/// Keeps the credentials in the system's own store for secrets.
public enum Keychain {
    private static let service = "VibeCheck", earlierService = "MusicLibrary"

    public static func load() throws -> Credentials {
        if let found = try load(service) { return found }
        // From before the app was renamed.
        guard let earlier = try load(earlierService) else { return Credentials() }
        try save(earlier)
        return earlier
    }

    private static func load(_ service: String) throws -> Credentials? {
        try SecretStore.load(service).map { try JSONDecoder().decode(Credentials.self, from: $0) }
    }

    public static func save(_ credentials: Credentials) throws {
        try SecretStore.save(JSONEncoder().encode(credentials), for: service)
    }
}
