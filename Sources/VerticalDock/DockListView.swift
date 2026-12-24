import AppKit
import DockCore

/// The dock's rows, drawn by hand in one view.
///
/// One view, plain AppKit drawing and plain mouse events: a click is handled
/// the moment the button comes up, whether or not the dock has the keyboard,
/// and nothing depends on a UI framework deciding to redraw.
///
/// Rows are always laid out at the dock's full width. The icon strip is this
/// same view with the window cut narrower, so opening the dock never moves a row.
final class DockListView: NSView {
    weak var controller: DockController?

    private(set) var rows: [Row] = []
    private var hints: [String: Character] = [:]
    private var selection: Int?
    private var metrics = Settings.shared.metrics
    private var frames: [NSRect] = []

    /// Only an open dock shows the buttons at a row's end.
    var expanded = false { didSet { if expanded != oldValue { needsDisplay = true } } }

    enum Part { case row, minimize, close }
    private var hovered: (index: Int, part: Part)?
    private var pressed: (index: Int, part: Part, point: NSPoint)?

    private struct Drop {
        var target: DropTarget
        var lineY: CGFloat?
        var into: Int?
        /// Dropped on an app's row, not between rows: the two become a set.
        var join = false
        /// Among the running apps: above or below this one.
        var order: (path: String, after: Bool)?
    }
    private var drag: (source: Int, drop: Drop?)?
    /// The row being pressed or dragged, by what it is: rows can change under a held button.
    private var heldID: String?
    private var fileDrop: Drop?
    var isDragging: Bool { drag != nil }

    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        registerForDraggedTypes([.fileURL])
    }

    required init?(coder: NSCoder) { fatalError() }

    // MARK: Rows in, layout

    /// The height the rows need.
    private(set) var contentHeight: CGFloat = 0

    func set(rows: [Row], hints: [String: Character], selection: Int?, metrics: Metrics) {
        self.rows = rows
        self.hints = hints
        self.selection = selection
        self.metrics = metrics
        var y: CGFloat = 6
        frames = rows.enumerated().map { i, row in
            let h: CGFloat
            // A little air above and below each split's card.
            let before = i > 0 ? rows[i - 1].card : nil
            if i > 0, row.card != before { y += 5 }
            switch row.kind {
            case .window where row.pane != nil: h = metrics.row
            case .window: h = metrics.windowRow
            case .divider: h = 13
            case .header(let text): h = text.isEmpty ? 13 : 24
            default: h = metrics.row
            }
            defer { y += h }
            return NSRect(x: 0, y: y, width: metrics.fullWidth, height: h)
        }
        contentHeight = y + 6
        if let id = heldID {
            let now = rows.firstIndex { $0.id == id }
            if drag != nil { if let now { drag?.source = now } else { drag = nil } }
            if let now, let p = pressed { pressed = (now, p.part, p.point) } else { pressed = nil }
        }
        refreshHover()
        needsDisplay = true
    }

    private func index(at p: NSPoint) -> Int? { frames.firstIndex { $0.contains(p) } }

    /// The row at a point on screen, and its middle there, for its name tag.
    func row(atScreen p: NSPoint) -> (Row, CGFloat)? {
        guard let window else { return nil }
        let q = convert(window.convertPoint(fromScreen: p), from: nil)
        guard visibleRect.contains(q), let i = index(at: q) else { return nil }
        return (rows[i], window.convertPoint(toScreen: convert(NSPoint(x: 0, y: frames[i].midY), to: nil)).y)
    }

    func scrollTo(row i: Int) {
        guard i < frames.count else { return }
        scrollToVisible(frames[i].insetBy(dx: 0, dy: -4))
    }

    /// The middle of a row's icon, for checks driven from Terminal.
    func center(ofRow id: String) -> NSPoint? {
        guard let i = rows.firstIndex(where: { $0.id == id }) else { return nil }
        return NSPoint(x: metrics.pad + metrics.icon / 2, y: frames[i].midY)
    }

    /// A row's place, scrolled into view, for the same checks.
    func frame(ofRow id: String) -> NSRect? {
        guard let i = rows.firstIndex(where: { $0.id == id }) else { return nil }
        scrollToVisible(frames[i])
        return frames[i]
    }

    private func closeRect(_ f: NSRect) -> NSRect { NSRect(x: f.maxX - 12 - 18, y: f.midY - 9, width: 18, height: 18) }
    private func minimizeRect(_ f: NSRect) -> NSRect { closeRect(f).offsetBy(dx: -22, dy: 0) }

    private func hasButtons(_ i: Int) -> Bool {
        guard expanded, hints.isEmpty, drag == nil else { return false }
        if case .window = rows[i].kind { return true }
        return false
    }

    private func part(at p: NSPoint, row i: Int) -> Part {
        guard hasButtons(i) else { return .row }
        if closeRect(frames[i]).insetBy(dx: -2, dy: -2).contains(p) { return .close }
        if minimizeRect(frames[i]).insetBy(dx: -2, dy: -2).contains(p) { return .minimize }
        return .row
    }

    // MARK: Drawing

    private let icons = NSCache<NSString, NSImage>()

    private func icon(_ path: String) -> NSImage {
        if let hit = icons.object(forKey: path as NSString) { return hit }
        let image = NSWorkspace.shared.icon(forFile: path)
        icons.setObject(image, forKey: path as NSString)
        return image
    }

    private func fill(_ rect: NSRect, radius: CGFloat, _ color: NSColor) {
        color.setFill()
        NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
    }

    private func text(_ string: String, font: NSFont, color: NSColor, x: CGFloat, maxX: CGFloat, midY: CGFloat) {
        guard maxX > x else { return }
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingTail
        let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color, .paragraphStyle: style]
        let h = ceil(font.ascender - font.descender)
        (string as NSString).draw(with: NSRect(x: x, y: midY - h / 2, width: maxX - x, height: h),
                                  options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine], attributes: attributes)
    }

    private func width(_ string: String, font: NSFont) -> CGFloat {
        ceil((string as NSString).size(withAttributes: [.font: font]).width)
    }

    private func symbol(_ name: String, size: CGFloat, weight: NSFont.Weight, color: NSColor, center: NSPoint) {
        let config = NSImage.SymbolConfiguration(pointSize: size, weight: weight).applying(.init(paletteColors: [color]))
        guard let image = NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(config) else { return }
        let s = image.size
        image.draw(in: NSRect(x: center.x - s.width / 2, y: center.y - s.height / 2, width: s.width, height: s.height),
                   from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
    }

    override func draw(_ dirtyRect: NSRect) {
        let label = NSColor.labelColor
        // What an open folder holds hangs from a thin line under its heading.
        var i = 0
        while i < rows.count {
            guard let folder = rows[i].folder else { i += 1; continue }
            var j = i
            while j + 1 < rows.count, rows[j + 1].folder == folder { j += 1 }
            if j > i {
                let hung = frames[i + 1].union(frames[j])
                fill(NSRect(x: 5, y: hung.minY + 1, width: 1.5, height: hung.height - 5), radius: 0.75, label.withAlphaComponent(0.16))
            }
            i = j + 1
        }
        // A split is a card: its heading and its panes. Brighter while it's what's out.
        for (first, last) in cards {
            let out = rows[first].mark != .none
            let into = (drag?.drop ?? fileDrop)?.into == first
            fill(frames[first].union(frames[last]).insetBy(dx: 4, dy: -1), radius: 10,
                 into ? NSColor.controlAccentColor.withAlphaComponent(0.18) : label.withAlphaComponent(out ? 0.13 : 0.05))
        }
        for (i, row) in rows.enumerated() where frames[i].intersects(dirtyRect) {
            draw(row, at: i)
        }
        if let drop = drag?.drop ?? fileDrop, let y = drop.lineY {
            // Set in when it lands inside a folder, whose heading is lit too.
            let x: CGFloat = drop.into == nil ? 8 : 16
            fill(NSRect(x: x, y: y - 1, width: bounds.width - 8 - x, height: 2), radius: 1, .controlAccentColor)
        }
    }

    /// The splits' cards: first and last row of each.
    private var cards: [(Int, Int)] {
        var out: [(Int, Int)] = []
        var i = 0
        while i < rows.count {
            guard let card = rows[i].card else { i += 1; continue }
            var j = i
            while j + 1 < rows.count, rows[j + 1].card == card { j += 1 }
            out.append((i, j))
            i = j + 1
        }
        return out
    }

    /// The little map of a split: its tiles, the lit one brightest.
    private func map(_ boxes: [CGRect], in r: NSRect, lit: Int?, on: NSColor, off: NSColor) {
        for (k, b) in boxes.enumerated() {
            let cell = NSRect(x: r.minX + max(0, min(1, b.minX)) * r.width, y: r.minY + max(0, min(1, b.minY)) * r.height,
                              width: min(1, b.width) * r.width, height: min(1, b.height) * r.height).insetBy(dx: 0.6, dy: 0.6)
            fill(cell.intersection(r), radius: 1.5, k == lit ? on : off)
        }
    }

    private func draw(_ row: Row, at i: Int) {
        let f = frames[i]
        let m = metrics
        let label = NSColor.labelColor
        let iconMid = NSPoint(x: m.pad + m.icon / 2, y: f.midY)
        let isHovered = hovered?.index == i && drag == nil
        let isInto = (drag?.drop ?? fileDrop)?.into == i

        if row.isPickable {
            let pill = f.insetBy(dx: row.card == nil ? 5 : 7, dy: 1)
            if case .split = row.kind, row.card != nil {
                // The heading's fill is the card's own; only pointing at it adds to it.
                if selection == i { fill(pill, radius: 7, NSColor.controlAccentColor.withAlphaComponent(0.25)) }
                else if isHovered { fill(pill, radius: 7, label.withAlphaComponent(0.08)) }
            } else if isInto || selection == i {
                fill(pill, radius: 7, NSColor.controlAccentColor.withAlphaComponent(0.25))
            } else if row.mark == .front {
                fill(pill, radius: 7, label.withAlphaComponent(isHovered ? 0.16 : 0.12))
            } else if row.mark == .running, isApp(row), row.pane == nil {
                // On screen, though not in front.
                fill(pill, radius: 7, label.withAlphaComponent(isHovered ? 0.09 : 0.05))
            } else if isHovered {
                fill(pill, radius: 7, label.withAlphaComponent(0.06))
            }
        }
        if drag?.source == i { NSGraphicsContext.current?.cgContext.setAlpha(0.35) }
        defer { NSGraphicsContext.current?.cgContext.setAlpha(1) }

        // What sits at the row's end, and how much room it takes from the name.
        var trailing: CGFloat = 12
        if let hint = hints[row.id] {
            let cap = NSRect(x: f.maxX - 12 - 18, y: f.midY - 9, width: 18, height: 18)
            fill(cap, radius: 4, label.withAlphaComponent(0.1))
            let font = NSFont.monospacedSystemFont(ofSize: 11, weight: .semibold)
            let s = String(hint).uppercased()
            text(s, font: font, color: label, x: cap.midX - width(s, font: font) / 2, maxX: cap.maxX, midY: f.midY)
            trailing = 12 + 18 + 6
        } else if hasButtons(i), isHovered {
            for (rect, name, part) in [(closeRect(f), "xmark", Part.close), (minimizeRect(f), "minus", Part.minimize)] {
                fill(rect, radius: 9, label.withAlphaComponent(hovered?.part == part ? 0.2 : 0.08))
                symbol(name, size: 8, weight: .bold, color: .secondaryLabelColor, center: NSPoint(x: rect.midX, y: rect.midY))
            }
            trailing = 12 + 18 + 22 + 6
        }

        // A pane: the little map with its tile lit, then its icon and name.
        if let place = row.pane {
            let (ref, title): (AppRef, String?)
            switch row.kind {
            case .app(let r, _, _): (ref, title) = (r, row.detail)
            case .window(let w, let r): (ref, title) = (r, w.title)
            default: return
            }
            let onScreen = row.mark == .front || row.mark == .running
            map(place.boxes, in: NSRect(x: 7, y: f.midY - 5, width: 13, height: 10), lit: place.index,
                on: onScreen ? label : label.withAlphaComponent(row.mark == .none ? 0.4 : 0.62), off: label.withAlphaComponent(0.16))
            // On the strip there's the map and the icon, side by side.
            let side = min(m.icon, m.stripWidth - 23 - 4)
            icon(ref.path).draw(in: NSRect(x: 23, y: f.midY - side / 2, width: side, height: side), from: .zero, operation: .sourceOver,
                                fraction: onScreen ? 1 : (row.mark == .none ? 0.55 : 0.75), respectFlipped: true, hints: nil)
            var maxX = f.maxX - trailing
            if hints[row.id] == nil, !(hasButtons(i) && isHovered), row.badge != nil { maxX = badge(row, f, icon: NSRect(x: 23, y: f.midY - side / 2, width: side, height: side)) }
            let color: NSColor = onScreen ? label : (row.mark == .none ? .secondaryLabelColor : label.withAlphaComponent(0.72))
            let font = NSFont.systemFont(ofSize: m.font, weight: row.mark == .front ? .medium : .regular)
            text(ref.name, font: font, color: color, x: m.textX, maxX: maxX, midY: f.midY)
            if let title {
                text("· " + title, font: .systemFont(ofSize: m.font - 1), color: onScreen ? .secondaryLabelColor : .tertiaryLabelColor,
                     x: m.textX + width(ref.name, font: font) + 5, maxX: maxX, midY: f.midY)
            }
            return
        }

        switch row.kind {
        case .split(_, let name, let boxes):
            let out = row.mark != .none
            let w = m.icon - 4, h = (m.icon - 4) * 0.7
            let color = label.withAlphaComponent(out ? 0.75 : 0.4)
            map(boxes, in: NSRect(x: iconMid.x - w / 2, y: f.midY - h / 2, width: w, height: h), lit: nil, on: color, off: color)
            text(name, font: .systemFont(ofSize: m.font - 1, weight: .medium), color: out ? .secondaryLabelColor : (row.card == nil ? .secondaryLabelColor : .tertiaryLabelColor),
                 x: m.textX, maxX: f.maxX - trailing, midY: f.midY)

        case .app(let ref, _, _):
            // Three states, brightest first: on screen (tallest when in front),
            // running but not on screen, and not running (no bar at all).
            if row.mark != .none {
                let h: CGFloat = row.mark == .front ? 16 : (row.mark == .running ? 9 : 5)
                let color: NSColor = row.mark == .away ? .tertiaryLabelColor : label
                fill(NSRect(x: 2, y: f.midY - h / 2, width: 3, height: h), radius: 1.5, color)
            }
            let dim: CGFloat = row.mark == .away ? 0.7 : (row.mark == .none ? 0.85 : 1)
            icon(ref.path).draw(in: NSRect(x: m.pad, y: f.midY - m.icon / 2, width: m.icon, height: m.icon), from: .zero,
                                operation: .sourceOver, fraction: dim, respectFlipped: true, hints: nil)
            var maxX = f.maxX - trailing
            if hints[row.id] == nil, row.badge != nil {
                maxX = badge(row, f, icon: NSRect(x: m.pad, y: f.midY - m.icon / 2, width: m.icon, height: m.icon))
            }
            let color: NSColor = row.mark == .away ? label.withAlphaComponent(0.72) : (row.mark == .none ? .secondaryLabelColor : label)
            let font = NSFont.systemFont(ofSize: m.font, weight: row.mark == .front ? .medium : .regular)
            var x = m.textX
            text(ref.name, font: font, color: color, x: x, maxX: maxX, midY: f.midY)
            if let detail = row.detail {
                x += width(ref.name, font: font) + 8
                text(detail, font: .systemFont(ofSize: m.font - 2), color: .tertiaryLabelColor, x: x, maxX: maxX, midY: f.midY)
            }

        case .window(let w, _):
            // One dot per window, so the strip shows them too: filled is in
            // front, a ring is put away.
            switch row.mark {
            case .front:
                fill(NSRect(x: iconMid.x - 3.5, y: iconMid.y - 3.5, width: 7, height: 7), radius: 3.5, label)
            case .away:
                NSColor.tertiaryLabelColor.setStroke()
                let ring = NSBezierPath(ovalIn: NSRect(x: iconMid.x - 3, y: iconMid.y - 3, width: 6, height: 6))
                ring.lineWidth = 1.2
                ring.stroke()
            default:
                fill(NSRect(x: iconMid.x - 2.5, y: iconMid.y - 2.5, width: 5, height: 5), radius: 2.5, .tertiaryLabelColor)
            }
            let color: NSColor = row.mark == .away ? .tertiaryLabelColor : (row.mark == .front ? label : .secondaryLabelColor)
            let font = NSFont.systemFont(ofSize: m.font - 1, weight: row.mark == .front ? .medium : .regular)
            var maxX = f.maxX - trailing
            if let detail = row.detail {
                let dfont = NSFont.systemFont(ofSize: m.font - 2)
                let dw = min(width(detail, font: dfont), 90)
                text(detail, font: dfont, color: .tertiaryLabelColor, x: maxX - dw, maxX: maxX, midY: f.midY)
                maxX -= dw + 8
            }
            text(w.title, font: font, color: color, x: m.textX, maxX: maxX, midY: f.midY)

        case .folder(_, let name, let open, let count):
            // Closed, it's marked by what's running in it, as an app is.
            if row.mark != .none {
                let h: CGFloat = row.mark == .front ? 16 : (row.mark == .running ? 9 : 5)
                fill(NSRect(x: 2, y: f.midY - h / 2, width: 3, height: h), radius: 1.5, row.mark == .away ? .tertiaryLabelColor : label)
            }
            // Closed, its icon is what it holds; open, those are right under it.
            if row.peek.isEmpty {
                symbol("folder", size: m.icon * 0.6, weight: .regular, color: .secondaryLabelColor, center: iconMid)
            } else if open {
                symbol("chevron.down", size: 10, weight: .semibold, color: .secondaryLabelColor, center: iconMid)
            } else {
                let box = NSRect(x: m.pad, y: f.midY - m.icon / 2, width: m.icon, height: m.icon)
                fill(box, radius: m.icon * 0.24, label.withAlphaComponent(0.1))
                let cell = (m.icon - 5) / 2
                for (k, path) in row.peek.prefix(4).enumerated() {
                    icon(path).draw(in: NSRect(x: box.minX + 2 + CGFloat(k % 2) * (cell + 1), y: box.minY + 2 + CGFloat(k / 2) * (cell + 1), width: cell, height: cell),
                                    from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
                }
            }
            var maxX = f.maxX - trailing
            if hints[row.id] == nil {
                let font = NSFont.systemFont(ofSize: m.font - 2)
                let s = String(count)
                text(s, font: font, color: .tertiaryLabelColor, x: f.maxX - 14 - width(s, font: font), maxX: f.maxX - 12, midY: f.midY)
                maxX = f.maxX - 14 - width(s, font: font) - 6
            }
            text(name, font: .systemFont(ofSize: m.font, weight: .medium), color: row.mark == .front || row.mark == .running ? label : .secondaryLabelColor,
                 x: m.textX, maxX: maxX, midY: f.midY)

        case .layout(_, let name, let boxes):
            // A little map of the arrangement, so layouts can be told apart on the strip.
            let count = boxes.count
            let map = NSRect(x: m.pad + 1, y: f.midY - m.icon * 0.36, width: m.icon - 2, height: m.icon * 0.72)
            fill(map, radius: 3, label.withAlphaComponent(0.08))
            for b in boxes {
                let cell = NSRect(x: map.minX + max(0, min(1, b.minX)) * map.width, y: map.minY + max(0, min(1, b.minY)) * map.height,
                                  width: min(1, b.width) * map.width, height: min(1, b.height) * map.height).insetBy(dx: 0.8, dy: 0.8)
                fill(cell.intersection(map), radius: 1.5, row.mark == .front ? label : NSColor.secondaryLabelColor.withAlphaComponent(0.7))
            }
            var maxX = f.maxX - trailing
            if hints[row.id] == nil {
                let font = NSFont.systemFont(ofSize: m.font - 2)
                let s = String(count)
                text(s, font: font, color: .tertiaryLabelColor, x: f.maxX - 14 - width(s, font: font), maxX: f.maxX - 12, midY: f.midY)
                maxX = f.maxX - 14 - width(s, font: font) - 6
            }
            text(name, font: .systemFont(ofSize: m.font, weight: row.mark == .front ? .medium : .regular), color: .labelColor,
                 x: m.textX, maxX: maxX, midY: f.midY)

        case .divider:
            fill(NSRect(x: m.pad, y: f.midY - 0.5, width: f.width - m.pad * 2, height: 1), radius: 0, label.withAlphaComponent(0.12))

        case .header(let title):
            fill(NSRect(x: m.pad, y: f.midY - 0.5, width: m.icon, height: 1), radius: 0, label.withAlphaComponent(0.14))
            if !title.isEmpty {
                text(title.uppercased(), font: .systemFont(ofSize: 10, weight: .semibold), color: .tertiaryLabelColor,
                     x: m.textX, maxX: f.maxX - 12, midY: f.midY)
            }

        case .action(let action, let title):
            let name: String
            switch action {
            case .showDesktop: name = "menubar.dock.rectangle"
            case .bringBack: name = "macwindow.on.rectangle"
            case .allowAccess: name = "exclamationmark.triangle.fill"
            case .back: name = "arrow.uturn.backward"
            case .trash: name = "trash"
            }
            let faint = row.mark == .away
            let tint: NSColor = action == .allowAccess ? .systemOrange : (faint ? .tertiaryLabelColor : .secondaryLabelColor)
            symbol(name, size: m.icon * 0.62, weight: .regular, color: tint, center: iconMid)
            text(title, font: .systemFont(ofSize: m.font), color: action == .allowAccess ? label : (faint ? .tertiaryLabelColor : .secondaryLabelColor),
                 x: m.textX, maxX: f.maxX - trailing, midY: f.midY)
        }
    }

    /// The count after the name, and a dot on the icon, which says the same on
    /// the strip where the name is cut off. Returns where the name has to end.
    private func badge(_ row: Row, _ f: NSRect, icon: NSRect) -> CGFloat {
        guard let badge = row.badge else { return f.maxX - 12 }
        let font = NSFont.systemFont(ofSize: metrics.font - 2, weight: .semibold)
        let w = max(18, width(badge, font: font) + 10)
        let pill = NSRect(x: f.maxX - 12 - w, y: f.midY - 9, width: w, height: 18)
        fill(pill, radius: 9, NSColor.systemRed)
        text(badge, font: font, color: .white, x: pill.midX - width(badge, font: font) / 2, maxX: pill.maxX, midY: f.midY)
        fill(NSRect(x: icon.maxX - 5, y: icon.minY - 2, width: 8, height: 8), radius: 4, .systemRed)
        return pill.minX - 6
    }

    // MARK: Hover

    override func updateTrackingAreas() {
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                       owner: self, userInfo: nil))
        super.updateTrackingAreas()
    }

    override func mouseMoved(with event: NSEvent) { setHover(at: convert(event.locationInWindow, from: nil)) }
    override func mouseEntered(with event: NSEvent) { setHover(at: convert(event.locationInWindow, from: nil)) }
    override func mouseExited(with event: NSEvent) { setHover(at: nil) }

    /// Rows can change under a pointer that isn't moving.
    func refreshHover() {
        guard let window, window.isVisible else { hovered = nil; return }
        let p = convert(window.mouseLocationOutsideOfEventStream, from: nil)
        setHover(at: visibleRect.contains(p) ? p : nil)
    }

    #if DEMO
    /// Points at a row, for the README's pictures.
    func demoHover(_ id: String?) { hovered = rows.firstIndex { $0.id == id }.map { ($0, .row) }; needsDisplay = true }
    #endif

    private func setHover(at p: NSPoint?) {
        var new: (index: Int, part: Part)?
        if let p, let i = index(at: p) { new = (i, part(at: p, row: i)) }
        guard new?.index != hovered?.index || new?.part != hovered?.part else { return }
        for i in [hovered?.index, new?.index].compactMap({ $0 }) where i < frames.count { setNeedsDisplay(frames[i]) }
        hovered = new
    }

    // MARK: Clicks and dragging rows

    override func mouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        guard let i = index(at: p) else { pressed = nil; heldID = nil; return }
        pressed = (i, part(at: p, row: i), p)
        heldID = rows[i].id
    }

    override func mouseDragged(with event: NSEvent) {
        guard let pressed else { return }
        let p = convert(event.locationInWindow, from: nil)
        if drag == nil {
            guard hypot(p.x - pressed.point.x, p.y - pressed.point.y) > 5, pressed.index < rows.count,
                  isDraggable(rows[pressed.index]) else { return }
            drag = (pressed.index, nil)
        }
        let isApp: Bool
        if case .app = rows[pressed.index].kind { isApp = true } else { isApp = false }
        var to: Drop? = drop(at: p, forApp: isApp, source: pressed.index)
        // An app that isn't in your list is only added by dropping it on the
        // list, not by a click that slid a little.
        if case .app(_, _, nil) = rows[pressed.index].kind, let d = to, !d.join, d.order == nil, case .end = d.target,
           p.y > (d.lineY ?? 0) + 8 { to = nil }
        drag?.drop = to
        autoscroll(with: event)
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        defer { pressed = nil; heldID = nil }
        let p = convert(event.locationInWindow, from: nil)
        if let d = drag {
            drag = nil
            needsDisplay = true
            // Let go outside the dock: the drag is given up.
            guard let drop = d.drop, d.source < rows.count, bounds.insetBy(dx: -30, dy: 0).contains(p) else { return }
            switch rows[d.source].kind {
            case .app(let ref, _, let entry):
                if drop.join {
                    if let i = drop.into, i < rows.count { Store.shared.join(rows[d.source], onto: rows[i]) }
                } else if let to = drop.order {
                    // Off its card: out of the split, to where it was dropped.
                    if let place = rows[d.source].pane {
                        Store.shared.takeOut(place.pane) { Store.shared.reorder([ref.path], beside: to.path, after: to.after) }
                    } else {
                        // Out of its folder, to be up there with them.
                        if rows[d.source].folder != nil, let entry { Store.shared.moveOutOfFolder(entry) }
                        Store.shared.reorder([ref.path], beside: to.path, after: to.after)
                    }
                } else if let entry {
                    Store.shared.move(entry, to: drop.target)
                } else {
                    Store.shared.pin(ref, at: drop.target)
                }
            case .folder(let id, _, _, _), .divider(let id), .layout(let id, _, _):
                Store.shared.move(id, to: drop.target)
            case .window:
                if drop.join {
                    if let i = drop.into, i < rows.count { Store.shared.join(rows[d.source], onto: rows[i]) }
                } else if drop.order != nil, let place = rows[d.source].pane {
                    Store.shared.takeOut(place.pane)
                }
            case .split(let id, _, _):
                if let to = drop.order {
                    var seen = Set<String>()
                    let paths = rows.filter { $0.card == id }.compactMap(path).filter { seen.insert($0).inserted }
                    Store.shared.reorder(paths, beside: to.path, after: to.after)
                }
            default: break
            }
            return
        }
        guard let pressed, pressed.index < rows.count, index(at: p) == pressed.index,
              part(at: p, row: pressed.index) == pressed.part else { return }
        controller?.clicked(rows[pressed.index], part: pressed.part, event: event)
    }

    private func isApp(_ row: Row) -> Bool { if case .app = row.kind { return true } else { return false } }

    /// A running app's row: one of those above your list. One in a folder is in your list.
    private func isUp(_ row: Row) -> Bool { row.card != nil || (isApp(row) && row.mark != .none && row.folder == nil) }

    private func path(_ row: Row) -> String? {
        switch row.kind {
        case .app(let ref, _, _), .window(_, let ref): return ref.path
        default: return nil
        }
    }

    /// The window a row stands for: a window's own row, or an app with just one.
    private static func window(of row: Row) -> WindowInfo? {
        if case .window(let w, _) = row.kind { return w }
        return row.soleWindow
    }

    /// Middle-click closes the window, like a browser tab.
    override func otherMouseUp(with event: NSEvent) {
        guard event.buttonNumber == 2, let i = index(at: convert(event.locationInWindow, from: nil)),
              let w = Self.window(of: rows[i]) else { return }
        Store.shared.close(w)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let p = convert(event.locationInWindow, from: nil)
        return controller?.menu(for: index(at: p).map { rows[$0] })
    }

    private func isDraggable(_ row: Row) -> Bool {
        guard Store.shared.query.isEmpty, !Store.shared.isSwitching else { return false }
        switch row.kind {
        case .app, .folder, .divider, .layout, .window: return true
        case .split: return row.card != nil
        default: return false
        }
    }

    /// Where something dragged to `p` would land in your list: above or below
    /// the row under it (upper or lower half), or into a folder when an app is
    /// held on its heading.
    private func drop(at p: NSPoint, forApp: Bool, source: Int? = nil) -> Drop? {
        // Running apps are above your list.
        let shelf = rows.firstIndex { $0.id == "header:apps" }
            ?? (rows.contains(where: isUp) ? rows.firstIndex { $0.id == "header:end" } : nil) ?? 0
        // Held on the middle of a running app's or window's row, or on a
        // split's heading, it joins that one. On what isn't running, a drop only places.
        if let source, source < rows.count, let i = index(at: p), i != source {
            let held = rows[source], over = rows[i]
            var live = i < shelf || over.mark != .none
            if case .window = over.kind { live = true }
            if path(held)?.hasSuffix(".app") == true {
                if case .split(let id, _, _) = over.kind, held.card != id || over.card == nil, abs(p.y - frames[i].midY) < frames[i].height * 0.35 {
                    return Drop(target: .end, into: i, join: true)
                }
                // Windows have no order of their own, so for them the whole row counts.
                var isWindow = false
                if case .window = held.kind, held.pane == nil { isWindow = true }
                if live, path(over)?.hasSuffix(".app") == true, isWindow || abs(p.y - frames[i].midY) < frames[i].height * 0.25 {
                    // An app and its own window rows aren't two things.
                    if isApp(held), held.pane == nil, over.pane == nil, path(held) == path(over) { return nil }
                    return Drop(target: .end, into: i, join: true)
                }
                if isWindow { return nil }
            }
        }
        // Among the running apps a running app is put in order; nothing else lands there.
        var p = p
        if shelf > 0, p.y < frames[shelf].minY {
            if let source, source < rows.count {
                // One that's running in a folder can be dragged up, out of it.
                guard isUp(rows[source]) || (isApp(rows[source]) && rows[source].mark != .none) else { return nil }
                var ups: [(path: String, end: String, card: UUID?, top: CGFloat, bottom: CGFloat)] = []
                for i in 0..<shelf {
                    if case .split = rows[i].kind { ups.append(("", "", rows[i].card, frames[i].minY, frames[i].maxY)); continue }
                    guard let path = path(rows[i]), let card = Optional(rows[i].card) else { continue }
                    if let last = ups.indices.last, card != nil ? ups[last].card == card : !isApp(rows[i]) {
                        // On the same card, or a window under its app.
                        if ups[last].path.isEmpty { ups[last].path = path }
                        ups[last].end = path
                        ups[last].bottom = frames[i].maxY
                    } else {
                        ups.append((path, path, card, frames[i].minY, frames[i].maxY))
                    }
                }
                guard let at = ups.first(where: { p.y < $0.bottom }) ?? ups.last else { return nil }
                // Over its own card, a pane isn't going anywhere.
                if let card = rows[source].card, at.card == card { return nil }
                let after = p.y >= (at.top + at.bottom) / 2
                return Drop(target: .end, lineY: after ? at.bottom : at.top, order: (after ? at.end : at.path, after))
            }
            // Something from Finder: it's kept at the top of your list.
            p.y = frames[shelf].maxY
        }
        // A card and its panes don't go in your list.
        if let source, source < rows.count, rows[source].card != nil { return nil }
        /// `heading`: the row of the folder this one is in.
        struct Block { var id: UUID; var index: Int; var top: CGFloat; var bottom: CGFloat; var isFolder: Bool; var heading: Int? }
        var blocks: [Block] = []
        var folder: (id: UUID, index: Int)?
        for (i, row) in rows.enumerated() where i >= shelf {
            switch row.kind {
            case .app(_, _, let entry?):
                if let folder, row.folder == folder.id, let last = blocks.indices.last {
                    // Only apps go in folders: for anything else a folder and what it holds are one block.
                    if forApp { blocks.append(Block(id: entry, index: i, top: frames[i].minY, bottom: frames[i].maxY, isFolder: false, heading: folder.index)) }
                    else { blocks[last].bottom = frames[i].maxY }
                } else {
                    blocks.append(Block(id: entry, index: i, top: frames[i].minY, bottom: frames[i].maxY, isFolder: false))
                }
            case .folder(let id, _, _, _):
                folder = (id, i)
                blocks.append(Block(id: id, index: i, top: frames[i].minY, bottom: frames[i].maxY, isFolder: true))
            case .divider(let id), .layout(let id, _, _):
                blocks.append(Block(id: id, index: i, top: frames[i].minY, bottom: frames[i].maxY, isFolder: false))
            case .window:
                // An app's windows are part of its block, if it's in your list.
                if let last = blocks.indices.last, blocks[last].bottom == frames[i].minY, !blocks[last].isFolder || !forApp {
                    blocks[last].bottom = frames[i].maxY
                }
            default: break
            }
        }
        guard let last = blocks.last else { return Drop(target: .end, lineY: shelf > 0 ? frames[shelf].maxY : 6) }
        for b in blocks where p.y < b.bottom {
            if b.isFolder, forApp {
                let h = frames[b.index]
                return p.y > h.minY + h.height * 0.25 ? Drop(target: .into(b.id), into: b.index) : Drop(target: .before(b.id), lineY: b.top)
            }
            return p.y < (b.top + b.bottom) / 2 ? Drop(target: .before(b.id), lineY: b.top, into: b.heading)
                                                : Drop(target: .after(b.id), lineY: b.bottom, into: b.heading)
        }
        return Drop(target: .end, lineY: last.bottom)
    }

    // MARK: Apps dragged in from Finder

    private func paths(_ info: NSDraggingInfo) -> [String] {
        let urls = info.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        return urls.map(\.path)
    }

    /// What dropping these files here would do: onto the Trash row, to the
    /// Trash; documents and folders onto an app's row, open in that app;
    /// anything dropped elsewhere is kept in the dock at that place.
    private enum FileDrop {
        case trash(row: Int)
        case open(AppRef, row: Int)
        case pin(Drop)
    }

    private func whatDrop(_ info: NSDraggingInfo) -> FileDrop? {
        let files = paths(info)
        guard !files.isEmpty else { return nil }
        let p = convert(info.draggingLocation, from: nil)
        let allApps = files.allSatisfy { $0.hasSuffix(".app") }
        if let i = index(at: p) {
            if case .action(.trash, _) = rows[i].kind { return .trash(row: i) }
            if !allApps, case .app(let ref, _, _) = rows[i].kind, ref.isApp { return .open(ref, row: i) }
        }
        return .pin(drop(at: p, forApp: true) ?? Drop(target: .end))
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard !paths(sender).isEmpty else { return [] }
        controller?.fileDragEntered()
        return draggingUpdated(sender)
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        needsDisplay = true
        switch whatDrop(sender) {
        case .trash(let row):
            fileDrop = Drop(target: .end, into: row)
            return .move
        case .open(_, let row):
            fileDrop = Drop(target: .end, into: row)
            return .generic
        case .pin(let drop):
            fileDrop = drop
            return .copy
        case nil:
            fileDrop = nil
            return []
        }
    }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        fileDrop = nil
        needsDisplay = true
    }

    /// A drag given up over the dock (Escape) ends without leaving: clear its line.
    override func draggingEnded(_ sender: NSDraggingInfo) {
        fileDrop = nil
        needsDisplay = true
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let files = paths(sender)
        let what = whatDrop(sender)
        fileDrop = nil
        needsDisplay = true
        switch what {
        case .trash: Store.shared.trash(files)
        case .open(let ref, _): Store.shared.open(files, with: ref)
        case .pin(let drop): Store.shared.add(paths: files, at: drop.target)
        case nil: return false
        }
        return true
    }
}
