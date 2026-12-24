// The dock's rules, checked. Run with scripts/test.sh. A plain program rather
// than a test framework, so it builds with any Swift toolchain.

nonisolated(unsafe) var failures = 0
nonisolated(unsafe) var checks = 0
nonisolated(unsafe) var current = ""

func expect(_ condition: @autoclosure () -> Bool, file: StaticString = #fileID, line: UInt = #line) {
    checks += 1
    if !condition() {
        failures += 1
        print("FAILED  \(current)  (\(file):\(line))")
    }
}

import CoreGraphics
import Foundation
import DockCore

private let zen = AppRef(path: "/Applications/Zen.app", name: "Zen")
private let mail = AppRef(path: "/Applications/Mail.app", name: "Mail")
private let notes = AppRef(path: "/Applications/Notes.app", name: "Notes")
private let term = AppRef(path: "/Applications/Terminal.app", name: "Terminal")

private func win(_ id: UInt32, _ pid: Int32, _ title: String, minimized: Bool = false) -> WindowInfo {
    WindowInfo(id: id, pid: pid, title: title, minimized: minimized)
}

private func ids(_ rows: [Row]) -> [String] { rows.map(\.id) }

struct Rows {
    func runningAppsComeFirstThenYourListAsALauncher() {
        let entries: [Entry] = [.app(zen), .app(mail), .app(notes)]
        let state = SystemState(apps: [RunningApp(pid: 3, path: notes.path, name: "Notes", windows: [win(1, 3, "A")]),
                                       RunningApp(pid: 4, path: term.path, name: "Terminal"),
                                       RunningApp(pid: 1, path: zen.path, name: "Zen", windows: [win(2, 1, "B")])], frontPid: 3)
        let rows = Compose.rows(entries: entries, state: state)
        // What's running: from your list in its order, then the rest as they started. Then what your list can start.
        expect(ids(rows) == ["app:\(zen.path)", "app:\(notes.path)", "app:\(term.path)", "header:apps", "app:\(mail.path)",
                             "header:end", "action:desktop", "action:trash"])
        expect(rows[1].mark == .front)
        expect(rows[0].mark == .running)
        expect(rows[4].mark == .none)
        // A running app from your list still knows its place there; one that isn't in it has none.
        if case .app(_, _, let entry) = rows[0].kind { expect(entry == entries[0].id) } else { expect(false) }
        if case .app(_, _, let entry) = rows[2].kind { expect(entry == nil) } else { expect(false) }
        // With nothing running there's nothing to head.
        expect(ids(Compose.rows(entries: entries, state: SystemState())).first == "app:\(zen.path)")
    }

    func runningAppsTakeTheOrderYouGiveThem() {
        let state = SystemState(apps: [RunningApp(pid: 1, path: zen.path, name: "Zen"), RunningApp(pid: 2, path: mail.path, name: "Mail"),
                                       RunningApp(pid: 3, path: notes.path, name: "Notes")])
        let rows = Compose.rows(entries: [], state: state, options: ComposeOptions(order: [notes.path, zen.path]))
        // Notes and Zen as ordered; Mail, which you never placed, after them.
        expect(Array(ids(rows).prefix(3)) == ["app:\(notes.path)", "app:\(zen.path)", "app:\(mail.path)"])
    }

    func oneWindowStandsForItsApp_twoAreListedOldestFirst() {
        let one = SystemState(apps: [RunningApp(pid: 1, path: zen.path, name: "Zen", windows: [win(10, 1, "A")])])
        let rows1 = Compose.rows(entries: [.app(zen)], state: one)
        expect(rows1[0].soleWindow?.id == 10)
        expect(!ids(rows1).contains("win:10"))

        let two = SystemState(apps: [RunningApp(pid: 1, path: zen.path, name: "Zen", windows: [win(12, 1, "B"), win(10, 1, "A")])],
                              frontPid: 1, frontWindow: 12)
        let rows2 = Compose.rows(entries: [.app(zen)], state: two)
        expect(Array(ids(rows2).prefix(3)) == ["app:\(zen.path)", "win:10", "win:12"])
        expect(rows2[0].soleWindow == nil)
        expect(rows2[1].mark == .none)
        expect(rows2[2].mark == .front)
    }

    func windowsCanBeTurnedOff() {
        let state = SystemState(apps: [RunningApp(pid: 1, path: zen.path, name: "Zen", windows: [win(1, 1, "A"), win(2, 1, "B")])])
        let rows = Compose.rows(entries: [.app(zen)], state: state, options: ComposeOptions(showWindows: false))
        expect(!ids(rows).contains { $0.hasPrefix("win:") })
    }

    func putAwayIsItsOwnMark() {
        let hidden = SystemState(apps: [RunningApp(pid: 1, path: zen.path, name: "Zen", hidden: true, windows: [win(1, 1, "A"), win(2, 1, "B")])], frontPid: 1)
        let rows = Compose.rows(entries: [.app(zen)], state: hidden)
        expect(rows[0].mark == .away)
        expect(rows[1].mark == .away && rows[2].mark == .away)

        let minimized = SystemState(apps: [RunningApp(pid: 1, path: zen.path, name: "Zen", windows: [win(1, 1, "A", minimized: true)])])
        expect(Compose.rows(entries: [.app(zen)], state: minimized)[0].mark == .away)

        // Running with no window here isn't on screen either.
        let none = SystemState(apps: [RunningApp(pid: 1, path: zen.path, name: "Zen")])
        expect(Compose.rows(entries: [.app(zen)], state: none)[0].mark == .away)
        let out = SystemState(apps: [RunningApp(pid: 1, path: zen.path, name: "Zen", windows: [win(1, 1, "A")])])
        expect(Compose.rows(entries: [.app(zen)], state: out)[0].mark == .running)
    }

    func aFolderAlwaysShowsWhatItHolds() {
        var folder = Entry.folder("Chat", [.app(mail), .app(notes)])
        let state = SystemState(apps: [RunningApp(pid: 2, path: notes.path, name: "Notes")])
        let open = Compose.rows(entries: [folder], state: state)
        // Notes is running, and it's in the folder all the same: one row, one place.
        expect(Array(ids(open).prefix(4)) == ["folder:\(folder.id)", "app:\(mail.path)", "app:\(notes.path)", "header:end"])
        expect(open[1].folder == folder.id && open[2].folder == folder.id)
        expect(open[1].mark == .none && open[2].mark == .away)
        if case .app(_, let pid, let entry) = open[2].kind { expect(pid == 2 && entry == folder.children[1].id) } else { expect(false) }
        // The count is all it holds, whatever is running.
        if case .folder(_, _, _, let count) = open[0].kind { expect(count == 2) } else { expect(false) }
        expect(open[0].peek == [mail.path, notes.path] && open[0].mark == .none)
        // A loose app that's running is still up top, over the heading.
        let both = SystemState(apps: [RunningApp(pid: 2, path: notes.path, name: "Notes", windows: [win(5, 2, "A"), win(6, 2, "B")]),
                                      RunningApp(pid: 3, path: zen.path, name: "Zen", windows: [win(7, 3, "Z")])], frontPid: 2, frontWindow: 6)
        let mixed = Compose.rows(entries: [.app(zen), folder], state: both)
        // Its windows are under it, in the folder.
        expect(Array(ids(mixed).prefix(7)) == ["app:\(zen.path)", "header:apps", "folder:\(folder.id)", "app:\(mail.path)", "app:\(notes.path)", "win:5", "win:6"])
        expect(mixed[4].mark == .front && mixed[6].mark == .front && mixed[6].folder == folder.id)
        folder.isOpen = false
        // Closed, it's one row, marked by what's running in it.
        let closed = Compose.rows(entries: [.app(zen), folder], state: both)
        expect(Array(ids(closed).prefix(4)) == ["app:\(zen.path)", "header:apps", "folder:\(folder.id)", "header:end"])
        expect(closed[2].mark == .front)
        if case .folder(_, _, _, let count) = closed[2].kind { expect(count == 2) } else { expect(false) }
        expect(Compose.rows(entries: [folder], state: state)[0].mark == .away)
    }

