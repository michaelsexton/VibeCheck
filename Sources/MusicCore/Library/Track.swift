import Foundation

public struct Track: Identifiable, Codable, Hashable, Sendable {
    public var path: String
    public var fileSize: Int64
    public var modified: Date

    public var title: String
    public var artist: String
    public var albumArtist: String?
    public var album: String?
    public var genre: String?
    public var year: Int?
    public var trackNumber: Int?
    public var duration: Double
    public var artistMBID: String?

    public var taggedBPM: Double?
    public var taggedKey: MusicalKey?

    public var detectedBPM: Double?
    public var bpmConfidence: Double?
    public var detectedKey: MusicalKey?
    public var keyConfidence: Double?
    public var secondKey: SecondKey?
    /// What the song starts and ends with, where its tempo or key changes on the way.
    public var opening: SongEdge?, ending: SongEdge?
    /// The analyzer version that last processed this file, 0 if the file has changed since, or nil if still pending.
    public var analysisVersion: Int?
    public var analysisError: String?

    /// The listener version that last processed this file, 0 if the file has changed since, or nil
    /// if it was never heard. What was heard is stored separately; see `VibeVectors`.
    public var vibeVersion: Int?

    /// Clearly heard in the song. Nil if it hasn't been listened to or couldn't be.
    public var instruments: [Instrument]?
    /// The finder version that last processed this file, 0 if the file has changed since, or nil if still pending.
    public var instrumentsVersion: Int?

    /// How it begins. Nil if that isn't known or couldn't be told.
    public var intro: SongIntro?
    /// The finder version that last processed this file, 0 if the file has changed since, or nil if still pending.
    public var introVersion: Int?

    /// What the song sounds like, best first. Its genre tag usually goes before this; see `goesBySound`.
    public var styles: [StyleGuess]?
    /// The listener version that last guessed this file's genre, 0 if the file has changed since, or nil if none has.
    public var genreVersion: Int?

    /// How the sound is stored, and what is wrong with it. Nil until the file has been inspected, or if nothing is.
    public var format: AudioFormat?
    public var damage: Damage?
    /// The inspector version that last read this file, or nil if none has since it last changed.
    public var inspectionVersion: Int?

    /// Plays in this app. Nil means never.
    public var playCount: Int?
    public var lastPlayed: Date?

    /// The user's own correction, which always wins.
    public var correctedBPM: Double?
    /// Where the user wants to mix it in and out, which also always wins.
    public var adjustedMix: MixPoints?

    init(path: String, fileSize: Int64, modified: Date, title: String, artist: String, albumArtist: String? = nil,
         album: String? = nil, genre: String? = nil, year: Int? = nil, trackNumber: Int? = nil, duration: Double,
         artistMBID: String? = nil, taggedBPM: Double? = nil, taggedKey: MusicalKey? = nil) {
        self.path = path
        self.fileSize = fileSize
        self.modified = modified
        self.title = title
        self.artist = artist
        self.albumArtist = albumArtist
        self.album = album
        self.genre = genre
        self.year = year
        self.trackNumber = trackNumber
        self.duration = duration
        self.artistMBID = artistMBID
        self.taggedBPM = taggedBPM
        self.taggedKey = taggedKey
    }

    public var id: String { path }
    public var url: URL { URL(fileURLWithPath: path) }
    public var needsAnalysis: Bool { analysisVersion != AudioAnalyzer.version }
    public var needsVibe: Bool { vibeVersion != VibeListener.version }
    public var needsInstruments: Bool { instrumentsVersion != InstrumentFinder.version }
    /// Only songs that could be in a set do.
    public var needsIntro: Bool { introVersion != IntroFinder.version && IntroFinder.lengths.contains(duration) }

