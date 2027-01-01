import Foundation

/// How a file stores its sound.
public struct AudioFormat: Codable, Hashable, Sendable {
    public enum Codec: String, Codable, Sendable { case mp3, aac, alac, flac, pcm, other }

    public var codec: Codec
    /// The average, in thousands of bits a second.
    public var kbps: Int
    /// Whether the bitrate changes on the way, for MP3s.
    public var isVariable = false
    public var sampleRate: Int
    /// For lossless formats.
    public var bitDepth: Int?

    public var isLossless: Bool { [.alac, .flac, .pcm].contains(codec) }
}

/// What is wrong with a file's sound.
public struct Damage: Codable, Hashable, Sendable {
    public enum Kind: String, Codable, Sendable {
        /// Nothing in it can be played.
        case unplayable
        /// It ends before it says it does.
        case cutShort
        /// Parts of it can't be played.
        case broken
        /// All of it seems to be there, but it can't be decoded. Never found by `FileInspector`; see `Track.problem`.
        case undecodable
    }

    public var kind: Kind
    /// How much is missing or broken, if that can be told.
    public var seconds: Double?
}

/// Finds out a file's real format and whether all of its sound is there, by reading the file rather than playing it.
public enum FileInspector {
    /// Increase when results change, so that songs are inspected again.
    public static let version = 1
    /// Less than this is lost to sloppy cutting and tagging all the time.
    static let tolerance = 1.0
    /// Whole albums were sold with a second or two cut from the ends of their songs, which hardly anyone would notice.
    static let endTolerance = 3.0
    /// Files are often padded with a few seconds' worth of zeros, so more than this is needed to say that sound is missing.
    static let padding = 10.0

    public struct Report: Equatable, Sendable {
        public var format: AudioFormat?
        public var damage: Damage?
    }

    /// Reads the whole file. Only throws if the file can't be read or the task is cancelled.
    public static func inspect(_ url: URL) async throws -> Report {
        let bytes = try ByteReader(url)
        if let mp3 = try MP3Walk(bytes) { return mp3.report }
        // Not an MP3, whatever it's called.
        var report = Report(format: nil, damage: nil)
        if let flac = try FLACComments.streamInfo(url) {
            let seconds = Double(flac.samples) / Double(flac.sampleRate)
            report.format = AudioFormat(codec: .flac, kbps: seconds > 0 ? Int((Double(bytes.size) * 8 / seconds / 1000).rounded()) : 0,
                                        sampleRate: flac.sampleRate, bitDepth: flac.bitDepth)
        } else {
            report.format = await FileTags(url).format()
        }
        do {
            let (declared, playable) = try AudioDecoder.playableSeconds(in: url)
            if playable == 0 {
                report.damage = Damage(kind: .unplayable)
            } else if declared - playable > endTolerance {
                report.damage = Damage(kind: .cutShort, seconds: declared - playable)
            }
        } catch is CancellationError {
            throw CancellationError()
        } catch { report.damage = Damage(kind: .unplayable) }
        return report
    }
}

/// Reads a file from start to end a piece at a time, as whole ones can be large.
final class ByteReader {
    let size: Int
    private let file: FileHandle
    private var piece: [UInt8] = []
    private var start = 0
    private static let pieceSize = 1 << 20

    init(_ url: URL) throws {
        file = try FileHandle(forReadingFrom: url)
        size = Int(try file.seekToEnd())
    }

    deinit { try? file.close() }

    /// Fewer than asked for at the end of the file.
    func bytes(at position: Int, _ count: Int) throws -> ArraySlice<UInt8> {
        guard position >= 0, position < size else { return [] }
        let end = min(size, position + count)
        if position < start || end > start + piece.count {
            try Task.checkCancellation()
            try file.seek(toOffset: UInt64(position))
            piece = [UInt8](try file.read(upToCount: max(count, Self.pieceSize)) ?? Data())
            start = position
        }
        let from = position - start
        return from < piece.count ? piece[from..<min(piece.count, from + count)] : []
    }
}

/// Follows an MP3 from frame to frame. Each says how long it is, so where the next isn't where it should be, something is broken.
struct MP3Walk {
    struct Header: Equatable {
        let mpeg1: Bool, sampleRate: Int, kbps: Int, length: Int, isMono: Bool
        var samples: Int { mpeg1 ? 1152 : 576 }

