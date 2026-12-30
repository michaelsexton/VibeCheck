import Foundation

/// One of the styles that `GenreListener` recognizes, and how sure it is of it.
public struct StyleGuess: Codable, Hashable, Sendable {
    /// Its genre and name on Discogs, such as "Electronic---Deep House".
    public let style: String
    /// From 0 to 1.
    public let score: Double

    public init(style: String, score: Double) {
        self.style = style
        self.score = score
    }
}

/// Guesses a song's genre from its sound with MAEST, a model trained on the 519 styles that Discogs files music under.
public final class GenreListener: Sendable {
    /// Bump when the model or excerpts change so stored results are recomputed.
    public static let version = 1
    private static let modelName = "MAEST"
    private static let sampleRate = 16_000.0
    private static let samples = 1876 * 256

    /// Only used on `queue`.
    private let model: Model
    private let styles: [String]
    /// The model takes a lot of memory while it runs, and running it twice at once is no faster.
    private let queue = DispatchQueue(label: "GenreListener")

    public static func exists(in folder: URL) -> Bool {
        FileManager.default.fileExists(atPath: folder.appending(path: Model.fileName(modelName)).path)
    }

    /// `folder` holds the MAEST model and `styles.json`, made by `scripts/convert-maest.py`.
    public init(folder: URL) throws {
        // Apple's Neural Engine takes minutes to get ready for this model, if it ever does.
        model = try Model(Self.modelName, in: folder, samples: Self.samples, output: "styles", runsOn: .gpu)
        styles = try JSONDecoder().decode([String].self, from: Data(contentsOf: folder.appending(path: "styles.json")))
    }

    /// The likeliest styles, best first, going by the average over three half-minute excerpts.
    public func listen(to url: URL) async throws -> [StyleGuess] {
        let all = try await AudioDecoder.decodeExcerpts(url: url, sampleRate: Self.sampleRate, count: 3, seconds: Double(Self.samples) / Self.sampleRate, margin: 0.2)
            .filter { !$0.isEmpty }
        guard !all.isEmpty else { throw AnalysisError.tooShort }
        let excerpts = all.filter { $0.contains { abs($0) > 1e-3 } }
        guard !excerpts.isEmpty else { throw AnalysisError.silent }
        var totals = [Float](repeating: 0, count: styles.count)
        for excerpt in excerpts {
            try Task.checkCancellation()
            let scores = try await hear(excerpt)
            for i in totals.indices { totals[i] += scores[i] / Float(excerpts.count) }
        }
        return totals.indices.sorted { (-totals[$0], $0) < (-totals[$1], $1) }.prefix(3)
            .map { StyleGuess(style: styles[$0], score: (Double(totals[$0]) * 100).rounded() / 100) }
    }

    private func hear(_ audio: [Float]) async throws -> [Float] {
        try await withCheckedThrowingContinuation { continuation in
            queue.async { [self] in continuation.resume(with: Result { try hearNow(audio) }) }
        }
    }

    private func hearNow(_ audio: [Float]) throws -> [Float] {
        // What is missing from a short song is left silent, as in training.
        let scores = try model.predictNow(audio)
        guard scores.count == styles.count else { throw AnalysisError.decodeFailed("unexpected model output") }
        return scores
    }
}
