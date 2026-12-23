// swift-tools-version: 6.0
// The menu bar app for macOS. scripts/macos-app.sh builds the app bundle
// around it and the keepalive binary.
import PackageDescription

let package = Package(
    name: "KeepAlive",
    platforms: [.macOS(.v14)],
    targets: [
        // Talks to the keepalive binary; no user interface.
        .target(name: "KeepAliveCore"),
        .target(name: "KeepAliveUI", dependencies: ["KeepAliveCore"]),
        .executableTarget(name: "KeepAlive", dependencies: ["KeepAliveUI"]),
        // Draws every screen to PNG files, for looking at them.
        .executableTarget(name: "Snapshots", dependencies: ["KeepAliveUI"]),
        .testTarget(name: "KeepAliveCoreTests", dependencies: ["KeepAliveCore"]),
        .testTarget(name: "KeepAliveUITests", dependencies: ["KeepAliveUI"]),
    ]
)
