import Foundation

public enum FolderScanner {
    public static let extensions: Set<String> = ["mp3", "m4a", "aac", "flac", "wav", "aif", "aiff", "caf"]

    public struct File: Sendable, Equatable {
        public let path: String
        public let size: Int64
        public let modified: Date
    }

    public struct Listing: Sendable {
        public var files: [File] = []
        /// Folders that could not be read, e.g. an unplugged drive.
        public var unreadable: [String] = []

        /// Whether a known track that wasn't listed is really gone, rather than just out of reach.
        public func confirmsMissing(_ path: String) -> Bool {
            !unreadable.contains { path == $0 || path.hasPrefix($0 + "/") }
        }
    }

    /// Resolves symlinks so the same folder always yields the same track paths.
    public static func canonicalPath(_ url: URL) -> String {
        guard let resolved = realpath(url.path, nil) else { return url.standardizedFileURL.path }
        defer { free(resolved) }
        return String(cString: resolved)
    }

    public static func list(folders: [String]) -> Listing {
        var listing = Listing()
        var seen: Set<String> = []
        let keys: [URLResourceKey] = [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey]
        for folder in folders {
            guard (try? FileManager.default.contentsOfDirectory(atPath: folder)) != nil else {
                listing.unreadable.append(folder)
                continue
            }
            var failed: [String] = []
            let enumerator = FileManager.default.enumerator(
                at: URL(fileURLWithPath: folder, isDirectory: true), includingPropertiesForKeys: keys,
                options: [.skipsHiddenFiles, .skipsPackageDescendants],
                errorHandler: { url, _ in failed.append(url.path); return true })
            while let url = enumerator?.nextObject() as? URL {
                guard extensions.contains(url.pathExtension.lowercased()), !seen.contains(url.path),
                      let values = try? url.resourceValues(forKeys: Set(keys)), values.isRegularFile == true
                else { continue }
                seen.insert(url.path)
                listing.files.append(File(path: url.path, size: Int64(values.fileSize ?? 0),
                                          modified: values.contentModificationDate ?? .distantPast))
            }
            listing.unreadable += failed
        }
        return listing
    }
}
