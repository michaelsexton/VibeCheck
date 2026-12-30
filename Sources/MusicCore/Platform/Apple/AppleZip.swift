#if canImport(Darwin)
import Foundation

enum AppleZip: Zipping {
    static func zip(contentsOf folder: URL, to url: URL) throws {
        let process = Process(), output = Pipe()
        process.executableURL = URL(filePath: "/usr/bin/zip")
        process.currentDirectoryURL = folder
        process.arguments = ["-0", "-r", "-q", "-X", url.path, "."]
        process.standardOutput = output
        process.standardError = output
        try process.run()
        let said = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw Failure(reason: said.trimmingCharacters(in: .whitespacesAndNewlines)) }
    }

    private struct Failure: LocalizedError {
        let reason: String
        var errorDescription: String? { "The zip couldn’t be made. \(reason)" }
    }
}
#endif
