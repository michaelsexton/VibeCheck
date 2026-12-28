import AVFoundation

public enum TagReader {
    /// Reads tags, falling back to an `Artist - Title` filename.
    public static func read(_ file: FolderScanner.File) async -> Track {
        let url = URL(fileURLWithPath: file.path)
        var tags = Tags()
        let asset = AVURLAsset(url: url)
        let duration = (try? await asset.load(.duration).seconds) ?? 0
        if url.pathExtension.lowercased() == "flac" {
            tags = Tags(vorbis: (try? FLACComments.read(url)) ?? [:])
        } else if let items = try? await asset.load(.metadata) {
            for item in items { await tags.absorb(item) }
        }

        let stem = url.deletingPathExtension().lastPathComponent
        let parts = stem.components(separatedBy: " - ")
        let title = tags.title ?? (parts.count > 1 ? parts.dropFirst().joined(separator: " - ") : stem)
        let artist = tags.artist ?? tags.albumArtist ?? (parts.count > 1 ? parts[0] : "Unknown Artist")
        return Track(path: file.path, fileSize: file.size, modified: file.modified,
                     title: title, artist: artist, albumArtist: tags.albumArtist, album: tags.album,
                     genre: tags.genre, year: tags.year, trackNumber: tags.trackNumber,
                     duration: duration.isFinite ? duration : 0, artistMBID: tags.artistMBID,
                     taggedBPM: tags.bpm, taggedKey: tags.key)
    }

    public static func artwork(for url: URL) async -> Data? {
        guard let items = try? await AVURLAsset(url: url).load(.metadata) else { return nil }
        for item in items where item.commonKey == .commonKeyArtwork {
            if let data = try? await item.load(.dataValue) { return data }
        }
        return nil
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

    mutating func absorb(_ item: AVMetadataItem) async {
        if let id = item.identifier {
            switch id {
            case .iTunesMetadataTrackNumber:
                // Binary atom: two reserved bytes, then a big-endian track number.
                if let data = try? await item.load(.dataValue), data.count >= 4 {
                    let bytes = [UInt8](data)
                    trackNumber = Int(bytes[2]) << 8 | Int(bytes[3])
                }
                return
            case .iTunesMetadataBeatsPerMin:
                if let n = try? await item.load(.numberValue)?.doubleValue { bpm = Self.tempo("\(n)") }
                return
            default: break
            }
        }
        guard let raw = try? await item.load(.stringValue) else { return }
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }

        switch item.commonKey {
        case .commonKeyTitle: title = title ?? text; return
        case .commonKeyArtist: artist = artist ?? text; return
        case .commonKeyAlbumName: album = album ?? text; return
        default: break
        }
        switch item.identifier {
        case .id3MetadataBand, .iTunesMetadataAlbumArtist: albumArtist = text
        case .id3MetadataTrackNumber: trackNumber = Self.leadingInt(text)
        case .id3MetadataRecordingTime, .id3MetadataYear, .iTunesMetadataReleaseDate: year = year ?? Self.year(text)
        case .id3MetadataContentType, .iTunesMetadataUserGenre, .iTunesMetadataPredefinedGenre: genre = genre ?? text
        case .id3MetadataBeatsPerMinute: bpm = Self.tempo(text)
        case .id3MetadataInitialKey: key = MusicalKey(parsing: text)
        default:
            // Free-form tags: the name is in the key (MP4) or an attribute (ID3 TXXX).
            let info = (try? await item.load(.extraAttributes))?[.info] as? String
            let name = (info ?? item.identifier?.rawValue.removingPercentEncoding ?? "").lowercased()
            if name.hasSuffix("initialkey") { key = key ?? MusicalKey(parsing: text) }
            if name.hasSuffix("musicbrainz artist id") { artistMBID = artistMBID ?? Self.mbid(text) }
            if name.hasSuffix("musicbrainz album artist id") { artistMBID = Self.mbid(text) ?? artistMBID }
        }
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

/// Minimal FLAC tag parser; AVFoundation exposes few of a FLAC file's comments.
enum FLACComments {
    static func read(_ url: URL) throws -> [String: String] {
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        guard var magic = try file.read(upToCount: 4) else { return [:] }
        if magic.prefix(3) == Data("ID3".utf8) {
            // Some taggers prepend an ID3 block; its length is stored 7 bits per byte.
            guard let rest = try file.read(upToCount: 6), rest.count == 6 else { return [:] }
            let length = [UInt8](rest)[2...].reduce(0) { $0 << 7 | Int($1 & 0x7f) }
            try file.seek(toOffset: UInt64(10 + length))
            magic = try file.read(upToCount: 4) ?? Data()
        }
        guard magic == Data("fLaC".utf8) else { return [:] }
        while let header = try file.read(upToCount: 4).map([UInt8].init), header.count == 4 {
            let length = Int(header[1]) << 16 | Int(header[2]) << 8 | Int(header[3])
            if header[0] & 0x7f == 4 { return parse([UInt8](try file.read(upToCount: length) ?? Data())) }
            if header[0] & 0x80 != 0 { break }
            try file.seek(toOffset: file.offset() + UInt64(length))
        }
        return [:]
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
