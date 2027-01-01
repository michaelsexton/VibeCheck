import MusicCore
import SwiftUI

@main
enum Main {
    @MainActor static func main() {
        // Before anything reads a setting.
        EarlierName.copySettings()
        VibeCheckApp.main()
    }
}

/// The app used to be called Music Library. What it kept under that name is copied the first time it opens
/// under the new one; `Keychain` does the same for sign-ins once they are asked for.
enum EarlierName {
    static var database: URL { URL.applicationSupportDirectory.appending(path: "Music Library/library.sqlite") }

    static func copySettings() {
        let settings = UserDefaults.standard, done = "copiedEarlierSettings"
        guard Bundle.main.bundleIdentifier != nil, !settings.bool(forKey: done) else { return }
        for (key, value) in settings.persistentDomain(forName: "local.musiclibrary.app") ?? [:] { settings.set(value, forKey: key) }
        settings.set(true, forKey: done)
    }
}

struct VibeCheckApp: App {
    @State private var library = LibraryModel()
    @State private var accounts = AccountsModel()
    @State private var player = Player()
    @AppStorage("showsPlayer") private var showsPlayer = true

    var body: some Scene {
        Window("VibeCheck", id: "main") {
            ContentView()
                .environment(library).environment(accounts).environment(player)
                .frame(minWidth: 820, minHeight: 480)
                .onAppear {
                    player.onPlay = { [library] in library.recordPlay(of: $0) }
                    player.mixPoints = { [library] in await library.mixPoints(of: $0) }
                    ListSpaceBar.watch { [player] in player.toggle() }
                }
        }
        .defaultSize(width: 1180, height: 720)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("Add Folders…") { library.chooseFolders() }.keyboardShortcut("o")
                Button("Rescan Folders") { library.rescan() }.keyboardShortcut("r").disabled(library.folders.isEmpty)
            }
            CommandMenu("Controls") {
                Button("Play/Pause") { unlessTyping(#selector(NSText.insertSpace)) { player.toggle() } }.keyboardShortcut(.space, modifiers: [])
                Button("Next") { unlessTyping(#selector(NSResponder.moveToRightEndOfLine)) { player.next() } }.keyboardShortcut(.rightArrow)
                Button("Previous") { unlessTyping(#selector(NSResponder.moveToLeftEndOfLine)) { player.previous() } }.keyboardShortcut(.leftArrow)
            }
            CommandGroup(after: .sidebar) {
                Toggle("Show Player", isOn: $showsPlayer).keyboardShortcut("p", modifiers: [.command, .option])
                Button("Go to Current Song") { player.requestPage() }.keyboardShortcut("l")
            }
        }
        Settings { SettingsView().environment(library).environment(accounts) }
    }
}

/// Lists keep the space bar to themselves for finding rows by typing, so the menu never sees it.
@MainActor private enum ListSpaceBar {
    private static var monitor: Any?
    private static var lastTyped = 0.0

    static func watch(_ pressed: @escaping @MainActor () -> Void) {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            let handled = MainActor.assumeIsolated {
                guard event.window?.firstResponder is NSTableView, event.modifierFlags.isDisjoint(with: [.command, .option, .control, .shift]) else { return false }
                // A space soon after a letter is part of the name being typed.
                if event.characters == " ", event.timestamp - lastTyped > 1 {
                    if !event.isARepeat { pressed() }
                    return true
                }
                lastTyped = event.timestamp
                return false
            }
            return handled ? nil : event
        }
    }
}

/// In a text field, these shortcuts keep their usual meaning.
@MainActor private func unlessTyping(_ usual: Selector, _ action: () -> Void) {
    if let text = NSApp.keyWindow?.firstResponder as? NSTextView, text.isEditable {
        text.doCommand(by: usual)
    } else {
        action()
    }
}

private extension NSText {
    @objc func insertSpace(_ sender: Any?) { (self as? NSTextView)?.insertText(" ", replacementRange: selectedRange) }
}

struct ContentView: View {
    enum Section: Hashable { case songs, albums, artists, genres, health, wanted, vibe(CustomVibe.ID) }
    /// A page opened on top of the current section.
    enum Page: Hashable { case song(Track.ID), elsewhereSong(SimilarSong), elsewhereArtist(SimilarArtist), album(Album.ID) }

    @Environment(LibraryModel.self) private var library
    @Environment(Player.self) private var player
    @AppStorage("showsPlayer") private var showsPlayer = true
    @State private var section: Section? = .songs
    @State private var artist: ArtistEntry.ID?
    @State private var genre: GenreEntry.ID?
    @State private var healthGroup: HealthReport.Group? = .damaged
    @State private var albumFilter = ""
    @State private var pages: [Page] = []

    var body: some View {
        @Bindable var library = library
        NavigationSplitView {
            List(selection: $section) {
                SwiftUI.Section("Library") {
                    Label("Songs", systemImage: "music.note").badge(library.trackCount).tag(Section.songs)
                    Label("Albums", systemImage: "square.stack").badge(library.albums.count).tag(Section.albums)
                    Label("Artists", systemImage: "music.mic").badge(library.artists.count).tag(Section.artists)
                    Label("Genres", systemImage: "guitars").badge(library.genres.count).tag(Section.genres)
                    Label("Health", systemImage: "stethoscope").badge(library.health.songs[.damaged]?.count ?? 0).tag(Section.health)
                        .help("Damaged, low-bitrate and duplicate files, and missing tags. The number is how many are damaged.")
                    Label("Wanted", systemImage: "bookmark").badge(library.wanted.count).tag(Section.wanted)
                }
                SwiftUI.Section("My Vibes") {
                    ForEach(library.customVibes) { VibeSidebarRow(vibe: $0, library: library).tag(Section.vibe($0.id)) }
                    Button("New Vibe…", systemImage: "plus") { library.naming = .new(from: []) }
                        .buttonStyle(.plain).foregroundStyle(.secondary)
                }
                SwiftUI.Section("Folders") {
                    ForEach(library.folders, id: \.self) { path in
                        FolderRow(path: path, unreadable: library.unreadableFolders.contains(path)) { library.removeFolder(path) }
                    }
                    Button("Add Folders…", systemImage: "plus") { library.chooseFolders() }
                        .buttonStyle(.plain).foregroundStyle(.secondary)
                }
            }
            .navigationSplitViewColumnWidth(min: 180, ideal: 210)
            .safeAreaInset(edge: .bottom) { ProgressFooter() }
        } detail: {
            NavigationStack(path: $pages) {
                Group {
                    if section == .wanted {
                        WantedView { item in
                            switch item {
                            case .song(let song): pages.append(.elsewhereSong(song))
                            case .artist(let artist): pages.append(.elsewhereArtist(artist))
                            }
                        }
                    } else if library.folders.isEmpty {
                        ContentUnavailableView {
                            Label("No Music Yet", systemImage: "music.note.house")
                        } description: {
                            Text("Add a folder, or drop one here. Key and BPM are worked out on this Mac while it’s plugged in and idle, and your files are never changed.")
                        } actions: {
                            Button("Add Folders…") { library.chooseFolders() }.buttonStyle(.borderedProminent)
                        }
                    } else if section == .albums {
                        AlbumsView(filter: $albumFilter) { pages.append(.album($0)) }
                    } else if section == .artists {
                        ArtistsView(selection: $artist, showSong: { pages.append(.song($0)) }, showAlbum: { pages.append(.album($0)) },
                                    showElsewhere: { pages.append(.elsewhereArtist($0)) })
                    } else if section == .genres {
                        GenresView(selection: $genre, showSong: { pages.append(.song($0)) }, showArtist: showArtist)
                    } else if section == .health {
                        HealthView(selection: $healthGroup, showSong: { pages.append(.song($0)) }, showArtist: showArtist, findCopy: { pages.append(.elsewhereSong($0)) })
                    } else if case .vibe(let id) = section, let vibe = library.customVibes.first(where: { $0.id == id }) {
                        VibeDetail(vibe: vibe) { pages.append(.song($0)) }.id(id)
                    } else {
                        SongsView(showSong: { pages.append(.song($0)) }, showArtist: showArtist)
                    }
                }
                .withPlayer()
                .navigationDestination(for: Page.self) { page in
                    Group {
                        switch page {
                        case .song(let id): SongDetail(id: id, showSong: { pages.append(.song($0)) }, showElsewhere: { pages.append(.elsewhereSong($0)) },
                                                        showElsewhereArtist: { pages.append(.elsewhereArtist($0)) }, showArtist: showArtist).id(id)
                        case .elsewhereSong(let song): ElsewhereSong(song: song, showSong: { pages.append(.song($0)) }, showArtist: showArtist).id(song)
                        case .elsewhereArtist(let artist): ElsewhereArtist(artist: artist, showArtist: showArtist).id(artist)
                        case .album(let id): AlbumDetail(id: id, showSong: { pages.append(.song($0)) }, showArtist: showArtist).id(id)
                        }
                    }
                    .withPlayer()
                }
            }
            .onChange(of: section) { pages = [] }
            .onChange(of: player.pageRequests) {
                guard let id = player.track?.id, pages.last != .song(id) else { return }
                pages.append(.song(id))
            }
        }
        .toolbar {
            if player.track != nil {
                ToolbarItem(placement: .primaryAction) {
                    Button(showsPlayer ? "Hide Player" : "Show Player", systemImage: "play.rectangle") { showsPlayer.toggle() }
                        .symbolVariant(showsPlayer ? .fill : .none)
                        .help(showsPlayer ? "Hide the player" : "Show the player")
                }
            }
        }
        .dropDestination(for: URL.self) { urls, _ in
            library.addFolders(urls)
            return true
        }
        .sheet(isPresented: Binding(get: { library.naming != nil }, set: { if !$0 { library.naming = nil } })) {
            if let naming = library.naming {
                VibeNameSheet(naming: naming) { name in
                    switch naming {
                    case .new(let songs): section = .vibe(library.createVibe(named: name, from: songs))
                    case .rename(let vibe): library.renameVibe(vibe.id, to: name)
                    }
                }
            }
        }
        .sheet(isPresented: Binding(get: { !library.setSeeds.isEmpty }, set: { if !$0 { library.setSeeds = [] } })) {
            let seeds = library.setSeeds.compactMap(library.track)
            if !seeds.isEmpty {
                SetSheet(seeds: seeds) { section = .vibe(library.createVibe(named: $0, from: $1)) }
            }
        }
        .onChange(of: library.customVibes) {
            // The open vibe was deleted.
            if case .vibe(let id) = section, !library.customVibes.contains(where: { $0.id == id }) { section = .songs }
        }
        .alert("Something went wrong", isPresented: Binding(
            get: { library.errorMessage != nil }, set: { if !$0 { library.errorMessage = nil } }
        )) {} message: { Text(library.errorMessage ?? "") }
        .alert("Exported for rekordbox", isPresented: Binding(
            get: { library.exported != nil }, set: { if !$0 { library.exported = nil } }
        ), presenting: library.exported) { _ in Button("OK", role: .cancel) {} } message: { Text($0.message) }
        .alert(library.checkReport?.title ?? "", isPresented: Binding(
            get: { library.checkReport != nil }, set: { if !$0 { library.checkReport = nil } }
        ), presenting: library.checkReport) { report in
            Button("OK", role: .cancel) {}
            if let song = report.onlySong {
                Button("Show Song") { if pages.last != .song(song.id) { pages.append(.song(song.id)) } }
                if FileManager.default.fileExists(atPath: song.path) {
                    Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([song.url]) }
                }
            }
        } message: { Text($0.message) }
    }

    private func showArtist(_ id: ArtistEntry.ID) {
        artist = id
        pages = []
        section = .artists
    }
}

// Like the table cells, list rows avoid the environment; see BPMCell.
private struct FolderRow: View {
    let path: String
    let unreadable: Bool
    let remove: () -> Void

    var body: some View {
        Label(URL(fileURLWithPath: path).lastPathComponent, systemImage: unreadable ? "exclamationmark.triangle" : "folder")
            .help(unreadable ? "\(path)\nCan’t be read right now. Its songs are kept." : path)
            .contextMenu {
                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)]) }
                Button("Remove from Library", action: remove)
            }
    }
}

