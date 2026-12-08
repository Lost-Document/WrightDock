import AppKit

/// Windows snapped side by side (by macOS tiling, Rectangle, or any other
/// tool): edges touching, or a small gap apart, along most of their length.
enum Snap {
    /// Gap allowed between two snapped windows: tiling tools leave 0 to ~16pt.
    /// Windows merely placed near each other are further apart than that.
    static let maxGap: CGFloat = 16
    /// How much of the shorter edge has to be shared.
    static let minShared: CGFloat = 0.6

    /// True if `a` and `b` sit next to each other: left and right, or above
    /// and below. Overlapping windows (one on top of the other) don't count;
    /// edges may overlap by up to `overlap`.
    static func adjacent(_ a: CGRect, _ b: CGRect, overlap: CGFloat = 2) -> Bool {
        func shared(_ a0: CGFloat, _ a1: CGFloat, _ b0: CGFloat, _ b1: CGFloat) -> Bool {
            let overlap = min(a1, b1) - max(a0, b0)
            return overlap >= minShared * min(a1 - a0, b1 - b0)
        }
        func touching(_ end: CGFloat, _ start: CGFloat) -> Bool {
            let gap = start - end
            return gap >= -overlap && gap <= maxGap
        }
        let sideBySide = (touching(a.maxX, b.minX) || touching(b.maxX, a.minX))
            && shared(a.minY, a.maxY, b.minY, b.maxY)
        let stacked = (touching(a.maxY, b.minY) || touching(b.maxY, a.minY))
            && shared(a.minX, a.maxX, b.minX, b.maxX)
        return sideBySide || stacked
    }

    /// Windows that are snapped together, directly or through each other, as
    /// groups of two or more, from the windows showing now, front to back.
    /// Each group runs left to right, then top to bottom; groups in the same
    /// order by their first window (BEHAVIOUR.md 3a, 3b):
    /// - a window mostly covered by one in front of it is out of the way and
    ///   doesn't count (a window snapped over another's place takes it);
    /// - within one cluster, of two windows lying over each other, the one
    ///   already grouped (`keep`) stays and the newcomer is left out; if
    ///   neither is, the one in front. Windows of separate clusters may
    ///   overlap: each stays its own group.
    static func clusters(_ windows: [(id: CGWindowID, frame: CGRect)], keep: Set<CGWindowID> = []) -> [[CGWindowID]] {
        var pool = windows.enumerated().filter { i, w in
            !windows[..<i].contains { covered(w.frame, by: $0.frame) >= hiddenShare }
        }.map(\.element)
        while true {
            let found = connected(pool)
            var dropped = Set<CGWindowID>()
            let frame = Dictionary(pool.map { ($0.id, $0.frame) }, uniquingKeysWith: { a, _ in a })
            let order = Dictionary(pool.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { a, _ in a })
            for cluster in found {
                for a in cluster {
                    for b in cluster where order[a]! < order[b]! && overlaps(frame[a]!, frame[b]!) {
                        let aKept = keep.contains(a), bKept = keep.contains(b)
                        dropped.insert(aKept && !bKept ? b : a)
                    }
                }
            }
            if dropped.isEmpty { return found }
            pool.removeAll { dropped.contains($0.id) }
        }
    }

    /// How much of a window has to be covered to be out of the way.
    static let hiddenShare: CGFloat = 0.7

    /// The share of `back` that `front` covers.
    static func covered(_ back: CGRect, by front: CGRect) -> CGFloat {
        let i = back.intersection(front)
        guard !i.isNull, back.width > 0, back.height > 0 else { return 0 }
        return (i.width * i.height) / (back.width * back.height)
    }

    /// One window lies over part of the other (more than a sliver at the edge).
    static func overlaps(_ a: CGRect, _ b: CGRect) -> Bool {
        let i = a.intersection(b)
        return !i.isNull && i.width > 4 && i.height > 4
    }

