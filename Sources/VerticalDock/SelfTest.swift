import ApplicationServices
import CoreGraphics
import Foundation

/// Checks for the dock's rules, run with `scripts/test.sh` (the app started
/// with `--self-test`). XCTest and Swift Testing need Xcode, and this project
/// builds with the command line tools alone, so the checks live in the app and
/// run without opening any window. They only touch values in memory: never
/// your dock file, the macOS Dock, or any app.
enum SelfTest {
    static func run() -> Int32 {
        var c = Checker()
        dropRules(&c)
        removeRules(&c)
        spotRules(&c)
        letterKeys(&c)
        folders(&c)
        tiles(&c)
        solo(&c)
        search(&c)
        switcher(&c)
        switchBack(&c)
        spaces(&c)
        windowTitles(&c)
        snapGroups(&c)
        layouts(&c)
        ownership(&c)
        rowHold(&c)
        trail(&c)
        laterShelf(&c)
        groupPlacement(&c)
        ownSpots(&c)
        makeSpace(&c)
        visiting(&c)
        dockRestoreScript(&c)
        savedFiles(&c)

        if c.failures.isEmpty {
            print("All \(c.passed) checks passed.")
            return 0
        }
        print("\(c.failures.count) of \(c.passed + c.failures.count) checks failed:")
        c.failures.forEach { print("  ✗ \($0)") }
        return 1
    }

    // MARK: docs/BEHAVIOUR.md rule 18

    // MARK: docs/BEHAVIOUR.md rule 24

    private static func makeSpace(_ c: inout Checker) {
        let box = CGRect(x: 100, y: 30, width: 1000, height: 800)
        let three = MakeSpace.cells(3, in: box)
        c.equal(three.map(\.width).reduce(0, +), 1000, "24: three columns fill the box exactly")
        c.equal(three.map(\.minX), [100, 433, 767], "24: three equal columns")
        let four = MakeSpace.cells(4, in: box)
        c.equal(four.map(\.height), [400, 400, 400, 400], "24: four windows are two rows of two")
        let five = MakeSpace.cells(5, in: box)
        c.equal(five.count, 5, "24: five windows get five cells")
        c.equal(five.last?.maxX, 1100, "24: the last cell takes what's left")
        let halves = [CGRect(x: 100, y: 30, width: 500, height: 800), CGRect(x: 600, y: 30, width: 500, height: 800)]
        let plan = MakeSpace.plan(existing: halves, in: box)
        c.equal(plan.existing.map(\.minX), [100, 433], "24: the windows already there keep their order and share the room")
        c.equal(plan.newcomer.minX, 767, "24: the newcomer takes the last column")
        let after = MakeSpace.plan(existing: halves, in: box, after: 0)
        c.equal(after.newcomer.minX, 433, "24: next to a chosen window, it goes beside it")
        c.equal(after.existing.map(\.minX), [100, 767], "24: and the others move over")
        let area = CGRect(x: 66, y: 30, width: 2494, height: 1410)
        c.equal(MakeSpace.box(of: [CGRect(x: 66, y: 30, width: 400, height: 300)], area: area), area,
                "24: a small arrangement spreads over the whole area")
        c.equal(MakeSpace.box(of: halves, area: CGRect(x: 100, y: 30, width: 1000, height: 800)), box,
                "24: one that fills most of it keeps its own place")
    }

    private static func ownSpots(_ c: inout Checker) {
        let home = CGRect(x: 300, y: 200, width: 800, height: 600)
        let left = CGRect(x: 66, y: 30, width: 687, height: 870)
        var spots = OwnSpots.learn([:], current: [1: home, 2: left], arranged: [2], settling: [], holding: false)
        c.equal(spots, [1: home], "18a: a loose window's spot is learned; an arranged one's isn't")
        spots = OwnSpots.learn(spots, current: [1: left], arranged: [], settling: [1], holding: false)
        c.equal(spots[1], home, "18a: not while it's still moving")
        spots = OwnSpots.learn(spots, current: [1: left], arranged: [], settling: [], holding: true)
        c.equal(spots[1], home, "18a: not just after the dock placed it")
        // A window snapped alone, then grouped: its spot is where it floated.
        let floating = CGRect(x: 300, y: 200, width: 900, height: 700)
        var history: [CGWindowID: [CGRect]] = [:]
        let before: [CGWindowID: CGRect] = [1: floating]
        let snapped: [CGWindowID: CGRect] = [1: left]
        OwnSpots.remember(replaced: before, by: snapped, in: &history)
        let fixed = OwnSpots.uncontaminate(entering: [1], spots: snapped, current: [1: left], history: &history)
        c.equal(fixed[1], floating, "18a: a window snapped before its group formed keeps where it floated as its spot")
        let kept = OwnSpots.uncontaminate(entering: [1], spots: [1: floating], current: [1: left], history: &history)
        c.equal(kept[1], floating, "18a: a spot that isn't the snap is left alone")
        let moved = OwnSpots.edited(visiting: [1: home], current: [1: floating], settling: [], arrivedBy: { _ in false }, places: { _ in [left] })
        c.equal(moved, [1: floating], "3e: a visiting window moved on its own keeps its new place")
        c.expect(OwnSpots.edited(visiting: [1: home], current: [1: floating], settling: [1], arrivedBy: { _ in false }, places: { _ in [] }).isEmpty,
                 "3e: not while it's still moving")
        c.expect(OwnSpots.edited(visiting: [1: home], current: [1: left], settling: [], arrivedBy: { _ in false }, places: { _ in [left] }).isEmpty,
                 "3e: back in its arrangement's place isn't an edit")
        let back = OwnSpots.returning([1, 2, 3], spots: [1: home, 2: home], current: [1: left, 2: left], stillArranged: [2])
        c.equal(back.map(\.window), [1], "18b: closing sends it home; not one still in another arrangement, nor one with no spot")
        c.expect(OwnSpots.returning([1], spots: [1: home], current: [1: home], stillArranged: []).isEmpty,
                 "18b: already home: nothing moves")

        // 18d: recognised again.
        let mail = Fingerprint(app: "mail", title: "Inbox"), notes = Fingerprint(app: "notes", title: "Ideas")
        c.equal(MemoryMatch.same(saved: [1: mail, 2: notes, 3: mail], appNow: [1: "mail", 2: "zen"]), [1],
                "18d: same id and app is the same window; a reused id of another app isn't")
        let now = Date()
        let dormant = [DormantSpot(print: notes, frame: home, seen: now), DormantSpot(print: mail, frame: left, seen: now)]
        c.equal(MemoryMatch.adopt(mail, from: dormant), 1, "18d: a window like a gone one gets its spot")
        c.equal(MemoryMatch.adopt(Fingerprint(app: "mail", title: "Sent"), from: dormant), nil, "18d: only by app and title")
        let old = DormantSpot(print: mail, frame: left, seen: now.addingTimeInterval(-8 * 24 * 3600))
        c.equal(MemoryMatch.prune([old] + dormant, now: now), dormant, "18e: forgotten after a week")
    }

    // MARK: docs/BEHAVIOUR.md rule 2b', 3e (visiting)

    private static func visiting(_ c: inout Checker) {
        let now = Date()
        let left = CGRect(x: 66, y: 30, width: 687, height: 870)
        let right = CGRect(x: 753, y: 30, width: 687, height: 870)
        let ownSpot = CGRect(x: 300, y: 200, width: 600, height: 500)
        let dragged = CGRect(x: 900, y: 500, width: 600, height: 500)
        var i = Ownership.Input()
        i.appWindows = ["a": [1], "b": [2]]
        i.appOf = [1: "a", 2: "b"]
        i.exists = [1, 2]
        i.here = [1, 2]
        i.now = now
        i.kept = [Ownership.Kept(id: "g", windows: [1, 2], frames: [1: left, 2: right], straySince: now.addingTimeInterval(-5))]
        i.current = [1: ownSpot, 2: right]
        i.visiting = [1: ownSpot]
        var out = Ownership.compose(i)
        c.equal(out.kept.map(\.id), ["g"], "3e: a window shown on its own by the dock keeps its group")
        c.equal(out.visiting, [1: ownSpot], "3e: still visiting where the dock put it")
        i.current[1] = dragged
        out = Ownership.compose(i)
        c.equal(out.visiting, [:], "3e: dragged elsewhere, it isn't visiting")
        c.equal(out.kept.map(\.id), [], "3f: and, loose for long enough, its group ends")
    }

    // MARK: docs/BEHAVIOUR.md rule 15

    private static func laterShelf(_ c: inout Checker) {
        let now = Date()
        var i = Ownership.Input()
        i.appWindows = ["mail": [1, 2]]
        i.appOf = [1: "mail", 2: "mail"]
        i.exists = [1, 2]
        i.here = [1, 2]
        i.away = [1]
        i.now = now
        i.later = [1: now.addingTimeInterval(-60)]
        var out = Ownership.compose(i)
        c.equal(out.later, [1], "15a: a window put away for later is on the shelf")
        c.expect(out.owned.contains(1), "15a: and leaves its app row")
        c.expect(!out.hiddenApps.contains("mail"), "1b: the app row stays for its other window")
        i.later[2] = now
        out = Ownership.compose(i)
        c.equal(out.later, [1, 2], "15a: newest last; just put there, still on its way away")
        c.expect(out.hiddenApps.contains("mail"), "1b: every window on the shelf: the app row steps aside")
        i.later[2] = now.addingTimeInterval(-10)
        out = Ownership.compose(i)
        c.equal(out.later, [1], "15c: came back some other way: leaves the shelf")
        i.exists = [2]
        out = Ownership.compose(i)
        c.equal(out.later, [], "15c: closed: leaves the shelf")
    }

    // MARK: docs/BEHAVIOUR.md rule 10

    private static func trail(_ c: inout Checker) {
        let t0 = Date()
        func at(_ s: TimeInterval) -> Date { t0.addingTimeInterval(s) }
        var t = Trail()
        t.note(front: 1, at: at(0)); t.note(front: 1, at: at(1.2))
        t.note(front: 2, at: at(2)); t.note(front: 2, at: at(3.5))
        c.equal(t.windows, [2, 1], "10a: windows in front a second join the trail")
        // Passing through 3 on the way to 4.
        t.note(front: 3, at: at(4)); t.note(front: 4, at: at(4.3)); t.note(front: 4, at: at(5.5))
        c.equal(t.windows, [4, 2, 1], "10a: a window passed through doesn't count")
        c.equal(t.back { _ in true }, 2, "10b: Back goes to the one before")
        t.went(to: 2, at: at(6))
        c.equal(t.back { _ in true }, 4, "10b: pressing again flips back")
        c.equal(t.back { $0 != 4 }, 1, "10c: a closed window is skipped")
        t.keep { $0 != 4 }
        c.equal(t.windows, [2, 1], "10c: closed windows leave the trail")
    }

