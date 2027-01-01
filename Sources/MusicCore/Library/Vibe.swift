import Foundation

/// A quality that songs have more or less of, and its opposite.
public enum VibeScale: String, CaseIterable, Sendable {
    case dark, euphoric, intense, groovy, epic, organic

    public var high: String { rawValue.capitalized }
    public var low: String {
        switch self {
        case .dark: "Bright"
        case .euphoric: "Melancholic"
        case .intense: "Calm"
        case .groovy: "Airy"
        case .epic: "Minimal"
        case .organic: "Synthetic"
        }
    }

    /// How a song further towards one end compares with another.
    func comparative(high: Bool) -> String {
        switch self {
        case .dark: high ? "darker" : "brighter"
        case .euphoric: high ? "more euphoric" : "more melancholic"
        case .intense: high ? "more intense" : "calmer"
        case .groovy: high ? "groovier" : "airier"
        case .epic: high ? "more epic" : "more minimal"
        case .organic: high ? "more organic" : "more synthetic"
        }
    }

    /// Whether the words for these ends of two scales say much the same. In a 360-song library, over half the songs
    /// at one were also at the other; chance would make it a third.
    static func overlap(_ a: (scale: VibeScale, high: Bool), _ b: (scale: VibeScale, high: Bool)) -> Bool {
        switch Set([a.scale, b.scale]) {
        // Euphoric and bright, melancholic and dark.
        case [.euphoric, .dark]: a.high != b.high
        // Euphoric and groovy, but airy songs needn't be melancholic.
        case [.euphoric, .groovy]: a.high && b.high
        default: false
        }
    }
}

/// A feeling the user has named, defined by songs that have it.
public struct CustomVibe: Identifiable, Codable, Hashable, Sendable {
    public let id: UUID
    public var name: String
    /// In the user's order. Kept even while a song is missing, in case its folder comes back.
    public var examples: [Track.ID]
    /// Whether to suggest songs that lead from each example to the next, rather than those most like them. Nil is no.
    public var isMix: Bool?
    /// The tempos that a mix should start and finish at. Nil leaves that to the first and last example.
    public var startBPM: Double?, finishBPM: Double?
    /// Suggestions the user said don't have this vibe, latest last. Nil is none.
    public var rejected: [Track.ID]?

    /// Turns songs down as suggestions. Examples can't be.
    public mutating func reject(_ songs: some Sequence<Track.ID>) {
        let known = Set(examples + (rejected ?? []))
        rejected = (rejected ?? []) + songs.filter { !known.contains($0) }
    }

    /// Adding a song as an example, or allowing it, takes back that it was turned down.
    public mutating func allow(_ songs: Set<Track.ID>) { rejected?.removeAll(where: songs.contains) }

    public init(id: UUID = UUID(), name: String, examples: [Track.ID] = []) {
        self.id = id
        self.name = name
        self.examples = examples
    }
}

/// What the listener heard in each song, in one block of memory so that large libraries stay fast.
public struct VibeVectors: Sendable {
    public private(set) var ids: [Track.ID] = []
    public private(set) var size = 0
    /// Every song's vector, one after another, each of unit length.
    fileprivate private(set) var values: [Float] = []

    public init() {}

    mutating func reserve(_ songs: Int, size: Int) {
        ids.reserveCapacity(songs)
        values.reserveCapacity(songs * size)
    }

    /// The first song decides the size; any vector that differs is ignored.
    public mutating func append(_ id: Track.ID, _ vector: some Collection<Float>) {
        if ids.isEmpty { size = vector.count }
        guard size > 0, vector.count == size else { return }
        let length = vector.reduce(0) { $0 + $1 * $1 }.squareRoot()
        ids.append(id)
        values.append(contentsOf: vector.lazy.map { length > 0 ? $0 / length : 0 })
    }

    /// Each song's dot product with `direction`.
    fileprivate func along(_ direction: [Float]) -> [Float] {
        guard !ids.isEmpty else { return [] }
        return Math.product(values, direction, rows: ids.count, columns: 1, shared: size)
    }

