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

    /// How long a snapshot stays good for. The dock refreshes it twice a second.
    static let freshFor: TimeInterval = 1.2
    /// A cover never stays longer than this, whatever the action is doing.
    static let longest: TimeInterval = 1.6
    static let fadeTime: TimeInterval = 0.26

    private struct Shot { let image: CGImage; let screen: NSScreen }
    private var shots: [Shot] = []
    private var shotAt = Date.distantPast
    private var capturing = false
    private var timer: Timer?

    private var panels: [NSPanel] = []
    private var layers: [CALayer] = []
    private var holds = 0
    private var shownAt = Date.distantPast
    private var generation = 0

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

    private func tick() {
        guard enabled else { return keepFresh(false) }
        // Nothing is captured over a drag, or while a cover is up.
        guard holds == 0, NSEvent.pressedMouseButtons == 0 else { return }
        capture()
    }

    func capture() {
        guard enabled, !capturing, panels.isEmpty else { return }
        capturing = true
        let own = ProcessInfo.processInfo.processIdentifier
        Task { @MainActor [weak self] in
            var found: [Shot] = []
            if let content = try? await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true) {
                let windows = content.windows.filter { $0.windowLayer == 0 && $0.owningApplication?.processID != own && $0.isOnScreen }
                for display in content.displays {
                    guard let screen = NSScreen.screens.first(where: {
                        ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID) == display.displayID
                    }) else { continue }
                    let filter = SCContentFilter(display: display, including: windows)
                    let config = SCStreamConfiguration()
                    let scale = CGFloat(filter.pointPixelScale)
                    config.width = Int(filter.contentRect.width * scale)
                    config.height = Int(filter.contentRect.height * scale)
                    config.showsCursor = false
                    config.backgroundColor = .clear
                    config.capturesAudio = false
                    if let image = try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config) {
                        found.append(Shot(image: image, screen: screen))
                    }
                }
            }
            guard let self else { return }
            self.capturing = false
            if !found.isEmpty { self.shots = found; self.shotAt = Date() }
        }
    }

    // MARK: Covering

    /// Puts the snapshot up, over everything but the dock. Returns whether it
    /// did: nil with smooth motion off, no permission, or no fresh snapshot.
    /// Every `begin` that returned a token must be matched by an `end`.
    func begin() -> Int? {
        guard enabled else { return nil }
        if holds > 0 {
            holds += 1
            return generation
        }
        // Still fading from the last one: take it back up, it's the same "before".
        if !panels.isEmpty {
            holds = 1
            generation += 1
            shownAt = Date()
            layers.forEach { $0.removeAllAnimations(); $0.opacity = 1 }
            return armWatchdog()
        }
        guard !shots.isEmpty, Date().timeIntervalSince(shotAt) < Self.freshFor else { return nil }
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
        guard token != nil, holds > 0 else { return }
        holds -= 1
        if holds == 0 { fade(after: settle) }
    }

    /// Debug: the first snapshot, as a PNG.
    func writeShot(to path: String) {
        guard let image = shots.first?.image,
              let dest = CGImageDestinationCreateWithURL(URL(fileURLWithPath: path) as CFURL, "public.png" as CFString, 1, nil) else { return }
        CGImageDestinationAddImage(dest, image, nil)
        CGImageDestinationFinalize(dest)
    }

    private func show() {
        hide()
        for shot in shots {
            let panel = NSPanel(contentRect: shot.screen.frame, styleMask: [.borderless, .nonactivatingPanel],
                                backing: .buffered, defer: false)
            panel.level = NSWindow.Level(rawValue: 2) // over windows, under the dock
            panel.isOpaque = false
            panel.backgroundColor = .clear
            panel.hasShadow = false
            panel.ignoresMouseEvents = true
            panel.animationBehavior = .none
            panel.sharingType = .none
            panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
            let view = NSView(frame: NSRect(origin: .zero, size: shot.screen.frame.size))
            view.wantsLayer = true
            let layer = CALayer()
            layer.frame = view.bounds
            layer.contents = shot.image
            layer.contentsGravity = .resize
            layer.contentsScale = shot.screen.backingScaleFactor
            view.layer?.addSublayer(layer)
            panel.contentView = view
            panel.orderFrontRegardless()
            panels.append(panel)
            layers.append(layer)
        }
    }

    private func fade(after delay: TimeInterval) {
        let mine = generation
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self, self.generation == mine, self.holds == 0, !self.panels.isEmpty else { return }
            let curve = CAMediaTimingFunction(controlPoints: 0.25, 0.8, 0.25, 1)
            CATransaction.begin()
            CATransaction.setAnimationDuration(Self.fadeTime)
            CATransaction.setAnimationTimingFunction(curve)
            CATransaction.setCompletionBlock { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, self.generation == mine, self.holds == 0 else { return }
                    self.hide()
                    // What's on screen now is the next "before".
                    self.shotAt = .distantPast
                    self.capture()
                }
            }
            // Only the opacity changes: the picture stays exactly where it was,
            // so nothing seems to slide or shift as it goes.
            for layer in self.layers { layer.opacity = 0 }
            CATransaction.commit()
        }
    }

    private func hide() {
        panels.forEach { $0.orderOut(nil) }
        panels.removeAll()
        layers.removeAll()
    }
}
