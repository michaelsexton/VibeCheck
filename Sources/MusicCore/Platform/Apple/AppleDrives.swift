#if canImport(Darwin)
import Foundation

enum AppleDrives: DriveFinding {
    static func missingDrive(for url: URL) -> String? {
        let parts = url.pathComponents
        guard parts.count > 2, parts[1] == "Volumes", !FileManager.default.fileExists(atPath: "/Volumes/\(parts[2])") else { return nil }
        return parts[2]
    }
}
#endif
