import Foundation

public struct AudioAnalysis: Sendable, Equatable {
    public var bpm: Double?
    public var bpmConfidence: Double
    public var key: MusicalKey?
    public var keyConfidence: Double
    public var secondKey: SecondKey?
    /// Nil if the song keeps its tempo and key, or wasn't heard to its ends.
    public var opening: SongEdge?, ending: SongEdge?
}

public enum AudioAnalyzer {
    /// Bump when the algorithm changes so stored results are recomputed.
    public static let version = 7
    static let sampleRate = 22050.0
    /// The tempo comes from this much of the middle, which avoids sparse intros and fade-outs.
    private static let middle = 150.0
    /// Several songs are analyzed at once and have to fit in memory. Of longer ones, only the middle is heard.
    static let longest = 900.0

    public static func analyze(url: URL) async throws -> AudioAnalysis {
        let samples = try await AudioDecoder.decodeMono(url: url, sampleRate: sampleRate, maxSeconds: longest)
        var analysis = try analyze(samples: samples)
        if Double(samples.count) > (longest - 1) * sampleRate { (analysis.opening, analysis.ending) = (nil, nil) }
        return analysis
    }

    /// `samples` must be mono at 22,050 Hz.
    public static func analyze(samples: [Float]) throws -> AudioAnalysis {
        guard samples.count > Int(sampleRate * 5) else { throw AnalysisError.tooShort }
        guard let whole = leveled(samples) else { return AudioAnalysis(bpm: nil, bpmConfidence: 0, key: nil, keyConfidence: 0) }
        let spare = max(0, samples.count - Int(middle * sampleRate))
        let notes = try KeyDetector.Notes(whole, sampleRate: sampleRate)
        let key = notes.flatMap { $0.scores(0..<$0.count) }.map(KeyDetector.result)
        try Task.checkCancellation()
        let found = SectionFinder.find(in: whole, notes: notes)
        let tempo = (spare == 0 ? whole : leveled(Array(samples[spare / 2..<samples.count - (spare - spare / 2)])))
            .flatMap { TempoDetector.detect($0, sampleRate: sampleRate, sections: found.main?.bpm) }
        let sections = found.counted(like: tempo?.bpm)
        return AudioAnalysis(bpm: tempo?.bpm, bpmConfidence: tempo?.confidence ?? 0, key: key?.key, keyConfidence: key?.confidence ?? 0, secondKey: key?.second,
                             opening: sections.opening, ending: sections.ending)
    }

    /// Makes quiet and loud masters equally loud, so thresholds behave the same for both. Nil for silence.
    static func leveled(_ samples: [Float]) -> [Float]? {
        let rms = Math.rootMeanSquare(samples[...])
        return rms > 1e-5 ? Math.multiply(0.1 / rms, samples) : nil
    }
}
