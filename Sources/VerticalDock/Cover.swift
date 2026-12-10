import AppKit
import ImageIO
import ScreenCaptureKit

/// Smooth motion: while the dock moves, resizes, hides or brings back windows,
/// a snapshot of how the screen was sits over it, and then fades away over
/// what's really there. All the sliding, resizing and minimize animations
/// happen underneath, out of sight; what you see is one dissolve from before
/// to after. Needs Screen Recording (the snapshot) and is off without it.
///
/// The snapshot is taken ahead of time, while the dock is open, so a click
/// never waits for one. Without a fresh one, an action just runs as before.
@MainActor
final class Cover {
    static let shared = Cover()

    /// Whether macOS lets the dock see the screen.
    static var isAllowed: Bool { CGPreflightScreenCaptureAccess() }
    static func requestPermission() { _ = CGRequestScreenCaptureAccess() }
    static func openPermissionSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
            NSWorkspace.shared.open(url)
        }
    }

    /// How long a snapshot stays good for, if the windows haven't changed.
    static let freshFor: TimeInterval = 4
    /// A cover never stays longer than this, whatever the action is doing.
    static let longest: TimeInterval = 1.6
    /// A switch: the old windows fade away, then the new ones fade in.
    static let fadeOutTime: TimeInterval = 0.09
    static let fadeInTime: TimeInterval = 0.13
    static let gap: TimeInterval = 0.02
    static let level = NSWindow.Level(rawValue: Int(CGShieldingWindowLevel()) - 8)

    /// `windows`: the windows on their own. `desk`: the desktop alone, behind them.
    private struct Shot { let windows: CGImage; let desk: CGImage?; let screen: NSScreen }
    private var shots: [Shot] = []
    private var shotAt = Date.distantPast
    /// How the windows stood when the snapshot was taken: ids, places and order.
    private var shotSignature = ""
    private var capturing = false
    private var timer: Timer?

    private var panels: [NSPanel] = []
    private var windowLayers: [CALayer] = []
    private var deskLayers: [CALayer] = []
    private var holds = 0
    private var lifted: [(NSWindow, NSWindow.Level)] = []
    private var shownAt = Date.distantPast
    private var generation = 0

    private static let tracing = ProcessInfo.processInfo.environment["VD_COVERLOG"] != nil
    private func trace(_ s: @autoclosure () -> String) {
        guard Self.tracing else { return }
        print(String(format: "%.3f", Date().timeIntervalSince1970.truncatingRemainder(dividingBy: 1000)), s())
        fflush(stdout)
    }

    var enabled: Bool { Preferences.shared.smoothMotion && Self.isAllowed }

    // MARK: Keeping a snapshot ready

    /// On while something is on screen that can start an action: the dock
    /// open, or the switcher.
    func keepFresh(_ on: Bool) {
        if on, enabled, timer == nil {
            capture()
            timer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.tick() }
            }
        } else if !on {
            timer?.invalidate()
            timer = nil
        }
    }

    /// The windows as they stand: every normal window on screen, front to
    /// back, with where it is. A snapshot only stands for the screen while
    /// this is the same as when it was taken, so a stale one is never shown.
    private func signature() -> String {
        let own = ProcessInfo.processInfo.processIdentifier
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        return list.compactMap { w -> String? in
            guard (w[kCGWindowLayer as String] as? Int) == 0,
                  (w[kCGWindowOwnerPID as String] as? pid_t) != own,
                  let id = w[kCGWindowNumber as String] as? Int,
                  let b = w[kCGWindowBounds as String] as? [String: CGFloat] else { return nil }
            return "\(id):\(Int(b["X"] ?? 0)),\(Int(b["Y"] ?? 0)),\(Int(b["Width"] ?? 0)),\(Int(b["Height"] ?? 0))"
        }.joined(separator: "|")
    }

    private func tick() {
        guard enabled else { return keepFresh(false) }
        // Nothing is captured over a drag, or while a cover is up, or again
        // when nothing has changed.
        guard holds == 0, NSEvent.pressedMouseButtons == 0, signature() != shotSignature else { return }
        capture()
    }

    private var waiters: [() -> Void] = []
    /// Set for the one call that follows a capture made on purpose.
    private var justCaptured = false

    /// Called first thing by an action that wants a cover. If the snapshot
    /// doesn't match the screen right now, takes a fresh one (a few hundredths
    /// of a second) and then runs the action again; true means the caller
    /// stops, it'll be run. A cover already up is shared; one still fading is
    /// dropped: it shows the screen from before the last action, which would
    /// ghost over this one.
    func hold(_ redo: @escaping () -> Void) -> Bool {
        guard enabled else { return false }
        trace("hold holds=\(holds) shots=\(shots.count) age=\(Date().timeIntervalSince(shotAt)) match=\(signature() == shotSignature)")
        if holds > 0 { return false }
        if justCaptured { justCaptured = false; return false }
        if !panels.isEmpty { generation += 1; hide() }
        if !shots.isEmpty, Date().timeIntervalSince(shotAt) < Self.freshFor, signature() == shotSignature { return false }
        capture { [weak self] in
            self?.trace("captured, redo")
            self?.justCaptured = true
            redo()
            self?.justCaptured = false
        }
        return true
    }

    func capture(then done: (() -> Void)? = nil) {
        guard enabled, panels.isEmpty else { return done?() ?? () }
        if capturing {
            if let done { waiters.append(done) }
            return
        }
        if let done { waiters.append(done) }
        capturing = true
        let before = signature()
        let own = ProcessInfo.processInfo.processIdentifier
        Task { @MainActor [weak self] in
            var found: [Shot] = []
            if let content = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true) {
                let windows = content.windows.filter { $0.windowLayer == 0 && $0.owningApplication?.processID != own && $0.isOnScreen }
                // The desktop alone (wallpaper, desktop icons): what shows between
                // the old windows going and the new ones coming.
                let desktop = content.windows.filter { $0.windowLayer < 0 && $0.isOnScreen }
                func grab(_ display: SCDisplay, _ list: [SCWindow]) async -> CGImage? {
                    let filter = SCContentFilter(display: display, including: list)
                    let config = SCStreamConfiguration()
                    let scale = CGFloat(filter.pointPixelScale)
                    config.width = Int(filter.contentRect.width * scale)
                    config.height = Int(filter.contentRect.height * scale)
                    config.showsCursor = false
                    config.backgroundColor = .clear
                    config.capturesAudio = false
                    return try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
                }
                for display in content.displays {
                    guard let screen = NSScreen.screens.first(where: {
                        ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID) == display.displayID
                    }) else { continue }
                    guard let image = await grab(display, windows) else { continue }
                    let desk = desktop.isEmpty ? nil : await grab(display, desktop)
                    found.append(Shot(windows: image, desk: desk, screen: screen))
                }
            }
            guard let self else { return }
            self.capturing = false
            // Taken while something was moving: not a picture of any one moment.
            self.trace("capture done found=\(found.count) stable=\(self.signature() == before)")
            if !found.isEmpty, self.signature() == before {
                self.shots = found
                self.shotAt = Date()
                self.shotSignature = before
            }
            let done = self.waiters
            self.waiters = []
            done.forEach { $0() }
        }
    }

    // MARK: Covering

    /// Puts the snapshot up, over everything but the dock. Returns whether it
    /// did: nil with smooth motion off, no permission, or no fresh snapshot.
    /// Every `begin` that returned a token must be matched by an `end`.
    func begin() -> Int? {
        guard enabled else { return nil }
        trace("begin holds=\(holds) panels=\(panels.count) match=\(signature() == shotSignature) age=\(Date().timeIntervalSince(shotAt))")
        if holds > 0 {
            holds += 1
            return generation
        }
        // One still fading shows the screen from before the last action.
        if !panels.isEmpty { generation += 1; hide() }
        guard !shots.isEmpty, Date().timeIntervalSince(shotAt) < Self.freshFor, signature() == shotSignature else { return nil }
        holds = 1
        generation += 1
        shownAt = Date()
        show()
        return armWatchdog()
    }

    /// Whatever the action does, it can't leave the cover up.
    private func armWatchdog() -> Int {
        let mine = generation
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.longest) { [weak self] in
            guard let self, self.generation == mine, !self.panels.isEmpty else { return }
            self.holds = 0
            self.fade(after: 0)
        }
        return generation
    }

    /// The action is done (`settle`: how long its last movement still needs
    /// to land, e.g. a window growing out of the Dock). Fades once every
    /// holder has ended.
    func end(_ token: Int?, settle: TimeInterval = 0.06) {
        trace("end token=\(String(describing: token)) holds=\(holds) settle=\(settle)")
        guard token != nil, holds > 0 else { return }
        holds -= 1
        if holds == 0 { fade(after: settle) }
    }

    /// Debug: the first snapshot, as a PNG.
    func writeShot(to path: String) {
        guard let image = shots.first?.windows,
              let dest = CGImageDestinationCreateWithURL(URL(fileURLWithPath: path) as CFURL, "public.png" as CFString, 1, nil) else { return }
        CGImageDestinationAddImage(dest, image, nil)
        CGImageDestinationFinalize(dest)
    }

    private func show() {
        hide()
        for shot in shots {
            let panel = NSPanel(contentRect: shot.screen.frame, styleMask: [.borderless, .nonactivatingPanel],
                                backing: .buffered, defer: false)
            panel.level = Self.level // above even the animation macOS draws for a window leaving or returning
            panel.isOpaque = false
            panel.backgroundColor = .clear
            panel.hasShadow = false
            panel.ignoresMouseEvents = true
            panel.animationBehavior = .none
            panel.sharingType = .readOnly // recordings show what you see
            panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
            let view = NSView(frame: NSRect(origin: .zero, size: shot.screen.frame.size))
            view.wantsLayer = true
            let stack = CALayer()
            stack.frame = view.bounds
            func picture(_ image: CGImage) -> CALayer {
                let layer = CALayer()
                layer.frame = view.bounds
                layer.contents = image
                layer.contentsGravity = .resize
                layer.contentsScale = shot.screen.backingScaleFactor
                return layer
            }
            if let desk = shot.desk {
                let layer = picture(desk)
                stack.addSublayer(layer)
                deskLayers.append(layer)
            }
            let layer = picture(shot.windows)
            stack.addSublayer(layer)
            windowLayers.append(layer)
            // Only the screen the windows live on: the menu bar and the macOS
            // Dock stay live, and so do the dock's own windows (cut out).
            let frame = shot.screen.frame
            let area = shot.screen.visibleFrame.offsetBy(dx: -frame.minX, dy: -frame.minY)
            let cut = CGMutablePath()
            cut.addRect(area)
            let mask = CAShapeLayer()
            mask.frame = view.bounds
            mask.path = cut
            mask.fillRule = .evenOdd
            stack.mask = mask
            view.layer?.addSublayer(stack)
            panel.contentView = view
            panel.orderFrontRegardless()
            panels.append(panel)
        }
        // The dock's own windows ride above the cover, so they are never
        // cut out of it (a cut leaves a seam) and stay live.
        for w in NSApp.windows where w.isVisible && !panels.contains(where: { $0 === w }) {
            lifted.append((w, w.level))
            w.level = NSWindow.Level(rawValue: Self.level.rawValue + 1 + max(0, w.level.rawValue - NSWindow.Level.floating.rawValue))
        }
    }

    private func fade(after delay: TimeInterval) {
        let mine = generation
        let deadline = Date().addingTimeInterval(delay + 0.5)
        var last = ""
        var steady = 0
        // Waits for the windows to stop moving (two looks the same, 40 ms
        // apart), so what's revealed is where things came to rest.
        func settle() {
            guard self.generation == mine, self.holds == 0, !self.panels.isEmpty else { return }
            let now = self.signature()
            steady = now == last ? steady + 1 : 0
            last = now
            if steady < 2, Date() < deadline {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.04) { MainActor.assumeIsolated { settle() } }
                return
            }
            self.dissolve(mine)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { MainActor.assumeIsolated { settle() } }
    }

    private func dissolve(_ mine: Int) {
        trace("dissolve")
        let total = Self.fadeOutTime + Self.gap + Self.fadeInTime
        CATransaction.begin()
        CATransaction.setCompletionBlock { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.generation == mine, self.holds == 0 else { return }
                self.hide()
                // What's on screen once it has come to rest is the next "before".
                self.shotAt = .distantPast
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { MainActor.assumeIsolated { self.capture() } }
            }
        }
        let now = CACurrentMediaTime()
        func fade(_ layer: CALayer, after delay: TimeInterval, for time: TimeInterval) {
            let a = CABasicAnimation(keyPath: "opacity")
            a.fromValue = 1
            a.toValue = 0
            a.beginTime = now + delay
            a.duration = time
            a.timingFunction = CAMediaTimingFunction(controlPoints: 0.4, 0, 0.6, 1)
            a.fillMode = .both
            a.isRemovedOnCompletion = false
            layer.opacity = 0
            layer.add(a, forKey: "fade")
        }
        // Like a switch: the old windows go (the desktop is all there is for
        // a moment), then the new ones come in. Nothing moves, only opacity.
        let hasDesk = !deskLayers.isEmpty
        for layer in windowLayers { fade(layer, after: 0, for: hasDesk ? Self.fadeOutTime : total * 0.7) }
        for layer in deskLayers { fade(layer, after: Self.fadeOutTime + Self.gap, for: Self.fadeInTime) }
        CATransaction.commit()
    }

    private func hide() {
        for (w, level) in lifted { w.level = level }
        lifted.removeAll()
        panels.forEach { $0.orderOut(nil) }
        panels.removeAll()
        windowLayers.removeAll()
        deskLayers.removeAll()
    }
}
