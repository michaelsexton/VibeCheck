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
    @State private var isPicking = false
    @State private var showsRejected = false
    /// Picks that nothing else could take the place of.
    @State private var unswappable: Set<Track.ID> = []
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
                    .help("Picks songs that lead into the first example, from each to the next and on from the last, by tempo, key, vibe and genre")
                if library.packaging.contains(vibe.id) { ProgressView().controlSize(.small).help("Exporting…").accessibilityLabel("Exporting") }
                ExportVibeMenu(vibe: vibe, library: library).fixedSize()
                    .help("Saves the example songs as a playlist, for rekordbox with beatgrids, or as a zip with their files")
            }
            .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 24).padding(.top, 16).padding(.bottom, isMix ? 8 : 16)
            if isMix {
                HStack(spacing: 16) {
                    TempoField(title: "Start at", bpm: vibe.startBPM) { library.setMixStart($0, for: vibe.id) }
                        .help("Adds songs that lead from this tempo to the first example. Leave it empty to start with any song that fits.")
                    TempoField(title: "Finish at", bpm: vibe.finishBPM) { library.setMixFinish($0, for: vibe.id) }
                        .help("Adds songs that lead from the last example to this tempo. Leave it empty to finish with any song that fits.")
                    Spacer()
                }
                .padding(.horizontal, 24).padding(.bottom, 12).id(vibe.id)
            }
            Divider()
            if examples.isEmpty {
                ContentUnavailableView("Add Some Songs", systemImage: "waveform", description: Text(
                    "Find a few songs with this vibe, then right-click them and choose Add to Vibe. Three to five that share the feeling work well."))
            } else {
                List(selection: $selection) {
                    Section("Example songs") {
                        ForEach(examples) { track in
                            row(track, after: before(track, in: examples), "minus.circle", "Remove from this vibe") { library.remove([track.id], from: vibe.id) }
                        }
                        .onMove { library.moveExamples(examples.map(\.id), from: $0, to: $1, in: vibe.id) }
                    }
                    Section {
                        if isMix { mixed } else {
                            if matches.isEmpty {
                                Text(examples.contains(where: \.needsVibe) ? "Waiting for the example songs to be heard, which happens while your Mac is plugged in and idle." : "No other songs to compare yet.")
                                    .foregroundStyle(.secondary)
                            }
                            ForEach(matches) { track in
                                row(track, isSuggestion: true, "plus.circle", "Add as an example") { library.add([track.id], to: vibe.id) }
                            }
                        }
                    } header: {
                        HStack {
                            Text("More like these")
                            Spacer()
                            if !rejected.isEmpty {
                                Button("\(rejected.count) turned down") { showsRejected = true }.buttonStyle(.borderless)
                                    .help("Songs you said don’t have this vibe")
                                    .popover(isPresented: $showsRejected, arrowEdge: .bottom) { RejectedSongs(songs: rejected) { library.allow([$0], for: vibe.id) } }
                            }
                            if isMix {
                                if isPicking { ProgressView().controlSize(.small) }
                                Group {
                                    Button("Try other songs", systemImage: "shuffle") { pick(.others) }.disabled(mix?.picks.isEmpty != false)
                                        .help("Replaces these with the next best songs that haven’t been shown yet")
                                    Button("Refresh", systemImage: "arrow.clockwise") { pick(.refresh) }
                                        .help("Goes back to the best songs, counting those analyzed since these were picked")
                                }
                                .buttonStyle(.borderless).disabled(isPicking)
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
                        if !ids.isSubset(of: vibe.examples) {
                            Button("Add as Example") { add(ids) }
                            Button("Not This") { reject(ids.subtracting(vibe.examples)) }.disabled(isPicking)
                        }
                        if ids.count > 1, ids.isSubset(of: vibe.examples) {
                            let chosen = vibe.examples.filter(ids.contains)
                            Button("Build a Set Through These…") { library.setSeeds = chosen }.disabled(!library.canBuildSet(through: chosen))
                        }
                        if !ids.isDisjoint(with: vibe.examples) { Button("Remove From This Vibe") { library.remove(ids, from: vibe.id) } }
                    }
                } primaryAction: { ids in
                    if let id = ids.first, ids.count == 1 { showSong(id) }
                }
            }
        }
        .task(id: "\(library.revision) \(vibe.examples) \(vibe.rejected ?? [])") {
            let found = await library.matches(for: vibe)
            if !Task.isCancelled { matches = found }
        }
        .task(id: isMix ? library.mixVersion(for: vibe, halfAndDouble: halfAndDouble) : nil) {
            guard isMix else { return }
            let made = await library.mix(for: vibe, halfAndDouble: halfAndDouble)
            if !Task.isCancelled { (mix, unswappable) = (made, []) }
        }
        .navigationTitle(vibe.name)
        .navigationSubtitle("Vibe")
    }

    private func pick(_ change: LibraryModel.MixChange) {
        isPicking = true
        Task {
            mix = await library.mix(for: vibe, halfAndDouble: halfAndDouble, change)
            unswappable = []
            isPicking = false
        }
    }

    private func add(_ ids: Set<Track.ID>) { library.add(ids, to: vibe.id, in: isMix ? mix ?? VibeMix() : VibeMix()) }

    /// Songs turned down, latest first.
    private var rejected: [Track] { (vibe.rejected ?? []).reversed().compactMap(library.track) }

    /// Turns songs down for good. In a mix, others that fit there take their places.
    private func reject(_ ids: Set<Track.ID>) {
        library.reject(ids, from: vibe.id)
        selection.subtract(ids)
        guard isMix, let shown = mix?.picks.map(\.id).filter(ids.contains), !shown.isEmpty else { return }
        isPicking = true
        Task {
            for id in shown {
                guard let now = library.customVibes.first(where: { $0.id == vibe.id }) else { break }
                if let swapped = await library.swap(id, in: now, halfAndDouble: halfAndDouble) { mix = swapped }
            }
            // Works out afresh what is left if one of them had no replacement.
            if let now = library.customVibes.first(where: { $0.id == vibe.id }) { mix = await library.mix(for: now, halfAndDouble: halfAndDouble) }
            unswappable = []
            isPicking = false
        }
    }

    private func rejectButton(_ track: Track) -> some View {
        Button { reject([track.id]) } label: { Image(systemName: "hand.thumbsdown").font(.title3) }
            .buttonStyle(.plain).foregroundStyle(.secondary).disabled(isPicking)
            .help(isMix ? "Not this: puts another song here, and stops suggesting this one for this vibe"
                : "Not this: stops suggesting it for this vibe, and suggests fewer songs like it")
            .accessibilityLabel("Not this: \(track.title)")
    }

    private func swap(_ id: Track.ID) {
        isPicking = true
        Task {
            if let swapped = await library.swap(id, in: vibe, halfAndDouble: halfAndDouble) {
                mix = swapped
                // Other songs may fit now that their neighbor has changed.
                unswappable = []
            } else {
                unswappable.insert(id)
            }
            isPicking = false
        }
    }

    private var isMix: Bool { vibe.isMix == true }

    /// The songs that lead into the first example, from each to the next, and on from the last.
    @ViewBuilder private var mixed: some View {
        if let mix {
            if !mix.unplaced.isEmpty {
                HStack {
                    Text("\(mix.unplaced.map(\.title).formatted(.list(type: .and))) can’t be mixed without a BPM and key.").foregroundStyle(.secondary).lineLimit(2)
                    Spacer()
                    VibeCheckButton(subject: .song, songs: mix.unplaced.map(\.id), title: mix.unplaced.count == 1 ? nil : "Vibe Check these Songs")
                }
                .selectionDisabled()
            }
            if let first = mix.first, let bpm = mix.startBPM {
                caption("From \(Self.tempo(bpm)) to \(place(first, at: first.opening))", note(mix.leadIn, "starts"))
                ForEach(Array((mix.leadIn ?? []).enumerated()), id: \.element.id) { i, step in
                    mixedRow(step, beside: i + 1 < mix.leadIn!.count ? mix.leadIn![i + 1].track : first, isBefore: true)
                }
            } else if let first = mix.first {
                caption("Before \(place(first, at: first.opening))", mix.previous.isEmpty ? "Nothing in your library leads into this" : nil)
                ForEach(mix.previous) { mixedRow($0, beside: first, isBefore: true) }
            }
            // Those that already mix need nothing.
            ForEach(mix.gaps.filter { $0.steps?.isEmpty != true }) { gap in
                caption("From \(place(gap.from, at: gap.from.ending)) to \(place(gap.to, at: gap.to.opening))",
                        gap.steps == nil ? "Nothing in your library fills this gap" : nil)
                ForEach(Array((gap.steps ?? []).enumerated()), id: \.element.id) { i, step in
                    mixedRow(step, beside: i == 0 ? gap.from : gap.steps![i - 1].track)
                }
            }
            if let last = mix.last, let bpm = mix.finishBPM {
                caption("From \(place(last, at: last.ending)) to \(Self.tempo(bpm))", note(mix.leadOut, "finishes"))
                ForEach(Array((mix.leadOut ?? []).enumerated()), id: \.element.id) { i, step in
                    mixedRow(step, beside: i == 0 ? last : mix.leadOut![i - 1].track)
                }
            } else if let last = mix.last {
                caption("After \(place(last, at: last.ending))", mix.next.isEmpty ? "Nothing in your library mixes with this" : nil)
                ForEach(mix.next) { mixedRow($0, beside: last) }
            }
        } else {
            HStack { ProgressView().controlSize(.small); Text("Mixing…").foregroundStyle(.secondary) }
        }
    }

    private static func tempo(_ bpm: Double) -> String { "\(bpm.formatted(.number.precision(.fractionLength(0...1)))) BPM" }

    private func note(_ steps: [VibeMix.Step]?, _ does: String) -> String? {
        guard let steps else { return "Nothing in your library leads there" }
        return steps.isEmpty ? "It already \(does) at about that tempo" : nil
    }

    private func caption(_ text: String, _ note: String?) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(text).font(.callout.weight(.medium)).lineLimit(1).help(text)
            if let note { Text(note).font(.caption).foregroundStyle(.secondary) }
        }
        .padding(.top, 8).selectionDisabled()
    }

    /// Such as "Dreamin' (102 BPM, 10A)", with the BPM and key it starts or ends with.
    private func place(_ track: Track, at edge: SongEdge?) -> String {
        guard let place = track.mixing(at: edge, preferTags: library.preferTags) else { return track.title }
        return "\(track.title) (\(place.bpm.formatted(.number.precision(.fractionLength(0...1)))) BPM, \(place.key.camelot))"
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
        let text = [place(track.opening).map { "starts \($0)" }, place(track.ending).map { "ends \($0)" }].compactMap { $0 }.joined(separator: ", ")
        return text.isEmpty ? nil : text.prefix(1).uppercased() + text.dropFirst()
    }

    /// `neighbor` is the song it is compared with.
    private func mixedRow(_ step: VibeMix.Step, beside neighbor: Track, isBefore: Bool = false) -> some View {
        HStack(spacing: 12) {
            SongRow(track: step.track, preferTags: library.preferTags, playing: player.track?.id == step.id && player.isPlaying,
                    note: step.match.relation.label, starts: edges(step), vibe: library.vibes.comparison(of: step.id, with: neighbor.id),
                    genre: step.genre, tempo: step.match.tempoLabel, showsCollection: true,
                    mix: isBefore ? SongMix(from: step.id, to: neighbor.id) : SongMix(from: neighbor.id, to: step.id), play: { player.toggle(step.track, in: songs) })
            TransitionButton(from: isBefore ? step.track : neighbor, to: isBefore ? neighbor : step.track, preferTags: library.preferTags, player: player)
            Button { swap(step.id) } label: { Image(systemName: "arrow.triangle.2.circlepath").font(.title3) }
                .buttonStyle(.plain).foregroundStyle(.secondary).disabled(isPicking || unswappable.contains(step.id))
                .help(unswappable.contains(step.id) ? "No other song in your library fits here" : "Swap this song for the next best one that fits here")
                .accessibilityLabel("Swap for another song: \(step.track.title)")
            rejectButton(step.track)
            Button { add([step.id]) } label: { Image(systemName: "plus.circle").font(.title3) }
                .buttonStyle(.plain).foregroundStyle(.secondary).help("Add as an example, in this place").accessibilityLabel("Add as an example: \(step.track.title)")
        }
        .tag(step.id)
    }

    /// What next and previous go through: everything listed, in the order it would be mixed.
    private var songs: [Track] {
        if isMix, let mix { return mix.previous.map(\.track) + mix.songs + mix.next.map(\.track) }
        return vibe.examples.compactMap(library.track) + matches
    }

    /// What leads into an example: the last song that VibeMix put before it, or the example before it. Nil if that doesn't mix.
    private func before(_ track: Track, in examples: [Track]) -> Track? {
        if isMix, let steps = mix?.gaps.first(where: { $0.to.id == track.id })?.steps, let last = steps.last { return last.track }
        if isMix, mix?.first?.id == track.id, let last = mix?.leadIn?.last { return last.track }
        guard let place = examples.firstIndex(of: track), place > 0 else { return nil }
        return Transition.match(from: examples[place - 1], to: track, preferTags: library.preferTags) == nil ? nil : examples[place - 1]
    }

    private func row(_ track: Track, after previous: Track? = nil, isSuggestion: Bool = false, _ symbol: String, _ label: String, action: @escaping () -> Void) -> some View {
        HStack(spacing: 12) {
            SongListRow(track: track, showArtist: true, showsCollection: isSuggestion, mix: isSuggestion ? nil : previous.map { SongMix(from: $0.id, to: track.id) }, preferTags: library.preferTags,
                        playing: player.track?.id == track.id && player.isPlaying) {
                player.toggle(track, in: songs)
            }
            if isSuggestion { rejectButton(track) } else { TransitionButton(from: previous, to: track, preferTags: library.preferTags, player: player) }
            Button(action: action) { Image(systemName: symbol).font(.title3) }
                .buttonStyle(.plain).foregroundStyle(.secondary).help(label).accessibilityLabel("\(label): \(track.title)")
        }
        .tag(track.id)
    }
}

