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
        /// Where each window is.
        var frames: [CGWindowID: CGRect] = [:]
    }

    struct OpenLayout: Equatable {
        let id: UUID
        /// Which window fills each of the layout's slots.
        var slots: [Int: CGWindowID]
        /// The last arrangement while its windows were snapped by themselves
        /// (4g): bringing it back puts them there.
        var frames: [CGWindowID: CGRect] = [:]
        /// When it opened: its group is given a few seconds to be noticed.
        var since: Date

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
        /// Open layouts' cards: their own windows here (4c).
        var cards: [UUID: [CGWindowID]] = [:]
        /// Groups shown as their own card: all but those that are a layout.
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
        let groupFrames = input.groups.reduce(into: [CGWindowID: CGRect]()) { $0.merge($1.frames) { a, _ in a } }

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

        var claimed = Set<CGWindowID>()   // by a layout: one layout per window
        var layoutGroups = Set<String>()  // groups that are a layout
        for id in input.layouts {
            guard var o = open[id] else { continue }
            let alive = o.windows.filter { input.exists.contains($0) }
            // 4d: all its windows closed.
            if alive.isEmpty { open[id] = nil; continue }
            // 4e: elsewhere: stays open, out of sight.
            if !alive.contains(where: input.here.contains) { continue }
            let joined = input.groups.filter { g in g.windows.contains { alive.contains($0) } }
            // 4d: none of its windows snapped to anything any more.
            if joined.isEmpty && input.now.timeIntervalSince(o.since) >= settleTime {
                open[id] = nil
                continue
            }
            // 4g: snapped by themselves: remember where they are.
            if joined.contains(where: { Set($0.windows) == Set(alive) }) {
                for w in alive { if let f = groupFrames[w] { o.frames[w] = f } }
                open[id] = o
            }
            // 1.2: a group made only of its windows is this layout.
            for g in joined where Set(g.windows).isSubset(of: Set(alive)) { layoutGroups.insert(g.id) }
            let card = alive.filter { input.here.contains($0) && !claimed.contains($0) }
            guard !card.isEmpty else { continue }
            claimed.formUnion(card)
            out.cards[id] = card
        }
        // Layouts no longer saved are no longer open.
        let saved = Set(input.layouts)
        out.open = open.filter { saved.contains($0.key) }

        var owned = claimed
        for g in input.groups where !layoutGroups.contains(g.id) {
            out.looseGroups.append(g.id)
            owned.formUnion(g.windows)
        }
        out.owned = owned

        // 1b: an app steps aside only when all its windows here are in cards.
        var appsWithOwned = Set<String>()
        for w in owned { if let a = input.appOf[w] { appsWithOwned.insert(a) } }
        for app in appsWithOwned {
            let windows = input.appWindows[app] ?? []
            if windows.allSatisfy(owned.contains) { out.hiddenApps.insert(app) }
        }
        return out
    }
}
