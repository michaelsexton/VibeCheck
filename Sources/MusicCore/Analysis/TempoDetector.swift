import Foundation

/// Finds tempo from the periodicity of note onsets.
enum TempoDetector {
    struct Result { let bpm: Double; let confidence: Double }

    private static let frame = 1024
    static let hop = 256
    private static let slowest = 55.0, fastest = 210.0

    /// `sections` is what most of the song has when it's judged in parts, which is a second opinion.
    static func detect(_ samples: [Float], sampleRate: Double, sections: Double? = nil) -> Result? {
        let fps = sampleRate / Double(hop)
        guard let rhythm = Rhythm(onsetEnvelope(samples, sampleRate: sampleRate), fps: fps) else { return nil }
        var best = (bpm: 0.0, score: -Double.infinity)
        for bpm in stride(from: slowest, through: fastest, by: 0.25) {
            let score = rhythm.score(bpm)
            if score > best.score { best = (bpm, score) }
        }
        guard best.score > 0 else { return nil }
        var exact = rhythm.refine(betterRival(of: best.bpm, in: rhythm) ?? best.bpm)
        if let sections, !isSame(sections, exact), !isSame(sections, exact * dotted) {
            exact = [0.25, 0.5, 1, 2, 4].map { sections * $0 }.filter { (slowest...fastest).contains($0) }.max { rhythm.score($0) < rhythm.score($1) } ?? exact
        }
        return Result(bpm: rounded(exact), confidence: rhythm.confidence(exact))
    }

    /// Rhythms that repeat every three quarters of a beat are easily taken for the beat, which makes a song seem this much
    /// faster. So where two tempos differ by this, the other one is right; it was for 24 of 27 songs with a known tempo.
    static let dotted = 4.0 / 3

    /// Whether two tempos are the same within 1%, counting half and double time as the same.
    static func isSame(_ a: Double, _ b: Double) -> Bool {
        let octaves = log2(a / b)
        return abs(octaves - octaves.rounded()) < 0.0145
    }

    /// The preference for tempos people tend to tap is for choosing between half and double time, but it can also
    /// favor a tempo that is off by a third or a quarter. One of those that clearly fits better is the right one.
    private static func betterRival(of bpm: Double, in rhythm: Rhythm) -> Double? {
        func isPossible(_ bpm: Double) -> Bool { (slowest...fastest).contains(bpm) }
        var best = (bpm: 0.0, fit: 1.1 * rhythm.comb(bpm))
        for ratio in [2.0 / 3, 3.0 / 4, 4.0 / 3, 3.0 / 2] {
            for octave in [0.5, 1, 2] {
                for nudge in [0.99, 0.995, 1, 1.005, 1.01] {
                    let rival = bpm * ratio * octave * nudge
                    guard isPossible(rival) else { continue }
                    let fit = rhythm.comb(rival)
                    if fit > best.fit { best = (rival, fit) }
                }
            }
        }
        let rival = best.bpm
        guard rival > 0 else { return nil }
        return [rival / 2, rival, rival * 2].filter(isPossible).max { rhythm.score($0) < rhythm.score($1) }
    }

    /// Most produced music sits on a whole-number tempo.
    static func rounded(_ bpm: Double) -> Double {
        let whole = bpm.rounded()
        return abs(bpm - whole) < 0.12 ? whole : (bpm * 10).rounded() / 10
    }

    /// How strongly a stretch of onsets repeats after any length of time.
    struct Rhythm {
        private var ac: [Float]
        private let fps: Double

        init?(_ onsets: [Float], fps: Double) {
            guard Double(onsets.count) > fps * 4 else { return nil }
            var fftSize = 2
            while fftSize < onsets.count * 2 { fftSize *= 2 }
            ac = RealFFT(size: fftSize).autocorrelation(of: onsets)
            ac.removeLast(ac.count - onsets.count)
            guard ac[0] > 0 else { return nil }
            // Correct for fewer overlapping samples at long lags.
            let zero = ac[0], n = Float(onsets.count)
            for lag in ac.indices { ac[lag] = ac[lag] / zero * n / (n - Float(lag)) }
            self.fps = fps
        }

