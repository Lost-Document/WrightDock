import AppKit
import DockCore

/// Keeps the macOS Dock out of the way while WrightDock runs, and always
/// puts it back.
///
/// The Dock is never disabled. Its settings are changed so it either stays out
/// of sight (auto-hide with a delay so long it never shows), or, for the icon
/// strip, holds the strip's space: on the left, always showing, exactly as
/// wide, underneath the strip. Only the macOS Dock can set screen space aside,
/// so apps, zooming and tiling tools then leave the strip free by themselves.
///
/// Your own values are saved to a restore script before anything changes. It
/// runs when WrightDock quits, from a watchdog process if it crashes, or by
/// hand from Terminal.
final class SystemDock {
    static let shared = SystemDock()
    static let changed = Notification.Name("SystemDockChanged")

    enum Style: Equatable {
        case hidden
        case placeholder(width: CGFloat)
    }

    private let domain = "com.apple.dock" as CFString
    private let managedKeys = [
        "orientation", "autohide", "autohide-delay", "autohide-time-modifier", "no-bouncing", "launchanim",
        "tilesize", "magnification",
    ]

    let restoreScript: URL
    var restoreCommand: String { "sh " + restoreScript.path.replacingOccurrences(of: " ", with: "\\ ") }

    private(set) var appliedStyle: Style?
    private var appliedEdge: DockEdge?
    private var tilesizeOverride: Double?
    private var watchdog: Process?
    private var widthTimer: Timer?
    private var misses = 0

    private init() {
        restoreScript = Store.directory.appendingPathComponent("restore-dock.sh")
    }

    /// The style that fits the settings now.
    var wantedStyle: Style {
        let s = Settings.shared
        return s.mode == .strip && s.keepSpace && reachesStrip ? .placeholder(width: s.metrics.stripWidth) : .hidden
    }

    /// With another display further out on the strip's side, macOS would put
    /// the Dock over there: in sight, and keeping the wrong space.
    private var reachesStrip: Bool {
        let all = NSScreen.screens.map(\.frame)
        guard let main = all.first else { return true }
        return Arrange.isOutermost(main, among: Array(all.dropFirst()), onRight: Settings.shared.edge == .right)
    }

    /// True while the Dock's settings are changed. The restore script exists only then.
    var isChanged: Bool { FileManager.default.fileExists(atPath: restoreScript.path) }

    /// True while the Dock is holding the strip's space.
    var holdsSpace: Bool {
        if case .placeholder = appliedStyle { return isChanged }
        return false
    }

    /// Brings the Dock in line with the settings. Does nothing if it already is.
    func sync() {
        if Settings.shared.hideSystemDock {
            if wantedStyle != appliedStyle || appliedEdge != Settings.shared.edge || !isChanged { apply(wantedStyle) }
        } else if isChanged {
            restore()
        }
    }

    private func values(for style: Style) -> [(String, CFPropertyList)] {
        switch style {
        case .placeholder(let width):
            return [
                ("orientation", Settings.shared.edge.rawValue as CFString),
                ("autohide", false as CFBoolean),
                ("no-bouncing", true as CFBoolean),
                ("launchanim", false as CFBoolean),
                ("tilesize", (tilesizeOverride ?? DockSizing.tilesize(forWidth: Double(width))) as CFNumber),
                ("magnification", false as CFBoolean),
            ]
        case .hidden:
            return [
                // Same edge as WrightDock, so windows minimize toward it.
                ("orientation", Settings.shared.edge.rawValue as CFString),
                ("autohide", true as CFBoolean),
                ("autohide-delay", 1_000_000.0 as CFNumber), // about 11 days
                ("autohide-time-modifier", 0.0 as CFNumber),
                ("no-bouncing", true as CFBoolean),
                ("launchanim", false as CFBoolean),
                ("tilesize", 16 as CFNumber),
                ("magnification", false as CFBoolean),
            ]
        }
    }

