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

        public init(pid: Int32, window: UInt32?) {
            self.pid = pid
            self.window = window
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
    public var target: Stop? { stops.first { $0 != current } }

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
    public mutating func back(at time: Double) -> Stop? {
        guard let to = target else { return nil }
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
