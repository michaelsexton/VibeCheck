import Foundation

public enum SimilaritySource: String, Codable, Sendable, CaseIterable, Comparable {
    case lastFM = "Last.fm", listenBrainz = "ListenBrainz", deezer = "Deezer"
    public static func < (a: Self, b: Self) -> Bool { a.rawValue < b.rawValue }
}

public struct SimilarArtist: Codable, Hashable, Sendable, Identifiable {
    public var name: String
    public var mbid: String?
    public var sources: Set<SimilaritySource>
    public var score = 0.0
    public var imageURL: URL?
    public var id: String { ArtistName.normalize(name) }
}

public struct SimilarityReport: Codable, Sendable {
    public var mbid: String?
    public var genres: [String] = []
    public var relations: [MusicBrainz.Relation] = []
    public var similar: [SimilarArtist] = []
    /// Services that could not be reached, with the reason.
    public var failures: [String: String] = [:]
}

enum ListenBrainz {
    private static let http = HTTPClient(minimumInterval: 0.5)
    // Names a dataset ListenBrainz publishes, built from listening sessions.
    private static let dataset = "session_based_days_7500_session_300_contribution_5_threshold_10_limit_100_filter_True_skip_30"

    static func similar(toMBID mbid: String) async throws -> [SimilarArtist] {
        struct Artist: Decodable { let artist_mbid, name: String }
        let url = URL.build("https://labs.api.listenbrainz.org/similar-artists/json",
                            ["artist_mbids": mbid, "algorithm": dataset])
        return try await http.json([Artist].self, URLRequest(url: url)).prefix(60)
            .map { SimilarArtist(name: $0.name, mbid: $0.artist_mbid, sources: [.listenBrainz]) }
    }

    static func similarSongs(toMBIDs mbids: [String]) async throws -> [SimilarSong] {
        struct Song: Decodable { let recording_mbid, recording_name, artist_credit_name: String; let score: Double }
        struct Query: Encodable { let recording_mbids: [String]; let algorithm: String }
        // Several recordings at once only work as a JSON body, not in the URL.
        var request = URLRequest(url: URL(string: "https://labs.api.listenbrainz.org/similar-recordings/json")!)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode([Query(
            recording_mbids: mbids,
            algorithm: "session_based_days_7500_session_300_contribution_5_threshold_15_limit_50_skip_30")])
        return try await http.json([Song].self, request).sorted { $0.score > $1.score }.map {
            SimilarSong(title: $0.recording_name, artist: $0.artist_credit_name, sources: [.listenBrainz],
                        url: URL(string: "https://musicbrainz.org/recording/\($0.recording_mbid)"))
        }
    }
}

enum Deezer {
    static let http = HTTPClient(minimumInterval: 0.15)
    private struct Page: Decodable { let data: [Artist] }
    struct Artist: Decodable { let id: Int; let name: String; let picture_medium: String? }

    /// Songs from a station built around the artist: some of their own, mostly by related acts.
    static func mix(for artist: String) async throws -> [SimilarSong] {
        struct Songs: Decodable {
            struct Song: Decodable { let title: String; let id: Int; let artist: Name }
            struct Name: Decodable { let name: String }
            let data: [Song]
        }
        guard let match = try await find(artist) else { return [] }
        let url = URL.build("https://api.deezer.com/artist/\(match.id)/radio", ["limit": "50"])
        return try await http.json(Songs.self, URLRequest(url: url)).data.map {
            SimilarSong(title: $0.title, artist: $0.artist.name, sources: [.deezer],
                        url: URL(string: "https://www.deezer.com/track/\($0.id)"))
        }
    }

    static func find(_ name: String) async throws -> Artist? {
        let search = URL.build("https://api.deezer.com/search/artist", ["q": name, "limit": "10"])
        let wanted = ArtistName.normalize(name)
        return try await http.json(Page.self, URLRequest(url: search)).data
            .first { ArtistName.normalize($0.name) == wanted }
    }

    static func similar(to name: String) async throws -> [SimilarArtist] {
        guard let match = try await find(name) else { return [] }
        let related = URL.build("https://api.deezer.com/artist/\(match.id)/related", ["limit": "60"])
        return try await http.json(Page.self, URLRequest(url: related)).data.map {
            SimilarArtist(name: $0.name, sources: [.deezer], imageURL: $0.picture_medium.flatMap(URL.init(string:)))
        }
    }
}

public enum SimilarityFinder {
    public static func report(artist: String, knownMBID: String?, lastFM: Credentials.LastFM) async throws -> SimilarityReport {
        async let deezer = attempt { try await Deezer.similar(to: artist) }
        async let last = attempt { lastFM.apiKey.isEmpty ? [] : try await LastFM(lastFM).similar(to: artist) }

        var report = SimilarityReport()
        var lists: [[SimilarArtist]] = []
        do {
            report.mbid = if let knownMBID { knownMBID } else { try await MusicBrainz().findArtist(named: artist) }
            if let mbid = report.mbid {
                async let listen = attempt { try await ListenBrainz.similar(toMBID: mbid) }
                do {
                    let details = try await MusicBrainz().details(mbid: mbid)
                    report.genres = details.genres
                    report.relations = details.relations
                } catch { report.failures["MusicBrainz"] = error.localizedDescription }
                switch await listen {
                case .success(let list): lists.append(list)
                case .failure(let error): report.failures[SimilaritySource.listenBrainz.rawValue] = error.localizedDescription
                }
            }
        } catch { report.failures["MusicBrainz"] = error.localizedDescription }

        for (source, result) in [(SimilaritySource.lastFM, await last), (.deezer, await deezer)] {
            switch result {
            case .success(let list): lists.append(list)
            case .failure(let error): report.failures[source.rawValue] = error.localizedDescription
            }
        }
        try Task.checkCancellation()
        report.similar = merge(lists, excluding: artist)
        return report
    }

    /// Combines ranked lists. Services score on incompatible scales, so only rank counts,
    /// and artists that several services agree on rise to the top.
    static func merge(_ lists: [[SimilarArtist]], excluding artist: String) -> [SimilarArtist] {
        var merged: [String: SimilarArtist] = [:]
        for list in lists {
            for (rank, item) in list.enumerated() {
                var entry = merged[item.id] ?? SimilarArtist(name: item.name, sources: [])
                entry.sources.formUnion(item.sources)
                entry.mbid = entry.mbid ?? item.mbid
                entry.imageURL = entry.imageURL ?? item.imageURL
                entry.score += 1 / Double(10 + rank)
                merged[item.id] = entry
            }
        }
        merged[ArtistName.normalize(artist)] = nil
        return merged.values.sorted { ($0.score, $1.name) > ($1.score, $0.name) }
    }
}

/// Lets one service fail without losing what the others found.
func attempt<T: Sendable>(_ body: @Sendable () async throws -> T) async -> Result<T, any Error> {
    do { return .success(try await body()) } catch { return .failure(error) }
}
