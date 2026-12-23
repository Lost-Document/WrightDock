import AppKit
import DockCore

/// The bars between a split's panes. Drag one and the panes on both sides of
/// it change size as you go; double-click and they share the room evenly.
///
/// They're there only while a pane of the split is what you're in, so they
/// never lie over anything else.
final class Handles {
    static let shared = Handles()

    private var bars: [Bar] = []
    fileprivate var dragging = false
    /// Put away while a window is being dragged.
    var covered = false { didSet { if covered != oldValue { sync() } } }

    private init() {}

    func sync() {
        guard !dragging else { return }
        let lines = covered || !Settings.shared.handles ? [] : Store.shared.lines()
        while bars.count > lines.count { bars.removeLast().orderOut(nil) }
        while bars.count < lines.count { bars.append(Bar()) }
        for (bar, line) in zip(bars, lines) { bar.show(line) }
    }

    func hide() { if !dragging { bars.forEach { $0.orderOut(nil) } } }

    /// The bars follow the lines while one of them is dragged.
    fileprivate func follow(_ lines: [Divider]) {
        for (bar, line) in zip(bars, lines) { bar.place(line) }
    }

    /// For checks from Terminal: each bar as a letter and a percentage.
    var describe: String {
        let on = bars.filter(\.isVisible).compactMap(\.line)
        return on.isEmpty ? "-" : on.map { "\($0.upright ? "x" : "y")\(Int(($0.at * 100).rounded()))" }.joined(separator: ",")
    }

    /// For checks from Terminal: drags a bar there in steps, as the mouse would.
    func drag(_ i: Int, to x: CGFloat) {
        guard i < bars.count, let line = bars[i].line, let sizing = Store.shared.beginSizing(line) else { return }
        dragging = true
        for step in 1...4 { follow(Store.shared.size(sizing, to: line.at + (x - line.at) * CGFloat(step) / 4)) }
        dragging = false
        Store.shared.endSizing(sizing, at: x)
    }

    private final class Bar: NSPanel {
        private(set) var line: Divider?
        private let grip = Grip()

        init() {
            super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
            isOpaque = false
            backgroundColor = .clear
            hasShadow = false
            // Said outright, a clear window still gets clicks.
            ignoresMouseEvents = false
            level = NSWindow.Level(rawValue: NSWindow.Level.normal.rawValue + 1)
            collectionBehavior = [.transient, .ignoresCycle]
            animationBehavior = .none
            isReleasedWhenClosed = false
            contentView = grip
        }

        func show(_ line: Divider) {
            place(line)
            if !isVisible || !isOnActiveSpace { orderOut(nil); orderFrontRegardless() }
        }

        func place(_ line: Divider) {
            self.line = line
            grip.line = line
            let area = Placer.usableArea(), top = NSScreen.screens.first?.frame.maxY ?? 0
            let thick = max(8, Settings.shared.gap.points)
            let f: CGRect
            if line.upright {
                f = CGRect(x: area.minX + line.at * area.width - thick / 2, y: area.minY + line.from * area.height, width: thick, height: (line.to - line.from) * area.height)
            } else {
                f = CGRect(x: area.minX + line.from * area.width, y: area.minY + line.at * area.height - thick / 2, width: (line.to - line.from) * area.width, height: thick)
            }
            let flipped = NSRect(x: f.minX, y: top - f.maxY, width: f.width, height: f.height).integral
            if frame != flipped { setFrame(flipped, display: true) }
        }
    }

    private final class Grip: NSView {
        var line: Divider?
        private var hot = false { didSet { needsDisplay = true } }
        private var sizing: Store.Sizing?
        private var press = NSPoint.zero

        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        override func updateTrackingAreas() {
            trackingAreas.forEach(removeTrackingArea)
            addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect], owner: self))
        }

        private func cursor() { (line?.upright == false ? NSCursor.resizeUpDown : .resizeLeftRight).set() }
        override func mouseEntered(with event: NSEvent) { hot = true; Spaces.allowCursor(); cursor() }
        override func mouseMoved(with event: NSEvent) { cursor() }
        override func mouseExited(with event: NSEvent) { if sizing == nil { hot = false; NSCursor.arrow.set() } }

        /// Where the pointer has the line now.
        private func at(_ line: Divider) -> CGFloat {
            let p = NSEvent.mouseLocation, area = Placer.usableArea()
            return line.upright ? line.at + (p.x - press.x) / max(1, area.width) : line.at - (p.y - press.y) / max(1, area.height)
        }

        override func mouseDown(with event: NSEvent) {
            guard let line else { return }
            if event.clickCount == 2 { Store.shared.evenOut(line); return }
            press = NSEvent.mouseLocation
            sizing = Store.shared.beginSizing(line)
            Handles.shared.dragging = sizing != nil
        }

        override func mouseDragged(with event: NSEvent) {
            guard let sizing else { return }
            Handles.shared.follow(Store.shared.size(sizing, to: at(sizing.line)))
            cursor()
        }

        override func mouseUp(with event: NSEvent) {
            guard let sizing else { return }
            self.sizing = nil
            hot = false
            Handles.shared.dragging = false
            // A click that didn't go anywhere isn't a change.
            let p = NSEvent.mouseLocation
            if hypot(p.x - press.x, p.y - press.y) >= 2 { Store.shared.endSizing(sizing, at: at(sizing.line)) } else { Handles.shared.sync() }
        }

        override func draw(_ dirtyRect: NSRect) {
            let upright = line?.upright ?? true
            let long = min(hot ? 64 : 44, (upright ? bounds.height : bounds.width) * 0.5), thick: CGFloat = hot ? 6 : 4
            let r = upright ? NSRect(x: bounds.midX - thick / 2, y: bounds.midY - long / 2, width: thick, height: long)
                : NSRect(x: bounds.midX - long / 2, y: bounds.midY - thick / 2, width: long, height: thick)
            let pill = NSBezierPath(roundedRect: r, xRadius: thick / 2, yRadius: thick / 2)
            (hot ? NSColor.controlAccentColor : NSColor.white.withAlphaComponent(0.75)).setFill()
            pill.fill()
            // Shows on a white window as well as on a dark one.
            NSColor.black.withAlphaComponent(0.35).setStroke()
            pill.lineWidth = 0.5
            pill.stroke()
        }
    }
}
