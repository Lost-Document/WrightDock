import CoreGraphics
import Foundation

/// The dock's rules as plain functions on plain values: where a drop lands, how
/// the dock changes, which letter each row gets, and how search ranks apps.
/// Nothing here saves files or talks to macOS, so `SelfTest` can check it all.
enum DockLayout {

    // MARK: Changing the dock

    /// Applies a drop. Returns false when nothing changed (for example, an
    /// entry dropped right where it already is).
    @discardableResult
    static func drop(_ payload: DragPayload, at spot: DropSpot, in e: inout [DockEntry]) -> Bool {
        if spot == .unpin {
            // Only apps unpin. A folder or divider dropped on Open stays put.
            guard case .entry(let id) = payload,
                  e.flatMap({ [$0] + $0.children }).contains(where: { $0.id == id && $0.app != nil })
            else { return false }
            return remove(id, in: &e)
        }
        var work = e
        let item: DockEntry
        switch payload {
        case .entry(let id):
            if spot == .before(id) || spot == .after(id) || spot == .into(id) { return false }
            guard let it = take(id, from: &work) else { return false }
            item = it
        case .app(let r):
            // Already in the dock: move it rather than adding a second copy.
            if let existing = findID(key: r.key, in: work), let it = take(existing, from: &work) {
                item = it
            } else {
                item = .forApp(r)
            }
        }
        switch spot {
        case .end:
            work.append(item)
        case .into(let fid):
            if !item.isTopLevelOnly, let f = work.firstIndex(where: { $0.id == fid && $0.isFolder }) {
                work[f].children.append(item)
                work[f].isOpen = true
            } else {
                insert(item, before: fid, in: &work)
            }
        case .before(let tid):
            insert(item, before: tid, in: &work)
        case .after(let tid):
            insert(item, after: tid, in: &work)
        case .unpin:
            return false
        }
        e = work
        return true
    }

    /// Removes an entry. Removing a folder keeps its apps, in the folder's place.
    @discardableResult
    static func remove(_ id: UUID, in e: inout [DockEntry]) -> Bool {
        if let i = e.firstIndex(where: { $0.id == id }) {
            let item = e.remove(at: i)
            if item.isFolder { e.insert(contentsOf: item.children, at: i) }
            return true
        }
        return take(id, from: &e) != nil
    }

    /// Moves an app out of its folder, to just below the folder.
    @discardableResult
    static func moveOut(_ id: UUID, in e: inout [DockEntry]) -> Bool {
        guard let fi = e.firstIndex(where: { $0.children.contains { $0.id == id } }),
              let item = take(id, from: &e) else { return false }
        e.insert(item, at: fi + 1)
        return true
    }

    static func take(_ id: UUID, from e: inout [DockEntry]) -> DockEntry? {
        if let i = e.firstIndex(where: { $0.id == id }) { return e.remove(at: i) }
        for f in e.indices where e[f].isFolder {
            if let j = e[f].children.firstIndex(where: { $0.id == id }) { return e[f].children.remove(at: j) }
        }
        return nil
    }

    static func findID(key: String, in e: [DockEntry]) -> UUID? {
        for x in e {
            if x.app?.key == key { return x.id }
            if let c = x.children.first(where: { $0.app?.key == key }) { return c.id }
        }
        return nil
    }

