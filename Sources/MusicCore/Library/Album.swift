import Foundation

public struct Album: Identifiable, Hashable, Sendable {
    public let id: String
    public let title: String
    public let artist: String
    public let isCompilation: Bool
    public let year: Int?
    public let genre: String?
    /// In playing order.
    public let tracks: [Track]

    public var duration: Double { tracks.reduce(0) { $0 + $1.duration } }

    /// Groups songs by album and album artist, sorted by artist, then year. Songs without an album are left out.
    public static func group(_ tracks: some Sequence<Track>) -> [Album] {
        // Songs share names and folders, and preparing them for comparison is slow, so do each once.
        var names: [String: String] = [:]
        func normalized(_ name: String) -> String {
            if let known = names[name] { return known }
            let result = ArtistName.normalize(ArtistName.withoutGuests(name))
            names[name] = result
            return result
        }
        var folders: [String: (album: String, disc: Int)] = [:]
        func folder(_ track: Track) -> (album: String, disc: Int) {
            let path = (track.path as NSString).deletingLastPathComponent
            if let known = folders[path] { return known }
            let result = albumFolder(path)
            folders[path] = result
            return result
        }
        var titles: [String: String] = [:]
        func key(_ title: String, _ artist: String) -> String {
            let known = titles[title] ?? ArtistName.normalize(title)
            titles[title] = known
            return "\(known)\n\(artist)"
        }

        var groups: [String: [Track]] = [:]
        var untagged: [String: [Track]] = [:]
        for track in tracks {
            guard let title = track.album, !title.isEmpty else { continue }
            if let albumArtist = track.albumArtist, !albumArtist.isEmpty {
                groups[key(title, normalized(albumArtist)), default: []].append(track)
            } else {
                untagged[key(title, "") + "\n" + folder(track).album, default: []].append(track)
            }
        }
        // Without an album artist, one folder's album by several artists is a compilation.
        // Fewer artists than that are more likely to be separate albums with the same name.
        var compilations: Set<String> = []
        for (id, group) in untagged {
            let byArtist = Dictionary(grouping: group) { key($0.album!, normalized($0.primaryArtist)) }
            if byArtist.count >= 3 {
                groups[id] = group
                compilations.insert(id)
            } else {
                groups.merge(byArtist) { $0 + $1 }
            }
        }
        let various = ArtistName.normalize("Various Artists")
        return groups.map { id, group in
            let ordered = group.map { (track: $0, disc: folder($0).disc) }.sorted { inOrder($0, $1) }.map(\.track)
            let first = ordered[0]
            let isCompilation = compilations.contains(id) || first.albumArtist.map(ArtistName.normalize) == various
            return Album(id: id, title: first.album!, artist: isCompilation ? "Various Artists" : first.primaryArtist,
                         isCompilation: isCompilation, year: ordered.lazy.compactMap(\.year).first,
                         genre: ordered.lazy.compactMap(\.genre).first, tracks: ordered)
        }
        .sorted { a, b in
            let artists = a.artist.localizedStandardCompare(b.artist)
            if artists != .orderedSame { return artists == .orderedAscending }
            if a.year != b.year { return (a.year ?? .max) < (b.year ?? .max) }
            let titles = a.title.localizedStandardCompare(b.title)
            return titles == .orderedSame ? a.id < b.id : titles == .orderedAscending
        }
    }

    private static func inOrder(_ a: (track: Track, disc: Int), _ b: (track: Track, disc: Int)) -> Bool {
        if a.disc != b.disc { return a.disc < b.disc }
        if a.track.trackNumber != b.track.trackNumber { return (a.track.trackNumber ?? .max) < (b.track.trackNumber ?? .max) }
        return a.track.path.localizedStandardCompare(b.track.path) == .orderedAscending
    }

    /// The album's folder, and the disc number if it has a folder per disc, such as "CD 2".
    private static func albumFolder(_ path: String) -> (album: String, disc: Int) {
        let folder = path as NSString
        let name = folder.lastPathComponent
        let isDisc = name.range(of: #"^(cd|dis[ck])[\s_-]*\d+$"#, options: [.regularExpression, .caseInsensitive]) != nil
        return isDisc ? (folder.deletingLastPathComponent, Int(name.filter(\.isNumber)) ?? 0) : (path, 0)
    }
}
