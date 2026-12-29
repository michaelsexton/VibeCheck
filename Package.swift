// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "VibeCheck",
    platforms: [.macOS(.v14)],
    targets: [
        .target(name: "MusicCore", linkerSettings: [.linkedLibrary("sqlite3")]),
        .executableTarget(name: "VibeCheck", dependencies: ["MusicCore"]),
        .executableTarget(name: "music-analyze", dependencies: ["MusicCore"]),
        .testTarget(name: "MusicCoreTests", dependencies: ["MusicCore"]),
    ]
)
