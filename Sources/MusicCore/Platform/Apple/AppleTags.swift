#if canImport(Darwin)
import AVFoundation

struct AppleTags: TagSource {
    private let asset: AVURLAsset

    init(_ url: URL) { asset = AVURLAsset(url: url) }

    func duration() async -> Double {
        let seconds = (try? await asset.load(.duration).seconds) ?? 0
        return seconds.isFinite ? seconds : 0
    }

    func tags() async -> Tags {
        var tags = Tags()
        guard let items = try? await asset.load(.metadata) else { return tags }
        for item in items { await tags.absorb(item) }
        return tags
    }

    func artwork() async -> Data? {
        guard let items = try? await asset.load(.metadata) else { return nil }
        for item in items where item.commonKey == .commonKeyArtwork {
            if let data = try? await item.load(.dataValue) { return data }
        }
        return nil
    }
}

private extension Tags {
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
}
#endif
