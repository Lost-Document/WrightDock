import CoreGraphics
import Foundation

/// A window as the dock lists it.
public struct WindowInfo: Hashable, Sendable {
    public var id: UInt32
    public var pid: Int32
    public var title: String
    public var minimized: Bool

    public init(id: UInt32, pid: Int32, title: String, minimized: Bool) {
        self.id = id
        self.pid = pid
        self.title = title
        self.minimized = minimized
    }
}

/// A running app and its windows on this desktop.
public struct RunningApp: Hashable, Sendable {
    public var pid: Int32
    public var path: String
    public var name: String
    public var hidden: Bool
    public var windows: [WindowInfo]

    public init(pid: Int32, path: String, name: String, hidden: Bool = false, windows: [WindowInfo] = []) {
        self.pid = pid
        self.path = path
        self.name = name
        self.hidden = hidden
        self.windows = windows
    }
}

/// What macOS says is going on, read in one go.
public struct SystemState: Equatable, Sendable {
    public var apps: [RunningApp]
    public var frontPid: Int32?
    public var frontWindow: UInt32?
    /// Counts on the macOS Dock's icons, by app path.
    public var badges: [String: String]

    public init(apps: [RunningApp] = [], frontPid: Int32? = nil, frontWindow: UInt32? = nil, badges: [String: String] = [:]) {
        self.apps = apps
        self.frontPid = frontPid
        self.frontWindow = frontWindow
        self.badges = badges
    }
}

/// The one mark a row carries.
public enum Mark: Equatable, Sendable {
    case none     // app: not running. window: out, not in front
    case running  // app only: on screen, not in front
    case front    // in front
    case away     // app: running but not on screen. window: minimized
}

public enum RowAction: Equatable, Sendable {
    case showDesktop
    case bringBack
    case allowAccess
    case back
    case trash
}

public enum RowKind: Equatable, Sendable {
    /// `entry` is its place in your list; nil for an app that's only open.
    case app(AppRef, pid: Int32?, entry: UUID?)
    case window(WindowInfo, app: AppRef)
    case folder(id: UUID, name: String, open: Bool, count: Int)
    /// `boxes`: where its windows go, as fractions of the screen, for the little map.
    case layout(id: UUID, name: String, boxes: [CGRect])
    /// The heading of a split's card. `boxes`: its panes' tiles.
    case split(id: UUID, name: String, boxes: [CGRect])
    case divider(id: UUID)
    case header(String)
    case action(RowAction, String)
}

/// Which pane of which split a row is.
public struct PanePlace: Equatable, Sendable {
    public var split: UUID
    public var pane: UUID
    /// Every pane's tile, and which one is this row's.
    public var boxes: [CGRect]
    public var index: Int
}

public struct Row: Equatable, Identifiable, Sendable {
    public var id: String
    public var kind: RowKind
    public var mark: Mark
    /// The folder whose background this row sits on.
    public var folder: UUID?
    public var badge: String?
    /// Small text after the name (a search result's app or folder).
    public var detail: String?
    /// When an app has exactly one window, the row stands for it.
    public var soleWindow: WindowInfo?
    /// The split whose card this row is on: its heading, or one of its panes.
    public var card: UUID?
    public var pane: PanePlace?
    /// A closed folder's first few things, by path, for its icon.
    public var peek: [String] = []

    public init(id: String, kind: RowKind, mark: Mark = .none, folder: UUID? = nil,
                badge: String? = nil, detail: String? = nil, soleWindow: WindowInfo? = nil) {
        self.id = id
        self.kind = kind
        self.mark = mark
        self.folder = folder
        self.badge = badge
        self.detail = detail
        self.soleWindow = soleWindow
    }

    public var title: String {
        switch kind {
        case .app(let ref, _, _): return ref.name
        case .window(let w, _): return w.title
        case .folder(_, let name, _, _): return name
        case .layout(_, let name, _): return name
        case .split(_, let name, _): return name
        case .divider: return ""
        case .header(let text): return text
        case .action(_, let text): return text
        }
    }

    var isDivider: Bool { if case .divider = kind { return true } else { return false } }

