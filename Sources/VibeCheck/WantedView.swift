import MusicCore
import SwiftUI

/// Songs and artists the user would like to have, newest first.
struct WantedView: View {
    @Environment(LibraryModel.self) private var library
    let show: (Wanted.Item) -> Void

    var body: some View {
        let songs = library.wanted.filter { if case .song = $0.item { true } else { false } }
        let artists = library.wanted.filter { if case .artist = $0.item { true } else { false } }
        List {
            if !songs.isEmpty { Section("Songs") { ForEach(songs) { WantedRow(wanted: $0, library: library, show: show) } } }
            if !artists.isEmpty { Section("Artists") { ForEach(artists) { WantedRow(wanted: $0, library: library, show: show) } } }
        }
        .overlay {
            if library.wanted.isEmpty {
                ContentUnavailableView("Nothing Wanted Yet", systemImage: "bookmark", description: Text(
                    "When you see a song or artist that isn’t in your library, open it and choose Add to Wanted."))
            }
        }
        .navigationTitle("Wanted")
        .navigationSubtitle(library.wanted.count == 1 ? "1 item" : "\(library.wanted.count) items")
    }
}

// Handed the library rather than reading the environment; see BPMCell.
private struct WantedRow: View {
    let wanted: Wanted
    let library: LibraryModel
    let show: (Wanted.Item) -> Void

    var body: some View {
        HStack(spacing: 12) {
            Button { show(wanted.item) } label: {
                HStack(spacing: 12) {
                    switch wanted.item {
                    case .song(let song):
                        Cover(source: ArtSource(wanted.imageURL), corners: 4).frame(width: 40, height: 40)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(song.title).fontWeight(.medium).lineLimit(1)
                            Text(song.artist).foregroundStyle(.secondary).lineLimit(1)
                        }
                    case .artist(let artist):
                        Cover(source: ArtSource(wanted.imageURL), symbol: "music.mic", corners: 20).frame(width: 40, height: 40)
                        Text(artist.name).fontWeight(.medium).lineLimit(1)
                    }
                    Spacer(minLength: 0)
                    if library.owns(wanted.item) { OwnershipTag(isOwned: true) }
                    Text(wanted.added, format: .dateTime.day().month().year()).font(.caption).foregroundStyle(.secondary).help("When you added it")
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            Button { library.setWanted(wanted.item, false) } label: { Image(systemName: "minus.circle").font(.title3) }
                .buttonStyle(.plain).foregroundStyle(.secondary).help("Remove from Wanted").accessibilityLabel("Remove from Wanted")
        }
        .padding(.vertical, 4)
        .contextMenu { WantedButton(item: wanted.item, library: library) }
    }
}

/// Adds something to the Wanted list or takes it off again.
struct WantedButton: View {
    let item: Wanted.Item
    let library: LibraryModel
    var imageURL: URL?

    var body: some View {
        let isWanted = library.isWanted(item)
        // Something already in the library can only be taken off.
        if isWanted || !library.owns(item) {
            Button(isWanted ? "Remove from Wanted" : "Add to Wanted", systemImage: isWanted ? "bookmark.slash" : "bookmark") {
                library.setWanted(item, !isWanted, imageURL: imageURL)
            }
        }
    }
}

/// Marks suggestions that are on the Wanted list.
struct WantedMark: View {
    var body: some View {
        Image(systemName: "bookmark.fill").font(.caption).foregroundStyle(.orange).help("On your Wanted list").accessibilityLabel("Wanted")
    }
}
