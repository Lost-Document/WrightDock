import CoreGraphics

/// A line between panes that can be dragged: the ones before it (left or
/// above) and after it (right or below) change size together.
public struct Divider: Equatable, Sendable {
    /// It stands upright, so it's dragged left and right.
    public var upright: Bool
    public var at: CGFloat
    /// Where it runs, along its own length.
    public var from: CGFloat
    public var to: CGFloat
    public var before: [Int]
    public var after: [Int]

    public init(upright: Bool, at: CGFloat, from: CGFloat, to: CGFloat, before: [Int], after: [Int]) {
        self.upright = upright
        self.at = at
        self.from = from
        self.to = to
        self.before = before
        self.after = after
    }
}

/// What letting go of a dragged pane would do.
public enum Drop: Equatable, Sendable {
    public enum Side: String, Sendable { case left, right, top, bottom }
    /// The two change places.
    case swap(Int)
    /// It takes half of that pane, on this side.
    case beside(Int, Side)
    /// Out of the split, back to its own size.
    case out
    /// Hardly moved: back into its tile.
    case back
}

extension Tiling {
    static let t: CGFloat = 0.02
    /// The least share of the screen a pane can be given by dragging.
    public static let least: CGFloat = 0.12

    // MARK: Panes that are away

    /// Where the panes that are out go while the others are minimized or
    /// hidden: the ones beside an empty tile borrow it. `boxes` itself is
    /// never changed, so a pane that comes back finds its tile, and the
    /// others theirs. An away pane keeps its box in the answer.
    public static func lending(_ boxes: [CGRect], away: Set<Int>) -> [CGRect] {
        guard !away.isEmpty, away.count < boxes.count else { return boxes }
        var live = Array(boxes.indices), now = boxes
        var waiting = away.sorted()
        // One that nobody can take yet may be free to take once another has gone.
        while !waiting.isEmpty {
            var took = false
            for gone in waiting {
                let i = live.firstIndex(of: gone)!
                let next = closing(i, in: now, turn: false)
                var rest = now
                rest.remove(at: i)
                guard next != rest else { continue }
                now = next
                live.remove(at: i)
                waiting.removeAll { $0 == gone }
                took = true
                break
            }
            if !took { break }
        }
        var out = boxes
        for (k, i) in live.enumerated() where !away.contains(i) { out[i] = now[k] }
        return out
    }

    // MARK: Room for one more

