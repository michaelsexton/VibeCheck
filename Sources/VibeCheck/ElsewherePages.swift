import MusicCore
import SwiftUI

/// A song that isn't in the library, or needs replacing: what's known about it, and where to hear or buy it.
struct ElsewhereSong: View {
    @Environment(LibraryModel.self) private var library
    let song: SimilarSong
    let showSong: (Track.ID) -> Void
    let showArtist: (ArtistEntry.ID) -> Void
    @State private var info: SongInfo?
    @State private var isComplete = false
    @State private var attempt = 0

    var body: some View {
        let links = MusicLink.forSong(title: song.title, artist: song.artist, pages: info?.pages ?? [])
        ElsewherePage(title: song.title, image: info?.coverURL, isRound: false, links: links, details: details, page: info?.musicBrainzURL,
                      failures: info?.failures ?? [:], isComplete: isComplete, retry: { isComplete = false; attempt += 1 }) {
            let artist = ArtistName.normalize(ArtistName.withoutGuests(song.artist))
            if library.contains(artistID: artist) {
                Button(song.artist) { showArtist(artist) }.buttonStyle(TintedLink()).font(.title3).help("Show in your library")
            } else {
                Text(song.artist).font(.title3).textSelection(.enabled)
            }
            let about = [info?.album, info?.year, info?.genres.first, info?.duration.map(time)].compactMap { $0 }
            if !about.isEmpty { Text(about.joined(separator: ", ")).foregroundStyle(.secondary) }
            let copy = library.ownCopy(of: song)
            HStack(spacing: 10) {
                if copy != nil, library.ownsOnlyDamaged(song) { Tag("Your copy is damaged", .red) } else { OwnershipTag(isOwned: copy != nil) }
                if let copy { Button("Show Your Copy") { showSong(copy) }.buttonStyle(TintedLink()) }
                WantedButton(item: .song(song), library: library, imageURL: info?.coverURL)
            }
            .padding(.top, 4)
        }
        .navigationSubtitle(song.artist)
        .onChange(of: info?.coverURL) { library.addImage(info?.coverURL, to: .song(song)) }
        .task(id: attempt) {
            guard let found = try? await library.info(for: song, refresh: attempt > 0, early: { if !isComplete { info = $0 } }) else { return }
            info = found
            isComplete = true
        }
    }

    private var details: [(String, String?)] {
        [
            ("Album", info?.album), ("Released", info?.releaseDate()), ("Label", info?.label),
            ("Genres", info?.genres.joined(separator: ", ")), ("Length", info?.duration.map(time)),
            ("BPM", info?.bpm.map { "\($0.formatted(.number.precision(.fractionLength(0...1)))), according to Deezer" }),
            ("ISRC", info?.isrc), ("Suggested by", song.sources.sorted().map(\.rawValue).joined(separator: ", ")),
        ]
    }
}

/// An artist who isn't in the library: who they are, and where to hear or buy their music.
struct ElsewhereArtist: View {
    @Environment(LibraryModel.self) private var library
    @Environment(AccountsModel.self) private var accounts
    let artist: SimilarArtist
    let showArtist: (ArtistEntry.ID) -> Void
    @State private var info: ArtistInfo?
    @State private var isComplete = false
    @State private var attempt = 0

    var body: some View {
        ElsewherePage(title: artist.name, image: info?.imageURL ?? artist.imageURL, isRound: true,
                      links: MusicLink.forArtist(artist.name, pages: info?.pages ?? []), details: details, website: info?.website,
                      page: info?.musicBrainzURL, failures: info?.failures ?? [:], isComplete: isComplete,
                      retry: { isComplete = false; attempt += 1 }) {
            if let note = info?.note { Text(note).font(.title3).textSelection(.enabled) }
            let about = [info?.genres.first, info?.origin].compactMap { $0 }
            if !about.isEmpty { Text(about.joined(separator: ", ")).foregroundStyle(.secondary) }
            let isOwned = library.contains(artistID: artist.id)
            HStack(spacing: 10) {
                OwnershipTag(isOwned: isOwned)
                if isOwned { Button("Show in Your Library") { showArtist(artist.id) }.buttonStyle(TintedLink()) }
                WantedButton(item: .artist(artist), library: library, imageURL: info?.imageURL)
            }
            .padding(.top, 4)
        }
        .navigationSubtitle("Artist")
        .onChange(of: info?.imageURL) { library.addImage(info?.imageURL, to: .artist(artist)) }
        .task(id: attempt) {
            guard let found = try? await library.info(for: artist, refresh: attempt > 0, early: { if !isComplete { info = $0 } }) else { return }
            info = found
            isComplete = true
        }
    }

