import AppKit
import DockCore

/// What the dock holds and what it does. Main thread only.
///
/// State flows one way: the scanner reads macOS → `state` → `Compose.rows` →
/// the view draws. Actions ask macOS to change something and then ask the
/// scanner to read again; nothing here guesses what the result will be.
final class Store {
    static let shared = Store()

    static let directory: URL = {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("VerticalDock/v2", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }()

    private let file = Store.directory.appendingPathComponent("dock.json")

    private(set) var entries: [Entry] = []
    private(set) var state = SystemState()
    private(set) var rows: [Row] = []
    private(set) var hints: [String: Character] = [:]
    private(set) var results: [Row] = []
    private(set) var query = ""
    /// The row the arrow keys are on.
    var selection: Int? { didSet { if selection != oldValue { onChange?() } } }
    var showHints = false { didSet { if showHints != oldValue { onChange?() } } }

    /// Called whenever what should be drawn has changed.
    var onChange: (() -> Void)?
    /// Called with a short message for the user ("Mail has no New Window command").
    var onNotice: ((String) -> Void)?

    /// Rows to draw now: the switcher's, search results while there's a query, or the dock.
    var shown: [Row] { switcher ?? (query.isEmpty ? rows : results) }

    /// The switcher's rows while it's up. They don't change under you.
    private(set) var switcher: [Row]?
    var isSwitching: Bool { switcher != nil }
    /// Apps by how recently they were in front.
    private var recent: [pid_t] = []
    private var trail = Trail()

    /// Rows stay put while the pointer is on the dock, except for a moment
    /// after you did something there yourself.
    private var pointerOnDock = false
    private var lastInput = Date.distantPast

    func setPointerOnDock(_ on: Bool) {
        guard on != pointerOnDock else { return }
        pointerOnDock = on
        if !on { recompose() } // what waited lands now
    }

    func noteInput() { lastInput = Date() }

    private init() {}

    // MARK: Loading and saving

    func load() {
        loadSplits()
        let data = try? Data(contentsOf: file)
        if let data, let saved = try? JSONDecoder().decode([Entry].self, from: data) {
            entries = Paths.canonical(saved)
            if entries != saved { save() }
        } else {
            // A list that's there but can't be read is kept aside, not written over.
            if data != nil {
                let aside = file.deletingLastPathComponent().appendingPathComponent("dock-unreadable.json")
                try? FileManager.default.removeItem(at: aside)
                try? FileManager.default.moveItem(at: file, to: aside)
                DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
                    self?.onNotice?("Your list couldn't be read. It was kept as dock-unreadable.json")
                }
            }
            entries = Paths.canonical(Self.starter())
            save()
        }
        recompose()
    }

    private static func starter() -> [Entry] {
        ["/System/Library/CoreServices/Finder.app", "/Applications/Safari.app", "/System/Applications/Mail.app",
         "/System/Applications/Notes.app", "/System/Applications/System Settings.app"]
            .filter { FileManager.default.fileExists(atPath: $0) }
            .map { .app(AppRef(path: $0)) }
    }

    private func save() {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        do {
            try encoder.encode(entries).write(to: file, options: .atomic)
        } catch {
            NSLog("VerticalDock: couldn't save the dock: \(error.localizedDescription)")
        }
    }

    private func setEntries(_ new: [Entry]) {
        guard new != entries else { return }
        entries = new
        noteInput()
        save()
        recompose()
    }

    // MARK: State

    func update(_ new: SystemState) {
        guard new != state else { return }
        state = new
        var bound = splits
        bound.bind(new, existing: Scanner.shared.existingWindows.map { Set($0.map { UInt32($0) }) })
        splits = bound
        if let front = new.frontPid {
            trail.note(Trail.Stop(pid: front, window: new.frontWindow, split: splitOut(front: front, window: new.frontWindow)),
                       at: ProcessInfo.processInfo.systemUptime)
            if recent.first != front {
                recent.removeAll { $0 == front }
                recent.insert(front, at: 0)
            }
        }
        RedButton.shared.look()
        // A started app has arrived, or has had long enough to.
        let here = Set(new.apps.map(\.path))
        launching = launching.filter { !here.contains($0.key) && Date().timeIntervalSince($0.value) < 20 }
        let alive = Set(new.apps.map(\.pid))
        trail.prune(pids: alive, windows: Scanner.shared.existingWindows.map { Set($0.map { UInt32($0) }) })
        recent.removeAll { !alive.contains($0) }
        // A window that came out by other means ends "Bring windows back".
        // "Bring windows back" ends when an app it hid is shown again some
        // other way. Hiding takes a moment per app, so an app only counts once
        // it has been seen hidden.
        if !desktopCleared.isEmpty {
            let hidden = Set(new.apps.filter(\.hidden).map(\.pid))
            let alive = Set(new.apps.map(\.pid))
            if desktopCleared.contains(where: { desktopSeenHidden.contains($0) && alive.contains($0) && !hidden.contains($0) }) {
                desktopCleared = []
            } else {
                desktopSeenHidden.formUnion(hidden.intersection(desktopCleared))
            }
        }
        recompose()
    }

    func recompose() {
        let options = ComposeOptions(showWindows: Settings.shared.showWindows, desktopCleared: !desktopCleared.isEmpty,
                                     needsAccess: !Settings.shared.accessAllowed, back: Settings.shared.back ? backTitle : nil,
                                     launching: Set(launching.keys),
                                     splits: splits.all, out: splitOut, order: order)
        var newRows = Compose.rows(entries: entries, state: state, options: options)
        if pointerOnDock, !rows.isEmpty, Date().timeIntervalSince(lastInput) > 2.5,
           let held = Compose.holding(old: rows, new: newRows) {
            newRows = held
        }
        let newResults = query.isEmpty ? [] : Search.results(query, apps: AppIndex.shared.apps, state: state, entries: entries)
        guard newRows != rows || newResults != results else { return }
        // The arrow keys' row is followed by what it is, not where it was.
        let selected = switcher == nil ? selection.flatMap { $0 < shown.count ? shown[$0].id : nil } : nil
        rows = newRows
        results = newResults
        if let selected, let i = shown.firstIndex(where: { $0.id == selected }), i != selection { selection = i }
        // Letters stay with their rows for as long as the rows exist.
        if !showHints { hints = Hints.assign(rows, keeping: hints) }
        if let s = selection, s >= shown.count { selection = shown.isEmpty ? nil : shown.count - 1 }
        onChange?()
    }

