import AppKit

/// Where two (or more) snapped windows meet, and resizing them together.
/// Screen coordinates with the top left at 0, 0, as the window server and
/// Accessibility use.
struct Seam: Equatable {
    /// True for a line running up and down (windows side by side).
    let vertical: Bool
    /// The line's x (vertical) or y, in the middle of the gap.
    let position: CGFloat
    /// How far it runs, along the line.
    let from: CGFloat
    let to: CGFloat
    /// Windows left of (or above) the line, and right of (or below) it.
    let before: [CGWindowID]
    let after: [CGWindowID]
    /// Space kept between them, which stays the same while resizing.
    let gap: CGFloat

    /// The line as a thin rectangle `thickness` wide.
    func rect(thickness: CGFloat) -> CGRect {
        vertical
            ? CGRect(x: position - thickness / 2, y: from, width: thickness, height: to - from)
            : CGRect(x: from, y: position - thickness / 2, width: to - from, height: thickness)
    }
}

extension Snap {
    /// Every seam between a group's windows. Windows meeting at the same
    /// line (one on the left, two stacked on the right) share one seam.
    static func seams(_ frames: [CGWindowID: CGRect]) -> [Seam] {
        let ids = frames.keys.sorted()
        var raw: [Seam] = []
        for a in ids {
            for b in ids where a != b {
                let fa = frames[a]!, fb = frames[b]!
                guard adjacent(fa, fb, overlap: joinOverlap) else { continue }
                if fa.midX < fb.midX, abs(fb.minX - fa.maxX) <= max(maxGap, joinOverlap),
                   min(fa.maxY, fb.maxY) - max(fa.minY, fb.minY) > 0 {
                    raw.append(Seam(vertical: true, position: (fa.maxX + fb.minX) / 2,
                                    from: max(fa.minY, fb.minY), to: min(fa.maxY, fb.maxY),
                                    before: [a], after: [b], gap: max(fb.minX - fa.maxX, 0)))
                }
                if fa.midY < fb.midY, abs(fb.minY - fa.maxY) <= max(maxGap, joinOverlap),
                   min(fa.maxX, fb.maxX) - max(fa.minX, fb.minX) > 0 {
                    raw.append(Seam(vertical: false, position: (fa.maxY + fb.minY) / 2,
                                    from: max(fa.minX, fb.minX), to: min(fa.maxX, fb.maxX),
                                    before: [a], after: [b], gap: max(fb.minY - fa.maxY, 0)))
                }
            }
        }
        // Join the pieces along the same line.
        var out: [Seam] = []
        for s in raw {
            if let i = out.firstIndex(where: { $0.vertical == s.vertical && abs($0.position - s.position) <= 6 }) {
                let o = out[i]
                out[i] = Seam(vertical: o.vertical, position: o.position,
                              from: min(o.from, s.from), to: max(o.to, s.to),
                              before: Array(Set(o.before + s.before)).sorted(),
                              after: Array(Set(o.after + s.after)).sorted(),
                              gap: o.gap)
            } else {
                out.append(s)
            }
        }
        return out
    }

    /// The windows' frames with the seam moved to `position`: the windows on
    /// each side grow or shrink to meet it, keeping the gap. It stops where a
    /// window would get narrower (or shorter) than `minSize`.
    static func moving(_ seam: Seam, to position: CGFloat, frames: [CGWindowID: CGRect],
                       minSize: CGFloat = 240) -> [CGWindowID: CGRect] {
        let half = seam.gap / 2
        var lo = -CGFloat.infinity, hi = CGFloat.infinity
        for id in seam.before { if let f = frames[id] { lo = max(lo, (seam.vertical ? f.minX : f.minY) + minSize + half) } }
        for id in seam.after { if let f = frames[id] { hi = min(hi, (seam.vertical ? f.maxX : f.maxY) - minSize - half) } }
        let p = lo <= hi ? min(max(position, lo), hi) : seam.position
        var out: [CGWindowID: CGRect] = [:]
        for id in seam.before {
            guard var f = frames[id] else { continue }
            if seam.vertical { f.size.width = p - half - f.minX } else { f.size.height = p - half - f.minY }
            out[id] = f
        }
        for id in seam.after {
            guard var f = frames[id] else { continue }
            if seam.vertical {
                let maxX = f.maxX
                f.origin.x = p + half
                f.size.width = maxX - f.origin.x
            } else {
                let maxY = f.maxY
                f.origin.y = p + half
                f.size.height = maxY - f.origin.y
            }
            out[id] = f
        }
        return out
    }
}