    // MARK: docs/BEHAVIOUR.md rule 7

    private static func rowHold(_ c: inout Checker) {
        let el = AXUIElementCreateApplication(0)
        func w(_ id: CGWindowID, minimized: Bool = false) -> WindowItem {
            WindowItem(id: id, title: "w\(id)", minimized: minimized, pid: 0, element: el)
        }
        let before = ["mail": [w(1), w(2)]]
        let opened = ["mail": [w(1), w(2), w(3)]]
        let minimized = ["mail": [w(1), w(2, minimized: true)]]
        // 7a: a window opening elsewhere changes the rows, so it waits.
        c.expect(RowHold.holds(pointerInside: true, sinceInput: 30), "7a: pointer on the dock holds rows")
        c.expect(RowHold.shape(before) != RowHold.shape(opened), "7a: a new window is a new row")
        c.expect(RowHold.shape(["a": w(1)]) != RowHold.shape(["a": w(1), "b": w(2)]), "7a: a new sole window is a new row")
        // 7b: a window minimized elsewhere only changes its mark.
        c.expect(RowHold.shape(before) == RowHold.shape(minimized), "7b: minimizing keeps the rows")
        c.expect(before != minimized, "7b: but the mark changes")
        // 7c: right after a click in the dock, changes land at once.
        c.expect(!RowHold.holds(pointerInside: true, sinceInput: 1), "7c: just clicked: changes land")
        c.expect(!RowHold.holds(pointerInside: false, sinceInput: 30), "7a: pointer away: changes land")
        let a = AppRef(path: "/Applications/A.app", name: "A"), b = AppRef(path: "/Applications/B.app", name: "B")
        c.expect(RowHold.shape([a]) != RowHold.shape([a, b]), "7a: an app starting adds an Open row")

        // Rule 13: windows found by title.
        let titles: [(id: CGWindowID, title: String)] = [(1, "Budget 2027.xlsx"), (2, "My budget notes"), (3, "Inbox"), (4, "Rebudgeting")]
        c.equal(WindowSearch.rank(query: "budget", titles: titles), [1, 2, 4], "13a: word starts first, then anywhere")
        c.equal(WindowSearch.rank(query: "b", titles: titles), [], "13a: one letter finds no windows (too many)")
        c.equal(WindowSearch.rank(query: "zzz", titles: titles), [], "13a: no match, no windows")

        // Rule 9: one mark per row.
        c.equal(RowMark.app(running: false, front: false, everyWindowAway: false), .notRunning, "9a: not running")
        c.equal(RowMark.app(running: true, front: true, everyWindowAway: false), .front, "9a: in front")
        c.equal(RowMark.app(running: true, front: true, everyWindowAway: true), .away, "9a: every window put away wins")
        c.equal(RowMark.app(running: true, front: false, everyWindowAway: false), .running, "9a: running")
        c.equal(RowMark.window(minimized: false, hidden: true, front: true), .away, "9b: hidden app: put away")
        c.equal(RowMark.window(minimized: true, hidden: false, front: true), .away, "9b: minimized is never in front")
        c.equal(RowMark.window(minimized: false, hidden: false, front: true), .front, "9b: the window in front has the dot")
    }

    // MARK: docs/BEHAVIOUR.md rules 1 and 4

    private static func ownership(_ c: inout Checker) {
        // Windows: 1 and 4 are Zen's, 2 Obsidian's, 3 Mail's. "Work" (L) is
        // Zen | Obsidian; Mail gets snapped over Obsidian's half.
        let zen = "zen", notes = "notes", mail = "mail"
        let L = UUID(), M = UUID()
        let now = Date()
        let old = now.addingTimeInterval(-60)
        let leftHalf = CGRect(x: 66, y: 30, width: 687, height: 870)
        let rightHalf = CGRect(x: 753, y: 30, width: 687, height: 870)
        let elsewhere = CGRect(x: 300, y: 200, width: 600, height: 500)
        func input(_ change: (inout Ownership.Input) -> Void) -> Ownership.Input {
            var i = Ownership.Input()
            i.layouts = [L, M]
            i.appWindows = [zen: [1, 4], notes: [2], mail: [3]]
            i.appOf = [1: zen, 4: zen, 2: notes, 3: mail]
            i.exists = [1, 2, 3, 4]
            i.here = [1, 2, 3, 4]
            i.current = [1: leftHalf, 2: rightHalf, 3: rightHalf, 4: elsewhere]
            i.now = now
            change(&i)
            return i
        }
        func snapped(_ ids: [CGWindowID], _ frames: [CGRect]) -> Ownership.Group {
            Ownership.Group(id: ids.map(String.init).joined(separator: "-"), windows: ids,
                            frames: Dictionary(uniqueKeysWithValues: zip(ids, frames)))
        }
        let zenMail = snapped([1, 3], [leftHalf, rightHalf])
        let zenNotes = snapped([1, 2], [leftHalf, rightHalf])
        let keptZenMail = Ownership.Kept(id: "1-3", windows: [1, 3], frames: [1: leftHalf, 3: rightHalf])
        let work = [L: Ownership.OpenLayout(id: L, slots: [0: 1, 1: 2], frames: [1: leftHalf, 2: rightHalf], since: old)]

        // Rule 1
        var o = Ownership.compose(input { $0.snapped = [zenMail] })
        c.equal(o.looseGroups, ["1-3"], "1: windows snapped together are a group card")
        c.expect(!o.hiddenApps.contains(zen), "1b: an app with a window outside every arrangement keeps its row")
        c.expect(o.hiddenApps.contains(mail), "1b: an app whose only window is in an arrangement steps aside")
        o = Ownership.compose(input { _ in })
        c.equal(o.hiddenApps, [], "1c: with no arrangements, every app is in its row")

        // 4h: a window snapped into an open layout.
        let topRight = CGRect(x: 753, y: 30, width: 687, height: 435)
        let bottomRight = CGRect(x: 753, y: 465, width: 687, height: 435)
        let reshaped = snapped([1, 2, 3], [leftHalf, topRight, bottomRight])
        o = Ownership.compose(input { $0.open = work; $0.snapped = [reshaped]
            $0.current = [1: leftHalf, 2: topRight, 3: bottomRight, 4: elsewhere] })
        c.equal(o.offers[L], [3], "4h: a window snapped in as the layout's windows give way is offered to the layout")
        c.equal(o.cards[L], [1, 2], "4h: …and isn't in it until you say so")
        o = Ownership.compose(input { $0.open = work; $0.snapped = [reshaped]; $0.declined = [L: [3]]
            $0.current = [1: leftHalf, 2: topRight, 3: bottomRight, 4: elsewhere] })
        c.equal(o.offers[L], nil, "4h: one turned down isn't offered again")
        let beside = snapped([1, 2, 3], [leftHalf, rightHalf, CGRect(x: 1440, y: 30, width: 400, height: 870)])
        o = Ownership.compose(input { $0.open = work; $0.snapped = [beside]
            $0.current = [1: leftHalf, 2: rightHalf, 3: beside.frames[3]!, 4: elsewhere] })
        c.equal(o.offers[L], nil, "4h: one that only sits beside the layout, its windows unmoved, isn't offered")
        c.equal(o.looseGroups, ["1-2-3"], "4h: …a group beside the layout")

        // Rule 4: opening
        o = Ownership.compose(input { $0.snapped = [zenNotes]; $0.arranged = [L: [0: 1, 1: 2]] })
        c.equal(o.cards[L], [1, 2], "4b: windows arranged as a layout open it")
        c.equal(o.looseGroups, [], "1d: …and the group that's only its windows is the layout, shown once")

        // The hybrid: Work open, Mail snapped over Obsidian's half.
        o = Ownership.compose(input { $0.open = work; $0.snapped = [zenMail] })
        c.equal(o.cards[L], [1, 2], "1: a layout stays open when one of its windows is snapped with another app")
        c.equal(o.looseGroups, ["1-3"], "1: …and that group is a card too, sharing Zen")
        c.expect(o.hiddenApps.isSuperset(of: [mail, notes]), "1b: …every window is in an arrangement")
        c.equal(o.open[L]?.frames, [1: leftHalf, 2: rightHalf], "4d: …and Work still remembers its own arrangement")

        // Switching back to Work: Obsidian in front again, Mail covered where the group had it.
        o = Ownership.compose(input { $0.open = work; $0.kept = [keptZenMail]; $0.snapped = [zenNotes] })
        c.equal(o.cards[L], [1, 2], "2b: after switching back to Work, Work is open")
        c.equal(o.looseGroups, ["1-3"], "3e: …and the Zen | Mail group stays, Mail covered where the group had it")

        // Taking things apart.
        o = Ownership.compose(input { $0.open = work; $0.kept = [keptZenMail]; $0.snapped = [zenNotes]; $0.current[3] = elsewhere })
        c.equal(o.looseGroups, ["1-3"], "3f: a window just moved loose doesn't end its group at once (a tool moves one window, then the other)")
        let movedOff = o
        o = Ownership.compose(input {
            $0.open = movedOff.open; $0.kept = movedOff.kept; $0.snapped = [zenNotes]; $0.current[3] = elsewhere
            $0.now = now.addingTimeInterval(2)
        })
        c.equal(o.looseGroups, [], "3f: Mail left somewhere loose ends its group")
        c.expect(o.cards[L] != nil, "3f: …but not Work, whose windows are still in place")
        o = Ownership.compose(input {
            $0.open = movedOff.open; $0.kept = movedOff.kept; $0.snapped = [zenNotes]; $0.current[3] = elsewhere
            $0.now = now.addingTimeInterval(2); $0.settling = [3]
        })
        c.equal(o.looseGroups, ["1-3"], "3f: a window that just moved is still settling: what's snapped may not have caught up")
        c.equal(o.kept.first?.straySince, nil, "3f: …and the loose clock starts again once it has")
        // Your TickTick story: Work is Claude | ChatGPT | Obsidian; Obsidian is
        // dragged next to TickTick (5) and snapped there.
        let W = UUID()
        let workThree = [W: Ownership.OpenLayout(id: W, slots: [0: 1, 1: 4, 2: 2], frames: [1: leftHalf, 4: leftHalf, 2: rightHalf], since: old)]
        let tick = CGRect(x: 66, y: 500, width: 600, height: 400)
        let obsidianNext = CGRect(x: 666, y: 500, width: 600, height: 400)
        o = Ownership.compose(input {
            $0.layouts = [W]; $0.open = workThree; $0.exists = [1, 2, 3, 4, 5]; $0.here = [1, 2, 3, 4, 5]
            $0.appOf[5] = "ticktick"; $0.appWindows["ticktick"] = [5]
            $0.away = [1, 4]                       // the rest of the layout minimized
            $0.current[2] = obsidianNext; $0.current[5] = tick
            $0.settling = [2]                      // just let go, not snapped yet
        })
        c.expect(o.open[W] != nil, "TickTick: Obsidian just let go next to TickTick: the layout stays open")
        let afterSnap = o
        o = Ownership.compose(input {
            $0.layouts = [W]; $0.open = afterSnap.open; $0.kept = afterSnap.kept; $0.exists = [1, 2, 3, 4, 5]; $0.here = [1, 2, 3, 4, 5]
            $0.appOf[5] = "ticktick"; $0.appWindows["ticktick"] = [5]
            $0.away = [1, 4]
            $0.current[2] = obsidianNext; $0.current[5] = tick
            $0.snapped = [snapped([5, 2], [tick, obsidianNext])]
            $0.now = now.addingTimeInterval(5)
        })
        c.equal(o.cards[W], [1, 4, 2], "TickTick: once snapped, the layout is still open, Obsidian still in its card")
        c.equal(o.looseGroups, ["5-2"], "TickTick: …and TickTick | Obsidian is a group of its own")
        c.expect(o.hiddenApps.contains("ticktick"), "TickTick: …and TickTick steps out of its row (pinned, folder or Open)")
        o = Ownership.compose(input { $0.kept = [keptZenMail]; $0.current[3] = elsewhere; $0.mouseDown = true })
        c.equal(o.looseGroups, ["1-3"], "3c: nothing ends while a window is being dragged")
        o = Ownership.compose(input { $0.kept = [keptZenMail]; $0.current[3] = elsewhere; $0.holdUntil = now.addingTimeInterval(1) })
        c.equal(o.looseGroups, ["1-3"], "4g: nothing ends just after an arrangement is brought back")
        o = Ownership.compose(input { $0.kept = [keptZenMail]; $0.current[3] = elsewhere; $0.away = [3] })
        c.equal(o.looseGroups, ["1-3"], "3e: a minimized window keeps its group")
        o = Ownership.compose(input { $0.kept = [keptZenMail]; $0.exists = [1, 2, 4] })
        c.equal(o.looseGroups, [], "3f: a group ends when one of its windows closes")
        var strayWork = work
        strayWork[L]!.straySince = now.addingTimeInterval(-2)
        o = Ownership.compose(input { $0.open = strayWork; $0.current[2] = elsewhere })
        c.equal(o.open[L], nil, "4e: a layout window left somewhere loose closes the layout")
        o = Ownership.compose(input { $0.open = strayWork })
        c.equal(o.open[L]?.straySince, nil, "4e: …unless it's back in place in time")
        o = Ownership.compose(input { $0.open = strayWork; $0.current[2] = elsewhere; $0.snapped = [snapped([2, 4], [elsewhere, leftHalf])] })
        c.expect(o.open[L] != nil, "4e: …but not if it was snapped into something else")
        o = Ownership.compose(input { $0.open = work; $0.exists = [1, 3, 4] })
        c.equal(o.cards[L], [1], "4e: a closed layout window just leaves its card")
        o = Ownership.compose(input { $0.open = work; $0.exists = [3, 4] })
        c.equal(o.open[L], nil, "4e: all its windows closed: it closes")

        // Remembering.
        let wider = snapped([1, 3], [CGRect(x: 66, y: 30, width: 900, height: 870), CGRect(x: 966, y: 30, width: 474, height: 870)])
        o = Ownership.compose(input { $0.kept = [keptZenMail]; $0.snapped = [wider]; $0.current = [1: wider.frames[1]!, 3: wider.frames[3]!] })
        c.equal(o.kept.first?.frames, wider.frames, "3d: a group follows a resize at its seam")
        let three = snapped([1, 3, 4], [leftHalf, rightHalf, CGRect(x: 1440, y: 30, width: 400, height: 870)])
        o = Ownership.compose(input { $0.kept = [keptZenMail]; $0.snapped = [three] })
        c.equal(o.kept.map(\.id), ["1-3"], "3d: a third window snapping on makes the group bigger, not another one")
        c.equal(o.kept.first?.windows, [1, 3, 4], "3d: …holding all three")
        let keptThree = Ownership.Kept(id: "4-1-3", windows: [4, 1, 3], frames: [4: elsewhere, 1: leftHalf, 3: rightHalf])
        o = Ownership.compose(input { $0.kept = [keptThree]; $0.snapped = [zenMail] })
        c.equal(o.kept.map(\.id), ["4-1-3"], "3d: two windows of a group still snapped, the third covered in place: one group, not a second")
        let stale = snapped([1, 3], [leftHalf.union(CGRect(x: 66, y: 30, width: 1100, height: 870)), wider.frames[3]!])
        o = Ownership.compose(input { $0.kept = [Ownership.Kept(id: "1-3", windows: [1, 3], frames: wider.frames)]; $0.snapped = [stale] })
        c.equal(o.kept.first?.frames, wider.frames, "3d: a group doesn't learn frames where its windows aren't snapped (switching to another arrangement)")
        o = Ownership.compose(input {
            $0.kept = [Ownership.Kept(id: "1-3", windows: [1, 3], frames: wider.frames)]
            $0.snapped = [zenMail]; $0.holdUntil = now.addingTimeInterval(1)
        })
        c.equal(o.kept.first?.frames, wider.frames, "4g: nothing is learned just after switching")
        let movedWork = snapped([1, 2], [wider.frames[1]!, wider.frames[3]!])
        o = Ownership.compose(input { $0.open = work; $0.snapped = [movedWork]; $0.current = [1: wider.frames[1]!, 2: wider.frames[3]!] })
        c.equal(o.open[L]?.frames, movedWork.frames, "4d: an open layout follows a resize at its seam")

        // Elsewhere, by hand, gone.
        o = Ownership.compose(input { $0.open = work; $0.here = [3, 4] })
        c.equal(o.cards[L], nil, "4f: on another desktop it has no card here")
        c.expect(o.open[L] != nil, "4f: …but stays open")
        o = Ownership.compose(input { $0.snapped = [zenNotes]; $0.arranged = [L: [0: 1, 1: 2]]; $0.closedByHand = [L] })
        c.equal(o.cards[L], nil, "4f: closed by hand while still arranged, it stays closed")
        c.equal(o.looseGroups, ["1-2"], "4f: …and its windows show as a plain group")
        o = Ownership.compose(input { $0.closedByHand = [L] })
        c.equal(o.closedByHand, [], "4f: once its windows are apart, it can open again")
        o = Ownership.compose(input {
            $0.open = [L: work[L]!, M: Ownership.OpenLayout(id: M, slots: [0: 1, 1: 3], since: old)]
            $0.snapped = [zenNotes]
        })
        c.expect(Set(o.cards[L] ?? []).isDisjoint(with: o.cards[M] ?? []), "1: a window is in one layout's card only, even if two want it")
        o = Ownership.compose(input { $0.layouts = [M]; $0.open = work })
        c.equal(o.open[L], nil, "a removed layout is no longer open")
    }

