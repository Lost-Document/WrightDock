import CryptoKit
import Foundation

/// One thing in the dock's list, in order: a pinned entry (an app, folder,
/// divider, or saved layout) or a group found on screen.
enum DockItemRef: Hashable {
    case entry(UUID)
    case group(String)
}

/// Where each group sits among the pinned entries, so groups are items of
/// the dock like any other: they move, and apps go over or under them.
/// A group has no saved place (it is found live): it remembers the entry it
/// sits right under, for as long as it lasts. New groups sit at the top.
struct GroupPlacement: Equatable {
    /// The top level entry a group sits right under. Absent: the top.
    private(set) var anchor: [String: UUID] = [:]
    /// Groups in the order they show when they share an anchor.
    private(set) var order: [String] = []

    /// A group's id as a dock row, so drags and drops can name it like an entry.
    static func id(_ key: String) -> UUID {
        let d = Array(SHA256.hash(data: Data(("group:" + key).utf8)))
        return UUID(uuid: (d[0], d[1], d[2], d[3], d[4], d[5], d[6], d[7],
                           d[8], d[9], d[10], d[11], d[12], d[13], d[14], d[15]))
    }

    /// Everything in dock order. `groups` are the live groups.
    func items(entries: [DockEntry], groups: [String]) -> [DockItemRef] {
        let sorted = ranked(groups)
        let tops = Set(entries.map(\.id))
        func under(_ a: UUID?) -> [DockItemRef] {
            sorted.filter { k in anchor[k].flatMap { tops.contains($0) ? $0 : nil } == a }.map(DockItemRef.group)
        }
        var out = under(nil)
        for e in entries {
            out.append(.entry(e.id))
            out += under(e.id)
        }
        return out
    }

    private func ranked(_ groups: [String]) -> [String] {
        let live = Set(groups)
        let known = order.filter(live.contains)
        return known + groups.filter { !known.contains($0) }
    }

    /// Moves a group to where a drop would put it.
    mutating func move(_ key: String, to spot: DropSpot, entries: [DockEntry], groups: [String]) {
        var list = ranked(groups).filter { $0 != key }
        let byID = Dictionary(groups.map { (Self.id($0), $0) }, uniquingKeysWith: { a, _ in a })
        let tops = entries.map(\.id)

        func top(_ id: UUID) -> UUID? {
            tops.contains(id) ? id : entries.first { $0.children.contains { $0.id == id } }?.id
        }
        func place(under a: UUID?, atFront: Bool) {
            anchor[key] = a
            if atFront, let i = list.firstIndex(where: { anchor[$0] == a }) { list.insert(key, at: i) } else { list.append(key) }
        }
        func above(_ id: UUID) -> UUID? {
            tops.firstIndex(of: id).flatMap { $0 > 0 ? tops[$0 - 1] : nil }
        }

        switch spot {
        case .end, .unpin:
            place(under: tops.last, atFront: false)
        case .into(let t), .after(let t):
            if let other = byID[t] {
                anchor[key] = anchor[other]
                list.insert(key, at: (list.firstIndex(of: other) ?? list.count - 1) + 1)
            } else if let e = top(t) {
                place(under: e, atFront: true)
            } else {
                place(under: tops.last, atFront: false)
            }
        case .before(let t):
            if let other = byID[t] {
                anchor[key] = anchor[other]
                list.insert(key, at: list.firstIndex(of: other) ?? list.count)
            } else if let e = top(t) {
                place(under: above(e), atFront: false)
            } else {
                place(under: tops.last, atFront: false)
            }
        }
        order = list
        // Groups that are gone are forgotten.
        anchor = anchor.filter { Set(list).contains($0.key) }
    }

    /// An app, folder or divider dropped beside a group: the spot among the
    /// entries that puts it there, and the groups that then sit under it
    /// (those the drop landed above, which move down with the entry).
    func resolve(_ spot: DropSpot, entries: [DockEntry], groups: [String]) -> (spot: DropSpot, follow: [String]) {
        let byID = Dictionary(groups.map { (Self.id($0), $0) }, uniquingKeysWith: { a, _ in a })
        let sorted = ranked(groups)
        let tops = Set(entries.map(\.id))
        func home(of g: String) -> UUID? { anchor[g].flatMap { tops.contains($0) ? $0 : nil } }
        func landing(_ g: String) -> DropSpot {
            if let a = home(of: g) { return .after(a) }
            return entries.first.map { .before($0.id) } ?? .end
        }
        switch spot {
        case .after(let t), .into(let t):
            guard let g = byID[t] else { return (spot, []) }
            return (landing(g), [])
        case .before(let t):
            guard let g = byID[t] else { return (spot, []) }
            let mates = sorted.filter { home(of: $0) == home(of: g) }
            return (landing(g), Array(mates[(mates.firstIndex(of: g) ?? 0)...]))
        default:
            return (spot, [])
        }
    }

    /// Puts groups under an entry (after something landed above them).
    mutating func place(_ keys: [String], under id: UUID) {
        for k in keys { anchor[k] = id }
    }

    /// An entry is leaving its place: the groups under it stay where they
    /// look to be, now under what was above it.
    mutating func detach(_ id: UUID, entries: [DockEntry]) {
        let above = entries.firstIndex { $0.id == id }.flatMap { $0 > 0 ? entries[$0 - 1].id : nil }
        for (k, a) in anchor where a == id { anchor[k] = above }
    }
}
