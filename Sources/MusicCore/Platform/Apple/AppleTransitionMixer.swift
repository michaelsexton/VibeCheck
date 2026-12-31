#if canImport(Darwin)
import AVFoundation

/// Puts a transition together from the two files, which stay as they are.
public enum AppleTransitionMixer: TransitionMixing {
    /// The volumes follow curves, in this many straight lines.
    private static let lines = 16
    /// Keeps two loud songs at once from distorting.
    private static let volume: Float = 0.7

    /// Something to play, and how loud to play its parts.
    @MainActor public static func item(for transition: Transition) async throws -> AVPlayerItem {
        let (composition, mix) = try await parts(of: transition)
        let item = AVPlayerItem(asset: composition)
        item.audioMix = mix
        item.audioTimePitchAlgorithm = .spectral
        return item
    }

    @MainActor public static func write(_ transition: Transition, to url: URL) async throws {
        let (composition, mix) = try await parts(of: transition)
        let reader = try AVAssetReader(asset: composition)
        let format = AVAudioFormat(standardFormatWithSampleRate: 44100, channels: 2)!
        let output = AVAssetReaderAudioMixOutput(audioTracks: composition.tracks(withMediaType: .audio), audioSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 44100, AVNumberOfChannelsKey: 2, AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsFloatKey: true, AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: true,
        ])
        output.audioMix = mix
        output.audioTimePitchAlgorithm = .spectral
        reader.add(output)
        guard reader.startReading() else { throw AnalysisError.decodeFailed(reader.error?.localizedDescription ?? "unknown error") }
        let file = try AVAudioFile(forWriting: url, settings: format.settings.filter { $0.key != AVLinearPCMIsNonInterleaved })
        while let sample = output.copyNextSampleBuffer() {
            let frames = AVAudioFrameCount(CMSampleBufferGetNumSamples(sample))
            guard frames > 0, let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames) else { continue }
            buffer.frameLength = frames
            CMSampleBufferCopyPCMDataIntoAudioBufferList(sample, at: 0, frameCount: Int32(frames), into: buffer.mutableAudioBufferList)
            try file.write(from: buffer)
        }
        if reader.status == .failed { throw AnalysisError.decodeFailed(reader.error?.localizedDescription ?? "unknown error") }
    }

    @MainActor private static func parts(of transition: Transition) async throws -> (AVMutableComposition, AVAudioMix) {
        func time(_ seconds: Double) -> CMTime { CMTime(seconds: seconds, preferredTimescale: 44100) }
        let composition = AVMutableComposition(), mix = AVMutableAudioMix()
        func add(_ url: URL, from start: Double, seconds: Double, at place: Double, lasting: Double) async throws -> AVMutableAudioMixInputParameters {
            let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
            guard let source = try await asset.loadTracks(withMediaType: .audio).first,
                  let track = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) else { throw AnalysisError.noAudio }
            try track.insertTimeRange(CMTimeRange(start: time(start), duration: time(seconds)), of: source, at: time(place))
            if lasting != seconds { track.scaleTimeRange(CMTimeRange(start: time(place), duration: time(seconds)), toDuration: time(lasting)) }
            let volume = AVMutableAudioMixInputParameters(track: track)
            volume.audioTimePitchAlgorithm = .spectral
            return volume
        }
        let lead = transition.lead, overlap = transition.overlap
        let first = try await add(transition.from, from: transition.start, seconds: lead + overlap, at: 0, lasting: lead + overlap)
        let second = try await add(transition.to, from: transition.entry, seconds: transition.length, at: lead, lasting: transition.length / transition.speed)
        first.setVolume(volume, at: .zero)
        second.setVolume(0, at: .zero)
        // Together they stay about equally loud all the way.
        for i in 0..<lines {
            let place = Double(i) / Double(lines), next = Double(i + 1) / Double(lines)
            let range = CMTimeRange(start: time(lead + overlap * place), end: time(lead + overlap * next))
            first.setVolumeRamp(fromStartVolume: volume * Float(cos(place * .pi / 2)), toEndVolume: volume * Float(cos(next * .pi / 2)), timeRange: range)
            second.setVolumeRamp(fromStartVolume: volume * Float(sin(place * .pi / 2)), toEndVolume: volume * Float(sin(next * .pi / 2)), timeRange: range)
        }
        // Ends gently.
        let duration = transition.duration
        second.setVolumeRamp(fromStartVolume: volume, toEndVolume: 0, timeRange: CMTimeRange(start: time(max(lead + overlap, duration - 2)), end: time(duration)))
        mix.inputParameters = [first, second]
        return (composition, mix)
    }
}
#endif
