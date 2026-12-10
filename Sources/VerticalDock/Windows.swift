import AppKit
import ApplicationServices

/// One window, as shown under its app in the dock.
struct WindowItem: Identifiable, Hashable {
    let id: CGWindowID
    let title: String
    let minimized: Bool
    let pid: pid_t
    let element: AXUIElement

    static func == (a: WindowItem, b: WindowItem) -> Bool {
        a.id == b.id && a.title == b.title && a.minimized == b.minimized
    }
    func hash(into h: inout Hasher) { h.combine(id) }
}

/// Window titles, bringing a window forward, and pressing macOS's Space keys,
/// all through Accessibility. Opt-in: nothing here runs unless "Show window
/// titles" is on in Settings and macOS has allowed Vertical Dock.
enum Windows {
    static var isAllowed: Bool { AXIsProcessTrusted() }

    /// Asks macOS to allow Vertical Dock (shows macOS's own prompt once).
    static func requestPermission() {
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        _ = AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
    }

    static func openPermissionSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    /// Ties an Accessibility window to the window server's id for it, so only
    /// windows on this Space are listed. Private, looked up at run time; without
    /// it, every window of the app is listed.
    private typealias GetWindowID = @convention(c) (AXUIElement, UnsafeMutablePointer<CGWindowID>) -> AXError
    private static let getWindowID: GetWindowID? = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "_AXUIElementGetWindow")
        .map { unsafeBitCast($0, to: GetWindowID.self) }

    /// The app's normal windows that are on this Space, plus minimized ones,
    /// with tidied titles. Gives up on an app that takes over a quarter second.
    static func windows(pid: pid_t, appName: String, onScreen: Set<CGWindowID>,
                        here: UInt64? = nil, seen: [CGWindowID: UInt64] = [:]) -> [WindowItem] {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.25)
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &value) == .success,
              let list = value as? [AXUIElement] else { return [] }
        var out: [WindowItem] = []
        var frames: [CGWindowID: CGRect] = [:]
        for (i, w) in list.enumerated() {
            let minimized = bool(w, kAXMinimizedAttribute) ?? false
            var id: CGWindowID = 0
            let known = getWindowID?(w, &id) == .success
            guard isListed(subrole: string(w, kAXSubroleAttribute), minimized: minimized) else { continue }
            // Belongs to another Space. A minimized window is on no Space, so
            // it's placed by where it was last seen.
            if known && !minimized && !onScreen.contains(id) { continue }
            if known && minimized && !Spaces.minimizedWindow(id, belongsTo: here, seen: seen) { continue }
            // Tabs are windows of their own to the window server. Hidden while
            // their window shows, they all turn up once it's minimized: only
            // the one standing for the stack is listed.
            if known && minimized, let f = frame(of: w) {
                if let twin = out.firstIndex(where: { $0.minimized && frames[$0.id] == f }) {
                    if onScreen.contains(id) && !onScreen.contains(out[twin].id) {
                        frames[id] = f
                        out[twin] = Self.item(w, id, i, appName, pid)
                    }
                    continue
                }
                frames[id] = f
            }
            out.append(Self.item(w, known ? id : CGWindowID(UInt32.max) - CGWindowID(i), i, appName, pid))
        }
        return out
    }

    private static func item(_ w: AXUIElement, _ id: CGWindowID, _ i: Int, _ appName: String, _ pid: pid_t) -> WindowItem {
        WindowItem(id: id, title: cleanTitle(string(w, kAXTitleAttribute) ?? "", appName: appName),
                   minimized: bool(w, kAXMinimizedAttribute) ?? false, pid: pid, element: w)
    }

    /// Normal windows. Some apps (Zen and other Firefox-based browsers) call a
    /// window a dialog while it's minimized, so a minimized dialog counts too:
    /// real dialogs can't be minimized.
    static func isListed(subrole: String?, minimized: Bool) -> Bool {
        if subrole == (kAXStandardWindowSubrole as String) { return true }
        return minimized && subrole == (kAXDialogSubrole as String)
    }

    /// "README.md — Visual Studio Code" → "README.md". Untitled windows read "Untitled".
    static func cleanTitle(_ title: String, appName: String) -> String {
        var t = title.trimmingCharacters(in: .whitespaces)
        let name = appName.lowercased()
        for separator in [" — ", " – ", " - ", " | "] where !name.isEmpty {
            if t.lowercased().hasSuffix(separator + name) {
                t = String(t.dropLast(separator.count + appName.count)).trimmingCharacters(in: .whitespaces)
                break
            }
        }
        // Terminals add the window size ("— 101×30"), which changes as you
        // resize and says nothing about which window it is.
        if let r = t.range(of: #"\s[—–-]\s\d{1,4}\s?[×x]\s?\d{1,4}$"#, options: .regularExpression) {
            t.removeSubrange(r)
        }
        // And "user — " in front, the same on every window.
        let user = NSUserName()
        for separator in [" — ", " – ", " - "] where t.hasPrefix(user + separator) {
            t = String(t.dropFirst(user.count + separator.count))
            break
        }
        t = t.trimmingCharacters(in: .whitespaces)
        if t.isEmpty || t.lowercased() == name || t == user { return "Untitled" }
        return t
    }

    /// Windows of one app that read the same get "2", "3"… after the first,
    /// in the order given, so each row can be told apart.
    static func tellingApart(_ windows: [WindowItem]) -> [WindowItem] {
        var counts: [String: Int] = [:]
        windows.forEach { counts[$0.title, default: 0] += 1 }
        var seen: [String: Int] = [:]
        return windows.map { w in
            guard counts[w.title, default: 0] > 1 else { return w }
            seen[w.title, default: 0] += 1
            let n = seen[w.title, default: 1]
            return WindowItem(id: w.id, title: "\(w.title) \(n)", minimized: w.minimized, pid: w.pid, element: w.element)
        }
    }

    /// Minimizes one app's normal windows on this Space and returns them.
    /// Needs Accessibility.
    static func minimizeAll(pid: pid_t, onScreen: Set<CGWindowID>) -> [AXUIElement] {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.25)
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &value) == .success,
              let list = value as? [AXUIElement] else { return [] }
        var done: [AXUIElement] = []
        SpaceReserver.holdStill()
        for w in list {
            guard string(w, kAXSubroleAttribute) == (kAXStandardWindowSubrole as String),
                  bool(w, kAXMinimizedAttribute) != true else { continue }
            var id: CGWindowID = 0
            if getWindowID?(w, &id) == .success, !onScreen.contains(id) { continue }
            if AXUIElementSetAttributeValue(w, kAXMinimizedAttribute as CFString, kCFBooleanTrue) == .success {
                done.append(w)
            }
        }
        return done
    }

    static func unminimize(_ windows: [AXUIElement]) {
        // Nothing is moved while they're drawn growing out of the Dock.
        SpaceReserver.holdStill()
        for w in windows.reversed() {
            AXUIElementSetAttributeValue(w, kAXMinimizedAttribute as CFString, kCFBooleanFalse)
        }
    }

    /// Runs `work` for every app at once: each app answers on its own, so a
    /// slow one doesn't hold up the rest.
    static func eachAtOnce<T>(_ pids: [pid_t], _ work: (pid_t) -> T) -> [T] {
        var out = [T?](repeating: nil, count: pids.count)
        let lock = NSLock()
        DispatchQueue.concurrentPerform(iterations: pids.count) { i in
            let r = work(pids[i])
            lock.lock(); out[i] = r; lock.unlock()
        }
        return out.compactMap { $0 }
    }

    static func minimize(_ w: WindowItem) {
        SpaceReserver.holdStill()
        AXUIElementSetAttributeValue(w.element, kAXMinimizedAttribute as CFString, kCFBooleanTrue)
    }

    static func close(_ w: WindowItem) {
        var v: CFTypeRef?
        guard AXUIElementCopyAttributeValue(w.element, kAXCloseButtonAttribute as CFString, &v) == .success,
              let button = v, CFGetTypeID(button) == AXUIElementGetTypeID() else { return }
        AXUIElementPerformAction(button as! AXUIElement, kAXPressAction as CFString)
    }

    /// Gives the window with this id a new frame (screen coordinates, top
    /// left). Only normal, non-full-screen windows. False if it couldn't.
    static func setFrame(pid: pid_t, windowID: CGWindowID, to frame: CGRect) -> Bool {
        guard let w = element(pid: pid, windowID: windowID),
              string(w, kAXSubroleAttribute) == (kAXStandardWindowSubrole as String),
              bool(w, kAXMinimizedAttribute) != true,
              bool(w, "AXFullScreen") != true else { return false }
        return setFrame(w, to: frame)
    }

    /// Gives a window a new frame (screen coordinates, top left).
    @discardableResult
    static func setFrame(_ w: AXUIElement, to frame: CGRect) -> Bool {
        guard let size = size(w, kAXSizeAttribute) else { return false }
        var newSize = frame.size
        var newPos = frame.origin
        guard let sizeValue = AXValueCreate(.cgSize, &newSize),
              let posValue = AXValueCreate(.cgPoint, &newPos) else { return false }
        // Narrowing: resize first, so the move can't push it past the screen.
        // Then once more each, for apps that adjust after the other.
        if newSize.width < size.width { AXUIElementSetAttributeValue(w, kAXSizeAttribute as CFString, sizeValue) }
        guard AXUIElementSetAttributeValue(w, kAXPositionAttribute as CFString, posValue) == .success else { return false }
        AXUIElementSetAttributeValue(w, kAXSizeAttribute as CFString, sizeValue)
        AXUIElementSetAttributeValue(w, kAXPositionAttribute as CFString, posValue)
        return true
    }

    /// Puts windows where they go, and makes sure they got there: some apps
    /// (Electron ones especially) take a new size late, or drop it while
    /// they animate, so each is read back and set again until it's in place,
    /// for up to half a second. Apps with "enhanced user interface" on (set by
    /// accessibility tools) animate every change and miss some, so it's off
    /// while they're moved. Blocks: call off the main thread.
    static func place(_ items: [(pid: pid_t, window: AXUIElement, frame: CGRect)]) {
        guard !items.isEmpty else { return }
        let enhanced = "AXEnhancedUserInterface" as CFString
        var restore: [AXUIElement] = []
        for pid in Set(items.map(\.pid)) {
            let app = AXUIElementCreateApplication(pid)
            if bool(app, enhanced as String) == true {
                AXUIElementSetAttributeValue(app, enhanced, kCFBooleanFalse)
                restore.append(app)
            }
        }
        defer { restore.forEach { AXUIElementSetAttributeValue($0, enhanced, kCFBooleanTrue) } }

        func read(_ i: (pid: pid_t, window: AXUIElement, frame: CGRect)) -> CGRect? {
            guard let p = point(i.window, kAXPositionAttribute), let s = size(i.window, kAXSizeAttribute) else { return nil }
            return CGRect(origin: p, size: s)
        }
        func isPlaced(_ i: (pid: pid_t, window: AXUIElement, frame: CGRect), _ f: CGRect) -> Bool {
            abs(f.minX - i.frame.minX) <= 2 && abs(f.minY - i.frame.minY) <= 2
                && abs(f.width - i.frame.width) <= 2 && abs(f.height - i.frame.height) <= 2
        }
        // An app that sizes in steps (Terminal, by character cell) or has a
        // minimum size never reaches the exact frame. Once it gives the same
        // answer twice, in the right spot, that's as close as it gets:
        // asking again only makes the window twitch.
        var lastSeen: [Int: CGRect] = [:]
        var left = Array(items.enumerated())
        for attempt in 0..<10 {
            let now = left
            if now.count > 1 {
                DispatchQueue.concurrentPerform(iterations: now.count) { setFrame(now[$0].element.window, to: now[$0].element.frame) }
            } else {
                now.forEach { setFrame($0.element.window, to: $0.element.frame) }
            }
            let until = Date().addingTimeInterval(attempt == 0 ? 0.1 : 0.07)
            repeat {
                left = left.filter { n in
                    guard let f = read(n.element) else { return true }
                    if isPlaced(n.element, f) { return false }
                    return !(attempt > 0 && lastSeen[n.offset] == f && abs(f.minX - n.element.frame.minX) <= 2
                             && abs(f.minY - n.element.frame.minY) <= 2)
                }
                if left.isEmpty { return }
                Thread.sleep(forTimeInterval: 0.02)
            } while Date() < until
            for n in left { lastSeen[n.offset] = read(n.element) }
        }
    }

    private static func point(_ e: AXUIElement, _ attribute: String) -> CGPoint? {
        var v: CFTypeRef?
        var p = CGPoint.zero
        guard AXUIElementCopyAttributeValue(e, attribute as CFString, &v) == .success, let v,
              CFGetTypeID(v) == AXValueGetTypeID(), AXValueGetValue(v as! AXValue, .cgPoint, &p) else { return nil }
        return p
    }

    private static func size(_ e: AXUIElement, _ attribute: String) -> CGSize? {
        var v: CFTypeRef?
        var s = CGSize.zero
        guard AXUIElementCopyAttributeValue(e, attribute as CFString, &v) == .success, let v,
              CFGetTypeID(v) == AXValueGetTypeID(), AXValueGetValue(v as! AXValue, .cgSize, &s) else { return nil }
        return s
    }

    /// The Accessibility window with this window server id, if the app has it.
    static func element(pid: pid_t, windowID: CGWindowID) -> AXUIElement? {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.25)
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &value) == .success,
              let list = value as? [AXUIElement] else { return nil }
        return list.first { w in
            var id: CGWindowID = 0
            return getWindowID?(w, &id) == .success && id == windowID
        }
    }

    /// Where the window really is (screen coordinates, top left), as its
    /// app reports it.
    static func frame(pid: pid_t, windowID: CGWindowID) -> CGRect? {
        guard let w = element(pid: pid, windowID: windowID),
              let p = point(w, kAXPositionAttribute), let s = size(w, kAXSizeAttribute) else { return nil }
        return CGRect(origin: p, size: s)
    }

    /// Rule 14a: presses the app's own ⌘N menu command (New Window, New
    /// Document…). False if it has none. Blocks: off the main thread.
    @discardableResult
    static func newWindow(pid: pid_t) -> Bool {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 1.0)
        func children(_ e: AXUIElement) -> [AXUIElement] {
            var v: CFTypeRef?
            guard AXUIElementCopyAttributeValue(e, kAXChildrenAttribute as CFString, &v) == .success else { return [] }
            return v as? [AXUIElement] ?? []
        }
        var bar: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXMenuBarAttribute as CFString, &bar) == .success, let bar else { return false }
        // Skip the Apple menu; the app's File menu comes next.
        var items: [AXUIElement] = []
        for top in children(bar as! AXUIElement).dropFirst().prefix(3) {
            for menu in children(top) { items += children(menu) }
        }
        items = items.filter { bool($0, kAXEnabledAttribute) != false }
        // ⌘N first; else one called New Window, New … Window or New Document.
        let byKey = items.first {
            string($0, kAXMenuItemCmdCharAttribute)?.uppercased() == "N" && number($0, kAXMenuItemCmdModifiersAttribute) == 0
        }
        let byName = items.first { item in
            guard let t = string(item, kAXTitleAttribute) else { return false }
            return (t.hasPrefix("New ") && t.hasSuffix(" Window")) || t == "New Window" || t.hasPrefix("New Document")
        }
        guard let item = byKey ?? byName else { return false }
        return AXUIElementPerformAction(item, kAXPressAction as CFString) == .success
    }

    /// Debug: the menu commands with a key, as "Menu: title ⌘char mods".
    static func menuKeys(pid: pid_t) -> [String] {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 1.0)
        func children(_ e: AXUIElement) -> [AXUIElement] {
            var v: CFTypeRef?
            guard AXUIElementCopyAttributeValue(e, kAXChildrenAttribute as CFString, &v) == .success else { return [] }
            return v as? [AXUIElement] ?? []
        }
        var bar: CFTypeRef?
        let err = AXUIElementCopyAttributeValue(app, kAXMenuBarAttribute as CFString, &bar)
        guard err == .success, let bar else { return ["no menu bar: \(err.rawValue)"] }
        var out: [String] = []
        for top in children(bar as! AXUIElement).prefix(3) {
            for menu in children(top) {
                for item in children(menu) {
                    if let c = string(item, kAXMenuItemCmdCharAttribute) {
                        out.append("\(string(top, kAXTitleAttribute) ?? "?"): \(string(item, kAXTitleAttribute) ?? "?") \(c) \(number(item, kAXMenuItemCmdModifiersAttribute) ?? -1)")
                    }
                }
            }
        }
        return out
    }

    /// Rule 17: the counts on the macOS Dock's icons ("3", or "•" for a
    /// badge without a number), by app path. Blocks: off the main thread.
    static func dockBadges() -> [String: String] {
        guard let dock = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock").first else { return [:] }
        let app = AXUIElementCreateApplication(dock.processIdentifier)
        AXUIElementSetMessagingTimeout(app, 0.5)
        func children(_ e: AXUIElement) -> [AXUIElement] {
            var v: CFTypeRef?
            guard AXUIElementCopyAttributeValue(e, kAXChildrenAttribute as CFString, &v) == .success else { return [] }
            return v as? [AXUIElement] ?? []
        }
        var out: [String: String] = [:]
        for list in children(app) where string(list, kAXRoleAttribute) == (kAXListRole as String) {
            for item in children(list) {
                guard let label = string(item, "AXStatusLabel"), !label.isEmpty else { continue }
                var v: CFTypeRef?
                guard AXUIElementCopyAttributeValue(item, kAXURLAttribute as CFString, &v) == .success,
                      let url = v as? URL ?? (v as? NSURL) as URL? else { continue }
                out[url.path] = label.allSatisfy(\.isNumber) ? label : (label.count <= 3 ? label : "•")
            }
        }
        return out
    }

    /// Debug: what the macOS Dock lists.
    static func dockItems() -> [String] {
        guard let dock = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock").first else { return ["no Dock"] }
        let app = AXUIElementCreateApplication(dock.processIdentifier)
        func children(_ e: AXUIElement) -> [AXUIElement] {
            var v: CFTypeRef?
            guard AXUIElementCopyAttributeValue(e, kAXChildrenAttribute as CFString, &v) == .success else { return [] }
            return v as? [AXUIElement] ?? []
        }
        var out: [String] = []
        for list in children(app) {
            out.append("list role=\(string(list, kAXRoleAttribute) ?? "?") n=\(children(list).count)")
            for item in children(list).prefix(40) {
                var names: CFArray?
                AXUIElementCopyAttributeNames(item, &names)
                let has = (names as? [String])?.contains("AXStatusLabel") ?? false
                out.append("  \(string(item, kAXTitleAttribute) ?? "?") status=\(string(item, "AXStatusLabel") ?? "-") hasAttr=\(has)")
            }
        }
        return out
    }

    private static func number(_ e: AXUIElement, _ attribute: String) -> Int? {
        var v: CFTypeRef?
        guard AXUIElementCopyAttributeValue(e, attribute as CFString, &v) == .success else { return nil }
        return (v as? NSNumber)?.intValue
    }

    static func isMinimized(_ w: AXUIElement) -> Bool { bool(w, kAXMinimizedAttribute) == true }

    /// Where the window is (screen coordinates, top left).
    static func frame(of w: AXUIElement) -> CGRect? {
        guard let p = point(w, kAXPositionAttribute), let s = size(w, kAXSizeAttribute) else { return nil }
        return CGRect(origin: p, size: s)
    }

    static func setMinimized(_ w: AXUIElement, _ minimized: Bool) {
        SpaceReserver.holdStill()
        AXUIElementSetAttributeValue(w, kAXMinimizedAttribute as CFString, minimized ? kCFBooleanTrue : kCFBooleanFalse)
    }

    static func raise(_ w: AXUIElement) {
        AXUIElementSetAttributeValue(w, kAXMainAttribute as CFString, kCFBooleanTrue)
        AXUIElementPerformAction(w, kAXRaiseAction as CFString)
    }

    /// Brings a window forward (un-minimizing it first), then its app.
    static func focus(_ w: WindowItem) {
        if w.minimized {
            SpaceReserver.holdStill()
            AXUIElementSetAttributeValue(w.element, kAXMinimizedAttribute as CFString, kCFBooleanFalse)
        }
        AXUIElementSetAttributeValue(w.element, kAXMainAttribute as CFString, kCFBooleanTrue)
        AXUIElementPerformAction(w.element, kAXRaiseAction as CFString)
        // Only this window: the app's other windows (one may be in a group)
        // stay where they are in the stack.
        bringForward(pid: w.pid, allWindows: false) {
            AXUIElementSetAttributeValue(w.element, kAXMainAttribute as CFString, kCFBooleanTrue)
            AXUIElementPerformAction(w.element, kAXRaiseAction as CFString)
        }
    }

    /// One request to make an app active, through Accessibility when allowed.
    /// No retry: for apps brought forward on the way to another one.
    /// Only the app's front window comes with it, for every app alike: pulling
    /// all of an app's windows up reshuffles the ones that have several
    /// (Finder) and reads as a jerk, where a one-window app (Zen) is clean.
    static func activate(_ app: NSRunningApplication, allWindows: Bool = false) {
        if app.isHidden { app.unhide() }
        if AXIsProcessTrusted() {
            let ax = AXUIElementCreateApplication(app.processIdentifier)
            AXUIElementSetMessagingTimeout(ax, 0.5)
            AXUIElementSetAttributeValue(ax, kAXFrontmostAttribute as CFString, kCFBooleanTrue)
        }
        app.activate(options: allWindows ? [.activateAllWindows] : [])
    }

    /// Makes an app the active one, reliably. The dock is never the active app
    /// itself, and macOS may quietly ignore a request to activate another app
    /// from an app in the background (so a click needed repeating). Through
    /// Accessibility the request always counts; it's checked once more a moment
    /// later in case the app was still busy. `again` runs with that retry.
    static func bringForward(pid: pid_t, allWindows: Bool = false, again: (() -> Void)? = nil) {
        guard let app = NSRunningApplication(processIdentifier: pid) else { return }
        let attempt = { activate(app, allWindows: allWindows) }
        attempt()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) {
            guard NSWorkspace.shared.frontmostApplication?.processIdentifier != pid,
                  !app.isTerminated else { return }
            again?()
            attempt()
        }
    }

    private static func string(_ e: AXUIElement, _ attribute: String) -> String? {
        var v: CFTypeRef?
        guard AXUIElementCopyAttributeValue(e, attribute as CFString, &v) == .success else { return nil }
        return v as? String
    }

    private static func bool(_ e: AXUIElement, _ attribute: String) -> Bool? {
        var v: CFTypeRef?
        guard AXUIElementCopyAttributeValue(e, attribute as CFString, &v) == .success else { return nil }
        return (v as? NSNumber)?.boolValue
    }
}

