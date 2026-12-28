import Foundation

public struct AudioAnalysis: Sendable, Equatable {
    public var bpm: Double?
    public var bpmConfidence: Double
    public var key: MusicalKey?
    public var keyConfidence: Double
}

public enum AudioAnalyzer {
    /// Bump when the algorithm changes so stored results are recomputed.
    public static let version = 2
    static let sampleRate = 22050.0

    public static func analyze(url: URL, maxSeconds: Double = 150) async throws -> AudioAnalysis {
        let samples = try await AudioDecoder.decodeMono(url: url, sampleRate: sampleRate, maxSeconds: maxSeconds)
        return try analyze(samples: samples)
    }

    /// `samples` must be mono at 22,050 Hz.
    public static func analyze(samples: [Float]) throws -> AudioAnalysis {
        guard samples.count > Int(sampleRate * 5) else { throw AnalysisError.tooShort }
        // Level-match so thresholds behave the same for quiet and loud masters.
        let rms = (samples.reduce(Float(0)) { $0 + $1 * $1 } / Float(samples.count)).squareRoot()
        guard rms > 1e-5 else { return AudioAnalysis(bpm: nil, bpmConfidence: 0, key: nil, keyConfidence: 0) }
        let leveled = samples.map { $0 * 0.1 / rms }
        let tempo = TempoDetector.detect(leveled, sampleRate: sampleRate)
        let key = KeyDetector.detect(leveled, sampleRate: sampleRate)
        return AudioAnalysis(bpm: tempo?.bpm, bpmConfidence: tempo?.confidence ?? 0,
                             key: key?.key, keyConfidence: key?.confidence ?? 0)
    }
}
