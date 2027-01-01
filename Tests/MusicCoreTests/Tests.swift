import AVFoundation
import CoreGraphics
import Foundation
import SoundAnalysis
import Testing
@testable import MusicCore

/// Kick on each beat plus sustained triads with overtones, as instruments have, at 22,050 Hz.
func song(bpm: Double, chords: [[Int]], seconds: Double = 40) -> [Float] {
    let rate = 22050.0, beat = rate * 60 / bpm
    return (0..<Int(rate * seconds)).map { i in
        let t = Double(i) / rate, sinceBeat = Double(i).truncatingRemainder(dividingBy: beat) / rate
        let kick = sin(2 * .pi * 55 * sinceBeat) * exp(-sinceBeat * 25)
        let chord = chords[Int(Double(i) / (beat * 4)) % chords.count]
        let tones = chord.reduce(0.0) { sum, pitch in
            let phase = 2 * .pi * 440 * pow(2, Double(pitch - 69) / 12) * t
            return sum + sin(phase) + sin(2 * phase) / 2 + sin(3 * phase) / 3 + sin(4 * phase) / 4
        }
        return Float(kick + 0.15 * tones)
    }
}

@Test(arguments: [84.0, 98.0, 123.0, 128.0, 140.0])
func detectsTempo(bpm: Double) throws {
    let result = try AudioAnalyzer.analyze(samples: song(bpm: bpm, chords: [[60, 64, 67]]))
    #expect(abs((result.bpm ?? 0) - bpm) < 0.5)
}

/// Two even hits a beat also line up with every third of them, which is two thirds of the tempo.
@Test func isNotFooledByTwoThirdsOfTheTempo() throws {
    srand48(1)
    let rate = AudioAnalyzer.sampleRate, half = rate * 30 / 156
    var samples = [Float](repeating: 0, count: Int(rate * 40))
    for hit in 0..<Int(Double(samples.count) / half) {
        for i in 0..<1500 where Int(Double(hit) * half) + i < samples.count {
            samples[Int(Double(hit) * half) + i] = Float(drand48() * 2 - 1) * exp(-Float(i) / 300) * (hit % 2 == 0 ? 0.8 : 0.15)
        }
    }
    let bpm = try #require(try AudioAnalyzer.analyze(samples: samples).bpm)
    #expect(abs(bpm - 156) < 0.5)
}

@Test func detectsKey() throws {
    // I–IV–V in D major, and i–iv–v in A minor.
    let major = try AudioAnalyzer.analyze(samples: song(bpm: 120, chords: [[62, 66, 69], [67, 71, 74], [69, 73, 76], [62, 66, 69]]))
    #expect(major.key?.name == "D major")
    let minor = try AudioAnalyzer.analyze(samples: song(bpm: 120, chords: [[57, 60, 64], [62, 65, 69], [64, 67, 71], [57, 60, 64]]))
    #expect(minor.key?.name == "A minor")
    for found in [major, minor] {
        let second = try #require(found.secondKey)
        #expect(second.key != found.key && second.chance > 0 && second.chance <= 0.5)
    }
    // Of three that are possible, the chance is out of the first two.
    var scores = [Double](repeating: -20, count: 24)
    (scores[23], scores[16], scores[0]) = (log(0.45), log(0.30), log(0.25))
    let close = KeyDetector.result(scores)
    #expect(close.key.name == "B minor" && close.second.key.name == "E minor" && abs(close.second.chance - 0.4) < 1e-6 && abs(close.confidence - 0.45) < 1e-6)
}

@Test func findsWhereTempoAndKeyChange() throws {
    let slow = song(bpm: 120, chords: [[57, 60, 64], [62, 65, 69], [64, 67, 71], [57, 60, 64]], seconds: 48)
    let fast = song(bpm: 132, chords: [[62, 66, 69], [67, 71, 74], [69, 73, 76], [62, 66, 69]], seconds: 48)
    let both = try SectionFinder.find(in: slow + fast)
    #expect(both.tempos.map { $0.bpm.rounded() } == [120, 132])
    try #require(both.keys.map(\.key.name) == ["A minor", "D major"])
    // Changes can only be placed to within half of what is judged at a time.
    #expect(abs(both.tempos[1].start - 48) < SectionFinder.window / 2 && abs(both.keys[1].start - 48) < SectionFinder.window / 2)
    #expect(abs(both.duration - 96) < 0.1 && both.waveform.count == 300)
    #expect(both.counted(like: 61).tempos.map { $0.bpm.rounded() } == [60, 66] && both.counted(like: nil) == both)
    // Counted by a dotted rhythm instead of the beat, and a tempo that has nothing to do with it.
    var longer = both
    longer.tempos[1].start = 60
    #expect(longer.main?.bpm.rounded() == 120)
    #expect(longer.counted(like: 90).tempos.map { $0.bpm.rounded() } == [90, 99] && longer.counted(like: 160).tempos.map { $0.bpm.rounded() } == [160, 176])
    #expect(longer.counted(like: 101).tempos.map { $0.bpm.rounded() } == [120, 132])
    // Judging the song in parts settles its tempo, unless that is the one that took a dotted rhythm for the beat.
    let slowly = try #require(AudioAnalyzer.leveled(slow))
    let settled = [nil, 120, 240, 160, 80, 90, 180].map { TempoDetector.detect(slowly, sampleRate: 22050, sections: $0)?.bpm.rounded() }
    #expect(settled[..<5] == [120, 120, 120, 120, 120] && settled[5...].allSatisfy { $0 == 90 || $0 == 180 })

    #expect(try JSONDecoder().decode(SongSections.self, from: JSONEncoder().encode(both)) == both)
    let analysis = try AudioAnalyzer.analyze(samples: slow + fast)
    #expect(analysis.opening == both.opening && analysis.ending == both.ending)
    #expect(both.opening?.key?.name == "A minor" && both.ending?.key?.name == "D major")
    #expect(both.opening?.second == both.keys[0].second && both.ending?.second != nil && both.ending?.second?.key != both.ending?.key)
    #expect(both.opening?.bpm?.rounded() == 120 && both.ending?.bpm?.rounded() == 132)
    let steady = try SectionFinder.find(in: slow)
    #expect(steady.opening == nil && steady.ending == nil)
    #expect(steady.counted(like: 90).tempos.map(\.bpm) == [90] && steady.counted(like: 121.3).tempos.map(\.bpm) == [121.3])
    #expect(steady.tempos.count == 1 && steady.keys.count == 1 && !steady.tempos[0].wanders)
    let silence = try SectionFinder.find(in: [Float](repeating: 0, count: 22050 * 60))
    #expect(silence.tempos.isEmpty && silence.keys.isEmpty && silence.waveform.allSatisfy { $0 == 0 })
}

@Test func findsWhereADriftingSongStartsAndEnds() throws {
    let steady = song(bpm: 124, chords: [[57, 60, 64], [62, 65, 69], [64, 67, 71], [57, 60, 64]], seconds: 160)
    /// Plays it faster or slower as it goes on.
    func drifting(_ speed: (Double) -> Double) -> [Float] {
        var result: [Float] = [], at = 0.0
        while Int(at) + 1 < steady.count {
            let part = Float(at - at.rounded(.down))
            result.append(steady[Int(at)] * (1 - part) + steady[Int(at) + 1] * part)
            at += speed(Double(result.count) / 22050)
        }
        return result
    }
    // 120 BPM for 30 seconds, then slowly up to 126 a minute later, where it stays.
    let rising = try SectionFinder.find(in: drifting { 120 / 124 * (1 + 0.05 * min(1, max(0, ($0 - 30) / 60))) })
    try #require(rising.tempos.count == 1)
    let main = rising.tempos[0].bpm, opening = try #require(rising.opening?.bpm)
    #expect(abs(opening - 120) < 1 && main > 122 && rising.opening?.key == nil)
    #expect(abs((rising.ending?.bpm ?? main) - 126) < 1.3)
    // Counted in half time, its start is too.
    #expect(abs((rising.counted(like: main / 2).opening?.bpm ?? 0) - opening / 2) < 0.2)
    #expect(try JSONDecoder().decode(SongSections.self, from: JSONEncoder().encode(rising)) == rising)
    // A song that only wavers by less than can be told apart doesn't have a tempo of its own at either end.
    let wavering = try SectionFinder.find(in: drifting { 1 + 0.004 * sin($0 / 8) })
    #expect(wavering.opening == nil && wavering.ending == nil)
}

/// A drum loop at a tempo that changes with time, with the chord changing on the first beat of each bar.
private func played(seconds: Double, _ bpm: (Double) -> Double) -> (samples: [Float], beats: [Double]) {
    let rate = 22050.0
    var samples = [Float](repeating: 0, count: Int(seconds * rate)), beats: [Double] = [], time = 0.3
    srand48(3)
    while time < seconds - 1 {
        let length = 60 / bpm(time), chord = [[57, 60, 64], [62, 65, 69], [64, 67, 71], [55, 59, 62]][beats.count / 4 % 4]
        for i in 0..<Int(length * rate) {
            let t = Double(i) / rate, half = t - length / 2
            var value = sin(2 * .pi * 55 * t) * exp(-t * 20) + (drand48() - 0.5) * exp(-t * 90)
            if half > 0 { value += (drand48() - 0.5) * 0.3 * exp(-half * 120) }
            for pitch in chord { value += 0.06 * sin(2 * .pi * 440 * pow(2, Double(pitch - 69) / 12) * (time + t)) }
            samples[Int(time * rate) + i] = Float(value)
        }
        beats.append(time)
        time += length
    }
    return (samples, beats)
}

@Test func followsTheBeatsOfADriftingSong() throws {
    // From 122 up to 127 BPM on the way, like a band that speeds up.
    let (samples, beats) = played(seconds: 100) { 122 + 5 * min(1, max(0, ($0 - 30) / 30)) }
    let leveled = try #require(AudioAnalyzer.leveled(samples)), found = try #require(Beats(leveled, bpm: 126))
    #expect(found.drift > BeatGrid.tolerance && found.clarity > BeatGrid.clarity && found.evenness < BeatGrid.evenness)
    let grid = try #require(found.grid(leveled))
    for bar in grid.bars {
        let nearest = try #require(beats.indices.min { abs(beats[$0] - bar.start) < abs(beats[$1] - bar.start) })
        #expect(abs(beats[nearest] - bar.start) < 0.015 && nearest % 4 == 0)
    }
    #expect(grid.bars.count >= beats.count / 4 - 2 && abs(grid.bars[3].bpm - 122) < 0.7 && abs(grid.bars[grid.bars.count - 4].bpm - 127) < 0.7)

    // Where an even grid fits, there is nothing to follow.
    let steady = try #require(AudioAnalyzer.leveled(played(seconds: 100) { _ in 124 }.samples)), even = try #require(Beats(steady, bpm: 124))
    #expect(even.drift < BeatGrid.tolerance && even.evenness > 0.9)
}

@Test func silenceAndShortClipsAreHandled() throws {
    #expect(try AudioAnalyzer.analyze(samples: .init(repeating: 0, count: 22050 * 10)).bpm == nil)
    #expect(throws: AnalysisError.self) { try AudioAnalyzer.analyze(samples: .init(repeating: 0, count: 100)) }
}