    // MARK: docs/BEHAVIOUR.md rule 23

    private static func groupPlacement(_ c: inout Checker) {
        let a = pin("Finder"), b = pin("Firefox"), d = pin("Mail")
        let entries = [a, b, d]
        func shown(_ p: GroupPlacement, _ groups: [String]) -> [String] {
            p.items(entries: entries, groups: groups).map {
                switch $0 {
                case .entry(let id): return entries.first { $0.id == id }!.title
                case .group(let k): return "[\(k)]"
                }
            }
        }
        var p = GroupPlacement()
        c.equal(shown(p, ["g1"]), ["[g1]", "Finder", "Firefox", "Mail"], "23a: a new group sits at the top")
        p.move("g1", to: .after(b.id), entries: entries, groups: ["g1"])
        c.equal(shown(p, ["g1"]), ["Finder", "Firefox", "[g1]", "Mail"], "23a: dragged under an app, it stays there")
        p.move("g1", to: .before(a.id), entries: entries, groups: ["g1"])
        c.equal(shown(p, ["g1"]), ["[g1]", "Finder", "Firefox", "Mail"], "23a: dragged above the first app, it's at the top")
        p.move("g1", to: .end, entries: entries, groups: ["g1"])
        c.equal(shown(p, ["g1"]), ["Finder", "Firefox", "Mail", "[g1]"], "23a: dragged to the end, it's last")

        p.move("g2", to: .after(b.id), entries: entries, groups: ["g1", "g2"])
        c.equal(shown(p, ["g1", "g2"]), ["Finder", "Firefox", "[g2]", "Mail", "[g1]"], "23a: two groups go where each was put")
        p.move("g1", to: .before(GroupPlacement.id("g2")), entries: entries, groups: ["g1", "g2"])
        c.equal(shown(p, ["g1", "g2"]), ["Finder", "Firefox", "[g1]", "[g2]", "Mail"], "23a: a group dropped above another goes above it")
        c.equal(shown(p, ["g2"]), ["Finder", "Firefox", "[g2]", "Mail"], "23a: a group that's gone leaves no gap")

        // An app dropped beside a group.
        let under = p.resolve(.after(GroupPlacement.id("g2")), entries: entries, groups: ["g1", "g2"])
        c.equal(under.spot, .after(b.id), "23b: an app dropped under a group lands under the groups of its place")
        c.equal(under.follow, [], "23b: …and no group moves")
        let over = p.resolve(.before(GroupPlacement.id("g2")), entries: entries, groups: ["g1", "g2"])
        c.equal(over.spot, .after(b.id), "23b: an app dropped over a group lands in the same place…")
        c.equal(over.follow, ["g2"], "23b: …and the group goes under it")
        let x = pin("Xcode")
        var moved = p
        moved.place(over.follow, under: x.id)
        c.equal(moved.items(entries: [a, b, x, d], groups: ["g1", "g2"]).count, 6, "23b: the group follows the app")
        let top = GroupPlacement().resolve(.before(GroupPlacement.id("g")), entries: entries, groups: ["g"])
        c.equal(top.spot, .before(a.id), "23b: over a group at the top, the app is first")

        // The entry a group sits under leaves.
        var left = GroupPlacement()
        left.move("g1", to: .after(b.id), entries: entries, groups: ["g1"])
        left.detach(b.id, entries: entries)
        c.equal(left.items(entries: [a, d], groups: ["g1"]).count, 3, "23c: a group stays put when the entry above it is moved away")
        let order = left.items(entries: [a, d], groups: ["g1"])
        c.equal(order[1], .group("g1"), "23c: …right under what was above that entry")
    }

    // MARK: Helpers

