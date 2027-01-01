import Foundation

/// How another key relates to this one when mixing, best fit first.
public enum KeyRelation: Int, Comparable, Sendable {
    case same, relative, stepUp, stepDown

    public static func < (a: Self, b: Self) -> Bool { a.rawValue < b.rawValue }

    /// Nil when the keys are likely to clash.
    public init?(from: MusicalKey, to: MusicalKey) {
        let steps = (to.camelotNumber - from.camelotNumber + 12) % 12
        switch (steps, from.isMinor == to.isMinor) {
        case (0, true): self = .same
        case (0, false): self = .relative
        case (1, true): self = .stepUp
        case (11, true): self = .stepDown
        default: return nil
        }
    }

    public var label: String {
        switch self {
        case .same: "Same key"
        case .relative: "Relative key"
        case .stepUp: "One step up"
        case .stepDown: "One step down"
        }
    }
}

/// What else a song's key could be.
struct KeyDoubt: Equatable {
    /// Nil if that isn't known.
    let second: MusicalKey?
    let chance: Double

    /// A key from the song's tags isn't doubted.
    static let none = KeyDoubt(second: nil, chance: 0)
    /// For songs analyzed before second keys were kept: the average of 379 others.
    static let unknown = KeyDoubt(second: nil, chance: 0.2)

    /// How likely two songs are to clash after all, though their keys mix, because one or both really have their second key.
    static func risk(_ from: MusicalKey, _ fromDoubt: KeyDoubt, _ to: MusicalKey, _ toDoubt: KeyDoubt) -> Double {
        /// About half of all second keys mix with what the first one does.
        func clash(_ a: MusicalKey?, _ b: MusicalKey?) -> Double {
            guard let a, let b else { return 0.5 }
            return KeyRelation(from: a, to: b) == nil ? 1 : 0
        }
        let (a, b) = (fromDoubt.chance, toDoubt.chance)
        var risk = 0.0
        if a > 0 { risk += a * (1 - b) * clash(fromDoubt.second, to) }
        if b > 0 { risk += (1 - a) * b * clash(from, toDoubt.second) }
        if a > 0, b > 0 { risk += a * b * clash(fromDoubt.second, toDoubt.second) }
        return risk
    }
}

extension Track {
    /// How sure the key is that `mixing(at:preferTags:)` gives.
    func keyDoubt(at edge: SongEdge?, preferTags: Bool) -> KeyDoubt {
        let second: SecondKey?
        if edge?.key != nil { second = edge?.second } else {
            guard key(preferTags: preferTags)?.source == .detected else { return .none }
            second = secondKey
        }
        return second.map { KeyDoubt(second: $0.key, chance: $0.chance) } ?? .unknown
    }
}

public struct MixMatch: Identifiable, Sendable {
    public let track: Track
    public let relation: KeyRelation
    /// What the other song starts with, if that isn't the BPM or key it has as a whole.
    public let startBPM: Double?, startKey: MusicalKey?
    /// How far the tempo the other song starts at is from where this one ends, as a fraction: 0.02 is 2% faster.
    public let tempoChange: Double
    /// The other song counts at half or double this one's tempo.
    public let isHalfOrDouble: Bool
    public var id: Track.ID { track.id }

    public static let tempoRange = 0.06

    /// Songs to play after `track`: they start within ±6% of the BPM it ends at and in a key that mixes with
    /// the one it ends in, best fit first.
    public static func find(for track: Track, in tracks: some Sequence<Track>,
                            preferTags: Bool, includeHalfAndDouble: Bool) -> [MixMatch] {
        guard let end = track.mixing(at: track.ending, preferTags: preferTags) else { return [] }
        return tracks.compactMap { other -> MixMatch? in
            guard other.id != track.id,
                  let start = other.mixing(at: other.opening, preferTags: preferTags),
                  let relation = KeyRelation(from: end.key, to: start.key) else { return nil }
            for factor in includeHalfAndDouble ? [1, 2, 0.5] : [1] {
                let change = start.bpm * factor / end.bpm - 1
                if abs(change) <= tempoRange + 1e-9 {
                    let whole = other.mixing(at: nil, preferTags: preferTags)
                    return MixMatch(track: other, relation: relation,
                                    startBPM: whole?.bpm == start.bpm ? nil : start.bpm,
                                    startKey: whole?.key == start.key ? nil : start.key,
                                    tempoChange: change, isHalfOrDouble: factor != 1)
                }
            }
            return nil
        }
        .sorted { ($0.cost, $0.track.path) < ($1.cost, $1.track.path) }
    }

    /// How `track`, the song this one was found for, compares with it instead: slower by as much as this one is faster.
    func reversed(from track: Track) -> MixMatch {
        let relation: KeyRelation = switch relation {
        case .same: .same
        case .relative: .relative
        case .stepUp: .stepDown
        case .stepDown: .stepUp
        }
        return MixMatch(track: track, relation: relation, startBPM: nil, startKey: nil, tempoChange: 1 / (1 + tempoChange) - 1, isHalfOrDouble: isHalfOrDouble)
    }

    /// A same-key song 3% away ranks level with a neighbouring key at the same tempo.
    private var cost: Double {
        abs(tempoChange) + (relation == .same ? 0 : relation == .relative ? 0.02 : 0.03) + (isHalfOrDouble ? 0.03 : 0)
    }
}
