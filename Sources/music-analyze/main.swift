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
} else if arguments.isEmpty {
    print("usage: music-analyze <audio files…>\n       music-analyze --benchmark <manifest.json>\n       music-analyze --similar <artist>\n       music-analyze --similar-songs <artist> <title>\n       music-analyze --vibe <Models folder> <audio files…>\n       music-analyze --inspect <audio files…>")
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
