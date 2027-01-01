import Foundation

/// A whole set worked out from one or more of its songs: each song mixes with the next, while the intensity follows a shape.
public struct SetDraft: Sendable {
    public enum Shape: Hashable, Sendable {
        case steady, build, windDown, peak
        /// How intense it is at points spread evenly from the start to the end.
        case drawn([Double])

        /// Those that don't have to be drawn.
        public static let presets: [Shape] = [.steady, .build, .windDown, .peak]

        /// How far into the set it is at its most intense, for a shape that comes back down.
        private static let top = 0.65

        /// How intense the set should be at a point in it, both from 0 to 1, if it starts at `start`. A drawn one starts where it was drawn to.
        public func intensity(at place: Double, from start: Double) -> Double {
            let high = max(start, 0.95), low = min(start, 0.05), top = Self.top
            switch self {
            case .steady: return start
            case .build: return start + (high - start) * place
            case .windDown: return start + (low - start) * place
            // Two thirds in, then back to where it began.
            case .peak: return place < top ? start + (high - start) * place / top : high + (start - high) * (place - top) / (1 - top)
            case .drawn(let points):
                guard let last = points.last else { return start }
                let at = min(1, max(0, place)) * Double(points.count - 1), i = Int(at)
                return i + 1 < points.count ? points[i] + (points[i + 1] - points[i]) * (at - Double(i)) : last
            }
        }

        /// Where a set should start if it has to come past songs this intense.
        func ideal(through own: [Double]) -> Double {
            let lowest = own.min() ?? 0.5, highest = own.max() ?? 0.5
            return switch self {
            case .steady: own.reduce(0, +) / Double(max(1, own.count))
            case .build: min(0.2, lowest)
            case .windDown: max(0.85, highest)
            case .peak: min(0.25, lowest)
            case .drawn(let points): points.first ?? 0.5
            }
        }

        /// How far into the set a song this intense belongs, as early as it can be.
        func place(of own: Double, from start: Double) -> Double {
            let steps = 400
            func off(_ i: Int) -> Double { abs(intensity(at: Double(i) / Double(steps), from: start) - own) }
            let least = (0...steps).map(off).min() ?? 0
            return Double((0...steps).first { off($0) <= least + 1e-9 } ?? 0) / Double(steps)
        }
    }

    /// Where the songs that were asked for go: where their intensity fits, or in the order given, with the first of them at the start.
    public enum Placement: String, CaseIterable, Sendable { case best, first }

    /// The songs that were asked for, in the order they're played.
    public private(set) var seeds: [Track]
    public private(set) var songs: [Track]
    /// What comes after the first song, each compared with the one before it. Without those that don't mix with it.
    public private(set) var steps: [VibeMix.Step] = []
    /// Whether the first song was picked to open the set.
    public private(set) var hasIntro = false
    /// Whether it's as long as was asked for, or the library ran out of songs that mix.
    public private(set) var isComplete = false
    /// How intense the shape is at its start.
    public let base: Double
    public var duration: Double { songs.reduce(0) { $0 + $1.duration } }
    /// Songs that were asked for but that nothing leads to from the one before.
    public var stranded: [Track] {
        let mixed = Set(steps.map(\.id))
        return songs.dropFirst().filter { !mixed.contains($0.id) }
    }
    /// How long it takes until a song comes in.
    public func seconds(before song: Track) -> Double { songs.prefix { $0.id != song.id }.reduce(0) { $0 + $1.duration } }

    /// Longer songs would leave little room for others.
    fileprivate static let longest = 600.0
    /// How many unfinished sets are followed at once.
    fileprivate static let width = 40
    /// The set is long enough once less than this is left, as another song would take it further over than it's under.
    fileprivate static let slack = 120.0
    /// How much faster a set gets from its calmest to its most intense.
    fileprivate static let climb = 0.12
    /// How long a song usually is.
    fileprivate static let usual = 240.0
    /// How many songs can be asked for.
    public static let mostSeeds = 8

