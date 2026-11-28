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

/// A dock entry is an app, a folder of apps (one level deep), or a divider.
/// Folders and dividers only live at the top level.
struct DockEntry: Codable, Identifiable, Hashable {
    var id: UUID = UUID()
    var app: AppRef? = nil
    /// A folder's name, or a divider's optional label.
    var folderName: String? = nil
    var children: [DockEntry] = []
    var isOpen: Bool = true
    var isDivider: Bool = false

    var isFolder: Bool { app == nil && !isDivider }
    /// Folders and dividers: can't go inside a folder.
    var isTopLevelOnly: Bool { app == nil }
    var title: String { app?.name ?? folderName ?? "" }

    static func forApp(_ r: AppRef) -> DockEntry { DockEntry(app: r) }
    static func newFolder(_ name: String, _ kids: [DockEntry] = []) -> DockEntry {
        DockEntry(folderName: name, children: kids)
    }
    static func newDivider() -> DockEntry { DockEntry(isDivider: true) }

    enum CodingKeys: String, CodingKey { case id, app, folderName, children, isOpen, isDivider }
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
    @Published var entries: [DockEntry] = [] { didSet { save() } }
    @Published private(set) var running: [String: NSRunningApplication] = [:]
    @Published private(set) var frontKey: String?
    @Published private(set) var installed: [AppRef] = []
    var mode: DockMode { Preferences.shared.visibility }
    @Published var expanded = false
    /// Measured height of the dock list, used to size the dock in "fit" mode.
    @Published var contentHeight: CGFloat = 0
    @Published var query = "" { didSet { selection = 0 } }
    @Published var selection = 0
    @Published var renamingID: UUID?
    @Published var dropSpot: DropSpot?
    @Published var searchFocusRequest = 0

    @Published private(set) var dragPayload: DragPayload?
    @Published private(set) var dragPoint: CGPoint = .zero
    @Published private(set) var dragTitle = ""
    var isDragging: Bool { dragPayload != nil }

    /// True while a pinned app (not a folder) is being dragged, so it can be unpinned.
    var isDraggingPinnedApp: Bool {
        guard case .entry(let id) = dragPayload else { return false }
        return allEntries.contains { $0.id == id && $0.app != nil }
    }

    private var allEntries: [DockEntry] { entries.flatMap { [$0] + $0.children } }

    /// How tall the dock wants to be when sized to fit: search bar plus every row.
    /// Uses the measured list once there is one, an estimate before that.
    var fitHeight: CGFloat {
        if contentHeight > 0 { return DockView.headerHeight + contentHeight }
        return DockView.headerHeight + CGFloat(allEntries.count + openNotInDock.count + 2) * 25 + 30
    }
    /// Dock row frames in the list's coordinate space, updated by the view.
    var rowFrames: [RowKey: CGRect] = [:]
    /// Set by the panel controller: makes the panel key so text fields can take typing.
    var requestKey: (() -> Void)?

    private let fileURL: URL

