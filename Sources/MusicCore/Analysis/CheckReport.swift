import AVFoundation
import Foundation

/// The songs that a check couldn't fully work out, and why, in words for the user.
public struct CheckReport: Sendable {
    public struct Failure: Sendable {
        public let song: Track
        /// A sentence without its full stop, such as "The song is silent".
        public let reason: String
        public let missing: Set<SongChecker.Job>

        public init(song: Track, reason: String, missing: Set<SongChecker.Job>) {
            (self.song, self.reason, self.missing) = (song, reason, missing)
        }
    }

    public var failures: [Failure] = []
    public init() {}

    /// The song, if there was only one.
    public var onlySong: Track? { failures.count == 1 ? failures[0].song : nil }

    public var title: String {
        onlySong.map { "“\($0.title)” couldn’t be fully checked" } ?? "\(failures.count.formatted()) songs couldn’t be fully checked"
    }

    public var message: String {
        if let failure = failures.first, failures.count == 1 {
            let missing = Self.names(failure.missing), isAll = failure.missing.isSuperset(of: SongChecker.jobs(for: failure.song))
            let place = [failure.song.artist, failure.song.album ?? ""].filter { !$0.isEmpty }.joined(separator: " – ")
            return "\(failure.reason), so its \(missing) couldn’t be found.\(isAll ? "" : " Everything else was checked.")"
                + (place.isEmpty ? "" : "\n\n\(place)")
        }
        // Many songs often fail for the same reason, such as a drive that isn't connected.
        let groups = Dictionary(grouping: failures) { "\($0.reason) (no \(Self.names($0.missing, or: true)))" }
        let sorted = groups.sorted { ($1.value.count, $0.key) < ($0.value.count, $1.key) }
        var parts = sorted.prefix(4).map { reason, failures in
            let names = failures.prefix(5).map { "“\($0.song.title)” by \($0.song.artist)" }
            let more = failures.count - names.count
            return "\(reason):\n" + (names + (more > 0 ? ["and \(more.formatted()) more"] : [])).joined(separator: "\n")
        }
        let left = sorted.dropFirst(4).reduce(0) { $0 + $1.value.count }
        if left > 0 { parts.append("And \(left.formatted()) more for other reasons.") }
        return parts.joined(separator: "\n\n")
    }

    private static func names(_ jobs: Set<SongChecker.Job>, or: Bool = false) -> String {
        SongChecker.Job.allCases.filter(jobs.contains).flatMap { job in
            switch job {
            case .analysis: ["BPM", "key"]
            case .instruments: ["instruments"]
            case .vibe: ["vibe"]
            case .genre: ["genre"]
            }
        }.formatted(.list(type: or ? .or : .and).locale(Locale(identifier: "en_US")))
    }

    static func reason(for error: any Error, at url: URL) -> String {
        if !FileManager.default.isReadableFile(atPath: url.path) {
            let parts = url.pathComponents
            if parts.count > 2, parts[1] == "Volumes", !FileManager.default.fileExists(atPath: "/Volumes/\(parts[2])") {
                return "The drive “\(parts[2])” isn’t connected"
            }
            return FileManager.default.fileExists(atPath: url.path) ? "VibeCheck isn’t allowed to read the file"
                : "The file has been moved, renamed or deleted"
        }
        switch error {
        case AnalysisError.silent: return "The song is silent"
        case AnalysisError.tooShort: return "The song is too short"
        case AnalysisError.noAudio: return "The file has no audio in it"
        case AnalysisError.decodeFailed(let why): return "The file may be damaged (\(why))"
        case let error as NSError where error.domain == AVFoundationErrorDomain: return "The file may be damaged (\(error.localizedDescription))"
        default:
            let text = error.localizedDescription
            return text.hasSuffix(".") ? String(text.dropLast()) : text
        }
    }
}
