import AppKit
import DockCore

/// Arranging windows because you asked: halves, side by side, and saved
/// layouts. Nothing here watches where windows are; each call does its job
/// once and is done.
enum Placer {
    /// Opening a layout can wait on apps starting, so it has its own queue
    /// and never holds up a click on something else.
    private static let queue = DispatchQueue(label: "dev.osama.verticaldock.layouts", qos: .userInitiated)

    /// The main display's usable area in window coordinates (top left
    /// origin): what a zoomed window fills. Main thread.
    static func usableArea() -> CGRect {
        guard let screen = NSScreen.screens.first else { return .zero }
        let v = screen.visibleFrame
        return CGRect(x: v.minX, y: screen.frame.maxY - v.maxY, width: v.width, height: v.height)
    }

    /// Every display's usable area, the main display's first. Main thread.
    static func usableAreas() -> [CGRect] {
        guard let top = NSScreen.screens.first?.frame.maxY else { return [] }
        return NSScreen.screens.map { s in
            let v = s.visibleFrame
            return CGRect(x: v.minX, y: top - v.maxY, width: v.width, height: v.height)
        }
    }

    /// Puts each window in its part of the screen and brings them forward,
    /// the first one in front.
    /// On the display the first window is on, unless `area` says where.
    /// `room`: other windows on screen. Those on the same display share what
    /// the first window's place leaves free (see `Arrange.rest`).
    static func tile(_ windows: [(WindowInfo, CGRect)], in area: CGRect? = nil, room: [WindowInfo] = [], raise: Bool = true,
                     then done: @escaping () -> Void = {}) {
        let areas = usableAreas()
        let gap = Settings.shared.gap.points
        AX.actions.async {
            for (w, _) in windows {
                guard let e = AX.element(for: w), AX.bool(e, kAXMinimizedAttribute as String) == true else { continue }
                AXUIElementSetAttributeValue(e, kAXMinimizedAttribute as CFString, kCFBooleanFalse)
                AX.waitUntilOut(e)
            }
            NSRunningApplication(processIdentifier: windows.first?.0.pid ?? 0)?.unhide()
            let area = area ?? Arrange.home(of: windows.first.flatMap { AX.frame(of: $0.0) }, among: areas)
            let asked = windows
            var windows = windows
            if let first = windows.first, !room.isEmpty {
                // Top to bottom, left to right, as they are now: nobody swaps places.
                let there = room.compactMap { w in AX.frame(of: w).map { (w, $0) } }
                    .filter { $0.1.width >= 200 && $0.1.height >= 150 && Arrange.home(of: $0.1, among: areas) == area }
                    .sorted { ($0.1.minY, $0.1.minX) < ($1.1.minY, $1.1.minX) }
                let rest = Arrange.rest(of: first.1, others: there.count)
                let across = rest.count == 2 && rest[0].minY == rest[1].minY
                let ordered = across ? there.sorted { $0.1.minX < $1.1.minX } : there
                windows += zip(ordered.map(\.0), rest)
            }
            AX.place(windows.compactMap { w, box in AX.element(for: w).map { (w.pid, $0, Arrange.frame(of: box, in: area, gap: gap)) } })
            if raise { for (w, _) in asked.reversed() { AX.show(w) } }
            DispatchQueue.main.async(execute: done)
        }
    }

    /// The windows that are out on the main display right now, as a layout.
    /// The window in front comes first. Calls back on the main thread.
    static func capture(_ state: SystemState, only: Set<String>? = nil, then done: @escaping (SavedLayout) -> Void) {
        let area = usableArea()
        AX.actions.async {
            var slots: [(Bool, SavedLayout.Slot)] = []
            for app in state.apps where !app.hidden && (only?.contains(app.path) ?? true) {
                for w in app.windows.sorted(by: { $0.id < $1.id }) where !w.minimized {
                    guard let f = AX.frame(of: w), f.intersects(area), f.width >= 60, f.height >= 40 else { continue }
                    let slot = SavedLayout.Slot(app: AppRef(path: app.path, name: app.name), box: Arrange.fraction(of: f, in: area),
                                                title: app.windows.count > 1 ? w.title : nil)
                    slots.append((w.id == state.frontWindow, slot))
                }
            }
            let ordered = slots.filter(\.0).map(\.1) + slots.filter { !$0.0 }.map(\.1)
            DispatchQueue.main.async { done(SavedLayout(slots: ordered)) }
        }
    }

    private struct Running {
        var pid: pid_t
        var name: String
    }

