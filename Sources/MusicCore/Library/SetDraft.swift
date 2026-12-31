import Foundation

/// A whole set worked out from its first song: each song mixes with the next, while the intensity follows a shape.
public struct SetDraft: Sendable {
    public enum Shape: String, CaseIterable, Sendable {
        case steady, build, windDown, peak

        /// How intense the set should be at a point in it, both from 0 to 1, if it starts at `start`.
        public func intensity(at place: Double, from start: Double) -> Double {
            let high = max(start, 0.95), low = min(start, 0.05), top = 0.65
            return switch self {
            case .steady: start
            case .build: start + (high - start) * place
            case .windDown: start + (low - start) * place
            // Two thirds in, then back to where it began.
            case .peak: place < top ? start + (high - start) * place / top : high + (start - high) * (place - top) / (1 - top)
            }
        }
    }

    public let start: Track
    /// What comes after the first song, each compared with the one before it.
    public private(set) var steps: [VibeMix.Step] = []
    /// Whether it's as long as was asked for, or the library ran out of songs that mix.
    public private(set) var isComplete = false
    public var songs: [Track] { [start] + steps.map(\.track) }
    public var duration: Double { songs.reduce(0) { $0 + $1.duration } }

    /// Longer songs would leave little room for others.
    private static let longest = 600.0
    /// How many unfinished sets are followed at once.
    private static let width = 40
    /// The set is long enough once less than this is left, as another song would take it further over than it's under.
    private static let slack = 120.0
    /// How much faster a set gets from its calmest to its most intense.
    private static let climb = 0.12

    private struct Way {
        var songs: [Int] = [], names: Set<Int>, artists: Set<Int>
        var end: (bpm: Double, key: MusicalKey)
        var seconds: Double, cost = 0.0
        var average: Double { cost / Double(max(songs.count, 1)) }
    }

    /// Nil if the first song's BPM or key isn't known. `skipping` are songs to use only if there aren't enough others.
    public init?(from start: Track, seconds: Double, shape: Shape, library: some Collection<Track>, skipping: Set<Track.ID> = [], vibes: VibeIndex,
                 songsByArtist: @escaping (Track) -> [Track], preferTags: Bool) {
        self.start = start
        let finder = VibeMix.Finder(library: library, vibes: vibes, genres: GenreFinder(songsByArtist: songsByArtist), preferTags: preferTags, halfAndDouble: false)
        guard let ends = finder.ends(of: start) else { return nil }
        let intensities = finder.songs.map { vibes.place(of: $0.track.id, on: .intense) }
        let own = vibes.place(of: start.id, on: .intense) ?? 0.5
        let distance = finder.distance(from: start)
        var distances = [Double?](repeating: nil, count: finder.songs.count)

        func find(skipping: Set<Track.ID>) -> (way: Way, isComplete: Bool)? {
            var ways = [Way(names: [finder.name(start)], artists: [finder.artist(start)], end: ends.end, seconds: start.duration)]
            var finished: [Way] = [], longest = ways[0]
            while !ways.isEmpty {
                if Task.isCancelled { return nil }
                var next: [(way: Int, song: Int, cost: Double)] = []
                for (i, way) in ways.enumerated() {
                    let place = min(1, way.seconds / seconds), wanted = shape.intensity(at: place, from: own)
                    let tempo = ends.end.bpm * (1 + Self.climb * (wanted - own))
                    for (relation, choice) in finder.choices(after: way.end) {
                        for song in choice {
                            let (track, edges) = finder.songs[song]
                            guard track.duration <= Self.longest, !skipping.contains(track.id) else { continue }
                            let labels = finder.labels(song)
                            if way.names.contains(labels.name) { continue }
                            let away = distances[song] ?? distance(song)
                            distances[song] = away
                            // The shape comes first: an intensity off by a twelfth weighs as much as a distant genre.
                            var cost = way.cost + away + VibeMix.Finder.cost(relation, change: edges.start.bpm / way.end.bpm - 1)
                            cost += VibeMix.Finder.offCourse(edges.end.bpm, from: tempo) + 6 * (intensities[song].map { abs($0 - wanted) } ?? 0.4)
                            if way.artists.contains(labels.artist) { cost += 2 * VibeMix.sameArtist }
                            next.append((i, song, cost))
                        }
                    }
                }
                next.sort { ($0.cost, $0.song, $0.way) < ($1.cost, $1.song, $1.way) }
                var seen: [Int: Int] = [:], kept: [Way] = [], count = 0
                for (i, song, cost) in next where count < Self.width && seen[song, default: 0] < 2 {
                    seen[song, default: 0] += 1
                    count += 1
                    var way = ways[i]
                    way.songs.append(song)
                    way.names.insert(finder.labels(song).name)
                    way.artists.insert(finder.labels(song).artist)
                    way.end = finder.songs[song].ends.end
                    way.seconds += finder.songs[song].track.duration
                    way.cost = cost
                    if way.seconds > longest.seconds { longest = way }
                    if way.seconds > seconds - Self.slack { finished.append(way) } else { kept.append(way) }
                }
                ways = kept
            }
            /// How far off the length is counts too.
            func score(_ way: Way) -> Double { way.average + abs(way.seconds - seconds) / seconds }
            return finished.min { score($0) < score($1) }.map { ($0, true) } ?? (longest, false)
        }
        guard var found = find(skipping: skipping) else { return }
        if !found.isComplete, !skipping.isEmpty, let any = find(skipping: []) { found = any }
        isComplete = found.isComplete
        let tracks = found.way.songs.map { finder.songs[$0].track }
        steps = zip([start] + tracks, tracks).compactMap { finder.step($1, after: $0) }
    }
}
