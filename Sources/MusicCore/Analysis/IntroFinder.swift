import Foundation

/// How a song begins, for choosing one to open a set with.
public struct SongIntro: Codable, Hashable, Sendable {
    /// Where the first sound is, in seconds.
    public var start: Double
    /// Where the beat comes in, to within about two seconds. Nil if it hadn't by the end of what was heard.
    public var beat: Double?
    /// What is clearly heard before the beat.
    public var hasVocals: Bool, hasMelody: Bool
    /// How loud its first ten seconds are, where 1 is as loud as the rest.
    public var level: Double

    public init(start: Double, beat: Double?, hasVocals: Bool, hasMelody: Bool, level: Double) {
        (self.start, self.beat, self.hasVocals, self.hasMelody, self.level) = (start, beat, hasVocals, hasMelody, level)
    }

    /// Whether it has a beatless part that is long enough to notice.
    public var isBeatless: Bool { beat.map { $0 - start >= 8 } ?? true }

    /// How well it opens a set, from 0 to 1. Best is 15 to 60 seconds of melody or vocals before the beat comes in; a quiet
    /// beginning counts for a little without that.
    public var appeal: Double {
        let quiet = 0.2 * (1 - min(1, max(0, level)))
        // A song that never gets a beat leads nowhere, though it can still be a beginning.
        guard let beat else { return 0.3 + quiet }
        let length = beat - start
        let fit = length < 15 ? max(0, (length - 5) / 10) : length <= 60 ? 1 : max(0.3, 1 - (length - 60) / 60)
        return fit * (hasVocals || hasMelody ? 0.8 : 0.4) + quiet
    }
}

/// Finds where a song's beat comes in, and what is heard before it.
public enum IntroFinder {
    /// Bump when the algorithm changes so stored results are recomputed.
    public static let version = 1
    /// Songs of other lengths are never picked for sets.
    static let lengths = 90.0...900.0
    /// What the classifier is made for, and cymbals need.
    static let sampleRate = 44100.0
    /// A beat that takes longer to come in is no use, and the song's usual sound has to be heard too.
    private static let heard = 150.0
    /// The song is looked at in parts this long.
    static let part = 2.0
    /// How strong hits have to be next to the song's usual ones, and how sure the classifier of drums. Chosen on well-known songs.
    private static let hits: Float = 0.45, drums = 0.3

    /// What is heard in one part of a song, each from 0 to 1.
    struct Moment { var drums = 0.0, vocals = 0.0, melody = 0.0 }

    /// Nil if the song is silent or too short to tell.
    public static func intro(in url: URL) async throws -> SongIntro? {
        let samples = try await AudioDecoder.decodeExcerpts(url: url, sampleRate: sampleRate, count: 1, seconds: heard, margin: 0).first ?? []
        try Task.checkCancellation()
        guard Double(samples.count) > 20 * sampleRate else { return nil }
        return try find(samples) { try InstrumentClassifier.moments(in: $0, sampleRate: sampleRate, seconds: part) }
    }

    /// Both the drums that are heard and the hits that are measured can miss a beat, so the first to find one counts. Telling what is heard
    /// takes longest, so `listen` is only given the sound up to where the beat was measured.
    static func find(_ samples: [Float], listen: ([Float]) throws -> [Moment]) rethrows -> SongIntro? {
        let frame = Int(sampleRate / 100), perPart = Int(part * 100)
        func levels(_ samples: [Float]) -> [Float] {
            stride(from: 0, through: samples.count - frame, by: frame).map { Math.rootMeanSquare(samples[$0..<$0 + frame]) }
        }
        let all = levels(samples), count = all.count / perPart
        guard count > 5 else { return nil }
        func parts(_ value: (Range<Int>) -> Float) -> [Float] { (0..<count).map { value($0 * perPart..<($0 + 1) * perPart) } }
        let loudness = parts { Math.rootMeanSquare(all[$0]) }, usual = Self.usual(loudness)
        guard usual > 1e-4, let first = loudness.firstIndex(where: { $0 > 0.05 * usual }) else { return nil }

        /// How hard the sound gets louder in each part, against what is usual.
        func strength(_ levels: [Float]) -> [Float] {
            let rises = parts { range in
                let rises = range.map { $0 < 3 ? 0 : max(0, levels[$0] - levels[$0 - 3]) }
                return Math.rootMeanSquare(rises[...])
            }
            let typical = max(Self.usual(rises), 1e-6)
            return rises.map { $0 / typical }
        }
        // Kicks are in the lowest part of the sound, and hats and snares in the highest.
        let low = strength(levels(below(120, samples))), rest = below(5000, samples)
        let high = strength(levels(Math.subtract(samples[...], rest[...])))
        func arrival(_ isBeat: (Int) -> Bool) -> Int? {
            // One loud moment isn't a beat; most of the next eight seconds have to have one.
            (first..<count - 3).first { at in isBeat(at) && (at..<at + 4).count(where: isBeat) >= 3 }
        }
        let measured = arrival { max(low[$0], high[$0]) > hits }
        let moments = try listen(Array(samples.prefix(((measured ?? count) + 4) * perPart * frame)))
        let beat = [measured, arrival { moments.indices.contains($0) && moments[$0].drums > drums }].compactMap { $0 }.min()

        let before = moments.indices.clamped(to: first..<max(first + 1, beat ?? count))
        // To within a tenth of a second.
        let edge = all.indices.first { all[$0] > 0.05 * usual } ?? 0
        let start = (Double(edge / 10) / 10), opening = all[edge..<min(all.count, edge + 1000)]
        return SongIntro(start: start, beat: beat.map { max(start, Double($0) * part) }, hasVocals: moments[before].contains { $0.vocals > 0.3 },
                         hasMelody: moments[before].contains { $0.melody > 0.5 }, level: Double(Math.rootMeanSquare(opening) / usual))
    }

    private static func usual(_ values: [Float]) -> Float { values.sorted()[values.count * 3 / 4] }

    /// The part of the sound below a frequency.
    private static func below(_ frequency: Double, _ samples: [Float]) -> [Float] {
        let share = Float(1 - exp(-2 * .pi * frequency / sampleRate))
        var once: Float = 0, twice: Float = 0
        return samples.map { sample in
            once += share * (sample - once)
            twice += share * (once - twice)
            return twice
        }
    }
}