    func aFolderedAppInASplit() {
        let folder = Entry.folder("Chat", [.app(mail), .app(notes)])
        // Notes has two windows, one of them a pane; Mail's only window is a pane.
        let state = SystemState(apps: [RunningApp(pid: 1, path: mail.path, name: "Mail", windows: [win(1, 1, "Inbox")]),
                                       RunningApp(pid: 2, path: notes.path, name: "Notes", windows: [win(5, 2, "A"), win(6, 2, "B")])],
                                frontPid: 1, frontWindow: 1)
        let split = Split(panes: [Pane(app: mail, window: 1, title: "Inbox", box: Arrange.left), Pane(app: notes, window: 5, title: "A", box: Arrange.right)])
        let rows = Compose.rows(entries: [folder], state: state, options: ComposeOptions(splits: [split], out: split.id))
        // The card is up top with the windows that are panes, though none of its apps is up there.
        expect(Array(ids(rows).prefix(8)) == ["split:\(split.id)", "pane:\(split.panes[0].id)", "win:5", "header:apps",
                                              "folder:\(folder.id)", "app:\(mail.path)", "app:\(notes.path)", "header:end"])
        // Each app is still one row in the folder; Notes' other window is its own there.
        expect(rows[5].mark == .away && rows[5].soleWindow == nil)
        expect(rows[6].soleWindow?.id == 6 && rows[6].pane == nil)
        expect(Set(ids(rows)).count == rows.count)
    }

    func aDividerWithNothingToDivideIsLeftOut() {
        let a = Entry.divider(), b = Entry.divider(), c = Entry.divider()
        let state = SystemState(apps: [RunningApp(pid: 1, path: zen.path, name: "Zen"), RunningApp(pid: 2, path: notes.path, name: "Notes")])
        let rows = Compose.rows(entries: [.app(zen), a, .app(mail), b, c, .app(notes)], state: state)
        // Zen and Notes are up top, so only Mail is left: no divider has anything on both sides.
        expect(!ids(rows).contains { $0.hasPrefix("div:") })
        let both = Compose.rows(entries: [.app(zen), a, .app(mail)], state: SystemState())
        expect(Array(ids(both).prefix(3)) == ["app:\(zen.path)", "div:\(a.id)", "app:\(mail.path)"])
    }

    func showDesktopBecomesBringBack_andAccessIsAskedForAtTheTop() {
        let rows = Compose.rows(entries: [], state: SystemState(), options: ComposeOptions(desktopCleared: true, needsAccess: true))
        expect(rows.first?.kind == .action(.allowAccess, "Allow Accessibility…"))
        expect(rows.dropLast().last?.kind == .action(.bringBack, "Bring windows back"))
        expect(rows.last?.kind == .action(.trash, "Trash"))
    }

    func badgesFollowTheApp() {
        let state = SystemState(apps: [RunningApp(pid: 1, path: mail.path, name: "Mail")], badges: [mail.path: "3"])
        expect(Compose.rows(entries: [.app(mail)], state: state)[0].badge == "3")
    }
}

struct Letters {
    private func rows(_ refs: [AppRef]) -> [Row] { Compose.rows(entries: refs.map { .app($0) }, state: SystemState()) }

    func eachRowGetsALetterFromItsOwnName() {
        let h = Hints.assign(rows([zen, mail, notes]))
        expect(h["app:\(zen.path)"] == "z")
        expect(h["app:\(mail.path)"] == "m")
        expect(h["app:\(notes.path)"] == "n")
    }

    func aTakenLetterMovesToTheNextOne() {
        let maps = AppRef(path: "/Applications/Maps.app", name: "Maps")
        let h = Hints.assign(rows([mail, maps]))
        expect(h["app:\(mail.path)"] == "m")
        expect(h["app:\(maps.path)"] == "a")
    }

    func lettersStayPutWhenRowsComeAndGo() {
        let before = Hints.assign(rows([mail, notes]))
        let maps = AppRef(path: "/Applications/Maps.app", name: "Maps")
        let after = Hints.assign(rows([maps, mail, notes]), keeping: before)
        expect(after["app:\(mail.path)"] == "m")
        expect(after["app:\(notes.path)"] == "n")
        expect(after["app:\(maps.path)"] == "a")
        expect(Set(after.values).count == after.count)
    }

    func headingsAndDividersHaveNone() {
        let all = Compose.rows(entries: [.app(zen), .divider()], state: SystemState())
        expect(Hints.assign(all).keys.sorted() == ["app:\(zen.path)"])
    }
}

struct Editing {
    func moveBeforeAndAfter() {
        let a = Entry.app(zen), b = Entry.app(mail), c = Entry.app(notes)
        expect(DockList.moving(c.id, to: .before(a.id), in: [a, b, c]).map(\.id) == [c.id, a.id, b.id])
        expect(DockList.moving(a.id, to: .after(c.id), in: [a, b, c]).map(\.id) == [b.id, c.id, a.id])
        expect(DockList.moving(a.id, to: .end, in: [a, b, c]).map(\.id) == [b.id, c.id, a.id])
        expect(DockList.moving(a.id, to: .before(a.id), in: [a, b, c]) == [a, b, c])
    }

    func intoAndOutOfAFolder() {
        let a = Entry.app(zen), b = Entry.app(mail)
        var f = Entry.folder("Work", [b])
        f.isOpen = false
        let into = DockList.moving(a.id, to: .into(f.id), in: [a, f])
        expect(into.count == 1)
        expect(into[0].children.map(\.id) == [b.id, a.id])
        expect(into[0].isOpen) // dropping into a folder opens it
        let out = DockList.moving(b.id, to: .after(f.id), in: [a, f])
        expect(out.map(\.id) == [a.id, f.id, b.id])
        expect(out[1].children.isEmpty)
        expect(DockList.parent(of: b.id, in: [a, f]) == f.id)
    }

    func foldersAreOneLevelDeep() {
        let b = Entry.app(mail)
        let f = Entry.folder("Work", [b]), g = Entry.folder("Play")
        // A folder aimed inside another lands beside it.
        expect(DockList.moving(g.id, to: .into(f.id), in: [f, g]).map(\.id) == [g.id, f.id])
        expect(DockList.moving(g.id, to: .after(b.id), in: [f, g]).map(\.id) == [f.id, g.id])
        // And never inside itself.
        expect(DockList.moving(f.id, to: .before(b.id), in: [f, g]) == [f, g])
    }

    func arrangingPlaces() {
        let area = CGRect(x: 54, y: 30, width: 2506, height: 1410)
        // Left, again a third, again two thirds, again the half.
        expect(Arrange.next(.left, from: nil) == Arrange.left)
        expect(Arrange.next(.left, from: Arrange.left) == Arrange.leftThird)
        expect(Arrange.next(.left, from: Arrange.leftThird) == Arrange.leftTwoThirds)
        expect(Arrange.next(.left, from: Arrange.leftTwoThirds) == Arrange.left)
        expect(Arrange.next(.right, from: Arrange.left) == Arrange.right)
        // A window placed with a gap still counts as being there.
        let gapped = Arrange.fraction(of: Arrange.frame(of: Arrange.right, in: area, gap: 12), in: area)
        expect(Arrange.next(.right, from: gapped) == Arrange.rightThird)
        // Two halves with a gap are one gap apart and a gap from the edges.
        let l = Arrange.frame(of: Arrange.left, in: area, gap: 12), r = Arrange.frame(of: Arrange.right, in: area, gap: 12)
        expect(r.minX - l.maxX == 12 && l.minX == area.minX + 12 && r.maxX == area.maxX - 12 && l.minY == area.minY + 12)
        expect(Arrange.frame(of: Arrange.left, in: area, gap: 0) == Arrange.frame(of: Arrange.left, in: area))
        expect(Arrange.named.count == 15 && Set(Arrange.named.map(\.0)).count == 15)
    }

