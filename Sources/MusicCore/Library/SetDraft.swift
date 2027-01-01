import Foundation

/// A whole set worked out from one of its songs: each song mixes with the next, while the intensity follows a shape.
public struct SetDraft: Sendable {
    public enum Shape: String, CaseIterable, Sendable {
        case steady, build, windDown, peak

        /// How far into the set it is at its most intense, for a shape that comes back down.
        private static let top = 0.65

        /// How intense the set should be at a point in it, both from 0 to 1, if it starts at `start`.
        public func intensity(at place: Double, from start: Double) -> Double {
            let high = max(start, 0.95), low = min(start, 0.05), top = Self.top
            return switch self {
            case .steady: start
            case .build: start + (high - start) * place
            case .windDown: start + (low - start) * place
            // Two thirds in, then back to where it began.
            case .peak: place < top ? start + (high - start) * place / top : high + (start - high) * (place - top) / (1 - top)
            }
        }

        /// Where a set should start if it has to come past a song this intense.
        func ideal(through own: Double) -> Double {
            switch self {
            case .steady: own
            case .build: min(0.2, own)
            case .windDown: max(0.85, own)
            case .peak: min(0.25, own)
            }
        }

        /// How far into the set a song this intense belongs, on the way up if it could be either.
        func place(of own: Double, from start: Double) -> Double {
            let along = switch self {
            case .steady: 0.0
            case .build, .peak: (own - start) / (max(start, 0.95) - start)
            case .windDown: (start - own) / (start - min(start, 0.05))
            }
            return along.isFinite ? min(1, max(0, along)) * (self == .peak ? Self.top : 1) : 0
        }
    }

    /// Where the song that was asked for goes.
    public enum Placement: String, CaseIterable, Sendable { case best, first }

    /// The song that was asked for.
    public let seed: Track
    public private(set) var songs: [Track]
    /// What comes after the first song, each compared with the one before it.
    public private(set) var steps: [VibeMix.Step] = []
    /// Whether the first song was picked to open the set.
    public private(set) var hasIntro = false
    /// Whether it's as long as was asked for, or the library ran out of songs that mix.
    public private(set) var isComplete = false
    /// How intense the shape is at its start.
    public let base: Double
    public var duration: Double { songs.reduce(0) { $0 + $1.duration } }
    /// How long it takes until the song that was asked for comes in.
    public var secondsBefore: Double { songs.prefix { $0.id != seed.id }.reduce(0) { $0 + $1.duration } }

    /// Longer songs would leave little room for others.
    fileprivate static let longest = 600.0
    /// How many unfinished sets are followed at once.
    fileprivate static let width = 40
    /// The set is long enough once less than this is left, as another song would take it further over than it's under.
    fileprivate static let slack = 120.0
    /// How much faster a set gets from its calmest to its most intense.
    fileprivate static let climb = 0.12
    /// How long a song usually is.
    private static let usual = 240.0

    /// Nil if the song's BPM or key isn't known. `skipping` are songs to use only if there aren't enough others. Those in `mixes` are
    /// from DJ mixes, where they start in the middle of another, so they aren't used as an intro.
    public init?(from seed: Track, seconds: Double, shape: Shape, placement: Placement = .first, library: some Collection<Track>, skipping: Set<Track.ID> = [],
                 mixes: Set<Track.ID> = [], vibes: VibeIndex, songsByArtist: @escaping (Track) -> [Track], preferTags: Bool) {
        let own = vibes.place(of: seed.id, on: .intense) ?? 0.5
        (self.seed, songs) = (seed, [seed])
        base = placement == .first ? own : shape.ideal(through: own)
        let finder = VibeMix.Finder(library: library, vibes: vibes, genres: GenreFinder(songsByArtist: songsByArtist), preferTags: preferTags, halfAndDouble: false)
        guard let search = Search(finder, seed, own: own, seconds: seconds, shape: shape, base: base, mixes: mixes, vibes: vibes) else { return nil }

        func find(skipping: Set<Track.ID>) -> (before: [Int], after: Search.Way, isComplete: Bool)? {
            var before: [Int] = []
            if placement == .best {
                let place = min(shape.place(of: own, from: base) * seconds, seconds - seed.duration)
                // It may be just what the set should open with.
                let opens = place < Self.usual / 2 && !mixes.contains(seed.id) && (seed.intro?.appeal ?? 0) >= 0.5
                if !opens { before = search.lead(for: max(place, Self.usual), skipping: skipping) }
            }
            return search.rest(after: before, skipping: skipping).map { (before, $0.way, $0.isComplete) }
        }
        guard var found = find(skipping: skipping) else { return }
        if !found.isComplete, !skipping.isEmpty, let any = find(skipping: []) { found = any }
        (isComplete, hasIntro) = (found.isComplete, !found.before.isEmpty)
        set(found.before.map { finder.songs[$0].track } + [seed] + found.after.songs.map { finder.songs[$0].track }, finder)
    }

    private mutating func set(_ songs: [Track], _ finder: VibeMix.Finder) {
        self.songs = songs
        steps = zip(songs, songs.dropFirst()).compactMap { finder.step($1, after: $0) }
    }

