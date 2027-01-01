import MusicCore
import SwiftUI

/// Everything about one song: what mixes with it, and what resembles it here and elsewhere.
struct SongDetail: View {
    @Environment(LibraryModel.self) private var library
    @Environment(AccountsModel.self) private var accounts
    @Environment(Player.self) private var player
    let id: Track.ID
    let showSong: (Track.ID) -> Void
    let showElsewhere: (SimilarSong) -> Void
    let showElsewhereArtist: (SimilarArtist) -> Void
    let showArtist: (ArtistEntry.ID) -> Void

    @AppStorage("mixHalfAndDouble") private var halfAndDouble = false
    @AppStorage("mixRelatedGenres") private var relatedGenres = false
    @State private var found = LibraryModel.Companions()
    @State private var songs: SongReport?
    @State private var artists: SimilarityReport?
    @State private var matchesShown = Self.fewMatches
    @State private var attempt = 0
    @State private var error: String?

    private static let fewMatches = 12

    var body: some View {
        if let track = library.track(id) {
            // The header stays put; only the lists below it scroll.
            VStack(spacing: 0) {
                header(track).padding(.horizontal, 24).padding(.vertical, 16)
                Divider()
                ScrollView {
                    VStack(alignment: .leading, spacing: 28) {
                        vibe(track)
                        mixing(track)
                        similarHere(track)
                        similarElsewhere
                        similarArtists
                    }
                    .padding(24).frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .colored(by: ArtSource([track]))
            .navigationTitle(track.title)
            .navigationSubtitle(track.artist)
            .task(id: track.inspectionVersion) { await library.inspect(id) }
            .task(id: "\(attempt) \(accounts.credentials.lastFM.apiKey)") { await load(track) }
            .task(id: "\(library.revision) \(halfAndDouble) \(library.preferTags) \(songs != nil) \(artists != nil)") { await recompute() }
        } else {
            ContentUnavailableView("Song Not in Library", systemImage: "music.note", description: Text("It may have been moved or removed."))
        }
    }

    // MARK: Loading

    private func load(_ track: Track) async {
        error = nil
        let lastFM = accounts.credentials.lastFM, refresh = attempt > 0
        let mbid = library.artists.first { $0.id == ArtistName.normalize(track.primaryArtist) }?.mbid
        async let songReport = library.similarSongs(to: track, lastFM: lastFM, refresh: refresh)
        async let artistReport = library.similarity(for: track.primaryArtist, mbid: mbid, lastFM: lastFM, refresh: refresh)
        do {
            songs = try await songReport
            artists = try await artistReport
        } catch {
            if !Task.isCancelled { self.error = error.localizedDescription }
        }
    }

    private func recompute() async {
        guard let track = library.track(id) else { return }
        let found = await library.companions(of: track, halfAndDouble: halfAndDouble, suggested: songs?.songs ?? [], artists: artists?.similar ?? [])
        if !Task.isCancelled { self.found = found }
    }

    private func retry() {
        songs = nil
        artists = nil
        attempt += 1
    }

    // MARK: Sections

    private func header(_ track: Track) -> some View {
        HStack(alignment: .top, spacing: 16) {
            Cover(source: ArtSource([track])).frame(width: 96, height: 96)
            Button { player.toggle(track, in: library.visibleTracks) } label: {
                Image(systemName: isPlaying(id) ? "pause.circle.fill" : "play.circle.fill").font(.system(size: 44))
            }
            .buttonStyle(.plain).foregroundStyle(.tint)
            .accessibilityLabel(isPlaying(id) ? "Pause" : "Play")
            VStack(alignment: .leading, spacing: 4) {
                Text(track.title).font(.largeTitle.bold()).lineLimit(2).textSelection(.enabled).help(track.title)
                Button(track.artist) { showArtist(ArtistName.normalize(track.primaryArtist)) }.buttonStyle(TintedLink()).font(.title3)
                let about = [track.album, track.year.map(String.init), track.genre, time(track.duration)].compactMap { $0 }
                Text(about.joined(separator: ", ")).foregroundStyle(.secondary)
                if !track.suggestedGenres.isEmpty {
                    Text("Sounds like \(track.suggestedGenres.joined(separator: ", "))").foregroundStyle(.secondary).textSelection(.enabled)
                        .help("A guess from the sound, because the song \(track.genre.map { track.hasVagueGenre ? "is only tagged “\($0)”" : "doesn’t sound like its tag, “\($0)”" } ?? "has no genre tag"). The file isn’t changed.")
                }
                HealthTags(track: track, findCopy: showElsewhere).padding(.top, 4)
            }
            Spacer()
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 4) {
                GridRow { Text("BPM").foregroundStyle(.secondary); BPMCell(track: track, preferTags: library.preferTags) }
                GridRow { Text("Key").foregroundStyle(.secondary); KeyCell(track: track, preferTags: library.preferTags) }
            }
            .font(.title3)
        }
    }

    private func vibe(_ track: Track) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                heading("Vibe")
                Spacer()
                VibeCheckButton(subject: .song, songs: [track.id])
                Button("Build a Set…", systemImage: "point.topleft.down.to.point.bottomright.curvepath") { library.setSeeds = [track.id] }
                    .disabled(track.mixing(at: nil, preferTags: library.preferTags) == nil)
                    .help("Drafts a whole set that starts with this song")
                AddToVibeMenu(songs: [track.id], library: library).fixedSize()
            }
            SongMap(track: track, preferTags: library.preferTags, vibe: vibeSentence(track), instruments: instrumentsSentence(track))
        }
    }

    private func vibeSentence(_ track: Track) -> String {
        if let summary = library.vibes.summary(of: id, genre: track.bestGenre) { return summary + "." }
        if library.vibes.contains(id) {
            return "Vibes compare songs with each other, so they need at least \(VibeIndex.minimumSongs) that have been heard."
        }
        if !library.canHearVibes { return "This copy of the app was built without the model that hears vibes." }
        return track.needsVibe ? "Waiting for this song to be heard, which happens while your Mac is plugged in and idle, or now if you vibe check it."
            : "This song’s vibe couldn’t be worked out."
    }

    /// Nil while the vibe's sentence already says that the song is waiting to be heard.
    private func instrumentsSentence(_ track: Track) -> String? {
        if let found = track.instruments {
            return found.isEmpty ? "No instruments stand out." : "Main instruments identified include \(found.map(\.name).formatted(.list(type: .and)))."
        }
        guard track.needsInstruments else { return "This song’s instruments couldn’t be worked out." }
        return library.canHearVibes && track.needsVibe && !library.vibes.contains(id) ? nil : "Its instruments are found while your Mac is plugged in and idle, or now if you vibe check it."
    }

    private func mixing(_ track: Track) -> some View {
        let matches = relatedGenres ? found.matches.filter { (found.genres[$0.id]?.closeness ?? .distant) < .distant } : found.matches
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                heading("Mixes well")
                Spacer()
                Toggle("Related genres only", isOn: $relatedGenres).toggleStyle(.checkbox)
                    .help("Leaves out songs in distant genres, and those whose genre isn’t known")
                Toggle("Include half and double time", isOn: $halfAndDouble).toggleStyle(.checkbox)
            }
            if let whole = track.mixing(at: nil, preferTags: library.preferTags), let end = track.mixing(at: track.ending, preferTags: library.preferTags) {
                let ends = place(bpm: end.bpm == whole.bpm ? nil : end.bpm, key: end.key == whole.key ? nil : end.key)
                Text((ends.map { "This song ends \($0), so these start at " } ?? "")
                     + "\(number(end.bpm * (1 - MixMatch.tempoRange)))–\(number(end.bpm * (1 + MixMatch.tempoRange))) BPM (±6%), in \(mixableKeys(end.key))")
                    .foregroundStyle(.secondary)
                if matches.isEmpty {
                    Text(found.matches.isEmpty ? "Nothing in your library is in this range." : "None of the \(found.matches.count) songs in this range are known to be in a related genre.").foregroundStyle(.secondary)
                }
                // Hundreds of songs can match, so they are added a few at a time. Not a lazy stack: the app has frozen
                // in the layout of one here, seemingly never settling on which rows were on screen.
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(matches.prefix(matchesShown)) { match in
                        HStack(spacing: 12) {
                            SongRow(track: match.track, preferTags: library.preferTags, playing: isPlaying(match.id),
                                    note: match.relation.label, starts: place(bpm: match.startBPM, key: match.startKey).map { "Starts \($0)" }, vibe: library.vibes.comparison(of: match.id, with: id), genre: found.genres[match.id], tempo: match.tempoLabel, mix: SongMix(from: id, to: match.id),
                                    open: { showSong(match.id) }, play: { player.toggle(match.track, in: [track] + matches.map(\.track)) })
                            TransitionButton(from: track, to: match.track, preferTags: library.preferTags, player: player)
                        }
                    }
                }
                if matches.count > Self.fewMatches {
                    HStack(spacing: 16) {
                        if matches.count > matchesShown {
                            Button("Show \(min(50, matches.count - matchesShown)) More") { matchesShown += 50 }
                            Text("\(matchesShown) of \(matches.count)").foregroundStyle(.secondary).monospacedDigit()
                        }
                        if matchesShown > Self.fewMatches { Button("Show Fewer") { matchesShown = Self.fewMatches } }
                    }
                    .buttonStyle(TintedLink())
                }
            } else {
                Text(track.needsAnalysis ? "Waiting for this song’s BPM and key to be found, which happens while your Mac is plugged in and idle, or now if you vibe check it." : "This song has no known BPM or key.")
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func similarHere(_ track: Track) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            heading("Similar in your library")
            Text("Matched by how songs sound, what listeners play together, and related artists.").foregroundStyle(.secondary)
            if found.similar.isEmpty { Text("No similar songs found yet.").foregroundStyle(.secondary) }
            ForEach(found.similar, id: \.track.id) { item in
                SongRow(track: item.track, preferTags: library.preferTags, playing: isPlaying(item.track.id),
                        note: item.reasons.map(\.rawValue).joined(separator: ", "), tempo: nil,
                        open: { showSong(item.track.id) }, play: { player.toggle(item.track, in: [track] + found.similar.map(\.track)) })
            }
        }
    }

    private var similarElsewhere: some View {
        VStack(alignment: .leading, spacing: 8) {
            heading("Similar songs elsewhere")
            if let songs {
                FailureNote(failures: songs.failures, retry: retry)
                if found.elsewhere.isEmpty { Text("No suggestions for this song.").foregroundStyle(.secondary) }
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 260), spacing: 16)], alignment: .leading, spacing: 10) {
                    ForEach(found.elsewhere) { song in ElsewhereRow(song: song) { showElsewhere(song) } }
                }
            } else { waiting("Looking up similar songs…") }
        }
    }

    private var similarArtists: some View {
        VStack(alignment: .leading, spacing: 12) {
            heading("Similar artists")
            if let artists {
                FailureNote(failures: artists.failures, retry: retry)
                if artists.similar.isEmpty { Text("No similar artists found.").foregroundStyle(.secondary) }
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 230), spacing: 12)], alignment: .leading, spacing: 10) {
                    ForEach(artists.similar.prefix(18)) { SimilarRow(artist: $0, select: showArtist, showElsewhere: showElsewhereArtist) }
                }
            } else { waiting("Looking up similar artists…") }
        }
    }

    // MARK: Pieces

    private func heading(_ text: String) -> some View { Text(text).font(.title2.bold()) }

    @ViewBuilder private func waiting(_ text: String) -> some View {
        if let error {
            HStack { Text(error).foregroundStyle(.secondary); Button("Try Again", action: retry) }
        } else {
            HStack { ProgressView().controlSize(.small); Text(text).foregroundStyle(.secondary) }
        }
    }

    private func isPlaying(_ id: Track.ID) -> Bool { player.track?.id == id && player.isPlaying }

    private func number(_ value: Double) -> String { value.formatted(.number.precision(.fractionLength(0...1))) }

    private func mixableKeys(_ key: MusicalKey) -> String {
        (0..<24).compactMap(MusicalKey.init(rawValue:))
            .compactMap { other in KeyRelation(from: key, to: other).map { ($0, other.camelot) } }
            .sorted { $0.0 < $1.0 }.map(\.1).formatted(.list(type: .or))
    }

    /// Such as "at 101 BPM in 7A".
    private func place(bpm: Double?, key: MusicalKey?) -> String? {
        let parts = [bpm.map { "at \(number($0)) BPM" }, key.map { "in \($0.camelot)" }].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " ")
    }

}

