import CoreGraphics
import Foundation

/// Rule 9: the one mark a row has.
enum RowMark: Equatable {
    case notRunning, running, front, away, plain

    /// 9a: an app row.
    static func app(running: Bool, front: Bool, everyWindowAway: Bool) -> RowMark {
        guard running else { return .notRunning }
        if everyWindowAway { return .away }
        return front ? .front : .running
    }

    /// 9b: a window row. Put away wins: a minimized window is never "in front".
    static func window(minimized: Bool, hidden: Bool, front: Bool) -> RowMark {
        if minimized || hidden { return .away }
        return front ? .front : .plain
    }
}

/// Rule 7: rows stay put while the pointer is on the dock. A change that
/// would add, remove or reorder rows waits; one that only changes a mark
/// (minimized, in front) shows at once. Pure, so the rule can be checked.
enum RowHold {
    /// After a click or key press in the dock, changes land straight away
    /// for this long: they're answers to what you did (7c).
    static let actingTime: TimeInterval = 2.5

    /// Whether changes that move rows wait right now.
    static func holds(pointerInside: Bool, sinceInput: TimeInterval) -> Bool {
        pointerInside && sinceInput > actingTime
    }

    /// The rows a value makes, without their marks: what can't change while held.
    static func shape(_ windows: [String: [WindowItem]]) -> [String: [CGWindowID]] { windows.mapValues { $0.map(\.id) } }
    static func shape(_ sole: [String: WindowItem]) -> [String: CGWindowID] { sole.mapValues(\.id) }
    static func shape(_ cards: [UUID: SnapGroup]) -> [UUID: [CGWindowID]] { cards.mapValues { $0.members.map(\.windowID) } }
    static func shape(_ groups: [SnapGroup]) -> [[CGWindowID]] { groups.map { $0.members.map(\.windowID) } }
    static func shape(_ apps: [AppRef]) -> [String] { apps.map(\.key) }
}
