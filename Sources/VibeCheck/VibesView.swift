import MusicCore
import SwiftUI

/// One of the user's own vibes: the songs that define it, and what else fits.
struct VibeDetail: View {
    @Environment(LibraryModel.self) private var library
    @Environment(Player.self) private var player
    let vibe: CustomVibe
    let showSong: (Track.ID) -> Void
    @State private var selection: Set<Track.ID> = []
    @State private var matches: [Track] = []

    var body: some View {
        let examples = vibe.examples.compactMap(library.track)
        // As on the song page, the header stays put and the songs scroll.
        VStack(spacing: 0) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(vibe.name).font(.largeTitle.bold()).lineLimit(2).textSelection(.enabled).help(vibe.name)
                    Text(examples.count == 1 ? "1 example song" : "\(examples.count) example songs").foregroundStyle(.secondary)
                }
                Spacer()
                ExportVibeMenu(vibe: vibe, library: library).fixedSize().help("Saves the example songs and the ones like them as a playlist")
            }
            .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 24).padding(.vertical, 16)
            Divider()
            if examples.isEmpty {
                ContentUnavailableView("Add Some Songs", systemImage: "waveform", description: Text(
                    "Find a few songs with this vibe, then right-click them and choose Add to Vibe. Three to five that share the feeling work well."))
            } else {
                List(selection: $selection) {
                    Section("Example songs") {
                        ForEach(examples) { track in
                            row(track, "minus.circle", "Remove from this vibe") { library.remove([track.id], from: vibe.id) }
                        }
                    }
                    Section("More like these") {
                        if matches.isEmpty {
                            Text(examples.contains(where: \.needsVibe) ? "Waiting for the example songs to be heard, which happens while your Mac is plugged in and idle." : "No other songs to compare yet.")
                                .foregroundStyle(.secondary)
                        }
                        ForEach(matches) { track in
                            row(track, "plus.circle", "Add as an example") { library.add([track.id], to: vibe.id) }
                        }
                    }
                }
                .contextMenu(forSelectionType: Track.ID.self) { ids in
                    if let id = ids.first, ids.count == 1, let track = library.track(id) {
                        Button("Show Song Info") { showSong(id) }
                        Button("Play") { player.play(track, in: songs) }
                    }
                    if !ids.isEmpty {
                        if !ids.isSubset(of: vibe.examples) { Button("Add as Example") { library.add(ids, to: vibe.id) } }
                        if !ids.isDisjoint(with: vibe.examples) { Button("Remove From This Vibe") { library.remove(ids, from: vibe.id) } }
                    }
                } primaryAction: { ids in
                    if let id = ids.first, ids.count == 1 { showSong(id) }
                }
            }
        }
        .task(id: "\(library.revision) \(vibe.examples)") {
            let found = await library.matches(for: vibe)
            if !Task.isCancelled { matches = found }
        }
        .navigationTitle(vibe.name)
        .navigationSubtitle("Vibe")
    }

    /// Everything listed, in order.
    private var songs: [Track] { vibe.examples.compactMap(library.track) + matches }

    private func row(_ track: Track, _ symbol: String, _ label: String, action: @escaping () -> Void) -> some View {
        HStack(spacing: 12) {
            SongListRow(track: track, showArtist: true, preferTags: library.preferTags,
                        playing: player.track?.id == track.id && player.isPlaying) {
                player.toggle(track, in: songs)
            }
            Button(action: action) { Image(systemName: symbol).font(.title3) }
                .buttonStyle(.plain).foregroundStyle(.secondary).help(label).accessibilityLabel("\(label): \(track.title)")
        }
        .tag(track.id)
    }
}

// Menus are built outside the view tree, so this is handed the library; see BPMCell.
struct AddToVibeMenu: View {
    let songs: [Track.ID]
    let library: LibraryModel

    var body: some View {
        Menu("Add to Vibe") {
            ForEach(library.customVibes) { vibe in
                Button(vibe.name) { library.add(songs, to: vibe.id) }.disabled(songs.allSatisfy(vibe.examples.contains))
            }
            if !library.customVibes.isEmpty { Divider() }
            Button("New Vibe…") { library.naming = .new(from: songs) }
        }
    }
}

struct ExportVibeMenu: View {
    let vibe: CustomVibe
    let library: LibraryModel

    var body: some View {
        Menu("Export to Playlist") {
            Button("rekordbox and Other DJ Apps (M3U8)…") { library.export(vibe, as: .m3u8) }
            Button("rekordbox xml Library, With BPM and Key…") { library.export(vibe, as: .rekordbox) }
        }
        .disabled(!vibe.examples.contains { library.track($0) != nil })
    }
}

struct VibeSidebarRow: View {
    let vibe: CustomVibe
    let library: LibraryModel
    @State private var confirming = false

    var body: some View {
        Label(vibe.name, systemImage: "waveform")
            .contextMenu {
                Button("Rename…") { library.naming = .rename(vibe) }
                ExportVibeMenu(vibe: vibe, library: library)
                Button("Delete…", role: .destructive) { confirming = true }
            }
            .confirmationDialog("Delete “\(vibe.name)”?", isPresented: $confirming) {
                Button("Delete Vibe", role: .destructive) { library.deleteVibe(vibe.id) }
            } message: { Text("Its songs stay in your library.") }
    }
}

/// Asks for the name of a new or existing vibe.
struct VibeNameSheet: View {
    let naming: VibeNaming
    let save: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title).font(.headline)
            TextField("Name", text: $name, prompt: Text("Rainy night drive")).textFieldStyle(.roundedBorder).labelsHidden()
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                // Return runs the action as it was when the button was first enabled, after one letter, so
                // the name has to be read inside it and not worked out beforehand.
                Button(isNew ? "Create" : "Rename") { save(trimmed); dismiss() }
                    .keyboardShortcut(.defaultAction).disabled(trimmed.isEmpty)
            }
        }
        .padding(20).frame(width: 340)
        .onAppear { if case .rename(let vibe) = naming { name = vibe.name } }
    }

    private var trimmed: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }

    private var isNew: Bool { if case .new = naming { true } else { false } }

    private var title: String {
        switch naming {
        case .rename: "Rename Vibe"
        case .new(let songs) where songs.isEmpty: "New Vibe"
        case .new(let songs): songs.count == 1 ? "New Vibe From 1 Song" : "New Vibe From \(songs.count) Songs"
        }
    }
}

// Takes plain values rather than reading the environment; see BPMCell.
struct SongListRow: View {
    let track: Track
    /// Shown before the title, or nil to leave no room for one.
    var number: String?
    let showArtist: Bool
    let preferTags: Bool
    let playing: Bool
    let play: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Button(action: play) { Image(systemName: playing ? "pause.fill" : "play.fill").frame(width: 16) }
                .buttonStyle(.plain).foregroundStyle(.secondary)
                .accessibilityLabel(playing ? "Pause \(track.title)" : "Play \(track.title)")
            if let number {
                Text(number).monospacedDigit().foregroundStyle(.secondary).frame(width: 24, alignment: .trailing)
            }
            VStack(alignment: .leading, spacing: 1) {
                Text(track.title).lineLimit(1)
                if showArtist { Text(track.artist).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            BPMCell(track: track, preferTags: preferTags).frame(width: 56, alignment: .leading)
            KeyCell(track: track, preferTags: preferTags).frame(width: 125, alignment: .leading)
            Text(time(track.duration)).monospacedDigit().foregroundStyle(.secondary).frame(width: 48, alignment: .trailing)
        }
        .padding(.vertical, 4)
        .alignmentGuide(.listRowSeparatorLeading) { _ in 0 }
    }
}
