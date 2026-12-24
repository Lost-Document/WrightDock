#if DEMO
import AppKit
import DockCore

/// The README's pictures: the dock's own view and its own rules (rows,
/// search, letters, tiles), over windows and a desktop that are made up. So
/// nobody's screen is in them, and they can be made again after a change.
/// Only built by scripts/make-pictures.sh and scripts/check-update.sh.
enum Demo {
    static func run() -> Bool {
        let args = CommandLine.arguments
        if Bundle.main.bundleIdentifier?.hasSuffix(".updatecheck") == true { UpdateCheck.run() }
        guard args.count >= 3, args[1] == "--pictures" else { return false }
        _ = NSApplication.shared
        let out = URL(fileURLWithPath: args[2])
        Stories(out: out).make(only: args.count > 3 ? args[3] : nil)
        return true
    }
}

/// An old copy that finds, checks, installs and opens a newer one by itself.
private enum UpdateCheck {
    static func run() -> Never {
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        let log = URL(fileURLWithPath: Bundle.main.object(forInfoDictionaryKey: "VDCheckLog") as! String)
        func say(_ s: String) {
            let old = (try? String(contentsOf: log, encoding: .utf8)) ?? ""
            try? (old + s + "\n").write(to: log, atomically: true, encoding: .utf8)
        }
        say("running \(Links.version)")
        if Links.version != "1.0.0" { exit(0) }
        let updates = Updates.shared
        updates.onChange = {
            say(updates.menuTitle)
            if updates.menuTitle.hasPrefix("Restart") { updates.act() }
        }
        updates.start()
        updates.installs = true
        updates.lookQuietly()
        app.run()
        exit(0)
    }
}

// MARK: The made-up Mac

private enum Kind: CaseIterable { case safari, notes, calendar, mail, music, terminal }

private struct Win: Equatable {
    var kind: Kind
    var frame: CGRect
    var alpha: CGFloat = 1
}

private struct Ghost: Equatable { var frame: CGRect; var kind: Kind; var main: Bool }

private struct Scene {
    var open: CGFloat = 0
    var wins: [Win] = []          // back to front
    var front: Kind?
    var out: Set<Kind> = []
    var panes: [Kind] = []
    var boxes: [CGRect] = []
    var splitOut = false
    var folderOpen = false
    var hover: String?
    var query = ""
    var searching = false
    var letters = false
    var pointer = CGPoint(x: 700, y: 520)
    var ghosts: [Ghost] = []
    var hotBar: Divider?
    var keys = ""
    var bars = false
    /// How far in the page starts, so the open dock lies over its margin.
    var margin: CGFloat = 0
}

private let size = CGSize(width: 1280, height: 800)
private let menuBar: CGFloat = 26

private final class Canvas: NSView {
    var scene = Scene() { didSet { sync() } }
    private let root = RootView(), search = SearchBar(), list = DockListView()
    private let metrics = Metrics(.regular)
    private let over = Over()
    private let splitID = UUID(), folder: Entry, entries: [Entry]
    private(set) var rows: [Row] = []

    override var isFlipped: Bool { true }

    static func ref(_ k: Kind) -> AppRef {
        switch k {
        case .safari: return AppRef(path: Paths.canonical("/Applications/Safari.app"), name: "Safari")
        case .notes: return AppRef(path: "/System/Applications/Notes.app", name: "Notes")
        case .calendar: return AppRef(path: "/System/Applications/Calendar.app", name: "Calendar")
        case .mail: return AppRef(path: "/System/Applications/Mail.app", name: "Mail")
        case .music: return AppRef(path: "/System/Applications/Music.app", name: "Music")
        case .terminal: return AppRef(path: "/System/Applications/Utilities/Terminal.app", name: "Terminal")
        }
    }
    static func title(_ k: Kind) -> String {
        switch k {
        case .safari: return "Kyoto in spring"
        case .notes: return "Packing list"
        case .calendar: return "April"
        case .mail: return "Inbox"
        case .music: return "Night drive"
        case .terminal: return "garden"
        }
    }
    static func id(_ k: Kind) -> String { "app:\(ref(k).path)" }
    var headingID: String { "split:\(splitID)" }

    static var area: CGRect {
        let strip = Metrics(.regular).stripWidth
        return CGRect(x: 0, y: menuBar, width: size.width - strip, height: size.height - menuBar)
    }