    private func apply(_ style: Style) {
        // Your values are saved only once: if the script exists, it already holds them.
        // And if they can't be saved, nothing is changed: there'd be no way back.
        if !isChanged, !writeRestoreScript() { return }
        if style != appliedStyle {
            tilesizeOverride = nil
            misses = 0
        }
        for (key, value) in values(for: style) {
            CFPreferencesSetAppValue(key as CFString, value, domain)
        }
        CFPreferencesAppSynchronize(domain)
        restartDock()
        startWatchdog()
        appliedStyle = style
        appliedEdge = Settings.shared.edge
        NotificationCenter.default.post(name: Self.changed, object: nil)
        widthTimer?.invalidate()
        widthTimer = nil
        if case .placeholder(let width) = style {
            widthTimer = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] _ in self?.verify(width) }
        }
    }

    /// macOS versions size the Dock a little differently. While it holds the
    /// space, the width it really keeps is checked; if it's off, the icon size
    /// is corrected. Three misses in a row and it stops trying.
    private func verify(_ width: CGFloat) {
        guard appliedStyle == .placeholder(width: width), isChanged, let screen = NSScreen.screens.first else {
            widthTimer?.invalidate()
            widthTimer = nil
            return
        }
        let kept = Settings.shared.edge == .right ? screen.frame.maxX - screen.visibleFrame.maxX : screen.visibleFrame.minX - screen.frame.minX
        guard abs(kept - width) > 1 else {
            misses = 0
            widthTimer?.invalidate() // It holds; nothing more to check.
            widthTimer = nil
            return
        }
        misses += 1
        guard misses <= 3 else {
            widthTimer?.invalidate()
            widthTimer = nil
            return
        }
        CFPreferencesAppSynchronize(domain)
        let intended = tilesizeOverride ?? DockSizing.tilesize(forWidth: Double(width))
        let current = (CFPreferencesCopyAppValue("tilesize" as CFString, domain) as? NSNumber)?.doubleValue
        let autohide = (CFPreferencesCopyAppValue("autohide" as CFString, domain) as? NSNumber)?.boolValue
        if current == intended, autohide == false, kept >= 1 {
            // The settings held; this macOS just sizes the Dock differently.
            tilesizeOverride = max(16, intended + Double(width - kept))
        }
        apply(.placeholder(width: width))
    }

    func restore() {
        widthTimer?.invalidate()
        widthTimer = nil
        defer {
            appliedStyle = nil
            NotificationCenter.default.post(name: Self.changed, object: nil)
        }
        guard isChanged else { return }
        run("/bin/sh", [restoreScript.path])
    }

    private func writeRestoreScript() -> Bool {
        var lines = [
            "#!/bin/sh",
            "# Puts your macOS Dock settings back to how they were before WrightDock changed them.",
            "# WrightDock runs this when it quits. To run it yourself:",
            "#   \(restoreCommand)",
            "",
        ]
        CFPreferencesAppSynchronize(domain)
        for key in managedKeys {
            lines.append(Self.restoreLine(key, CFPreferencesCopyAppValue(key as CFString, domain)))
        }
        lines += ["killall Dock", "rm -f \"$0\" \"$0.owner\"", ""]
        do {
            try lines.joined(separator: "\n").write(to: restoreScript, atomically: true, encoding: .utf8)
            return true
        } catch {
            NSLog("WrightDock: couldn't save the Dock restore script, so the macOS Dock is left alone: \(error.localizedDescription)")
            return false
        }
    }

    static func restoreLine(_ key: String, _ value: Any?) -> String {
        let base = "defaults write com.apple.dock \(key)"
        if let n = value as? NSNumber {
            if CFGetTypeID(n) == CFBooleanGetTypeID() { return "\(base) -bool \(n.boolValue ? "true" : "false")" }
            return "\(base) -float \(n.doubleValue)"
        }
        if let s = value as? String, !s.contains("'") { return "\(base) -string '\(s)'" }
        // The key wasn't set before, so remove it to get the macOS default back.
        return "defaults delete com.apple.dock \(key) 2>/dev/null"
    }

    private func restartDock() { run("/usr/bin/killall", ["Dock"]) }

    private func run(_ tool: String, _ arguments: [String]) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = arguments
        do {
            try p.run()
            p.waitUntilExit()
        } catch {
            NSLog("WrightDock: couldn't run \(tool): \(error.localizedDescription)")
        }
    }

    /// A tiny shell process that outlives a crash: when WrightDock's process
    /// is gone and the restore script is still there and still this process's,
    /// it runs the script. After a normal quit the script is already gone.
    private func startWatchdog() {
        let pid = String(ProcessInfo.processInfo.processIdentifier)
        try? pid.write(to: restoreScript.appendingPathExtension("owner"), atomically: true, encoding: .utf8)
        if let w = watchdog, w.isRunning { return }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = [
            "-c",
            "trap '' INT HUP; while kill -0 \"$1\" 2>/dev/null; do sleep 1; done; [ -f \"$2\" ] && [ \"$(cat \"$2.owner\" 2>/dev/null)\" = \"$1\" ] && /bin/sh \"$2\"",
            "verticaldock-watchdog", pid, restoreScript.path,
        ]
        do {
            try p.run()
            watchdog = p
        } catch {
            NSLog("WrightDock: couldn't start the Dock watchdog: \(error.localizedDescription)")
        }
    }
}