/// A tempo that can be left empty. Typing it changes nothing until Return is pressed or the field is left.
private struct TempoField: View {
    let title: String
    let bpm: Double?
    let save: (Double?) -> Void
    @State private var text = ""
    @FocusState private var isFocused: Bool

    var body: some View {
        HStack(spacing: 6) {
            Text(title)
            TextField(title, text: $text, prompt: Text("Any")).textFieldStyle(.roundedBorder).labelsHidden().multilineTextAlignment(.trailing)
                .frame(width: 60).focused($isFocused).onSubmit(finish)
            Text("BPM").foregroundStyle(.secondary)
        }
        .onChange(of: isFocused) { if !isFocused { finish() } }
        .onChange(of: bpm, initial: true) { show() }
    }

    private func show() { text = bpm.map { $0.formatted(.number.precision(.fractionLength(0...1)).grouping(.never)) } ?? "" }

    private func finish() {
        let typed = text.trimmingCharacters(in: .whitespaces)
        // What isn't a number leaves it as it was.
        let new = typed.isEmpty ? nil : (try? Double(typed, format: .number)) ?? bpm
        if new != bpm { save(new) }
        show()
    }
}

/// Says that a song is from a mix or compilation, where it may have been cut from what came before and after it.
struct CollectionNote: View {
    @Environment(LibraryModel.self) private var library
    let track: Track
    @State private var ends: SongEnds?