    func snappingToEdges() {
        let screen = CGRect(x: 0, y: 0, width: 2560, height: 1440)
        expect(Arrange.snap(pointer: CGPoint(x: 0, y: 700), screen: screen) == Arrange.left)
        expect(Arrange.snap(pointer: CGPoint(x: 2559, y: 700), screen: screen) == Arrange.right)
        expect(Arrange.snap(pointer: CGPoint(x: 1200, y: 0), screen: screen) == Arrange.full)
        expect(Arrange.snap(pointer: CGPoint(x: 0, y: 40), screen: screen) == Arrange.topLeft)
        expect(Arrange.snap(pointer: CGPoint(x: 2559, y: 1400), screen: screen) == Arrange.bottomRight)
        expect(Arrange.snap(pointer: CGPoint(x: 2500, y: 2), screen: screen) == Arrange.topRight)
        expect(Arrange.snap(pointer: CGPoint(x: 1200, y: 700), screen: screen) == nil)
        expect(Arrange.snap(pointer: CGPoint(x: 1200, y: 1439), screen: screen) == nil)
    }

    func removingAndFinding() {
        let a = Entry.app(zen), b = Entry.app(mail)
        let f = Entry.folder("Work", [b])
        expect(DockList.removing(b.id, from: [a, f])[1].children.isEmpty)
        expect(DockList.contains([a, f], path: mail.path))
        expect(DockList.entry(forPath: mail.path, in: [a, f]) == b.id)
        expect(DockList.entry(forPath: "/nowhere.app", in: [a, f]) == nil)
        expect(zen.isApp && !AppRef(path: "/Users/me/Downloads").isApp)
        expect(AppRef(path: "/Users/me/Downloads").name == "Downloads")
        expect(DockList.apps(in: [a, f]) == [zen, mail])
        expect(DockList.updating(f.id, in: [a, f]) { $0.folderName = "X" }[1].folderName == "X")
    }

    func theFileSurvivesARoundTripAndMissingFields() throws {
        let list: [Entry] = [.app(zen), .folder("Work", [.app(mail)]), .divider()]
        let back = try JSONDecoder().decode([Entry].self, from: JSONEncoder().encode(list))
        expect(back == list)
        let sparse = #"[{"app":{"path":"/Applications/Zen.app","name":"Zen"}}]"#.data(using: .utf8)!
        let loaded = try JSONDecoder().decode([Entry].self, from: sparse)
        expect(loaded[0].app == zen && loaded[0].isOpen && !loaded[0].isDivider)
    }
}

struct Displays {
    func aWindowBelongsToTheDisplayItOverlapsMost() {
        let main = CGRect(x: 0, y: 25, width: 1440, height: 875)
        let side = CGRect(x: 1440, y: 0, width: 1920, height: 1080)
        expect(Arrange.home(of: CGRect(x: 100, y: 100, width: 800, height: 600), among: [main, side]) == main)
        expect(Arrange.home(of: CGRect(x: 1300, y: 100, width: 800, height: 600), among: [main, side]) == side)
        expect(Arrange.home(of: CGRect(x: 5000, y: 100, width: 800, height: 600), among: [main, side]) == side)
        expect(Arrange.home(of: nil, among: [main, side]) == main)
        expect(Arrange.home(of: nil, among: []) == .zero)
    }

    func tilesStayClearOfTheStrip() {
        let d = CGRect(x: 0, y: 0, width: 1200, height: 750), whole = CGRect(x: 0, y: 0, width: 1200, height: 720)
        // Nothing kept by macOS: the strip's width comes off, on its side.
        expect(Arrange.clear(of: 50, onRight: true, usable: whole, display: d) == CGRect(x: 0, y: 0, width: 1150, height: 720))
        expect(Arrange.clear(of: 50, onRight: false, usable: whole, display: d) == CGRect(x: 50, y: 0, width: 1150, height: 720))
        // Kept already, or more than that: nothing more comes off.
        let kept = CGRect(x: 0, y: 0, width: 1130, height: 720)
        expect(Arrange.clear(of: 50, onRight: true, usable: kept, display: d) == kept)
        // A macOS Dock at the other side stays respected.
        let left = CGRect(x: 80, y: 0, width: 1120, height: 720)
        expect(Arrange.clear(of: 50, onRight: true, usable: left, display: d) == CGRect(x: 80, y: 0, width: 1070, height: 720))
    }

    func aSideDockIsOnTheDisplayFurthestOut() {
        let main = CGRect(x: 0, y: 0, width: 1200, height: 750)
        let right = CGRect(x: 1200, y: 0, width: 2560, height: 1440), left = CGRect(x: -2560, y: 0, width: 2560, height: 1440)
        expect(Arrange.isOutermost(main, among: [], onRight: true))
        expect(!Arrange.isOutermost(main, among: [right], onRight: true) && Arrange.isOutermost(main, among: [right], onRight: false))
        expect(Arrange.isOutermost(main, among: [left], onRight: true) && !Arrange.isOutermost(main, among: [left], onRight: false))
        // Right above, and no wider.
        expect(Arrange.isOutermost(main, among: [CGRect(x: 0, y: 750, width: 1200, height: 750)], onRight: true))
    }
}

private func run(_ pid: Int32, _ ref: AppRef, hidden: Bool = false, _ windows: [WindowInfo]) -> RunningApp {
    RunningApp(pid: pid, path: ref.path, name: ref.name, hidden: hidden, windows: windows)
}

private func same(_ a: [CGRect], _ b: [CGRect]) -> Bool { a.count == b.count && zip(a, b).allSatisfy { Arrange.close($0, $1, within: 0.005) } }

private let wide: CGFloat = 1.78

struct RedButtonRules {
    private func says(_ f: LastWindow.Facts, _ on: Bool = true, _ rule: LastWindow.Rule? = nil) -> LastWindow.Verdict {
        LastWindow.verdict(f, setting: on, rule: rule)
    }

    func quitsOnlyWithTheLastWindow() {
        expect(says(.init()) == .quit)
        expect(says(.init(windowsLeft: 1)) == .keep(because: nil))
        expect(says(.init(), false) == .keep(because: nil))
        // Even an app you said to quit has to be out of windows first.
        expect(says(.init(windowsLeft: 2), true, .quit) == .keep(because: nil))
    }

    func appsThatWorkWithoutAWindowStay() {
        expect(says(.init(inMenuBar: true)) == .keep(because: nil))
        expect(says(.init(usingAudio: true)) != .quit)
        expect(says(.init(isFinder: true), true, .quit) == .keep(because: nil))
    }

    func whatYouSayAboutOneAppWins() {
        expect(says(.init(inMenuBar: true, usingAudio: true), true, .quit) == .quit)
        expect(says(.init(), false, .quit) == .quit)
        expect(says(.init(), true, .keep) == .keep(because: nil))
    }
}

struct TilingRules {
    func evenTilesReadLikeTheLittleMaps() {
        expect(Tiling.even(2, aspect: wide) == [Arrange.left, Arrange.right])
        expect(Tiling.even(3, aspect: wide) == [Arrange.left, Arrange.topRight, Arrange.bottomRight])
        expect(Tiling.even(4, aspect: wide) == [Arrange.topLeft, Arrange.bottomLeft, Arrange.topRight, Arrange.bottomRight])
        // On an upright screen the first cut is across.
        expect(Tiling.even(2, aspect: 0.6) == [Arrange.top, Arrange.bottom])
        for n in 1...Splits.most {
            let area = Tiling.even(n, aspect: wide).reduce(0) { $0 + $1.width * $1.height }
            expect(abs(area - 1) < 0.001)
        }
    }

