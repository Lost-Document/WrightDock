import Foundation

/// An app, by where it lives on disk.
public struct AppRef: Codable, Hashable, Sendable {
    public var path: String
    public var name: String

    public init(path: String, name: String) {
        self.path = path
        self.name = name
    }

    /// False for a folder or a file kept in the dock beside the apps.
    public var isApp: Bool { path.hasSuffix(".app") }

    public init(path: String) {
        self.path = path
        let last = (path as NSString).lastPathComponent
        self.name = last.hasSuffix(".app") ? String(last.dropLast(4)) : last
    }
}

/// One thing you put in the dock: an app, a folder of apps, or a divider.
public struct Entry: Codable, Identifiable, Equatable, Sendable {
    public var id: UUID
    public var app: AppRef?
    public var folderName: String?
    public var children: [Entry]
    public var isOpen: Bool
    public var isDivider: Bool
    /// A saved arrangement of windows; `folderName` is its name.
    public var layout: SavedLayout?

    public init(id: UUID = UUID(), app: AppRef? = nil, folderName: String? = nil,
                children: [Entry] = [], isOpen: Bool = true, isDivider: Bool = false, layout: SavedLayout? = nil) {
        self.layout = layout
        self.id = id
        self.app = app
        self.folderName = folderName
        self.children = children
        self.isOpen = isOpen
        self.isDivider = isDivider
    }

    public static func app(_ ref: AppRef) -> Entry { Entry(app: ref) }
    public static func folder(_ name: String, _ children: [Entry] = []) -> Entry { Entry(folderName: name, children: children) }
    public static func divider() -> Entry { Entry(isDivider: true) }
    public static func layout(_ name: String, _ layout: SavedLayout) -> Entry { Entry(folderName: name, layout: layout) }

    public var isFolder: Bool { app == nil && !isDivider && layout == nil }

    enum CodingKeys: String, CodingKey { case id, app, folderName, children, isOpen, isDivider, layout }

    /// Missing fields get defaults, so a hand-edited or older file still loads.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? c.decode(UUID.self, forKey: .id)) ?? UUID()
        app = try? c.decode(AppRef.self, forKey: .app)
        folderName = try? c.decode(String.self, forKey: .folderName)
        children = (try? c.decode([Entry].self, forKey: .children)) ?? []
        isOpen = (try? c.decode(Bool.self, forKey: .isOpen)) ?? true
        isDivider = (try? c.decode(Bool.self, forKey: .isDivider)) ?? false
        layout = try? c.decode(SavedLayout.self, forKey: .layout)
    }
}

/// Where a dragged entry lands.
public enum DropTarget: Equatable, Sendable {
    case before(UUID)
    case after(UUID)
    case into(UUID) // a folder
    case end
}

/// Changes to the list of entries. All pure: they return a new list.
public enum DockList {
    /// Every app, folders opened up.
    public static func apps(in entries: [Entry]) -> [AppRef] {
        entries.flatMap { e -> [AppRef] in
            if let a = e.app { return [a] }
            return apps(in: e.children)
        }
    }

    public static func contains(_ entries: [Entry], path: String) -> Bool {
        apps(in: entries).contains { $0.path == path }
    }

    /// The id of the entry holding this app, wherever it is in the list.
    public static func entry(forPath path: String, in entries: [Entry]) -> UUID? {
        for e in entries {
            if e.app?.path == path { return e.id }
            if let inner = entry(forPath: path, in: e.children) { return inner }
        }
        return nil
    }

    public static func find(_ id: UUID, in entries: [Entry]) -> Entry? {
        for e in entries {
            if e.id == id { return e }
            if let hit = find(id, in: e.children) { return hit }
        }
        return nil
    }

    /// The folder holding the entry, if it's inside one.
    public static func parent(of id: UUID, in entries: [Entry]) -> UUID? {
        entries.first { $0.children.contains { $0.id == id } }?.id
    }

    public static func removing(_ id: UUID, from entries: [Entry]) -> [Entry] {
        entries.compactMap { e in
            if e.id == id { return nil }
            var e = e
            e.children = removing(id, from: e.children)
            return e
        }
    }

