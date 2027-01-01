import AppKit
import MusicCore
import Observation
import SwiftUI
import UniformTypeIdentifiers

enum VibeNaming: Equatable {
    case new(from: [Track.ID]), rename(CustomVibe)
}

@MainActor @Observable
final class LibraryModel {
    private(set) var folders: [String] = []
    var artists: [ArtistEntry] { groups.artists }
    var albums: [Album] { groups.albums }
    var genres: [GenreEntry] { groups.genres }
    private var groups = LibraryGroups()
    /// What could be better about the files.
    private(set) var health = HealthReport()
    /// The songs shown in the table, after search and sort.
    private(set) var visibleTracks: [Track] = [] { didSet { listVersion += 1 } }
    private(set) var listVersion = 0
    private(set) var trackCount = 0
    private(set) var isScanning = false
    private(set) var analysisDone = 0
    private(set) var analysisTotal = 0
    private(set) var progressName = ""
    private(set) var unreadableFolders: [String] = []
    var errorMessage: String?
    /// Songs the last vibe check couldn't work out, for an alert.
    var checkReport: CheckReport?

    var searchText = "" { didSet { if searchText != oldValue { listRefresher.now() } } }
    var sortOrder: [TrackComparator] = [TrackComparator(.artist)] { didSet { listRefresher.now() } }
    var preferTags = UserDefaults.standard.object(forKey: "preferTags") as? Bool ?? true {
        didSet { UserDefaults.standard.set(preferTags, forKey: "preferTags"); listRefresher.now() }
    }

    /// What songs in the table must have, besides what is searched for.
    var filter = SongFilter() { didSet { if filter != oldValue { listRefresher.now() } } }
    /// How many songs might fit the filter, but can't be judged because they haven't been checked.
    private(set) var uncheckedCount = 0

    private var tracks: [Track.ID: Track] = [:] { didSet { tracksVersion += 1 } }
    @ObservationIgnored private var tracksVersion = 0
    /// Every song in the table's order, before searching, and what that order was made from.
    @ObservationIgnored private var sorted: (tracks: [Track], version: Int, order: [TrackComparator])?
    // Working these out for a large library takes a moment, so it happens away from the main thread.
    @ObservationIgnored private lazy var listRefresher = Refresher { [weak self] in await self?.updateList() }
    @ObservationIgnored private lazy var groupRefresher = Refresher { [weak self] in await self?.updateGroups() }
    @ObservationIgnored private lazy var vibeRefresher = Refresher { [weak self] in await self?.updateVibes() }
    @ObservationIgnored private let modelFolder: URL?
    /// Where the model that guesses genres is, if this copy of the app has it.
    @ObservationIgnored private let genreFolder: URL?
    @ObservationIgnored private let scales: VibeIndex.Directions
    /// Changes whenever songs or their values do, so open pages know to recompute.
    private(set) var revision = 0
    private let store: LibraryStore?
    private var work: Task<Void, Never>?
    private var isWorking = false

    var isAnalyzing: Bool { analysisDone < analysisTotal }

    init() {
        let environment = ProcessInfo.processInfo.environment
        let ownFolder = environment["VIBECHECK_DATA"].map { URL(fileURLWithPath: $0) }
        let database = (ownFolder ?? URL.applicationSupportDirectory.appending(path: "VibeCheck")).appending(path: "library.sqlite")
        let folder = environment["VIBECHECK_MODELS"].map { URL(fileURLWithPath: $0) }
            ?? Bundle.main.resourceURL?.appending(path: "Models")
        modelFolder = folder.flatMap { FileManager.default.fileExists(atPath: $0.appending(path: "CLAP.mlmodelc").path) ? $0 : nil }
        genreFolder = folder.flatMap { GenreListener.exists(in: $0) ? $0 : nil }
        scales = modelFolder.flatMap { try? VibeIndex.directions(in: $0) } ?? [:]
        do {
            if ownFolder == nil { try LibraryStore.copy(from: EarlierName.database, to: database) }
            store = try LibraryStore(url: database)
        } catch {
            store = nil
            errorMessage = error.localizedDescription
        }
        Task { await load() }
    }

    func track(_ id: Track.ID) -> Track? { tracks[id] }
    func contains(artistID: String) -> Bool { groups.byArtist[artistID] != nil }

    // MARK: Folders

    private func load() async {
        guard let store else { return }
        do {
            folders = try await store.folders()
            customVibes = try await store.vibes().sorted(by: Self.byName)
            wanted = try await store.wanted()
            let saved = try await store.tracks()
            tracks = await Task.detached { Dictionary(saved.map { ($0.path, $0) }, uniquingKeysWith: { $1 }) }.value
            libraryChanged()
            vibeRefresher.now()
            rescan()
            workWhenIdle()
        } catch { errorMessage = error.localizedDescription }
    }