@Test func keyNotation() {
    #expect(MusicalKey(parsing: "Am")?.camelot == "8A")
    #expect(MusicalKey(parsing: "C")?.camelot == "8B")
    #expect(MusicalKey(parsing: "G major")?.camelot == "9B")
    #expect(MusicalKey(parsing: "F#m") == MusicalKey(parsing: "11A"))
    #expect(MusicalKey(parsing: "Dbmin") == MusicalKey(parsing: "C♯ minor"))
    #expect(MusicalKey(parsing: "Cb")?.name == "B major")
    for bad in ["", "H", "13A", "8C", "Unknown", "All"] { #expect(MusicalKey(parsing: bad) == nil) }
    #expect(Set((0..<24).map { MusicalKey(rawValue: $0)!.camelot }).count == 24)
}

@Test func artistNames() {
    #expect(ArtistName.normalize("The Beatles") == ArtistName.normalize("beatles"))
    #expect(ArtistName.normalize("Sigur Rós") == "sigurros")
    #expect(ArtistName.normalize("Simon & Garfunkel") == ArtistName.normalize("Simon and Garfunkel"))
    #expect(!ArtistName.normalize("!!!").isEmpty)
    #expect(ArtistName.withoutGuests("Kaytranada (feat. Syd)") == "Kaytranada")
    #expect(ArtistName.withoutGuests("Little Feat") == "Little Feat")
}

@Test func mergeRewardsAgreement() {
    func artist(_ name: String, _ source: SimilaritySource) -> SimilarArtist { .init(name: name, sources: [source]) }
    let merged = SimilarityFinder.merge([
        [artist("Solo Pick", .deezer), artist("The Shared", .deezer), artist("Me", .deezer)],
        [artist("Other", .lastFM), artist("shared", .lastFM)],
    ], excluding: "Me")
    #expect(merged.first?.name == "The Shared")
    #expect(merged.first?.sources == [.deezer, .lastFM])
    #expect(merged.count == 3)
}

@Test func signingAndEncoding() {
    // MD5 of "api_keyKmethodauth.getSessiontokenTS".
    let signature = LastFM.signature(["token": "T", "method": "auth.getSession", "api_key": "K"], secret: "S")
    #expect(signature == "a9b7c596842f7f7bf14e3f42ba211de8")
    // RFC 7636 appendix B.
    #expect(MusicBrainz.challenge(for: "dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk") == "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM")
    #expect(URL.formEncode(["a": "Florence + the Machine & co"]) == "a=Florence%20%2B%20the%20Machine%20%26%20co")
}

@Test func flacComments() {
    func field(_ s: String) -> [UInt8] { withUnsafeBytes(of: UInt32(s.utf8.count).littleEndian, Array.init) + Array(s.utf8) }
    let block = field("vendor") + [3, 0, 0, 0] + field("title=Sóng") + field("BPM=128") + field("INITIALKEY=8A")
    let tags = Tags(vorbis: FLACComments.parse(block))
    #expect(tags.title == "Sóng" && tags.bpm == 128 && tags.key?.name == "A minor")
    _ = FLACComments.parse([255, 255, 255, 127, 1]) // corrupt lengths must not crash
}

@Test func scanAndStore() async throws {
    let root = FileManager.default.temporaryDirectory.appending(path: "ml-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: root) }
    let music = root.appending(path: "music/sub")
    try FileManager.default.createDirectory(at: music, withIntermediateDirectories: true)
    try Data([1]).write(to: music.appending(path: "Air - La Femme.mp3"))
    try Data([1]).write(to: music.appending(path: "cover.jpg"))
    let folder = FolderScanner.canonicalPath(root.appending(path: "music"))

    // Overlapping folders list each file once; an absent folder never confirms deletions.
    let listing = FolderScanner.list(folders: [folder, folder + "/sub", "/Volumes/Absent"])
    #expect(listing.files.count == 1)
    #expect(!listing.confirmsMissing("/Volumes/Absent/a.mp3"))
    #expect(listing.confirmsMissing(folder + "/gone.mp3"))

    var track = await TagReader.read(try #require(listing.files.first))
    #expect(track.artist == "Air" && track.title == "La Femme" && track.needsAnalysis)
    track.apply(.success(AudioAnalysis(bpm: 90, bpmConfidence: 1, key: MusicalKey(rawValue: 21), keyConfidence: 1)))
    track.vibeVersion = VibeListener.version
    track.taggedBPM = 180
    #expect(track.bpm(preferTags: true)?.value == 180 && track.bpm(preferTags: false)?.value == 90)

    let store = try LibraryStore(url: root.appending(path: "db/library.sqlite"))
    try await store.addFolder(folder)
    // Vectors that used to be inside a song's row are moved out, once, and nothing else is lost.
    var row = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(track)) as? [String: Any])
    let old: [Float] = [0.6, -0.8]
    row["vibeData"] = old.withUnsafeBytes { Data($0) }.base64EncodedString()
    try await store.saveRow(path: track.path, JSONSerialization.data(withJSONObject: row))
    #expect(try await store.tracks() == [track])
    #expect(try await store.vectors().ids == [track.path])
    var unheard = track
    unheard.path += "2"
    unheard.vibeVersion = nil
    try await store.save([track, unheard], vectors: [track.path: [0, 1]])
    #expect(VibeIndex(try await store.vectors()).contains(track.path))
    #expect(try await store.vectors().ids == [track.path])
    #expect(try await store.vectors(version: -1).ids.isEmpty)
    try await store.deleteTracks([unheard.path])
    #expect(try await store.tracks() == [track])
    #expect(try await store.folders() == [folder])
    var vibe = CustomVibe(name: "Night", examples: [track.path])
    try await store.save(vibe)
    vibe.name = "Late night"
    try await store.save(vibe)
    #expect(try await store.vibes() == [vibe])
    try await store.deleteVibe(vibe.id)
    let wantedSong = Wanted(.song(SimilarSong(title: "Roads", artist: "Portishead", sources: [.deezer])), added: Date(timeIntervalSince1970: 1))
    var wantedArtist = Wanted(.artist(SimilarArtist(name: "Portishead", sources: [.listenBrainz])), added: Date(timeIntervalSince1970: 2))
    try await store.save(wantedSong)
    try await store.save(wantedArtist)
    wantedArtist.imageURL = URL(string: "https://example.com/a.jpg")
    try await store.save(wantedArtist)
    #expect(try await store.wanted() == [wantedArtist, wantedSong])
    // The same song suggested by another service is the same wish.
    #expect(Wanted.Item.song(SimilarSong(title: "Roads", artist: "Portishead", sources: [.lastFM])).id == wantedSong.id)
    try await store.deleteWanted(wantedArtist.id)
    #expect(try await store.wanted() == [wantedSong])
    #expect(try await store.vibes().isEmpty)
    try await store.deleteTracks([track.path])
    #expect(try await store.tracks().isEmpty)
    #expect(try await store.vectors().ids.isEmpty)
    try await store.cache(["a": 1], key: "k")
    #expect(try await store.cached([String: Int].self, key: "k", maxAge: 60) == ["a": 1])
    #expect(try await store.cached([String: Int].self, key: "k", maxAge: -60) == nil)
}

@Test func signInCallback() async throws {
    let result = try await LoopbackServer.waitForCallback(path: "/cb", timeout: .seconds(10)) {
        Task {
            _ = try await URLSession.shared.data(from: URL(string: LoopbackServer.baseURL + "/favicon.ico")!)
            _ = try await URLSession.shared.data(from: URL(string: LoopbackServer.baseURL + "/cb?token=a%2Bb")!)
        }
    }
    #expect(result == ["token": "a+b"])
}

private func track(_ path: String, bpm: Double?, key: String?) -> Track {
    var track = Track(path: path, fileSize: 0, modified: .distantPast, title: path, artist: "A", duration: 1)
    track.detectedBPM = bpm
    track.detectedKey = key.flatMap(MusicalKey.init(parsing:))
    return track
}

@Test func mixMatching() {
    let song = track("song", bpm: 100, key: "8A")
    let others = [
        song, track("same", bpm: 100, key: "8A"), track("edge", bpm: 106, key: "8A"), track("low", bpm: 94, key: "8B"),
        track("up", bpm: 101, key: "9A"), track("down", bpm: 99, key: "7A"),
        track("too fast", bpm: 106.1, key: "8A"), track("clash", bpm: 100, key: "3A"), track("diagonal", bpm: 100, key: "9B"),
        track("double", bpm: 200, key: "8A"), track("no key", bpm: 100, key: nil), track("no bpm", bpm: nil, key: "8A"),
    ]
    let matches = MixMatch.find(for: song, in: others, preferTags: true, includeHalfAndDouble: false)
    #expect(matches.first?.id == "same")
    #expect(Set(matches.map(\.id)) == ["same", "edge", "low", "up", "down"])
    #expect(MixMatch.find(for: song, in: others, preferTags: true, includeHalfAndDouble: true).contains { $0.id == "double" && $0.isHalfOrDouble })

    // The end of this song is matched with the start of the others.
    func key(_ name: String) -> MusicalKey? { MusicalKey(parsing: name) }
    var changing = song, slowStart = track("slow start", bpm: 125, key: "8A"), otherKey = track("other key", bpm: 120, key: "3A")
    changing.ending = SongEdge(bpm: 120, key: key("5A"))
    slowStart.opening = SongEdge(bpm: 100, key: nil)
    otherKey.opening = SongEdge(bpm: nil, key: key("5A"))
    let after = MixMatch.find(for: changing, in: others + [slowStart, otherKey], preferTags: true, includeHalfAndDouble: false)
    #expect(after.map(\.id) == ["other key"] && after[0].startKey == key("5A") && after[0].startBPM == nil && after[0].tempoChange == 0)
    let before = MixMatch.find(for: song, in: [slowStart, otherKey], preferTags: true, includeHalfAndDouble: false)
    #expect(before.map(\.id) == ["slow start"] && before[0].startBPM == 100 && before[0].startKey == nil)
    // Changes are counted in half time if the song is, and are ignored if they are tiny.
    slowStart.correctedBPM = 62.5
    #expect(slowStart.mixing(at: slowStart.opening, preferTags: true)?.bpm == 50)
    #expect(song.mixing(at: SongEdge(bpm: 100.4, key: nil), preferTags: true)?.bpm == 100)
    #expect(SongEdge(bpm: nil, key: nil) == nil)
    // The Camelot wheel wraps: 12A and 1A are neighbours.
    #expect(KeyRelation(from: MusicalKey(parsing: "12A")!, to: MusicalKey(parsing: "1A")!) == .stepUp)
}

@Test func vibeMatching() {
    // Songs fan out from the first axis to the second.
    var songs = VibeVectors(), few = VibeVectors()
    for i in 0..<21 {
        let angle = Float(i) / 20 * .pi / 2
        // Length doesn't matter, only direction.
        songs.append(String(format: "%02d", i), [2 * cos(angle), 2 * sin(angle)])
        if i < 5 { few.append(String(format: "%02d", i), [cos(angle), sin(angle)]) }
    }
    let scales: VibeIndex.Directions = ["dark": [[-1, 1]], "intense": [[-1, 1], [0, 1]], "groovy": [[-1, 1]]]
    let index = VibeIndex(songs, scales: scales)
    #expect(index.nearest(to: "00", limit: 2) == ["01", "02"])
    #expect(index.nearest(to: "none", limit: 5).isEmpty)
    // Two examples point at what lies between them; ones that weren't heard are ignored.
    #expect(Set(index.matching(["04", "08", "none"], limit: 3)) == ["05", "06", "07"])
    #expect(index.matching(["none"], limit: 3).isEmpty && index.matching([], limit: 3).isEmpty)
    // A song that is turned down isn't suggested, and those on its side of the examples go down.
    var kinds = VibeVectors()
    for (id, vector) in ["example": [1, 0, 0], "wrong": [1, 0.8, 0], "like wrong": [1, 0.8, 0.2], "other side": [1, -0.9, 0.2]] as KeyValuePairs<String, [Float]> {
        kinds.append(id, vector)
        // Opposites, so that the average is in the middle.
        kinds.append("not \(id)", vector.map { -$0 })
    }
    let learner = VibeIndex(kinds)
    #expect(learner.matching(["example"], limit: 3) == ["wrong", "like wrong", "other side"])
    #expect(learner.matching(["example"], rejected: ["wrong"], limit: 2) == ["other side", "like wrong"])
    #expect(learner.matching(["example"], rejected: ["none", "example"], limit: 3) == ["wrong", "like wrong", "other side"])
    var vibe = CustomVibe(name: "Night", examples: ["a"])
    vibe.reject(["a", "b", "c"])
    vibe.reject(["b"])
    #expect(vibe.rejected == ["b", "c"])
    vibe.allow(["b"])
    #expect(vibe.rejected == ["c"])
    #expect(index.place(of: "00", on: .dark) == 0 && index.place(of: "20", on: .dark) == 1 && index.place(of: "10", on: .dark) == 0.5)
    #expect(index.description(of: "20") == ["Menacing"])
    #expect(index.description(of: "00") == ["Bright", "Calm"] && index.description(of: "10").isEmpty)
    #expect(index.place(of: "none", on: .dark) == nil && !index.isClearly("none", .dark, high: false))
    // Song 20 is the darkest, most intense and grooviest; 00 is the opposite.
    #expect(index.comparison(of: "20", with: "10") == "Darker, more intense")
    #expect(index.comparison(of: "00", with: "10") == "Brighter, calmer")
    // A scale the model has no wording for says nothing.
    #expect(index.place(of: "20", on: .epic) == nil)
    #expect(index.comparison(of: "12", with: "10") == "Same vibe" && index.comparison(of: "none", with: "10") == nil)
    // Those that sound most alike move to the front, whatever their tempo, and one that hasn't been heard goes in between.
    let mixes = MixMatch.find(for: track("10", bpm: 100, key: "8A"), in: [
        track("20", bpm: 100, key: "8A"), track("none", bpm: 101, key: "8A"), track("12", bpm: 102, key: "8A"), track("09", bpm: 103, key: "8A"),
    ], preferTags: true, includeHalfAndDouble: false)
    #expect(mixes.map(\.id) == ["20", "none", "12", "09"])
    #expect(index.closestFirst(mixes, to: "10", genres: [:]).map(\.id) == ["09", "12", "none", "20"])
    // A song in a distant genre goes after one that sounds nearly as much alike. Among equals the closest tempo leads.
    // Tempo and key decide what mixes, not what is best: a like song in the relative key, 3% faster, beats an unlike one in the same key and tempo.
    let song = track("20", bpm: 100, key: "8A"), like = track("19", bpm: 103, key: "8B"), unlike = track("05", bpm: 100, key: "8A")
    let both = MixMatch.find(for: song, in: [like, unlike], preferTags: true, includeHalfAndDouble: false)
    #expect(both.map(\.id) == ["05", "19"] && index.closestFirst(both, to: "20", genres: [:]).map(\.id) == ["19", "05"])
    let library = [like, unlike].map { song in var song = song; (song.duration, song.artist) = (200, song.path); return song }
    let next = VibeMix(own: [song], library: library, vibes: index, songsByArtist: { _ in [] }, preferTags: true, includeHalfAndDouble: false).next
    #expect(next.map(\.id) == ["19", "05"])
    let near = MixMatch.find(for: track("20", bpm: 100, key: "8A"), in: [track("19", bpm: 100, key: "8A"), track("18", bpm: 102, key: "8A")], preferTags: true, includeHalfAndDouble: false)
    let genres = ["18": GenreMatch(closeness: .same, genres: ["house"], source: .tag), "19": GenreMatch(closeness: .distant, genres: ["folk"], source: .tag)]
    #expect(index.closestFirst(near, to: "20", genres: [:]).map(\.id) == ["19", "18"] && index.closestFirst(near, to: "20", genres: genres).map(\.id) == ["18", "19"])
    #expect(index.closestFirst(mixes, to: "none", genres: [:]).map(\.id) == mixes.map(\.id))
    #expect(index.summary(of: "00", genre: "Trip Hop") == "Bright, calm trip hop")
    #expect(index.summary(of: "00", genre: nil) == "Bright, calm" && index.summary(of: "none", genre: "Trip Hop") == nil)
    #expect(index.summary(of: "10", genre: "Electronic;Pop") == "Electronic music without a strong vibe")
    #expect(index.summary(of: "10", genre: "Other") == "No strong vibe")
    #expect(["UK Garage", "French touch", "R&B", "Techno/Minimal"].map(GenreName.inSentence) == ["UK garage", "French touch", "R&B", "techno/minimal"])
    // Too few songs to rank, but they can still be compared.
    let small = VibeIndex(few, scales: scales)
    #expect(small.place(of: "00", on: .dark) == nil && small.nearest(to: "00", limit: 1) == ["01"])
    #expect(VibeIndex().nearest(to: "00", limit: 1).isEmpty && !VibeIndex().contains("00"))
}

@Test func manyVibeScales() {
    var songs = VibeVectors()
    for i in 0..<21 {
        let angle = Float(i) / 20 * .pi / 2
        songs.append(String(format: "%02d", i), [cos(angle), sin(angle)])
    }
    let up: [[Float]] = [[-1, 1]], down: [[Float]] = [[1, -1]]
    // Song 20 is at the high end of every scale but the last, and song 00 at the low end.
    var scales = Dictionary(uniqueKeysWithValues: VibeScale.allCases.map { ($0.rawValue, up) })
    scales["organic"] = down
    let index = VibeIndex(songs, scales: scales)
    // Only so many words are used, and none that repeats the genre.
    #expect(index.description(of: "20") == ["Dark", "Euphoric"])
    #expect(index.comparison(of: "20", with: "00") == "Darker, more euphoric")
    // Nor two words that say much the same. Opposite ends of the same scales can still go together.
    func words(_ high: [VibeScale], _ low: [VibeScale] = [], genre: String? = nil) -> [String] {
        let scales = high.map { ($0.rawValue, up) } + low.map { ($0.rawValue, down) }
        return VibeIndex(songs, scales: Dictionary(uniqueKeysWithValues: scales)).description(of: "20", genre: genre)
    }
    #expect(words([.euphoric], [.dark]) == ["Bright"] && words([.dark], [.euphoric]) == ["Dark"])
    #expect(words([.dark, .euphoric]) == ["Dark", "Euphoric"] && words([], [.dark, .euphoric]) == ["Bright", "Melancholic"])
    #expect(words([.euphoric, .groovy]) == ["Euphoric"] && words([], [.euphoric, .groovy]) == ["Melancholic", "Airy"])
    #expect(words([.groovy], [.euphoric]) == ["Melancholic", "Groovy"] && words([], [.intense, .epic]) == ["Calm", "Minimal"])
    // A word that is left out makes room for the next.
    #expect(words([.euphoric, .groovy, .organic]) == ["Euphoric", "Organic"])
    // An electronic genre needs neither "synthetic" nor "organic".
    #expect(words([.organic], genre: "Electronic").isEmpty && words([], [.organic], genre: "Deep House").isEmpty)
    #expect(words([.organic], genre: "Funk") == ["Organic"] && words([], [.organic], genre: "Hip Hop") == ["Synthetic"])
    // Downtempo and trip hop are often built on real players, unless they're mixed with something that isn't.
    for genre in ["Downtempo", "Trip-Hop", "Electronic; Trip Hop"] {
        #expect(words([.organic], genre: genre) == ["Organic"] && words([], [.organic], genre: genre).isEmpty, "\(genre)")
    }
    #expect(words([.organic], genre: "Trip Hop; House").isEmpty)
    // Rock is organic anyway, but synthetic rock is worth pointing out.
    for rock in ["Rock", "Indie Rock", "Punk", "Heavy Metal", "Shoegaze", "New Wave"] {
        #expect(words([.organic], genre: rock).isEmpty && words([], [.organic], genre: rock) == ["Synthetic"])
    }
    #expect(words([.intense, .organic, .epic], genre: "Rock") == ["Intense", "Epic"])
    let electronic = VibeIndex(songs, scales: ["organic": down, "epic": up])
    #expect(electronic.summary(of: "20", genre: "House") == "Epic house")
    #expect(electronic.summary(of: "20", genre: "Hip Hop") == "Epic, synthetic hip hop")
    #expect(electronic.summary(of: "20", genre: "Electronic") == "Epic electronic music")
    // Songs 0 and 8 are far apart along the first axis but next to each other along the second.
    var spread = VibeVectors()
    for i in 0..<21 {
        let x = Float(i) / 40, y = Float(i * 8 % 21) / 40
        spread.append(String(format: "%02d", i), [x, y, (1 - x * x - y * y).squareRoot()])
    }
    scales = Dictionary(uniqueKeysWithValues: VibeScale.allCases.map { ($0.rawValue, [[0, 1, 0]]) })
    scales["epic"] = [[1, 0, 0]]
    // One scale in six is still the same vibe, but two aren't.
    #expect(VibeIndex(spread, scales: scales).comparison(of: "08", with: "00") == "Same vibe")
    scales["organic"] = [[1, 0, 0]]
    #expect(VibeIndex(spread, scales: scales).comparison(of: "08", with: "00") == "More epic, more organic")
}

@Test func libraryMovesToTheNewName() async throws {
    let root = FileManager.default.temporaryDirectory.appending(path: "it's \(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: root) }
    let old = root.appending(path: "Old/library.sqlite"), new = root.appending(path: "New/library.sqlite")
    try LibraryStore.copy(from: old, to: new)
    #expect(!FileManager.default.fileExists(atPath: new.path))
    // Copied while it is still open, with changes not yet written to the main file.
    let store = try LibraryStore(url: old), vibe = CustomVibe(name: "Party bangers", examples: ["a"])
    try await store.save([track("a", bpm: 100, key: "8A")], vectors: ["a": [1, 2]])
    try await store.save(vibe)
    try LibraryStore.copy(from: old, to: new)
    let copy = try LibraryStore(url: new)
    let songs = try await (store.tracks(), copy.tracks()), vibes = try await copy.vibes()
    #expect(songs.0.count == 1 && songs.0 == songs.1 && vibes == [vibe])
    // It is only done once.
    try await copy.deleteVibe(vibe.id)
    try LibraryStore.copy(from: old, to: new)
    let after = try await (LibraryStore(url: new).vibes(), store.vibes())
    #expect(after.0.isEmpty && after.1 == [vibe])
}

@Test func playlists() throws {
    let files = FileManager.default, folder = files.temporaryDirectory.appending(path: UUID().uuidString)
    try files.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? files.removeItem(at: folder) }
    func song(_ file: String, _ artist: String, _ title: String) throws -> Track {
        let url = folder.appending(path: file)
        try Data(file.utf8).write(to: url)
        var song = track(url.path, bpm: nil, key: nil)
        (song.artist, song.title, song.duration) = (artist, title, 200.6)
        return song
    }
    let songs = [try song("b.mp3", "Röyksopp", "100% *Tricky*\nTricky?"), try song("a.flac", "坂本", "-[A/B]"), try song("c.MP3", "Same", "Same"), try song("d.MP3", "Same", "Same")]
    func lines(_ data: Data) -> [String] { String(decoding: data, as: UTF8.self).split(separator: "\n").map(String.init) }
    let list = lines(Playlist(name: "x", songs: songs).m3u)
    #expect(list.count == 10 && list[0] == "#EXTM3U" && list[2] == "#EXTINF:201,Röyksopp - 100% *Tricky* Tricky?" && list[3] == songs[0].path && list[9] == songs[3].path)

    // The package has every song in order, under names that any system takes, and a playlist that needs nothing else.
    let package = folder.appending(path: "Out é.zip"), gone = track(folder.path + "/gone.mp3", bpm: nil, key: nil)
    let playlist = Playlist(name: "-Été: [1]", songs: songs + [gone])
    #expect(try playlist.writePackage(to: package) == [gone])
    // Again, over the one that's there.
    #expect(try playlist.writePackage(to: package) == [gone])
    let out = folder.appending(path: "out"), unzip = Process()
    (unzip.executableURL, unzip.arguments) = (URL(filePath: "/usr/bin/unzip"), ["-q", package.path, "-d", out.path])
    try unzip.run()
    unzip.waitUntilExit()
    #expect(try files.contentsOfDirectory(atPath: out.path) == ["-Ete- [1]"])
    let inside = out.appending(path: "-Ete- [1]"), names = lines(try Data(contentsOf: inside.appending(path: "-Ete- [1].m3u"))).filter { !$0.hasPrefix("#") }
    #expect(names.count == 4 && names[0] == "01 Royksopp - 100% -Tricky--Tricky-.mp3" && names[2...] == ["03 Same - Same.MP3", "04 Same - Same.MP3"])
    #expect(try names.map { try Data(contentsOf: inside.appending(path: $0)) } == songs.map { try Data(contentsOf: $0.url) })
    #expect(try Set(files.contentsOfDirectory(atPath: inside.path)) == Set(names + ["-Ete- [1].m3u"]) && names.allSatisfy { $0.utf8.allSatisfy { $0 < 127 } })
    #expect(try files.attributesOfItem(atPath: inside.appending(path: names[0]).path)[.type] as? FileAttributeType == .typeRegular)
    #expect(throws: Playlist.NoFiles.self) { try Playlist(name: "x", songs: [gone]).writePackage(to: package) }
    #expect(Playlist.fileName("...", orElse: "Vibe") == "Vibe")
}

@Test func rekordboxExport() async throws {
    var songs = [track("/Müsic/A & B/100% #1.mp3", bpm: 126.6, key: "Bm"), track("/m/2.flac", bpm: 120, key: "F#"), track("/m/gone.mp3", bpm: nil, key: nil)]
    (songs[0].title, songs[0].artist, songs[0].album) = ("\"Ra\" <&> ♥\u{1}", "Röyksopp", "x")
    songs[0].format = AudioFormat(codec: .mp3, kbps: 320, sampleRate: 48000)
    let grid = BeatGrid(bars: [.init(start: 0.552, bpm: 123.731), .init(start: 2.4914, bpm: 123.39)], bpm: 125.74)
    let list = Playlist(name: "My <vibe>", songs: songs + [songs[0]])
    let export = RekordboxExport(list, grids: [songs[0].id: grid], preferTags: false)
    let root = try #require(try XMLDocument(data: export.xml).rootElement())
    func value(_ node: XMLElement, _ name: String) -> String? { node.attribute(forName: name)?.stringValue }
    let tracks = try #require(root.elements(forName: "COLLECTION").first).elements(forName: "TRACK")
    #expect(tracks.count == 3 && value(tracks[0], "Name") == "\"Ra\" <&> ♥ " && value(tracks[0], "Kind") == "MP3 File")
    #expect(value(tracks[0], "Location") == "file://localhost/M%C3%BCsic/A%20%26%20B/100%25%20%231.mp3")
    #expect(value(tracks[0], "AverageBpm") == "125.74" && value(tracks[1], "AverageBpm") == "120.00" && value(tracks[2], "AverageBpm") == nil)
    #expect(value(tracks[0], "Tonality") == "Bm" && value(tracks[1], "Tonality") == "F#" && value(tracks[0], "SampleRate") == "48000")
    let tempos = tracks[0].elements(forName: "TEMPO")
    #expect(tempos.map { value($0, "Inizio") } == ["0.552", "2.491"] && tempos.map { value($0, "Bpm") } == ["123.73", "123.39"])
    // Only what drifts has a grid, and a playlist of its own, as importing over songs replaces what was set for them.
    #expect(tracks[1].childCount == 0 && export.drifting == [songs[0]] && export.driftingName == "My <vibe> (drifting tempo)")
    let lists = try root.nodes(forXPath: "PLAYLISTS/NODE/NODE").compactMap { $0 as? XMLElement }
    #expect(lists.map { value($0, "Name") } == ["My <vibe>", "My <vibe> (drifting tempo)"] && lists.map { value($0, "Entries") } == ["4", "1"])
    #expect(lists[0].elements(forName: "TRACK").map { value($0, "Key") } == ["1", "2", "3", "1"])

    // Mix points are memory cues, after the beatgrid if there is one.
    let cued = RekordboxExport(list, grids: [songs[0].id: grid], cues: [songs[0].id: MixPoints(mixIn: 0.552, mixOut: 300.1234), songs[1].id: MixPoints(mixIn: 8, mixOut: 200)], preferTags: false)
    let marked = try #require(try XMLDocument(data: cued.xml).rootElement()?.elements(forName: "COLLECTION").first).elements(forName: "TRACK")
    let marks = marked[0].elements(forName: "POSITION_MARK")
    #expect(cued.cued == 2 && export.cued == nil && marked[0].elements(forName: "TEMPO").count == 2 && marked[1].elements(forName: "POSITION_MARK").count == 2 && marked[2].childCount == 0)
    #expect(marks.map { value($0, "Name") } == ["Mix in", "Mix out"] && marks.map { value($0, "Start") } == ["0.552", "300.123"] && marks.allSatisfy { value($0, "Num") == "-1" && value($0, "Type") == "0" })

    // Without a file to listen to, the song is still in the list.
    songs[2].detectedBPM = 100
    let unread = try await RekordboxExport(Playlist(name: "x", songs: [songs[2]]), preferTags: false)
    #expect(unread.unread == [songs[2]] && unread.driftingName == nil && String(decoding: unread.xml, as: UTF8.self).contains("/m/gone.mp3"))
}

/// rekordbox keeps the silence at the start of MP3s, which differs by what made them.
@Test func rekordboxTime() throws {
    let url = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).mp3")
    defer { try? FileManager.default.removeItem(at: url) }
    func offset(_ encoder: String?, tag: [UInt8] = []) throws -> Double? {
        var bytes = mp3(50, declaring: encoder == nil ? nil : 50)
        if let encoder {
            // After the count of frames, which is the only part this header has.
            let at = 4 + 32 + 12
            bytes.replaceSubrange(at..<at + 9, with: Array(encoder.padding(toLength: 9, withPad: " ", startingAt: 0).utf8))
            bytes.replaceSubrange(at + 21..<at + 24, with: [0x24, 0x05, 0x10])
        }
        try Data(tag + bytes).write(to: url)
        return try RekordboxExport.offset(url)
    }
    let none = try #require(try offset(nil)), lame = try #require(try offset("LAME3.98r")), other = try #require(try offset("Lavc60.3"))
    #expect(abs(none - 0.012) < 0.001 && abs(lame - 0.0512) < 0.001 && abs(other - 0.0251) < 0.001)
    let note = Array("iTunSMPB\0 00000000 00000210 000008C4".utf8)
    let noted = try #require(try offset(nil, tag: Array("ID3".utf8) + [3, 0, 0, 0, 0, 0, UInt8(note.count)] + note))
    #expect(abs(noted - 0.024) < 0.001)
}

