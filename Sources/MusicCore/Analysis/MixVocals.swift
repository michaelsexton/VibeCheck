import Foundation

/// How clearly someone sings or raps where a song is mixed out and in, for telling whether two songs' vocals would clash.
public struct MixVocals: Codable, Equatable, Sendable {
    /// From 0 to 1 for every two seconds, from the mix point on.
    public var out: [Double], into: [Double]

    public init(out: [Double], into: [Double]) { (self.out, self.into) = (out, into) }

    /// Bump when the algorithm changes so stored results are found again.
    public static let version = 1
    private static let part = 2.0
    /// A little longer than any overlap, as the second song can be sped up.
    private static let heard = 22.0
    /// How clear vocals have to be to count, and for how many seconds both songs have to have them.
    static let clear = 0.3, clash = 4.0

    /// Without mix points, it goes by where a preview would mix the song. Nil if that isn't known.
    public static func find(for song: Track, _ points: MixPoints?) async throws -> MixVocals? {
        var places = points
        if places == nil, let bpm = song.correctedBPM ?? song.detectedBPM ?? song.taggedBPM { places = try await Transition.usualPlaces(in: song.url, bpm: bpm) }
        guard let places else { return nil }
        let rate = IntroFinder.sampleRate
        func vocals(from time: Double) async throws -> [Double] {
            let samples = try await AudioDecoder.decodePart(url: song.url, sampleRate: rate, from: time, seconds: heard)
            try Task.checkCancellation()
            guard samples.count >= Int(part * rate) else { return [] }
            return try InstrumentClassifier.moments(in: samples, sampleRate: rate, seconds: part).map { ($0.vocals * 100).rounded() / 100 }
        }
        return try await MixVocals(out: vocals(from: places.mixOut), into: vocals(from: places.mixIn))
    }

    /// Whether both have vocals at the same time for long enough to notice, while `self` is mixed into `next`. `bpm` is what this song
    /// ends at, and `speed` how fast the next one is played.
    public func clashes(with next: MixVocals, bpm: Double, speed: Double) -> Bool {
        func isSung(_ vocals: [Double], at time: Double) -> Bool {
            let i = Int(time / Self.part)
            func isClear(_ i: Int) -> Bool { vocals.indices.contains(i) && vocals[i] >= Self.clear }
            // A moment that is missed between two others is part of the same singing.
            return isClear(i) || (isClear(i - 1) && isClear(i + 1))
        }
        let both = stride(from: 0.25, to: Transition.usualOverlap(bpm: bpm), by: 0.5).count { isSung(out, at: $0) && isSung(next.into, at: $0 * speed) }
        return Double(both) / 2 >= Self.clash
    }

    /// The same for two songs that mix. False if they don't.
    public static func clash(from a: Track, _ vocals: MixVocals, to b: Track, _ next: MixVocals, preferTags: Bool) -> Bool {
        guard let bpm = a.mixing(at: a.ending, preferTags: preferTags)?.bpm, let match = Transition.match(from: a, to: b, preferTags: preferTags) else { return false }
        return vocals.clashes(with: next, bpm: bpm, speed: 1 / (1 + match.tempoChange))
    }
}
