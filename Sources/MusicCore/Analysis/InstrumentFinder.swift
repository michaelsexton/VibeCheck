import Foundation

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
}

/// Recognizes instruments with whatever classifier the system has.
public enum InstrumentFinder {
    /// Bump when the instruments or thresholds change so stored results are recomputed.
    public static let version = 2

    /// Listens to the whole song, since a solo may come only once.
    public static func instruments(in url: URL) async throws -> [Instrument] {
        let moments = try await InstrumentClassifier.moments(in: url)
        guard !moments.isEmpty else { throw AnalysisError.tooShort }
        return present(in: moments)
    }

    /// An instrument counts if it is clear in the tenth of the song, or at least three moments, where
    /// it is clearest.
    static func present(in windows: [[Instrument: Double]]) -> [Instrument] {
        let count = min(windows.count, max(3, windows.count / 10))
        guard count > 0 else { return [] }
        return Instrument.allCases.filter { instrument in
            let clearest = windows.map { $0[instrument] ?? 0 }.sorted(by: >).prefix(count)
            return clearest.reduce(0, +) / Double(count) >= InstrumentClassifier.threshold(for: instrument)
        }
    }
}