@Test func mixesAndCompilations() async {
    func album(_ title: String, _ owner: String?, _ artists: [String]) -> [Track] {
        artists.enumerated().map { i, artist in
            var song = track("/\(title)/\(i)", bpm: nil, key: nil)
            (song.album, song.albumArtist, song.artist) = (title, owner, artist)
            return song
        }
    }
    let many = ["Skream", "Benga", "Burial", "Digital Mystikz", "Loefah", "Kode9 feat. The Spaceape", "Plastician"]
    var odd = album("Singles", "Air", ["Air"])
    odd[0].title = "La Femme (Mixed)"
    let songs = album("Nightlife", "Andy C", many) + album("DJ\u{2010}Kicks", "Erlend Øye", ["Erlend Øye"]) + album("Soundtrack", "Various Artists", many)
        + album("Duets", "Ella", many.map { "Ella & \($0)" }) + album("Two", "X", ["Y", "Z", "Y", "Z", "Y", "Z"]) + odd
    let found = await LibraryGroups(Dictionary(uniqueKeysWithValues: songs.map { ($0.path, $0) })).collections
    #expect(found["/Nightlife/0"] == .mix && found["/DJ\u{2010}Kicks/0"] == .mix && found["/Singles/0"] == .mix && found["/Soundtrack/3"] == .compilation)
    #expect(found["/Duets/0"] == nil && found["/Two/0"] == nil)

    let tone = (0..<22050 * 8).map { Float(sin(Double($0) * 0.1)) }
    let faded = tone.enumerated().map { $1 * Float(min(1, Double(tone.count - $0) / 22050 / 4)) }
    let cut = SongEnds(start: tone, end: tone), whole = SongEnds(start: tone, end: faded)
    #expect(cut.isCut && cut.startsLoud && !whole.isCut)
    #expect(SongCollection.mix.label(cut) == "From a DJ mix, no clean start or end" && SongCollection.mix.label(whole) == "From a DJ mix or compilation")
    #expect(SongCollection.compilation.label(nil) == "From a compilation" && !SongEnds(start: [], end: []).isCut)
}

