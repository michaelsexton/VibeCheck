import CryptoKit
import Foundation

public struct MusicBrainz: Sendable {
    // MusicBrainz allows one request per second per client.
    static let http = HTTPClient(minimumInterval: 1.1)
    static let api = "https://musicbrainz.org/ws/2/"
    private static let redirectPath = "/musicbrainz"
    /// Must be registered as the application's callback URL, character for character.
    public static var redirectURI: String { LoopbackServer.baseURL + redirectPath }

    public struct Relation: Codable, Hashable, Sendable {
        public let kind: String
        public let name: String
        public let mbid: String
    }

    struct Details: Sendable { let genres: [String]; let relations: [Relation] }

    public init() {}

    // MARK: Artist data (no sign-in needed)

    func findArtist(named name: String) async throws -> String? {
        struct Response: Decodable {
            struct Alias: Decodable { let name: String }
            struct Artist: Decodable { let id, name: String; let score: Int; let aliases: [Alias]? }
            let artists: [Artist]
        }
        let quoted = Self.quote(name)
        let url = URL.build(Self.api + "artist", [
            "query": "artist:\(quoted) OR alias:\(quoted)", "fmt": "json", "limit": "10",
        ])
        let wanted = ArtistName.normalize(name)
        let artists = try await Self.http.json(Response.self, URLRequest(url: url)).artists
        // Only accept a real name match; a wrong artist is worse than none.
        return (artists.first { ArtistName.normalize($0.name) == wanted }
            ?? artists.first { ($0.aliases ?? []).contains { ArtistName.normalize($0.name) == wanted } })?.id
    }

    /// Every matching recording, most released first: listening data is split across duplicates of the same song.
    func findRecordings(title: String, artist: String) async throws -> [String] {
        struct Response: Decodable {
            struct Credit: Decodable { let name: String }
            struct Release: Decodable {}
            struct Recording: Decodable {
                let id, title: String
                let credits: [Credit]?
                let releases: [Release]?
                enum CodingKeys: String, CodingKey { case id, title, credits = "artist-credit", releases }
            }
            let recordings: [Recording]
        }
        let url = URL.build(Self.api + "recording", [
            "query": "recording:\(Self.quote(title)) AND artist:\(Self.quote(artist))", "fmt": "json", "limit": "25",
        ])
        let wanted = SongName.key(title: title, artist: artist)
        return try await Self.http.json(Response.self, URLRequest(url: url)).recordings
            .filter { SongName.key(title: $0.title, artist: $0.credits?.first?.name ?? "") == wanted }
            .enumerated().sorted { ($1.element.releases?.count ?? 0, $0.offset) < ($0.element.releases?.count ?? 0, $1.offset) }.map(\.element.id)
    }

    private static func quote(_ text: String) -> String {
        "\"" + text.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }

    func details(mbid: String) async throws -> Details {
        struct Response: Decodable {
            struct Genre: Decodable { let name: String; let count: Int }
            struct Relation: Decodable {
                struct Artist: Decodable { let id, name: String }
                let type, direction: String
                let artist: Artist?
            }
            let genres: [Genre]?
            let relations: [Relation]?
        }
        let url = URL.build(Self.api + "artist/\(mbid)", ["inc": "artist-rels+genres", "fmt": "json"])
        let r = try await Self.http.json(Response.self, URLRequest(url: url))
        var seen: Set<Relation> = []
        let relations = (r.relations ?? []).compactMap { relation -> Relation? in
            guard let artist = relation.artist, !Self.unmusical.contains(relation.type) else { return nil }
            let item = Relation(kind: Self.label(relation.type, backward: relation.direction == "backward"),
                                name: artist.name, mbid: artist.id)
            return seen.insert(item).inserted ? item : nil
        }
        let genres = (r.genres ?? []).sorted { $0.count > $1.count }.prefix(6).map(\.name)
        return Details(genres: Array(genres), relations: relations)
    }

    /// Family links and names borrowed from other artists say nothing about the music.
    private static let unmusical: Set = ["involved with", "married", "sibling", "parent", "named after artist"]

    /// Relationships read differently from each end: a band has members, a person is in bands.
    static func label(_ type: String, backward: Bool) -> String {
        switch type {
        case "member of band": backward ? "Member" : "Member of"
        case "is person": backward ? "Real person" : "Also performs as"
        case "subgroup": backward ? "Subgroup" : "Subgroup of"
        case "founder": backward ? "Founder" : "Founded"
        case "tribute": backward ? "Tribute act" : "Tribute to"
        default: type.prefix(1).uppercased() + type.dropFirst()
        }
    }

