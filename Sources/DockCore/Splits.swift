import CoreGraphics
import Foundation

/// One window's part in a split. It has two places: its tile in the split,
/// and where it was before it joined, which is where it goes when it's
/// brought out by itself.
public struct Pane: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    public var app: AppRef
    /// The window, while it exists. Nil for an app that isn't running.
    public var window: UInt32?
    /// The window's title when last seen: finds it again after a restart.
    public var title: String?
    /// Its tile, as fractions of the usable screen, top left origin.
    public var box: CGRect
    /// Where it is by itself, in screen points. Nil until it's first been tiled.
    public var alone: CGRect?
    /// Its window was closed while the app went on: another window of the
    /// app isn't taken for it until you ask for the split.
    public var closed: Bool?

    public init(id: UUID = UUID(), app: AppRef, window: UInt32? = nil, title: String? = nil, box: CGRect = Arrange.full, alone: CGRect? = nil) {
        self.id = id
        self.app = app
        self.window = window
        self.title = title
        self.box = box
        self.alone = alone
    }
}

/// Windows that come out together, tiled.
public struct Split: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    public var name: String?
    public var panes: [Pane]

    public init(id: UUID = UUID(), name: String? = nil, panes: [Pane]) {
        self.id = id
        self.name = name
        self.panes = panes
    }

    /// Left to right, then top to bottom, as you'd read the little map.
    public var inOrder: [Pane] {
        panes.sorted { ($0.box.minX.rounded3, $0.box.minY.rounded3) < ($1.box.minX.rounded3, $1.box.minY.rounded3) }
    }

    /// "Mail + Notes", for where there are no rows under it to say so.
    public var contents: String { name ?? inOrder.map(\.app.name).joined(separator: " + ") }
}

private extension CGFloat {
    var rounded3: CGFloat { (self * 1000).rounded() }
}

/// Every split. A window is in one at most, and a split has two panes or more.
public struct Splits: Equatable, Sendable {
    public private(set) var all: [Split]
    public static let most = 6

    public init(_ all: [Split] = []) { self.all = all.filter { $0.panes.count >= 2 } }

    public subscript(id: UUID) -> Split? { all.first { $0.id == id } }

    public func holding(pane id: UUID) -> Split? { all.first { $0.panes.contains { $0.id == id } } }

    public func pane(_ id: UUID) -> Pane? { all.lazy.flatMap(\.panes).first { $0.id == id } }

    /// The pane a window is in. An app with no particular window asked for
    /// is found by its only pane.
    public func pane(window: UInt32?, app path: String) -> Pane? {
        let mine = all.flatMap(\.panes).filter { $0.app.path == path }
        if let window { return mine.first { $0.window == window } }
        return mine.count == 1 ? mine[0] : nil
    }

    /// Every window that's in a split, apart from `except`.
    public func windows(except: UUID? = nil) -> Set<UInt32> {
        Set(all.filter { $0.id != except }.flatMap(\.panes).compactMap(\.window))
    }

    public mutating func update(_ id: UUID, _ change: (inout Split) -> Void) {
        guard let i = all.firstIndex(where: { $0.id == id }) else { return }
        change(&all[i])
    }

    public mutating func update(pane id: UUID, _ change: (inout Pane) -> Void) {
        for i in all.indices {
            if let j = all[i].panes.firstIndex(where: { $0.id == id }) { change(&all[i].panes[j]) }
        }
    }

    public mutating func add(_ split: Split) {
        all.removeAll { $0.id == split.id }
        if split.panes.count >= 2 { all.append(split) }
    }

    public mutating func remove(_ id: UUID) { all.removeAll { $0.id == id } }

    /// Two windows become a split: `first` at the left, `second` at the right.
    /// Each leaves the split it was in, and keeps where it was by itself.
    public mutating func make(_ first: Pane, _ second: Pane) -> UUID {
        var a = first, b = second
        leave(first.id)
        leave(second.id)
        a.box = Arrange.left
        b.box = Arrange.right
        let split = Split(panes: [a, b])
        all.append(split)
        return split.id
    }

    /// A window joins a split. The pane it's put beside gives it half its
    /// tile; with none named, the biggest one does. False when it's full.
    public mutating func join(_ pane: Pane, to id: UUID, beside other: UUID? = nil, aspect: CGFloat) -> Bool {
        guard let split = self[id] else { return false }
        if split.panes.contains(where: { $0.id == pane.id }) { return true }
        guard split.panes.count < Self.most else { return false }
        leave(pane.id)
        guard let i = all.firstIndex(where: { $0.id == id }) else { return false }
        let at = all[i].panes.firstIndex { $0.id == other } ?? Tiling.biggest(all[i].panes.map(\.box))
        let (keeps, gives) = Tiling.divide(all[i].panes[at].box, aspect: aspect)
        all[i].panes[at].box = keeps
        var new = pane
        new.box = gives
        all[i].panes.append(new)
        return true
    }

