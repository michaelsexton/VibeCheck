import Foundation

/// Where a song's beats fall, bar by bar, for software whose own grid assumes that the tempo never changes.
public struct BeatGrid: Equatable, Sendable {
    public struct Bar: Equatable, Sendable {
        /// Of its first beat, in seconds.
        public var start: Double
        public var bpm: Double
    }
    public var bars: [Bar]
    /// Over the whole song.
    public var bpm: Double

    /// Every beat, to the nearest millisecond.
    var beats: [Double] { bars.flatMap { bar in (0..<4).map { ((bar.start + Double($0) * 60 / bar.bpm) * 1000).rounded() / 1000 } } }

    /// Songs whose beats stay this close to an even grid, in seconds, don't need one of their own.
    static let tolerance = 0.03
    /// Nor do those where an even grid hits this much of what the beats do.
    static let evenness = 0.6
    /// How much stronger the beats have to be than what is between them, for them to be believed.
    static let clarity = 1.5
    /// How much of the song has to agree on which onsets are the beats and which are between them.
    static let agreement = 0.75
    private static let rate = AudioAnalyzer.sampleRate

    /// Nil if an even grid fits, or if the beat isn't clear enough to follow.
    public static func find(in url: URL, bpm: Double) async throws -> BeatGrid? {
        // Read as exactly as for lining up beats, and whole, as a grid has to start at the start.
        let decoded = try await AudioDecoder.decodeEdge(url: url, sampleRate: rate, seconds: SectionFinder.longest, atEnd: false)
        guard let samples = AudioAnalyzer.leveled(decoded.samples), samples.count > Int(30 * rate) else { return nil }
        let beats = Beats(samples, bpm: bpm)
        try Task.checkCancellation()
        return beats.flatMap { $0.clarity >= clarity && $0.drift > tolerance && $0.evenness < evenness ? $0.grid(samples) : nil }
    }
}

/// Every beat in a recording, found by following the likeliest path from one onset to the next.
struct Beats {
    /// In seconds.
    private(set) var times: [Double]
    /// How strong the onsets on the beats are, against those halfway between them.
    let clarity: Double
    /// How strong the onsets on the best even grid are, against those on the beats.
    let evenness: Double

    private static let rate = AudioAnalyzer.sampleRate
    /// Finer than for finding the tempo, as beats have to be placed to within a few milliseconds.
    private static let hop = 64, frame = 512
    /// How far the tempo may stray from the known one.
    private static let reach = 0.08

    init?(_ samples: [Float], bpm: Double) {
        let fps = Self.rate / Double(Self.hop)
        let onsets = Self.onsets(samples, fps: fps)
        guard let period = Self.periods(samples, bpm: bpm, fps: fps), onsets.count > Int(4 * period(0)) else { return nil }
        // The best way to each moment, from one about a beat earlier.
        var score = onsets, back = [Int](repeating: -1, count: onsets.count)
        for t in onsets.indices {
            let beat = period(t), from = t - Int(beat * 1.12)
            guard from >= 0 else { continue }
            var best = -Float.infinity
            for u in from...t - Int(beat * 0.88) {
                let off = Float(log(Double(t - u) / beat)), value = score[u] - 900 * off * off
                if value > best { (best, back[t]) = (value, u) }
            }
            score[t] += best
        }
        let last = max(0, onsets.count - Int(period(onsets.count - 1)))
        var at = (last..<onsets.count).max { score[$0] < score[$1] }!, path: [Int] = []
        while at >= 0 {
            path.append(at)
            at = back[at]
        }
        path.reverse()
        guard path.count > 32 else { return nil }
        func strength(_ t: Int) -> Float { onsets[max(0, t - 2)...min(onsets.count - 1, t + 2)].max()! }
        let on = path.reduce(0) { $0 + strength($1) } / Float(path.count)
        let between = zip(path, path.dropFirst()).reduce(0) { $0 + strength(($1.0 + $1.1) / 2) } / Float(path.count - 1)
        clarity = Double(on / max(between, 1e-6))
        evenness = Self.even(onsets, bpm: bpm, fps: fps) / Double(max(on, 1e-6))
        times = path.map { (Double($0 * Self.hop) + Double(Self.frame) / 2) / Self.rate }
        // The grid follows the song rather than each hit: a straight line through the beats around each one.
        times = times.indices.map { i in
            let around = max(0, i - 4)..<min(times.count, i + 5)
            return Self.line(around, times)(Double(i))
        }
    }

