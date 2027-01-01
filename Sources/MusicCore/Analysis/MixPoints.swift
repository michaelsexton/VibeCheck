import Foundation

/// Where to mix a song in and out, each at the start of a bar, in seconds.
public struct MixPoints: Codable, Hashable, Sendable {
    /// Where its beat starts, to be lined up with the song before.
    public var mixIn: Double
    /// Where to bring in the next song: where the sound changes most while there's still time for a mix.
    public var mixOut: Double

    public init(mixIn: Double, mixOut: Double) { (self.mixIn, self.mixOut) = (mixIn, mixOut) }

    /// Bump when the algorithm changes, or what is stored, so that it's found again.
    public static let version = 2
    private static let rate = AudioAnalyzer.sampleRate
    /// How many bars there should be from there to the end, and how many is best.
    private static let left = 6...20, best = 8

    /// The user's own, or else what is found. Nil if the song's BPM isn't known or its beat isn't clear enough to follow.
    public static func find(for song: Track) async throws -> MixPoints? {
        if let own = song.adjustedMix { return own }
        return try await MixGuide.find(for: song).points
    }

    /// `heard` is when the beat comes in to go by what `IntroFinder` heard, which can be earlier than where it's as strong as usual.
    public static func find(in url: URL, bpm: Double, heard: Double? = nil) async throws -> MixPoints? {
        try await guide(in: url, bpm: bpm, heard: heard).points
    }

    static func guide(in url: URL, bpm: Double, heard: Double?) async throws -> MixGuide {
        let decoded = try await AudioDecoder.decodeEdge(url: url, sampleRate: rate, seconds: SectionFinder.longest, atEnd: false)
        try Task.checkCancellation()
        guard let samples = AudioAnalyzer.leveled(decoded.samples), samples.count > Int(60 * rate), let beats = Beats(samples, bpm: bpm), beats.clarity >= BeatGrid.clarity else { return MixGuide() }
        try Task.checkCancellation()
        guard let grid = beats.grid(samples) else { return MixGuide() }
        return MixGuide(points: find(Bar.all(in: samples, grid.bars.map { ($0.start * 1000).rounded() / 1000 }), heard: heard), beats: grid.beats)
    }

    static func find(_ bars: [Bar], heard: Double? = nil) -> MixPoints? {
        func usual(_ value: (Bar) -> Float) -> Float { bars.isEmpty ? 0 : bars.map(value).sorted()[bars.count * 2 / 3] }
        let (kicks, hats, loudness) = (usual(\.kicks), usual(\.hats), usual(\.loudness))
        // A fade ends where it's a fifth as loud as the song.
        guard loudness > 0, let last = bars.lastIndex(where: { $0.loudness > 0.2 * loudness }) else { return nil }
        let hasBeat = bars.map { max($0.kicks / max(kicks, 1e-6), $0.hats / max(hats, 1e-6)) > 0.45 && $0.loudness > 0.15 * loudness }
        // One loud bar isn't a beat; most of four have to have one.
        guard var first = bars.indices.dropLast(3).first(where: { hasBeat[$0] && hasBeat[$0..<$0 + 4].count { $0 } >= 3 }) else { return nil }
        // That is only known to within two seconds, or about a bar.
        if let heard, let earlier = bars.firstIndex(where: { $0.start >= heard }), earlier + 1 < first { first = earlier }
        /// How much the two bars from here differ from the two before.
        func change(_ i: Int) -> Float {
            let before = Math.add(bars[i - 2].sound, bars[i - 1].sound), after = Math.add(bars[i].sound, bars[min(i + 1, bars.count - 1)].sound)
            return zip(before, after).reduce(0) { $0 + abs($1.0 - $1.1) }
        }
        let places = bars.indices.filter { $0 >= first + 8 && left.contains(last + 1 - $0) }
        let out = places.map { ($0, change($0) * (1 - Float(abs(last + 1 - $0 - best)) / 32)) }.max { $0.1 < $1.1 }
        return out.map { MixPoints(mixIn: bars[first].start, mixOut: bars[$0.0].start) }
    }

    /// What can be heard in a bar.
    struct Bar {
        var start: Double
        /// How hard the lowest and highest parts of the sound hit.
        var kicks: Float, hats: Float
        var loudness: Float
        /// How loud each part of the sound is, from low to high, on a scale like the ear's.
        var sound: [Float]

