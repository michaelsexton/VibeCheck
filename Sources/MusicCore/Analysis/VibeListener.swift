import CoreML
import Foundation

/// Hears a song's character with CLAP, a model trained on music and descriptions of it.
/// Songs with a similar feel get similar vectors, whatever their genre tags say.
public final class VibeListener: Sendable {
    /// Bump when the model or excerpts change so stored results are recomputed.
    public static let version = 1
    static let size = 512
    private static let sampleRate = 48_000.0
    private static let samples = 480_000

    // Safe to share: Core ML allows simultaneous calls to the async form of prediction.
    private nonisolated(unsafe) let model: MLModel

    /// `folder` holds `CLAP.mlmodelc`, made by `scripts/convert-clap.py`.
    public init(folder: URL) throws {
        let configuration = MLModelConfiguration()
// The GPU is slower for this model and has crashed under load.
        configuration.computeUnits = .cpuAndNeuralEngine
        model = try MLModel(contentsOf: folder.appending(path: "CLAP.mlmodelc"), configuration: configuration)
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
        // Copied directly, because going through MLShapedArray takes several times as long as the model does.
        let input = try MLMultiArray(shape: [1, NSNumber(value: Self.samples)], dataType: .float32)
        input.withUnsafeMutableBufferPointer(ofType: Float.self) { buffer, _ in _ = buffer.update(from: audio) }
        let features = try MLDictionaryFeatureProvider(dictionary: ["audio": input])
        guard let output = try await model.prediction(from: features).featureValue(for: "vector")?.multiArrayValue,
              output.count == Self.size else { throw AnalysisError.decodeFailed("unexpected model output") }
        return (0..<Self.size).map { output[$0].floatValue }
    }

    /// Short clips are repeated, then padded with silence, as the model saw in training.
    static func fill(_ audio: [Float]) -> [Float] {
        if audio.count >= samples { return Array(audio.prefix(samples)) }
        let whole = Array(repeatElement(audio, count: samples / max(1, audio.count)).joined())
        return whole + [Float](repeating: 0, count: samples - whole.count)
    }
}
