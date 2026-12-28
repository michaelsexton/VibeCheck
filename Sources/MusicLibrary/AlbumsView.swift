import ImageIO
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

private struct AlbumTile: View {
    let album: Album

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Cover(album: album).padding(.bottom, 4)
            Text(album.title).fontWeight(.medium).lineLimit(1)
            Text(album.artist).foregroundStyle(.secondary).lineLimit(1)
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
                                 playing: player.track?.id == track.id && player.isPlaying) { play(track) }
                }
                .contextMenu(forSelectionType: Track.ID.self) { ids in
                    if let id = ids.first, let track = library.track(id) {
                        Button("Show Song Info") { showSong(id) }
                        Button("Play") { player.play(track) }
                        AddToVibeMenu(songs: [id], library: library)
                        Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([track.url]) }
                    }
                } primaryAction: { ids in
                    if let id = ids.first { showSong(id) }
                }
            }
            .navigationTitle(album.title)
            .navigationSubtitle(album.artist)
        } else {
            ContentUnavailableView("Album Not in Library", systemImage: "square.stack", description: Text("Its songs may have been moved or removed."))
        }
    }

    private func header(_ album: Album) -> some View {
        HStack(spacing: 20) {
            Cover(album: album).frame(width: 120, height: 120)
            VStack(alignment: .leading, spacing: 4) {
                Text(album.title).font(.largeTitle.bold()).lineLimit(2).textSelection(.enabled).help(album.title)
                if album.isCompilation {
                    Text(album.artist).font(.title3)
                } else {
                    Button(album.artist) { showArtist(ArtistName.normalize(album.artist)) }.buttonStyle(.link).font(.title3)
                }
                let count = album.tracks.count
                let length = Duration.seconds(album.duration).formatted(.units(allowed: [.hours, .minutes], width: .abbreviated))
                let about = [album.year.map(String.init), album.genre, count == 1 ? "1 song" : "\(count) songs", length]
                Text(about.compactMap { $0 }.joined(separator: ", ")).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            let current = player.albumID == album.id
            Button { current ? player.toggle() : player.play(album) } label: {
                Label(!current ? "Play Album" : player.isPlaying ? "Pause" : "Resume",
                      systemImage: current && player.isPlaying ? "pause.fill" : "play.fill")
            }
            .buttonStyle(.borderedProminent).controlSize(.large).fixedSize()
        }
    }

    private func play(_ track: Track) { player.track?.id == track.id ? player.toggle() : player.play(track) }
}

private struct Cover: View {
    let album: Album
    @State private var image: CGImage?

    var body: some View {
        Rectangle().fill(.quaternary)
            .overlay {
                if let image {
                    Image(decorative: image, scale: 1).resizable().scaledToFill()
                } else {
                    Image(systemName: "music.note").font(.largeTitle).foregroundStyle(.tertiary)
                }
            }
            .aspectRatio(1, contentMode: .fit)
            .clipShape(RoundedRectangle(cornerRadius: 6))
            .task(id: album.tracks.map(\.path)) { image = await CoverLoader.shared.image(for: album) }
            .accessibilityHidden(true)
    }
}

/// Reads covers from the files' tags, keeping small copies of recent ones in memory.
@MainActor private final class CoverLoader {
    static let shared = CoverLoader()
    private let cache = NSCache<NSString, CGImage>()

    init() { cache.countLimit = 500 }

    func image(for album: Album) async -> CGImage? {
        // Includes the dates so that an edited cover is picked up.
        let key = "\(album.id)\n\(album.tracks.map { "\($0.path)\($0.modified.timeIntervalSince1970)" }.hashValue)" as NSString
        if let image = cache.object(forKey: key) { return image }
        // A miss isn't kept: the file may only be out of reach for now.
        guard let image = await Self.load(album.tracks.map(\.url)) else { return nil }
        cache.setObject(image, forKey: key)
        return image
    }

    private nonisolated static func load(_ urls: [URL]) async -> CGImage? {
        for url in urls {
            if Task.isCancelled { return nil }
            if let data = await TagReader.artwork(for: url), let image = thumbnail(data) { return image }
        }
        return nil
    }

    private nonisolated static func thumbnail(_ data: Data) -> CGImage? {
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: 440,
                                        kCGImageSourceCreateThumbnailWithTransform: true]
        return CGImageSourceCreateWithData(data as CFData, nil).flatMap { CGImageSourceCreateThumbnailAtIndex($0, 0, options as CFDictionary) }
    }
}
