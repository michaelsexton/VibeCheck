import MusicCore
import SwiftUI

struct AlbumsView: View {
    @Environment(LibraryModel.self) private var library
    @Binding var filter: String
    let showAlbum: (Album.ID) -> Void

    var body: some View {
        let words = filter.split(separator: " ")
        let shown = library.albums.filter { album in words.allSatisfy { "\(album.title) \(album.artist)".localizedStandardContains($0) } }
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 150, maximum: 220), spacing: 20, alignment: .top)], spacing: 24) {
                ForEach(shown) { album in
                    Button { showAlbum(album.id) } label: { AlbumTile(album: album) }.buttonStyle(.plain)
                }
            }
            .padding(24)
        }
        .overlay {
            if library.albums.isEmpty, !library.isScanning {
                ContentUnavailableView("No Albums", systemImage: "square.stack",
                                       description: Text("None of your songs have an album in their tags."))
            } else if shown.isEmpty, !filter.isEmpty {
                ContentUnavailableView.search(text: filter)
            }
        }
        .searchable(text: $filter, prompt: "Album or artist")
        .navigationTitle("Albums")
        .navigationSubtitle(shown.count == 1 ? "1 album" : "\(shown.count) albums")
    }
}

struct AlbumTile: View {
    let album: Album
    /// Shown under the title instead of the artist.
    var caption: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Cover(source: ArtSource(album.tracks)).padding(.bottom, 4)
            Text(album.title).fontWeight(.medium).lineLimit(1)
            Text(caption ?? album.artist).foregroundStyle(.secondary).lineLimit(1)
        }
        .contentShape(Rectangle())
        .help("\(album.title)\n\(album.artist)")
        .accessibilityElement(children: .combine)
    }
}

struct AlbumDetail: View {
    @Environment(LibraryModel.self) private var library
    @Environment(Player.self) private var player
    let id: Album.ID
    let showSong: (Track.ID) -> Void
    let showArtist: (ArtistEntry.ID) -> Void
    @State private var selection: Track.ID?

    var body: some View {
        if let album = library.albums.first(where: { $0.id == id }) {
            // As on the song page, the header stays put and the songs scroll.
            VStack(spacing: 0) {
                header(album).padding(.horizontal, 24).padding(.vertical, 16)
                Divider()
                List(album.tracks, selection: $selection) { track in
                    SongListRow(track: track, number: track.trackNumber.map(String.init) ?? "", showArtist: album.isCompilation || track.artist != album.artist,
                                 preferTags: library.preferTags,
                                 playing: player.track?.id == track.id && player.isPlaying) { player.toggle(track, in: album.tracks) }
                }
                .contextMenu(forSelectionType: Track.ID.self) { ids in
                    if let id = ids.first, let track = library.track(id) {
                        Button("Show Song Info") { showSong(id) }
                        Button("Play") { player.play(track, in: album.tracks) }
                        AddToVibeMenu(songs: [id], library: library)
                        Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([track.url]) }
                    }
                } primaryAction: { ids in
                    if let id = ids.first { showSong(id) }
                }
            }
            .scrollContentBackground(.hidden)
            .colored(by: ArtSource(album.tracks))
            .navigationTitle(album.title)
            .navigationSubtitle(album.artist)
        } else {
            ContentUnavailableView("Album Not in Library", systemImage: "square.stack", description: Text("Its songs may have been moved or removed."))
        }
    }

    private func header(_ album: Album) -> some View {
        HStack(spacing: 20) {
            Cover(source: ArtSource(album.tracks)).frame(width: 120, height: 120)
            VStack(alignment: .leading, spacing: 4) {
                Text(album.title).font(.largeTitle.bold()).lineLimit(2).textSelection(.enabled).help(album.title)
                if album.isCompilation {
                    Text(album.artist).font(.title3)
                } else {
                    Button(album.artist) { showArtist(ArtistName.normalize(album.artist)) }.buttonStyle(TintedLink()).font(.title3)
                }
                let count = album.tracks.count
                let length = Duration.seconds(album.duration).formatted(.units(allowed: [.hours, .minutes], width: .abbreviated))
                let about = [album.year.map(String.init), album.genre, count == 1 ? "1 song" : "\(count) songs", length]
                Text(about.compactMap { $0 }.joined(separator: ", ")).foregroundStyle(.secondary)
                VibeCheckButton(subject: .album, songs: album.tracks.map(\.id)).padding(.top, 4)
            }
            Spacer(minLength: 0)
            let current = player.albumID == album.id
            Button { current ? player.toggle() : player.play(album) } label: {
                Label(!current ? "Play Album" : player.isPlaying ? "Pause" : "Resume",
                      systemImage: current && player.isPlaying ? "pause.fill" : "play.fill")
            }
            .buttonStyle(.borderedProminent).controlSize(.large).fixedSize().filledArtTint()
        }
    }
}