extension MixMatch {
    /// Such as "+2.5%".
    var tempoLabel: String {
        let change = tempoChange.formatted(.percent.precision(.fractionLength(1)).sign(strategy: .always(includingZero: false)))
        return isHalfOrDouble ? "\(change), half/double" : change
    }
}

struct SongRow: View {
    let track: Track
    let preferTags: Bool
    let playing: Bool
    let note: String
    /// How it starts, if that isn't the BPM and key shown.
    var starts: String?
    /// How its vibe compares with the page's song.
    var vibe: String?
    /// How its genre compares.
    var genre: GenreMatch?
    let tempo: String?
    /// Whether to say so if it's from a mix or compilation.
    var showsCollection = false
    /// The two songs that are mixed here, to say so if their vocals clash.
    var mix: SongMix?
    /// Nil in lists that open songs with a double-click instead.
    var open: (() -> Void)?
    let play: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Button(action: play) { Image(systemName: playing ? "pause.fill" : "play.fill").frame(width: 16) }
                .buttonStyle(.plain).foregroundStyle(.secondary)
                .accessibilityLabel(playing ? "Pause \(track.title)" : "Play \(track.title)")
            if let open {
                Button(action: open) { details }.buttonStyle(.plain).help("Show song info")
            } else {
                details
            }
        }
        .padding(.vertical, 2)
    }

    private var details: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 1) {
                Text(track.title).lineLimit(1)
                Text(track.artist).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                if showsCollection { CollectionNote(track: track) }
                if let mix { ClashNote(mix: mix) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            VStack(alignment: .leading, spacing: 1) {
                Text(note)
                if let starts { Text(starts).help("\(starts). Songs are matched by how they start and end, which can differ from the BPM or key they have most of the time.") }
                if let vibe { Text(vibe).help(vibe) }
                if let genre {
                    let names = genre.genres.joined(separator: ", ")
                    Text("\(genre.closeness.label): \(names)")
                        .help(names + (genre.source.explanation.map { ", \($0)" } ?? ""))
                }
            }
            .font(.caption).foregroundStyle(.secondary).lineLimit(1).frame(width: 175, alignment: .leading)
            HStack(spacing: 6) {
                BPMCell(track: track, preferTags: preferTags)
                if let tempo { Text(tempo).font(.caption).monospacedDigit().foregroundStyle(.secondary).lineLimit(1) }
            }
            .frame(width: 130, alignment: .leading)
            KeyCell(track: track, preferTags: preferTags).frame(width: 125, alignment: .leading)
        }
        .contentShape(Rectangle())
    }
}

private struct ElsewhereRow: View {
    @Environment(LibraryModel.self) private var library
    let song: SimilarSong
    let open: () -> Void

    var body: some View {
        Button(action: open) {
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 4) {
                    Text(song.title).fontWeight(.medium).lineLimit(1)
                    if library.isWanted(.song(song)) { WantedMark() }
                }
                Text(song.artist).foregroundStyle(.secondary).lineLimit(1)
                Text(song.sources.sorted().map(\.rawValue).joined(separator: ", ")).font(.caption).foregroundStyle(.tertiary)
            }
            .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
        }
        .buttonStyle(.plain).help("Show song info")
        .contextMenu { WantedButton(item: .song(song), library: library) }
    }
}
