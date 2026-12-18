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
        together = Together(UserDefaults.standard.array(forKey: "v2.together") as? [[String]] ?? [])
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
        if let front = new.frontPid {
            trail.note(Trail.Stop(pid: front, window: new.frontWindow), at: ProcessInfo.processInfo.systemUptime)
            if recent.first != front {
                recent.removeAll { $0 == front }
                recent.insert(front, at: 0)
            }
        }
        arrangePairIfOut()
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
                                     sets: Settings.shared.solo ? together.sets : [],
                                     solo: Settings.shared.solo, order: order)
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
        case .app, .window: desktopCleared = [] // picking something ends "Bring windows back"
        default: break
        }
        switch row.kind {
        case .app(let ref, let pid, _):
            pickApp(ref, pid: pid, sole: row.soleWindow, mark: row.mark, mods)
        case .window(let w, let ref):
            pickWindow(w, app: ref, isFront: row.mark == .front, mods)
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
            if Settings.shared.solo, !mods.option, bringBack(layout: id) { break }
            openLayout(id, solo: Settings.shared.solo && !mods.option)
        case .divider, .header:
            break
        }
    }

    private func pickApp(_ ref: AppRef, pid: pid_t?, sole: WindowInfo?, mark: Mark, _ mods: Modifiers) {
        guard let pid, let app = NSRunningApplication(processIdentifier: pid), !app.isTerminated else {
            if mods.option, ref.isApp { bringTogether(ref.path) }
            launch(ref, solo: Settings.shared.solo && !mods.option)
            return
        }
        if mods.command {
            newWindow(ref, app: app)
            return
        }
        // Already in front: with "Click again puts it away", it goes.
        if mark == .front, Settings.shared.clickAgainPutsAway, !mods.option, !mods.showOnly {
            app.hide() // put away by you: it leaves its set (see appHidden)
            Scanner.shared.request()
            return
        }
        if mods.option { bringTogether(ref.path) }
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
        if mods.option { bringTogether(ref.path) }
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

    /// Under Solo, Back goes to what was out before, not to another app of the set that's out now.
    /// Worked out before the trail is asked, since it's asked while it changes.
    private func outWithCurrent() -> (Trail.Stop) -> Bool {
        guard Settings.shared.solo, let now = trail.current,
              let a = state.apps.first(where: { $0.pid == now.pid })?.path else { return { _ in false } }
        let with = Set(together.companions(of: a))
        let pids = Set(state.apps.filter { with.contains($0.path) }.map(\.pid))
        return { pids.contains($0.pid) }
    }

    /// "Obsidian — Notes": where Back would go. Empty when there's nowhere yet.
    private var backTitle: String {
        guard let stop = trail.target(skipping: outWithCurrent()), let app = state.apps.first(where: { $0.pid == stop.pid }) else { return "" }
        if app.windows.count > 1, let w = app.windows.first(where: { $0.id == stop.window }) { return "\(app.name) — \(w.title)" }
        return app.name
    }

    /// ⌥` or the Back row: to the window you were in before. Again flips back.
    func goBack() {
        let skip = outWithCurrent()
        guard Settings.shared.back, let stop = trail.back(at: ProcessInfo.processInfo.systemUptime, skipping: skip),
              let app = NSRunningApplication(processIdentifier: stop.pid) else { return }
        noteInput()
        wantSolo(app, Modifiers())
        AX.actions.async {
            if let id = stop.window, AX.trusted {
                AX.show(WindowInfo(id: id, pid: stop.pid, title: "", minimized: false))
            } else {
                AX.show(app: app)
            }
            DispatchQueue.main.async { Scanner.shared.request() }
        }
        recompose()
    }

    // MARK: The switcher

    /// Starts the switcher on the app you were in before (or the last one,
    /// going backward). False if there's nothing to switch between.
    func beginSwitch(backward: Bool) -> Bool {
        let list = Compose.switcher(state: state, recent: recent, showWindows: Settings.shared.showWindows,
                                    sets: Settings.shared.solo ? together.sets : [])
        guard let start = Compose.switchStart(list, backward: backward) else { return false }
        switcher = list
        selection = start
        onChange?()
        return true
    }

    /// Tab: to the next app's row, wherever the selection is among its windows.
    func stepApp(_ step: Int) {
        guard let list = switcher else { return }
        let apps = list.indices.filter { if case .app = list[$0].kind { return true } else { return false } }
        guard !apps.isEmpty else { return }
        let at = apps.lastIndex { $0 <= (selection ?? 0) } ?? 0
        selection = apps[(at + step + apps.count) % apps.count]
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

    func tile(_ window: WindowInfo, _ box: CGRect) {
        noteInput()
        Placer.tile([(window, box)], room: windowsToMakeRoom(for: window)) { Scanner.shared.request() }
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
    func reorder(_ path: String, beside other: String, after: Bool) {
        guard path != other else { return }
        var seen = Set<String>()
        var list = rows.compactMap { row -> String? in
            if case .app(let ref, _, _) = row.kind, row.mark != .none { return ref.path } else { return nil }
        }.filter { seen.insert($0).inserted && $0 != path }
        guard let i = list.firstIndex(of: other) else { return }
        list.insert(path, at: after ? i + 1 : i)
        order = list + order.filter { !seen.contains($0) && $0 != path }
        noteInput()
        recompose()
    }

    /// Two apps that have just become a set, to be put side by side once both are out.
    private var pair: (left: String, right: String, front: String, until: Date)?

    private func wantSideBySide(_ joined: String, with other: String, front: String) {
        guard Settings.shared.arrangeSets, together.companions(of: joined) == [other] else { return }
        pair = (other, joined, front, Date().addingTimeInterval(15))
    }

    private func arrangePairIfOut() {
        guard let p = pair else { return }
        guard Date() < p.until, together.companions(of: p.right) == [p.left] else { pair = nil; return }
        func window(_ path: String) -> WindowInfo? {
            guard let app = state.apps.first(where: { $0.path == path }), !app.hidden else { return nil }
            return app.windows.first { $0.id == state.frontWindow && !$0.minimized } ?? app.windows.sorted { $0.id < $1.id }.first { !$0.minimized }
        }
        guard let l = window(p.left), let r = window(p.right) else { return }
        pair = nil
        let placed = [(l, Arrange.left), (r, Arrange.right)]
        Placer.tile(p.front == p.right ? placed.reversed() : placed) { Scanner.shared.request() }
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

    func sideBySide(left: WindowInfo, right: WindowInfo) {
        noteInput()
        if Settings.shared.solo, let a = state.apps.first(where: { $0.pid == left.pid })?.path,
           let b = state.apps.first(where: { $0.pid == right.pid })?.path {
            together.join(b, with: a)
            stage = a
        }
        Placer.tile([(right, Arrange.right), (left, Arrange.left)]) { Scanner.shared.request() }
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

    /// Under Solo a layout is a set with a name. While its apps are running
    /// and still a set, picking it brings them back as you left them; nothing
    /// is moved. False when it has to be opened as saved instead.
    private func bringBack(layout id: UUID) -> Bool {
        guard let layout = DockList.find(id, in: entries)?.layout, let first = layout.slots.first?.app.path else { return false }
        let paths = Set(layout.slots.map(\.app.path))
        // Running is all that can be asked: a hidden app's windows aren't listed.
        let apps = paths.compactMap { p in state.apps.first { $0.path == p } }
        guard apps.count == paths.count, paths.subtracting([first]).isSubset(of: together.companions(of: first)),
              let lead = apps.first(where: { $0.path == first }), let app = NSRunningApplication(processIdentifier: lead.pid) else { return false }
        wantSolo(app, Modifiers())
        AX.actions.async {
            AX.show(app: app)
            DispatchQueue.main.async { Scanner.shared.request() }
        }
        return true
    }

    /// The layout's windows back where they were saved, whatever has moved since.
    func arrange(layout id: UUID) { noteInput(); openLayout(id, solo: Settings.shared.solo) }

    /// Keeps a set in the dock as a row with a name: its windows as they are now.
    func keepSet(of path: String, named name: String) {
        let paths = Set(together.companions(of: path) + [path])
        Placer.capture(state, only: paths) { [self] layout in
            guard !layout.slots.isEmpty else { onNotice?("None of the set's windows are out to keep"); return }
            setEntries(DockList.inserting(.layout(name, layout), at: .end, in: entries))
        }
    }

    /// An app dropped on another app's row: the two come out together from now on.
    func makeSet(_ ref: AppRef, with row: Row) {
        guard Settings.shared.solo, case .app(let target, _, _) = row.kind, target.path != ref.path else { return }
        noteInput()
        together.join(ref.path, with: target.path)
        putBeside(ref.path, target.path)
        wantSideBySide(ref.path, with: target.path, front: target.path)
        stage = target.path
        onNotice?("\(ref.name) and \(target.name) come out together")
        pick(row, Modifiers(showOnly: true))
    }

    private func openLayout(_ id: UUID, solo: Bool) {
        guard let layout = DockList.find(id, in: entries)?.layout else { return }
        soloWaiting = nil
        if solo, let first = layout.slots.first?.app.path {
            // A layout's apps are out together from here on.
            for slot in layout.slots.dropFirst() { together.join(slot.app.path, with: first) }
            stage = first
        }
        let me = ProcessInfo.processInfo.processIdentifier
        if solo {
            // The layout hides the rest itself; those aren't you putting them away.
            for app in NSWorkspace.shared.runningApplications where app.activationPolicy == .regular && app.processIdentifier != me && !app.isHidden {
                hiddenByDock.insert(app.processIdentifier)
            }
        }
        Placer.open(layout, solo: solo) { [self] missing in
            if !missing.isEmpty { onNotice?("No window from \(missing.joined(separator: ", "))") }
            Scanner.shared.request()
        }
    }

    // MARK: Solo

    /// The app a Solo pick is waiting on to come forward.
    private var soloWaiting: (pid: pid_t, at: Date)?

    /// Apps that come out together (see `Together`). Kept between runs.
    private(set) var together = Together() {
        didSet {
            guard together != oldValue else { return }
            UserDefaults.standard.set(together.sets, forKey: "v2.together")
            recompose()
        }
    }
    /// The app last brought out by a pick: what ⌥-click adds to.
    private var stage: String?
    /// Apps the dock itself is hiding, so their hiding isn't taken for yours.
    private var hiddenByDock: Set<pid_t> = []

    private func path(of app: NSRunningApplication) -> String? {
        state.apps.first { $0.pid == app.processIdentifier }?.path ?? app.bundleURL.map { Paths.canonical($0) }
    }

    /// ⌥-click with Solo on: the app joins what's out, and comes back with it.
    private func bringTogether(_ path: String) {
        guard Settings.shared.solo else { return }
        func out(_ app: RunningApp) -> Bool { !app.hidden && app.windows.contains { !$0.minimized } }
        // What you're looking at; with nothing in front (the desktop), what was last picked.
        let anchor = state.apps.first { $0.pid == state.frontPid && $0.path != path && out($0) } ?? state.apps.first { $0.path == stage && out($0) }
        guard let anchor, anchor.path != path else { return }
        together.join(path, with: anchor.path)
        putBeside(path, anchor.path)
        wantSideBySide(path, with: anchor.path, front: path)
        stage = anchor.path
    }

    /// An app that joins a set moves to sit under its set in your list, when
    /// both are kept in the same place (the list itself, or one folder).
    private func putBeside(_ path: String, _ other: String) {
        guard let a = DockList.entry(forPath: path, in: entries), let b = DockList.entry(forPath: other, in: entries),
              DockList.parent(of: a, in: entries) == DockList.parent(of: b, in: entries) else { return }
        let siblings = DockList.parent(of: b, in: entries).flatMap { DockList.find($0, in: entries)?.children } ?? entries
        let mates = Set(together.companions(of: path))
        // After the last of the set's apps that follow `other` directly.
        guard var i = siblings.firstIndex(where: { $0.id == b }) else { return }
        while i + 1 < siblings.count, let p = siblings[i + 1].app?.path, mates.contains(p) { i += 1 }
        guard siblings[i].id != a else { return }
        setEntries(DockList.moving(a, to: .after(siblings[i].id), in: entries))
    }

    /// An app was hidden. By the dock, that's Solo at work; by you (⌘H, or
    /// a click on the app in front), it's put away and leaves its set.
    func appHidden(_ app: NSRunningApplication) {
        if hiddenByDock.remove(app.processIdentifier) != nil { return }
        if let path = path(of: app) { together.leave(path) }
    }

    /// Just this app, and no longer with the ones it came out with.
    func showAlone(_ row: Row) {
        guard case .app(let ref, _, _) = row.kind else { return }
        together.leave(ref.path)
        pick(row, Modifiers(showOnly: true))
    }

    func leaveSet(_ path: String) { together.leave(path) }

    func companions(of path: String) -> [String] { Settings.shared.solo ? together.companions(of: path) : [] }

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
        hiddenByDock.remove(pid)
        soloIfFront(app)
    }

    private func soloIfFront(_ app: NSRunningApplication) {
        guard let waiting = soloWaiting, waiting.pid == app.processIdentifier else { return }
        guard Date().timeIntervalSince(waiting.at) < 10 else { soloWaiting = nil; return }
        guard app.isActive, NSEvent.pressedMouseButtons == 0 else { return }
        soloWaiting = nil
        let me = ProcessInfo.processInfo.processIdentifier
        let picked = path(of: app)
        let with = Set(picked.map { together.companions(of: $0) } ?? [])
        stage = picked
        for other in NSWorkspace.shared.runningApplications
        where other.activationPolicy == .regular && other.processIdentifier != app.processIdentifier
            && other.processIdentifier != me {
            if let p = path(of: other), with.contains(p) {
                // Its set comes out with it, each window where it was left.
                if other.isHidden { other.unhide() }
            } else if !other.isHidden {
                hiddenByDock.insert(other.processIdentifier)
                other.hide()
            }
        }
        if Settings.shared.startSets {
            // The set's apps that aren't running are started behind the pick.
            let running = Set(NSWorkspace.shared.runningApplications.compactMap { path(of: $0) })
            for p in with where !running.contains(p) && FileManager.default.fileExists(atPath: p) {
                let config = NSWorkspace.OpenConfiguration()
                config.activates = false
                NSWorkspace.shared.openApplication(at: URL(fileURLWithPath: p), configuration: config) { _, _ in
                    DispatchQueue.main.async { Scanner.shared.request() }
                }
            }
        }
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
            apps.forEach { hiddenByDock.insert($0.processIdentifier); $0.hide() }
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
