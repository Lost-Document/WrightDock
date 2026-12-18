import Foundation

/// Apps that come out together under Solo: pick one and the others in its
/// set are shown with it. An app is in one set at most, and a set has at
/// least two apps. Apps are known by their paths.
public struct Together: Equatable, Sendable {
    public private(set) var sets: [[String]]

    public init(_ sets: [[String]] = []) {
        self.sets = []
        for set in sets {
            guard let first = set.first else { continue }
            for path in set.dropFirst() { join(path, with: first) }
        }
    }

    public func companions(of path: String) -> [String] {
        sets.first { $0.contains(path) }?.filter { $0 != path } ?? []
    }

    /// `path` leaves whatever set it was in and joins `other`'s.
    public mutating func join(_ path: String, with other: String) {
        guard path != other, !companions(of: other).contains(path) else { return }
        leave(path)
        if let i = sets.firstIndex(where: { $0.contains(other) }) {
            sets[i].append(path)
        } else {
            sets.append([other, path])
        }
    }

    public mutating func leave(_ path: String) {
        sets = sets.map { $0.filter { $0 != path } }.filter { $0.count >= 2 }
    }

    /// What each app's row says after its name: "+ Mail", or "+3" for more.
    public func labels(name: (String) -> String) -> [String: String] {
        var out: [String: String] = [:]
        for set in sets {
            for path in set {
                let others = set.filter { $0 != path }
                out[path] = others.count == 1 ? "+ \(name(others[0]))" : "+\(others.count)"
            }
        }
        return out
    }
}
