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
    @State private var mix: VibeMix?
    @AppStorage("mixHalfAndDouble") private var halfAndDouble = false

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
                Toggle("VibeMix", isOn: Binding(get: { isMix }, set: { library.setMix($0, for: vibe.id) })).toggleStyle(.switch)
                    .help("Puts the example songs in the order they mix best, and adds songs between them that lead from one tempo, key, vibe and genre to the next")
                ExportVibeMenu(vibe: vibe, library: library).fixedSize()
                    .help(isMix ? "Saves the mix as a playlist, in this order" : "Saves the example songs and the ones like them as a playlist")
            }
            .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 24).padding(.vertical, 16)
            Divider()
            if examples.isEmpty {
                ContentUnavailableView("Add Some Songs", systemImage: "waveform", description: Text(
                    "Find a few songs with this vibe, then right-click them and choose Add to Vibe. Three to five that share the feeling work well."))
            } else {
                List(selection: $selection) {
                    if isMix { mixed } else {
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
        .task(id: isMix ? library.mixVersion(for: vibe, halfAndDouble: halfAndDouble) : nil) {
            guard isMix else { return }
            let made = await library.mix(for: vibe, halfAndDouble: halfAndDouble)
            if !Task.isCancelled { mix = made }
        }
        .navigationTitle(vibe.name)
        .navigationSubtitle("Vibe")
    }

    private var isMix: Bool { vibe.isMix == true }

    @ViewBuilder private var mixed: some View {
        if let mix {
            if !mix.unplaced.isEmpty {
                Section("Not in the mix yet") {
                    HStack {
                        Text("A song needs a BPM and key to be mixed.").foregroundStyle(.secondary)
                        Spacer()
                        VibeCheckButton(subject: .album, songs: mix.unplaced.map(\.id), title: mix.unplaced.count == 1 ? "Vibe Check this Song" : "Vibe Check these Songs")
                    }
                    ForEach(mix.unplaced) { track in
                        row(track, "minus.circle", "Remove from this vibe") { library.remove([track.id], from: vibe.id) }
                    }
                }
            }
            Section {
                ForEach(Array(mix.steps.enumerated()), id: \.element.id) { i, step in
                    if i > 0, step.match == nil {
                        Label("Nothing in your library fills this gap", systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(.secondary)
                    }
                    mixedRow(step, before: i > 0 ? mix.steps[i - 1] : nil)
                }
            } header: {
                HStack {
                    Text(summary(mix))
                    Spacer()
                    Button("Refresh", systemImage: "arrow.clockwise") {
                        Task { self.mix = await library.mix(for: vibe, halfAndDouble: halfAndDouble, refresh: true) }
                    }
                    .buttonStyle(.borderless).help("Looks for better songs among those analyzed since this mix was made")
                }
            }
        } else {
            HStack { ProgressView().controlSize(.small); Text("Mixing…").foregroundStyle(.secondary) }
        }
    }

    private func summary(_ mix: VibeMix) -> String {
        let own = mix.steps.count(where: \.isOwn), added = mix.steps.count - own
        guard own > 1 else { return "Add at least two songs with a known BPM and key" }
        return added == 0 ? "These already mix, in this order" : "\(own) of your songs, and \(added) in between"
    }

    /// How a song starts and ends where that isn't the BPM or key shown, since that is what it's mixed by.
    private func edges(_ step: VibeMix.Step) -> String? {
        let track = step.track
        guard let whole = track.mixing(at: nil, preferTags: library.preferTags) else { return nil }
        func place(_ edge: SongEdge?) -> String? {
            guard let edge, let own = track.mixing(at: edge, preferTags: library.preferTags) else { return nil }
            let parts = [own.bpm == whole.bpm ? nil : "at \(own.bpm.formatted(.number.precision(.fractionLength(0...1)))) BPM",
                         own.key == whole.key ? nil : "in \(own.key.camelot)"].compactMap { $0 }
            return parts.isEmpty ? nil : parts.joined(separator: " ")
        }
        let text = [step.match == nil ? nil : place(track.opening).map { "starts \($0)" }, place(track.ending).map { "ends \($0)" }].compactMap { $0 }.joined(separator: ", ")
        return text.isEmpty ? nil : text.prefix(1).uppercased() + text.dropFirst()
    }

    private func mixedRow(_ step: VibeMix.Step, before: VibeMix.Step?) -> some View {
        HStack(spacing: 12) {
            Image(systemName: step.isOwn ? "star.fill" : "arrow.turn.down.right").frame(width: 18)
                .foregroundStyle(step.isOwn ? AnyShapeStyle(.tint) : AnyShapeStyle(.tertiary))
                .help(step.isOwn ? "One of your example songs" : "Leads from the song before to the one after").accessibilityLabel(step.isOwn ? "Example" : "In between")
            SongRow(track: step.track, preferTags: library.preferTags, playing: player.track?.id == step.id && player.isPlaying,
                    note: step.match?.relation.label ?? (before == nil ? "Starts the mix" : "Doesn’t mix"), starts: edges(step),
                    vibe: before.flatMap { library.vibes.comparison(of: step.id, with: $0.id) }, genre: step.genre, tempo: step.match?.tempoLabel,
                    open: { showSong(step.id) }, play: { player.toggle(step.track, in: songs) })
            Button { step.isOwn ? library.remove([step.id], from: vibe.id) : library.add([step.id], to: vibe.id) } label: {
                Image(systemName: step.isOwn ? "minus.circle" : "plus.circle").font(.title3)
            }
            .buttonStyle(.plain).foregroundStyle(.secondary)
            .help(step.isOwn ? "Remove from this vibe" : "Add as an example, to keep it in the mix")
            .accessibilityLabel("\(step.isOwn ? "Remove from this vibe" : "Add as an example"): \(step.track.title)")
        }
        .tag(step.id)
    }

    /// Everything listed, in order.
    private var songs: [Track] { isMix ? mix?.songs ?? [] : vibe.examples.compactMap(library.track) + matches }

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
