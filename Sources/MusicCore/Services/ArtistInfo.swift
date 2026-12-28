import Foundation

/// What services know about an artist, whether or not they're in the library.
public struct ArtistInfo: Codable, Sendable {
    /// Tells artists with the same name apart, such as "UK electronic duo".
    public var note: String?
    public var genres: [String] = []
    public var isPerson = false
    public var origin: String?
    /// The year a person was born or a group formed.
    public var began: String?
    public var ended: String?
    public var imageURL: URL?
    public var website: URL?
    public var musicBrainzURL: URL?
    /// Pages for exactly this artist.
    public var pages: [URL] = []
    /// Services that could not be reached, with the reason.
    public var failures: [String: String] = [:]

    public init() {}
}

public enum ArtistInfoFinder {
    /// Calls `early` with what Deezer knows, since MusicBrainz can take many seconds longer.
    public static func info(for artist: SimilarArtist, early: @Sendable (ArtistInfo) async -> Void) async -> ArtistInfo {
        async let deezer = attempt { try await Deezer.info(for: artist.name) }
        async let musicBrainz = attempt { try await MusicBrainz().info(for: artist.name, mbid: artist.mbid) }
        var failures: [String: String] = [:]
        var quick = ArtistInfo()
        switch await deezer {
        case .success(let found): quick = found ?? quick
        case .failure(let error): failures["Deezer"] = error.localizedDescription
        }
        await early(quick)

        var info = ArtistInfo()
        switch await musicBrainz {
        case .success(let found): info = found ?? info
        case .failure(let error): failures["MusicBrainz"] = error.localizedDescription
        }
        info.imageURL = quick.imageURL
        // MusicBrainz knows which artist it means; Deezer was only matched by name.
        info.pages += quick.pages
        info.failures = failures
        return info
    }
}

extension Deezer {
    static func info(for name: String) async throws -> ArtistInfo? {
        guard let match = try await find(name) else { return nil }
        var info = ArtistInfo()
        info.imageURL = match.picture_medium.flatMap(URL.init(string:))
        info.pages = [URL(string: "https://www.deezer.com/artist/\(match.id)")!]
        return info
    }
}

extension MusicBrainz {
    struct ArtistRecord: Decodable, Sendable {
        struct Genre: Decodable, Sendable { let name: String; let count: Int }
        struct Area: Decodable, Sendable { let name: String }
        struct Span: Decodable, Sendable { let begin, end: String? }
        struct Relation: Decodable, Sendable {
            struct Page: Decodable, Sendable { let resource: String }
            let type: String
            let ended: Bool?
            let url: Page?
        }
        let id: String
        let type, disambiguation: String?
        let area, birthplace: Area?
        let span: Span?
        let genres: [Genre]?
        let relations: [Relation]?
        enum CodingKeys: String, CodingKey {
            case id, type, disambiguation, area, birthplace = "begin-area", span = "life-span", genres, relations
        }

        var info: ArtistInfo {
            var info = ArtistInfo()
            info.note = disambiguation.flatMap { $0.isEmpty ? nil : $0 }
            info.genres = (genres ?? []).sorted { ($0.count, $1.name) > ($1.count, $0.name) }.prefix(5).map(\.name)
            info.isPerson = type == "Person"
            let places = [birthplace?.name, area?.name].compactMap { $0 }
            info.origin = places.isEmpty ? nil : places.first == places.last ? places[0] : places.joined(separator: ", ")
            info.began = span?.begin.map { String($0.prefix(4)) }
            info.ended = span?.end.map { String($0.prefix(4)) }
            info.musicBrainzURL = URL(string: "https://musicbrainz.org/artist/\(id)")
            // Links that no longer work are kept, marked as ended or pointing to an archive.
            let current = (relations ?? []).filter { $0.ended != true }.compactMap { relation in
                relation.url.flatMap { URL(string: $0.resource) }.map { (type: relation.type, url: $0) }
            }.filter { $0.url.host() != "web.archive.org" }
            info.website = current.first { $0.type == "official homepage" }?.url
            info.pages = current.map(\.url)
            return info
        }
    }

    func info(for name: String, mbid: String?) async throws -> ArtistInfo? {
        var mbid = mbid
        if mbid == nil { mbid = try await findArtist(named: name) }
        guard let mbid else { return nil }
        let url = URL.build(Self.api + "artist/\(mbid)", ["inc": "genres+url-rels", "fmt": "json"])
        return try await Self.http.json(ArtistRecord.self, URLRequest(url: url)).info
    }
}