    /// The same set with another intro, and whether all of those that fit had been shown, so that it started over. Nil if there's no other.
    public func swappingIntro(shape: Shape, library: some Collection<Track>, skipping: Set<Track.ID>, mixes: Set<Track.ID>, vibes: VibeIndex,
                              songsByArtist: @escaping (Track) -> [Track], preferTags: Bool) -> (draft: SetDraft, startedOver: Bool)? {
        guard hasIntro, songs.count > 1 else { return nil }
        let finder = VibeMix.Finder(library: library, vibes: vibes, genres: GenreFinder(songsByArtist: songsByArtist), preferTags: preferTags, halfAndDouble: false)
        guard let search = Search(finder, seed, own: vibes.place(of: seed.id, on: .intense) ?? 0.5, seconds: max(1, duration), shape: shape, base: base, mixes: mixes, vibes: vibes) else { return nil }
        let used = Set(songs.map(finder.name)), artists = Set(songs.dropFirst().map(finder.artist))
        func best(skipping: Set<Track.ID>) -> Int? { search.intro(before: songs[1], skipping: skipping, used: used, artists: artists) }
        let new = best(skipping: skipping)
        guard let intro = new ?? best(skipping: []) else { return nil }
        var draft = self
        draft.set([finder.songs[intro].track] + songs.dropFirst(), finder)
        return (draft, new == nil)
    }
}

/// Finds what comes before and after a song in a set.
private final class Search {
    struct Way {
        var songs: [Int] = [], names: Set<Int>, artists: Set<Int>
        /// What the next song has to mix with: how the last one ends, or going backwards, how the first one starts.
        var edge: (bpm: Double, key: MusicalKey)
        var seconds: Double, cost = 0.0
        var average: Double { cost / Double(max(songs.count, 1)) }
    }
    private typealias Next = (way: Int, song: Int, cost: Double)

    private let finder: VibeMix.Finder, seed: Track, ends: VibeMix.Ends
    private let own: Double, seconds: Double, shape: SetDraft.Shape, base: Double, mixes: Set<Track.ID>
    private let intensities: [Double?], distance: (Int) -> Double
    private var distances: [Double?]

    init?(_ finder: VibeMix.Finder, _ seed: Track, own: Double, seconds: Double, shape: SetDraft.Shape, base: Double, mixes: Set<Track.ID>, vibes: VibeIndex) {
        guard let ends = finder.ends(of: seed) else { return nil }
        (self.finder, self.seed, self.ends, self.own, self.seconds, self.shape, self.base, self.mixes) = (finder, seed, ends, own, seconds, shape, base, mixes)
        intensities = finder.songs.map { vibes.place(of: $0.track.id, on: .intense) }
        distance = finder.distance(from: seed)
        distances = Array(repeating: nil, count: finder.songs.count)
    }

    private func away(_ song: Int) -> Double {
        if let known = distances[song] { return known }
        let new = distance(song)
        distances[song] = new
        return new
    }

    private func wanted(at time: Double) -> Double { shape.intensity(at: min(1, max(0, time / seconds)), from: base) }

    /// The shape comes first: an intensity off by a twelfth weighs as much as a distant genre.
    private func off(_ song: Int, _ wanted: Double) -> Double { 6 * (intensities[song].map { abs($0 - wanted) } ?? 0.4) }

    /// The best ways on, but not all by way of the same few songs.
    private func best(_ next: [Next], of ways: [Way], _ edge: (VibeMix.Ends) -> (bpm: Double, key: MusicalKey)) -> [Way] {
        var seen: [Int: Int] = [:], kept: [Way] = []
        for (i, song, cost) in next.sorted(by: { ($0.cost, $0.song, $0.way) < ($1.cost, $1.song, $1.way) }) where kept.count < SetDraft.width && seen[song, default: 0] < 2 {
            seen[song, default: 0] += 1
            var way = ways[i]
            way.songs.append(song)
            way.names.insert(finder.labels(song).name)
            way.artists.insert(finder.labels(song).artist)
            way.edge = edge(finder.songs[song].ends)
            way.seconds += finder.songs[song].track.duration
            way.cost = cost
            kept.append(way)
        }
        return kept
    }

    // MARK: After