    private static func connected(_ windows: [(id: CGWindowID, frame: CGRect)]) -> [[CGWindowID]] {
        var parent = Array(windows.indices)
        func root(_ i: Int) -> Int {
            var i = i
            while parent[i] != i { parent[i] = parent[parent[i]]; i = parent[i] }
            return i
        }
        for i in windows.indices {
            for j in windows.indices where j > i && adjacent(windows[i].frame, windows[j].frame) {
                parent[root(i)] = root(j)
            }
        }
        let byRoot = Dictionary(grouping: windows.indices, by: root)
        func before(_ a: CGRect, _ b: CGRect) -> Bool { a.minX != b.minX ? a.minX < b.minX : a.minY < b.minY }
        return byRoot.values
            .filter { $0.count >= 2 }
            .map { $0.sorted { before(windows[$0].frame, windows[$1].frame) } }
            .sorted { before(windows[$0[0]].frame, windows[$1[0]].frame) }
            .map { $0.map { windows[$0].id } }
    }
}

/// A group of snapped windows, shown as one row in place of their apps.
struct SnapGroup: Identifiable, Equatable {
    struct Member: Equatable {
        let windowID: CGWindowID
        let pid: pid_t
        let app: AppRef
        /// Where the window is (screen coordinates, top left).
        let frame: CGRect
    }

    let members: [Member]
    /// All of its windows are put away (minimized, or their app hidden).
    let minimized: Bool
    /// A remembered group's own id, kept as its windows change.
    var key: String? = nil

    var id: String { key ?? members.map { String($0.windowID) }.joined(separator: "-") }
    var apps: [AppRef] {
        var seen = Set<String>()
        return members.map(\.app).filter { seen.insert($0.key).inserted }
    }
    /// What the card is called: "Pair", "3 windows"… The map beside it
    /// shows how they're laid out.
    var title: String { Snap.title(count: members.count) }
    /// The title with the arrangement in words, for tooltips and VoiceOver,
    /// where the map can't be seen: "Pair, side by side", "3 columns"…
    var layout: String { Snap.spoken(members.map(\.frame)) }

    /// "Zen, Ghostty and Mail", for tooltips and VoiceOver.
    var names: String {
        let n = members.map(\.app.name)
        return n.count <= 1 ? n.joined() : n.dropLast().joined(separator: ", ") + " and " + n.last!
    }
}

extension Snap {
    /// What a group of this many windows is called.
    static func title(count n: Int) -> String { n == 2 ? "Pair" : "\(n) windows" }

    /// A group's title and arrangement in words. Larger groups' arrangements
    /// already say how many ("3 columns"), so they stand alone.
    static func spoken(_ frames: [CGRect]) -> String {
        let shape = describe(frames)
        return frames.count == 2 ? "Pair, \(shape.lowercased())" : shape
    }

    /// A short name for how windows are laid out.
    static func describe(_ frames: [CGRect]) -> String {
        let n = frames.count
        guard n >= 2, let first = frames.first else { return "\(n) windows" }
        let near = { (a: CGFloat, b: CGFloat) in abs(a - b) < 24 }
        if frames.allSatisfy({ near($0.minY, first.minY) && near($0.height, first.height) }) {
            return n == 2 ? "Side by side" : "\(n) columns"
        }
        if frames.allSatisfy({ near($0.minX, first.minX) && near($0.width, first.width) }) {
            return n == 2 ? "Stacked" : "\(n) rows"
        }
        func distinct(_ values: [CGFloat]) -> Int {
            values.sorted().reduce(into: [CGFloat]()) { out, v in if out.last.map({ !near($0, v) }) ?? true { out.append(v) } }.count
        }
        let columns = distinct(frames.map(\.minX)), rows = distinct(frames.map(\.minY))
        if columns * rows == n { return "\(columns) × \(rows) grid" }
        return "Split in \(n)"
    }
}

/// Watches window positions (the window server's list: no Accessibility
/// call, cheap) and keeps the snapped groups. A group forms or breaks only
/// once it has held for two checks in a row, and never while a mouse button
/// is down, so dragging a window past another doesn't flicker the dock.
/// A window that's minimized or hidden stays in its group, where it was.
@MainActor
final class SnapTracker {
    /// Called with the groups on the Space in front whenever they change.
    var onChange: (([SnapGroup]) -> Void)?
    /// Called after every check, changed or not.
    var onCheck: (() -> Void)?
    private var lastOnScreen: Set<CGWindowID> = []
    private var lastHere: UInt64 = 0

    /// On the Space in front (minimized ones: where they were last seen).
    func isOnThisSpace(_ id: CGWindowID) -> Bool { (lastSpace[id] ?? lastHere) == lastHere }