    private static func app(_ name: String) -> AppRef { AppRef(path: "/Applications/\(name).app", name: name) }
    private static func pin(_ name: String) -> DockEntry { .forApp(app(name)) }

    /// The dock as text, for readable comparisons: "Dev[Xcode, Tower]", "—" for a divider.
    private static func names(_ e: [DockEntry]) -> [String] {
        e.map { x in
            if x.isDivider { return x.folderName.map { "— \($0)" } ?? "—" }
            if x.isFolder { return "\(x.title)[\(x.children.map(\.title).joined(separator: ", "))]" }
            return x.title
        }
    }

    // MARK: Drops

    private static func dropRules(_ c: inout Checker) {
        let a = pin("Finder"), b = pin("Firefox"), d = pin("Mail")

        var e = [a, b, d]
        DockLayout.drop(.entry(a.id), at: .after(b.id), in: &e)
        c.equal(names(e), ["Firefox", "Finder", "Mail"], "drag down onto the lower half of a row lands after it")

        e = [a, b, d]
        DockLayout.drop(.entry(d.id), at: .before(a.id), in: &e)
        c.equal(names(e), ["Mail", "Finder", "Firefox"], "drag up onto the upper half of a row lands before it")

        e = [a, b, d]
        c.expect(!DockLayout.drop(.entry(a.id), at: .before(a.id), in: &e), "dropping an entry on itself changes nothing")
        c.equal(names(e), ["Finder", "Firefox", "Mail"], "…and leaves the order as it was")

        var folder = DockEntry.newFolder("Dev", [pin("Xcode")])
        folder.isOpen = false
        e = [a, folder]
        DockLayout.drop(.entry(a.id), at: .into(folder.id), in: &e)
        c.equal(names(e), ["Dev[Xcode, Finder]"], "dropping an app into a folder adds it at the end")
        c.expect(e.first?.isOpen == true, "…and opens the folder so you see where it went")

        let other = DockEntry.newFolder("Chat", [pin("Slack")])
        e = [folder, other]
        DockLayout.drop(.entry(other.id), at: .into(folder.id), in: &e)
        c.equal(names(e), ["Chat[Slack]", "Dev[Xcode]"], "a folder dropped into a folder goes before it instead of nesting")

        let child = folder.children[0]
        let divider = DockEntry.newDivider()
        e = [a, folder, divider]
        DockLayout.drop(.entry(divider.id), at: .before(child.id), in: &e)
        c.equal(names(e), ["Finder", "—", "Dev[Xcode]"], "a divider dropped on a folder's app goes before the folder")

        e = [a, folder]
        DockLayout.drop(.entry(a.id), at: .after(child.id), in: &e)
        c.equal(names(e), ["Dev[Xcode, Finder]"], "dropping after a folder's last app keeps it inside the folder")

        e = [a, b]
        DockLayout.drop(.app(app("Finder")), at: .end, in: &e)
        c.equal(names(e), ["Firefox", "Finder"], "pinning an app that's already pinned moves it instead of adding a copy")

        e = [a]
        DockLayout.drop(.app(app("Notes")), at: .before(a.id), in: &e)
        c.equal(names(e), ["Notes", "Finder"], "an open app dragged into the dock gets pinned where it's dropped")

        e = [a, b]
        DockLayout.drop(.entry(a.id), at: .unpin, in: &e)
        c.equal(names(e), ["Firefox"], "dropping a pinned app on Open unpins it")

        e = [a, folder]
        c.expect(!DockLayout.drop(.entry(folder.id), at: .unpin, in: &e), "a folder can't be unpinned by dropping it on Open")
    }

    private static func removeRules(_ c: inout Checker) {
        let a = pin("Finder"), z = pin("Zoom")
        let folder = DockEntry.newFolder("Dev", [pin("Xcode"), pin("Tower")])

        var e = [a, folder, z]
        DockLayout.remove(folder.id, in: &e)
        c.equal(names(e), ["Finder", "Xcode", "Tower", "Zoom"], "removing a folder keeps its apps in its place")

        e = [a, folder, z]
        DockLayout.moveOut(folder.children[0].id, in: &e)
        c.equal(names(e), ["Finder", "Dev[Tower]", "Xcode", "Zoom"], "moving an app out of a folder puts it right below the folder")

        e = [a, folder]
        DockLayout.insert(.newDivider(), after: folder.children[1].id, in: &e)
        c.equal(names(e), ["Finder", "Dev[Xcode, Tower]", "—"], "a divider added below a folder's app goes below the folder")
    }

    // MARK: Where a drag lands

    private static func spotRules(_ c: inout Checker) {
        let a = pin("Finder"), b = pin("Firefox")
        var folder = DockEntry.newFolder("Dev", [pin("Xcode")])
        folder.isOpen = false
        let entries = [a, b, folder]
        func row(_ y: CGFloat) -> CGRect { CGRect(x: 0, y: y, width: 210, height: 28) }
        var frames: [RowKey: CGRect] = [.row(a.id): row(0), .row(b.id): row(28), .row(folder.id): row(56)]
        func spot(_ x: CGFloat, _ y: CGFloat, _ p: DragPayload) -> DropSpot? {
            DockLayout.spot(for: CGPoint(x: x, y: y), dragging: p, entries: entries, frames: frames, maxX: 218)
        }

        c.equal(spot(50, 33, .entry(a.id)), .before(b.id), "upper half of a row means before it")
        c.equal(spot(50, 50, .entry(a.id)), .after(b.id), "lower half of a row means after it")
        c.equal(spot(50, 58, .entry(a.id)), .before(folder.id), "top quarter of a folder means before it")
        c.equal(spot(50, 70, .entry(a.id)), .into(folder.id), "middle of a folder means into it")
        c.equal(spot(50, 82, .entry(a.id)), .after(folder.id), "bottom quarter of a closed folder means after it")
        c.equal(spot(50, 200, .entry(a.id)), .end, "below every row means the end of the dock")
        c.equal(spot(500, 33, .entry(a.id)), nil, "letting go far from the dock cancels the drag")
        c.equal(spot(50, 10, .entry(a.id)), nil, "hovering over the row you're dragging does nothing")
        c.equal(spot(50, 70, .entry(folder.id)), nil, "a folder over itself does nothing")
        c.equal(spot(50, 50, .entry(folder.id)), .after(b.id), "a folder over an app uses halves, never into")

        frames[.openSection] = CGRect(x: 0, y: 120, width: 210, height: 80)
        c.equal(spot(50, 150, .entry(a.id)), .unpin, "a pinned app over Open means unpin")
        c.equal(spot(50, 150, .app(app("Notes"))), nil, "an open app over Open does nothing")
        c.equal(spot(50, 150, .entry(folder.id)), nil, "a folder over Open does nothing")
        c.equal(spot(50, 100, .entry(a.id)), .end, "the gap between the dock and Open means the end")
    }

    // MARK: Letter keys

    private static func letterKeys(_ c: inout Checker) {
        var dev = DockEntry.newFolder("Dev", [pin("Xcode")])
        dev.isOpen = false
        let entries = [pin("Finder"), pin("Firefox"), pin("Mail"), pin("Terminal"), .newDivider(), dev]
        let hints = DockLayout.hints(entries: entries, open: [app("Music")])

        c.equal(hints[.app(app("Finder").key)], "f", "Finder gets F")
        c.equal(hints[.app(app("Firefox").key)], "i", "Firefox gets its next free letter, I")
        c.equal(hints[.app(app("Terminal").key)], "t", "Terminal gets T")
        c.equal(hints[.folder(dev.id)], "d", "a folder gets a letter too")
        c.equal(hints[.app(app("Xcode").key)], nil, "apps inside a closed folder get no letter")
        c.equal(hints[.app(app("Music").key)], "u", "open apps get letters after the dock's (M is taken by Mail)")
        c.equal(hints.count, 6, "dividers get no letter")
        c.equal(Set(hints.values).count, hints.count, "no two rows share a letter")

        // Letters stay put while the list changes under them.
        let before = DockLayout.hints(entries: [], open: [app("Mail"), app("Maps"), app("Music")])
        let afterQuit = DockLayout.hints(entries: [], open: [app("Maps"), app("Music")], keeping: before)
        c.equal(afterQuit[.app(app("Maps").key)], before[.app(app("Maps").key)], "after an app quits, the next app keeps its letter")
        c.equal(afterQuit[.app(app("Music").key)], before[.app(app("Music").key)], "…and so does the one after it")
        let fresh = DockLayout.hints(entries: [], open: [app("Maps"), app("Music")])
        c.expect(fresh[.app(app("Maps").key)] != before[.app(app("Maps").key)],
                 "without keeping, Maps would have taken Mail's M: the shift that caused wrong apps to open")

        let switcher = DockLayout.hints(entries: [], open: [app("Hammerspoon"), app("QuickTime Player")], reserved: ["q", "h"])
        c.equal(switcher[.app(app("Hammerspoon").key)], "a", "in the switcher, H is kept for Hide, so Hammerspoon gets its next letter")
        c.equal(switcher[.app(app("QuickTime Player").key)], "u", "and Q is kept for Quit")
    }

    // MARK: docs/BEHAVIOUR.md rule 20

