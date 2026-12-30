import Foundation

/// Songs in an order where each mixes into the next: the user's own, and others from the library that lead
/// from one to another where their tempo or key is too far apart.
public struct VibeMix: Sendable {
    public struct Step: Identifiable, Sendable {
        public let track: Track
        /// One of the user's own songs, as opposed to one that fills a gap.
        public let isOwn: Bool
        /// How it follows from the song before. Nil for the first song, and where nothing in the library could fill the gap.
        public let match: MixMatch?
        /// Its genre compared with the song before.
        public let genre: GenreMatch?
        public var id: Track.ID { track.id }
    }

    public private(set) var steps: [Step] = []
    /// Own songs that can't be placed because their BPM or key isn't known.
    public private(set) var unplaced: [Track] = []
    public var songs: [Track] { steps.map(\.track) }
    /// How many gaps nothing could fill.
    public var gaps: Int { steps.dropFirst().count { $0.match == nil } }

    public init() {}

    /// Edits and intros make poor bridges, and so do whole mixes.
    private static let usefulLengths = 90.0...900.0
    /// How many more songs than strictly needed a gap may take, if there is no shorter way.
    private static let spare = 3
    /// How many unfinished ways across a gap are followed at once.
    private static let width = 60

    public init(own: [Track], library: some Collection<Track>, vibes: VibeIndex, songsByArtist: @escaping (Track) -> [Track],
                preferTags: Bool, includeHalfAndDouble: Bool) {
        let finder = Finder(library: library, vibes: vibes, genres: GenreFinder(songsByArtist: songsByArtist),
                            preferTags: preferTags, halfAndDouble: includeHalfAndDouble)
        unplaced = own.filter { finder.ends(of: $0) == nil }
        let ordered = finder.order(own.filter { finder.ends(of: $0) != nil })
        var used = Set(own.map(Finder.name))
        for (i, track) in ordered.enumerated() {
            if Task.isCancelled { return }
            if i > 0 {
                for bridge in finder.bridge(from: ordered[i - 1], to: track, avoiding: used) ?? [] {
                    used.insert(Finder.name(bridge))
                    append(bridge, isOwn: false, finder)
                }
            }
            append(track, isOwn: true, finder)
        }
    }

    private mutating func append(_ track: Track, isOwn: Bool, _ finder: Finder) {
        let before = steps.last?.track
        steps.append(Step(track: track, isOwn: isOwn, match: before.flatMap { finder.match($0, track) },
                          genre: before.flatMap { finder.genres.compare(track, with: $0) }))
    }

    /// What a song has to be mixed by.
    fileprivate struct Ends {
        let start: (bpm: Double, key: MusicalKey), end: (bpm: Double, key: MusicalKey)
    }

    private final class Finder {
        var genres: GenreFinder
        private let vibes: VibeIndex
        private let preferTags: Bool
        private let factors: [Double]
        /// Songs that could fill a gap by the key they start in, slowest first.
        private var byKey: [[(track: Track, ends: Ends)]] = Array(repeating: [], count: 24)

        init(library: some Collection<Track>, vibes: VibeIndex, genres: GenreFinder, preferTags: Bool, halfAndDouble: Bool) {
            (self.vibes, self.genres, self.preferTags) = (vibes, genres, preferTags)
            factors = halfAndDouble ? [1, 2, 0.5] : [1]
            for track in library where usefulLengths.contains(track.duration) {
                if let ends = ends(of: track) { byKey[ends.start.key.rawValue].append((track, ends)) }
            }
            for i in byKey.indices { byKey[i].sort { ($0.ends.start.bpm, $0.track.path) < ($1.ends.start.bpm, $1.track.path) } }
        }

        static func name(_ track: Track) -> String { SongName.key(title: track.title, artist: track.artist) }

        func ends(of track: Track) -> Ends? {
            guard let start = track.mixing(at: track.opening, preferTags: preferTags),
                  let end = track.mixing(at: track.ending, preferTags: preferTags), start.bpm > 0, end.bpm > 0 else { return nil }
            return Ends(start: start, end: end)
        }

