import Foundation

/// Decides what to work out about which songs first, since a large library takes many hours.
public enum IdleQueue {
    public enum Job: Sendable { case analysis, instruments, vibe }

    public struct Batch: Equatable, Sendable {
        public let job: Job
        public let songs: [Track.ID]
    }

    /// Everything still to be done. Songs that matter to the user get their BPM and key, instruments and
    /// vibe before any others get theirs: examples of the user's own vibes, songs they've played, most
    /// recent first, and songs done before that need it again. Then come songs by artists they've
    /// played, and the rest. Leaving out unplayed songs only applies to vibes.
    public static func batches(_ tracks: some Collection<Track>, examples: Set<Track.ID>, vibesOfUnplayed: Bool) -> [Batch] {
        var artistKeys: [String: String] = [:]
        func artist(_ track: Track) -> String {
            let name = track.primaryArtist
            if let known = artistKeys[name] { return known }
            let key = ArtistName.normalize(name)
            artistKeys[name] = key
            return key
        }
        let playedArtists = Set(tracks.lazy.filter { $0.lastPlayed != nil }.map(artist))

        typealias Entry = (id: Track.ID, tier: Int, order: Double)
        func entry(_ track: Track, doneBefore: Bool) -> Entry {
            if examples.contains(track.id) { return (track.id, 0, 0) }
            if let played = track.lastPlayed { return (track.id, 1, -played.timeIntervalSince1970) }
            if doneBefore { return (track.id, 2, 0) }
            // Shuffled, so that early on the songs done already represent the whole library.
            return (track.id, playedArtists.contains(artist(track)) ? 3 : 4, shuffled(track.id))
        }
        func batch(_ job: Job, _ entries: [Entry], where isIncluded: (Entry) -> Bool) -> Batch {
            Batch(job: job, songs: entries.filter(isIncluded).sorted { ($0.tier, $0.order, $0.id) < ($1.tier, $1.order, $1.id) }.map(\.id))
        }
        let analysis = tracks.filter(\.needsAnalysis).map { entry($0, doneBefore: $0.analysisVersion != nil) }
        let instruments = tracks.filter(\.needsInstruments).map { entry($0, doneBefore: $0.instrumentsVersion != nil) }
        let vibes = tracks.filter(\.needsVibe).map { entry($0, doneBefore: $0.vibeVersion != nil) }
        return [
            batch(.analysis, analysis) { $0.tier < 3 }, batch(.instruments, instruments) { $0.tier < 3 }, batch(.vibe, vibes) { $0.tier < 3 },
            // Vibes are the quickest, and matches are ranked by them.
            batch(.vibe, vibes) { $0.tier >= 3 && vibesOfUnplayed }, batch(.analysis, analysis) { $0.tier >= 3 }, batch(.instruments, instruments) { $0.tier >= 3 },
        ].filter { !$0.songs.isEmpty }
    }

    /// The same every time, unlike `Hasher`.
    private static func shuffled(_ id: String) -> Double {
        Double(id.utf8.reduce(0xcbf2_9ce4_8422_2325 as UInt64) { ($0 ^ UInt64($1)) &* 0x100_0000_01b3 })
    }
}
