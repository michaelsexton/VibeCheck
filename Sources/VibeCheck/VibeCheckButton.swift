import MusicCore
import SwiftUI

/// Hears songs right away, again if need be, rather than when the Mac is next idle.
struct VibeCheckButton: View {
    enum Subject: String { case song = "Song", album = "Album", artist = "Artist" }

    @Environment(LibraryModel.self) private var library
    let subject: Subject
    let songs: [Track.ID]

    var body: some View {
        let left = songs.count { library.vibeChecks.contains($0) }
        HStack(spacing: 8) {
            Button { library.vibeCheck(songs) } label: {
                Label("Vibe Check this \(subject.rawValue)", systemImage: "waveform.badge.magnifyingglass")
            }
            .disabled(left > 0 || songs.isEmpty || !library.canHearVibes)
            .help(library.canHearVibes ? "Listens now instead of waiting for your Mac to be idle, even to songs heard before"
                  : "This copy of the app was built without the model that hears vibes")
            if left > 0 {
                ProgressView().controlSize(.small)
                Text(songs.count == 1 ? "Listening…" : "Listening, \(left.formatted()) to go…").foregroundStyle(.secondary).monospacedDigit()
            } else if subject != .song, library.canHearVibes {
                Text("\(songs.count { library.vibes.contains($0) }.formatted()) of \(songs.count.formatted()) heard").foregroundStyle(.secondary)
            }
        }
        .fixedSize()
    }
}
