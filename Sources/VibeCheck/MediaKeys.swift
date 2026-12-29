import AppKit
import MediaPlayer
import MusicCore

/// Connects the player to the keyboard's media keys, headphone buttons and Now Playing in Control Center.
@MainActor
final class MediaKeys {
    private let center = MPNowPlayingInfoCenter.default()
    private let commands = MPRemoteCommandCenter.shared()
    private var artwork: (id: Track.ID, item: MPMediaItemArtwork)?
    private var artTask: Task<Void, Never>?

    init(_ player: Player) {
        func on(_ command: MPRemoteCommand, _ run: @escaping @MainActor (Player) -> Void) {
            command.addTarget { @Sendable [weak player] _ in
                Task { @MainActor in if let player { run(player) } }
                return .success
            }
        }
        on(commands.togglePlayPauseCommand) { $0.toggle() }
        on(commands.playCommand) { if !$0.isPlaying { $0.toggle() } }
        on(commands.pauseCommand) { if $0.isPlaying { $0.toggle() } }
        on(commands.nextTrackCommand) { $0.next() }
        on(commands.previousTrackCommand) { $0.previous() }
        commands.changePlaybackPositionCommand.addTarget { @Sendable [weak player] event in
            guard let seconds = (event as? MPChangePlaybackPositionCommandEvent)?.positionTime else { return .commandFailed }
            Task { @MainActor in player?.seek(to: seconds) }
            return .success
        }
    }

    /// Call whenever the song, whether it's playing, or the place in it changes; macOS counts the seconds itself.
    func update(_ track: Track, isPlaying: Bool, position: Double, hasNext: Bool) {
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: track.title,
            MPMediaItemPropertyArtist: track.artist,
            MPMediaItemPropertyPlaybackDuration: track.duration,
            MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.audio.rawValue,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: position,
            MPNowPlayingInfoPropertyPlaybackRate: isPlaying ? 1.0 : 0.0,
        ]
        info[MPMediaItemPropertyAlbumTitle] = track.album
        if let artwork, artwork.id == track.id { info[MPMediaItemPropertyArtwork] = artwork.item }
        center.nowPlayingInfo = info
        center.playbackState = isPlaying ? .playing : .paused
        commands.nextTrackCommand.isEnabled = hasNext
        if artwork?.id != track.id { loadArtwork(track) }
    }

    private func loadArtwork(_ track: Track) {
        artTask?.cancel()
        artTask = Task {
            guard let art = await ArtLoader.shared.art(for: ArtSource([track])), !Task.isCancelled else { return }
            let item = Self.artwork(art)
            artwork = (track.id, item)
            center.nowPlayingInfo?[MPMediaItemPropertyArtwork] = item
        }
    }

    // Apart from the main actor, because macOS asks for the picture on a thread of its own.
    private nonisolated static func artwork(_ art: Art) -> MPMediaItemArtwork {
        let size = NSSize(width: art.image.width, height: art.image.height)
        return MPMediaItemArtwork(boundsSize: size) { @Sendable _ in NSImage(cgImage: art.image, size: size) }
    }
}
