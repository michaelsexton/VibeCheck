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

public struct MixMatch: Identifiable, Sendable {
    public let track: Track
    public let relation: KeyRelation
    /// How far the other song's tempo is from this one, as a fraction: 0.02 is 2% faster.
    public let tempoChange: Double
    /// The other song counts at half or double this one's tempo.
    public let isHalfOrDouble: Bool
    public var id: Track.ID { track.id }

    public static let tempoRange = 0.06

    /// Songs within ±6% of `track`'s BPM and in a key that mixes with it, best fit first.
    public static func find(for track: Track, in tracks: some Sequence<Track>,
                            preferTags: Bool, includeHalfAndDouble: Bool) -> [MixMatch] {
        guard let bpm = track.bpm(preferTags: preferTags)?.value,
              let key = track.key(preferTags: preferTags)?.value else { return [] }
        return tracks.compactMap { other -> MixMatch? in
            guard other.id != track.id,
                  let otherBPM = other.bpm(preferTags: preferTags)?.value,
                  let otherKey = other.key(preferTags: preferTags)?.value,
                  let relation = KeyRelation(from: key, to: otherKey) else { return nil }
            for factor in includeHalfAndDouble ? [1, 2, 0.5] : [1] {
                let change = otherBPM * factor / bpm - 1
                if abs(change) <= tempoRange + 1e-9 {
                    return MixMatch(track: other, relation: relation, tempoChange: change, isHalfOrDouble: factor != 1)
                }
            }
            return nil
        }
        .sorted { ($0.cost, $0.track.path) < ($1.cost, $1.track.path) }
    }

    /// A same-key song 3% away ranks level with a neighbouring key at the same tempo.
    private var cost: Double {
        abs(tempoChange) + (relation == .same ? 0 : relation == .relative ? 0.02 : 0.03) + (isHalfOrDouble ? 0.03 : 0)
    }
}
