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

    func aFolderIsAShelfOfWhatItCanStart() {
        var folder = Entry.folder("Chat", [.app(mail), .app(notes)])
        let state = SystemState(apps: [RunningApp(pid: 2, path: notes.path, name: "Notes")])
        let open = Compose.rows(entries: [folder], state: state)
        // Notes is running, so it's up with the running apps; the folder lists Mail.
        expect(Array(ids(open).prefix(4)) == ["app:\(notes.path)", "header:apps", "folder:\(folder.id)", "app:\(mail.path)"])
        expect(open[0].folder == nil && open[3].folder == folder.id)
        if case .folder(_, _, _, let count) = open[2].kind { expect(count == 1) } else { expect(false) }
        folder.isOpen = false
        // Closed, it's one row.
        let closed = Compose.rows(entries: [folder], state: state)
        expect(Array(ids(closed).prefix(4)) == ["app:\(notes.path)", "header:apps", "folder:\(folder.id)", "header:end"])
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
}

struct Sets {
    func appsBroughtOutTogetherComeBackTogether() {
        var t = Together()
        t.join("/A/Mail.app", with: "/A/Zen.app")
        expect(t.companions(of: "/A/Zen.app") == ["/A/Mail.app"])
        expect(t.companions(of: "/A/Mail.app") == ["/A/Zen.app"])
        t.join("/A/Notes.app", with: "/A/Mail.app")
        expect(Set(t.companions(of: "/A/Zen.app")) == ["/A/Mail.app", "/A/Notes.app"])
    }

    func anAppIsInOneSetAndASetNeedsTwo() {
        var t = Together([["/A/Zen.app", "/A/Mail.app"], ["/A/Notes.app", "/A/Music.app"]])
        t.join("/A/Mail.app", with: "/A/Notes.app")
        expect(t.companions(of: "/A/Zen.app").isEmpty) // left alone, its set is gone
        expect(Set(t.companions(of: "/A/Mail.app")) == ["/A/Notes.app", "/A/Music.app"])
        t.leave("/A/Mail.app")
        t.leave("/A/Music.app")
        expect(t.sets.isEmpty)
        t.join("/A/Zen.app", with: "/A/Zen.app")
        expect(t.sets.isEmpty)
        expect(Together([["/A/Zen.app"], []]).sets.isEmpty)
    }

    func anAppApartFromItsSetSaysWhoItComesWith() {
        let sets = [["/A/Zen.app", "/A/Mail.app"]]
        let rows = Compose.rows(entries: [Entry(app: AppRef(path: "/A/Zen.app"))], state: SystemState(),
                                options: ComposeOptions(sets: sets))
        let zen = rows.first { $0.id == "app:/A/Zen.app" }
        expect(zen?.detail == "+ Mail")
        expect(zen?.tie == nil)
        // Pinned apart, with something between them: each says so, neither is tied.
        let apart = Compose.rows(entries: [Entry(app: AppRef(path: "/A/Zen.app")), Entry(app: AppRef(path: "/A/Notes.app")),
                                           Entry(app: AppRef(path: "/A/Mail.app"))],
                                 state: SystemState(), options: ComposeOptions(sets: sets))
        expect(apart.filter { $0.tie != nil }.isEmpty)
        expect(apart.first { $0.id == "app:/A/Mail.app" }?.detail == "+ Zen")
        expect(apart.first { $0.id == "app:/A/Notes.app" }?.detail == nil)
    }