    /// A window leaves its split, and the ones beside it take its room. The
    /// last two part ways together.
    public mutating func leave(_ pane: UUID, aspect: CGFloat = 1.6) {
        guard let i = all.firstIndex(where: { $0.panes.contains { $0.id == pane } }),
              let j = all[i].panes.firstIndex(where: { $0.id == pane }) else { return }
        let boxes = Tiling.closing(j, in: all[i].panes.map(\.box), aspect: aspect)
        all[i].panes.remove(at: j)
        for k in all[i].panes.indices { all[i].panes[k].box = boxes[k] }
        if all[i].panes.count < 2 { all.remove(at: i) }
    }

    public mutating func swap(_ a: UUID, _ b: UUID) {
        guard let x = pane(a)?.box, let y = pane(b)?.box else { return }
        update(pane: a) { $0.box = y }
        update(pane: b) { $0.box = x }
    }

    /// Matches panes with the windows that exist now. `existing`: every
    /// window there is, on any desktop; nil when that can't be read.
    public mutating func bind(_ state: SystemState, existing: Set<UInt32>?) {
        var apps: [String: RunningApp] = [:]
        var owner: [UInt32: String] = [:]
        for app in state.apps {
            if apps[app.path] == nil { apps[app.path] = app }
            for w in app.windows { owner[w.id] = app.path }
        }
        for i in all.indices {
            for j in all[i].panes.indices {
                let pane = all[i].panes[j]
                guard apps[pane.app.path] != nil else {
                    all[i].panes[j].window = nil
                    all[i].panes[j].closed = nil
                    continue
                }
                guard let id = pane.window else { continue }
                if let path = owner[id] {
                    if path != pane.app.path { all[i].panes[j].window = nil }
                } else if existing?.contains(id) == false {
                    all[i].panes[j].window = nil
                    all[i].panes[j].closed = true
                }
            }
        }
        var taken = windows()
        for i in all.indices {
            for j in all[i].panes.indices {
                let pane = all[i].panes[j]
                guard let app = apps[pane.app.path] else { continue }
                if pane.window == nil {
                    let free = app.windows.filter { !taken.contains($0.id) }
                    let found = free.first { $0.title == pane.title && $0.title != "Untitled" }
                        ?? (pane.closed != true && app.windows.count == 1 ? free.first : nil)
                    if let found {
                        all[i].panes[j].window = found.id
                        all[i].panes[j].closed = nil
                        taken.insert(found.id)
                    }
                }
                if let w = app.windows.first(where: { $0.id == all[i].panes[j].window }) { all[i].panes[j].title = w.title }
            }
        }
    }

    /// Nothing but titles differ: those change all the time.
    public func sameBut(titlesOf other: Splits) -> Bool {
        func plain(_ s: Splits) -> [Split] {
            s.all.map { split in
                var split = split
                for i in split.panes.indices { split.panes[i].title = nil }
                return split
            }
        }
        return plain(self) == plain(other)
    }
}

/// Sharing out the screen. Boxes are fractions of it, top left origin;
/// `aspect` is its width over its height.
public enum Tiling {
    /// Halves the longer side: the first half stays, the second is given.
    public static func divide(_ b: CGRect, aspect: CGFloat) -> (CGRect, CGRect) {
        if b.width * aspect > b.height {
            return (CGRect(x: b.minX, y: b.minY, width: b.width / 2, height: b.height),
                    CGRect(x: b.midX, y: b.minY, width: b.width / 2, height: b.height))
        }
        return (CGRect(x: b.minX, y: b.minY, width: b.width, height: b.height / 2),
                CGRect(x: b.minX, y: b.midY, width: b.width, height: b.height / 2))
    }

    /// The biggest box; of equals, the last.
    public static func biggest(_ boxes: [CGRect]) -> Int {
        var best = 0
        for i in boxes.indices where boxes[i].width * boxes[i].height > boxes[best].width * boxes[best].height - 0.001 { best = i }
        return best
    }

    /// An even arrangement for this many windows: two halves; then a half and
    /// two quarters; then four quarters; and so on.
    public static func even(_ count: Int, aspect: CGFloat) -> [CGRect] {
        fill([Arrange.full], count, aspect: aspect)
    }

    private static func fill(_ regions: [CGRect], _ count: Int, aspect: CGFloat) -> [CGRect] {
        var boxes = regions
        while !boxes.isEmpty, boxes.count < count {
            let i = biggest(boxes)
            let (a, b) = divide(boxes[i], aspect: aspect)
            boxes[i] = a
            boxes.insert(b, at: i + 1)
        }
        return boxes
    }