private struct ProgressFooter: View {
    @Environment(LibraryModel.self) private var library

    var body: some View {
        if library.isAnalyzing {
            VStack(alignment: .leading, spacing: 4) {
                ProgressView(value: Double(library.analysisDone), total: Double(library.analysisTotal))
                Text("\(library.progressName) \(library.analysisDone) of \(library.analysisTotal)").monospacedDigit()
            }
            .font(.caption).foregroundStyle(.secondary).padding(12)
        } else if library.isScanning {
            HStack { ProgressView().controlSize(.small); Text("Reading folders…") }
                .font(.caption).foregroundStyle(.secondary).padding(12)
        }
    }
}

private extension View {
    /// Every page carries the player itself: on the Mac an opened page replaces whatever surrounds the navigation stack.
    func withPlayer() -> some View { modifier(WithPlayer()) }
}

private struct WithPlayer: ViewModifier {
    @Environment(Player.self) private var player
    @AppStorage("showsPlayer") private var showsPlayer = true

    func body(content: Content) -> some View {
        VStack(spacing: 0) {
            content.frame(maxWidth: .infinity, maxHeight: .infinity)
            // Always shown, as the button that started it may have been scrolled away.
            if let preview = player.preview { PreviewBar(preview: preview) } else if player.track != nil, showsPlayer { PlayerBar() }
        }
    }
}

