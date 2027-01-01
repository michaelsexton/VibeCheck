import Foundation

/// Songs from the library that lead from each of the user's own to the next, where their tempo or key is too far apart
/// to mix. The user's songs stay in the order they're in.
public struct VibeMix: Sendable {
    public struct Step: Identifiable, Sendable {
        public let track: Track
        /// How it follows from the song before, or for one of `previous`, how it compares with the song after.
        public let match: MixMatch
        /// Its genre compared with that song.
        public let genre: GenreMatch?
        public var id: Track.ID { track.id }
    }

    public struct Gap: Identifiable, Sendable {
        public let from: Track, to: Track
        /// Empty if the two already mix. Nil if nothing in the library leads from one to the other.
        public let steps: [Step]?
        /// Not text, so that a list can't take it for a song's.
        public struct ID: Hashable, Sendable { let from: Track.ID, to: Track.ID }
        public var id: ID { ID(from: from.id, to: to.id) }
    }

    public private(set) var gaps: [Gap] = []
    /// The first of the user's songs, and some that it would mix well after.
    public private(set) var first: Track?
    public private(set) var previous: [Step] = []
    /// The last of the user's songs, and some that would mix well after it.
    public private(set) var last: Track?
    public private(set) var next: [Step] = []
    /// Songs from the tempo that was asked for to the first of the user's, each compared with the one after it, and from the last to the
    /// tempo to finish at. Empty if it's there already, and nil if nothing leads there or no tempo was asked for.
    public private(set) var leadIn: [Step]?, leadOut: [Step]?
    public private(set) var startBPM: Double?, finishBPM: Double?
    /// Own songs that are passed over because their BPM or key isn't known.
    public private(set) var unplaced: [Track] = []
    /// The user's songs with the ones between them, to be played or exported.
    public private(set) var songs: [Track] = []
    /// Whether songs that were to be skipped had to be picked, because there weren't enough others.
    public private(set) var repeatsSkipped = false
    /// Every song that was picked from the library.
    public var picks: [Track] { (previous + (leadIn ?? []) + gaps.flatMap { $0.steps ?? [] } + (leadOut ?? []) + next).map(\.track) }

    /// The user's songs with some of the picks added where they are in the mix, and any others at the end.
    public func adding(_ ids: Set<Track.ID>, to examples: [Track.ID]) -> [Track.ID] {
        var result = examples, left = ids.subtracting(examples)
        func insert(_ steps: [Step], before next: Track) {
            let added = steps.map(\.id).filter(left.contains)
            guard !added.isEmpty, let place = result.firstIndex(of: next.id) else { return }
            result.insert(contentsOf: added, at: place)
            left.subtract(added)
        }
        if let first { insert(previous + (leadIn ?? []), before: first) }
        for gap in gaps { insert(gap.steps ?? [], before: gap.to) }
        if let last, let place = result.firstIndex(of: last.id) {
            let added = (leadOut ?? []).map(\.id).filter(left.contains)
            result.insert(contentsOf: added, at: place + 1)
            left.subtract(added)
        }
        return result + left.sorted()
    }

    public init() {}

    /// Edits and intros make poor bridges, and so do whole mixes.
    private static let usefulLengths = IntroFinder.lengths
    /// How many more songs than strictly needed a gap may take, if there is no shorter way.
    private static let spare = 3
    /// How many unfinished ways across a gap are followed at once.
    private static let width = 60
    /// What another song by the same artist costs, in the terms of `VibeIndex.distance`.
    static let sameArtist = 0.5
    /// What it costs if two songs are certain to clash; see `KeyDoubt.risk`, which is seldom over a half. So vibe and genre still
    /// decide, and only between songs about equally close is the one with the safer key picked.
    static let clash = 0.25
    /// How many songs to suggest before the first one, and after the last.
    private static let edgeCount = 10
    /// How many of those are in each key that mixes, if there are enough songs that sound close to it.
    private static let perKey = 2

    /// How near to a tempo that was asked for is near enough.
    static let near = 0.02