    /// Nil if it was stopped.
    func rest(after before: [Int], skipping: Set<Track.ID>) -> (way: Way, isComplete: Bool)? {
        let labels = before.map(finder.labels)
        var ways = [Way(names: Set(labels.map(\.name) + [finder.name(seed)]), artists: Set(labels.map(\.artist) + [finder.artist(seed)]), edge: ends.end,
                        seconds: before.reduce(seed.duration) { $0 + finder.songs[$1].track.duration })]
        var finished: [Way] = [], longest = ways[0]
        // The song may be the last.
        if !before.isEmpty, longest.seconds > seconds - SetDraft.slack { return (longest, true) }
        while !ways.isEmpty {
            if Task.isCancelled { return nil }
            var next: [Next] = []
            for (i, way) in ways.enumerated() {
                let wanted = wanted(at: way.seconds), tempo = ends.end.bpm * (1 + SetDraft.climb * (wanted - own))
                for (relation, choice) in finder.choices(after: way.edge) {
                    for song in choice {
                        let (track, edges) = finder.songs[song]
                        guard track.duration <= SetDraft.longest, !skipping.contains(track.id) else { continue }
                        let labels = finder.labels(song)
                        if way.names.contains(labels.name) { continue }
                        var cost = way.cost + away(song) + VibeMix.Finder.cost(relation, change: edges.start.bpm / way.edge.bpm - 1)
                        cost += VibeMix.Finder.offCourse(edges.end.bpm, from: tempo) + off(song, wanted)
                        if way.artists.contains(labels.artist) { cost += 2 * VibeMix.sameArtist }
                        next.append((i, song, cost))
                    }
                }
            }
            ways = best(next, of: ways, \.end)
            if let new = ways.max(by: { $0.seconds < $1.seconds }), new.seconds > longest.seconds { longest = new }
            finished += ways.filter { $0.seconds > seconds - SetDraft.slack }
            ways.removeAll { $0.seconds > seconds - SetDraft.slack }
        }
        /// How far off the length is counts too.
        func score(_ way: Way) -> Double { way.average + abs(way.seconds - seconds) / seconds }
        return finished.min { score($0) < score($1) }.map { ($0, true) } ?? (longest, false)
    }

    // MARK: Before

    /// What it costs to open the set with a song, besides how it fits in. How it begins counts for most, then how close it is.
    private func opening(_ song: Int, _ fit: Double) -> Double {
        let track = finder.songs[song].track
        // Made to open something already.
        let appeal = (track.intro?.appeal ?? 0) + (track.trackNumber == 1 ? 0.05 : 0)
        return (1 - appeal) / 2 + fit / 2 + (mixes.contains(track.id) ? 0.5 : 0)
    }

    /// How well a song fits at the start of the set. It may be somewhat calmer than the shape, but not more intense.
    private func fitAsIntro(_ song: Int) -> Double {
        let wanted = wanted(at: 0)
        return away(song) + 6 * (intensities[song].map { max($0 - wanted, wanted - $0 - 0.25, 0) } ?? 0.4)
    }

    /// The songs that lead up to the first one, in order, for about this long. They're found last to first, and the one the set opens
    /// with is picked for how it begins. None if nothing mixes into it.
    func lead(for length: Double, skipping: Set<Track.ID>) -> [Int] {
        var ways = [Way(names: [finder.name(seed)], artists: [finder.artist(seed)], edge: ends.start, seconds: 0)]
        /// The best that is about long enough, or if none is, at all.
        var found: (songs: [Int], isLong: Bool, score: Double)?
        while !ways.isEmpty, !Task.isCancelled {
            var next: [Next] = []
            for (i, way) in ways.enumerated() {
                for (relation, choice) in finder.choices(before: way.edge) {
                    for song in choice {
                        let (track, edges) = finder.songs[song]
                        guard track.duration <= SetDraft.longest, !skipping.contains(track.id) else { continue }
                        let labels = finder.labels(song)
                        if way.names.contains(labels.name) { continue }
                        var mixing = way.cost + VibeMix.Finder.cost(relation, change: way.edge.bpm / edges.end.bpm - 1)
                        if way.artists.contains(labels.artist) { mixing += 2 * VibeMix.sameArtist }
                        let left = length - way.seconds - track.duration, isLong = abs(left) <= 300

                        let fit = fitAsIntro(song)
                        let score = (mixing + fit) / Double(way.songs.count + 1) + opening(song, fit) + 3 * abs(left) / seconds
                        if found.map({ isLong && !$0.isLong || isLong == $0.isLong && score < $0.score }) ?? true { found = (way.songs + [song], isLong, score) }

                        guard left > SetDraft.slack else { continue }
                        let wanted = wanted(at: left), tempo = ends.start.bpm * (1 + SetDraft.climb * (wanted - own))
                        next.append((i, song, mixing + away(song) + VibeMix.Finder.offCourse(edges.start.bpm, from: tempo) + off(song, wanted)))
                    }
                }
            }
            ways = best(next, of: ways, \.start)
        }
        return found?.songs.reversed() ?? []
    }

    /// The best song to open a set that goes on with `second`.
    func intro(before second: Track, skipping: Set<Track.ID>, used: Set<Int>, artists: Set<Int>) -> Int? {
        guard let start = finder.ends(of: second)?.start else { return nil }
        var found: (song: Int, score: Double)?
        for (relation, choice) in finder.choices(before: start) {
            for song in choice {
                let (track, edges) = finder.songs[song], labels = finder.labels(song)
                guard track.duration <= SetDraft.longest, !skipping.contains(track.id), !used.contains(labels.name) else { continue }
                let fit = fitAsIntro(song), score = fit / 2 + opening(song, fit) + VibeMix.Finder.cost(relation, change: start.bpm / edges.end.bpm - 1)
                    + (artists.contains(labels.artist) ? VibeMix.sameArtist : 0)
                if found.map({ score < $0.score }) ?? true { found = (song, score) }
            }
        }
        return found?.song
    }
}