    func theOnesBesideAClosedPaneTakeItsRoom() {
        // The right column's bottom goes: its top grows. The left goes: the column does.
        let three = [Arrange.left, Arrange.topRight, Arrange.bottomRight]
        expect(same(Tiling.closing(2, in: three), [Arrange.left, Arrange.right]))
        // Which would be two flat strips, so they're stood side by side.
        expect(same(Tiling.closing(0, in: three), [Arrange.left, Arrange.right]))
        expect(same(Tiling.closing(0, in: three, aspect: 1), [Arrange.top, Arrange.bottom]))
        expect(same(Tiling.closing(0, in: [Arrange.left, Arrange.right]), [Arrange.full]))
    }

    func resizingOnePaneMovesTheOnesInLine() {
        let three = [Arrange.left, Arrange.topRight, Arrange.bottomRight]
        let wider = CGRect(x: 0, y: 0, width: 0.6, height: 1)
        let out = Tiling.resizing(0, to: wider, in: three)
        expect(zip(out, [wider, CGRect(x: 0.6, y: 0, width: 0.4, height: 0.5), CGRect(x: 0.6, y: 0.5, width: 0.4, height: 0.5)]).allSatisfy { Arrange.close($0, $1, within: 0.001) })
        // As far as the others stay usable.
        expect(abs(Tiling.resizing(0, to: CGRect(x: 0, y: 0, width: 0.95, height: 1), in: three)[0].width - (1 - Tiling.least)) < 0.001)
    }

    func theOthersTakeWhatIsLeft() {
        expect(Tiling.around(Arrange.left, others: 1, aspect: wide) == [Arrange.right])
        expect(Tiling.around(Arrange.left, others: 2, aspect: wide) == [Arrange.topRight, Arrange.bottomRight])
        expect(same(Tiling.around(Arrange.rightThird, others: 1, aspect: wide), [Arrange.leftTwoThirds]))
        expect(Tiling.around(Arrange.bottom, others: 2, aspect: wide) == [Arrange.topLeft, Arrange.topRight])
        // A corner leaves the other half and the quarter by it.
        expect(Tiling.around(Arrange.topLeft, others: 1, aspect: wide) == [Arrange.right])
        expect(Tiling.around(Arrange.topLeft, others: 2, aspect: wide) == [Arrange.right, Arrange.bottomLeft])
        expect(Tiling.around(Arrange.full, others: 1, aspect: wide).isEmpty)
        expect(Tiling.around(Arrange.centre, others: 2, aspect: wide).isEmpty)
        // Nobody crosses over who doesn't have to.
        expect(Tiling.match([Arrange.right, Arrange.left], [Arrange.left, Arrange.right]) == [1, 0])
    }

    func aPlaceReadsBackTheSameWithAGap() {
        let area = CGRect(x: 54, y: 30, width: 2506, height: 1410)
        for box in [Arrange.left, Arrange.right, Arrange.topRight, Arrange.leftThird] {
            for gap in [CGFloat(0), 8, 16] {
                expect(Arrange.close(Arrange.box(of: Arrange.frame(of: box, in: area, gap: gap), in: area, gap: gap), box, within: 0.002))
            }
        }
    }
}

struct SplitRules {
    func joiningDividesThePaneItIsPutBeside() {
        var s = Splits()
        let a = Pane(app: zen, window: 1, alone: CGRect(x: 5, y: 5, width: 700, height: 500)), b = Pane(app: mail, window: 2), c = Pane(app: notes, window: 3), d = Pane(app: term, window: 4)
        let id = s.make(a, b)
        expect(s[id]?.panes.map(\.box) == [Arrange.left, Arrange.right])
        expect(s.join(c, to: id, aspect: wide))
        expect(s[id]?.panes.map(\.box) == [Arrange.left, Arrange.topRight, Arrange.bottomRight])
        expect(s.join(d, to: id, beside: a.id, aspect: wide))
        expect(s.pane(a.id)?.box == Arrange.topLeft && s.pane(d.id)?.box == Arrange.bottomLeft)
        // Where it was by itself is kept through all of it.
        expect(s.pane(a.id)?.alone == a.alone)
        s.swap(a.id, c.id)
        expect(s.pane(a.id)?.box == Arrange.bottomRight && s.pane(c.id)?.box == Arrange.topLeft)
    }

    func aWindowIsInOneSplitAndASplitNeedsTwo() {
        var s = Splits()
        let a = Pane(app: zen, window: 1), b = Pane(app: mail, window: 2), c = Pane(app: notes, window: 3)
        let first = s.make(a, b)
        let second = s.make(c, a)
        expect(s[first] == nil && s[second] != nil && s.all.count == 1)
        s.leave(a.id)
        expect(s.all.isEmpty)
        // Six is as many as fit.
        let id = s.make(a, b)
        for n in 3...6 { expect(s.join(Pane(app: notes, window: UInt32(n)), to: id, aspect: wide)) }
        expect(!s.join(Pane(app: term, window: 9), to: id, aspect: wide))
    }

    func panesFindTheirWindowsAgain() {
        var s = Splits()
        let a = Pane(app: zen, window: 1, title: "Docs"), b = Pane(app: mail, window: 2)
        let id = s.make(a, b)
        // Zen quits: its pane waits for it.
        s.bind(SystemState(apps: [run(2, mail, [win(2, 2, "Inbox")])]), existing: [2])
        expect(s.pane(a.id)?.window == nil && s[id]?.panes.count == 2)
        // Back with two windows: the one with its title is the one.
        s.bind(SystemState(apps: [run(5, zen, [win(7, 5, "News"), win(8, 5, "Docs")]), run(2, mail, [win(2, 2, "Inbox")])]), existing: [2, 7, 8])
        expect(s.pane(a.id)?.window == 8)
        // That one is closed: the other isn't taken in its place.
        s.bind(SystemState(apps: [run(5, zen, [win(7, 5, "News")]), run(2, mail, [win(2, 2, "Inbox")])]), existing: [2, 7])
        expect(s.pane(a.id)?.window == nil)
        // A window that's only on another desktop still exists.
        s.bind(SystemState(apps: [run(5, zen, [win(7, 5, "News")]), run(2, mail, [])]), existing: [2, 7])
        expect(s.pane(b.id)?.window == 2)
    }

    func aSplitIsACardOfItsPanes() {
        var s = Splits()
        let a = Pane(app: zen, window: 10), b = Pane(app: mail, window: 20)
        let id = s.make(a, b)
        let state = SystemState(apps: [run(1, notes, [win(30, 1, "N")]), run(2, zen, [win(10, 2, "Docs"), win(11, 2, "News")]), run(3, mail, [win(20, 3, "Inbox")])],
                                frontPid: 2, frontWindow: 10)
        let rows = Compose.rows(entries: [], state: state, options: ComposeOptions(splits: s.all, out: id))
        // Zen has another window, so it has a row of its own for that one; Mail is only on the card.
        expect(Array(ids(rows).prefix(5)) == ["app:\(notes.path)", "split:\(id)", "win:10", "app:\(mail.path)", "app:\(zen.path)"])
        expect(rows[1].title == "Split · 2 panes" && rows[1].mark == .front)
        expect(rows[2].pane?.index == 0 && rows[3].pane?.index == 1 && rows[2].card == id)
        expect(rows[3].detail == "Inbox")
        expect(rows[4].soleWindow?.id == 11 && rows[4].pane == nil && rows[4].mark == .running)
        // Put away: every pane is hidden, and the card says so too.
        var gone = state
        for i in gone.apps.indices where gone.apps[i].path != notes.path { gone.apps[i].hidden = true }
        gone.frontPid = 1
        expect(Compose.rows(entries: [], state: gone, options: ComposeOptions(splits: s.all, out: id))[1].mark == .away)
        // Out by itself, the pane is marked and the card isn't.
        let alone = Compose.rows(entries: [], state: state, options: ComposeOptions(splits: s.all))
        expect(alone[1].mark == .none && alone[2].mark == .front)
    }

