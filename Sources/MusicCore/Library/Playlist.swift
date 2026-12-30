import Foundation

/// Songs in order, to be opened in DJ software or a music player.
public struct Playlist: Sendable {
    public let name: String
    public let songs: [Track]

    public init(name: String, songs: [Track]) {
        self.name = name
        self.songs = songs
    }

    /// Points to the files where they are.
    public var m3u: Data { m3u(paths: songs.map(\.path)) }

    private func m3u(paths: [String]) -> Data {
        func line(_ text: String) -> String { text.split(whereSeparator: \.isNewline).joined(separator: " ") }
        // The second line tells apps that would take it for an older encoding.
        return Data(("#EXTM3U\n#EXTENC:UTF-8\n" + zip(songs, paths).map { song, path in
            "#EXTINF:\(Int(song.duration.rounded())),\(line("\(song.artist) - \(song.title)"))\n\(path)\n"
        }.joined()).utf8)
    }

    /// Writes a zip of a folder with copies of the songs and an M3U that finds them wherever the folder is put.
    /// Returns the songs left out because their files can't be read.
    public func writePackage(to url: URL) throws -> [Track] {
        let files = FileManager.default
        let there = songs.filter { files.isReadableFile(atPath: $0.path) }
        guard !there.isEmpty else { throw NoFiles() }
        // On the disk it ends up on, so that it can be moved into place once it's whole.
        let work = try files.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: url, create: true)
        defer { try? files.removeItem(at: work) }
        let contents = work.appending(path: "contents"), title = Self.fileName(name, orElse: "Vibe"), folder = contents.appending(path: title)
        try files.createDirectory(at: folder, withIntermediateDirectories: true)

        let digits = max(2, String(there.count).count)
        let names = there.enumerated().map { i, song in
            let number = String(i + 1), type = song.url.pathExtension
            return String(repeating: "0", count: digits - number.count) + number + " "
                + Self.fileName("\(song.artist) - \(song.title)", orElse: "Song") + (type.isEmpty ? "" : "." + type)
        }
        // Links, which saves copying every song twice.
        for (song, name) in zip(there, names) { try files.createSymbolicLink(at: folder.appending(path: name), withDestinationURL: song.url) }
        try Playlist(name: name, songs: there).m3u(paths: names).write(to: folder.appending(path: title + ".m3u"))

        let zipped = work.appending(path: "package.zip")
        // Music is compressed already.
        try Zip.zip(contentsOf: contents, to: zipped)
        if files.fileExists(atPath: url.path) { _ = try files.replaceItemAt(url, withItemAt: zipped) } else { try files.moveItem(at: zipped, to: url) }
        return songs.filter { !there.contains($0) }
    }

    /// In plain letters without accents, which `zip` doesn't mark in a way that other systems understand, and without
    /// what they don't allow in names.
    static func fileName(_ text: String, orElse other: String) -> String {
        let latin = text.applyingTransform(.toLatin, reverse: false) ?? text
        let plain = latin.applyingTransform(StringTransform("NFD; [:Nonspacing Mark:] Remove; Latin-ASCII"), reverse: false) ?? latin
        let allowed = String(String.UnicodeScalarView(plain.unicodeScalars.map { (32..<127).contains($0.value) && !"/\\:*?\"<>|".unicodeScalars.contains($0) ? $0 : "-" }))
        let name = String(allowed.prefix(120)).trimmingCharacters(in: CharacterSet(charactersIn: " ."))
        return name.contains { $0.isLetter || $0.isNumber } ? name : other
    }

    struct NoFiles: LocalizedError {
        var errorDescription: String? { "None of this vibe’s example songs could be read. If they’re on another drive, check that it’s connected." }
    }
}