    /// `skipping` are songs to pick only where nothing else fits.
    public init(own: [Track], startBPM: Double? = nil, finishBPM: Double? = nil, library: some Collection<Track>, skipping: [Track] = [], vibes: VibeIndex, songsByArtist: @escaping (Track) -> [Track],
                preferTags: Bool, includeHalfAndDouble: Bool) {
        let finder = Finder(library: library, vibes: vibes, genres: GenreFinder(songsByArtist: songsByArtist),
                            preferTags: preferTags, halfAndDouble: includeHalfAndDouble)
        // Counting every own song as used, wherever it is.
        var used = Set(own.map(finder.name))
        let skipped = Set(skipping.map(finder.name))
        for track in own {
            if Task.isCancelled { return }
            guard finder.ends(of: track) != nil else {
                unplaced.append(track)
                songs.append(track)
                continue
            }
            if let last {
                var bridge = finder.bridge(from: last, to: track, avoiding: used.union(skipped))
                if bridge == nil, !skipped.isEmpty {
                    bridge = finder.bridge(from: last, to: track, avoiding: used)
                    if bridge != nil { repeatsSkipped = true }
                }
                used.formUnion((bridge ?? []).map(finder.name))
                gaps.append(Gap(from: last, to: track, steps: bridge.map { bridge in
                    zip([last] + bridge, bridge).compactMap { finder.step($1, after: $0) }
                }))
                songs += bridge ?? []
            }
            songs.append(track)
            if first == nil { first = track }
            last = track
        }
        guard let first, let last else { return }
        (self.startBPM, self.finishBPM) = (startBPM, finishBPM)
        func lead(_ bpm: Double?, _ track: Track, isBefore: Bool) -> [Track]? {
            guard let bpm else { return nil }
            var found = finder.lead(to: bpm, besides: track, isBefore: isBefore, avoiding: used.union(skipped))
            if found == nil, !skipped.isEmpty {
                found = finder.lead(to: bpm, besides: track, isBefore: isBefore, avoiding: used)
                if found != nil { repeatsSkipped = true }
            }
            used.formUnion((found ?? []).map(finder.name))
            return found
        }
        if let found = lead(startBPM, first, isBefore: true) {
            leadIn = zip(found, found.dropFirst() + [first]).compactMap { finder.step($0, before: $1) }
            songs.insert(contentsOf: found, at: songs.firstIndex(of: first) ?? 0)
        }
        if let found = lead(finishBPM, last, isBefore: false) {
            leadOut = zip([last] + found, found).compactMap { finder.step($1, after: $0) }
            songs.insert(contentsOf: found, at: (songs.lastIndex(of: last) ?? songs.count - 1) + 1)
        }
        /// The best that aren't to be skipped, then the best of those if there aren't enough.
        func suggest(_ find: (_ avoiding: Set<Int>, _ found: [Track]) -> [Track]) -> [Track] {
            var found = find(used.union(skipped), [])
            if found.count < Self.edgeCount, !skipped.isEmpty {
                let more = find(used.union(found.map(finder.name)), found)
                if !more.isEmpty { repeatsSkipped = true }
                found += more
            }
            used.formUnion(found.map(finder.name))
            return found
        }
        // Any more would lead away from the tempo that was asked for.
        if finishBPM == nil { next = suggest { finder.varied(finder.after(last), like: last, avoiding: $0, besides: $1) }.compactMap { finder.step($0, after: last) } }
        if startBPM == nil { previous = suggest { finder.varied(finder.before(first), like: first, avoiding: $0, besides: $1) }.compactMap { finder.step($0, before: first) } }
    }