    func setQuery(_ text: String) {
        guard text != query else { return }
        query = text
        results = query.isEmpty ? [] : Search.results(query, apps: AppIndex.shared.apps, state: state, entries: entries)
        selection = query.isEmpty || results.isEmpty ? nil : 0
        onChange?()
    }

    /// What a row is, in full, for a name tag. Nil for what isn't anything to pick.
    func fullName(of row: Row) -> String? {
        switch row.kind {
        case .split(let id, let name, _): return splits[id]?.contents ?? name
        case .window(let w, let ref): return "\(ref.name) — \(w.title)"
        case .app(let ref, _, _): return row.pane != nil ? row.detail.map { "\(ref.name) — \($0)" } ?? ref.name : ref.name
        default: return row.isPickable ? row.title : nil
        }
    }

    /// Moves the arrow-key selection to the next row that can be picked.
    func moveSelection(_ step: Int) {
        let list = shown
        guard !list.isEmpty else { return }
        var i = selection ?? (step > 0 ? -1 : list.count)
        for _ in 0..<list.count {
            i = (i + step + list.count) % list.count
            if list[i].isPickable { selection = i; return }
        }
    }

    // MARK: Picking

    struct Modifiers {
        var command = false
        var option = false
        /// The pick only ever brings forward: "Click again puts it away"
        /// doesn't apply (the switcher, search results).
        var showOnly = false
    }

    /// A click, a letter, or Return on a row.
    func pick(_ row: Row, _ mods: Modifiers = Modifiers()) {
        noteInput()
        var mods = mods
        if !query.isEmpty { mods.showOnly = true }
        switch row.kind {
        case .folder, .divider, .header: break
        case .split: picks += 1
        default: picks += 1; asked = nil
        }
        switch row.kind {
        case .app, .window: desktopCleared = [] // picking something ends "Bring windows back"
        default: break
        }
        switch row.kind {
        case .split(let id, _, _):
            if isOut(split: id, mark: row.mark), Settings.shared.clickAgainPutsAway, !mods.option, !mods.showOnly { putAway(split: id) } else { bringOut(split: id) }
        case .app, .window:
            // ⌥ with Solo on: it joins what's out.
            if mods.option, !mods.command, joinWhatsOut(row) { break }
            if !mods.command, let pane = pane(of: row) { bringOut(pane: pane, mark: row.mark, mods); break }
            settle { [self] in
                if !mods.command { stage = nil }
                if case .app(let ref, let pid, _) = row.kind { pickApp(ref, pid: pid, sole: row.soleWindow, mark: row.mark, mods) }
                if case .window(let w, let ref) = row.kind { pickWindow(w, app: ref, isFront: row.mark == .front, mods) }
            }
        case .folder(let id, _, _, _):
            setEntries(DockList.updating(id, in: entries) { $0.isOpen.toggle() })
        case .action(.showDesktop, _), .action(.bringBack, _):
            toggleDesktop()
        case .action(.allowAccess, _):
            AX.prompt()
            AX.openSettings()
        case .action(.back, _):
            goBack()
        case .action(.trash, _):
            NSWorkspace.shared.open(URL(fileURLWithPath: NSHomeDirectory() + "/.Trash"))
        case .layout(let id, _, _):
            openLayout(id)
        case .divider, .header:
            break
        }
    }

    private func pickApp(_ ref: AppRef, pid: pid_t?, sole: WindowInfo?, mark: Mark, _ mods: Modifiers) {
        guard let pid, let app = NSRunningApplication(processIdentifier: pid), !app.isTerminated else {
            launch(ref, solo: Settings.shared.solo && !mods.option)
            return
        }
        if mods.command {
            newWindow(ref, app: app)
            return
        }
        // Already in front: with "Click again puts it away", it goes.
        if mark == .front, Settings.shared.clickAgainPutsAway, !mods.option, !mods.showOnly {
            putAway([ref.path])
            return
        }
        wantSolo(app, mods)
        let hasWindows = state.apps.first { $0.pid == pid }.map { !$0.windows.isEmpty } ?? true
        AX.actions.async {
            if let sole { AX.show(sole) } else { AX.show(app: app) }
            DispatchQueue.main.async {
                // No window anywhere: ask the app for one, as a click on its Dock icon does.
                if !hasWindows || !AX.trusted { self.reopen(ref) }
                Scanner.shared.request()
            }
        }
    }

    private func pickWindow(_ w: WindowInfo, app ref: AppRef, isFront: Bool, _ mods: Modifiers) {
        guard let app = NSRunningApplication(processIdentifier: w.pid) else { return }
        if isFront, Settings.shared.clickAgainPutsAway, !mods.option, !mods.showOnly {
            AX.actions.async {
                AX.setMinimized(w, true)
                DispatchQueue.main.async { Scanner.shared.request() }
            }
            return
        }
        wantSolo(app, mods)
        AX.actions.async {
            AX.show(w)
            DispatchQueue.main.async { Scanner.shared.request() }
        }
    }

    /// Apps started from the dock that haven't shown up as running yet.
    private var launching: [String: Date] = [:]

    private func launch(_ ref: AppRef, solo: Bool) {
        guard ref.isApp else { openPlace(ref); return }
        launching[ref.path] = Date()
        recompose()
        let config = NSWorkspace.OpenConfiguration()
        config.activates = true
        NSWorkspace.shared.openApplication(at: URL(fileURLWithPath: ref.path), configuration: config) { [weak self] app, error in
            DispatchQueue.main.async {
                if let error {
                    self?.launching[ref.path] = nil
                    self?.recompose()
                    self?.onNotice?("Couldn't open \(ref.name): \(error.localizedDescription)")
                }
                if let app, solo { self?.soloWaiting = (app.processIdentifier, Date()) ; self?.soloIfFront(app) }
                Scanner.shared.request()
            }
        }
    }

    /// A folder or file kept in the dock: opened as Finder would open it.
    private func openPlace(_ ref: AppRef) {
        guard FileManager.default.fileExists(atPath: ref.path) else {
            onNotice?("\(ref.name) isn't where it was")
            return
        }
        let config = NSWorkspace.OpenConfiguration()
        config.activates = true
        NSWorkspace.shared.open(URL(fileURLWithPath: ref.path), configuration: config) { [weak self] app, error in
            // macOS may open it without bringing its app forward, since the dock is never the app in front.
            if let app, !app.isActive { AX.actions.async { AX.show(app: app) } }
            DispatchQueue.main.async {
                if let error { self?.onNotice?("Couldn't open \(ref.name): \(error.localizedDescription)") }
                Scanner.shared.request()
            }
        }
    }

