import MusicCore
import SwiftUI

struct SettingsView: View {
    var body: some View {
        TabView {
            GeneralSettings().tabItem { Label("General", systemImage: "gearshape") }
            AccountSettings().tabItem { Label("Accounts", systemImage: "person.crop.circle") }
        }
        .frame(width: 540)
    }
}

private struct GeneralSettings: View {
    @Environment(LibraryModel.self) private var library

    var body: some View {
        @Bindable var library = library
        Form {
            Toggle("Use key and BPM from file tags when available", isOn: $library.preferTags)
            Text("Tags written by DJ software are usually more accurate. Turn this off to always use values detected from the audio.")
                .font(.caption).foregroundStyle(.secondary)
            Section("While your Mac is idle") {
                LabeledContent("BPM and key found", value: "\(library.analyzedCount.formatted()) of \(library.trackCount.formatted())")
                LabeledContent("Instruments found", value: "\(library.instrumentsCount.formatted()) of \(library.trackCount.formatted())")
                LabeledContent("Intros checked", value: "\(library.introsCount.formatted()) of \(library.trackCount.formatted())")
                    .help("Used to pick a song to open a set with. Songs too short or long for a set are skipped.")
                if library.canHearVibes {
                    LabeledContent("Vibes heard", value: "\(library.heardCount.formatted()) of \(library.trackCount.formatted())")
                }
                if library.canSuggestGenres {
                    LabeledContent("Genres checked", value: "\(library.genresCount.formatted()) of \(library.trackCount.formatted())")
                        .help("Used where a song’s genre tag is missing, vague or clearly doesn’t fit. The tags themselves aren’t changed.")
                }
                if library.canHearVibes || library.canSuggestGenres {
                    Toggle("Hear the vibe and genre of songs I haven’t played", isOn: $library.hearsUnplayed)
                }
                Text("This happens while the app is open, your Mac is plugged in and nobody has used it for \(Int(Idle.quietTime / 60)) minutes. Songs you’ve played come first.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped).fixedSize(horizontal: false, vertical: true)
    }
}

private struct AccountSettings: View {
    @Environment(AccountsModel.self) private var accounts

    var body: some View {
        @Bindable var accounts = accounts
        Form {
            if accounts.isLoaded {
                Section {
                    TextField("API key", text: $accounts.credentials.lastFM.apiKey)
                    SecureField("Shared secret", text: $accounts.credentials.lastFM.secret)
                    AccountRow(service: .lastFM, username: accounts.credentials.lastFM.username,
                               ready: !accounts.credentials.lastFM.apiKey.isEmpty && !accounts.credentials.lastFM.secret.isEmpty)
                } header: { Text("Last.fm") } footer: {
                    VStack(alignment: .leading) {
                        Text("The API key adds Last.fm’s similar artists. Signing in also shows how often you’ve played each one.")
                        Link("Get a free API key", destination: URL(string: "https://www.last.fm/api/account/create")!)
                    }
                    .font(.caption).foregroundStyle(.secondary)
                }
                Section {
                    TextField("Client ID", text: $accounts.credentials.musicBrainz.clientID)
                    SecureField("Client secret", text: $accounts.credentials.musicBrainz.clientSecret)
                    LabeledContent("Callback URL") { Text(MusicBrainz.redirectURI).textSelection(.enabled) }
                    AccountRow(service: .musicBrainz, username: accounts.credentials.musicBrainz.username,
                               ready: !accounts.credentials.musicBrainz.clientID.isEmpty && !accounts.credentials.musicBrainz.clientSecret.isEmpty)
                } header: { Text("MusicBrainz") } footer: {
                    VStack(alignment: .leading) {
                        Text("Genres and connections work without an account. Signing in marks artists in your collections.")
                        Link("Register an application", destination: URL(string: "https://musicbrainz.org/account/applications/register")!)
                    }
                    .font(.caption).foregroundStyle(.secondary)
                }
            } else {
                HStack {
                    Text(accounts.isLoading ? "Reading your accounts from the keychain…" : "Your accounts couldn’t be read from the keychain.")
                        .foregroundStyle(.secondary)
                    Spacer()
                    if accounts.isLoading { ProgressView().controlSize(.small) } else { Button("Try Again") { Task { await accounts.load() } } }
                }
            }
            if let error = accounts.errorMessage {
                Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.red)
            }
            Text("The keychain is only used here, so Last.fm and your MusicBrainz collections connect when you open this page, and stay connected until you quit the app.")
                .font(.caption).foregroundStyle(.secondary)
            Text("ListenBrainz and Deezer need no account. Artist names are sent to these services when you open an artist; your music files never leave this Mac.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .formStyle(.grouped).fixedSize(horizontal: false, vertical: true)
        .task { await accounts.load() }
        .onSubmit { accounts.save() }
        .onDisappear { accounts.save() }
    }
}

private struct AccountRow: View {
    @Environment(AccountsModel.self) private var accounts
    let service: AccountsModel.Service
    let username: String?
    let ready: Bool

    var body: some View {
        HStack {
            if accounts.signingIn == service {
                ProgressView().controlSize(.small)
                Text("Finish signing in in your browser")
                Spacer()
                Button("Cancel") { accounts.cancelSignIn() }
            } else if let username {
                Text("Signed in as \(username)")
                Spacer()
                Button("Sign Out") { accounts.signOut(service) }
            } else {
                Text("Not signed in").foregroundStyle(.secondary)
                Spacer()
                Button("Sign In…") { accounts.save(); accounts.signIn(service) }
                    .disabled(!ready || accounts.signingIn != nil)
            }
        }
    }
}
