import Foundation
import CoreGraphics

/// Decides where each window shows in the dock (docs/BEHAVIOUR.md, rules 1
/// and 4): in an open layout's card, in a group's card, or under its app.
/// Pure, so every rule can be checked without real windows; the store feeds
/// it and the views draw what it returns.
enum Ownership {
    /// Windows snapped together right now, as the window watcher sees them.
    struct Group: Equatable {
        let id: String
        let windows: [CGWindowID]
        /// Where each window is.
        var frames: [CGWindowID: CGRect] = [:]
    }

    /// A group once formed: remembered until its windows are taken apart (3d–3f).
    struct Kept: Equatable {
        let id: String
        var windows: [CGWindowID]
        var frames: [CGWindowID: CGRect]
        /// Since when one of its windows has been loose (3f).
        var straySince: Date? = nil
    }

    struct OpenLayout: Equatable {
        let id: UUID
        /// Which window fills each of the layout's slots.
        var slots: [Int: CGWindowID]
        /// Where its windows go when it's brought back (4d).
        var frames: [CGWindowID: CGRect] = [:]
        /// When it opened.
        var since: Date
        /// Since when one of its windows has been loose (4e).
        var straySince: Date? = nil

        /// Its windows, in slot order.
        var windows: [CGWindowID] { slots.sorted { $0.key < $1.key }.map(\.value) }
    }

    struct Input {
        /// Saved layouts in dock order.
        var layouts: [UUID] = []
        /// Layouts open so far.
        var open: [UUID: OpenLayout] = [:]
        /// Layouts closed by hand, left closed while still arranged (4f).
        var closedByHand: Set<UUID> = []
        /// Groups arranged exactly as a saved layout is: slot to window (4b).
        var arranged: [UUID: [Int: CGWindowID]] = [:]
        /// Snapped right now.
        var snapped: [Group] = []
        /// Groups remembered so far.
        var kept: [Kept] = []
        /// Each app's windows on this desktop, where known. An app missing
        /// here has its windows counted from arrangements only.
        var appWindows: [String: [CGWindowID]] = [:]
        /// Whose window each is, for windows in arrangements.
        var appOf: [CGWindowID: String] = [:]
        /// Windows that still exist, anywhere.
        var exists: Set<CGWindowID> = []
        /// Windows on the desktop in front (minimized: where last seen).
        var here: Set<CGWindowID> = []
        /// Where windows showing now are.
        var current: [CGWindowID: CGRect] = [:]
        /// Minimized, or their app hidden.
        var away: Set<CGWindowID> = []
        /// Moved a moment ago: what's snapped hasn't caught up with them.
        var settling: Set<CGWindowID> = []
        /// Windows the dock showed on their own, and where it put them (2b', 3e).
        var visiting: [CGWindowID: CGRect] = [:]
        /// Windows put on the Later shelf, and when (rule 15).
        var later: [CGWindowID: Date] = [:]
        /// Windows turned down for a layout: not taken into it again (4h).
        var declined: [UUID: Set<CGWindowID>] = [:]
        /// Nothing ends before this (4g), nor while a mouse button is down.
        var holdUntil = Date.distantPast
        var mouseDown = false
        var now = Date()
    }

    struct Output: Equatable {
        /// Open layouts' cards: their own windows here (4c).
        var cards: [UUID: [CGWindowID]] = [:]
        /// Remembered groups to show as cards, by id.
        var looseGroups: [String] = []
        /// Windows in an arrangement shown here.
        var owned: Set<CGWindowID> = []
        /// Apps whose every window here is in an arrangement: their rows step aside.
        var hiddenApps: Set<String> = []
        /// Windows the dock offers to add to an open layout (4h).
        var offers: [UUID: [CGWindowID]] = [:]
        /// For next time.
        var open: [UUID: OpenLayout] = [:]
        var closedByHand: Set<UUID> = []
        var kept: [Kept] = []
        /// Still visiting: not moved since the dock put them there (3e).
        var visiting: [CGWindowID: CGRect] = [:]
        /// Still on the Later shelf, oldest first (15).
        var later: [CGWindowID] = []
        var laterSince: [CGWindowID: Date] = [:]
    }

