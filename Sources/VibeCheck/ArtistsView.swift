import MusicCore
import SwiftUI

struct ArtistsView: View {
    @Environment(LibraryModel.self) private var library
    @Binding var selection: ArtistEntry.ID?
    let showSong: (Track.ID) -> Void
    let showAlbum: (Album.ID) -> Void
    let showElsewhere: (SimilarArtist) -> Void
    @State private var filter = ""

    var body: some View {
        HSplitView {
            List(selection: $selection) {
                ForEach(library.artists.filter { filter.isEmpty || $0.name.localizedStandardContains(filter) }) {
                    Text($0.name).badge($0.trackCount).tag($0.id)
                }
            }
            .frame(minWidth: 180, idealWidth: 220, maxWidth: 320)
            Group {
                if let artist = library.artists.first(where: { $0.id == selection }) {
                    ArtistDetail(artist: artist, select: { selection = $0 }, showSong: showSong, showAlbum: showAlbum,
                                 showElsewhere: showElsewhere).id(artist.id)
                } else {
                    ContentUnavailableView("Choose an Artist", systemImage: "music.mic",
                                           description: Text("See similar artists and which ones you already have."))
                }
            }
            .frame(minWidth: 380, maxWidth: .infinity, maxHeight: .infinity)
        }
        .searchable(text: $filter, prompt: "Artists")
        .navigationTitle("Artists")
        .navigationSubtitle("\(library.artists.count) artists")
    }
}

private struct ArtistDetail: View {
    @Environment(LibraryModel.self) private var library
    @Environment(AccountsModel.self) private var accounts
    let artist: ArtistEntry
    let select: (ArtistEntry.ID) -> Void
    let showSong: (Track.ID) -> Void
    let showAlbum: (Album.ID) -> Void
    let showElsewhere: (SimilarArtist) -> Void

    @State private var report: SimilarityReport?
    @State private var error: String?
    @State private var attempt = 0
    @State private var ownedOnly = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(artist.name).font(.largeTitle.bold()).textSelection(.enabled)
                    if let genres = report?.genres, !genres.isEmpty {
                        Text(genres.joined(separator: ", ")).foregroundStyle(.secondary)
                    }
                    OwnershipTag(isOwned: true).padding(.top, 4)
                    VibeCheckButton(subject: .artist, songs: library.tracks(byArtistID: artist.id).map(\.id)).padding(.top, 4)
                }
                albums
                similar
                if let relations = report?.relations, !relations.isEmpty { connections(relations) }
                songs
            }
            .padding(24).frame(maxWidth: .infinity, alignment: .leading)
        }
        .task(id: "\(attempt) \(accounts.credentials.lastFM.apiKey)") { await load() }
    }

    private func load() async {
        error = nil
        do {
            report = try await library.similarity(for: artist.name, mbid: artist.mbid,
                                                  lastFM: accounts.credentials.lastFM, refresh: attempt > 0)
        } catch {
            if !Task.isCancelled { self.error = error.localizedDescription }
        }
    }

    @ViewBuilder private var albums: some View {
        let albums = library.albums(byArtistID: artist.id)
        if !albums.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                Text("Albums").font(.title2.bold())
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 120, maximum: 160), spacing: 16, alignment: .top)], alignment: .leading, spacing: 16) {
                    ForEach(albums) { album in
                        let isOwn = !album.isCompilation && ArtistName.normalize(album.artist) == artist.id
                        Button { showAlbum(album.id) } label: {
                            AlbumTile(album: album, caption: isOwn ? album.year.map(String.init) ?? "" : nil)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    @ViewBuilder private var similar: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Similar artists").font(.title2.bold())
                Spacer()
                if report != nil { Toggle("In my library", isOn: $ownedOnly).toggleStyle(.checkbox) }
            }
            if let report {
                let shown = report.similar.filter { !ownedOnly || library.contains(artistID: $0.id) }
                FailureNote(failures: report.failures) { self.report = nil; attempt += 1 }
                if shown.isEmpty {
                    Text(ownedOnly ? "None of the similar artists are in your library." : "No similar artists found.")
                        .foregroundStyle(.secondary)
                }
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 230), spacing: 12)], alignment: .leading, spacing: 10) {
                    ForEach(shown) { SimilarRow(artist: $0, select: select, showElsewhere: showElsewhere) }
                }
            } else if let error {
                HStack { Text(error).foregroundStyle(.secondary); Button("Try Again") { attempt += 1 } }
            } else {
                HStack { ProgressView().controlSize(.small); Text("Looking up similar artists…").foregroundStyle(.secondary) }
            }
        }
    }

    private func connections(_ relations: [MusicBrainz.Relation]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Connections").font(.title2.bold())
            ForEach(relations.prefix(30), id: \.self) { relation in
                HStack(alignment: .firstTextBaseline) {
                    Text(relation.kind).foregroundStyle(.secondary).frame(width: 190, alignment: .leading)
                    let id = ArtistName.normalize(relation.name)
                    if library.contains(artistID: id) {
                        Button(relation.name) { select(id) }.buttonStyle(.link)
                    } else {
                        Text(relation.name).textSelection(.enabled)
                    }
                }
            }
        }
    }

    private var songs: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("In your library").font(.title2.bold())
            ForEach(library.tracks(byArtistID: artist.id)) { track in
                HStack {
                    Text(track.title).lineLimit(1)
                    Spacer()
                    BPMCell(track: track, preferTags: library.preferTags).frame(width: 56, alignment: .trailing)
                    KeyCell(track: track, preferTags: library.preferTags).frame(width: 130, alignment: .leading)
                }
                .contentShape(Rectangle())
                .onTapGesture(count: 2) { showSong(track.id) }
            }
        }
    }
}