    func appsOfASetNextToEachOtherAreTied() {
        let zen = AppRef(path: "/A/Zen.app"), mail = AppRef(path: "/A/Mail.app"), notes = AppRef(path: "/A/Notes.app")
        let state = SystemState(apps: [RunningApp(pid: 1, path: zen.path, name: "Zen", windows: [
            WindowInfo(id: 10, pid: 1, title: "a", minimized: false), WindowInfo(id: 11, pid: 1, title: "b", minimized: false)])])
        let rows = Compose.rows(entries: [Entry(app: zen), Entry(app: mail), Entry(app: notes)],
                                state: SystemState(apps: state.apps + [RunningApp(pid: 2, path: mail.path, name: "Mail")]),
                                options: ComposeOptions(sets: [[zen.path, mail.path]]))
        // Zen, its two windows and Mail are one tie; the whole set is there, so nothing more is said.
        expect(rows.filter { $0.tie == 0 }.map(\.id) == ["app:/A/Zen.app", "win:10", "win:11", "app:/A/Mail.app"])
        expect(rows.allSatisfy { $0.detail == nil })
        // A set of three with one elsewhere: the two are tied and still say there's more.
        let three = Compose.rows(entries: [Entry(app: zen), Entry(app: mail)], state: SystemState(),
                                 options: ComposeOptions(sets: [[zen.path, mail.path, "/A/Far.app"]]))
        expect(three.first?.tie == 0 && three.first?.detail == "+2")
    }

    func openAppsOfASetAreListedTogether() {
        let apps = ["Zen", "Notes", "Mail"].enumerated().map { RunningApp(pid: Int32($0.offset + 1), path: "/A/\($0.element).app", name: $0.element) }
        let rows = Compose.rows(entries: [], state: SystemState(apps: apps), options: ComposeOptions(sets: [["/A/Zen.app", "/A/Mail.app"]]))
        let ids = rows.compactMap { row -> String? in if case .app = row.kind { return row.id } else { return nil } }
        expect(ids == ["app:/A/Zen.app", "app:/A/Mail.app", "app:/A/Notes.app"])
        expect(rows.filter { $0.tie == 0 }.count == 2)
    }

    func theSwitcherStepsFromSetToSet() {
        let apps = ["Zen", "Notes", "Mail"].enumerated().map { RunningApp(pid: Int32($0.offset + 1), path: "/A/\($0.element).app", name: $0.element) }
        let state = SystemState(apps: apps, frontPid: 1)
        let sets = [["/A/Zen.app", "/A/Mail.app"]]
        // Zen is in front, Notes was before it, Mail is out with Zen.
        let rows = Compose.switcher(state: state, recent: [1, 2, 3], sets: sets)
        expect(rows.map(\.title) == ["Zen", "Mail", "Notes"])
        expect(Compose.switchStart(rows) == 2)
        expect(Compose.switchStart(rows, backward: true) == 2)
        // Without sets it starts on the app before, as ever.
        let plain = Compose.switcher(state: state, recent: [1, 2, 3])
        expect(plain.map(\.title) == ["Zen", "Notes", "Mail"])
        expect(Compose.switchStart(plain) == 1)
        // When everything running is the one set, it steps inside it.
        let only = Compose.switcher(state: SystemState(apps: [apps[0], apps[2]], frontPid: 1), recent: [1, 3], sets: sets)
        expect(Compose.switchStart(only) == 1)
        expect(Compose.switchStart([]) == nil)
    }
}

struct MakingRoom {
    func theOtherWindowTakesWhatIsLeft() {
        expect(Arrange.rest(of: Arrange.left, others: 1) == [Arrange.right])
        expect(Arrange.rest(of: Arrange.rightThird, others: 1) == [Arrange.leftTwoThirds])
        expect(Arrange.rest(of: Arrange.top, others: 1) == [Arrange.bottom])
    }

    func twoShareItAndMoreAreLeftAlone() {
        expect(Arrange.rest(of: Arrange.left, others: 2) == [Arrange.topRight, Arrange.bottomRight])
        expect(Arrange.rest(of: Arrange.bottom, others: 2) == [Arrange.topLeft, Arrange.topRight])
        expect(Arrange.rest(of: Arrange.left, others: 3).isEmpty)
        expect(Arrange.rest(of: Arrange.left, others: 0).isEmpty)
    }

    func placesThatLeaveNoStripMoveNobody() {
        for box in [Arrange.full, Arrange.topLeft, Arrange.middleThird, Arrange.centre] {
            expect(Arrange.rest(of: box, others: 1).isEmpty)
        }
    }
}

