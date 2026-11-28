// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "VoiceCloner",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "VoiceCloner", targets: ["VoiceCloner"]),
        .executable(name: "alter", targets: ["Alter"]),
    ],
    targets: [
        .executableTarget(
            name: "VoiceCloner",
            path: "Sources/VoiceCloner",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        // ALTER, the terminal version. Shares the engine client, audio and catalog code
        // through the Shared-*.swift symlinks in Sources/Alter.
        .executableTarget(
            name: "Alter",
            path: "Sources/Alter",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
    ]
)