    private func reopen(_ ref: AppRef) {
        let config = NSWorkspace.OpenConfiguration()
        config.activates = true
        NSWorkspace.shared.openApplication(at: URL(fileURLWithPath: ref.path), configuration: config, completionHandler: nil)
    }

    private func newWindow(_ ref: AppRef, app: NSRunningApplication) {
        let pid = app.processIdentifier
        AX.actions.async {
            AX.activate(app)
            let made = AX.newWindow(pid: pid)
            DispatchQueue.main.async {
                if !made { self.onNotice?("\(ref.name) has no New Window command") }
                Scanner.shared.request()
            }
        }
    }

    // MARK: Back

    /// From a split, Back goes to what was out before it, not to another of its panes.
    /// Worked out before the trail is asked, since it's asked while it changes.
    private func outWithCurrent() -> (Trail.Stop) -> Bool {
        guard let split = trail.current?.split else { return { _ in false } }
        return { $0.split == split }
    }

    /// "Obsidian — Notes": where Back would go. Empty when there's nowhere yet.
    private var backTitle: String {
        guard let stop = trail.target(skipping: outWithCurrent()), let app = state.apps.first(where: { $0.pid == stop.pid }) else { return "" }
        if let id = stop.split, let split = splits[id] { return split.contents }
        if app.windows.count > 1, let w = app.windows.first(where: { $0.id == stop.window }) { return "\(app.name) — \(w.title)" }
        return app.name
    }

    /// ⌥` or the Back row: to what you were in before. Again flips back.
    func goBack() {
        let skip = outWithCurrent()
        guard Settings.shared.back, let stop = trail.back(at: ProcessInfo.processInfo.systemUptime, skipping: skip) else { return }
        go(to: stop)
    }

    /// An app's last window was closed. With Solo everything else may be
    /// hidden, which would leave an empty screen: what was out before comes back.
    func leftEmpty(by pid: pid_t) {
        guard Settings.shared.solo, desktopCleared.isEmpty,
              !state.apps.contains(where: { $0.pid != pid && !$0.hidden && $0.windows.contains { !$0.minimized } }),
              let stop = trail.back(at: ProcessInfo.processInfo.systemUptime, skipping: { $0.pid == pid }) else { return }
        go(to: stop)
    }

    private func go(to stop: Trail.Stop) {
        picks += 1
        asked = nil
        guard let app = NSRunningApplication(processIdentifier: stop.pid) else { return }
        noteInput()
        let path = state.apps.first { $0.pid == stop.pid }?.path ?? ""
        let pane = splits.pane(window: stop.window, app: path)
        if let id = stop.split, splits[id] != nil {
            bringOut(split: id, focus: pane?.id)
        } else if let pane {
            bringOut(pane: pane.id, mark: .none, Modifiers(showOnly: true))
        } else {
            settle { [self] in
                stage = nil
                wantSolo(app, Modifiers())
                AX.actions.async {
                    if let id = stop.window, AX.trusted {
                        AX.show(WindowInfo(id: id, pid: stop.pid, title: "", minimized: false))
                    } else {
                        AX.show(app: app)
                    }
                    DispatchQueue.main.async { Scanner.shared.request() }
                }
            }
        }
        recompose()
    }

    // MARK: The switcher

    /// Starts the switcher on the app you were in before (or the last one,
    /// going backward). False if there's nothing to switch between.
    func beginSwitch(backward: Bool) -> Bool {
        let list = Compose.switcher(state: state, recent: recent, showWindows: Settings.shared.showWindows,
                                    splits: splits.all, out: splitOut)
        guard let start = Compose.switchStart(list, backward: backward) else { return false }
        switcher = list
        selection = start
        onChange?()
        return true
    }

    /// Tab: to the next split or app, wherever the selection is among its rows.
    func stepApp(_ step: Int) {
        guard let list = switcher else { return }
        let stops = Compose.stops(list)
        guard !stops.isEmpty else { return }
        let at = stops.lastIndex { $0 <= (selection ?? 0) } ?? 0
        selection = stops[(at + step + stops.count) % stops.count]
    }

    func endSwitch(confirm: Bool) {
        guard let list = switcher else { return }
        let picked = selection.flatMap { $0 < list.count ? list[$0] : nil }
        switcher = nil
        selection = nil
        onChange?()
        if confirm, let picked { pick(picked, Modifiers(showOnly: true)) }
    }

    private func switcherPid() -> pid_t? {
        guard let list = switcher, let s = selection, s < list.count else { return nil }
        switch list[s].kind {
        case .app(_, let pid, _): return pid
        case .window(let w, _): return w.pid
        default: return nil
        }
    }

    func quitSwitcherSelection() {
        guard let pid = switcherPid(), var list = switcher else { return }
        NSRunningApplication(processIdentifier: pid)?.terminate()
        list.removeAll { row in
            switch row.kind {
            case .app(_, let p, _): return p == pid
            case .window(let w, _): return w.pid == pid
            default: return false
            }
        }
        if list.isEmpty {
            switcher = nil
            selection = nil
        } else {
            switcher = list
            selection = min(selection ?? 0, list.count - 1)
            stepApp(0)
        }
        onChange?()
    }

    func hideSwitcherSelection() {
        guard let pid = switcherPid() else { return }
        NSRunningApplication(processIdentifier: pid)?.hide()
    }

    // MARK: Arranging windows

    func tile(_ window: WindowInfo, _ box: CGRect, alone: Bool = false, snapped: Bool = false) {
        noteInput()
        // In the split that's out, the other panes make way, however many.
        if !alone, let id = splitOut, let split = splits[id], let me = split.panes.first(where: { $0.window == window.id }) {
            let others = split.panes.filter { $0.id != me.id }
            let places = Tiling.around(box, others: others.count, aspect: Placer.aspect())
            if places.count == others.count {
                let match = Tiling.match(others.map(\.box), places)
                splits.update(pane: me.id) { $0.box = box }
                for (i, other) in others.enumerated() { splits.update(pane: other.id) { $0.box = places[match[i]] } }
                placeAgain(id)
                return
            }
        }
        // Snapping is for the main display, and the window is already in front.
        Placer.tile([(window, box)], in: snapped ? Placer.usableArea() : nil, room: alone ? [] : windowsToMakeRoom(for: window), raise: !snapped) { Scanner.shared.request() }
    }

