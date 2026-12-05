import AppKit

/// Keeps the dock's strip of the screen free of windows, when "Keep space for
/// it" is on.
///
/// macOS lets only its own Dock and menu bar set screen space aside, so this
/// does what third-party docks do: when a window overlaps the strip, it's
/// moved out (and narrowed if it would no longer fit). Twice a second it reads
/// where windows are, which needs no permission and costs next to nothing;
/// only a window that overlaps is touched, through Accessibility. Never while
/// a mouse button is down, so a window you're dragging isn't pulled from
/// under you: it's moved once you let go.
@MainActor
final class SpaceReserver {
    private var timer: Timer?
    /// Windows that wouldn't move, and how often they've been tried.
    private var refused: [CGWindowID: Int] = [:]

    func start() {
        guard timer == nil else { return }
        timer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.sweep() }
        }
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        refused = [:]
    }

    /// Starts or stops to match the setting.
    func apply() {
        if Preferences.shared.docked == .off { stop() } else { start() }
    }

    private func sweep() {
        let reserved = DockPanelController.reservedWidth
        guard reserved > 0, Windows.isAllowed, NSEvent.pressedMouseButtons == 0 else { return }
        // The dock is on the main display; window positions are in screen
        // coordinates with the main display's top left at 0, 0.
        let display = CGDisplayBounds(CGMainDisplayID())
        let edge = display.minX + reserved
        let own = ProcessInfo.processInfo.processIdentifier
        let overlapping = Spaces.realWindows(Spaces.screenWindows()).filter { w in
            w.pid != own && w.alpha > 0.01
                && w.bounds.minX < edge - 1 && w.bounds.maxX > display.minX
                && display.intersects(w.bounds)
        }
        for w in SpaceReserver.toMove(overlapping, refused: refused) {
            if !Windows.moveRight(pid: w.pid, windowID: w.id, minX: edge, maxX: display.maxX) {
                refused[w.id, default: 0] += 1
            }
        }
    }

    /// A window that wouldn't move after three tries is left alone.
    nonisolated static func toMove(_ windows: [Spaces.ScreenWindow], refused: [CGWindowID: Int]) -> [Spaces.ScreenWindow] {
        windows.filter { (refused[$0.id] ?? 0) < 3 }
    }
}
