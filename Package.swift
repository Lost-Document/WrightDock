// swift-tools-version: 6.0
import PackageDescription

// DockCore: everything that can be decided without touching macOS (what rows
// show, letters, search, the dock file). Checked by DockChecks: `scripts/test.sh`.
// VerticalDock: the app. AppKit only for the dock itself.
let package = Package(
    name: "VerticalDock",
    platforms: [.macOS(.v14)],
    targets: [
        .target(name: "DockCore", swiftSettings: [.swiftLanguageMode(.v5)]),
        .executableTarget(name: "VerticalDock", dependencies: ["DockCore"], swiftSettings: [.swiftLanguageMode(.v5)]),
        .executableTarget(name: "DockChecks", dependencies: ["DockCore"], swiftSettings: [.swiftLanguageMode(.v5)]),
    ]
)
