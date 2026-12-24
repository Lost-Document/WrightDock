import AppKit
import DockCore

/// Drag a window to a screen edge and it snaps there: the left or right
/// edge for that half, a corner for that quarter, the top for the whole
/// screen. An outline shows the place before you let go, and one for each
/// window that would make way. A pane of the split that's out can also be
/// dropped on another pane, beside one, or pulled out loose.
///
/// Nothing is watched on a timer. A press notes which window is under the
/// pointer; when the pointer reaches an edge with the button still down,
/// that window is looked at once more, and only if it has moved without
/// changing size (so it's being dragged, not resized, and it isn't a
/// drag of something inside the window) does the outline appear.
final class Snapper {
    static let shared = Snapper()

    private struct Held { var id: CGWindowID; var pid: pid_t; var start: CGRect }

    private var monitors: [Any] = []
    private var held: Held?
    private var moving = false
    private(set) var box: CGRect?
    /// What letting go here does, when that's something else than snapping.
    private var drop: (what: Drop, now: CGRect)?
    /// It's a pane, or in a place the dock put it in (looked up once, when it starts moving).
    private var followed = false
    private var press = CGPoint.zero
    /// The other windows on screen as they were when the drag began.
    private var others: [(WindowInfo, CGRect)] = []
    private(set) var ghosts: [Store.Ghost] = []
    private let outlines = Outlines()

    private init() {}

    /// On while the setting is on. Needs Accessibility to place the window.
    func sync() {
        let want = Settings.shared.snap || Settings.shared.makeRoom
        if want, monitors.isEmpty {
            let add = { (mask: NSEvent.EventTypeMask, action: @escaping () -> Void) in
                self.monitors.append(NSEvent.addGlobalMonitorForEvents(matching: mask) { _ in action() } as Any)
            }
            add(.leftMouseDown) { [weak self] in self?.down(at: Self.pointer()) }
            add(.leftMouseDragged) { [weak self] in self?.dragged(to: Self.pointer()) }
            add(.leftMouseUp) { [weak self] in self?.up() }
        } else if !want, !monitors.isEmpty {
            monitors.forEach(NSEvent.removeMonitor)
            monitors = []
            cancel()
        }
    }

    /// Where a check from Terminal says the pointer is.
    static var pointerForChecks: CGPoint?

    /// The pointer with the top left of the main display as origin, as windows are measured.
    static func pointer() -> CGPoint {
        let p = NSEvent.mouseLocation
        return CGPoint(x: p.x, y: (NSScreen.screens.first?.frame.maxY ?? 0) - p.y)
    }

    private static func screenFrame() -> CGRect {
        guard let s = NSScreen.screens.first else { return .zero }
        return CGRect(x: 0, y: 0, width: s.frame.width, height: s.frame.height)
    }

    /// The ordinary window on top at this point, and where it is.
    private static func window(at p: CGPoint) -> Held? {
        let me = ProcessInfo.processInfo.processIdentifier
        for w in Spaces.screenWindows() where w.bounds.contains(p) {
            guard w.pid != me, w.alpha > 0.01, w.bounds.width >= 60, w.bounds.height >= 40 else { continue }
            return Held(id: w.id, pid: w.pid, start: w.bounds)
        }
        return nil
    }

    private static func bounds(of id: CGWindowID) -> CGRect? {
        guard let list = CGWindowListCopyWindowInfo([.optionIncludingWindow], id) as? [[String: Any]],
              let b = list.first?[kCGWindowBounds as String] as? [String: CGFloat] else { return nil }
        return CGRect(x: b["X"] ?? 0, y: b["Y"] ?? 0, width: b["Width"] ?? 0, height: b["Height"] ?? 0)
    }

    func down(at p: CGPoint) {
        cancel()
        guard AX.trusted else { return }
        held = Self.window(at: p)
        press = p
        followed = held.map { Store.shared.follows($0.id, at: $0.start) } ?? false
    }

    func dragged(to p: CGPoint) {
        guard let held else { return }
        let target = Settings.shared.snap ? Arrange.snap(pointer: p, screen: Self.screenFrame()) : nil
        guard target != nil || followed || moving else { return }
        if !moving {
            // Moved, and still the size it was: it's the window being dragged.
            guard hypot(p.x - press.x, p.y - press.y) >= 6, let now = Self.bounds(of: held.id), now.origin != held.start.origin,
                  abs(now.width - held.start.width) < 1, abs(now.height - held.start.height) < 1 else { return }
            moving = true
            others = Spaces.screenWindows().filter { $0.id != held.id && $0.bounds.width >= 200 && $0.bounds.height >= 150 }
                .map { (WindowInfo(id: $0.id, pid: $0.pid, title: "", minimized: false), $0.bounds) }
            if followed { Handles.shared.covered = true }
        }
        let window = WindowInfo(id: held.id, pid: held.pid, title: "", minimized: false)
        let only = NSEvent.modifierFlags.contains(.option)
        box = target
        if let target {
            drop = nil
            show(Store.shared.ghosts(placing: window, in: target, alone: only, others: others))
        } else if followed, !only {
            // The window moves with the pointer, so where it is needn't be asked each time.
            let now = held.start.offsetBy(dx: p.x - press.x, dy: p.y - press.y)
            guard let (what, shown) = Store.shared.drop(window, from: held.start, now: now, press: press, at: p) else { drop = nil; show([]); return }
            drop = (what, now)
            show(shown)
        } else {
            drop = nil
            show([])
        }
    }