    /// Nil if the BPM or key of any of the songs isn't known, or there are none or too many. `skipping` are songs to use only if there aren't
    /// enough others. Those in `mixes` are from DJ mixes, where they start in the middle of another, so they aren't used as an intro.
    public init?(through own: [Track], seconds: Double, shape: Shape, placement: Placement = .best, library: some Collection<Track>, skipping: Set<Track.ID> = [],
                 mixes: Set<Track.ID> = [], vibes: VibeIndex, songsByArtist: @escaping (Track) -> [Track], preferTags: Bool) {
        guard let first = own.first, own.count <= Self.mostSeeds, Set(own.map(\.id)).count == own.count else { return nil }
        let intensities = own.map { vibes.place(of: $0.id, on: .intense) ?? 0.5 }
        (seeds, songs) = (own, own)
        base = placement == .first ? intensities[0] : shape.ideal(through: intensities)
        let finder = VibeMix.Finder(library: library, vibes: vibes, genres: GenreFinder(songsByArtist: songsByArtist), preferTags: preferTags, halfAndDouble: false)
        let search = Search(finder, seconds: seconds, shape: shape, base: base, mixes: mixes, vibes: vibes)
        let anchors = zip(own, intensities).compactMap { search.anchor($0, own: $1) }
        guard anchors.count == own.count else { return nil }

        // Where each goes, in order.
        let plan: [(anchor: Search.Anchor, time: Double)]
        if anchors.count == 1 {
            plan = [(anchors[0], placement == .first ? 0 : max(0, min(shape.place(of: intensities[0], from: base) * seconds, seconds - first.duration)))]
        } else {
            plan = search.plan(anchors, inOrder: placement == .first)
        }
        seeds = plan.map(\.anchor.track)
        let names = Set(own.map(finder.name)), artists = Set(own.map(finder.artist))

        func find(skipping: Set<Track.ID>) -> (songs: [Track], hasIntro: Bool, isComplete: Bool)? {
            var used = (names: names, artists: artists), songs: [Track] = [], elapsed = 0.0, isWhole = true
            func add(_ new: [Int]) {
                songs += new.map { finder.songs[$0].track }
                used.names.formUnion(new.map { finder.labels($0).name })
                used.artists.formUnion(new.map { finder.labels($0).artist })
                elapsed = songs.reduce(0) { $0 + $1.duration }
            }
            let opener = plan[0].anchor.track
            if placement == .best {
                // It may be just what the set should open with.
                let opens = plan[0].time < Self.usual / 2 && !mixes.contains(opener.id) && (opener.intro?.appeal ?? 0) >= 0.5
                if !opens { add(search.lead(to: plan[0].anchor, for: max(plan[0].time, Self.usual), skipping: skipping, used.names, used.artists)) }
            }
            let hasIntro = !songs.isEmpty
            for (i, (anchor, time)) in plan.enumerated() {
                if i > 0 {
                    if Task.isCancelled { return nil }
                    let between = search.between(plan[i - 1].anchor, anchor, from: elapsed, for: time - elapsed, skipping: skipping, used.names, used.artists)
                    if let between { add(between) } else { isWhole = false }
                }
                songs.append(anchor.track)
                elapsed += anchor.track.duration
            }
            // The last song may be the end.
            if elapsed > seconds - Self.slack, songs.count > 1 { return (songs, hasIntro, isWhole) }
            guard let rest = search.rest(after: plan[plan.count - 1].anchor, from: elapsed, skipping: skipping, used.names, used.artists) else { return nil }
            add(rest.way.songs)
            return (songs, hasIntro, isWhole && rest.isComplete)
        }
        songs = seeds
        guard var found = find(skipping: skipping) else { return }
        if !found.isComplete, !skipping.isEmpty, let any = find(skipping: []) { found = any }
        (isComplete, hasIntro) = (found.isComplete, found.hasIntro)
        set(found.songs, finder)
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
        let search = Search(finder, seconds: max(1, duration), shape: shape, base: base, mixes: mixes, vibes: vibes)
        guard let anchor = search.anchor(seeds[0], own: vibes.place(of: seeds[0].id, on: .intense) ?? 0.5) else { return nil }
        let used = Set(songs.map(finder.name)), artists = Set(songs.dropFirst().map(finder.artist))
        func best(skipping: Set<Track.ID>) -> Int? { search.intro(before: songs[1], of: anchor, skipping: skipping, used: used, artists: artists) }
        let new = best(skipping: skipping)
        guard let intro = new ?? best(skipping: []) else { return nil }
        var draft = self
        draft.set([finder.songs[intro].track] + songs.dropFirst(), finder)
        return (draft, new == nil)
    }
}

