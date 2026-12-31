import Foundation

public enum TagReader {
    static let unknownArtist = "Unknown Artist"

    /// Reads tags, falling back to an `Artist - Title` filename.
    public static func read(_ file: FolderScanner.File) async -> Track {
        let url = URL(fileURLWithPath: file.path)
        let source = FileTags(url)
        let duration = await source.duration()
        let tags = url.pathExtension.lowercased() == "flac" ? Tags(vorbis: (try? FLACComments.read(url)) ?? [:]) : await source.tags()

        let stem = url.deletingPathExtension().lastPathComponent
        let parts = stem.components(separatedBy: " - ")
        let title = tags.title ?? (parts.count > 1 ? parts.dropFirst().joined(separator: " - ") : stem)
        let artist = tags.artist ?? tags.albumArtist ?? (parts.count > 1 ? parts[0] : unknownArtist)
        return Track(path: file.path, fileSize: file.size, modified: file.modified,
                     title: title, artist: artist, albumArtist: tags.albumArtist, album: tags.album,
                     genre: tags.genre, year: tags.year, trackNumber: tags.trackNumber,
                     duration: duration, artistMBID: tags.artistMBID,
                     taggedBPM: tags.bpm, taggedKey: tags.key)
    }

    public static func artwork(for url: URL) async -> Data? {
        await FileTags(url).artwork()
    }
}

struct Tags {
    var title, artist, albumArtist, album, genre, artistMBID: String?
    var year, trackNumber: Int?
    var bpm: Double?
    var key: MusicalKey?

    init() {}

    init(vorbis c: [String: String]) {
        title = c["TITLE"]
        artist = c["ARTIST"]
        albumArtist = c["ALBUMARTIST"] ?? c["ALBUM ARTIST"]
        album = c["ALBUM"]
        genre = c["GENRE"]
        year = Self.year(c["DATE"] ?? c["YEAR"])
        trackNumber = Self.leadingInt(c["TRACKNUMBER"])
        bpm = Self.tempo(c["BPM"] ?? c["TEMPO"])
        key = (c["INITIALKEY"] ?? c["KEY"]).flatMap(MusicalKey.init(parsing:))
        artistMBID = Self.mbid(c["MUSICBRAINZ_ALBUMARTISTID"] ?? c["MUSICBRAINZ_ARTISTID"])
    }

    static func leadingInt(_ text: String?) -> Int? { text.flatMap { Int($0.prefix { $0.isNumber }) } }
    static func year(_ text: String?) -> Int? { leadingInt(text).flatMap { (1000...2999).contains($0) ? $0 : nil } }
    static func tempo(_ text: String?) -> Double? {
        text.flatMap { Double($0.trimmingCharacters(in: .whitespaces)) }.flatMap { (20...400).contains($0) ? $0 : nil }
    }
    static func mbid(_ text: String?) -> String? {
        text.map { String($0.prefix(36)) }.flatMap { UUID(uuidString: $0) }?.uuidString.lowercased()
    }
}

/// Minimal FLAC tag parser; Apple's AVFoundation exposes few of a FLAC file's comments.
enum FLACComments {
    static func read(_ url: URL) throws -> [String: String] { try block(4, of: url).map(parse) ?? [:] }

    /// Nil if the file isn't a FLAC.
    static func streamInfo(_ url: URL) throws -> (sampleRate: Int, bitDepth: Int, samples: Int)? {
        guard let b = try block(0, of: url), b.count >= 18 else { return nil }
        let rate = Int(b[10]) << 12 | Int(b[11]) << 4 | Int(b[12]) >> 4
        let samples = b[14..<18].reduce(Int(b[13] & 0x0f)) { $0 << 8 | Int($1) }
        return rate > 0 ? (rate, (Int(b[12] & 1) << 4 | Int(b[13]) >> 4) + 1, samples) : nil
    }

    /// The first metadata block of a type.
    private static func block(_ type: UInt8, of url: URL) throws -> [UInt8]? {
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        guard var magic = try file.read(upToCount: 4) else { return nil }
        if magic.prefix(3) == Data("ID3".utf8) {
            // Some taggers prepend an ID3 block; its length is stored 7 bits per byte.
            guard let rest = try file.read(upToCount: 6), rest.count == 6 else { return nil }
            let length = [UInt8](rest)[2...].reduce(0) { $0 << 7 | Int($1 & 0x7f) }
            try file.seek(toOffset: UInt64(10 + length))
            magic = try file.read(upToCount: 4) ?? Data()
        }
        guard magic == Data("fLaC".utf8) else { return nil }
        while let header = try file.read(upToCount: 4).map([UInt8].init), header.count == 4 {
            let length = Int(header[1]) << 16 | Int(header[2]) << 8 | Int(header[3])
            if header[0] & 0x7f == type { return [UInt8](try file.read(upToCount: length) ?? Data()) }
            if header[0] & 0x80 != 0 { break }
            try file.seek(toOffset: file.offset() + UInt64(length))
        }
        return nil
    }

    static func parse(_ bytes: [UInt8]) -> [String: String] {
        var position = 0
        func number() -> Int? {
            guard position + 4 <= bytes.count else { return nil }
            defer { position += 4 }
            return (0..<4).reduce(0) { $0 | Int(bytes[position + $1]) << (8 * $1) }
        }
        func string() -> String? {
            guard let length = number(), position + length <= bytes.count else { return nil }
            defer { position += length }
            return String(decoding: bytes[position..<(position + length)], as: UTF8.self)
        }
        var comments: [String: String] = [:]
        guard string() != nil, let count = number() else { return comments }
        for _ in 0..<count {
            guard let entry = string() else { break }
            guard let equals = entry.firstIndex(of: "=") else { continue }
            let name = entry[..<equals].uppercased()
            let value = entry[entry.index(after: equals)...].trimmingCharacters(in: .whitespacesAndNewlines)
            if !value.isEmpty, comments[name] == nil { comments[name] = value }
        }
        return comments
    }
}
