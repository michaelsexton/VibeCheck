import AVFoundation

public enum AnalysisError: LocalizedError {
    case noAudio, tooShort, silent, decodeFailed(String)
    public var errorDescription: String? {
        switch self {
        case .noAudio: "No audio track found"
        case .tooShort: "Too short to analyze"
        case .silent: "Nothing but silence"
        case .decodeFailed(let why): "Could not decode: \(why)"
        }
    }
}

enum AudioDecoder {
    /// Decodes up to `maxSeconds` from the middle of the file to mono floats.
    /// The middle avoids sparse intros and fade-outs.
    static func decodeMono(url: URL, sampleRate: Double, maxSeconds: Double) async throws -> [Float] {
        let (asset, track, duration) = try await open(url)
        let range = duration > maxSeconds ? ((duration - maxSeconds) / 2, maxSeconds) : nil
        return try await read(asset, track, sampleRate: sampleRate, range: range, expected: min(duration + 1, maxSeconds))
    }

    /// Decodes `count` mono excerpts spread through the file, or the whole file if it's shorter than one.
    /// `margin` is how much of it to leave out at either end, from 0 to 0.5.
    static func decodeExcerpts(url: URL, sampleRate: Double, count: Int, seconds: Double, margin: Double = 0.08) async throws -> [[Float]] {
        func start(_ i: Int, of duration: Double) -> Double {
            (duration - seconds) * (margin + (1 - 2 * margin) * Double(i) / Double(max(1, count - 1)))
        }
        if let reader = ExcerptReader(url: url, sampleRate: sampleRate), reader.duration > seconds {
            var excerpts: [[Float]] = []
            for i in 0..<count {
                try Task.checkCancellation()
                guard let excerpt = reader.mono(from: start(i, of: reader.duration), seconds: seconds), !excerpt.isEmpty else { break }
                excerpts.append(excerpt)
            }
            if excerpts.count == count { return excerpts }
        }
        // Slower, but reads some files that the above can't.
        // Without this, positions in some MP3s are only estimates.
        let (asset, track, duration) = try await open(url, precise: true)
        // The system's own mono mix is 3 dB louder than the average of the channels, so mix here instead.
        let format = try await track.load(.formatDescriptions).first?.audioStreamBasicDescription
        let channels = format?.mChannelsPerFrame == 1 ? 1 : 2
        func mono(_ range: (Double, Double)?) async throws -> [Float] {
            let samples = try await read(asset, track, sampleRate: sampleRate, channels: channels, range: range, expected: seconds)
            guard channels == 2 else { return samples }
            return (0..<samples.count / 2).map { (samples[2 * $0] + samples[2 * $0 + 1]) / 2 }
        }
        guard duration > seconds else { return [try await mono(nil)] }
        var excerpts: [[Float]] = []
        for i in 0..<count { excerpts.append(try await mono((start(i, of: duration), seconds))) }
        return excerpts
    }

    private static func open(_ url: URL, precise: Bool = false) async throws -> (AVURLAsset, AVAssetTrack, duration: Double) {
        let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: precise])
        guard let track = try await asset.loadTracks(withMediaType: .audio).first else { throw AnalysisError.noAudio }
        let duration = try await asset.load(.duration).seconds
        return (asset, track, duration.isFinite ? duration : 0)
    }

    /// Reading blocks its thread until other threads have decoded the audio. If all of Swift's own threads, of which there is
    /// one per core, were waiting like that, nothing would ever finish, so it happens on these instead.
    private static let readers: OperationQueue = {
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = max(2, ProcessInfo.processInfo.activeProcessorCount - 2)
        return queue
    }()

    private static func read(_ asset: AVURLAsset, _ track: AVAssetTrack, sampleRate: Double, channels: Int = 1,
                             range: (start: Double, length: Double)?, expected: Double) async throws -> [Float] {
        // Only this one operation uses the track.
        nonisolated(unsafe) let track = track
        let operation = BlockOperation()
        operation.qualityOfService = Task.currentPriority > .utility ? .userInitiated : .utility
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                // The completion block runs even if the operation is cancelled before it starts.
                nonisolated(unsafe) var result: Result<[Float], any Error> = .failure(CancellationError())
                operation.addExecutionBlock { [unowned operation] in
                    result = Result {
                        try readNow(asset, track, sampleRate: sampleRate, channels: channels, range: range, expected: expected) { operation.isCancelled }
                    }
                }
                operation.completionBlock = { continuation.resume(with: result) }
                readers.addOperation(operation)
            }
        } onCancel: { operation.cancel() }
    }

    private static func readNow(_ asset: AVURLAsset, _ track: AVAssetTrack, sampleRate: Double, channels: Int,
                                range: (start: Double, length: Double)?, expected: Double, isCancelled: () -> Bool) throws -> [Float] {
        let reader = try AVAssetReader(asset: asset)
        if let range {
            reader.timeRange = CMTimeRange(start: CMTime(seconds: range.start, preferredTimescale: 44100),
                                           duration: CMTime(seconds: range.length, preferredTimescale: 44100))
        }
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: sampleRate,
            AVNumberOfChannelsKey: channels,
            AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
        ])
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else { throw AnalysisError.decodeFailed("unsupported format") }
        reader.add(output)
        guard reader.startReading() else {
            throw AnalysisError.decodeFailed(reader.error?.localizedDescription ?? "unknown error")
        }

        var samples: [Float] = []
        samples.reserveCapacity(Int(sampleRate * expected) * channels)
        while let buffer = output.copyNextSampleBuffer() {
            if isCancelled() { throw CancellationError() }
            guard let block = CMSampleBufferGetDataBuffer(buffer) else { continue }
            let count = CMBlockBufferGetDataLength(block) / MemoryLayout<Float>.size
            guard count > 0 else { continue }
            let start = samples.count
            samples.append(contentsOf: repeatElement(0, count: count))
            samples.withUnsafeMutableBufferPointer {
                _ = CMBlockBufferCopyDataBytes(block, atOffset: 0,
                                               dataLength: count * MemoryLayout<Float>.size,
                                               destination: $0.baseAddress! + start)
            }
        }
        if reader.status == .failed {
            throw AnalysisError.decodeFailed(reader.error?.localizedDescription ?? "unknown error")
        }
        return samples
    }
}
