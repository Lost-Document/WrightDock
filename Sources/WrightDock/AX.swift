import AppKit
import ApplicationServices
import DockCore

/// Everything the dock asks of other apps' windows, through Accessibility.
///
/// Every call here can wait on another app (up to its messaging timeout), so
/// none of it runs on the main thread: reads run on the scanner's queue and
/// actions on `AX.actions`, one after another, in the order you clicked.
enum AX {
    static var trusted: Bool { AXIsProcessTrusted() }

    /// Shows macOS's own prompt (once per install).
    static func prompt() {
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        _ = AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
    }

    static func openSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    /// Window actions, in the order they were asked for.
    static let actions = DispatchQueue(label: "dev.osama.verticaldock.actions", qos: .userInteractive)

    // MARK: Reading

    /// Ties an Accessibility window to the window server's id for it. Private,
    /// looked up at run time; without it windows get stand-in ids.
    private typealias GetWindowID = @convention(c) (AXUIElement, UnsafeMutablePointer<CGWindowID>) -> AXError
    private static let getWindowID: GetWindowID? = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "_AXUIElementGetWindow")
        .map { unsafeBitCast($0, to: GetWindowID.self) }

    static func windowID(_ e: AXUIElement) -> CGWindowID? {
        var id: CGWindowID = 0
        return getWindowID?(e, &id) == .success ? id : nil
    }

    private static func app(_ pid: pid_t, timeout: Float = 0.25) -> AXUIElement {
        let e = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(e, timeout)
        return e
    }

    private static func value(_ e: AXUIElement, _ attribute: String) -> CFTypeRef? {
        var v: CFTypeRef?
        return AXUIElementCopyAttributeValue(e, attribute as CFString, &v) == .success ? v : nil
    }

    static func string(_ e: AXUIElement, _ attribute: String) -> String? { value(e, attribute) as? String }
    static func bool(_ e: AXUIElement, _ attribute: String) -> Bool? { (value(e, attribute) as? NSNumber)?.boolValue }
    private static func number(_ e: AXUIElement, _ attribute: String) -> Int? { (value(e, attribute) as? NSNumber)?.intValue }

    private static func element(_ e: AXUIElement, _ attribute: String) -> AXUIElement? {
        guard let v = value(e, attribute), CFGetTypeID(v) == AXUIElementGetTypeID() else { return nil }
        return (v as! AXUIElement)
    }

    private static func children(_ e: AXUIElement) -> [AXUIElement] {
        value(e, kAXChildrenAttribute as String) as? [AXUIElement] ?? []
    }

    private static func frame(_ e: AXUIElement) -> CGRect? {
        guard let p = value(e, kAXPositionAttribute as String), let s = value(e, kAXSizeAttribute as String),
              CFGetTypeID(p) == AXValueGetTypeID(), CFGetTypeID(s) == AXValueGetTypeID() else { return nil }
        var point = CGPoint.zero
        var size = CGSize.zero
        guard AXValueGetValue(p as! AXValue, .cgPoint, &point), AXValueGetValue(s as! AXValue, .cgSize, &size) else { return nil }
        return CGRect(origin: point, size: size)
    }

    private static func windowList(_ pid: pid_t) -> [AXUIElement] {
        value(app(pid), kAXWindowsAttribute as String) as? [AXUIElement] ?? []
    }

    /// Normal windows. Some apps (Zen and other Firefox-based browsers) call a
    /// window a dialog while it's minimized, so a minimized dialog counts too:
    /// real dialogs can't be minimized.
    static func isListed(subrole: String?, minimized: Bool) -> Bool {
        if subrole == (kAXStandardWindowSubrole as String) { return true }
        return minimized && subrole == (kAXDialogSubrole as String)
    }

    /// The app's normal windows on this desktop, plus its minimized ones that
    /// came from here, with tidied titles.
    static func windows(pid: pid_t, appName: String, onSpace: Set<CGWindowID>, here: Set<UInt64>?,
                        seen: [CGWindowID: UInt64]) -> [(WindowInfo, AXUIElement)] {
        var out: [(WindowInfo, AXUIElement)] = []
        var frames: [CGWindowID: CGRect] = [:]
        let user = NSUserName()
        for (i, w) in windowList(pid).enumerated() {
            let minimized = bool(w, kAXMinimizedAttribute as String) ?? false
            guard isListed(subrole: string(w, kAXSubroleAttribute as String), minimized: minimized) else { continue }
            let known = windowID(w)
            if let id = known {
                // On another desktop. A minimized window is on no desktop, so
                // it's placed by where it was last seen.
                if !minimized && !onSpace.contains(id) { continue }
                if minimized && !Spaces.minimizedWindow(id, belongsTo: here, seen: seen) { continue }
                // Tabs are windows of their own to the window server. Hidden
                // while their window shows, they all turn up once it's
                // minimized: only one stands for the stack.
                // Two separate windows can also share a frame (both filling the
                // screen), so it only counts as a tab if it has a tab bar.
                if minimized, let f = frame(w) {
                    if out.contains(where: { $0.0.minimized && frames[$0.0.id] == f }), hasTabs(w) { continue }
                    frames[id] = f
                }
            }
            // A stand-in id when macOS won't give one: different for every app.
            let id = known ?? (CGWindowID(UInt32.max) - CGWindowID(UInt32(truncatingIfNeeded: pid) & 0xFFFF) * 64 - CGWindowID(i % 64))
            let title = Titles.clean(string(w, kAXTitleAttribute as String) ?? "", appName: appName, user: user)
            out.append((WindowInfo(id: id, pid: pid, title: title, minimized: minimized), w))
        }
        let told = Titles.tellingApart(out.map(\.0))
        return zip(told, out).map { ($0, $1.1) }
    }

    private static func hasTabs(_ w: AXUIElement) -> Bool {
        children(w).contains { string($0, kAXRoleAttribute as String) == "AXTabGroup" }
    }

    /// The window the app has in front.
    static func focusedWindow(pid: pid_t) -> CGWindowID? {
        let a = app(pid)
        guard let w = element(a, kAXFocusedWindowAttribute as String) ?? element(a, kAXMainWindowAttribute as String) else { return nil }
        return windowID(w)
    }

    // MARK: The red button

    /// The red button under this point, with the window it closes. Asks the
    /// app that's there, so not on the main thread.
    static func closeButton(at p: CGPoint) -> (pid_t, CGWindowID, CGRect)? {
        let all = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(all, 0.3)
        var hit: AXUIElement?
        guard AXUIElementCopyElementAtPosition(all, Float(p.x), Float(p.y), &hit) == .success, let hit,
              string(hit, kAXSubroleAttribute as String) == kAXCloseButtonSubrole as String,
              let window = element(hit, kAXWindowAttribute as String) ?? element(hit, kAXParentAttribute as String),
              let id = windowID(window), let button = frame(hit) else { return nil }
        var pid: pid_t = 0
        guard AXUIElementGetPid(window, &pid) == .success else { return nil }
        return (pid, id, button)
    }

    /// The green button under this point, when it's the kind that goes full
    /// screen, with its window. Asks the app that's there, briefly.
    static func fullScreenButton(at p: CGPoint) -> (pid: pid_t, window: CGWindowID, button: CGRect, isFullScreen: Bool)? {
        let all = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(all, 0.2)
        var hit: AXUIElement?
        guard AXUIElementCopyElementAtPosition(all, Float(p.x), Float(p.y), &hit) == .success, let hit else { return nil }
        AXUIElementSetMessagingTimeout(hit, 0.2)
        guard string(hit, kAXSubroleAttribute as String) == kAXFullScreenButtonSubrole as String,
              let window = element(hit, kAXWindowAttribute as String) ?? element(hit, kAXParentAttribute as String),
              let id = windowID(window), let button = frame(hit) else { return nil }
        var pid: pid_t = 0
        guard AXUIElementGetPid(window, &pid) == .success else { return nil }
        return (pid, id, button, isFullScreen(window))
    }

    /// Real full screen, as the green button does without the dock.
    static func setFullScreen(window: CGWindowID, pid: pid_t) {
        guard let w = windowList(pid).first(where: { windowID($0) == window }) else { return }
        AXUIElementSetAttributeValue(w, "AXFullScreen" as CFString, kCFBooleanTrue)
    }

    /// Every window the app still has: on this desktop, minimized, or on
    /// another one. Nil if the app doesn't answer: that's not the same as none.
    static func windowsLeft(pid: pid_t) -> Set<CGWindowID>? {
        var list: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app(pid, timeout: 1), kAXWindowsAttribute as CFString, &list) == .success,
              let elsewhere = Spaces.windowsElsewhere(pid: pid) else { return nil }
        let here = (list as? [AXUIElement] ?? []).filter {
            let kind = string($0, kAXSubroleAttribute as String)
            return kind == kAXStandardWindowSubrole as String || kind == kAXDialogSubrole as String
        }
        return Set(here.compactMap(windowID)).union(elsewhere)
    }

    /// Whether the app has an icon at the right of the menu bar.
    static func hasMenuBarItem(pid: pid_t) -> Bool {
        element(app(pid), "AXExtrasMenuBar").map { !children($0).isEmpty } ?? false
    }

    // MARK: Finding a window again

    private static let lock = NSLock()
    private static var known: [CGWindowID: AXUIElement] = [:]

    /// The scanner hands over the windows it just read, so a click acts on one
    /// without asking the app for its list again.
    static func remember(_ elements: [CGWindowID: AXUIElement]) {
        lock.lock()
        known = elements
        lock.unlock()
    }

    static func element(for window: WindowInfo) -> AXUIElement? {
        lock.lock()
        let cached = known[window.id]
        lock.unlock()
        if let cached {
            var owner: pid_t = 0
            if AXUIElementGetPid(cached, &owner) == .success, owner == window.pid { return cached }
        }
        return windowList(window.pid).first { windowID($0) == window.id }
    }

    // MARK: Actions (call on `AX.actions`)

    /// Brings one window forward, out of the Dock first if it's there, then
    /// its app. The window's real state is read now, not taken from a list
    /// that may be a moment old.
    /// `wanted`: false once you've picked something else; then it isn't asked again.
    static func show(_ window: WindowInfo, wanted: () -> Bool = { true }) {
        guard let app = NSRunningApplication(processIdentifier: window.pid) else { return }
        let before = NSWorkspace.shared.frontmostApplication?.processIdentifier
        guard let w = element(for: window) else { activate(app); return }
        let raise = {
            AXUIElementSetAttributeValue(w, kAXMainAttribute as CFString, kCFBooleanTrue)
            AXUIElementPerformAction(w, kAXRaiseAction as CFString)
        }
        if app.isHidden { app.unhide() }
        if bool(w, kAXMinimizedAttribute as String) == true {
            AXUIElementSetAttributeValue(w, kAXMinimizedAttribute as CFString, kCFBooleanFalse)
        }
        raise()
        activate(app)
        confirmFront(app, before: before, wanted: wanted, again: raise)
    }

    static func setMinimized(_ window: WindowInfo, _ minimized: Bool) {
        guard let w = element(for: window) else { return }
        AXUIElementSetAttributeValue(w, kAXMinimizedAttribute as CFString, minimized ? kCFBooleanTrue : kCFBooleanFalse)
    }

    /// Presses the window's own close button, so the app can still ask about
    /// unsaved changes.
    static func close(_ window: WindowInfo) {
        guard let w = element(for: window), let button = element(w, kAXCloseButtonAttribute as String) else { return }
        AXUIElementPerformAction(button, kAXPressAction as CFString)
    }

    /// One request to make an app the active one. The dock is never the active
    /// app, and macOS may quietly ignore a plain request from an app in the
    /// background; through Accessibility it always counts.
    static func activate(_ app: NSRunningApplication) {
        if app.isHidden { app.unhide() }
        if trusted {
            let e = AX.app(app.processIdentifier, timeout: 0.5)
            AXUIElementSetAttributeValue(e, kAXFrontmostAttribute as CFString, kCFBooleanTrue)
        }
        app.activate(options: [])
    }

    /// Looks a few times whether the app really came forward, and asks again
    /// if it was still busy. Stops as soon as it's in front. `before` is the
    /// app that was in front when the pick was made: if some other app has
    /// come forward since, you've moved on, and asking again would pull you back.
    static func confirmFront(_ app: NSRunningApplication, before: pid_t?, wanted: () -> Bool = { true }, again: (() -> Void)? = nil) {
        var wasOut = false
        // An app that's busy (still starting, or opening a document) can let
        // a request go by, so it's asked up to three more times.
        for _ in 0..<3 {
            for _ in 0..<4 {
                Thread.sleep(forTimeInterval: 0.08)
                if app.isTerminated || app.isActive { return }
                // It came out and was hidden since: put away on purpose.
                if !app.isHidden { wasOut = true } else if wasOut { return }
            }
            guard NSWorkspace.shared.frontmostApplication?.processIdentifier == before, wanted() else { return }
            again?()
            activate(app)
        }
    }

    /// Brings an app forward if it isn't in front, by its windows as they are.
    static func show(app: NSRunningApplication) {
        let before = NSWorkspace.shared.frontmostApplication?.processIdentifier
        if app.isHidden { app.unhide() }
        if trusted {
            let list = windowList(app.processIdentifier).filter {
                isListed(subrole: string($0, kAXSubroleAttribute as String), minimized: bool($0, kAXMinimizedAttribute as String) ?? false)
            }
            if !list.isEmpty, list.allSatisfy({ bool($0, kAXMinimizedAttribute as String) == true }) {
                AXUIElementSetAttributeValue(list[0], kAXMinimizedAttribute as CFString, kCFBooleanFalse)
            }
        }
        activate(app)
        confirmFront(app, before: before)
    }

    /// Presses the app's own ⌘N menu command (New Window, New Document…).
    /// False if it has none.
    @discardableResult
    static func newWindow(pid: pid_t) -> Bool {
        let a = app(pid, timeout: 1.0)
        guard let bar = element(a, kAXMenuBarAttribute as String) else { return false }
        // Skip the Apple menu; the app's own and File menus come next.
        var items: [AXUIElement] = []
        for top in children(bar).dropFirst().prefix(3) {
            for menu in children(top) { items += children(menu) }
        }
        items = items.filter { bool($0, kAXEnabledAttribute as String) != false }
        let byKey = items.first {
            string($0, kAXMenuItemCmdCharAttribute as String)?.uppercased() == "N" && number($0, kAXMenuItemCmdModifiersAttribute as String) == 0
        }
        let byName = items.first { item in
            guard let t = string(item, kAXTitleAttribute as String) else { return false }
            return (t.hasPrefix("New ") && t.hasSuffix(" Window")) || t == "New Window" || t.hasPrefix("New Document")
        }
        guard let item = byKey ?? byName else { return false }
        return AXUIElementPerformAction(item, kAXPressAction as CFString) == .success
    }

    /// The counts on the macOS Dock's icons ("3", or "•" for a badge without
    /// a number), by app path.
    static func badges() -> [String: String] {
        guard let dock = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock").first else { return [:] }
        let a = app(dock.processIdentifier, timeout: 0.5)
        var out: [String: String] = [:]
        for list in children(a) where string(list, kAXRoleAttribute as String) == (kAXListRole as String) {
            for item in children(list) {
                guard let label = string(item, "AXStatusLabel"), !label.isEmpty,
                      let v = value(item, kAXURLAttribute as String), let url = v as? URL else { continue }
                out[Paths.canonical(url)] = label.allSatisfy(\.isNumber) ? label : (label.count <= 3 ? label : "•")
            }
        }
        return out
    }

    // MARK: Moving and sizing (call off the main thread)

    /// Where a window is (screen coordinates, top left origin).
    static func frame(of window: WindowInfo) -> CGRect? { element(for: window).flatMap(frame) }

    /// Where a window is when that's a place of its own: not while it's full screen.
    static func restingFrame(_ e: AXUIElement) -> CGRect? { isFullScreen(e) ? nil : frame(e) }
    static func restingFrame(of w: WindowInfo, _ e: AXUIElement? = nil) -> CGRect? { (e ?? element(for: w)).flatMap(restingFrame) }

    static func isFullScreen(_ e: AXUIElement) -> Bool { bool(e, "AXFullScreen") == true }

    @discardableResult
    private static func setFrame(_ w: AXUIElement, to target: CGRect) -> Bool {
        guard let now = frame(w) else { return false }
        var size = target.size
        var origin = target.origin
        guard let sizeValue = AXValueCreate(.cgSize, &size), let originValue = AXValueCreate(.cgPoint, &origin) else { return false }
        // Narrowing: resize first, so the move can't push it past the screen.
        // Then once more each, for apps that adjust one after the other.
        if size.width < now.width { AXUIElementSetAttributeValue(w, kAXSizeAttribute as CFString, sizeValue) }
        guard AXUIElementSetAttributeValue(w, kAXPositionAttribute as CFString, originValue) == .success else { return false }
        AXUIElementSetAttributeValue(w, kAXSizeAttribute as CFString, sizeValue)
        AXUIElementSetAttributeValue(w, kAXPositionAttribute as CFString, originValue)
        return true
    }

    /// One go at each, for following the pointer: `place` has the last word.
    static func nudge(_ items: [(window: AXUIElement, frame: CGRect)]) {
        DispatchQueue.concurrentPerform(iterations: items.count) { setFrame(items[$0].window, to: items[$0].frame) }
    }

    /// Puts windows where they go and makes sure they got there. Some apps
    /// (Electron ones especially) take a new size late or drop it, so each is
    /// read back and set again until it's in place, for well under a second.
    /// Apps with "enhanced user interface" on animate every change and miss
    /// some, so it's off while they're moved.
    static func place(_ items: [(pid: pid_t, window: AXUIElement, frame: CGRect)]) {
        let items = items.filter { !isFullScreen($0.window) }
        guard !items.isEmpty else { return }
        let enhanced = "AXEnhancedUserInterface"
        var restore: [AXUIElement] = []
        for pid in Set(items.map(\.pid)) {
            let a = app(pid)
            if bool(a, enhanced) == true {
                AXUIElementSetAttributeValue(a, enhanced as CFString, kCFBooleanFalse)
                restore.append(a)
            }
        }
        defer { restore.forEach { AXUIElementSetAttributeValue($0, enhanced as CFString, kCFBooleanTrue) } }

        func isPlaced(_ f: CGRect, _ want: CGRect) -> Bool {
            abs(f.minX - want.minX) <= 2 && abs(f.minY - want.minY) <= 2 && abs(f.width - want.width) <= 2 && abs(f.height - want.height) <= 2
        }
        // An app that sizes in steps (Terminal, by character cell) or has a
        // minimum size never reaches the exact frame. Once it gives the same
        // answer twice, in the right spot, that's as close as it gets: asking
        // again only makes the window twitch.
        var lastSeen: [Int: CGRect] = [:]
        var left = Array(items.indices)
        for attempt in 0..<10 {
            let now = left
            DispatchQueue.concurrentPerform(iterations: now.count) { setFrame(items[now[$0]].window, to: items[now[$0]].frame) }
            let until = Date().addingTimeInterval(attempt == 0 ? 0.1 : 0.07)
            repeat {
                left = left.filter { i in
                    guard let f = frame(items[i].window) else { return true }
                    if isPlaced(f, items[i].frame) { return false }
                    let settled = attempt > 0 && lastSeen[i] == f
                        && abs(f.minX - items[i].frame.minX) <= 2 && abs(f.minY - items[i].frame.minY) <= 2
                    return !settled
                }
                if left.isEmpty { return }
                Thread.sleep(forTimeInterval: 0.02)
            } while Date() < until
            for i in left { lastSeen[i] = frame(items[i].window) }
        }
    }

    /// Waits until the window is out of the Dock (its animation done enough to
    /// be moved), or a second has passed.
    static func waitUntilOut(_ w: AXUIElement) {
        let until = Date().addingTimeInterval(1)
        while bool(w, kAXMinimizedAttribute as String) == true, Date() < until { Thread.sleep(forTimeInterval: 0.03) }
    }

    /// Moves one window to `frame` and brings it forward.
    static func move(_ window: WindowInfo, to target: CGRect) {
        guard let w = element(for: window) else { return }
        if bool(w, kAXMinimizedAttribute as String) == true {
            AXUIElementSetAttributeValue(w, kAXMinimizedAttribute as CFString, kCFBooleanFalse)
            waitUntilOut(w)
        }
        place([(window.pid, w, target)])
    }
}
