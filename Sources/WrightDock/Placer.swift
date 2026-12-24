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
    /// origin): what a zoomed window fills, clear of the strip. Main thread.
    static func usableArea() -> CGRect { usableAreas().first ?? .zero }

    static func aspect() -> CGFloat {
        let a = usableArea()
        return a.height > 0 ? a.width / a.height : 1.6
    }

    /// Every display's usable area, the main display's first. Main thread.
    static func usableAreas() -> [CGRect] {
        guard let main = NSScreen.screens.first else { return [] }
        let settings = Settings.shared, top = main.frame.maxY
        return NSScreen.screens.map { s in
            var v = s.visibleFrame
            // The macOS Dock keeps the strip's space only when it's hidden, and under the strip.
            if s == main, settings.mode == .strip, settings.keepSpace {
                v = Arrange.clear(of: settings.metrics.stripWidth, onRight: settings.edge == .right, usable: v, display: s.frame)
            }
            return CGRect(x: v.minX, y: top - v.maxY, width: v.width, height: v.height)
        }
    }

    /// Puts each window in its part of the screen and brings them forward,
    /// the first one in front.
    /// On the display the first window is on, unless `area` says where.
    /// `room`: other windows on screen. Those on the same display share what
    /// the first window's place leaves free (see `Arrange.rest`).
    static func tile(_ windows: [(WindowInfo, CGRect)], in area: CGRect? = nil, room: [WindowInfo] = [], raise: Bool = true,
                     then done: @escaping ([(id: UInt32, before: CGRect, after: CGRect)]) -> Void = { _ in }) {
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
                // Each goes to the place nearest where it is: nobody crosses over.
                let there = room.compactMap { w in AX.frame(of: w).map { (w, $0) } }
                    .filter { $0.1.width >= 200 && $0.1.height >= 150 && Arrange.home(of: $0.1, among: areas) == area }
                if let rest = Tiling.makingRoom(for: first.1, others: there.map { Arrange.fraction(of: $0.1, in: area) }, aspect: area.width / max(1, area.height)) {
                    windows += zip(there, rest).map { ($0.0, $1) }
                }
            }
            let before = windows.map { AX.restingFrame(of: $0.0) }
            AX.place(windows.compactMap { w, box in AX.element(for: w).map { (w.pid, $0, Arrange.frame(of: box, in: area, gap: gap)) } })
            if raise { for (w, _) in asked.reversed() { AX.show(w) } }
            let moved = zip(windows, before).compactMap { w, b in b.flatMap { b in AX.restingFrame(of: w.0).map { (id: w.0.id, before: b, after: $0) } } }
            DispatchQueue.main.async { done(moved) }
        }
    }

    /// The windows that are out on the main display right now, as a layout.
    /// The window in front comes first. Calls back on the main thread.
    static func capture(_ state: SystemState, only: Set<String>? = nil, then done: @escaping (SavedLayout) -> Void) {
        let area = usableArea()
        let gap = Settings.shared.gap.points
        AX.actions.async {
            var slots: [(Bool, SavedLayout.Slot)] = []
            for app in state.apps where !app.hidden && (only?.contains(app.path) ?? true) {
                for w in app.windows.sorted(by: { $0.id < $1.id }) where !w.minimized {
                    guard let f = AX.frame(of: w), f.intersects(area), f.width >= 60, f.height >= 40 else { continue }
                    let slot = SavedLayout.Slot(app: AppRef(path: app.path, name: app.name), box: Arrange.box(of: f, in: area, gap: gap),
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
            Home.runningApps
                .first { $0.bundleURL.map(Paths.canonical) == Paths.canonical(path) && !$0.isTerminated }
                .map { Running(pid: $0.processIdentifier, name: $0.localizedName ?? "") }
        }
    }

    /// Opens a layout: starts its apps that aren't running, waits for each to
    /// have a window (not for a guessed time: it looks until the window is
    /// there, and gives up on an app after a while), puts every window in its
    /// place, and brings them forward. `done` gets the apps that never
    /// produced a window, and the ones that are out.
    static func open(_ layout: SavedLayout, then done: @escaping ([String], Set<pid_t>) -> Void) {
        let area = usableArea()
        let gap = Settings.shared.gap.points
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
                        items.append((w.pid, e, Arrange.frame(of: layout.slots[i].box, in: area, gap: gap)))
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
            DispatchQueue.main.async { done(Array(Set(missing)).sorted(), keep) }
        }
    }

    // MARK: Splits

    struct Shown {
        var window: WindowInfo
        /// Where it was, if it was somewhere it could go back to.
        var before: CGRect?
        /// Where it is now: as near its tile as the app allows.
        var after: CGRect?
    }

    /// Brings a split out: finds each pane's window (starting its app, or
    /// asking it for a window, if there is none), puts it in its tile and
    /// brings them all forward, `front` last. Windows are placed while their
    /// apps are still hidden, so the split appears already tiled.
    /// `taken`: windows of other splits. `wanted`: false once you've picked
    /// something else since; then nothing more is brought forward.
    static func present(_ split: Split, front: UUID?, taken: Set<UInt32>, solo: Bool, wanted: @escaping () -> Bool,
                        then done: @escaping ([UUID: Shown]) -> Void) {
        let area = usableArea()
        let gap = Settings.shared.gap.points
        queue.async {
            var found: [UUID: (WindowInfo, AXUIElement)] = [:]
            func look() {
                var windows: [String: [WindowInfo]] = [:]
                var elements: [CGWindowID: AXUIElement] = [:]
                let used = Set(found.values.map { $0.0.id })
                for pane in split.panes where found[pane.id] == nil {
                    guard let r = running(pane.app.path) else { continue }
                    if let id = pane.window, !used.contains(id), let e = AX.element(for: WindowInfo(id: id, pid: r.pid, title: "", minimized: false)) {
                        found[pane.id] = (WindowInfo(id: id, pid: r.pid, title: pane.title ?? "", minimized: false), e)
                    }
                }
                let left = split.panes.filter { found[$0.id] == nil }
                guard !left.isEmpty else { return }
                let onSpace = Set(Spaces.windowsOnThisSpace().map(\.id))
                let mine = Set(found.values.map { $0.0.id })
                for path in Set(left.map(\.app.path)) {
                    guard let r = running(path) else { continue }
                    let list = AX.windows(pid: r.pid, appName: r.name, onSpace: onSpace, here: Spaces.frontSpaces(), seen: Spaces.lastSeenSpace)
                        .filter { !mine.contains($0.0.id) }
                    // Windows of other splits only if there's no other.
                    let free = list.filter { !taken.contains($0.0.id) }
                    for (w, e) in free.isEmpty ? list : free { windows[path, default: []].append(w); elements[w.id] = e }
                }
                let slots = left.map { SavedLayout.Slot(app: $0.app, box: $0.box, title: $0.title) }
                for (i, w) in Arrange.assign(slots, windows: windows) { if let e = elements[w.id] { found[left[i].id] = (w, e) } }
            }
            look()
            let without = Set(split.panes.filter { found[$0.id] == nil }.map(\.app.path))
            if !without.isEmpty {
                var patience: [String: Date] = [:]
                for path in without {
                    let was = running(path)
                    if let was, let app = NSRunningApplication(processIdentifier: was.pid), app.isHidden { app.unhide() }
                    let config = NSWorkspace.OpenConfiguration()
                    config.activates = false
                    let sem = DispatchSemaphore(value: 0)
                    NSWorkspace.shared.openApplication(at: URL(fileURLWithPath: path), configuration: config) { _, _ in sem.signal() }
                    _ = sem.wait(timeout: .now() + 10)
                    patience[path] = Date().addingTimeInterval(was != nil ? 2.5 : 12)
                }
                while split.panes.contains(where: { found[$0.id] == nil && (patience[$0.app.path] ?? .distantPast) > Date() }), wanted() {
                    Thread.sleep(forTimeInterval: 0.2)
                    look()
                }
            }

            var shown: [UUID: Shown] = [:]
            var items: [(pid: pid_t, window: AXUIElement, frame: CGRect)] = []
            for pane in split.panes {
                guard let (w, e) = found[pane.id] else { continue }
                let away = AX.bool(e, kAXMinimizedAttribute as String) == true
                shown[pane.id] = Shown(window: w, before: AX.restingFrame(of: w, e))
                if away {
                    AXUIElementSetAttributeValue(e, kAXMinimizedAttribute as CFString, kCFBooleanFalse)
                    AX.waitUntilOut(e)
                }
                items.append((w.pid, e, Arrange.frame(of: pane.box, in: area, gap: gap)))
            }
            AX.place(items)
            if wanted() {
                let ordered = split.panes.filter { $0.id != front } + split.panes.filter { $0.id == front }
                let present = ordered.compactMap { found[$0.id] }
                for (i, (w, e)) in present.enumerated() {
                    guard wanted() else { break }
                    if i == present.count - 1 || !solo { AX.show(w, wanted: wanted); continue }
                    // The rest will be hidden: these only need to be out.
                    NSRunningApplication(processIdentifier: w.pid)?.unhide()
                    AXUIElementPerformAction(e, kAXRaiseAction as CFString)
                }
                // An app that wouldn't be moved while it was hidden.
                let off = items.filter { item in AX.restingFrame(item.window).map { abs($0.minX - item.frame.minX) > 3 || abs($0.minY - item.frame.minY) > 3 } ?? false }
                if !off.isEmpty { AX.place(off) }
            }
            for (id, (w, e)) in found { shown[id]?.after = AX.restingFrame(of: w, e) }
            DispatchQueue.main.async { done(shown) }
        }
    }

    private static let liveQueue = DispatchQueue(label: "dev.osama.verticaldock.live", qos: .userInteractive)
    private static var liveNext: [(WindowInfo, CGRect)]?
    private static var liveBusy = false

    /// Follows a bar being dragged. Only the newest frames count: an app that
    /// takes its time is skipped ahead, never queued up behind. Main thread.
    static func live(_ frames: [(WindowInfo, CGRect)]) {
        liveNext = frames
        guard !liveBusy else { return }
        liveBusy = true
        func next() {
            guard let frames = liveNext else { liveBusy = false; return }
            liveNext = nil
            liveQueue.async {
                AX.nudge(frames.compactMap { w, f in AX.element(for: w).map { ($0, f) } })
                DispatchQueue.main.async(execute: next)
            }
        }
        next()
    }

    /// The bar was let go: nothing more follows it. Waits for what's under way.
    static func liveDone() {
        liveNext = nil
        liveQueue.sync {}
    }

    /// Puts a split's windows in their tiles where they stand. Calls back
    /// with where they ended up.
    /// `coming`: a window on its way out of the macOS Dock, whatever was last read.
    static func place(_ split: Split, state: SystemState, coming: UInt32? = nil, then done: @escaping ([UInt32: CGRect]) -> Void) {
        let area = usableArea()
        let gap = Settings.shared.gap.points
        let windows = split.panes.compactMap { p -> (WindowInfo, CGRect)? in
            guard let id = p.window, let app = state.apps.first(where: { $0.path == p.app.path }),
                  let w = app.windows.first(where: { $0.id == id }), !w.minimized || id == coming else { return nil }
            return (w, p.box)
        }
        AX.actions.async {
            let items = windows.compactMap { w, box in AX.element(for: w).map { (w, $0, Arrange.frame(of: box, in: area, gap: gap)) } }
            AX.place(items.map { ($0.0.pid, $0.1, $0.2) })
            var frames: [UInt32: CGRect] = [:]
            for (w, e, _) in items { frames[w.id] = AX.restingFrame(of: w, e) }
            DispatchQueue.main.async { done(frames) }
        }
    }
}