    private var half: [CGRect] { [Arrange.left, Arrange.topRight, Arrange.bottomRight] }
    private var grid: [CGRect] { [Arrange.topLeft, Arrange.topRight, Arrange.bottomLeft, Arrange.bottomRight] }

    func aPaneThatsAwayLendsItsTileAndGetsItBack() {
        // The one beside it grows; the rest stay put.
        expect(Tiling.lending(half, away: [1]) == [Arrange.left, Arrange.topRight, Arrange.right])
        // The left one away: the two at the right stay stacked, and widen.
        expect(Tiling.lending(half, away: [0]) == [Arrange.left, Arrange.top, Arrange.bottom])
        // One left has the screen; none left or none away changes nothing.
        expect(Tiling.lending(half, away: [0, 1])[2] == Arrange.full && Tiling.lending(half, away: [1, 2])[0] == Arrange.full)
        expect(Tiling.lending(half, away: []) == half && Tiling.lending(half, away: [0, 1, 2]) == half)
        // Whichever pair is away, the others still fill the screen without overlapping.
        for a in 0..<4 { for b in 0..<4 where a != b {
            let out = Tiling.lending(grid, away: [a, b]).enumerated().filter { $0.offset != a && $0.offset != b }.map(\.element)
            expect(abs(out.reduce(0) { $0 + $1.width * $1.height } - 1) < 0.001 && !Tiling.overlap(out[0], out[1]))
        } }
    }

    func oneMoreTakesEmptyRoomFirst() {
        expect(Tiling.hole(in: half) == nil)
        expect(Tiling.adding(to: [Arrange.leftThird], aspect: 1.6)[1].minX == Arrange.leftThird.maxX)
        expect(Tiling.adding(to: [Arrange.right], aspect: 1.6) == [Arrange.right, Arrange.left])
        expect(Tiling.adding(to: [Arrange.left, Arrange.topRight], aspect: 1.6)[2] == Arrange.bottomRight)
        // A corner: the half beside it, then what's left under it.
        let two = Tiling.adding(to: [Arrange.topLeft], aspect: 1.6)
        expect(two[1] == Arrange.right && Tiling.adding(to: two, aspect: 1.6)[2] == Arrange.bottomLeft)
        // No room: half of the biggest, so adding goes 2, 3, 4 the same way every time.
        var boxes = [Arrange.left, Arrange.right]
        boxes = Tiling.adding(to: boxes, aspect: 1.6)
        expect(boxes == [Arrange.left, Arrange.topRight, Arrange.bottomRight])
        expect(Tiling.adding(to: boxes, aspect: 1.6)[3] == Arrange.bottomLeft)
    }

    func addingRespectsWhatsSnapped() {
        let loose = CGRect(x: 0.2, y: 0.1, width: 0.5, height: 0.6), wide = CGRect(x: 0, y: 0.005, width: 0.62, height: 0.99)
        expect(Tiling.snapped(loose) == nil && Tiling.snapped(Arrange.full) == nil && Tiling.snapped(Arrange.centre) == nil)
        expect(Tiling.snapped(wide) == CGRect(x: 0, y: 0, width: 0.62, height: 1))
        expect(Tiling.standing([loose, Arrange.right]).map(\.1) == [Arrange.left])
        let s = Tiling.standing([Arrange.right, loose, Arrange.topLeft, Arrange.left])
        expect(s.map(\.0) == [0, 2] && s.map(\.1) == [Arrange.right, Arrange.topLeft])
    }

    func theLinesBetweenPanes() {
        let d = Tiling.dividers(half)
        expect(d.count == 2 && d[0].upright && d[0].before == [0] && d[0].after == [1, 2] && d[0].from == 0 && d[0].to == 1)
        expect(!d[1].upright && d[1].from == 0.5 && d[1].before == [1] && d[1].after == [2])
        // A grid: each pair by itself, until a line crosses the other.
        expect(Tiling.dividers(grid).count == 4)
        let moved = Tiling.moving(Tiling.dividers(grid)[0], to: 0.7, in: grid)
        expect(abs(moved[0].width - 0.7) < 0.001 && abs(moved[1].minX - 0.7) < 0.001 && moved[2] == grid[2] && moved[3] == grid[3])
        expect(Tiling.dividers(moved).filter { !$0.upright }.count == 1)
        // It stops before a pane is too small to use.
        expect(abs(Tiling.moving(d[0], to: 0.01, in: half)[0].width - Tiling.least) < 0.001)
        expect(abs(Tiling.moving(d[0], to: 2, in: half)[1].width - Tiling.least) < 0.001)
        // With the middle of three away, the line you see is the one under it.
        let thirds = [Arrange.leftThird, Arrange.middleThird, Arrange.rightThird]
        let seen = Tiling.lending(thirds, away: [1]).enumerated().filter { $0.offset != 1 }.map(\.element)
        expect(Tiling.dividers(seen).count == 1)
        let line = Divider(upright: true, at: Tiling.dividers(seen)[0].at, from: 0, to: 1, before: [0], after: [2])
        let after = Tiling.lending(Tiling.moving(line, to: 0.5, in: thirds), away: [1])
        expect(abs(after[0].maxX - 0.5) < 0.001 && abs(after[2].minX - 0.5) < 0.001)
    }

    func lettingGoOfAPane() {
        func at(_ x: CGFloat, _ y: CGFloat, far: Bool = true) -> Drop { Tiling.drop(of: 0, at: CGPoint(x: x, y: y), press: CGPoint(x: 0.2, y: 0.01), far: far, in: half) }
        expect(at(0.3, 0.5, far: false) == .back && at(0.3, 0.5) == .out)
        expect(at(0.75, 0.25) == .swap(1) && at(0.95, 0.25) == .beside(1, .right) && at(0.75, 0.97) == .beside(2, .bottom))
        // Carried straight across by its title bar it swaps; moved down on purpose, it goes on top.
        expect(at(0.75, 0.01) == .swap(1) && at(0.75, 0.55) == .beside(2, .top) && at(0.75, 0.12) == .beside(1, .top))
        expect(Tiling.dropping(0, .swap(1), in: half) == [Arrange.topRight, Arrange.left, Arrange.bottomRight])
        expect(Tiling.dropping(0, .out, in: half)[1] == Arrange.left)
        // Beside it is where it is already: they swap.
        expect(Tiling.drop(of: 0, at: CGPoint(x: 0.55, y: 0.5), press: .zero, far: true, in: [Arrange.left, Arrange.right]) == .swap(1))
        expect(Tiling.dropping(0, .beside(1, .left), in: half) == [Arrange.topLeft, Arrange.topRight, Arrange.bottom])
        // Its own size, still under the pointer, and on the screen.
        let area = CGRect(x: 50, y: 30, width: 1000, height: 800)
        let f = Tiling.loose(CGSize(width: 400, height: 300), from: CGRect(x: 200, y: 100, width: 500, height: 800), pointer: CGPoint(x: 650, y: 110), in: area)
        expect(f == CGRect(x: 290, y: 100, width: 400, height: 300))
        expect(area.contains(Tiling.loose(CGSize(width: 4000, height: 300), from: CGRect(x: 900, y: 900, width: 500, height: 800), pointer: CGPoint(x: 1000, y: 910), in: area)))
    }

