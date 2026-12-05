import AppKit
import os

/// Keeps the dock's strip of the screen free of windows, when "Keep space for
/// it" is on.
///
/// macOS lets only its own Dock and menu bar set screen space aside, so a
/// snapping tool or macOS's own tiling puts windows at the screen's edge,
/// under the dock. This puts them right straight after: it listens for
/// windows moving, resizing, or opening (through Accessibility) and fixes one
/// within a few hundredths of a second, plus a check twice a second for
/// anything missed. Never while a mouse button is down, so a window you're
/// dragging isn't pulled from under you: it's fixed the moment you let go.
///
/// A window against the screen's left edge (snapped, tiled, or zoomed) keeps
/// its right edge and gives up its left part, so a pair snapped side by side
/// stays side by side. A window just overlapping the strip slides right.
@MainActor
final class SpaceReserver {
    private var timer: Timer?
    private var mouseUp: Any?
    private var launchWatch: [NSObjectProtocol] = []
    private var observers: [pid_t: AXObserver] = [:]
    private var pendingSweep: DispatchWorkItem?
    /// Windows that wouldn't move, and how often they've been tried.
    private var refused: [CGWindowID: Int] = [:]
    /// When each window was last moved, to notice an app moving it straight back.
    private var recentMoves: [CGWindowID: [Date]] = [:]
    private var leftAlone: [CGWindowID: Date] = [:]

    /// Until when nothing is moved. A window minimizing or coming back is
    /// drawn shrinking into the macOS Dock, through the dock's strip:
    /// moving it then would stop it halfway (a minimize undone, a window
    /// sent back down).
    nonisolated private static let quiet = OSAllocatedUnfairLock(initialState: Date.distantPast)

    /// Leaves windows alone for a moment. Safe from any thread.
    nonisolated static func holdStill(for seconds: TimeInterval = 1.0) {
        let until = Date().addingTimeInterval(seconds)
        quiet.withLock { $0 = max($0, until) }
    }

    nonisolated static var isHoldingStill: Bool { quiet.withLock { $0 > Date() } }