    /// Rows a click or a letter can pick.
    public var isPickable: Bool {
        switch kind {
        case .divider, .header: return false
        default: return true
        }
    }
}

public struct ComposeOptions: Equatable, Sendable {
    public var showWindows: Bool
    public var desktopCleared: Bool
    public var needsAccess: Bool
    /// What Back would go to ("Obsidian — Notes"); empty when there's nowhere
    /// to go back to yet; nil for no Back row. The row is always there while
    /// Back is on, so it never pushes the others down.
    public var back: String?
    /// Apps you just started that aren't running yet: their rows answer at once.
    public var launching: Set<String>
    public var splits: [Split]
    /// The split the dock last brought out, while it's what's out.
    public var out: UUID?
    /// The order you've given running apps, as paths. Apps not in it follow, in the order they started.
    public var order: [String]

    public init(showWindows: Bool = true, desktopCleared: Bool = false, needsAccess: Bool = false, back: String? = nil,
                launching: Set<String> = [], splits: [Split] = [], out: UUID? = nil, order: [String] = []) {
        self.order = order
        self.splits = splits
        self.out = out
        self.launching = launching
        self.showWindows = showWindows
        self.desktopCleared = desktopCleared
        self.needsAccess = needsAccess
        self.back = back
    }
}

/// Decides every row of the dock, top to bottom. The one place that does:
/// views only draw what this returns.
public enum Compose {
    public static func rows(entries: [Entry], state: SystemState, options: ComposeOptions = ComposeOptions()) -> [Row] {
        var running: [String: RunningApp] = [:]
        for app in state.apps where running[app.path] == nil { running[app.path] = app }
        var rows: [Row] = []

        if options.needsAccess {
            rows.append(Row(id: "action:access", kind: .action(.allowAccess, "Allow Accessibility…")))
        }

        if let back = options.back {
            rows.append(Row(id: "action:back", kind: .action(.back, back.isEmpty ? "Back" : "Back to \(back)"),
                            mark: back.isEmpty ? .away : .none))
        }

        // Running apps come first, whether or not they're in your list: in
        // the order you gave them; else those from your list in its order,
        // then the rest in the order they started.
        var home: [String: UUID] = [:]
        var listRank: [String: Int] = [:]
        for e in entries {
            if let ref = e.app { home[ref.path] = e.id; listRank[ref.path] = listRank.count }
            for c in e.children { if let ref = c.app { home[ref.path] = c.id; listRank[ref.path] = listRank.count } }
        }
        // What's in a folder is only ever in the folder, running or not.
        var foldered = Set<String>()
        for e in entries where e.isFolder { foldered.formUnion(e.children.compactMap(\.app?.path)) }
        var up: [AppRef] = []
        var isUp = Set<String>()
        for app in state.apps where isUp.insert(app.path).inserted { up.append(AppRef(path: app.path, name: app.name)) }
        // An app you just started is there at once, so the click is answered.
        for path in options.launching.sorted() where isUp.insert(path).inserted { up.append(AppRef(path: path)) }
        var rank: [String: Int] = [:]
        for (i, path) in options.order.enumerated() where rank[path] == nil { rank[path] = i }
        func place(_ path: String) -> Int { rank[path] ?? listRank[path].map { 1_000_000 + $0 } ?? Int.max }
        up = up.enumerated().sorted { a, b in (place(a.element.path), a.offset) < (place(b.element.path), b.offset) }.map(\.element)
        // A split's card is where the first of its apps is.
        let cards = Cards(splits: options.splits, state: state, running: running, launching: options.launching, out: options.out,
                          shelved: foldered)
        var carded = Set<UUID>()
        var anyUp = false
        for ref in up {
            for split in cards.up where split.panes.contains(where: { $0.app.path == ref.path }) && carded.insert(split.id).inserted {
                rows += cards.rows(split, homes: home)
                anyUp = true
            }
            guard cards.hasOwnRow(ref.path), !foldered.contains(ref.path) else { continue }
            anyUp = true
            var out = Self.appRows(ref, run: running[ref.path], entry: home[ref.path], folder: nil, state: state,
                                   showWindows: options.showWindows, without: cards.taken)
            if running[ref.path] == nil { out[0].mark = .running }
            rows += out
        }

        // An app on a card has its row there, running or not.
        for split in cards.up { isUp.formUnion(split.panes.map(\.app.path)) }

        // Then your list: what isn't running, and your folders. A folder
        // holds its apps whether or not they're running, so each has one row
        // and one place. Closed it's one row, marked by what's running in it.
        // A split with nothing running is one row there.
        var shelf: [Row] = []
        func shelved(_ split: Split) -> Row {
            Row(id: "split:\(split.id)", kind: .split(id: split.id, name: split.contents, boxes: split.inOrder.map(\.box)))
        }
        for split in options.splits where !carded.contains(split.id) && !entries.contains(where: { $0.id == split.id }) {
            shelf.append(shelved(split))
        }
        for e in entries {
            if e.isDivider {
                // A divider with nothing left above it would divide nothing.
                if let last = shelf.last, !last.isDivider { shelf.append(Row(id: "div:\(e.id)", kind: .divider(id: e.id))) }
            } else if let ref = e.app {
                if !isUp.contains(ref.path) {
                    shelf.append(Row(id: "app:\(ref.path)", kind: .app(ref, pid: nil, entry: e.id), badge: state.badges[ref.path]))
                }
            } else if let layout = e.layout {
                // Opened, a layout is a split: its card stands for it.
                if carded.contains(e.id) { continue }
                if let split = options.splits.first(where: { $0.id == e.id }) { shelf.append(shelved(split)); continue }
                shelf.append(Row(id: "layout:\(e.id)", kind: .layout(id: e.id, name: e.folderName ?? "Layout", boxes: layout.slots.map(\.box))))
            } else {
                let held = e.children.compactMap { c in c.app.map { (c.id, $0) } }
                var heading = Row(id: "folder:\(e.id)", kind: .folder(id: e.id, name: e.folderName ?? "Folder", open: e.isOpen, count: held.count),
                                  folder: e.id)
                heading.peek = held.prefix(4).map(\.1.path)
                shelf.append(heading)
                var inside: [Row] = []
                var marks: [Mark] = []
                for (id, ref) in held {
                    // Its windows that are panes of a split are on the split's card; the rest are here under it.
                    var own = Self.appRows(ref, run: running[ref.path], entry: id, folder: e.id, state: state,
                                           showWindows: options.showWindows, without: cards.taken)
                    if running[ref.path] == nil, options.launching.contains(ref.path) { own[0].mark = .running }
                    marks.append(own[0].mark)
                    inside += own
                }
                if e.isOpen {
                    shelf += inside
                } else {
                    shelf[shelf.count - 1].mark = marks.contains(.front) ? .front : marks.contains(.running) ? .running : marks.contains(.away) ? .away : .none
                }
            }
        }
        if let last = shelf.last, last.isDivider { shelf.removeLast() }
        if !shelf.isEmpty {
            if !anyUp {
                rows += shelf
            } else {
                rows.append(Row(id: "header:apps", kind: .header("Apps")))
                rows += shelf
            }
        }

        rows.append(Row(id: "header:end", kind: .header("")))
        rows.append(options.desktopCleared
            ? Row(id: "action:desktop", kind: .action(.bringBack, "Bring windows back"))
            : Row(id: "action:desktop", kind: .action(.showDesktop, "Show desktop")))
        rows.append(Row(id: "action:trash", kind: .action(.trash, "Trash")))
        return rows
    }
}