    /// A window just put on the shelf is on its way away: it isn't back yet.
    static let laterGrace: TimeInterval = 2

    /// How far a window can be from where an arrangement put it and still
    /// count as there.
    static let tolerance: CGFloat = 12

    /// How long a window has to stay loose before its arrangement ends: a
    /// tool resizing two windows moves one, then the other.
    static let strayTime: TimeInterval = 1.5

    static func near(_ a: CGRect, _ b: CGRect) -> Bool {
        abs(a.minX - b.minX) <= tolerance && abs(a.minY - b.minY) <= tolerance
            && abs(a.maxX - b.maxX) <= tolerance && abs(a.maxY - b.maxY) <= tolerance
    }

    /// 4h: the windows of a snapped group that grew from this open layout, and
    /// where they are, if the group is the layout *reshaped* to take them in.
    /// If the layout's own windows stayed where it has them, the newcomer
    /// only sits beside the layout: a group of its own, not part of it.
    static func adoptions(_ id: UUID, _ o: OpenLayout, alive: [CGWindowID], settled: [Group], open: [UUID: OpenLayout],
                          input: Input) -> (windows: [CGWindowID], frames: [CGWindowID: CGRect]) {
        let own = Set(alive)
        guard let g = settled.filter({ own.isSubset(of: Set($0.windows)) && $0.windows.count > own.count })
            .max(by: { $0.windows.count < $1.windows.count })
        else { return ([], [:]) }
        let reshaped = alive.contains { w in
            guard let was = o.frames[w], let now = g.frames[w] else { return false }
            return !near(now, was)
        }
        guard reshaped else { return ([], [:]) }
        let taken = Set(open.filter { $0.key != id }.values.flatMap(\.windows))
        let declined = input.declined[id] ?? []
        let extra = g.windows.filter {
            !own.contains($0) && !taken.contains($0) && !declined.contains($0)
                && input.exists.contains($0) && input.here.contains($0)
        }
        return (extra, g.frames.filter { extra.contains($0.key) || own.contains($0.key) })
    }

