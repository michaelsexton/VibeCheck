import Foundation

/// Somewhere to hear or buy a song, or an artist's music.
public struct MusicLink: Identifiable, Hashable, Sendable {
    public let service: String
    public let url: URL
    /// Whether it leads to the song or artist itself rather than to a search.
    public let isExact: Bool
    public var id: String { service }

    private struct Service {
        let name: String
        let hosts: [String]
        /// The search pages, with * where the words go. Without them, the service is only offered
        /// when the exact page is known.
        var songs: String?
        var artists: String?
    }

    private static let listening = [
        Service(name: "YouTube", hosts: ["youtube.com"], songs: "https://www.youtube.com/results?search_query=*",
                artists: "https://www.youtube.com/results?search_query=*"),
        Service(name: "Spotify", hosts: ["spotify.com"], songs: "https://open.spotify.com/search/*", artists: "https://open.spotify.com/search/*/artists"),
        Service(name: "Apple Music", hosts: ["music.apple.com", "itunes.apple.com"], songs: "https://music.apple.com/search?term=*",
                artists: "https://music.apple.com/search?term=*"),
        Service(name: "Deezer", hosts: ["deezer.com"], songs: "https://www.deezer.com/search/*/track", artists: "https://www.deezer.com/search/*/artist"),
        Service(name: "SoundCloud", hosts: ["soundcloud.com"], songs: "https://soundcloud.com/search/sounds?q=*",
                artists: "https://soundcloud.com/search/people?q=*"),
        Service(name: "Tidal", hosts: ["tidal.com"]),
    ]
    private static let shops = [
        Service(name: "Bandcamp", hosts: ["bandcamp.com"], songs: "https://bandcamp.com/search?item_type=t&q=*",
                artists: "https://bandcamp.com/search?item_type=b&q=*"),
        Service(name: "Beatport", hosts: ["beatport.com"], songs: "https://www.beatport.com/search/tracks?q=*",
                artists: "https://www.beatport.com/search/artists?q=*"),
        Service(name: "Discogs", hosts: ["discogs.com"], songs: "https://www.discogs.com/search/?type=all&q=*",
                artists: "https://www.discogs.com/search/?type=artist&q=*"),
        Service(name: "Traxsource", hosts: ["traxsource.com"]),
        Service(name: "Qobuz", hosts: ["qobuz.com"]),
    ]

    /// `pages` are the known pages for exactly this song.
    public static func forSong(title: String, artist: String, pages: [URL]) -> (listen: [MusicLink], buy: [MusicLink]) {
        let words = "\(ArtistName.withoutGuests(artist)) \(SongName.plainTitle(title))"
        return (links(listening, \.songs, words, pages), links(shops, \.songs, words, pages))
    }

    public static func forArtist(_ name: String, pages: [URL]) -> (listen: [MusicLink], buy: [MusicLink]) {
        (links(listening, \.artists, name, pages), links(shops, \.artists, name, pages))
    }

    private static func links(_ services: [Service], _ search: KeyPath<Service, String?>, _ words: String, _ pages: [URL]) -> [MusicLink] {
        let words = words.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? ""
        return services.compactMap { service in
            // Only the site itself or a part of it, such as artist.bandcamp.com.
            let page = pages.first { page in
                page.host().map { host in service.hosts.contains { host == $0 || host.hasSuffix("." + $0) } } ?? false
            }
            return (page ?? service[keyPath: search].flatMap { URL(string: $0.replacingOccurrences(of: "*", with: words)) })
                .map { MusicLink(service: service.name, url: $0, isExact: page != nil) }
        }
    }
}
