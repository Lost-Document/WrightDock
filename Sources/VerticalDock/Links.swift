import Foundation

/// Where things are on the web, in one place.
enum Links {
    static let home = URL(string: "https://github.com/Lost-Document/VerticalDock")!
    static let releases = home.appendingPathComponent("releases")
    static let issues = home.appendingPathComponent("issues")
    /// The Buy Me a Coffee page. Nil, and no link to it shows.
    static let coffee: URL? = nil

    static let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?"
}