    /// These windows as members, for the ones that still exist, in this order.
    func members(_ ids: [CGWindowID]) -> [SnapGroup.Member] {
        let apps = apps()
        return ids.compactMap { id in
            guard let pid = owner[id], let app = apps[pid], let frame = lastFrame[id] else { return nil }
            return SnapGroup.Member(windowID: id, pid: pid, app: app, frame: frame)
        }
    }

    private var lastMoved: [CGWindowID: Date] = [:]

    /// Windows that moved or resized lately: what's snapped hasn't caught
    /// up with them yet (BEHAVIOUR.md 3f).
    func settling(within seconds: TimeInterval = 3) -> Set<CGWindowID> {
        let now = Date()
        lastMoved = lastMoved.filter { now.timeIntervalSince($0.value) < seconds }
        return Set(lastMoved.keys)
    }

    /// Where each window showing now is (steady frames, as for groups).
    var currentFrames: [CGWindowID: CGRect] { lastFrame.filter { lastOnScreen.contains($0.key) } }

    /// Showing on screen at the last check (not minimized, hidden or elsewhere).
    func isShowing(_ id: CGWindowID) -> Bool { lastOnScreen.contains(id) }
    /// Running apps by process id, from the store.
    var apps: () -> [pid_t: AppRef] = { [:] }

    private var timer: Timer?
    private var committed: [[CGWindowID]] = []
    private var pending: Set<Set<CGWindowID>>?
    /// Groups you split by hand: left apart until they come apart for real.
    private var dismissed: Set<Set<CGWindowID>> = []
    /// Each window's frame and Space when last on screen.
    private var lastFrame: [CGWindowID: CGRect] = [:]
    private var lastSpace: [CGWindowID: UInt64] = [:]
    private var owner: [CGWindowID: pid_t] = [:]
    /// Group windows missing from the window list at the last check.
    private var missing: Set<CGWindowID> = []
    /// Each showing window's frame at the last check.
    private var sample: [CGWindowID: CGRect] = [:]

    /// Where the group's windows are (screen coordinates, top left).
    func frames(of g: SnapGroup) -> [CGWindowID: CGRect] {
        var out: [CGWindowID: CGRect] = [:]
        for m in g.members { out[m.windowID] = lastFrame[m.windowID] }
        return out
    }

    /// Takes a window's new frame at once: after a resize the dock did itself.
    func note(_ id: CGWindowID, frame: CGRect) {
        lastFrame[id] = frame
        sample[id] = frame
    }
    private var published: [SnapGroup] = []

