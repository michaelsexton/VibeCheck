import Foundation

/// Finds the key by listening for the patterns of notes that small neural networks have learned to tell
/// apart; see README for how they were trained and `KeyNetwork` for how they work.
enum KeyDetector {
    struct Result { let key: MusicalKey; let confidence: Double; let second: SecondKey }

    static let hop = 8192
    private static let frame = 16384

    static func result(_ scores: [Double]) -> Result {
        let best = scores.indices.max { scores[$0] < scores[$1] }!
        let second = scores.indices.filter { $0 != best }.max { scores[$0] < scores[$1] }!
        // The probability of the choice, out of all 24 keys.
        let total = scores.reduce(0) { $0 + exp($1 - scores[best]) }
        return Result(key: MusicalKey(rawValue: best)!, confidence: 1 / total,
                      second: SecondKey(key: MusicalKey(rawValue: second)!, chance: 1 / (1 + exp(scores[best] - scores[second]))))
    }

    /// What the networks hear in each moment of a recording, from which any part of it can be judged.
    struct Notes {
        /// Summed over all moments up to each one, one after another.
        private var sums = [Float](repeating: 0, count: KeyNetwork.all.count * KeyNetwork.heard)
        let count: Int

        /// How well each key fits part of the recording, on a logarithmic scale; nil for silence.
        func scores(_ range: Range<Int>) -> [Double]? {
            guard !range.isEmpty else { return nil }
            let size = KeyNetwork.all.count * KeyNetwork.heard
            func sum(_ moment: Int) -> ArraySlice<Float> { sums[moment * size..<(moment + 1) * size] }
            let mean = Math.divide(Math.subtract(sum(range.upperBound), sum(range.lowerBound)), Float(range.count))
            guard loud[range.upperBound] > loud[range.lowerBound] else { return nil }
            var scores = [Double](repeating: 0, count: 24)
            for (i, network) in KeyNetwork.all.enumerated() {
                let own = network.scores(mean[i * KeyNetwork.heard..<(i + 1) * KeyNetwork.heard])
                for key in scores.indices { scores[key] += own[key] / Double(KeyNetwork.all.count) }
            }
            return scores
        }
        /// How many moments up to each one are not silent.
        private var loud = [0]

        /// `samples` must be level-matched. Corrects for recordings not tuned to A440.
        init?(_ samples: [Float], sampleRate: Double) throws {
            guard samples.count >= frame else { return nil }
            let fft = RealFFT(size: frame)
            let binHz = sampleRate / Double(frame)
            let low = Int(52 / binHz), high = Int(2150 / binHz)
            // Room above for what tuning may shift into range.
            let kept = high + 200
            var mags = [Float](repeating: 0, count: frame / 2)
            var spectra: [Float] = []
            var x = 0.0, y = 0.0
            for start in stride(from: 0, through: samples.count - frame, by: hop) {
                try Task.checkCancellation()
                fft.magnitudes(of: samples, at: start, into: &mags)
                spectra += mags[0..<kept]
                let loudest = Math.maximum(mags[low...high])
                loud.append(loud[loud.count - 1] + (loudest > 0.5 ? 1 : 0))
                guard loudest > 0.5 else { continue }
                for i in low...high where mags[i] > loudest * 0.01 && mags[i] > mags[i - 1] && mags[i] >= mags[i + 1] {
                    let a = log(Double(mags[i - 1]) + 1e-9), b = log(Double(mags[i])), c = log(Double(mags[i + 1]) + 1e-9)
                    let curve = a - 2 * b + c
                    let shift = curve < 0 ? 0.5 * (a - c) / curve : 0
                    let pitch = 69 + 12 * log2((Double(i) + shift) * binHz / 440)
                    let level = Double(mags[i] / loudest).squareRoot()
                    x += cos(2 * .pi * pitch) * level
                    y += sin(2 * .pi * pitch) * level
                }
            }
            count = loud.count - 1
            guard loud[count] > 0 else { return nil }

            let bands = Self.bands(tuning: atan2(y, x) / (2 * .pi), binHz: binHz)
            let moments = (0..<count).map { i in Self.whitened(spectra[i * kept..<(i + 1) * kept], bands) }
            let silence = [Float](repeating: 0, count: KeyNetwork.bands)
            sums.reserveCapacity((count + 1) * sums.count)
            var total = sums
            for i in 0..<count {
                try Task.checkCancellation()
                let around = [i > 0 ? moments[i - 1] : silence, moments[i], i + 1 < count ? moments[i + 1] : silence]
                Math.add(KeyNetwork.all.flatMap { $0.hear(around) }, to: &total)
                sums += total
            }
        }

        /// The edges, in bins of the spectrum, of bands a third of a semitone wide from A1 to C7.
        private static func bands(tuning: Double, binHz: Double) -> [Double] {
            (0...KeyNetwork.bands).map { band -> Double in
                let pitch = Double(KeyNetwork.lowestPitch) + (Double(band) - 1.5) / 3 + tuning
                return 440 * pow(2, (pitch - 69) / 12) / binHz
            }
        }

        /// How far each band stands out from the octave around it.
        private static func whitened(_ spectrum: ArraySlice<Float>, _ edges: [Double]) -> [Float] {
            let first = spectrum.startIndex
            let levels = (0..<edges.count - 1).map { band -> Float in
                let from = Int(edges[band].rounded(.up)), to = Int(edges[band + 1])
                if from <= to { return log1p(spectrum[(first + from)...(first + to)].max()!) }
                // The band falls between two bins.
                let middle = (edges[band] + edges[band + 1]) / 2, bin = Int(middle), part = Float(middle - Double(bin))
                return log1p(spectrum[first + bin] * (1 - part) + spectrum[first + bin + 1] * part)
            }
            let reach = 18
            let padded = [Float](repeating: levels[0], count: reach) + levels + [Float](repeating: levels[levels.count - 1], count: reach)
            let around = Math.slidingSum(padded, length: 2 * reach + 1)
            return zip(levels, around).map { max(0, $0 - $1 / Float(2 * reach + 1)) }
        }
    }
}