private struct PreviewBar: View {
    @Environment(Player.self) private var player
    let preview: Player.Preview

    var body: some View {
        HStack(spacing: 14) {
            Button { player.stopPreview() } label: { Image(systemName: "stop.fill").font(.title2).frame(width: 24) }
                .buttonStyle(.plain).help("Stop the preview").accessibilityLabel("Stop the preview")
            VStack(alignment: .leading) {
                Text("\(preview.from.title) into \(preview.to.title)").fontWeight(.medium)
                Text(status).font(.caption).foregroundStyle(.secondary)
            }
            .lineLimit(1)
            Spacer()
            if let transition = preview.transition {
                ProgressView(value: min(preview.position, transition.duration), total: transition.duration).frame(width: 220).accessibilityLabel("Position")
            } else {
                ProgressView().controlSize(.small)
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 8).frame(minHeight: 50).background(.bar)
        .overlay(alignment: .top) { Divider() }
    }

    private var status: String {
        guard let transition = preview.transition else { return "Lining up the beats…" }
        let change = (transition.speed - 1) * 100
        let tempo = abs(change) < 0.05 ? "Same tempo" : "Second song played \(abs(change).formatted(.number.precision(.fractionLength(1))))% \(change > 0 ? "faster" : "slower")"
        let place = "Out at \(time(transition.start + transition.lead)), in at \(time(transition.entry)). \(tempo)"
        return transition.fit < Transition.clearFit ? place + ". No clear beat to line up here." : place
    }
}

/// Plays one song into the next. Takes the player and library as values; see BPMCell.
struct TransitionButton: View {
    /// Nil keeps the space, so that rows line up.
    let from: Track?
    let to: Track
    let preferTags: Bool
    let player: Player

