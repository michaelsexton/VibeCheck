import Foundation

/// Decides what to work out about which songs first, since a large library takes many hours.
public enum IdleQueue {
    public struct Item: Equatable, Sendable {
        public let song: Track.ID
        /// What still has to be worked out, all in one go.
        public let jobs: Set<SongChecker.Job>
    }

    /// The songs with anything still to be done. First are those that matter to the user: examples of their own
    /// vibes, songs they've played, most recent first, and songs done before that need it again. Then come songs by
    /// artists they've played, and the rest. Leaving out unplayed songs only applies to vibes and genres.
    public static func items(_ tracks: some Collection<Track>, examples: Set<Track.ID>, hearsVibes: Bool, hearsGenres: Bool, hearsUnplayed: Bool) -> [Item] {
        var artistKeys: [String: String] = [:]
        func artist(_ track: Track) -> String {
            let name = track.primaryArtist
            if let known = artistKeys[name] { return known }
            let key = ArtistName.normalize(name)
            artistKeys[name] = key
            return key
        }
        let playedArtists = Set(tracks.lazy.filter { $0.lastPlayed != nil }.map(artist))

        typealias Entry = (item: Item, tier: Int, order: Double)
        return tracks.compactMap { track -> Entry? in
            var tier = 4, order = 0.0
            if examples.contains(track.id) {
                tier = 0
            } else if let played = track.lastPlayed {
                (tier, order) = (1, -played.timeIntervalSince1970)
            } else if track.wasDoneBefore {
                tier = 2
            } else {
                // Shuffled, so that early on the songs done already represent the whole library.
                (tier, order) = (playedArtists.contains(artist(track)) ? 3 : 4, shuffled(track.id))
            }
            var jobs: Set<SongChecker.Job> = []
            if track.needsAnalysis { jobs.insert(.analysis) }
            if track.needsInstruments { jobs.insert(.instruments) }
            if track.needsIntro { jobs.insert(.intro) }
            if track.needsVibe, hearsVibes, tier < 3 || hearsUnplayed { jobs.insert(.vibe) }
            if hearsGenres, tier < 3 || hearsUnplayed, track.needsGenre { jobs.insert(.genre) }
            return jobs.isEmpty ? nil : (Item(song: track.id, jobs: jobs), tier, order)
        }
        .sorted { ($0.tier, $0.order, $0.item.song) < ($1.tier, $1.order, $1.item.song) }.map(\.item)
    }

    /// The same every time, unlike `Hasher`.
    private static func shuffled(_ id: String) -> Double {
        Double(id.utf8.reduce(0xcbf2_9ce4_8422_2325 as UInt64) { ($0 ^ UInt64($1)) &* 0x100_0000_01b3 })
    }
}

private extension Track {
    /// Whether something found earlier is out of date, as opposed to never having been looked for.
    var wasDoneBefore: Bool {
        (needsAnalysis && analysisVersion != nil) || (needsInstruments && instrumentsVersion != nil) || (needsVibe && vibeVersion != nil)
            || (needsIntro && introVersion != nil) || (genreVersion != nil && needsGenre)
    }
}
