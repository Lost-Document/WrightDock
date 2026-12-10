import AppKit

/// A saved arrangement of app windows: which apps, and where each window
/// goes. Positions are fractions of the screen's usable area (inside the
/// menu bar and the dock's space), so a layout still fits after the screen
/// or the dock's width changes.
struct SavedLayout: Codable, Hashable {
    struct Slot: Codable, Hashable {
        var app: AppRef
        /// x, y, width, height as fractions of the usable area, top left origin.
        var frame: CGRect
        /// The window's title when saved: picks among an app's windows.
        var title: String?
    }

    var slots: [Slot]
}

/// A window that can fill a layout's slot.
struct LayoutCandidate: Equatable {
    let id: CGWindowID
    let title: String
    /// Front to back on screen; minimized windows come after showing ones.
    let order: Int
}

enum Layouts {
    /// The main display's usable area, in window server coordinates (top
    /// left origin): what a zoomed window fills.
    @MainActor static func usableArea() -> CGRect {
        guard let screen = NSScreen.screens.first else { return .zero }
        let v = screen.visibleFrame
        return CGRect(x: v.minX, y: screen.frame.maxY - v.maxY, width: v.width, height: v.height)
    }

    static func fraction(_ frame: CGRect, in area: CGRect) -> CGRect {
        guard area.width > 0, area.height > 0 else { return .zero }
        return CGRect(x: (frame.minX - area.minX) / area.width, y: (frame.minY - area.minY) / area.height,
                      width: frame.width / area.width, height: frame.height / area.height)
    }

    /// The frame a slot's fractions stand for now, in whole points.
    static func place(_ fraction: CGRect, in area: CGRect) -> CGRect {
        CGRect(x: (area.minX + fraction.minX * area.width).rounded(),
               y: (area.minY + fraction.minY * area.height).rounded(),
               width: (fraction.width * area.width).rounded(),
               height: (fraction.height * area.height).rounded())
    }

    /// Which window fills each slot (by slot index). Each window is used once.
    /// A window whose title matches the slot's wins; otherwise the frontmost
    /// one left. Slots with no window left are missing from the result.
    /// `filled` are slots already given a window on an earlier look: they and
    /// their windows are left out, and only new picks are returned.
    static func pick(_ slots: [SavedLayout.Slot], from candidates: [String: [LayoutCandidate]],
                     filled: [Int: CGWindowID] = [:]) -> [Int: LayoutCandidate] {
        var used = Set(filled.values)
        var out: [Int: LayoutCandidate] = [:]
        // Title matches first, so a later slot's exact match isn't taken by an
        // earlier slot that would have been happy with any window.
        for (i, slot) in slots.enumerated() where filled[i] == nil {
            guard let title = slot.title,
                  let match = candidates[slot.app.key]?.first(where: { $0.title == title && !used.contains($0.id) })
            else { continue }
            used.insert(match.id)
            out[i] = match
        }
        for (i, slot) in slots.enumerated() where out[i] == nil && filled[i] == nil {
            let left = (candidates[slot.app.key] ?? []).filter { !used.contains($0.id) }
            if let best = left.min(by: { $0.order < $1.order }) {
                used.insert(best.id)
                out[i] = best
            }
        }
        return out
    }

    /// Same apps, each the same number of times, in any order.
    static func sameApps(_ a: [AppRef], _ b: [AppRef]) -> Bool {
        a.map(\.key).sorted() == b.map(\.key).sorted()
    }

    /// Every app of `part`, as many times as it has it, is in `whole`.
    static func contains(_ whole: [AppRef], _ part: [AppRef]) -> Bool {
        var left = Dictionary(whole.map { ($0.key, 1) }, uniquingKeysWith: +)
        for a in part {
            guard let n = left[a.key], n > 0 else { return false }
            left[a.key] = n - 1
        }
        return true
    }

    /// Whether these windows are where the layout puts them: each slot has a
    /// window of its app within `tolerance` (a fraction of the usable area) of
    /// its spot, and no window is left over.
    static func matches(_ layout: SavedLayout, windows: [(app: AppRef, frame: CGRect)], area: CGRect,
                        tolerance: CGFloat = 0.02) -> Bool {
        assign(layout, windows: windows.enumerated().map { (CGWindowID($0.offset), $0.element.app, $0.element.frame) },
               area: area, tolerance: tolerance) != nil
    }

