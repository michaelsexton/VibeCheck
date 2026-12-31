import Foundation

/// How to play the end of one song into the start of the next: where each comes in, and how fast the second one goes.
/// Times are in seconds, in each song's own time unless they say otherwise.
public struct Transition: Sendable, Equatable {
    public let from: URL, to: URL
    /// The part of the first song that is played. It's alone at first, for `lead` seconds.
    public let start: Double, end: Double
    public let lead: Double
    /// Where the second song comes in, and how much of it is played.
    public let entry: Double, length: Double
    /// How fast the second song is played, to be in time with the first.
    public let speed: Double
    /// How well the beats line up, from 0 to 1. Low where either song has no clear beat there.
    public let fit: Double

    /// How long both are heard.
    public var overlap: Double { end - start - lead }
    public var duration: Double { lead + length / speed }
    /// Under this, the beats can't be told to be together.
    public static let clearFit = 0.2

    /// How much of the first song is heard alone, and of the second.
    private static let before = 10.0, after = 12.0
    /// How much of each song is listened to. A fade or an intro can be long.
    private static let heard = 60.0
    /// The overlap is 32 beats, which is how long most phrases are, but within these.
    private static let beats = 32.0, overlaps = 8.0...20.0
    /// Fades are left out from where the sound drops to this much of its usual level.
    private static let faded: Float = 0.25, silent: Float = 0.1
    /// How far the known BPM may be off.
    private static let doubt = 0.015

    /// Nil if the first song doesn't end in a tempo and key that mix with those the second starts in.
    public static func find(from a: Track, to b: Track, preferTags: Bool) async throws -> Transition? {
        guard let bpm = a.mixing(at: a.ending, preferTags: preferTags)?.bpm, let match = match(from: a, to: b, preferTags: preferTags) else { return nil }
        return try await find(from: a.url, to: b.url, bpm: bpm, speed: 1 / (1 + match.tempoChange))
    }

    public static func match(from a: Track, to b: Track, preferTags: Bool) -> MixMatch? {
        MixMatch.find(for: a, in: CollectionOfOne(b), preferTags: preferTags, includeHalfAndDouble: true).first
    }

    /// `bpm` is what the first song ends at, and `speed` what brings the second to it.
    public static func find(from a: URL, to b: URL, bpm: Double, speed: Double) async throws -> Transition {
        let rate = AudioAnalyzer.sampleRate
        async let ending = AudioDecoder.decodeEdge(url: a, sampleRate: rate, seconds: heard, atEnd: true)
        async let opening = AudioDecoder.decodeEdge(url: b, sampleRate: rate, seconds: heard, atEnd: false)
        let (last, first) = try await (ending, opening)
        guard let audibleA = audible(last.samples, above: faded), let audibleB = audible(first.samples, above: silent) else { throw AnalysisError.silent }
        let available = min(audibleA.upperBound, Double(first.samples.count) / rate - audibleB.lowerBound)
        guard available > overlaps.lowerBound / 2 else { throw AnalysisError.tooShort }
        let overlap = min(available / 2, max(overlaps.lowerBound, min(overlaps.upperBound, beats * 60 / bpm)))
        let mixStart = audibleA.upperBound - overlap
        let beat = 60 / bpm
        let aligned = align(last.samples, from: mixStart, first.samples, from: audibleB.lowerBound, seconds: overlap, within: 4 * beat, speed: speed)
        let entry = audibleB.lowerBound + aligned.shift, lead = min(before, mixStart)
        return Transition(from: a, to: b, start: last.start + mixStart - lead, end: last.start + audibleA.upperBound, lead: lead, entry: entry,
                          length: min(Double(first.samples.count) / rate - entry, (overlap + after) * aligned.speed), speed: aligned.speed, fit: aligned.fit)
    }

    /// From the first half second that is loud enough to the last. Nil for silence.
    static func audible(_ samples: [Float], above part: Float) -> Range<Double>? {
        let size = Int(AudioAnalyzer.sampleRate / 2)
        let levels = stride(from: 0, to: samples.count, by: size).map { Math.rootMeanSquare(samples[$0..<min($0 + size, samples.count)]) }
        guard !levels.isEmpty else { return nil }
        let usual = levels.sorted()[levels.count * 3 / 4]
        guard usual > 1e-4, let first = levels.firstIndex(where: { $0 > part * usual }), let last = levels.lastIndex(where: { $0 > part * usual }) else { return nil }
        return Double(first) / 2..<min(Double(last + 1) / 2, Double(samples.count) / AudioAnalyzer.sampleRate)
    }

    /// The place within a bar and the exact speed at which the second song's notes fall on the first's.
    static func align(_ a: [Float], from startA: Double, _ b: [Float], from startB: Double, seconds: Double, within bar: Double,
                      speed: Double) -> (shift: Double, speed: Double, fit: Double) {
        let rate = AudioAnalyzer.sampleRate, fps = rate / Double(TempoDetector.hop)
        func onsets(_ samples: [Float]) -> [Float] { AudioAnalyzer.leveled(samples).map { TempoDetector.onsetEnvelope($0, sampleRate: rate) } ?? [] }
        let all = onsets(a), other = onsets(b), from = Int(startA * fps)
        let own = Array(all.dropFirst(from).prefix(Int(seconds * fps)))
        guard own.count > 1 else { return (0, speed, 0) }
        let mean = Math.mean(own), centered = own.map { $0 - mean }, power = Math.dot(centered, centered)
        var best = (shift: 0.0, speed: speed, fit: 0.0, score: 0.0)
        var part = [Float](repeating: 0, count: own.count)
        // The known BPM is tried first, and stands if no speed gives a clear beat.
        for step in [0] + (-15 ... -1) + (1...15) {
            let off = Double(step) / 15 * doubt, tried = speed * (1 + off)
            for half in 0..<Int(bar * speed * fps * 2) {
                let start = startB * fps + Double(half) / 2
                guard Int(start + Double(own.count) * tried) + 1 < other.count else { break }
                for i in part.indices {
                    let at = start + Double(i) * tried, whole = Int(at), rest = Float(at - Double(whole))
                    part[i] = other[whole] * (1 - rest) + other[whole + 1] * rest
                }
                let mean = Math.mean(part), spread = Math.dot(part, part) - Float(part.count) * mean * mean
                guard spread > 0, power > 0 else { continue }
                let fit = Double(Math.dot(centered, part) / (spread * power).squareRoot())
                // The known BPM stands unless another clearly fits better.
                let score = fit - 2 * abs(off)
                if score > best.score, step == 0 || fit >= clearFit { best = (Double(half) / 2 / fps, tried, fit, score) }
            }
        }
        return (best.shift, best.speed, best.fit)
    }
}