    /// The mean strength of the onsets on the even grid that hits the strongest ones. It may move by half a beat on the
    /// way, since where the path did that, it's the path that is wrong.
    private static func even(_ onsets: [Float], bpm: Double, fps: Double) -> Double {
        // As forgiving as for the beats.
        let near = onsets.indices.map { onsets[max(0, $0 - 2)...min(onsets.count - 1, $0 + 2)].max()! }
        var best: Float = 0
        for step in -150...150 {
            let beat = 60 * fps / (bpm * (1 + Double(step) / 10000)), count = Int(Double(near.count) / beat) - 1
            guard count > 0 else { break }
            for phase in stride(from: 0, to: beat, by: 3) {
                var sum: Float = 0
                for block in stride(from: 0, to: count, by: 16) {
                    var on: Float = 0, between: Float = 0
                    for i in block..<min(count, block + 16) {
                        on += near[Int(phase + Double(i) * beat)]
                        between += near[min(near.count - 1, Int(phase + (Double(i) + 0.5) * beat))]
                    }
                    sum += max(on, between)
                }
                best = max(best, sum / Float(count))
            }
        }
        return Double(best)
    }

    /// How far the beats get from the even grid that fits them best, leaving out the few that are furthest.
    var drift: Double {
        let even = Self.line(times.indices, times)
        let off = times.indices.map { abs(times[$0] - even(Double($0))) }.sorted()
        return off[off.count * 9 / 10]
    }

    /// Bars of four beats, as nearly all of what is mixed has. Nil if the song doesn't agree on where its beats are.
    func grid(_ samples: [Float]) -> BeatGrid? {
        let (isBetween, agreement) = halves(samples)
        guard agreement >= BeatGrid.agreement else { return nil }
        let times = isBetween ? zip(self.times, self.times.dropFirst()).map { ($0 + $1) / 2 } : times
        let bars = stride(from: Self.firstBeat(times, samples), to: times.count - 4, by: 4).map { i in
            BeatGrid.Bar(start: times[i], bpm: 240 / (times[i + 4] - times[i]))
        }
        return BeatGrid(bars: bars, bpm: 60 * Double(times.count - 1) / (times[times.count - 1] - times[0]))
    }

    /// Whether the path went between the beats, as it can where hi-hats are louder than the drums on the beat. Those are
    /// heard all through the spectrum, so every part of it counts the same. Also how much of the song agrees.
    func halves(_ samples: [Float]) -> (isBetween: Bool, agreement: Double) {
        let size = 1024, step = 128, fft = RealFFT(size: size), edges = [1, 4, 8, 20, 60, 160, 500]
        var mags = [Float](repeating: 0, count: size / 2), levels: [[Float]] = []
        for start in stride(from: 0, through: samples.count - size, by: step) {
            fft.magnitudes(of: samples, at: start, into: &mags)
            levels.append(zip(edges, edges.dropFirst()).map { log1p(Math.mean(Array(mags[$0..<$1])) * 2) })
        }
        /// How much louder each part gets around then, in all.
        func rise(_ time: Double) -> Float {
            let middle = Int((time * Self.rate - Double(size) / 2) / Double(step)), around = max(5, middle - 3)..<min(levels.count, middle + 6)
            return (0..<edges.count - 1).reduce(0) { sum, band in sum + (around.map { levels[$0][band] - levels[$0 - 5][band] }.max().map { max(0, $0) } ?? 0) }
        }
        let stronger = zip(times, times.dropFirst()).map { rise($0) - rise(($0 + $1) / 2) }
        let isBetween = stronger.reduce(0, +) < 0
        let blocks = stride(from: 0, to: stronger.count, by: 16).map { stronger[$0..<min(stronger.count, $0 + 16)].reduce(0, +) }
        return (isBetween, Double(blocks.count { ($0 < 0) == isBetween }) / Double(max(1, blocks.count)))
    }

    /// Which of the first four beats starts a bar: the one from which the sound of the next one and two bars differs most
    /// from before, and on which the notes change most.
    private static func firstBeat(_ times: [Double], _ samples: [Float]) -> Int {
        let size = 4096, fft = RealFFT(size: size), bandCount = 20
        var mags = [Float](repeating: 0, count: size / 2), bands: [[Float]] = [], notes: [[Float]] = []
        let places = (6..<1500).map { bin -> (band: Int, note: Int?) in
            let hz = Double(bin) * rate / Double(size)
            return (min(bandCount - 1, max(0, Int(log2(hz / 32) * 2.3))), hz < 180 ? nil : (Int((69 + 12 * log2(hz / 440)).rounded()) % 12 + 12) % 12)
        }
        for (time, next) in zip(times, times.dropFirst()) {
            let start = Int((time - 0.01) * rate), length = Int((next - time) * rate)
            guard start + length + size <= samples.count else { break }
            var band = [Float](repeating: 0, count: bandCount), note = [Float](repeating: 0, count: 12)
            for offset in stride(from: 0, to: max(1, length - size / 2), by: size / 2) where start + offset >= 0 {
                fft.magnitudes(of: samples, at: start + offset, into: &mags)
                for (i, place) in places.enumerated() {
                    band[place.band] += mags[i + 6]
                    if let n = place.note { note[n] += mags[i + 6] }
                }
            }
            bands.append(band.map { log1p($0) })
            notes.append(note)
        }
        guard bands.count > 32 else { return 0 }
        let usual = (0..<bandCount).map { i in Math.mean(bands.map { $0[i] }) }
        bands = bands.map { zip($0, usual).map { $0 - $1 } }
        /// For each of four beats, how much what follows it differs from what came before.
        func change(_ sounds: [[Float]], _ count: Int, power: Float) -> [Float] {
            var sums = [Float](repeating: 0, count: 4)
            for i in count...sounds.count - count {
                let before = sounds[i - count..<i].reduce([Float](repeating: 0, count: sounds[0].count)) { zip($0, $1).map(+) }
                let after = sounds[i..<i + count].reduce([Float](repeating: 0, count: sounds[0].count)) { zip($0, $1).map(+) }
                let size = (Math.dot(before, before) * Math.dot(after, after)).squareRoot()
                if size > 0 { sums[i % 4] += pow(max(0, 1 - Math.dot(before, after) / size), power) }
            }
            // Against each other, so that none counts for more than another.
            let mean = Math.mean(sums), own = sums.map { $0 - mean }, spread = Math.rootMeanSquare(own[...])
            return spread > 0 ? own.map { $0 / max(spread, mean * 0.02) } : own
        }
        let all = [change(bands, 4, power: 2), change(bands, 8, power: 2), change(notes, 1, power: 1)]
        return (0..<4).max { a, b in all.reduce(0) { $0 + $1[a] } < all.reduce(0) { $0 + $1[b] } }!
    }