struct SetsAndBack {
    func backSkipsTheAppsOutTogetherWithThisOne() {
        var t = Trail()
        let zen = Trail.Stop(pid: 1, window: 10), mail = Trail.Stop(pid: 2, window: 20), notes = Trail.Stop(pid: 3, window: 30)
        t.note(notes, at: 0); t.note(zen, at: 2); t.note(mail, at: 4)
        // Zen and Mail are out together: from Mail, Back is Notes, not Zen.
        expect(t.target == zen)
        expect(t.target(skipping: { $0.pid == 1 }) == notes)
        expect(t.back(at: 6, skipping: { $0.pid == 1 }) == notes)
        // And back again returns to the set, at the app you left it on.
        expect(t.back(at: 8) == mail)
    }

    func aLayoutIsInFrontWhileItsAppsAreWhatsOut() {
        let zenRef = AppRef(path: "/A/Zen.app"), mailRef = AppRef(path: "/A/Mail.app")
        let layout = SavedLayout(slots: [.init(app: zenRef, box: Arrange.left), .init(app: mailRef, box: Arrange.right)])
        let entries = [Entry.layout("Writing", layout)]
        func mark(_ state: SystemState, solo: Bool = true) -> Mark? {
            Compose.rows(entries: entries, state: state, options: ComposeOptions(solo: solo)).first { if case .layout = $0.kind { return true } else { return false } }?.mark
        }
        let w = { (id: UInt32, pid: Int32) in WindowInfo(id: id, pid: pid, title: "w", minimized: false) }
        let both = SystemState(apps: [RunningApp(pid: 1, path: "/A/Zen.app", name: "Zen", windows: [w(10, 1)]),
                                      RunningApp(pid: 2, path: "/A/Mail.app", name: "Mail", windows: [w(20, 2)])], frontPid: 1, frontWindow: 10)
        expect(mark(both) == .front)
        expect(mark(both, solo: false) == Mark.none)
        var oneHidden = both
        oneHidden.apps[1].hidden = true
        expect(mark(oneHidden) == Mark.none)
        var elsewhere = both
        elsewhere.frontPid = 9
        expect(mark(elsewhere) == Mark.none)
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
        expect(Titles.clean("osama — zsh — 101×30", appName: "Terminal", user: "osama") == "zsh")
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
    current = "Rows.aFolderIsAShelfOfWhatItCanStart"
    Rows().aFolderIsAShelfOfWhatItCanStart()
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
    current = "Sets.appsBroughtOutTogetherComeBackTogether"
    Sets().appsBroughtOutTogetherComeBackTogether()
    current = "Sets.anAppIsInOneSetAndASetNeedsTwo"
    Sets().anAppIsInOneSetAndASetNeedsTwo()
    current = "Sets.anAppApartFromItsSetSaysWhoItComesWith"
    Sets().anAppApartFromItsSetSaysWhoItComesWith()
    current = "Sets.appsOfASetNextToEachOtherAreTied"
    Sets().appsOfASetNextToEachOtherAreTied()
    current = "Sets.openAppsOfASetAreListedTogether"
    Sets().openAppsOfASetAreListedTogether()
    current = "Sets.theSwitcherStepsFromSetToSet"
    Sets().theSwitcherStepsFromSetToSet()
    current = "MakingRoom.theOtherWindowTakesWhatIsLeft"
    MakingRoom().theOtherWindowTakesWhatIsLeft()
    current = "MakingRoom.twoShareItAndMoreAreLeftAlone"
    MakingRoom().twoShareItAndMoreAreLeftAlone()
    current = "MakingRoom.placesThatLeaveNoStripMoveNobody"
    MakingRoom().placesThatLeaveNoStripMoveNobody()
    current = "SetsAndBack.backSkipsTheAppsOutTogetherWithThisOne"
    SetsAndBack().backSkipsTheAppsOutTogetherWithThisOne()
    current = "SetsAndBack.aLayoutIsInFrontWhileItsAppsAreWhatsOut"
    SetsAndBack().aLayoutIsInFrontWhileItsAppsAreWhatsOut()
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
