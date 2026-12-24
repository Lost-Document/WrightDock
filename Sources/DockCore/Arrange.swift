import CoreGraphics
import Foundation

/// A saved arrangement of windows: which apps, and where each window goes.
/// Places are fractions of the screen's usable area (inside the menu bar and
/// the dock's space), so a layout still fits after the screen changes.
public struct SavedLayout: Codable, Hashable, Sendable {
    public struct Slot: Codable, Hashable, Sendable {
        public var app: AppRef
        /// x, y, width, height as fractions of the usable area, top left origin.
        public var box: CGRect
        /// The window's title when saved: picks among an app's windows.
        public var title: String?

        public init(app: AppRef, box: CGRect, title: String? = nil) {
            self.app = app
            self.box = box
            self.title = title
        }
    }

    public var slots: [Slot]

    public init(slots: [Slot]) { self.slots = slots }
}

public enum Arrange {
    public static let left = CGRect(x: 0, y: 0, width: 0.5, height: 1)
    public static let right = CGRect(x: 0.5, y: 0, width: 0.5, height: 1)
    public static let full = CGRect(x: 0, y: 0, width: 1, height: 1)
    public static let top = CGRect(x: 0, y: 0, width: 1, height: 0.5)
    public static let bottom = CGRect(x: 0, y: 0.5, width: 1, height: 0.5)
    public static let topLeft = CGRect(x: 0, y: 0, width: 0.5, height: 0.5)
    public static let topRight = CGRect(x: 0.5, y: 0, width: 0.5, height: 0.5)
    public static let bottomLeft = CGRect(x: 0, y: 0.5, width: 0.5, height: 0.5)
    public static let bottomRight = CGRect(x: 0.5, y: 0.5, width: 0.5, height: 0.5)
    public static let leftThird = CGRect(x: 0, y: 0, width: 1.0 / 3, height: 1)
    public static let middleThird = CGRect(x: 1.0 / 3, y: 0, width: 1.0 / 3, height: 1)
    public static let rightThird = CGRect(x: 2.0 / 3, y: 0, width: 1.0 / 3, height: 1)
    public static let leftTwoThirds = CGRect(x: 0, y: 0, width: 2.0 / 3, height: 1)
    public static let rightTwoThirds = CGRect(x: 1.0 / 3, y: 0, width: 2.0 / 3, height: 1)
    public static let centre = CGRect(x: 0.15, y: 0.1, width: 0.7, height: 0.8)

    /// Every named place, for menus and checks.
    public static let named: [(String, CGRect)] = [
        ("Left Half", left), ("Right Half", right), ("Fill", full), ("Top Half", top), ("Bottom Half", bottom),
        ("Top Left", topLeft), ("Top Right", topRight), ("Bottom Left", bottomLeft), ("Bottom Right", bottomRight),
        ("Left Third", leftThird), ("Middle Third", middleThird), ("Right Third", rightThird),
        ("Left Two Thirds", leftTwoThirds), ("Right Two Thirds", rightTwoThirds), ("Centre", centre),
    ]

    public enum Side: Sendable { case left, right }

    /// What the left or right key gives: the half, and pressed again with the
    /// window already there, a third, then two thirds, then the half again.
    /// `current` is where the window is now, as a fraction of the usable area.
    public static func next(_ side: Side, from current: CGRect?) -> CGRect {
        let steps = side == .left ? [left, leftThird, leftTwoThirds] : [right, rightThird, rightTwoThirds]
        guard let current, let i = steps.firstIndex(where: { close($0, current) }) else { return steps[0] }
        return steps[(i + 1) % steps.count]
    }

    /// Near enough to be the same place: a gap between windows, or an app
    /// that sizes in whole character cells, moves a window a little.
    public static func close(_ a: CGRect, _ b: CGRect, within t: CGFloat = 0.025) -> Bool {
        abs(a.minX - b.minX) < t && abs(a.minY - b.minY) < t && abs(a.maxX - b.maxX) < t && abs(a.maxY - b.maxY) < t
    }

