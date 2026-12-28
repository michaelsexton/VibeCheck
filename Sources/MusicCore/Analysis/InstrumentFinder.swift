import SoundAnalysis

/// An instrument, the voice included, that can be recognized in a full mix. Others, such as bass guitar, are too easily
/// confused with synths, and drums are in nearly everything.
public enum Instrument: String, Codable, CaseIterable, Sendable {
    case vocals, guitar, piano, electricPiano, organ, synth, saxophone, horns, strings, flute, mallets

    public var name: String {
        switch self {
        case .electricPiano: "electric piano"
        case .mallets: "mallets or bells"
        default: rawValue
        }
    }

    /// Whether a word in a search means it. Only the starts of words count, so "ice" doesn't find every voice.
    public func matches(_ word: String) -> Bool {
        searchText.split(separator: " ").contains { $0.range(of: word, options: [.anchored, .caseInsensitive, .diacriticInsensitive]) != nil }
    }

    private var searchText: String {
        switch self {
        case .vocals: "vocals voice singing"
        case .piano, .electricPiano, .organ: "\(name) keys keyboard"
        case .synth: "synth synthesizer keys keyboard"
        case .horns: "horns brass trumpet trombone"
        case .strings: "strings violin cello"
        case .mallets: "mallets bells xylophone vibraphone"
        default: name
        }
    }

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

    /// How sure the classifier must be, chosen by comparing songs whose instruments are known.
    var threshold: Double {
        switch self {
        case .vocals: 0.3
        case .flute: 0.5
        case .saxophone, .horns, .strings: 0.55
        case .guitar, .piano, .electricPiano, .organ: 0.6
        case .mallets: 0.65
        case .synth: 0.7
        }
    }
}

/// Recognizes instruments with the sound classifier built into macOS.
public enum InstrumentFinder {
    /// Bump when the instruments or thresholds change so stored results are recomputed.
    public static let version = 2

    /// Listens to the whole song, since a solo may come only once.
    public static func instruments(in url: URL) async throws -> [Instrument] {
        let request = try SNClassifySoundRequest(classifierIdentifier: .version1)
        request.overlapFactor = 0
        let collector = Collector()
        // Safe to share: cancelling is all that happens to it elsewhere.
        nonisolated(unsafe) let analyzer = try SNAudioFileAnalyzer(url: url)
        try analyzer.add(request, withObserver: collector)
        await withTaskCancellationHandler { _ = await analyzer.analyze() } onCancel: { analyzer.cancelAnalysis() }
        try Task.checkCancellation()
        if let error = collector.error { throw error }
        guard !collector.windows.isEmpty else { throw AnalysisError.tooShort }
        return present(in: collector.windows)
    }

    /// An instrument counts if it is clear in the tenth of the song, or at least three moments, where
    /// it is clearest.
    static func present(in windows: [[Instrument: Double]]) -> [Instrument] {
        let count = min(windows.count, max(3, windows.count / 10))
        guard count > 0 else { return [] }
        return Instrument.allCases.filter { instrument in
            let clearest = windows.map { $0[instrument] ?? 0 }.sorted(by: >).prefix(count)
            return clearest.reduce(0, +) / Double(count) >= instrument.threshold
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
