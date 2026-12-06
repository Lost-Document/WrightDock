import CoreGraphics
import Foundation

/// Rule 18a, 18b: each window's own spot, its size and place while it's in
/// no arrangement. Pure, so the rule can be checked.
enum OwnSpots {
    /// Learns where loose windows are, once they've settled.
    static func learn(_ spots: [CGWindowID: CGRect], current: [CGWindowID: CGRect], arranged: Set<CGWindowID>,
                      settling: Set<CGWindowID>, holding: Bool) -> [CGWindowID: CGRect] {
        guard !holding else { return spots }
        var out = spots
        for (w, frame) in current where !arranged.contains(w) && !settling.contains(w) && frame.width > 0 {
            out[w] = frame
        }
        return out
    }

    /// 18b: where an arrangement's windows go when you close or ungroup it:
    /// each to its own spot, except those still in another arrangement, and
    /// those already there.
    static func returning(_ windows: [CGWindowID], spots: [CGWindowID: CGRect], current: [CGWindowID: CGRect],
                          stillArranged: Set<CGWindowID>) -> [(window: CGWindowID, frame: CGRect)] {
        windows.compactMap { w in
            guard !stillArranged.contains(w), let spot = spots[w] else { return nil }
            if let now = current[w], Ownership.near(now, spot) { return nil }
            return (w, spot)
        }
    }
}
