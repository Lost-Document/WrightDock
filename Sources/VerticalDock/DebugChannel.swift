import AppKit

/// A way to drive and inspect window arrangements from the command line,
/// for checking BEHAVIOUR.md against real windows. Off unless turned on with
/// `defaults write dev.osama.verticaldock debugCommands -bool true`.
/// Commands arrive as distributed notifications named "VerticalDock.debug"
/// (object: the command); replies are appended to
/// ~/Library/Caches/VerticalDock-debug.txt.
@MainActor
final class DebugChannel {
    private weak var store: DockStore?
    private var observer: NSObjectProtocol?
    private let file = NSHomeDirectory() + "/Library/Caches/VerticalDock-debug.txt"

    init(store: DockStore) {
        self.store = store
        guard UserDefaults.standard.bool(forKey: "debugCommands") else { return }
        observer = DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name("VerticalDock.debug"), object: nil, queue: .main
        ) { [weak self] n in
            let command = n.object as? String ?? ""
            MainActor.assumeIsolated { self?.run(command) }
        }
    }

    private func reply(_ text: String) {
        let line = "[\(String(format: "%.2f", Date().timeIntervalSince1970.truncatingRemainder(dividingBy: 1000)))] \(text)\n"
        if let h = FileHandle(forWritingAtPath: file) {
            h.seekToEndOfFile(); h.write(line.data(using: .utf8)!); h.closeFile()
        } else {
            try? line.write(toFile: file, atomically: true, encoding: .utf8)
        }
    }

    private func run(_ command: String) {
        guard let store else { return }
        let p = command.split(separator: " ").map(String.init)
        guard let verb = p.first else { return }
        func id(_ i: Int) -> CGWindowID? { p.count > i ? CGWindowID(p[i]) : nil }
        func pid(of w: CGWindowID) -> pid_t? { Spaces.screenWindows(onScreenOnly: false).first { $0.id == w }?.pid }
        switch verb {
        case "cover":
            // cover: takes a snapshot, then holds a cover for 1.5 s.
            Cover.shared.capture()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
                Cover.shared.writeShot(to: "/tmp/cover-shot.png")
                let t = Cover.shared.begin()
                self.reply("cover \(t.map(String.init) ?? "none") allowed=\(Cover.isAllowed) enabled=\(Cover.shared.enabled)")
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { Cover.shared.end(t) }
            }
        case "state":
            reply("STATE\n" + store.debugState())
        case "windows":
            let name = p.dropFirst().joined(separator: " ")
            let list = Spaces.screenWindows(onScreenOnly: false).filter { $0.owner == name }
            let on = Spaces.windowIDsOnScreen()
            reply("WINDOWS \(name)\n" + list.map { "  \($0.id) \(Self.r($0.bounds)) \(on.contains($0.id) ? "on" : "off")" }.joined(separator: "\n"))
        case "move":
            guard let w = id(1), p.count >= 6, let pid = pid(of: w),
                  let x = Double(p[2]), let y = Double(p[3]), let wd = Double(p[4]), let h = Double(p[5]) else { return reply("bad move") }
            let ok = Windows.setFrame(pid: pid, windowID: w, to: CGRect(x: x, y: y, width: wd, height: h))
            reply("move \(w) \(ok)")
        case "raise":
            guard let w = id(1), let pid = pid(of: w), let e = Windows.element(pid: pid, windowID: w) else { return reply("bad raise") }
            Windows.raise(e)
            if let app = NSRunningApplication(processIdentifier: pid) { Windows.activate(app) }
            reply("raise \(w)")
        case "minimize":
            guard let w = id(1), let pid = pid(of: w), let e = Windows.element(pid: pid, windowID: w) else { return reply("bad minimize") }
            Windows.setMinimized(e, true)
            reply("minimize \(w)")
        case "save":
            // save <window id in the group> <name…>
            guard let w = id(1), let g = store.snapGroups.first(where: { $0.members.contains { $0.windowID == w } })
            else { return reply("no group with \(p.count > 1 ? p[1] : "?")") }
            store.saveLayout(g)
            if let e = store.layoutEntries.first { store.rename(e.id, to: p.dropFirst(2).joined(separator: " ")) }
            reply("saved")
        case "clicklayout":
            let name = p.dropFirst().joined(separator: " ")
            guard let e = store.layoutEntries.first(where: { $0.title == name }) else { return reply("no layout \(name)") }
            store.clickLayout(e)
            reply("clicked layout \(name)")
        case "switch":
            // switch <app name>: as ⌘Tab to that app and letting go.
            let name = p.dropFirst().joined(separator: " ")
            guard store.beginSwitcher(backwards: false), let i = store.switcherApps?.firstIndex(where: { $0.name == name })
            else { store.endSwitcher(confirm: false); return reply("no app \(name) in the switcher") }
            store.switcherIndex = i
            store.endSwitcher(confirm: true)
            reply("switched to \(name)")
        case "clickgroup":
            // clickgroup <a window id in it>
            guard let w = id(1), let g = store.looseGroups.first(where: { $0.members.contains { $0.windowID == w } })
            else { return reply("no group card with \(p.count > 1 ? p[1] : "?")") }
            store.click(g)
            reply("clicked group \(g.id)")
        case "pointer":
            store.debugPointerInside = p.count > 1 && p[1] != "real" ? p[1] == "in" : nil
            if store.debugPointerInside != true { store.landWaiting() }
            reply("pointer \(store.debugPointerInside.map { $0 ? "in" : "out" } ?? "real")")
        case "say":
            store.say(p.dropFirst().joined(separator: " "), undo: {})
            reply("said")
        case "focus":
            // focus <window id>
            guard let w = id(1), let item = store.windowItem(w) else { return reply("no window \(p.count > 1 ? p[1] : "?")") }
            store.focusOn(item)
            reply("focus \(w)")
        case "click":
            // click <window id>: a click on its row, as in the dock (Solo applies).
            guard let w = id(1), let item = store.windowItem(w) else { return reply("no window \(p.count > 1 ? p[1] : "?")") }
            store.click(item)
            reply("click \(w)")
        case "pair":
            // pair <window on the right> <window on the left>
            guard let a = id(1), let b = id(2), let wa = store.windowItem(a), let wb = store.windowItem(b) else { return reply("bad pair") }
            store.pair(wa, with: wb)
            reply("pair \(a) right of \(b)")
        case "newwindow":
            let name = p.dropFirst().joined(separator: " ")
            guard let app = NSWorkspace.shared.runningApplications.first(where: { $0.localizedName == name }),
                  let url = app.bundleURL else { return reply("no app \(name)") }
            store.newWindow(AppRef(path: url.path, name: name))
            reply("new window of \(name)")
        case "menu":
            let name = p.dropFirst().joined(separator: " ")
            guard let app = NSWorkspace.shared.runningApplications.first(where: { $0.localizedName == name }) else { return reply("no app") }
            reply("MENU\n" + Windows.menuKeys(pid: app.processIdentifier).joined(separator: "\n"))
        case "dock":
            reply("DOCK\n" + Windows.dockItems().joined(separator: "\n"))
        case "search":
            store.query = p.dropFirst().joined(separator: " ")
            let found = store.windowResults.map(\.title)
            store.query = ""
            reply("windows: " + found.joined(separator: " | "))
        case "later", "fromlater":
            guard let w = id(1), let item = store.windowItem(w) else { return reply("no window") }
            if verb == "later" { store.putLater(item) } else { store.bringFromLater(item) }
            reply("\(verb) \(w)")
        case "clickmember":
            // clickmember <window id> : that window's row in its group card
            guard let w = id(1), let g = store.looseGroups.first(where: { $0.members.contains { $0.windowID == w } }),
                  let m = g.members.first(where: { $0.windowID == w }) else { return reply("no group card with \(p.count > 1 ? p[1] : "?")") }
            store.click(g, member: m)
            reply("clicked \(w) in \(g.id)")
        case "ungroup":
            guard let w = id(1), let g = store.looseGroups.first(where: { $0.members.contains { $0.windowID == w } })
            else { return reply("no group card with \(p.count > 1 ? p[1] : "?")") }
            store.ungroup(g)
            reply("ungrouped \(g.id)")
        case "closelayout":
            let name = p.dropFirst().joined(separator: " ")
            guard let e = store.layoutEntries.first(where: { $0.title == name }) else { return reply("no layout \(name)") }
            store.closeLayout(e.id)
            reply("closed layout \(name)")
        case "back":
            let to = store.backTarget.map { "\($0.app) \($0.id)" } ?? "nowhere"
            store.goBack()
            reply("back to \(to)")
        case "undo":
            let had = store.answer?.text ?? "nothing"
            store.undo()
            reply("undid: \(had)")
        case "desktop":
            store.toggleDesktop()
            reply("desktop toggled")
        case "showing":
            let own = ProcessInfo.processInfo.processIdentifier
            let list = Spaces.realWindows(Spaces.screenWindows()).filter { $0.pid != own && $0.alpha > 0.01 }
            reply("SHOWING \(list.count): " + list.map { "\($0.owner)" }.joined(separator: ", "))
        case "removelayout":
            let name = p.dropFirst().joined(separator: " ")
            for e in store.layoutEntries where e.title == name { store.remove(e.id) }
            reply("removed \(name)")
        default:
            reply("unknown \(command)")
        }
    }

    static func r(_ f: CGRect) -> String { "(\(Int(f.minX)),\(Int(f.minY)) \(Int(f.width))x\(Int(f.height)))" }
}