    /// Inserts before the target. Folders and dividers can't go inside a folder,
    /// so one dropped on a folder's app goes before that folder instead.
    static func insert(_ item: DockEntry, before tid: UUID, in e: inout [DockEntry]) {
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

    /// Inserts after the target, with the same folder rule as `insert(_:before:in:)`.
    static func insert(_ item: DockEntry, after tid: UUID, in e: inout [DockEntry]) {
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

    // MARK: Folders (rule 20)

    /// 20a, 20f: opens or closes a folder. With `oneAtATime`, opening one
    /// closes the others. Returns false if there's no such folder.
    @discardableResult
    static func toggleFolder(_ id: UUID, in e: inout [DockEntry], oneAtATime: Bool) -> Bool {
        guard let i = e.firstIndex(where: { $0.id == id && $0.isFolder }) else { return false }
        e[i].isOpen.toggle()
        if oneAtATime && e[i].isOpen { keepOnlyOpen(id, in: &e) }
        return true
    }

    /// 20f: every folder but this one closes.
    static func keepOnlyOpen(_ id: UUID, in e: inout [DockEntry]) {
        for i in e.indices where e[i].isFolder && e[i].id != id && e[i].isOpen { e[i].isOpen = false }
    }

    /// 20g, 20h: opens or closes every folder. Returns false when nothing changed.
    @discardableResult
    static func setAllFolders(open: Bool, in e: inout [DockEntry]) -> Bool {
        var changed = false
        for i in e.indices where e[i].isFolder && e[i].isOpen != open {
            e[i].isOpen = open
            changed = true
        }
        return changed
    }

    /// 20f after a drop: the folder a drop just opened, if any.
    static func folderOpened(from before: [DockEntry], to after: [DockEntry]) -> UUID? {
        let wasOpen = Set(before.filter { $0.isFolder && $0.isOpen }.map(\.id))
        let known = Set(before.map(\.id))
        return after.first { $0.isFolder && $0.isOpen && known.contains($0.id) && !wasOpen.contains($0.id) }?.id
    }

    /// 20e: whether this app's row shows under its folder even while the
    /// folder is closed. `listed` is empty unless the setting is on.
    static func staysListed(_ child: DockEntry, listed: Set<String>) -> Bool {
        child.app.map { listed.contains($0.key) } ?? false
    }

    /// 20e: the running apps listed under closed folders: in each folder,
    /// the first `limit` of them in its order (0: all of them). A folder
    /// holding the app in front lists just that one: the others tuck in beside
    /// its heading (20m).
    static func listedRunning(in e: [DockEntry], running: Set<String>, limit: Int, front: String? = nil) -> Set<String> {
        var out = Set<String>()
        for f in e where f.isFolder {
            let keys = f.children.compactMap { $0.app?.key }.filter(running.contains)
            if let front, keys.count > 1, keys.contains(front) {
                out.insert(front)
            } else {
                out.formUnion(limit > 0 ? Array(keys.prefix(limit)) : keys)
            }
        }
        return out
    }

    /// 20m: a closed folder's running apps that aren't listed as rows, in the
    /// folder's order: they show as small icons beside its name.
    static func tucked(_ folder: DockEntry, running: Set<String>, listed: Set<String>) -> [AppRef] {
        guard !folder.isOpen else { return [] }
        return folder.children.compactMap(\.app).filter { running.contains($0.key) && !listed.contains($0.key) }
    }

    /// 20d: a folder heading's mark. Open it has none, and closed it counts
    /// only apps that aren't listed under it (20e): rows carry their own.
    static func folderMark(_ folder: DockEntry, running: Set<String>, front: String?, listed: Set<String>) -> RowMark {
        guard !folder.isOpen else { return .plain }
        let keys = folder.children.compactMap { $0.app?.key }.filter { !listed.contains($0) }
        if let front, keys.contains(front) { return .front }
        return keys.contains(where: running.contains) ? .running : .plain
    }

    /// 20g: whether folders close now that you've left the dock.
    static func closesFoldersOnLeave(setting: Bool, pointerInside: Bool, dragging: Bool, renaming: Bool,
                                     searching: Bool, hasKeyboard: Bool) -> Bool {
        setting && !pointerInside && !dragging && !renaming && !searching && !hasKeyboard
    }

    /// 20l: a folder sprung open during a drag, and how things were before.
    struct Sprung: Equatable {
        let id: UUID
        /// What it held when it sprang open.
        let held: [UUID]
        /// The folders that were open before.
        let wasOpen: Set<UUID>
    }

    /// How long a drag rests on a closed folder's heading before it springs open.
    static let springDelay: TimeInterval = 0.7

    /// 20l: the closed folder a drag at this spot is resting on, if any.
    static func springTarget(_ spot: DropSpot?, in e: [DockEntry]) -> UUID? {
        guard case .into(let id)? = spot else { return nil }
        return e.contains { $0.id == id && $0.isFolder && !$0.isOpen } ? id : nil
    }

    /// 20l: springs a closed folder open (closing the others with 20f on).
    static func springOpen(_ id: UUID, in e: inout [DockEntry], oneAtATime: Bool) -> Sprung? {
        guard let i = e.firstIndex(where: { $0.id == id && $0.isFolder && !$0.isOpen }) else { return nil }
        let sprung = Sprung(id: id, held: e[i].children.map(\.id),
                            wasOpen: Set(e.filter { $0.isFolder && $0.isOpen }.map(\.id)))
        e[i].isOpen = true
        if oneAtATime { keepOnlyOpen(id, in: &e) }
        return sprung
    }

    /// 20l: the drag is over. Unless something landed in the sprung folder
    /// (or it's gone), every folder goes back to how it was. Returns whether
    /// anything changed.
    @discardableResult
    static func springBack(_ s: Sprung, in e: inout [DockEntry]) -> Bool {
        guard let f = e.first(where: { $0.id == s.id && $0.isFolder }), f.children.map(\.id) == s.held else { return false }
        var changed = false
        for i in e.indices where e[i].isFolder && e[i].isOpen != s.wasOpen.contains(e[i].id) {
            e[i].isOpen = s.wasOpen.contains(e[i].id)
            changed = true
        }
        return changed
    }

    /// 20k: how far one row is uncovered (0 to 1) when its folder is
    /// `progress` of the way open. Rows are uncovered one after another, top
    /// down: `index` of `count` rows that open and close with the folder.
    static func rowReveal(progress: CGFloat, index: Int, count: Int) -> CGFloat {
        guard count > 0 else { return progress >= 1 ? 1 : 0 }
        return min(max(progress * CGFloat(count) - CGFloat(index), 0), 1)
    }

    // MARK: Solo (rule 22)

    /// What a pick in the dock does besides bringing its thing out.
    enum Pick: Equatable {
        /// Nothing else (2a, 2b; with Solo on, an ⌥-click: 22c).
        case add
        /// Rule 11: the others are put away, and the same again brings them back.
        case focus
        /// 22a: the others are put away.
        case alone
    }

    static func pick(solo: Bool, option: Bool) -> Pick {
        if solo { return option ? .add : .alone }
        return option ? .focus : .add
    }

    /// A window on screen, as Solo sees it.
    struct Shown: Equatable {
        var id: CGWindowID
        var app: String?
        var frame: CGRect
    }

    /// Which display a window is on: the one holding most of it.
    static func display(of frame: CGRect, among displays: [CGRect]) -> Int? {
        let areas = displays.map { d -> CGFloat in
            let i = d.intersection(frame)
            return i.isNull ? 0 : i.width * i.height
        }
        guard let best = areas.max(), best > 0 else { return nil }
        return areas.firstIndex(of: best)
    }

    /// 22b, 22f: the windows a Solo pick puts away. Kept: the picked windows
    /// and every window of the picked apps. Only displays a kept window is
    /// showing on are cleared; with none showing yet, the pointer's.
    static func soloPutsAway(_ shown: [Shown], keep: Set<CGWindowID>, apps: Set<String>,
                             displays: [CGRect], pointer: CGPoint) -> [CGWindowID] {
        func kept(_ w: Shown) -> Bool { keep.contains(w.id) || w.app.map(apps.contains) == true }
        var cleared = Set(shown.filter(kept).compactMap { display(of: $0.frame, among: displays) })
        if cleared.isEmpty, let i = displays.firstIndex(where: { $0.contains(pointer) }) { cleared = [i] }
        return shown.filter { w in
            guard !kept(w) else { return false }
            // A window on no display we know of goes with the rest.
            return display(of: w.frame, among: displays).map(cleared.contains) ?? true
        }.map(\.id)
    }

    // MARK: Tiles (rule 21)

    /// An arrangement as a grid of cells, one per window, in the order given.
    struct Tile: Equatable {
        struct Cell: Equatable {
            var column: Int, row: Int
            /// How many columns and lines it spans.
            var columns: Int, rows: Int
        }
        var cells: [Cell]
        var columns: Int
        var rows: Int
    }

    /// 21a: where each window goes in its card's tile, from where the windows
    /// are on screen (top left origin). Nil when the arrangement is listed
    /// instead (21c): wider than `maxColumns`, or windows over each other.
    static func tile(_ frames: [CGRect], maxColumns: Int = 2) -> Tile? {
        guard frames.count > 1 else { return nil }
        let union = frames.dropFirst().reduce(frames[0]) { $0.union($1) }
        guard union.width > 0, union.height > 0 else { return nil }
        // 21d: edges close together are one edge.
        func edges(_ values: [CGFloat], within: CGFloat) -> [ClosedRange<CGFloat>] {
            var out: [ClosedRange<CGFloat>] = []
            for v in values.sorted() {
                if let last = out.last, v - last.lowerBound <= within {
                    out[out.count - 1] = last.lowerBound...v
                } else {
                    out.append(v...v)
                }
            }
            return out
        }
        let xs = edges(frames.flatMap { [$0.minX, $0.maxX] }, within: max(24, union.width * 0.15))
        let ys = edges(frames.flatMap { [$0.minY, $0.maxY] }, within: max(24, union.height * 0.15))
        guard xs.count > 1, ys.count > 1, xs.count - 1 <= maxColumns else { return nil }
        func index(_ v: CGFloat, _ e: [ClosedRange<CGFloat>]) -> Int { e.firstIndex { $0.contains(v) } ?? 0 }
        var taken = Set<[Int]>()
        var cells: [Tile.Cell] = []
        for f in frames {
            let c0 = index(f.minX, xs), c1 = index(f.maxX, xs), r0 = index(f.minY, ys), r1 = index(f.maxY, ys)
            guard c1 > c0, r1 > r0 else { return nil }
            for c in c0..<c1 { for r in r0..<r1 where !taken.insert([c, r]).inserted { return nil } }
            cells.append(.init(column: c0, row: r0, columns: c1 - c0, rows: r1 - r0))
        }
        return Tile(cells: cells, columns: xs.count - 1, rows: ys.count - 1)
    }

    // MARK: Where a drag would land

    /// Where a drop at this point would land, given each row's frame. Upper half
    /// of a row means before it, lower half after it, and the middle of a folder
    /// means into it. Nil means the drop would do nothing.
    static func spot(for p: CGPoint, dragging payload: DragPayload, entries: [DockEntry],
                     frames: [RowKey: CGRect], maxX: CGFloat) -> DropSpot? {
        // Dropped well away from the dock: cancel instead of moving anything.
        if p.x < -20 || p.x > maxX + 30 { return nil }

        var draggedID: UUID?
        if case .entry(let id) = payload { draggedID = id }
        let draggedIsTopLevelOnly = draggedID.map { id in entries.contains { $0.id == id && $0.isTopLevelOnly } } ?? false
        let draggingPinnedApp = draggedID.map { id in
            entries.flatMap { [$0] + $0.children }.contains { $0.id == id && $0.app != nil }
        } ?? false

        // Over the Open section: a pinned app gets unpinned. An app that's already
        // only open, a folder, or a divider does nothing there.
        if let open = frames[.openSection], p.y >= open.minY {
            return draggingPinnedApp ? .unpin : nil
        }

        let rows = frames.filter { $0.key != .openSection }.sorted { $0.value.minY < $1.value.minY }
        guard let hit = rows.first(where: { p.y < $0.value.maxY }) else { return .end }
        let f = hit.value
        let frac = min(max((p.y - f.minY) / max(f.height, 1), 0), 1)

        switch hit.key {
        case .emptyFolder(let fid):
            return draggedIsTopLevelOnly ? .after(fid) : .into(fid)

        case .openSection:
            return nil

        case .row(let id):
            if id == draggedID { return nil }

            if let folder = entries.first(where: { $0.id == id && $0.isFolder }) {
                if draggedIsTopLevelOnly { return frac < 0.5 ? .before(id) : .after(id) }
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
                // Can't nest: a folder or divider over a folder's apps goes after that folder.
                if draggedIsTopLevelOnly { return .after(parent.id) }
            }
            return frac < 0.5 ? .before(id) : .after(id)
        }
    }

    // MARK: Letter keys

    /// One letter per visible row, in dock order. Each row gets the first free
    /// letter of its own name, so letters stay the same as long as the dock
    /// order does: Finder is F, then Firefox takes I, and so on. Dividers and
    /// apps inside closed folders get none.
    /// `keeping` holds letters already on screen: rows still listed keep theirs,
    /// so a folder opening or an app quitting never moves anyone else's letter.
    /// The list as shown while some apps sit in a snapped group instead:
    /// those apps leave their place (pinned, or in a folder), and a folder left
    /// with none of its apps goes too. Nothing is saved this way: the real
    /// list keeps them, so they're back where they were once the group splits.
    static func hiding(_ keys: Set<String>, in entries: [DockEntry]) -> [DockEntry] {
        guard !keys.isEmpty else { return entries }
        return entries.compactMap { e in
            if let a = e.app { return keys.contains(a.key) ? nil : e }
            guard e.isFolder, !e.children.isEmpty else { return e }
            var f = e
            f.children = e.children.filter { !($0.app.map { keys.contains($0.key) } ?? false) }
            return f.children.isEmpty ? nil : f
        }
    }

    /// `listed`: apps that show under their folder even while it's closed (20e).
    static func hints(entries: [DockEntry], open: [AppRef], reserved: Set<Character> = [],
                      keeping: [HintTarget: Character] = [:], listed: Set<String> = []) -> [HintTarget: Character] {
        var rows: [(target: HintTarget, name: String)] = []
        for e in entries {
            if e.isFolder {
                rows.append((.folder(e.id), e.title))
                for c in e.children where e.isOpen || staysListed(c, listed: listed) {
                    if let a = c.app { rows.append((.app(a.key), a.name)) }
                }
            } else if e.layout != nil {
                rows.append((.layout(e.id), e.title))
            } else if let a = e.app {
                rows.append((.app(a.key), a.name))
            }
        }
        for a in open { rows.append((.app(a.key), a.name)) }

        var used = reserved // letters kept for actions (Q and H in the switcher)
        var out: [HintTarget: Character] = [:]
        for row in rows {
            if let kept = keeping[row.target], !used.contains(kept) {
                used.insert(kept)
                out[row.target] = kept
            }
        }
        let fallback = "etaoinshrdlucmfwypvbgkjqxz123456789"
        for row in rows where out[row.target] == nil {
            let own = row.name.lowercased().filter { $0.isASCII && ($0.isLetter || $0.isNumber) }
            if let c = (own + fallback).first(where: { !used.contains($0) }) {
                used.insert(c)
                out[row.target] = c
            }
        }
        return out
    }

    // MARK: Spaces

    /// The pinned lists on first run with Spaces: the dock you had becomes the
    /// shared list and Desktop 1's ("main"). Every other Space starts empty.
    static func seedLayouts(from dock: [DockEntry]) -> [String: [DockEntry]] {
        ["shared": dock, "main": dock]
    }

    /// One-time fix for docks set up by the first Spaces build, which copied
    /// the dock to every existing desktop. Empties those copies, but only ones
    /// still exactly as copied (equal to "shared"): anything you changed stays.
    static func removingUntouchedCopies(_ layouts: [String: [DockEntry]]) -> [String: [DockEntry]] {
        guard let shared = layouts["shared"] else { return layouts }
        return layouts.filter { key, list in key == "shared" || key == "main" || list != shared }
    }

    /// Of these open apps, the ones with a real window on this Space. Being in
    /// front isn't enough: clicking the desktop puts Finder in front, and that
    /// shouldn't list it.
    static func onThisSpace(_ apps: [(app: AppRef, pid: pid_t)], onScreen: Set<pid_t>) -> [AppRef] {
        apps.filter { onScreen.contains($0.pid) }.map(\.app)
    }

    // MARK: App switcher

    /// Moves the app now in front to the top of the recent list, adds newly
    /// opened apps at the end, and drops apps that quit.
    static func updatedRecent(_ recent: [String], front: String?, running: [String]) -> [String] {
        let open = Set(running)
        var out = recent.filter { open.contains($0) }
        if let front, open.contains(front) {
            out.removeAll { $0 == front }
            out.insert(front, at: 0)
        }
        for key in running.sorted() where !out.contains(key) { out.append(key) }
        return out
    }

    /// Running apps in switcher order: most recently used first, then any the
    /// recent list doesn't know yet, A to Z.
    static func switcherOrder(_ running: [AppRef], recent: [String]) -> [AppRef] {
        let position = Dictionary(recent.enumerated().map { ($1, $0) }, uniquingKeysWith: { a, _ in a })
        return running.sorted { a, b in
            switch (position[a.key], position[b.key]) {
            case let (x?, y?): return x < y
            case (.some, nil): return true
            case (nil, .some): return false
            case (nil, nil): return a.name.localizedCaseInsensitiveCompare(b.name) == .orderedAscending
            }
        }
    }

    // MARK: Search

    /// Apps matching the query, best first: name starts with it, then a word
    /// starts with it, then initials ("vsc"), then anywhere in the name. Within
    /// each: the most recently used first (`lastUsed`, seconds since 2001), then
    /// apps in the dock, then A to Z. `pool` may repeat apps.
    /// How well a name fits a search: 0 starts with it, 1 a word does, 2
    /// the initials do, 3 it's inside. Nil if it doesn't fit.
    static func score(_ q: String, _ name: String) -> Int? {
        let n = name.lowercased()
        if n.hasPrefix(q) { return 0 }
        let words = n.split(whereSeparator: { " -._+".contains($0) })
        if words.contains(where: { $0.hasPrefix(q) }) { return 1 }
        if q.count > 1, String(words.compactMap(\.first)).hasPrefix(q) { return 2 }
        if n.contains(q) { return 3 }
        return nil
    }

    /// Layouts that fit a search: by their name first, then by an app in them.
    static func rankLayouts(query: String, layouts: [DockEntry]) -> [DockEntry] {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        guard !q.isEmpty else { return [] }
        var ranked: [(entry: DockEntry, score: Int, at: Int)] = []
        for (i, e) in layouts.enumerated() {
            let byName = score(q, e.title)
            let byApp = (e.layout?.slots ?? []).compactMap { score(q, $0.app.name) }.min().map { $0 + 4 }
            if let s = byName ?? byApp { ranked.append((e, s, i)) }
        }
        return ranked.sorted { ($0.score, $0.at) < ($1.score, $1.at) }.map(\.entry)
    }

    static func rank(query: String, pool: [AppRef], inDock: Set<String>,
                     lastUsed: [String: Double] = [:], limit: Int = 14) -> [AppRef] {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        guard !q.isEmpty else { return [] }
        var unique: [String: AppRef] = [:]
        for r in pool where unique[r.key] == nil { unique[r.key] = r }

        func score(_ r: AppRef) -> Int? { Self.score(q, r.name) }

        var ranked: [(app: AppRef, score: Int, used: Double, docked: Bool)] = []
        for r in unique.values {
            guard let s = score(r) else { continue }
            ranked.append((r, s, lastUsed[r.key] ?? -.infinity, inDock.contains(r.key)))
        }
        ranked.sort { a, b in
            if a.score != b.score { return a.score < b.score }
            if a.used != b.used { return a.used > b.used }
            if a.docked != b.docked { return a.docked }
            return a.app.name.localizedCaseInsensitiveCompare(b.app.name) == .orderedAscending
        }
        return ranked.prefix(limit).map { $0.app }
    }

    /// Keeps a window list in the order windows first appeared, so bringing
    /// one forward doesn't reshuffle it. `known` is the order so far; new
    /// windows go at the end, closed ones drop out. Returns the ids in order.
    static func stableOrder(_ ids: [UInt32], known: [UInt32]) -> [UInt32] {
        let now = Set(ids)
        let kept = known.filter { now.contains($0) }
        let keptSet = Set(kept)
        return kept + ids.filter { !keptSet.contains($0) }
    }

    /// One step through the switcher's rows: each app, then its windows.
    /// `window` nil means the app's own row. Wraps around at either end.
    static func stepRow(app: Int, window: Int?, by delta: Int, windowCounts: [Int]) -> (app: Int, window: Int?) {
        var rows: [(Int, Int?)] = []
        for (a, n) in windowCounts.enumerated() {
            rows.append((a, nil))
            for w in 0..<n { rows.append((a, w)) }
        }
        guard !rows.isEmpty else { return (app, window) }
        let here = rows.firstIndex { $0.0 == app && $0.1 == window } ?? 0
        let next = ((here + delta) % rows.count + rows.count) % rows.count
        return rows[next]
    }

    /// ` in the switcher: the selected app's next window, round and round.
    static func cycleWindow(_ window: Int?, count: Int) -> Int? {
        guard count > 0 else { return nil }
        guard let w = window else { return 0 }
        return (w + 1) % count
    }
}
