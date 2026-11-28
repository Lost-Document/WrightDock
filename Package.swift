// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "VerticalDock",
    platforms: [.macOS(.v14)],
    products: [.executable(name: "VerticalDock", targets: ["VerticalDock"])],
    targets: [
        .executableTarget(
            name: "VerticalDock",
            swiftSettings: [.swiftLanguageMode(.v5)]
        )
    ]
)