    func aSplitWithNothingRunningIsOneRowToStartItBy() {
        var s = Splits()
        let id = s.make(Pane(app: zen), Pane(app: mail, window: 20))
        let rows = Compose.rows(entries: [.app(zen)], state: SystemState(), options: ComposeOptions(splits: s.all))
        expect(Array(ids(rows).prefix(2)) == ["split:\(id)", "app:\(zen.path)"])
        expect(rows[0].title == "Zen + Mail" && rows[0].card == nil)
        // One of them running: a card, the other waiting on it.
        let one = Compose.rows(entries: [.app(zen)], state: SystemState(apps: [run(3, mail, [win(20, 3, "In")])]), options: ComposeOptions(splits: s.all))
        expect(one[0].card == id && one[1].mark == .none && one[2].id == "app:\(mail.path)")
        expect(Set(ids(one)).count == one.count)
    }

    func anOpenedLayoutIsItsSplit() {
        let e = Entry.layout("Work", SavedLayout(slots: [.init(app: zen, box: Arrange.left), .init(app: mail, box: Arrange.right)]))
        let split = Split(id: e.id, name: "Work", panes: [Pane(app: zen, box: Arrange.left), Pane(app: mail, box: Arrange.right)])
        let state = SystemState(apps: [run(1, zen, [win(1, 1, "A")])])
        expect(ids(Compose.rows(entries: [e], state: state)).contains("layout:\(e.id)"))
        let rows = Compose.rows(entries: [e], state: state, options: ComposeOptions(splits: [split]))
        expect(rows[0].title == "Work" && !ids(rows).contains("layout:\(e.id)"))
    }

    func theSwitcherStepsFromSplitToSplit() {
        var s = Splits()
        let id = s.make(Pane(app: zen, window: 1), Pane(app: mail, window: 3))
        let state = SystemState(apps: [run(1, zen, [win(1, 1, "A")]), run(2, notes, [win(2, 2, "B")]), run(3, mail, [win(3, 3, "C")])], frontPid: 1, frontWindow: 1)
        let rows = Compose.switcher(state: state, recent: [1, 2, 3], splits: s.all, out: id)
        expect(ids(rows) == ["split:\(id)", "app:\(zen.path)", "app:\(mail.path)", "app:\(notes.path)"])
        expect(Compose.stops(rows) == [0, 3])
        expect(Compose.switchStart(rows) == 3)
        let plain = Compose.switcher(state: state, recent: [1, 2, 3])
        expect(plain.map(\.title) == ["Zen", "Notes", "Mail"] && Compose.switchStart(plain) == 1)
        expect(Compose.switchStart([]) == nil)
    }

    func backTellsASplitFromOneOfItsWindows() {
        var t = Trail()
        let split = UUID()
        let together = Trail.Stop(pid: 1, window: 10, split: split), alone = Trail.Stop(pid: 1, window: 10), mate = Trail.Stop(pid: 2, window: 20, split: split)
        let other = Trail.Stop(pid: 3, window: 30)
        t.note(other, at: 0); t.note(together, at: 2); t.note(mate, at: 4)
        // From one pane of the split, Back leaves it.
        expect(t.back(at: 6, skipping: { $0.split == split }) == other)
        expect(t.back(at: 8) == mate)
        t.note(alone, at: 10)
        expect(t.target == mate)
    }

    func splitsSurviveARoundTrip() throws {
        var s = Splits()
        _ = s.make(Pane(app: zen, window: 1, title: "A", alone: CGRect(x: 1, y: 2, width: 3, height: 4)), Pane(app: mail))
        let back = Splits(try JSONDecoder().decode([Split].self, from: JSONEncoder().encode(s.all)))
        expect(back == s)
        s.update(pane: s.all[0].panes[0].id) { $0.title = "B" }
        expect(back != s && back.sameBut(titlesOf: s))
    }
}

struct Searching {
    func matchesRankPrefixWordInitialsThenInside() {
        expect(Search.score("ma", in: "Mail") == 0)
        expect(Search.score("stu", in: "Android Studio") == 1)
        expect(Search.score("vsc", in: "Visual Studio Code") == 2)
        expect(Search.score("ote", in: "Notes") == 3)
        expect(Search.score("xyz", in: "Notes") == nil)
        expect(Search.score("", in: "Notes") == nil)
    }

    func appsComeFirstRunningOnesAheadThenWindowsByTitle() {
        let maps = AppRef(path: "/Applications/Maps.app", name: "Maps")
        let state = SystemState(apps: [
            RunningApp(pid: 1, path: mail.path, name: "Mail"),
            RunningApp(pid: 2, path: zen.path, name: "Zen", windows: [win(7, 2, "Maps of Europe"), win(8, 2, "News")]),
        ])
        let rows = Search.results("ma", apps: [maps, mail, notes], state: state, entries: [])
        expect(ids(rows) == ["app:\(mail.path)", "app:\(maps.path)", "win:7"])
        expect(rows[2].detail == "Zen")
    }

    func anAppIsListedOnce() {
        let state = SystemState(apps: [RunningApp(pid: 1, path: mail.path, name: "Mail")])
        let rows = Search.results("mail", apps: [mail], state: state, entries: [.app(mail)])
        expect(ids(rows) == ["app:\(mail.path)"])
    }
}

struct WindowTitles {
    func theAppsNameAndTerminalNoiseAreDropped() {
        expect(Titles.clean("README.md — Visual Studio Code", appName: "Visual Studio Code") == "README.md")
        expect(Titles.clean("sam — zsh — 101×30", appName: "Terminal", user: "sam") == "zsh")
        expect(Titles.clean("", appName: "Notes") == "Untitled")
        expect(Titles.clean("Notes", appName: "Notes") == "Untitled")
        expect(Titles.clean("Inbox - Mail", appName: "Mail") == "Inbox")
    }

    func sameTitlesAreNumberedOldestFirst() {
        let out = Titles.tellingApart([win(9, 1, "zsh"), win(4, 1, "zsh"), win(5, 1, "vim")])
        expect(out.map(\.title) == ["zsh 2", "zsh", "vim"])
    }
}

struct Sizing {
    func theMacOSDockIsSizedToHoldTheStrip() {
        expect(DockSizing.tilesize(forWidth: 50) == 30)
        expect(DockSizing.tilesize(forWidth: 30) == 16)
        expect(DockSizing.tilesize(forWidth: 70) == 44)
        expect(DockSizing.tilesize(forWidth: 100) == 74)
    }
}

struct Launching {
    func aStartedAppAnswersBeforeItIsRunning() {
        let rows = Compose.rows(entries: [.app(mail), .app(zen)], state: SystemState(), options: ComposeOptions(launching: [zen.path]))
        // It's up with the running apps at once.
        expect(Array(ids(rows).prefix(3)) == ["app:\(zen.path)", "header:apps", "app:\(mail.path)"])
        expect(rows[0].mark == .running)
        expect(rows[2].mark == .none)
    }
}

struct HoldingStill {
    func rowsKeepTheirPlacesWhileHeld() {
        let before = Compose.rows(entries: [.app(zen), .app(mail)], state: SystemState(apps: [RunningApp(pid: 1, path: zen.path, name: "Zen", windows: [win(1, 1, "A"), win(2, 1, "B")])]))
        // Zen's second window closes, Terminal starts, Mail comes forward.
        let after = Compose.rows(entries: [.app(zen), .app(mail)], state: SystemState(apps: [
            RunningApp(pid: 1, path: zen.path, name: "Zen", windows: [win(1, 1, "A")]),
            RunningApp(pid: 2, path: mail.path, name: "Mail"), RunningApp(pid: 3, path: term.path, name: "Terminal")], frontPid: 2))
        let held = Compose.holding(old: before, new: after)
        expect(held != nil)
        expect(held.map(ids) == ids(before)) // nothing added, removed or moved
        expect(held?.first { $0.id == "app:\(mail.path)" }?.mark == .front) // marks still change
        expect(Compose.holding(old: after, new: after) == nil) // nothing waiting
    }
}

