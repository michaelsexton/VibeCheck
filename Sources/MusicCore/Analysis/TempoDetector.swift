import Accelerate

/// Finds tempo from the periodicity of note onsets.
enum TempoDetector {
    struct Result { let bpm: Double; let confidence: Double }

    private static let frame = 1024
    private static let hop = 256

    static func detect(_ samples: [Float], sampleRate: Double) -> Result? {
        let fps = sampleRate / Double(hop)
        let onsets = onsetEnvelope(samples, sampleRate: sampleRate)
        guard Double(onsets.count) > fps * 4 else { return nil }

        var fftSize = 2
        while fftSize < onsets.count * 2 { fftSize *= 2 }
        var ac = RealFFT(size: fftSize).autocorrelation(of: onsets)
        ac.removeLast(ac.count - onsets.count)
        guard ac[0] > 0 else { return nil }
        // Correct for fewer overlapping samples at long lags.
        let zero = ac[0], n = Float(onsets.count)
        for lag in ac.indices { ac[lag] = ac[lag] / zero * n / (n - Float(lag)) }

        func value(_ lag: Double) -> Double {
            let i = Int(lag)
            guard i + 1 < ac.count * 3 / 4 else { return 0 }
            let f = lag - Double(i)
            return Double(ac[i]) * (1 - f) + Double(ac[i + 1]) * f
        }

        // Coarse search: a beat period also correlates at 2, 4 and 8 beats; including 8
        // rules out the 4:3 errors that syncopated drums otherwise cause. The prior
        // resolves half/double-time ambiguity toward the tempo people tend to tap.
        var best = (bpm: 0.0, score: -Double.infinity)
        for bpm in stride(from: 55.0, through: 210.0, by: 0.25) {
            let lag = 60 * fps / bpm
            let comb = value(lag) + 0.7 * value(2 * lag) + 0.7 * value(4 * lag) + value(8 * lag)
            let octaves = log2(bpm / 110)
            let score = comb * exp(-0.5 * pow(octaves / 0.75, 2))
            if score > best.score { best = (bpm, score) }
        }
        guard best.score > 0 else { return nil }

        // Fine search: distant multiples pin the period down precisely.
        var fine = (bpm: best.bpm, score: -Double.infinity)
        for bpm in stride(from: best.bpm * 0.985, through: best.bpm * 1.015, by: 0.01) {
            let lag = 60 * fps / bpm
            var score = 0.0
            for k in 1...32 { score += value(Double(k) * lag) }
            if score > fine.score { fine = (bpm, score) }
        }

        // Most produced music sits on a whole-number tempo.
        let whole = fine.bpm.rounded()
        let bpm = abs(fine.bpm - whole) < 0.12 ? whole : (fine.bpm * 10).rounded() / 10
        let lag = 60 * fps / fine.bpm
        let confidence = max(value(lag), value(2 * lag), value(4 * lag))
        return Result(bpm: bpm, confidence: min(1, max(0, confidence)))
    }

    /// Spectral flux over log-spaced bands, with the local average removed.
    private static func onsetEnvelope(_ samples: [Float], sampleRate: Double) -> [Float] {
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
        let mean = vDSP.mean(smooth)
        return smooth.map { $0 - mean }
    }
}