        func match(_ a: Track, _ b: Track) -> MixMatch? {
            MixMatch.find(for: a, in: [b], preferTags: preferTags, includeHalfAndDouble: factors.count > 1).first
        }

        /// How many mixes it takes at least to get from one tempo and key to another.
        private func mixes(_ from: (bpm: Double, key: MusicalKey), _ to: (bpm: Double, key: MusicalKey)) -> Int {
            let tempo = factors.map { factor in
                let ratio = to.bpm * factor / from.bpm
                // Slowing down takes slightly more of the song before than speeding up.
                return ratio >= 1 ? log(ratio) / log(1 + MixMatch.tempoRange) : log(ratio) / log(1 - MixMatch.tempoRange)
            }.min()!
            let turn = abs(from.key.camelotNumber - to.key.camelotNumber)
            let key = min(turn, 12 - turn) + (from.key.isMinor == to.key.isMinor ? 0 : 1)
            return max(1, Int((tempo - 1e-9).rounded(.up)), key)
        }

        // MARK: Order

        /// The order with the smallest gaps, going up in tempo overall.
        func order(_ songs: [Track]) -> [Track] {
            guard songs.count > 1 else { return songs }
            let ends = songs.map { self.ends(of: $0)! }
            let gaps = ends.map { a in
                ends.map { b in Double(mixes(a.end, b.start)) + abs(log(b.start.bpm / a.end.bpm)) }
            }
            func length(_ way: [Int]) -> Double { zip(way, way.dropFirst()).reduce(0) { $0 + gaps[$1.0][$1.1] } }
            var best: [Int] = [], shortest = Double.infinity
            for first in songs.indices.prefix(12) {
                var way = [first], left = Set(songs.indices).subtracting([first])
                while let next = left.min(by: { (gaps[way.last!][$0], $0) < (gaps[way.last!][$1], $1) }) {
                    way.append(next)
                    left.remove(next)
                }
                // Turning stretches around until that no longer helps.
                var current = length(way), improved = songs.count <= 60
                while improved {
                    improved = false
                    for i in way.indices {
                        for j in way.indices where j > i {
                            var turned = way
                            turned[i...j].reverse()
                            let new = length(turned)
                            if new < current - 1e-9 { (way, current, improved) = (turned, new, true) }
                        }
                    }
                }
                if current < shortest - 1e-9 { (best, shortest) = (way, current) }
            }
            let back = Array(best.reversed())
            if ends[best.first!].start.bpm > ends[best.last!].start.bpm, length(back) <= shortest + 1 { best = back }
            return best.map { songs[$0] }
        }

        // MARK: Gaps

        private struct Way {
            var songs: [Track] = []
            var names: Set<String> = []
            var artists: Set<String> = []
            var end: (bpm: Double, key: MusicalKey)
            var cost = 0.0
        }