    /// The frame for a place, with a gap: the whole gap at the screen's
    /// edges, half of it at an inner edge, so two windows side by side are
    /// one gap apart.
    public static func frame(of box: CGRect, in area: CGRect, gap: CGFloat) -> CGRect {
        let f = frame(of: box, in: area)
        guard gap > 0 else { return f }
        let l = box.minX < 0.001 ? gap : gap / 2, r = box.maxX > 0.999 ? gap : gap / 2
        let t = box.minY < 0.001 ? gap : gap / 2, b = box.maxY > 0.999 ? gap : gap / 2
        return CGRect(x: f.minX + l, y: f.minY + t, width: max(50, f.width - l - r), height: max(50, f.height - t - b)).integral
    }

    /// The place a frame stands for: `frame(of:in:gap:)` the other way round.
    public static func box(of frame: CGRect, in area: CGRect, gap: CGFloat) -> CGRect {
        guard gap > 0 else { return fraction(of: frame, in: area) }
        func out(_ d: CGFloat) -> CGFloat { d <= gap + 3 ? min(d, gap) : gap / 2 }
        let l = out(max(0, frame.minX - area.minX)), r = out(max(0, area.maxX - frame.maxX))
        let t = out(max(0, frame.minY - area.minY)), b = out(max(0, area.maxY - frame.maxY))
        return fraction(of: CGRect(x: frame.minX - l, y: frame.minY - t, width: frame.width + l + r, height: frame.height + t + b), in: area)
    }

    /// What's left of a display for windows beside a strip at its edge. macOS
    /// may already keep that space free (`usable` stops short of the edge); what
    /// it doesn't, comes off here. Only the width is looked at, so it works in
    /// either direction of up.
    public static func clear(of strip: CGFloat, onRight: Bool, usable: CGRect, display: CGRect) -> CGRect {
        var r = usable
        if onRight {
            r.size.width = max(0, min(usable.maxX, display.maxX - strip) - usable.minX)
        } else {
            r.origin.x = max(usable.minX, display.minX + strip)
            r.size.width = max(0, usable.maxX - r.minX)
        }
        return r
    }

    /// Whether a macOS Dock at this side would be on this display: it's on the
    /// one that's furthest out.
    public static func isOutermost(_ display: CGRect, among others: [CGRect], onRight: Bool) -> Bool {
        !others.contains { onRight ? $0.maxX > display.maxX + 1 : $0.minX < display.minX - 1 }
    }

    /// Which display a window is on: the area it overlaps most, or the
    /// nearest one if it overlaps none. The first area when nothing is known.
    public static func home(of frame: CGRect?, among areas: [CGRect]) -> CGRect {
        guard let first = areas.first else { return .zero }
        guard let frame else { return first }
        func overlap(_ a: CGRect) -> CGFloat { let i = a.intersection(frame); return i.isNull ? 0 : i.width * i.height }
        if let best = areas.max(by: { overlap($0) < overlap($1) }), overlap(best) > 0 { return best }
        func distance(_ a: CGRect) -> CGFloat { hypot(a.midX - frame.midX, a.midY - frame.midY) }
        return areas.min(by: { distance($0) < distance($1) }) ?? first
    }

    /// Where a window let go at the pointer would snap: at the left or right
    /// edge of the screen, that half; near a corner, that quarter; at the
    /// top, the whole screen. Nil anywhere else. Top left origin.
    public static func snap(pointer p: CGPoint, screen: CGRect, edge: CGFloat = 5, corner: CGFloat = 110) -> CGRect? {
        let atLeft = p.x <= screen.minX + edge, atRight = p.x >= screen.maxX - edge - 1
        let atTop = p.y <= screen.minY + edge
        let nearTop = p.y <= screen.minY + corner, nearBottom = p.y >= screen.maxY - corner
        let nearLeft = p.x <= screen.minX + corner, nearRight = p.x >= screen.maxX - corner
        if atLeft { return nearTop ? topLeft : (nearBottom ? bottomLeft : left) }
        if atRight { return nearTop ? topRight : (nearBottom ? bottomRight : right) }
        if atTop { return nearLeft ? topLeft : (nearRight ? topRight : full) }
        return nil
    }