    /// Puts the next best song in place of one that was picked, leaving the rest as it is. `skipping` are songs to pick only if
    /// nothing else fits; if so, `ranOut` are all that do. Nil if there's no other song at all.
    public func swapping(_ id: Track.ID, library: some Collection<Track>, skipping: [Track], vibes: VibeIndex, songsByArtist: @escaping (Track) -> [Track],
                         preferTags: Bool, includeHalfAndDouble: Bool) -> (mix: VibeMix, ranOut: [Track.ID])? {
        let finder = Finder(library: library, vibes: vibes, genres: GenreFinder(songsByArtist: songsByArtist),
                            preferTags: preferTags, halfAndDouble: includeHalfAndDouble)
        let used = Set((songs + picks).map(finder.name)), skipped = Set(skipping.map(finder.name))
        func choose(_ fitting: [Track]) -> (track: Track, ranOut: [Track.ID])? {
            if let new = fitting.first(where: { !skipped.contains(finder.name($0)) }) { return (new, []) }
            return fitting.first.map { ($0, fitting.map(\.id)) }
        }
        var mix = self
        if let last, let i = next.firstIndex(where: { $0.id == id }) {
            let others = next.map(\.track).filter { $0.id != id }
            guard let new = choose(finder.others(finder.after(last), like: last, avoiding: used, notBy: others, insteadOf: id)), let step = finder.step(new.track, after: last) else { return nil }
            mix.next[i] = step
            return (mix, new.ranOut)
        }
        if let first, let i = previous.firstIndex(where: { $0.id == id }) {
            let others = previous.map(\.track).filter { $0.id != id }
            guard let new = choose(finder.others(finder.before(first), like: first, avoiding: used, notBy: others, insteadOf: id)), let step = finder.step(new.track, before: first) else { return nil }
            mix.previous[i] = step
            return (mix, new.ranOut)
        }
        for isBefore in [true, false] {
            guard let own = isBefore ? first : last, let bpm = isBefore ? startBPM : finishBPM, let steps = isBefore ? leadIn : leadOut,
                  let i = steps.firstIndex(where: { $0.id == id }) else { continue }
            var tracks = steps.map(\.track)
            let all = isBefore ? tracks + [own] : [own] + tracks, at = isBefore ? i : i + 1
            let before = at > 0 ? all[at - 1] : nil, after = at + 1 < all.count ? all[at + 1] : nil
            guard let new = choose(finder.leads(to: bpm, besides: own, before: before, after: after, avoiding: used, ratherNotBy: all.filter { $0.id != id })) else { return nil }
            tracks[i] = new.track
            if isBefore { mix.leadIn = zip(tracks, tracks.dropFirst() + [own]).compactMap { finder.step($0, before: $1) } }
            else { mix.leadOut = zip([own] + tracks, tracks).compactMap { finder.step($1, after: $0) } }
            mix.songs = songs.map { $0.id == id ? new.track : $0 }
            return (mix, new.ranOut)
        }
        for (g, gap) in gaps.enumerated() {
            guard var steps = gap.steps, let i = steps.firstIndex(where: { $0.id == id }) else { continue }
            let before = i > 0 ? steps[i - 1].track : gap.from, after = i + 1 < steps.count ? steps[i + 1].track : gap.to
            let others = steps.map(\.track).filter { $0.id != id }
            guard let new = choose(finder.between(before, after, in: gap, at: Double(i + 1) / Double(steps.count + 1), avoiding: used, ratherNotBy: others)),
                  let step = finder.step(new.track, after: before) else { return nil }
            steps[i] = step
            // The song after it is now compared with another one.
            if i + 1 < steps.count {
                guard let following = finder.step(after, after: new.track) else { return nil }
                steps[i + 1] = following
            }
            mix.gaps[g] = Gap(from: gap.from, to: gap.to, steps: steps)
            mix.songs = songs.map { $0.id == id ? new.track : $0 }
            return (mix, new.ranOut)
        }
        return nil
    }

    /// What a song has to be mixed by.
    struct Ends {
        let start: (bpm: Double, key: MusicalKey), end: (bpm: Double, key: MusicalKey)
        let startDoubt: KeyDoubt, endDoubt: KeyDoubt

        /// What it costs that a song ending like this may clash with one that starts like `next`.
        func risk(before next: Ends) -> Double { VibeMix.clash * KeyDoubt.risk(end.key, endDoubt, next.start.key, next.startDoubt) }
    }

