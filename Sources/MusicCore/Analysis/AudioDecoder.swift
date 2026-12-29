import AVFoundation

public enum AnalysisError: LocalizedError {
    case noAudio, tooShort, decodeFailed(String)
    public var errorDescription: String? {
        switch self {
        case .noAudio: "No audio track found"
        case .tooShort: "Too short to analyze"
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
        return try read(asset, track, sampleRate: sampleRate, range: range, expected: min(duration + 1, maxSeconds))
    }

    /// Decodes `count` mono excerpts spread through the file, or the whole file if it's shorter than one.
    static func decodeExcerpts(url: URL, sampleRate: Double, count: Int, seconds: Double) async throws -> [[Float]] {
        func start(_ i: Int, of duration: Double) -> Double { (duration - seconds) * (0.08 + 0.84 * Double(i) / Double(max(1, count - 1))) }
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
        func mono(_ range: (Double, Double)?) throws -> [Float] {
            let samples = try read(asset, track, sampleRate: sampleRate, channels: channels, range: range, expected: seconds)
            guard channels == 2 else { return samples }
            return (0..<samples.count / 2).map { (samples[2 * $0] + samples[2 * $0 + 1]) / 2 }
        }
        guard duration > seconds else { return [try mono(nil)] }
        return try (0..<count).map { try mono((start($0, of: duration), seconds)) }
    }

    private static func open(_ url: URL, precise: Bool = false) async throws -> (AVURLAsset, AVAssetTrack, duration: Double) {
        let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: precise])
        guard let track = try await asset.loadTracks(withMediaType: .audio).first else { throw AnalysisError.noAudio }
        let duration = try await asset.load(.duration).seconds
        return (asset, track, duration.isFinite ? duration : 0)
    }

    private static func read(_ asset: AVURLAsset, _ track: AVAssetTrack, sampleRate: Double, channels: Int = 1,
                             range: (start: Double, length: Double)?, expected: Double) throws -> [Float] {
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
            try Task.checkCancellation()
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