    /// You resized a pane of the split that's out: the ones in line with it follow.
    /// Or dragged it onto another: they change places.
    func windowLetGo(_ id: UInt32, from start: CGRect, to end: CGRect, at pointer: CGPoint) {
        guard Settings.shared.makeRoom, let out = splitOut, let split = splits[out],
              let i = split.panes.firstIndex(where: { $0.window == id }) else { return }
        let area = Placer.usableArea()
        let resized = abs(start.width - end.width) > 3 || abs(start.height - end.height) > 3
        if resized {
            let box = Arrange.box(of: end, in: area, gap: Settings.shared.gap.points)
            guard let boxes = Tiling.resizing(i, to: box, in: split.panes.map(\.box)) else { return }
            splits.update(out) { for k in $0.panes.indices { $0.panes[k].box = boxes[k] } }
        } else {
            guard start.origin != end.origin else { return }
            let p = Arrange.fraction(of: CGRect(origin: pointer, size: .zero), in: area).origin
            guard let other = split.panes.first(where: { $0.window != id && $0.box.contains(p) }) else { return }
            splits.swap(split.panes[i].id, other.id)
        }
        noteInput()
        placeAgain(out)
    }

    /// The other windows on screen, which make room for one being put in a
    /// half or a third. Read now, because you asked; nothing is watched.
    func windowsToMakeRoom(for window: WindowInfo) -> [WindowInfo] {
        guard Settings.shared.makeRoom else { return [] }
        return state.apps.filter { !$0.hidden }.flatMap(\.windows).filter { !$0.minimized && $0.id != window.id }
    }

    /// Running apps in the order you've put them. Kept between runs, so an app comes back to its place.
    private(set) var order: [String] = UserDefaults.standard.stringArray(forKey: "v2.order") ?? [] {
        didSet { if order != oldValue { UserDefaults.standard.set(order, forKey: "v2.order") } }
    }

    /// For checks from Terminal: the order as it was.
    func setOrder(_ paths: [String]) { order = paths; recompose() }

    /// A running app dragged above or below another.
    /// A split's card moves as one: all its apps.
    func reorder(_ paths: [String], beside other: String, after: Bool) {
        guard !paths.contains(other) else { return }
        var seen = Set<String>()
        var list = rows.compactMap { row -> String? in
            switch row.kind {
            case .app(let ref, _, _) where row.mark != .none || row.card != nil: return ref.path
            case .window(_, let ref): return ref.path
            default: return nil
            }
        }.filter { seen.insert($0).inserted && !paths.contains($0) }
        guard let i = list.firstIndex(of: other) else { return }
        list.insert(contentsOf: paths, at: after ? i + 1 : i)
        order = list + order.filter { !seen.contains($0) && !paths.contains($0) }
        noteInput()
        recompose()
    }

    /// The window in front, to a half or the whole usable screen.
    func tileFront(_ box: CGRect) {
        guard let pid = state.frontPid, let app = state.apps.first(where: { $0.pid == pid }) else { return }
        guard let w = app.windows.first(where: { $0.id == state.frontWindow && !$0.minimized })
                ?? app.windows.first(where: { !$0.minimized }) else {
            onNotice?("\(app.name) has no window out to arrange")
            return
        }
        tile(w, box)
    }

    /// The left or right key: the half, and from there a third, then two thirds.
    func tileFront(_ side: Arrange.Side) {
        guard let pid = state.frontPid, let app = state.apps.first(where: { $0.pid == pid }),
              let w = app.windows.first(where: { $0.id == state.frontWindow && !$0.minimized }) ?? app.windows.first(where: { !$0.minimized }) else {
            tileFront(Arrange.next(side, from: nil))
            return
        }
        let areas = Placer.usableAreas()
        AX.actions.async {
            let frame = AX.frame(of: w)
            let area = Arrange.home(of: frame, among: areas)
            let now = frame.map { Arrange.fraction(of: $0, in: area) }
            DispatchQueue.main.async { self.tile(w, Arrange.next(side, from: now)) }
        }
    }

    /// "Side by Side with", or one window's row dropped on another's: a split of the two.
    func sideBySide(left: WindowInfo, right: WindowInfo) {
        func member(_ w: WindowInfo) -> Pane? {
            guard let app = state.apps.first(where: { $0.windows.contains { $0.id == w.id } }) else { return nil }
            return splits.pane(window: w.id, app: app.path) ?? Pane(app: AppRef(path: app.path, name: app.name), window: w.id, title: w.title)
        }
        guard let l = member(left), let r = member(right) else { return }
        put(r, with: l)
    }

    /// To the next display, keeping its place and share of the screen.
    func moveToNextDisplay(_ w: WindowInfo) {
        noteInput()
        let areas = Placer.usableAreas()
        guard areas.count > 1 else { return }
        AX.actions.async {
            guard let e = AX.element(for: w), let frame = AX.frame(of: w) else { return }
            let from = Arrange.home(of: frame, among: areas)
            let to = areas[((areas.firstIndex(of: from) ?? 0) + 1) % areas.count]
            AX.place([(w.pid, e, Arrange.frame(of: Arrange.fraction(of: frame, in: from), in: to))])
            AX.show(w)
            DispatchQueue.main.async { Scanner.shared.request() }
        }
    }

    /// Every other window on this desktop, for "Side by Side with".
    func otherWindows(than window: WindowInfo) -> [(WindowInfo, String)] {
        state.apps.flatMap { app in
            app.windows.filter { $0.id != window.id }.map { ($0, app.windows.count > 1 ? "\(app.name) — \($0.title)" : app.name) }
        }
    }

    /// Saves the windows that are out right now as a layout in your list.
    func saveLayout(named name: String, from state: SystemState? = nil) {
        Placer.capture(state ?? self.state) { [self] layout in
            guard !layout.slots.isEmpty else { onNotice?("No windows are out to save"); return }
            setEntries(DockList.inserting(.layout(name, layout), at: .end, in: entries))
        }
    }

    func updateLayout(_ id: UUID) {
        Placer.capture(state) { [self] layout in
            guard !layout.slots.isEmpty else { onNotice?("No windows are out to save"); return }
            setEntries(DockList.updating(id, in: entries) { $0.layout = layout })
        }
    }

    /// Opens a layout: it becomes a split, with its card, until it's ungrouped.
    private func openLayout(_ id: UUID) {
        guard let entry = DockList.find(id, in: entries), let layout = entry.layout else { return }
        settle { [self] in
            if layout.slots.count >= 2 {
                splits.add(Split(id: id, name: entry.folderName, panes: layout.slots.map { Pane(app: $0.app, title: $0.title, box: $0.box) }))
                bringOut(split: id)
                return
            }
            stage = nil
            soloWaiting = nil
            picks += 1
            let pick = picks
            Placer.open(layout) { [self] missing, out in
                if !missing.isEmpty { onNotice?("No window from \(missing.joined(separator: ", "))") }
                if pick == picks, !out.isEmpty { hideAll(but: out) }
                Scanner.shared.request()
            }
        }
    }