/// Finds what comes before, between and after the songs that were asked for.
private final class Search {
    struct Way {
        var songs: [Int] = [], names: Set<Int>, artists: Set<Int>
        /// What the next song has to mix with: how the last one ends, or going backwards, how the first one starts.
        var edge: (bpm: Double, key: MusicalKey)
        var seconds: Double, cost = 0.0
        var average: Double { cost / Double(max(songs.count, 1)) }
    }
    /// A song that was asked for, with how far others are from it.
    final class Anchor {
        let track: Track, ends: VibeMix.Ends, own: Double
        private let distance: (Int) -> Double
        private var distances: [Int: Double] = [:]

        init(_ track: Track, _ ends: VibeMix.Ends, own: Double, distance: @escaping (Int) -> Double) { (self.track, self.ends, self.own, self.distance) = (track, ends, own, distance) }

        func away(_ song: Int) -> Double {
            if let known = distances[song] { return known }
            let new = distance(song)
            distances[song] = new
            return new
        }
    }
    private typealias Next = (way: Int, song: Int, cost: Double)

    private let finder: VibeMix.Finder
    private let seconds: Double, shape: SetDraft.Shape, base: Double, mixes: Set<Track.ID>
    private let intensities: [Double?]

    init(_ finder: VibeMix.Finder, seconds: Double, shape: SetDraft.Shape, base: Double, mixes: Set<Track.ID>, vibes: VibeIndex) {
        (self.finder, self.seconds, self.shape, self.base, self.mixes) = (finder, seconds, shape, base, mixes)
        intensities = finder.songs.map { vibes.place(of: $0.track.id, on: .intense) }
    }

