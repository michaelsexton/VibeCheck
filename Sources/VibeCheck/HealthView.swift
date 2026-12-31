import MusicCore
import SwiftUI

/// What could be better about the files in the library: damage, low bitrates, duplicates and tags.
struct HealthView: View {
    @Environment(LibraryModel.self) private var library
    @Binding var selection: HealthReport.Group?
    let showSong: (Track.ID) -> Void
    let showArtist: (ArtistEntry.ID) -> Void
    let findCopy: (SimilarSong) -> Void

    var body: some View {
        HSplitView {
            List(selection: $selection) {
                Section("To look at") { rows([.damaged, .low, .duplicates, .missingTags, .misfitGenre]) }
                Section("In good quality") { rows([.high, .lossless]) }
            }
            .frame(minWidth: 180, idealWidth: 220, maxWidth: 320)
            Group {
                if let group = selection {
                    HealthList(group: group, showSong: showSong, showArtist: showArtist, findCopy: findCopy).id(group)
                } else {
                    ContentUnavailableView("Choose a List", systemImage: "stethoscope", description: Text("See which files could be better."))
                }
            }
            .frame(minWidth: 380, maxWidth: .infinity, maxHeight: .infinity)
        }
        .navigationTitle("Health")
        .navigationSubtitle(library.health.inspected < library.trackCount
            ? "\(library.health.inspected.formatted()) of \(library.trackCount.formatted()) files checked" : "All files checked")
    }

    private func rows(_ groups: [HealthReport.Group]) -> some View {
        ForEach(groups, id: \.self) { Label($0.title, systemImage: $0.symbol).badge(library.health.songs[$0]?.count ?? 0).tag($0) }
    }
}

extension HealthReport.Group {
    var title: String {
        switch self {
        case .damaged: "Damaged"
        case .low: "Low bitrate"
        case .duplicates: "Duplicates"
        case .missingTags: "Missing tags"
        case .misfitGenre: "Genre may be wrong"
        case .high: "High bitrate"
        case .lossless: "Lossless"
        }
    }

    var symbol: String {
        switch self {
        case .damaged: "exclamationmark.triangle"
        case .low: "arrow.down.circle"
        case .duplicates: "square.on.square"
        case .missingTags: "tag"
        case .misfitGenre: "questionmark.circle"
        case .high: "checkmark.circle"
        case .lossless: "checkmark.seal"
        }
    }

    var explanation: String {
        switch self {
        case .damaged: "Files with sound missing or broken, worst first. You probably need a new copy of these."
        case .low: "MP3 and AAC files under \(AudioFormat.lowBelow) kbps."
        case .duplicates: "Songs with the same name and length, listed together with the best copy first. Some are on more than one album on purpose."
        case .missingTags: "Files without an artist, album, genre or year."
        case .misfitGenre: "Songs that sound clearly different from their genre tag. This is a guess."
        case .high: "MP3 and AAC files of \(AudioFormat.lowBelow) kbps or more."
        case .lossless: "FLAC, ALAC, WAV and AIFF files."
        }
    }
}

private struct HealthList: View {
    @Environment(LibraryModel.self) private var library
    @Environment(Player.self) private var player
    let group: HealthReport.Group
    let showSong: (Track.ID) -> Void
    let showArtist: (ArtistEntry.ID) -> Void
    let findCopy: (SimilarSong) -> Void
    @State private var songs: [Track] = []
    @State private var version = 0
    @State private var isLoaded = false
    /// None to start with, which leaves them in the order of the report.
    @State private var order: [TrackComparator] = []
    @State private var chosen: Set<Track.ID> = []

    var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 8) {
                    Text(group.title).font(.largeTitle.bold()).lineLimit(1)
                    Text(group.explanation + " Your files aren’t changed.").foregroundStyle(.secondary)
                    Text(songs.count == 1 ? "1 song" : "\(songs.count.formatted()) songs").foregroundStyle(.secondary)
                }
                Spacer()
                if group == .damaged {
                    let missing = songs.map(SimilarSong.init(of:)).filter { library.ownsOnlyDamaged($0) && !library.isWanted(.song($0)) }
                    Button("Add All to Wanted", systemImage: "bookmark") { for song in missing { library.setWanted(.song(song), true) } }
                        .disabled(missing.isEmpty).help("Keeps a list of the songs to get again, apart from those you have another copy of")
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 24).padding(.vertical, 16)
            Divider()
            SongTable(songs: songs, version: version, preferTags: library.preferTags, sortOrder: $order, selection: $chosen,
                      note: { library.healthNote($0, in: group) }, open: showSong) { ids in
                var items = songMenu(for: ids, in: songs, library: library, player: player, showSong: showSong, showArtist: showArtist)
                if group == .damaged || group == .low, ids.count == 1, let track = ids.first.flatMap(library.track) {
                    items.insert(ActionItem("Find a New Copy") { findCopy(SimilarSong(of: track)) }, at: 1)
                }
                return items
            }
            .overlay {
                if isLoaded, songs.isEmpty {
                    let isChecking = library.health.inspected < library.trackCount && ![.missingTags, .misfitGenre, .duplicates].contains(group)
                    ContentUnavailableView(isChecking ? "None Found Yet" : "None", systemImage: group.symbol, description: Text(
                        isChecking ? "Files are being checked, which happens while your Mac is plugged in." : "No songs belong in this list."))
                }
            }
        }
        .task(id: Shown(revision: library.revision, order: order, preferTags: library.preferTags)) {
            let found = await library.healthSongs(in: group, by: order)
            guard !Task.isCancelled else { return }
            if found != songs { (songs, version) = (found, version + 1) }
            isLoaded = true
        }
    }

    private struct Shown: Equatable { let revision: Int, order: [TrackComparator], preferTags: Bool }
}

/// A file's format and what's wrong with it, on its song's page.
struct HealthTags: View {
    @Environment(LibraryModel.self) private var library
    let track: Track
    let findCopy: (SimilarSong) -> Void

    var body: some View {
        HStack(spacing: 8) {
            OwnershipTag(isOwned: true)
            if let format = track.format {
                let rate = "\((Double(format.sampleRate) / 1000).formatted()) kHz"
                switch format.quality {
                case .low: Tag("Low bitrate: \(format.label)", .amber).help("Under \(AudioFormat.lowBelow) kbps, so it may sound worse than other files. \(rate).")
                case .high: Tag("High bitrate: \(format.label)", .green).help("\(AudioFormat.lowBelow) kbps or more. \(rate).")
                case .lossless: Tag("Lossless: \(format.label)", .blue).help([format.bitDepth.map { "\($0)-bit" }, rate].compactMap { $0 }.joined(separator: ", "))
                }
            }
            if track.problem != nil { Tag("Damaged", .red) }
        }
        if let problem = track.problem {
            HStack(spacing: 8) {
                Label(problem.explanation, systemImage: "exclamationmark.triangle")
                Button("Find a New Copy") { findCopy(SimilarSong(of: track)) }.buttonStyle(TintedLink())
            }
            .padding(.top, 2)
        }
    }
}
