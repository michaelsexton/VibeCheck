import MusicCore
import SwiftUI

struct GenresView: View {
    @Environment(LibraryModel.self) private var library
    @Binding var selection: GenreEntry.ID?
    let showSong: (Track.ID) -> Void
    let showArtist: (ArtistEntry.ID) -> Void
    @State private var filter = ""

    var body: some View {
        HSplitView {
            List(selection: $selection) {
                ForEach(library.genres.filter { filter.isEmpty || $0.name.localizedStandardContains(filter) }) {
                    Text($0.name).badge($0.songs.count).tag($0.id)
                }
            }
            .frame(minWidth: 180, idealWidth: 220, maxWidth: 320)
            Group {
                if let genre = library.genres.first(where: { $0.id == selection }) {
                    GenreDetail(genre: genre, select: { selection = $0 }, showSong: showSong, showArtist: showArtist).id(genre.id)
                } else {
                    ContentUnavailableView("Choose a Genre", systemImage: "guitars", description: Text("See its songs and the genres close to it."))
                }
            }
            .frame(minWidth: 380, maxWidth: .infinity, maxHeight: .infinity)
        }
        .searchable(text: $filter, prompt: "Genres")
        .navigationTitle("Genres")
        .navigationSubtitle(library.genres.count == 1 ? "1 genre" : "\(library.genres.count) genres")
    }
}

private struct GenreDetail: View {
    @Environment(LibraryModel.self) private var library
    @Environment(Player.self) private var player
    let genre: GenreEntry
    let select: (GenreEntry.ID) -> Void
    let showSong: (Track.ID) -> Void
    let showArtist: (ArtistEntry.ID) -> Void
    @State private var songs: [Track] = []
    @State private var version = 0
    @State private var order = [TrackComparator(.artist)]
    @State private var chosen: Set<Track.ID> = []

    var body: some View {
        let near = GenreMap.neighbours(of: genre.id).compactMap { id in library.genres.first { $0.id == id } }
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 8) {
                Text(genre.name).font(.largeTitle.bold()).lineLimit(1).textSelection(.enabled)
                Text(genre.songs.count == 1 ? "1 song" : "\(genre.songs.count.formatted()) songs").foregroundStyle(.secondary)
                    .help("Songs whose genre tag is missing, vague or doesn’t fit are listed under what they sound like, or else the genre of the artist’s other songs")
                if !near.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack {
                            Text("Close to").foregroundStyle(.secondary)
                            ForEach(near) { other in Button(other.name) { select(other.id) }.controlSize(.small) }
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 24).padding(.vertical, 16)
            Divider()
            SongTable(songs: songs, version: version, preferTags: library.preferTags, sortOrder: $order, selection: $chosen, open: showSong) {
                songMenu(for: $0, in: songs, library: library, player: player, showSong: showSong, showArtist: showArtist)
            }
        }
        .task(id: Shown(revision: library.revision, order: order, preferTags: library.preferTags)) {
            let found = await library.songs(in: genre, by: order)
            // The table reloads whenever it's given a new version.
            if !Task.isCancelled, found != songs { (songs, version) = (found, version + 1) }
        }
    }

    private struct Shown: Equatable { let revision: Int, order: [TrackComparator], preferTags: Bool }
}