        init?(_ b: ArraySlice<UInt8>) {
            let i = b.startIndex
            guard b.count >= 4, b[i] == 0xff, b[i + 1] & 0xe0 == 0xe0 else { return nil }
            let version = b[i + 1] >> 3 & 3, layer = b[i + 1] >> 1 & 3
            let rate = Int(b[i + 2] >> 4), frequency = Int(b[i + 2] >> 2 & 3), padding = Int(b[i + 2] >> 1 & 1)
            guard version != 1, layer == 1, (1...14).contains(rate), frequency < 3 else { return nil }
            mpeg1 = version == 3
            sampleRate = [44100, 48000, 32000][frequency] / (version == 3 ? 1 : version == 2 ? 2 : 4)
            kbps = (mpeg1 ? [32, 40, 48, 56, 64, 80, 96, 112, 128, 160, 192, 224, 256, 320]
                : [8, 16, 24, 32, 40, 48, 56, 64, 80, 96, 112, 128, 144, 160])[rate - 1]
            length = (mpeg1 ? 144_000 : 72_000) * kbps / sampleRate + padding
            isMono = b[i + 3] >> 6 == 3
        }
    }

    private(set) var frames = 0
    private(set) var soundBytes = 0
    private(set) var isVariable = false
    private(set) var first: Header
    /// How many frames the file says it has, if it does.
    private(set) var declared: Int?
    /// What made the file, as it says itself, and how many samples of silence that put before the sound.
    private(set) var encoder: (name: String, delay: Int)?
    /// The silence that iTunes noted in the tag, for files that don't say so themselves.
    private(set) var notedDelay: Int?
    /// What isn't sound or tags, between the first frame and the last.
    private(set) var lostBytes = 0
    /// Zeros after the last frame, as failing drives and unfinished downloads leave them.
    private(set) var emptyBytes = 0

    /// Nil if the file isn't an MP3.
    init?(_ file: ByteReader) throws {
        var position = 0
        while let tag = try Self.id3Length(file, at: position) {
            notedDelay = try notedDelay ?? Self.notedDelay(file.bytes(at: position, tag))
            position += tag
        }
        // Another format's marks, in which something could pass for a frame.
        let magic = try file.bytes(at: position, 12)
        if magic.starts(with: Array("fLaC".utf8)) || magic.dropFirst(4).starts(with: Array("ftyp".utf8)) || magic.starts(with: Array("RIFF".utf8))
            || magic.starts(with: Array("FORM".utf8)) || magic.starts(with: Array("caff".utf8)) { return nil }
        guard let start = try Self.nextFrame(file, from: position, like: nil), let first = Header(try file.bytes(at: start, 4)) else { return nil }
        self.first = first
        position = start
        if let frames = try Self.declaredFrames(file, at: position, first) {
            // Such a frame only describes the others.
            if frames > 0 { declared = frames }
            encoder = try Self.encoder(file, at: position, first)
            position += first.length
        }
        var kbps: Int?
        while position < file.size {
            if let header = Header(try file.bytes(at: position, 4)), header.sampleRate == first.sampleRate, header.mpeg1 == first.mpeg1 {
                if position + header.length > file.size { break }
                frames += 1
                soundBytes += header.length
                if let kbps, kbps != header.kbps { isVariable = true }
                kbps = header.kbps
                position += header.length
            } else if let tag = try Self.tagLength(file, at: position) {
                position += tag
            } else if let next = try Self.nextFrame(file, from: position + 1, like: first) {
                lostBytes += next - position
                position = next
            } else {
                while case let rest = try file.bytes(at: position, 1 << 16), !rest.isEmpty {
                    emptyBytes += rest.count { $0 == 0 }
                    position += rest.count
                }
            }
        }
    }

    var seconds: Double { Double(frames * first.samples) / Double(first.sampleRate) }

    var report: FileInspector.Report {
        guard frames > 0 else { return .init(format: nil, damage: Damage(kind: .unplayable)) }
        let kbps = Double(soundBytes) * 8 / seconds / 1000
        let format = AudioFormat(codec: .mp3, kbps: Int(kbps.rounded()), isVariable: isVariable, sampleRate: first.sampleRate)
        let broken = Double(lostBytes) * 8 / kbps / 1000
        let empty = Double(emptyBytes) * 8 / kbps / 1000
        // If every frame that should be there is, what else is in the file does no harm.
        let missing = declared.map { Double(($0 - frames) * first.samples) / Double(first.sampleRate) } ?? (broken + (empty > FileInspector.padding ? empty : 0))
        let isBroken = broken > FileInspector.tolerance
        guard missing > (isBroken ? FileInspector.tolerance : FileInspector.endTolerance) else { return .init(format: format) }
        return .init(format: format, damage: Damage(kind: isBroken ? .broken : .cutShort, seconds: missing))
    }

