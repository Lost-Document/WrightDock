import Foundation
import DockCore

/// One spelling for an app's place on disk. Some apps sit behind a link
/// (Safari in /Applications points into the system volume), and macOS may
/// name either end, so every path is followed to where it really is before
/// two are compared.
enum Paths {
    private static var cache: [String: String] = [:]
    private static let lock = NSLock()

    static func canonical(_ path: String) -> String {
        lock.lock(); defer { lock.unlock() }
        if let known = cache[path] { return known }
        let real = URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL.path
        if cache.count > 2000 { cache.removeAll() }
        cache[path] = real
        return real
    }

    static func canonical(_ url: URL) -> String { canonical(url.path) }

    /// A saved list with every app's path followed to where it is.
    static func canonical(_ entries: [Entry]) -> [Entry] {
        entries.map { entry in
            var e = entry
            if let app = e.app { e.app = AppRef(path: canonical(app.path), name: app.name) }
            e.children = canonical(e.children)
            if var layout = e.layout {
                layout.slots = layout.slots.map { var s = $0; s.app = AppRef(path: canonical(s.app.path), name: s.app.name); return s }
                e.layout = layout
            }
            return e
        }
    }
}