    /// Takes over what the user did to an earlier version of the same file.
    public mutating func keepHistory(from old: Track) {
        correctedBPM = old.correctedBPM
        adjustedMix = old.adjustedMix
        playCount = old.playCount
        lastPlayed = old.lastPlayed
        // Most changes are to tags, so what was detected still stands until the song is done again.
        detectedBPM = old.detectedBPM
        bpmConfidence = old.bpmConfidence
        detectedKey = old.detectedKey
        keyConfidence = old.keyConfidence
        secondKey = old.secondKey
        opening = old.opening
        ending = old.ending
        analysisVersion = old.analysisVersion.map { _ in 0 }
        vibeVersion = old.vibeVersion.map { _ in 0 }
        instruments = old.instruments
        instrumentsVersion = old.instrumentsVersion.map { _ in 0 }
        intro = old.intro
        introVersion = old.introVersion.map { _ in 0 }
        styles = old.styles
        genreVersion = old.genreVersion.map { _ in 0 }
    }

    /// The artist this track is filed under: album artist where useful, without featured guests.
    public var primaryArtist: String {
        if let albumArtist, !albumArtist.isEmpty,
           ArtistName.normalize(albumArtist) != ArtistName.normalize("Various Artists") {
            return ArtistName.withoutGuests(albumArtist)
        }
        return ArtistName.withoutGuests(artist)
    }

    public enum Source: Sendable { case corrected, tag, detected }

    public func bpm(preferTags: Bool) -> (value: Double, source: Source)? {
        if let correctedBPM { return (correctedBPM, .corrected) }
        if preferTags, let taggedBPM { return (taggedBPM, .tag) }
        if let detectedBPM { return (detectedBPM, .detected) }
        return taggedBPM.map { ($0, .tag) }
    }

    public func key(preferTags: Bool) -> (value: MusicalKey, source: Source)? {
        if preferTags, let taggedKey { return (taggedKey, .tag) }
        if let detectedKey { return (detectedKey, .detected) }
        return taggedKey.map { ($0, .tag) }
    }

    /// The BPM and key at the start or end of the song.
    public func mixing(at edge: SongEdge?, preferTags: Bool) -> (bpm: Double, key: MusicalKey)? {
        guard let bpm = bpm(preferTags: preferTags)?.value, let key = key(preferTags: preferTags)?.value else { return nil }
        guard let edge else { return (bpm, key) }
        // Counted in half or double time if the song is.
        let own = edge.bpm.map { $0 * pow(2, log2(bpm / $0).rounded()) } ?? bpm
        // Too small a difference to be told apart from how exactly the BPM is known.
        return (abs(own / bpm - 1) < 0.01 ? bpm : own, edge.key ?? key)
    }

    public mutating func apply(_ result: Result<AudioAnalysis, any Error>) {
        analysisVersion = AudioAnalyzer.version
        switch result {
        case .success(let analysis):
            detectedBPM = analysis.bpm
            bpmConfidence = analysis.bpmConfidence
            detectedKey = analysis.key
            keyConfidence = analysis.keyConfidence
            secondKey = analysis.secondKey
            opening = analysis.opening
            ending = analysis.ending
            analysisError = nil
        case .failure(let error):
            analysisError = error.localizedDescription
        }
    }
}

public enum ArtistName {
    /// A comparison key that ignores case, accents, punctuation and a leading "The".
    public static func normalize(_ name: String) -> String {
        let folded = name.folding(options: [.diacriticInsensitive, .caseInsensitive, .widthInsensitive], locale: nil)
            .replacingOccurrences(of: "&", with: "and")
        let base = folded.hasPrefix("the ") ? String(folded.dropFirst(4)) : folded
        let key = String(base.unicodeScalars.filter(CharacterSet.alphanumerics.contains))
        return key.isEmpty ? folded.trimmingCharacters(in: .whitespaces) : key
    }

    public static func withoutGuests(_ name: String) -> String {
        guard let range = name.range(of: #"\s+[\(\[]?(feat\.?|ft\.?|featuring)\s"#,
                                     options: [.regularExpression, .caseInsensitive]),
              range.lowerBound > name.startIndex else { return name }
        return String(name[..<range.lowerBound])
    }
}