// MARK: Switching Spaces

extension Spaces {
    private typealias HotKeyOn = @convention(c) (Int32) -> Bool
    private typealias HotKeyValue = @convention(c) (Int32, UnsafeMutablePointer<UInt16>, UnsafeMutablePointer<UInt16>,
                                                     UnsafeMutablePointer<UInt32>) -> Int32

    /// One of macOS's keyboard shortcuts (System Settings → Keyboard Shortcuts →
    /// Mission Control), if it's turned on.
    private static func shortcut(_ id: Int32) -> (key: CGKeyCode, flags: CGEventFlags)? {
        let any = UnsafeMutableRawPointer(bitPattern: -2)
        guard let onPtr = dlsym(any, "CGSIsSymbolicHotKeyEnabled"),
              let valuePtr = dlsym(any, "CGSGetSymbolicHotKeyValue") else { return nil }
        guard unsafeBitCast(onPtr, to: HotKeyOn.self)(id) else { return nil }
        var ch: UInt16 = 0, key: UInt16 = 0
        var flags: UInt32 = 0
        guard unsafeBitCast(valuePtr, to: HotKeyValue.self)(id, &ch, &key, &flags) == 0, key != 0xFFFF else { return nil }
        return (CGKeyCode(key), CGEventFlags(rawValue: UInt64(flags)))
    }