    public static func fraction(of frame: CGRect, in area: CGRect) -> CGRect {
        guard area.width > 0, area.height > 0 else { return .zero }
        return CGRect(x: (frame.minX - area.minX) / area.width, y: (frame.minY - area.minY) / area.height,
                      width: frame.width / area.width, height: frame.height / area.height)
    }

    /// The frame a fraction stands for now, in whole points.
    public static func frame(of box: CGRect, in area: CGRect) -> CGRect {
        CGRect(x: (area.minX + box.minX * area.width).rounded(), y: (area.minY + box.minY * area.height).rounded(),
               width: (box.width * area.width).rounded(), height: (box.height * area.height).rounded())
    }

    /// Which window fills each slot (by slot index). Each window is used once.
    /// A window whose title matches the slot's wins; otherwise one that's out
    /// before a minimized one, oldest first. Slots with no window are missing.
    public static func assign(_ slots: [SavedLayout.Slot], windows: [String: [WindowInfo]]) -> [Int: WindowInfo] {
        var used = Set<UInt32>()
        var out: [Int: WindowInfo] = [:]
        // Title matches first, so a later slot's exact match isn't taken by an
        // earlier slot that would have been happy with any window.
        for (i, slot) in slots.enumerated() {
            guard let title = slot.title,
                  let match = windows[slot.app.path]?.first(where: { $0.title == title && !used.contains($0.id) }) else { continue }
            used.insert(match.id)
            out[i] = match
        }
        for (i, slot) in slots.enumerated() where out[i] == nil {
            let left = (windows[slot.app.path] ?? []).filter { !used.contains($0.id) }
            if let best = left.min(by: { ($0.minimized ? 1 : 0, $0.id) < ($1.minimized ? 1 : 0, $1.id) }) {
                used.insert(best.id)
                out[i] = best
            }
        }
        return out
    }
}

/// The windows you've been in, most recent first, for Back.
public struct Trail: Sendable {
    public struct Stop: Hashable, Sendable {
        public var pid: Int32
        public var window: UInt32?
        /// The split it was out in, if it was: Back brings that out again.
        public var split: UUID?

        public init(pid: Int32, window: UInt32?, split: UUID? = nil) {
            self.pid = pid
            self.window = window
            self.split = split
        }
    }

    /// Where you were before the current window, most recent first.
    public private(set) var stops: [Stop] = []
    public private(set) var current: Stop?
    private var since: Double = 0

    /// A window counts once it has been in front this long, so passing
    /// through one on the way somewhere doesn't.
    public static let dwell: Double = 1

    public init() {}

    /// Where Back goes.
    public var target: Stop? { target(skipping: { _ in false }) }

    /// Where Back goes when some stops don't count as somewhere else: the
    /// windows of the split the current one is in.
    public func target(skipping skip: (Stop) -> Bool) -> Stop? { stops.first { $0 != current && !skip($0) } }

    /// Call whenever what's in front is read. `time` in seconds.
    public mutating func note(_ front: Stop?, at time: Double) {
        guard front != current else { return }
        if let c = current, time - since >= Self.dwell { push(c) }
        current = front
        since = time
        stops.removeAll { $0 == front }
    }

    /// Goes back: returns where to, and remembers where you were, so Back
    /// again returns you (two windows can be flipped between).
    public mutating func back(at time: Double, skipping skip: (Stop) -> Bool = { _ in false }) -> Stop? {
        guard let to = target(skipping: skip) else { return nil }
        if let c = current { push(c) }
        stops.removeAll { $0 == to }
        current = to
        since = time
        return to
    }

    /// Forgets apps that have quit and windows that have closed. `windows` is
    /// every window that's known to exist; nil when windows can't be read.
    public mutating func prune(pids: Set<Int32>, windows: Set<UInt32>? = nil) {
        stops.removeAll { stop in
            if !pids.contains(stop.pid) { return true }
            if let windows, let w = stop.window { return !windows.contains(w) }
            return false
        }
    }

    private mutating func push(_ stop: Stop) {
        stops.removeAll { $0 == stop }
        stops.insert(stop, at: 0)
        if stops.count > 30 { stops.removeLast() }
    }
}
