import AppKit
import Combine

/// Symlink-resolved path, used to compare apps (running vs pinned vs installed).
func pathKey(_ path: String) -> String { (path as NSString).resolvingSymlinksInPath }

struct AppRef: Codable, Hashable {
    var path: String
    var name: String

    var url: URL { URL(fileURLWithPath: path) }
    var key: String { pathKey(path) }

    init(path: String, name: String) {
        self.path = path
        self.name = name
    }

    init?(existingAt path: String) {
        guard FileManager.default.fileExists(atPath: path) else { return nil }
        self.init(path: path, name: AppRef.displayName(path))
    }

    static func displayName(_ path: String) -> String {
        let n = FileManager.default.displayName(atPath: path)
        return n.hasSuffix(".app") ? String(n.dropLast(4)) : n
    }
}

/// A dock entry is an app, a folder of apps (one level deep), a divider, or
/// a saved layout. Folders, dividers and layouts only live at the top level.
struct DockEntry: Codable, Identifiable, Hashable {
    var id: UUID = UUID()
    var app: AppRef? = nil
    /// A folder's name, or a divider's optional label.
    var folderName: String? = nil
    var children: [DockEntry] = []
    var isOpen: Bool = true
    var isDivider: Bool = false
    /// A saved layout; its name is in `folderName`.
    var layout: SavedLayout? = nil

    var isFolder: Bool { app == nil && !isDivider && layout == nil }
    /// Folders and dividers: can't go inside a folder.
    var isTopLevelOnly: Bool { app == nil }
    var title: String { app?.name ?? folderName ?? "" }

    static func forApp(_ r: AppRef) -> DockEntry { DockEntry(app: r) }
    static func newFolder(_ name: String, _ kids: [DockEntry] = []) -> DockEntry {
        DockEntry(folderName: name, children: kids)
    }
    static func newDivider() -> DockEntry { DockEntry(isDivider: true) }

    enum CodingKeys: String, CodingKey { case id, app, folderName, children, isOpen, isDivider, layout }
}

extension DockEntry {
    /// Missing keys get defaults, so dock files saved by older builds still load.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        app = try c.decodeIfPresent(AppRef.self, forKey: .app)
        folderName = try c.decodeIfPresent(String.self, forKey: .folderName)
        children = try c.decodeIfPresent([DockEntry].self, forKey: .children) ?? []
        isOpen = try c.decodeIfPresent(Bool.self, forKey: .isOpen) ?? true
        isDivider = try c.decodeIfPresent(Bool.self, forKey: .isDivider) ?? false
        layout = try c.decodeIfPresent(SavedLayout.self, forKey: .layout)
    }
}

enum DropSpot: Equatable {
    case before(UUID)
    case after(UUID)
    case into(UUID)
    case end
    /// Dropped on the Open section: remove from the dock.
    case unpin
}

enum DragPayload: Equatable {
    case entry(UUID)
    case app(AppRef)
}

/// What a letter key opens: an app (by path key) or a folder (opens or closes it).
enum HintTarget: Hashable {
    case app(String)
    case folder(UUID)
    case layout(UUID)
}

/// Rows report their frames under these keys, so a drag can work out where it is.
enum RowKey: Hashable {
    case row(UUID)
    case emptyFolder(UUID)
    /// The whole Open section, from its heading to the bottom of the list.
    case openSection
}

@MainActor
final class DockStore: ObservableObject {
    /// The pinned list in use: the current Space's, or the shared one.
    @Published var entries: [DockEntry] = [] { didSet { if !switchingLayout { save() } } }
    @Published private(set) var running: [String: NSRunningApplication] = [:]
    @Published private(set) var frontKey: String?
    @Published private(set) var installed: [AppRef] = []
    var mode: DockMode {
        switch Preferences.shared.docked {
        case .full: .full
        case .icons: .peek
        case .off: Preferences.shared.visibility
        }
    }
    @Published var expanded = false {
        didSet {
            guard expanded != oldValue else { return }
            // Check everything fresh on open: which Space this is (and its
            // pinned list), its windows, and Mission Control's desktops.
            if expanded { reloadLayout() }
            keepCurrent()
        }
    }
    private var liveRefresh: Timer?