    // MARK: Splits

    private let splitsFile = Store.directory.appendingPathComponent("splits.json")

    /// Windows that come out together, tiled (see `Splits`). Kept between runs.
    private(set) var splits = Splits() {
        didSet {
            guard splits != oldValue else { return }
            if !splits.sameBut(titlesOf: oldValue) { saveSplits() }
        }
    }

    /// What the dock last brought out, if it was a split or a pane of one.
    private enum Stage { case split(UUID), pane(UUID) }
    private var stage: Stage? { didSet { recompose() } }

    /// Where each tiled window really ended up: an app can have its own idea
    /// of its size. Only a window that has moved since was moved by you.
    private var placed: [UInt32: CGRect] = [:]

    /// Counts picks, so a slow one can tell it's been overtaken.
    private var picks = 0

    /// What you last asked of a split. Windows take a moment to come and go,
    /// so until they have, a click turns this around, not what was last read.
    private var asked: (split: UUID, out: Bool, until: Date)?

    private func isOut(split id: UUID, mark: Mark) -> Bool {
        if let asked, asked.split == id, asked.until > Date() { return asked.out }
        return mark == .front
    }

    /// It's done: the next reading of the windows is about to say the same.
    private func answered(_ pick: Int) {
        if pick == picks { asked?.until = Date().addingTimeInterval(1) }
    }

    /// Splits on their way out: their windows are between places.
    private var presenting = 0

    var splitOut: UUID? { if case .split(let id) = stage, splits[id] != nil { return id } else { return nil } }

    /// The split that's out, if what's in front is one of its panes.
    private func splitOut(front pid: pid_t, window: UInt32?) -> UUID? {
        guard let id = splitOut, let path = state.apps.first(where: { $0.pid == pid })?.path,
              splits[id]?.panes.contains(where: { $0.app.path == path && ($0.window == window || window == nil) }) == true else { return nil }
        return id
    }

    private func loadSplits() {
        if let data = try? Data(contentsOf: splitsFile), let saved = try? JSONDecoder().decode([Split].self, from: data) {
            splits = Splits(saved)
        }
    }

    private func saveSplits() {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        do {
            try encoder.encode(splits.all).write(to: splitsFile, options: .atomic)
        } catch {
            NSLog("VerticalDock: couldn't save the splits: \(error.localizedDescription)")
        }
    }

    /// The pane a row stands for, on a card or not (a search result, say).
    private func pane(of row: Row) -> UUID? {
        if let place = row.pane { return place.pane }
        switch row.kind {
        case .window(let w, let ref): return splits.pane(window: w.id, app: ref.path)?.id
        case .app(let ref, _, _):
            if let w = row.soleWindow { return splits.pane(window: w.id, app: ref.path)?.id }
            guard rows.first(where: { $0.id == row.id })?.pane != nil else { return nil }
            return splits.pane(window: nil, app: ref.path)?.id
        default: return nil
        }
    }

    /// Before something else comes out: notes where what's out now was left,
    /// so it comes back the way you had it. A split's windows are noted as
    /// tiles; a pane that was out by itself, as its own place.
    private func settle(then go: @escaping () -> Void) {
        let watched: [(pane: UUID, window: WindowInfo)]
        let single: Bool
        func info(_ p: Pane) -> (UUID, WindowInfo)? {
            guard let id = p.window, let app = state.apps.first(where: { $0.path == p.app.path }) else { return nil }
            return (p.id, app.windows.first { $0.id == id } ?? WindowInfo(id: id, pid: app.pid, title: "", minimized: false))
        }
        switch stage {
        case .split(let id): (watched, single) = ((splits[id]?.panes ?? []).compactMap(info), false)
        case .pane(let id): (watched, single) = (splits.pane(id).flatMap(info).map { [$0] } ?? [], true)
        case nil: (watched, single) = ([], false)
        }
        guard !watched.isEmpty, presenting == 0 else { go(); return }
        let area = Placer.usableArea(), gap = Settings.shared.gap.points
        AX.actions.async {
            let frames = watched.map { AX.restingFrame(of: $0.window) }
            DispatchQueue.main.async { [self] in
                var now = splits
                for (i, item) in watched.enumerated() {
                    guard let f = frames[i] else { continue }
                    if single { now.update(pane: item.pane) { $0.alone = f }; continue }
                    if let was = placed[item.window.id], abs(was.minX - f.minX) <= 3, abs(was.minY - f.minY) <= 3,
                       abs(was.width - f.width) <= 3, abs(was.height - f.height) <= 3 { continue }
                    let box = Arrange.box(of: f, in: area, gap: gap)
                    // Zoomed to the whole screen, or carried to another display: its tile stays its tile.
                    guard box.width * box.height < 0.95, area.insetBy(dx: -40, dy: -40).contains(CGPoint(x: f.midX, y: f.midY)) else { continue }
                    now.update(pane: item.pane) { $0.box = box }
                }
                splits = now
                go()
            }
        }
    }

    /// The whole split: its apps are started if need be, every window goes to
    /// its tile, and with Solo everything else is hidden.
    func bringOut(split id: UUID, focus: UUID? = nil) {
        noteInput()
        picks += 1
        let pick = picks
        asked = (id, true, .distantFuture)
        settle { [self] in
            guard pick == picks, let split = splits[id] else { return }
            soloWaiting = nil
            stage = .split(id)
            presenting += 1
            let first = focus ?? split.panes.first { $0.window != nil && $0.window == state.frontWindow }?.id ?? split.inOrder.first?.id
            Placer.present(split, front: first, taken: splits.windows(except: id), solo: Settings.shared.solo,
                           wanted: { DispatchQueue.main.sync { self.picks == pick } }) { [self] shown in
                presenting -= 1
                answered(pick)
                var now = splits
                for (pane, r) in shown {
                    // A layout just opened can want a window that's in another split.
                    if let other = now.all.flatMap(\.panes).first(where: { $0.window == r.window.id && $0.id != pane }) { now.leave(other.id) }
                    now.update(pane: pane) {
                        $0.window = r.window.id
                        $0.closed = nil
                        if $0.alone == nil { $0.alone = r.before }
                    }
                    placed[r.window.id] = r.after
                }
                splits = now
                let missing = split.panes.filter { shown[$0.id] == nil }.map(\.app.name)
                if !missing.isEmpty { onNotice?("No window from \(Set(missing).sorted().joined(separator: ", "))") }
                if pick == picks, !shown.isEmpty { hideAll(but: Set(shown.values.map(\.window.pid))) }
                Scanner.shared.request()
                recompose()
            }
        }
    }