    private static func running(_ path: String) -> Running? {
        // NSRunningApplication's list is kept up to date on the main thread.
        DispatchQueue.main.sync {
            NSWorkspace.shared.runningApplications
                .first { $0.bundleURL.map(Paths.canonical) == Paths.canonical(path) && !$0.isTerminated }
                .map { Running(pid: $0.processIdentifier, name: $0.localizedName ?? "") }
        }
    }

    /// Opens a layout: starts its apps that aren't running, waits for each to
    /// have a window (not for a guessed time: it looks until the window is
    /// there, and gives up on an app after a while), puts every window in its
    /// place, and brings them forward. With `solo`, every other app is hidden
    /// once they're out. `done` gets the apps that never produced a window.
    static func open(_ layout: SavedLayout, solo: Bool, then done: @escaping ([String]) -> Void) {
        let area = usableArea()
        let paths = Array(Set(layout.slots.map(\.app.path)))
        queue.async {
            // Apps that aren't running are started; running ones with no
            // window here are asked for one, as a click on their icon does.
            var patience: [String: Date] = [:]
            // Hidden apps (Solo hides them) are shown first: their windows can't be found otherwise.
            var shown = false
            for path in paths {
                if let r = running(path), let app = NSRunningApplication(processIdentifier: r.pid), app.isHidden { app.unhide(); shown = true }
            }
            if shown { Thread.sleep(forTimeInterval: 0.4) }
            for path in paths {
                let wasRunning = running(path) != nil
                let config = NSWorkspace.OpenConfiguration()
                config.activates = false
                let sem = DispatchSemaphore(value: 0)
                var needsOpen = !wasRunning
                if let r = running(path) {
                    let onSpace = Set(Spaces.windowsOnThisSpace().map(\.id))
                    needsOpen = AX.windows(pid: r.pid, appName: r.name, onSpace: onSpace, here: Spaces.frontSpaces(), seen: Spaces.lastSeenSpace).isEmpty
                }
                if needsOpen {
                    NSWorkspace.shared.openApplication(at: URL(fileURLWithPath: path), configuration: config) { _, _ in sem.signal() }
                    _ = sem.wait(timeout: .now() + 10)
                }
                patience[path] = Date().addingTimeInterval(wasRunning ? 2.5 : 12)
            }

            var picked: [Int: WindowInfo] = [:]
            while true {
                let onSpace = Set(Spaces.windowsOnThisSpace().map(\.id))
                var windows: [String: [WindowInfo]] = [:]
                var elements: [CGWindowID: AXUIElement] = [:]
                for path in paths {
                    guard let r = running(path) else { continue }
                    let found = AX.windows(pid: r.pid, appName: r.name, onSpace: onSpace, here: Spaces.frontSpaces(), seen: Spaces.lastSeenSpace)
                    windows[path] = found.map(\.0)
                    for (info, e) in found { elements[info.id] = e }
                }
                picked = Arrange.assign(layout.slots, windows: windows)
                let waiting = layout.slots.indices.filter { picked[$0] == nil && (patience[layout.slots[$0].app.path] ?? .distantPast) > Date() }
                if waiting.isEmpty {
                    // Bring out, place, raise: back to front, so the first slot ends up in front.
                    var items: [(pid: pid_t, window: AXUIElement, frame: CGRect)] = []
                    for (i, w) in picked.sorted(by: { $0.key < $1.key }) {
                        guard let e = elements[w.id] else { continue }
                        NSRunningApplication(processIdentifier: w.pid)?.unhide()
                        if AX.bool(e, kAXMinimizedAttribute as String) == true {
                            AXUIElementSetAttributeValue(e, kAXMinimizedAttribute as CFString, kCFBooleanFalse)
                            AX.waitUntilOut(e)
                        }
                        items.append((w.pid, e, Arrange.frame(of: layout.slots[i].box, in: area)))
                    }
                    AX.place(items)
                    AX.remember(elements)
                    for (_, w) in picked.sorted(by: { $0.key > $1.key }) { AX.show(w) }
                    break
                }
                Thread.sleep(forTimeInterval: 0.2)
            }

            let missing = layout.slots.indices.filter { picked[$0] == nil }.map { layout.slots[$0].app.name }
            let keep = Set(picked.values.map(\.pid))
            DispatchQueue.main.async {
                if solo, !keep.isEmpty {
                    let me = ProcessInfo.processInfo.processIdentifier
                    for other in NSWorkspace.shared.runningApplications
                    where other.activationPolicy == .regular && !keep.contains(other.processIdentifier)
                        && other.processIdentifier != me && !other.isHidden {
                        other.hide()
                    }
                }
                done(Array(Set(missing)).sorted())
            }
        }
    }
}