    /// The biggest empty part of the screen, if there's one worth having. Of
    /// equals the tallest, then the leftmost.
    public static func hole(in boxes: [CGRect]) -> CGRect? {
        let xs = lines(boxes.flatMap { [$0.minX, $0.maxX] }), ys = lines(boxes.flatMap { [$0.minY, $0.maxY] })
        var best: CGRect?
        for (i, x0) in xs.enumerated() { for x1 in xs[(i + 1)...] where x1 - x0 >= 0.15 {
            for (j, y0) in ys.enumerated() { for y1 in ys[(j + 1)...] where y1 - y0 >= 0.15 {
                let r = CGRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0)
                guard !boxes.contains(where: { overlap($0, r) }) else { continue }
                guard let b = best else { best = r; continue }
                let more = r.width * r.height - b.width * b.height
                if more > 0.005 || (more > -0.005 && r.height > b.height + t) { best = r }
            } }
        } }
        return best
    }

    /// The screen's edges and these, each once.
    private static func lines(_ values: [CGFloat]) -> [CGFloat] {
        var out: [CGFloat] = [0]
        for v in values.sorted() where v > out.last! + t && v < 1 - t { out.append(v) }
        return out + [1]
    }

    public static func overlap(_ a: CGRect, _ b: CGRect) -> Bool {
        min(a.maxX, b.maxX) - max(a.minX, b.minX) > t && min(a.maxY, b.maxY) - max(a.minY, b.minY) > t
    }

    /// One more window: it takes the biggest empty part, or half of the
    /// biggest pane when there's none. The new one's box is last.
    public static func adding(to boxes: [CGRect], beside: Int? = nil, aspect: CGFloat) -> [CGRect] {
        guard !boxes.isEmpty else { return [Arrange.full] }
        if beside == nil, let free = hole(in: boxes) { return boxes + [free] }
        let at = beside ?? biggest(boxes)
        var out = boxes
        let (keeps, gives) = divide(boxes[at], aspect: aspect)
        out[at] = keeps
        return out + [gives]
    }

    /// The tile a window is in, if it's in one: a place with a name, or any
    /// size that fills the screen along three sides. Nil for one that's loose
    /// (or fills everything, which leaves nothing to respect).
    public static func snapped(_ b: CGRect) -> CGRect? {
        if let place = Arrange.named.first(where: { Arrange.close($0.1, b) })?.1 {
            return place == Arrange.full || place == Arrange.centre ? nil : place
        }
        let x0 = b.minX < 0.025 ? 0 : b.minX, x1 = b.maxX > 0.975 ? 1 : b.maxX
        let y0 = b.minY < 0.025 ? 0 : b.minY, y1 = b.maxY > 0.975 ? 1 : b.maxY
        guard [x0 == 0, x1 == 1, y0 == 0, y1 == 1].filter({ $0 }).count == 3, x1 - x0 >= 0.15, y1 - y0 >= 0.15 else { return nil }
        return CGRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0)
    }

    /// The windows on screen that make the start of a split: the first (the
    /// one you're in), and any other in a tile of its own that doesn't overlap.
    /// `boxes`: where they are. Gives the ones that count, with their tiles;
    /// a first one that's loose is given the left half, by itself.
    public static func standing(_ boxes: [CGRect]) -> [(Int, CGRect)] {
        guard let first = boxes.first else { return [] }
        guard let tile = snapped(first) else { return [(0, Arrange.left)] }
        var out = [(0, tile)]
        for (i, b) in boxes.enumerated().dropFirst() {
            guard let tile = snapped(b), !out.contains(where: { overlap($0.1, tile) }) else { continue }
            out.append((i, tile))
        }
        return out
    }

    /// Where the others go when a window is put at `box` and nothing is a
    /// split: each to the place nearest it. Nil: they're left alone (three or
    /// more may be a pile you mean to have, and Fill leaves no room).
    public static func makingRoom(for box: CGRect, others: [CGRect], aspect: CGFloat) -> [CGRect]? {
        guard !others.isEmpty, others.count <= 2 else { return nil }
        let rest = around(box, others: others.count, aspect: aspect)
        guard rest.count == others.count else { return nil }
        return match(others, rest).map { rest[$0] }
    }

    // MARK: The lines between panes

    /// Every line between panes. Panes that only meet at a corner aren't on
    /// one line, so in a grid of four each pair can be sized by itself.
    public static func dividers(_ boxes: [CGRect]) -> [Divider] { along(boxes, upright: true) + along(boxes, upright: false) }

    /// The lines you see while some panes are away.
    public static func dividers(_ boxes: [CGRect], away: Set<Int>) -> [Divider] {
        let live = boxes.indices.filter { !away.contains($0) }, now = lending(boxes, away: away)
        return dividers(live.map { now[$0] }).map { d in
            var d = d
            d.before = d.before.map { live[$0] }
            d.after = d.after.map { live[$0] }
            return d
        }
    }

    /// One pane was given another size by its own edges: the lines at the
    /// edges that moved go along.
    public static func resizing(_ i: Int, to new: CGRect, in boxes: [CGRect], away: Set<Int> = []) -> [CGRect] {
        let old = lending(boxes, away: away)[i]
        var out = boxes
        for d in dividers(boxes, away: away) {
            let was: CGFloat, now: CGFloat
            if d.before.contains(i) { (was, now) = (hi(old, d.upright), hi(new, d.upright)) }
            else if d.after.contains(i) { (was, now) = (lo(old, d.upright), lo(new, d.upright)) }
            else { continue }
            if abs(now - was) > 0.002 { out = moving(d, to: now, in: out, away: away) }
        }
        return out
    }

    private static func lo(_ b: CGRect, _ u: Bool) -> CGFloat { u ? b.minX : b.minY }
    private static func hi(_ b: CGRect, _ u: Bool) -> CGFloat { u ? b.maxX : b.maxY }

    private static func along(_ boxes: [CGRect], upright u: Bool) -> [Divider] {
        var out: [Divider] = []
        for x in lines(boxes.map { hi($0, u) }).dropFirst().dropLast() {
            var before = boxes.indices.filter { abs(hi(boxes[$0], u) - x) < t }
            let after = boxes.indices.filter { abs(lo(boxes[$0], u) - x) < t }
            func meet(_ a: Int, _ b: Int) -> Bool { min(hi(boxes[a], !u), hi(boxes[b], !u)) - max(lo(boxes[a], !u), lo(boxes[b], !u)) > t }
            while let first = before.first {
                var l: Set<Int> = [first], r = Set<Int>()
                while true {
                    let r2 = r.union(after.filter { a in l.contains { meet($0, a) } })
                    let l2 = l.union(before.filter { b in r2.contains { meet(b, $0) } })
                    if r2 == r, l2 == l { break }
                    (l, r) = (l2, r2)
                }
                before.removeAll { l.contains($0) }
                guard !r.isEmpty else { continue }
                let all = l.union(r).map { boxes[$0] }
                out.append(Divider(upright: u, at: x, from: all.map { lo($0, !u) }.min()!, to: all.map { hi($0, !u) }.max()!,
                                   before: l.sorted(), after: r.sorted()))
            }
        }
        return out
    }

    /// The boxes with a line moved, as far as every pane on it stays usable.
    /// `away`: panes that aren't out. The line is one you see, between panes
    /// that may be on borrowed room; what moves is the line under it.
    public static func moving(_ d: Divider, to x: CGFloat, in boxes: [CGRect], away: Set<Int> = []) -> [CGRect] {
        let seen = Set(d.before + d.after)
        let mine = dividers(boxes).filter { $0.upright == d.upright && abs($0.at - d.at) < t && !seen.isDisjoint(with: $0.before + $0.after) }
        let before = Set(mine.flatMap(\.before)), after = Set(mine.flatMap(\.after))
        guard !before.isEmpty else { return boxes }
        let low = before.map { lo(boxes[$0], d.upright) }.max()! + least, high = after.map { hi(boxes[$0], d.upright) }.min()! - least
        guard low <= high else { return boxes }
        let x = min(max(x, low), high)
        var out = boxes
        for i in before {
            if d.upright { out[i].size.width = x - out[i].minX } else { out[i].size.height = x - out[i].minY }
        }
        for i in after {
            let b = out[i]
            out[i] = d.upright ? CGRect(x: x, y: b.minY, width: b.maxX - x, height: b.height) : CGRect(x: b.minX, y: x, width: b.width, height: b.maxY - x)
        }
        return out
    }

    // MARK: Dragging a pane

    /// What letting go here would do. `boxes`: the tiles as they're seen;
    /// `far`: whether it has been dragged any distance. `press`: where it was
    /// taken hold of. That's its title bar, so carried straight across, the
    /// pointer is near the top of whatever it's over: above and below count
    /// only once it has been moved up or down on purpose.
    public static func drop(of i: Int, at p: CGPoint, press: CGPoint, far: Bool, in boxes: [CGRect], away: Set<Int> = []) -> Drop {
        guard far else { return .back }
        guard let j = boxes.indices.first(where: { !away.contains($0) && boxes[$0].contains(p) }), j != i else { return .out }
        let b = boxes[j]
        var sides: [(CGFloat, Drop.Side)] = [((p.x - b.minX) / b.width, .left), ((b.maxX - p.x) / b.width, .right)]
        if abs(p.y - press.y) > 0.1 { sides += [((p.y - b.minY) / b.height, .top), ((b.maxY - p.y) / b.height, .bottom)] }
        let near = sides.min { $0.0 < $1.0 }!
        guard near.0 < 0.25 else { return .swap(j) }
        // Beside it is where it already is: then it's a swap you're after.
        let same = zip(dropping(i, .beside(j, near.1), in: boxes), boxes).allSatisfy { Arrange.close($0, $1, within: t) }
        return same ? .swap(j) : .beside(j, near.1)
    }

    /// The tiles after that drop. For `.out`, the dragged one's box means nothing.
    public static func dropping(_ i: Int, _ drop: Drop, in boxes: [CGRect], aspect: CGFloat = 1.6) -> [CGRect] {
        var out = boxes
        func close(turn: Bool = false) {
            let rest = closing(i, in: boxes, aspect: aspect, turn: turn)
            for (k, j) in boxes.indices.filter({ $0 != i }).enumerated() { out[j] = rest[k] }
        }
        switch drop {
        case .back: break
        case .swap(let j): out.swapAt(i, j)
        case .out: close(turn: true)
        case .beside(let j, let side):
            close()
            let b = out[j], w = b.width / 2, h = b.height / 2
            let l = CGRect(x: b.minX, y: b.minY, width: w, height: b.height), r = CGRect(x: b.midX, y: b.minY, width: w, height: b.height)
            let u = CGRect(x: b.minX, y: b.minY, width: b.width, height: h), d = CGRect(x: b.minX, y: b.midY, width: b.width, height: h)
            switch side {
            case .left: (out[i], out[j]) = (l, r)
            case .right: (out[i], out[j]) = (r, l)
            case .top: (out[i], out[j]) = (u, d)
            case .bottom: (out[i], out[j]) = (d, u)
            }
        }
        return out
    }

    /// Where a window pulled out of its tile goes: its own size, held at the
    /// same spot along its top as the pointer holds it now.
    public static func loose(_ size: CGSize, from now: CGRect, pointer p: CGPoint, in area: CGRect) -> CGRect {
        let w = min(size.width, area.width), h = min(size.height, area.height)
        let along = now.width > 0 ? min(max((p.x - now.minX) / now.width, 0), 1) : 0.5
        let x = min(max(p.x - along * w, area.minX), area.maxX - w), y = min(max(now.minY, area.minY), area.maxY - h)
        return CGRect(x: x.rounded(), y: y.rounded(), width: w, height: h)
    }
}
