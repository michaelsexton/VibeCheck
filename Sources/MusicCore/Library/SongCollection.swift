import Foundation

/// What kind of album a song is on, if that has other artists' songs. On a mix, songs run into each other, so few have a
/// beginning and end of their own.
public enum SongCollection: Sendable {
    case mix, compilation

    /// By song. Albums by one artist and their guests have none.
    static func find(in albums: [Album]) -> [Track.ID: SongCollection] {
        var result: [Track.ID: SongCollection] = [:]
        for album in albums {
            let kind: SongCollection? = isMix(album) ? .mix : album.isCompilation ? .compilation : nil
            for track in album.tracks {
                if kind == .mix || isMixed(track.title) { result[track.id] = .mix } else if let kind { result[track.id] = kind }
            }
        }
        return result
    }

    /// Mixes are filed under the DJ, or say so in their name.
    private static func isMix(_ album: Album) -> Bool {
        let title = album.title.replacingOccurrences(of: "\u{2010}", with: "-")
        if title.range(of: #"\bmixed by\b|\bdj[- ]mix\b|\bdj-kicks\b|\bfabric ?live\b|^fabric \d|\bcontinuous (dj )?mix\b|\bessential mix\b"#,
                       options: [.regularExpression, .caseInsensitive]) != nil { return true }
        guard !album.isCompilation, album.tracks.count >= 6 else { return false }
        let owner = ArtistName.normalize(album.artist)
        let artists = album.tracks.map { ArtistName.normalize(ArtistName.withoutGuests($0.artist)) }
        // Counting groups that the owner is in as the owner's.
        let others = artists.filter { !$0.contains(owner) && !owner.contains($0) }
        return Set(artists).count >= 6 && others.count * 2 > artists.count
    }

    private static func isMixed(_ title: String) -> Bool {
        title.range(of: #"[(\[](mixed|dj mix|continuous mix)[)\]]"#, options: [.regularExpression, .caseInsensitive]) != nil
    }

    /// Without `ends`, what is known from the album alone.
    public func label(_ ends: SongEnds?) -> String {
        guard let ends, ends.isCut else { return self == .mix ? "From a DJ mix or compilation" : "From a compilation" }
        return (self == .mix ? "From a DJ mix" : "From a compilation") + (ends.startsLoud ? ", no clean start or end" : ", no clean end")
    }
}

/// How loud a song's file is at its very start and end.
public struct SongEnds: Equatable, Sendable {
    /// Songs of their own often do too, as on the first beat.
    public let startsLoud: Bool
    /// Hardly any song of its own does.
    public let isCut: Bool

    /// How much of each end is compared with its first or last moments. Encoders leave a little silence outside those.
    private static let around = 20.0, moment = 0.3, padding = 0.06
    /// Of songs on albums filed under a DJ, two in three end louder than this; of those on other albums, one in twenty does.
    private static let loud: Float = 0.3

    public static func find(in url: URL) async throws -> SongEnds {
        let rate = AudioAnalyzer.sampleRate
        let start = try await AudioDecoder.decodeEdge(url: url, sampleRate: rate, seconds: around, atEnd: false).samples
        let end = try await AudioDecoder.decodeEdge(url: url, sampleRate: rate, seconds: around, atEnd: true).samples
        return SongEnds(start: start, end: end)
    }

    init(start: [Float], end: [Float]) {
        let skipped = Int(Self.padding * AudioAnalyzer.sampleRate), length = Int(Self.moment * AudioAnalyzer.sampleRate)
        func isLoud(_ part: ArraySlice<Float>, in all: [Float]) -> Bool {
            let usual = Math.rootMeanSquare(all[...])
            return usual > 1e-4 && !part.isEmpty && Math.rootMeanSquare(part) > Self.loud * usual
        }
        startsLoud = isLoud(start.dropFirst(skipped).prefix(length), in: start)
        isCut = isLoud(end.dropLast(skipped).suffix(length), in: end)
    }
}