/// Says which services didn't answer, when any didn't.
struct FailureNote: View {
    let failures: [String: String]
    let retry: () -> Void

    var body: some View {
        if !failures.isEmpty {
            HStack {
                Label("No answer from \(failures.keys.sorted().joined(separator: ", "))", systemImage: "exclamationmark.triangle")
                    .help(failures.map { "\($0): \($1)" }.sorted().joined(separator: "\n"))
                Button("Try Again", action: retry)
            }
            .foregroundStyle(.secondary)
        }
    }
}

struct SimilarRow: View {
    @Environment(LibraryModel.self) private var library
    @Environment(AccountsModel.self) private var accounts
    let artist: SimilarArtist
    let select: (ArtistEntry.ID) -> Void
    let showElsewhere: (SimilarArtist) -> Void

    var body: some View {
        let owned = library.contains(artistID: artist.id)
        Button {
            owned ? select(artist.id) : showElsewhere(artist)
        } label: {
            HStack(spacing: 10) {
                AsyncImage(url: artist.imageURL) { $0.resizable().scaledToFill() } placeholder: {
                    Circle().fill(.quaternary).overlay { Text(artist.name.prefix(1)).foregroundStyle(.secondary) }
                }
                .frame(width: 40, height: 40).clipShape(Circle())
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 4) {
                        Text(artist.name).fontWeight(.medium).lineLimit(1)
                        if owned {
                            Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                                .accessibilityLabel("In your library")
                        } else if library.isWanted(.artist(artist)) {
                            WantedMark()
                        }
                    }
                    Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(owned ? "Show in your library" : "Show artist info")
        .contextMenu { WantedButton(item: .artist(artist), library: library) }
    }

    private var detail: String {
        if let plays = accounts.playCounts[artist.id] { return "\(plays.formatted()) plays on Last.fm" }
        if let mbid = artist.mbid, accounts.collected.contains(mbid) { return "In your MusicBrainz collection" }
        return artist.sources.sorted().map(\.rawValue).joined(separator: ", ")
    }
}