    fileprivate func vector(_ row: Int) -> [Float] { Array(values[row * size..<(row + 1) * size]) }

    fileprivate var average: [Float] { Math.divide(Math.sumOfRows(values, width: size), Float(max(ids.count, 1))) }
}

/// Places songs on the vibe scales and finds ones that feel alike, always relative to the songs heard so far.
public struct VibeIndex: Sendable {
    /// Below this many songs, a place in the library says little.
    public static let minimumSongs = 20
    /// How far into an end of a scale a song must be to be described by it.
    public static let clearly = 2.0 / 3
    /// How far apart on a scale two songs must be to be told apart by it.
    public static let noticeable = 1.0 / 3
    /// How many words describe a song at most, and how many compare two. More would be hard to take in.
    static let wordsToDescribe = 2, wordsToCompare = 2

    /// For each scale, directions through CLAP's space from its low to its high end.
    public typealias Directions = [String: [[Float]]]

    private let vectors: VibeVectors
    private let rows: [Track.ID: Int]
    /// What every song shares says nothing about how they differ, so songs are compared around the average.
    private let average: [Float]
    /// Each song's distance from the average.
    private let distances: [Float]
    private let places: [VibeScale: [Double]]

    public static func directions(in folder: URL) throws -> Directions {
        try JSONDecoder().decode(Directions.self, from: Data(contentsOf: folder.appending(path: "scales.json")))
    }

    public init(_ vectors: VibeVectors = VibeVectors(), scales: Directions = [:]) {
        self.vectors = vectors
        let count = vectors.ids.count
        rows = Dictionary(zip(vectors.ids, 0..<count), uniquingKeysWith: { $1 })
        let average = vectors.average
        self.average = average
        // The vectors have unit length, so |v - a|² is 1 - 2v·a + a·a.
        let size = Math.dot(average, average)
        distances = vectors.along(average).map { max(0, 1 - 2 * $0 + size).squareRoot() }

        var places: [VibeScale: [Double]] = [:]
        if count >= Self.minimumSongs {
            for scale in VibeScale.allCases {
                let wordings = (scales[scale.rawValue] ?? []).filter { $0.count == vectors.size }
                guard !wordings.isEmpty else { continue }
                var totals = [Double](repeating: 0, count: count)
                for wording in wordings {
                    let scores = Math.doubles(vectors.along(wording))
                    let mean = Math.mean(scores)
                    let spread = max(Math.rootMeanSquare(Math.add(-mean, scores)), 1e-9)
                    for i in totals.indices { totals[i] += (scores[i] - mean) / spread }
                }
                let order = totals.indices.sorted { a, b in
                    totals[a] == totals[b] ? vectors.ids[a] < vectors.ids[b] : totals[a] < totals[b]
                }
                var place = [Double](repeating: 0, count: count)
                for (rank, row) in order.enumerated() { place[row] = Double(rank) / Double(count - 1) }
                places[scale] = place
            }
        }
        self.places = places
    }

    public var songCount: Int { vectors.ids.count }
    public func contains(_ id: Track.ID) -> Bool { rows[id] != nil }

    /// From 0, the furthest song towards the low end, to 1 for the high end.
    public func place(of id: Track.ID, on scale: VibeScale) -> Double? {
        guard let row = rows[id] else { return nil }
        return places[scale]?[row]
    }

    /// Whether a song is clearly at the given end of a scale.
    public func isClearly(_ id: Track.ID, _ scale: VibeScale, high: Bool) -> Bool {
        guard let place = place(of: id, on: scale) else { return false }
        return high ? place >= Self.clearly : place <= 1 - Self.clearly
    }