@Test func vibeMix() {
    func song(_ name: String, _ bpm: Double?, _ key: String?, _ artist: String? = nil, genre: String? = nil) -> Track {
        var song = track(name, bpm: bpm, key: key)
        (song.artist, song.duration, song.genre) = (artist ?? name, 200, genre)
        return song
    }
    func mix(_ own: [Track], _ library: [Track], half: Bool = false) -> VibeMix {
        VibeMix(own: own, library: library, vibes: VibeIndex(), songsByArtist: { _ in [] }, preferTags: true, includeHalfAndDouble: half)
    }
    // A song at every tempo in every key, so there is a way between any two.
    var library: [Track] = []
    for bpm in stride(from: 80.0, through: 130, by: 2) {
        for key in 0..<24 { library.append(song("\(Int(bpm)) \(key)", bpm, MusicalKey(rawValue: key)!.camelot)) }
    }
    // 90 BPM in B major to 110 in A minor: five steps around the wheel, and from major to minor.
    let slow = song("slow", 90, "B"), fast = song("fast", 110, "Am"), unknown = song("unknown", nil, nil)
    let found = mix([slow, unknown, fast], library + [slow, fast])
    let steps = found.gaps.first?.steps ?? []
    #expect(found.gaps.count == 1 && steps.count == 5 && found.unplaced == [unknown])
    #expect(found.songs == [slow, unknown] + steps.map(\.track) + [fast] && Set(found.songs.map(\.id)).count == 8)
    #expect(steps.allSatisfy { abs($0.match.tempoChange) <= 0.0600001 } && MixMatch.find(for: steps.last!.track, in: [fast], preferTags: true, includeHalfAndDouble: false).count == 1)
    // The tempo climbs steadily rather than in one jump.
    #expect(zip(steps, steps.dropFirst()).allSatisfy { $1.track.detectedBPM! >= $0.track.detectedBPM! })
    // The user's order is kept, even if another would leave smaller gaps.
    let down = mix([fast, slow, song("other", 108, "Am")], library)
    #expect(down.songs.filter { ["slow", "fast", "other"].contains($0.id) }.map(\.id) == ["fast", "slow", "other"] && down.gaps.allSatisfy { $0.steps != nil })

    // Songs that already mix need nothing in between, and a gap nothing can fill is left open.
    #expect(mix([song("a", 100, "8A"), song("b", 102, "9A")], library).gaps.map { $0.steps?.count } == [0])
    let open = mix([slow, fast], [song("only", 95, "1B")])
    #expect(open.gaps.count == 1 && open.gaps[0].steps == nil && open.songs == [slow, fast])
    #expect(mix([song("a", 70, "8A"), song("b", 140, "8A")], library, half: true).gaps.map { $0.steps?.count } == [0])
    // After the last one come songs that mix with it, which aren't part of the mix itself.
    let one = mix([slow], library)
    #expect(one.gaps.isEmpty && one.songs == [slow] && one.last == slow && one.next.count == 10)
    #expect(one.next.allSatisfy { abs($0.match.tempoChange) <= 0.0600001 } && mix([], library).last == nil)

    // Of two that fit equally well, the one in a closer genre is picked, and clips are never used.
    let start = song("start", 100, "8A", genre: "House"), end = song("end", 111, "8A", genre: "House")
    var clip = song("clip", 105.4, "8A", genre: "House")
    clip.duration = 20
    let picked = mix([start, end], [clip, song("metal", 105.4, "8A", genre: "Metal"), song("deep", 105.4, "8A", genre: "Deep House")])
    #expect(picked.songs.map(\.id) == ["start", "deep", "end"])
    // The same song isn't used twice.
    let again = mix([song("a", 100, "8A"), song("b", 111, "8A"), song("c", 100, "8A")], [song("x", 105.4, "8A", "X"), song("y", 105.5, "8A", "Y")])
    #expect(again.songs.count == 5 && Set(again.songs.map(\.id)).count == 5)

    // Asking for others skips those already shown, wherever something else fits.
    func others(_ library: [Track], _ skipping: [Track]) -> VibeMix {
        VibeMix(own: [slow, fast], library: library, skipping: skipping, vibes: VibeIndex(), songsByArtist: { _ in [] }, preferTags: true, includeHalfAndDouble: false)
    }
    // Enough songs that three rounds of suggestions don't use up those around the first one.
    for bpm in stride(from: 81.0, through: 129, by: 2) {
        for key in 0..<24 { library.append(song("\(Int(bpm)) \(key)", bpm, MusicalKey(rawValue: key)!.camelot)) }
    }
    let first = others(library, []), second = others(library, first.picks), third = others(library, first.picks + second.picks)
    #expect(first.picks.count == 25 && !first.repeatsSkipped && second.gaps[0].steps != nil && third.gaps[0].steps != nil)
    #expect(Set(first.picks.map(\.id)).isDisjoint(with: second.picks.map(\.id)) && !second.repeatsSkipped)
    #expect(Set((first.picks + second.picks).map(\.id)).isDisjoint(with: third.gaps[0].steps!.map(\.id)))
    // With nothing else to pick, the same ones come back rather than leaving a gap.
    let only = others(first.picks, first.picks)
    #expect(only.repeatsSkipped && only.gaps[0].steps != nil && !only.next.isEmpty)

    // Swapping changes one song and nothing else, and the new one mixes with both of its neighbors.
    func swap(_ mix: VibeMix, _ id: Track.ID, _ library: [Track], _ skipping: [Track] = []) -> (mix: VibeMix, ranOut: [Track.ID])? {
        mix.swapping(id, library: library, skipping: skipping, vibes: VibeIndex(), songsByArtist: { _ in [] }, preferTags: true, includeHalfAndDouble: false)
    }
    let path = first.gaps[0].steps!.map(\.track)
    for (i, old) in path.enumerated() {
        let swapped = swap(first, old.id, library)!, new = swapped.mix.gaps[0].steps!.map(\.track)
        #expect(new.count == path.count && new[i].id != old.id && swapped.ranOut.isEmpty && !first.picks.contains(new[i]))
        #expect(new.indices.allSatisfy { $0 == i || new[$0] == path[$0] } && swapped.mix.next.map(\.id) == first.next.map(\.id))
        #expect(swapped.mix.songs == [slow] + new + [fast])
        let all = [slow] + new + [fast]
        #expect(zip(all, all.dropFirst()).allSatisfy { MixMatch.find(for: $0, in: [$1], preferTags: true, includeHalfAndDouble: false).count == 1 })
        #expect(zip(swapped.mix.gaps[0].steps!, all).allSatisfy { $0.match.tempoChange == MixMatch.find(for: $1, in: [$0.track], preferTags: true, includeHalfAndDouble: false)[0].tempoChange })
    }
    let after = swap(first, first.next[3].id, library)!.mix
    #expect(after.next.count == 10 && !first.picks.contains(after.next[3].track) && after.songs == first.songs && Set(after.next.map(\.track.artist)).count == 10)

    // Before the first one come songs that it mixes with after them, compared with it, and none that are suggested elsewhere.
    #expect(first.first == slow && first.previous.count == 10 && Set(first.picks.map(\.id)).count == 25 && mix([], library).first == nil)
    #expect(first.previous.allSatisfy { step in
        let onward = MixMatch.find(for: step.track, in: [slow], preferTags: true, includeHalfAndDouble: false)
        return onward.count == 1 && abs((1 + onward[0].tempoChange) * (1 + step.match.tempoChange) - 1) < 1e-9
            && step.match.relation == KeyRelation(from: slow.detectedKey!, to: step.track.detectedKey!)
    })
    let before = swap(first, first.previous[2].id, library)!.mix
    #expect(before.previous.count == 10 && !first.picks.contains(before.previous[2].track) && before.songs == first.songs && Set(before.previous.map(\.track.artist)).count == 10)
    #expect(before.next.map(\.id) == first.next.map(\.id) && before.gaps[0].steps!.map(\.id) == first.gaps[0].steps!.map(\.id))
    // Both ends have songs in every key that mixes, and still do after swapping any of them.
    func keys(_ steps: [VibeMix.Step]) -> [KeyRelation: Int] { Dictionary(grouping: steps, by: \.match.relation).mapValues(\.count) }
    func isVaried(_ steps: [VibeMix.Step]) -> Bool { steps.count == 10 && keys(steps).count == 4 && keys(steps).values.allSatisfy { $0 >= 2 } }
    #expect(isVaried(first.previous) && isVaried(first.next) && isVaried(second.next))
    for (i, step) in first.next.enumerated() { #expect(swap(first, step.id, library)!.mix.next[i].match.relation == step.match.relation) }
    for (i, step) in first.previous.enumerated() { #expect(swap(first, step.id, library)!.mix.previous[i].match.relation == step.match.relation) }
    // Not at the price of a song in a far off genre, unless there's nothing else.
    let house = song("house", 100, "10A", genre: "House")
    let near = (0..<12).map { song("near \($0)", 100, "10A", genre: "House") } + [song("up", 105, "11A", genre: "Deep House")]
    let varied = mix([house], near + [song("metal", 100, "9A", genre: "Metal")])
    #expect(varied.next.count == 10 && keys(varied.next) == [.same: 9, .stepUp: 1] && keys(varied.previous) == [.same: 3, .stepDown: 1])
    // Picks are added where they are in the mix, in its order, and the user's songs stay in theirs.
    let three = mix([fast, unknown, slow, song("other", 108, "Am")], library), own = ["fast", "unknown", "slow", "other"]
    let (one1, two2) = (three.gaps[0].steps!.map(\.id), three.gaps[1].steps!.map(\.id))
    #expect(three.adding([one1[1]], to: own) == ["fast", "unknown", one1[1], "slow", "other"])
    #expect(three.adding(Set(one1 + two2), to: own) == three.songs.map(\.id))
    #expect(three.adding([three.next[0].id, two2[0], three.previous[4].id, "slow"], to: own) == [three.previous[4].id, "fast", "unknown", "slow", two2[0], "other", three.next[0].id])
    #expect(VibeMix().adding(["b", "a", "slow"], to: own) == own + ["a", "b"] && three.adding([one1[0]], to: ["fast"]) == ["fast", one1[0]])
    // How a song ends is what counts, not how it starts, and it's the start of the first song that it leads into.
    var arriving = song("arriving", 75, "3A"), leaving = song("leaving", 100, "8A"), opener = song("opener", 128, "1A")
    (arriving.ending, leaving.ending) = (SongEdge(bpm: 100, key: MusicalKey(parsing: "8A")), SongEdge(bpm: 75, key: MusicalKey(parsing: "3A")))
    opener.opening = SongEdge(bpm: 100, key: MusicalKey(parsing: "8A"))
    #expect(mix([opener], [arriving, leaving]).previous.map(\.id) == ["arriving"] && mix([unknown, opener], [arriving]).first == opener)
    // Songs already shown come back only when there are no others, and there may be none at all.
    let few = [song("x", 105.4, "8A"), song("y", 105.5, "8A"), song("z", 105.6, "8A")]
    var begin = song("a", 100, "8A"), end2 = song("b", 111, "8A")
    // They start and end far from the others, so that those aren't suggested before or after them.
    begin.opening = SongEdge(bpm: 120, key: nil)
    end2.ending = SongEdge(bpm: 60, key: nil)
    let start1 = mix([begin, end2], few), pick = start1.gaps[0].steps![0].track
    let two = swap(start1, pick.id, few, [])!.mix.gaps[0].steps![0].track
    #expect(two != pick && swap(start1, pick.id, few, [two])!.mix.gaps[0].steps![0].track != two)
    #expect(swap(start1, pick.id, few, few)!.ranOut.count == 2)
    #expect(swap(start1, pick.id, [pick]) == nil && swap(start1, "a", few) == nil)
}

@Test func saferKeys() throws {
    func key(_ name: String) -> MusicalKey { MusicalKey(parsing: name)! }
    func song(_ name: String, _ first: String, or second: String? = nil, _ chance: Double = 0.4, bpm: Double = 100, genre: String = "House") -> Track {
        var song = track(name, bpm: bpm, key: first)
        (song.artist, song.duration, song.genre) = (name, 200, genre)
        song.secondKey = second.map { SecondKey(key: key($0), chance: chance) }
        return song
    }
    func doubt(_ second: String, _ chance: Double) -> KeyDoubt { KeyDoubt(second: key(second), chance: chance) }
    // 10A that may be 9A: still fits 10A, but not 11A.
    #expect(KeyDoubt.risk(key("10A"), doubt("9A", 0.4), key("10A"), .none) == 0)
    #expect(abs(KeyDoubt.risk(key("10A"), doubt("9A", 0.4), key("11A"), .none) - 0.4) < 1e-9)
    #expect(abs(KeyDoubt.risk(key("11A"), .none, key("10A"), doubt("9A", 0.4)) - 0.4) < 1e-9)
    // Both may be off: 8A clashes with 11A, but the other three pairs mix.
    #expect(abs(KeyDoubt.risk(key("10A"), doubt("8A", 0.4), key("11A"), doubt("9A", 0.5)) - 0.4 * 0.5) < 1e-9)
    #expect(KeyDoubt.risk(key("8A"), .none, key("9A"), .none) == 0 && abs(KeyDoubt.risk(key("8A"), .unknown, key("9A"), .none) - 0.1) < 1e-9)

    // Tags aren't doubted, a song done by an earlier version is unknown, and an end in another key has a doubt of its own.
    var metro = song("metro", "10A", or: "9A")
    #expect(metro.keyDoubt(at: nil, preferTags: true) == doubt("9A", 0.4) && song("old", "10A").keyDoubt(at: nil, preferTags: true) == .unknown)
    let ending = SongEdge(bpm: nil, key: key("3A"), second: SecondKey(key: key("4A"), chance: 0.1))
    #expect(metro.keyDoubt(at: ending, preferTags: true) == doubt("4A", 0.1) && metro.keyDoubt(at: SongEdge(bpm: 90, key: nil), preferTags: true) == doubt("9A", 0.4))
    #expect(metro.keyDoubt(at: SongEdge(bpm: nil, key: key("3A")), preferTags: true) == .unknown)
    metro.taggedKey = key("9A")
    #expect(metro.keyDoubt(at: nil, preferTags: true) == .none && metro.keyDoubt(at: nil, preferTags: false) == doubt("9A", 0.4))
    #expect(try JSONDecoder().decode(Track.self, from: JSONEncoder().encode(metro)).secondKey == metro.secondKey)

    func mix(_ own: [Track], _ library: [Track]) -> VibeMix {
        VibeMix(own: own, library: library, vibes: VibeIndex(), songsByArtist: { _ in [] }, preferTags: true, includeHalfAndDouble: false)
    }
    // Of two that are equally close, the safer one comes first, although the other is in the same key and tempo.
    let start = song("start", "10A", or: "9A", 0.01), risky = song("risky", "10A", or: "3A", 0.45), safe = song("safe", "11A", or: "10A", 0.45, bpm: 102)
    #expect(mix([start], [risky, safe]).next.map(\.id) == ["safe", "risky"])
    // Nothing mixes after a song that slows down this much, which leaves both for before it.
    var slowing = start
    slowing.ending = SongEdge(bpm: 70, key: nil)
    #expect(mix([slowing], [risky, safe]).previous.map(\.id) == ["safe", "risky"])
    // It doesn't make up for another genre.
    let metal = song("metal", "10A", or: "10B", 0.01, genre: "Metal")
    #expect(mix([start], [metal, risky]).next.map(\.id) == ["risky", "metal"])
    // A gap is filled by the one that's safe with both its neighbors, and swapping it leads to the other.
    var begin = start, end = song("end", "10A", or: "9A", 0.01, bpm: 111)
    // They start and end far from the others, so that those aren't suggested before or after them.
    (begin.opening, end.ending) = (SongEdge(bpm: 140, key: nil), SongEdge(bpm: 70, key: nil))
    let fits = song("fits", "10A", or: "10B", 0.45, bpm: 105.4), clashes = song("clashes", "10A", or: "3A", 0.45, bpm: 105.4)
    let filled = mix([begin, end], [clashes, fits])
    #expect(filled.songs.map(\.id) == ["start", "fits", "end"])
    let swapped = filled.swapping("fits", library: [clashes, fits], skipping: [], vibes: VibeIndex(), songsByArtist: { _ in [] }, preferTags: true, includeHalfAndDouble: false)
    #expect(swapped?.mix.songs.map(\.id) == ["start", "clashes", "end"])
}

@Test func setDrafts() {
    var library: [Track] = [], vectors = VibeVectors()
    for bpm in stride(from: 90.0, through: 130, by: 2) {
        for key in 0..<24 {
            var song = track("\(Int(bpm)) \(key)", bpm: bpm, key: MusicalKey(rawValue: key)!.camelot)
            (song.title, song.artist, song.duration) = (song.path, song.path, 240)
            // Spread over the scale, whatever the tempo or key.
            let angle = Float((library.count * 37) % 504) / 504 * .pi
            vectors.append(song.id, [cos(angle), sin(angle)])
            library.append(song)
        }
    }
    let vibes = VibeIndex(vectors, scales: ["intense": [[-1, 0]]])
    func intensity(_ song: Track) -> Double { vibes.place(of: song.id, on: .intense)! }
    let start = library.filter { $0.detectedBPM == 110 }.min { abs(intensity($0) - 0.4) < abs(intensity($1) - 0.4) }!
    func draft(_ shape: SetDraft.Shape, minutes: Double = 60, _ songs: [Track]? = nil, skipping: Set<Track.ID> = []) -> SetDraft? {
        SetDraft(through: [start], seconds: minutes * 60, shape: shape, placement: .first, library: songs ?? library, skipping: skipping, vibes: vibes, songsByArtist: { _ in [] }, preferTags: true)
    }
    for shape in SetDraft.Shape.presets {
        let set = draft(shape)!, songs = set.songs
        #expect(set.isComplete && abs(set.duration - 3600) <= 240 && songs[0] == start && Set(songs.map(\.id)).count == songs.count)
        #expect(zip(songs, songs.dropFirst()).allSatisfy { MixMatch.find(for: $0, in: [$1], preferTags: true, includeHalfAndDouble: false).count == 1 })
        let off = songs.enumerated().map { abs(intensity($1) - shape.intensity(at: Double($0) * 240 / 3600, from: intensity(start))) }
        // There are only a few songs to choose from at each step, so one may be further off.
        #expect(off.reduce(0, +) / Double(off.count) < 0.15)
    }
    let first = draft(.build)!
    #expect(intensity(first.songs.last!) > 0.75 && intensity(draft(.windDown)!.songs.last!) < 0.25)
    // Others are used if asked for, or the same again if there are too few.
    let shown = Set(first.steps.map(\.id)), other = draft(.build, skipping: shown)!
    #expect(other.isComplete && shown.isDisjoint(with: other.steps.map(\.id)))
    #expect(draft(.build, first.songs, skipping: shown)?.steps.isEmpty == false)
    // Damaged songs are left out, and a library that runs out gives what it can.
    let broken = library.map { song in var song = song; song.damage = Damage(kind: .broken); return song }
    #expect(draft(.steady, broken)?.steps.isEmpty == true && draft(.steady, broken)?.isComplete == false)
    #expect(SetDraft(through: [track("x", bpm: nil, key: nil)], seconds: 60, shape: .steady, library: library, vibes: vibes, songsByArtist: { _ in [] }, preferTags: true) == nil)
}

@Test func mixPoints() {
    /// Bars of two seconds: an intro without a beat, the song, and an outro with just the drums.
    func bars(intro: Int, _ song: Int, outro: Int) -> [MixPoints.Bar] {
        (0..<intro + song + outro).map { i in
            let isIntro = i < intro, isOutro = i >= intro + song
            return .init(start: Double(i) * 2, kicks: isIntro ? 0 : 1, hats: isIntro ? 0.1 : 1, loudness: isIntro ? 0.5 : isOutro ? 0.6 : 1, sound: isIntro ? [-3, 0, 0] : isOutro ? [0, -2, -1] : [0, 0, 0])
        }
    }
    #expect(MixPoints.find(bars(intro: 8, 80, outro: 12)) == MixPoints(mixIn: 16, mixOut: 176))
    #expect(MixPoints.find(bars(intro: 0, 80, outro: 16)) == MixPoints(mixIn: 0, mixOut: 160))
    // Without an outro, or with one that is too short or long, there's still time for a mix.
    for outro in [0, 3, 40] {
        let points = MixPoints.find(bars(intro: 0, 80, outro: outro))!, left = Double((80 + outro) * 2) - points.mixOut
        #expect((12...40).contains(left))
    }
    // A beat that was heard earlier counts, but not one a bar away.
    #expect(MixPoints.find(bars(intro: 8, 80, outro: 12), heard: 6)?.mixIn == 6 && MixPoints.find(bars(intro: 8, 80, outro: 12), heard: 14)?.mixIn == 16)
    #expect(MixPoints.find([]) == nil && MixPoints.find(bars(intro: 0, 6, outro: 0)) == nil)
}

@Test func movingMixPoints() {
    // A beat every half second, from 10 to 190 seconds into a song of 200.
    let guide = MixGuide(beats: (20...380).map { Double($0) / 2 }), points = MixPoints(mixIn: 20, mixOut: 170)
    func dragged(_ point: MixGuide.Point, _ time: Double) -> MixPoints { guide.moving(point, of: points, to: time, duration: 200) }
    #expect(dragged(.mixIn, 30.2) == MixPoints(mixIn: 30, mixOut: 170) && dragged(.mixOut, 150.3) == MixPoints(mixIn: 20, mixOut: 150.5))
    // Where there is no beat it goes anywhere, but the two stay apart and off the end.
    #expect(dragged(.mixIn, 3.21).mixIn == 3.21 && dragged(.mixIn, -5).mixIn == 0)
    #expect(dragged(.mixIn, 180).mixIn == 162 && dragged(.mixOut, 5).mixOut == 28 && dragged(.mixOut, 250).mixOut == 192)
    #expect(guide.moving(.mixOut, of: points, to: 100, duration: 20) == points)
    let nudged = guide.moving(.mixOut, of: points, by: -4, length: 9, duration: 200)
    #expect(nudged.mixOut == 168 && guide.moving(.mixIn, of: nudged, by: 1, length: 9, duration: 200).mixIn == 20.5)
    // Without known beats, by how long one should be.
    #expect(MixGuide().moving(.mixIn, of: points, by: -4, length: 0.5, duration: 200).mixIn == 18)
    #expect(MixGuide.initial(duration: 50) == nil && MixGuide.initial(duration: 200) == MixPoints(mixIn: 0, mixOut: 170))
    #expect(BeatGrid(bars: [.init(start: 1, bpm: 120), .init(start: 3, bpm: 60)], bpm: 100).beats == [1, 1.5, 2, 2.5, 3, 4, 5, 6])

    var old = track("a", bpm: 120, key: nil), new = old
    old.adjustedMix = points
    new.keepHistory(from: old)
    #expect(new.adjustedMix == points)
}

@Test func vocalClashes() {
    func clashes(_ out: [Double], _ into: [Double], bpm: Double = 120, speed: Double = 1) -> Bool {
        MixVocals(out: out, into: []).clashes(with: MixVocals(out: [], into: into), bpm: bpm, speed: speed)
    }
    let sung = [Double](repeating: 0.8, count: 11), none = [Double](repeating: 0.1, count: 11)
    #expect(clashes(sung, sung) && !clashes(sung, none) && !clashes(none, sung) && !clashes(sung, []))
    // One stops as the other starts, or they only meet for a moment.
    #expect(!clashes([0.9, 0.9, 0.9, 0.9, 0, 0, 0, 0], [0, 0, 0, 0, 0.9, 0.9, 0.9, 0.9]))
    #expect(!clashes([0.9, 0.9, 0.9, 0.9, 0.9, 0, 0, 0], [0, 0, 0, 0, 0.9, 0.9, 0.9, 0.9]))
    // A short gap is part of the singing.
    #expect(clashes([0.9, 0.1, 0.9, 0, 0, 0, 0, 0], sung))
    // Only while both are heard, which is for eight seconds at the least and 32 beats.
    let late = [0, 0, 0, 0, 0, 0, 0.9, 0.9, 0.9, 0.9, 0.9]
    #expect(clashes(late, sung, bpm: 100) && !clashes(late, sung, bpm: 170))
}

@Test func vibeMixTempos() {
    func song(_ name: String, _ bpm: Double, _ key: String) -> Track {
        var song = track(name, bpm: bpm, key: key)
        (song.artist, song.duration) = (name, 200)
        return song
    }
    var library: [Track] = []
    for bpm in stride(from: 80.0, through: 140, by: 1) { for key in 0..<24 { library.append(song("\(Int(bpm)) \(key)", bpm, MusicalKey(rawValue: key)!.camelot)) } }
    let first = song("first", 110, "8A"), last = song("last", 112, "8A")
    func mix(_ start: Double?, _ finish: Double?, _ songs: [Track]? = nil, skipping: [Track] = []) -> VibeMix {
        VibeMix(own: [first, last], startBPM: start, finishBPM: finish, library: songs ?? library, skipping: skipping, vibes: VibeIndex(), songsByArtist: { _ in [] }, preferTags: true, includeHalfAndDouble: false)
    }
    func mixes(_ songs: [Track]) -> Bool { zip(songs, songs.dropFirst()).allSatisfy { MixMatch.find(for: $0, in: [$1], preferTags: true, includeHalfAndDouble: false).count == 1 } }
    let found = mix(90, 128), up = found.leadIn!.map(\.track), on = found.leadOut!.map(\.track)
    #expect(abs(up[0].detectedBPM! / 90 - 1) <= 0.0201 && abs(on.last!.detectedBPM! / 128 - 1) <= 0.0201)
    #expect(found.songs == up + [first, last] + on && mixes(found.songs) && Set(found.songs.map(\.id)).count == found.songs.count)
    #expect(up.count == 4 && on.count == 3 && found.previous.isEmpty && found.next.isEmpty && found.gaps.count == 1)
    // Slowing down works too, and a tempo it's at already needs nothing.
    let slower = mix(125, 100)
    #expect(mixes(slower.songs) && slower.leadIn!.count == 2 && slower.songs.last!.detectedBPM! <= 102)
    #expect(mix(111, nil).leadIn?.isEmpty == true && mix(111, nil).leadOut == nil && mix(111, nil).next.count == 10 && mix(nil, nil).leadIn == nil)
    #expect(mix(90, nil, [song("only", 105, "8A")]).leadIn == nil && mix(90, nil, [song("only", 105, "8A")]).songs == [first, last])
    // Picks are added where they are in the mix.
    #expect(found.adding(Set(found.picks.map(\.id)), to: ["first", "last"]) == found.songs.map(\.id))
    // Any of them can be swapped, and the mix still starts and finishes where it should.
    for old in up + on {
        let swapped = found.swapping(old.id, library: library, skipping: [], vibes: VibeIndex(), songsByArtist: { _ in [] }, preferTags: true, includeHalfAndDouble: false)!.mix
        #expect(mixes(swapped.songs) && swapped.songs.count == found.songs.count && zip(swapped.songs, found.songs).filter { $0 != $1 }.count == 1)
        #expect(abs(swapped.songs[0].detectedBPM! / 90 - 1) <= 0.0201 && abs(swapped.songs.last!.detectedBPM! / 128 - 1) <= 0.0201)
        #expect(swapped.leadIn!.count == up.count && swapped.leadOut!.count == on.count)
    }
    let others = mix(90, 128, skipping: found.picks)
    #expect(Set(others.picks.map(\.id)).isDisjoint(with: found.picks.map(\.id)) && !others.repeatsSkipped)
}

@Test func setsThroughSongs() {
    var library: [Track] = [], vectors = VibeVectors()
    for bpm in stride(from: 90.0, through: 130, by: 2) {
        for key in 0..<24 {
            var song = track("\(Int(bpm)) \(key)", bpm: bpm, key: MusicalKey(rawValue: key)!.camelot)
            (song.title, song.artist, song.duration) = (song.path, song.path, 240)
            let angle = Float((library.count * 37) % 504) / 504 * .pi
            vectors.append(song.id, [cos(angle), sin(angle)])
            library.append(song)
        }
    }
    let vibes = VibeIndex(vectors, scales: ["intense": [[-1, 0]]])
    func intensity(_ song: Track) -> Double { vibes.place(of: song.id, on: .intense)! }
    func seed(_ bpm: Double, _ wanted: Double) -> Track { library.filter { $0.detectedBPM == bpm }.min { abs(intensity($0) - wanted) < abs(intensity($1) - wanted) }! }
    func draft(_ seeds: [Track], _ shape: SetDraft.Shape, _ placement: SetDraft.Placement = .best, _ songs: [Track]? = nil) -> SetDraft? {
        SetDraft(through: seeds, seconds: 5400, shape: shape, placement: placement, library: songs ?? library, vibes: vibes, songsByArtist: { _ in [] }, preferTags: true)
    }
    func mixes(_ songs: [Track]) -> Bool { zip(songs, songs.dropFirst()).allSatisfy { MixMatch.find(for: $0, in: [$1], preferTags: true, includeHalfAndDouble: false).count == 1 } }
    let calm = seed(100, 0.3), middle = seed(112, 0.6), busy = seed(120, 0.9), given = [busy, calm, middle]
    for shape in SetDraft.Shape.presets {
        let set = draft(given, shape)!
        #expect(set.isComplete && set.stranded.isEmpty && mixes(set.songs) && abs(set.duration - 5400) <= 600 && Set(set.songs.map(\.id)).count == set.songs.count)
        #expect(Set(set.seeds) == Set(given) && set.songs.filter(given.contains) == set.seeds)
    }
    // They go in the order that the shape gets to them, whatever order they were given in, unless that is to be kept.
    #expect(draft(given, .build)!.seeds == [calm, middle, busy] && draft(given, .windDown)!.seeds == [busy, middle, calm])
    let kept = draft(given, .build, .first)!
    #expect(kept.songs[0] == busy && kept.seeds == given && !kept.hasIntro && mixes(kept.songs))
    // Two peaks, as drawn, take one busy song each.
    let twice = SetDraft.Shape.drawn([0.2, 0.9, 0.2, 0.9, 0.2]), other = seed(118, 0.88), peaks = draft([busy, other], twice)!
    let times = peaks.seeds.map { peaks.seconds(before: $0) / 5400 }
    #expect(mixes(peaks.songs) && abs(times[0] - 0.25) < 0.12 && abs(times[1] - 0.75) < 0.12)
    #expect(twice.intensity(at: 0.125, from: 0) == 0.55 && twice.intensity(at: 1, from: 0) == 0.2 && twice.place(of: 0.9, from: 0) == 0.25)
    let off = peaks.songs.enumerated().map { abs(intensity($1) - twice.intensity(at: Double($0) * 240 / 5400, from: 0)) }
    #expect(off.reduce(0, +) / Double(off.count) < 0.2)
    // With nothing to lead from one to the next they still follow each other, and it says which don't mix.
    let apart = draft([calm, busy], .build, .best, [])!
    #expect(apart.songs == [calm, busy] && apart.stranded == [busy] && !apart.isComplete)
    #expect(draft([], .build) == nil && draft([calm, calm], .build) == nil && draft([calm, track("x", bpm: nil, key: nil)], .build) == nil && draft(Array(library.prefix(9)), .build) == nil)
}

@Test func setsAroundASong() {
    var library: [Track] = [], vectors = VibeVectors()
    for bpm in stride(from: 90.0, through: 130, by: 2) {
        for key in 0..<24 {
            var song = track("\(Int(bpm)) \(key)", bpm: bpm, key: MusicalKey(rawValue: key)!.camelot)
            (song.title, song.artist, song.duration) = (song.path, song.path, 240)
            let angle = Float((library.count * 37) % 504) / 504 * .pi
            vectors.append(song.id, [cos(angle), sin(angle)])
            // One in four has the beat come in late.
            song.intro = SongIntro(start: 0, beat: library.count % 4 == 0 ? 30 : 0, hasVocals: false, hasMelody: true, level: 0.5)
            library.append(song)
        }
    }
    let vibes = VibeIndex(vectors, scales: ["intense": [[-1, 0]]])
    func intensity(_ song: Track) -> Double { vibes.place(of: song.id, on: .intense)! }
    func seed(_ wanted: Double) -> Track { library.filter { $0.detectedBPM == 110 && !$0.intro!.isBeatless }.min { abs(intensity($0) - wanted) < abs(intensity($1) - wanted) }! }
    func draft(_ seed: Track, _ shape: SetDraft.Shape, skipping: Set<Track.ID> = [], mixes: Set<Track.ID> = [], _ songs: [Track]? = nil) -> SetDraft {
        SetDraft(through: [seed], seconds: 3600, shape: shape, placement: .best, library: songs ?? library, skipping: skipping, mixes: mixes, vibes: vibes, songsByArtist: { _ in [] }, preferTags: true)!
    }
    for shape in SetDraft.Shape.presets {
        let middle = seed(0.55), set = draft(middle, shape), songs = set.songs
        #expect(set.isComplete && abs(set.duration - 3600) <= 480 && songs.contains(middle) && Set(songs.map(\.id)).count == songs.count)
        #expect(zip(songs, songs.dropFirst()).allSatisfy { MixMatch.find(for: $0, in: [$1], preferTags: true, includeHalfAndDouble: false).count == 1 })
        #expect(set.steps.map(\.id) == songs.dropFirst().map(\.id) && set.hasIntro && songs[0].intro!.isBeatless && songs[0] != middle)
    }
    // A song goes where the shape is as intense as it is.
    let calm = draft(seed(0.3), .build), busy = draft(seed(0.9), .build)
    #expect(calm.seconds(before: calm.seeds[0]) < 1200 && busy.seconds(before: busy.seeds[0]) > 2400 && draft(seed(0.9), .windDown).seconds(before: seed(0.9)) < 600)
    #expect(SetDraft.Shape.peak.place(of: 0.95, from: 0.25) == 0.65 && SetDraft.Shape.steady.place(of: 0.5, from: 0.5) == 0 && SetDraft.Shape.build.place(of: 1, from: 0.2) == 1)
    // One that opens well stays first if that's where it belongs, but not if it's from the middle of a mix.
    var opener = seed(0.1)
    opener.intro?.beat = 30
    let own = library.map { $0.id == opener.id ? opener : $0 }
    #expect(draft(opener, .build, own).songs[0] == opener && !draft(opener, .build, own).hasIntro && draft(opener, .build, mixes: [opener.id], own).songs[0] != opener)
    // Songs from mixes aren't used to open with, but can still come later.
    let mixed = draft(seed(0.55), .build, mixes: [draft(seed(0.55), .build).songs[0].id])
    #expect(mixed.songs[0] != draft(seed(0.55), .build).songs[0])
    // Another intro changes only the first song, and starts over after the last one.
    func swap(_ set: SetDraft, _ skipping: Set<Track.ID>, _ songs: [Track]? = nil) -> (draft: SetDraft, startedOver: Bool)? {
        set.swappingIntro(shape: .build, library: songs ?? library, skipping: skipping, mixes: [], vibes: vibes, songsByArtist: { _ in [] }, preferTags: true)
    }
    let swapped = swap(calm, [calm.songs[0].id])!
    #expect(swapped.draft.songs[0] != calm.songs[0] && swapped.draft.songs.dropFirst() == calm.songs.dropFirst() && !swapped.startedOver)
    #expect(swapped.draft.steps.count == calm.steps.count && swap(calm, Set(library.map(\.id)))?.startedOver == true && swap(calm, [], calm.songs) == nil)
    // Nothing that mixes into it leaves it first.
    #expect(draft(calm.seeds[0], .build, calm.seeds).songs == calm.seeds)
}

@Test func intros() throws {
    let rate = IntroFinder.sampleRate
    /// A chord, then a kick and a hat every half second.
    func song(beatFrom beat: Double, quiet: Double = 1) -> [Float] {
        (0..<Int(60 * rate)).map { i in
            let time = Double(i) / rate
            guard time >= quiet else { return 0 }
            var value = 0.1 * (sin(2 * .pi * 440 * time) + sin(2 * .pi * 554 * time))
            if time >= beat {
                let since = time.truncatingRemainder(dividingBy: 0.5)
                value += exp(-since * 20) * (0.6 * sin(2 * .pi * 55 * since) + 0.2 * sin(2 * .pi * 9000 * since))
            }
            return Float(value)
        }
    }
    let melody = Array(repeating: IntroFinder.Moment(melody: 0.9), count: 30)
    let late = try #require(IntroFinder.find(song(beatFrom: 24), listen: { _ in melody }))
    #expect(late.beat == 24 && abs(late.start - 1) <= 0.1 && late.hasMelody && !late.hasVocals && late.isBeatless && late.level < 0.9 && late.appeal > 0.8)
    let early = try #require(IntroFinder.find(song(beatFrom: 0, quiet: 0), listen: { _ in melody }))
    #expect(early.beat == 0 && !early.isBeatless && early.appeal < 0.2)
    // Drums that are heard count even if they're too soft to measure.
    var drums = melody
    for i in 5..<30 { drums[i].drums = 0.8 }
    #expect(IntroFinder.find(song(beatFrom: 24), listen: { _ in drums })?.beat == 10)
    #expect(IntroFinder.find([Float](repeating: 0, count: Int(60 * rate)), listen: { _ in melody }) == nil && IntroFinder.find([], listen: { _ in [] }) == nil)
    // What is sung or played makes it better, and too long a wait makes it worse.
    func appeal(_ beat: Double?, _ melody: Bool = true) -> Double { SongIntro(start: 0, beat: beat, hasVocals: false, hasMelody: melody, level: 0.5).appeal }
    #expect(appeal(30) > appeal(30, false) && appeal(30) > appeal(110) && appeal(110) > appeal(0) && appeal(30) > appeal(nil) && appeal(nil) > appeal(0))
    // Every sound asked for is one the classifier knows.
    let known = try Set(SNClassifySoundRequest(classifierIdentifier: .version1).knownClassifications)
    #expect(AppleInstrumentClassifier.drums.union(AppleInstrumentClassifier.melody).subtracting(known) == [])
}

@Test func songFilter() {
    func song(_ bpm: Double?, _ key: String?, _ instruments: [Instrument]?) -> Track {
        var song = track("song", bpm: bpm, key: key)
        song.instruments = instruments
        return song
    }
    func check(_ song: Track, inGenre: Bool = true, _ set: (inout SongFilter) -> Void) -> SongFilter.Verdict {
        var filter = SongFilter()
        set(&filter)
        return filter.check(song, preferTags: true, vibes: VibeIndex(), inGenres: inGenre ? ["song"] : [])
    }
    let house = song(122, "8A", [.synth])
    #expect(SongFilter().isEmpty && check(house) { _ in } == .fits)
    func all(_ filter: inout SongFilter) {
        (filter.lowestBPM, filter.highestBPM, filter.key, filter.genres, filter.instruments) = (118, 124, MusicalKey(parsing: "8A"), ["house"], [.synth: true, .vocals: false])
    }
    // Everything has to fit at once.
    #expect(check(house, all) == .fits && check(house, inGenre: false, all) == .doesNot)
    #expect(check(song(130, "8A", [.synth]), all) == .doesNot && check(song(122, "3A", [.synth]), all) == .doesNot)
    #expect(check(song(122, "8A", [.synth, .vocals]), all) == .doesNot && check(song(122, "8A", []), all) == .doesNot)
    // A song that hasn't been checked isn't said to have no vocals, but one that is ruled out anyway isn't waited for.
    #expect(check(song(122, "8A", nil), all) == .unknown && check(song(nil, "8A", [.synth]), all) == .unknown && check(song(130, "8A", nil), all) == .doesNot)
    #expect(check(song(nil, nil, nil), all) == .unknown && check(house) { $0.vibe = [VibeScale.allCases[0]: true] } == .unknown)

    // Keys that mix are the same, the relative one and a step either way.
    let mixing = ["8A", "8B", "7A", "9A", "9B", "8B"].map { key in check(song(122, key, nil)) { $0.key = MusicalKey(parsing: "8A") } }
    #expect(mixing == [.fits, .fits, .fits, .fits, .doesNot, .fits])
    #expect(check(song(122, "9A", nil)) { ($0.key, $0.includesMixingKeys) = (MusicalKey(parsing: "8A"), false) } == .doesNot)
    // The range can be open, includes what is shown as its ends, and works either way around.
    #expect(check(song(124.04, nil, nil)) { $0.highestBPM = 124 } == .fits && check(song(124.1, nil, nil)) { $0.highestBPM = 124 } == .doesNot)
    #expect(check(house) { ($0.lowestBPM, $0.highestBPM) = (124, 118) } == .fits && check(house) { $0.lowestBPM = 123 } == .doesNot)
}

@Test func genreGroups() async {
    func song(_ path: String, _ artist: String, _ genre: String?) -> (Track.ID, Track) {
        var song = track(path, bpm: nil, key: nil)
        (song.artist, song.genre) = (artist, genre)
        return (path, song)
    }
    let groups = await LibraryGroups(Dictionary(uniqueKeysWithValues: [
        song("a", "A", "Hip-Hop"), song("b", "B", "hip hop; Soul"), song("c", "A", nil), song("d", "C", "Podcast"), song("e", "C", "podcast"), song("f", "D", "Other"), song("g", "D", "(52)"),
    ]))
    #expect(groups.genres.map(\.name) == ["Hip hop", "Podcast", "Soul"])
    #expect(groups.genres.map(\.songs) == [["a", "b", "c"], ["d", "e"], ["b"]])
    #expect(GenreMap.neighbours(of: "deep house").contains("house") && GenreMap.neighbours(of: "rock").contains("punk") && GenreMap.neighbours(of: "podcast").isEmpty)
}

@Test func genres() {
    #expect(GenreMap.strays.isEmpty)
    #expect(["Hip-Hop", "hip hop", "Hip.Hop", "Rap & Hip-Hop"].allSatisfy { GenreMap.genres(in: $0) == ["hip hop"] })
    #expect(["Drum & Bass", "Drum 'n' Bass", "D&B", "DnB"].allSatisfy { GenreMap.genres(in: $0) == ["drum & bass"] })
    #expect(GenreMap.genres(in: "Electronic;Deep House, UK Garage") == ["deep house", "UK garage"])
    #expect(GenreMap.genres(in: "Electronica") == ["electronic"] && GenreMap.genres(in: "Other").isEmpty && GenreMap.genres(in: nil).isEmpty)
    func closeness(_ a: String, _ b: String) -> GenreCloseness? {
        let there = GenreMap.closeness(GenreMap.genres(in: a), GenreMap.genres(in: b)), back = GenreMap.closeness(GenreMap.genres(in: b), GenreMap.genres(in: a))
        return there == back ? there : nil
    }
    #expect(closeness("Chillwave", "chillwave") == .same && closeness("Chillwave", "Dream-Pop") == .close)
    #expect(closeness("Chillwave", "Shoegaze") == .related && closeness("Chillwave", "Electronic") == .related)
    #expect(closeness("Chillwave", "Death Metal") == .distant && closeness("Electronic", "Electronic") == .close)
    #expect(closeness("Chillwave", "Unknown") == nil)
    // Listing everything doesn't make a song close to everything.
    #expect(closeness("Chillwave", "Synthpop / Metal / Swing / Grime / Country") == .related)

    var tagged = track("a", bpm: nil, key: nil), untagged = track("b", bpm: nil, key: nil)
    tagged.genre = "Dream Pop"
    untagged.genre = "Other"
    var finder = GenreFinder { _ in [tagged, untagged] }
    #expect(finder.compare(untagged, with: tagged) == GenreMatch(closeness: .same, genres: ["dream pop"], source: .artist))
    var unknown = GenreFinder { _ in [untagged] }
    #expect(unknown.compare(untagged, with: tagged) == nil)
}

@Test func genreGuesses() throws {
    // Everything the model can say has a place on the map, apart from what isn't music or a genre.
    let models = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../Models/styles.json")
    let styles = try JSONDecoder().decode([String].self, from: Data(contentsOf: models))
    #expect(styles.count == 519 && Set(GenreGuess.special).isSubset(of: styles))
    for style in styles {
        let genres = GenreGuess.genres(of: style)
        #expect(genres.allSatisfy { GenreMap.genre(named: $0) == $0 }, "\(style)")
        if genres.isEmpty { #expect(["Brass & Military", "Children's", "Folk, World, & Country", "Non-Music"].contains { style.hasPrefix($0) }, "\(style)") }
    }
    // The same name can mean different things.
    #expect(GenreGuess.genres(of: "Electronic---Hardcore") == ["techno"] && GenreGuess.genres(of: "Rock---Hardcore") == ["hardcore"])
    #expect(GenreGuess.genres(of: "Hip Hop---Boom Bap") == ["hip hop"] && GenreGuess.genres(of: "Rock---Doom Metal") == ["metal"])

    #expect(["Electronic", "Other", " ", "Electronica/Dance", "Alternative", "(17)"].allSatisfy(GenreMap.isVague) && GenreMap.isVague(nil))
    #expect(!["Rock", "Electronic; House", "Stoner sitar"].contains(where: GenreMap.isVague))

    var song = track("a", bpm: nil, key: nil), tagged = track("b", bpm: nil, key: nil)
    tagged.genre = "Folk"
    let house = [StyleGuess(style: "Electronic---Deep House", score: 0.71), StyleGuess(style: "Electronic---House", score: 0.6), StyleGuess(style: "Electronic---Techno", score: 0.46)]
    song.styles = house
    var finder = GenreFinder { _ in [tagged] }
    #expect(song.suggestedGenres == ["Deep House", "House"] && song.bestGenre == "Deep House")
    #expect(finder.genres(of: song).names == ["deep house", "house"] && finder.genres(of: song).source == .sound)
    // A vague tag is still shown for what it is, next to the suggestion.
    song.genre = "Electronic"
    #expect(finder.headings(of: song) == ["electronic", "deep house", "house"] && finder.genres(of: song).source == .sound)
    // A tag wins over a guess that is only finer or next to it, and one that isn't on the map can't be judged.
    for tag in ["House", "Tech House", "Stoner sitar"] {
        song.genre = tag
        #expect(!song.goesBySound && song.suggestedGenres.isEmpty && song.bestGenre == tag, "\(tag)")
    }
    #expect(finder.genres(of: song).source != .sound)
    // One that clearly disagrees wins if it's surer than that, and the song is no longer listed under its tag.
    song.genre = "Pop"
    func disco(_ score: Double) -> [StyleGuess] { [StyleGuess(style: "Funk / Soul---Disco", score: score), StyleGuess(style: "Funk / Soul---Soul", score: 0.5)] }
    song.styles = disco(0.6)
    #expect(song.suggestedGenres == ["Disco", "Soul"] && song.bestGenre == "Disco")
    #expect(finder.genres(of: song).source == .sound && finder.headings(of: song) == ["disco", "soul"])
    song.styles = disco(0.59)
    #expect(song.suggestedGenres.isEmpty && song.bestGenre == "Pop" && finder.headings(of: song) == ["pop"] && finder.genres(of: song).source == .tag)
    // An unsure guess is no better than none.
    song.genre = nil
    song.styles = [StyleGuess(style: "Rock---Lo-Fi", score: 0.39)]
    #expect(song.needsGenre && song.suggestedGenres.isEmpty && finder.genres(of: song).names == ["folk"] && finder.genres(of: song).source == .artist)
    // Songs with a tag are listened to as well, and what was heard is kept when a file changes until that's done again.
    #expect(tagged.needsGenre && !tagged.goesBySound)
    song.genreVersion = GenreListener.version
    var edited = track("a", bpm: nil, key: nil)
    edited.keepHistory(from: song)
    #expect(!song.needsGenre && edited.styles == song.styles && edited.needsGenre)
}

/// Waiting for audio on every one of Swift's threads at once used to stop everything for good.
@Test(.timeLimit(.minutes(1))) func readsManyFilesAtOnce() async throws {
    let url = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).wav")
    defer { try? FileManager.default.removeItem(at: url) }
    let format = AVAudioFormat(standardFormatWithSampleRate: 44100, channels: 2)!
    let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 44100 * 8)!
    buffer.frameLength = buffer.frameCapacity
    do { try AVAudioFile(forWriting: url, settings: format.settings).write(from: buffer) }
    let lengths = try await withThrowingTaskGroup(of: Int.self) { group in
        for _ in 0..<ProcessInfo.processInfo.activeProcessorCount * 4 {
            group.addTask { try await AudioDecoder.decodeMono(url: url, sampleRate: 22050, maxSeconds: 900).count }
        }
        return try await group.reduce(into: []) { $0.append($1) }
    }
    #expect(lengths.allSatisfy { abs($0 - 22050 * 8) < 100 })
    // Being stopped is reported as that, whether or not reading had begun.
    let stopped = Task { try await AudioDecoder.decodeMono(url: url, sampleRate: 22050, maxSeconds: 900) }
    stopped.cancel()
    await #expect(throws: (any Error).self) { try await stopped.value }
}

