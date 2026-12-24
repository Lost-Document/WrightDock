// swift-tools-version: 6.0
import PackageDescription

// DockCore: everything that can be decided without touching macOS (what rows
// show, letters, search, the dock file). Checked by DockChecks: `scripts/test.sh`.
// VerticalDock: the app. AppKit only for the dock itself.
let package = Package(
    name: "VerticalDock",
    platforms: [.macOS(.v14)],
    dependencies: [
        // Updates. An exact version, so a build is always the same build.
        .package(url: "https://github.com/sparkle-project/Sparkle", exact: "2.11.1"),
    ],
    targets: [
        .target(name: "DockCore", swiftSettings: [.swiftLanguageMode(.v5)]),
        .executableTarget(name: "VerticalDock", dependencies: ["DockCore", .product(name: "Sparkle", package: "Sparkle")],
                          swiftSettings: [.swiftLanguageMode(.v5)],
                          linkerSettings: [.unsafeFlags(["-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks"])]),
        .executableTarget(name: "DockChecks", dependencies: ["DockCore"], swiftSettings: [.swiftLanguageMode(.v5)]),
    ]
)
