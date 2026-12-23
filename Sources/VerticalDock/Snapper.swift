import AppKit
import DockCore

/// Drag a window to a screen edge and it snaps there: the left or right
/// edge for that half, a corner for that quarter, the top for the whole
/// screen. An outline shows the place before you let go.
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
    private lazy var outline = Outline()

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
    private static func pointer() -> CGPoint {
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
    }

    func dragged(to p: CGPoint) {
        guard let held, Settings.shared.snap else { return }
        guard let target = Arrange.snap(pointer: p, screen: Self.screenFrame()) else {
            if box != nil { box = nil; outline.hide() }
            return
        }
        if !moving {
            // Moved, and still the size it was: it's the window being dragged.
            guard let now = Self.bounds(of: held.id), now.origin != held.start.origin,
                  abs(now.width - held.start.width) < 1, abs(now.height - held.start.height) < 1 else { return }
            moving = true
        }
        guard target != box else { return }
        box = target
        outline.show(Arrange.frame(of: target, in: Placer.usableArea(), gap: Settings.shared.gap.points))
    }

    func up() {
        defer { cancel() }
        guard let held else { return }
        let only = NSEvent.modifierFlags.contains(.option)
        guard let box else {
            // Not snapped, but a pane of the split that's out may have been
            // resized, or dragged onto another. Looked at once, when the app
            // has had a moment to finish.
            guard !only else { return }
            let pointer = Self.pointerForChecks ?? Self.pointer()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) {
                guard let end = Self.bounds(of: held.id), end != held.start else { return }
                Store.shared.windowLetGo(held.id, from: held.start, to: end, at: pointer)
            }
            return
        }
        let window = WindowInfo(id: held.id, pid: held.pid, title: "", minimized: false)
        Store.shared.noteInput()
        // The app is still finishing its own drag: placing reads the window
        // back and sets it again until it's there. Holding ⌥ moves only this window.
        Store.shared.tile(window, box, alone: only, snapped: true)
    }

    private func cancel() {
        held = nil
        moving = false
        box = nil
        outline.hide()
    }

    /// For checks from Terminal.
    var describe: String {
        guard let box else { return held == nil ? "idle" : "held" }
        return Arrange.named.first { $0.1 == box }?.0.replacingOccurrences(of: " ", with: "_") ?? "somewhere"
    }
}

/// The outline of where a dragged window will land.
private final class Outline {
    private let panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)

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
        view.layer?.borderColor = NSColor.controlAccentColor.withAlphaComponent(0.9).cgColor
        view.layer?.backgroundColor = NSColor.controlAccentColor.withAlphaComponent(0.18).cgColor
        panel.contentView = view
    }

    /// `frame` has the top left of the main display as origin.
    func show(_ frame: CGRect) {
        guard let screen = NSScreen.screens.first else { return }
        let f = NSRect(x: frame.minX, y: screen.frame.maxY - frame.maxY, width: frame.width, height: frame.height).insetBy(dx: 3, dy: 3)
        if panel.isVisible {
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
