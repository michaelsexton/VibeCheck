import Foundation

public enum SongName {
    /// A comparison key for a song. Ignores remaster, edit and guest notes, but keeps remixes
    /// and live versions distinct because they are different recordings to a listener.
    public static func key(title: String, artist: String) -> String {
        ArtistName.normalize(ArtistName.withoutGuests(artist)) + "|" + ArtistName.normalize(plainTitle(title))
    }

    public static func plainTitle(_ title: String) -> String {
        let note = #"(original( mix| version)?|album version|single version|radio edit|extended( mix| version)?|(\d{4} )?(digital )?remaster(ed)?( version)?( \d{4})?|(feat\.?|ft\.?|featuring) [^\)\]]*)"#
        var result = title
        for pattern in [#"\s*[\(\[]"# + note + #"[\)\]]"#, #"\s+-\s+"# + note + "$"] {
            result = result.replacingOccurrences(of: pattern, with: "", options: [.regularExpression, .caseInsensitive])
        }
        return result.isEmpty ? title : result
    }
}

public struct SimilarSong: Codable, Hashable, Sendable, Identifiable {
    public var title: String
    public var artist: String
    public var sources: Set<SimilaritySource>
    public var url: URL?
    public var score = 0.0
    public var id: String { SongName.key(title: title, artist: artist) }
}

extension SimilarSong {
    /// A song in the library, to look for elsewhere.
    public init(of track: Track) { self.init(title: track.title, artist: track.artist, sources: []) }
}

public struct SongReport: Codable, Sendable {
    public var songs: [SimilarSong] = []
    public var failures: [String: String] = [:]
}

public enum SimilarSongFinder {
    public static func report(title: String, artist: String, lastFM: Credentials.LastFM) async -> SongReport {
        let plain = SongName.plainTitle(title), artist = ArtistName.withoutGuests(artist)
        async let listen = attempt { () async throws -> [SimilarSong] in
            let ids = try await MusicBrainz().findRecordings(title: plain, artist: artist)
            return ids.isEmpty ? [] : try await ListenBrainz.similarSongs(toMBIDs: ids)
        }
        async let deezer = attempt { try await Deezer.mix(for: artist) }
        async let last = attempt {
            lastFM.apiKey.isEmpty ? [] : try await LastFM(lastFM).similarSongs(title: plain, artist: artist)
        }
        var report = SongReport()
        var lists: [[SimilarSong]] = []
        for (source, result) in [(SimilaritySource.lastFM, await last), (.listenBrainz, await listen), (.deezer, await deezer)] {
            switch result {
            case .success(let list): lists.append(list)
            case .failure(let error): report.failures[source.rawValue] = error.localizedDescription
            }
        }
        report.songs = merge(lists, excluding: SongName.key(title: title, artist: artist))
        return report
    }

    /// Combines ranked lists the same way as similar artists: by rank and agreement.
    static func merge(_ lists: [[SimilarSong]], excluding key: String) -> [SimilarSong] {
        var merged: [String: SimilarSong] = [:]
        for list in lists {
            var seen: Set<String> = []
            for song in list where seen.insert(song.id).inserted {
                var entry = merged[song.id] ?? SimilarSong(title: song.title, artist: song.artist, sources: [])
                entry.sources.formUnion(song.sources)
                entry.url = entry.url ?? song.url
                entry.score += 1 / Double(9 + seen.count)
                merged[song.id] = entry
            }
        }
        merged[key] = nil
        return merged.values.sorted { ($0.score, $1.id) > ($1.score, $0.id) }
    }
}

/// Ranks similar songs you already own by combining how they sound with what services suggest.
public enum LibrarySimilarity {
    public enum Reason: String, Sendable { case sound = "Sound", listeners = "Listeners", artist = "Artist" }

    public struct Match: Identifiable, Sendable, Equatable {
        public let id: Track.ID
        public let reasons: [Reason]
    }

    public static func rank(sound: [Track.ID], listeners: [Track.ID], artists: [Track.ID]) -> [Match] {
        var scores: [Track.ID: (score: Double, reasons: [Reason])] = [:]
        for (reason, list) in [(Reason.listeners, listeners), (.sound, sound), (.artist, artists)] {
            for (rank, id) in list.enumerated() {
                scores[id, default: (0, [])].score += 1 / Double(10 + rank)
                scores[id]!.reasons.append(reason)
            }
        }
        return scores.sorted { ($0.value.score, $1.key) > ($1.value.score, $0.key) }
            .map { Match(id: $0.key, reasons: $0.value.reasons) }
    }
}
