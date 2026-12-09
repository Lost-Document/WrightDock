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

    /// Remembers the spots a learning step replaced, newest last, so one
    /// can be gone back to. A spot only counts when it moved for real.
    static func remember(replaced old: [CGWindowID: CGRect], by new: [CGWindowID: CGRect],
                         in history: inout [CGWindowID: [CGRect]], keeping: Int = 6) {
        for (w, was) in old {
            guard let now = new[w], !Ownership.near(was, now) else { continue }
            history[w, default: []].append(was)
            if history[w]!.count > keeping { history[w]!.removeFirst() }
        }
    }

    /// A window snapped on its own and left to settle is learned where it was
    /// snapped, before anything makes it part of a group. When it joins one
    /// and its spot is just where the group has it, that spot is the snap,
    /// not where it floated: the one before it is its spot.
    static func uncontaminate(entering: Set<CGWindowID>, spots: [CGWindowID: CGRect], current: [CGWindowID: CGRect],
                              history: inout [CGWindowID: [CGRect]]) -> [CGWindowID: CGRect] {
        var out = spots
        for w in entering {
            guard let now = current[w], let spot = spots[w], Ownership.near(spot, now),
                  let i = history[w]?.lastIndex(where: { !Ownership.near($0, now) }) else { continue }
            out[w] = history[w]![i]
            history[w] = Array(history[w]![..<i])
        }
        return out
    }

    /// A window shown on its own (visiting) and then moved or resized there:
    /// where it is now is its spot, and where it's visiting. Not once it's
    /// back in its arrangement's place.
    static func edited(visiting: [CGWindowID: CGRect], current: [CGWindowID: CGRect], settling: Set<CGWindowID>,
                       arrivedBy: (CGWindowID) -> Bool, places: (CGWindowID) -> [CGRect]) -> [CGWindowID: CGRect] {
        var out: [CGWindowID: CGRect] = [:]
        for (w, target) in visiting {
            guard !arrivedBy(w), !settling.contains(w), let now = current[w], now.width > 0,
                  !Ownership.near(now, target), !places(w).contains(where: { Ownership.near(now, $0) }) else { continue }
            out[w] = now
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

/// Rule 18d: how a window is recognised again: its app and title.
struct Fingerprint: Codable, Equatable {
    var app: String
    var title: String
}

/// A window's own spot whose window is gone for now (its app quit, or the
/// Mac restarted), kept for a week to be given to a window like it (18e).
struct DormantSpot: Codable, Equatable {
    var print: Fingerprint
    var frame: CGRect
    var seen: Date
}

/// What the dock remembers, as saved to disk (18d).
struct MemoryFile: Codable {
    struct Group: Codable { var id: String; var windows: [CGWindowID]; var frames: [String: CGRect] }
    struct Open: Codable { var layout: UUID; var slots: [String: CGWindowID]; var frames: [String: CGRect] }

    var windows: [String: Fingerprint] = [:]
    var spots: [String: CGRect] = [:]
    var dormant: [DormantSpot] = []
    var groups: [Group] = []
    var open: [Open] = []
    /// Each layout's last arrangement, by slot (18c).
    var layoutLast: [String: [String: CGRect]] = [:]
    var later: [String: Date] = [:]
}

enum MemoryMatch {
    /// How long memory of a window that's gone is kept (18e).
    static let keepFor: TimeInterval = 7 * 24 * 3600

    /// Saved windows that are still the same window: the id exists, and
    /// belongs to the same app.
    static func same(saved: [CGWindowID: Fingerprint], appNow: [CGWindowID: String]) -> Set<CGWindowID> {
        Set(saved.compactMap { id, print in appNow[id] == print.app ? id : nil })
    }

    /// The dormant spot for a window like this one (same app and title), if any.
    static func adopt(_ print: Fingerprint, from dormant: [DormantSpot]) -> Int? {
        dormant.lastIndex { $0.print == print }
    }

    /// Drops what's been gone too long.
    static func prune(_ dormant: [DormantSpot], now: Date) -> [DormantSpot] {
        Array(dormant.filter { now.timeIntervalSince($0.seen) < keepFor }.suffix(500))
    }
}