    /// Also used by `SetDraft`.
    final class Finder {
        var genres: GenreFinder
        private let vibes: VibeIndex
        private let preferTags: Bool
        private let factors: [Double]
        /// Songs that could fill a gap.
        private(set) var songs: [(track: Track, ends: Ends)] = []
        /// Their places in `songs` by the key they start in, slowest first.
        private var byKey: [[Int]] = Array(repeating: [], count: 24)
        /// Names, artists and genres as numbers, which are quick to compare. Worked out once, for the songs that need it.
        struct Labels { let name: Int, artist: Int, genres: Int }
        private var labels: [Labels?]
        private var numbers: [String: Int] = [:]
        private var genreNumbers: [[String]: Int] = [:]
        private var genreLists: [[String]] = []

        init(library: some Collection<Track>, vibes: VibeIndex, genres: GenreFinder, preferTags: Bool, halfAndDouble: Bool) {
            (self.vibes, self.genres, self.preferTags) = (vibes, genres, preferTags)
            factors = halfAndDouble ? [1, 2, 0.5] : [1]
            labels = []
            // Nor is a damaged file any use.
            for track in library where usefulLengths.contains(track.duration) && track.problem == nil {
                if let ends = ends(of: track) { songs.append((track, ends)) }
            }
            songs.sort { ($0.ends.start.bpm, $0.track.path) < ($1.ends.start.bpm, $1.track.path) }
            for (i, song) in songs.enumerated() { byKey[song.ends.start.key.rawValue].append(i) }
            labels = Array(repeating: nil, count: songs.count)
        }

        private func number(_ text: String) -> Int {
            if let known = numbers[text] { return known }
            numbers[text] = numbers.count
            return numbers.count - 1
        }

        /// The same for every copy of a song.
        func name(_ track: Track) -> Int { number(SongName.key(title: track.title, artist: track.artist)) }
        func artist(_ track: Track) -> Int { number("artist\n" + ArtistName.normalize(track.primaryArtist)) }

        func labels(_ song: Int) -> Labels {
            if let known = labels[song] { return known }
            let track = songs[song].track, names = genres.genres(of: track).names
            let list = genreNumbers[names] ?? genreLists.count
            if list == genreLists.count {
                genreNumbers[names] = list
                genreLists.append(names)
            }
            let new = Labels(name: name(track), artist: artist(track), genres: list)
            labels[song] = new
            return new
        }

        /// How far songs are from one, by vibe and genre.
        func distance(from track: Track) -> (Int) -> Double {
            let likeness = vibes.likeness(to: track.id), own = genres.genres(of: track).names
            var known: [Int: GenreCloseness?] = [:]
            return { [self] song in
                let list = labels(song).genres
                let genre = known[list] ?? GenreMap.closeness(own, genreLists[list])
                known[list] = .some(genre)
                return VibeIndex.distance(likeness: likeness?(songs[song].track.id), genre: genre)
            }
        }

        func ends(of track: Track) -> Ends? {
            guard let start = track.mixing(at: track.opening, preferTags: preferTags),
                  let end = track.mixing(at: track.ending, preferTags: preferTags), start.bpm > 0, end.bpm > 0 else { return nil }
            return Ends(start: start, end: end, startDoubt: track.keyDoubt(at: track.opening, preferTags: preferTags),
                        endDoubt: track.keyDoubt(at: track.ending, preferTags: preferTags))
        }

        func match(_ a: Track, _ b: Track) -> MixMatch? {
            MixMatch.find(for: a, in: [b], preferTags: preferTags, includeHalfAndDouble: factors.count > 1).first
        }

        func step(_ track: Track, after before: Track) -> Step? {
            match(before, track).map { Step(track: track, match: $0, genre: genres.compare(track, with: before)) }
        }

        func step(_ track: Track, before after: Track) -> Step? {
            match(track, after).map { Step(track: track, match: $0.reversed(from: track), genre: genres.compare(track, with: after)) }
        }

