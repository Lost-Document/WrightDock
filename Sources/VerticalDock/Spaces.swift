import AppKit

/// Which macOS Space (desktop) is in front, and which apps have windows on it.
///
/// A Space is named by the id macOS keeps for it across restarts ("main" for
/// the first desktop, which macOS gives an empty id). macOS has no public way
/// to read this, so it uses the window server's own functions, as Spaces tools
/// do. They're looked up when the app runs: if a future macOS removes them,
/// `currentKey()` returns nil and the dock uses one shared pinned list.
///
/// Which apps have windows on screen comes from a public call that needs no
/// permission (window owners and positions, never their titles or contents).
enum Spaces {
    private typealias MainConnection = @convention(c) () -> Int32
    private typealias ActiveSpace = @convention(c) (Int32) -> UInt64
    private typealias CopyDisplaySpaces = @convention(c) (Int32) -> Unmanaged<CFArray>?

    private static func function<T>(_ name: String, as: T.Type) -> T? {
        _ = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY)
        guard let p = dlsym(UnsafeMutableRawPointer(bitPattern: -2), name) else { return nil } // RTLD_DEFAULT
        return unsafeBitCast(p, to: T.self)
    }

    private static let mainConnection = function("CGSMainConnectionID", as: MainConnection.self)
    private static let activeSpace = function("CGSGetActiveSpace", as: ActiveSpace.self)
    private static let copyDisplaySpaces = function("CGSCopyManagedDisplaySpaces", as: CopyDisplaySpaces.self)

    /// "main" for the first desktop, whose id macOS leaves empty.
    static func key(forID id: String) -> String { id.isEmpty ? "main" : id }

    private static func allSpaces() -> [[String: Any]] {
        guard let connection = mainConnection, let copy = copyDisplaySpaces,
              let displays = copy(connection())?.takeRetainedValue() as? [[String: Any]] else { return [] }
        return displays.flatMap { ($0["Spaces"] as? [[String: Any]]) ?? [] }
    }

    /// The Space in front, or nil if macOS won't say.
    static func currentKey() -> String? {
        guard let connection = mainConnection, let active = activeSpace else { return nil }
        let id = active(connection())
        guard let space = allSpaces().first(where: { ($0["ManagedSpaceID"] as? NSNumber)?.uint64Value == id }) else { return nil }
        return key(forID: space["uuid"] as? String ?? "")
    }

    /// Every desktop that exists now (not full-screen apps).
    static func desktopKeys() -> [String] {
        allSpaces()
            .filter { ($0["type"] as? NSNumber)?.intValue == 0 }
            .map { key(forID: $0["uuid"] as? String ?? "") }
    }

    /// Apps with a window on screen right now, so on the Space in front.
    /// Hidden and minimized windows aren't on screen, so they don't count.
    static func pidsWithWindowsOnScreen() -> Set<pid_t> {
        let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
            as? [[String: Any]] ?? []
        return Set(windows.compactMap { w in
            (w[kCGWindowLayer as String] as? Int) == 0 ? (w[kCGWindowOwnerPID as String] as? pid_t) : nil
        })
    }
}