    /// Nil if the song's BPM or key isn't known.
    func anchor(_ track: Track, own: Double) -> Anchor? {
        finder.ends(of: track).map { Anchor(track, $0, own: own, distance: finder.distance(from: track)) }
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

    // MARK: Order

    /// When each song should come in: where the shape is as intense as it is, with room in between for the songs it takes to get from one
    /// to the next, and not bunched together if they could go anywhere. Every order is tried, unless it's given; then the first starts the set.
    func plan(_ anchors: [Anchor], inOrder: Bool) -> [(anchor: Anchor, time: Double)] {
        let count = anchors.count, spots = 48, step = seconds / Double(spots), all = 1 << count
        // How long it takes at least from the start of one to the start of another.
        let least = anchors.map { from in
            anchors.map { to in from.track.duration + (finder.match(from.track, to.track) != nil ? 0 : Double(max(1, finder.mixes(from.ends.end, to.ends.start) - 1)) * SetDraft.usual * 0.9) }
        }
        let even = seconds / Double(count + 1)
        func off(_ i: Int, _ spot: Int) -> Double {
            let time = Double(spot) * step
            return 6 * abs(anchors[i].own - wanted(at: time)) + 20 * max(0, time + anchors[i].track.duration - seconds) / seconds
        }
        /// The cheapest way to have placed a group of songs, by which is last and where.
        var costs = [Double](repeating: .infinity, count: all * count * spots), from = [Int](repeating: -1, count: all * count * spots)
        func index(_ group: Int, _ last: Int, _ spot: Int) -> Int { (group * count + last) * spots + spot }
        for i in 0..<count where !inOrder || i == 0 {
            for spot in 0..<(inOrder ? 1 : spots) { costs[index(1 << i, i, spot)] = inOrder ? 0 : off(i, spot) }
        }
        for group in 1..<all {
            for last in 0..<count where group & (1 << last) != 0 {
                for spot in 0..<spots {
                    let here = index(group, last, spot), cost = costs[here]
                    guard cost < .infinity else { continue }
                    for i in 0..<count where group & (1 << i) == 0 && (!inOrder || i == last + 1) {
                        for later in (spot + 1)..<max(spot + 1, spots) {
                            let gap = Double(later - spot) * step
                            let new = cost + off(i, later) + 20 * max(0, least[last][i] - gap) / seconds + max(0, even - gap) / even / 2
                            let there = index(group | 1 << i, i, later)
                            if new < costs[there] { (costs[there], from[there]) = (new, here) }
                        }
                    }
                }
            }
        }
        // Long songs in a short set may not fit at all, so they just follow each other.
        guard var at = (index(all - 1, 0, 0)..<all * count * spots).min(by: { costs[$0] < costs[$1] }), costs[at] < .infinity else {
            return anchors.enumerated().map { ($1, Double($0) * SetDraft.usual) }
        }
        var found: [(anchor: Anchor, time: Double)] = []
        while at >= 0 {
            found.append((anchors[at / spots % count], Double(at % spots) * step))
            at = from[at]
        }
        return found.reversed()
    }

    // MARK: Between

    /// The songs from one that was asked for to the next, for about this long. None if they mix and there's no room for more, and nil if
    /// nothing leads from one to the other.
    func between(_ a: Anchor, _ b: Anchor, from elapsed: Double, for length: Double, skipping: Set<Track.ID>, _ names: Set<Int>, _ artists: Set<Int>) -> [Int]? {
        let least = max(1, finder.mixes(a.ends.end, b.ends.start) - 1), planned = max(least, Int((length / SetDraft.usual).rounded()))
        // A few more than there's time for, if there's no shorter way.
        for most in [planned, planned + 1, planned + 3] {
            if Task.isCancelled { return nil }
            if let found = between(a, b, from: elapsed, for: length, least, planned, most, skipping, names, artists) { return found }
        }
        return nil
    }

    private func between(_ a: Anchor, _ b: Anchor, from elapsed: Double, for length: Double, _ least: Int, _ planned: Int, _ most: Int,
                         _ skipping: Set<Track.ID>, _ names: Set<Int>, _ artists: Set<Int>) -> [Int]? {
        let goal = b.ends.start
        /// What it costs to be off by this long.
        func late(_ seconds: Double) -> Double { 0.3 * abs(seconds) / SetDraft.usual }
        var found: (songs: [Int], score: Double)?
        if finder.match(a.track, b.track) != nil { found = ([], late(max(0, length))) }
        var ways = [Way(names: names, artists: artists, edge: a.ends.end, seconds: 0)]
        for count in 1...most {
            if Task.isCancelled { return nil }
            var next: [Next] = []
            for (i, way) in ways.enumerated() {
                let left = length - way.seconds, wanted = wanted(at: elapsed + way.seconds)
                let along = min(1, Double(count) / Double(planned + 1))
                let tempo = a.ends.end.bpm * pow(goal.bpm / a.ends.end.bpm, along)
                for (relation, choice) in finder.choices(after: way.edge) {
                    for song in choice {
                        let (track, edges) = finder.songs[song]
                        // Only what still leaves a way to the next one.
                        guard track.duration <= SetDraft.longest, !skipping.contains(track.id), finder.mixes(edges.end, goal) <= most - count + 1 else { continue }
                        let labels = finder.labels(song)
                        if way.names.contains(labels.name) { continue }
                        var cost = way.cost + a.away(song) * (1 - along) + b.away(song) * along + off(song, wanted)
                        cost += VibeMix.Finder.cost(relation, change: edges.start.bpm / way.edge.bpm - 1) + VibeMix.Finder.offCourse(edges.end.bpm, from: tempo)
                        if way.artists.contains(labels.artist) { cost += 2 * VibeMix.sameArtist }
                        let over = left - track.duration
                        if count >= least, KeyRelation(from: edges.end.key, to: goal.key) != nil, abs(goal.bpm / edges.end.bpm - 1) <= MixMatch.tempoRange + 1e-9 {
                            let score = cost / Double(count) + late(over)
                            if found.map({ score < $0.score }) ?? true { found = (way.songs + [song], score) }
                        }
                        // Further only if there's time, or no other way.
                        if over > SetDraft.slack || found == nil || count < least { next.append((i, song, cost)) }
                    }
                }
            }
            ways = best(next, of: ways, \.end)
            if ways.isEmpty { break }
        }
        return found?.songs
    }

    // MARK: After

    /// Nil if it was stopped.
    func rest(after last: Anchor, from elapsed: Double, skipping: Set<Track.ID>, _ names: Set<Int>, _ artists: Set<Int>) -> (way: Way, isComplete: Bool)? {
        var ways = [Way(names: names, artists: artists, edge: last.ends.end, seconds: elapsed)]
        var finished: [Way] = [], longest = ways[0]
        while !ways.isEmpty {
            if Task.isCancelled { return nil }
            var next: [Next] = []
            for (i, way) in ways.enumerated() {
                let wanted = wanted(at: way.seconds), tempo = last.ends.end.bpm * (1 + SetDraft.climb * (wanted - last.own))
                for (relation, choice) in finder.choices(after: way.edge) {
                    for song in choice {
                        let (track, edges) = finder.songs[song]
                        guard track.duration <= SetDraft.longest, !skipping.contains(track.id) else { continue }
                        let labels = finder.labels(song)
                        if way.names.contains(labels.name) { continue }
                        var cost = way.cost + last.away(song) + VibeMix.Finder.cost(relation, change: edges.start.bpm / way.edge.bpm - 1)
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
    private func fitAsIntro(_ song: Int, _ anchor: Anchor) -> Double {
        let wanted = wanted(at: 0)
        return anchor.away(song) + 6 * (intensities[song].map { max($0 - wanted, wanted - $0 - 0.25, 0) } ?? 0.4)
    }

    /// The songs that lead up to the first one, in order, for about this long. They're found last to first, and the one the set opens
    /// with is picked for how it begins. None if nothing mixes into it.
    func lead(to anchor: Anchor, for length: Double, skipping: Set<Track.ID>, _ names: Set<Int>, _ artists: Set<Int>) -> [Int] {
        var ways = [Way(names: names, artists: artists, edge: anchor.ends.start, seconds: 0)]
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

                        let fit = fitAsIntro(song, anchor)
                        let score = (mixing + fit) / Double(way.songs.count + 1) + opening(song, fit) + 3 * abs(left) / seconds
                        if found.map({ isLong && !$0.isLong || isLong == $0.isLong && score < $0.score }) ?? true { found = (way.songs + [song], isLong, score) }

                        guard left > SetDraft.slack else { continue }
                        let wanted = wanted(at: left), tempo = anchor.ends.start.bpm * (1 + SetDraft.climb * (wanted - anchor.own))
                        next.append((i, song, mixing + anchor.away(song) + VibeMix.Finder.offCourse(edges.start.bpm, from: tempo) + off(song, wanted)))
                    }
                }
            }
            ways = best(next, of: ways, \.start)
        }
        return found?.songs.reversed() ?? []
    }

    /// The best song to open a set that goes on with `second`.
    func intro(before second: Track, of anchor: Anchor, skipping: Set<Track.ID>, used: Set<Int>, artists: Set<Int>) -> Int? {
        guard let start = finder.ends(of: second)?.start else { return nil }
        var found: (song: Int, score: Double)?
        for (relation, choice) in finder.choices(before: start) {
            for song in choice {
                let (track, edges) = finder.songs[song], labels = finder.labels(song)
                guard track.duration <= SetDraft.longest, !skipping.contains(track.id), !used.contains(labels.name) else { continue }
                let fit = fitAsIntro(song, anchor), score = fit / 2 + opening(song, fit) + VibeMix.Finder.cost(relation, change: start.bpm / edges.end.bpm - 1)
                    + (artists.contains(labels.artist) ? VibeMix.sameArtist : 0)
                if found.map({ score < $0.score }) ?? true { found = (song, score) }
            }
        }
        return found?.song
    }
}