    init() {
        func app(_ path: String) -> Entry { .app(AppRef(path: path)) }
        folder = .folder("Make things", [app("/System/Applications/Freeform.app"), app("/System/Applications/Photos.app"), .app(AppRef(path: "/System/Applications/VoiceMemos.app", name: "Voice Memos"))])
        entries = [folder, app("/System/Applications/Maps.app"), app("/System/Applications/Messages.app"), app("/System/Applications/Reminders.app"),
                   app("/System/Applications/Weather.app"), app("/System/Applications/System Settings.app")]
        super.init(frame: CGRect(origin: .zero, size: size))
        root.clipsToBounds = true
        root.onRight = true
        root.addSubview(list); root.addSubview(search)
        list.expanded = true
        addSubview(root); addSubview(over)
        over.frame = bounds
        over.canvas = self
        sync()
    }
    required init?(coder: NSCoder) { fatalError() }

    private func sync() {
        let s = scene
        var id: UInt32 = 1
        let apps = Kind.allCases.enumerated().map { i, k -> RunningApp in
            var windows = [WindowInfo(id: id, pid: Int32(i + 1), title: Self.title(k), minimized: false)]
            id += 1
            if k == .terminal { windows.append(WindowInfo(id: id, pid: Int32(i + 1), title: "notes", minimized: true)); id += 1 }
            return RunningApp(pid: Int32(i + 1), path: Self.ref(k).path, name: Self.ref(k).name, hidden: !s.out.contains(k), windows: windows)
        }
        func run(_ k: Kind) -> RunningApp { apps[Kind.allCases.firstIndex(of: k)!] }
        let state = SystemState(apps: apps, frontPid: s.front.map { run($0).pid }, frontWindow: s.front.map { run($0).windows[0].id }, badges: [Self.ref(.mail).path: "3"])
        let split = Split(id: splitID, name: "Trip", panes: zip(s.panes, s.boxes).map { Pane(app: Self.ref($0), window: run($0).windows[0].id, title: Self.title($0), box: $1) })
        var list = entries
        list[0].isOpen = s.folderOpen
        rows = Compose.rows(entries: list, state: state, options: ComposeOptions(desktopCleared: false, splits: s.panes.count > 1 ? [split] : [], out: s.splitOut ? splitID : nil))
        let shown = s.searching && !s.query.isEmpty ? Search.results(s.query, apps: DockList.apps(in: list), state: state, entries: list) : rows
        self.list.set(rows: shown, hints: s.letters ? Hints.assign(rows) : [:], selection: s.searching && !s.query.isEmpty ? 0 : nil, metrics: metrics)
        self.list.demoHover(s.hover)
        let h = size.height - menuBar
        let wide = metrics.stripWidth + (metrics.fullWidth - metrics.stripWidth) * s.open
        root.frame = CGRect(x: size.width - wide, y: menuBar, width: wide, height: h)
        search.frame = CGRect(x: 0, y: h - metrics.searchHeight, width: metrics.fullWidth, height: metrics.searchHeight)
        self.list.frame = CGRect(x: 0, y: metrics.searchHeight, width: metrics.fullWidth, height: h - metrics.searchHeight)
        search.frame.origin.y = root.isFlipped ? 0 : h - metrics.searchHeight
        if !root.isFlipped { self.list.frame.origin.y = 0 }
        search.field.stringValue = s.query
        search.field.placeholderString = s.searching ? "" : "Search  ⌥Space"
        needsDisplay = true; over.needsDisplay = true
    }

    /// The middle of a row, near its name.
    func spot(_ id: String) -> CGPoint {
        guard let f = list.frame(ofRow: id) else { return .zero }
        return CGPoint(x: size.width - metrics.fullWidth + metrics.textX + 34, y: menuBar + metrics.searchHeight + f.midY + 4)
    }

