import Foundation

/// How good a file's sound can be, going by its format.
public enum Quality: Sendable { case low, high, lossless }

extension AudioFormat {
    /// Compressed files with fewer thousands of bits a second than this count as low bitrate.
    public static let lowBelow = 192

    public var quality: Quality { isLossless ? .lossless : kbps < Self.lowBelow ? .low : .high }

    /// Such as "FLAC", "320 kbps MP3" or "245 kbps VBR MP3".
    public var label: String {
        let name = switch codec {
        case .mp3: "MP3"
        case .aac: "AAC"
        case .alac: "ALAC"
        case .flac: "FLAC"
        case .pcm: "PCM"
        case .other: "audio"
        }
        return isLossless || kbps == 0 ? name : "\(kbps) kbps \(isVariable ? "VBR " : "")\(name)"
    }
}

extension Damage {
    /// A sentence for the user.
    public var explanation: String {
        let amount = seconds.map { seconds in
            seconds < 90 ? "\(max(1, Int(seconds.rounded()))) second\(seconds < 1.5 ? "" : "s")" : "\(Int((seconds / 60).rounded())) minutes"
        }
        return switch kind {
        case .unplayable: "Nothing in this file can be played."
        case .cutShort: "The file ends \(amount ?? "a while") before it should."
        case .broken: amount.map { "About \($0) damaged or missing." } ?? "Parts are damaged or missing."
        case .undecodable: "This file couldn’t be decoded to find its BPM and key, so it may be damaged."
        }
    }

    /// Worst first.
    var severity: Double {
        switch kind {
        case .unplayable: .infinity
        case .undecodable: 0
        default: seconds ?? 0
        }
    }
}

extension Track {
    public var needsInspection: Bool { inspectionVersion != FileInspector.version }

    public mutating func apply(_ report: FileInspector.Report) {
        format = report.format
        damage = report.damage
        inspectionVersion = FileInspector.version
    }

    /// What's wrong with the file, from reading it through or from failing to analyze it.
    public var problem: Damage? {
        if let damage { return damage }
        guard !needsInspection, let analysisError, duration > 20 || duration == 0 else { return nil }
        // Some files whose parts all seem to be there still stop the decoder. Silent ones are fine.
        return analysisError == AnalysisError.silent.errorDescription ? nil : Damage(kind: .undecodable)
    }

    /// Tags that are missing, in words.
    public var missingTags: [String] {
        [(artist == TagReader.unknownArtist, "artist"), (album?.isEmpty != false, "album"), (genre?.isEmpty != false, "genre"), (year == nil, "year")]
            .filter(\.0).map(\.1)
    }
}

/// What could be better about the files in a library. It only reports; nothing is changed.
public struct HealthReport: Sendable {
    public enum Group: String, CaseIterable, Sendable { case damaged, duplicates, missingTags, misfitGenre, low, high, lossless }

    /// Damaged songs are listed worst first, copies of a song after each other with the best first, and the rest by path.
    public private(set) var songs: [Group: [Track.ID]] = [:]
    /// The other copies of each song that has any.
    public private(set) var copies: [Track.ID: [Track.ID]] = [:]
    public private(set) var inspected = 0

    public init() {}

    /// `bySong` is as in `LibraryGroups`.
    public init(_ tracks: [Track.ID: Track], bySong: [String: [Track.ID]]) {
        var damaged: [(id: Track.ID, severity: Double)] = []
        for track in tracks.values {
            if !track.needsInspection { inspected += 1 }
            if let problem = track.problem { damaged.append((track.id, problem.severity)) }
            if !track.missingTags.isEmpty { songs[.missingTags, default: []].append(track.id) }
            if track.goesBySound, !track.hasVagueGenre { songs[.misfitGenre, default: []].append(track.id) }
            switch track.format?.quality {
            case .low: songs[.low, default: []].append(track.id)
            case .high: songs[.high, default: []].append(track.id)
            case .lossless: songs[.lossless, default: []].append(track.id)
            case nil: break
            }
        }
        for group in songs.keys { songs[group]!.sort() }
        songs[.damaged] = damaged.sorted { ($1.severity, $0.id) < ($0.severity, $1.id) }.map(\.id)

        var duplicates: [[Track.ID]] = []
        for ids in bySong.values where ids.count > 1 {
            for copies in Self.sameRecording(ids.compactMap { tracks[$0] }) { duplicates.append(copies.map(\.id)) }
        }
        duplicates.sort { $0[0] < $1[0] }
        songs[.duplicates] = duplicates.flatMap { $0 }
        for group in duplicates {
            for id in group { copies[id] = group.filter { $0 != id } }
        }
    }

    /// Songs with one name are only copies if they're equally long, as others are different versions.
    static func sameRecording(_ songs: [Track]) -> [[Track]] {
        // Gaps between songs are often files of their own, all called "[silence]".
        let songs = songs.filter { $0.duration >= 20 && !$0.title.hasPrefix("[") }.sorted { ($0.duration, $0.path) < ($1.duration, $1.path) }
        var groups: [[Track]] = []
        for song in songs {
            if let last = groups.last?.last, song.duration - last.duration <= 2 { groups[groups.count - 1].append(song) } else { groups.append([song]) }
        }
        func rank(_ song: Track) -> Int { (song.problem == nil ? 1_000_000 : 0) + (song.format.map { ($0.isLossless ? 100_000 : 0) + $0.kbps } ?? 0) }
        return groups.filter { $0.count > 1 }.map { $0.sorted { (rank($1), $0.path) < (rank($0), $1.path) } }
    }
}