    /// One pane by itself, where it was before it joined.
    private func bringOut(pane id: UUID, mark: Mark, _ mods: Modifiers) {
        guard let pane = splits.pane(id) else { return }
        if mark == .front, splitOut == nil, Settings.shared.clickAgainPutsAway, !mods.showOnly {
            putAway([pane.app.path])
            return
        }
        settle { [self] in
            guard let pane = splits.pane(id) else { return }
            stage = .pane(id)
            picks += 1
            guard let info = state.apps.first(where: { $0.path == pane.app.path }),
                  let app = NSRunningApplication(processIdentifier: info.pid), !app.isTerminated else {
                launch(pane.app, solo: Settings.shared.solo)
                return
            }
            let window = pane.window.map { w in info.windows.first { $0.id == w } ?? WindowInfo(id: w, pid: info.pid, title: "", minimized: false) }
            wantSolo(app, Modifiers())
            AX.actions.async {
                if let window {
                    if let alone = pane.alone { AX.move(window, to: alone) }
                    AX.show(window)
                } else {
                    AX.show(app: app)
                    if info.windows.isEmpty { DispatchQueue.main.async { self.reopen(pane.app) } }
                }
                DispatchQueue.main.async { Scanner.shared.request() }
            }
        }
    }

    private func putAway(split id: UUID) {
        guard let split = splits[id] else { return }
        asked = (id, false, .distantFuture)
        putAway(Set(split.panes.map(\.app.path)))
    }

    /// Hides these apps, and sees to it that they are hidden. When the app in
    /// front hides, macOS brings the next one forward, which shows it again
    /// even if it was just told to hide. So the one in front goes last, and
    /// they're watched until all have stayed hidden for a moment.
    ///
    /// macOS also won't hide the last app that's showing. With nothing else
    /// out (Solo, mostly), Finder comes forward first: that's the desktop.
    private func putAway(_ paths: Set<String>) {
        soloWaiting = nil
        picks += 1
        let pick = picks
        let apps = NSWorkspace.shared.runningApplications.filter { a in
            a.activationPolicy == .regular && a.bundleURL.map { paths.contains(Paths.canonical($0)) } == true
        }
        let start = Date()
        var quietSince: Date?
        let me = ProcessInfo.processInfo.processIdentifier
        var desktopAsked = false
        func toDesktop() {
            desktopAsked = true
            guard let finder = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").first,
                  !apps.contains(finder) else { return }
            DispatchQueue.global(qos: .userInteractive).async { AX.activate(finder) }
        }
        if !NSWorkspace.shared.runningApplications.contains(where: {
            $0.activationPolicy == .regular && !$0.isHidden && $0.processIdentifier != me && !apps.contains($0)
        }) { toDesktop() }
        func look() {
            guard pick == picks else { return }
            let now = Date()
            let out = apps.filter { !$0.isTerminated && !$0.isHidden }
            if out.isEmpty {
                if quietSince == nil { quietSince = now; Scanner.shared.request() }
            } else {
                quietSince = nil
                if !desktopAsked, now.timeIntervalSince(start) > 0.5 { toDesktop() }
                let behind = out.filter { !$0.isActive }
                // One that won't hide doesn't keep the front one out.
                (behind.isEmpty || now.timeIntervalSince(start) > 0.3 ? out : behind).forEach { $0.hide() }
            }
            if let q = quietSince, now.timeIntervalSince(q) > 0.4 { answered(pick); return }
            guard now.timeIntervalSince(start) < 2 else { answered(pick); Scanner.shared.request(); return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.04) { look() }
        }
        look()
    }

    /// Solo: everything else goes. Looked at again for a moment, since an app
    /// that was only just coming out can still show after being told to hide.
    private func hideAll(but keep: Set<pid_t>) {
        guard Settings.shared.solo else { return }
        let me = ProcessInfo.processInfo.processIdentifier
        let others = NSWorkspace.shared.runningApplications.filter {
            $0.activationPolicy == .regular && !keep.contains($0.processIdentifier) && $0.processIdentifier != me
        }
        others.filter { !$0.isHidden }.forEach { $0.hide() }
        let pick = picks
        for wait in [0.15, 0.4, 0.8] {
            DispatchQueue.main.asyncAfter(deadline: .now() + wait) { [self] in
                // You've gone to something else since: leave it be.
                guard pick == picks, let front = NSWorkspace.shared.frontmostApplication?.processIdentifier, keep.contains(front) else { return }
                let late = others.filter { !$0.isTerminated && !$0.isHidden }
                guard !late.isEmpty else { return }
                late.forEach { $0.hide() }
                Scanner.shared.request()
            }
        }
    }

    /// The split that's out, after its tiles changed. Nothing is raised or hidden.
    private func placeAgain(_ id: UUID) {
        guard let split = splits[id] else { return }
        Placer.place(split, state: state) { [self] frames in
            placed.merge(frames) { $1 }
            Scanner.shared.request()
        }
    }

    /// Panes that have left: back where they were by themselves.
    private func restore(_ panes: [Pane]) {
        let items = panes.compactMap { p -> (WindowInfo, CGRect)? in
            guard let id = p.window, let f = p.alone, let app = state.apps.first(where: { $0.path == p.app.path }) else { return nil }
            let w = app.windows.first { $0.id == id } ?? WindowInfo(id: id, pid: app.pid, title: "", minimized: false)
            return w.minimized ? nil : (w, f)
        }
        AX.actions.async {
            for (w, f) in items { AX.move(w, to: f) }
            DispatchQueue.main.async { Scanner.shared.request() }
        }
    }

    /// What a row would bring to a split: its pane if it has one already.
    private func member(_ row: Row) -> Pane? {
        if let id = pane(of: row) { return splits.pane(id) }
        switch row.kind {
        case .window(let w, let ref): return Pane(app: ref, window: w.id, title: w.title)
        case .app(let ref, _, _):
            guard ref.isApp else { return nil }
            let taken = splits.windows()
            let free = state.apps.first { $0.path == ref.path }?.windows.filter { !taken.contains($0.id) } ?? []
            let w = row.soleWindow ?? free.first { $0.id == state.frontWindow } ?? free.first { !$0.minimized } ?? free.first
            return Pane(app: ref, window: w?.id, title: w?.title)
        default: return nil
        }
    }