struct Switching {
    func mostRecentlyUsedFirstWithWindowsUnder() {
        let state = SystemState(apps: [
            RunningApp(pid: 1, path: zen.path, name: "Zen", windows: [win(5, 1, "A"), win(6, 1, "B")]),
            RunningApp(pid: 2, path: mail.path, name: "Mail"), RunningApp(pid: 3, path: notes.path, name: "Notes")], frontPid: 2)
        let rows = Compose.switcher(state: state, recent: [2, 3])
        expect(ids(rows) == ["app:\(mail.path)", "app:\(notes.path)", "app:\(zen.path)", "win:5", "win:6"])
    }
}

struct GoingBack {
    func backReturnsToTheWindowBeforeAndFlips() {
        var t = Trail()
        let a = Trail.Stop(pid: 1, window: 10), b = Trail.Stop(pid: 2, window: 20), c = Trail.Stop(pid: 3, window: 30)
        t.note(a, at: 0); t.note(b, at: 5)
        expect(t.target == a)
        expect(t.back(at: 6) == a)
        expect(t.target == b) // again goes to where you just were
        expect(t.back(at: 6.2) == b)
        expect(t.target == a)
        t.note(c, at: 20)
        expect(t.target == b)
    }

    func passingThroughDoesNotCount() {
        var t = Trail()
        let a = Trail.Stop(pid: 1, window: 10), b = Trail.Stop(pid: 2, window: 20), c = Trail.Stop(pid: 3, window: 30)
        t.note(a, at: 0); t.note(b, at: 5); t.note(c, at: 5.3) // b was in front for 0.3s
        expect(t.target == a)
    }

    func closedWindowsDropOut() {
        var t = Trail()
        let a = Trail.Stop(pid: 1, window: 10), b = Trail.Stop(pid: 2, window: 20), c = Trail.Stop(pid: 3, window: 30)
        t.note(a, at: 0); t.note(b, at: 5); t.note(c, at: 10)
        t.prune(pids: [1, 2, 3], windows: [10, 30])
        expect(t.target == a)
        t.prune(pids: [3])
        expect(t.target == nil)
    }
}

struct Arranging {
    func fractionsRoundTrip() {
        let area = CGRect(x: 54, y: 30, width: 2506, height: 1410)
        let frame = CGRect(x: 54, y: 30, width: 1253, height: 1410)
        expect(Arrange.fraction(of: frame, in: area) == Arrange.left)
        expect(Arrange.frame(of: Arrange.right, in: area) == CGRect(x: 1307, y: 30, width: 1253, height: 1410))
    }

    func slotsTakeTheirTitleMatchThenWhatIsOut() {
        let slots = [SavedLayout.Slot(app: zen, box: Arrange.left), SavedLayout.Slot(app: zen, box: Arrange.right, title: "Docs"),
                     SavedLayout.Slot(app: mail, box: Arrange.full)]
        let picked = Arrange.assign(slots, windows: [zen.path: [win(1, 1, "Docs"), win(2, 1, "News", minimized: true), win(3, 1, "Home")]])
        expect(picked[1]?.id == 1) // the title match, though an earlier slot came first
        expect(picked[0]?.id == 3) // out before minimized
        expect(picked[2] == nil)   // Mail has no window
    }

    func aLayoutIsARowInYourListAndSurvivesTheFile() {
        let entry = Entry.layout("Work", SavedLayout(slots: [SavedLayout.Slot(app: zen, box: Arrange.left, title: "A")]))
        let rows = Compose.rows(entries: [entry, .app(mail)], state: SystemState())
        expect(rows[0].kind == .layout(id: entry.id, name: "Work", boxes: [Arrange.left]))
        expect(ids(Search.results("wo", apps: [], state: SystemState(), entries: [entry])) == ["layout:\(entry.id)"])
        expect(!entry.isFolder)
        let back = try! JSONDecoder().decode([Entry].self, from: JSONEncoder().encode([entry]))
        expect(back == [entry])
        expect(Hints.assign(rows)["layout:\(entry.id)"] == "w")
    }

    func theBackRowIsAlwaysThereWhileBackIsOn() {
        let none = Compose.rows(entries: [], state: SystemState(), options: ComposeOptions(back: ""))
        expect(none[0].title == "Back" && none[0].mark == .away)
        let some = Compose.rows(entries: [], state: SystemState(), options: ComposeOptions(back: "Zen"))
        expect(some[0].title == "Back to Zen" && some[0].id == none[0].id)
    }
}