    var body: some View {
        if let collection = library.collection(of: track.id) {
            let isCut = ends?.isCut == true
            Label(collection.label(ends), systemImage: isCut ? "scissors" : "square.stack")
                .font(.caption).foregroundStyle(isCut ? AnyShapeStyle(.orange) : AnyShapeStyle(.secondary)).lineLimit(1)
                .help("On “\(track.album ?? "")”. " + (isCut ? "It stops at full volume, so it may be hard to mix out of. " : "") + "This doesn’t affect how songs are picked.")
                .task(id: track) { ends = await library.ends(of: track) }
        }
    }
}

struct SongMix: Hashable {
    let from: Track.ID, to: Track.ID
}

/// Says that both songs have vocals while one is mixed into the other.
struct ClashNote: View {
    @Environment(LibraryModel.self) private var library
    let mix: SongMix
    @State private var clashes = false

    private struct Request: Hashable {
        let mix: SongMix
        let points: [MixPoints?], changes: [Date?], tempos: [Double?]
    }

    var body: some View {
        let songs = [library.track(mix.from), library.track(mix.to)]
        // Something has to be there for the task to run.
        ZStack {
            if clashes {
                Label("Vocals may clash", systemImage: "music.mic").font(.caption).foregroundStyle(.orange).lineLimit(1)
                    .help("Both songs have vocals while “\(songs[0]?.title ?? "")” is mixed into “\(songs[1]?.title ?? "")”. Moving a mix point on either song’s page can avoid that. This doesn’t affect how songs are picked.")
            } else {
                Color.clear.frame(width: 1, height: 0)
            }
        }
        .task(id: Request(mix: mix, points: songs.map { $0?.adjustedMix }, changes: songs.map { $0?.modified }, tempos: songs.map { $0?.bpm(preferTags: library.preferTags)?.value })) {
            let found = await library.vocalsClash(from: mix.from, to: mix.to) ?? false
            if !Task.isCancelled { clashes = found }
        }
    }
}

