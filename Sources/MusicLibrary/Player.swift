import AVFoundation
import MusicCore
import Observation

@MainActor @Observable
final class Player {
    private(set) var track: Track?
    private(set) var isPlaying = false
    var position = 0.0
    /// The album being played through, if playback was started with Play Album.
    private(set) var albumID: Album.ID?
    /// Called once per song, after enough of it was heard to count as a play.
    @ObservationIgnored var onPlay: ((Track.ID) -> Void)?
    @ObservationIgnored private var heard = 0.0
    private var upNext: ArraySlice<Track> = []
    private let player = AVPlayer()
    @ObservationIgnored private var endObserver: (any NSObjectProtocol)?
    @ObservationIgnored private var failure: NSKeyValueObservation?

    init() {
        player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 2), queue: .main) { [weak self] time in
            MainActor.assumeIsolated { self?.advanced(to: time.seconds) }
        }
        endObserver = NotificationCenter.default.addObserver(
            forName: AVPlayerItem.didPlayToEndTimeNotification, object: nil, queue: .main
        ) { [weak self] note in
            let ended = (note.object as? AVPlayerItem).map(ObjectIdentifier.init)
            MainActor.assumeIsolated { self?.finished(ended) }
        }
    }

    private func advanced(to seconds: Double) {
        // Skipping ahead isn't listening.
        let step = seconds - position
        position = seconds
        guard let track, step > 0, step < 1 else { return }
        let enough = min(30, track.duration / 2)
        if heard < enough, heard + step >= enough { onPlay?(track.id) }
        heard += step
    }

    /// Plays one song, then stops.
    func play(_ track: Track) {
        albumID = nil
        upNext = []
        start(track)
    }

    /// Plays an album's songs in order.
    func play(_ album: Album) {
        guard let first = album.tracks.first else { return }
        albumID = album.id
        upNext = album.tracks.dropFirst()
        start(first)
    }

    private func start(_ track: Track) {
        self.track = track
        position = 0
        heard = 0
        let item = AVPlayerItem(url: track.url)
        let id = ObjectIdentifier(item)
        // A file that can't be played shouldn't hold up the rest of the album.
        failure = item.observe(\.status) { [weak self] item, _ in
            guard item.status == .failed else { return }
            Task { @MainActor in if self?.albumID != nil { self?.finished(id) } }
        }
        player.replaceCurrentItem(with: item)
        player.play()
        isPlaying = true
    }

    private func finished(_ item: ObjectIdentifier?) {
        // Ignore news about a song that has since been replaced.
        guard let current = player.currentItem, ObjectIdentifier(current) == item else { return }
        if let next = upNext.popFirst() {
            start(next)
        } else {
            albumID = nil
            isPlaying = false
            player.seek(to: .zero)
            position = 0
            heard = 0
        }
    }

    func toggle() {
        guard track != nil else { return }
        isPlaying ? player.pause() : player.play()
        isPlaying.toggle()
    }

    func seek(to seconds: Double) {
        position = seconds
        player.seek(to: CMTime(seconds: seconds, preferredTimescale: 600))
    }
}
