#if canImport(Darwin)
import AVFoundation
import SoundAnalysis

/// The sound classifier built into macOS.
enum AppleInstrumentClassifier: InstrumentClassifying {
    static func moments(in url: URL) async throws -> [[Instrument: Double]] {
        let request = try SNClassifySoundRequest(classifierIdentifier: .version1)
        request.overlapFactor = 0
        let collector = Collector()
        // Safe to share: cancelling is all that happens to it elsewhere.
        nonisolated(unsafe) let analyzer = try SNAudioFileAnalyzer(url: url)
        try analyzer.add(request, withObserver: collector)
        await withTaskCancellationHandler { _ = await analyzer.analyze() } onCancel: { analyzer.cancelAnalysis() }
        try Task.checkCancellation()
        if let error = collector.error { throw error }
        return collector.windows
    }

    static func moments(in samples: [Float], sampleRate: Double, seconds: Double) throws -> [IntroFinder.Moment] {
        guard let format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count)), let channel = buffer.floatChannelData else { return [] }
        buffer.frameLength = buffer.frameCapacity
        samples.withUnsafeBufferPointer { channel[0].update(from: $0.baseAddress!, count: samples.count) }
        let request = try SNClassifySoundRequest(classifierIdentifier: .version1)
        request.windowDuration = CMTime(seconds: seconds, preferredTimescale: 48000)
        request.overlapFactor = 0
        let listener = OpeningListener(), analyzer = SNAudioStreamAnalyzer(format: format)
        try analyzer.add(request, withObserver: listener)
        analyzer.analyze(buffer, atAudioFramePosition: 0)
        analyzer.completeAnalysis()
        if let error = listener.error { throw error }
        return listener.moments
    }

    /// What tells a beat from what comes before it, by the names of macOS's sound classifier.
    static let drums: Set = ["drum", "drum_kit", "bass_drum", "snare_drum", "hi_hat", "cymbal", "tabla"]
    static let melody = Set(Instrument.allCases.filter { $0 != .vocals }.flatMap(\.sounds) + ["orchestra", "harp", "keyboard_musical"])

    private final class OpeningListener: NSObject, SNResultsObserving {
        var moments: [IntroFinder.Moment] = []
        var error: (any Error)?

        func request(_ request: any SNRequest, didProduce result: any SNResult) {
            guard let result = result as? SNClassificationResult else { return }
            func highest(_ sounds: some Collection<String>) -> Double {
                result.classifications.lazy.filter { sounds.contains($0.identifier) }.map(\.confidence).max() ?? 0
            }
            moments.append(.init(drums: highest(AppleInstrumentClassifier.drums), vocals: highest(Instrument.vocals.sounds), melody: highest(AppleInstrumentClassifier.melody)))
        }

        func request(_ request: any SNRequest, didFailWithError error: any Error) { self.error = error }
    }

    /// Chosen by comparing songs whose instruments are known.
    static func threshold(for instrument: Instrument) -> Double {
        switch instrument {
        case .vocals: 0.3
        case .flute: 0.5
        case .saxophone, .horns, .strings: 0.55
        case .guitar, .piano, .electricPiano, .organ: 0.6
        case .mallets: 0.65
        case .synth: 0.7
        }
    }

    /// Called by one analyzer, one result at a time, and read once that has finished.
    private final class Collector: NSObject, SNResultsObserving, @unchecked Sendable {
        var windows: [[Instrument: Double]] = []
        var error: (any Error)?

        func request(_ request: any SNRequest, didProduce result: any SNResult) {
            guard let result = result as? SNClassificationResult else { return }
            let confidence = Dictionary(result.classifications.map { ($0.identifier, $0.confidence) }, uniquingKeysWith: max)
            windows.append(Dictionary(uniqueKeysWithValues: Instrument.allCases.map { instrument in
                (instrument, instrument.sounds.compactMap { confidence[$0] }.max() ?? 0)
            }))
        }

        func request(_ request: any SNRequest, didFailWithError error: any Error) { self.error = error }
    }
}

extension Instrument {
    /// What macOS's sound classifier calls it.
    var sounds: [String] {
        switch self {
        case .vocals: ["singing", "choir_singing", "rapping"]
        case .guitar: ["guitar", "electric_guitar", "acoustic_guitar"]
        case .piano: ["piano"]
        case .electricPiano: ["electric_piano"]
        case .organ: ["organ", "hammond_organ", "electronic_organ"]
        case .synth: ["synthesizer"]
        case .saxophone: ["saxophone"]
        case .horns: ["brass_instrument", "trumpet", "trombone", "french_horn"]
        case .strings: ["bowed_string_instrument", "violin_fiddle", "cello"]
        case .flute: ["flute"]
        case .mallets: ["mallet_percussion", "marimba_xylophone", "glockenspiel", "vibraphone"]
        }
    }
}
#endif
