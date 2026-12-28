import AppKit
import MusicCore
import Observation

/// Service credentials and what signing in adds: play counts and collected artists.
@MainActor @Observable
final class AccountsModel {
    enum Service { case lastFM, musicBrainz }

    var credentials = Credentials()
    private(set) var signingIn: Service?
    private(set) var playCounts: [String: Int] = [:]
    private(set) var collected: Set<String> = []
    var errorMessage: String?
    private var signInTask: Task<Void, Never>?

    init() {
        do { credentials = try Keychain.load() } catch { errorMessage = error.localizedDescription }
        Task { await refreshLastFM(); await refreshMusicBrainz() }
    }

    func save() {
        do { try Keychain.save(credentials) } catch { errorMessage = error.localizedDescription }
    }

    func signIn(_ service: Service) {
        errorMessage = nil
        signingIn = service
        let open: @Sendable (URL) -> Void = { url in Task { @MainActor in NSWorkspace.shared.open(url) } }
        signInTask = Task {
            defer { signingIn = nil }
            do {
                switch service {
                case .lastFM:
                    credentials.lastFM = try await LastFM(credentials.lastFM).signIn(open: open)
                    save()
                    await refreshLastFM()
                case .musicBrainz:
                    credentials.musicBrainz = try await MusicBrainz().signIn(credentials.musicBrainz, open: open)
                    save()
                    await refreshMusicBrainz()
                }
                NSApp.activate()
            } catch {
                if !Task.isCancelled { errorMessage = error.localizedDescription }
            }
        }
    }

    func cancelSignIn() { signInTask?.cancel() }

    func signOut(_ service: Service) {
        switch service {
        case .lastFM:
            credentials.lastFM.sessionKey = nil
            credentials.lastFM.username = nil
            playCounts = [:]
        case .musicBrainz:
            credentials.musicBrainz.accessToken = nil
            credentials.musicBrainz.refreshToken = nil
            credentials.musicBrainz.expires = nil
            credentials.musicBrainz.username = nil
            collected = []
        }
        save()
    }

    private func refreshLastFM() async {
        guard credentials.lastFM.username != nil else { return }
        do { playCounts = try await LastFM(credentials.lastFM).playCounts() }
        catch { errorMessage = "Last.fm: \(error.localizedDescription)" }
    }

    private func refreshMusicBrainz() async {
        guard credentials.musicBrainz.username != nil else { return }
        do {
            let current = try await MusicBrainz().refreshIfNeeded(credentials.musicBrainz)
            if current != credentials.musicBrainz { credentials.musicBrainz = current; save() }
            collected = try await MusicBrainz().collectedArtists(current)
        } catch { errorMessage = "MusicBrainz: \(error.localizedDescription)" }
    }
}