/// Splits as cards: a heading, then a row for each pane.
struct Cards {
    var splits: [Split]
    var state: SystemState
    var running: [String: RunningApp]
    var launching: Set<String> = []
    var out: UUID?
    /// Listed windows that are in a split: their row is on its card.
    let taken: Set<UInt32>
    /// Apps in a folder: their own row is always there.
    var shelved: Set<String> = []

    init(splits: [Split], state: SystemState, running: [String: RunningApp], launching: Set<String> = [], out: UUID?,
         shelved: Set<String> = []) {
        self.shelved = shelved
        self.splits = splits
        self.state = state
        self.running = running
        self.launching = launching
        self.out = out
        taken = Set(splits.flatMap(\.panes).compactMap(\.window))
    }

    /// Splits with something running: the others have no card.
    var up: [Split] {
        splits.filter { $0.panes.contains { running[$0.app.path] != nil || launching.contains($0.app.path) } }
    }

    /// An app has a row of its own unless every window it has is in a split.
    func hasOwnRow(_ path: String) -> Bool {
        if shelved.contains(path) { return true }
        guard splits.contains(where: { $0.panes.contains { $0.app.path == path } }) else { return true }
        return running[path]?.windows.contains { !taken.contains($0.id) } ?? false
    }

    func rows(_ split: Split, homes: [String: UUID] = [:]) -> [Row] {
        let panes = split.inOrder
        let boxes = panes.map(\.box)
        var heading = Row(id: "split:\(split.id)", kind: .split(id: split.id, name: split.name ?? "Split · \(panes.count) panes", boxes: boxes))
        heading.card = split.id
        var out: [Row] = []
        for (i, pane) in panes.enumerated() {
            let run = running[pane.app.path]
            let window = run?.windows.first { $0.id == pane.window }
            let several = (run?.windows.count ?? 0) >= 2
            let inFront = run != nil && run?.pid == state.frontPid && run?.hidden == false
            let mark: Mark
            if let run {
                if inFront, window == nil ? !several : (window?.id == state.frontWindow || !several) { mark = .front }
                else if !run.hidden, let window, !window.minimized { mark = .running }
                else { mark = .away }
            } else {
                mark = launching.contains(pane.app.path) ? .running : .none
            }
            // The app's own row, when this is all there is of it.
            let first = splits.lazy.flatMap(\.panes).first { $0.app.path == pane.app.path }?.id == pane.id
            var row: Row
            if several, let window {
                row = Row(id: "win:\(window.id)", kind: .window(window, app: pane.app), mark: mark)
            } else {
                row = Row(id: run != nil && first && !hasOwnRow(pane.app.path) ? "app:\(pane.app.path)" : "pane:\(pane.id)",
                          kind: .app(AppRef(path: pane.app.path, name: run?.name ?? pane.app.name), pid: run?.pid, entry: homes[pane.app.path]), mark: mark,
                          badge: state.badges[pane.app.path], detail: Self.telling(window?.title ?? pane.title, app: pane.app.name), soleWindow: window)
            }
            row.card = split.id
            row.pane = PanePlace(split: split.id, pane: pane.id, boxes: boxes, index: i)
            out.append(row)
        }
        if self.out == split.id {
            // Put away, it waits like its panes do.
            heading.mark = out.contains { $0.mark == .front } ? .front : out.contains { $0.mark == .running } ? .running : .away
        }
        return [heading] + out
    }