    private static func folders(_ c: inout Checker) {
        let xcode = pin("Xcode"), tower = pin("Tower"), notes = pin("Notes")
        var dev = DockEntry.newFolder("Dev", [xcode, tower])
        dev.isOpen = false
        var writing = DockEntry.newFolder("Writing", [notes])
        writing.isOpen = true
        func open(_ e: [DockEntry]) -> [String] { e.filter { $0.isFolder && $0.isOpen }.map(\.title) }

        // 20a: a click opens or closes just that folder.
        var e = [pin("Finder"), dev, writing]
        c.expect(DockLayout.toggleFolder(dev.id, in: &e, oneAtATime: false), "20a: a folder's heading opens it")
        c.equal(open(e), ["Dev", "Writing"], "20a: opening one leaves the others as they were")
        DockLayout.toggleFolder(dev.id, in: &e, oneAtATime: false)
        c.equal(open(e), ["Writing"], "20a: clicking again closes it")
        c.expect(!DockLayout.toggleFolder(e[0].id, in: &e, oneAtATime: false), "20a: an app row isn't a folder")

        // 20f: one at a time.
        DockLayout.toggleFolder(dev.id, in: &e, oneAtATime: true)
        c.equal(open(e), ["Dev"], "20f: opening a folder closes the others")
        DockLayout.toggleFolder(dev.id, in: &e, oneAtATime: true)
        c.equal(open(e), [], "20f: closing one opens nothing else")

        // 20c, 20f: a drop on a closed folder's heading opens it.
        let before = [pin("Finder"), dev, writing]
        var dropped = before
        DockLayout.drop(.entry(before[0].id), at: .into(dev.id), in: &dropped)
        c.equal(names(dropped), ["Dev[Xcode, Tower, Finder]", "Writing[Notes]"], "20c: dropped on a heading, an app goes last in the folder")
        c.equal(DockLayout.folderOpened(from: before, to: dropped), dev.id, "20c: and the folder opens")
        DockLayout.keepOnlyOpen(dev.id, in: &dropped)
        c.equal(open(dropped), ["Dev"], "20f: a drop that opens a folder closes the others")
        var moved = before
        DockLayout.drop(.entry(before[0].id), at: .into(writing.id), in: &moved)
        c.equal(DockLayout.folderOpened(from: before, to: moved), nil, "20c: a drop on a folder that's already open opens nothing")

        // 20h, 20g: all at once.
        var all = before
        c.expect(DockLayout.setAllFolders(open: false, in: &all), "20h: Close all folders")
        c.equal(open(all), [], "20h: every folder closes")
        c.expect(!DockLayout.setAllFolders(open: false, in: &all), "20h: nothing to close, nothing changes")
        DockLayout.setAllFolders(open: true, in: &all)
        c.equal(open(all), ["Dev", "Writing"], "20h: Open all folders")

        // 20d: a closed folder's heading carries the mark of what's inside.
        let xk = app("Xcode").key, tk = app("Tower").key
        c.equal(DockLayout.folderMark(dev, running: [], front: nil, listed: []), .plain, "20d: nothing running: no mark")
        c.equal(DockLayout.folderMark(dev, running: [tk], front: nil, listed: []), .running, "20d: one running: the short bar")
        c.equal(DockLayout.folderMark(dev, running: [tk, xk], front: xk, listed: []), .front, "20d: one in front: the tall bar")
        c.equal(DockLayout.folderMark(dev, running: [app("Notes").key], front: nil, listed: []), .plain, "20d: another folder's app doesn't mark this one")
        c.equal(DockLayout.folderMark(writing, running: [app("Notes").key], front: nil, listed: []), .plain, "20d: open, the rows have their own marks")
        c.equal(DockLayout.folderMark(dev, running: [tk], front: tk, listed: [tk]), .plain, "20e: its running apps listed, the heading needs no mark")

        // 20e: how many are listed.
        let both: Set<String> = [xk, tk, app("Notes").key]
        c.equal(DockLayout.listedRunning(in: [dev, writing], running: both, limit: 0), both, "20e: all of them by default")
        c.equal(DockLayout.listedRunning(in: [dev, writing], running: both, limit: 1), [xk, app("Notes").key],
                "20e: at most 1: the first running app in each folder's order")
        c.equal(DockLayout.listedRunning(in: [dev], running: [tk], limit: 1), [tk], "20e: the first one running, not the first one in the folder")
        c.equal(DockLayout.listedRunning(in: [dev], running: both, limit: 3), [xk, tk], "20e: fewer running than the most: all of them")
        c.equal(DockLayout.folderMark(dev, running: both, front: tk, listed: [xk]), .front, "20e: a running app that isn't listed still marks the heading")

        // 20m: the app in front is the one listed; the others tuck in.
        c.equal(DockLayout.listedRunning(in: [dev], running: both, limit: 0, front: tk), [tk], "20m: the front app's folder lists just that app")
        c.equal(DockLayout.listedRunning(in: [dev], running: both, limit: 0, front: app("Notes").key), [xk, tk], "20m: front elsewhere: as set (20e)")
        c.equal(DockLayout.listedRunning(in: [dev], running: [tk], limit: 0, front: tk), [tk], "20m: a lone running app is just listed")
        var closedDev = dev
        closedDev.isOpen = false
        var openDev = dev
        openDev.isOpen = true
        c.equal(DockLayout.tucked(closedDev, running: both, listed: [tk]).map(\.key), [xk], "20m: the rest of its running apps tuck in beside the name")
        c.equal(DockLayout.tucked(openDev, running: both, listed: []).count, 0, "20m: an open folder tucks nothing")

        // 20e, 20j: running apps stay listed under a closed folder, with letters.
        c.expect(DockLayout.staysListed(tower, listed: [tk]), "20e: a running app stays listed")
        c.expect(!DockLayout.staysListed(xcode, listed: [tk]), "20e: one that isn't running is put away")
        c.expect(!DockLayout.staysListed(tower, listed: []), "20e: off, nothing stays")
        let off = DockLayout.hints(entries: [dev], open: [])
        let on = DockLayout.hints(entries: [dev], open: [], listed: [tk])
        c.equal(off[.app(tk)], nil, "20j: put away in a closed folder: no letter")
        c.equal(on[.app(tk)], "t", "20j: listed while closed: it has its letter")
        c.equal(on[.app(xk)], nil, "20j: the ones still put away have none")

        // 20g: closing when you leave.
        func leaves(setting: Bool = true, inside: Bool = false, dragging: Bool = false, renaming: Bool = false,
                    searching: Bool = false, keyboard: Bool = false) -> Bool {
            DockLayout.closesFoldersOnLeave(setting: setting, pointerInside: inside, dragging: dragging,
                                            renaming: renaming, searching: searching, hasKeyboard: keyboard)
        }
        c.expect(leaves(), "20g: the pointer has left: folders close")
        c.expect(!leaves(setting: false), "20g: off by default, nothing closes by itself")
        c.expect(!leaves(inside: true), "20g: not while the pointer is on the dock")
        c.expect(!leaves(dragging: true), "20g: not during a drag")
        c.expect(!leaves(renaming: true), "20g: not while renaming")
        c.expect(!leaves(searching: true), "20g: not while searching")
        c.expect(!leaves(keyboard: true), "20g: not while the dock has the keyboard")

        // 20l: spring-loading, and going back.
        let start = [pin("Finder"), dev, writing]
        c.equal(DockLayout.springTarget(.into(dev.id), in: start), dev.id, "20l: a drag resting on a closed folder's heading is waiting to spring it")
        c.equal(DockLayout.springTarget(.into(writing.id), in: start), nil, "20l: an open folder has nothing to spring")
        c.equal(DockLayout.springTarget(.before(dev.id), in: start), nil, "20l: above the heading isn't on it")
        c.equal(DockLayout.springTarget(nil, in: start), nil, "20l: no drag, no spring")
        var s1 = start
        let sprung = DockLayout.springOpen(dev.id, in: &s1, oneAtATime: false)
        c.equal(open(s1), ["Dev", "Writing"], "20l: the folder springs open")
        var away = s1
        DockLayout.drop(.entry(start[0].id), at: .end, in: &away)
        c.expect(sprung.map { DockLayout.springBack($0, in: &away) } ?? false, "20l: dropped somewhere else, it goes back")
        c.equal(open(away), ["Writing"], "20l: closed again, the others as they were")
        var into = s1
        DockLayout.drop(.entry(start[0].id), at: .before(xcode.id), in: &into)
        c.expect(!(sprung.map { DockLayout.springBack($0, in: &into) } ?? true), "20l: dropped inside it, it stays open")
        c.equal(names(into), ["Dev[Finder, Xcode, Tower]", "Writing[Notes]"], "20l: the app lands at the place you chose inside")
        c.equal(open(into), ["Dev", "Writing"], "20l: and the folder stays open")
        var one = start
        let sprungOne = DockLayout.springOpen(dev.id, in: &one, oneAtATime: true)
        c.equal(open(one), ["Dev"], "20l, 20f: springing one closes the others")
        if let sprungOne { DockLayout.springBack(sprungOne, in: &one) }
        c.equal(open(one), ["Writing"], "20l: going back reopens the folder it closed")
        c.expect(DockLayout.springOpen(writing.id, in: &one, oneAtATime: false) == nil, "20l: an open folder doesn't spring")

        // 20k: rows are uncovered one after another, from the top.
        func reveal(_ p: CGFloat) -> [CGFloat] { (0..<4).map { DockLayout.rowReveal(progress: p, index: $0, count: 4) } }
        c.equal(reveal(0), [0, 0, 0, 0], "20k: closed, no row shows")
        c.equal(reveal(0.25), [1, 0, 0, 0], "20k: a quarter open, the first of four rows is out")
        c.equal(reveal(0.625), [1, 1, 0.5, 0], "20k: the next one is uncovered only once the one above is out")
        c.equal(reveal(1), [1, 1, 1, 1], "20k: open, every row shows")
        c.equal(reveal(0.625).reduce(0, +), 2.5, "20k: the folder's height grows evenly as it opens")
    }

    // MARK: Solo (rule 22)

    private static func solo(_ c: inout Checker) {
        c.expect(DockLayout.pick(solo: false, option: false) == .add, "2a: Solo off, a click only brings it out")
        c.expect(DockLayout.pick(solo: false, option: true) == .focus, "11a: Solo off, ⌥-click is Focus")
        c.expect(DockLayout.pick(solo: true, option: false) == .alone, "22a: Solo on, a pick puts the others away")
        c.expect(DockLayout.pick(solo: true, option: true) == .add, "22c: Solo on, ⌥-click adds")

        let left = CGRect(x: 0, y: 0, width: 1440, height: 900), right = CGRect(x: 1440, y: 0, width: 1920, height: 1080)
        func w(_ id: CGWindowID, _ app: String, x: CGFloat = 100) -> DockLayout.Shown {
            .init(id: id, app: app, frame: CGRect(x: x, y: 100, width: 600, height: 400))
        }
        let shown = [w(1, "mail"), w(2, "mail"), w(3, "notes"), w(4, "safari"), w(5, "music", x: 1600)]
        func away(keep: Set<CGWindowID> = [], apps: Set<String> = [], displays: [CGRect] = [left],
                  pointer: CGPoint = .zero) -> [CGWindowID] {
            DockLayout.soloPutsAway(shown, keep: keep, apps: apps, displays: displays, pointer: pointer)
        }
        c.equal(away(keep: [1]), [2, 3, 4, 5], "22b: picking one window puts away the rest, its app's other windows too")
        c.equal(away(apps: ["mail"]), [3, 4, 5], "22b: picking an app keeps all of its windows")
        c.equal(away(keep: [3, 4]), [1, 2, 5], "22b: picking a group keeps its windows")
        c.equal(away(keep: [1], displays: [left, right]), [2, 3, 4], "22f: the other display is left alone")
        c.equal(away(keep: [5], displays: [left, right]), [], "22f: a pick alone on its display puts nothing away")
        c.equal(away(apps: ["xcode"], displays: [left, right], pointer: CGPoint(x: 1500, y: 50)), [5],
                "22f: not showing yet, the pointer's display is cleared")
        c.equal(DockLayout.display(of: CGRect(x: 1300, y: 0, width: 600, height: 400), among: [left, right]), 1,
                "22f: a window across two displays is on the one holding most of it")
    }

