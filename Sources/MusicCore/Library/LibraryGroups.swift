import Foundation

public struct ArtistEntry: Identifiable, Hashable, Sendable {
    public let id: String
    public let name: String
    public let trackCount: Int
    public let mbid: String?
}

public struct GenreEntry: Identifiable, Hashable, Sendable {
    /// As `GenreMap` spells it.
    public let id: String
    /// In path order.
    public let songs: [Track.ID]
    public var name: String { GenreName.title(id) }
}

/// The library arranged by artist, album and song name, for browsing and quick lookups.
public struct LibraryGroups: Sendable {
    public private(set) var artists: [ArtistEntry] = []
    public private(set) var albums: [Album] = []
    /// By name. A song with several genres is in each, and one without gets those of the artist's other songs.
    public private(set) var genres: [GenreEntry] = []
    /// Songs by `ArtistName.normalize` of the artist they're filed under, in path order.
    public private(set) var byArtist: [String: [Track.ID]] = [:]
    /// Albums by `ArtistName.normalize` of each artist on them: the artist's own by year, then others' with songs by them.
    public private(set) var albumsByArtist: [String: [Album]] = [:]
    /// Songs by `SongName.key`, in path order.
    public private(set) var bySong: [String: [Track.ID]] = [:]

    /// Songs that are on a mix or compilation.
    public private(set) var collections: [Track.ID: SongCollection] = [:]
    /// The songs of those that are from DJ mixes.
    public var mixes: Set<Track.ID> { Set(collections.lazy.filter { $0.value == .mix }.map(\.key)) }

    public init() {}

    public init(_ tracks: [Track.ID: Track]) async {
        async let albums = Album.group(tracks.values)
        async let bySong = Self.songs(tracks)

        var names: [String: (name: String, key: String)] = [:]
        var groups: [String: [Track]] = [:]
        for track in tracks.values {
            let raw = "\(track.albumArtist ?? "")\n\(track.artist)"
            let key: String
            if let known = names[raw] {
                key = known.key
            } else {
                let name = track.primaryArtist
                key = ArtistName.normalize(name)
                names[raw] = (name, key)
            }
            groups[key, default: []].append(track)
        }
        artists = groups.map { key, group in
            // Only trust an ID that belongs to the artist we're filing under.
            let ids = Set(group.compactMap(\.artistMBID))
            return ArtistEntry(id: key, name: group.min { $0.path < $1.path }!.primaryArtist, trackCount: group.count,
                               mbid: ids.count == 1 ? ids.first : nil)
        }
        .sorted { a, b in
            let order = a.name.localizedStandardCompare(b.name)
            return order == .orderedSame ? a.id < b.id : order == .orderedAscending
        }
        genres = Self.genres(groups)
        byArtist = groups.mapValues { $0.map(\.id).sorted() }
        self.albums = await albums
        albumsByArtist = Self.byArtist(self.albums)
        collections = SongCollection.find(in: self.albums)
        self.bySong = await bySong
    }

    private static func byArtist(_ albums: [Album]) -> [String: [Album]] {
        var keys: [String: String] = [:]
        func key(_ name: String) -> String {
            if let known = keys[name] { return known }
            let result = ArtistName.normalize(ArtistName.withoutGuests(name))
            keys[name] = result
            return result
        }
        var own: [String: [Album]] = [:], others: [String: [Album]] = [:]
        for album in albums {
            let owner = album.isCompilation ? nil : key(album.artist)
            if let owner { own[owner, default: []].append(album) }
            for artist in Set(album.tracks.map { key($0.artist) }) where artist != owner { others[artist, default: []].append(album) }
        }
        // Sorted again because one artist's albums can spell the name differently, which would come before the year.
        return own.mapValues { $0.sorted { ($0.year ?? .max, $0.title) < ($1.year ?? .max, $1.title) } }.merging(others) { $0 + $1 }
    }

    private static func genres(_ artists: [String: [Track]]) -> [GenreEntry] {
        var finder = GenreFinder { artists[ArtistName.normalize($0.primaryArtist)] ?? [] }
        var songs: [String: [Track.ID]] = [:]
        for track in artists.values.joined() {
            for genre in finder.headings(of: track) { songs[genre, default: []].append(track.id) }
        }
        return songs.map { GenreEntry(id: $0, songs: $1.sorted()) }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    private static func songs(_ tracks: [Track.ID: Track]) async -> [String: [Track.ID]] {
        Dictionary(grouping: tracks.values) { SongName.key(title: $0.title, artist: $0.artist) }.mapValues { $0.map(\.id).sorted() }
    }
}