    private func show(_ new: [Store.Ghost]) {
        guard new != ghosts else { return }
        ghosts = new
        outlines.show(new)
    }

    func up() {
        defer { cancel() }
        guard let held else { return }
        let only = NSEvent.modifierFlags.contains(.option)
        let window = WindowInfo(id: held.id, pid: held.pid, title: "", minimized: false)
        if let box {
            Store.shared.noteInput()
            // The app is still finishing its own drag: placing reads the window
            // back and sets it again until it's there. Holding ⌥ moves only this window.
            Store.shared.tile(window, box, alone: only, snapped: true)
            return
        }
        guard !only else { return }
        let pointer = Self.pointerForChecks ?? Self.pointer(), drop = drop
        // Looked at once more, when the app has had a moment to finish.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) {
            guard let end = Self.bounds(of: held.id), end != held.start else { return }
            if let drop { Store.shared.letGo(window, drop.what, now: end, at: pointer) } else { Store.shared.windowLetGo(held.id, from: held.start, to: end) }
        }
    }

    private func cancel() {
        held = nil
        moving = false
        followed = false
        box = nil
        drop = nil
        others = []
        show([])
        Handles.shared.covered = false
    }

    /// For checks from Terminal.
    var describe: String {
        guard let box else { return held == nil ? "idle" : "held" }
        return Arrange.named.first { $0.1 == box }?.0.replacingOccurrences(of: " ", with: "_") ?? "somewhere"
    }
}

/// Where the dragged window will land, and where the ones it moves will go.
private final class Outlines {
    private var all: [Outline] = []

    func show(_ ghosts: [Store.Ghost]) {
        while all.count < ghosts.count { all.append(Outline()) }
        for (i, outline) in all.enumerated() {
            if i < ghosts.count { outline.show(ghosts[i]) } else { outline.hide() }
        }
    }
}

private final class Outline {
    private let panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
    private let icon = NSImageView()
    private let label = NSTextField(labelWithString: "")
    private let tag = NSStackView()
    private var pid: pid_t = 0

    init() {
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
        panel.animationBehavior = .none
        let view = NSView()
        view.wantsLayer = true
        view.layer?.cornerRadius = 12
        view.layer?.borderWidth = 2
        panel.contentView = view
        // Whose place it is, on a dark tag that reads over any window.
        label.font = .systemFont(ofSize: 13, weight: .medium)
        label.textColor = .white
        label.lineBreakMode = .byTruncatingTail
        tag.orientation = .horizontal
        tag.spacing = 6
        tag.edgeInsets = NSEdgeInsets(top: 6, left: 10, bottom: 6, right: 12)
        tag.wantsLayer = true
        tag.layer?.cornerRadius = 9
        tag.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.72).cgColor
        tag.addArrangedSubview(icon)
        tag.addArrangedSubview(label)
        tag.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(tag)
        NSLayoutConstraint.activate([
            tag.centerXAnchor.constraint(equalTo: view.centerXAnchor), tag.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            tag.widthAnchor.constraint(lessThanOrEqualTo: view.widthAnchor, constant: -12).withPriority(.defaultHigh),
            icon.widthAnchor.constraint(equalToConstant: 22), icon.heightAnchor.constraint(equalToConstant: 22),
        ])
    }

    /// The ghost's frame has the top left of the main display as origin.
    func show(_ ghost: Store.Ghost) {
        guard let screen = NSScreen.screens.first, let layer = panel.contentView?.layer else { return }
        let color = ghost.main ? NSColor.controlAccentColor : .systemGray
        layer.borderColor = color.withAlphaComponent(0.9).cgColor
        layer.backgroundColor = color.withAlphaComponent(ghost.main ? 0.2 : 0.28).cgColor
        label.stringValue = ghost.label
        if pid != ghost.pid {
            pid = ghost.pid
            icon.image = NSRunningApplication(processIdentifier: ghost.pid)?.icon
        }
        let f = NSRect(x: ghost.frame.minX, y: screen.frame.maxY - ghost.frame.maxY, width: ghost.frame.width, height: ghost.frame.height).insetBy(dx: 3, dy: 3)
        if panel.isVisible {
            // One that follows the pointer keeps up with it; a change of plan glides.
            if panel.frame.size == f.size { panel.setFrame(f, display: true); return }
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.12
                panel.animator().setFrame(f, display: true)
            }
        } else {
            panel.setFrame(f, display: true)
            panel.alphaValue = 0
            panel.orderFrontRegardless()
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.1
                panel.animator().alphaValue = 1
            }
        }
    }

    func hide() {
        guard panel.isVisible else { return }
        panel.orderOut(nil)
    }
}

private extension NSLayoutConstraint {
    func withPriority(_ p: NSLayoutConstraint.Priority) -> NSLayoutConstraint { priority = p; return self }
}
