import CryptoKit
import Foundation

public struct LastFM: Sendable {
    private static let http = HTTPClient(minimumInterval: 0.25)
    private static let endpoint = "https://ws.audioscrobbler.com/2.0/"
    let credentials: Credentials.LastFM

    public init(_ credentials: Credentials.LastFM) { self.credentials = credentials }

    /// Signs in through the browser and returns credentials with a session.
    public func signIn(open: @escaping @Sendable (URL) -> Void) async throws -> Credentials.LastFM {
        let path = "/lastfm/\(LoopbackServer.randomToken())"
        let page = URL.build("https://www.last.fm/api/auth/", [
            "api_key": credentials.apiKey, "cb": LoopbackServer.baseURL + path,
        ])
        let callback = try await LoopbackServer.waitForCallback(path: path) { open(page) }
        guard let token = callback["token"], !token.isEmpty else { throw ServiceError("Last.fm did not approve the sign-in") }

        struct Response: Decodable { struct Session: Decodable { let name, key: String }; let session: Session }
        var parameters = ["method": "auth.getSession", "api_key": credentials.apiKey, "token": token]
        parameters["api_sig"] = Self.signature(parameters, secret: credentials.secret)
        let session = try await call(Response.self, parameters).session
        var updated = credentials
        updated.sessionKey = session.key
        updated.username = session.name
        return updated
    }

    static func signature(_ parameters: [String: String], secret: String) -> String {
        let text = parameters.sorted { $0.key < $1.key }.map { $0.key + $0.value }.joined() + secret
        return Insecure.MD5.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    func similar(to artist: String) async throws -> [SimilarArtist] {
        struct Response: Decodable {
            struct Similar: Decodable { let artist: [Artist] }
            struct Artist: Decodable { let name: String; let mbid: String? }
            let similarartists: Similar
        }
        let response = try await call(Response.self, [
            "method": "artist.getSimilar", "artist": artist, "autocorrect": "1", "limit": "60", "api_key": credentials.apiKey,
        ])
        return response.similarartists.artist.map {
            SimilarArtist(name: $0.name, mbid: $0.mbid.flatMap { $0.isEmpty ? nil : $0 }, sources: [.lastFM])
        }
    }

    func similarSongs(title: String, artist: String) async throws -> [SimilarSong] {
        struct Response: Decodable {
            struct Similar: Decodable { let track: [Song] }
            struct Song: Decodable { let name: String; let url: String?; let artist: Name }
            struct Name: Decodable { let name: String }
            let similartracks: Similar
        }
        let response = try await call(Response.self, [
            "method": "track.getSimilar", "track": title, "artist": artist, "autocorrect": "1",
            "limit": "50", "api_key": credentials.apiKey,
        ])
        return response.similartracks.track.map {
            SimilarSong(title: $0.name, artist: $0.artist.name, sources: [.lastFM], url: $0.url.flatMap(URL.init(string:)))
        }
    }

    /// Play counts for the signed-in user's most played artists, keyed by normalized name.
    public func playCounts() async throws -> [String: Int] {
        guard let user = credentials.username else { return [:] }
        struct Response: Decodable {
            struct Top: Decodable { let artist: [Artist] }
            struct Artist: Decodable { let name, playcount: String }
            let topartists: Top
        }
        let response = try await call(Response.self, [
            "method": "user.getTopArtists", "user": user, "limit": "1000", "api_key": credentials.apiKey,
        ])
        return Dictionary(response.topartists.artist.map { (ArtistName.normalize($0.name), Int($0.playcount) ?? 0) },
                          uniquingKeysWith: +)
    }

    private struct Failure: Decodable { let error: Int; let message: String }

    private func call<T: Decodable & Sendable>(_ type: T.Type, _ parameters: [String: String]) async throws -> T {
        let url = URL.build(Self.endpoint, parameters.merging(["format": "json"]) { $1 })
        let (data, _) = try await Self.http.data(for: URLRequest(url: url))
        // Errors carry a JSON body regardless of HTTP status.
        if let failure = try? JSONDecoder().decode(Failure.self, from: data) { throw ServiceError(failure.message) }
        do { return try JSONDecoder().decode(T.self, from: data) }
        catch { throw ServiceError("Unexpected response from Last.fm") }
    }
}
