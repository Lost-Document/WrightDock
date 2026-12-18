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
    case running  // app only: running, not in front
    case front    // in front
    case away     // hidden or minimized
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
    case divider(id: UUID)
    case header(String)
    case action(RowAction, String)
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
    /// The set this row is tied into with the rows next to it (see `Compose.tie`).
    public var tie: Int?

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
        case .divider: return ""
        case .header(let text): return text
        case .action(_, let text): return text
        }
    }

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
    /// The sets of apps that come out together under Solo, as app paths.
    public var sets: [[String]]
    /// Solo is on: a layout whose windows are what's out is marked in front.
    public var solo: Bool

    public init(showWindows: Bool = true, desktopCleared: Bool = false, needsAccess: Bool = false, back: String? = nil,
                launching: Set<String> = [], sets: [[String]] = [], solo: Bool = false) {
        self.solo = solo
        self.launching = launching
        self.sets = sets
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

        func appRows(_ ref: AppRef, entry: UUID?, folder: UUID?) -> [Row] {
            var out = Self.appRows(ref, run: running[ref.path], entry: entry, folder: folder, state: state, showWindows: options.showWindows)
            if running[ref.path] == nil, options.launching.contains(ref.path) { out[0].mark = .running }
            return out
        }

        var pinned = Set<String>()
        for e in entries {
            if e.isDivider {
                rows.append(Row(id: "div:\(e.id)", kind: .divider(id: e.id)))
            } else if let ref = e.app {
                pinned.insert(ref.path)
                rows += appRows(ref, entry: e.id, folder: nil)
            } else if let layout = e.layout {
                // Under Solo a layout is a set with a name: it's "in front" while its apps are what's out.
                let apps = Set(layout.slots.map(\.app.path)).map { running[$0] }
                let out = options.solo && !apps.isEmpty && apps.allSatisfy { app in
                    app.map { !$0.hidden && $0.windows.contains { !$0.minimized } } ?? false
                } && apps.contains { $0?.pid == state.frontPid }
                rows.append(Row(id: "layout:\(e.id)", kind: .layout(id: e.id, name: e.folderName ?? "Layout", boxes: layout.slots.map(\.box)),
                                mark: out ? .front : .none))
            } else {
                let apps = e.children.compactMap { c in c.app.map { (c.id, $0) } }
                apps.forEach { pinned.insert($0.1.path) }
                rows.append(Row(id: "folder:\(e.id)", kind: .folder(id: e.id, name: e.folderName ?? "Folder", open: e.isOpen, count: apps.count),
                                folder: e.id))
                // Closed, a folder still lists what's running in it: nothing
                // that's open is ever out of sight.
                for (id, ref) in apps where e.isOpen || running[ref.path] != nil {
                    rows += appRows(ref, entry: id, folder: e.id)
                }
            }
        }

        let others = state.apps.filter { !pinned.contains($0.path) }
        if !others.isEmpty {
            rows.append(Row(id: "header:open", kind: .header("Open")))
            // Apps of a set sit next to each other, where the first of them is.
            var seen = Set<String>()
            for app in others where !seen.contains(app.path) {
                let mates = options.sets.first { $0.contains(app.path) } ?? []
                for a in [app] + others.filter({ $0.path != app.path && mates.contains($0.path) }) where seen.insert(a.path).inserted {
                    rows += appRows(AppRef(path: a.path, name: a.name), entry: nil, folder: nil)
                }
            }
        }

        rows.append(Row(id: "header:end", kind: .header("")))
        rows.append(options.desktopCleared
            ? Row(id: "action:desktop", kind: .action(.bringBack, "Bring windows back"))
            : Row(id: "action:desktop", kind: .action(.showDesktop, "Show desktop")))
        rows.append(Row(id: "action:trash", kind: .action(.trash, "Trash")))
        tie(&rows, sets: options.sets)
        return rows
    }
}

extension Compose {
    /// An app's row, and its windows under it when it has two or more.
    static func appRows(_ ref: AppRef, run: RunningApp?, entry: UUID?, folder: UUID?, state: SystemState, showWindows: Bool) -> [Row] {
        var out: [Row] = []
        let windows = (run?.windows ?? []).sorted { $0.id < $1.id }
        let isFront = run != nil && run?.pid == state.frontPid && run?.hidden == false
        let mark: Mark
        if let run {
            let allAway = run.hidden || (!windows.isEmpty && windows.allSatisfy(\.minimized))
            mark = allAway ? .away : (isFront ? .front : .running)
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

    /// Shows the sets. Apps of a set that sit next to each other are tied
    /// (the view draws one outline round them). An app whose set isn't all
    /// there beside it says who it comes with after its name: "+ Mail", or
    /// "+2" for more.
    static func tie(_ rows: inout [Row], sets: [[String]]) {
        guard !sets.isEmpty else { return }
        func path(_ row: Row) -> String? {
            switch row.kind {
            case .app(let ref, _, _): return ref.path
            case .window(_, let ref): return ref.path
            default: return nil
            }
        }
        func set(_ row: Row) -> Int? { path(row).flatMap { p in sets.firstIndex { $0.contains(p) } } }
        var i = 0
        while i < rows.count {
            guard let s = set(rows[i]) else { i += 1; continue }
            var j = i
            while j + 1 < rows.count, set(rows[j + 1]) == s, rows[j + 1].folder == rows[i].folder { j += 1 }
            let apps = Set(rows[i...j].compactMap { row -> String? in
                if case .app(let ref, _, _) = row.kind { return ref.path } else { return nil }
            })
            if apps.count >= 2 { for k in i...j { rows[k].tie = s } }
            for k in i...j where apps.count < sets[s].count {
                guard case .app(let ref, _, _) = rows[k].kind else { continue }
                let others = sets[s].filter { $0 != ref.path }
                rows[k].detail = others.count == 1 ? "+ \(AppRef(path: others[0]).name)" : "+\(others.count)"
            }
            i = j + 1
        }
    }

    /// Where the switcher starts: on the app you were in before. Under Solo
    /// that's the first app that isn't out with the one in front, so one press
    /// changes what's out.
    public static func switchStart(_ rows: [Row], backward: Bool = false) -> Int? {
        let apps = rows.indices.filter { if case .app = rows[$0].kind { return true } else { return false } }
        guard let first = apps.first, let last = apps.last else { return nil }
        if backward { return last }
        if let t = rows[first].tie, let other = apps.first(where: { rows[$0].tie != t }) { return other }
        return apps[min(1, apps.count - 1)]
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
    public static func switcher(state: SystemState, recent: [Int32], showWindows: Bool = true, sets: [[String]] = []) -> [Row] {
        var order: [Int32: Int] = [:]
        for (i, pid) in recent.enumerated() where order[pid] == nil { order[pid] = i }
        let apps = state.apps.enumerated().sorted { a, b in
            (order[a.element.pid] ?? Int.max, a.offset) < (order[b.element.pid] ?? Int.max, b.offset)
        }.map(\.element)
        // A set is listed where its most recently used app is.
        var seen = Set<String>()
        var rows: [Row] = []
        for app in apps where !seen.contains(app.path) {
            let mates = sets.first { $0.contains(app.path) } ?? []
            for a in [app] + apps.filter({ $0.path != app.path && mates.contains($0.path) }) where seen.insert(a.path).inserted {
                rows += appRows(AppRef(path: a.path, name: a.name), run: a, entry: nil, folder: nil, state: state, showWindows: showWindows)
            }
        }
        tie(&rows, sets: sets)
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
            case .app, .window, .folder, .layout: return true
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