        static func all(in samples: [Float], _ starts: [Double]) -> [Bar] {
            guard starts.count > 1 else { return [] }
            let size = 2048, step = 441, count = 14, fft = RealFFT(size: size)
            var mags = [Float](repeating: 0, count: size / 2)
            let places = (1..<size / 2).map { min(count - 1, max(0, Int(log2(Double($0) * rate / Double(size) / 40) * 1.7))) }
            // Every fiftieth of a second.
            let parts = stride(from: 0, through: samples.count - size, by: step).map { at -> [Float] in
                fft.magnitudes(of: samples, at: at, into: &mags)
                var power = [Float](repeating: 0, count: count)
                for (i, place) in places.enumerated() { power[place] += mags[i + 1] * mags[i + 1] }
                return power
            }
            let length = (starts[starts.count - 1] - starts[0]) / Double(starts.count - 1)
            return starts.indices.compactMap { i in
                let end = i + 1 < starts.count ? starts[i + 1] : starts[i] + length
                let from = max(0, Int(starts[i] * rate) / step), to = min(parts.count, Int(end * rate) / step)
                // The last one may be cut short.
                guard to - from > Int(length * rate) / step / 2 else { return nil }
                func hits(_ range: Range<Int>) -> Float {
                    let levels = (max(0, from - 2)..<to).map { part in parts[part][range].reduce(0, +).squareRoot() }
                    let rises = zip(levels.dropFirst(2), levels).map { max(0, $0 - $1) }
                    return rises.isEmpty ? 0 : Math.rootMeanSquare(rises[...])
                }
                let sums = parts[from..<to].reduce([Float](repeating: 0, count: count)) { Math.add($0, $1) }.map { $0 / Float(to - from) }
                return Bar(start: starts[i], kicks: hits(0..<3), hats: hits(count - 2..<count), loudness: sums.reduce(0, +).squareRoot(), sound: sums.map { log10($0 + 1e-6) })
            }
        }
    }
}

/// What mix points are set by: those that were found, and where the beats are.
public struct MixGuide: Codable, Equatable, Sendable {
    public enum Point: Sendable { case mixIn, mixOut }

    public var points: MixPoints?
    /// In seconds. Empty if the beat isn't clear enough to follow.
    public var beats: [Double]
    /// How long there has to be between the two, and from the last to the end, in seconds.
    static let room = 8.0

    public init(points: MixPoints? = nil, beats: [Double] = []) { (self.points, self.beats) = (points, beats) }

    public static func find(for song: Track) async throws -> MixGuide {
        guard let bpm = song.correctedBPM ?? song.detectedBPM ?? song.taggedBPM else { return MixGuide() }
        return try await MixPoints.guide(in: song.url, bpm: bpm, heard: song.intro?.beat)
    }

    /// Somewhere to start from for a song without any. Nil if it's too short to have them.
    public static func initial(duration: Double) -> MixPoints? {
        duration >= 60 ? MixPoints(mixIn: 0, mixOut: duration - 30) : nil
    }

    /// With one of them moved to the beat nearest to a time, or right there if the song has no beat around it.
    public func moving(_ point: Point, of points: MixPoints, to time: Double, duration: Double) -> MixPoints {
        let lowest = point == .mixIn ? 0 : points.mixIn + Self.room, highest = point == .mixIn ? points.mixOut - Self.room : duration - Self.room
        guard lowest <= highest else { return points }
        let wanted = min(highest, max(lowest, time))
        let nearest = beats.lazy.filter { (lowest...highest).contains($0) }.min { abs($0 - wanted) < abs($1 - wanted) }
        let place = nearest.flatMap { abs($0 - wanted) <= beat ? $0 : nil } ?? wanted
        var result = points
        if point == .mixIn { result.mixIn = place } else { result.mixOut = place }
        return result
    }

    /// With one of them moved by a number of beats, which are `length` long where the song's own aren't known.
    public func moving(_ point: Point, of points: MixPoints, by count: Int, length: Double, duration: Double) -> MixPoints {
        let now = point == .mixIn ? points.mixIn : points.mixOut
        guard let at = beats.indices.min(by: { abs(beats[$0] - now) < abs(beats[$1] - now) }), abs(beats[at] - now) < beat / 2, beats.indices.contains(at + count) else {
            return moving(point, of: points, to: now + Double(count) * length, duration: duration)
        }
        return moving(point, of: points, to: beats[at + count], duration: duration)
    }

    /// How long a beat is on average.
    private var beat: Double { beats.count > 1 ? (beats[beats.count - 1] - beats[0]) / Double(beats.count - 1) : 0 }
}