    // MARK: Tiles (rule 21)

    private static func tiles(_ c: inout Checker) {
        typealias Cell = DockLayout.Tile.Cell
        func r(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) -> CGRect { CGRect(x: x, y: y, width: w, height: h) }
        let pair = DockLayout.tile([r(0, 0, 500, 800), r(510, 0, 490, 800)])
        c.equal(pair.map { [$0.columns, $0.rows] }, [2, 1], "21a: a Pair side by side is one line of two cells")
        c.expect(pair?.cells == [Cell(column: 0, row: 0, columns: 1, rows: 1), Cell(column: 1, row: 0, columns: 1, rows: 1)],
                 "21a: each window has its cell, left then right")
        let stacked = DockLayout.tile([r(0, 0, 1000, 400), r(0, 410, 1000, 390)])
        c.equal(stacked.map { [$0.columns, $0.rows] }, [1, 2], "21a: stacked windows each have their own line")
        let tall = DockLayout.tile([r(0, 0, 500, 800), r(500, 0, 500, 400), r(500, 400, 500, 400)])
        c.expect(tall?.cells == [Cell(column: 0, row: 0, columns: 1, rows: 2), Cell(column: 1, row: 0, columns: 1, rows: 1),
                                 Cell(column: 1, row: 1, columns: 1, rows: 1)],
                 "21a: a tall window beside two stacked ones spans both lines")
        let wideTop = DockLayout.tile([r(0, 0, 1000, 400), r(0, 400, 500, 400), r(500, 400, 500, 400)])
        c.expect(wideTop?.cells.first == Cell(column: 0, row: 0, columns: 2, rows: 1), "21a: a wide window over two spans both columns")
        c.equal(DockLayout.tile([r(0, 0, 500, 400), r(500, 0, 500, 400), r(0, 400, 500, 400), r(500, 400, 500, 400)])
                    .map { [$0.columns, $0.rows] }, [2, 2], "21a: four in a grid are two lines of two")
        c.expect(DockLayout.tile([r(0, 0, 330, 800), r(335, 0, 330, 800), r(670, 0, 330, 800)]) == nil,
                 "21c: three side by side are listed, not tiled")
        c.expect(DockLayout.tile([r(0, 0, 600, 800), r(300, 0, 700, 800)]) == nil, "21c: windows over each other are listed")
        c.expect(DockLayout.tile([r(0, 0, 500, 800)]) == nil, "21c: one window is no tile")
        c.equal(DockLayout.tile([r(0, 0, 500, 800), r(500, 0, 500, 720)]).map { [$0.columns, $0.rows] }, [2, 1],
                "21d: a slightly shorter window still shares the line")
        c.equal(DockLayout.tile([r(0, 0, 500, 800), r(500, 0, 500, 400)]).map { [$0.columns, $0.rows] }, [2, 2],
                "21d: half the height is a line of its own")
    }

    // MARK: Search

    private static func search(_ c: inout Checker) {
        let pool = [app("Firefox"), app("Finder"), app("Visual Studio Code"), app("Safari"), app("Sanity"), app("Finder")]
        let docked = Set([app("Safari").key, app("Finder").key, app("Firefox").key])
        func names(_ q: String) -> [String] { DockLayout.rank(query: q, pool: pool, inDock: docked).map(\.name) }

        c.equal(names("fi"), ["Finder", "Firefox"], "equal matches sort A to Z, and repeats in the pool show once")
        c.equal(names("code"), ["Visual Studio Code"], "a word in the middle of a name matches")
        c.equal(names("vsc"), ["Visual Studio Code"], "initials match")
        c.equal(names("sa"), ["Safari", "Sanity"], "apps in the dock come before other matches")
        c.equal(names("  "), [], "a blank search shows nothing")

        let used = [app("Sanity").key: 500.0, app("Safari").key: 100.0]
        let recentFirst = DockLayout.rank(query: "sa", pool: pool, inDock: docked, lastUsed: used).map(\.name)
        c.equal(recentFirst, ["Sanity", "Safari"], "the app used most recently comes first, even over a pinned one")
        let strongerMatch = DockLayout.rank(query: "fi", pool: pool, inDock: docked,
                                            lastUsed: [app("Visual Studio Code").key: 900]).map(\.name)
        c.equal(strongerMatch, ["Finder", "Firefox"], "recent use never beats a better match")
    }

    // MARK: App switcher

    private static func switcher(_ c: inout Checker) {
        let mail = app("Mail").key, notes = app("Notes").key, zoom = app("Zoom").key
        var recent = DockLayout.updatedRecent([], front: mail, running: [zoom, notes, mail])
        c.equal(recent, [mail, notes, zoom], "the app in front comes first, the rest A to Z to start")

        recent = DockLayout.updatedRecent(recent, front: zoom, running: [zoom, notes, mail])
        c.equal(recent, [zoom, mail, notes], "bringing an app to the front moves it to the top")

        recent = DockLayout.updatedRecent(recent, front: zoom, running: [zoom, mail])
        c.equal(recent, [zoom, mail], "an app that quits leaves the list")

        let order = DockLayout.switcherOrder([app("Notes"), app("Zoom"), app("Mail"), app("Books")], recent: recent)
        c.equal(order.map(\.name), ["Zoom", "Mail", "Books", "Notes"], "the switcher lists recent apps first, then the rest A to Z")

        // Taking over macOS's ⌘Tab (1) and ⌘⇧Tab (2).
        var step = SystemSwitcher.takeover(owned: [], onNow: [1, 2])
        c.expect(step.turnOff == [1, 2] && step.owned == [1, 2], "shortcuts that are on get turned off and become ours")

        step = SystemSwitcher.takeover(owned: [], onNow: [])
        c.expect(step.turnOff.isEmpty && step.owned.isEmpty,
                 "shortcuts another app already turned off are left alone and never become ours")

        step = SystemSwitcher.takeover(owned: [1, 2], onNow: [1])
        c.expect(step.turnOff == [1] && step.owned == [1, 2],
                 "after waking, only what macOS turned back on gets turned off again, and ownership is kept")
    }

    // MARK: Spaces

    private static func spaces(_ c: inout Checker) {
        let dock = [pin("Finder"), pin("Mail")]
        let seeded = DockLayout.seedLayouts(from: dock)
        c.equal(seeded["main"].map(names), ["Finder", "Mail"], "Desktop 1 keeps the dock you had")
        c.equal(seeded["shared"].map(names), ["Finder", "Mail"], "…and so does the shared list")
        c.equal(seeded["37C88E05"].map(names), nil, "every other desktop starts empty, even one that already exists")
        c.equal(Spaces.key(forID: ""), "main", "the first desktop, which macOS gives an empty id, is \"main\"")

        // The one-time fix for docks the first Spaces build copied everywhere.
        let changed = [pin("Zoom")]
        let copied = ["shared": dock, "main": dock, "copy": dock, "edited": changed]
        let fixed = DockLayout.removingUntouchedCopies(copied)
        c.equal(fixed["copy"].map(names), nil, "an untouched copy on another desktop is emptied")
        c.equal(fixed["edited"].map(names), ["Zoom"], "a desktop list you changed is kept")
        c.equal(fixed["main"].map(names), ["Finder", "Mail"], "Desktop 1 keeps its list")

        let open: [(app: AppRef, pid: pid_t)] = [(app("Notes"), 10), (app("Zoom"), 20), (app("Finder"), 30)]
        let shown = DockLayout.onThisSpace(open, onScreen: [10]).map(\.name)
        c.equal(shown, ["Notes"], "Open shows only apps with a window on this Space, not the app in front")

        // Stage Manager: its own tile doesn't count; the app's window shrunk into
        // its side column does (it's a real window on this Space).
        func w(_ id: CGWindowID, _ pid: pid_t, _ owner: String, _ r: CGRect, alpha: Double = 1) -> Spaces.ScreenWindow {
            Spaces.ScreenWindow(id: id, pid: pid, owner: owner, bounds: r, alpha: alpha)
        }
        let tile = CGRect(x: 2464, y: 916, width: 81, height: 105)
        let screen = [
            w(1, 99, "WindowManager", tile),
            w(2, 30, "Finder", tile),                                         // in Stage Manager's column
            w(3, 10, "Notes", CGRect(x: 100, y: 100, width: 900, height: 700)), // on stage
            w(4, 40, "BetterDisplay", CGRect(x: 0, y: 1439, width: 1, height: 1), alpha: 0),
        ]
        c.equal(Spaces.realWindows(screen).map(\.pid), [30, 10],
                "apps in Stage Manager's column count; its tiles and tiny helper windows don't")
    }

    // MARK: Window titles

