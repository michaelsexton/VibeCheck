import Accelerate
import Foundation

/// A pair of opposite qualities that a song sits between.
public enum VibeScale: String, CaseIterable, Sendable {
    case dark, intense, dreamy

    public var high: String { rawValue.capitalized }
    public var low: String {
        switch self {
        case .dark: "Bright"
        case .intense: "Calm"
        case .dreamy: "Groovy"
        }
    }

    /// How a song further towards one end compares with another.
    func comparative(high: Bool) -> String {
        switch self {
        case .dark: high ? "darker" : "brighter"
        case .intense: high ? "more intense" : "calmer"
        case .dreamy: high ? "dreamier" : "groovier"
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
        var result = [Float](repeating: 0, count: ids.count)
        vDSP_mmul(values, 1, direction, 1, &result, 1, vDSP_Length(ids.count), 1, vDSP_Length(size))
        return result
    }

    fileprivate func vector(_ row: Int) -> [Float] { Array(values[row * size..<(row + 1) * size]) }

    fileprivate var average: [Float] {
        var sum = [Float](repeating: 0, count: size)
        values.withUnsafeBufferPointer { all in
            for row in ids.indices { vDSP_vadd(sum, 1, all.baseAddress! + row * size, 1, &sum, 1, vDSP_Length(size)) }
        }
        return vDSP.divide(sum, Float(max(ids.count, 1)))
    }
}

/// Places songs on the vibe scales and finds ones that feel alike, always relative to the songs heard so far.
public struct VibeIndex: Sendable {
    /// Below this many songs, a place in the library says little.
    public static let minimumSongs = 20
    /// How far into an end of a scale a song must be to be described by it.
    public static let clearly = 2.0 / 3
    /// How far apart on a scale two songs must be to be told apart by it.
    public static let noticeable = 1.0 / 3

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
        let size = vDSP.dot(average, average)
        distances = vectors.along(average).map { max(0, 1 - 2 * $0 + size).squareRoot() }

        var places: [VibeScale: [Double]] = [:]
        if count >= Self.minimumSongs {
            for scale in VibeScale.allCases {
                var totals = [Double](repeating: 0, count: count)
                for wording in scales[scale.rawValue] ?? [] where wording.count == vectors.size {
                    let scores = vDSP.floatToDouble(vectors.along(wording))
                    let mean = vDSP.mean(scores)
                    let spread = max(vDSP.rootMeanSquare(vDSP.add(-mean, scores)), 1e-9)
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

    /// The qualities a song clearly has, such as ["Dark", "Dreamy"].
    public func description(of id: Track.ID) -> [String] {
        var words = VibeScale.allCases.compactMap { scale in
            isClearly(id, scale, high: true) ? scale.high : isClearly(id, scale, high: false) ? scale.low : nil
        }
        // Dark and intense together is what listeners call menacing.
        if isClearly(id, .dark, high: true), isClearly(id, .intense, high: true) { words.append("Menacing") }
        return words
    }

    /// A phrase such as "Dark, calm, dreamy trip hop", or nil if the song hasn't been placed.
    public func summary(of id: Track.ID, genre: String?) -> String? {
        guard place(of: id, on: .dark) != nil else { return nil }
        let words = description(of: id).joined(separator: ", ").lowercased(), genre = genre.flatMap(GenreName.inSentence)
        let phrase = switch (words.isEmpty, genre) {
        case (false, let genre?): "\(words) \(genre)"
        case (false, nil): words
        case (true, let genre?): "\(genre) without a strong vibe"
        case (true, nil): "no strong vibe"
        }
        return phrase.prefix(1).uppercased() + phrase.dropFirst()
    }

    /// How another song's vibe differs, such as "Darker, calmer", or "Same vibe". Nil unless both have been placed.
    public func comparison(of other: Track.ID, with id: Track.ID) -> String? {
        guard let words = differences(of: other, from: id) else { return nil }
        let phrase = words.joined(separator: ", ")
        return phrase.isEmpty ? "Same vibe" : phrase.prefix(1).uppercased() + phrase.dropFirst()
    }

    /// Puts the songs closest to `id` in vibe and genre first, otherwise keeping the order. Each scale on which the
    /// vibe differs counts as much as one step in genre. Songs not known to be close go after those that are.
    public func closestFirst(_ matches: [MixMatch], to id: Track.ID, genres: [Track.ID: GenreMatch]) -> [MixMatch] {
        let ranks = matches.map { match in
            (differences(of: match.id, from: id)?.count ?? 1) + (genres[match.id]?.closeness ?? .related).rawValue
        }
        return matches.indices.sorted { (ranks[$0], $0) < (ranks[$1], $1) }.map { matches[$0] }
    }

    private func differences(of other: Track.ID, from id: Track.ID) -> [String]? {
        var words: [String] = []
        for scale in VibeScale.allCases {
            guard let a = place(of: id, on: scale), let b = place(of: other, on: scale) else { return nil }
            if abs(b - a) >= Self.noticeable { words.append(scale.comparative(high: b > a)) }
        }
        return words
    }

    /// How alike songs are to this one, from -1 for opposites to 1. Nil if it hasn't been heard.
    func likeness(to id: Track.ID) -> ((Track.ID) -> Float?)? {
        guard let row = rows[id], distances[row] > 0 else { return nil }
        let direction = vDSP.divide(vDSP.subtract(vectors.vector(row), average), distances[row])
        let offset = vDSP.dot(average, direction), along = vectors.along(direction)
        return { [rows, distances] other in
            rows[other].flatMap { distances[$0] > 0 ? (along[$0] - offset) / distances[$0] : nil }
        }
    }

    public func nearest(to id: Track.ID, limit: Int) -> [Track.ID] { matching([id], limit: limit) }

    /// Songs that best fit what the examples have in common, closest first.
    public func matching(_ examples: [Track.ID], limit: Int) -> [Track.ID] {
        let known = Set(examples.compactMap { rows[$0] })
        guard !known.isEmpty else { return [] }
        var shared = [Float](repeating: 0, count: vectors.size)
        for row in known.sorted() where distances[row] > 0 {
            shared = vDSP.add(shared, vDSP.divide(vDSP.subtract(vectors.vector(row), average), distances[row]))
        }
        let offset = vDSP.dot(average, shared)
        let likeness = zip(vectors.along(shared), distances).map { $1 > 0 ? ($0 - offset) / $1 : 0 }
        let ranked = likeness.indices.filter { !known.contains($0) }.sorted { a, b in
            likeness[a] == likeness[b] ? vectors.ids[a] < vectors.ids[b] : likeness[a] > likeness[b]
        }
        return ranked.prefix(limit).map { vectors.ids[$0] }
    }
}
