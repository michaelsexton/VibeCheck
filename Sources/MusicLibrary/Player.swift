import AppKit
import AVFoundation
import MusicCore
import Observation

@MainActor @Observable
final class Player {
    private(set) var track: Track?
    private(set) var isPlaying = false
    var position = 0.0
    /// Goes up each time the menu asks for the current song's page.
    private(set) var pageRequests = 0
    /// The album being played through, if playback was started with Play Album.
    private(set) var albumID: Album.ID?
    /// Called once per song, after enough of it was heard to count as a play.
    @ObservationIgnored var onPlay: ((Track.ID) -> Void)?
    @ObservationIgnored private var heard = 0.0
    /// The songs that next and previous step through, as they were listed when playback started.
    private var list: [Track] = []
    private var index = 0
    private let player = AVPlayer()
    /// Made when the first song plays, so that until then the keys keep controlling other apps.
    @ObservationIgnored private var mediaKeys: MediaKeys?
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

    /// Plays one song, then stops. Next and previous go to its neighbors in `songs`.
    func play(_ track: Track, in songs: [Track]) {
        albumID = nil
        let place = songs.firstIndex { $0.id == track.id }
        list = place == nil ? [track] : songs
        index = place ?? 0
        start(track)
    }

    /// Plays or pauses a song from a list.
    func toggle(_ track: Track, in songs: [Track]) {
        self.track?.id == track.id ? toggle() : play(track, in: songs)
    }

    var hasNext: Bool { index + 1 < list.count }

    func next() {
        guard hasNext else { return }
        index += 1
        start(list[index])
    }

    /// Goes back to the start of the song, or to the song before if this one has only just begun.
    func previous() {
        guard track != nil else { return }
        if position > 3 || index == 0 {
            heard = 0
            seek(to: 0)
        } else {
            index -= 1
            start(list[index])
        }
    }

    /// Plays an album's songs in order.
    func play(_ album: Album) {
        guard let first = album.tracks.first else { return }
        albumID = album.id
        list = album.tracks
        index = 0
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
        announce()
    }

    private func announce() {
        guard let track else { return }
        let keys = mediaKeys ?? MediaKeys(self)
        mediaKeys = keys
        keys.update(track, isPlaying: isPlaying, position: position, hasNext: hasNext)
    }

    private func finished(_ item: ObjectIdentifier?) {
        // Ignore news about a song that has since been replaced.
        guard let current = player.currentItem, ObjectIdentifier(current) == item else { return }
        if albumID != nil, hasNext {
            next()
        } else {
            albumID = nil
            isPlaying = false
            heard = 0
            seek(to: 0)
        }
    }

    func toggle() {
        guard track != nil else { return }
        isPlaying ? player.pause() : player.play()
        isPlaying.toggle()
        announce()
    }

    func requestPage() {
        if track == nil { NSSound.beep() } else { pageRequests += 1 }
    }

    func seek(to seconds: Double) {
        position = seconds
        player.seek(to: CMTime(seconds: seconds, preferredTimescale: 600))
        announce()
    }
}
