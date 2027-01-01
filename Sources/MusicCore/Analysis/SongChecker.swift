import Foundation

/// Works out everything about a song in one go.
public struct SongChecker: Sendable {
    public enum Job: CaseIterable, Sendable { case analysis, instruments, vibe, genre, intro }

    /// What was found, for the jobs that were asked for. A job without a result is left to be tried again another time.
    public struct Findings: Sendable {
        fileprivate(set) var analysis: Result<AudioAnalysis, any Error>?
        fileprivate(set) var instruments: Result<[Instrument], any Error>?
        fileprivate(set) var heard: Result<[Float], any Error>?
        fileprivate(set) var styles: Result<[StyleGuess], any Error>?
        fileprivate(set) var intro: Result<SongIntro?, any Error>?
        /// The jobs that didn't work, and why the first of them didn't.
        public fileprivate(set) var failed: Set<Job> = []
        public fileprivate(set) var reason: String?
        public var isComplete: Bool { failed.isEmpty }

        public var vibe: [Float]? { try? heard?.get() }

        public func apply(to track: inout Track) {
            if let analysis { track.apply(analysis) }
            if let instruments {
                track.instruments = try? instruments.get()
                track.instrumentsVersion = InstrumentFinder.version
            }
            if let intro {
                track.intro = (try? intro.get()) ?? nil
                track.introVersion = IntroFinder.version
            }
            if heard != nil { track.vibeVersion = VibeListener.version }
            if let styles {
                track.styles = try? styles.get()
                track.genreVersion = GenreListener.version
            }
        }
    }

    private let listener: VibeListener?
    private let genreListener: GenreListener?

    /// Without its listener, a vibe or genre is left for another time.
    public init(listener: VibeListener?, genreListener: GenreListener? = nil) {
        self.listener = listener
        self.genreListener = genreListener
    }

    public func check(_ url: URL, _ jobs: Set<Job>) async throws -> Findings {
        async let analysis = result(jobs.contains(.analysis)) { try await AudioAnalyzer.analyze(url: url) }
        async let instruments = result(jobs.contains(.instruments)) { try await InstrumentFinder.instruments(in: url) }
        async let heard = result(jobs.contains(.vibe) && listener != nil) { try await listener!.listen(to: url) }
        async let styles = result(jobs.contains(.genre) && genreListener != nil) { try await genreListener!.listen(to: url) }
        async let intro = result(jobs.contains(.intro)) { try await IntroFinder.intro(in: url) }
        var findings = await Findings(analysis: analysis, instruments: instruments, heard: heard, styles: styles, intro: intro)
        // Stopping early is not a verdict on the file.
        try Task.checkCancellation()
        let errors = [(Job.analysis, Self.error(findings.analysis)), (.instruments, Self.error(findings.instruments)), (.vibe, Self.error(findings.heard)),
                      (.genre, Self.error(findings.styles)), (.intro, Self.error(findings.intro))]
        findings.failed = Set(errors.filter { $0.1 != nil }.map(\.0))
        findings.reason = errors.lazy.compactMap(\.1).first.map { CheckReport.reason(for: $0, at: url) }
        // Nor is its drive not being connected.
        if !findings.isComplete, !FileManager.default.isReadableFile(atPath: url.path) {
            if findings.failed.contains(.analysis) { findings.analysis = nil }
            if findings.failed.contains(.instruments) { findings.instruments = nil }
            if findings.failed.contains(.vibe) { findings.heard = nil }
            if findings.failed.contains(.genre) { findings.styles = nil }
            if findings.failed.contains(.intro) { findings.intro = nil }
        }
        return findings
    }

    private func result<T: Sendable>(_ isWanted: Bool, _ work: @Sendable () async throws -> T) async -> Result<T, any Error>? {
        guard isWanted else { return nil }
        do { return .success(try await work()) } catch { return .failure(error) }
    }

    private static func error<T>(_ result: Result<T, any Error>?) -> (any Error)? {
        if case .failure(let error) = result { error } else { nil }
    }
}