        private func value(_ lag: Double) -> Double {
            let i = Int(lag)
            guard i + 1 < ac.count * 3 / 4 else { return 0 }
            let f = lag - Double(i)
            return Double(ac[i]) * (1 - f) + Double(ac[i + 1]) * f
        }

        /// A beat period also correlates at 2, 4 and 8 beats; including 8 rules out the 4:3 errors
        /// that syncopated drums otherwise cause. The prior resolves half/double-time ambiguity
        /// toward the tempo people tend to tap.
        func score(_ bpm: Double) -> Double {
            let octaves = log2(bpm / 112)
            return comb(bpm) * exp(-0.5 * pow(octaves / 0.75, 2))
        }

        func comb(_ bpm: Double) -> Double {
            let lag = 60 * fps / bpm
            return value(lag) + 0.7 * value(2 * lag) + 0.7 * value(4 * lag) + value(8 * lag)
        }

        /// Distant multiples pin the period down precisely.
        func refine(_ rough: Double) -> Double {
            var fine = (bpm: rough, score: -Double.infinity)
            for bpm in stride(from: rough * 0.985, through: rough * 1.015, by: 0.01) {
                let lag = 60 * fps / bpm
                var score = 0.0
                for k in 1...32 { score += value(Double(k) * lag) }
                if score > fine.score { fine = (bpm, score) }
            }
            return fine.bpm
        }

        func confidence(_ bpm: Double) -> Double {
            let lag = 60 * fps / bpm
            return min(1, max(0, max(value(lag), value(2 * lag), value(4 * lag))))
        }
    }

    /// Spectral flux over log-spaced bands, with the local average removed.
    static func onsetEnvelope(_ samples: [Float], sampleRate: Double) -> [Float] {
        guard samples.count > frame else { return [] }
        let fft = RealFFT(size: frame)
        let bandCount = 32
        let edges = (0...bandCount).map { b -> Int in
            let hz = 30 * pow(10000.0 / 30, Double(b) / Double(bandCount))
            return min(frame / 2 - 1, Int((hz * Double(frame) / sampleRate).rounded()))
        }
        let frames = (samples.count - frame) / hop + 1
        var mags = [Float](repeating: 0, count: frame / 2)
        var previous = [Float](repeating: 0, count: bandCount)
        var flux = [Float](repeating: 0, count: frames)
        for t in 0..<frames {
            fft.magnitudes(of: samples, at: t * hop, into: &mags)
            var sum: Float = 0
            for b in 0..<bandCount {
                let lo = edges[b], hi = max(edges[b + 1], lo + 1)
                var energy: Float = 0
                for i in lo..<hi { energy += mags[i] }
                let level = log1p(energy / Float(hi - lo))
                if t > 0 { sum += max(0, level - previous[b]) }
                previous[b] = level
            }
            flux[t] = sum
        }

        // Subtract a ~0.75 s moving average, then smooth slightly.
        let radius = Int(0.375 * sampleRate / Double(hop))
        var prefix = [Float](repeating: 0, count: frames + 1)
        for t in 0..<frames { prefix[t + 1] = prefix[t] + flux[t] }
        let peaks = (0..<frames).map { t -> Float in
            let a = max(0, t - radius), b = min(frames, t + radius + 1)
            return max(0, flux[t] - (prefix[b] - prefix[a]) / Float(b - a))
        }
        let smooth = (0..<frames).map { t -> Float in
            0.25 * peaks[max(0, t - 1)] + 0.5 * peaks[t] + 0.25 * peaks[min(frames - 1, t + 1)]
        }
        let mean = Math.mean(smooth)
        return smooth.map { $0 - mean }
    }
}