    /// One row dropped on another: they're a split. On a card, it joins that
    /// split beside the pane it was dropped on; within a card, the two change places.
    func join(_ dragged: Row, onto target: Row) {
        guard let new = member(dragged) else { return }
        noteInput()
        if case .split(let id, _, _) = target.kind { put(new, in: id); return }
        guard let there = member(target), there.id != new.id else { return }
        if let split = splits.holding(pane: there.id), split.panes.contains(where: { $0.id == new.id }) {
            settle { [self] in
                splits.swap(new.id, there.id)
                if splitOut == split.id { placeAgain(split.id) }
                recompose()
            }
            return
        }
        put(new, with: there)
    }

    private func put(_ new: Pane, with there: Pane) {
        settle { [self] in
            let new = splits.pane(new.id) ?? new, there = splits.pane(there.id) ?? there
            if let split = splits.holding(pane: there.id) {
                join(new, split.id, beside: there.id)
            } else {
                stage = nil
                bringOut(split: splits.make(there, new), focus: there.id)
            }
        }
    }

    private func put(_ new: Pane, in id: UUID) {
        settle { [self] in join(splits.pane(new.id) ?? new, id, beside: nil) }
    }

    private func join(_ new: Pane, _ id: UUID, beside: UUID?) {
        // Its tiles were noted just now: what comes next mustn't note them again half done.
        stage = nil
        guard splits.join(new, to: id, beside: beside, aspect: Placer.aspect()) else {
            onNotice?("A split holds \(Splits.most) windows at most")
            return
        }
        bringOut(split: id, focus: new.id)
    }

    /// ⌥-click with Solo on: it joins the window in front, or the split that's out.
    private func joinWhatsOut(_ row: Row) -> Bool {
        guard Settings.shared.solo, let new = member(row) else { return false }
        if let id = splitOut, state.frontPid.map({ splitOut(front: $0, window: state.frontWindow) }) == id {
            if splits[id]?.panes.contains(where: { $0.id == new.id }) == true { return false }
            put(new, in: id)
            return true
        }
        guard let app = state.apps.first(where: { $0.pid == state.frontPid }), !app.hidden,
              let w = app.windows.first(where: { $0.id == state.frontWindow }) ?? app.windows.first(where: { !$0.minimized }), w.id != new.window else { return false }
        let front = splits.pane(window: w.id, app: app.path) ?? Pane(app: AppRef(path: app.path, name: app.name), window: w.id, title: w.title)
        // By itself on screen: the two make a split of their own.
        let there = splits.holding(pane: front.id) == nil || splitOut != nil ? front : Pane(app: front.app, window: front.window, title: front.title, alone: front.alone)
        settle { [self] in
            var there = there
            if let now = splits.pane(front.id) { there.alone = now.alone; splits.leave(now.id) }
            stage = nil
            let new = splits.pane(new.id) ?? new
            bringOut(split: splits.make(there, new), focus: new.id)
        }
        return true
    }

    /// Out of its split and back to where it was; the others take its room.
    func takeOut(_ pane: UUID, then: @escaping () -> Void = {}) {
        guard let split = splits.holding(pane: pane) else { return }
        noteInput()
        settle { [self] in
            guard let before = splits[split.id] else { return }
            let wasOut = splitOut == split.id
            splits.leave(pane, aspect: Placer.aspect())
            if splits[split.id] != nil {
                restore(before.panes.filter { $0.id == pane })
                if wasOut { stage = nil; bringOut(split: split.id) }
            } else {
                stage = nil
                restore(before.panes)
            }
            then()
            recompose()
        }
    }

    /// The split comes apart: every window back where it was by itself.
    func ungroup(_ id: UUID) {
        noteInput()
        settle { [self] in
            guard let split = splits[id] else { return }
            if splitOut == id { stage = nil }
            splits.remove(id)
            restore(split.panes)
            recompose()
        }
    }

    /// Even tiles again, in the order they're in.
    func evenOut(_ id: UUID) {
        noteInput()
        guard let split = splits[id] else { return }
        let even = Split(panes: Tiling.even(split.panes.count, aspect: Placer.aspect()).map { Pane(app: AppRef(path: ""), box: $0) }).inOrder.map(\.box)
        for (pane, box) in zip(split.inOrder, even) { splits.update(pane: pane.id) { $0.box = box } }
        if splitOut == id { placeAgain(id) }
        recompose()
    }

    func rename(split id: UUID, to name: String) {
        splits.update(id) { $0.name = name }
        if DockList.find(id, in: entries) != nil { rename(id, to: name) }
        recompose()
    }

    // MARK: Solo

    /// The app a Solo pick is waiting on to come forward.
    private var soloWaiting: (pid: pid_t, at: Date)?

    /// Solo: once the picked app is in front, every other app is hidden.
    /// Nothing is hidden before that, so the desktop never shows empty, and
    /// it's tied to the app really arriving, not to a guess at how long that takes.
    private func wantSolo(_ app: NSRunningApplication, _ mods: Modifiers) {
        guard Settings.shared.solo, !mods.option else { soloWaiting = nil; return }
        soloWaiting = (app.processIdentifier, Date())
        soloIfFront(app)
    }

    /// The scanner calls this whenever an app comes forward.
    func appActivated(_ app: NSRunningApplication) {
        let pid = app.processIdentifier
        if recent.first != pid {
            recent.removeAll { $0 == pid }
            recent.insert(pid, at: 0)
        }
        // You went elsewhere by other means: what's read counts again.
        if let a = asked, a.until != .distantFuture, let path = app.bundleURL.map(Paths.canonical),
           splits[a.split]?.panes.contains(where: { $0.app.path == path }) != a.out { asked = nil }
        soloIfFront(app)
    }

    private func soloIfFront(_ app: NSRunningApplication) {
        guard let waiting = soloWaiting, waiting.pid == app.processIdentifier else { return }
        guard Date().timeIntervalSince(waiting.at) < 10 else { soloWaiting = nil; return }
        guard app.isActive, NSEvent.pressedMouseButtons == 0 else { return }
        soloWaiting = nil
        hideAll(but: [app.processIdentifier])
        Scanner.shared.request()
    }

    // MARK: Show desktop

    /// Apps hidden by Show desktop, and the one that was in front.
    private var desktopCleared: [pid_t] = [] { didSet { if desktopCleared.isEmpty != oldValue.isEmpty { recompose() } } }
    private var desktopFront: pid_t?
    private var desktopSeenHidden: Set<pid_t> = []

