import AppKit
import MusicCore
import Observation
import UniformTypeIdentifiers

enum VibeNaming: Equatable {
    case new(from: [Track.ID]), rename(CustomVibe)
}

@MainActor @Observable
final class LibraryModel {
    private(set) var folders: [String] = []
    var artists: [ArtistEntry] { groups.artists }
    var albums: [Album] { groups.albums }
    private var groups = LibraryGroups()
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

    var searchText = "" { didSet { if searchText != oldValue { listRefresher.now() } } }
    var sortOrder: [TrackComparator] = [TrackComparator(.artist)] { didSet { listRefresher.now() } }
    var preferTags = UserDefaults.standard.object(forKey: "preferTags") as? Bool ?? true {
        didSet { UserDefaults.standard.set(preferTags, forKey: "preferTags"); listRefresher.now() }
    }

    /// The end of each scale that songs in the table must clearly be at, where true is the high end.
    var vibeFilter: [VibeScale: Bool] = [:] { didSet { if vibeFilter != oldValue { listRefresher.now() } } }

    private var tracks: [Track.ID: Track] = [:] { didSet { tracksVersion += 1 } }
    @ObservationIgnored private var tracksVersion = 0
    /// Every song in the table's order, before searching, and what that order was made from.
    @ObservationIgnored private var sorted: (tracks: [Track], version: Int, order: [TrackComparator])?
    // Working these out for a large library takes a moment, so it happens away from the main thread.
    @ObservationIgnored private lazy var listRefresher = Refresher { [weak self] in await self?.updateList() }
    @ObservationIgnored private lazy var groupRefresher = Refresher { [weak self] in await self?.updateGroups() }
    @ObservationIgnored private lazy var vibeRefresher = Refresher { [weak self] in await self?.updateVibes() }
    @ObservationIgnored private let modelFolder: URL?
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
    }

    // MARK: Idle work

    /// What was learned about a song.
    private struct Finding: Sendable {
        var vibe: [Float]?
        var change: @Sendable (inout Track) -> Void

        /// Without a change, the song is left to be tried again another time.
        init(vibe: [Float]? = nil, change: @escaping @Sendable (inout Track) -> Void = { _ in }) {
            self.vibe = vibe
            self.change = change
        }
    }

    private func process(_ songs: [Track.ID], named name: String, atOnce width: Int, store: LibraryStore,
                         _ work: @escaping @Sendable (URL) async -> Finding) async throws {
        var pending = songs[...]
        progressName = name
        analysisDone = 0
        analysisTotal = pending.count
        defer { analysisTotal = 0; analysisDone = 0 }
        var finished: [Track] = []
        var vibes: [Track.ID: [Float]] = [:]
        var lastSave = ContinuousClock.now

        do {
            try await withThrowingTaskGroup(of: (Track.ID, Finding).self) { group in
                func startNext() {
                    guard let path = pending.popFirst() else { return }
                    group.addTask(priority: .utility) { (path, await work(URL(fileURLWithPath: path))) }
                }
                for _ in 0..<width { startNext() }
                while let (path, finding) = try await group.next() {
                    // A cancelled decode is not a verdict on the file.
                    try Task.checkCancellation()
                    if var track = tracks[path] {
                        finding.change(&track)
                        tracks[path] = track
                        finished.append(track)
                        vibes[path] = finding.vibe
                    }
                    analysisDone += 1
                    if ContinuousClock.now - lastSave > .seconds(1) {
                        try await store.save(finished, vectors: vibes)
                        finished = []
                        vibes = [:]
                        listRefresher.occasionally()
                        groupRefresher.occasionally()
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

    /// Whether to go on to the vibes of songs the user hasn't played, once the ones they have are done.
    var hearsUnplayed = UserDefaults.standard.object(forKey: "hearsUnplayed") as? Bool ?? true {
        didSet { UserDefaults.standard.set(hearsUnplayed, forKey: "hearsUnplayed") }
    }
    var canHearVibes: Bool { modelFolder != nil }
    @ObservationIgnored private var idleWork: Task<Void, Never>?
    /// What there was to choose from when everything that could be done had been.
    @ObservationIgnored private var allDone: Choice?
    private struct Choice: Equatable { var version: Int, examples: Set<Track.ID>, vibesOfUnplayed: Bool }
    private var choice: Choice {
        Choice(version: tracksVersion, examples: Set(customVibes.flatMap(\.examples)), vibesOfUnplayed: hearsUnplayed)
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
        let tracks = tracks, choice = choice, canHearVibes = canHearVibes
        let batches = await Task.detached(priority: .utility) {
            IdleQueue.batches(tracks.values, examples: choice.examples, vibesOfUnplayed: choice.vibesOfUnplayed)
                .filter { canHearVibes || $0.job != .vibe }
        }.value
        guard !Task.isCancelled else { return }
        guard !batches.isEmpty else { return allDone = choice }

        defer {
            libraryChanged()
            if batches.contains(where: { $0.job == .vibe }) { vibeRefresher.now() }
        }
        var problem: (any Error)?
        for batch in batches {
            do {
                switch batch.job {
                case .analysis: try await analyze(batch.songs, store)
                case .instruments: try await findInstruments(batch.songs, store)
                // If the model doesn't work, it won't for the next batch either.
                case .vibe: if problem == nil { try await hear(batch.songs, store) }
                }
            } catch is CancellationError {
                return
            } catch { problem = error }
        }
        // Not to be repeated, or fail again, until something changes.
        allDone = self.choice
        if let problem { errorMessage = problem.localizedDescription }
    }

    /// Leaves a couple of cores free so the Mac stays responsive.
    private var cores: Int { max(1, ProcessInfo.processInfo.activeProcessorCount - 2) }

    private func analyze(_ songs: [Track.ID], _ store: LibraryStore) async throws {
        try await process(songs, named: "Finding the BPM and key of", atOnce: cores, store: store) { url in
            let result: Result<AudioAnalysis, any Error>
            do { result = .success(try await AudioAnalyzer.analyze(url: url)) } catch { result = .failure(error) }
            if case .failure = result, !isInReach(url) { return Finding() }
            return Finding { $0.apply(result) }
        }
    }

    private func findInstruments(_ songs: [Track.ID], _ store: LibraryStore) async throws {
        try await process(songs, named: "Finding the instruments in", atOnce: cores, store: store) { url in
            let instruments = try? await InstrumentFinder.instruments(in: url)
            if instruments == nil, !isInReach(url) { return Finding() }
            return Finding {
                $0.instruments = instruments
                $0.instrumentsVersion = InstrumentFinder.version
            }
        }
    }

    private func hear(_ songs: [Track.ID], _ store: LibraryStore) async throws {
        guard let modelFolder else { return }
        let listener = try await Task.detached(priority: .utility) { try VibeListener(folder: modelFolder) }.value
        try await process(songs, named: "Hearing the vibe of", atOnce: min(cores, 5), store: store) { url in
            let vibe = try? await listener.listen(to: url)
            if vibe == nil, !isInReach(url) { return Finding() }
            return Finding(vibe: vibe) { $0.vibeVersion = VibeListener.version }
        }
    }

    // MARK: Vibe checks

    /// Songs the user asked to have heard now that haven't been yet.
    private(set) var vibeChecks: Set<Track.ID> = []
    @ObservationIgnored private var vibeCheckQueue: [Track.ID] = []
    @ObservationIgnored private var isVibeChecking = false

    /// Hears songs right away, whether or not the Mac is idle and they've been heard before.
    func vibeCheck(_ songs: [Track.ID]) {
        guard let store, let modelFolder else { return }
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
            }
            do {
                let listener = try await Task.detached(priority: .userInitiated) { try VibeListener(folder: modelFolder) }.value
                var unheard = 0
                // More may be asked for just as the last one finishes.
                repeat { unheard += try await hearNow(listener, store) } while !vibeCheckQueue.isEmpty
                if unheard == 1 { errorMessage = "One song couldn’t be heard. Its file may be damaged, too short or on a drive that isn’t connected." }
                if unheard > 1 { errorMessage = "\(unheard.formatted()) songs couldn’t be heard. Their files may be damaged, too short or on a drive that isn’t connected." }
            } catch { errorMessage = error.localizedDescription }
        }
    }

    /// Works through the queue, which may grow meanwhile, and returns how many songs couldn't be heard.
    private func hearNow(_ listener: VibeListener, _ store: LibraryStore) async throws -> Int {
        var unheard = 0
        try await withThrowingTaskGroup(of: (Track.ID, [Float]?).self) { group in
            var running = 0
            while true {
                while running < min(cores, 5), !vibeCheckQueue.isEmpty {
                    let id = vibeCheckQueue.removeFirst()
                    running += 1
                    group.addTask(priority: .userInitiated) { (id, try? await listener.listen(to: URL(fileURLWithPath: id))) }
                }
                guard let (id, vibe) = try await group.next() else { break }
                running -= 1
                if var track = tracks[id] {
                    // What was heard before is kept if the file can't be read now.
                    if let vibe {
                        track.vibeVersion = VibeListener.version
                        tracks[id] = track
                        try await store.save([track], vectors: [id: vibe])
                    } else { unheard += 1 }
                }
                vibeChecks.remove(id)
                if vibeChecks.isEmpty { vibeRefresher.now() } else { vibeRefresher.occasionally() }
            }
        }
        return unheard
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
    var analyzedCount: Int { tracks.values.count { !$0.needsAnalysis } }
    var instrumentsCount: Int { tracks.values.count { !$0.needsInstruments } }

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
        groups = await Task.detached(priority: .userInitiated) { await LibraryGroups(tracks) }.value
        revision += 1
    }

    private func updateVibes() async {
        guard let store else { return }
        let scales = scales
        do {
            let vectors = try await store.vectors()
            vibes = await Task.detached(priority: .userInitiated) { VibeIndex(vectors, scales: scales) }.value
            revision += 1
            if !vibeFilter.isEmpty { listRefresher.now() }
        } catch { errorMessage = error.localizedDescription }
    }

    private func updateList() async {
        let tracks = tracks, version = tracksVersion, preferTags = preferTags, vibes = vibes, filter = vibeFilter, shown = visibleTracks
        let words = searchText.split(separator: " ").map { word in
            (text: String(word), instruments: Instrument.allCases.filter { $0.matches(String(word)) })
        }
        let order = sortOrder.map { comparator in
            var comparator = comparator
            comparator.preferTags = preferTags
            return comparator
        }
        let known = sorted.flatMap { $0.version == version && $0.order == order ? $0.tracks : nil }
        let (all, matches) = await Task.detached(priority: .userInitiated) {
            let all = known ?? tracks.values.sorted { a, b in
                for comparator in order {
                    let result = comparator.compare(a, b)
                    if result != .orderedSame { return result == .orderedAscending }
                }
                return a.path < b.path
            }
            let matches = words.isEmpty && filter.isEmpty ? all : all.filter { track in
                if !filter.allSatisfy({ vibes.isClearly(track.id, $0, high: $1) }) { return false }
                guard !words.isEmpty else { return true }
                let key = track.key(preferTags: preferTags)?.value
                let text = [track.title, track.artist, track.album ?? "", track.genre ?? "", key?.camelot ?? "", key?.name ?? ""]
                    .joined(separator: " ")
                return words.allSatisfy { word in
                    text.localizedStandardContains(word.text) || word.instruments.contains { track.instruments?.contains($0) == true }
                }
            }
            return (all, matches == shown ? nil : matches)
        }.value
        sorted = (all, version, order)
        // Handing the table the same songs again would make it compare them all.
        if let matches { visibleTracks = matches }
    }

    func tracks(byArtistID id: String) -> [Track] {
        (groups.byArtist[id] ?? []).compactMap { tracks[$0] }
            .sorted { ($0.album ?? "", $0.trackNumber ?? 0, $0.title) < ($1.album ?? "", $1.trackNumber ?? 0, $1.title) }
    }

    // MARK: Vibe

    /// Covers the songs heard up to the last time this was refreshed.
    private(set) var vibes = VibeIndex()

    func matches(for vibe: CustomVibe) async -> [Track] {
        let vibes = vibes
        let ids = await Task.detached(priority: .userInitiated) { vibes.matching(vibe.examples, limit: 50) }.value
        return ids.compactMap { tracks[$0] }
    }

    /// Asks where to save a playlist of a vibe's songs: its examples, then those like them.
    func export(_ vibe: CustomVibe, as format: Playlist.Format) {
        let panel = NSSavePanel()
        panel.title = "Export to Playlist"
        panel.prompt = "Export"
        // Slashes and colons would be taken for folders.
        panel.nameFieldStringValue = vibe.name.replacingOccurrences(of: "[/:]", with: "-", options: .regularExpression) + "." + format.fileExtension
        panel.allowedContentTypes = [UTType(filenameExtension: format.fileExtension)].compactMap { $0 }
        panel.canCreateDirectories = true
        panel.message = switch format {
        case .rekordbox: "This can’t be opened with File > Import. In rekordbox’s Preferences, choose this file under Advanced > Database > rekordbox xml, and turn on rekordbox xml under View > Layout."
        case .m3u8: "In rekordbox, choose File > Import > Import Playlist and pick this file. It finds the BPM and key itself."
        }
        Task {
            guard await panel.begin() == .OK, let url = panel.url else { return }
            let songs = await vibe.examples.compactMap { tracks[$0] } + matches(for: vibe)
            do { try Playlist(name: vibe.name, songs: songs).data(as: format, preferTags: preferTags).write(to: url, options: .atomic) }
            catch { errorMessage = error.localizedDescription }
        }
    }

    // MARK: Wanted

    /// Newest first.
    private(set) var wanted: [Wanted] = []

    func isWanted(_ item: Wanted.Item) -> Bool { wanted.contains { $0.id == item.id } }

    func owns(_ item: Wanted.Item) -> Bool {
        switch item {
        case .song(let song): ownCopy(of: song) != nil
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

    func add(_ songs: some Sequence<Track.ID>, to id: CustomVibe.ID) {
        changeVibe(id) { vibe in vibe.examples += Set(songs).subtracting(vibe.examples).sorted() }
    }

    func remove(_ songs: Set<Track.ID>, from id: CustomVibe.ID) { changeVibe(id) { $0.examples.removeAll(where: songs.contains) } }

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
    func ownCopy(of song: SimilarSong) -> Track.ID? { groups.bySong[song.id]?.first }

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

/// Whether a file can be read, as opposed to being on a drive that isn't connected.
private func isInReach(_ url: URL) -> Bool { FileManager.default.isReadableFile(atPath: url.path) }

/// Sorts a table column; songs without a value always go last.
struct TrackComparator: SortComparator, Hashable, Sendable {
    enum Field: String, Sendable { case title, artist, album, genre, bpm, key, duration }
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
        case .genre: text(a.genre, b.genre)
        case .bpm: number(a.bpm(preferTags: preferTags)?.value, b.bpm(preferTags: preferTags)?.value)
        case .key: number(a.key(preferTags: preferTags).map { Double($0.value.camelotOrder) },
                          b.key(preferTags: preferTags).map { Double($0.value.camelotOrder) })
        case .duration: number(a.duration, b.duration)
        }
    }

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
