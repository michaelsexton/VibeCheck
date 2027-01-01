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
    /// Where to mix a song in and out, for previews.
    @ObservationIgnored var mixPoints: (@MainActor @Sendable (Track.ID) async -> MixPoints?)?
    @ObservationIgnored private var heard = 0.0
    /// The songs that next and previous step through, as they were listed when playback started.
    private var list: [Track] = []
    private var index = 0
    private let player = AVPlayer()
    /// Made when the first song plays, so that until then the keys keep controlling other apps.
    @ObservationIgnored private var mediaKeys: MediaKeys?
    @ObservationIgnored private var endObserver: (any NSObjectProtocol)?
    @ObservationIgnored private var failure: NSKeyValueObservation?

    /// One song being played into another, apart from the song that was playing, which is paused.
    struct Preview {
        let from: Track, to: Track
        /// Nil while it's being worked out.
        var transition: Transition?
        var position = 0.0
        func isOf(_ from: Track, _ to: Track) -> Bool { self.from.id == from.id && self.to.id == to.id }
    }
    private(set) var preview: Preview?
    /// Why the last preview couldn't be played.
    var previewFailure: (from: Track.ID, to: Track.ID, message: String)?
    @ObservationIgnored private var previewTask: Task<Void, Never>?
    @ObservationIgnored private let previewer = AVPlayer()

    init() {
        previewer.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 4), queue: .main) { [weak self] time in
            MainActor.assumeIsolated {
                guard let self, let transition = self.preview?.transition else { return }
                self.preview?.position = time.seconds
                if time.seconds >= transition.duration - 0.1 { self.stopPreview() }
            }
        }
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

    /// Plays the end of one song into the start of another. It doesn't count as a play of either.
    func preview(from: Track, to: Track, preferTags: Bool) {
        stopPreview()
        if isPlaying { toggle() }
        preview = Preview(from: from, to: to)
        previewFailure = nil
        previewTask = Task {
            do {
                async let first = mixPoints?(from.id)
                async let second = mixPoints?(to.id)
                let (out, into) = await (first?.mixOut, second?.mixIn)
                try Task.checkCancellation()
                guard let transition = try await Transition.find(from: from, out: out, to: to, in: into, preferTags: preferTags) else { throw AnalysisError.decodeFailed("these songs don’t mix") }
                let item = try await TransitionMixer.item(for: transition)
                guard !Task.isCancelled else { return }
                preview?.transition = transition
                previewer.replaceCurrentItem(with: item)
                previewer.play()
            } catch {
                guard !Task.isCancelled else { return }
                preview = nil
                previewFailure = (from.id, to.id, error.localizedDescription)
            }
        }
    }

    func stopPreview() {
        previewTask?.cancel()
        previewer.replaceCurrentItem(with: nil)
        // Views watch this, so it's left alone if there's nothing to stop.
        if preview != nil { preview = nil }
    }

    /// Plays a song from a moment in it.
    func play(_ track: Track, from seconds: Double) {
        stopPreview()
        if self.track?.id != track.id { play(track, in: [track]) } else if !isPlaying { toggle() }
        seek(to: seconds)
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
        stopPreview()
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
        stopPreview()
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
        // The space bar and the media keys stop what is heard.
        if preview != nil { return stopPreview() }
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
