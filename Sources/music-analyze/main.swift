import Foundation
import MusicCore

func edge(_ word: String, _ edge: SongEdge?) -> String {
    guard let edge else { return "" }
    return "\t\(word)" + (edge.bpm.map { " \($0) BPM" } ?? "") + (edge.key.map { " \($0.name) (\($0.camelot))" } ?? "")
}

let arguments = Array(CommandLine.arguments.dropFirst())
if arguments.count == 2, arguments[0] == "--benchmark" {
    try await Benchmark.run(manifest: URL(fileURLWithPath: arguments[1]))
} else if arguments.count == 2, arguments[0] == "--similar" {
    let report = try await SimilarityFinder.report(artist: arguments[1], knownMBID: nil, lastFM: .init())
    print("genres: \(report.genres.joined(separator: ", "))")
    for r in report.relations.prefix(6) { print("  \(r.kind): \(r.name)") }
    for a in report.similar.prefix(8) { print("  \(a.name) [\(a.sources.sorted().map(\.rawValue).joined(separator: ", "))]") }
    print("\(report.similar.count) similar, failures: \(report.failures)")
} else if arguments.count == 3, arguments[0] == "--similar-songs" {
    let report = await SimilarSongFinder.report(title: arguments[2], artist: arguments[1], lastFM: .init())
    for s in report.songs.prefix(10) { print("  \(s.title) - \(s.artist) [\(s.sources.sorted().map(\.rawValue).joined(separator: ", "))]") }
    print("\(report.songs.count) songs, failures: \(report.failures)")
} else if arguments.count >= 3, arguments[0] == "--vibe" {
    // One line of JSON per file, for comparing against the original model.
    let listener = try VibeListener(folder: URL(fileURLWithPath: arguments[1]))
    for path in arguments.dropFirst(2) {
        do {
            let line = ["path": [path], "vector": try await listener.listen(to: URL(fileURLWithPath: path))] as [String: Any]
            print(String(decoding: try JSONSerialization.data(withJSONObject: line), as: UTF8.self))
        } catch { FileHandle.standardError.write(Data("\(path): \(error.localizedDescription)\n".utf8)) }
    }
} else if arguments.count >= 2, arguments[0] == "--inspect" {
    for path in arguments.dropFirst() {
        do {
            let report = try await FileInspector.inspect(URL(fileURLWithPath: path))
            let format = report.format.map { "\($0.label)\t\($0.kbps) kbps\t\($0.sampleRate) Hz" } ?? "unknown"
            print("\(format)\t\(report.damage.map { "\($0.kind.rawValue) \($0.seconds.map { String(format: "%.1f s", $0) } ?? "")" } ?? "ok")\t\(path)")
        } catch { print("unreadable\t\(error.localizedDescription)\t\(path)") }
    }
} else if arguments.count >= 2, arguments[0] == "--intro" {
    for path in arguments.dropFirst() {
        do {
            guard let intro = try await IntroFinder.intro(in: URL(fileURLWithPath: path)) else { print("unclear\t\(path)"); continue }
            let heard = [intro.hasVocals ? "vocals" : nil, intro.hasMelody ? "melody" : nil].compactMap { $0 }
            print(String(format: "from %.1f s, beat %@, level %.2f, appeal %.2f", intro.start, intro.beat.map { String(format: "%.0f s", $0) } ?? "none", intro.level, intro.appeal)
                + "\t\(heard.joined(separator: ", "))\t\(path)")
        } catch { print("unreadable\t\(error.localizedDescription)\t\(path)") }
    }
} else if arguments.count >= 3, arguments[0] == "--mix-points" {
    // Pairs of a file and its BPM.
    for i in stride(from: 1, to: arguments.count - 1, by: 2) {
        let path = arguments[i]
        do {
            guard let bpm = Double(arguments[i + 1]), let points = try await MixPoints.find(in: URL(fileURLWithPath: path), bpm: bpm) else { print("unclear\t\t\t\(path)"); continue }
            print(String(format: "%.2f\t%.2f\tfound\t%@", points.mixIn, points.mixOut, path))
        } catch { print("unreadable\t\t\t\(path)") }
    }
} else if arguments.count == 4, arguments[0] == "--transition" {
    let (from, to) = (URL(fileURLWithPath: arguments[1]), URL(fileURLWithPath: arguments[2]))
    let a = try await AudioAnalyzer.analyze(url: from), b = try await AudioAnalyzer.analyze(url: to)
    guard let bpm = a.ending?.bpm ?? a.bpm, let other = b.opening?.bpm ?? b.bpm else { fatalError("no BPM found") }
    let transition = try await Transition.find(from: from, to: to, bpm: bpm, speed: bpm / other)
    try await TransitionMixer.write(transition, to: URL(fileURLWithPath: arguments[3]))
    print(String(format: "%.1f to %.1f BPM, speed %.4f (from %.4f), from %.2f s, in at %.2f s for %.1f s, second from %.2f s, fit %.2f",
                 bpm, other, transition.speed, bpm / other, transition.start, transition.lead, transition.overlap, transition.entry, transition.fit))
} else if arguments.isEmpty {
    print("usage: music-analyze <audio files…>\n       music-analyze --benchmark <manifest.json>\n       music-analyze --similar <artist>\n       music-analyze --similar-songs <artist> <title>\n       music-analyze --vibe <Models folder> <audio files…>\n       music-analyze --inspect <audio files…>\n       music-analyze --intro <audio files…>\n       music-analyze --mix-points <audio file> <BPM> …\n       music-analyze --transition <first song> <second song> <output.wav>")
} else {
    for path in arguments {
        let name = URL(fileURLWithPath: path).lastPathComponent
        do {
            let r = try await AudioAnalyzer.analyze(url: URL(fileURLWithPath: path))
            print("\(name)\t\(r.bpm.map { "\($0)" } ?? "–") BPM\t\(r.key.map { "\($0.name) (\($0.camelot))" } ?? "–")" + edge("starts", r.opening) + edge("ends", r.ending))
        } catch {
            print("\(name)\t\(error.localizedDescription)")
        }
    }
}