    private static func telling(_ title: String?, app: String) -> String? {
        guard let title, !title.isEmpty, title != "Untitled", title.lowercased() != app.lowercased() else { return nil }
        return title
    }
}

extension Compose {
    /// An app's row, and its windows under it when it has two or more.
    static func appRows(_ ref: AppRef, run: RunningApp?, entry: UUID?, folder: UUID?, state: SystemState, showWindows: Bool,
                        without: Set<UInt32> = []) -> [Row] {
        var out: [Row] = []
        let windows = (run?.windows ?? []).filter { !without.contains($0.id) }.sorted { $0.id < $1.id }
        let isFront = run != nil && run?.pid == state.frontPid && run?.hidden == false
        // On screen, in front, or waiting (hidden, every window minimized, or no window at all).
        let mark: Mark
        if let run {
            let onScreen = !run.hidden && windows.contains { !$0.minimized }
            // In front by a window that's on a split's card: that row says so.
            let elsewhere = state.frontWindow.map { without.contains($0) } ?? false
            mark = isFront && !elsewhere ? .front : (onScreen ? .running : .away)
        } else {
            mark = .none
        }
        out.append(Row(id: "app:\(ref.path)", kind: .app(ref, pid: run?.pid, entry: entry), mark: mark, folder: folder,
                       badge: state.badges[ref.path], soleWindow: windows.count == 1 ? windows[0] : nil))
        if showWindows, windows.count >= 2, let run {
            for w in windows {
                let m: Mark = (w.minimized || run.hidden) ? .away : ((isFront && w.id == state.frontWindow) ? .front : .none)
                out.append(Row(id: "win:\(w.id)", kind: .window(w, app: ref), mark: m, folder: folder))
            }
        }
        return out
    }

