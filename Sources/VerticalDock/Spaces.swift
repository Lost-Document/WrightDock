import AppKit

/// Which macOS Space (desktop) is in front, and which windows are on it.
///
/// macOS has no public way to read this, so it uses the window server's own
/// functions, as Spaces tools do. They're looked up when the app runs: if a
/// future macOS removes them, windows on every desktop are listed.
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

    private static func displays() -> [[String: Any]] {
        guard let connection = mainConnection, let copy = copyDisplaySpaces,
              let displays = copy(connection())?.takeRetainedValue() as? [[String: Any]] else { return [] }
        return displays
    }

    private static func allSpaces() -> [[String: Any]] {
        displays().flatMap { ($0["Spaces"] as? [[String: Any]]) ?? [] }
    }

    private static func number(_ space: Any?) -> UInt64? {
        ((space as? [String: Any])?["ManagedSpaceID"] as? NSNumber)?.uint64Value
    }

    /// The Space showing on each display. With more than one display (and
    /// "Displays have separate Spaces"), each shows its own, and all of them
    /// are in front of you: their windows are all listed, whichever display
    /// you're working in.
    static func frontSpaces() -> Set<UInt64>? {
        let shown = Set(displays().compactMap { number($0["Current Space"]) })
        if !shown.isEmpty { return shown }
        return activeSpaceID().map { [$0] }
    }

    /// The Space showing on the display the dock is on (the one with the menu
    /// bar), whichever display you're working in.
    private static func dockDisplaySpace() -> [String: Any]? {
        let all = displays()
        guard !all.isEmpty else { return nil }
        if all.count > 1, let cf = CGDisplayCreateUUIDFromDisplayID(CGMainDisplayID())?.takeRetainedValue(),
           let uuid = CFUUIDCreateString(nil, cf) as String?,
           let mine = all.first(where: { ($0["Display Identifier"] as? String) == uuid }) {
            return mine["Current Space"] as? [String: Any]
        }
        if all.count == 1 { return all[0]["Current Space"] as? [String: Any] }
        return nil
    }

    /// Whether the Space in front is a full-screen app's (or a tiled pair's)
    /// rather than a desktop.
    static func currentIsFullScreen() -> Bool {
        if let space = dockDisplaySpace() { return (space["type"] as? NSNumber)?.intValue != 0 }
        guard let connection = mainConnection, let active = activeSpace else { return false }
        let id = active(connection())
        guard let space = allSpaces().first(where: { ($0["ManagedSpaceID"] as? NSNumber)?.uint64Value == id }) else { return false }
        return (space["type"] as? NSNumber)?.intValue != 0
    }

    /// A window as the window server reports it: enough to decide if it's real.
    struct ScreenWindow: Equatable {
        let id: CGWindowID
        let pid: pid_t
        let owner: String
        let bounds: CGRect
        let alpha: Double
    }

    /// Normal windows. With `onScreenOnly`, only those showing now; without
    /// it, also hidden, minimized, and other Spaces' windows.
    static func screenWindows(onScreenOnly: Bool = true) -> [ScreenWindow] {
        let options: CGWindowListOption = onScreenOnly ? [.optionOnScreenOnly, .excludeDesktopElements] : [.optionAll, .excludeDesktopElements]
        let list = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] ?? []
        return list.compactMap { w in
            guard (w[kCGWindowLayer as String] as? Int) == 0,
                  let id = w[kCGWindowNumber as String] as? CGWindowID,
                  let pid = w[kCGWindowOwnerPID as String] as? pid_t,
                  let b = w[kCGWindowBounds as String] as? [String: CGFloat] else { return nil }
            return ScreenWindow(id: id, pid: pid, owner: w[kCGWindowOwnerName as String] as? String ?? "",
                                bounds: CGRect(x: b["X"] ?? 0, y: b["Y"] ?? 0, width: b["Width"] ?? 0, height: b["Height"] ?? 0),
                                alpha: (w[kCGWindowAlpha as String] as? Double) ?? 1)
        }
    }

    /// Leaves out tiny helper windows (like a 1×1 one some utilities keep) and
    /// Stage Manager's own tiles. Stage Manager's side column shows your real
    /// windows, shrunk, so those count.
    static func realWindows(_ windows: [ScreenWindow]) -> [ScreenWindow] {
        windows.filter { w in
            w.owner != "WindowManager" && w.bounds.width >= 60 && w.bounds.height >= 40
        }
    }

    private typealias SpacesForWindows = @convention(c) (Int32, Int32, CFArray) -> Unmanaged<CFArray>?
    private static let spacesForWindows = function("CGSCopySpacesForWindows", as: SpacesForWindows.self)

    /// Every real window that belongs to the Space in front: showing, in
    /// Stage Manager's column, minimized, or in a hidden app. Asks the window
    /// server which Space each window is on (a few milliseconds for all of
    /// them). Without that private call, falls back to windows showing now.
    static func windowsOnThisSpace() -> [ScreenWindow] {
        guard let connection = mainConnection, let active = activeSpace, let spacesFor = spacesForWindows else {
            return realWindows(screenWindows()).filter { $0.alpha > 0.01 }
        }
        let cid = connection()
        let here = frontSpaces() ?? [active(cid)]
        var seen: [CGWindowID: UInt64] = [:]
        let found = realWindows(screenWindows(onScreenOnly: false)).filter { w in
            let ids = [NSNumber(value: w.id)] as CFArray
            let spaces = (spacesFor(cid, 7, ids)?.takeRetainedValue() as? [NSNumber]) ?? [] // 7: every kind of Space
            let front = spaces.first { here.contains($0.uint64Value) }
            if let on = front ?? spaces.first { seen[w.id] = on.uint64Value }
            return front != nil
        }
        seenLock.lock()
        stored.merge(seen) { _, new in new }
        seenLock.unlock()
        return found
    }

    private static var cursorAllowed = false

    /// Lets the dock show a resize cursor over its bars while another app is
    /// in front. Without it (it's private) the cursor just stays as it was.
    static func allowCursor() {
        typealias Set = @convention(c) (Int32, Int32, CFString, CFTypeRef) -> Int32
        guard !cursorAllowed, let connection = mainConnection,
              let f = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGSSetConnectionProperty") else { return }
        cursorAllowed = true
        let cid = connection()
        _ = unsafeBitCast(f, to: Set.self)(cid, cid, "SetsCursorInBackground" as CFString, kCFBooleanTrue)
    }

    /// The app's windows on desktops that aren't in front. Nil if macOS won't say.
    static func windowsElsewhere(pid: pid_t) -> Set<CGWindowID>? {
        guard let connection = mainConnection, let spacesFor = spacesForWindows, let here = frontSpaces() else { return nil }
        let cid = connection()
        return Set(realWindows(screenWindows(onScreenOnly: false)).filter { w in
            guard w.pid == pid else { return false }
            let spaces = (spacesFor(cid, 7, [NSNumber(value: w.id)] as CFArray)?.takeRetainedValue() as? [NSNumber]) ?? []
            return !spaces.isEmpty && !spaces.contains { here.contains($0.uint64Value) }
        }.map(\.id))
    }

    /// The Space each window was last seen on. A minimized window belongs to
    /// no Space as far as the window server says, so this is how it stays
    /// listed on the desktop it was minimized from. In memory only.
    /// Read and written from more than one queue (the scanner's, and a layout
    /// being opened), so it's behind a lock.
    static var lastSeenSpace: [CGWindowID: UInt64] {
        seenLock.lock()
        defer { seenLock.unlock() }
        return stored
    }

    private static let seenLock = NSLock()
    private static var stored: [CGWindowID: UInt64] = [:]

    /// The Space in front, as the window server numbers it.
    static func activeSpaceID() -> UInt64? {
        guard let connection = mainConnection, let active = activeSpace else { return nil }
        return active(connection())
    }

    /// Whether a minimized window is listed on the Space `here`: the one it was
    /// last seen on, or every Space if it was minimized before Vertical Dock
    /// started (there's no telling where it came from).
    static func minimizedWindow(_ id: CGWindowID, belongsTo here: Set<UInt64>?, seen: [CGWindowID: UInt64]) -> Bool {
        guard let here, let last = seen[id] else { return true }
        return here.contains(last)
    }
}