    private static func line(_ range: Range<Int>, _ y: [Double]) -> (Double) -> Double {
        let n = Double(range.count), middle = Double(range.lowerBound + range.upperBound - 1) / 2
        let mean = range.reduce(0) { $0 + y[$1] } / n
        let spread = range.reduce(0) { $0 + (Double($1) - middle) * (Double($1) - middle) }
        let slope = spread > 0 ? range.reduce(0) { $0 + (Double($1) - middle) * (y[$1] - mean) } / spread : 0
        return { mean + slope * ($0 - middle) }
    }

    /// How many frames a beat lasts at any moment.
    private static func periods(_ samples: [Float], bpm: Double, fps: Double) -> ((Int) -> Double)? {
        let envelope = TempoDetector.onsetEnvelope(samples, sampleRate: rate), perSecond = rate / Double(TempoDetector.hop)
        let tempos = (-40...40).map { bpm * (1 + Double($0) * reach / 40) }
        // Judged every two seconds from the twelve around it.
        let fits = stride(from: 0, to: Double(envelope.count) / perSecond, by: 2).map { middle -> [Double] in
            let part = Array(envelope[max(0, Int((middle - 6) * perSecond))..<min(envelope.count, Int((middle + 6) * perSecond))]), mean = Math.mean(part)
            guard let rhythm = TempoDetector.Rhythm(part.map { $0 - mean }, fps: perSecond) else { return tempos.map { _ in 0 } }
            return tempos.map(rhythm.comb)
        }
        let path = SectionFinder.path(fits, change: 50, near: 4, drift: 0.05).map { tempos[$0] }
        guard !path.isEmpty else { return nil }
        return { frame in
            let at = Double(frame) / fps / 2, i = min(path.count - 1, Int(at)), part = min(1, at - Double(i))
            return 60 * fps / (path[i] * (1 - part) + path[min(path.count - 1, i + 1)] * part)
        }
    }

    /// How much louder each part of the sound gets from moment to moment, the lowest counting for more as that is where
    /// the kick is, against what is usual around it.
    private static func onsets(_ samples: [Float], fps: Double) -> [Float] {
        let fft = RealFFT(size: frame), count = max(0, (samples.count - frame) / hop)
        var mags = [Float](repeating: 0, count: frame / 2)
        // The last four, in turn.
        var recent = [[Float]](repeating: mags, count: 4), rises = [Float](repeating: 0, count: count)
        for t in 0..<count {
            fft.magnitudes(of: samples, at: t * hop, into: &mags)
            var rise: Float = 0
            for i in mags.indices {
                let level = log1p(mags[i] * 4)
                rise += max(0, level - recent[t % 4][i]) * (i < 5 ? 6 : 1)
                recent[t % 4][i] = level
            }
            if t > 3 { rises[t] = rise }
        }
        let radius = Int(0.3 * fps)
        var sums = [Float](repeating: 0, count: count + 1)
        for t in 0..<count { sums[t + 1] = sums[t] + rises[t] }
        let peaks = (0..<count).map { t -> Float in
            let a = max(0, t - radius), b = min(count, t + radius + 1)
            return max(0, rises[t] - (sums[b] - sums[a]) / Float(b - a))
        }
        let usual = Math.rootMeanSquare(peaks[...])
        guard usual > 0 else { return peaks }
        let weights = (-3...3).map { exp(-Float($0 * $0) / 5) }
        return peaks.indices.map { t in
            var sum: Float = 0, weight: Float = 0
            for (i, w) in weights.enumerated() where peaks.indices.contains(t + i - 3) {
                sum += w * min(6, peaks[t + i - 3] / usual)
                weight += w
            }
            return sum / weight
        }
    }
}