        /// How many mixes it takes at least to get from one tempo and key to another.
        func mixes(_ from: (bpm: Double, key: MusicalKey), _ to: (bpm: Double, key: MusicalKey)) -> Int {
            let tempo = factors.map { factor in
                let ratio = to.bpm * factor / from.bpm
                // Slowing down takes slightly more of the song before than speeding up.
                return ratio >= 1 ? log(ratio) / log(1 + MixMatch.tempoRange) : log(ratio) / log(1 - MixMatch.tempoRange)
            }.min()!
            let turn = abs(from.key.camelotNumber - to.key.camelotNumber)
            let key = min(turn, 12 - turn) + (from.key.isMinor == to.key.isMinor ? 0 : 1)
            return max(1, Int((tempo - 1e-9).rounded(.up)), key)
        }

        // MARK: Gaps

        private struct Way {
            var songs: [Int] = []
            var names: Set<Int> = []
            var artists: Set<Int>
            var ends: Ends
            var end: (bpm: Double, key: MusicalKey) { ends.end }
            var cost = 0.0
        }

        /// Songs that lead from one to the other, none if they already mix. Nil if there's no way.
        func bridge(from a: Track, to b: Track, avoiding used: Set<Int>) -> [Track]? {
            guard let first = ends(of: a), let last = ends(of: b) else { return nil }
            let start = first.end, goal = last.start
            if match(a, b) != nil { return [] }
            let least = max(2, mixes(start, goal))
            let distances = (from: distance(from: a), to: distance(from: b))
            /// What there is to know about a song in this gap, whichever way leads to it.
            struct Known { let left: Int, from: Double, to: Double }
            var known: [Known?] = Array(repeating: nil, count: songs.count)
            // Aim for the closest way of counting the last song's tempo.
            let aim = factors.map { goal.bpm * $0 }.min { abs(log($0 / start.bpm)) < abs(log($1 / start.bpm)) }!

            for total in least...least + VibeMix.spare {
                var ways = [Way(artists: [artist(a), artist(b)], ends: first)]
                for step in 1..<total {
                    if Task.isCancelled { return nil }
                    let left = total - step, place = Double(step) / Double(total)
                    let ideal = start.bpm * pow(aim / start.bpm, place)
                    var next: [(way: Int, song: Int, cost: Double)] = []
                    for (i, way) in ways.enumerated() {
                        for (relation, choice) in choices(after: way.end) {
                            for song in choice {
                                let ends = songs[song].ends, about: Known
                                if let saved = known[song] { about = saved } else {
                                    let left = mixes(ends.end, goal)
                                    // Those too far off are never looked at closely.
                                    about = left > least + VibeMix.spare ? Known(left: left, from: 0, to: 0)
                                        : Known(left: left, from: distances.from(song), to: distances.to(song))
                                    known[song] = about
                                }
                                // Only what still leaves a way to the end.
                                guard about.left <= left else { continue }
                                let labels = labels(song)
                                if used.contains(labels.name) || way.names.contains(labels.name) { continue }
                                // Halfway across, a song should sound as much like the one as the other.
                                next.append((i, song, way.cost + Self.cost(relation, change: ends.start.bpm / way.end.bpm - 1) + Self.offCourse(ends.end.bpm, from: ideal)
                                    + way.ends.risk(before: ends) + (left == 1 ? ends.risk(before: last) : 0)
                                    + about.from * (1 - place) + about.to * place + (way.artists.contains(labels.artist) ? VibeMix.sameArtist : 0)))
                            }
                        }
                    }
                    ways = best(next, of: ways)
                    if ways.isEmpty { break }
                }
                if let way = ways.first(where: { way in way.songs.last.map { match(songs[$0].track, b) != nil } ?? false }) {
                    return way.songs.map { songs[$0].track }
                }
            }
            return nil
        }

