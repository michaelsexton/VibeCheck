#if canImport(Darwin)
import AudioToolbox
import Foundation

/// Reads short stretches of one file, opening it only once. Unlike AVFoundation's reader, it gets faster with more cores.
final class ExcerptReader {
    private let file: ExtAudioFileRef
    private let channels: Int
    private let fileRate: Double, sampleRate: Double
    let duration: Double

    init?(url: URL, sampleRate: Double) {
        var opened: ExtAudioFileRef?
        guard ExtAudioFileOpenURL(url as CFURL, &opened) == noErr, let opened else { return nil }
        var format = AudioStreamBasicDescription(), size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        var frames: Int64 = 0, framesSize = UInt32(MemoryLayout<Int64>.size)
        let isKnown = ExtAudioFileGetProperty(opened, kExtAudioFileProperty_FileDataFormat, &size, &format) == noErr
            && ExtAudioFileGetProperty(opened, kExtAudioFileProperty_FileLengthFrames, &framesSize, &frames) == noErr
        let channels = format.mChannelsPerFrame
        let bytes = 4 * channels
        var wanted = AudioStreamBasicDescription(mSampleRate: sampleRate, mFormatID: kAudioFormatLinearPCM,
                                                 mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
                                                 mBytesPerPacket: bytes, mFramesPerPacket: 1, mBytesPerFrame: bytes,
                                                 mChannelsPerFrame: channels, mBitsPerChannel: 32, mReserved: 0)
        guard isKnown, frames > 0, format.mSampleRate > 0, channels == 1 || channels == 2,
              ExtAudioFileSetProperty(opened, kExtAudioFileProperty_ClientDataFormat,
                                      UInt32(MemoryLayout<AudioStreamBasicDescription>.size), &wanted) == noErr else {
            ExtAudioFileDispose(opened)
            return nil
        }
        file = opened
        self.channels = Int(channels)
        self.sampleRate = sampleRate
        fileRate = format.mSampleRate
        duration = Double(frames) / format.mSampleRate
    }

    deinit { ExtAudioFileDispose(file) }

    /// The average of the channels, shorter than asked for where the file ends. Nil if it can't be read.
    func mono(from start: Double, seconds: Double) -> [Float]? {
        guard ExtAudioFileSeek(file, Int64(start * fileRate)) == noErr else { return nil }
        let wanted = Int(seconds * sampleRate)
        var samples = [Float](repeating: 0, count: wanted * channels)
        var done = 0
        while done < wanted {
            var frames = UInt32(wanted - done)
            let status = samples.withUnsafeMutableBytes { bytes in
                let offset = done * channels * 4
                var list = AudioBufferList(mNumberBuffers: 1, mBuffers: AudioBuffer(
                    mNumberChannels: UInt32(channels), mDataByteSize: UInt32(bytes.count - offset), mData: bytes.baseAddress! + offset))
                return ExtAudioFileRead(file, &frames, &list)
            }
            guard status == noErr else { return nil }
            if frames == 0 { break }
            done += Int(frames)
        }
        guard channels == 2 else { return Array(samples.prefix(done)) }
        return (0..<done).map { (samples[2 * $0] + samples[2 * $0 + 1]) / 2 }
    }
}
#endif
