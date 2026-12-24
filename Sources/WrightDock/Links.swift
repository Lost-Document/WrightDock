import Foundation

/// Where things are on the web, in one place.
enum Links {
    static let home = URL(string: "https://github.com/Lost-Document/WrightDock")!
    static let releases = home.appendingPathComponent("releases")
    static let issues = home.appendingPathComponent("issues")
    static let coffee = URL(string: "https://buymeacoffee.com/osama_jabbar")!

    static let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?"
}