    /// The qualities a song has most clearly, such as ["Dark", "Airy"], leaving out any that repeat each other or the genre.
    public func description(of id: Track.ID, genre: String? = nil) -> [String] {
        let named = Set((genre ?? "").lowercased().split { !$0.isLetter }.map(String.init))
        // "Synthetic house" says nothing new, and "organic house" sounds like a contradiction, though "organic trip hop" doesn't.
        // Rock is expected to be played by people, so only the opposite is worth saying.
        let genres = GenreMap.genres(in: genre), electronic = genres.filter(GenreMap.isElectronic)
        let canBeSynthetic = electronic.isEmpty, canBeOrganic = electronic.allSatisfy(GenreMap.isOftenPlayed) && !genres.contains(where: GenreMap.isRock)
        let found = VibeScale.allCases.compactMap { scale -> Quality? in
            guard let place = place(of: id, on: scale), let word = place >= Self.clearly ? scale.high : place <= 1 - Self.clearly ? scale.low : nil,
                  !named.contains(word.lowercased()), scale != .organic || (place > 0.5 ? canBeOrganic : canBeSynthetic) else { return nil }
            return Quality(word: word, scale: scale, high: place > 0.5, strength: abs(place - 0.5))
        }
        let chosen = Self.strongest(found, limit: Self.wordsToDescribe)
        // Dark and intense together is what listeners call menacing.
        return chosen.map(\.word) == ["Dark", "Intense"] ? ["Menacing"] : chosen.map(\.word)
    }

    /// A phrase such as "Dark, airy trip hop", or nil if the song hasn't been placed.
    public func summary(of id: Track.ID, genre: String?) -> String? {
        guard contains(id), !places.isEmpty else { return nil }
        let genre = genre.flatMap(GenreName.inSentence)
        let words = description(of: id, genre: genre).joined(separator: ", ").lowercased()
        let phrase = switch (words.isEmpty, genre) {
        case (false, let genre?): "\(words) \(genre)"
        case (false, nil): words
        case (true, let genre?): "\(genre) without a strong vibe"
        case (true, nil): "no strong vibe"
        }
        return phrase.prefix(1).uppercased() + phrase.dropFirst()
    }

    /// How another song's vibe differs most, such as "Darker, calmer", or "Same vibe" if it hardly does.
    /// Nil unless both have been placed.
    public func comparison(of other: Track.ID, with id: Track.ID) -> String? {
        guard let found = differences(of: other, from: id) else { return nil }
        guard steps(found.count) > 0 else { return "Same vibe" }
        let phrase = Self.strongest(found, limit: Self.wordsToCompare).map(\.word).joined(separator: ", ")
        return phrase.prefix(1).uppercased() + phrase.dropFirst()
    }

    /// Puts the songs closest to `id` in vibe and genre first. Tempo and key only decide which songs mix at all, so they
    /// don't count here, except that equally close ones keep their order.
    public func closestFirst(_ matches: [MixMatch], to id: Track.ID, genres: [Track.ID: GenreMatch]) -> [MixMatch] {
        let likeness = likeness(to: id)
        let distances = matches.map { Self.distance(likeness: likeness?($0.id), genre: genres[$0.id]?.closeness) }
        return matches.indices.sorted { (distances[$0], $0) < (distances[$1], $1) }.map { matches[$0] }
    }

    /// How far apart two songs are in vibe and genre: 0 if they sound the same and share a genre. A distant genre counts as much
    /// as going from sounding very alike to only somewhat. A song that hasn't been heard is neither alike nor different.
    static func distance(likeness: Float?, genre: GenreCloseness?) -> Double {
        let apart = switch genre {
        case .same: 0.0
        case .close: 0.05
        case .related: 0.15
        case nil: 0.25
        case .distant: 0.5
        }
        return 1 - Double(likeness ?? 0) + apart
    }

    /// From 0 for none of the scales to 3 for all of them, however many there are, so that adding
    /// scales neither makes "Same vibe" rare nor makes genre matter less. Halves go down, so one scale in six is none.
    private func steps(_ differing: Int) -> Int { Int((Double(differing * 3) / Double(max(places.count, 1)) - 0.5).rounded(.up)) }

    private struct Quality {
        let word: String
        let scale: VibeScale
        let high: Bool
        let strength: Double
    }