        /// Songs that lead from one to the other, none if they already mix. Nil if there's no way.
        func bridge(from a: Track, to b: Track, avoiding used: Set<String>) -> [Track]? {
            guard let start = ends(of: a)?.end, let goal = ends(of: b)?.start else { return nil }
            if match(a, b) != nil { return [] }
            let least = max(2, mixes(start, goal))
            // Halfway across, a song should sound as much like the one as the other.
            let likeness = (vibes.likeness(to: a.id), vibes.likeness(to: b.id)), ownGenres = (genres.genres(of: a).names, genres.genres(of: b).names)
            var known: [Track.ID: (from: Double, to: Double)] = [:]
            func distance(_ track: Track, _ place: Double) -> Double {
                let ends: (from: Double, to: Double)
                if let saved = known[track.id] {
                    ends = saved
                } else {
                    let names = genres.genres(of: track).names
                    ends = (Self.vibeCost(likeness.0?(track.id)) + Self.genreCost(GenreMap.closeness(ownGenres.0, names)),
                            Self.vibeCost(likeness.1?(track.id)) + Self.genreCost(GenreMap.closeness(ownGenres.1, names)))
                    known[track.id] = ends
                }
                return ends.from * (1 - place) + ends.to * place
            }
            let near = Set([a, b].map { ArtistName.normalize($0.primaryArtist) })
            // Aim for the closest way of counting the last song's tempo.
            let aim = factors.map { goal.bpm * $0 }.min { abs(log($0 / start.bpm)) < abs(log($1 / start.bpm)) }!

            for total in least...least + VibeMix.spare {
                var ways = [Way(artists: near, end: start)]
                for step in 1..<total {
                    if Task.isCancelled { return nil }
                    let left = total - step, place = Double(step) / Double(total)
                    let ideal = start.bpm * pow(aim / start.bpm, place)
                    var next: [Way] = []
                    for way in ways {
                        for number in byKey.indices {
                            guard let key = MusicalKey(rawValue: number), let relation = KeyRelation(from: way.end.key, to: key) else { continue }
                            for (track, ends) in songs(in: number, around: way.end.bpm) {
                                // Only what still leaves a way to the end.
                                guard mixes(ends.end, goal) <= left else { continue }
                                let name = Self.name(track), artist = ArtistName.normalize(track.primaryArtist)
                                if used.contains(name) || way.names.contains(name) { continue }
                                let change = abs(ends.start.bpm / way.end.bpm - 1)
                                let cost = way.cost + change + (relation == .same ? 0 : relation == .relative ? 0.02 : 0.03)
                                    + abs(log(ends.end.bpm / ideal)) + distance(track, place) + (way.artists.contains(artist) ? 0.1 : 0)
                                next.append(Way(songs: way.songs + [track], names: way.names.union([name]), artists: way.artists.union([artist]), end: ends.end, cost: cost))
                            }
                        }
                    }
                    ways = Self.best(next)
                    if ways.isEmpty { break }
                }
                if let way = ways.first(where: { way in way.songs.last.map { match($0, b) != nil } ?? false }) { return way.songs }
            }
            return nil
        }

        /// The cheapest ways, but not all by way of the same few songs.
        private static func best(_ ways: [Way]) -> [Way] {
            var seen: [Track.ID: Int] = [:], kept: [Way] = []
            for way in ways.sorted(by: { ($0.cost, $0.songs.last!.path) < ($1.cost, $1.songs.last!.path) }) {
                let last = way.songs.last!.id
                if seen[last, default: 0] < 2 {
                    seen[last, default: 0] += 1
                    kept.append(way)
                    if kept.count == VibeMix.width { break }
                }
            }
            return kept
        }

        /// Songs starting in a key within mixing range of a tempo.
        private func songs(in key: Int, around bpm: Double) -> ArraySlice<(track: Track, ends: Ends)> {
            let all = byKey[key]
            func first(_ isPast: (Double) -> Bool) -> Int {
                var low = 0, high = all.count
                while low < high {
                    let middle = (low + high) / 2
                    if isPast(all[middle].ends.start.bpm) { high = middle } else { low = middle + 1 }
                }
                return low
            }
            let slowest = bpm * (1 - MixMatch.tempoRange) - 1e-9, fastest = bpm * (1 + MixMatch.tempoRange) + 1e-9
            return all[first { $0 >= slowest }..<first { $0 > fastest }]
        }

        /// In the same terms as tempo, where 0.01 is a 1% change. A song that hasn't been heard is in between.
        private static func vibeCost(_ likeness: Float?) -> Double { 0.12 * (1 - Double(likeness ?? 0)) / 2 }

        private static func genreCost(_ closeness: GenreCloseness?) -> Double {
            switch closeness {
            case .same: 0
            case .close: 0.015
            case .related: 0.035
            case nil: 0.05
            case .distant: 0.08
            }
        }
    }
}