/// A small handle that shows on the line between snapped windows when the
/// pointer is on it. Dragging it resizes the windows on both sides together.
@MainActor
final class SeamHandles {
    /// The groups showing now, and where their windows are.
    var groups: () -> [SnapGroup] = { [] }
    var frames: (SnapGroup) -> [CGWindowID: CGRect] = { _ in [:] }
    /// Called with the new frames once a drag ends.
    var didResize: ([CGWindowID: CGRect]) -> Void = { _ in }

    private var monitors: [Any] = []
    private let panel: NSPanel
    private let view = SeamView()
    private var shown: (seam: Seam, group: SnapGroup)?
    private var drag: (seam: Seam, start: CGPoint, frames: [CGWindowID: CGRect],
                       elements: [CGWindowID: AXUIElement], applied: Date)?

    init() {
        panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                        backing: .buffered, defer: true)
        panel.level = .floating
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.ignoresMouseEvents = false
        panel.collectionBehavior = [.canJoinAllSpaces, .transient, .ignoresCycle]
        panel.animationBehavior = .none
        panel.contentView = view
        view.onDown = { [weak self] in self?.beginDrag() }
        view.onDrag = { [weak self] in self?.continueDrag(final: false) }
        view.onUp = { [weak self] in self?.continueDrag(final: true) }
    }

    func start() {
        guard monitors.isEmpty else { return }
        let moved: NSEvent.EventTypeMask = [.mouseMoved]
        if let g = NSEvent.addGlobalMonitorForEvents(matching: moved, handler: { [weak self] _ in
            MainActor.assumeIsolated { self?.pointerMoved() }
        }) { monitors.append(g) }
        if let l = NSEvent.addLocalMonitorForEvents(matching: moved, handler: { [weak self] e in
            MainActor.assumeIsolated { self?.pointerMoved() }
            return e
        }) { monitors.append(l) }
    }

    func stop() {
        monitors.forEach(NSEvent.removeMonitor)
        monitors = []
        hide()
    }

    // MARK: Showing

    /// Main display height, to turn AppKit's bottom-left points into the
    /// window server's top-left ones and back.
    private var flipHeight: CGFloat { NSScreen.screens.first?.frame.height ?? 0 }

    private func pointerMoved() {
        guard drag == nil else { return }
        let m = NSEvent.mouseLocation
        let p = CGPoint(x: m.x, y: flipHeight - m.y)
        if let s = shown, s.seam.rect(thickness: 24).contains(p) { return }
        for g in groups() where !g.minimized {
            let frames = frames(g)
            for seam in Snap.seams(frames) where seam.rect(thickness: 10).contains(p) {
                // Only when the group's windows are what's under the pointer
                // on both sides, not something lying on top of them.
                guard ownsBothSides(of: seam, at: p, group: g) else { continue }
                show(seam, group: g)
                return
            }
        }
        hide()
    }

    private func ownsBothSides(of seam: Seam, at p: CGPoint, group: SnapGroup) -> Bool {
        let ids = Set(group.members.map(\.windowID))
        let own = ProcessInfo.processInfo.processIdentifier
        let windows = Spaces.realWindows(Spaces.screenWindows()).filter { $0.pid != own && $0.alpha > 0.01 }
        let reach = seam.gap / 2 + 8
        let sides = seam.vertical
            ? [CGPoint(x: seam.position - reach, y: p.y), CGPoint(x: seam.position + reach, y: p.y)]
            : [CGPoint(x: p.x, y: seam.position - reach), CGPoint(x: p.x, y: seam.position + reach)]
        return sides.allSatisfy { point in
            windows.first { $0.bounds.contains(point) }.map { ids.contains($0.id) } ?? false
        }
    }

    private func show(_ seam: Seam, group: SnapGroup) {
        shown = (seam, group)
        place(seam)
        view.vertical = seam.vertical
        if !panel.isVisible { panel.orderFrontRegardless() }
    }

    private func place(_ seam: Seam) {
        let r = seam.rect(thickness: 14)
        panel.setFrame(NSRect(x: r.minX, y: flipHeight - r.maxY, width: r.width, height: r.height), display: true)
    }

    func hide() {
        guard drag == nil else { return }
        shown = nil
        if panel.isVisible { panel.orderOut(nil) }
    }

    // MARK: Dragging

    private func beginDrag() {
        guard let s = shown else { return }
        let frames = frames(s.group)
        var elements: [CGWindowID: AXUIElement] = [:]
        for m in s.group.members where (s.seam.before + s.seam.after).contains(m.windowID) {
            elements[m.windowID] = Windows.element(pid: m.pid, windowID: m.windowID)
        }
        let m = NSEvent.mouseLocation
        drag = (s.seam, CGPoint(x: m.x, y: flipHeight - m.y), frames, elements, .distantPast)
        view.dragging = true
    }

    private func continueDrag(final: Bool) {
        guard var d = drag else { return }
        let m = NSEvent.mouseLocation
        let p = CGPoint(x: m.x, y: flipHeight - m.y)
        let delta = d.seam.vertical ? p.x - d.start.x : p.y - d.start.y
        let target = Snap.moving(d.seam, to: d.seam.position + delta, frames: d.frames)
        // About 60 times a second: apps redraw at their own pace, and asking
        // faster only queues up work for them.
        if final || Date().timeIntervalSince(d.applied) > 1.0 / 60 {
            for (id, f) in target { if let e = d.elements[id] { Windows.setFrame(e, to: f) } }
            d.applied = Date()
            drag = d
            if let moved = Snap.seams(d.frames.merging(target) { _, new in new })
                .first(where: { $0.vertical == d.seam.vertical && Set($0.before) == Set(d.seam.before) }) {
                place(moved)
            }
        }
        guard final else { return }
        drag = nil
        view.dragging = false
        didResize(target)
        shown = nil
        pointerMoved()
    }
}

