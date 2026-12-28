import Foundation

/// What services know about a song, whether or not it's in the library.
public struct SongInfo: Codable, Sendable {
    public var album: String?
    public var released: String?
    public var label: String?
    public var duration: Double?
    public var bpm: Double?
    public var genres: [String] = []
    public var isrc: String?
    public var coverURL: URL?
    public var musicBrainzURL: URL?
    /// Pages for exactly this song.
    public var pages: [URL] = []
    /// Services that could not be reached, with the reason.
    public var failures: [String: String] = [:]

    public var year: String? { released.map { String($0.prefix(4)) } }

    /// The release date as far as it's known: a day, a month or only a year.
    public func releaseDate(locale: Locale = .current) -> String? {
        guard let released else { return nil }
        let parts = released.split(separator: "-").compactMap { Int($0) }
        guard parts.count > 1, let date = Calendar(identifier: .gregorian).date(
            from: DateComponents(year: parts[0], month: parts[1], day: parts.count > 2 ? parts[2] : 1)) else { return released }
        let style = Date.FormatStyle(locale: locale, calendar: Calendar(identifier: .gregorian)).year().month(.wide)
        return date.formatted(parts.count > 2 ? style.day() : style)
    }

    /// Fills gaps from another service's answer.
    mutating func fill(from other: SongInfo) {
        album = album ?? other.album
        released = released ?? other.released
        duration = duration ?? other.duration
        isrc = isrc ?? other.isrc
        bpm = bpm ?? other.bpm
        coverURL = coverURL ?? other.coverURL
        pages += other.pages
    }
}

public enum SongInfoFinder {
    /// Calls `early` with what Deezer knows, since MusicBrainz can take many seconds longer.
    public static func info(for song: SimilarSong, early: @Sendable (SongInfo) async -> Void) async -> SongInfo {
        let title = SongName.plainTitle(song.title), artist = ArtistName.withoutGuests(song.artist)
        // The page a suggestion came with may already say which song it is.
        @Sendable func known(_ host: String) -> String? { song.url.flatMap { $0.host()?.hasSuffix(host) == true ? $0.lastPathComponent : nil } }
        async let deezer = attempt { try await Deezer.song(title: title, artist: artist, id: known("deezer.com")) }
        async let musicBrainz = attempt { try await MusicBrainz().song(title: title, artist: artist, mbid: known("musicbrainz.org")) }

        var failures: [String: String] = [:]
        var quick = SongInfo()
        switch await deezer {
        case .success(let found): quick = found ?? quick
        case .failure(let error): failures["Deezer"] = error.localizedDescription
        }
        await early(quick)

        // MusicBrainz is the more careful of the two about dates and albums; Deezer fills the gaps.
        var info = SongInfo()
        switch await musicBrainz {
        case .success(let found): info = found ?? info
        case .failure(let error): failures["MusicBrainz"] = error.localizedDescription
        }
        info.fill(from: quick)
        info.failures = failures
        return info
    }
}

extension Deezer {
    static func song(title: String, artist: String, id: String?) async throws -> SongInfo? {
        struct Results: Decodable {
            struct Song: Decodable { let id: Int; let title: String; let artist: Name }
            struct Name: Decodable { let name: String }
            let data: [Song]
        }
        struct Song: Decodable {
            struct Album: Decodable { let title: String?; let cover_big: String? }
            let link, isrc, release_date: String?
            let duration, bpm: Double?
            let album: Album?
        }
        var id = id
        if id == nil {
            // Deezer's artist: and track: filters miss songs that a plain search finds.
            let words = "\(ArtistName.withoutGuests(artist)) \(SongName.plainTitle(title))"
            let url = URL.build("https://api.deezer.com/search", ["q": words, "limit": "25"])
            let wanted = SongName.key(title: title, artist: artist)
            id = try await http.json(Results.self, URLRequest(url: url)).data
                .first { SongName.key(title: $0.title, artist: $0.artist.name) == wanted }.map { String($0.id) }
        }
        guard let id else { return nil }
        let song = try await http.json(Song.self, URLRequest(url: URL.build("https://api.deezer.com/track/\(id)", [:])))
        // An unknown song comes back as an error with none of these, and unknown values as zeros.
        guard let link = song.link.flatMap(URL.init(string:)) else { return nil }
        return SongInfo(album: song.album?.title, released: song.release_date.flatMap { $0.hasPrefix("0000") ? nil : $0 },
                        duration: song.duration.flatMap { $0 > 0 ? $0 : nil }, bpm: song.bpm.flatMap { $0 > 0 ? $0 : nil },
                        isrc: song.isrc, coverURL: song.album?.cover_big.flatMap(URL.init(string:)), pages: [link])
    }
}

