#if canImport(Darwin)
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
