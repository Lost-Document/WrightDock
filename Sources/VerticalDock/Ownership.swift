import Foundation
import CoreGraphics

/// Decides where each window shows in the dock (docs/BEHAVIOUR.md, rules 1
/// and 4): in an open layout's card, in a group's card, or under its app.
/// Pure, so every rule can be checked without real windows; the store feeds
/// it and the views draw what it returns.
enum Ownership {
    struct Group: Equatable {
        let id: String
        let windows: [CGWindowID]
    }

    struct OpenLayout: Equatable {
        let id: UUID
        /// The layout's own windows, in its order.
        var windows: [CGWindowID]
        /// When it opened: its group is given a few seconds to be noticed.
        var since: Date
    }

    struct Input {
        /// Saved layouts in dock order.
        var layouts: [UUID] = []
        /// Layouts open so far.
        var open: [UUID: OpenLayout] = [:]
        /// Layouts closed by hand, left closed while still arranged (4f).
        var closedByHand: Set<UUID> = []
        /// Groups arranged exactly as a saved layout is, by layout (4b).
        var arranged: [UUID: [CGWindowID]] = [:]
        var groups: [Group] = []
        /// Each app's windows on this desktop, where known. An app missing
        /// here has its windows counted from groups and layouts only.
        var appWindows: [String: [CGWindowID]] = [:]
        /// Whose window each is, for windows in groups and open layouts.
        var appOf: [CGWindowID: String] = [:]
        /// Windows that still exist, anywhere.
        var exists: Set<CGWindowID> = []
        /// Windows on the desktop in front (minimized: where last seen).
        var here: Set<CGWindowID> = []
        var now = Date()
    }

    struct Output: Equatable {
        /// Open layouts' cards: their windows, then the groups they joined.
        var cards: [UUID: [CGWindowID]] = [:]
        /// Groups shown as their own card (not taken into a layout's).
        var looseGroups: [String] = []
        /// Windows at home in a card.
        var owned: Set<CGWindowID> = []
        /// Apps whose every window here is in a card: their rows step aside.
        var hiddenApps: Set<String> = []
        /// What's open now, and what stays closed by hand, for next time.
        var open: [UUID: OpenLayout] = [:]
        var closedByHand: Set<UUID> = []
    }

    static let settleTime: TimeInterval = 4

    static func compose(_ input: Input) -> Output {
        var out = Output()
        var open = input.open

        // 4f: closed by hand stays closed until its windows have been apart.
        out.closedByHand = input.closedByHand.filter { input.arranged[$0] != nil }
        // 4b: a group arranged as a layout opens it.
        for (id, windows) in input.arranged where !out.closedByHand.contains(id) {
            if var o = open[id] {
                o.windows += windows.filter { !o.windows.contains($0) }
                open[id] = o
            } else {
                open[id] = OpenLayout(id: id, windows: windows, since: input.now)
            }
        }

        var claimed = Set<CGWindowID>()
        for id in input.layouts {
            guard let o = open[id] else { continue }
            let alive = o.windows.filter { input.exists.contains($0) }
            // 4d: all its windows closed.
            if alive.isEmpty { open[id] = nil; continue }
            // 4e: elsewhere: stays open, out of sight.
            if !alive.contains(where: input.here.contains) { continue }
            let own = alive.filter { !claimed.contains($0) }
            let joined = input.groups.filter { g in g.windows.contains { own.contains($0) } }
            // 4d: none of its windows snapped to anything any more.
            if joined.isEmpty && input.now.timeIntervalSince(o.since) >= settleTime {
                open[id] = nil
                continue
            }
            // 4c: its windows, then the groups they joined.
            var card = own.filter(input.here.contains)
            for g in joined {
                for w in g.windows where !claimed.contains(w) && !card.contains(w) { card.append(w) }
            }
            guard !card.isEmpty else { continue }
            claimed.formUnion(card)
            out.cards[id] = card
        }
        // Layouts no longer saved are no longer open.
        let saved = Set(input.layouts)
        out.open = open.filter { saved.contains($0.key) }

        // Rule 1: a group taken into a layout's card isn't shown again.
        for g in input.groups where !g.windows.contains(where: claimed.contains) {
            out.looseGroups.append(g.id)
            claimed.formUnion(g.windows)
        }
        out.owned = claimed

        // 1b: an app steps aside only when all its windows here are in cards.
        var appsWithOwned = Set<String>()
        for w in claimed { if let a = input.appOf[w] { appsWithOwned.insert(a) } }
        for app in appsWithOwned {
            let windows = input.appWindows[app] ?? []
            if windows.allSatisfy(claimed.contains) { out.hiddenApps.insert(app) }
        }
        return out
    }
}