    /// What the switcher's key steps through: a split is one stop, its
    /// heading; an app that isn't in one is another.
    public static func stops(_ rows: [Row]) -> [Int] {
        rows.indices.filter { i in
            switch rows[i].kind {
            case .split: return true
            case .app: return rows[i].pane == nil
            default: return false
            }
        }
    }

    /// Where the switcher starts: on what was out before what's out now.
    public static func switchStart(_ rows: [Row], backward: Bool = false) -> Int? {
        let stops = stops(rows)
        guard let last = stops.last else { return nil }
        return backward ? last : stops[min(1, stops.count - 1)]
    }

    /// Rows stay put while the pointer is on the dock: the rows that were
    /// there keep their places and get their new marks, a row whose app or
    /// window has gone stays as it was, and new rows wait. Nil when nothing
    /// is waiting (same rows, same order).
    public static func holding(old: [Row], new: [Row]) -> [Row]? {
        guard old.map(\.id) != new.map(\.id) else { return nil }
        var byID: [String: Row] = [:]
        for row in new where byID[row.id] == nil { byID[row.id] = row }
        return old.map { byID[$0.id] ?? $0 }
    }

    /// The switcher's list: running apps, most recently used first, each with
    /// its windows as in the dock.
    public static func switcher(state: SystemState, recent: [Int32], showWindows: Bool = true, splits: [Split] = [], out: UUID? = nil) -> [Row] {
        var order: [Int32: Int] = [:]
        for (i, pid) in recent.enumerated() where order[pid] == nil { order[pid] = i }
        let apps = state.apps.enumerated().sorted { a, b in
            (order[a.element.pid] ?? Int.max, a.offset) < (order[b.element.pid] ?? Int.max, b.offset)
        }.map(\.element)
        // A split is listed where its most recently used app is.
        var running: [String: RunningApp] = [:]
        for app in state.apps where running[app.path] == nil { running[app.path] = app }
        let cards = Cards(splits: splits, state: state, running: running, out: out)
        var carded = Set<UUID>()
        var seen = Set<String>()
        var rows: [Row] = []
        for app in apps where seen.insert(app.path).inserted {
            for split in cards.up where split.panes.contains(where: { $0.app.path == app.path }) && carded.insert(split.id).inserted {
                rows += cards.rows(split)
            }
            guard cards.hasOwnRow(app.path) else { continue }
            rows += appRows(AppRef(path: app.path, name: app.name), run: app, entry: nil, folder: nil, state: state,
                            showWindows: showWindows, without: cards.taken)
        }
        return rows
    }
}

/// A letter for every row, so ⌥ plus a letter picks it.
public enum Hints {
    static let fallback = Array("etaoinshrdlucmfwypvbgkjqxz1234567890")

    /// Each row gets the first free letter of its own name, else the next free
    /// letter. A row that already had a letter keeps it.
    public static func assign(_ rows: [Row], keeping old: [String: Character] = [:]) -> [String: Character] {
        var out: [String: Character] = [:]
        var used = Set<Character>()
        let pickable = rows.filter { row in
            switch row.kind {
            case .app, .window, .folder, .layout, .split: return true
            default: return false
            }
        }
        for row in pickable {
            if let c = old[row.id], !used.contains(c) {
                out[row.id] = c
                used.insert(c)
            }
        }
        for row in pickable where out[row.id] == nil {
            let own = row.title.lowercased().filter { $0.isASCII && ($0.isLetter || $0.isNumber) }
            guard let c = (Array(own) + fallback).first(where: { !used.contains($0) }) else { continue }
            out[row.id] = c
            used.insert(c)
        }
        return out
    }
}