    // MARK: Account

    public func signIn(_ credentials: Credentials.MusicBrainz,
                       open: @escaping @Sendable (URL) -> Void) async throws -> Credentials.MusicBrainz {
        let state = LoopbackServer.randomToken(), verifier = LoopbackServer.randomToken()
        let page = URL.build("https://musicbrainz.org/oauth2/authorize", [
            "response_type": "code", "client_id": credentials.clientID, "redirect_uri": Self.redirectURI,
            "scope": "profile collection", "state": state,
            "code_challenge": Self.challenge(for: verifier), "code_challenge_method": "S256",
        ])
        let callback = try await LoopbackServer.waitForCallback(path: Self.redirectPath) { open(page) }
        guard callback["state"] == state else { throw ServiceError("The sign-in response did not match this request") }
        guard let code = callback["code"] else {
            throw ServiceError("MusicBrainz sign-in was declined (\(callback["error"] ?? "no code"))")
        }
        var updated = try await requestToken(credentials, [
            "grant_type": "authorization_code", "code": code,
            "redirect_uri": Self.redirectURI, "code_verifier": verifier,
        ])
        struct User: Decodable { let sub: String }
        updated.username = try await Self.http.json(User.self, authorized("https://musicbrainz.org/oauth2/userinfo", updated)).sub
        return updated
    }

    static func challenge(for verifier: String) -> String {
        Data(SHA256.hash(data: Data(verifier.utf8))).base64URL
    }

    public func refreshIfNeeded(_ credentials: Credentials.MusicBrainz) async throws -> Credentials.MusicBrainz {
        guard let refresh = credentials.refreshToken, (credentials.expires ?? .distantPast) < Date().addingTimeInterval(60)
        else { return credentials }
        return try await requestToken(credentials, ["grant_type": "refresh_token", "refresh_token": refresh])
    }

    /// MBIDs of every artist in the signed-in user's artist collections.
    public func collectedArtists(_ credentials: Credentials.MusicBrainz) async throws -> Set<String> {
        guard let username = credentials.username, credentials.accessToken != nil else { return [] }
        struct Collections: Decodable {
            struct Item: Decodable {
                let id, entityType: String
                enum CodingKeys: String, CodingKey { case id, entityType = "entity-type" }
            }
            let collections: [Item]
        }
        struct Artists: Decodable {
            struct Item: Decodable { let id: String }
            let artists: [Item]
            let total: Int
            enum CodingKeys: String, CodingKey { case artists, total = "artist-count" }
        }
        let list = try await Self.http.json(Collections.self, authorized(URL.build(Self.api + "collection", [
            "editor": username, "inc": "user-collections", "fmt": "json", "limit": "100",
        ]).absoluteString, credentials))
        var ids: Set<String> = []
        for collection in list.collections where collection.entityType == "artist" {
            var offset = 0
            while true {
                let page = try await Self.http.json(Artists.self, authorized(URL.build(Self.api + "artist", [
                    "collection": collection.id, "fmt": "json", "limit": "100", "offset": "\(offset)",
                ]).absoluteString, credentials))
                ids.formUnion(page.artists.map(\.id))
                offset += page.artists.count
                if page.artists.isEmpty || offset >= page.total { break }
            }
        }
        return ids
    }

    private func authorized(_ url: String, _ credentials: Credentials.MusicBrainz) -> URLRequest {
        var request = URLRequest(url: URL(string: url)!)
        if let token = credentials.accessToken { request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        return request
    }

    private func requestToken(_ credentials: Credentials.MusicBrainz,
                              _ grant: [String: String]) async throws -> Credentials.MusicBrainz {
        struct Token: Decodable { let access_token: String; let refresh_token: String?; let expires_in: Double }
        struct Failure: Decodable { let error: String; let error_description: String? }
        let (data, _) = try await Self.http.data(for: .form("https://musicbrainz.org/oauth2/token", grant.merging([
            "client_id": credentials.clientID, "client_secret": credentials.clientSecret,
        ]) { $1 }))
        guard let token = try? JSONDecoder().decode(Token.self, from: data) else {
            let failure = try? JSONDecoder().decode(Failure.self, from: data)
            throw ServiceError("MusicBrainz: \(failure?.error_description ?? failure?.error ?? "sign-in failed")")
        }
        var updated = credentials
        updated.accessToken = token.access_token
        updated.refreshToken = token.refresh_token ?? credentials.refreshToken
        updated.expires = Date().addingTimeInterval(token.expires_in)
        return updated
    }
}
