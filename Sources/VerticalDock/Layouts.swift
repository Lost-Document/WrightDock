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