/// The first song is only in the left channel and the second only in the right, so that both can be found in the mix.
@Test func transitions() async throws {
    let rate = 44100.0
    func file(bpm: Double, seconds: Double, silence: Double, channel: Int) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).wav")
        let format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 2)!
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(seconds * rate))!
        buffer.frameLength = buffer.frameCapacity
        for c in 0..<2 { for i in 0..<Int(buffer.frameLength) { buffer.floatChannelData![c][i] = 0 } }
        for i in Int(silence * rate)..<Int(buffer.frameLength) {
            // A louder first beat in each bar.
            let t = Double(i) / rate - silence, beat = t * bpm / 60, since = (beat - beat.rounded(.down)) * 60 / bpm
            let loud = Int(beat) % 4 == 0 ? 0.8 : 0.4
            buffer.floatChannelData![channel][i] = Float(loud * sin(2 * .pi * 900 * since) * exp(-since * 60))
        }
        try AVAudioFile(forWriting: url, settings: format.settings).write(from: buffer)
        return url
    }
    let out = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).wav")
    let a = try file(bpm: 124, seconds: 90, silence: 0, channel: 0), b = try file(bpm: 129, seconds: 80, silence: 3.3, channel: 1)
    defer { for url in [a, b, out] { try? FileManager.default.removeItem(at: url) } }
    // The second song's BPM is known a little wrongly.
    let transition = try await Transition.find(from: a, to: b, bpm: 124, speed: 124 / 129.6)
    #expect(abs(transition.speed / (124 / 129.0) - 1) < 0.002 && transition.fit > 0.5)
    #expect(abs(transition.overlap - 32 * 60 / 124) < 0.1 && transition.entry >= 3)
    // With mix points, each song is mixed from there, and the second is only moved by what it takes to line up the beats.
    let onBeat = 3.3 + 16 * 60 / 129.0
    let pointed = try await Transition.find(from: a, out: 30, to: b, in: onBeat + 0.04, bpm: 124, speed: 124 / 129.0)
    let from = pointed.start + pointed.lead, usual = 32 * 60 / 124.0
    #expect(abs(from - 30) < 0.001 && abs(pointed.overlap - usual) < 0.1 && pointed.fit > 0.5)
    // 30 seconds is exactly on a beat of the first song.
    #expect(abs(pointed.entry - onBeat) < 0.02)
    let late = try await Transition.find(from: a, out: 81, to: b, in: 60, bpm: 124, speed: 124 / 129.0)
    #expect(abs(late.start + late.lead - 81) < 0.001 && late.overlap <= 9.1 && late.entry + late.length <= 80.01)
    // The user's own points are what is exported, without looking for any.
    var own = track(a.path, bpm: nil, key: nil)
    own.adjustedMix = MixPoints(mixIn: 1, mixOut: 70.5)
    let exported = String(decoding: try await RekordboxExport(Playlist(name: "x", songs: [own]), addsCues: true, preferTags: false).xml, as: UTF8.self)
    #expect(exported.contains("Start=\"1.000\"") && exported.contains("Start=\"70.500\""))
    try await TransitionMixer.write(transition, to: out)

    let mixed = try AVAudioFile(forReading: out)
    let buffer = AVAudioPCMBuffer(pcmFormat: mixed.processingFormat, frameCapacity: AVAudioFrameCount(mixed.length))!
    try mixed.read(into: buffer)
    #expect(abs(Double(mixed.length) / rate - transition.duration) < 0.1)
    /// When each click starts, and how loud it is.
    func clicks(_ channel: Int, _ range: ClosedRange<Double>) -> [(time: Double, level: Float)] {
        let samples = buffer.floatChannelData![channel], step = Int(60 / 124 * rate * 0.6)
        var found: [(Double, Float)] = [], i = Int(range.lowerBound * rate)
        while i < min(Int(range.upperBound * rate), Int(buffer.frameLength)) - step {
            guard abs(samples[i]) > 0.02 else { i += 1; continue }
            found.append((Double(i) / rate, (i..<i + 2000).map { abs(samples[$0]) }.max()!))
            i += step
        }
        return found
    }
    let middle = transition.lead + 3...transition.lead + transition.overlap - 3
    let first = clicks(0, middle), second = clicks(1, middle)
    #expect(first.count > 15)
    for click in first.dropFirst().dropLast() {
        let nearest = second.min { abs($0.time - click.time) < abs($1.time - click.time) }!
        #expect(abs(nearest.time - click.time) < 0.02)
    }
    // Only the first song is heard before they mix, and only the second after.
    #expect(clicks(1, 0...transition.lead - 0.1).isEmpty && clicks(0, transition.lead + transition.overlap + 0.1...transition.duration).isEmpty)
    #expect(clicks(0, 0...transition.lead).count > 15)
}

