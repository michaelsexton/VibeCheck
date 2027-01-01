import Foundation

/// A playlist in the XML that rekordbox imports, which unlike other playlists can say where the beats are.
public struct RekordboxExport: Sendable {
    public let xml: Data
    /// Each song once.
    public let songs: [Track]
    /// Songs whose tempo drifts, and so have a beatgrid.
    public let drifting: [Track]
    /// The name of the extra playlist of those, if there are any.
    public let driftingName: String?
    /// How many songs have mix points, as memory cues. Nil if they weren't asked for.
    public let cued: Int?
    /// Songs whose files couldn't be read to find out.
    public let unread: [Track]

    public init(_ playlist: Playlist, addsCues: Bool = false, preferTags: Bool) async throws {
        var grids: [Track.ID: BeatGrid] = [:], cues: [Track.ID: MixPoints] = [:], unread: Set<Track.ID> = []
        // Each song takes a second or two and a lot of memory.
        try await withThrowingTaskGroup(of: (Track.ID, Result<(BeatGrid?, MixPoints?), any Error>).self) { group in
            var waiting = Array(Set(playlist.songs))[...]
            func next() {
                guard let song = waiting.popFirst() else { return }
                group.addTask {
                    do { return (song.id, .success(try await (Self.grid(song), addsCues ? Self.cues(song) : nil))) } catch is CancellationError { throw CancellationError() } catch { return (song.id, .failure(error)) }
                }
            }
            for _ in 0..<4 { next() }
            while let (id, result) = try await group.next() {
                switch result {
                case .success(let (grid, points)): (grids[id], cues[id]) = (grid, points)
                case .failure: unread.insert(id)
                }
                next()
            }
        }
        self.init(playlist, grids: grids, cues: addsCues ? cues : nil, unread: unread, preferTags: preferTags)
    }

    init(_ playlist: Playlist, grids: [Track.ID: BeatGrid], cues: [Track.ID: MixPoints]? = nil, unread: Set<Track.ID> = [], preferTags: Bool) {
        // A song can be in the playlist more than once.
        var seen: Set<Track.ID> = []
        let songs = playlist.songs.filter { seen.insert($0.id).inserted }
        drifting = songs.filter { grids[$0.id] != nil }
        self.unread = songs.filter { unread.contains($0.id) }
        self.songs = songs
        cued = cues?.count
        driftingName = drifting.isEmpty ? nil : "\(playlist.name) (drifting tempo)"
        xml = Self.write(playlist, songs, grids, cues ?? [:], driftingName, drifting, preferTags)
    }

    /// In rekordbox's time. Nil where its own grid will do.
    private static func grid(_ song: Track) async throws -> BeatGrid? {
        guard let bpm = song.correctedBPM ?? song.detectedBPM ?? song.taggedBPM, let offset = try offset(song.url),
              var grid = try await BeatGrid.find(in: song.url, bpm: bpm) else { return nil }
        for i in grid.bars.indices { grid.bars[i].start += offset }
        return grid
    }

    private static func cues(_ song: Track) async throws -> MixPoints? {
        guard let offset = try offset(song.url), let points = try await MixPoints.find(for: song) else { return nil }
        return MixPoints(mixIn: points.mixIn + offset, mixOut: points.mixOut + offset)
    }

    /// How much later things are in rekordbox than when decoded here, in seconds. It keeps the silence that encoding and
    /// decoding MP3s puts at their start, and for LAME's files the frame that describes the others. Nil if that isn't known.
    static func offset(_ url: URL) throws -> Double? {
        guard let mp3 = try MP3Walk(ByteReader(url)) else {
            return ["flac", "wav", "aif", "aiff"].contains(url.pathExtension.lowercased()) ? 0 : nil
        }
        let decoder = 529, header = mp3.encoder?.name.hasPrefix("LAME") == true ? mp3.first.samples : 0
        return Double(decoder + (mp3.encoder?.delay ?? mp3.notedDelay ?? 0) + header) / Double(mp3.first.sampleRate)
    }

