import Foundation

/// A song or artist the user would like to have.
public struct Wanted: Codable, Hashable, Sendable, Identifiable {
    public enum Item: Codable, Hashable, Sendable { case song(SimilarSong), artist(SimilarArtist) }

    public let item: Item
    public let added: Date
    /// The cover or photo, once it's known.
    public var imageURL: URL?

    public init(_ item: Item, imageURL: URL? = nil, added: Date = .now) {
        self.item = item
        self.imageURL = imageURL
        self.added = added
        if case .artist(let artist) = item, imageURL == nil { self.imageURL = artist.imageURL }
    }

    public var id: String { item.id }
}

extension Wanted.Item: Identifiable {
    /// The same however the song or artist was suggested.
    public var id: String {
        switch self {
        case .song(let song): "song:\(song.id)"
        case .artist(let artist): "artist:\(artist.id)"
        }
    }
}