    private func toggleDesktop() {
        soloWaiting = nil
        if desktopCleared.isEmpty {
            let me = ProcessInfo.processInfo.processIdentifier
            let apps = NSWorkspace.shared.runningApplications.filter {
                $0.activationPolicy == .regular && $0.processIdentifier != me && !$0.isHidden
            }
            desktopFront = NSWorkspace.shared.frontmostApplication?.processIdentifier
            apps.forEach { $0.hide() }
            desktopSeenHidden = []
            desktopCleared = apps.map(\.processIdentifier)
        } else {
            let pids = desktopCleared
            let front = desktopFront
            desktopCleared = []
            for pid in pids where pid != front { NSRunningApplication(processIdentifier: pid)?.unhide() }
            if let front, let app = NSRunningApplication(processIdentifier: front) {
                AX.actions.async { AX.activate(app) }
            }
        }
        Scanner.shared.request()
    }

    // MARK: Window and app buttons

    func minimize(_ w: WindowInfo) {
        noteInput()
        AX.actions.async {
            AX.setMinimized(w, true)
            DispatchQueue.main.async { Scanner.shared.request() }
        }
    }

    func close(_ w: WindowInfo) {
        noteInput()
        RedButton.shared.willClose(w.id, of: w.pid) // closing here is pressing it
        AX.actions.async {
            AX.close(w)
            DispatchQueue.main.async { Scanner.shared.request() }
        }
    }

    func hide(pid: pid_t) { noteInput(); NSRunningApplication(processIdentifier: pid)?.hide() }
    func quit(pid: pid_t) { noteInput(); NSRunningApplication(processIdentifier: pid)?.terminate() }
    func forceQuit(pid: pid_t) { noteInput(); NSRunningApplication(processIdentifier: pid)?.forceTerminate() }

    // MARK: Editing the list

    func isPinned(_ path: String) -> Bool { DockList.contains(entries, path: path) }

    func pin(_ ref: AppRef, at target: DropTarget = .end) {
        guard !isPinned(ref.path) else { return }
        setEntries(DockList.inserting(.app(ref), at: target, in: entries))
    }

    func remove(_ id: UUID) {
        // Removing a folder keeps its apps, where the folder was.
        if let e = DockList.find(id, in: entries), e.isFolder, let i = entries.firstIndex(where: { $0.id == id }) {
            var list = entries
            list.replaceSubrange(i...i, with: e.children)
            setEntries(list)
        } else {
            setEntries(DockList.removing(id, from: entries))
        }
    }

    func move(_ id: UUID, to target: DropTarget) { setEntries(DockList.moving(id, to: target, in: entries)) }

    func addFolder(named name: String, after id: UUID? = nil) {
        setEntries(DockList.inserting(.folder(name), at: id.map { .after(topLevel($0)) } ?? .end, in: entries))
    }

    func addDivider(after id: UUID? = nil) {
        setEntries(DockList.inserting(.divider(), at: id.map { .after(topLevel($0)) } ?? .end, in: entries))
    }

    func rename(_ id: UUID, to name: String) {
        setEntries(DockList.updating(id, in: entries) { $0.folderName = name })
    }

    func moveOutOfFolder(_ id: UUID) {
        guard let folder = DockList.parent(of: id, in: entries) else { return }
        move(id, to: .after(folder))
    }

    private func topLevel(_ id: UUID) -> UUID { DockList.parent(of: id, in: entries) ?? id }

    /// Files dropped on an app's row open in that app, as on the macOS Dock.
    func open(_ paths: [String], with ref: AppRef) {
        noteInput()
        let config = NSWorkspace.OpenConfiguration()
        config.activates = true
        NSWorkspace.shared.open(paths.map { URL(fileURLWithPath: $0) }, withApplicationAt: URL(fileURLWithPath: ref.path),
                                configuration: config) { [weak self] _, error in
            DispatchQueue.main.async {
                if let error { self?.onNotice?("\(ref.name) couldn't open that: \(error.localizedDescription)") }
                Scanner.shared.request()
            }
        }
    }

    /// Files dropped on the Trash row go to the Trash (Put Back still works).
    func trash(_ paths: [String]) {
        noteInput()
        NSWorkspace.shared.recycle(paths.map { URL(fileURLWithPath: $0) }) { [weak self] _, error in
            DispatchQueue.main.async {
                if let error { self?.onNotice?("Couldn't move that to the Trash: \(error.localizedDescription)") }
            }
        }
    }

    /// Apps, folders and files dropped from Finder (or chosen from the menu).
    func add(paths: [String], at target: DropTarget) {
        var list = entries
        var target = target
        for path in paths.map(Paths.canonical) where !DockList.contains(list, path: path) {
            let entry = Entry.app(AppRef(path: path, name: AppIndex.displayName(path)))
            list = DockList.inserting(entry, at: target, in: list)
            target = .after(entry.id)
        }
        setEntries(list)
    }
}

/// The apps installed on this Mac, for search.
final class AppIndex {
    static let shared = AppIndex()

    private(set) var apps: [AppRef] = []
    private var scanned = Date.distantPast
    private var scanning = false

    static func displayName(_ path: String) -> String {
        let name = FileManager.default.displayName(atPath: path)
        return name.hasSuffix(".app") ? String(name.dropLast(4)) : name
    }

    /// Looks again if the list is more than a minute old.
    func refresh() {
        guard !scanning, Date().timeIntervalSince(scanned) > 60 else { return }
        scanning = true
        DispatchQueue.global(qos: .utility).async {
            let fm = FileManager.default
            let roots = ["/Applications", "/System/Applications", "/System/Applications/Utilities", "/Applications/Utilities",
                         NSHomeDirectory() + "/Applications", "/System/Library/CoreServices/Applications"]
            var found: [AppRef] = [AppRef(path: "/System/Library/CoreServices/Finder.app", name: "Finder")]
            var seen: Set<String> = [found[0].path]
            func look(_ dir: String, depth: Int) {
                for item in (try? fm.contentsOfDirectory(atPath: dir)) ?? [] where !item.hasPrefix(".") {
                    if item.hasSuffix(".app") {
                        let path = Paths.canonical(dir + "/" + item)
                        if seen.insert(path).inserted { found.append(AppRef(path: path, name: Self.displayName(path))) }
                    } else if depth < 1 {
                        let path = dir + "/" + item
                        var isDir: ObjCBool = false
                        if fm.fileExists(atPath: path, isDirectory: &isDir), isDir.boolValue { look(path, depth: depth + 1) }
                    }
                }
            }
            roots.forEach { look($0, depth: 0) }
            DispatchQueue.main.async {
                self.apps = found
                self.scanned = Date()
                self.scanning = false
                Store.shared.recompose()
            }
        }
    }
}