    private static func write(_ playlist: Playlist, _ songs: [Track], _ grids: [Track.ID: BeatGrid], _ cues: [Track.ID: MixPoints], _ driftingName: String?, _ drifting: [Track], _ preferTags: Bool) -> Data {
        let ids = Dictionary(uniqueKeysWithValues: songs.enumerated().map { ($1.id, $0 + 1) })
        func element(_ name: String, _ attributes: [(String, String?)]) -> String {
            "<\(name)" + attributes.compactMap { key, value in value.map { " \(key)=\"\(escaped($0))\"" } }.joined()
        }
        func number(_ value: Double, _ digits: Int) -> String { String(format: "%.\(digits)f", locale: Locale(identifier: "en_US_POSIX"), value) }
        func list(_ name: String, _ songs: [Track]) -> String {
            "      " + element("NODE", [("Name", name), ("Type", "1"), ("KeyType", "0"), ("Entries", String(songs.count))]) + ">\n"
                + songs.map { "        <TRACK Key=\"\(ids[$0.id]!)\"/>\n" }.joined() + "      </NODE>\n"
        }
        var text = "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<DJ_PLAYLISTS Version=\"1.0.0\">\n"
            + "  <PRODUCT Name=\"VibeCheck\" Version=\"1.0\" Company=\"\"/>\n  <COLLECTION Entries=\"\(songs.count)\">\n"
        for song in songs {
            let grid = grids[song.id]
            text += "    " + element("TRACK", [
                ("TrackID", String(ids[song.id]!)), ("Name", song.title), ("Artist", song.artist), ("Album", song.album), ("Genre", song.genre),
                ("Kind", song.url.pathExtension.isEmpty ? nil : song.url.pathExtension.uppercased() + " File"), ("Size", String(song.fileSize)),
                ("TotalTime", String(Int(song.duration))), ("TrackNumber", song.trackNumber.map(String.init)), ("Year", song.year.map(String.init)),
                ("AverageBpm", (grid?.bpm ?? song.bpm(preferTags: preferTags)?.value).map { number($0, 2) }),
                ("BitRate", song.format.map { String($0.kbps) }), ("SampleRate", song.format.map { String($0.sampleRate) }),
                ("Location", location(song.path)), ("Tonality", song.key(preferTags: preferTags)?.value.short),
            ])
            let points = cues[song.id].map { [("Mix in", $0.mixIn), ("Mix out", $0.mixOut)] } ?? []
            if grid == nil, points.isEmpty { text += "/>\n"; continue }
            text += ">\n" + (grid?.bars ?? []).map { bar in
                "      <TEMPO Inizio=\"\(number(bar.start, 3))\" Bpm=\"\(number(bar.bpm, 2))\" Metro=\"4/4\" Battito=\"1\"/>\n"
            }.joined() + points.map { name, start in
                // A memory cue, which leaves the eight hot cues free.
                "      <POSITION_MARK Name=\"\(name)\" Type=\"0\" Start=\"\(number(start, 3))\" Num=\"-1\"/>\n"
            }.joined() + "    </TRACK>\n"
        }
        text += "  </COLLECTION>\n  <PLAYLISTS>\n    <NODE Type=\"0\" Name=\"ROOT\" Count=\"\(driftingName == nil ? 1 : 2)\">\n" + list(playlist.name, playlist.songs)
        if let driftingName { text += list(driftingName, drifting) }
        return Data((text + "    </NODE>\n  </PLAYLISTS>\n</DJ_PLAYLISTS>\n").utf8)
    }

    /// As a URL, in which all but plain letters, numbers and a few signs are spelled out.
    static func location(_ path: String) -> String {
        let plain = Set("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~/".utf8)
        return "file://localhost" + path.utf8.map { plain.contains($0) ? String(UnicodeScalar($0)) : String(format: "%%%02X", $0) }.joined()
    }

    private static func escaped(_ text: String) -> String {
        // Anything else below a space isn't allowed in XML, however it's written.
        String(String.UnicodeScalarView(text.unicodeScalars.map { $0.value < 32 ? " " : $0 }))
            .replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
    }
}