func runAll() {
    current = "Rows.runningAppsComeFirstThenYourListAsALauncher"
    Rows().runningAppsComeFirstThenYourListAsALauncher()
    current = "Rows.oneWindowStandsForItsApp_twoAreListedOldestFirst"
    Rows().oneWindowStandsForItsApp_twoAreListedOldestFirst()
    current = "Rows.windowsCanBeTurnedOff"
    Rows().windowsCanBeTurnedOff()
    current = "Rows.putAwayIsItsOwnMark"
    Rows().putAwayIsItsOwnMark()
    current = "Rows.runningAppsTakeTheOrderYouGiveThem"
    Rows().runningAppsTakeTheOrderYouGiveThem()
    current = "Rows.aFolderAlwaysShowsWhatItHolds"
    Rows().aFolderAlwaysShowsWhatItHolds()
    current = "GreenClick"
    expect(GreenClick.verdict(setting: true, keeps: false, option: false, isFullScreen: false) == .fill)
    // ⌥ is still the other one of the two.
    expect(GreenClick.verdict(setting: true, keeps: false, option: true, isFullScreen: false) == .fullScreen)
    // Off, in an app you've kept, or on a window that's full screen already: macOS's own.
    expect(GreenClick.verdict(setting: false, keeps: false, option: false, isFullScreen: false) == .leave)
    expect(GreenClick.verdict(setting: true, keeps: true, option: false, isFullScreen: false) == .leave)
    expect(GreenClick.verdict(setting: true, keeps: true, option: true, isFullScreen: false) == .leave)
    expect(GreenClick.verdict(setting: true, keeps: false, option: false, isFullScreen: true) == .leave)
    current = "SoloFollow"
    do {
        let win = WindowInfo(id: 1, pid: 7, title: "a", minimized: false), min = WindowInfo(id: 2, pid: 7, title: "b", minimized: true)
        let out = RunningApp(pid: 7, path: "/A.app", name: "A", windows: [win])
        func counts(solo: Bool = true, follows: Bool = true, acting: Bool = false, cleared: Bool = false, inSplit: Bool = false,
                    known: RunningApp?, cameOut: Bool = false) -> Bool {
            SoloFollow.counts(solo: solo, follows: follows, dockActing: acting, desktopCleared: cleared, inSplitOut: inSplit, known: known, cameOut: cameOut)
        }
        // Started, unhidden, or brought back from nothing on screen: a pick.
        expect(counts(known: nil))
        expect(counts(known: RunningApp(pid: 7, path: "/A.app", name: "A", hidden: true, windows: [win])))
        expect(counts(known: RunningApp(pid: 7, path: "/A.app", name: "A", windows: [min])))
        expect(counts(known: RunningApp(pid: 7, path: "/A.app", name: "A")))
        expect(counts(known: out, cameOut: true))
        // Already on screen: going from one window to another hides nothing.
        expect(!counts(known: out))
        // Solo off, the setting off, the dock's own doing, Show desktop, or part of the split that's out.
        expect(!counts(solo: false, known: nil))
        expect(!counts(follows: false, known: nil))
        expect(!counts(acting: true, known: nil))
        expect(!counts(cleared: true, known: nil))
        expect(!counts(inSplit: true, known: nil))
        // Nothing is hidden until it's in front with a window to look at.
        expect(SoloFollow.arrived(7, in: SystemState(apps: [out], frontPid: 7)))
        expect(!SoloFollow.arrived(7, in: SystemState(apps: [out], frontPid: 8)))
        expect(!SoloFollow.arrived(7, in: SystemState(apps: [RunningApp(pid: 7, path: "/A.app", name: "A", windows: [min])], frontPid: 7)))
        expect(!SoloFollow.arrived(7, in: SystemState(apps: [RunningApp(pid: 7, path: "/A.app", name: "A")], frontPid: 7)))
        expect(!SoloFollow.arrived(7, in: SystemState(frontPid: 7)))
    }
    current = "Rows.aFolderedAppInASplit"
    Rows().aFolderedAppInASplit()
    current = "Rows.aDividerWithNothingToDivideIsLeftOut"
    Rows().aDividerWithNothingToDivideIsLeftOut()
    current = "Rows.showDesktopBecomesBringBack_andAccessIsAskedForAtTheTop"
    Rows().showDesktopBecomesBringBack_andAccessIsAskedForAtTheTop()
    current = "Rows.badgesFollowTheApp"
    Rows().badgesFollowTheApp()
    current = "Letters.eachRowGetsALetterFromItsOwnName"
    Letters().eachRowGetsALetterFromItsOwnName()
    current = "Letters.aTakenLetterMovesToTheNextOne"
    Letters().aTakenLetterMovesToTheNextOne()
    current = "Letters.lettersStayPutWhenRowsComeAndGo"
    Letters().lettersStayPutWhenRowsComeAndGo()
    current = "Letters.headingsAndDividersHaveNone"
    Letters().headingsAndDividersHaveNone()
    current = "Editing.moveBeforeAndAfter"
    Editing().moveBeforeAndAfter()
    current = "Editing.intoAndOutOfAFolder"
    Editing().intoAndOutOfAFolder()
    current = "Editing.foldersAreOneLevelDeep"
    Editing().foldersAreOneLevelDeep()
    current = "Editing.arrangingPlaces"
    Editing().arrangingPlaces()
    current = "Editing.snappingToEdges"
    Editing().snappingToEdges()
    current = "Editing.removingAndFinding"
    Editing().removingAndFinding()
    current = "Editing.theFileSurvivesARoundTripAndMissingFields"
    try! Editing().theFileSurvivesARoundTripAndMissingFields()
    current = "Displays.aWindowBelongsToTheDisplayItOverlapsMost"
    Displays().aWindowBelongsToTheDisplayItOverlapsMost()
    current = "Displays.tilesStayClearOfTheStrip"
    Displays().tilesStayClearOfTheStrip()
    current = "Displays.aSideDockIsOnTheDisplayFurthestOut"
    Displays().aSideDockIsOnTheDisplayFurthestOut()
    current = "RedButtonRules.quitsOnlyWithTheLastWindow"
    RedButtonRules().quitsOnlyWithTheLastWindow()
    current = "RedButtonRules.appsThatWorkWithoutAWindowStay"
    RedButtonRules().appsThatWorkWithoutAWindowStay()
    current = "RedButtonRules.whatYouSayAboutOneAppWins"
    RedButtonRules().whatYouSayAboutOneAppWins()
    current = "TilingRules.evenTilesReadLikeTheLittleMaps"
    TilingRules().evenTilesReadLikeTheLittleMaps()
    current = "TilingRules.theOnesBesideAClosedPaneTakeItsRoom"
    TilingRules().theOnesBesideAClosedPaneTakeItsRoom()
    current = "TilingRules.resizingOnePaneMovesTheOnesInLine"
    TilingRules().resizingOnePaneMovesTheOnesInLine()
    current = "TilingRules.theOthersTakeWhatIsLeft"
    TilingRules().theOthersTakeWhatIsLeft()
    current = "TilingRules.aPlaceReadsBackTheSameWithAGap"
    TilingRules().aPlaceReadsBackTheSameWithAGap()
    current = "SplitRules.joiningDividesThePaneItIsPutBeside"
    SplitRules().joiningDividesThePaneItIsPutBeside()
    current = "SplitRules.aWindowIsInOneSplitAndASplitNeedsTwo"
    SplitRules().aWindowIsInOneSplitAndASplitNeedsTwo()
    current = "SplitRules.panesFindTheirWindowsAgain"
    SplitRules().panesFindTheirWindowsAgain()
    current = "SplitRules.aSplitIsACardOfItsPanes"
    SplitRules().aSplitIsACardOfItsPanes()
    current = "SplitRules.aPaneThatsAwayLendsItsTileAndGetsItBack"
    SplitRules().aPaneThatsAwayLendsItsTileAndGetsItBack()
    current = "SplitRules.oneMoreTakesEmptyRoomFirst"
    SplitRules().oneMoreTakesEmptyRoomFirst()
    current = "SplitRules.addingRespectsWhatsSnapped"
    SplitRules().addingRespectsWhatsSnapped()
    current = "SplitRules.theLinesBetweenPanes"
    SplitRules().theLinesBetweenPanes()
    current = "SplitRules.lettingGoOfAPane"
    SplitRules().lettingGoOfAPane()
    current = "SplitRules.aSplitWithNothingRunningIsOneRowToStartItBy"
    SplitRules().aSplitWithNothingRunningIsOneRowToStartItBy()
    current = "SplitRules.anOpenedLayoutIsItsSplit"
    SplitRules().anOpenedLayoutIsItsSplit()
    current = "SplitRules.theSwitcherStepsFromSplitToSplit"
    SplitRules().theSwitcherStepsFromSplitToSplit()
    current = "SplitRules.backTellsASplitFromOneOfItsWindows"
    SplitRules().backTellsASplitFromOneOfItsWindows()
    current = "SplitRules.splitsSurviveARoundTrip"
    try! SplitRules().splitsSurviveARoundTrip()
    current = "Searching.matchesRankPrefixWordInitialsThenInside"
    Searching().matchesRankPrefixWordInitialsThenInside()
    current = "Searching.appsComeFirstRunningOnesAheadThenWindowsByTitle"
    Searching().appsComeFirstRunningOnesAheadThenWindowsByTitle()
    current = "Searching.anAppIsListedOnce"
    Searching().anAppIsListedOnce()
    current = "WindowTitles.theAppsNameAndTerminalNoiseAreDropped"
    WindowTitles().theAppsNameAndTerminalNoiseAreDropped()
    current = "WindowTitles.sameTitlesAreNumberedOldestFirst"
    WindowTitles().sameTitlesAreNumberedOldestFirst()
    current = "Sizing.theMacOSDockIsSizedToHoldTheStrip"
    Sizing().theMacOSDockIsSizedToHoldTheStrip()
    current = "Launching.aStartedAppAnswersBeforeItIsRunning"
    Launching().aStartedAppAnswersBeforeItIsRunning()
    current = "HoldingStill.rowsKeepTheirPlacesWhileHeld"
    HoldingStill().rowsKeepTheirPlacesWhileHeld()
    current = "Switching.mostRecentlyUsedFirstWithWindowsUnder"
    Switching().mostRecentlyUsedFirstWithWindowsUnder()
    current = "GoingBack.backReturnsToTheWindowBeforeAndFlips"
    GoingBack().backReturnsToTheWindowBeforeAndFlips()
    current = "GoingBack.passingThroughDoesNotCount"
    GoingBack().passingThroughDoesNotCount()
    current = "GoingBack.closedWindowsDropOut"
    GoingBack().closedWindowsDropOut()
    current = "Arranging.fractionsRoundTrip"
    Arranging().fractionsRoundTrip()
    current = "Arranging.slotsTakeTheirTitleMatchThenWhatIsOut"
    Arranging().slotsTakeTheirTitleMatchThenWhatIsOut()
    current = "Arranging.aLayoutIsARowInYourListAndSurvivesTheFile"
    Arranging().aLayoutIsARowInYourListAndSurvivesTheFile()
    current = "Arranging.theBackRowIsAlwaysThereWhileBackIsOn"
    Arranging().theBackRowIsAlwaysThereWhileBackIsOn()
}