    var body: some View {
        if let from {
            let mine = player.preview?.isOf(from, to) == true
            Button { mine ? player.stopPreview() : player.preview(from: from, to: to, preferTags: preferTags) } label: {
                if mine, player.preview?.transition == nil { ProgressView().controlSize(.small).frame(width: 20) } else {
                    Image(systemName: mine ? "stop.circle" : "headphones").font(.title3).frame(width: 20)
                }
            }
            .buttonStyle(.plain).foregroundStyle(mine ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
            .help(mine ? "Stop the preview" : "Hear “\(from.title)” mix into “\(to.title)”")
            .accessibilityLabel(mine ? "Stop the preview" : "Hear \(from.title) mix into \(to.title)")
            .alert("The preview couldn’t be played", isPresented: Binding(
                get: { player.previewFailure.map { $0.from == from.id && $0.to == to.id } ?? false }, set: { if !$0 { player.previewFailure = nil } })) {
            } message: { Text(player.previewFailure?.message ?? "") }
        } else {
            Color.clear.frame(width: 20, height: 1)
        }
    }
}

private struct PlayerBar: View {
    @Environment(Player.self) private var player

    var body: some View {
        if let track = player.track {
            HStack(spacing: 14) {
                HStack(spacing: 10) {
                    Button { player.previous() } label: { Image(systemName: "backward.fill") }
                        .help("Previous song, or back to the start").accessibilityLabel("Previous")
                    Button { player.toggle() } label: {
                        Image(systemName: player.isPlaying ? "pause.fill" : "play.fill").font(.title2).frame(width: 24)
                    }
                    .accessibilityLabel(player.isPlaying ? "Pause" : "Play")
                    Button { player.next() } label: { Image(systemName: "forward.fill") }
                        .disabled(!player.hasNext).help("Next song").accessibilityLabel("Next")
                }
                .buttonStyle(.plain)
                Cover(source: ArtSource([track]), corners: 4).frame(width: 34, height: 34)
                VStack(alignment: .leading) {
                    Text(track.title).fontWeight(.medium)
                    Text(track.artist).font(.caption).foregroundStyle(.secondary)
                }
                .lineLimit(1).frame(width: 200, alignment: .leading)
                Text(time(player.position)).font(.caption).monospacedDigit().foregroundStyle(.secondary)
                Slider(value: Binding(get: { min(player.position, track.duration) }, set: { player.seek(to: $0) }),
                       in: 0...max(track.duration, 1)).controlSize(.small).accessibilityLabel("Position")
                Text(time(track.duration)).font(.caption).monospacedDigit().foregroundStyle(.secondary)
            }
            .padding(.horizontal, 16).padding(.vertical, 8).colored(by: ArtSource([track]), fades: false).background(.bar)
            .overlay(alignment: .top) { Divider() }
        }
    }
}

func time(_ seconds: Double) -> String {
    let total = Int(max(0, seconds))
    return String(format: "%d:%02d", total / 60, total % 60)
}