    /// One box goes; the ones along one of its sides that together span
    /// exactly that side grow over it. The boxes that are left, in order.
    /// Two left as flat strips are turned to stand side by side (or the other
    /// way on an upright screen), keeping their shares.
    public static func closing(_ i: Int, in boxes: [CGRect], aspect: CGFloat = 1.6) -> [CGRect] {
        let gone = boxes[i]
        var left = boxes
        left.remove(at: i)
        let t: CGFloat = 0.02
        func near(_ a: CGFloat, _ b: CGFloat) -> Bool { abs(a - b) < t }
        // Boxes touching one side, if they fill it and stay within it.
        func along(_ touches: (CGRect) -> Bool, _ span: (CGRect) -> (CGFloat, CGFloat)) -> [Int]? {
            let (from, to) = span(gone)
            let found = left.indices.filter { k in
                let s = span(left[k])
                return touches(left[k]) && s.1 > from + t && s.0 < to - t
            }
            guard !found.isEmpty, found.allSatisfy({ span(left[$0]).0 > from - t && span(left[$0]).1 < to + t }) else { return nil }
            let total = found.reduce(CGFloat(0)) { $0 + span(left[$1]).1 - span(left[$1]).0 }
            return near(total, to - from) ? found : nil
        }
        let tall: (CGRect) -> (CGFloat, CGFloat) = { ($0.minY, $0.maxY) }, wide: (CGRect) -> (CGFloat, CGFloat) = { ($0.minX, $0.maxX) }
        if let k = along({ near($0.maxY, gone.minY) }, wide) {
            for j in k { left[j].size.height = gone.maxY - left[j].minY }
        } else if let k = along({ near($0.minY, gone.maxY) }, wide) {
            for j in k { left[j] = CGRect(x: left[j].minX, y: gone.minY, width: left[j].width, height: left[j].maxY - gone.minY) }
        } else if let k = along({ near($0.maxX, gone.minX) }, tall) {
            for j in k { left[j].size.width = gone.maxX - left[j].minX }
        } else if let k = along({ near($0.minX, gone.maxX) }, tall) {
            for j in k { left[j] = CGRect(x: gone.minX, y: left[j].minY, width: left[j].maxX - gone.minX, height: left[j].height) }
        }
        if left.count == 2 {
            let turned = left.map { CGRect(x: $0.minY, y: $0.minX, width: $0.height, height: $0.width) }
            if aspect > 1.2, left.allSatisfy({ near($0.width, 1) }), near(left[0].height + left[1].height, 1) { return turned }
            if aspect < 0.8, left.allSatisfy({ near($0.height, 1) }), near(left[0].width + left[1].width, 1) { return turned }
        }
        return left
    }

    /// One box has a new size: every edge that was in line with one it moved
    /// moves too, so nothing overlaps and nothing opens up. Nil if that would
    /// leave some box too small to use.
    public static func resizing(_ i: Int, to new: CGRect, in boxes: [CGRect]) -> [CGRect]? {
        let old = boxes[i]
        let t: CGFloat = 0.02
        func edge(_ v: CGFloat, _ pairs: [(CGFloat, CGFloat)]) -> CGFloat {
            for (was, now) in pairs where abs(v - was) < t && abs(now - was) > 0.002 && was > t && was < 1 - t { return now }
            return v
        }
        let xs = [(old.minX, new.minX), (old.maxX, new.maxX)], ys = [(old.minY, new.minY), (old.maxY, new.maxY)]
        let out = boxes.map { b -> CGRect in
            let x0 = edge(b.minX, xs), x1 = edge(b.maxX, xs), y0 = edge(b.minY, ys), y1 = edge(b.maxY, ys)
            return CGRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0)
        }
        return out.allSatisfy { $0.width >= 0.1 && $0.height >= 0.1 } ? out : nil
    }

    /// Where the others go when one is put at `box`: what's left of the
    /// screen, shared out. Empty when nothing useful is left (Fill, Centre).
    public static func around(_ box: CGRect, others: Int, aspect: CGFloat) -> [CGRect] {
        guard others > 0 else { return [] }
        let strips = [CGRect(x: 0, y: 0, width: box.minX, height: 1),
                      CGRect(x: box.maxX, y: 0, width: 1 - box.maxX, height: 1),
                      CGRect(x: box.minX, y: 0, width: box.width, height: box.minY),
                      CGRect(x: box.minX, y: box.maxY, width: box.width, height: 1 - box.maxY)]
            .filter { $0.width >= 0.2 && $0.height >= 0.2 }
        guard !strips.isEmpty else { return [] }
        if others < strips.count {
            return Array(strips.sorted { $0.width * $0.height > $1.width * $1.height }.prefix(others))
        }
        return fill(strips, others, aspect: aspect)
    }

    /// Which place each window takes, so they move as little as possible:
    /// for each of `from`, an index into `to`.
    public static func match(_ from: [CGRect], _ to: [CGRect]) -> [Int] {
        var pairs: [(d: CGFloat, f: Int, t: Int)] = []
        for (f, a) in from.enumerated() { for (t, b) in to.enumerated() { pairs.append((hypot(a.midX - b.midX, a.midY - b.midY), f, t)) } }
        var out = [Int](repeating: -1, count: from.count)
        var used = Set<Int>()
        for p in pairs.sorted(by: { ($0.d, $0.f, $0.t) < ($1.d, $1.f, $1.t) }) where out[p.f] < 0 && !used.contains(p.t) {
            out[p.f] = p.t
            used.insert(p.t)
        }
        return out
    }
}