        /// Songs that lead from a tempo to one of the user's own, or on from it to the tempo, in the order they're played. The key they
        /// start or finish in is free. Empty if it's there already, and nil if there's no way.
        func lead(to bpm: Double, besides track: Track, isBefore: Bool, avoiding used: Set<Int>) -> [Track]? {
            guard let own = ends(of: track) else { return nil }
            let from = isBefore ? own.start.bpm : own.end.bpm, step = log(1 + MixMatch.tempoRange), near = log(1 + VibeMix.near)
            func away(_ tempo: Double) -> Double { max(0, abs(log(bpm / tempo)) - near) }
            if away(from) <= 1e-9 { return [] }
            let least = max(1, Int((away(from) / step - 1e-9).rounded(.up))), distance = distance(from: track)
            var distances: [Int: Double] = [:]
            for total in least...least + VibeMix.spare {
                var ways = [Way(artists: [artist(track)], ends: own)]
                for place in 1...total {
                    if Task.isCancelled { return nil }
                    let ideal = from * pow(bpm / from, Double(place) / Double(total)), left = Double(total - place) * step
                    var next: [(way: Int, song: Int, cost: Double)] = []
                    for (i, way) in ways.enumerated() {
                        for (relation, choice) in isBefore ? choices(before: way.ends.start) : choices(after: way.ends.end) {
                            for song in choice {
                                let ends = songs[song].ends, far = isBefore ? ends.start.bpm : ends.end.bpm
                                // Only what still leaves a way there.
                                guard away(far) <= left + 1e-9 else { continue }
                                let labels = labels(song)
                                if used.contains(labels.name) || way.names.contains(labels.name) { continue }
                                let apart = distances[song] ?? distance(song)
                                distances[song] = apart
                                let change = isBefore ? way.ends.start.bpm / ends.end.bpm : ends.start.bpm / way.ends.end.bpm
                                next.append((i, song, way.cost + apart + Self.cost(relation, change: change - 1) + Self.offCourse(far, from: ideal)
                                    + (isBefore ? ends.risk(before: way.ends) : way.ends.risk(before: ends)) + (way.artists.contains(labels.artist) ? VibeMix.sameArtist : 0)))
                            }
                        }
                    }
                    ways = best(next, of: ways)
                    if ways.isEmpty { break }
                }
                if let way = ways.first { return (isBefore ? way.songs.reversed() : way.songs).map { songs[$0].track } }
            }
            return nil
        }

        /// What else could be at one place in such a lead, best first. The song at its far end has to be at the tempo.
        func leads(to bpm: Double, besides own: Track, before: Track?, after: Track?, avoiding used: Set<Int>, ratherNotBy others: [Track]) -> [Track] {
            let distance = distance(from: own), artists = Set(others.map(artist))
            let neighbors = before.map(self.after) ?? after.map(self.before) ?? []
            return neighbors.compactMap { one -> (song: Int, cost: Double)? in
                let (track, ends) = songs[one.song]
                guard !used.contains(labels(one.song).name) else { return nil }
                if before != nil, let after {
                    guard match(track, after) != nil else { return nil }
                } else if abs(log(bpm / (before == nil ? ends.start.bpm : ends.end.bpm))) > log(1 + VibeMix.near) + 1e-9 { return nil }
                return (one.song, one.cost + distance(one.song) + (artists.contains(labels(one.song).artist) ? VibeMix.sameArtist : 0))
            }
            .sorted { ($0.cost, $0.song) < ($1.cost, $1.song) }.map { songs[$0.song].track }
        }

        /// The cheapest ways on, but not all by way of the same few songs.
        private func best(_ next: [(way: Int, song: Int, cost: Double)], of ways: [Way]) -> [Way] {
            var seen: [Int: Int] = [:], kept: [Way] = []
            for (i, song, cost) in next.sorted(by: { ($0.cost, $0.song, $0.way) < ($1.cost, $1.song, $1.way) }) where kept.count < VibeMix.width && seen[song, default: 0] < 2 {
                seen[song, default: 0] += 1
                var way = ways[i]
                way.songs.append(song)
                way.names.insert(labels(song).name)
                way.artists.insert(labels(song).artist)
                (way.ends, way.cost) = (songs[song].ends, cost)
                kept.append(way)
            }
            return kept
        }