    /// Where the next frame that is followed by another like it starts.
    private static func nextFrame(_ file: ByteReader, from: Int, like first: Header?) throws -> Int? {
        var position = from
        while position < file.size {
            let bytes = try file.bytes(at: position, 1 << 16)
            guard !bytes.isEmpty else { return nil }
            var i = bytes.startIndex
            while let sync = bytes[i...].firstIndex(of: 0xff) {
                let at = position + sync - bytes.startIndex
                if let header = Header(try file.bytes(at: at, 4)), first.map({ $0.sampleRate == header.sampleRate && $0.mpeg1 == header.mpeg1 }) ?? true {
                    let second = at + header.length
                    if let next = Header(try file.bytes(at: second, 4)), next.sampleRate == header.sampleRate, next.mpeg1 == header.mpeg1,
                       let third = Header(try file.bytes(at: second + next.length, 4)), third.sampleRate == header.sampleRate { return at }
                }
                i = sync + 1
            }
            position += bytes.count
        }
        return nil
    }

    /// Where in a frame the sound would start.
    private static func sideLength(_ header: Header) -> Int { 4 + (header.mpeg1 ? (header.isMono ? 17 : 32) : (header.isMono ? 9 : 17)) }

    /// The count of frames in the header that most encoders write into the first; 0 if there is such a header without one.
    private static func declaredFrames(_ file: ByteReader, at position: Int, _ header: Header) throws -> Int? {
        let frame = Array(try file.bytes(at: position, header.length))
        func number(_ at: Int) -> Int { frame.count >= at + 4 ? frame[at..<(at + 4)].reduce(0) { $0 << 8 | Int($1) } : 0 }
        func says(_ text: String, _ at: Int) -> Bool { frame.count >= at + 4 && frame[at..<(at + 4)].elementsEqual(text.utf8) }
        let usual = sideLength(header)
        // Some encoders leave room for a checksum first.
        for side in [usual, usual + 2] where says("Xing", side) || says("Info", side) {
            return number(side + 4) & 1 == 1 ? number(side + 8) : 0
        }
        return says("VBRI", 36) ? number(50) : nil
    }

    /// What follows the count of frames and the other parts of that header, each of which is only there if it says so.
    private static func encoder(_ file: ByteReader, at position: Int, _ header: Header) throws -> (name: String, delay: Int)? {
        let frame = Array(try file.bytes(at: position, header.length))
        let side = sideLength(header)
        guard let start = [side, side + 2].first(where: { at in
            guard frame.count >= at + 8 else { return false }
            let name = frame[at..<at + 4]
            return name.elementsEqual("Xing".utf8) || name.elementsEqual("Info".utf8)
        }) else { return nil }
        let parts = frame[start + 7], lengths: [(UInt8, Int)] = [(1, 4), (2, 4), (4, 100), (8, 4)]
        var at = start + 8
        for (part, length) in lengths where parts & part != 0 { at += length }
        guard frame.count >= at + 24, frame[at] != 0 else { return nil }
        return (String(decoding: frame[at..<at + 9].prefix { $0 > 32 && $0 < 127 }, as: UTF8.self), Int(frame[at + 21]) << 4 | Int(frame[at + 22]) >> 4)
    }

    private static func notedDelay(_ tag: ArraySlice<UInt8>) -> Int? {
        guard let found = Data(tag).range(of: Data("iTunSMPB\0 ".utf8)) else { return nil }
        let fields = String(decoding: Data(tag)[found.upperBound...].prefix(40), as: UTF8.self).split(separator: " ")
        return fields.count > 1 ? Int(fields[1], radix: 16) : nil
    }

    private static func id3Length(_ file: ByteReader, at position: Int) throws -> Int? {
        let b = Array(try file.bytes(at: position, 10))
        guard b.count == 10, b.starts(with: Array("ID3".utf8)), b[6...].allSatisfy({ $0 < 0x80 }) else { return nil }
        return 10 + b[6...].reduce(0) { $0 << 7 | Int($1) } + (b[5] & 0x10 != 0 ? 10 : 0)
    }

    /// Tags can also come after the sound, or between two songs that were joined.
    private static func tagLength(_ file: ByteReader, at position: Int) throws -> Int? {
        if let length = try id3Length(file, at: position) { return length }
        let b = Array(try file.bytes(at: position, 32))
        if b.starts(with: Array("TAG".utf8)) { return 128 }
        guard b.count == 32, b.starts(with: Array("APETAGEX".utf8)) else { return nil }
        let size = (0..<4).reduce(0) { $0 | Int(b[12 + $1]) << (8 * $1) }
        // This is the header if the flag says so, and the size leaves it out.
        return b[23] & 0x20 != 0 ? size + 32 : 32
    }
}