private struct RejectedSongs: View {
    let songs: [Track]
    let allow: (Track.ID) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Not this vibe").font(.headline)
            ScrollView {
                VStack(spacing: 8) {
                    ForEach(songs) { track in
                        HStack {
                            VStack(alignment: .leading, spacing: 1) {
                                Text(track.title).lineLimit(1)
                                Text(track.artist).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            }
                            Spacer()
                            Button("Allow Again") { allow(track.id) }.help("Lets this song be suggested for this vibe again")
                        }
                    }
                }
            }
            .frame(height: min(320, Double(songs.count) * 42))
        }
        .padding(16).frame(width: 360)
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
        Menu("Export") {
            Button("Export Vibe to Playlist…") { library.export(vibe, as: .playlist) }
            Button("Export Vibe to rekordbox XML…") { library.export(vibe, as: .rekordbox) }.disabled(library.packaging.contains(vibe.id))
            Button("Export Vibe as a Package…") { library.export(vibe, as: .package) }.disabled(library.packaging.contains(vibe.id))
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
    /// Whether to say so if it's from a mix or compilation.
    var showsCollection = false
    /// The two songs that are mixed here, to say so if their vocals clash.
    var mix: SongMix?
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
                if showsCollection { CollectionNote(track: track) }
                if let mix { ClashNote(mix: mix) }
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
