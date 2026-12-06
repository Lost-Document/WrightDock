import CoreGraphics
import Foundation

/// Rule 10: the windows you've been in, most recent first. Pure, so the
/// rule can be checked.
struct Trail: Equatable {
    /// Windows, most recent first.
    private(set) var windows: [CGWindowID] = []
    /// In front now, and since when: it joins the trail after `dwell`.
    private var candidate: CGWindowID?
    private var since = Date.distantPast

    /// How long a window has to be in front to count (10a).
    static let dwell: TimeInterval = 1
    static let length = 20

    /// The window in front now.
    mutating func note(front: CGWindowID?, at now: Date) {
        guard let front else { return }
        if front != candidate {
            candidate = front
            since = now
        }
        if now.timeIntervalSince(since) >= Self.dwell, windows.first != front { put(front) }
    }

    /// Where Back goes: the latest window before the current one that still
    /// exists (10b, 10c).
    func back(exists: (CGWindowID) -> Bool) -> CGWindowID? {
        windows.dropFirst().first(where: exists)
    }

    /// Back was taken to `w`: it's the current one straight away, so pressing
    /// again flips back (10b).
    mutating func went(to w: CGWindowID, at now: Date) {
        put(w)
        candidate = w
        since = now.addingTimeInterval(-Self.dwell)
    }

    /// Closed windows leave the trail (10c).
    mutating func keep(_ exists: (CGWindowID) -> Bool) {
        windows.removeAll { !exists($0) }
    }

    private mutating func put(_ w: CGWindowID) {
        windows.removeAll { $0 == w }
        windows.insert(w, at: 0)
        if windows.count > Self.length { windows.removeLast() }
    }
}
