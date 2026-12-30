import MusicCore
import SwiftUI

/// Finds songs' BPM, key, instruments and vibe right away, again if need be, rather than when the Mac is next idle.
struct VibeCheckButton: View {
    enum Subject: String { case song = "Song", album = "Album", artist = "Artist" }

    @Environment(LibraryModel.self) private var library
    let subject: Subject
    let songs: [Track.ID]
    /// Instead of the usual wording.
    var title: String?

    var body: some View {
        let left = songs.count { library.vibeChecks.contains($0) }
        HStack(spacing: 8) {
            Button { library.vibeCheck(songs) } label: {
                Label(title ?? "Vibe Check this \(subject.rawValue)", systemImage: "waveform.badge.magnifyingglass")
            }
            .disabled(left > 0 || songs.isEmpty)
            .help("Finds the BPM, key, instruments\(library.canHearVibes ? " and vibe" : "") now instead of waiting for your Mac to be idle, even if that’s been done before")
            if left > 0 {
                ProgressView().controlSize(.small)
                Text(songs.count == 1 ? "Checking…" : "Checking, \(left.formatted()) to go…").foregroundStyle(.secondary).monospacedDigit()
            } else if subject != .song {
                Text("\(songs.count { library.isChecked($0) }.formatted()) of \(songs.count.formatted()) checked").foregroundStyle(.secondary)
            }
        }
        .fixedSize()
    }
}