        /// Songs that mix with the one before and the one after, best first. `place` is how far across the gap they come.
        func between(_ before: Track, _ after: Track, in gap: Gap, at place: Double, avoiding used: Set<Int>, ratherNotBy others: [Track]) -> [Track] {
            guard let first = ends(of: before), let last = ends(of: after) else { return [] }
            let end = first.end
            let distances = (from: distance(from: gap.from), to: distance(from: gap.to))
            let artists = Set(([gap.from, gap.to] + others).map(artist))
            var found: [(song: Int, cost: Double)] = []
            for (relation, choice) in choices(after: end) {
                for song in choice {
                    guard let onward = match(songs[song].track, after), !used.contains(labels(song).name) else { continue }
                    found.append((song, Self.cost(relation, change: songs[song].ends.start.bpm / end.bpm - 1) + Self.cost(onward.relation, change: onward.tempoChange)
                        + first.risk(before: songs[song].ends) + songs[song].ends.risk(before: last)
                        + distances.from(song) * (1 - place) + distances.to(song) * place + (artists.contains(labels(song).artist) ? VibeMix.sameArtist : 0)))
                }
            }
            return found.sorted { ($0.cost, $0.song) < ($1.cost, $1.song) }.map { songs[$0.song].track }
        }

        /// A song that mixes with another, whichever comes first.
        struct Neighbor { let song: Int, relation: KeyRelation, cost: Double }

        func after(_ track: Track) -> [Neighbor] {
            guard let own = ends(of: track) else { return [] }
            return choices(after: own.end).flatMap { relation, choice in
                choice.map { song in
                    let ends = songs[song].ends
                    return Neighbor(song: song, relation: relation, cost: Self.cost(relation, change: ends.start.bpm / own.end.bpm - 1) + own.risk(before: ends))
                }
            }
        }

        func before(_ track: Track) -> [Neighbor] {
            guard let own = ends(of: track) else { return [] }
            let start = own.start
            return songs.enumerated().compactMap { song, one in
                let change = start.bpm / one.ends.end.bpm - 1
                guard abs(change) <= MixMatch.tempoRange + 1e-9, let relation = KeyRelation(from: one.ends.end.key, to: start.key) else { return nil }
                return Neighbor(song: song, relation: relation, cost: Self.cost(relation, change: change) + one.ends.risk(before: own))
            }
        }

        /// Best first, with whether each sounds close enough to be picked for its key.
        private func ranked(_ neighbors: [Neighbor], like track: Track, avoiding used: Set<Int>) -> [(neighbor: Neighbor, isClose: Bool)] {
            let distance = distance(from: track)
            // No further than one that nothing is known about.
            let limit = VibeIndex.distance(likeness: nil, genre: nil) + 1e-9
            return neighbors.filter { !used.contains(labels($0.song).name) }.map { one in
                let away = distance(one.song)
                return (Neighbor(song: one.song, relation: one.relation, cost: one.cost + away), away <= limit)
            }
            .sorted { ($0.neighbor.cost, $0.neighbor.song) < ($1.neighbor.cost, $1.neighbor.song) }
        }

        /// Up to `edgeCount` songs with those in `found`: some in each key, then those that fit best. One from each other artist.
        func varied(_ neighbors: [Neighbor], like track: Track, avoiding used: Set<Int>, besides found: [Track]) -> [Track] {
            let ranked = ranked(neighbors, like: track, avoiding: used), known = Set(found.map(\.id))
            var artists = Set(([track] + found).map(artist)), left = VibeMix.edgeCount - found.count
            var counts: [KeyRelation: Int] = [:], best: [Neighbor] = []
            for one in neighbors where known.contains(songs[one.song].track.id) { counts[one.relation, default: 0] += 1 }
            func pick(_ one: Neighbor) {
                guard left > 0, artists.insert(labels(one.song).artist).inserted else { return }
                best.append(one)
                counts[one.relation, default: 0] += 1
                left -= 1
            }
            for (one, isClose) in ranked where isClose && counts[one.relation, default: 0] < VibeMix.perKey { pick(one) }
            for (one, _) in ranked where left > 0 { pick(one) }
            return best.sorted { ($0.cost, $0.song) < ($1.cost, $1.song) }.map { songs[$0.song].track }
        }

