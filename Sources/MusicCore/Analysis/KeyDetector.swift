import Foundation

/// Finds the key by scoring how strongly each note is present against learned key profiles.
enum KeyDetector {
    struct Result { let key: MusicalKey; let confidence: Double }

    private static let frame = 16384
    static let hop = 8192
    private static let lowestPitch = 33, pitchCount = 64 // MIDI A1 to C7
    private static let bassLimit = 55 // MIDI G3; notes below are counted separately

    // How much each scale degree, counted from the tonic, speaks for a key. Learned by
    // regularized logistic regression on labelled loop mixes; see README. The order is
    // bass then treble for major, then the same for minor.
    private static let majorWeights: [Double] = [
        2.62, -1.52, 0.53, -1.43, 1.28, 0.49, -1.50, 1.92, -1.80, 0.21, -1.53, 0.33,
        3.98, -2.90, 0.94, -2.64, 2.38, 0.66, -2.64, 3.50, -2.85, 0.61, -2.49, 0.44,
    ]
    private static let minorWeights: [Double] = [
        3.26, -1.66, 0.25, 1.27, -1.68, 0.03, -1.54, 1.97, 0.45, -1.54, 0.55, -0.97,
        3.90, -2.80, 0.95, 2.80, -2.58, 1.02, -2.58, 3.41, 0.22, -2.79, 1.43, -1.98,
    ]
    /// Minor keys are more common, most of all in electronic music and hip hop.
    private static let minorBias = 0.61

    static func detect(_ samples: [Float], sampleRate: Double) -> Result? {
        guard let notes = Notes(samples, sampleRate: sampleRate), let scores = notes.scores(0..<notes.count) else { return nil }
        return result(scores)
    }

    static func result(_ scores: [Double]) -> Result {
        let best = scores.indices.max { scores[$0] < scores[$1] }!
        // The model's probability for its choice, out of all 24 keys.
        let total = scores.reduce(0) { $0 + exp($1 - scores[best]) }
        return Result(key: MusicalKey(rawValue: best)!, confidence: 1 / total)
    }

    /// The notes heard in each moment of a recording, from which any part of it can be judged.
    struct Notes {
        /// Strength of each pitch, summed over all moments up to each one.
        private var sums: [[Double]] = [[Double](repeating: 0, count: pitchCount)]
        var count: Int { sums.count - 1 }

        /// How well each key fits part of the recording, on a logarithmic scale; nil for silence.
        func scores(_ range: Range<Int>) -> [Double]? {
            let strength = zip(sums[range.upperBound], sums[range.lowerBound]).map { $0 - $1 }
            guard strength.contains(where: { $0 > 1e-9 }) else { return nil }
            let notes = Self.profile(strength)
            return (0..<24).map { index -> Double in
                let key = MusicalKey(rawValue: index)!
                let weights = key.isMinor ? minorWeights : majorWeights
                var score = key.isMinor ? minorBias : 0
                for degree in 0..<12 {
                    let pitchClass = (degree + key.tonic) % 12
                    score += weights[degree] * notes[pitchClass] + weights[12 + degree] * notes[12 + pitchClass]
                }
                return score
            }
        }

        /// Corrects for recordings not tuned to A440.
        init?(_ samples: [Float], sampleRate: Double) {
            guard samples.count >= frame else { return nil }
            let fft = RealFFT(size: frame)
            let binHz = sampleRate / Double(frame)
            let low = Int(52 / binHz), high = Int(2150 / binHz)
            var mags = [Float](repeating: 0, count: frame / 2)
            var frames: [[(pitch: Double, level: Double)]] = []
            var x = 0.0, y = 0.0

            for start in stride(from: 0, through: samples.count - frame, by: hop) {
                fft.magnitudes(of: samples, at: start, into: &mags)
                guard let loudest = mags[low...high].max(), loudest > 0.5 else { frames.append([]); continue }
                var peaks: [(pitch: Double, level: Double)] = []
                for i in low...high where mags[i] > loudest * 0.01 && mags[i] > mags[i - 1] && mags[i] >= mags[i + 1] {
                    let a = log(Double(mags[i - 1]) + 1e-9), b = log(Double(mags[i])), c = log(Double(mags[i + 1]) + 1e-9)
                    let curve = a - 2 * b + c
                    let shift = curve < 0 ? 0.5 * (a - c) / curve : 0
                    let pitch = 69 + 12 * log2((Double(i) + shift) * binHz / 440)
                    let level = Double(mags[i] / loudest)
                    peaks.append((pitch, level))
                    x += cos(2 * .pi * pitch) * level.squareRoot()
                    y += sin(2 * .pi * pitch) * level.squareRoot()
                }
                frames.append(peaks)
            }
            guard frames.contains(where: { !$0.isEmpty }) else { return nil }
            let tuning = atan2(y, x) / (2 * .pi)

            for peaks in frames {
                var levels = [Double](repeating: 0, count: pitchCount)
                for peak in peaks {
                    let pitch = peak.pitch - tuning, nearest = pitch.rounded()
                    let index = Int(nearest) - lowestPitch
                    guard levels.indices.contains(index) else { continue }
                    // Notes that fall between semitones are mostly percussion and noise.
                    levels[index] = max(levels[index], peak.level * max(0, 1 - 2 * abs(pitch - nearest)))
                }
                sums.append(zip(sums[sums.count - 1], levels).map { $0 + pow($1, 0.8) })
            }
        }

        /// Strength of each pitch class in the bass (0–11) and above it (12–23), each half scaled to unit length.
        private static func profile(_ strength: [Double]) -> [Double] {
            var profile = [Double](repeating: 0, count: 24)
            for (index, value) in strength.enumerated() {
                let pitch = index + lowestPitch
                // Favor low notes: overtones pull the result up a fifth.
                profile[(pitch < bassLimit ? 0 : 12) + pitch % 12] += value * pow(2, -Double(pitch - 55) / 24)
            }
            for half in [0..<12, 12..<24] {
                let length = half.reduce(0) { $0 + profile[$1] * profile[$1] }.squareRoot()
                if length > 0 { for i in half { profile[i] /= length } }
            }
            return profile
        }
    }
}