    public static func updating(_ id: UUID, in entries: [Entry], _ change: (inout Entry) -> Void) -> [Entry] {
        entries.map { e in
            var e = e
            if e.id == id { change(&e) } else { e.children = updating(id, in: e.children, change) }
            return e
        }
    }

    /// Puts `entry` at `target`. Folders are one level deep: a folder or
    /// divider aimed inside a folder lands beside that folder instead.
    public static func inserting(_ entry: Entry, at target: DropTarget, in entries: [Entry]) -> [Entry] {
        var out = entries
        let nests = entry.app != nil
        switch target {
        case .end:
            out.append(entry)
        case .into(let folder):
            guard let i = out.firstIndex(where: { $0.id == folder }) else { out.append(entry); break }
            if nests, out[i].isFolder {
                out[i].children.append(entry)
                out[i].isOpen = true
            } else {
                out.insert(entry, at: i)
            }
        case .before(let id), .after(let id):
            let isAfter: Bool
            if case .after = target { isAfter = true } else { isAfter = false }
            if let i = out.firstIndex(where: { $0.id == id }) {
                out.insert(entry, at: isAfter ? i + 1 : i)
            } else if let f = out.firstIndex(where: { $0.children.contains { $0.id == id } }) {
                if nests, let j = out[f].children.firstIndex(where: { $0.id == id }) {
                    out[f].children.insert(entry, at: isAfter ? j + 1 : j)
                } else {
                    out.insert(entry, at: isAfter ? f + 1 : f)
                }
            } else {
                out.append(entry)
            }
        }
        return out
    }

    /// Moves an entry already in the list. Dropping it on itself changes nothing.
    public static func moving(_ id: UUID, to target: DropTarget, in entries: [Entry]) -> [Entry] {
        guard let entry = find(id, in: entries) else { return entries }
        switch target {
        case .before(id), .after(id), .into(id): return entries
        default: break
        }
        // A folder can't go inside itself.
        if entry.isFolder {
            switch target {
            case .before(let t), .after(let t):
                if entry.children.contains(where: { $0.id == t }) { return entries }
            default: break
            }
        }
        return inserting(entry, at: target, in: removing(id, from: entries))
    }

    /// Reads the old app's file: either a plain list (dock.json) or lists per
    /// Space (dock-spaces.json), of which `preferring` is taken first. Saved
    /// layouts aren't apps or folders, so they're left out.
    public static func importLegacy(_ data: Data, preferring keys: [String] = ["main", "shared"]) -> [Entry]? {
        guard let json = try? JSONSerialization.jsonObject(with: data) else { return nil }
        let list: [Any]?
        if let array = json as? [Any] {
            list = array
        } else if let dict = json as? [String: Any] {
            let lists = keys.compactMap { dict[$0] as? [Any] }
            list = lists.first { !$0.isEmpty } ?? lists.first
        } else {
            list = nil
        }
        guard let list else { return nil }
        return list.compactMap { legacyEntry($0, depth: 0) }
    }

    private static func legacyEntry(_ any: Any, depth: Int) -> Entry? {
        guard let d = any as? [String: Any] else { return nil }
        if let layout = d["layout"], !(layout is NSNull) { return nil }
        let id = (d["id"] as? String).flatMap(UUID.init(uuidString:)) ?? UUID()
        if d["isDivider"] as? Bool == true { return Entry(id: id, isDivider: true) }
        if let app = d["app"] as? [String: Any], let path = app["path"] as? String {
            return Entry(id: id, app: AppRef(path: path, name: app["name"] as? String ?? AppRef(path: path).name))
        }
        guard depth == 0 else { return nil }
        let children = (d["children"] as? [Any] ?? []).compactMap { legacyEntry($0, depth: 1) }
        return Entry(id: id, folderName: d["folderName"] as? String ?? "Folder", children: children,
                     isOpen: d["isOpen"] as? Bool ?? true)
    }
}