    private static func layouts(_ c: inout Checker) {
        let area = CGRect(x: 66, y: 30, width: 1374, height: 870)
        let leftHalf = CGRect(x: 66, y: 30, width: 687, height: 870)
        let f = Layouts.fraction(leftHalf, in: area)
        c.equal(f, CGRect(x: 0, y: 0, width: 0.5, height: 1), "a left half is saved as the left half of the usable area")
        c.equal(Layouts.place(f, in: CGRect(x: 64, y: 25, width: 2496, height: 1415)),
                CGRect(x: 64, y: 25, width: 1248, height: 1415), "…and opens as the left half of another screen")

        let zen = app("Zen"), notes = app("Obsidian")
        let slots = [SavedLayout.Slot(app: zen, frame: .zero, title: nil),
                     SavedLayout.Slot(app: notes, frame: .zero, title: "Ideas"),
                     SavedLayout.Slot(app: zen, frame: .zero, title: "Mail")]
        let candidates: [String: [LayoutCandidate]] = [
            zen.key: [LayoutCandidate(id: 1, title: "Mail", order: 0), LayoutCandidate(id: 2, title: "Docs", order: 1)],
            notes.key: [LayoutCandidate(id: 5, title: "Journal", order: 2), LayoutCandidate(id: 6, title: "Ideas", order: 3)],
        ]
        let picked = Layouts.pick(slots, from: candidates)
        c.equal(picked[2]?.id, 1, "a window with the saved title fills its slot, even if it's in front")
        c.equal(picked[0]?.id, 2, "…and an untitled slot of the same app takes the window left")
        c.equal(picked[1]?.id, 6, "the title picks among an app's windows")
        let short = Layouts.pick(slots, from: [zen.key: [LayoutCandidate(id: 1, title: "Docs", order: 0)]])
        c.equal(short.count, 1, "an app with too few windows fills what it can")
        let later = Layouts.pick(slots, from: candidates, filled: [2: 2])
        c.equal(later[2]?.id, nil, "a slot filled on an earlier look is left alone")
        c.equal(later[0]?.id, 1, "…and its window isn't used twice, the next window goes to the next slot")
        c.equal(later[1]?.id, 6, "…while other apps' slots still match by title")
        c.equal(Layouts.suggestedName([zen, notes, zen]), "Zen + Obsidian", "the suggested name lists each app once")

        var e = [pin("Finder"), DockEntry(folderName: "Writing", layout: SavedLayout(slots: slots))]
        c.expect(!e[1].isFolder && e[1].isTopLevelOnly, "a layout is no folder, and stays at the top level")
        DockLayout.drop(.entry(e[0].id), at: .into(e[1].id), in: &e)
        c.equal(names(e), ["Finder", "Writing"], "nothing can be dropped into a layout")
        let saved = try? JSONDecoder().decode([DockEntry].self, from: JSONEncoder().encode(e))
        c.equal(saved?.last?.layout?.slots.count, 3, "a layout is saved with the dock and read back")

        // Matching a group to a saved layout.
        let halves = SavedLayout(slots: [SavedLayout.Slot(app: zen, frame: CGRect(x: 0, y: 0, width: 0.5, height: 1), title: nil),
                                         SavedLayout.Slot(app: notes, frame: CGRect(x: 0.5, y: 0, width: 0.5, height: 1), title: nil)])
        let zenLeft = CGRect(x: 66, y: 30, width: 687, height: 870), notesRight = CGRect(x: 753, y: 30, width: 687, height: 870)
        c.expect(Layouts.matches(halves, windows: [(notes, notesRight), (zen, zenLeft)], area: area),
                 "windows where a layout puts them match it, in any order")
        c.expect(Layouts.matches(halves, windows: [(zen, zenLeft.offsetBy(dx: 8, dy: 0)), (notes, notesRight)], area: area),
                 "…give or take a few points")
        c.expect(!Layouts.matches(halves, windows: [(zen, notesRight), (notes, zenLeft)], area: area),
                 "the same apps swapped are another arrangement")
        c.expect(!Layouts.matches(halves, windows: [(zen, zenLeft), (notes, notesRight), (app("Mail"), zenLeft)], area: area),
                 "a group with an extra window isn't the layout")
        c.expect(Layouts.sameApps([zen, notes], [notes, zen]) && !Layouts.sameApps([zen, zen], [zen, notes]),
                 "same apps means the same apps the same number of times")
        c.expect(Layouts.contains([zen, app("Mail"), notes], [notes, zen]), "a bigger group holds a layout's apps")
        c.expect(!Layouts.contains([zen, notes], [zen, zen]), "…only as many times as it has them")

        // Search and letters.
        let work = DockEntry(folderName: "Work", layout: halves)
        let found = DockLayout.rankLayouts(query: "obs", layouts: [DockEntry(folderName: "Obsidian notes", layout: halves), work])
        c.equal(found.map(\.title), ["Obsidian notes", "Work"], "search finds a layout by its name first, then by an app in it")
        c.equal(DockLayout.rankLayouts(query: "mail", layouts: [work]).count, 0, "…and not by an app it doesn't have")
        let letters = DockLayout.hints(entries: [pin("Finder"), work], open: [])
        c.equal(letters[.layout(work.id)], "w", "a layout gets a letter from its name")
    }

    private static func snapGroups(_ c: inout Checker) {
        let left = CGRect(x: 0, y: 25, width: 720, height: 875)
        let right = CGRect(x: 720, y: 25, width: 720, height: 875)
        c.expect(Snap.adjacent(left, right), "two halves of the screen are snapped")
        c.expect(Snap.adjacent(right, left), "…in either order")
        c.expect(Snap.adjacent(left, right.offsetBy(dx: 10, dy: 0)), "a small gap, as tiling tools leave, still counts")
        c.expect(!Snap.adjacent(left, right.offsetBy(dx: 80, dy: 0)), "windows far apart aren't snapped")
        c.expect(!Snap.adjacent(left, CGRect(x: 300, y: 100, width: 700, height: 600)),
                 "a window on top of another isn't snapped to it")
        c.expect(!Snap.adjacent(left, CGRect(x: 720, y: 850, width: 500, height: 300)),
                 "edges that touch only at a corner don't count")
        let top = CGRect(x: 0, y: 25, width: 1440, height: 437)
        let bottom = CGRect(x: 0, y: 462, width: 1440, height: 438)
        c.expect(Snap.adjacent(top, bottom), "top and bottom halves are snapped")

        let far = CGRect(x: 100, y: 100, width: 400, height: 300)
        c.equal(Snap.clusters([(3, right), (1, left), (9, far)]), [[1, 3]],
                "a pair forms one group, left window first; a loose window stays out")
        let thirds: [(CGWindowID, CGRect)] = [(5, CGRect(x: 960, y: 25, width: 480, height: 875)),
                      (6, CGRect(x: 0, y: 25, width: 480, height: 875)),
                      (7, CGRect(x: 480, y: 25, width: 480, height: 875))]
        c.equal(Snap.clusters(thirds.map { ($0.0, $0.1) }), [[6, 7, 5]], "three snapped in a row are one group")
        c.equal(Snap.clusters([(1, left)]), [], "one window alone is no group")
        let overlapping = right.offsetBy(dx: -30, dy: 0)
        c.equal(Snap.clusters([(1, left), (3, overlapping)]), [],
                "windows overlapping at their edges don't group")
        c.equal(Snap.clusters([(1, left), (3, right.offsetBy(dx: 20, dy: 0))]), [],
                "windows merely placed near each other don't group")
        let lyingOver = CGRect(x: 1000, y: 100, width: 440, height: 600)
        let below = CGRect(x: 1000, y: 700, width: 440, height: 200)
        c.equal(Snap.clusters([(4, lyingOver), (1, left), (3, right)]), [[1, 3]],
                "a window lying over a snapped pair doesn't join it")
        c.equal(Snap.clusters([(4, lyingOver), (1, left), (3, right), (5, below)], keep: [1, 3]), [[1, 3]],
                "nor can it bring others into a group through it")
        c.equal(Snap.clusters([(3, right), (4, lyingOver), (1, left), (5, below)], keep: [1, 3]), [[1, 3]],
                "a group stays when its window is brought in front of the one lying over it")
        c.equal(Snap.clusters([(8, right), (1, left), (3, right)], keep: [1, 3]), [[1, 8]],
                "3e: a window snapped over a grouped one's place takes it: the covered one is out of the way")
        c.equal(Snap.clusters([(4, lyingOver), (1, left), (3, right)], keep: [1, 3]), [[1, 3]],
                "3b: a window covering only part of a grouped one is still left out")
        let pairOver: [(CGWindowID, CGRect)] = [(6, CGRect(x: 100, y: 500, width: 400, height: 300)), (7, CGRect(x: 500, y: 500, width: 400, height: 300))]
        c.equal(Snap.clusters(pairOver.map { ($0.0, $0.1) } + [(1, left), (3, right)], keep: [1, 3]), [[1, 3], [6, 7]],
                "3b: two windows snapped together partly over another group are a group of their own (TickTick | Obsidian over Claude)")

        c.equal(Snap.describe([left, right]), "Side by side", "a pair of halves reads Side by side")
        c.equal(Snap.describe([top, bottom]), "Stacked", "top and bottom halves read Stacked")
        c.equal(Snap.describe(thirds.map(\.1)), "3 columns", "three across read 3 columns")
        let quarters = [CGRect(x: 0, y: 0, width: 720, height: 450), CGRect(x: 720, y: 0, width: 720, height: 450),
                        CGRect(x: 0, y: 450, width: 720, height: 450), CGRect(x: 720, y: 450, width: 720, height: 450)]
        c.equal(Snap.describe(quarters), "2 × 2 grid", "four quarters read 2 × 2 grid")
        c.equal(Snap.describe([left, quarters[1], quarters[3]]), "Split in 3", "a half and two quarters read Split in 3")
        c.equal(Snap.title(count: 2), "Pair", "two snapped windows are called a Pair")
        c.equal(Snap.title(count: 4), "4 windows", "more than two go by how many")
        c.equal(Snap.spoken([top, bottom]), "Pair, stacked", "a pair is read out with how it's laid out")
        c.equal(Snap.spoken(quarters), "2 × 2 grid", "a larger group is read out by its arrangement alone")

        let pair: [CGWindowID: CGRect] = [1: CGRect(x: 0, y: 25, width: 716, height: 875),
                                          3: CGRect(x: 724, y: 25, width: 716, height: 875)]
        let seams = Snap.seams(pair)
        c.equal(seams.count, 1, "two windows side by side meet at one seam")
        c.equal(seams.first?.position, 720, "…in the middle of the gap between them")
        if let seam = seams.first {
            let moved = Snap.moving(seam, to: 900, frames: pair)
            c.equal(moved[1], CGRect(x: 0, y: 25, width: 896, height: 875), "dragging it right widens the left window")
            c.equal(moved[3], CGRect(x: 904, y: 25, width: 536, height: 875),
                    "…and narrows the right one, keeping the gap and its right edge")
            let far = Snap.moving(seam, to: 1400, frames: pair)
            c.equal(far[3]?.width, 240, "it stops before a window gets too narrow")
        }
        let three: [CGWindowID: CGRect] = [1: CGRect(x: 0, y: 0, width: 720, height: 900),
                                           2: CGRect(x: 720, y: 0, width: 720, height: 450),
                                           3: CGRect(x: 720, y: 450, width: 720, height: 450)]
        let vertical = Snap.seams(three).filter(\.vertical)
        c.equal(vertical.count, 1, "a window beside two stacked ones shares one up-and-down seam")
        c.equal(vertical.first?.after, [2, 3], "…which resizes both stacked windows")

        let a = pin("Zen"), b = pin("Ghostty"), d = pin("Mail")
        let folder = DockEntry.newFolder("Dev", [pin("Xcode"), pin("Tower")])
        let solo = DockEntry.newFolder("Chat", [pin("Slack")])
        let list = [a, b, folder, solo, d]
        let keys = Set(["Zen", "Xcode", "Slack"].map { app($0).key })
        c.equal(names(DockLayout.hiding(keys, in: list)), ["Ghostty", "Dev[Tower]", "Mail"],
                "grouped apps leave the dock and their folders; a folder left empty goes too")
        c.equal(names(DockLayout.hiding([], in: list)), names(list), "with no groups the dock is unchanged")
    }