    /// Which window is in each slot, if these windows are arranged as the
    /// layout is (as `matches`).
    static func assign(_ layout: SavedLayout, windows: [(id: CGWindowID, app: AppRef, frame: CGRect)], area: CGRect,
                       tolerance: CGFloat = 0.02) -> [Int: CGWindowID]? {
        guard sameApps(layout.slots.map(\.app), windows.map(\.app)) else { return nil }
        var left = windows.map { (id: $0.id, key: $0.app.key, frame: fraction($0.frame, in: area)) }
        var out: [Int: CGWindowID] = [:]
        for (s, slot) in layout.slots.enumerated() {
            guard let i = left.firstIndex(where: { w in
                w.key == slot.app.key
                    && abs(w.frame.minX - slot.frame.minX) <= tolerance && abs(w.frame.minY - slot.frame.minY) <= tolerance
                    && abs(w.frame.maxX - slot.frame.maxX) <= tolerance && abs(w.frame.maxY - slot.frame.maxY) <= tolerance
            }) else { return nil }
            out[s] = left[i].id
            left.remove(at: i)
        }
        return out
    }

    /// "Obsidian + Zen": the apps in a layout, each once.
    static func suggestedName(_ apps: [AppRef]) -> String {
        var seen = Set<String>()
        return apps.filter { seen.insert($0.key).inserted }.map(\.name).joined(separator: " + ")
    }
}

/// Rule 24: room for one more window in an arrangement.
enum MakeSpace {
    /// Where `n` windows go in `box`: up to three as equal columns, four or
    /// more in two equal rows (the last cell takes what's left, so the cells
    /// always fill the box exactly). In whole points. Reading order.
    static func cells(_ n: Int, in box: CGRect) -> [CGRect] {
        guard n > 0 else { return [] }
        let rows = n <= 3 ? 1 : 2
        var out: [CGRect] = []
        var left = n
        for r in 0..<rows {
            let inRow = r == rows - 1 ? left : Int((Double(n) / Double(rows)).rounded(.up))
            let top = (box.minY + box.height * CGFloat(r) / CGFloat(rows)).rounded()
            let bottom = r == rows - 1 ? box.maxY : (box.minY + box.height * CGFloat(r + 1) / CGFloat(rows)).rounded()
            for c in 0..<inRow {
                let l = (box.minX + box.width * CGFloat(c) / CGFloat(inRow)).rounded()
                let rgt = c == inRow - 1 ? box.maxX : (box.minX + box.width * CGFloat(c + 1) / CGFloat(inRow)).rounded()
                out.append(CGRect(x: l, y: top, width: rgt - l, height: bottom - top))
            }
            left -= inRow
        }
        return out
    }

    /// The room the arrangement keeps: where its windows are now, or the
    /// whole usable area when they take up little of it.
    static func box(of frames: [CGRect], area: CGRect) -> CGRect {
        guard let first = frames.first else { return area }
        let union = frames.dropFirst().reduce(first) { $0.union($1) }.intersection(area)
        return union.width >= area.width * 0.4 && union.height >= area.height * 0.4 ? union : area
    }

    /// The new frames: each existing window keeps its place in reading
    /// order, the newcomer last (or `after` that index of `existing`).
    /// Returns the existing frames in the order given, and the newcomer's.
    static func plan(existing: [CGRect], in box: CGRect, after: Int? = nil) -> (existing: [CGRect], newcomer: CGRect) {
        let order = existing.indices.sorted { a, b in
            let (fa, fb) = (existing[a], existing[b])
            if abs(fa.minY - fb.minY) > box.height / 4 { return fa.minY < fb.minY }
            return fa.minX < fb.minX
        }
        var slots = order
        let cells = cells(existing.count + 1, in: box)
        // The newcomer's cell: after the chosen window, else last.
        let newcomerSlot = after.flatMap { order.firstIndex(of: $0) }.map { $0 + 1 } ?? existing.count
        var out = [CGRect](repeating: .zero, count: existing.count)
        slots.insert(-1, at: min(newcomerSlot, slots.count))
        var newcomer = box
        for (cell, who) in zip(cells, slots) {
            if who < 0 { newcomer = cell } else { out[who] = cell }
        }
        return (out, newcomer)
    }
}