    func start() {
        guard timer == nil else { return }
        timer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.sweep() }
        }
        mouseUp = NSEvent.addGlobalMonitorForEvents(matching: .leftMouseUp) { [weak self] _ in
            MainActor.assumeIsolated { self?.sweepSoon() }
        }
        let center = NSWorkspace.shared.notificationCenter
        launchWatch = [
            center.addObserver(forName: NSWorkspace.didLaunchApplicationNotification, object: nil, queue: .main) { [weak self] n in
                let app = n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
                MainActor.assumeIsolated { if let app { self?.observe(app) } }
            },
            center.addObserver(forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: .main) { [weak self] n in
                let app = n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
                MainActor.assumeIsolated { if let app { self?.forget(app.processIdentifier) } }
            },
        ]
        NSWorkspace.shared.runningApplications.forEach(observe)
        sweep()
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        if let mouseUp { NSEvent.removeMonitor(mouseUp) }
        mouseUp = nil
        launchWatch.forEach(NSWorkspace.shared.notificationCenter.removeObserver)
        launchWatch = []
        for pid in Array(observers.keys) { forget(pid) }
        refused = [:]
        recentMoves = [:]
        leftAlone = [:]
    }

    /// Starts or stops to match the setting.
    func apply() {
        if Preferences.shared.docked == .off { stop() } else { start() }
    }

    // MARK: Listening

    private func observe(_ app: NSRunningApplication) {
        let pid = app.processIdentifier
        guard app.activationPolicy == .regular, pid != ProcessInfo.processInfo.processIdentifier,
              observers[pid] == nil, Windows.isAllowed else { return }
        var made: AXObserver?
        let callback: AXObserverCallback = { _, _, name, refcon in
            guard let refcon else { return }
            let n = name as String
            if n == kAXWindowMiniaturizedNotification || n == kAXWindowDeminiaturizedNotification {
                SpaceReserver.holdStill()
            }
            let me = Unmanaged<SpaceReserver>.fromOpaque(refcon).takeUnretainedValue()
            MainActor.assumeIsolated { me.sweepSoon() }
        }
        guard AXObserverCreate(pid, callback, &made) == .success, let observer = made else { return }
        let element = AXUIElementCreateApplication(pid)
        let me = Unmanaged.passUnretained(self).toOpaque()
        for name in [kAXWindowMovedNotification, kAXWindowResizedNotification, kAXWindowCreatedNotification,
                     kAXWindowMiniaturizedNotification, kAXWindowDeminiaturizedNotification] {
            AXObserverAddNotification(observer, element, name as CFString, me)
        }
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
        observers[pid] = observer
    }

    private func forget(_ pid: pid_t) {
        guard let observer = observers.removeValue(forKey: pid) else { return }
        CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
    }

    /// A window moved: fix it once it has settled (a tiling animation sends a
    /// burst of moves), which is a few hundredths of a second.
    private func sweepSoon() {
        pendingSweep?.cancel()
        let work = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.sweep() } }
        pendingSweep = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.06, execute: work)
    }

    // MARK: Fixing

    private func sweep() {
        let reserved = DockPanelController.reservedWidth
        guard reserved > 0, Windows.isAllowed, NSEvent.pressedMouseButtons == 0 else { return }
        if SpaceReserver.isHoldingStill {
            // Look again once it's over, rather than wait for the timer.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
                MainActor.assumeIsolated { self?.sweepSoon() }
            }
            return
        }
        // Allowed only after starting: start listening now.
        if observers.isEmpty { NSWorkspace.shared.runningApplications.forEach(observe) }
        // The dock is on the main display; window positions are in screen
        // coordinates with the main display's top left at 0, 0.
        let display = CGDisplayBounds(CGMainDisplayID())
        let edge = display.minX + reserved
        let own = ProcessInfo.processInfo.processIdentifier
        let now = Date()
        leftAlone = leftAlone.filter { $0.value > now }
        let overlapping = Spaces.realWindows(Spaces.screenWindows()).filter { w in
            w.pid != own && w.alpha > 0.01 && leftAlone[w.id] == nil
                // A few points' overlap is left: where the macOS Dock holds the
                // space it can fall just short, and moving a window for that
                // would bring back the jump this avoids.
                // Tiny: a window mid-minimize, drawn as a small square.
                && w.bounds.width > 60 && w.bounds.height > 60
                && w.bounds.minX < edge - 3 && w.bounds.maxX > display.minX
                && display.intersects(w.bounds)
        }
        for w in SpaceReserver.toMove(overlapping, refused: refused) {
            // An app that keeps putting its window back: stop for a while
            // rather than fight it.
            let moves = (recentMoves[w.id] ?? []).filter { now.timeIntervalSince($0) < 3 }
            if moves.count >= 4 {
                leftAlone[w.id] = now.addingTimeInterval(15)
                recentMoves[w.id] = nil
                continue
            }
            recentMoves[w.id] = moves + [now]
            let frame = SpaceReserver.target(for: w.bounds, edge: edge, screen: display)
            if !Windows.setFrame(pid: w.pid, windowID: w.id, to: frame) {
                refused[w.id, default: 0] += 1
            }
        }
    }

    /// Where a window overlapping the strip goes. Against the screen's left
    /// edge, it gives up its left part and keeps its right edge (snapped and
    /// tiled windows stay lined up with their neighbours). Otherwise, or if
    /// that would leave it under 320pt wide, it slides right, narrowed only if
    /// it would run off the screen.
    nonisolated static func target(for frame: CGRect, edge: CGFloat, screen: CGRect) -> CGRect {
        let againstEdge = frame.minX <= screen.minX + 2
        if againstEdge && frame.maxX - edge >= 320 {
            return CGRect(x: edge, y: frame.minY, width: frame.maxX - edge, height: frame.height)
        }
        let width = min(frame.width, max(screen.maxX - edge, 200))
        return CGRect(x: edge, y: frame.minY, width: width, height: frame.height)
    }

    /// A window that wouldn't move after three tries is left alone.
    nonisolated static func toMove(_ windows: [Spaces.ScreenWindow], refused: [CGWindowID: Int]) -> [Spaces.ScreenWindow] {
        windows.filter { (refused[$0.id] ?? 0) < 3 }
    }
}