@Test func checksInOneGo() async throws {
    let url = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).mp3")
    try Data("not music".utf8).write(to: url)
    let checker = SongChecker(listener: nil)
    var song = track(url.path, bpm: nil, key: nil)
    // Without the model, only the vibe is left for another time.
    let damaged = try await checker.check(url, Set(SongChecker.Job.allCases))
    damaged.apply(to: &song)
    #expect(!damaged.isComplete && !song.needsAnalysis && !song.needsInstruments && song.needsVibe && song.analysisError != nil)
    #expect(damaged.failed == [.analysis, .instruments, .intro] && damaged.reason?.hasPrefix("The file may be damaged") == true)
    // A file that is out of reach is tried again.
    try FileManager.default.removeItem(at: url)
    var missing = track(url.path, bpm: nil, key: nil)
    let nothing = try await checker.check(url, Set(SongChecker.Job.allCases))
    nothing.apply(to: &missing)
    #expect(!nothing.isComplete && missing.needsAnalysis && missing.needsInstruments && missing.needsVibe)
    #expect(nothing.reason == "The file has been moved, renamed or deleted")
    let away = try await checker.check(URL(fileURLWithPath: "/Volumes/No Such Drive/a.mp3"), [.analysis])
    #expect(away.reason == "The drive “No Such Drive” isn’t connected" && away.failed == [.analysis])
}