    private var details: [(String, String?)] {
        let isPerson = info?.isPerson == true
        return [
            ("From", info?.origin), (isPerson ? "Born" : "Formed", info?.began), (isPerson ? "Died" : "Ended", info?.ended),
            ("Genres", info?.genres.joined(separator: ", ")), ("Your plays", accounts.playCounts[artist.id].map { "\($0.formatted()) on Last.fm" }),
            ("Suggested by", artist.sources.sorted().map(\.rawValue).joined(separator: ", ")),
        ]
    }
}

/// The layout shared by songs and artists that aren't in the library.
private struct ElsewherePage<Header: View>: View {
    let title: String
    let image: URL?
    let isRound: Bool
    let links: (listen: [MusicLink], buy: [MusicLink])
    /// Rows without a value are left out.
    let details: [(name: String, value: String?)]
    var website: URL?
    let page: URL?
    let failures: [String: String]
    let isComplete: Bool
    let retry: () -> Void
    @ViewBuilder let header: Header

    var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: .top, spacing: 16) {
                Cover(source: ArtSource(image), symbol: isRound ? "music.mic" : "music.note", corners: isRound ? 48 : 6).frame(width: 96, height: 96)
                VStack(alignment: .leading, spacing: 4) {
                    Text(title).font(.largeTitle.bold()).lineLimit(2).textSelection(.enabled).help(title)
                    header
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 24).padding(.vertical, 16)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 28) {
                    section("Listen", links.listen)
                    section("Buy", links.buy)
                    detailList
                }
                .padding(24).frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .colored(by: ArtSource(image))
        .navigationTitle(title)
    }

    private func section(_ name: String, _ links: [MusicLink]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(name).font(.title2.bold())
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 170, maximum: 220), spacing: 10)], alignment: .leading, spacing: 10) {
                ForEach(links) { link in
                    Link(destination: link.url) {
                        Text(link.isExact ? "Open in \(link.service)" : "Search \(link.service)").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered).controlSize(.large)
                    .help(link.isExact ? "Opens \(title) in your browser" : "Opens a search for \(title) in your browser")
                }
            }
        }
    }

    private var detailList: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Details").font(.title2.bold())
            FailureNote(failures: failures, retry: retry)
            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 16, verticalSpacing: 6) {
                ForEach(details.filter { $0.value?.isEmpty == false }, id: \.name) { row in
                    GridRow {
                        Text(row.name).foregroundStyle(.secondary)
                        Text(row.value ?? "").textSelection(.enabled)
                    }
                }
            }
            if let website { Link("Official Website", destination: website).buttonStyle(TintedLink()) }
            if let page { Link("Open in MusicBrainz", destination: page).buttonStyle(TintedLink()) }
            if !isComplete {
                HStack { ProgressView().controlSize(.small); Text("Looking up more on MusicBrainz…").foregroundStyle(.secondary) }
            }
        }
    }
}

/// Says whether a song or artist is in the library.
struct OwnershipTag: View {
    let isOwned: Bool

    var body: some View { Tag(isOwned ? "In library" : "Not in library", isOwned ? .green : .red) }
}

struct Tag: View {
    enum Tone { case green, blue, amber, red }
    let text: String
    let tone: Tone

    init(_ text: String, _ tone: Tone) { (self.text, self.tone) = (text, tone) }

    var body: some View {
        // Pastels with dark text of the same hue, which stay readable in dark mode too.
        let (ink, paper) = switch tone {
        case .green: (Color(red: 0.10, green: 0.36, blue: 0.18), Color(red: 0.78, green: 0.93, blue: 0.80))
        case .blue: (Color(red: 0.10, green: 0.27, blue: 0.50), Color(red: 0.80, green: 0.89, blue: 1.0))
        case .amber: (Color(red: 0.45, green: 0.27, blue: 0.02), Color(red: 1.0, green: 0.89, blue: 0.68))
        case .red: (Color(red: 0.55, green: 0.13, blue: 0.13), Color(red: 1.0, green: 0.82, blue: 0.82))
        }
        Text(text).font(.caption.weight(.medium)).lineLimit(1).foregroundStyle(ink)
            .padding(.horizontal, 8).padding(.vertical, 3).background(paper, in: Capsule())
    }
}