    override func draw(_ dirty: NSRect) {
        let dark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        func c(_ h: UInt32) -> NSColor { NSColor(srgbRed: CGFloat(h >> 16 & 255) / 255, green: CGFloat(h >> 8 & 255) / 255, blue: CGFloat(h & 255) / 255, alpha: 1) }
        NSGradient(colors: dark ? [c(0x14213d), c(0x243b55), c(0x4a4063)] : [c(0x9fc5e8), c(0xc9d8f0), c(0xf3cfc2)])!.draw(in: bounds, angle: 60)
        // Hills.
        for (i, (y, h)) in [(520.0, 60.0), (610.0, 80.0), (700.0, 50.0)].enumerated() {
            let p = NSBezierPath(); p.move(to: CGPoint(x: 0, y: 800))
            for x in stride(from: 0.0, through: 1280, by: 16) { p.line(to: CGPoint(x: x, y: y + sin(x / (210 + Double(i) * 60) + Double(i) * 1.9) * h)) }
            p.line(to: CGPoint(x: 1280, y: 800)); p.close()
            (dark ? [c(0x2b3a5c), c(0x22304d), c(0x18233b)] : [c(0xa8bfdc), c(0x86a5c9), c(0x6a8db5)])[i].withAlphaComponent(0.8).setFill(); p.fill()
        }
        for w in scene.wins where w.alpha > 0.01 { window(w) }
        // Menu bar.
        (dark ? NSColor.black : .white).withAlphaComponent(dark ? 0.45 : 0.55).setFill()
        CGRect(x: 0, y: 0, width: bounds.width, height: menuBar).fill()
        let name = scene.front.map { Self.ref($0).name } ?? "Finder"
        words(name, 13, .bold, .labelColor, 18, 13)
        words("File    Edit    View    Window    Help", 13, .regular, .labelColor, 18 + CGFloat(name.count) * 8 + 22, 13)
        words("Tue 9:41", 13, .regular, .labelColor, 1206, 13)
    }