    func start() {
        guard timer == nil else { return }
        timer = Timer.scheduledTimer(withTimeInterval: 0.7, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.check() }
        }
        check()
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        committed = []
        pending = nil
        publish([])
    }

    func ungroup(_ g: SnapGroup) {
        let set = Set(g.members.map(\.windowID))
        dismissed.insert(set)
        committed.removeAll { Set($0) == set }
        publishCommitted()
    }

    func check() {
        let own = ProcessInfo.processInfo.processIdentifier
        let apps = apps()
        // Every window, whatever its size: while minimizing, macOS reports a
        // window as a tiny square for a moment, and it must not look closed.
        let raw = Spaces.screenWindows(onScreenOnly: false).filter { $0.pid != own && apps[$0.pid] != nil }
        let real = Set(Spaces.realWindows(raw).map(\.id))
        let frontToBack = Spaces.screenWindows(onScreenOnly: true).map(\.id)
        let onScreen = Set(frontToBack)
        let here = Spaces.activeSpaceID() ?? 0
        let exists = Set(raw.map(\.id))
        let members = Set(committed.joined())
        let all = raw.filter { real.contains($0.id) || members.contains($0.id) }
        for w in all where onScreen.contains(w.id) && real.contains(w.id) {
            lastSpace[w.id] = here
            // A group's window counts where it has stayed for two checks: while
            // it shrinks into the Dock (or grows back out), it's in between
            // places for a moment, and that moment mustn't split the group.
            let previous = sample[w.id]
            sample[w.id] = w.bounds
            if let previous, previous != w.bounds { lastMoved[w.id] = Date() }
            if !members.contains(w.id) || previous == w.bounds || lastFrame[w.id] == nil {
                lastFrame[w.id] = w.bounds
            }
        }
        sample = sample.filter { onScreen.contains($0.key) }
        owner = Dictionary(raw.map { ($0.id, $0.pid) }, uniquingKeysWith: { a, _ in a })
        lastFrame = lastFrame.filter { exists.contains($0.key) }
        lastSpace = lastSpace.filter { exists.contains($0.key) }

        // Windows showing now, plus group members that are put away.
        // Front to back: only the on-screen list is in stacking order (the
        // list of every window isn't), and which window covers which
        // decides who's snapped (BEHAVIOUR.md 3b). Put away windows last.
        let depth = Dictionary(frontToBack.enumerated().map { ($1, $0) }, uniquingKeysWith: { a, _ in a })
        // Only windows showing: a group whose window is put away is kept by
        // the dock's remembered groups (Ownership), not by snapping.
        let pool = all.filter { onScreen.contains($0.id) }
            .sorted { (depth[$0.id] ?? Int.max) < (depth[$1.id] ?? Int.max) }
            .compactMap { w -> (id: CGWindowID, frame: CGRect, space: UInt64)? in
                guard let f = lastFrame[w.id], f.width >= 150, f.height >= 100 else { return nil }
                return (w.id, f, lastSpace[w.id] ?? here)
            }
        // Only windows on the same Space can be snapped together.
        // Snapped sets before leaving out the ones you split by hand.
        var snapped: Set<Set<CGWindowID>> = []
        func grouping(_ pool: [(id: CGWindowID, frame: CGRect, space: UInt64)]) -> [[CGWindowID]] {
            var found: [[CGWindowID]] = []
            for (_, list) in Dictionary(grouping: pool, by: \.space) {
                found += Snap.clusters(list.map { ($0.id, $0.frame) }, keep: members)
            }
            snapped = Set(found.map(Set.init))
            return found.filter { !dismissed.contains(Set($0)) }
        }
        var found = grouping(pool)
        let next = Set(found.map(Set.init))

        // Closed: gone from the list two checks running.
        let gone = Set(members.filter { !exists.contains($0) })
        let closed = !gone.isEmpty && !gone.isDisjoint(with: missing)
        missing = gone
        if next == Set(committed.map(Set.init)) {
            pending = nil
            committed = found // same groups; keeps their left-to-right order fresh
        } else if closed || (pending == next && NSEvent.pressedMouseButtons == 0) {
            // About to change the groups: first ask each window involved where
            // it really is. The window server's positions can be something
            // else for a while: in Mission Control they're the thumbnails',
            // laid out neatly side by side, which would look snapped.
            let involved = Set(found.joined()).union(members)
            let checked = pool.map { w -> (id: CGWindowID, frame: CGRect, space: UInt64) in
                guard involved.contains(w.id), let pid = owner[w.id],
                      let f = Windows.frame(pid: pid, windowID: w.id) else { return w }
                lastFrame[w.id] = f
                return (w.id, f, w.space)
            }
            found = grouping(checked)
            committed = found
            pending = nil
        } else {
            pending = next
        }
        // A group split by hand is forgotten once its windows are apart.
        dismissed = dismissed.filter { snapped.contains($0) }
        lastOnScreen = onScreen
        lastHere = here
        publishCommitted(onScreen: onScreen, here: here)
        onCheck?()
    }

    private func publishCommitted(onScreen: Set<CGWindowID>? = nil, here: UInt64? = nil) {
        let onScreen = onScreen ?? Set(Spaces.screenWindows(onScreenOnly: true).map(\.id))
        let here = here ?? Spaces.activeSpaceID() ?? 0
        let apps = apps()
        let groups = committed.compactMap { ids -> SnapGroup? in
            guard ids.allSatisfy({ (lastSpace[$0] ?? here) == here }) else { return nil }
            let members = ids.compactMap { id -> SnapGroup.Member? in
                guard let pid = owner[id], let app = apps[pid] else { return nil }
                return SnapGroup.Member(windowID: id, pid: pid, app: app, frame: lastFrame[id] ?? .zero)
            }
            guard members.count == ids.count else { return nil }
            return SnapGroup(members: members, minimized: !ids.contains(where: onScreen.contains))
        }
        publish(groups)
    }

    private func publish(_ groups: [SnapGroup]) {
        guard groups != published else { return }
        published = groups
        onChange?(groups)
    }
}