    func chooseFolders() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = true
        panel.prompt = "Add"
        panel.message = "Choose folders that contain music. Your files are never changed."
        if panel.runModal() == .OK { addFolders(panel.urls) }
    }

    func addFolders(_ urls: [URL]) {
        let paths = urls.filter(\.hasDirectoryPath).map(FolderScanner.canonicalPath).filter { !folders.contains($0) }
        guard !paths.isEmpty else { return }
        folders = (folders + paths).sorted()
        rescan { store in for path in paths { try await store.addFolder(path) } }
    }

    func removeFolder(_ path: String) {
        folders.removeAll { $0 == path }
        // Keep songs that another listed folder still covers.
        let orphans = tracks.keys.filter { track in !folders.contains { track.hasPrefix($0 + "/") } }
        for orphan in orphans { tracks[orphan] = nil }
        libraryChanged()
        rescan { store in
            try await store.removeFolder(path)
            try await store.deleteTracks(orphans)
        }
    }

    // MARK: Scan

    /// Restarts the scan. `first` runs once any earlier scan has fully stopped.
    func rescan(first: (@Sendable (LibraryStore) async throws -> Void)? = nil) {
        guard let store else { return }
        let previous = work
        previous?.cancel()
        let idleWork = idleWork
        idleWork?.cancel()
        isWorking = true
        work = Task {
            await previous?.value
            await idleWork?.value
            defer { if !Task.isCancelled { isWorking = false } }
            do {
                // Must run even if a newer scan has already superseded this one.
                try await first?(store)
                try Task.checkCancellation()
                try await scan(store)
            } catch is CancellationError {
            } catch { errorMessage = error.localizedDescription }
        }
    }

    private func scan(_ store: LibraryStore) async throws {
        isScanning = true
        defer { isScanning = false }
        let folders = folders
        let listing = await Task.detached(priority: .utility) { FolderScanner.list(folders: folders) }.value
        try Task.checkCancellation()
        unreadableFolders = listing.unreadable

        let present = Set(listing.files.map(\.path))
        let gone = tracks.keys.filter { !present.contains($0) && listing.confirmsMissing($0) }
        if !gone.isEmpty {
            for path in gone { tracks[path] = nil }
            try await store.deleteTracks(gone)
            vibeRefresher.now()
        }

        let changed = listing.files.filter { file in
            guard let known = tracks[file.path] else { return true }
            return known.fileSize != file.size || known.modified != file.modified
        }
        for start in stride(from: 0, to: changed.count, by: 64) {
            let batch = Array(changed[start..<min(start + 64, changed.count)])
            var read = await withTaskGroup(of: Track.self) { group in
                for file in batch { group.addTask(priority: .utility) { await TagReader.read(file) } }
                var results: [Track] = []
                for await track in group { results.append(track) }
                return results
            }
            try Task.checkCancellation()
            for i in read.indices { if let old = tracks[read[i].path] { read[i].keepHistory(from: old) } }
            try await store.save(read)
            for track in read { tracks[track.path] = track }
            trackCount = tracks.count
            listRefresher.occasionally()
            groupRefresher.occasionally()
        }
        libraryChanged()
        inspectFiles()
    }

    // MARK: Inspection

    @ObservationIgnored private var inspection: Task<Void, Never>?

    /// Reads through files that haven't been yet, for their format and any damage. Doesn't wait for the Mac to be idle, as it takes
    /// little more than reading them: about two minutes for 45,000 songs on an internal drive.
    private func inspectFiles() {
        guard let store else { return }
        let previous = inspection
        previous?.cancel()
        inspection = Task {
            await previous?.value
            let pending = tracks.values.filter(\.needsInspection).sorted { $0.path < $1.path }
            // Other drives last, and fewer at once, so as not to get in the way of playing from them.
            let (far, near) = (pending.filter { $0.path.hasPrefix("/Volumes/") }, pending.filter { !$0.path.hasPrefix("/Volumes/") })
            do {
                try await inspect(near, atOnce: 4, store)
                try await inspect(far, atOnce: 2, store)
            } catch is CancellationError {
            } catch { errorMessage = error.localizedDescription }
        }
    }

    private func inspect(_ songs: [Track], atOnce: Int, _ store: LibraryStore) async throws {
        guard !songs.isEmpty else { return }
        var pending = songs[...]
        var found: [(Track, FileInspector.Report)] = []
        var lastSave = ContinuousClock.now
        defer { libraryChanged() }
        try await withThrowingTaskGroup(of: (Track, FileInspector.Report?).self) { group in
            func startNext() {
                guard let song = pending.popFirst() else { return }
                // One that can't be read now is left for the next time the folders are.
                group.addTask(priority: .utility) { (song, try? await FileInspector.inspect(song.url)) }
            }
            for _ in 0..<atOnce { startNext() }
            while let (song, report) = try await group.next() {
                // Being stopped isn't a verdict on the file.
                try Task.checkCancellation()
                if let report { found.append((song, report)) }
                if ContinuousClock.now - lastSave > .seconds(2) {
                    try await keep(found, store)
                    found = []
                    lastSave = .now
                    listRefresher.occasionally()
                    groupRefresher.occasionally()
                }
                while !Idle.hasPower { try await Task.sleep(for: .seconds(15)) }
                startNext()
            }
        }
        try await keep(found, store)
    }

    private func keep(_ found: [(Track, FileInspector.Report)], _ store: LibraryStore) async throws {
        var changed: [Track] = []
        for (song, report) in found {
            // The file may have been replaced meanwhile.
            guard var track = tracks[song.id], track.modified == song.modified, track.fileSize == song.fileSize else { continue }
            track.apply(report)
            tracks[song.id] = track
            changed.append(track)
        }
        if !changed.isEmpty { try await store.save(changed) }
    }

    /// Inspects a song whose page is open right away.
    func inspect(_ id: Track.ID) async {
        guard let store, let song = tracks[id], song.needsInspection, let report = try? await Task.detached(operation: { try await FileInspector.inspect(song.url) }).value else { return }
        do { try await keep([(song, report)], store) } catch { errorMessage = error.localizedDescription }
        libraryChanged()
    }

    func healthSongs(in group: HealthReport.Group, by order: [TrackComparator]) async -> [Track] {
        await sorted(health.songs[group] ?? [], by: order)
    }

    /// What there is to say about a song in one of the lists on the Health page.
    func healthNote(_ track: Track, in group: HealthReport.Group) -> String {
        let copies = (health.copies[track.id] ?? []).compactMap { tracks[$0] }
        switch group {
        case .damaged:
            return (track.problem?.explanation ?? "") + (copies.contains { $0.problem == nil } ? " You have another copy." : "")
        case .duplicates:
            return "Also " + copies.map { [$0.format?.label, $0.album.map { "on “\($0)”" }].compactMap { $0 }.joined(separator: " ") }.joined(separator: "; ")
        case .missingTags: return "No " + track.missingTags.formatted(.list(type: .or))
        case .misfitGenre: return "Sounds like \(track.suggestedGenres.joined(separator: ", "))"
        case .low, .high: return track.format?.label ?? ""
        case .lossless:
            return track.format.map { [$0.bitDepth.map { "\($0)-bit" }, "\((Double($0.sampleRate) / 1000).formatted()) kHz"].compactMap { $0 }.joined(separator: ", ") } ?? ""
        }
    }

    // MARK: Idle work

    /// Works out everything still to be done for each song before going on to the next.
    private func check(_ items: [IdleQueue.Item], with checker: SongChecker, _ store: LibraryStore) async throws {
        var pending = items[...]
        progressName = "Checking"
        analysisDone = 0
        analysisTotal = pending.count
        defer { analysisTotal = 0; analysisDone = 0 }
        var finished: [Track] = []
        var vibes: [Track.ID: [Float]] = [:]
        var lastSave = ContinuousClock.now

        do {
            try await withThrowingTaskGroup(of: (Track.ID, SongChecker.Findings).self) { group in
                func startNext() {
                    guard let item = pending.popFirst() else { return }
                    group.addTask(priority: .utility) { (item.song, try await checker.check(URL(fileURLWithPath: item.song), item.jobs)) }
                }
                for _ in 0..<atOnce { startNext() }
                while let (path, findings) = try await group.next() {
                    try Task.checkCancellation()
                    if var track = tracks[path] {
                        findings.apply(to: &track)
                        tracks[path] = track
                        finished.append(track)
                        vibes[path] = findings.vibe
                    }
                    analysisDone += 1
                    if ContinuousClock.now - lastSave > .seconds(1) {
                        try await store.save(finished, vectors: vibes)
                        finished = []
                        vibes = [:]
                        listRefresher.occasionally()
                        groupRefresher.occasionally()
                        vibeRefresher.occasionally()
                        lastSave = .now
                    }
                    startNext()
                }
            }
        } catch {
            // Keep what was done before the interruption.
            try await store.save(finished, vectors: vibes)
            throw error
        }
        try await store.save(finished, vectors: vibes)
    }

    /// Whether to go on to the vibes and genres of songs the user hasn't played, once the ones they have are done.
    var hearsUnplayed = UserDefaults.standard.object(forKey: "hearsUnplayed") as? Bool ?? true {
        didSet { UserDefaults.standard.set(hearsUnplayed, forKey: "hearsUnplayed") }
    }
    var canHearVibes: Bool { modelFolder != nil }
    var canSuggestGenres: Bool { genreFolder != nil }
    @ObservationIgnored private var idleWork: Task<Void, Never>?
    /// What there was to choose from when everything that could be done had been.
    @ObservationIgnored private var allDone: Choice?
    private struct Choice: Equatable { var version: Int, examples: Set<Track.ID>, hearsUnplayed: Bool }
    private var choice: Choice {
        Choice(version: tracksVersion, examples: Set(customVibes.flatMap(\.examples)), hearsUnplayed: hearsUnplayed)
    }

    /// Analyzes and hears songs only while nobody is using the Mac, and stops within seconds when someone is.
    private func workWhenIdle() {
        guard let store else { return }
        Task {
            // Many Macs sleep a minute after their display does, which can be before the work gets to start.
            var staysAwake: (any NSObjectProtocol)?
            while !Task.isCancelled {
                let isNeeded = Idle.hasPower && (isWorking || allDone != choice)
                if isNeeded, staysAwake == nil {
                    staysAwake = ProcessInfo.processInfo.beginActivity(options: .userInitiated, reason: "Songs are waiting to be analyzed")
                } else if !isNeeded, let activity = staysAwake {
                    ProcessInfo.processInfo.endActivity(activity)
                    staysAwake = nil
                }
                if idleWork == nil, !isWorking, Idle.isIdle, allDone != choice {
                    idleWork = Task {
                        await work(through: store)
                        idleWork = nil
                    }
                } else if let idleWork, !Idle.isIdle {
                    idleWork.cancel()
                }
                try? await Task.sleep(for: .seconds(idleWork == nil ? 15 : 1))
            }
        }
    }

    private func work(through store: LibraryStore) async {
        let tracks = tracks, choice = choice, canHearVibes = canHearVibes, canSuggestGenres = canSuggestGenres
        let items = await Task.detached(priority: .utility) {
            IdleQueue.items(tracks.values, examples: choice.examples, hearsVibes: canHearVibes, hearsGenres: canSuggestGenres, hearsUnplayed: choice.hearsUnplayed)
        }.value
        guard !Task.isCancelled else { return }
        guard !items.isEmpty else { return allDone = choice }

        defer {
            libraryChanged()
            vibeRefresher.now()
        }
        do {
            // If the model doesn't work, the rest still can.
            let (checker, problem) = await checker()
            try await check(items, with: checker, store)
            if let problem { errorMessage = problem.localizedDescription }
        } catch is CancellationError {
            return
        } catch { errorMessage = error.localizedDescription }
        // Not to be repeated, or fail again, until something changes.
        allDone = self.choice
    }

    private func checker() async -> (SongChecker, problem: (any Error)?) {
        let modelFolder = modelFolder, genreFolder = genreFolder
        return await Task.detached(priority: .utility) {
            let vibes = Result { try modelFolder.map { try VibeListener(folder: $0) } }
            let genres = Result { try genreFolder.map { try GenreListener(folder: $0) } }
            var problem: (any Error)?
            if case .failure(let error) = genres { problem = error }
            if case .failure(let error) = vibes { problem = error }
            return (SongChecker(listener: (try? vibes.get()) ?? nil, genreListener: (try? genres.get()) ?? nil), problem)
        }.value
    }

    /// How many songs to check at once. Each keeps more than one core busy, so more only take up memory; this
    /// leaves a couple of cores free so the Mac stays responsive.
    private var atOnce: Int { min(5, max(1, ProcessInfo.processInfo.activeProcessorCount - 2)) }

    // MARK: Vibe checks

    /// Songs the user asked to have checked now that haven't been yet.
    private(set) var vibeChecks: Set<Track.ID> = []
    @ObservationIgnored private var vibeCheckQueue: [Track.ID] = []
    @ObservationIgnored private var isVibeChecking = false

    /// Whether everything about a song that can be worked out has been, other than its intro, which is only for sets.
    func isChecked(_ id: Track.ID) -> Bool {
        guard let track = tracks[id] else { return false }
        return !track.needsAnalysis && !track.needsInstruments && (!track.needsVibe || !canHearVibes) && (!canSuggestGenres || !track.needsGenre)
    }

    /// Finds songs' BPM, key, instruments, vibe and genre right away, whether or not the Mac is idle and it's been done before.
    func vibeCheck(_ songs: [Track.ID]) {
        guard let store else { return }
        vibeCheckQueue += songs.filter { tracks[$0] != nil && vibeChecks.insert($0).inserted }
        guard !isVibeChecking, !vibeCheckQueue.isEmpty else { return }
        isVibeChecking = true
        Task {
            let activity = ProcessInfo.processInfo.beginActivity(options: .userInitiated, reason: "Vibe check")
            defer {
                ProcessInfo.processInfo.endActivity(activity)
                vibeCheckQueue = []
                vibeChecks = []
                isVibeChecking = false
                libraryChanged()
                vibeRefresher.now()
            }
            do {
                let (checker, problem) = await checker()
                var report = CheckReport()
                // More may be asked for just as the last one finishes.
                repeat { report.failures += try await checkNow(checker, store) } while !vibeCheckQueue.isEmpty
                if let problem {
                    errorMessage = problem.localizedDescription
                } else if !report.failures.isEmpty {
                    checkReport = report
                }
            } catch { errorMessage = error.localizedDescription }
        }
    }

    /// Works through the queue, which may grow meanwhile, and returns the songs that couldn't be fully checked.
    private func checkNow(_ checker: SongChecker, _ store: LibraryStore) async throws -> [CheckReport.Failure] {
        var failed: [CheckReport.Failure] = []
        try await withThrowingTaskGroup(of: (Track.ID, SongChecker.Findings).self) { group in
            var running = 0
            while true {
                while running < atOnce, !vibeCheckQueue.isEmpty {
                    let id = vibeCheckQueue.removeFirst(), jobs = tracks[id] == nil ? [] : Set(SongChecker.Job.allCases)
                    running += 1
                    group.addTask(priority: .userInitiated) { (id, try await checker.check(URL(fileURLWithPath: id), jobs)) }
                }
                guard let (id, findings) = try await group.next() else { break }
                running -= 1
                if var track = tracks[id] {
                    if let reason = findings.reason { failed.append(.init(song: track, reason: reason, missing: findings.failed)) }
                    findings.apply(to: &track)
                    tracks[id] = track
                    // What was heard before is kept if the file can't be read now.
                    try await store.save([track], vectors: findings.vibe.map { [id: $0] } ?? [:])
                }
                vibeChecks.remove(id)
                listRefresher.occasionally()
                groupRefresher.occasionally()
                vibeRefresher.occasionally()
            }
        }
        return failed
    }

    /// Where a song's tempo and key change. Worked out when first asked for, then kept.
    func sections(of track: Track) async throws -> SongSections {
        guard track.duration <= SectionFinder.longest else { throw SongTooLong() }
        let key = "sections \(SectionFinder.version) \(track.modified.timeIntervalSince1970) \(track.path)"
        if let known = try? await store?.cached(SongSections.self, key: key, maxAge: .infinity) { return known }
        let sections = try await SectionFinder.find(in: track.url)
        try? await store?.cache(sections, key: key)
        return sections
    }

    /// Where to mix a song in and out, and where its beats are. Worked out when first asked for, then kept.
    func mixGuide(of track: Track) async -> MixGuide? {
        guard track.duration <= SectionFinder.longest else { return nil }
        let key = "mix guide \(MixPoints.version) \(track.bpm(preferTags: false)?.value ?? 0) \(track.intro?.beat ?? -1) \(track.modified.timeIntervalSince1970) \(track.path)"
        return await keeping(key) { try await MixGuide.find(for: track) }
    }

    /// The user's own where they've set them. Nil if the song has none.
    func mixPoints(of id: Track.ID) async -> MixPoints? {
        guard let track = tracks[id] else { return nil }
        if let own = track.adjustedMix { return own }
        return await mixGuide(of: track)?.points
    }

    /// Nil goes back to those that were found.
    func setMixPoints(_ points: MixPoints?, of id: Track.ID) {
        guard var track = tracks[id], track.adjustedMix != points else { return }
        track.adjustedMix = points
        tracks[id] = track
        // Nothing that's listed goes by these.
        write { [track] in try await $0.save([track]) }
    }

    /// Whether both songs have vocals while one is mixed into the other. Nil if it can't be told.
    func vocalsClash(from: Track.ID, to: Track.ID) async -> Bool? {
        // A list asks about many songs at once, and each takes a second or two the first time.
        await listening.enter()
        defer { listening.leave() }
        guard !Task.isCancelled, let from = tracks[from], let to = tracks[to], let first = await vocals(of: from), !Task.isCancelled, let second = await vocals(of: to) else { return nil }
        return MixVocals.clash(from: from, first, to: to, second, preferTags: preferTags)
    }

    private func vocals(of track: Track) async -> MixVocals? {
        let points = await mixPoints(of: track.id)
        let place = points.map { "\($0.mixIn) \($0.mixOut)" } ?? "none \(track.bpm(preferTags: false)?.value ?? 0)"
        return await keeping("mix vocals \(MixVocals.version) \(place) \(track.modified.timeIntervalSince1970) \(track.path)") { try await MixVocals.find(for: track, points) } ?? nil
    }

    @ObservationIgnored private let listening = Gate(3)
    @ObservationIgnored private var findings: [String: Task<any Sendable, Never>] = [:]

    /// What was found before, or else what `find` does, which is then kept. Asking again meanwhile waits for the same answer.
    private func keeping<T: Codable & Sendable>(_ key: String, _ find: @escaping @Sendable () async throws -> T) async -> T? {
        if let running = findings[key] { return await running.value as? T }
        let store = store
        let task = Task<any Sendable, Never>.detached(priority: .userInitiated) {
            if let known = try? await store?.cached([T].self, key: key, maxAge: .infinity)?.first { return known }
            guard let found = try? await find() else { return Optional<T>.none }
            try? await store?.cache([found], key: key)
            return found
        }
        findings[key] = task
        let found = await task.value as? T
        findings[key] = nil
        return found
    }

    private struct SongTooLong: LocalizedError {
        var errorDescription: String? { "Songs over \(Int(SectionFinder.longest / 60)) minutes aren’t checked for changes." }
    }

    func recordPlay(of id: Track.ID) {
        guard var track = tracks[id] else { return }
        track.playCount = (track.playCount ?? 0) + 1
        track.lastPlayed = .now
        tracks[id] = track
        write { [track] in try await $0.save([track]) }
    }

    /// Songs done so far, for Settings.
    var heardCount: Int { vibes.songCount }
    /// Counting songs that are to be done again, as what was found before still stands until then.
    var analyzedCount: Int { tracks.values.count { $0.analysisVersion != nil } }
    var genresCount: Int { tracks.values.count { !$0.needsGenre } }
    var instrumentsCount: Int { tracks.values.count { !$0.needsInstruments } }
    var introsCount: Int { tracks.values.count { !$0.needsIntro } }

    // MARK: Edits

    func scaleBPM(_ ids: Set<Track.ID>, by factor: Double) {
        update(ids) { track in
            guard let bpm = track.bpm(preferTags: self.preferTags)?.value else { return }
            track.correctedBPM = bpm * factor
        }
    }

    func resetBPM(_ ids: Set<Track.ID>) { update(ids) { $0.correctedBPM = nil } }

    private func update(_ ids: Set<Track.ID>, _ change: (inout Track) -> Void) {
        var changed: [Track] = []
        for id in ids {
            guard var track = tracks[id] else { continue }
            change(&track)
            tracks[id] = track
            changed.append(track)
        }
        listRefresher.now()
        groupRefresher.now()
        write { [changed] in try await $0.save(changed) }
    }

    // MARK: Derived state

    private func libraryChanged() {
        trackCount = tracks.count
        listRefresher.now()
        groupRefresher.now()
    }

    private func updateGroups() async {
        let tracks = tracks
        (groups, health) = await Task.detached(priority: .userInitiated) {
            let groups = await LibraryGroups(tracks)
            return (groups, HealthReport(tracks, bySong: groups.bySong))
        }.value
        revision += 1
        if !filter.genres.isEmpty { listRefresher.now() }
    }

    private func updateVibes() async {
        guard let store else { return }
        let scales = scales
        do {
            let vectors = try await store.vectors()
            vibes = await Task.detached(priority: .userInitiated) { VibeIndex(vectors, scales: scales) }.value
            revision += 1
            if !filter.vibe.isEmpty { listRefresher.now() }
        } catch { errorMessage = error.localizedDescription }
    }

    private func updateList() async {
        let tracks = tracks, version = tracksVersion, preferTags = preferTags, vibes = vibes, filter = filter, genres = groups.genres, shown = visibleTracks
        let words = searchText.split(separator: " ").map { word in
            (text: String(word), instruments: Instrument.allCases.filter { $0.matches(String(word)) })
        }
        let order = sortOrder.map { comparator in
            var comparator = comparator
            comparator.preferTags = preferTags
            return comparator
        }
        let known = sorted.flatMap { $0.version == version && $0.order == order ? $0.tracks : nil }
        let (all, matches, unchecked) = await Task.detached(priority: .userInitiated) {
            let all = known ?? tracks.values.sorted { a, b in
                for comparator in order {
                    let result = comparator.compare(a, b)
                    if result != .orderedSame { return result == .orderedAscending }
                }
                return a.path < b.path
            }
            let inGenres = Set(genres.filter { filter.genres.contains($0.id) }.flatMap(\.songs))
            var unchecked = 0
            let matches = words.isEmpty && filter.isEmpty ? all : all.filter { track in
                let verdict = filter.isEmpty ? .fits : filter.check(track, preferTags: preferTags, vibes: vibes, inGenres: inGenres)
                if verdict == .doesNot { return false }
                guard isFound(track) else { return false }
                if verdict == .unknown { unchecked += 1 }
                return verdict == .fits
            }
            func isFound(_ track: Track) -> Bool {
                guard !words.isEmpty else { return true }
                let key = track.key(preferTags: preferTags)?.value
                let text = [track.title, track.artist, track.album ?? "", track.genre ?? "", track.suggestedGenres.joined(separator: " "), key?.camelot ?? "", key?.name ?? ""]
                    .joined(separator: " ")
                return words.allSatisfy { word in
                    text.localizedStandardContains(word.text) || word.instruments.contains { track.instruments?.contains($0) == true }
                }
            }
            return (all, matches == shown ? nil : matches, unchecked)
        }.value
        sorted = (all, version, order)
        // Handing the table the same songs again would make it compare them all.
        if let matches { visibleTracks = matches }
        if uncheckedCount != unchecked { uncheckedCount = unchecked }
    }

    /// The artist's own albums, then others with songs by them.
    func albums(byArtistID id: String) -> [Album] { groups.albumsByArtist[id] ?? [] }

    func tracks(byArtistID id: String) -> [Track] {
        (groups.byArtist[id] ?? []).compactMap { tracks[$0] }
            .sorted { ($0.album ?? "", $0.trackNumber ?? 0, $0.title) < ($1.album ?? "", $1.trackNumber ?? 0, $1.title) }
    }

    func songs(in genre: GenreEntry, by order: [TrackComparator]) async -> [Track] { await sorted(genre.songs, by: order) }

    /// In the order given if there's nothing to sort by.
    private func sorted(_ songs: [Track.ID], by order: [TrackComparator]) async -> [Track] {
        let tracks = tracks, preferTags = preferTags
        return await Task.detached(priority: .userInitiated) {
            let order = order.map { comparator in
                var comparator = comparator
                comparator.preferTags = preferTags
                return comparator
            }
            let songs = songs.compactMap { tracks[$0] }
            return order.isEmpty ? songs : songs.sorted { a, b in
                for comparator in order {
                    let result = comparator.compare(a, b)
                    if result != .orderedSame { return result == .orderedAscending }
                }
                return a.path < b.path
            }
        }.value
    }

    // MARK: Vibe

    /// Covers the songs heard up to the last time this was refreshed.
    private(set) var vibes = VibeIndex()

    func matches(for vibe: CustomVibe) async -> [Track] {
        let vibes = vibes, rejected = hidden(from: vibe).sorted()
        let ids = await Task.detached(priority: .userInitiated) { vibes.matching(vibe.examples, rejected: rejected, limit: 50) }.value
        return ids.compactMap { tracks[$0] }
    }

    /// The songs that were turned down for a vibe, with any other copies of them.
    private func hidden(from vibe: CustomVibe) -> Set<Track.ID> {
        let rejected = vibe.rejected ?? []
        let copies = rejected.compactMap { tracks[$0] }.flatMap { groups.bySong[SongName.key(title: $0.title, artist: $0.artist)] ?? [] }
        return Set(rejected + copies).subtracting(vibe.examples)
    }

    func reject(_ songs: some Sequence<Track.ID>, from id: CustomVibe.ID) { changeVibe(id) { $0.reject(songs) } }
    /// Lets songs that were turned down be suggested again.
    func allow(_ songs: Set<Track.ID>, for id: CustomVibe.ID) { changeVibe(id) { $0.allow(songs) } }

    /// The mixes made so far, kept so that one doesn't change while it's being looked at, played or exported.
    @ObservationIgnored private var mixes: [CustomVibe.ID: (from: MixSource, mix: VibeMix)] = [:]
    /// Songs passed over because the user asked for others, until they ask for the best again.
    @ObservationIgnored private var skipped: [CustomVibe.ID: Set<Track.ID>] = [:]
    enum MixChange { case refresh, others }
    /// What a mix depends on, apart from the songs that could fill its gaps.
    private struct MixSource: Equatable {
        let own: [Track.ID]
        let bpms: [Double?], keys: [MusicalKey?]
        let heard: [Bool]
        let halfAndDouble: Bool
        let startBPM: Double?, finishBPM: Double?
    }

    private func mixSource(for vibe: CustomVibe, halfAndDouble: Bool) -> MixSource {
        let own = vibe.examples.compactMap { tracks[$0] }
        return MixSource(own: own.map(\.id), bpms: own.map { $0.bpm(preferTags: preferTags)?.value }, keys: own.map { $0.key(preferTags: preferTags)?.value },
                         heard: own.map { vibes.contains($0.id) }, halfAndDouble: halfAndDouble, startBPM: vibe.startBPM, finishBPM: vibe.finishBPM)
    }

    /// Whether a new mix is needed, for pages to watch.
    func mixVersion(for vibe: CustomVibe, halfAndDouble: Bool) -> Int {
        let source = mixSource(for: vibe, halfAndDouble: halfAndDouble)
        var hasher = Hasher()
        hasher.combine(source.own)
        hasher.combine(source.bpms)
        hasher.combine(source.keys)
        hasher.combine(source.heard)
        hasher.combine(halfAndDouble)
        hasher.combine(source.startBPM)
        hasher.combine(source.finishBPM)
        return hasher.finalize()
    }

    /// Songs that lead from each of the vibe's examples to the next. `refresh` picks the best again, counting songs analyzed
    /// since, and `others` picks the best that haven't been shown yet.
    func mix(for vibe: CustomVibe, halfAndDouble: Bool, _ change: MixChange? = nil) async -> VibeMix {
        let source = mixSource(for: vibe, halfAndDouble: halfAndDouble)
        let hidden = hidden(from: vibe)
        if change == nil, let known = mixes[vibe.id], known.from == source, !known.mix.picks.contains(where: { hidden.contains($0.id) }) { return known.mix }
        var skipped = change == .refresh ? [] : skipped[vibe.id] ?? []
        if change == .others, let shown = mixes[vibe.id]?.mix { skipped.formUnion(shown.picks.map(\.id)) }
        let skipping = skipped.compactMap { self.tracks[$0] }
        let tracks = tracks, groups = groups, vibes = vibes, preferTags = preferTags
        let work = Task.detached(priority: .userInitiated) {
            VibeMix(own: source.own.compactMap { tracks[$0] }, startBPM: source.startBPM, finishBPM: source.finishBPM, library: tracks.values.filter { !hidden.contains($0.id) }, skipping: skipping, vibes: vibes,
                    songsByArtist: { (groups.byArtist[ArtistName.normalize($0.primaryArtist)] ?? []).compactMap { tracks[$0] } },
                    preferTags: preferTags, includeHalfAndDouble: halfAndDouble)
        }
        let mix = await withTaskCancellationHandler { await work.value } onCancel: { work.cancel() }
        if Task.isCancelled { return mix }
        // Once they run out, start over, so that the next press doesn't show the same ones.
        self.skipped[vibe.id] = mix.repeatsSkipped ? [] : skipped
        // The examples may have been changed meanwhile.
        if let now = customVibes.first(where: { $0.id == vibe.id }), mixSource(for: now, halfAndDouble: halfAndDouble) != source {
            return await self.mix(for: now, halfAndDouble: halfAndDouble)
        }
        mixes[vibe.id] = (source, mix)
        return mix
    }

    /// The mix with another song in place of one of its picks. Nil if no other fits there.
    func swap(_ id: Track.ID, in vibe: CustomVibe, halfAndDouble: Bool) async -> VibeMix? {
        let source = mixSource(for: vibe, halfAndDouble: halfAndDouble)
        guard let known = mixes[vibe.id], known.from == source, known.mix.picks.contains(where: { $0.id == id }) else {
            return await mix(for: vibe, halfAndDouble: halfAndDouble)
        }
        let hidden = hidden(from: vibe)
        let old = known.mix, skipping = (skipped[vibe.id] ?? []).compactMap { self.tracks[$0] }
        let tracks = tracks, groups = groups, vibes = vibes, preferTags = preferTags
        let swapped = await Task.detached(priority: .userInitiated) {
            old.swapping(id, library: tracks.values.filter { !hidden.contains($0.id) }, skipping: skipping, vibes: vibes,
                         songsByArtist: { (groups.byArtist[ArtistName.normalize($0.primaryArtist)] ?? []).compactMap { tracks[$0] } },
                         preferTags: preferTags, includeHalfAndDouble: halfAndDouble)
        }.value
        // The examples may have been changed meanwhile.
        if let now = customVibes.first(where: { $0.id == vibe.id }), mixSource(for: now, halfAndDouble: halfAndDouble) != source {
            return await mix(for: now, halfAndDouble: halfAndDouble)
        }
        guard let swapped else { return nil }
        // Once everything that fits here has been shown, it starts over.
        skipped[vibe.id, default: []].subtract(swapped.ranOut)
        skipped[vibe.id, default: []].insert(id)
        mixes[vibe.id] = (source, swapped.mix)
        return swapped.mix
    }

    /// The songs to build a set through, while the user is asked how.
    var setSeeds: [Track.ID] = []
    func canBuildSet(through songs: [Track.ID]) -> Bool {
        songs.count <= SetDraft.mostSeeds && !songs.isEmpty && songs.allSatisfy { tracks[$0]?.mixing(at: nil, preferTags: preferTags) != nil }
    }

    func draftSet(through seeds: [Track], seconds: Double, shape: SetDraft.Shape, placement: SetDraft.Placement, skipping: Set<Track.ID>) async -> SetDraft? {
        let tracks = tracks, groups = groups, vibes = vibes, preferTags = preferTags
        let work = Task.detached(priority: .userInitiated) {
            SetDraft(through: seeds, seconds: seconds, shape: shape, placement: placement, library: tracks.values, skipping: skipping, mixes: groups.mixes, vibes: vibes,
                     songsByArtist: { (groups.byArtist[ArtistName.normalize($0.primaryArtist)] ?? []).compactMap { tracks[$0] } }, preferTags: preferTags)
        }
        return await withTaskCancellationHandler { await work.value } onCancel: { work.cancel() }
    }

    func swapIntro(of draft: SetDraft, shape: SetDraft.Shape, skipping: Set<Track.ID>) async -> (draft: SetDraft, startedOver: Bool)? {
        let tracks = tracks, groups = groups, vibes = vibes, preferTags = preferTags
        return await Task.detached(priority: .userInitiated) {
            draft.swappingIntro(shape: shape, library: tracks.values, skipping: skipping, mixes: groups.mixes, vibes: vibes,
                                songsByArtist: { (groups.byArtist[ArtistName.normalize($0.primaryArtist)] ?? []).compactMap { tracks[$0] } }, preferTags: preferTags)
        }.value
    }

    func setMix(_ isMix: Bool, for id: CustomVibe.ID) { changeVibe(id) { $0.isMix = isMix } }
    func setMixStart(_ bpm: Double?, for id: CustomVibe.ID) { changeVibe(id) { $0.startBPM = Self.tempo(bpm) } }
    func setMixFinish(_ bpm: Double?, for id: CustomVibe.ID) { changeVibe(id) { $0.finishBPM = Self.tempo(bpm) } }
    private static func tempo(_ bpm: Double?) -> Double? { bpm.flatMap { $0 > 0 ? min(250, max(40, $0)) : nil } }

    enum VibeExport { case playlist, package, rekordbox }
    /// Vibes whose package or beatgrids are being made.
    private(set) var packaging: Set<CustomVibe.ID> = []

    /// Asks where to save a vibe's example songs, as a playlist or together with their files.
    func export(_ vibe: CustomVibe, as kind: VibeExport) {
        if kind == .rekordbox { return exportToRekordbox(vibe) }
        let panel = NSSavePanel(), isPackage = kind == .package
        panel.title = isPackage ? "Export Vibe as a Package" : "Export Vibe to Playlist"
        panel.prompt = "Export"
        // Slashes and colons would be taken for folders.
        panel.nameFieldStringValue = vibe.name.replacingOccurrences(of: "[/:]", with: "-", options: .regularExpression) + (isPackage ? ".zip" : ".m3u")
        panel.allowedContentTypes = [isPackage ? .zip : .m3uPlaylist]
        panel.canCreateDirectories = true
        panel.message = isPackage ? "Saves a zip with copies of the example songs and a playlist of them, to use on another computer."
            : "The playlist points to the example songs where they are on this Mac. In rekordbox, choose File > Import > Import Playlist."
        Task {
            guard await panel.begin() == .OK, let url = panel.url else { return }
            let playlist = Playlist(name: vibe.name, songs: vibe.examples.compactMap { tracks[$0] })
            do {
                guard isPackage else { return try playlist.m3u.write(to: url, options: .atomic) }
                packaging.insert(vibe.id)
                defer { packaging.remove(vibe.id) }
                let missing = try await Task.detached(priority: .userInitiated) { try playlist.writePackage(to: url) }.value
                NSWorkspace.shared.activateFileViewerSelecting([url])
                if !missing.isEmpty {
                    errorMessage = "The package was saved without \(missing.map(\.title).formatted(.list(type: .and))), because the \(missing.count == 1 ? "file" : "files") couldn’t be read."
                }
            } catch { errorMessage = error.localizedDescription }
        }
    }

    private func exportToRekordbox(_ vibe: CustomVibe) {
        let panel = NSSavePanel()
        panel.title = "Export Vibe to rekordbox XML"
        panel.prompt = "Export"
        panel.nameFieldStringValue = vibe.name.replacingOccurrences(of: "[/:]", with: "-", options: .regularExpression) + ".xml"
        panel.allowedContentTypes = [.xml]
        panel.canCreateDirectories = true
        panel.message = "Saves the example songs as a playlist, with a beatgrid that follows the beat for songs whose tempo drifts. That can take a few seconds a song."
        let box = NSButton(checkboxWithTitle: "Add where to mix in and out as memory cues", target: nil, action: nil)
        box.state = UserDefaults.standard.object(forKey: "exportsMixPoints") as? Bool ?? true ? .on : .off
        box.toolTip = "They reach songs already in rekordbox only if you choose Import To Collection, which may replace cue points you’ve set"
        let space = NSView(frame: NSRect(x: 0, y: 0, width: box.fittingSize.width + 40, height: box.fittingSize.height + 20))
        box.frame = NSRect(x: 20, y: 10, width: box.fittingSize.width, height: box.fittingSize.height)
        space.addSubview(box)
        panel.accessoryView = space
        Task {
            guard await panel.begin() == .OK, let url = panel.url else { return }
            let addsCues = box.state == .on
            UserDefaults.standard.set(addsCues, forKey: "exportsMixPoints")
            packaging.insert(vibe.id)
            defer { packaging.remove(vibe.id) }
            let playlist = Playlist(name: vibe.name, songs: vibe.examples.compactMap { tracks[$0] }), preferTags = preferTags
            do {
                let export = try await Task.detached(priority: .userInitiated) {
                    let export = try await RekordboxExport(playlist, addsCues: addsCues, preferTags: preferTags)
                    try export.xml.write(to: url, options: .atomic)
                    return export
                }.value
                NSWorkspace.shared.activateFileViewerSelecting([url])
                exported = .init(export: export)
            } catch { errorMessage = error.localizedDescription }
        }
    }

    /// What to say once a vibe was saved for rekordbox.
    struct RekordboxNotice: Identifiable {
        let id = UUID()
        let export: RekordboxExport

        var message: String {
            let choose = "In rekordbox, choose the file in Preferences > Advanced > Database, under rekordbox xml. "
            let unread = export.unread.isEmpty ? "" : "\n\nCouldn’t read \(export.unread.map(\.title).formatted(.list(type: .and))) to check for drifting tempo."
            if let cued = export.cued, cued > 0 {
                let drifting = export.drifting.isEmpty ? "" : " The tempo of \(export.drifting.map(\.title).formatted(.list(type: .and))) drifts, so \(export.drifting.count == 1 ? "it also gets" : "they also get") a new beatgrid."
                return choose + "Then drag the playlist to your own.\n\n\(cued) of \(Set(export.songs).count) songs \(cued == 1 ? "has" : "have") “Mix in” and “Mix out” memory cues. To get them for songs already in rekordbox, "
                    + "select the songs in the XML playlist and choose Import To Collection. That may replace cue points and beatgrids you’ve set in them, so back up your library first and try it with one song." + drifting + unread
            }
            guard let list = export.driftingName else {
                return choose + "Then drag the playlist to your own. None of these songs got a beatgrid, so rekordbox’s own will be used." + unread
            }
            let names = export.drifting.map(\.title).formatted(.list(type: .and)), one = export.drifting.count == 1
            return choose + "Then drag the playlist to your own.\n\nThe tempo of \(names) drifts. For \(one ? "its" : "their") new beatgrid\(one ? "" : "s"), open “\(list)”, "
                + "select the song\(one ? "" : "s") and choose Import To Collection. That may replace cue points you’ve set in \(one ? "it" : "them"), so back up your library first." + unread
        }
    }
    var exported: RekordboxNotice?

    // MARK: Mixes and compilations

    private var ends: [Track.ID: (modified: Date, ends: SongEnds)] = [:]

    func collection(of id: Track.ID) -> SongCollection? { groups.collections[id] }

    /// How the song's file starts and ends. Nil if it can't be read.
    func ends(of track: Track) async -> SongEnds? {
        if let known = ends[track.id], known.modified == track.modified { return known.ends }
        guard let found = try? await SongEnds.find(in: track.url) else { return nil }
        ends[track.id] = (track.modified, found)
        return found
    }

    // MARK: Wanted

    /// Newest first.
    private(set) var wanted: [Wanted] = []

    func isWanted(_ item: Wanted.Item) -> Bool { wanted.contains { $0.id == item.id } }

    func owns(_ item: Wanted.Item) -> Bool {
        switch item {
        case .song(let song): ownCopy(of: song) != nil && !ownsOnlyDamaged(song)
        case .artist(let artist): contains(artistID: artist.id)
        }
    }

    func setWanted(_ item: Wanted.Item, _ isWanted: Bool, imageURL: URL? = nil) {
        guard isWanted != self.isWanted(item) else { return }
        if isWanted {
            let new = Wanted(item, imageURL: imageURL)
            wanted.insert(new, at: 0)
            write { try await $0.save(new) }
        } else {
            let id = item.id
            wanted.removeAll { $0.id == id }
            write { try await $0.deleteWanted(id) }
        }
    }

    /// Keeps the picture found while looking at something that was added without one.
    func addImage(_ url: URL?, to item: Wanted.Item) {
        guard let url, let index = wanted.firstIndex(where: { $0.id == item.id }), wanted[index].imageURL == nil else { return }
        wanted[index].imageURL = url
        let changed = wanted[index]
        write { try await $0.save(changed) }
    }

    // MARK: Own vibes

    private(set) var customVibes: [CustomVibe] = []
    /// Set to ask the user for a vibe's name.
    var naming: VibeNaming?

    @discardableResult
    func createVibe(named name: String, from songs: [Track.ID]) -> CustomVibe.ID {
        let vibe = CustomVibe(name: name, examples: songs)
        customVibes = (customVibes + [vibe]).sorted(by: Self.byName)
        write { try await $0.save(vibe) }
        return vibe.id
    }

    func renameVibe(_ id: CustomVibe.ID, to name: String) { changeVibe(id) { $0.name = name } }

    /// Adds examples after the others, or where they are in `mix`.
    func add(_ songs: some Sequence<Track.ID>, to id: CustomVibe.ID, in mix: VibeMix = VibeMix()) {
        changeVibe(id) {
            $0.examples = mix.adding(Set(songs), to: $0.examples)
            $0.allow(Set($0.examples))
        }
    }

    func remove(_ songs: Set<Track.ID>, from id: CustomVibe.ID) { changeVibe(id) { $0.examples.removeAll(where: songs.contains) } }

    /// Puts a vibe's examples in another order. `shown` are those the user sees, which leaves out any whose files are missing.
    func moveExamples(_ shown: [Track.ID], from: IndexSet, to: Int, in id: CustomVibe.ID) {
        var moved = shown
        moved.move(fromOffsets: from, toOffset: to)
        let places = Set(shown)
        changeVibe(id) { vibe in
            var next = moved.makeIterator()
            vibe.examples = vibe.examples.map { places.contains($0) ? next.next() ?? $0 : $0 }
        }
    }

    func deleteVibe(_ id: CustomVibe.ID) {
        customVibes.removeAll { $0.id == id }
        write { try await $0.deleteVibe(id) }
    }

    private func changeVibe(_ id: CustomVibe.ID, _ change: (inout CustomVibe) -> Void) {
        guard let index = customVibes.firstIndex(where: { $0.id == id }) else { return }
        change(&customVibes[index])
        let vibe = customVibes[index]
        customVibes.sort(by: Self.byName)
        write { try await $0.save(vibe) }
    }

    private static func byName(_ a: CustomVibe, _ b: CustomVibe) -> Bool {
        let order = a.name.localizedStandardCompare(b.name)
        return order == .orderedSame ? a.id.uuidString < b.id.uuidString : order == .orderedAscending
    }

    /// Runs edits one after another, so a later one is never overwritten by an earlier one.
    private func write(_ edit: @escaping @Sendable (LibraryStore) async throws -> Void) {
        guard let store else { return }
        let previous = lastWrite
        lastWrite = Task {
            await previous?.value
            do { try await edit(store) } catch { errorMessage = error.localizedDescription }
        }
    }
    @ObservationIgnored private var lastWrite: Task<Void, Never>?

    // MARK: Song page

    /// What goes with a song, from everything known so far.
    struct Companions: Sendable {
        var matches: [MixMatch] = []
        var genres: [Track.ID: GenreMatch] = [:]
        var similar: [(track: Track, reasons: [LibrarySimilarity.Reason])] = []
        var elsewhere: [SimilarSong] = []
    }

    func companions(of track: Track, halfAndDouble: Bool, suggested: [SimilarSong], artists: [SimilarArtist]) async -> Companions {
        let tracks = tracks, groups = groups, vibes = vibes, preferTags = preferTags
        return await Task.detached(priority: .userInitiated) {
            let ranked = LibrarySimilarity.rank(
                sound: vibes.nearest(to: track.id, limit: 25),
                listeners: suggested.compactMap { groups.bySong[$0.id]?.first { $0 != track.id } },
                artists: artists.flatMap { (groups.byArtist[$0.id] ?? []).prefix(3) })
            // Skip this very song and other copies of it.
            let copies = Set(groups.bySong[SongName.key(title: track.title, artist: track.artist)] ?? []).union([track.id])
            let matches = MixMatch.find(for: track, in: tracks.values, preferTags: preferTags, includeHalfAndDouble: halfAndDouble)
                .filter { !copies.contains($0.id) }
            var finder = GenreFinder { (groups.byArtist[ArtistName.normalize($0.primaryArtist)] ?? []).compactMap { tracks[$0] } }
            var genres: [Track.ID: GenreMatch] = [:]
            for match in matches { genres[match.id] = finder.compare(match.track, with: track) }
            return Companions(
                matches: vibes.closestFirst(matches, to: track.id, genres: genres),
                genres: genres,
                similar: Array(ranked.lazy.filter { !copies.contains($0.id) }
                    .compactMap { match in tracks[match.id].map { ($0, match.reasons) } }.prefix(12)),
                elsewhere: Array(suggested.lazy.filter { groups.bySong[$0.id] == nil }.prefix(20)))
        }.value
    }

    func similarSongs(to track: Track, lastFM: Credentials.LastFM, refresh: Bool) async throws -> SongReport {
        let key = "songs-1:\(lastFM.apiKey.isEmpty ? "" : "lastfm:")\(SongName.key(title: track.title, artist: track.artist))"
        if !refresh, let cached = try await store?.cached(SongReport.self, key: key, maxAge: Self.month) { return cached }
        let report = await SimilarSongFinder.report(title: track.title, artist: track.artist, lastFM: lastFM)
        try Task.checkCancellation()
        if report.failures.isEmpty { try await store?.cache(report, key: key) }
        return report
    }

    /// The library's copy of a song, if there is one.
    func ownCopy(of song: SimilarSong) -> Track.ID? {
        let copies = groups.bySong[song.id]
        return copies?.first { tracks[$0]?.problem == nil } ?? copies?.first
    }

    /// Whether every copy in the library is damaged, so that the song is worth getting again.
    func ownsOnlyDamaged(_ song: SimilarSong) -> Bool { ownCopy(of: song).flatMap { tracks[$0]?.problem } != nil }

    func info(for song: SimilarSong, refresh: Bool, early: @escaping @MainActor (SongInfo) -> Void) async throws -> SongInfo {
        try await saved("info-2:\(song.id)", refresh: refresh, isComplete: \.failures.isEmpty) {
            await SongInfoFinder.info(for: song) { await early($0) }
        }
    }

    func info(for artist: SimilarArtist, refresh: Bool, early: @escaping @MainActor (ArtistInfo) -> Void) async throws -> ArtistInfo {
        try await saved("artist-1:\(artist.id)", refresh: refresh, isComplete: \.failures.isEmpty) {
            await ArtistInfoFinder.info(for: artist) { await early($0) }
        }
    }

    /// Looks something up at most once a month, unless a service didn't answer.
    private func saved<T: Codable & Sendable>(_ key: String, refresh: Bool, isComplete: (T) -> Bool, _ find: () async -> T) async throws -> T {
        if !refresh, let cached = try await store?.cached(T.self, key: key, maxAge: Self.month) { return cached }
        let found = await find()
        try Task.checkCancellation()
        if isComplete(found) { try await store?.cache(found, key: key) }
        return found
    }

    // MARK: Similar artists

    private static let month: TimeInterval = 30 * 86400

    func similarity(for artist: String, mbid: String?, lastFM: Credentials.LastFM, refresh: Bool) async throws -> SimilarityReport {
        let key = "similar-1:\(lastFM.apiKey.isEmpty ? "" : "lastfm:")\(ArtistName.normalize(artist))"
        if !refresh, let cached = try await store?.cached(SimilarityReport.self, key: key, maxAge: Self.month) { return cached }
        let report = try await SimilarityFinder.report(artist: artist, knownMBID: mbid, lastFM: lastFM)
        if report.failures.isEmpty { try await store?.cache(report, key: key) }
        return report
    }
}

