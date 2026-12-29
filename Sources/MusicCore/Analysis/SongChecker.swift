import Foundation

/// Works out everything about a song in one go.
public struct SongChecker: Sendable {
    public enum Job: CaseIterable, Sendable { case analysis, instruments, vibe }

    /// What was found, for the jobs that were asked for. A job without a result is left to be tried again another time.
    public struct Findings: Sendable {
        fileprivate(set) var analysis: Result<AudioAnalysis, any Error>?
        fileprivate(set) var instruments: Result<[Instrument], any Error>?
        fileprivate(set) var heard: Result<[Float], any Error>?
        /// Whether every job worked.
        public fileprivate(set) var isComplete = true

        public var vibe: [Float]? { try? heard?.get() }

        public func apply(to track: inout Track) {
            if let analysis { track.apply(analysis) }
            if let instruments {
                track.instruments = try? instruments.get()
                track.instrumentsVersion = InstrumentFinder.version
            }
            if heard != nil { track.vibeVersion = VibeListener.version }
        }
    }

    private let listener: VibeListener?

    /// Without a listener, vibes are left for another time.
    public init(listener: VibeListener?) { self.listener = listener }

    public func check(_ url: URL, _ jobs: Set<Job>) async throws -> Findings {
        async let analysis = result(jobs.contains(.analysis)) { try await AudioAnalyzer.analyze(url: url) }
        async let instruments = result(jobs.contains(.instruments)) { try await InstrumentFinder.instruments(in: url) }
        async let heard = result(jobs.contains(.vibe) && listener != nil) { try await listener!.listen(to: url) }
        var findings = await Findings(analysis: analysis, instruments: instruments, heard: heard)
        // Stopping early is not a verdict on the file.
        try Task.checkCancellation()
        let failed = (Self.failed(findings.analysis), Self.failed(findings.instruments), Self.failed(findings.heard))
        findings.isComplete = !failed.0 && !failed.1 && !failed.2
        // Nor is its drive not being connected.
        if !findings.isComplete, !FileManager.default.isReadableFile(atPath: url.path) {
            if failed.0 { findings.analysis = nil }
            if failed.1 { findings.instruments = nil }
            if failed.2 { findings.heard = nil }
        }
        return findings
    }

    private func result<T: Sendable>(_ isWanted: Bool, _ work: @Sendable () async throws -> T) async -> Result<T, any Error>? {
        guard isWanted else { return nil }
        do { return .success(try await work()) } catch { return .failure(error) }
    }

    private static func failed<T>(_ result: Result<T, any Error>?) -> Bool {
        if case .failure = result { true } else { false }
    }
}