    private static func press(_ s: (key: CGKeyCode, flags: CGEventFlags)) {
        let source = CGEventSource(stateID: .hidSystemState)
        for down in [true, false] {
            let e = CGEvent(keyboardEventSource: source, virtualKey: s.key, keyDown: down)
            e?.flags = s.flags
            e?.post(tap: .cghidEventTap)
        }
    }

    /// Goes to the desktop at `target` (0-based) by pressing macOS's own
    /// "Switch to Desktop N" shortcut if it's on, or "Move right/left a space"
    /// as many times as needed. Needs Accessibility. False if it couldn't.
    @discardableResult
    static func go(to target: Int, from current: Int) -> Bool {
        guard Windows.isAllowed, target != current else { return false }
        if target < 9, let direct = shortcut(118 + Int32(target)) {
            press(direct)
            return true
        }
        guard let step = shortcut(target > current ? 81 : 79) else { return false }
        for i in 0..<abs(target - current) {
            DispatchQueue.main.asyncAfter(deadline: .now() + Double(i) * 0.12) { press(step) }
        }
        return true
    }

    /// Ids of windows that belong to this Space (see `windowsOnThisSpace`).
    static func windowIDsOnScreen() -> Set<CGWindowID> {
        Set(windowsOnThisSpace().map(\.id))
    }
}