@Test func checkReports() {
    func song(_ title: String) -> Track {
        var song = track(title, bpm: nil, key: nil)
        (song.title, song.artist, song.album) = (title, "Artist", "Album")
        return song
    }
    var report = CheckReport()
    report.failures = [.init(song: song("Quiet"), reason: "The song is silent", missing: [.vibe])]
    #expect(report.title == "“Quiet” couldn’t be fully checked" && report.onlySong?.title == "Quiet")
    #expect(report.message == "The song is silent, so its vibe couldn’t be found. Everything else was checked.\n\nArtist – Album")
    // Several are grouped by reason, most first, without listing them all.
    report.failures += (1...7).map { .init(song: song("Song \($0)"), reason: "The drive “media” isn’t connected", missing: Set(SongChecker.Job.allCases)) }
    #expect(report.title == "8 songs couldn’t be fully checked" && report.onlySong == nil)
    #expect(report.message == "The drive “media” isn’t connected (no BPM, key, instruments, vibe, genre, or intro):\n" + (1...5).map { "“Song \($0)” by Artist\n" }.joined()
        + "and 2 more\n\nThe song is silent (no vibe):\n“Quiet” by Artist")
}

@Test func idleQueue() {
    /// `done` is the version that each job last ran at.
    func song(_ path: String, artist: String, played: Double? = nil, done: (analysis: Int, instruments: Int, vibe: Int)? = nil) -> Track {
        var song = track(path, bpm: 100, key: "8A")
        (song.artist, song.duration) = (artist, 240)
        song.introVersion = done.map { $0.analysis == 0 ? 0 : IntroFinder.version }
        song.lastPlayed = played.map(Date.init(timeIntervalSince1970:))
        song.analysisVersion = done?.analysis
        song.instrumentsVersion = done?.instruments
        song.vibeVersion = done?.vibe
        song.genreVersion = done.map { $0.analysis == 0 ? 0 : GenreListener.version }
        return song
    }
    let now = (analysis: AudioAnalyzer.version, instruments: InstrumentFinder.version, vibe: VibeListener.version)
    let songs = [
        song("other", artist: "C"), song("same artist", artist: "B feat. D"), song("changed", artist: "E", done: (0, 0, 0)),
        song("played", artist: "B", played: 1), song("played lately", artist: "B", played: 2), song("example", artist: "F"),
        song("done", artist: "B", played: 3, done: now), song("unheard", artist: "G", played: 4, done: (now.analysis, now.instruments, 0)),
    ]
    let all = Set(SongChecker.Job.allCases)
    let items = IdleQueue.items(songs, examples: ["example"], hearsVibes: true, hearsGenres: true, hearsUnplayed: true)
    #expect(items.map(\.song) == ["example", "unheard", "played lately", "played", "changed", "same artist", "other"])
    // Each song gets only what it still needs, all at once.
    #expect(items.map(\.jobs) == [all, [.vibe], all, all, all, all, all])
    // Leaving out unplayed songs still finds every song's BPM, key and instruments.
    let fewer = IdleQueue.items(songs, examples: ["example"], hearsVibes: true, hearsGenres: true, hearsUnplayed: false)
    #expect(fewer.map(\.song) == items.map(\.song) && fewer.prefix(5) == items.prefix(5))
    #expect(fewer.suffix(2).allSatisfy { $0.jobs == [.analysis, .instruments, .intro] })
    // Without the model, a song that only lacks a vibe has nothing left to do.
    #expect(!IdleQueue.items(songs, examples: [], hearsVibes: false, hearsGenres: true, hearsUnplayed: true).contains { $0.song == "unheard" || $0.jobs.contains(.vibe) })
    #expect(IdleQueue.items([songs[6]], examples: [], hearsVibes: true, hearsGenres: true, hearsUnplayed: true).isEmpty)

    // Once everything else is done, only the intro is left, unless the song is too short for a set.
    var opener = songs[6]
    opener.introVersion = nil
    func jobs(_ song: Track) -> [Set<SongChecker.Job>] { IdleQueue.items([song], examples: [], hearsVibes: true, hearsGenres: true, hearsUnplayed: true).map(\.jobs) }
    #expect(jobs(opener) == [[.intro]])
    opener.duration = 60
    #expect(jobs(opener).isEmpty)

    // Songs are listened to for their genre whatever their tag says, but not without that model.
    var tagged = songs[6]
    (tagged.genre, tagged.genreVersion) = ("House", nil)
    var untagged = tagged
    untagged.genre = "Electronic"
    func genreJobs(_ song: Track, hearsGenres: Bool) -> [Set<SongChecker.Job>] {
        IdleQueue.items([song], examples: [], hearsVibes: true, hearsGenres: hearsGenres, hearsUnplayed: true).map(\.jobs)
    }
    #expect(genreJobs(tagged, hearsGenres: true) == [[.genre]] && genreJobs(untagged, hearsGenres: true) == [[.genre]] && genreJobs(untagged, hearsGenres: false).isEmpty)

    // A file that was edited keeps its history and results until it is done again.
    var edited = track("done", bpm: nil, key: nil), old = songs[6]
    old.instruments = [.saxophone]
    old.ending = SongEdge(bpm: 90, key: nil)
    old.secondKey = SecondKey(key: songs[6].detectedKey!, chance: 0.3)
    edited.keepHistory(from: old)
    #expect(edited.instruments == [.saxophone] && edited.instrumentsVersion == 0 && edited.needsInstruments)
    #expect(edited.secondKey == old.secondKey && edited.ending?.bpm == 90 && edited.lastPlayed == songs[6].lastPlayed && edited.detectedBPM == 100 && edited.detectedKey == songs[6].detectedKey)
    #expect(edited.vibeVersion == 0 && edited.needsVibe && edited.analysisVersion == 0 && edited.needsAnalysis)
}

@Test func libraryGroups() async {
    var songs = [track("/m/1", bpm: 1, key: nil), track("/m/2", bpm: 1, key: nil), track("/m/3", bpm: 1, key: nil)]
    songs[0].artist = "The Knife"; songs[1].artist = "Knife feat. Robyn"; songs[2].artist = "Air"
    songs[0].title = "Pass This On"; songs[1].title = "Pass This On (Radio Edit)"
    songs[0].album = "Deep Cuts"; songs[1].album = "Deep cuts"
    let groups = await LibraryGroups(Dictionary(uniqueKeysWithValues: songs.map { ($0.path, $0) }))
    #expect(groups.artists.map(\.name) == ["Air", "The Knife"] && groups.artists.map(\.trackCount) == [1, 2])
    #expect(groups.byArtist["knife"] == ["/m/1", "/m/2"] && groups.albums.map(\.tracks.count) == [2])
    #expect(groups.bySong[SongName.key(title: "Pass this on", artist: "The Knife")] == ["/m/1", "/m/2"])
}

@Test func instruments() throws {
    // A solo in a tenth of the song is enough; one stray moment isn't, however sure.
    let quiet = [Instrument: Double](), solo = [Instrument.saxophone: 0.9], stray = [Instrument.flute: 1.0]
    let windows = Array(repeating: solo, count: 10) + [stray] + Array(repeating: quiet, count: 89)
    #expect(InstrumentFinder.present(in: windows) == [.saxophone])
    #expect(InstrumentFinder.present(in: [solo]) == [.saxophone] && InstrumentFinder.present(in: []).isEmpty)
    func named(_ word: String) -> [Instrument] { Instrument.allCases.filter { $0.matches(word) } }
    #expect(named("Voice") == [.vocals] && named("sax") == [.saxophone] && named("ice").isEmpty)
    #expect(named("keys") == [.piano, .electricPiano, .organ, .synth])
    // Every sound asked for is one the classifier knows.
    let known = try Set(SNClassifySoundRequest(classifierIdentifier: .version1).knownClassifications)
    #expect(Instrument.allCases.flatMap(\.sounds).filter { !known.contains($0) } == [])
    // Songs saved before this existed still load.
    let saved = try JSONEncoder().encode(track("a", bpm: 1, key: nil))
    #expect(try JSONDecoder().decode(Track.self, from: saved).needsInstruments)
}

@Test func instrumentsInAFile() async throws {
    let url = FileManager.default.temporaryDirectory.appending(path: "\(UUID()).wav")
    defer { try? FileManager.default.removeItem(at: url) }
    let format = AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 1)!
    let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 44_100 * 7)!
    buffer.frameLength = buffer.frameCapacity
    try AVAudioFile(forWriting: url, settings: format.settings).write(from: buffer)
    #expect(try await InstrumentFinder.instruments(in: url).isEmpty)
    await #expect(throws: (any Error).self) { try await InstrumentFinder.instruments(in: url.appending(path: "missing")) }
}

@Test func shortClipsAreRepeated() {
    let filled = VibeListener.fill([Float](repeating: 1, count: 200_000))
    #expect(filled.count == 480_000 && filled[399_999] == 1 && filled[400_000] == 0)
}