    private static func windowTitles(_ c: inout Checker) {
        c.equal(Windows.cleanTitle("README.md — Visual Studio Code", appName: "Visual Studio Code"), "README.md",
                "the app's name is dropped from the end of a title")
        c.equal(Windows.cleanTitle("Inbox - Gmail - Zen", appName: "Zen"), "Inbox - Gmail",
                "only the last part is dropped when it's the app's name")
        c.equal(Windows.cleanTitle("Notes", appName: "Notes"), "Untitled", "a title that's only the app's name reads Untitled")
        c.equal(Windows.cleanTitle("   ", appName: "Finder"), "Untitled", "an empty title reads Untitled")
        c.equal(Windows.cleanTitle("Downloads", appName: "Finder"), "Downloads", "other titles stay as they are")
        c.equal(Windows.cleanTitle("\(NSUserName()) — -zsh — 101×30", appName: "Terminal"), "-zsh",
                "a Terminal title loses the user and the window size")
        c.equal(Windows.cleanTitle("build — 80×24", appName: "Terminal"), "build", "the size alone is dropped from a named window")
        c.equal(Windows.cleanTitle("\(NSUserName()) — 80×24", appName: "Terminal"), "Untitled", "nothing left reads Untitled")
    }

    // MARK: Putting the macOS Dock back

    private static func dockRestoreScript(_ c: inout Checker) {
        c.equal(SystemDock.restoreLine("autohide", NSNumber(value: true)),
                "defaults write com.apple.dock autohide -bool true", "a saved on/off setting is written back as on/off")
        c.equal(SystemDock.restoreLine("autohide-time-modifier", NSNumber(value: 0.5)),
                "defaults write com.apple.dock autohide-time-modifier -float 0.5", "a saved number is written back as a number")
        c.equal(SystemDock.restoreLine("orientation", "left"),
                "defaults write com.apple.dock orientation -string 'left'", "a saved text setting is written back as text")
        c.equal(SystemDock.restoreLine("autohide-delay", nil),
                "defaults delete com.apple.dock autohide-delay 2>/dev/null", "a setting that wasn't set gets removed again")
        c.equal(SystemDock.restoreLine("orientation", "it's"),
                "defaults delete com.apple.dock orientation 2>/dev/null", "text that would break the script is never written into it")

        let old = "#!/bin/sh\ndefaults write com.apple.dock autohide -bool true\ndefaults delete com.apple.dock autohide-delay 2>/dev/null\nkillall Dock\nrm -f \"$0\"\n"
        let merged = SystemDock.addingRestoreLines(to: old, values: [
            ("autohide", NSNumber(value: false)), ("tilesize", NSNumber(value: 54)),
        ])
        c.equal(merged, "#!/bin/sh\ndefaults write com.apple.dock autohide -bool true\ndefaults delete com.apple.dock autohide-delay 2>/dev/null\ndefaults write com.apple.dock tilesize -float 54.0\nkillall Dock\nrm -f \"$0\"\n",
                "an older restore script gains only the settings it was missing, before the Dock restarts")

        c.equal(Spaces.minimizedWindow(7, belongsTo: 1, seen: [7: 1]), true, "a minimized window shows on the desktop it was minimized from")
        c.equal(Spaces.minimizedWindow(7, belongsTo: 2, seen: [7: 1]), false, "and not on other desktops")
        c.equal(Spaces.minimizedWindow(7, belongsTo: 2, seen: [:]), true, "one minimized before Vertical Dock started shows everywhere")

        c.equal(Windows.isListed(subrole: "AXDialog", minimized: true), true, "a minimized window an app calls a dialog (Zen) is listed")
        c.equal(Windows.isListed(subrole: "AXDialog", minimized: false), false, "a real dialog isn't")

        c.equal(DockLayout.stableOrder([3, 1, 2], known: [1, 2, 3]), [1, 2, 3], "bringing a window forward doesn't reorder the list")
        c.equal(DockLayout.stableOrder([4, 2, 1], known: [1, 2, 3]), [1, 2, 4], "a closed window drops out and a new one goes last")

        let r1 = DockLayout.stepRow(app: 0, window: nil, by: 1, windowCounts: [2, 0, 1])
        c.equal(r1.app, 0, "↓ from an app with windows stays on that app")
        c.equal(r1.window, 0, "and goes to its first window")
        let r2 = DockLayout.stepRow(app: 0, window: 1, by: 1, windowCounts: [2, 0, 1])
        c.equal(r2.app, 1, "↓ past an app's last window goes to the next app")
        c.equal(r2.window, nil, "on the app's own row")
        let r3 = DockLayout.stepRow(app: 0, window: nil, by: -1, windowCounts: [2, 0, 1])
        c.equal(r3.app, 2, "↑ from the top wraps to the bottom")
        c.equal(r3.window, 0, "which is the last app's last window")
        c.equal(DockLayout.cycleWindow(nil, count: 3), 0, "` picks the first window")
        c.equal(DockLayout.cycleWindow(2, count: 3), 0, "and goes round")
        c.equal(DockLayout.cycleWindow(nil, count: 0), nil, "an app without listed windows stays on its row")

        let wA = Spaces.ScreenWindow(id: 1, pid: 9, owner: "A", bounds: .zero, alpha: 1)
        let wB = Spaces.ScreenWindow(id: 2, pid: 9, owner: "B", bounds: .zero, alpha: 1)
        c.equal(SpaceReserver.toMove([wA, wB], refused: [2: 3]).map(\.id), [1],
                "a window that wouldn't move after three tries is left alone")
        c.equal(SystemDock.tilesize(forWidth: 60), 40, "the Dock keeps its icon size + 20pt: 60pt needs icon size 40")
        c.equal(SystemDock.tilesize(forWidth: 63), 43, "…63pt needs 43")
        c.equal(SystemDock.tilesize(forWidth: 66), 44, "between 64 and 74pt (a jump) the closest below, 44")
        c.equal(SystemDock.tilesize(forWidth: 20), 16, "never below the Dock's smallest size")
        let screen = CGRect(x: 0, y: 0, width: 1440, height: 900)
        c.equal(SpaceReserver.target(for: CGRect(x: 0, y: 25, width: 720, height: 875), edge: 61, screen: screen),
                CGRect(x: 61, y: 25, width: 659, height: 875),
                "a window snapped to the left half keeps its right edge, so it still meets its neighbour")
        c.equal(SpaceReserver.target(for: CGRect(x: 0, y: 25, width: 1440, height: 875), edge: 61, screen: screen),
                CGRect(x: 61, y: 25, width: 1379, height: 875), "a zoomed window fills the rest of the screen")
        c.equal(SpaceReserver.target(for: CGRect(x: 30, y: 100, width: 500, height: 400), edge: 61, screen: screen),
                CGRect(x: 61, y: 100, width: 500, height: 400), "a loose window just slides out of the way")
        c.equal(SpaceReserver.target(for: CGRect(x: 0, y: 25, width: 300, height: 875), edge: 61, screen: screen),
                CGRect(x: 61, y: 25, width: 300, height: 875), "one too narrow to trim slides instead")

        // A watchdog only acts on a file its own process claimed.
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("vd-selftest-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("restore.sh")
        try? "x".write(to: file, atomically: true, encoding: .utf8)
        SystemDock.claim(file)
        func owned(by pid: String) -> Bool {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/bin/sh")
            p.arguments = ["-c", SystemDock.ownedTest, "test", pid, file.path]
            guard (try? p.run()) != nil else { return false }
            p.waitUntilExit()
            return p.terminationStatus == 0
        }
        let me = String(ProcessInfo.processInfo.processIdentifier)
        c.equal(owned(by: me), true, "a watchdog acts on the file its own process claimed")
        c.equal(owned(by: "1"), false, "an older copy's watchdog leaves a newer copy's file alone")
        c.equal(SystemDock.addingRestoreLines(to: old, values: [("autohide", nil)]), old,
                "a restore script that already has every setting is left alone")
    }

    // MARK: Dock files from older builds

    /// Rule 19: the switcher bringing back an arrangement.
    private static func switchBack(_ c: inout Checker) {
        let a = CGRect(x: 0, y: 0, width: 500, height: 800), b = CGRect(x: 500, y: 0, width: 500, height: 800)
        let other = CGRect(x: 100, y: 100, width: 400, height: 400)
        let groups = [(id: "g", frames: [CGWindowID(1): a, 2: b])]
        let layouts = [(id: "L", frames: [CGWindowID(1): other, 3: a])]
        c.equal(SwitchBack.choose(windows: [4], groups: groups, layouts: layouts, frames: [4: a]), nil,
                "19a: a window in no arrangement brings back nothing")
        c.equal(SwitchBack.choose(windows: [2], groups: groups, layouts: layouts, frames: [:]), .group("g", 2),
                "19a: a window in a group brings back the group")
        c.equal(SwitchBack.choose(windows: [3], groups: groups, layouts: layouts, frames: [:]), .layout("L", 3),
                "19a: a window in a layout brings back the layout")
        c.equal(SwitchBack.choose(windows: [1], groups: groups, layouts: layouts, frames: [1: other]), .layout("L", 1),
                "19c: in both and in its layout's place: the layout")
        c.equal(SwitchBack.choose(windows: [1], groups: groups, layouts: layouts, frames: [1: a]), .group("g", 1),
                "19c: in both, in neither's place: the group")
        c.equal(SwitchBack.choose(windows: [4, 2], groups: groups, layouts: layouts, frames: [:]), .group("g", 2),
                "19b: the app's front window isn't arranged: its next one that is")
    }

    private static func savedFiles(_ c: inout Checker) {
        let id = UUID()
        let old = """
        [{"id":"\(id.uuidString)","app":{"path":"/Applications/Mail.app","name":"Mail"},"children":[],"isOpen":true}]
        """
        let loaded = try? JSONDecoder().decode([DockEntry].self, from: Data(old.utf8))
        c.equal(loaded?.first?.title, "Mail", "a dock file saved before dividers existed still loads")
        c.equal(loaded?.first?.isDivider, false, "…and its entries aren't dividers")
        c.equal(loaded?.first?.id, id, "…and keeps each entry's identity")

        let saved = [pin("Finder"), .newDivider(), .newFolder("Dev", [pin("Xcode")])]
        let roundTrip = (try? JSONEncoder().encode(saved)).flatMap { try? JSONDecoder().decode([DockEntry].self, from: $0) }
        c.equal(roundTrip.map(names), names(saved), "saving and loading keeps the dock the same")
    }
}

/// Collects results so every check runs, even after one fails.
struct Checker {
    var passed = 0
    var failures: [String] = []

    mutating func expect(_ condition: Bool, _ what: String, line: UInt = #line) {
        if condition { passed += 1 } else { failures.append("\(what) (SelfTest.swift:\(line))") }
    }

    mutating func equal<T: Equatable>(_ got: T, _ expected: T, _ what: String, line: UInt = #line) {
        expect(got == expected, "\(what): got \(got), expected \(expected)", line: line)
    }
}
