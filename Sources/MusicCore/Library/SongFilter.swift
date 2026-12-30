/// What songs in a list must have. Everything that is set has to fit.
public struct SongFilter: Equatable, Sendable {
    public var lowestBPM: Double?
    public var highestBPM: Double?
    public var key: MusicalKey?
    /// Whether keys that mix with `key` fit as well.
    public var includesMixingKeys = true
    /// As `GenreEntry` names them. A song must be in one of these.
    public var genres: Set<String> = []
    /// True for those a song must have, false for those it must not.
    public var instruments: [Instrument: Bool] = [:]
    /// The end of each scale that songs must clearly be at, where true is the high end.
    public var vibe: [VibeScale: Bool] = [:]

    public init() {}

    public var isEmpty: Bool {
        lowestBPM == nil && highestBPM == nil && key == nil && genres.isEmpty && instruments.isEmpty && vibe.isEmpty
    }

    public enum Verdict: Sendable {
        case fits, doesNot
        /// Nothing known about the song rules it out, but something that matters hasn't been found yet.
        case unknown
    }

    /// `inGenres` are the songs of all the chosen genres.
    public func check(_ track: Track, preferTags: Bool, vibes: VibeIndex, inGenres: Set<Track.ID>) -> Verdict {
        if !genres.isEmpty, !inGenres.contains(track.id) { return .doesNot }
        var verdict = Verdict.fits
        if lowestBPM != nil || highestBPM != nil {
            if let bpm = track.bpm(preferTags: preferTags)?.value {
                // As it's shown, so that 124.04 is within "up to 124".
                let shown = (bpm * 10).rounded() / 10
                var low = lowestBPM ?? 0, high = highestBPM ?? .infinity
                if low > high { swap(&low, &high) }
                if shown < low || shown > high { return .doesNot }
            } else { verdict = .unknown }
        }
        if let wanted = key {
            if let own = track.key(preferTags: preferTags)?.value {
                if own != wanted, !includesMixingKeys || KeyRelation(from: wanted, to: own) == nil { return .doesNot }
            } else { verdict = .unknown }
        }
        if !instruments.isEmpty {
            if let found = track.instruments {
                if !instruments.allSatisfy({ found.contains($0) == $1 }) { return .doesNot }
            } else { verdict = .unknown }
        }
        if !vibe.isEmpty {
            if vibes.contains(track.id) {
                if !vibe.allSatisfy({ vibes.isClearly(track.id, $0, high: $1) }) { return .doesNot }
            } else { verdict = .unknown }
        }
        return verdict
    }
}