@Test func musicLinks() throws {
    let page = URL(string: "https://moderat.bandcamp.com/track/a-new-error")!, fake = URL(string: "https://notbeatport.com/x")!
    let buy = MusicLink.forSong(title: "Drum & Bass? (Remastered)", artist: "A/B feat. C", pages: [fake, page]).buy
    #expect(buy.first?.url == page && buy.first?.isExact == true)
    let beatport = try #require(buy.first { $0.service == "Beatport" })
    #expect(!beatport.isExact && beatport.url.absoluteString == "https://www.beatport.com/search/tracks?q=A%2FB%20Drum%20%26%20Bass%3F")
    #expect(MusicLink.forSong(title: "a", artist: "b", pages: []).listen.map(\.service) == ["YouTube", "Spotify", "Apple Music", "Deezer", "SoundCloud"])
    let tidal = URL(string: "https://tidal.com/track/1")!
    #expect(MusicLink.forSong(title: "a", artist: "b", pages: [tidal]).listen.last?.url == tidal)

    let locale = Locale(identifier: "en_GB")
    #expect(["1994-08-22", "2002-12", "1998"].map { SongInfo(released: $0).releaseDate(locale: locale) } == ["22 August 1994", "December 2002", "1998"])
    // The first answer wins, and the second fills its gaps.
    var info = SongInfo(album: "Dummy", released: "1994-08-22")
    info.fill(from: SongInfo(album: "Best of", bpm: 120, pages: [tidal]))
    #expect(info.album == "Dummy" && info.bpm == 120 && info.pages == [tidal])

    let releases = try JSONDecoder().decode([MusicBrainz.Release].self, from: Data("""
        [{"id": "1", "title": "Hits", "date": "1990", "status": "Official", "release-group": {"primary-type": "Album", "secondary-types": ["Compilation"]}},
         {"id": "2", "title": "Reissue", "date": "2004", "status": "Official", "release-group": {"primary-type": "Album", "secondary-types": []}},
         {"id": "3", "title": "Album", "date": "1994-08", "status": "Official", "release-group": {"primary-type": "Album"}},
         {"id": "4", "title": "Undated", "date": "", "status": "Official", "release-group": {"primary-type": "Album"}},
         {"id": "5", "title": "Bootleg", "date": "1993", "status": "Bootleg", "release-group": null}]
        """.utf8))
    #expect(MusicBrainz.Release.original(releases)?.title == "Album")
}

@Test func artistInfo() throws {
    let info = try JSONDecoder().decode(MusicBrainz.ArtistRecord.self, from: Data("""
        {"id": "x", "type": "Group", "disambiguation": "", "area": {"name": "United Kingdom"}, "begin-area": {"name": "Bristol"},
         "life-span": {"begin": "1991-05", "end": null}, "genres": [{"name": "dub", "count": 1}, {"name": "trip hop", "count": 9}],
         "relations": [{"type": "official homepage", "ended": false, "url": {"resource": "https://web.archive.org/web/1/http://old.example"}},
                       {"type": "official homepage", "ended": false, "url": {"resource": "http://band.example/"}},
                       {"type": "discogs", "ended": true, "url": {"resource": "https://www.discogs.com/artist/1"}},
                       {"type": "purchase for download", "ended": false, "url": {"resource": "https://itunes.apple.com/us/artist/id2"}},
                       {"type": "founder", "ended": false}]}
        """.utf8)).info
    #expect(info.note == nil && info.origin == "Bristol, United Kingdom" && info.began == "1991" && info.ended == nil && !info.isPerson)
    #expect(info.genres == ["trip hop", "dub"] && info.website?.host() == "band.example")
    let links = MusicLink.forArtist("Sigur Rós", pages: info.pages)
    #expect(links.listen.filter(\.isExact).map(\.service) == ["Apple Music"])
    #expect(links.buy.first { $0.service == "Discogs" }?.url.absoluteString == "https://www.discogs.com/search/?type=artist&q=Sigur%20R%C3%B3s")
}

@Test func songNames() {
    let key = SongName.key(title: "Teardrop", artist: "Massive Attack")
    #expect(SongName.key(title: "Teardrop (2019 Remastered)", artist: "Massive Attack") == key)
    #expect(SongName.key(title: "Teardrop - Remastered 2019", artist: "Massive Attack feat. Liz") == key)
    #expect(SongName.key(title: "Teardrop [feat. Elizabeth Fraser]", artist: "Massive Attack") == key)
    #expect(SongName.key(title: "Teardrop (Original Mix)", artist: "Massive Attack") == key)
    #expect(SongName.key(title: "Teardrop (Mad Professor Remix)", artist: "Massive Attack") != key)
}

@Test func librarySimilarityPrefersAgreement() {
    let ranked = LibrarySimilarity.rank(sound: ["x", "y"], listeners: ["y"], artists: ["z"])
    #expect(ranked.first?.id == "y" && ranked.first?.reasons == [.listeners, .sound])
    #expect(Set(ranked.map(\.id)) == ["x", "y", "z"])
}

@Test func albumGrouping() {
    func song(_ path: String, _ artist: String, _ album: String?, by albumArtist: String? = nil, _ number: Int? = nil) -> Track {
        Track(path: path, fileSize: 0, modified: .distantPast, title: path, artist: artist, albumArtist: albumArtist,
              album: album, trackNumber: number, duration: 60)
    }
    let albums = Album.group([
        song("/m/2.mp3", "Air feat. Beth Hirsch", "Moon Safari", 2), song("/m/10.mp3", "Air", "Moon Safari", by: "AIR", 10),
        song("/m/1.mp3", "Air", "moon safari", 1), song("/m/x.mp3", "Air", "Moon Safari"),
        // Same name, different artists: two albums, even in one folder.
        song("/m/q.mp3", "Queen", "Greatest Hits", 1), song("/m/a.mp3", "ABBA", "Greatest Hits", 1),
        // No album artist, three artists, two disc folders: one compilation in disc order.
        song("/c/CD 2/1.mp3", "D", "Mix", 1), song("/c/CD1/1.mp3", "E", "Mix", 1), song("/c/CD1/2.mp3", "F", "Mix", 2),
        song("/v/1.mp3", "G", "Tagged", by: "Various Artists", 1), song("/v/2.mp3", "H", "Tagged", by: "Various Artists", 2),
        song("/m/none.mp3", "Air", nil),
    ])
    #expect(albums.map(\.artist) == ["ABBA", "Air", "Queen", "Various Artists", "Various Artists"])
    #expect(albums[1].tracks.map(\.path) == ["/m/1.mp3", "/m/2.mp3", "/m/10.mp3", "/m/x.mp3"])
    #expect(albums[3].tracks.map(\.path) == ["/c/CD1/1.mp3", "/c/CD1/2.mp3", "/c/CD 2/1.mp3"])
    #expect(albums[4].title == "Tagged" && albums[4].isCompilation && albums[4].duration == 120)
}

@Test func albumsByArtist() async {
    func song(_ path: String, _ artist: String, _ album: String?, by albumArtist: String? = nil, year: Int? = nil) -> Track {
        Track(path: path, fileSize: 0, modified: .distantPast, title: path, artist: artist, albumArtist: albumArtist,
              album: album, year: year, duration: 60)
    }
    let songs = [
        song("/1", "Air", "Talkie Walkie", year: 2004), song("/2", "Air feat. Beth Hirsch", "Moon Safari", by: "AIR", year: 1998),
        // On others' albums: a compilation and a DJ's mix.
        song("/3", "Air", "Tagged", by: "Various Artists", year: 1990), song("/4", "Air", "A Mix", by: "A DJ", year: 1990),
        song("/5", "Queen", "Jazz", year: 1978), song("/6", "ABBA", nil),
    ]
    let albums = await LibraryGroups(Dictionary(uniqueKeysWithValues: songs.map { ($0.path, $0) })).albumsByArtist
    #expect(albums["air"]?.map(\.title) == ["Moon Safari", "Talkie Walkie", "A Mix", "Tagged"])
    #expect(albums[ArtistName.normalize("A DJ")]?.map(\.title) == ["A Mix"])
    #expect(albums["queen"]?.map(\.title) == ["Jazz"] && albums["abba"] == nil)
}

/// Silent MPEG-1 Layer III frames at 44.1 kHz: 128 kbps is 417 bytes and about 26 ms each.
private func mp3(_ frames: Int, _ rate: UInt8 = 0x90, declaring declared: UInt32? = nil) -> [UInt8] {
    let length = rate == 0x90 ? 417 : 1044
    let frame = [0xff, 0xfb, rate, 0x04] + [UInt8](repeating: 0, count: length - 4)
    var first: [UInt8] = []
    if let declared {
        first = frame
        first.replaceSubrange(36..<48, with: Array("Xing".utf8) + [0, 0, 0, 1] + (0..<4).map { UInt8(truncatingIfNeeded: declared >> (24 - 8 * $0)) })
    }
    return first + [[UInt8]](repeating: frame, count: frames).joined()
}

@Test func fileInspection() async throws {
    let url = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).mp3")
    defer { try? FileManager.default.removeItem(at: url) }
    func inspect(_ bytes: [UInt8]) async throws -> FileInspector.Report {
        try Data(bytes).write(to: url)
        return try await FileInspector.inspect(url)
    }
    // Tags on either side aren't sound, even with something like a frame in them.
    let tag: [UInt8] = Array("ID3".utf8) + [3, 0, 0, 0, 0, 1, 0, 0xff, 0xfb, 0x90, 0x04] + [UInt8](repeating: 1, count: 124)
    let fine = try await inspect(tag + mp3(400, declaring: 400) + Array("TAG".utf8) + [UInt8](repeating: 32, count: 125))
    #expect(fine == .init(format: AudioFormat(codec: .mp3, kbps: 128, sampleRate: 44100), damage: nil))
    #expect(fine.format?.quality == .low && fine.format?.label == "128 kbps MP3")
    let mixed = try await inspect(mp3(200) + mp3(200, 0xe0)).format
    #expect(mixed?.isVariable == true && mixed?.kbps == 224 && mixed?.quality == .high)

    let short = try await inspect(mp3(400, declaring: 800)).damage
    #expect(short?.kind == .cutShort && abs((short?.seconds ?? 0) - 10.4) < 0.1)
    #expect(try await inspect(mp3(400, declaring: 500)).damage == nil)
    let junk = [UInt8](repeating: 0x55, count: 48_000)
    let broken = try await inspect(mp3(200) + junk + mp3(200)).damage
    #expect(broken?.kind == .broken && abs((broken?.seconds ?? 0) - 3) < 0.1)
    // Everything that should be there is, so the junk does no harm. Nor does some padding, but a lot is sound that was lost.
    #expect(try await inspect(mp3(200, declaring: 400) + junk + mp3(200)).damage == nil)
    #expect(try await inspect(mp3(400) + [UInt8](repeating: 0, count: 60_000)).damage == nil)
    #expect(try await inspect(mp3(400) + [UInt8](repeating: 0, count: 600_000)).damage?.kind == .cutShort)
    #expect(try await inspect(Array("not music".utf8)).damage == Damage(kind: .unplayable))
    try FileManager.default.removeItem(at: url)
    await #expect(throws: (any Error).self) { try await FileInspector.inspect(url) }
}

@Test func healthReport() async {
    func song(_ path: String, _ title: String, _ format: AudioFormat? = nil, _ damage: Damage? = nil, seconds: Double = 200, genre: String? = "House", album: String? = "A") -> Track {
        var song = Track(path: path, fileSize: 0, modified: .distantPast, title: title, artist: "X", album: album, genre: genre, year: 2000, duration: seconds)
        (song.format, song.damage, song.inspectionVersion) = (format, damage, format == nil ? nil : FileInspector.version)
        return song
    }
    let low = AudioFormat(codec: .mp3, kbps: 191, sampleRate: 44100), high = AudioFormat(codec: .mp3, kbps: 192, sampleRate: 44100)
    let flac = AudioFormat(codec: .flac, kbps: 900, sampleRate: 44100, bitDepth: 16)
    var undecoded = song("/g", "Odd", low)
    undecoded.analysisError = "Could not decode: Cannot Decode"
    var silent = song("/h", "Quiet", high)
    silent.analysisError = AnalysisError.silent.errorDescription
    let songs = [
        // The damaged FLAC is a worse copy than either MP3; the longer one is another version.
        song("/a", "One", low), song("/b", "One", high, seconds: 201), song("/c", "One", flac, Damage(kind: .cutShort, seconds: 3), seconds: 199), song("/d", "One", flac, seconds: 300),
        song("/e", "Two", high, Damage(kind: .broken, seconds: 60), genre: nil, album: ""), song("/f", "Two again"), undecoded, silent,
        song("/i", "[silence]", high), song("/j", "[silence]", high),
    ]
    let tracks = Dictionary(uniqueKeysWithValues: songs.map { ($0.path, $0) })
    let report = HealthReport(tracks, bySong: await LibraryGroups(tracks).bySong)
    #expect(report.songs[.damaged] == ["/e", "/c", "/g"] && report.inspected == 9)
    #expect(report.songs[.duplicates] == ["/b", "/a", "/c"] && report.copies["/a"] == ["/b", "/c"] && report.copies["/d"] == nil)
    #expect(report.songs[.low] == ["/a", "/g"] && report.songs[.lossless] == ["/c", "/d"])
    #expect(report.songs[.missingTags] == ["/e"] && tracks["/e"]?.missingTags == ["album", "genre"])
    #expect(Damage(kind: .cutShort, seconds: 3).explanation == "The file ends 3 seconds before it should.")
}

@Test func artColors() throws {
    /// Vertical stripes with these widths.
    func cover(_ stripes: [(RGB, Int)]) -> CGImage {
        let context = CGContext(data: nil, width: 100, height: 100, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        var x = 0
        for (color, width) in stripes {
            context.setFillColor(CGColor(srgbRed: color.red, green: color.green, blue: color.blue, alpha: 1))
            context.fill([CGRect(x: x, y: 0, width: width, height: 100)])
            x += width
        }
        return context.makeImage()!
    }
    let navy = RGB(red: 0.05, green: 0.1, blue: 0.4), orange = RGB(red: 0.9, green: 0.5, blue: 0.1), gray = RGB(red: 0.5, green: 0.5, blue: 0.5)
    let two = try #require(ArtColors(cover([(navy, 70), (gray, 10), (orange, 20)])))
    #expect(two.main.blue > two.main.red && two.second.red > two.second.blue)
    // Yellow would turn brown as text on white, so the blue is used instead.
    let sunny = try #require(ArtColors(cover([(RGB(red: 1, green: 0.85, blue: 0), 70), (RGB(red: 0.1, green: 0.2, blue: 0.9), 30)])))
    #expect(sunny.main.red > sunny.main.blue && sunny.accent(dark: false).blue > sunny.accent(dark: false).red)
    // A small patch on a black cover still counts, and a cover with one color uses it twice.
    let one = try #require(ArtColors(cover([(.black, 95), (orange, 5)])))
    #expect(one.main.red > one.main.blue && one.second == one.main)
    #expect(ArtColors(cover([(.black, 40), (gray, 30), (.white, 30)])) == nil)

    for place in 0..<12 {
        let color = RGB(hue: Double(place) / 12, saturation: 1, brightness: 1)
        for dark in [true, false] {
            let page = RGB.background(dark: dark)
            #expect(color.readable(on: [page]).contrast(with: page) >= 4.5)
        }
    }
    #expect(RGB(hue: 1.0 / 3, saturation: 1, brightness: 1) == RGB(red: 0, green: 1, blue: 0))
}
