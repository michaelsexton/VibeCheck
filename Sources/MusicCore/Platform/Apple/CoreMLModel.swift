#if canImport(Darwin)
import CoreML

final class CoreMLModel: SoundModel {
    // Safe to share: Core ML allows simultaneous calls to the async form of prediction, and callers of the other take turns.
    private nonisolated(unsafe) let model: MLModel
    private let samples: Int
    private let output: String

    static func fileName(_ name: String) -> String { name + ".mlmodelc" }

    init(_ name: String, in folder: URL, samples: Int, output: String, runsOn processor: ModelProcessor) throws {
        let configuration = MLModelConfiguration()
        configuration.computeUnits = switch processor {
        case .neuralEngine: .cpuAndNeuralEngine
        case .gpu: .cpuAndGPU
        }
        model = try MLModel(contentsOf: folder.appending(path: Self.fileName(name)), configuration: configuration)
        self.samples = samples
        self.output = output
    }

    func predict(_ audio: [Float]) async throws -> [Float] { try numbers(await model.prediction(from: features(audio))) }
    func predictNow(_ audio: [Float]) throws -> [Float] { try numbers(model.prediction(from: features(audio))) }

    private func features(_ audio: [Float]) throws -> MLDictionaryFeatureProvider {
        // Copied directly, because going through MLShapedArray takes several times as long as CLAP does.
        let input = try MLMultiArray(shape: [1, NSNumber(value: samples)], dataType: .float32)
        input.withUnsafeMutableBufferPointer(ofType: Float.self) { buffer, _ in
            // Plain loops on purpose: with `update(fromContentsOf:)` and `update(repeating:)`, release builds by Swift 6.3 made this
            // throw an error that didn't exist whenever there was silence to add, which crashed on songs under 30 seconds.
            let known = min(audio.count, buffer.count)
            for i in 0..<known { buffer[i] = audio[i] }
            for i in known..<buffer.count { buffer[i] = 0 }
        }
        return try MLDictionaryFeatureProvider(dictionary: ["audio": input])
    }

    private func numbers(_ result: any MLFeatureProvider) throws -> [Float] {
        guard let output = result.featureValue(for: output)?.multiArrayValue else { throw AnalysisError.decodeFailed("unexpected model output") }
        return (0..<output.count).map { output[$0].floatValue }
    }
}
#endif
