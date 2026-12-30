import Foundation

/// Hears a song's character with CLAP, a model trained on music and descriptions of it.
/// Songs with a similar feel get similar vectors, whatever their genre tags say.
public final class VibeListener: Sendable {
    /// Bump when the model or excerpts change so stored results are recomputed.
    public static let version = 1
    static let size = 512
    private static let sampleRate = 48_000.0
    private static let samples = 480_000

    private let model: Model

    /// `folder` holds the CLAP model, made by `scripts/convert-clap.py`.
    public init(folder: URL) throws {
        // The GPU is slower for this model and has crashed under load.
        model = try Model("CLAP", in: folder, samples: Self.samples, output: "vector", runsOn: .neuralEngine)
    }

    /// The average over eight ten-second excerpts, so one unusual passage doesn't decide it.
    public func listen(to url: URL) async throws -> [Float] {
        let all = try await AudioDecoder.decodeExcerpts(url: url, sampleRate: Self.sampleRate, count: 8, seconds: 10)
            .filter { !$0.isEmpty }
        guard !all.isEmpty else { throw AnalysisError.tooShort }
        let excerpts = all.filter { $0.contains { abs($0) > 1e-3 } }
        guard !excerpts.isEmpty else { throw AnalysisError.silent }
        var sum = [Float](repeating: 0, count: Self.size)
        for excerpt in excerpts {
            try Task.checkCancellation()
            let vector = try await hear(Self.fill(excerpt))
            for i in sum.indices { sum[i] += vector[i] / Float(excerpts.count) }
        }
        return sum
    }

    private func hear(_ audio: [Float]) async throws -> [Float] {
        let vector = try await model.predict(audio)
        guard vector.count == Self.size else { throw AnalysisError.decodeFailed("unexpected model output") }
        return vector
    }

    /// Short clips are repeated, then padded with silence, as the model saw in training.
    static func fill(_ audio: [Float]) -> [Float] {
        if audio.count >= samples { return Array(audio.prefix(samples)) }
        let whole = Array(repeatElement(audio, count: samples / max(1, audio.count)).joined())
        return whole + [Float](repeating: 0, count: samples - whole.count)
    }
}