    static func compose(_ input: Input) -> Output {
        var out = Output()
        var open = input.open
        let snappedWindows = Set(input.snapped.flatMap(\.windows))
        let holding = input.mouseDown || input.now < input.holdUntil
        // What's snapped is learned from only when it's settled: not while
        // windows are on the move, and only if the windows really are
        // snapped where it says (the list of what's snapped catches up a
        // moment after windows move, and mustn't be read with new frames).
        let settled = holding ? [] : input.snapped.filter { s in
            let frames = s.windows.compactMap { w in s.frames[w].map { (id: w, frame: $0) } }
            return frames.count == s.windows.count
                && Snap.clusters(frames).contains { Set($0) == Set(s.windows) }
        }

        // 3e: visiting while still where the dock put it (or minimized there).
        for (w, spot) in input.visiting {
            if input.away.contains(w) || input.current[w].map({ near($0, spot) }) ?? true { out.visiting[w] = spot }
        }

        /// 3e: where the arrangement put it, put away, elsewhere, snapped into something, or visiting.
        func accountedFor(_ w: CGWindowID, _ frames: [CGWindowID: CGRect]) -> Bool {
            if !input.here.contains(w) || input.away.contains(w) || snappedWindows.contains(w)
                || input.settling.contains(w) || out.visiting[w] != nil { return true }
            guard let now = input.current[w], let then = frames[w] else { return true }
            return near(now, then)
        }

        /// Whether an arrangement still holds, and since when a window is loose.
        func holds(_ windows: [CGWindowID], _ frames: [CGWindowID: CGRect], _ straySince: Date?) -> (Bool, Date?) {
            if holding || windows.allSatisfy({ accountedFor($0, frames) }) { return (true, nil) }
            let since = straySince ?? input.now
            return (input.now.timeIntervalSince(since) < strayTime, since)
        }

        // 4f: closed by hand stays closed until its windows have been apart.
        out.closedByHand = input.closedByHand.filter { input.arranged[$0] != nil }
        // 4b: a group arranged as a layout opens it, with those windows.
        for (id, slots) in input.arranged where !out.closedByHand.contains(id) {
            if var o = open[id] {
                o.slots = slots
                open[id] = o
            } else {
                open[id] = OpenLayout(id: id, slots: slots, since: input.now)
            }
        }

        var layoutWindows = Set<CGWindowID>()  // one layout per window
        for id in input.layouts {
            guard var o = open[id] else { continue }
            let alive = o.windows.filter { input.exists.contains($0) }
            // 4e: all its windows closed.
            if alive.isEmpty { open[id] = nil; continue }
            // 4h: a window snapped in while the layout's own windows gave way
            // is offered to the layout, not added.
            let joined = adoptions(id, o, alive: alive, settled: settled, open: open, input: input)
            if !joined.windows.isEmpty { out.offers[id] = joined.windows }
            // 4d: snapped by themselves: follow your changes.
            if let g = settled.first(where: { Set($0.windows) == Set(alive) }) {
                o.frames.merge(g.frames) { _, new in new }
                open[id] = o
            }
            // 4e: one of them dragged somewhere loose.
            let (stays, stray) = holds(alive, o.frames, o.straySince)
            if !stays { open[id] = nil; continue }
            o.straySince = stray
            open[id] = o
            let card = alive.filter { input.here.contains($0) && !layoutWindows.contains($0) }
            layoutWindows.formUnion(alive)
            if !card.isEmpty { out.cards[id] = card }
        }
        // Layouts no longer saved are no longer open.
        let saved = Set(input.layouts)
        out.open = open.filter { saved.contains($0.key) }
        let openSets = out.open.values.map { Set($0.windows.filter(input.exists.contains)) }

        // 3e, 3f: remembered groups that still hold.
        var kept: [Kept] = []
        for var k in input.kept where k.windows.allSatisfy(input.exists.contains) {
            let (stays, stray) = holds(k.windows, k.frames, k.straySince)
            guard stays else { continue }
            k.straySince = stray
            kept.append(k)
        }
        // 3d: what's snapped now is remembered, follows changes, or grows a group.
        for s in settled {
            let set = Set(s.windows)
            // 1d: only an open layout's windows: that's the layout.
            if openSets.contains(where: { set.isSubset(of: $0) }) { continue }
            if let i = kept.firstIndex(where: { Set($0.windows) == set }) {
                kept[i].windows = s.windows
                kept[i].frames = s.frames
            } else if let i = kept.firstIndex(where: { set.isSubset(of: Set($0.windows)) }) {
                // Part of a group whose other windows are accounted for (one
                // covered, or minimized): still that group, following changes.
                kept[i].frames.merge(s.frames) { _, new in new }
            } else if let i = kept.firstIndex(where: { Set($0.windows).isSubset(of: set) }) {
                let grown = Kept(id: kept[i].id, windows: s.windows, frames: s.frames)
                kept[i] = grown
                kept.removeAll { k in k.id != grown.id && Set(k.windows).isSubset(of: set) }
            } else {
                kept.append(Kept(id: s.id, windows: s.windows, frames: s.frames))
            }
        }
        // A group that's now only an open layout's windows is that layout.
        kept.removeAll { k in openSets.contains { Set(k.windows).isSubset(of: $0) } }
        out.kept = kept

        // 15c: the shelf keeps windows still put away; closed or back, they leave.
        for (w, since) in input.later.sorted(by: { $0.value < $1.value }) {
            let back = !input.away.contains(w) && input.now.timeIntervalSince(since) > laterGrace
            guard input.exists.contains(w), !back else { continue }
            out.later.append(w)
            out.laterSince[w] = since
        }

        var owned = Set(out.cards.values.joined()).union(out.later)
        for k in kept where k.windows.contains(where: input.here.contains) {
            out.looseGroups.append(k.id)
            owned.formUnion(k.windows.filter(input.here.contains))
        }
        out.owned = owned

        // 1b: an app steps aside only when all its windows here are in arrangements.
        var appsWithOwned = Set<String>()
        for w in owned { if let a = input.appOf[w] { appsWithOwned.insert(a) } }
        for app in appsWithOwned {
            let windows = input.appWindows[app] ?? []
            if windows.allSatisfy(owned.contains) { out.hiddenApps.insert(app) }
        }
        return out
    }
}