/// Sorts a table column; songs without a value always go last.
struct TrackComparator: SortComparator, Hashable, Sendable {
    enum Field: String, Sendable { case title, artist, album, genre, bpm, key, duration, quality }
    var field: Field
    var order: SortOrder = .forward
    var preferTags = true

    init(_ field: Field, _ order: SortOrder = .forward) {
        self.field = field
        self.order = order
    }

    func compare(_ a: Track, _ b: Track) -> ComparisonResult {
        switch field {
        case .title: text(a.title, b.title)
        case .artist: text(a.artist, b.artist)
        case .album: text(a.album, b.album)
        case .genre: text(a.bestGenre, b.bestGenre)
        case .bpm: number(a.bpm(preferTags: preferTags)?.value, b.bpm(preferTags: preferTags)?.value)
        case .key: number(a.key(preferTags: preferTags).map { Double($0.value.camelotOrder) },
                          b.key(preferTags: preferTags).map { Double($0.value.camelotOrder) })
        case .duration: number(a.duration, b.duration)
        case .quality: number(a.format.map(Self.rank), b.format.map(Self.rank))
        }
    }

    /// Lossless files come after any others.
    private static func rank(_ format: AudioFormat) -> Double { Double(format.kbps) + (format.isLossless ? 1_000_000 : 0) }

    private func text(_ a: String?, _ b: String?) -> ComparisonResult {
        ordered(a, b) { $0.localizedStandardCompare($1) }
    }

    private func number(_ a: Double?, _ b: Double?) -> ComparisonResult {
        ordered(a, b) { $0 == $1 ? .orderedSame : $0 < $1 ? .orderedAscending : .orderedDescending }
    }

    private func ordered<T>(_ a: T?, _ b: T?, _ compare: (T, T) -> ComparisonResult) -> ComparisonResult {
        switch (a, b) {
        case (nil, nil): return .orderedSame
        case (nil, _): return .orderedDescending
        case (_, nil): return .orderedAscending
        case let (a?, b?):
            let result = compare(a, b)
            guard order == .reverse else { return result }
            return result == .orderedAscending ? .orderedDescending : result == .orderedDescending ? .orderedAscending : .orderedSame
        }
    }
}
