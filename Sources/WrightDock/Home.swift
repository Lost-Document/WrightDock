import AppKit

/// Where choices and data are kept, and which running apps there are.
///
/// In the app itself: the usual places, and all of them. The copy that's
/// filmed for the README (scripts/film) is built with DEMO and has its own of
/// each, so filming never touches your dock, and hides and lists only the apps
/// that are in the film.
enum Home {
    #if DEMO
    private static let cast: Set<String>? = ProcessInfo.processInfo.environment["WRIGHTDOCK_CAST"].map { Set($0.components(separatedBy: ",")) }
    static let defaults = cast == nil ? UserDefaults.standard : UserDefaults(suiteName: "dev.osama.verticaldock.stage")!
    static let folder = cast == nil ? "VerticalDock/v2" : "VerticalDock/stage"
    static var runningApps: [NSRunningApplication] {
        let all = NSWorkspace.shared.runningApplications
        guard let cast else { return all }
        return all.filter { $0.bundleIdentifier.map(cast.contains) ?? false }
    }
    /// Search in the film finds what every Mac has, not what's installed on this one.
    static func finds(_ path: String) -> Bool { cast == nil || path.contains("/System/") }
    #else
    static let defaults = UserDefaults.standard
    static let folder = "VerticalDock/v2" // The app's first name; kept, so nobody's dock is lost.
    static var runningApps: [NSRunningApplication] { NSWorkspace.shared.runningApplications }
    static func finds(_ path: String) -> Bool { true }
    #endif
}