/// The handle itself: a faint line along the seam with a pill in its middle.
private final class SeamView: NSView {
    var onDown: () -> Void = {}
    var onDrag: () -> Void = {}
    var onUp: () -> Void = {}
    var vertical = true { didSet { needsDisplay = true; window?.invalidateCursorRects(for: self) } }
    var dragging = false { didSet { needsDisplay = true } }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.cursorUpdate, .activeAlways, .inVisibleRect],
                                       owner: self))
        super.updateTrackingAreas()
    }

    override func cursorUpdate(with event: NSEvent) {
        (vertical ? NSCursor.resizeLeftRight : NSCursor.resizeUpDown).set()
    }

    override func draw(_ dirtyRect: NSRect) {
        let b = bounds
        let line = vertical
            ? NSRect(x: b.midX - 1, y: b.minY + 6, width: 2, height: b.height - 12)
            : NSRect(x: b.minX + 6, y: b.midY - 1, width: b.width - 12, height: 2)
        NSColor.white.withAlphaComponent(dragging ? 0.45 : 0.25).setFill()
        NSBezierPath(roundedRect: line, xRadius: 1, yRadius: 1).fill()
        let long: CGFloat = dragging ? 56 : 44
        let pill = vertical
            ? NSRect(x: b.midX - 3, y: b.midY - long / 2, width: 6, height: long)
            : NSRect(x: b.midX - long / 2, y: b.midY - 3, width: long, height: 6)
        let shape = NSBezierPath(roundedRect: pill, xRadius: 3, yRadius: 3)
        NSColor.black.withAlphaComponent(0.35).setStroke()
        shape.lineWidth = 1
        NSColor.white.withAlphaComponent(dragging ? 1 : 0.9).setFill()
        shape.fill()
        shape.stroke()
    }

    override func mouseDown(with event: NSEvent) {
        (vertical ? NSCursor.resizeLeftRight : NSCursor.resizeUpDown).set()
        onDown()
    }
    override func mouseDragged(with event: NSEvent) { onDrag() }
    override func mouseUp(with event: NSEvent) { onUp() }
}