    init() {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("VerticalDock", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        fileURL = dir.appendingPathComponent("dock.json")
        expanded = Preferences.shared.visibility == .full
        if let data = try? Data(contentsOf: fileURL),
           let saved = try? JSONDecoder().decode([DockEntry].self, from: data) {
            entries = saved
        } else {
            entries = Self.defaults()
        }
        observeWorkspace()
        refreshRunning()
        scanInstalled()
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
        guard let data = try? JSONEncoder().encode(entries) else { return }
        try? data.write(to: fileURL, options: .atomic)
    }

    // MARK: Running apps

    private func observeWorkspace() {
        let nc = NSWorkspace.shared.notificationCenter
        let names: [Notification.Name] = [
            NSWorkspace.didLaunchApplicationNotification,
            NSWorkspace.didTerminateApplicationNotification,
            NSWorkspace.didActivateApplicationNotification,
        ]
        for name in names {
            nc.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.refreshRunning() }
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
    }

    // MARK: Letter keys

    /// True while ⌥ is held with the dock taking keys: rows show their letters.
    @Published var showHints = false
    /// True while the dock panel takes keyboard input (after ⌥Space or a click in search).
    @Published var panelIsKey = false

    /// One letter per visible row, in dock order. Each row gets the first free
    /// letter of its own name, so letters stay the same as long as the dock
    /// order does: Finder is F, then Firefox takes I, and so on.
    var hints: [HintTarget: Character] {
        var used = Set<Character>()
        var out: [HintTarget: Character] = [:]
        let fallback = "etaoinshrdlucmfwypvbgkjqxz123456789"
        func assign(_ target: HintTarget, _ name: String) {
            let own = name.lowercased().filter { $0.isASCII && ($0.isLetter || $0.isNumber) }
            if let c = (own + fallback).first(where: { !used.contains($0) }) {
                used.insert(c)
                out[target] = c
            }
        }
        for e in entries {
            if e.isFolder {
                assign(.folder(e.id), e.title)
                if e.isOpen {
                    for c in e.children { if let a = c.app { assign(.app(a.key), a.name) } }
                }
            } else if let a = e.app {
                assign(.app(a.key), a.name)
            }
        }
        for a in openNotInDock { assign(.app(a.key), a.name) }
        return out
    }

    /// Opens the app (or toggles the folder) that has this letter. False if none has it.
    func activateHint(_ ch: Character) -> Bool {
        guard let target = hints.first(where: { $0.value == ch })?.key else { return false }
        switch target {
        case .folder(let id):
            toggle(id)
        case .app(let key):
            guard let r = (allDockApps + openNotInDock).first(where: { $0.key == key }) else { return false }
            showHints = false
            open(r)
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

    var allDockApps: [AppRef] {
        entries.flatMap { $0.isFolder ? $0.children.compactMap(\.app) : [$0.app].compactMap { $0 } }
    }

    func isInDock(_ r: AppRef) -> Bool { allDockApps.contains { $0.key == r.key } }

    func folderName(of r: AppRef) -> String? {
        entries.first { $0.isFolder && $0.children.contains { $0.app?.key == r.key } }?.title
    }

    var openNotInDock: [AppRef] {
        let inDock = Set(allDockApps.map(\.key))
        return running.compactMap { key, app -> AppRef? in
            guard !inDock.contains(key) else { return nil }
            return AppRef(path: app.bundleURL?.path ?? key, name: app.localizedName ?? AppRef.displayName(key))
        }
        .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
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

    var results: [AppRef] {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        guard !q.isEmpty else { return [] }
        var pool: [String: AppRef] = [:]
        for r in allDockApps + openNotInDock + installed where pool[r.key] == nil { pool[r.key] = r }
        let inDock = Set(allDockApps.map(\.key))

        func score(_ r: AppRef) -> Int? {
            let n = r.name.lowercased()
            if n.hasPrefix(q) { return 0 }
            let words = n.split(whereSeparator: { " -._".contains($0) })
            if words.contains(where: { $0.hasPrefix(q) }) { return 1 }
            if q.count > 1, String(words.compactMap(\.first)).hasPrefix(q) { return 2 }
            if n.contains(q) { return 3 }
            return nil
        }

        var ranked: [(app: AppRef, rank: Int)] = []
        for r in pool.values {
            guard let s = score(r) else { continue }
            let rank: Int = s * 2 + (inDock.contains(r.key) ? 0 : 1)
            ranked.append((r, rank))
        }
        ranked.sort { a, b in
            if a.rank != b.rank { return a.rank < b.rank }
            return a.app.name.localizedCaseInsensitiveCompare(b.app.name) == .orderedAscending
        }
        return ranked.prefix(14).map { $0.app }
    }

    func moveSelection(_ delta: Int) {
        let n = results.count
        guard n > 0 else { return }
        selection = (selection + delta + n) % n
    }

    func openSelection() {
        let r = results
        guard r.indices.contains(selection) else { return }
        open(r[selection])
    }

    // MARK: App actions

    func open(_ r: AppRef) {
        let config = NSWorkspace.OpenConfiguration()
        config.activates = true
        NSWorkspace.shared.openApplication(at: r.url, configuration: config) { _, _ in }
        query = ""
        if mode == .peek { expanded = false }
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
        if let id { Self.insert(divider, after: id, in: &e) } else { e.append(divider) }
        entries = e
    }

    func toggle(_ id: UUID) {
        guard let i = entries.firstIndex(where: { $0.id == id }) else { return }
        entries[i].isOpen.toggle()
    }

    /// Removes an entry. Removing a folder keeps its apps, in the folder's place.
    func remove(_ id: UUID) {
        var e = entries
        if let i = e.firstIndex(where: { $0.id == id }) {
            let item = e.remove(at: i)
            if item.isFolder { e.insert(contentsOf: item.children, at: i) }
        } else {
            _ = Self.take(id, from: &e)
        }
        entries = e
    }

    func moveOut(_ id: UUID) {
        var e = entries
        guard let fi = e.firstIndex(where: { $0.children.contains { $0.id == id } }),
              let item = Self.take(id, from: &e) else { return }
        e.insert(item, at: fi + 1)
        entries = e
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

    /// Where a drop at this point would land. Upper half of a row means before it,
    /// lower half after it, and the middle of a folder means into it.
    private func spot(for p: CGPoint, dragging payload: DragPayload) -> DropSpot? {
        // Dropped well away from the dock: cancel instead of moving anything.
        if p.x < -20 || p.x > DockPanelController.width + 30 { return nil }

        var draggedID: UUID?
        if case .entry(let id) = payload { draggedID = id }
        let draggedIsFolder = draggedID.map { id in entries.contains { $0.id == id && $0.isTopLevelOnly } } ?? false

        // Over the Open section: a pinned app gets unpinned. An app that's already
        // only open, or a folder, does nothing there.
        if let open = rowFrames[.openSection], p.y >= open.minY {
            return isDraggingPinnedApp ? .unpin : nil
        }

        let rows = rowFrames.filter { $0.key != .openSection }.sorted { $0.value.minY < $1.value.minY }
        guard let hit = rows.first(where: { p.y < $0.value.maxY }) else { return .end }
        let f = hit.value
        let frac = min(max((p.y - f.minY) / max(f.height, 1), 0), 1)

        switch hit.key {
        case .emptyFolder(let fid):
            return draggedIsFolder ? .after(fid) : .into(fid)

        case .openSection:
            return nil

        case .row(let id):
            if id == draggedID { return nil }

            if let folder = entries.first(where: { $0.id == id && $0.isFolder }) {
                if draggedIsFolder { return frac < 0.5 ? .before(id) : .after(id) }
                if frac < 0.25 { return .before(id) }
                if frac > 0.75 {
                    // Just under an open folder's name means first inside it.
                    if folder.isOpen, let first = folder.children.first {
                        return first.id == draggedID ? nil : .before(first.id)
                    }
                    return .after(id)
                }
                return .into(id)
            }

            if let parent = entries.first(where: { $0.children.contains { $0.id == id } }) {
                if parent.id == draggedID { return nil }
                // Folders can't nest: a folder dragged over a folder's apps goes after that folder.
                if draggedIsFolder { return .after(parent.id) }
            }
            return frac < 0.5 ? .before(id) : .after(id)
        }
    }

    func drop(_ payload: DragPayload, at spot: DropSpot) {
        if spot == .unpin {
            if case .entry(let id) = payload { remove(id) }
            return
        }
        var e = entries
        let item: DockEntry
        switch payload {
        case .entry(let id):
            if spot == .before(id) || spot == .after(id) || spot == .into(id) { return }
            guard let it = Self.take(id, from: &e) else { return }
            item = it
        case .app(let r):
            if let existing = Self.findID(key: r.key, in: e), let it = Self.take(existing, from: &e) {
                item = it
            } else {
                item = .forApp(r)
            }
        }
        switch spot {
        case .end:
            e.append(item)
        case .into(let fid):
            if !item.isTopLevelOnly, let f = e.firstIndex(where: { $0.id == fid && $0.isFolder }) {
                e[f].children.append(item)
                e[f].isOpen = true
            } else {
                Self.insert(item, before: fid, in: &e)
            }
        case .before(let tid):
            Self.insert(item, before: tid, in: &e)
        case .after(let tid):
            Self.insert(item, after: tid, in: &e)
        case .unpin:
            return
        }
        entries = e
    }

    private static func insert(_ item: DockEntry, after tid: UUID, in e: inout [DockEntry]) {
        if let i = e.firstIndex(where: { $0.id == tid }) {
            e.insert(item, at: i + 1)
            return
        }
        for f in e.indices where e[f].isFolder {
            if let j = e[f].children.firstIndex(where: { $0.id == tid }) {
                if item.isTopLevelOnly { e.insert(item, at: f + 1) } else { e[f].children.insert(item, at: j + 1) }
                return
            }
        }
        e.append(item)
    }

    private static func take(_ id: UUID, from e: inout [DockEntry]) -> DockEntry? {
        if let i = e.firstIndex(where: { $0.id == id }) { return e.remove(at: i) }
        for f in e.indices where e[f].isFolder {
            if let j = e[f].children.firstIndex(where: { $0.id == id }) { return e[f].children.remove(at: j) }
        }
        return nil
    }

    private static func findID(key: String, in e: [DockEntry]) -> UUID? {
        for x in e {
            if x.app?.key == key { return x.id }
            if let c = x.children.first(where: { $0.app?.key == key }) { return c.id }
        }
        return nil
    }

    /// Inserts before the target. Folders can't nest, so a folder dropped on a
    /// folder's child goes before that folder instead.
    private static func insert(_ item: DockEntry, before tid: UUID, in e: inout [DockEntry]) {
        if let i = e.firstIndex(where: { $0.id == tid }) {
            e.insert(item, at: i)
            return
        }
        for f in e.indices where e[f].isFolder {
            if let j = e[f].children.firstIndex(where: { $0.id == tid }) {
                if item.isTopLevelOnly { e.insert(item, at: f) } else { e[f].children.insert(item, at: j) }
                return
            }
        }
        e.append(item)
    }
}
