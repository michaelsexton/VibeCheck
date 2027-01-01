import MusicCore
import SwiftUI

struct SongsView: View {
    @Environment(LibraryModel.self) private var library
    @Environment(Player.self) private var player
    @State private var selection: Set<Track.ID> = []
    let showSong: (Track.ID) -> Void
    let showArtist: (ArtistEntry.ID) -> Void

    var body: some View {
        @Bindable var library = library
        VStack(spacing: 0) {
            FilterBar()
            Divider()
            SongTable(songs: library.visibleTracks, version: library.listVersion, preferTags: library.preferTags,
                      sortOrder: $library.sortOrder, selection: $selection, takesFocus: true, open: showSong) {
                songMenu(for: $0, in: library.visibleTracks, library: library, player: player, showSong: showSong, showArtist: showArtist)
            }
            .overlay { if library.visibleTracks.isEmpty { nothing } }
        }
        .searchable(text: $library.searchText, prompt: "Title, artist, genre, key or instrument")
        .navigationTitle("Songs")
        .navigationSubtitle(library.filter.isEmpty && library.searchText.isEmpty ? "\(library.trackCount.formatted()) songs"
            : "\(library.visibleTracks.count.formatted()) of \(library.trackCount.formatted()) songs"
                + (library.uncheckedCount > 0 ? ", \(library.uncheckedCount.formatted()) not checked yet" : ""))
    }

    @ViewBuilder private var nothing: some View {
        if library.trackCount > 0, !library.filter.isEmpty {
            ContentUnavailableView {
                Label("No Matching Songs", systemImage: "line.3.horizontal.decrease")
            } description: {
                Text(library.uncheckedCount > 0 ? "Songs that haven’t been checked yet might fit. Try a wider BPM range or fewer filters."
                    : "Try a wider BPM range or fewer filters.")
            } actions: {
                Button("Clear Filters") { library.filter = SongFilter() }
            }
        } else if !library.searchText.isEmpty {
            ContentUnavailableView.search(text: library.searchText)
        } else if library.trackCount == 0, !library.isScanning {
            ContentUnavailableView("No Songs Found", systemImage: "music.note",
                                   description: Text("These folders have no MP3, AAC, ALAC, FLAC, WAV or AIFF files."))
        }
    }
}

/// What right-clicking songs in a table offers.
@MainActor func songMenu(for ids: Set<Track.ID>, in list: [Track], library: LibraryModel, player: Player,
                         showSong: @escaping (Track.ID) -> Void, showArtist: @escaping (ArtistEntry.ID) -> Void) -> [NSMenuItem] {
    var items: [NSMenuItem] = []
    if let id = ids.first, ids.count == 1, let track = library.track(id) {
        items += [
            ActionItem("Show Song Info") { showSong(id) },
            ActionItem("Play") { player.play(track, in: list) },
            ActionItem("Build a Set…", enabled: library.canBuildSet(through: [id])) { library.setSeeds = [id] },
            ActionItem("Find Similar Artists") { showArtist(ArtistName.normalize(track.primaryArtist)) },
            .separator(),
        ]
    }
    if ids.count > 1 {
        let chosen = list.map(\.id).filter(ids.contains)
        items += [ActionItem("Build a Set Through These…", enabled: library.canBuildSet(through: chosen)) { library.setSeeds = chosen }, .separator()]
    }
    let vibes = NSMenu()
    vibes.autoenablesItems = false
    vibes.items = library.customVibes.map { vibe in
        ActionItem(vibe.name, enabled: !ids.isSubset(of: vibe.examples)) { library.add(ids, to: vibe.id) }
    }
    if !vibes.items.isEmpty { vibes.addItem(.separator()) }
    vibes.addItem(ActionItem("New Vibe…") { library.naming = .new(from: ids.sorted()) })
    let add = NSMenuItem(title: "Add to Vibe", action: nil, keyEquivalent: "")
    add.submenu = vibes
    return items + [
        add,
        .separator(),
        ActionItem("Double BPM") { library.scaleBPM(ids, by: 2) },
        ActionItem("Halve BPM") { library.scaleBPM(ids, by: 0.5) },
        ActionItem("Undo BPM Changes", enabled: ids.contains { library.track($0)?.correctedBPM != nil }) { library.resetBPM(ids) },
        .separator(),
        ActionItem("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting(ids.map { URL(fileURLWithPath: $0) }) },
    ]
}

extension Track {
    /// Below this the model is spread over several keys and its choice is a hint at best.
    private static let sureEnough = 0.2

    func bpmLabel(preferTags: Bool) -> (text: String, help: String)? {
        bpm(preferTags: preferTags).map { bpm in
            let help = switch bpm.source {
            case .corrected: "Changed by you"
            case .tag: "From the file’s tags" + (detectedBPM.map { " (detected: \($0.formatted()))" } ?? "")
            case .detected: "Detected from the audio"
            }
            return (bpm.value.formatted(.number.precision(.fractionLength(0...1)).grouping(.never)), help)
        }
    }

    func keyLabel(preferTags: Bool) -> (camelot: String, color: NSColor, name: String, isUnsure: Bool, help: String)? {
        key(preferTags: preferTags).map { key in
            let unsure = key.source == .detected && (keyConfidence ?? 0) < Self.sureEnough
            let help = key.source == .tag ? "From the file’s tags" + (detectedKey.map { " (detected: \($0.name))" } ?? "")
                : unsure ? "Detected from the audio, but it’s a close call" : "Detected from the audio"
            return (key.value.camelot, .camelot[key.value.camelotNumber - 1], key.value.name + (unsure ? " ?" : ""), unsure, help)
        }
    }

    /// Stands in for a BPM or key that isn't known.
    var pendingLabel: (text: String, help: String) {
        (needsAnalysis ? "…" : "–", needsAnalysis ? "Will be found while your Mac is plugged in and idle" : analysisError ?? "Couldn’t be determined")
    }
}

// Rows take plain values: AppKit can lay out a recycled one before SwiftUI has
// given it an environment, and reading a missing model there is a crash.
struct BPMCell: View {
    let track: Track
    let preferTags: Bool

    var body: some View {
        if let bpm = track.bpmLabel(preferTags: preferTags) {
            Text(bpm.text).monospacedDigit().help(bpm.help)
        } else {
            Pending(track: track)
        }
    }
}

struct KeyCell: View {
    @Environment(\.backgroundProminence) private var prominence
    let track: Track
    let preferTags: Bool

    var body: some View {
        if let key = track.keyLabel(preferTags: preferTags) {
            HStack(spacing: 6) {
                Text(key.camelot).monospacedDigit().fontWeight(.medium).fixedSize()
                    .foregroundStyle(prominence == .increased ? AnyShapeStyle(.primary) : AnyShapeStyle(Color(nsColor: key.color))).frame(minWidth: 28, alignment: .leading)
                Text(key.name).foregroundStyle(.secondary)
            }
            .opacity(key.isUnsure ? 0.6 : 1).help(key.help)
        } else {
            Pending(track: track)
        }
    }
}

private struct Pending: View {
    let track: Track
    var body: some View {
        Text(track.pendingLabel.text).foregroundStyle(.tertiary).help(track.pendingLabel.help)
    }
}
