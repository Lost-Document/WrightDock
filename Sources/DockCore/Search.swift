import Foundation

public enum Search {
    /// How well `name` answers `query`; lower is better, nil is no match.
    /// 0 starts with it, 1 a word starts with it, 2 initials, 3 contains it.
    public static func score(_ query: String, in name: String) -> Int? {
        let q = query.lowercased().trimmingCharacters(in: .whitespaces)
        let n = name.lowercased()
        guard !q.isEmpty else { return nil }
        if n.hasPrefix(q) { return 0 }
        let words = n.split(whereSeparator: { !$0.isLetter && !$0.isNumber })
        if words.contains(where: { $0.hasPrefix(q) }) { return 1 }
        if q.count >= 2, String(words.compactMap(\.first)).hasPrefix(q) { return 2 }
        if n.contains(q) { return 3 }
        return nil
    }

    /// Layouts by name, then apps, then windows by title. Among equal matches: running apps,
    /// then apps in your dock, then A to Z.
    public static func results(_ query: String, apps: [AppRef], state: SystemState, entries: [Entry], limit: Int = 12) -> [Row] {
        var running: [String: RunningApp] = [:]
        for app in state.apps where running[app.path] == nil { running[app.path] = app }
        let pinned = Set(DockList.apps(in: entries).map(\.path))

        var seen = Set<String>()
        var all = apps
        all += state.apps.map { AppRef(path: $0.path, name: $0.name) }
        all += DockList.apps(in: entries)
        let scored: [(Int, Int, AppRef)] = all.compactMap { ref in
            guard seen.insert(ref.path).inserted, let s = score(query, in: ref.name) else { return nil }
            let tie = running[ref.path] != nil ? 0 : (pinned.contains(ref.path) ? 1 : 2)
            return (s, tie, ref)
        }
        let appRows: [Row] = scored
            .sorted { ($0.0, $0.1, $0.2.name.lowercased()) < ($1.0, $1.1, $1.2.name.lowercased()) }
            .prefix(limit)
            .map { _, _, ref in
                let run = running[ref.path]
                let mark: Mark = run == nil ? .none : (run?.pid == state.frontPid ? .front : .running)
                return Row(id: "app:\(ref.path)", kind: .app(ref, pid: run?.pid, entry: nil), mark: mark,
                           soleWindow: run?.windows.count == 1 ? run?.windows.first : nil)
            }

        let layoutRows: [Row] = entries.compactMap { e in
            guard let layout = e.layout, score(query, in: e.folderName ?? "") != nil else { return nil }
            return Row(id: "layout:\(e.id)", kind: .layout(id: e.id, name: e.folderName ?? "Layout", boxes: layout.slots.map(\.box)), detail: "Layout")
        }

        var windowRows: [(Int, Row)] = []
        for app in state.apps {
            for w in app.windows {
                guard let s = score(query, in: w.title) else { continue }
                windowRows.append((s, Row(id: "win:\(w.id)", kind: .window(w, app: AppRef(path: app.path, name: app.name)),
                                          mark: w.minimized || app.hidden ? .away : .none, detail: app.name)))
            }
        }
        let windows = windowRows.sorted { $0.0 < $1.0 }.prefix(max(0, limit - appRows.count - layoutRows.count)).map(\.1)
        return layoutRows + appRows + windows
    }
}

public enum Titles {
    /// "README.md — Visual Studio Code" becomes "README.md". A window with
    /// nothing left to say reads "Untitled".
    public static func clean(_ title: String, appName: String, user: String = "") -> String {
        var t = title.trimmingCharacters(in: .whitespaces)
        let name = appName.lowercased()
        for separator in [" — ", " – ", " - ", " | "] where !name.isEmpty {
            if t.lowercased().hasSuffix(separator + name) {
                t = String(t.dropLast(separator.count + appName.count)).trimmingCharacters(in: .whitespaces)
                break
            }
        }
        // Terminals add the window size ("— 101×30"), which changes as you resize.
        if let r = t.range(of: #"\s[—–-]\s\d{1,4}\s?[×x]\s?\d{1,4}$"#, options: .regularExpression) {
            t.removeSubrange(r)
        }
        // And "user — " in front, the same on every window.
        for separator in [" — ", " – ", " - "] where !user.isEmpty && t.hasPrefix(user + separator) {
            t = String(t.dropFirst(user.count + separator.count))
            break
        }
        t = t.trimmingCharacters(in: .whitespaces)
        if t.isEmpty || t.lowercased() == name || (!user.isEmpty && t == user) { return "Untitled" }
        return t
    }

    /// Windows of one app that read the same get "2", "3"… after the first,
    /// oldest window first, so each row can be told apart.
    public static func tellingApart(_ windows: [WindowInfo]) -> [WindowInfo] {
        var counts: [String: Int] = [:]
        windows.forEach { counts[$0.title, default: 0] += 1 }
        var seen: [String: Int] = [:]
        var out = windows
        for i in windows.indices.sorted(by: { windows[$0].id < windows[$1].id }) {
            let title = windows[i].title
            guard counts[title, default: 0] > 1 else { continue }
            seen[title, default: 0] += 1
            if let n = seen[title], n > 1 { out[i].title = "\(title) \(n)" }
        }
        return out
    }
}

public enum DockSizing {
    /// The macOS Dock's icon size that makes it keep `width` points of the
    /// screen's edge free. Measured on macOS 26 and 27: icon size + 20pt up to
    /// 44, then + 26pt from 48.
    public static func tilesize(forWidth width: Double) -> Double {
        if width <= 64 { return max(16, width - 20) }
        if width < 74 { return 44 }
        return min(128, width - 26)
    }
}