    private func differences(of other: Track.ID, from id: Track.ID) -> [Quality]? {
        guard !places.isEmpty, contains(id), contains(other) else { return nil }
        return VibeScale.allCases.compactMap { scale in
            guard let a = place(of: id, on: scale), let b = place(of: other, on: scale), abs(b - a) >= Self.noticeable else { return nil }
            return Quality(word: scale.comparative(high: b > a), scale: scale, high: b > a, strength: abs(b - a))
        }
    }

    /// The qualities with the most behind them that don't repeat a stronger one, in their original order.
    private static func strongest(_ found: [Quality], limit: Int) -> [Quality] {
        var chosen: [Int] = []
        for i in found.indices.sorted(by: { (-found[$0].strength, $0) < (-found[$1].strength, $1) }) where chosen.count < limit {
            let repeats = chosen.contains { VibeScale.overlap((found[$0].scale, found[$0].high), (found[i].scale, found[i].high)) }
            if !repeats { chosen.append(i) }
        }
        return chosen.sorted().map { found[$0] }
    }

    /// How alike songs are to this one, from -1 for opposites to 1. Nil if it hasn't been heard.
    func likeness(to id: Track.ID) -> ((Track.ID) -> Float?)? {
        guard let row = rows[id], distances[row] > 0 else { return nil }
        let direction = Math.divide(Math.subtract(vectors.vector(row)[...], average[...]), distances[row])
        let offset = Math.dot(average, direction), along = vectors.along(direction)
        return { [rows, distances] other in
            rows[other].flatMap { distances[$0] > 0 ? (along[$0] - offset) / distances[$0] : nil }
        }
    }

    public func nearest(to id: Track.ID, limit: Int) -> [Track.ID] { matching([id], limit: limit) }

    /// How alike every song is to whichever of these it is most like.
    private func closest(to songs: Set<Int>) -> [Float] {
        var best = [Float](repeating: -1, count: vectors.ids.count)
        for row in songs where distances[row] > 0 {
            let direction = Math.divide(Math.subtract(vectors.vector(row)[...], average[...]), distances[row])
            let offset = Math.dot(average, direction), along = vectors.along(direction)
            for i in best.indices where distances[i] > 0 { best[i] = max(best[i], (along[i] - offset) / distances[i]) }
        }
        return best
    }

    /// Songs that best fit what the examples have in common, closest first. Those in `rejected` are left out, and songs that
    /// sound more like one of them than like any example go down by how much more.
    public func matching(_ examples: [Track.ID], rejected: [Track.ID] = [], limit: Int) -> [Track.ID] {
        let known = Set(examples.compactMap { rows[$0] })
        guard !known.isEmpty else { return [] }
        var shared = [Float](repeating: 0, count: vectors.size)
        for row in known.sorted() where distances[row] > 0 {
            shared = Math.add(shared, Math.divide(Math.subtract(vectors.vector(row)[...], average[...]), distances[row]))
        }
        let length = Math.dot(shared, shared).squareRoot()
        if length > 0 { shared = Math.divide(shared, length) }
        let offset = Math.dot(average, shared)
        var likeness = zip(vectors.along(shared), distances).map { $1 > 0 ? ($0 - offset) / $1 : 0 }
        let wrong = Set(rejected.compactMap { rows[$0] }).subtracting(known)
        if !wrong.isEmpty {
            // Tried against other ways of learning with made-up users who wanted a genre, with or without vocals, or calm or intense.
            let own = closest(to: known), other = closest(to: wrong)
            for i in likeness.indices { likeness[i] -= max(0, other[i] - own[i]) }
        }
        let ranked = likeness.indices.filter { !known.contains($0) && !wrong.contains($0) }.sorted { a, b in
            likeness[a] == likeness[b] ? vectors.ids[a] < vectors.ids[b] : likeness[a] > likeness[b]
        }
        return ranked.prefix(limit).map { vectors.ids[$0] }
    }
}