        /// What could take a song's place, best first, starting with those in the same key so that there's still some of each.
        func others(_ neighbors: [Neighbor], like track: Track, avoiding used: Set<Int>, notBy others: [Track], insteadOf old: Track.ID) -> [Track] {
            let relation = neighbors.first { songs[$0.song].track.id == old }?.relation
            let ranked = ranked(neighbors, like: track, avoiding: used)
            func isAlike(_ one: (neighbor: Neighbor, isClose: Bool)) -> Bool { one.isClose && one.neighbor.relation == relation }
            var artists = Set(([track] + others).map(artist))
            return (ranked.filter(isAlike) + ranked.filter { !isAlike($0) }).compactMap { one in
                artists.insert(labels(one.neighbor.song).artist).inserted ? songs[one.neighbor.song].track : nil
            }
        }

        /// Songs either mix or don't, by tempo and key; which of those is best is up to vibe and genre. So this is too little to
        /// matter, other than between songs that are equally close, such as when none have been heard.
        static func cost(_ relation: KeyRelation, change: Double) -> Double {
            (abs(change) + (relation == .same ? 0 : relation == .relative ? 0.02 : 0.03)) / 1000
        }

        /// The same for the tempo a set or a gap should have reached, which any song that could be mixed with it is near enough to.
        static func offCourse(_ bpm: Double, from ideal: Double) -> Double {
            let off = abs(log(bpm / ideal))
            return off / 1000 + 5 * max(0, off - MixMatch.tempoRange)
        }

        /// Songs by the key they end in, slowest first. Only needed to work backwards.
        private lazy var byLastKey: [[Int]] = {
            var found: [[Int]] = Array(repeating: [], count: 24)
            for (i, song) in songs.enumerated() { found[song.ends.end.key.rawValue].append(i) }
            return found.map { $0.sorted { (songs[$0].ends.end.bpm, $0) < (songs[$1].ends.end.bpm, $1) } }
        }()

        /// Songs that one that starts like this can be mixed in after.
        func choices(before start: (bpm: Double, key: MusicalKey)) -> [(KeyRelation, ArraySlice<Int>)] {
            let slowest = start.bpm / (1 + MixMatch.tempoRange) - 1e-9, fastest = start.bpm / (1 - MixMatch.tempoRange) + 1e-9
            return byLastKey.indices.compactMap { number in
                guard let key = MusicalKey(rawValue: number), let relation = KeyRelation(from: key, to: start.key) else { return nil }
                return (relation, Self.part(of: byLastKey[number], from: slowest, to: fastest) { self.songs[$0].ends.end.bpm })
            }
        }

        /// The part of a list, slowest first, that is between two tempos.
        private static func part(of all: [Int], from slowest: Double, to fastest: Double, bpm: (Int) -> Double) -> ArraySlice<Int> {
            func first(_ isPast: (Double) -> Bool) -> Int {
                var low = 0, high = all.count
                while low < high {
                    let middle = (low + high) / 2
                    if isPast(bpm(all[middle])) { high = middle } else { low = middle + 1 }
                }
                return low
            }
            return all[first { $0 >= slowest }..<first { $0 > fastest }]
        }

        /// Songs that can be mixed in after one that ends like this.
        func choices(after end: (bpm: Double, key: MusicalKey)) -> [(KeyRelation, ArraySlice<Int>)] {
            let slowest = end.bpm * (1 - MixMatch.tempoRange) - 1e-9, fastest = end.bpm * (1 + MixMatch.tempoRange) + 1e-9
            return byKey.indices.compactMap { number in
                guard let key = MusicalKey(rawValue: number), let relation = KeyRelation(from: end.key, to: key) else { return nil }
                return (relation, Self.part(of: byKey[number], from: slowest, to: fastest) { self.songs[$0].ends.start.bpm })
            }
        }
    }
}