extension MusicBrainz {
    struct Release: Decodable, Sendable {
        struct Group: Decodable, Sendable {
            let type: String?
            let otherTypes: [String]?
            enum CodingKeys: String, CodingKey { case type = "primary-type", otherTypes = "secondary-types" }
        }
        let id, title: String
        let date, status: String?
        let group: Group?
        enum CodingKeys: String, CodingKey { case id, title, date, status, group = "release-group" }

        /// Prefers the artist's own album, then their singles and EPs, over compilations; then the earliest.
        static func original(_ releases: [Release]) -> Release? {
            func rank(_ release: Release) -> Int {
                let isExtra = release.group?.otherTypes?.isEmpty == false
                return (release.status == "Official" ? 0 : 4) + (isExtra ? 2 : 0) + (release.group?.type == "Album" ? 0 : 1)
            }
            func date(_ release: Release) -> String { release.date.flatMap { $0.isEmpty ? nil : $0 } ?? "9999" }
            return releases.min { (rank($0), date($0), $0.id) < (rank($1), date($1), $1.id) }
        }
    }

    func song(title: String, artist: String, mbid: String?) async throws -> SongInfo? {
        struct Recording: Decodable {
            struct Genre: Decodable { let name: String; let count: Int }
            struct Relation: Decodable {
                struct Page: Decodable { let resource: String }
                let url: Page?
            }
            let id: String
            let length: Double?
            let released: String?
            let releases: [Release]?
            let genres: [Genre]?
            let relations: [Relation]?
            let isrcs: [String]?
            enum CodingKeys: String, CodingKey { case id, length, released = "first-release-date", releases, genres, relations, isrcs }
        }
        struct Label: Decodable {
            struct Info: Decodable { let label: Name? }
            struct Name: Decodable { let name: String }
            let labels: [Info]?
            enum CodingKeys: String, CodingKey { case labels = "label-info" }
        }
        var mbid = mbid
        if mbid == nil { mbid = try await findRecordings(title: title, artist: artist).first }
        guard let mbid else { return nil }
        let song = try await Self.http.json(Recording.self, URLRequest(url: URL.build(Self.api + "recording/\(mbid)", [
            "inc": "releases+release-groups+genres+url-rels+isrcs", "fmt": "json",
        ])))
        let release = Release.original(song.releases ?? [])
        var info = SongInfo(album: release?.title, released: song.released.flatMap { $0.isEmpty ? nil : $0 },
                            duration: song.length.map { $0 / 1000 },
                            genres: (song.genres ?? []).sorted { ($0.count, $1.name) > ($1.count, $0.name) }.prefix(5).map(\.name),
                            isrc: song.isrcs?.first, musicBrainzURL: URL(string: "https://musicbrainz.org/recording/\(song.id)"),
                            pages: (song.relations ?? []).compactMap { $0.url.flatMap { URL(string: $0.resource) } })
        if let release {
            // Nice to have, so not worth failing for.
            let label = try? await Self.http.json(Label.self, URLRequest(url: URL.build(Self.api + "release/\(release.id)", ["inc": "labels", "fmt": "json"])))
            info.label = label?.labels?.lazy.compactMap(\.label?.name).first
        }
        return info
    }
}