    fileprivate func words(_ s: String, _ pt: CGFloat, _ w: NSFont.Weight, _ color: NSColor, _ x: CGFloat, _ midY: CGFloat, max: CGFloat = .infinity) {
        let style = NSMutableParagraphStyle(); style.lineBreakMode = .byTruncatingTail
        let font = NSFont.systemFont(ofSize: pt, weight: w), a: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color, .paragraphStyle: style]
        let h = ceil(font.ascender - font.descender)
        (s as NSString).draw(with: CGRect(x: x, y: midY - h / 2, width: min(max, 900), height: h), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine], attributes: a)
    }

    private func box(_ r: CGRect, _ radius: CGFloat, _ color: NSColor) { color.setFill(); NSBezierPath(roundedRect: r, xRadius: radius, yRadius: radius).fill() }

    private func window(_ w: Win) {
        let g = NSGraphicsContext.current!.cgContext
        g.saveGState(); defer { g.restoreGState() }
        g.setAlpha(w.alpha)
        g.beginTransparencyLayer(auxiliaryInfo: nil); defer { g.endTransparencyLayer() }
        let f = w.frame, isFront = scene.front == w.kind
        let path = NSBezierPath(roundedRect: f, xRadius: 11, yRadius: 11)
        g.saveGState()
        g.setShadow(offset: CGSize(width: 0, height: isFront ? -10 : -5), blur: isFront ? 30 : 16, color: NSColor.black.withAlphaComponent(isFront ? 0.38 : 0.22).cgColor)
        NSColor.textBackgroundColor.setFill(); path.fill()
        g.restoreGState()
        g.saveGState(); path.addClip()
        NSColor.windowBackgroundColor.setFill(); CGRect(x: f.minX, y: f.minY, width: f.width, height: 40).fill()
        NSColor.separatorColor.setFill(); CGRect(x: f.minX, y: f.minY + 40, width: f.width, height: 1).fill()
        for (i, c) in [NSColor.systemRed, .systemYellow, .systemGreen].enumerated() { box(CGRect(x: f.minX + 15 + CGFloat(i) * 20, y: f.minY + 14, width: 12, height: 12), 6, isFront ? c : .quaternaryLabelColor) }
        let body = CGRect(x: f.minX, y: f.minY + 41, width: f.width, height: f.height - 41)
        if w.kind == .safari {
            let bar = CGRect(x: f.minX + 90, y: f.minY + 8, width: max(60, f.width - 120), height: 24)
            box(bar, 7, .quaternaryLabelColor.withAlphaComponent(0.08))
            words("wander.example", 12, .regular, .secondaryLabelColor, bar.midX - 46, bar.midY)
        } else { words(Self.title(w.kind), 13, .semibold, isFront ? .labelColor : .secondaryLabelColor, f.minX + 86, f.minY + 20, max: f.width - 100) }
        content(w.kind, body)
        g.restoreGState()
        NSColor.separatorColor.setStroke(); path.lineWidth = 1; path.stroke()
    }

    private func content(_ k: Kind, _ b: CGRect) {
        let margin = k == .safari ? scene.margin : 0
        let x = b.minX + 24, wide = b.width - 48 - margin
        func lines(_ n: Int, _ y: CGFloat, x: CGFloat, width: CGFloat) {
            for i in 0..<n { box(CGRect(x: x, y: y + CGFloat(i) * 17, width: width * [1, 0.94, 0.98, 0.6][i % 4], height: 6), 3, .labelColor.withAlphaComponent(0.13)) }
        }
        switch k {
        case .safari:
            words("Kyoto in spring", 26, .bold, .labelColor, x, b.minY + 38, max: wide)
            words("Four slow days, mostly on foot", 13, .regular, .secondaryLabelColor, x, b.minY + 64, max: wide)
            let p = CGRect(x: x, y: b.minY + 84, width: wide, height: min(230, b.height * 0.36))
            NSGraphicsContext.current!.saveGraphicsState()
            NSBezierPath(roundedRect: p, xRadius: 10, yRadius: 10).addClip()
            NSGradient(colors: [.systemPink.withAlphaComponent(0.75), .systemOrange.withAlphaComponent(0.55), .systemTeal.withAlphaComponent(0.7)])!.draw(in: p, angle: 75)
            box(CGRect(x: p.midX + p.width * 0.18, y: p.minY + 34, width: 46, height: 46), 23, .white.withAlphaComponent(0.85))
            let m = NSBezierPath(); m.move(to: CGPoint(x: p.minX, y: p.maxY)); m.line(to: CGPoint(x: p.minX + p.width * 0.3, y: p.minY + p.height * 0.4)); m.line(to: CGPoint(x: p.minX + p.width * 0.52, y: p.minY + p.height * 0.75))
            m.line(to: CGPoint(x: p.minX + p.width * 0.72, y: p.minY + p.height * 0.5)); m.line(to: CGPoint(x: p.maxX, y: p.maxY)); m.close()
            NSColor.black.withAlphaComponent(0.28).setFill(); m.fill()
            NSGraphicsContext.current!.restoreGraphicsState()
            lines(8, p.maxY + 24, x: x, width: wide)
            words("Day one", 17, .semibold, .labelColor, x, p.maxY + 184, max: wide)
            lines(8, p.maxY + 206, x: x, width: wide)
        case .notes:
            words("Packing list", 22, .bold, .labelColor, x, b.minY + 34, max: wide)
            for (i, t) in ["Passport and tickets", "Rain jacket", "Walking shoes", "Camera, two batteries", "Paper map", "Adapter", "A good book", "Gift for Aiko"].enumerated() where b.minY + 82 + CGFloat(i) * 32 < b.maxY {
                let y = b.minY + 74 + CGFloat(i) * 32
                let circle = CGRect(x: x, y: y - 8, width: 16, height: 16)
                if i < 3 { box(circle, 8, .systemYellow); words("✓", 10, .bold, .white, x + 4, y) } else { NSColor.tertiaryLabelColor.setStroke(); NSBezierPath(ovalIn: circle.insetBy(dx: 0.7, dy: 0.7)).stroke() }
                words(t, 14, .regular, i < 3 ? .tertiaryLabelColor : .labelColor, x + 26, y, max: wide - 26)
            }
        case .calendar:
            words("April", 22, .bold, .labelColor, x, b.minY + 32, max: wide)
            let cw = wide / 7, top = b.minY + 78, ch = max(24, (b.height - 100) / 5)
            for i in 0..<7 { words(["M", "T", "W", "T", "F", "S", "S"][i], 11, .medium, .secondaryLabelColor, x + CGFloat(i) * cw + 4, b.minY + 62) }
            for d in 0..<30 {
                let r = CGRect(x: x + CGFloat((d + 2) % 7) * cw, y: top + CGFloat((d + 2) / 7) * ch, width: cw, height: ch)
                NSColor.separatorColor.setFill(); CGRect(x: r.minX, y: r.minY, width: r.width, height: 1).fill()
                words("\(d + 1)", 11, .regular, .labelColor, r.minX + 4, r.minY + 11)
                if (7...10).contains(d), ch > 34 { box(CGRect(x: r.minX + 1, y: r.minY + 21, width: r.width - 2, height: 13), 3, .systemPink.withAlphaComponent(0.75)) }
                if [2, 15, 22].contains(d), ch > 34 { box(CGRect(x: r.minX + 1, y: r.minY + 21, width: r.width - 2, height: 13), 3, .systemBlue.withAlphaComponent(0.65)) }
            }
        case .mail:
            let side = min(280, b.width * 0.42)
            for (i, m) in [("Aiko", "See you at the station"), ("Rail pass", "Your booking"), ("Garden club", "Seeds are in"), ("Sam", "Photos from Sunday"), ("Library", "Due next week"), ("Noor", "Re: dinner")].enumerated() {
                let r = CGRect(x: b.minX + 8, y: b.minY + 8 + CGFloat(i) * 62, width: side - 12, height: 56)
                if i == 0 { box(r, 8, .controlAccentColor.withAlphaComponent(0.85)) }
                words(m.0, 13, .semibold, i == 0 ? .white : .labelColor, r.minX + 14, r.minY + 18, max: r.width - 20)
                words(m.1, 12, .regular, i == 0 ? .white.withAlphaComponent(0.85) : .secondaryLabelColor, r.minX + 14, r.minY + 37, max: r.width - 20)
            }
            NSColor.separatorColor.setFill(); CGRect(x: b.minX + side, y: b.minY, width: 1, height: b.height).fill()
            let tx = b.minX + side + 26, tw = b.width - side - 52
            words("See you at the station", 19, .bold, .labelColor, tx, b.minY + 34, max: tw)
            words("Aiko · 9:12", 12, .regular, .secondaryLabelColor, tx, b.minY + 58, max: tw)
            lines(11, b.minY + 86, x: tx, width: tw)
        case .music:
            let s = min(wide, b.height * 0.5, 240)
            let r = CGRect(x: b.midX - s / 2, y: b.minY + 30, width: s, height: s)
            NSGradient(colors: [.systemIndigo, .systemPurple, .systemPink])!.draw(in: NSBezierPath(roundedRect: r, xRadius: 12, yRadius: 12), angle: 50)
            words("Night drive", 17, .semibold, .labelColor, r.minX, r.maxY + 26, max: s)
            words("The Lanterns", 13, .regular, .secondaryLabelColor, r.minX, r.maxY + 47, max: s)
            box(CGRect(x: r.minX, y: r.maxY + 66, width: s, height: 4), 2, .labelColor.withAlphaComponent(0.15))
            box(CGRect(x: r.minX, y: r.maxY + 66, width: s * 0.4, height: 4), 2, .labelColor.withAlphaComponent(0.6))
        case .terminal:
            box(b, 0, NSColor(white: 0.1, alpha: 1))
            for (i, t) in ["garden % ls", "beds.txt   seeds.csv   watering.sh", "garden % ./watering.sh", "watered 6 beds", "garden % "].enumerated() {
                (t as NSString).draw(at: CGPoint(x: b.minX + 14, y: b.minY + 12 + CGFloat(i) * 20), withAttributes: [.font: NSFont.monospacedSystemFont(ofSize: 13, weight: .regular), .foregroundColor: NSColor(white: 0.88, alpha: 1)])
            }
        }
    }
}