    /// Windows move, open, and close without telling anyone, so keep checking
    /// while any of the dock is on screen: open, or its icon column in icons
    /// mode (BEHAVIOUR.md 1f). Cheap: no app is asked.
    private func keepCurrent() {
        let showing = expanded || Preferences.shared.docked == .icons
        // A snapshot kept ready for smooth motion (rule 23) while the dock is open.
        Cover.shared.keepFresh(expanded)
        if showing, liveRefresh == nil {
            liveRefresh = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.reloadLayout()
                    if !self.rowsHeld { self.landWaiting() }
                    self.leftDock()
                }
            }
        } else if !showing {
            liveRefresh?.invalidate()
            liveRefresh = nil
        }
    }
    /// Whether the card is drawn. Follows `expanded`, except that on the way
    /// closed the panel keeps it until the window has faded out.
    @Published var cardShown = false {
        // The dock has closed: folders may close with it (20g).
        didSet { if oldValue && !cardShown { leftDock() } }
    }
    /// Measured height of the dock list, used to size the dock in "fit" mode.
    @Published var contentHeight: CGFloat = 0
    /// Set by the panel: true when every row fits on screen, so the list
    /// doesn't need to scroll.
    @Published var contentFits = true
    @Published var query = "" { didSet { selection = 0 } }
    @Published var selection = 0
    @Published var renamingID: UUID?
    @Published var dropSpot: DropSpot? { didSet { if dropSpot != oldValue { springCheck() } } }
    @Published var searchFocusRequest = 0

    @Published private(set) var dragPayload: DragPayload?
    @Published private(set) var dragPoint: CGPoint = .zero
    @Published private(set) var dragTitle = ""
    var isDragging: Bool { dragPayload != nil || windowDragging }

    /// Where each group sits among the pinned entries (groups are dock items).
    @Published private(set) var groupPlacement = GroupPlacement()
    /// Groups drawn as their heading only. Layouts keep this in their entry.
    @Published private(set) var collapsedGroups: Set<String> = []
    /// Whether the shelf of layouts that aren't out is open.
    @Published var layoutShelfOpen = UserDefaults.standard.bool(forKey: "layoutShelfOpen") {
        didSet { UserDefaults.standard.set(layoutShelfOpen, forKey: "layoutShelfOpen") }
    }

    /// The list in order: pinned entries and groups, each where it was put.
    var dockItems: [DockItemRef] {
        groupPlacement.items(entries: entries, groups: looseGroups.map(\.id))
    }

    /// Layouts that aren't out: kept on a shelf instead of the list.
    var inactiveLayouts: [DockEntry] {
        layoutEntries.filter { layoutCards[$0.id] == nil && renamingID != $0.id }
    }

    func isCollapsed(group key: String) -> Bool { collapsedGroups.contains(key) }

    func toggleCollapsed(group key: String) {
        if !collapsedGroups.insert(key).inserted { collapsedGroups.remove(key) }
    }

    /// An open layout's card shows its heading only, or all its windows.
    func toggleCollapsed(layout id: UUID) {
        guard let i = entries.firstIndex(where: { $0.id == id && $0.layout != nil }) else { return }
        entries[i].isOpen.toggle()
    }

    private func groupKey(forRow id: UUID) -> String? {
        looseGroups.map(\.id).first { GroupPlacement.id($0) == id }
    }

    /// True while a pinned app (not a folder) is being dragged, so it can be unpinned.
    var isDraggingPinnedApp: Bool {
        guard case .entry(let id) = dragPayload else { return false }
        return allEntries.contains { $0.id == id && $0.app != nil }
    }

    private var allEntries: [DockEntry] { entries.flatMap { [$0] + $0.children } }

    /// How tall the dock wants to be when sized to fit: search bar plus every row.
    /// Uses the measured list once there is one, an estimate before that.
    var fitHeight: CGFloat {
        // The switcher's list is known before it's drawn: one row per open app,
        // 1pt apart, 6pt below. So it opens at its final size, without waiting
        // to be measured.
        if let apps = switcherApps {
            let n = CGFloat(apps.count)
            let w = CGFloat(switcherWindowCounts.reduce(0, +))
            let row = Preferences.shared.textSize.row
            return DockView.headerHeight + n * row + w * (row - 6) + max(n + w - 1, 0) + 6
                + DockView.switcherLegendHeight
        }
        let chrome = DockView.headerHeight + DockView.footerHeight
        if contentHeight > 0 { return chrome + contentHeight }
        return chrome + CGFloat(allEntries.count + openNotInDock.count + 2) * 25 + 30
    }
    /// Dock row frames in the list's coordinate space, updated by the view.
    var rowFrames: [RowKey: CGRect] = [:]
    /// Set by the panel controller: makes the panel key so text fields can take typing.
    var requestKey: (() -> Void)?

    // MARK: Pinned lists per Space

    /// Every pinned list: one per Space (keyed as in `Spaces`), plus "shared",
    /// used when Separate pinned apps for each Space is off. Saved together
    /// in dock-spaces.json.
    private var layouts: [String: [DockEntry]] = [:]
    /// Which list `entries` is.
    @Published private(set) var layoutKey = "shared"
    private var switchingLayout = false
    private let layoutsURL: URL
    private var bag = Set<AnyCancellable>()

    init() {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("VerticalDock", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        layoutsURL = dir.appendingPathComponent("dock-spaces.json")
        expanded = Preferences.shared.visibility == .full
        startTrail()
        readMemory()
        offerLastSession()
        Preferences.shared.$docked.dropFirst().receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.keepCurrent() }
            .store(in: &bag)
        keepCurrent()

        if let data = try? Data(contentsOf: layoutsURL),
           let saved = try? JSONDecoder().decode([String: [DockEntry]].self, from: data) {
            layouts = saved
            if !UserDefaults.standard.bool(forKey: "spacesCopiesRemoved") {
                layouts = DockLayout.removingUntouchedCopies(layouts)
                UserDefaults.standard.set(true, forKey: "spacesCopiesRemoved")
                writeLayouts()
            }
        } else {
            // First run with Spaces: the dock you had (dock.json, kept as it
            // was) becomes the shared list and Desktop 1's. Others start empty.
            let old = (try? Data(contentsOf: dir.appendingPathComponent("dock.json")))
                .flatMap { try? JSONDecoder().decode([DockEntry].self, from: $0) } ?? Self.defaults()
            layouts = DockLayout.seedLayouts(from: old)
            UserDefaults.standard.set(true, forKey: "spacesCopiesRemoved")
            writeLayouts()
        }
        layoutKey = currentLayoutKey()
        entries = layouts[layoutKey] ?? []
        refreshSpaces()

        observeWorkspace()
        refreshRunning()
        setUpSnapGroups()
        scanInstalled()
        Preferences.shared.$pinnedPerSpace.removeDuplicates().dropFirst().receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.reloadLayout() }
            .store(in: &bag)
        Preferences.shared.$windowTitles.combineLatest(Preferences.shared.$accessibilityAllowed)
            .dropFirst().receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.refreshWindows() }
            .store(in: &bag)
    }

    private func currentLayoutKey() -> String {
        guard Preferences.shared.pinnedPerSpace, let key = Spaces.currentKey() else { return "shared" }
        return key
    }

    /// Shows the pinned list for the Space in front. A Space never seen
    /// before gets an empty list.
    /// Desktops in Mission Control order, and the one in front, for the
    /// Spaces row. Empty when macOS won't say.
    @Published private(set) var desktops: [String] = []
    @Published private(set) var currentDesktop: String?

    private func refreshSpaces() {
        let keys = Spaces.desktopKeys()
        if keys != desktops { desktops = keys }
        let current = Spaces.currentKey()
        if current != currentDesktop { currentDesktop = current }
    }

    func reloadLayout() {
        refreshOnSpace()
        refreshSpaces()
        let key = currentLayoutKey()
        guard key != layoutKey else { return }
        cancelDrag()
        renamingID = nil
        query = ""
        layoutKey = key
        switchingLayout = true
        entries = layouts[key] ?? []
        switchingLayout = false
    }

    static func defaults() -> [DockEntry] {
        let main = [
            "/System/Library/CoreServices/Finder.app",
            "/Applications/Safari.app",
            "/Applications/Firefox.app",
            "/System/Applications/Mail.app",
            "/System/Applications/Notes.app",
            "/System/Applications/Music.app",
            "/System/Applications/Utilities/Terminal.app",
        ].compactMap(AppRef.init(existingAt:)).map(DockEntry.forApp)
        let utils = [
            "/System/Applications/System Settings.app",
            "/System/Applications/Utilities/Activity Monitor.app",
        ].compactMap(AppRef.init(existingAt:)).map(DockEntry.forApp)
        return utils.isEmpty ? main : main + [.newFolder("Utilities", utils)]
    }

    private func save() {
        layouts[layoutKey] = entries
        writeLayouts()
    }

    private func writeLayouts() {
        guard let data = try? JSONEncoder().encode(layouts) else { return }
        try? data.write(to: layoutsURL, options: .atomic)
    }

    // MARK: Apps on this Space

    /// Apps with a window on the Space in front. Updated when the Space,
    /// the app in front, or the running apps change, and when the dock opens.
    @Published private(set) var onSpacePIDs: Set<pid_t> = []
    /// The window in front of all others (rule 9b).
    @Published private(set) var frontWindow: CGWindowID?

    /// Put away: minimized, or its app hidden (rule 9).
    func isAway(_ w: WindowItem) -> Bool {
        w.minimized || NSRunningApplication(processIdentifier: w.pid)?.isHidden == true
    }

    func refreshOnSpace() {
        let pids = Spaces.pidsWithWindowsOnScreen()
        if pids != onSpacePIDs { onSpacePIDs = pids }
        // 9b: the window in front, for its dot.
        let own = ProcessInfo.processInfo.processIdentifier
        let front = Spaces.realWindows(Spaces.screenWindows()).first { $0.pid != own && $0.alpha > 0.01 }?.id
        if front != frontWindow { frontWindow = front }
        refreshWindows()
    }

    // MARK: Window titles

    /// Windows of running apps that have two or more on this Space. Empty
    /// unless Show window titles is on and macOS allows Accessibility.
    @Published private(set) var windowsByApp: [String: [WindowItem]] = [:]
    /// Every app's windows on this Space as read, before cards take theirs.
    private var allWindows: [String: [WindowItem]] = [:]
    /// Apps whose only sign on this Space may be a minimized window (they
    /// still belong in Open). Needs window titles on, like `windowsByApp`.
    @Published private(set) var minimizedPIDs: Set<pid_t> = []
    /// Apps whose windows on this Space are all minimized: their row is greyed out.
    @Published private(set) var allMinimizedKeys: Set<String> = []
    /// Apps with exactly one window on this Space, and that window.
    @Published private(set) var soleWindow: [String: WindowItem] = [:]
    private var windowsGeneration = 0
    /// Each app's windows in the order they first appeared (in memory only).
    private var windowOrder: [String: [CGWindowID]] = [:]
    /// Set by AppDelegate: opens Settings (the Desktop row uses it when
    /// switching Spaces isn't turned on yet).
    var openSettings: (() -> Void)?

    func refreshWindows() {
        guard Preferences.shared.windowTitles, Windows.isAllowed else {
            allWindows = [:]
            applyMemory()
            if !minimizedPIDs.isEmpty { minimizedPIDs = [] }
            showFreeWindows()
            return
        }
        windowsGeneration += 1
        let generation = windowsGeneration
        let now = Date()
        // An app that's still starting can show a window for a moment (a splash
        // or a restored window that closes again): wait until it has settled.
        let apps = running.filter { now.timeIntervalSince($0.value.launchDate ?? .distantPast) > 3 }
            .map { (key: $0.key, pid: $0.value.processIdentifier, name: $0.value.localizedName ?? "") }
        let onScreen = Spaces.windowIDsOnScreen()
        let here = Spaces.activeSpaceID()
        let seen = Spaces.lastSeenSpace
        // Asking each app for its windows can be slow if one is busy, so off the main thread.
        DispatchQueue.global(qos: .userInitiated).async {
            var found: [String: [WindowItem]] = [:]
            var minimizedHere: Set<pid_t> = []
            for a in apps {
                let w = Windows.windows(pid: a.pid, appName: a.name, onScreen: onScreen, here: here, seen: seen)
                if w.contains(where: \.minimized) { minimizedHere.insert(a.pid) }
                if !w.isEmpty { found[a.key] = w }
            }
            Task { @MainActor [weak self] in
                guard let self, generation == self.windowsGeneration else { return }
                // Same order every time: the order windows first appeared in.
                for (key, list) in found {
                    let order = DockLayout.stableOrder(list.map(\.id), known: self.windowOrder[key] ?? [])
                    self.windowOrder[key] = order
                    let index = Dictionary(order.enumerated().map { ($1, $0) }, uniquingKeysWith: { first, _ in first })
                    found[key] = Windows.tellingApart(list.sorted { (index[$0.id] ?? 0) < (index[$1.id] ?? 0) })
                }
                if minimizedHere != self.minimizedPIDs { self.minimizedPIDs = minimizedHere }
                self.allWindows = found
                self.noteFingerprints()
                self.applyMemory()
                // One window needs no list: the app row stands for it.
                self.recompose()
            }
        }
    }

    /// When an app or window was last picked: the dock then mustn't hand the
    /// keyboard back to the app you were in, or it could win over your pick.
    private(set) var pickedAt = Date.distantPast

    func focus(_ w: WindowItem) {
        pickedAt = Date()
        Windows.focus(w)
        // The dot moves with the click, not once the window server catches up.
        if frontWindow != w.id { frontWindow = w.id }
        collapseAfterChoice()
    }

    /// Set by the panel controller: whether the pointer is over the dock.
    var pointerIsInside: (() -> Bool)?

    // MARK: Focus (rule 11)

    /// What's in focus now, and how to bring the others back.
    private var focused: (id: String, bringBack: () -> Void)?

    func windowItem(_ id: CGWindowID) -> WindowItem? { allWindows.values.joined().first { $0.id == id } }

    func focusOn(_ w: WindowItem) {
        focusOn(id: "w\(w.id)", name: w.title, keep: [w.id]) { [weak self] in self?.focus(w) }
    }

    func focusOn(_ r: AppRef) {
        if let w = soleWindow[r.key] { return focusOn(w) }
        let keep = Set((allWindows[r.key] ?? []).map(\.id))
        focusOn(id: "a\(r.key)", name: r.name, keep: keep) { [weak self] in self?.open(r) }
    }

    func focusOn(_ g: SnapGroup) {
        focusOn(id: "g\(g.id)", name: g.names, keep: Set(g.members.map(\.windowID))) { [weak self] in self?.reveal(g) }
    }

    func focusOn(_ entry: DockEntry) {
        // Its windows if it's open, else every window of its apps.
        var keep = Set(layoutCards[entry.id]?.members.map(\.windowID) ?? [])
        if keep.isEmpty, let slots = entry.layout?.slots {
            for s in slots { keep.formUnion((allWindows[s.app.key] ?? []).map(\.id)) }
        }
        focusOn(id: "l\(entry.id)", name: entry.title, keep: keep) { [weak self] in self?.openLayout(entry) }
    }

    /// 11a: brings `bringOut` out, and puts every other window on this
    /// desktop away. 11b: the same again brings them back.
    private func focusOn(id: String, name: String, keep: Set<CGWindowID>, bringOut: @escaping () -> Void) {
        if focused?.id != id, Cover.shared.hold({ [weak self] in self?.focusOn(id: id, name: name, keep: keep, bringOut: bringOut) }) { return }
        noteInput()
        if let f = focused, f.id == id {
            focused = nil
            f.bringBack()
            say("Back from focus")
            return
        }
        focused = nil
        let own = ProcessInfo.processInfo.processIdentifier
        let others = Spaces.realWindows(Spaces.screenWindows())
            .filter { $0.pid != own && $0.alpha > 0.01 && !keep.contains($0.id) }
        var pids: [pid_t] = []
        for w in others where !pids.contains(w.pid) { pids.append(w.pid) }
        let ids = Set(others.map(\.id))
        holdArrangements()
        let cover = Cover.shared.begin()
        DispatchQueue.global(qos: .userInteractive).async {
            let perApp = Windows.eachAtOnce(pids) { Windows.minimizeAll(pid: $0, onScreen: ids) }
            Task { @MainActor [weak self] in
                guard let self else { return Cover.shared.end(cover) }
                bringOut()
                Cover.shared.end(cover, settle: 0.32)
                let n = perApp.joined().count
                let back = {
                    // Everything but the app that was in front at once, then
                    // that one, so it lands on top again.
                    let rest = Array(perApp.dropFirst())
                    DispatchQueue.global(qos: .userInteractive).async {
                        DispatchQueue.concurrentPerform(iterations: rest.count) { Windows.unminimize(rest[$0]) }
                        if let first = perApp.first { Windows.unminimize(first) }
                    }
                }
                self.focused = (id, back)
                self.say(n == 0 ? "Focus on \(name)" : "Focus on \(name) · \(n) put away", undo: { [weak self] in
                    self?.focused = nil
                    back()
                })
            }
        }
    }

    // MARK: Solo (rule 22)

    private var soloRun = 0

    /// The cover for a pick that Solo follows with putting the rest away: up
    /// from before the click, so nothing of the swap is seen. `picked` takes
    /// it over; one that isn't used is let go when the click is done.
    private var preCover: Int?

    private func coverPick(_ mods: NSEvent.ModifierFlags, redo: @escaping () -> Void) -> Bool {
        guard pick(mods) == .alone, Windows.isAllowed, Cover.shared.enabled else { return false }
        if Cover.shared.hold(redo) { return true }
        preCover = Cover.shared.begin()
        return false
    }

    private func endPreCover() {
        guard let c = preCover else { return }
        preCover = nil
        Cover.shared.end(c, settle: 0)
    }

    private func pick(_ mods: NSEvent.ModifierFlags = []) -> DockLayout.Pick {
        DockLayout.pick(solo: Preferences.shared.solo, option: mods.contains(.option))
    }

    /// Called once a pick is on its way out. 22a: with `.alone`, puts every
    /// other window away a moment later (22e). Any pick cancels the last
    /// one's putting away, if it hasn't happened yet.
    private func picked(_ pick: DockLayout.Pick, keep: Set<CGWindowID>, apps: Set<String> = [], name: String) {
        soloRun += 1
        let run = soloRun
        guard pick == .alone, Windows.isAllowed else { return }
        let cover = preCover ?? Cover.shared.begin()
        preCover = nil
        // The others go as soon as the pick is in front, not after a fixed
        // wait: checked every 30 ms, and gone anyway after 0.35 s.
        // A window coming out of the Dock, or an app out of hiding, takes about
        // 0.3 s to arrive: the others wait for it, so the desktop is never
        // bare in between (22e), and then go as it lands.
        let arriving = keep.contains { windowItem($0)?.minimized == true }
            || apps.contains { running[$0]?.isHidden == true }
            || keep.contains { id in windowItem(id).map { isAway($0) } == true }
        let started = Date()
        func attempt() {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.03) { [weak self] in
                guard let self, self.soloRun == run else { return Cover.shared.end(cover, settle: 0) }
                guard NSEvent.pressedMouseButtons == 0 else { return Cover.shared.end(cover, settle: 0) }
                let waited = Date().timeIntervalSince(started)
                if waited < (arriving ? 0.3 : 0) { return attempt() }
                if waited < (arriving ? 0.5 : 0.35), !self.pickIsInFront(keep: keep, apps: apps) { return attempt() }
                self.putOthersAway(keep: keep, apps: apps, name: name, cover: cover)
            }
        }
        attempt()
    }

    /// Whether the topmost window is one the pick keeps.
    private func pickIsInFront(keep: Set<CGWindowID>, apps: Set<String>) -> Bool {
        let own = ProcessInfo.processInfo.processIdentifier
        guard let top = Spaces.realWindows(Spaces.screenWindows()).first(where: { $0.pid != own && $0.alpha > 0.01 }) else { return false }
        if keep.contains(top.id) { return true }
        return running.contains { apps.contains($0.key) && $0.value.processIdentifier == top.pid }
    }

    private func putOthersAway(keep: Set<CGWindowID>, apps: Set<String>, name: String, cover: Int? = nil) {
        let own = ProcessInfo.processInfo.processIdentifier
        let windows = Spaces.realWindows(Spaces.screenWindows()).filter { $0.pid != own && $0.alpha > 0.01 }
        var keys: [pid_t: String] = [:]
        for (key, app) in running { keys[app.processIdentifier] = key }
        var count: UInt32 = 0
        CGGetActiveDisplayList(0, nil, &count)
        var displayIDs = [CGDirectDisplayID](repeating: 0, count: Int(count))
        CGGetActiveDisplayList(count, &displayIDs, &count)
        let away = Set(DockLayout.soloPutsAway(
            windows.map { .init(id: $0.id, app: keys[$0.pid], frame: $0.bounds) }, keep: keep, apps: apps,
            displays: displayIDs.prefix(Int(count)).map { CGDisplayBounds($0) },
            pointer: CGEvent(source: nil)?.location ?? .zero))
        guard !away.isEmpty else { return Cover.shared.end(cover, settle: 0) }
        // Front to back, so Undo can bring them back in the same order.
        var pids: [pid_t] = []
        for w in windows where away.contains(w.id) && !pids.contains(w.pid) { pids.append(w.pid) }
        holdArrangements()
        // An app all of whose windows go is hidden: that's instant, where
        // minimizing animates each window (the flicker of one thing leaving
        // as another arrives). An app that keeps some, or has windows
        // elsewhere, has its windows minimized.
        // Windows already minimized or elsewhere don't count: hiding the app
        // leaves them as they are.
        let hide = pids.filter { pid in
            pid != own && windows.filter { $0.pid == pid }.allSatisfy { away.contains($0.id) }
        }.compactMap { NSRunningApplication(processIdentifier: $0) }
        hide.forEach { $0.hide() }
        let hiddenPIDs = Set(hide.map(\.processIdentifier))
        let minimizePIDs = pids.filter { !hiddenPIDs.contains($0) }
        DispatchQueue.global(qos: .userInteractive).async {
            let perApp = Windows.eachAtOnce(minimizePIDs) { Windows.minimizeAll(pid: $0, onScreen: away) }
            Task { @MainActor [weak self] in
                guard let self else { return }
                let n = perApp.joined().count + hide.count
                Cover.shared.end(cover, settle: 0.1)
                self.refreshWindowsSoon()
                guard n > 0 else { return }
                self.say("Solo: \(name) · \(n) put away", undo: {
                    hide.forEach { $0.unhide() }
                    DispatchQueue.global(qos: .userInteractive).async {
                        DispatchQueue.concurrentPerform(iterations: perApp.count) { Windows.unminimize(perApp[$0]) }
                    }
                })
            }
        }
    }

    /// A pick with no modifier keys: a letter, search, the switcher.
    func pickApp(_ r: AppRef) {
        open(r)
        picked(pick(), keep: Set((allWindows[r.key] ?? []).map(\.id)), apps: [r.key], name: r.name)
    }

    func pickWindow(_ w: WindowItem) {
        focus(w)
        picked(pick(), keep: [w.id], name: w.title)
    }

    /// 22c: brings it out and puts nothing away.
    func addToWhatsOut(_ g: SnapGroup, layout: DockEntry?) {
        soloRun += 1
        if let layout { openLayout(layout) } else { reveal(g) }
    }

    // MARK: Later (rule 15)

    /// Windows on the Later shelf, and when they were put there.
    private var laterWindows: [CGWindowID: Date] = [:]
    /// The shelf as drawn, oldest first.
    @Published private(set) var laterShelf: [WindowItem] = []

    /// 15a: puts the window away and onto the shelf.
    func putLater(_ w: WindowItem) {
        noteInput()
        laterWindows[w.id] = Date()
        minimize(w)
        recompose()
    }

    /// 15b: back where it was, in front, and off the shelf.
    func bringFromLater(_ w: WindowItem) {
        noteInput()
        laterWindows[w.id] = nil
        focus(w)
        recompose()
        refreshWindowsSoon()
        picked(pick(), keep: [w.id], name: w.title)
    }

    func forgetLater(_ w: WindowItem) {
        laterWindows[w.id] = nil
        recompose()
    }

    // MARK: Another window (rule 14)

    /// 14a: a new window of the app, through its own ⌘N; an app that isn't
    /// running just starts.
    func newWindow(_ r: AppRef) {
        noteInput()
        guard let app = running[r.key], !app.isTerminated else { return open(r) }
        pickedAt = Date()
        Windows.bringForward(pid: app.processIdentifier)
        let pid = app.processIdentifier
        let name = r.name
        DispatchQueue.global(qos: .userInteractive).async {
            let ok = Windows.newWindow(pid: pid)
            Task { @MainActor [weak self] in
                if !ok { self?.say("\(name) has no New Window command") }
                self?.refreshWindowsSoon()
            }
        }
        collapseAfterChoice()
    }

    // MARK: Pair (rule 12)

    /// Other windows on this desktop, for "Pair with…".
    func partners(for w: WindowItem) -> [(window: WindowItem, label: String)] {
        allWindows.values.joined().filter { $0.id != w.id }.map { o in
            let app = NSRunningApplication(processIdentifier: o.pid)?.localizedName ?? ""
            return (o, o.title.isEmpty || o.title == app ? app : "\(app) — \(o.title)")
        }
        .sorted { $0.label.localizedCaseInsensitiveCompare($1.label) == .orderedAscending }
    }

    // MARK: Make space (rule 24)

    /// A group or an open layout that a window can be added to.
    enum AddTarget: Equatable {
        case group(String)
        case layout(UUID)
    }

    /// While a window row is dragged: the card under the pointer.
    @Published private(set) var addTarget: AddTarget?
    @Published private(set) var windowDragging = false

    /// What a target is called, and the windows in it.
    private func arrangement(_ t: AddTarget) -> (name: String, members: [SnapGroup.Member])? {
        switch t {
        case .group(let id):
            looseGroups.first { $0.id == id }.map { ($0.title + ": " + $0.names, $0.members) }
        case .layout(let id):
            layoutCards[id].flatMap { card in layoutEntries.first { $0.id == id }.map { ($0.title, card.members) } }
        }
    }

    /// 24a: the groups and open layouts this window could join.
    func arrangements(for w: WindowItem) -> [(label: String, target: AddTarget)] {
        var out: [(String, AddTarget)] = []
        for g in looseGroups where !g.members.contains(where: { $0.windowID == w.id }) {
            out.append(("\(g.title): \(g.names)", .group(g.id)))
        }
        for e in layoutEntries {
            if let card = layoutCards[e.id], !card.members.contains(where: { $0.windowID == w.id }) {
                out.append((e.title, .layout(e.id)))
            }
        }
        return out
    }

    /// The card under a point, if the window can join it.
    private func target(at p: CGPoint, for w: WindowItem) -> AddTarget? {
        let can = arrangements(for: w)
        for (_, t) in can {
            let key: UUID
            switch t {
            case .group(let id): key = GroupPlacement.id(id)
            case .layout(let id): key = id
            }
            if let f = rowFrames[.row(key)], f.contains(p) { return t }
        }
        return nil
    }

    func windowDragChanged(_ w: WindowItem, at p: CGPoint) {
        if !windowDragging { windowDragging = true }
        dragTitle = w.title
        dragPoint = p
        let t = target(at: p, for: w)
        if t != addTarget { addTarget = t }
    }

    func windowDragEnded(_ w: WindowItem) {
        let t = addTarget
        cancelWindowDrag()
        if let t { makeSpace(for: w, in: t) }
    }

    func cancelWindowDrag() {
        windowDragging = false
        addTarget = nil
    }

    /// 24b: the window joins the arrangement, and the windows already there
    /// shrink and shift evenly to make room (MakeSpace). One undo.
    func makeSpace(for w: WindowItem, in t: AddTarget) {
        if Cover.shared.hold({ [weak self] in self?.makeSpace(for: w, in: t) }) { return }
        guard let (name, members) = arrangement(t), !members.contains(where: { $0.windowID == w.id }) else { return }
        noteInput()
        pickedAt = Date()
        var area = Layouts.usableArea()
        let reserved = DockPanelController.reservedWidth
        if reserved > area.minX { area = CGRect(x: reserved, y: area.minY, width: area.maxX - reserved, height: area.height) }
        let frames = members.map { snaps.currentFrames[$0.windowID] ?? $0.frame }
        let plan = MakeSpace.plan(existing: frames, in: MakeSpace.box(of: frames, area: area))
        let app = NSRunningApplication(processIdentifier: w.pid)?.localizedName ?? w.title
        let box = UndoBox()
        say("\(app) added to \(name)", undo: box.restore)
        holdArrangements()
        let cover = Cover.shared.begin()
        let places = zip(members, plan.existing).map { (member: $0, frame: $1) }
        DispatchQueue.global(qos: .userInteractive).async {
            var all: [(pid: pid_t, id: CGWindowID, window: AXUIElement, frame: CGRect)] = places.compactMap { p in
                Windows.element(pid: p.member.pid, windowID: p.member.windowID).map { (p.member.pid, p.member.windowID, $0, p.frame) }
            }
            all.append((w.pid, w.id, w.element, plan.newcomer))
            all.forEach { box.add(WindowBefore.read(pid: $0.pid, id: $0.id, element: $0.window)) }
            let down = all.filter { Windows.isMinimized($0.window) }
            down.forEach { Windows.setMinimized($0.window, false) }
            Windows.place(all.map { (pid: $0.pid, window: $0.window, frame: $0.frame) })
            Task { @MainActor [weak self] in
                Cover.shared.end(cover, settle: down.isEmpty ? 0.1 : 0.32)
                guard let self else { return }
                for a in all { self.snaps.note(a.id, frame: a.frame) }
                self.holdArrangements()
                self.raiseTogether(all.map { (pid: $0.pid, window: $0.window) }, last: w.pid)
                self.recheckGroupsSoon()
                self.refreshWindowsSoon()
            }
        }
        collapseAfterChoice()
    }

    /// 12a: `other` on the left half, `w` on the right, both in front.
    func pair(_ w: WindowItem, with other: WindowItem) {
        if Cover.shared.hold({ [weak self] in self?.pair(w, with: other) }) { return }
        noteInput()
        pickedAt = Date()
        var area = Layouts.usableArea()
        // Not under the dock when it keeps space for itself (5a).
        let reserved = DockPanelController.reservedWidth
        if reserved > area.minX { area = CGRect(x: reserved, y: area.minY, width: area.maxX - reserved, height: area.height) }
        let half = (area.width / 2).rounded()
        let left = CGRect(x: area.minX, y: area.minY, width: half, height: area.height)
        let right = CGRect(x: area.minX + half, y: area.minY, width: area.width - half, height: area.height)
        let box = UndoBox()
        let names = [other, w].map { NSRunningApplication(processIdentifier: $0.pid)?.localizedName ?? $0.title }
        say("\(names[0]) and \(names[1]) paired", undo: box.restore)
        holdArrangements()
        let cover = Cover.shared.begin()
        DispatchQueue.global(qos: .userInteractive).async {
            let pair = [(other, left), (w, right)]
            pair.forEach { box.add(WindowBefore.read(pid: $0.0.pid, id: $0.0.id, element: $0.0.element)) }
            let down = pair.filter { Windows.isMinimized($0.0.element) }
            down.forEach { Windows.setMinimized($0.0.element, false) }
            Windows.place(pair.map { (pid: $0.0.pid, window: $0.0.element, frame: $0.1) })
            Task { @MainActor [weak self] in
                Cover.shared.end(cover, settle: down.isEmpty ? 0.1 : 0.32)
                guard let self else { return }
                for (item, frame) in pair { self.snaps.note(item.id, frame: frame) }
                self.holdArrangements()
                self.raiseTogether(pair.map { (pid: $0.0.pid, window: $0.0.element) }, last: w.pid)
                self.recheckGroupsSoon()
                self.refreshWindowsSoon()
            }
        }
        collapseAfterChoice()
    }

    // MARK: Counts (rule 17)

    /// The macOS Dock's counts, by app.
    @Published private(set) var badges: [String: String] = [:]
    private var readingBadges = false

    private func refreshBadges() {
        guard Windows.isAllowed, !readingBadges else { return }
        readingBadges = true
        DispatchQueue.global(qos: .utility).async {
            let raw = Windows.dockBadges()
            let found = Dictionary(raw.map { (pathKey($0.key), $0.value) }, uniquingKeysWith: { a, _ in a })
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.readingBadges = false
                if found != self.badges { self.badges = found }
            }
        }
    }

    // MARK: Back (rule 10)

    struct BackTarget: Equatable {
        let id: CGWindowID
        let pid: pid_t
        let app: String
        let title: String
    }

    private var trail = Trail()
    private var trailTimer: Timer?
    private var trailTicks = 0
    /// Where Back goes now, for its row.
    @Published private(set) var backTarget: BackTarget?

    private func startTrail() {
        trailTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.trailTick() }
        }
    }

    private func trailTick() {
        let own = ProcessInfo.processInfo.processIdentifier
        let showing = Spaces.realWindows(Spaces.screenWindows()).filter { $0.pid != own && $0.alpha > 0.01 }
        let front = showing.first
        if front?.id != frontWindow { frontWindow = front?.id }
        guard Preferences.shared.showBack else {
            if backTarget != nil { backTarget = nil }
            if trailTicks % 6 == 3 { refreshBadges() }
            trailTicks += 1
            return
        }
        trail.note(front: front?.id, at: Date())
        trailTicks += 1
        if trailTicks % 6 == 3 { refreshBadges() }
        if trailTicks % 6 == 0 {
            let exists = Set(Spaces.screenWindows(onScreenOnly: false).map(\.id))
            trail.keep { exists.contains($0) }
        }
        updateBackTarget()
    }

    private func updateBackTarget() {
        let known = Dictionary(allWindows.values.joined().map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        // Only windows on this desktop the dock can bring forward (10c).
        guard let id = trail.back(exists: { known[$0] != nil }), let w = known[id] else {
            if backTarget != nil { backTarget = nil }
            return
        }
        let app = NSRunningApplication(processIdentifier: w.pid)?.localizedName ?? ""
        let target = BackTarget(id: id, pid: w.pid, app: app, title: w.title)
        if target != backTarget { backTarget = target }
    }

    /// The Back row or ⌥`: the window you were in before (10b).
    func goBack() {
        guard let b = backTarget,
              let w = allWindows.values.joined().first(where: { $0.id == b.id }) else { return }
        pickedAt = Date()
        Windows.focus(w)
        trail.went(to: w.id, at: Date())
        updateBackTarget()
        refreshWindowsSoon()
        collapseAfterChoice()
        picked(pick(), keep: [w.id], name: w.title)
    }

    // MARK: The answer line and Undo (rule 8)

    @Published private(set) var answer: Answer?
    private var undoAction: (() -> Void)?
    private var answers = 0
    static let answerTime: TimeInterval = 6

    /// Says what was just done; with `undo`, offers to put it back (8a, 8b).
    func say(_ text: String, undo: (() -> Void)? = nil) {
        // 8e: what the dock did to your windows is said only with Offer Undo on.
        if undo != nil && !Preferences.shared.offerUndo { return }
        answers += 1
        let id = answers
        answer = Answer(id: id, text: text, action: undo == nil ? nil : "Undo")
        undoAction = undo
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.answerTime) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.answer?.id == id else { return }
                self.answer = nil
                self.undoAction = nil
            }
        }
    }

    /// An offer on the line that stays until used or dismissed (16b).
    func offer(_ text: String, action: String, perform: @escaping () -> Void, dismissed: @escaping () -> Void = {}) {
        answers += 1
        answer = Answer(id: answers, text: text, action: action, stays: true)
        undoAction = { perform(); dismissed() }
        dismissAction = dismissed
    }
    private var dismissAction: (() -> Void)?

    /// ✕ on an offer.
    func dismissAnswer() {
        answer = nil
        undoAction = nil
        dismissAction?()
        dismissAction = nil
    }

    // MARK: Last session (rule 16)

    private static let sessionKey = "lastSessionLayouts"
    /// Layouts open last time and not yet brought back or dismissed: kept
    /// in what's saved until then.
    private var sessionCarry: Set<UUID> = []
    private var sessionReady = false
    private var sessionSaved: Set<UUID> = []
    private var sessionChange: (ids: Set<UUID>, since: Date)?
    /// How long a change in what's open has to last before it's saved: on
    /// logging out, apps quit one by one, and that isn't you closing layouts.
    static let sessionSettle: TimeInterval = 10

    /// 16b: shortly after starting, offer the layouts that were open last time.
    private func offerLastSession() {
        let saved = Set((UserDefaults.standard.stringArray(forKey: Self.sessionKey) ?? []).compactMap(UUID.init))
        sessionSaved = saved
        DispatchQueue.main.asyncAfter(deadline: .now() + 6) { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                let missing = self.layoutEntries.filter { saved.contains($0.id) && self.openLayouts[$0.id] == nil }
                self.sessionCarry = Set(missing.map(\.id))
                self.sessionReady = true
                guard !missing.isEmpty else { return }
                let names = missing.map(\.title).joined(separator: ", ")
                self.offer("Last time: \(names)", action: "Bring back", perform: { [weak self] in
                    missing.forEach { self?.openLayout($0, asLastTime: true) }
                }, dismissed: { [weak self] in
                    self?.sessionCarry = []
                })
            }
        }
    }

    /// 16a: what's open, saved once it has settled.
    private func noteSession() {
        guard sessionReady else { return }
        let ids = Set(openLayouts.keys).union(sessionCarry)
        guard ids != sessionSaved else { sessionChange = nil; return }
        if sessionChange?.ids != ids { sessionChange = (ids, Date()); return }
        guard let c = sessionChange, Date().timeIntervalSince(c.since) >= Self.sessionSettle else { return }
        UserDefaults.standard.set(ids.map(\.uuidString), forKey: Self.sessionKey)
        sessionSaved = ids
        sessionChange = nil
    }

    /// Undo on the line, or ⌘Z: puts back the last action, once.
    func undo() {
        guard let action = undoAction else { return }
        undoAction = nil
        answer = nil
        noteInput()
        holdArrangements()
        action()
        refreshWindowsSoon()
    }

    // MARK: Rows stay put (rule 7)

    /// Last click or key press in the dock.
    private var lastInput = Date.distantPast
    /// Changes to rows waiting for the pointer to leave, by what they change.
    private var waiting: [String: () -> Void] = [:]
    /// The Open section as last drawn.
    private var shownOpen: [AppRef]?

    /// Debug channel: pretend the pointer is on the dock.
    var debugPointerInside: Bool?

    private var rowsHeld: Bool {
        RowHold.holds(pointerInside: debugPointerInside ?? pointerIsInside?() ?? false, sinceInput: Date().timeIntervalSince(lastInput))
    }

    /// A click or key press in the dock: what follows is its answer (7c).
    func noteInput() {
        lastInput = Date()
        landWaiting()
    }

    /// Shows `value` now unless it would move rows while they're held.
    private func show<T: Equatable, S: Equatable>(_ key: ReferenceWritableKeyPath<DockStore, T>, _ value: T,
                                                  name: String, shape: (T) -> S) {
        if rowsHeld && shape(self[keyPath: key]) != shape(value) {
            waiting[name] = { [unowned self] in if self[keyPath: key] != value { self[keyPath: key] = value } }
            return
        }
        waiting[name] = nil
        if self[keyPath: key] != value { self[keyPath: key] = value }
    }

    /// The pointer left the dock (or you acted): everything waiting lands.
    func landWaiting() {
        let all = waiting.values
        waiting = [:]
        all.forEach { $0() }
        var stale = shownOpen.map { RowHold.shape($0) != RowHold.shape(liveOpenNotInDock) } ?? false
        shownOpen = nil
        if let shown = shownListed, shown != liveListed { stale = true }
        shownListed = nil
        if stale { objectWillChange.send() }
    }

    // MARK: Folders (rule 20)

    /// Running apps as last drawn under closed folders.
    private var shownListed: Set<String>?

    /// 20e: apps whose rows show under their folder even while it's closed:
    /// the running ones, when the setting is on. Held while the pointer is
    /// on the dock, like every other row (7a).
    var listedInClosedFolders: Set<String> {
        guard Preferences.shared.foldersListRunning else { return [] }
        let live = liveListed
        if rowsHeld, let shown = shownListed, shown != live { return shown }
        shownListed = live
        return live
    }

    private var liveListed: Set<String> {
        DockLayout.listedRunning(in: entries, running: Set(running.keys), limit: Preferences.shared.foldersListLimit,
                                 front: frontKey)
    }

    func isFolderOpen(_ id: UUID) -> Bool { entries.first { $0.id == id }?.isOpen ?? false }

    /// 20k: a folder opening or closing is animated only where it can be seen.
    var foldersAnimate: Bool { cardShown || Preferences.shared.docked == .icons }
    /// The last folder change was made while the dock was closed: it isn't
    /// played back when the dock next opens.
    private(set) var folderChangeUnseen = false

    /// 20h: opens or closes every folder.
    func setAllFolders(open: Bool) {
        var e = entries
        guard DockLayout.setAllFolders(open: open, in: &e) else { return }
        folderChangeUnseen = !foldersAnimate
        entries = e
    }

    // 20l: spring-loading.

    /// The folder sprung open by the drag going on, and how things were before.
    private var sprung: DockLayout.Sprung?
    /// The closed folder the drag is resting on, and its wait to spring.
    private var springWait: (id: UUID, work: DispatchWorkItem)?
    private var springSettle: DispatchWorkItem?

    /// The drop spot changed: start or stop waiting on a closed folder, and
    /// once the drag is over, send a sprung folder back.
    private func springCheck() {
        let target = Preferences.shared.foldersSpringOpen ? DockLayout.springTarget(dropSpot, in: entries) : nil
        if springWait?.id != target {
            springWait?.work.cancel()
            springWait = nil
            if let target {
                let work = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.spring(target) } }
                springWait = (target, work)
                DispatchQueue.main.asyncAfter(deadline: .now() + DockLayout.springDelay, execute: work)
            }
        }
        springSettle?.cancel()
        springSettle = nil
        if dropSpot == nil, sprung != nil { settleSpring(after: 0.4) }
    }

    private func spring(_ id: UUID) {
        springWait = nil
        guard DockLayout.springTarget(dropSpot, in: entries) == id else { return }
        var e = entries
        // Springing another folder sends the first one back.
        if let first = sprung { DockLayout.springBack(first, in: &e) }
        guard let s = DockLayout.springOpen(id, in: &e, oneAtATime: Preferences.shared.oneFolderOpen) else { return }
        sprung = s
        folderChangeUnseen = false
        entries = e
    }

    /// No drop spot for a moment: the drag has ended, or it's between rows.
    /// A drop from Finder lands a little after the spot clears, so wait
    /// before deciding whether the folder got anything.
    private func settleSpring(after delay: TimeInterval) {
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self, let s = self.sprung, self.dropSpot == nil else { return }
                // Still dragging, just not over a row.
                if NSEvent.pressedMouseButtons != 0 { return self.settleSpring(after: 0.3) }
                self.springSettle = nil
                self.sprung = nil
                var e = self.entries
                guard DockLayout.springBack(s, in: &e) else { return }
                self.folderChangeUnseen = !self.foldersAnimate
                self.entries = e
            }
        }
        springSettle = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    /// 20g: called once the dock has closed, when the pointer leaves it, and
    /// every little while it's showing.
    func leftDock() {
        let inside = debugPointerInside ?? pointerIsInside?() ?? false
        guard DockLayout.closesFoldersOnLeave(
            setting: Preferences.shared.foldersCloseOnLeave, pointerInside: cardShown && inside,
            dragging: isDragging, renaming: renamingID != nil, searching: !query.isEmpty,
            hasKeyboard: cardShown && (panelIsKey || showHints)) else { return }
        setAllFolders(open: false)
    }

    /// After opening something, the dock stays open while the pointer is
    /// still on it (you clicked). Chosen by keyboard, it gets out of the way.
    func collapseAfterChoice() {
        if mode == .peek && !(pointerIsInside?() ?? false) { expanded = false }
    }

    // MARK: Click again to minimize

    /// What a click on a row does: brings it forward, or, with "Click again
    /// to minimize" on and it already in front of everything, minimizes it.
    func click(_ w: WindowItem, mods: NSEvent.ModifierFlags = []) {
        if coverPick(mods, redo: { [weak self] in self?.click(w, mods: mods) }) { return }
        defer { endPreCover() }
        let pick = pick(mods)
        if pick == .focus { return focusOn(w) }
        if minimizesOnClick(id: "w\(w.id)", showing: isShowing(windows: [w.id], pids: [w.pid], minimized: w.minimized)) {
            minimize(w)
        } else {
            focus(w)
            picked(pick, keep: [w.id], name: w.title)
        }
    }

    func click(_ r: AppRef, mods: NSEvent.ModifierFlags = []) {
        if coverPick(mods, redo: { [weak self] in self?.click(r, mods: mods) }) { return }
        defer { endPreCover() }
        let pick = pick(mods)
        if pick == .focus { return focusOn(r) }
        if mods.contains(.command) { return newWindow(r) }
        // An app with one window here: its row stands for that window.
        if let w = soleWindow[r.key],
           minimizesOnClick(id: "w\(w.id)", showing: isShowing(windows: [w.id], pids: [w.pid], minimized: w.minimized)) {
            minimize(w)
        } else {
            open(r)
            picked(pick, keep: Set((allWindows[r.key] ?? []).map(\.id)), apps: [r.key], name: r.name)
        }
    }

    /// A click on a group's heading, or on one of its apps (which then gets
    /// the keyboard).
    func click(_ g: SnapGroup, member: SnapGroup.Member? = nil, mods: NSEvent.ModifierFlags = []) {
        if coverPick(mods, redo: { [weak self] in self?.click(g, member: member, mods: mods) }) { return }
        defer { endPreCover() }
        let pick = pick(mods)
        if pick == .focus { return focusOn(g) }
        // 2b': one window on its own, if that's the setting.
        if let member, Preferences.shared.memberClick != .whole {
            let place = keptGroups.first { $0.id == g.id }?.frames[member.windowID] ?? member.frame
            showOne(member, place: place)
            return picked(pick, keep: [member.windowID], name: member.app.name)
        }
        let showing = isShowing(windows: g.members.map(\.windowID), pids: g.members.map(\.pid), minimized: g.minimized,
                                frames: Dictionary(g.members.map { ($0.windowID, $0.frame) }, uniquingKeysWith: { a, _ in a }))
        let alreadyFront = member.map { $0.pid == NSWorkspace.shared.frontmostApplication?.processIdentifier } ?? true
        if alreadyFront && minimizesOnClick(id: "g\(g.id)", showing: showing) {
            minimize(g)
        } else {
            reveal(g, focusing: member?.pid)
            picked(pick, keep: Set(g.members.map(\.windowID)), name: g.names)
        }
    }

    /// When each row was last brought forward: a second click straight after
    /// (a double click, or a click while it's still coming forward) doesn't
    /// count as clicking it again.
    private var shownAt: [String: Date] = [:]

    private func minimizesOnClick(id: String, showing: Bool) -> Bool {
        let recent = shownAt[id].map { Date().timeIntervalSince($0) < 0.5 } ?? false
        let minimize = Preferences.shared.clickToMinimize && showing && !recent
        if !minimize { shownAt[id] = Date() }
        return minimize
    }

    /// In front of everything: these windows are the topmost ones on screen
    /// and one of their apps has the keyboard.
    /// With `frames`, also where an arrangement puts them: an arrangement
    /// that's in front but out of place is brought back, not minimized.
    private func isShowing(windows ids: [CGWindowID], pids: [pid_t], minimized: Bool,
                           frames: [CGWindowID: CGRect]? = nil) -> Bool {
        guard !minimized, let front = NSWorkspace.shared.frontmostApplication?.processIdentifier,
              pids.contains(front) else { return false }
        // In front: no other window lies over any of them (an app's other
        // windows, like a panel off to the side, don't matter).
        let own = ProcessInfo.processInfo.processIdentifier
        let stack = Spaces.realWindows(Spaces.screenWindows()).filter { $0.pid != own && $0.alpha > 0.01 }
        let wanted = Set(ids)
        let mine = stack.filter { wanted.contains($0.id) }
        guard mine.count == wanted.count else { return false }
        for (i, w) in stack.enumerated() where wanted.contains(w.id) {
            if stack[..<i].contains(where: { !wanted.contains($0.id) && Snap.overlaps($0.bounds, w.bounds) }) { return false }
        }
        guard let frames else { return true }
        return mine.allSatisfy { w in frames[w.id].map { Ownership.near(w.bounds, $0) } ?? true }
    }

    // MARK: Window buttons

    /// The minimize button on a window row.
    func minimize(_ w: WindowItem) {
        Windows.minimize(w)
        showAway(w)
        refreshWindowsSoon()
    }

    /// The close button on a window row: presses the window's own close
    /// button, so the app can still ask to save first.
    func close(_ w: WindowItem) {
        Windows.close(w)
        refreshWindowsSoon()
    }

    /// The row shows as put away at once; the real answer follows.
    private func showAway(_ w: WindowItem) {
        guard let key = allWindows.first(where: { $0.value.contains { $0.id == w.id } })?.key else { return }
        allWindows[key] = allWindows[key]?.map {
            $0.id == w.id ? WindowItem(id: $0.id, title: $0.title, minimized: true, pid: $0.pid, element: $0.element) : $0
        }
        showFreeWindows()
    }

    /// Minimizing animates, so the list is checked again once it's done.
    private func refreshWindowsSoon() {
        for delay in [0.12, 0.45, 1.0] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                MainActor.assumeIsolated { self?.refreshOnSpace() }
            }
        }
    }

    /// The Desktop row: go to that desktop, or open Settings if switching
    /// isn't allowed yet.
    func goToDesktop(_ key: String) {
        guard let target = desktops.firstIndex(of: key),
              let current = currentDesktop.flatMap({ desktops.firstIndex(of: $0) }) else { return }
        guard Preferences.shared.windowTitles, Windows.isAllowed else {
            openSettings?()
            return
        }
        Spaces.go(to: target, from: current)
    }

    // MARK: Show desktop

    /// True after Show desktop cleared this desktop, until its windows come back
    /// or you bring an app forward yourself.
    @Published private(set) var desktopCleared = false
    private var bringBack: (() -> Void)?
    private var clearedAt = Date.distantPast

    /// The footer button: minimizes every window on this desktop (or, without
    /// Accessibility, hides the apps that have them), then puts them back on
    /// the next click.
    func toggleDesktop() {
        if desktopCleared {
            // Still putting windows away: the second click waits for that.
            guard let bringBack else { return }
            bringBack()
            forgetClearedDesktop()
            say("Windows brought back", undo: { [weak self] in self?.toggleDesktop() })
            return
        }
        let windows = Spaces.windowsOnThisSpace()
        let own = ProcessInfo.processInfo.processIdentifier
        // Front to back, as the window server lists them.
        var pids: [pid_t] = []
        for w in windows where w.pid != own && !pids.contains(w.pid) { pids.append(w.pid) }
        guard !pids.isEmpty else { return }
        desktopCleared = true
        clearedAt = Date()
        bringBack = nil
        collapseAfterChoice()
        guard Windows.isAllowed else {
            // Hiding is instant and needs no permission.
            let apps = pids.compactMap { NSRunningApplication(processIdentifier: $0) }.filter { !$0.isHidden }
            apps.forEach { $0.hide() }
            bringBack = { apps.reversed().forEach { $0.unhide() } }
            say(apps.count == 1 ? "1 app hidden" : "\(apps.count) apps hidden", undo: { [weak self] in self?.toggleDesktop() })
            return
        }
        let onScreen = Set(windows.map(\.id))
        DispatchQueue.global(qos: .userInteractive).async {
            // One list per app, front app first.
            let perApp = Windows.eachAtOnce(pids) { Windows.minimizeAll(pid: $0, onScreen: onScreen) }
            Task { @MainActor [weak self] in
                guard let self, self.desktopCleared, self.bringBack == nil else { return }
                guard perApp.contains(where: { !$0.isEmpty }) else { return self.forgetClearedDesktop() }
                let n = perApp.joined().count
                self.say(n == 1 ? "1 window put away" : "\(n) windows put away", undo: { [weak self] in self?.toggleDesktop() })
                self.bringBack = {
                    // Everything but the front app at once, then the front app,
                    // so it lands on top again.
                    let rest = Array(perApp.dropFirst())
                    let front = perApp.first ?? []
                    DispatchQueue.global(qos: .userInteractive).async {
                        DispatchQueue.concurrentPerform(iterations: rest.count) { Windows.unminimize(rest[$0]) }
                        Windows.unminimize(front)
                    }
                }
            }
        }
    }

    private func forgetClearedDesktop() {
        bringBack = nil
        desktopCleared = false
    }

    // MARK: Running apps

    private func observeWorkspace() {
        let nc = NSWorkspace.shared.notificationCenter
        let names: [Notification.Name] = [
            NSWorkspace.didLaunchApplicationNotification,
            NSWorkspace.didTerminateApplicationNotification,
            NSWorkspace.didActivateApplicationNotification,
            // 9a: hiding an app puts its windows away.
            NSWorkspace.didHideApplicationNotification,
            NSWorkspace.didUnhideApplicationNotification,
        ]
        for name in names {
            nc.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    // Bringing an app forward yourself (not the shuffle right
                    // after clearing) means the desktop is in use again.
                    if note.name == NSWorkspace.didActivateApplicationNotification, self.desktopCleared,
                       Date().timeIntervalSince(self.clearedAt) > 1.5,
                       let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                       app.bundleIdentifier != "com.apple.finder" {
                        self.forgetClearedDesktop()
                    }
                    self.refreshRunning()
                }
            }
        }
        // macOS can still report the old Space, or windows mid-animation, right
        // when it says the Space changed. Check now, then twice more as it settles.
        nc.addObserver(forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.forgetClearedDesktop()
                self?.reloadLayout()
                for delay in [0.25, 0.8] {
                    DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                        MainActor.assumeIsolated { self?.reloadLayout() }
                    }
                }
            }
        }
    }

    func refreshRunning() {
        var map: [String: NSRunningApplication] = [:]
        for a in NSWorkspace.shared.runningApplications where a.activationPolicy == .regular {
            if let p = a.bundleURL?.path { map[pathKey(p)] = a }
        }
        running = map
        frontKey = NSWorkspace.shared.frontmostApplication?.bundleURL.map { pathKey($0.path) }
        recentKeys = DockLayout.updatedRecent(recentKeys, front: frontKey, running: Array(map.keys))
        if let front = frontKey { noteUsed(front) }
        // Bringing an app forward can move you to its Space: recheck it all.
        reloadLayout()
    }

    // MARK: Recently used

    /// When each app was last in front, for search ranking. Saved on this Mac only.
    private(set) var lastUsed: [String: Double] =
        UserDefaults.standard.dictionary(forKey: "lastUsed") as? [String: Double] ?? [:]

    private func noteUsed(_ key: String) {
        let now = Date().timeIntervalSinceReferenceDate
        // Skip the write when it's the same app again within a minute.
        if let last = lastUsed[key], now - last < 60 { return }
        lastUsed[key] = now
        UserDefaults.standard.set(lastUsed, forKey: "lastUsed")
    }

    // MARK: App switcher

    /// Running apps' keys, most recently in front first. Kept in memory only.
    private(set) var recentKeys: [String] = []
    /// The switcher's list while it's showing, nil otherwise.
    @Published private(set) var switcherApps: [AppRef]?
    @Published var switcherIndex = 0 {
        didSet { if switcherIndex != oldValue { switcherWindow = nil } }
    }
    /// A window of the selected app picked with ` or the arrows; nil for the app itself.
    @Published var switcherWindow: Int?
    /// The windows listed under each app while switching (apps with two or
    /// more on this desktop, as in the dock). Taken when the switcher opens.
    @Published private(set) var switcherWindows: [String: [WindowItem]] = [:]
    var isSwitching: Bool { switcherApps != nil }
    /// Set by `AppSwitcher`: a click on a switcher row picks it.
    var pickSwitcherRow: ((Int, Int?) -> Void)?

    /// Shows running apps, most recent first, with the previous app selected
    /// (the one a single tap of Tab switches back to). False if nothing is open.
    func beginSwitcher(backwards: Bool) -> Bool {
        let open = running.map { key, app in
            AppRef(path: app.bundleURL?.path ?? key, name: app.localizedName ?? AppRef.displayName(key))
        }
        let apps = DockLayout.switcherOrder(open, recent: recentKeys)
        guard !apps.isEmpty else { return false }
        switcherWindows = allWindows.filter { key, list in list.count >= 2 && apps.contains { $0.key == key } }
        switcherApps = apps
        switcherHints = DockLayout.hints(entries: [], open: apps, reserved: Self.switcherActionKeys)
        switcherIndex = backwards ? apps.count - 1 : min(1, apps.count - 1)
        switcherWindow = nil
        return true
    }

    /// Tab and ⇧Tab: app to app, skipping windows.
    func moveSwitcher(_ delta: Int) {
        guard let n = switcherApps?.count, n > 0 else { return }
        switcherIndex = (switcherIndex + delta + n) % n
        switcherWindow = nil
    }

    private var switcherWindowCounts: [Int] {
        (switcherApps ?? []).map { switcherWindows[$0.key]?.count ?? 0 }
    }

    /// ↓ and ↑: row by row, windows included.
    func stepSwitcherRow(_ delta: Int) {
        guard isSwitching else { return }
        let to = DockLayout.stepRow(app: switcherIndex, window: switcherWindow, by: delta, windowCounts: switcherWindowCounts)
        switcherIndex = to.app
        switcherWindow = to.window
    }

    /// `: the selected app's windows in turn.
    func cycleSwitcherWindow() {
        guard let apps = switcherApps, apps.indices.contains(switcherIndex) else { return }
        let count = switcherWindows[apps[switcherIndex].key]?.count ?? 0
        switcherWindow = DockLayout.cycleWindow(switcherWindow, count: count)
    }

    /// Hides the switcher, switching to the selected app if `confirm`.
    /// Rule 19: the switcher's pick is in a group or open layout: bring that
    /// back, as a click on its heading does, with the pick in front.
    private func bringBackArrangement(window: WindowItem?, app: AppRef) -> Bool {
        let ids: [CGWindowID]
        if let window {
            ids = [window.id]
        } else {
            let all = allWindows[app.key] ?? []
            ids = (all.filter { !$0.minimized } + all.filter(\.minimized)).map(\.id)
        }
        let groups = looseGroups.map { g in
            (id: g.id, frames: keptGroups.first { $0.id == g.id }?.frames
                ?? Dictionary(g.members.map { ($0.windowID, $0.frame) }, uniquingKeysWith: { a, _ in a }))
        }
        let layouts = layoutCards.compactMap { id, _ in openLayouts[id].map { (id: id.uuidString, frames: $0.frames) } }
        switch SwitchBack.choose(windows: ids, groups: groups, layouts: layouts, frames: snaps.currentFrames) {
        case .group(let gid, let w)?:
            guard let g = looseGroups.first(where: { $0.id == gid }),
                  let m = g.members.first(where: { $0.windowID == w }) else { return false }
            reveal(g, focusing: m.pid)
            raiseAfter(w, pid: m.pid)
            picked(pick(), keep: Set(g.members.map(\.windowID)), name: g.names)
            return true
        case .layout(let lid, let w)?:
            guard let entry = layoutEntries.first(where: { $0.id.uuidString == lid }),
                  let m = layoutCards[entry.id]?.members.first(where: { $0.windowID == w }) else { return false }
            openLayout(entry, focusing: m.pid)
            raiseAfter(w, pid: m.pid)
            pickedLayout(entry, pick())
            return true
        case nil:
            return false
        }
    }

    /// The picked window ends in front of its app's other windows.
    private func raiseAfter(_ id: CGWindowID, pid: pid_t) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
            guard let self, let w = self.windowItem(id), !w.minimized else { return }
            let others = self.allWindows.values.joined().filter { $0.pid == pid && $0.id != id }
            guard !others.isEmpty else { return }
            Windows.focus(w)
        }
    }

    func endSwitcher(confirm: Bool) {
        guard let apps = switcherApps else { return }
        let index = switcherIndex
        let window = apps.indices.contains(index)
            ? switcherWindow.flatMap { w in switcherWindows[apps[index].key].flatMap { $0.indices.contains(w) ? $0[w] : nil } }
            : nil
        switcherApps = nil
        switcherHints = [:]
        switcherWindows = [:]
        switcherWindow = nil
        guard confirm, apps.indices.contains(index) else { return }
        if Preferences.shared.switchBack, bringBackArrangement(window: window, app: apps[index]) { return }
        if let window { pickWindow(window) } else { pickApp(apps[index]) }
    }

    /// Q and H quit and hide in the switcher, so no row gets them.
    static let switcherActionKeys: Set<Character> = ["q", "h"]

    /// The switcher's letters, worked out once when it opens, so the letter on
    /// screen is always the key that works. The switcher's keys are registered
    /// from this same map.
    @Published private(set) var switcherHints: [HintTarget: Character] = [:]

    /// Q in the switcher: quits the selected app and takes it off the list.
    /// The switcher stays open, like macOS's.
    func quitSwitcherSelection() {
        guard var apps = switcherApps, apps.indices.contains(switcherIndex) else { return }
        running[apps[switcherIndex].key]?.terminate()
        apps.remove(at: switcherIndex)
        if apps.isEmpty {
            switcherApps = nil
            switcherHints = [:]
            return
        }
        switcherApps = apps
        // Everyone else keeps their letter: the keys already registered still match.
        switcherHints = DockLayout.hints(entries: [], open: apps, reserved: Self.switcherActionKeys, keeping: switcherHints)
        switcherIndex = min(switcherIndex, apps.count - 1)
    }

    /// H in the switcher: hides the selected app. It stays on the list.
    func hideSwitcherSelection() {
        guard let apps = switcherApps, apps.indices.contains(switcherIndex) else { return }
        running[apps[switcherIndex].key]?.hide()
    }

    // MARK: Letter keys

    /// True while ⌥ is held with the dock taking keys: rows show their letters.
    @Published var showHints = false
    /// True while the dock panel takes keyboard input (after ⌥Space or a click in search).
    @Published var panelIsKey = false

    /// The letters on screen while ⌥ is held, frozen when they appear. Pressing
    /// a key uses this same map, so it can't land on a different app because
    /// something changed in between (an app opened, Open updated).
    @Published private(set) var frozenHints: [HintTarget: Character]?

    /// One letter per visible row: the frozen ones while showing, else fresh.
    var hints: [HintTarget: Character] {
        frozenHints ?? DockLayout.hints(entries: visibleEntries, open: openNotInDock, listed: listedInClosedFolders)
    }

    /// Freezes the letters, keeping any already on screen.
    func freezeHints() {
        frozenHints = DockLayout.hints(entries: visibleEntries, open: openNotInDock, keeping: frozenHints ?? [:],
                                       listed: listedInClosedFolders)
    }

    func unfreezeHints() { frozenHints = nil }

    /// Opens the app (or toggles the folder) that has this letter. False if none has it.
    func activateHint(_ ch: Character) -> Bool {
        guard let target = hints.first(where: { $0.value == ch })?.key else { return false }
        noteInput()
        switch target {
        case .folder(let id):
            toggle(id)
            // The folder's apps appear and get letters; every letter already showing stays.
            if frozenHints != nil { freezeHints() }
        case .layout(let id):
            guard let entry = entries.first(where: { $0.id == id }) else { return false }
            showHints = false
            clickLayout(entry)
        case .app(let key):
            guard let r = (allDockApps + openNotInDock).first(where: { $0.key == key }) else { return false }
            showHints = false
            pickApp(r)
        }
        return true
    }

    private var iconCache: [String: NSImage] = [:]

    /// The app's icon, cached. Only used when Show app icons is on.
    func icon(for r: AppRef) -> NSImage {
        if let cached = iconCache[r.key] { return cached }
        let icon = Self.bundledIcon(at: r.path) ?? NSWorkspace.shared.icon(forFile: r.path)
        iconCache[r.key] = icon
        return icon
    }

    /// The icon file inside the app itself. Newer macOS draws older icons inside
    /// a gray rounded square, and that frame is added when the system draws the
    /// icon, so the app's own file shows the icon as its maker drew it.
    private static func bundledIcon(at path: String) -> NSImage? {
        guard let bundle = Bundle(path: path),
              var name = bundle.object(forInfoDictionaryKey: "CFBundleIconFile") as? String,
              !name.isEmpty else { return nil }
        if (name as NSString).pathExtension.isEmpty { name += ".icns" }
        guard let url = bundle.resourceURL?.appendingPathComponent(name),
              let image = NSImage(contentsOf: url) else { return nil }
        return image
    }

    func isRunning(_ r: AppRef) -> Bool { running[r.key] != nil }
    func isFront(_ r: AppRef) -> Bool { frontKey == r.key }

    /// Whether an app row's "in front" mark is true of what a click on it
    /// brings forward: not when the app's front window is one in an
    /// arrangement, or when the row stands for a different window.
    func isFrontRow(_ r: AppRef) -> Bool {
        guard isFront(r) else { return false }
        guard let fw = frontWindow else { return true }
        if ownedWindows.contains(fw) { return false }
        if let sole = soleWindow[r.key] { return sole.id == fw }
        return true
    }

    /// Which member of a card is in front: the window itself when it's one
    /// of the card's, else (a window not shown yet) its app.
    func frontMember(of g: SnapGroup) -> Int? {
        if g.minimized { return nil }
        if let fw = frontWindow, let i = g.members.firstIndex(where: { $0.windowID == fw }) { return i }
        if let fw = frontWindow, windowItem(fw) != nil { return nil }
        return g.members.firstIndex { $0.app.key == frontKey }
    }

    var allDockApps: [AppRef] {
        entries.flatMap { $0.isFolder ? $0.children.compactMap(\.app) : [$0.app].compactMap { $0 } }
    }

    func isInDock(_ r: AppRef) -> Bool { allDockApps.contains { $0.key == r.key } }

    func folderName(of r: AppRef) -> String? {
        entries.first { $0.isFolder && $0.children.contains { $0.app?.key == r.key } }?.title
    }

    /// Running apps that aren't pinned, on any Space. Search uses these.
    var allOpenNotInDock: [AppRef] {
        let inDock = Set(allDockApps.map(\.key))
        return running.compactMap { key, app -> AppRef? in
            guard !inDock.contains(key) else { return nil }
            return AppRef(path: app.bundleURL?.path ?? key, name: app.localizedName ?? AppRef.displayName(key))
        }
        .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    /// The Open section: running apps that aren't pinned and have a window on
    /// this Space, plus the app in front. With one shared pinned list, all of them.
    /// The Open section as drawn: held while the pointer is on the dock (7a).
    var openNotInDock: [AppRef] {
        let live = liveOpenNotInDock
        if rowsHeld, let shown = shownOpen, RowHold.shape(shown) != RowHold.shape(live) { return shown }
        shownOpen = live
        return live
    }

    private var liveOpenNotInDock: [AppRef] {
        let all = allOpenNotInDock.filter { !groupedKeys.contains($0.key) }
        guard layoutKey != "shared" else { return all }
        let withPIDs = all.compactMap { r in running[r.key].map { (app: r, pid: $0.processIdentifier) } }
        return DockLayout.onThisSpace(withPIDs, onScreen: onSpacePIDs.union(minimizedPIDs))
    }

    // MARK: Snapped groups

    /// Snapped windows on this Space, each group shown as one row.
    @Published private(set) var snapGroups: [SnapGroup] = []
    /// Apps in a group: they leave their usual place while it lasts.
    @Published private(set) var groupedKeys: Set<String> = []
    private let snaps = SnapTracker()
    private let seams = SeamHandles()

    /// The pinned list as drawn: without apps that are in a group.
    /// Layouts that aren't out are on their shelf instead.
    var visibleEntries: [DockEntry] {
        DockLayout.hiding(groupedKeys, in: entries).filter {
            $0.layout == nil || layoutCards[$0.id] != nil || renamingID == $0.id
        }
    }

    private func setUpSnapGroups() {
        snaps.apps = { [weak self] in
            guard let self else { return [:] }
            var out: [pid_t: AppRef] = [:]
            for (key, app) in self.running {
                out[app.processIdentifier] = AppRef(path: app.bundleURL?.path ?? key,
                                                    name: app.localizedName ?? AppRef.displayName(key))
            }
            return out
        }
        snaps.onChange = { [weak self] groups in
            guard let self else { return }
            self.snapGroups = groups
            self.recompose()
            // Which windows are free under their apps changed: read them fresh.
            self.refreshWindows()
        }
        snaps.onCheck = { [weak self] in self?.recompose() }
        seams.groups = { [weak self] in self?.snapGroups ?? [] }
        seams.frames = { [weak self] g in self?.snaps.frames(of: g) ?? [:] }
        seams.didResize = { [weak self] frames in
            frames.forEach { self?.snaps.note($0.key, frame: $0.value) }
        }
        Preferences.shared.$snapGroups.combineLatest(Preferences.shared.$accessibilityAllowed)
            .receive(on: RunLoop.main)
            .sink { [weak self] on, allowed in
                if on && allowed {
                    self?.snaps.start()
                    self?.seams.start()
                } else {
                    self?.snaps.stop()
                    self?.seams.stop()
                }
            }
            .store(in: &bag)
    }

    /// Brings every window of the group forward together, the app you were
    /// in (if it's one of them) last, so it keeps the keyboard. Already on top
    /// of everything, it only hands that app the keyboard: clicking again
    /// changes nothing on screen.
    func reveal(_ g: SnapGroup, focusing chosen: pid_t? = nil) {
        if Cover.shared.hold({ [weak self] in self?.reveal(g, focusing: chosen) }) { return }
        pickedAt = Date()
        // A click while the last one is still bringing them forward.
        if let until = revealing[g.id], until > Date() { return }
        revealing[g.id] = Date().addingTimeInterval(0.45)
        let ids = Set(g.members.map(\.windowID))
        let frontPID = NSWorkspace.shared.frontmostApplication?.processIdentifier
        let last = chosen ?? g.members.first { $0.pid == frontPID }?.pid ?? g.members[0].pid
        defer { collapseAfterChoice() }

        let own = ProcessInfo.processInfo.processIdentifier
        let topmost = Array(Spaces.realWindows(Spaces.screenWindows())
            .filter { $0.pid != own && $0.alpha > 0.01 }
            .prefix(ids.count))
        // Already in front and in place: only the keyboard moves.
        let inPlace = g.members.allSatisfy { m in
            topmost.first { $0.id == m.windowID }.map { Ownership.near($0.bounds, m.frame) } ?? false
        }
        if !g.minimized && Set(topmost.map(\.id)) == ids && inPlace {
            if frontPID != last { Windows.bringForward(pid: last, allWindows: false) }
            return
        }

        // Back as it was (BEHAVIOUR.md 2b): out of the Dock, back in place, forward.
        holdArrangements()
        let cover = Cover.shared.begin()
        let members = g.members
        for m in members { visiting[m.windowID] = nil }
        let box = UndoBox()
        if members.count > 1 { say("\(layoutEntries.first { layoutCards[$0.id]?.id == g.id }?.title ?? g.names) brought back", undo: box.restore) }
        let away = Set(members.filter { !snaps.isShowing($0.windowID) }.map(\.windowID))
        DispatchQueue.global(qos: .userInteractive).async {
            let found = members.compactMap { m in
                Windows.element(pid: m.pid, windowID: m.windowID).map { (member: m, pid: m.pid, window: $0) }
            }
            found.forEach { box.add(WindowBefore.read(pid: $0.pid, id: $0.member.windowID, element: $0.window)) }
            found.filter { away.contains($0.member.windowID) }.forEach { Windows.setMinimized($0.window, false) }
            let toPlace = found.filter { $0.member.frame.width > 0 }
            Windows.place(toPlace.map { (pid: $0.pid, window: $0.window, frame: $0.member.frame) })
            let moved = toPlace.map { ($0.member.windowID, $0.member.frame) }
            let raise = found.map { (pid: $0.pid, window: $0.window) }
            Task { @MainActor [weak self] in
                Cover.shared.end(cover, settle: away.isEmpty ? 0.1 : 0.32)
                guard let self else { return }
                for (id, frame) in moved { self.snaps.note(id, frame: frame) }
                self.holdArrangements()
                self.raiseTogether(raise, last: last)
                self.recheckGroupsSoon()
            }
        }
    }

    /// Brings windows of several apps forward together: the other apps once
    /// each (no retry, which would pull one back over the next), then `last`'s,
    /// made sure of, so it ends up in front with the keyboard.
    private func raiseTogether(_ found: [(pid: pid_t, window: AXUIElement)], last: pid_t) {
        var others: [pid_t] = []
        for f in found where f.pid != last && !others.contains(f.pid) { others.append(f.pid) }
        for pid in others {
            found.filter { $0.pid == pid }.map(\.window).forEach(Windows.raise)
            if let app = NSRunningApplication(processIdentifier: pid) { Windows.activate(app, allWindows: false) }
        }
        let lastWindows = found.filter { $0.pid == last }.map(\.window)
        DispatchQueue.main.asyncAfter(deadline: .now() + (others.isEmpty ? 0 : 0.05)) {
            lastWindows.forEach(Windows.raise)
            Windows.bringForward(pid: last, allWindows: false) { lastWindows.forEach(Windows.raise) }
        }
    }

    // MARK: Saved layouts

    /// Saves a group's windows as a layout at the top of the dock, and opens
    /// its name for editing.
    func saveLayout(_ g: SnapGroup) {
        let entry = DockEntry(folderName: Layouts.suggestedName(g.members.map(\.app)), layout: layout(of: g))
        // In the group's own place.
        var at = 0
        let items = dockItems
        if let g = items.firstIndex(of: .group(g.id)),
           case .entry(let above)? = items[..<g].last(where: { if case .entry = $0 { return true } else { return false } }),
           let i = entries.firstIndex(where: { $0.id == above }) {
            at = i + 1
        }
        entries.insert(entry, at: at)
        beginRename(entry.id)
    }

    /// Makes a layout hold where a group's windows are now, keeping its name and place.
    func updateLayout(_ id: UUID, from g: SnapGroup) {
        guard let i = entries.firstIndex(where: { $0.id == id }) else { return }
        entries[i].layout = layout(of: g)
    }

    private func layout(of g: SnapGroup) -> SavedLayout {
        let area = Layouts.usableArea()
        return SavedLayout(slots: g.members.map { m in
            SavedLayout.Slot(app: m.app, frame: Layouts.fraction(m.frame, in: area), title: windowTitle(m.windowID))
        })
    }

    var layoutEntries: [DockEntry] { entries.filter { $0.layout != nil } }

    /// 4h: windows turned down for a layout.
    private var declinedAdoption: [UUID: Set<CGWindowID>] = [:]

    /// 4h: windows offered to open layouts, as the card shows them.
    @Published private(set) var layoutOffers: [UUID: [CGWindowID]] = [:]

    /// Names of the offered windows' apps.
    func offerNames(_ id: UUID) -> String {
        (layoutOffers[id] ?? []).compactMap { w in allWindows.values.joined().first { $0.id == w }?.pid }
            .compactMap { NSRunningApplication(processIdentifier: $0)?.localizedName }.joined(separator: ", ")
    }

    /// "Add": the offered windows join the open layout, where they are now.
    func acceptOffer(_ id: UUID) {
        guard var o = openLayouts[id], let extra = layoutOffers[id] else { return }
        var next = (o.slots.keys.max() ?? -1) + 1
        for w in extra { o.slots[next] = w; next += 1 }
        for w in o.windows { if let f = snaps.currentFrames[w] { o.frames[w] = f } }
        openLayouts[id] = o
        layoutOffers[id] = nil
        refreshWindowsSoon()
    }

    /// "Not now": they aren't offered again.
    func declineOffer(_ id: UUID) {
        declinedAdoption[id, default: []].formUnion(layoutOffers[id] ?? [])
        layoutOffers[id] = nil
        refreshWindowsSoon()
    }

    /// The open layout this group is that layout plus more windows, if any:
    /// "Add to layout" in its menu (4h).
    func layoutGrown(into g: SnapGroup) -> DockEntry? {
        let own = Set(g.members.map(\.windowID))
        return layoutEntries.first { e in
            guard let o = openLayouts[e.id] else { return false }
            let w = Set(o.windows)
            return w.isSubset(of: own) && w.count < own.count
        }
    }

    /// Adds a group's other windows to the open layout it grew from.
    func addToLayout(_ g: SnapGroup, _ id: UUID) {
        guard var o = openLayouts[id] else { return }
        let have = Set(o.windows)
        var next = (o.slots.keys.max() ?? -1) + 1
        for m in g.members where !have.contains(m.windowID) {
            o.slots[next] = m.windowID
            next += 1
        }
        for m in g.members { o.frames[m.windowID] = m.frame }
        declinedAdoption[id] = nil
        openLayouts[id] = o
        refreshWindowsSoon()
    }

    /// The saved layout this group is arranged as, if any: the card then
    /// goes by its name.
    func layoutShown(by g: SnapGroup) -> DockEntry? {
        let area = Layouts.usableArea()
        let windows = g.members.map { (app: $0.app, frame: $0.frame) }
        return layoutEntries.first { Layouts.matches($0.layout!, windows: windows, area: area) }
    }

    // MARK: Where each window shows (docs/BEHAVIOUR.md, rules 1 and 4)

    private var openLayouts: [UUID: Ownership.OpenLayout] = [:]
    private var closedByHand: Set<UUID> = []
    /// Groups remembered once formed (BEHAVIOUR.md 3d).
    private var keptGroups: [Ownership.Kept] = []
    /// Just after bringing an arrangement back, nothing ends (4g).
    private var arrangementsHoldUntil = Date.distantPast

    private func holdArrangements() { arrangementsHoldUntil = Date().addingTimeInterval(2.5) }

    /// Each open layout as one card, in the layout's place (rule 4c).
    @Published private(set) var layoutCards: [UUID: SnapGroup] = [:]
    /// Groups shown as their own card, at the top.
    @Published private(set) var looseGroups: [SnapGroup] = []
    /// Windows at home in a card: not listed under their apps (rule 1a).
    private var ownedWindows: Set<CGWindowID> = []

    private func noteLayoutOpened(_ id: UUID, slots: [Int: CGWindowID], frames: [CGWindowID: CGRect]) {
        guard !slots.isEmpty else { return }
        openLayouts[id] = Ownership.OpenLayout(id: id, slots: slots, frames: frames, since: Date())
        closedByHand.remove(id)
        recompose()
    }

    /// Closes an open layout by hand (rule 4d); it stays closed while its
    /// windows are still arranged (4f).
    func closeLayout(_ id: UUID) {
        let windows = openLayouts[id]?.windows ?? []
        // Worked out before it closes: after, they'd look loose where they are.
        var elsewhere = Set(keptGroups.flatMap(\.windows))
        for (other, o) in openLayouts where other != id { elsewhere.formUnion(o.windows) }
        let home = homeMoves(windows, elsewhere: elsewhere)
        openLayouts[id] = nil
        closedByHand.insert(id)
        recompose()
        sendHome(home)
    }

    // MARK: One window on its own (2b', 3e)

    /// Windows shown on their own by the dock, and where it put them.
    private var visiting: [CGWindowID: CGRect] = [:]
    /// When each started: on its way there, it isn't where the dock put it yet.
    private var visitingSince: [CGWindowID: Date] = [:]

    /// 2b': only this window comes out and forward: to its place in the
    /// arrangement, or to its own spot (then it's visiting, 3e).
    private func showOne(_ m: SnapGroup.Member, place: CGRect) {
        if Cover.shared.hold({ [weak self] in self?.showOne(m, place: place) }) { return }
        noteInput()
        pickedAt = Date()
        let id = m.windowID
        let onOwn = Preferences.shared.memberClick == .onOwn
        let target = onOwn ? (ownSpots[id] ?? place) : place
        let away = !snaps.isShowing(id)
        // Already in front, there: "Click again to minimize" minimizes just it.
        if minimizesOnClick(id: "w\(id)", showing: isShowing(windows: [id], pids: [m.pid], minimized: away, frames: [id: target])) {
            if let w = windowItem(id) { minimize(w) }
            return
        }
        if target != place {
            visiting[id] = target
            visitingSince[id] = Date()
        } else {
            visiting[id] = nil
        }
        holdArrangements()
        let cover = Cover.shared.begin()
        DispatchQueue.global(qos: .userInteractive).async {
            guard let e = Windows.element(pid: m.pid, windowID: id) else {
                Task { @MainActor in Cover.shared.end(cover) }
                return
            }
            if Windows.isMinimized(e) {
                Windows.setMinimized(e, false)
            }
            if target.width > 0 { Windows.place([(pid: m.pid, window: e, frame: target)]) }
            Task { @MainActor [weak self] in
                Cover.shared.end(cover, settle: away ? 0.32 : 0.1)
                guard let self else { return }
                if target.width > 0 { self.snaps.note(id, frame: target) }
                self.holdArrangements()
                Windows.raise(e)
                Windows.bringForward(pid: m.pid, allWindows: false) { Windows.raise(e) }
                self.recheckGroupsSoon()
                self.refreshWindowsSoon()
            }
        }
        collapseAfterChoice()
    }

    // MARK: Own spots (rule 18a, 18b)

    // MARK: Memory on disk (rule 18c–18e)

    private var memoryURL: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("VerticalDock/window-memory.json")
    }
    /// What was saved last time, until it's been matched to windows.
    private var savedMemory: MemoryFile?
    private var memoryLoaded = false
    private var memorySaveSoon = false
    private var lastMemoryData: Data?
    /// How each window is recognised (its app and title), as last seen.
    private var fingerprints: [CGWindowID: Fingerprint] = [:]
    private var dormantSpots: [DormantSpot] = []
    /// Each layout's last arrangement, by slot (18c).
    private var layoutLast: [UUID: [Int: CGRect]] = [:]

    /// Something to remember changed: saved a moment later (18d).
    private func memoryChanged() {
        guard memoryLoaded, !memorySaveSoon else { return }
        memorySaveSoon = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
            MainActor.assumeIsolated {
                self?.memorySaveSoon = false
                self?.saveMemory()
            }
        }
    }

    private func readMemory() {
        savedMemory = (try? Data(contentsOf: memoryURL)).flatMap { try? JSONDecoder().decode(MemoryFile.self, from: $0) }
    }

    /// Once windows are known: takes back what still matches (18d).
    private func applyMemory() {
        guard !memoryLoaded else { return }
        memoryLoaded = true
        guard let m = savedMemory else { return }
        savedMemory = nil
        var byPID: [pid_t: String] = [:]
        for (key, app) in running { byPID[app.processIdentifier] = key }
        var appNow: [CGWindowID: String] = [:]
        for w in Spaces.screenWindows(onScreenOnly: false) { if let k = byPID[w.pid] { appNow[w.id] = k } }
        let saved = Dictionary(m.windows.compactMap { k, v in CGWindowID(k).map { ($0, v) } }, uniquingKeysWith: { a, _ in a })
        let same = MemoryMatch.same(saved: saved, appNow: appNow)
        func ids<T>(_ d: [String: T]) -> [CGWindowID: T] {
            Dictionary(d.compactMap { k, v in CGWindowID(k).map { ($0, v) } }, uniquingKeysWith: { a, _ in a })
        }
        let now = Date()
        dormantSpots = MemoryMatch.prune(m.dormant, now: now)
        var spots = ownSpots
        for (w, frame) in ids(m.spots) {
            if same.contains(w) { spots[w] = frame }
            else if let print = saved[w] { dormantSpots.append(DormantSpot(print: print, frame: frame, seen: now)) }
        }
        ownSpots = spots
        for g in m.groups where g.windows.allSatisfy(same.contains) && !keptGroups.contains(where: { $0.id == g.id }) {
            keptGroups.append(Ownership.Kept(id: g.id, windows: g.windows, frames: ids(g.frames)))
        }
        for o in m.open where openLayouts[o.layout] == nil {
            let slots = Dictionary(o.slots.compactMap { k, v in Int(k).map { ($0, v) } }, uniquingKeysWith: { a, _ in a })
            guard !slots.isEmpty, slots.values.allSatisfy(same.contains) else { continue }
            openLayouts[o.layout] = Ownership.OpenLayout(id: o.layout, slots: slots, frames: ids(o.frames), since: now)
        }
        for (w, date) in ids(m.later) where same.contains(w) { laterWindows[w] = date }
        for (k, v) in m.layoutLast {
            guard let id = UUID(uuidString: k) else { continue }
            layoutLast[id] = Dictionary(v.compactMap { s, f in Int(s).map { ($0, f) } }, uniquingKeysWith: { a, _ in a })
        }
        holdArrangements()
    }

    /// Learns how windows are recognised; a new window like a gone one gets
    /// its spot (18d).
    private func noteFingerprints() {
        for (key, list) in allWindows {
            for w in list {
                let print = Fingerprint(app: key, title: w.title)
                fingerprints[w.id] = print
                if ownSpots[w.id] == nil, let i = MemoryMatch.adopt(print, from: dormantSpots) {
                    ownSpots[w.id] = dormantSpots.remove(at: i).frame
                }
            }
        }
    }

    private func saveMemory() {
        let exists = Set(Spaces.screenWindows(onScreenOnly: false).map(\.id))
        let now = Date()
        // Spots of windows that are gone become dormant (18e).
        var spots = ownSpots
        for (w, frame) in ownSpots where !exists.contains(w) {
            spots[w] = nil
            if let print = fingerprints[w] { dormantSpots.append(DormantSpot(print: print, frame: frame, seen: now)) }
        }
        if spots != ownSpots { ownSpots = spots }
        dormantSpots = MemoryMatch.prune(dormantSpots, now: now)
        // Forget fingerprints of windows gone and no longer needed.
        fingerprints = fingerprints.filter { exists.contains($0.key) }

        func keys<T>(_ d: [CGWindowID: T]) -> [String: T] {
            Dictionary(d.map { (String($0.key), $0.value) }, uniquingKeysWith: { a, _ in a })
        }
        var m = MemoryFile()
        m.spots = keys(spots)
        m.dormant = dormantSpots
        m.groups = keptGroups.map { .init(id: $0.id, windows: $0.windows, frames: keys($0.frames)) }
        m.open = openLayouts.values.map { o in
            .init(layout: o.id, slots: Dictionary(o.slots.map { (String($0.key), $0.value) }, uniquingKeysWith: { a, _ in a }),
                  frames: keys(o.frames))
        }
        m.layoutLast = Dictionary(layoutLast.map { id, slots in
            (id.uuidString, Dictionary(slots.map { (String($0.key), $0.value) }, uniquingKeysWith: { a, _ in a }))
        }, uniquingKeysWith: { a, _ in a })
        m.later = keys(laterWindows)
        var used = Set(spots.keys).union(laterWindows.keys)
        for g in keptGroups { used.formUnion(g.windows) }
        for o in openLayouts.values { used.formUnion(o.windows) }
        m.windows = keys(fingerprints.filter { used.contains($0.key) })
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(m), data != lastMemoryData else { return }
        lastMemoryData = data
        try? data.write(to: memoryURL, options: .atomic)
    }

    /// Each window's own spot.
    private(set) var ownSpots: [CGWindowID: CGRect] = [:] { didSet { memoryChanged() } }

    /// Windows in an arrangement now: groups (remembered or just snapped),
    /// open layouts, and the Later shelf.
    private var arrangedWindows: Set<CGWindowID> {
        var all = Set(keptGroups.flatMap(\.windows))
        all.formUnion(openLayouts.values.flatMap(\.windows))
        all.formUnion(snapGroups.flatMap { $0.members.map(\.windowID) })
        all.formUnion(laterWindows.keys)
        return all
    }

    /// Spots a window had before its latest one, newest last.
    private var spotHistory: [CGWindowID: [CGRect]] = [:]
    /// Windows that were in an arrangement at the last look.
    private var lastArranged: Set<CGWindowID>?

    private func learnOwnSpots() {
        let holding = NSEvent.pressedMouseButtons != 0 || Date() < arrangementsHoldUntil
        let arranged = arrangedWindows
        var learned = OwnSpots.learn(ownSpots, current: snaps.currentFrames, arranged: arranged,
                                     settling: snaps.settling(), holding: holding)
        OwnSpots.remember(replaced: ownSpots, by: learned, in: &spotHistory)
        // A window that just joined an arrangement: its latest spot may be
        // the snap itself. Not one that came out on its own (visiting).
        if let before = lastArranged {
            let joined = arranged.subtracting(before).subtracting(visiting.keys)
            learned = OwnSpots.uncontaminate(entering: joined, spots: learned, current: snaps.currentFrames, history: &spotHistory)
        }
        lastArranged = arranged
        if learned != ownSpots { ownSpots = learned }
    }

    /// A window shown on its own and edited there keeps its new size and
    /// place: they become its spot, and it goes on visiting from there.
    private func trackVisitingEdits() {
        guard !visiting.isEmpty, NSEvent.pressedMouseButtons == 0 else { return }
        let edited = OwnSpots.edited(
            visiting: visiting, current: snaps.currentFrames, settling: snaps.settling(),
            arrivedBy: { [visitingSince] w in visitingSince[w].map { Date().timeIntervalSince($0) < 3 } ?? false },
            places: { [keptGroups, openLayouts] w in
                keptGroups.compactMap { $0.frames[w] } + openLayouts.values.compactMap { $0.frames[w] }
            })
        guard !edited.isEmpty else { return }
        var spots = ownSpots
        for (w, frame) in edited { spots[w] = frame; visiting[w] = frame }
        OwnSpots.remember(replaced: ownSpots, by: spots, in: &spotHistory)
        ownSpots = spots
    }

    /// 18b: where windows go when what they were in is closed, worked out
    /// before it closes. `elsewhere`: windows in another arrangement. Holds
    /// learning, so their place in the arrangement doesn't become their spot.
    private func homeMoves(_ windows: [CGWindowID], elsewhere: Set<CGWindowID>) -> [(window: CGWindowID, frame: CGRect)] {
        holdArrangements()
        return OwnSpots.returning(windows, spots: ownSpots, current: snaps.currentFrames,
                                  stillArranged: elsewhere.union(laterWindows.keys))
    }

    private func sendHome(_ moves: [(window: CGWindowID, frame: CGRect)]) {
        guard !moves.isEmpty else { return }
        let items = moves.compactMap { m in snaps.members([m.window]).first.map { (pid: $0.pid, id: m.window, frame: m.frame) } }
        let cover = Cover.shared.begin()
        DispatchQueue.global(qos: .userInteractive).async {
            let found = items.compactMap { i in
                Windows.element(pid: i.pid, windowID: i.id).map { (pid: i.pid, window: $0, frame: i.frame) }
            }
            Windows.place(found)
            Task { @MainActor [weak self] in
                Cover.shared.end(cover, settle: 0.1)
                guard let self else { return }
                for i in items { self.snaps.note(i.id, frame: i.frame) }
                self.recheckGroupsSoon()
            }
        }
    }

    /// Works out where every window shows, through `Ownership.compose`, and
    /// publishes the answer. Runs at every group check and window refresh.
    func recompose() {
        var input = Ownership.Input()
        input.layouts = layoutEntries.map(\.id)
        input.open = openLayouts
        input.closedByHand = closedByHand
        input.now = Date()
        let area = Layouts.usableArea()
        for g in snapGroups {
            let windows = g.members.map { (id: $0.windowID, app: $0.app, frame: $0.frame) }
            for e in layoutEntries where input.arranged[e.id] == nil {
                if let slots = Layouts.assign(e.layout!, windows: windows, area: area) { input.arranged[e.id] = slots; break }
            }
        }
        input.kept = keptGroups
        input.holdUntil = arrangementsHoldUntil
        input.declined = declinedAdoption
        input.mouseDown = NSEvent.pressedMouseButtons != 0
        input.current = snaps.currentFrames
        input.settling = snaps.settling()
        input.snapped = snapGroups.map { g in
            Ownership.Group(id: g.id, windows: g.members.map(\.windowID),
                            frames: Dictionary(g.members.map { ($0.windowID, $0.frame) }, uniquingKeysWith: { a, _ in a }))
        }

        // Each app's windows here: from Accessibility where read (exact),
        // else from the window server.
        var byPID: [pid_t: String] = [:]
        for (key, app) in running { byPID[app.processIdentifier] = key }
        for w in Spaces.windowsOnThisSpace() where w.alpha > 0.01 {
            if let key = byPID[w.pid] { input.appWindows[key, default: []].append(w.id) }
        }
        for (key, list) in allWindows { input.appWindows[key] = list.map(\.id) }

        // Windows in groups and open layouts: whose, and where.
        var members: [CGWindowID: SnapGroup.Member] = [:]
        for g in snapGroups { for m in g.members { members[m.windowID] = m } }
        let interest = openLayouts.values.flatMap(\.windows) + keptGroups.flatMap(\.windows)
        for m in snaps.members(interest) where members[m.windowID] == nil { members[m.windowID] = m }
        input.appOf = members.mapValues(\.app.key)
        input.exists = Set(members.keys)
        input.here = Set(members.keys.filter(snaps.isOnThisSpace))
        input.away = Set(members.keys.filter { !snaps.isShowing($0) })

        trackVisitingEdits()
        input.visiting = visiting
        // 15: the Later shelf's windows: whose, whether still there, whether away.
        input.later = laterWindows
        if !laterWindows.isEmpty {
            let all = Set(Spaces.screenWindows(onScreenOnly: false).map(\.id))
            for w in laterWindows.keys {
                guard all.contains(w) else { continue }
                input.exists.insert(w)
                input.here.insert(w)
                if let (key, item) = allWindows.lazy.compactMap({ k, list in list.first { $0.id == w }.map { (k, $0) } }).first {
                    input.appOf[w] = key
                    if isAway(item) { input.away.insert(w) }
                }
            }
        }

        let out = Ownership.compose(input)
        defer {
            learnOwnSpots()
            memoryChanged()
        }
        // 18c: each open layout's arrangement, by slot.
        for o in out.open.values {
            let bySlot = Dictionary(o.slots.compactMap { slot, w in o.frames[w].map { (slot, $0) } }, uniquingKeysWith: { a, _ in a })
            if !bySlot.isEmpty, layoutLast[o.id] != bySlot { layoutLast[o.id] = bySlot }
        }
        laterWindows = out.laterSince
        // A window still on its way stays visiting for a few seconds (3e).
        var stillVisiting = out.visiting
        for (w, since) in visitingSince {
            if Date().timeIntervalSince(since) < 3, let spot = visiting[w] { stillVisiting[w] = spot }
            else { visitingSince[w] = nil }
        }
        visiting = stillVisiting
        show(\.laterShelf, out.later.compactMap(windowItem), name: "later") { $0.map(\.id) }
        openLayouts = out.open
        if out.offers != layoutOffers { layoutOffers = out.offers }
        noteSession()
        closedByHand = out.closedByHand
        keptGroups = out.kept
        ownedWindows = out.owned

        var cards: [UUID: SnapGroup] = [:]
        for (id, windows) in out.cards {
            let list = windows.compactMap { members[$0] }
            cards[id] = SnapGroup(members: list, minimized: list.allSatisfy { !snaps.isShowing($0.windowID) })
        }
        show(\.layoutCards, cards, name: "cards", shape: RowHold.shape)
        // Each remembered group, drawn where it puts its windows.
        let loose = out.looseGroups.compactMap { id -> SnapGroup? in
            guard let k = out.kept.first(where: { $0.id == id }) else { return nil }
            let list = k.windows.filter(input.here.contains).compactMap { w -> SnapGroup.Member? in
                guard let m = members[w] else { return nil }
                return SnapGroup.Member(windowID: w, pid: m.pid, app: m.app, frame: k.frames[w] ?? m.frame)
            }
            guard !list.isEmpty else { return nil }
            return SnapGroup(members: list, minimized: list.allSatisfy { !snaps.isShowing($0.windowID) }, key: k.id)
        }
        show(\.looseGroups, loose, name: "groups", shape: RowHold.shape)
        show(\.groupedKeys, out.hiddenApps, name: "grouped") { $0 }
        showFreeWindows()
    }

    /// What's remembered, for DebugChannel.
    func debugState() -> String {
        let r = DebugChannel.r
        var out = ""
        out += "snapped: " + snapGroups.map { g in "{" + g.members.map { "\($0.windowID)\(r($0.frame))" }.joined(separator: " ") + "}" }.joined(separator: " ") + "\n"
        for k in keptGroups { out += "group \(k.id): " + k.windows.map { "\($0)\(k.frames[$0].map(r) ?? "?")" }.joined(separator: " ") + "\n" }
        for e in layoutEntries {
            if let o = openLayouts[e.id] {
                out += "layout \(e.title) OPEN: " + o.windows.map { "\($0)\(o.frames[$0].map(r) ?? "?")" }.joined(separator: " ") + "\n"
            } else {
                out += "layout \(e.title) closed\n"
            }
        }
        out += "cards: " + layoutCards.map { id, g in (layoutEntries.first { $0.id == id }?.title ?? "?") + "=" + g.members.map { "\($0.windowID)" }.joined(separator: ",") }.joined(separator: " ")
        out += "  loose: " + looseGroups.map(\.id).joined(separator: " ")
        let watched = Set(keptGroups.flatMap(\.windows) + openLayouts.values.flatMap(\.windows))
        out += "\nnow: " + snaps.currentFrames.filter { watched.contains($0.key) }
            .map { "\($0.key)\(r($0.value))" }.sorted().joined(separator: " ")
        out += "\nback: " + (backTarget.map { "\($0.app) \($0.id) \($0.title)" } ?? "-") + "  front: \(frontWindow ?? 0)"
        out += "\nbadges: " + badges.map { "\(($0.key as NSString).lastPathComponent)=\($0.value)" }.sorted().joined(separator: " ")
        out += "\nspots: " + ownSpots.map { "\($0.key)\(DebugChannel.r($0.value))" }.sorted().joined(separator: " ")
        out += "\nlater: " + laterShelf.map { "\($0.id) \($0.title)" }.joined(separator: ", ")
        out += "\nanswer: " + (answer.map { "\($0.text)\($0.action.map { " [\($0)]" } ?? "")" } ?? "-")
        out += "\nshown open: " + openNotInDock.map(\.name).joined(separator: ",") + "  waiting: " + waiting.keys.sorted().joined(separator: ",")
        out += "\nwindows: " + allWindows.map { "\($0.key)=\($0.value.count)" }.sorted().joined(separator: " ")
        return out
    }

    /// Under each app, only its windows not at home in a card (rule 1a).
    private func showFreeWindows() {
        var lists: [String: [WindowItem]] = [:]
        var sole: [String: WindowItem] = [:]
        var allMinimized: Set<String> = []
        for (key, list) in allWindows {
            let free = list.filter { !ownedWindows.contains($0.id) }
            if free.count >= 2 { lists[key] = free }
            if free.count == 1 { sole[key] = free[0] }
            if !free.isEmpty, free.allSatisfy(isAway) { allMinimized.insert(key) }
        }
        show(\.windowsByApp, lists, name: "windows", shape: RowHold.shape)
        show(\.soleWindow, sole, name: "sole", shape: RowHold.shape)
        if allMinimized != allMinimizedKeys { allMinimizedKeys = allMinimized }
    }

    /// A saved layout with the same apps as this group, arranged differently:
    /// the group can update it.
    func layoutWithSameApps(as g: SnapGroup) -> DockEntry? {
        layoutEntries.first { Layouts.sameApps($0.layout!.slots.map(\.app), g.members.map(\.app)) }
    }

    /// A group showing now with the same apps as this layout.
    func groupWithSameApps(as entry: DockEntry) -> SnapGroup? {
        guard let slots = entry.layout?.slots else { return nil }
        return snapGroups.first { Layouts.sameApps(slots.map(\.app), $0.members.map(\.app)) }
    }

    /// Puts each of the layout's windows where the layout says, then brings
    /// them forward together, the first one in front. Apps that aren't
    /// running are started, and running apps with no window are asked for
    /// one, as clicking them in the Dock would; their windows are placed as
    /// they appear, for up to ten seconds.
    func openLayout(_ entry: DockEntry, focusing focus: pid_t? = nil, asLastTime: Bool = false) {
        if Cover.shared.hold({ [weak self] in self?.openLayout(entry, focusing: focus, asLastTime: asLastTime) }) { return }
        guard let layout = entry.layout, !layout.slots.isEmpty else { return }
        pickedAt = Date()
        layoutRun += 1
        var started = Set<String>()
        for slot in layout.slots where running[slot.app.key] == nil && !started.contains(slot.app.key) {
            guard FileManager.default.fileExists(atPath: slot.app.path) else { continue }
            started.insert(slot.app.key)
            let config = NSWorkspace.OpenConfiguration()
            config.activates = false
            NSWorkspace.shared.openApplication(at: slot.app.url, configuration: config) { _, _ in }
        }
        var run = LayoutRun(layout: layout, area: Layouts.usableArea(), id: layoutRun, entryID: entry.id)
        run.started = started
        run.focus = focus
        // 18c: as you last had it, not as saved.
        if asLastTime { run.slotFrames = layoutLast[entry.id] ?? [:] }
        // Open already: its own windows, back where you last had them (4g).
        if let o = openLayouts[entry.id] {
            for w in o.windows { visiting[w] = nil }
            run.prefer = o.slots
            run.frames = o.frames
        }
        holdArrangements()
        if layoutCover == nil { layoutCover = Cover.shared.begin() }
        if layout.slots.count > 1 { say("\(entry.title) brought back", undo: run.undo.restore) }
        placeLayout(run)
        collapseAfterChoice()
    }

    /// A click on a layout, its card or one of its windows: brings it back
    /// as it was (BEHAVIOUR.md 2c), or, already in front with "Click again
    /// to minimize" on, minimizes it (2b).
    func clickLayout(_ entry: DockEntry, member: SnapGroup.Member? = nil, mods: NSEvent.ModifierFlags = []) {
        if coverPick(mods, redo: { [weak self] in self?.clickLayout(entry, member: member, mods: mods) }) { return }
        defer { endPreCover() }
        let pick = pick(mods)
        if pick == .focus { return focusOn(entry) }
        if let member, Preferences.shared.memberClick != .whole {
            let place = openLayouts[entry.id]?.frames[member.windowID] ?? member.frame
            showOne(member, place: place)
            return picked(pick, keep: [member.windowID], name: member.app.name)
        }
        if let card = layoutCards[entry.id] {
            let showing = isShowing(windows: card.members.map(\.windowID), pids: card.members.map(\.pid), minimized: card.minimized,
                                    frames: openLayouts[entry.id]?.frames ?? [:])
            let alreadyFront = member.map { $0.pid == NSWorkspace.shared.frontmostApplication?.processIdentifier } ?? true
            if alreadyFront && minimizesOnClick(id: "l\(entry.id)", showing: showing) {
                minimize(card, called: entry.title)
                return
            }
        }
        openLayout(entry, focusing: member?.pid)
        pickedLayout(entry, pick)
    }

    /// 22b: an open layout's windows stay; closed, every window of its apps.
    private func pickedLayout(_ entry: DockEntry, _ pick: DockLayout.Pick) {
        let keep = Set(layoutCards[entry.id]?.members.map(\.windowID) ?? [])
        let apps = keep.isEmpty ? Set((entry.layout?.slots ?? []).map(\.app.key)) : []
        picked(pick, keep: keep, apps: apps, name: entry.title)
    }

    /// Bumped by each layout opened, so an older one still waiting on its
    /// apps stops.
    private var layoutRun = 0

    /// One opening of a layout, carried from look to look.
    private struct LayoutRun {
        let layout: SavedLayout
        let area: CGRect
        let id: Int
        let entryID: UUID
        /// Windows to use for slots (an open layout's own), and where to put
        /// them instead of the saved spot (its last arrangement).
        var prefer: [Int: CGWindowID] = [:]
        /// Its windows as they were, for Undo (8b).
        let undo = UndoBox()
        var frames: [CGWindowID: CGRect] = [:]
        /// Where each slot was last time (18c), when there's no frame by window.
        var slotFrames: [Int: CGRect] = [:]
        /// The app to end up in front, if not the first slot's.
        var focus: pid_t?
        /// Apps started or asked for a window by this run.
        var started: Set<String> = []
        var reopened: Set<String> = []
        /// Slot to window, and which look it was placed on.
        var placed: [Int: (window: WindowItem, look: Int)] = [:]
        var look = 0
        var raised = false

        static let looks = 34       // about ten seconds
        static let interval = 0.3
        /// A started app gets this many looks to show all of its windows
        /// before its slots take what's there, so restored windows can be
        /// told apart by title.
        static let patience = 8
        /// Started apps can move a window again as they finish launching:
        /// it's put back for this many looks after.
        static let settle = 4
    }

    /// One look: finds windows for the empty slots and places them, then
    /// looks again while slots are empty or newly started apps settle.
    private func placeLayout(_ r: LayoutRun) {
        var run = r
        guard run.id == layoutRun else { return }
        let slots = run.layout.slots
        var apps: [String: (pid: pid_t, name: String)] = [:]
        for slot in slots {
            if let app = running[slot.app.key], !app.isTerminated {
                apps[slot.app.key] = (app.processIdentifier, app.localizedName ?? slot.app.name)
            }
        }
        let onScreen = Spaces.windowIDsOnScreen()
        let here = Spaces.activeSpaceID()
        let seen = Spaces.lastSeenSpace
        let own = ProcessInfo.processInfo.processIdentifier
        let order = Dictionary(Spaces.screenWindows().filter { $0.pid != own }.enumerated().map { ($1.id, $0) },
                               uniquingKeysWith: { a, _ in a })
        let wanted = Dictionary(slots.map { ($0.app.key, 1) }, uniquingKeysWith: +)
        let snapshot = run
        DispatchQueue.global(qos: .userInteractive).async {
            var run = snapshot
            var candidates: [String: [LayoutCandidate]] = [:]
            var items: [CGWindowID: WindowItem] = [:]
            var counts: [String: Int] = [:]
            for (key, app) in apps {
                let windows = Windows.windows(pid: app.pid, appName: app.name, onScreen: onScreen, here: here, seen: seen)
                counts[key] = windows.count
                // A just-started app waits until all its windows are back, or
                // it has had its time.
                if run.started.contains(key), windows.count < wanted[key, default: 1],
                   run.look < LayoutRun.patience { continue }
                candidates[key] = windows.map { w in
                    items[w.id] = w
                    return LayoutCandidate(id: w.id, title: w.title, order: order[w.id] ?? (10_000 + Int(w.id % 10_000)))
                }
            }
            var filled = run.placed.mapValues { $0.window.id }
            // An open layout's own windows keep their slots.
            var preferred: [(slot: Int, window: WindowItem)] = []
            for (i, id) in run.prefer where filled[i] == nil && !filled.values.contains(id) {
                if let w = items[id] { preferred.append((i, w)); filled[i] = id }
            }
            let picked = preferred + Layouts.pick(slots, from: candidates, filled: filled).compactMap { i, c in
                items[c.id].map { (slot: i, window: $0) }
            }
            let target = { (slot: Int, w: WindowItem) in
                run.frames[w.id] ?? run.slotFrames[slot] ?? Layouts.place(slots[slot].frame, in: run.area)
            }
            // Minimized ones come back first: a window can't be moved while
            // it's drawn growing out of the Dock, so it's placed once it's out.
            for p in picked where !run.undo.has(p.window.id) {
                run.undo.add(WindowBefore.read(pid: p.window.pid, id: p.window.id, element: p.window.element))
            }
            let down = picked.filter { $0.window.minimized }
            down.forEach { Windows.setMinimized($0.window.element, false) }
            var places: [(pid: pid_t, window: AXUIElement, frame: CGRect)] = []
            for p in picked {
                let spot = target(p.slot, p.window)
                places.append((p.window.pid, p.window.element, spot))
                run.placed[p.slot] = (p.window, run.look)
                run.frames[p.window.id] = spot
            }
            Windows.place(places)
            // Put back windows of started apps that moved while launching.
            for (i, p) in run.placed where run.started.contains(slots[i].app.key)
                && p.look < run.look && run.look - p.look <= LayoutRun.settle {
                let spot = target(i, p.window)
                if let now = Windows.frame(pid: p.window.pid, windowID: p.window.id), now != spot {
                    Windows.setFrame(p.window.element, to: spot)
                }
            }
            Task { @MainActor [weak self] in
                guard let self, run.id == self.layoutRun else { return }
                self.layoutLooked(run, counts: counts)
            }
        }
    }

    /// The cover over a layout coming together, until its last look.
    private var layoutCover: Int?

    private func layoutLooked(_ r: LayoutRun, counts: [String: Int]) {
        var run = r
        let slots = run.layout.slots
        let empty = slots.indices.filter { run.placed[$0] == nil }
        let found = run.placed.sorted { $0.key < $1.key }.map { (pid: $0.value.window.pid, window: $0.value.window.element) }
        let front = run.focus ?? run.placed[0]?.window.pid ?? found.first?.pid
        let newSinceRaise = run.placed.values.contains { $0.look == run.look }
        if newSinceRaise {
            noteLayoutOpened(run.entryID, slots: run.placed.mapValues(\.window.id), frames: run.frames)
        }
        // Bring forward what's there at once; again when more arrives.
        if let front, !found.isEmpty, !run.raised || newSinceRaise {
            raiseTogether(found, last: front)
            run.raised = true
            recheckGroupsSoon()
        }
        // A running app with none of its windows here is asked for one.
        for i in empty {
            let app = slots[i].app
            guard running[app.key] != nil, counts[app.key] == 0, !run.started.contains(app.key),
                  !run.reopened.contains(app.key) else { continue }
            run.reopened.insert(app.key)
            run.started.insert(app.key)
            let config = NSWorkspace.OpenConfiguration()
            config.activates = false
            NSWorkspace.shared.openApplication(at: app.url, configuration: config) { _, _ in }
        }
        let settling = run.placed.contains { run.started.contains(slots[$0.key].app.key) && run.look - $0.value.look < LayoutRun.settle }
        let waitingOn = empty.contains { running[slots[$0].app.key] != nil || run.started.contains(slots[$0].app.key) }
        run.look += 1
        guard run.look < LayoutRun.looks, waitingOn || settling else {
            Cover.shared.end(layoutCover, settle: 0.32)
            layoutCover = nil
            return
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + LayoutRun.interval) { [weak self] in
            MainActor.assumeIsolated { self?.placeLayout(run) }
        }
    }

    /// When each group's last reveal is done, so a quick second click waits.
    private var revealing: [String: Date] = [:]

    /// The row greys or brightens as soon as its windows have moved, not at
    /// the next regular check.
    private func recheckGroupsSoon() {
        for delay in [0.25, 0.6] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                MainActor.assumeIsolated { self?.snaps.check() }
            }
        }
    }

    func minimize(_ g: SnapGroup, called name: String? = nil) {
        let members = g.members
        let box = UndoBox()
        if members.count > 1 { say("\(name ?? g.names) put away", undo: box.restore) }
        DispatchQueue.global(qos: .userInteractive).async {
            DispatchQueue.concurrentPerform(iterations: members.count) { i in
                if let w = Windows.element(pid: members[i].pid, windowID: members[i].windowID) {
                    box.add(WindowBefore.read(pid: members[i].pid, id: members[i].windowID, element: w))
                    Windows.setMinimized(w, true)
                }
            }
            Task { @MainActor [weak self] in self?.recheckGroupsSoon() }
        }
    }

    /// A window's title, when window titles are being read.
    func windowTitle(_ id: CGWindowID) -> String? {
        for list in allWindows.values { if let w = list.first(where: { $0.id == id }) { return w.title } }
        return nil
    }

    /// Splits a group by hand. It stays apart until its windows move apart.
    func ungroup(_ g: SnapGroup) {
        let ids = Set(g.members.map(\.windowID))
        var elsewhere = Set(openLayouts.values.flatMap(\.windows))
        for k in keptGroups where Set(k.windows) != ids && k.id != g.id { elsewhere.formUnion(k.windows) }
        let home = homeMoves(g.members.map(\.windowID), elsewhere: elsewhere)
        keptGroups.removeAll { Set($0.windows) == ids || $0.id == g.id }
        snaps.ungroup(g)
        recompose()
        sendHome(home)
    }

    // MARK: Installed apps and search

    func scanInstalled() {
        let dirs = [
            "/Applications", "/Applications/Utilities",
            "/System/Applications", "/System/Applications/Utilities",
            NSHomeDirectory() + "/Applications",
        ]
        DispatchQueue.global(qos: .utility).async {
            let fm = FileManager.default
            var seen = Set<String>()
            var out: [AppRef] = []
            for d in dirs {
                for n in (try? fm.contentsOfDirectory(atPath: d)) ?? [] where n.hasSuffix(".app") {
                    let p = d + "/" + n
                    if seen.insert(pathKey(p)).inserted {
                        out.append(AppRef(path: p, name: AppRef.displayName(p)))
                    }
                }
            }
            if let finder = AppRef(existingAt: "/System/Library/CoreServices/Finder.app") { out.append(finder) }
            Task { @MainActor [weak self] in self?.installed = out }
        }
    }

    /// Layouts whose name (or one of whose apps) fits the search, shown
    /// above the apps.
    var layoutResults: [DockEntry] {
        DockLayout.rankLayouts(query: query, layouts: layoutEntries)
    }

    /// 13a: windows here whose title has the search in it.
    var windowResults: [WindowItem] {
        let all = Array(allWindows.values.joined())
        let ids = WindowSearch.rank(query: query, titles: all.map { (id: $0.id, title: $0.title) })
        return ids.compactMap { id in all.first { $0.id == id } }
    }

    var results: [AppRef] {
        let dock = allDockApps
        return DockLayout.rank(query: query, pool: dock + allOpenNotInDock + installed,
                               inDock: Set(dock.map(\.key)), lastUsed: lastUsed)
    }

    func moveSelection(_ delta: Int) {
        let n = layoutResults.count + results.count + windowResults.count
        guard n > 0 else { return }
        selection = (selection + delta + n) % n
    }

    func openSelection() {
        let l = layoutResults
        if l.indices.contains(selection) { clickLayout(l[selection]); query = ""; return }
        let r = results
        if r.indices.contains(selection - l.count) { return pickApp(r[selection - l.count]) }
        let w = windowResults
        guard w.indices.contains(selection - l.count - r.count) else { return }
        pickWindow(w[selection - l.count - r.count])
        query = ""
    }

    // MARK: App actions

    func open(_ r: AppRef) {
        // The row stands for its one window not in an arrangement: bring
        // that one, not whichever the app would pick (it could be a group's).
        if let w = soleWindow[r.key] { query = ""; return focus(w) }
        pickedAt = Date()
        // Running: bring it forward directly, then ask it to "reopen" as the
        // Dock does, which brings back a minimized window or opens a new one
        // when it has none.
        if let app = running[r.key], !app.isTerminated {
            Windows.bringForward(pid: app.processIdentifier)
            // Already showing a window: coming forward is all it needs. The
            // reopen request after it makes some apps (Finder) shuffle their
            // windows a second time, which reads as a jerk and a flicker.
            let own = ProcessInfo.processInfo.processIdentifier
            let showing = !app.isHidden && Spaces.realWindows(Spaces.screenWindows())
                .contains { $0.pid == app.processIdentifier && $0.pid != own && $0.alpha > 0.01 }
            if showing {
                query = ""
                collapseAfterChoice()
                return
            }
        }
        let config = NSWorkspace.OpenConfiguration()
        config.activates = true
        NSWorkspace.shared.openApplication(at: r.url, configuration: config) { _, _ in }
        query = ""
        collapseAfterChoice()
    }

    func quit(_ r: AppRef) { running[r.key]?.terminate() }
    func reveal(_ r: AppRef) { NSWorkspace.shared.activateFileViewerSelecting([r.url]) }

    // MARK: Editing the dock

    func addToDock(_ r: AppRef) {
        guard !isInDock(r) else { return }
        entries.append(.forApp(r))
    }

    func newFolder() {
        let f = DockEntry.newFolder("New folder")
        entries.append(f)
        beginRename(f.id)
    }

    func beginRename(_ id: UUID) {
        requestKey?()
        renamingID = id
    }

    func rename(_ id: UUID, to name: String) {
        renamingID = nil
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        guard let i = entries.firstIndex(where: { $0.id == id }) else { return }
        if entries[i].isDivider {
            entries[i].folderName = trimmed.isEmpty ? nil : trimmed // empty clears the label
        } else if !trimmed.isEmpty {
            entries[i].folderName = trimmed
        }
    }

    /// Adds a divider below an entry (below its folder, if it's inside one), or at the end.
    func addDivider(after id: UUID?) {
        var e = entries
        let divider = DockEntry.newDivider()
        if let id { DockLayout.insert(divider, after: id, in: &e) } else { e.append(divider) }
        entries = e
    }

    /// 20a: opens or closes a folder; 20f: opening one may close the others.
    func toggle(_ id: UUID) {
        var e = entries
        guard DockLayout.toggleFolder(id, in: &e, oneAtATime: Preferences.shared.oneFolderOpen) else { return }
        folderChangeUnseen = false
        entries = e
    }

    /// Removes an entry. Removing a folder keeps its apps, in the folder's place.
    func remove(_ id: UUID) {
        var e = entries
        guard DockLayout.remove(id, in: &e) else { return }
        groupPlacement.detach(id, entries: entries)
        entries = e
    }

    func moveOut(_ id: UUID) {
        var e = entries
        if DockLayout.moveOut(id, in: &e) { entries = e }
    }

    // MARK: Dragging inside the dock

    func dragChanged(_ payload: DragPayload, title: String, at point: CGPoint) {
        if dragPayload != payload {
            dragPayload = payload
            dragTitle = title
        }
        dragPoint = point
        let s = spot(for: point, dragging: payload)
        if s != dropSpot { dropSpot = s }
    }

    func dragEnded() {
        if let payload = dragPayload, let s = dropSpot { drop(payload, at: s) }
        cancelDrag()
    }

    func cancelDrag() {
        dragPayload = nil
        dropSpot = nil
    }

    /// Where a drop at this point would land. See `DockLayout.spot`.
    private func spot(for p: CGPoint, dragging payload: DragPayload) -> DropSpot? {
        // Groups are rows too: top level only, and nothing goes into them.
        let stubs = looseGroups.map { DockEntry(id: GroupPlacement.id($0.id), isDivider: true) }
        return DockLayout.spot(for: p, dragging: payload, entries: entries + stubs, frames: rowFrames,
                               maxX: DockPanelController.width)
    }

    func drop(_ payload: DragPayload, at spot: DropSpot) {
        let groups = looseGroups.map(\.id)
        // A group dragged: it only changes its place among the entries.
        if case .entry(let id) = payload, let key = groupKey(forRow: id) {
            if spot == .before(id) || spot == .after(id) || spot == .into(id) { return }
            groupPlacement.move(key, to: spot, entries: entries, groups: groups)
            return
        }
        // Dropped beside a group: lands next to it, over or under.
        let next = groupPlacement.resolve(spot, entries: entries, groups: groups)
        let spot = next.spot
        var e = entries
        guard DockLayout.drop(payload, at: spot, in: &e) else { return }
        var placement = groupPlacement
        if case .entry(let id) = payload { placement.detach(id, entries: entries) }
        if !next.follow.isEmpty {
            var landed: UUID?
            switch payload {
            case .entry(let id): landed = id
            case .app(let r): landed = DockLayout.findID(key: r.key, in: e)
            }
            if let landed { placement.place(next.follow, under: landed) }
        }
        if placement != groupPlacement { groupPlacement = placement }
        // 20f: a drop that opened a folder (20c) closes the others.
        if Preferences.shared.oneFolderOpen, let opened = DockLayout.folderOpened(from: entries, to: e) {
            DockLayout.keepOnlyOpen(opened, in: &e)
        }
        folderChangeUnseen = false
        entries = e
    }
}
