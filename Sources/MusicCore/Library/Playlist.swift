import Foundation

/// Songs in order, to be opened in DJ software. The files themselves stay where they are.
public struct Playlist: Sendable {
    public enum Format: CaseIterable, Sendable {
        /// Can be imported straight into rekordbox and nearly everything else, but it's only a list of files.
        case m3u8
        /// Carries BPMs and keys too, but rekordbox only reads it as a separate library, set up in its preferences.
        case rekordbox

        public var fileExtension: String {
            switch self {
            case .rekordbox: "xml"
            case .m3u8: "m3u8"
            }
        }
    }

    public let name: String
    public let songs: [Track]

    public init(name: String, songs: [Track]) {
        self.name = name
        self.songs = songs
    }

    public func data(as format: Format, preferTags: Bool) -> Data {
        switch format {
        case .rekordbox: rekordboxXML(preferTags: preferTags)
        case .m3u8: Data(m3u8.utf8)
        }
    }

    private var m3u8: String {
        func line(_ text: String) -> String { text.split(whereSeparator: \.isNewline).joined(separator: " ") }
        return "#EXTM3U\n" + songs.map { song in
            "#EXTINF:\(Int(song.duration.rounded())),\(line("\(song.artist) - \(song.title)"))\n\(song.path)\n"
        }.joined()
    }

    /// See https://rekordbox.com/en/support/developer/ for the format.
    private func rekordboxXML(preferTags: Bool) -> Data {
        func element(_ name: String, _ attributes: [(String, String?)], _ children: [XMLElement] = []) -> XMLElement {
            let element = XMLElement(name: name)
            for case (let key, let value?) in attributes {
                // A few control characters aren't allowed in XML at all, even escaped.
                let text = String(String.UnicodeScalarView(value.unicodeScalars.filter { $0.value >= 32 || $0 == "\t" }))
                element.addAttribute(XMLNode.attribute(withName: key, stringValue: text) as! XMLNode)
            }
            element.setChildren(children)
            return element
        }
        let tracks = songs.enumerated().map { i, song in
            element("TRACK", [
                ("TrackID", "\(i + 1)"), ("Name", song.title), ("Artist", song.artist), ("Album", song.album), ("Genre", song.genre),
                ("Kind", "\(song.url.pathExtension.uppercased()) File"), ("Size", "\(song.fileSize)"),
                ("TotalTime", "\(Int(song.duration.rounded()))"), ("TrackNumber", song.trackNumber.map(String.init)), ("Year", song.year.map(String.init)),
                ("AverageBpm", song.bpm(preferTags: preferTags).map { String(format: "%.2f", locale: Locale(identifier: "en_US_POSIX"), $0.value) }),
                ("Location", Self.location(song.path)), ("Tonality", song.key(preferTags: preferTags)?.value.shortName),
            ])
        }
        let playlist = element("NODE", [("Name", name), ("Type", "1"), ("KeyType", "0"), ("Entries", "\(songs.count)")],
                               songs.indices.map { element("TRACK", [("Key", "\($0 + 1)")]) })
        let document = XMLDocument(rootElement: element("DJ_PLAYLISTS", [("Version", "1.0.0")], [
            element("PRODUCT", [("Name", "VibeCheck"), ("Version", "1.0"), ("Company", "")]),
            element("COLLECTION", [("Entries", "\(songs.count)")], tracks),
            element("PLAYLISTS", [], [element("NODE", [("Type", "0"), ("Name", "ROOT"), ("Count", "1")], [playlist])]),
        ]))
        document.version = "1.0"
        document.characterEncoding = "UTF-8"
        return document.xmlData(options: [.nodePrettyPrint, .nodeCompactEmptyElement])
    }

    private static func location(_ path: String) -> String {
        let plain = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~/")
        return "file://localhost" + (path.addingPercentEncoding(withAllowedCharacters: plain) ?? path)
    }
}