/// What lies over the windows: outlines, bars, keys and the pointer.
private final class Over: NSView {
    weak var canvas: Canvas!
    override var isFlipped: Bool { true }

    override func draw(_ dirty: NSRect) {
        let s = canvas.scene
        for g in s.ghosts {
            let r = g.frame.insetBy(dx: 3, dy: 3), color: NSColor = g.main ? .controlAccentColor : .systemGray
            let p = NSBezierPath(roundedRect: r.insetBy(dx: 1, dy: 1), xRadius: 12, yRadius: 12)
            color.withAlphaComponent(g.main ? 0.2 : 0.28).setFill(); p.fill()
            color.withAlphaComponent(0.9).setStroke(); p.lineWidth = 2; p.stroke()
            let ref = Canvas.ref(g.kind), w = CGFloat(ref.name.count) * 7.6 + 52
            let tag = CGRect(x: r.midX - w / 2, y: r.midY - 17, width: w, height: 34)
            NSColor.black.withAlphaComponent(0.72).setFill(); NSBezierPath(roundedRect: tag, xRadius: 9, yRadius: 9).fill()
            NSWorkspace.shared.icon(forFile: ref.path).draw(in: CGRect(x: tag.minX + 10, y: tag.midY - 11, width: 22, height: 22), from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
            canvas.words(ref.name, 13, .medium, .white, tag.minX + 38, tag.midY)
        }
        if s.bars {
            let a = Canvas.area
            for d in Tiling.dividers(s.boxes) {
                let hot = s.hotBar.map { $0.upright == d.upright && abs($0.at - d.at) < 0.02 } ?? false
                let mid = (d.from + d.to) / 2, thick: CGFloat = hot ? 6 : 4, long: CGFloat = hot ? 64 : 44
                let c = d.upright ? CGPoint(x: a.minX + d.at * a.width, y: a.minY + mid * a.height) : CGPoint(x: a.minX + mid * a.width, y: a.minY + d.at * a.height)
                let r = d.upright ? CGRect(x: c.x - thick / 2, y: c.y - long / 2, width: thick, height: long) : CGRect(x: c.x - long / 2, y: c.y - thick / 2, width: long, height: thick)
                let p = NSBezierPath(roundedRect: r, xRadius: thick / 2, yRadius: thick / 2)
                (hot ? NSColor.controlAccentColor : NSColor.white.withAlphaComponent(0.75)).setFill(); p.fill()
                NSColor.black.withAlphaComponent(0.35).setStroke(); p.lineWidth = 0.5; p.stroke()
            }
        }
        if !s.keys.isEmpty {
            let font = NSFont.systemFont(ofSize: 24, weight: .semibold)
            let w = ceil((s.keys as NSString).size(withAttributes: [.font: font]).width) + 44
            let r = CGRect(x: bounds.midX + 40 - w / 2, y: bounds.maxY - 96, width: w, height: 54)
            NSColor.black.withAlphaComponent(0.74).setFill(); NSBezierPath(roundedRect: r, xRadius: 14, yRadius: 14).fill()
            canvas.words(s.keys, 24, .semibold, .white, r.minX + 22, r.midY)
        }
        let cursor = s.hotBar != nil ? NSCursor.resizeLeftRight : NSCursor.arrow
        guard s.pointer.x >= 0 else { return }
        let i = cursor.image, h = cursor.hotSpot
        i.draw(in: CGRect(x: s.pointer.x - h.x * 1.25, y: s.pointer.y - h.y * 1.25, width: i.size.width * 1.25, height: i.size.height * 1.25), from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
    }
}

// MARK: The stories

private final class Stories {
    let out: URL, canvas = Canvas()
    var s = Scene(), n = 0, folder: URL!
    let fps = 20.0
    let area = Canvas.area
    var aspect: CGFloat { area.width / area.height }

    init(out: URL) { self.out = out }

    func write(_ url: URL, scale: CGFloat) {
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width * scale), pixelsHigh: Int(size.height * scale), bitsPerSample: 8, samplesPerPixel: 4,
                                   hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        rep.size = size
        canvas.cacheDisplay(in: canvas.bounds, to: rep)
        try! rep.representation(using: .png, properties: [:])!.write(to: url)
    }

    func look(_ dark: Bool) { canvas.appearance = NSAppearance(named: dark ? .darkAqua : .aqua) }

    /// Plays the change from the scene as it was to `s`.
    func play(_ seconds: Double, _ change: (inout Scene) -> Void) {
        let a = s; change(&s); let b = s
        let frames = max(1, Int((seconds * fps).rounded()))
        for i in 1...frames {
            autoreleasepool {
                let x = CGFloat(i) / CGFloat(frames), t = x * x * (3 - 2 * x)
                func mix(_ p: CGFloat, _ q: CGFloat) -> CGFloat { p + (q - p) * t }
                var m = b
                m.open = mix(a.open, b.open)
                m.pointer = CGPoint(x: mix(a.pointer.x, b.pointer.x), y: mix(a.pointer.y, b.pointer.y))
                m.wins = b.wins.map { w in
                    guard let o = a.wins.first(where: { $0.kind == w.kind }), o.alpha > 0.01 else { var w = w; w.alpha *= t; return w }
                    var w = w
                    w.frame = CGRect(x: mix(o.frame.minX, w.frame.minX), y: mix(o.frame.minY, w.frame.minY), width: mix(o.frame.width, w.frame.width), height: mix(o.frame.height, w.frame.height))
                    w.alpha = mix(o.alpha, w.alpha); return w
                }
                if a.boxes.count == b.boxes.count { m.boxes = zip(a.boxes, b.boxes).map { p, q in CGRect(x: mix(p.minX, q.minX), y: mix(p.minY, q.minY), width: mix(p.width, q.width), height: mix(p.height, q.height)) } }
                if s.hotBar != nil, a.hotBar != nil { m.wins = tiles(m) }
                canvas.scene = m
                write(folder.appendingPathComponent(String(format: "%04d.png", n)), scale: 1)
                n += 1
            }
        }
        canvas.scene = s
    }
    func hold(_ seconds: Double) { play(seconds) { _ in } }

    func start(_ name: String) {
        folder = out.appendingPathComponent(name)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        n = 0; s = Scene()
    }

    func tiles(_ s: Scene) -> [Win] {
        let mine = zip(s.panes, s.boxes).map { Win(kind: $0, frame: Arrange.frame(of: $1, in: area, gap: 8)) }
        return s.wins.filter { w in !s.panes.contains(w.kind) } + mine
    }
    func point(_ id: String) -> CGPoint { canvas.scene = s; return canvas.spot(id) }

    func three(_ s: inout Scene) {
        s.panes = [.safari, .notes, .calendar]
        s.boxes = [CGRect(x: 0.42, y: 0, width: 0.58, height: 1), CGRect(x: 0, y: 0, width: 0.42, height: 0.5), CGRect(x: 0, y: 0.5, width: 0.42, height: 0.5)]
        s.out = [.safari, .notes, .calendar]; s.front = .safari; s.splitOut = true
        s.wins = tiles(s)
    }

    func make(only: String?) {
        func want(_ n: String) -> Bool { only == nil || only == n }
        if want("hero") {
            for dark in [false, true] {
                look(dark); s = Scene(); three(&s)
                s.open = 1; s.folderOpen = true; s.bars = true; s.pointer.x = -100; s.margin = 206
                canvas.scene = s
                write(out.appendingPathComponent(dark ? "hero-dark.png" : "hero-light.png"), scale: 2)
            }
        }
        look(false)
        if want("splits") { splits() }
        if want("search") { search() }
        if want("snap") { snap() }
    }

    private func splits() {
        start("splits")
        let mail = Win(kind: .mail, frame: CGRect(x: 330, y: 130, width: 720, height: 500))
        s.wins = [mail]; s.out = [.mail]; s.front = .mail
        s.panes = [.safari, .notes]; s.boxes = [Arrange.left, Arrange.right]
        hold(0.6)
        // Point at the strip and click the split.
        s.open = 1; let heading = point(canvas.headingID); s.open = 0
        play(0.7) { $0.pointer = CGPoint(x: size.width - 20, y: heading.y) }
        play(0.15) { $0.open = 1; $0.hover = self.canvas.headingID }
        play(0.3) { $0.pointer = heading }
        hold(0.3)
        play(0.15) { $0.splitOut = true; $0.out = [.mail, .safari, .notes]; $0.front = .safari; $0.wins = self.tiles($0) }
        hold(1)
        // ⌥-click the calendar: it takes its place beside them.
        let cal = point(Canvas.id(.calendar))
        play(0.5) { $0.pointer = cal; $0.hover = Canvas.id(.calendar); $0.keys = "⌥ click" }
        hold(0.5)
        play(0.15) {
            $0.boxes = Tiling.adding(to: $0.boxes, aspect: self.aspect); $0.panes.append(.calendar)
            $0.out.insert(.calendar); $0.front = .calendar; $0.hover = nil; $0.wins = self.tiles($0)
        }
        hold(0.9)
        play(0.5) { $0.pointer = CGPoint(x: self.area.midX, y: 380); $0.keys = "" }
        play(0.15) { $0.open = 0; $0.bars = true }
        // Drag the bar between them.
        let bar = Tiling.dividers(s.boxes).first { $0.upright }!
        play(0.1) { $0.hotBar = bar }
        hold(0.3)
        for x in [0.64, 0.42, 0.56] as [CGFloat] {
            play(0.6) {
                let line = Tiling.dividers($0.boxes).first { $0.upright }!
                $0.boxes = Tiling.moving(line, to: x, in: $0.boxes)
                var hot = line; hot.at = x; $0.hotBar = nil
                $0.hotBar = Tiling.dividers($0.boxes).first { $0.upright }
                $0.pointer.x = self.area.minX + x * self.area.width; $0.wins = self.tiles($0)
            }
        }
        hold(0.3)
        play(0.1) { $0.hotBar = nil }
        // One click puts all of it away; another brings it back.
        s.open = 1; let again = point(canvas.headingID); s.open = 0
        play(0.7) { $0.pointer = CGPoint(x: size.width - 20, y: again.y) }
        play(0.15) { $0.open = 1; $0.hover = self.canvas.headingID }
        play(0.2) { $0.pointer = again }
        hold(0.25)
        let shown = s
        play(0.1) { $0.out = [.mail]; $0.front = .mail; $0.splitOut = false; $0.bars = false; $0.wins = $0.wins.map { var w = $0; if w.kind != .mail { w.alpha = 0 }; return w } }
        hold(0.8)
        play(0.1) { let p = $0.pointer; $0 = shown; $0.pointer = p }
        hold(1.4)
    }

    private func search() {
        start("search")
        s.wins = [Win(kind: .safari, frame: CGRect(x: 250, y: 90, width: 800, height: 610))]; s.out = [.safari]; s.front = .safari
        s.pointer = CGPoint(x: 900, y: 560)
        hold(0.7)
        play(0.15) { $0.keys = "⌥ Space" }
        play(0.15) { $0.open = 1; $0.searching = true }
        hold(0.6)
        for q in ["c", "ca", "cal"] { play(0.18) { $0.query = q; $0.keys = q } }
        hold(0.6)
        play(0.1) { $0.keys = "Return" }
        hold(0.2)
        play(0.12) { $0.searching = false; $0.query = ""; $0.open = 0; $0.out.insert(.calendar); $0.front = .calendar; $0.wins.append(Win(kind: .calendar, frame: CGRect(x: 420, y: 180, width: 660, height: 480))) }
        play(0.3) { $0.keys = "" }
        hold(0.8)
        play(0.15) { $0.keys = "⌥ Space" ; $0.open = 1; $0.searching = true }
        hold(0.4)
        play(0.1) { $0.letters = true; $0.keys = "hold ⌥" }
        hold(1.2)
        play(0.1) { $0.keys = "⌥ M" }
        hold(0.35)
        play(0.12) { $0.letters = false; $0.searching = false; $0.open = 0; $0.out.insert(.mail); $0.front = .mail; $0.wins.append(Win(kind: .mail, frame: CGRect(x: 330, y: 130, width: 720, height: 500))) }
        play(0.3) { $0.keys = "" }
        hold(1.2)
    }

    private func snap() {
        start("snap")
        s.wins = [Win(kind: .safari, frame: CGRect(x: 380, y: 90, width: 760, height: 600)), Win(kind: .notes, frame: CGRect(x: 250, y: 220, width: 420, height: 430))]
        s.out = [.safari, .notes]; s.front = .notes; s.pointer = CGPoint(x: 760, y: 620)
        hold(0.6)
        play(0.5) { $0.pointer = CGPoint(x: 352, y: 240) }
        hold(0.2)
        play(0.8) { $0.pointer = CGPoint(x: 2, y: 400); $0.wins[1].frame.origin = CGPoint(x: 250 - 350, y: 220 + 160) }
        let rest = Tiling.makingRoom(for: Arrange.left, others: [Arrange.right], aspect: aspect)?.first ?? Arrange.right
        play(0.1) { $0.ghosts = [Ghost(frame: Arrange.frame(of: Arrange.left, in: self.area, gap: 8), kind: .notes, main: true), Ghost(frame: Arrange.frame(of: rest, in: self.area, gap: 8), kind: .safari, main: false)] }
        hold(1.1)
        play(0.12) { $0.ghosts = []; $0.panes = [.notes, .safari]; $0.boxes = [Arrange.left, rest]; $0.splitOut = true; $0.wins = self.tiles($0) }
        play(0.6) { $0.pointer = CGPoint(x: 420, y: 560) }
        hold(1.2)
    }
}
#endif
