import AppKit

/// Hides the macOS Dock while Vertical Dock runs, and always puts it back.
///
/// The Dock is never disabled. Its settings are changed so it stays out of sight
/// (auto-hide with a very long delay, on Vertical Dock's edge, at its smallest
/// size), or, docked as icons, so it holds Vertical Dock's space: on its edge,
/// always showing, exactly as wide, underneath Vertical Dock. Only the macOS
/// Dock can set screen space aside, so then apps, zooming, and every tiling
/// tool leave that strip free by themselves. The user's own values are saved
/// to a restore script. That script runs when Vertical Dock quits, from a
/// watchdog process if Vertical Dock crashes, or by hand from Terminal.
@MainActor
final class SystemDock {
    static let shared = SystemDock()

    private let domain = "com.apple.dock" as CFString
    private let managedKeys = [
        "orientation", "autohide", "autohide-delay", "autohide-time-modifier", "no-bouncing", "launchanim",
        "tilesize", "magnification",
    ]
    /// How the Dock is kept out of the way.
    enum Style: Equatable {
        /// Auto-hidden with a delay so long it never shows.
        case hidden
        /// Showing, under Vertical Dock, sized so macOS keeps `width` points free.
        case placeholder(width: CGFloat)
    }

    /// The style for the current settings: docked as icons, the Dock holds the
    /// space. Full mode is wider than the Dock can be, so it's hidden there.
    var style: Style {
        Preferences.shared.docked == .icons ? .placeholder(width: DockPanelController.iconWidth) : .hidden
    }
    private(set) var appliedStyle: Style?

    /// True while the Dock is holding Vertical Dock's space.
    var isPlaceholder: Bool {
        if case .placeholder = appliedStyle { return isHidden }
        return false
    }

    /// The Dock's icon size that sets `width` points aside on its edge. Measured
    /// on macOS 26-27: icon size + 20pt up to 44 (64pt), then it jumps to
    /// + 26pt from 48. In the jump, the closest below; the rest is left to
    /// moving windows.
    nonisolated static func tilesize(forWidth width: CGFloat) -> CGFloat {
        if width <= 64 { return max(16, width - 20) }
        if width < 74 { return 44 }
        return min(128, width - 26)
    }

    private func values(for style: Style) -> [(String, CFPropertyList)] {
        guard case .placeholder(let width) = style else { return hiddenValues }
        return [
            ("orientation", "left" as CFString),
            ("autohide", false as CFBoolean),
            ("no-bouncing", true as CFBoolean),
            ("launchanim", false as CFBoolean),
            ("tilesize", (tilesizeOverride ?? Self.tilesize(forWidth: width)) as CFNumber),
            ("magnification", false as CFBoolean),
        ]
    }

    /// A corrected icon size, if the Dock turned out wider or narrower than
    /// the measurements say (another macOS version).
    private var tilesizeOverride: CGFloat?

    private let hiddenValues: [(String, CFPropertyList)] = [
        // Same edge as Vertical Dock, so windows minimize toward it. (Dragging
        // a file to that edge can still pop the Dock out: drags skip the delay.)
        ("orientation", "left" as CFString),
        ("autohide", true as CFBoolean),
        ("autohide-delay", 1_000_000.0 as CFNumber), // about 11 days
        ("autohide-time-modifier", 0.0 as CFNumber),
        ("no-bouncing", true as CFBoolean),
        ("launchanim", false as CFBoolean),
        // Smallest size, so the strip Mission Control shows is thin.
        ("tilesize", 16 as CFNumber),
        ("magnification", false as CFBoolean),
    ]

    let restoreScript: URL
    /// What to type in Terminal to put the Dock back by hand.
    let restoreCommand = "sh ~/Library/Application\\ Support/VerticalDock/restore-dock.sh"
    private var watchdog: Process?

    private init() {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("VerticalDock", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        restoreScript = dir.appendingPathComponent("restore-dock.sh")
    }

    /// The user's choice, kept across launches.
    var wantsHidden: Bool {
        get { UserDefaults.standard.bool(forKey: "hideSystemDock") }
        set { UserDefaults.standard.set(newValue, forKey: "hideSystemDock") }
    }

    /// True while the Dock's settings are changed. The restore script exists only then.
    var isHidden: Bool { FileManager.default.fileExists(atPath: restoreScript.path) }

    func applyPreferenceAtLaunch() {
        if wantsHidden {
            hide()
        } else if isHidden {
            restore() // Left over from a run that didn't clean up.
        }
    }

    func setHidden(_ hidden: Bool) {
        wantsHidden = hidden
        if hidden { hide() } else { restore() }
    }

    func hide() {
        // Save the user's values only once: if the script exists, it already holds them.
        if !isHidden { writeRestoreScript() } else { addMissingRestoreLines() }
        let style = self.style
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
        NotificationCenter.default.post(name: Self.changed, object: nil)
        if case .placeholder(let width) = style { startChecking(width) }
    }

    /// Posted when the Dock is hidden, put back, or changes style.
    static let changed = Notification.Name("SystemDockChanged")

    /// The settings changed (docked style, text size): use the Dock style that
    /// fits now, if it's different.
    func settingsChanged() {
        guard wantsHidden else { return }
        if style != appliedStyle || !isHidden { hide() }
    }

    /// While the Dock holds the space, how much macOS keeps for it is checked
    /// every few seconds. A Dock that's still restarting can write its old
    /// size back over the new one (as when Vertical Dock is reinstalled, and
    /// the old copy's put-back and the new copy's settings meet), and macOS
    /// versions may size it differently. If it's off, the settings are written
    /// again, with the icon size corrected if they had held. Three misses in a
    /// row and it stops trying until the next change.
    private var widthTimer: Timer?
    private var misses = 0

    private func startChecking(_ width: CGFloat) {
        widthTimer?.invalidate()
        widthTimer = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.verify(width) }
        }
    }

    private func verify(_ width: CGFloat) {
        guard appliedStyle == .placeholder(width: width), isHidden, let screen = NSScreen.screens.first else {
            widthTimer?.invalidate()
            widthTimer = nil
            return
        }
        let kept = screen.visibleFrame.minX - screen.frame.minX
        let wanted = min(width, 64) // in the jump above 64, 64 is the closest
        guard abs(kept - wanted) > 1 else { misses = 0; return }
        misses += 1
        guard misses <= 3 else { return }
        CFPreferencesAppSynchronize(domain)
        let intended = tilesizeOverride ?? Self.tilesize(forWidth: width)
        let current = (CFPreferencesCopyAppValue("tilesize" as CFString, domain) as? NSNumber).map { CGFloat($0.doubleValue) }
        let autohide = (CFPreferencesCopyAppValue("autohide" as CFString, domain) as? NSNumber)?.boolValue
        if current == intended && autohide == false && kept >= 1 {
            // The settings held; macOS just sizes the Dock differently.
            tilesizeOverride = max(16, intended + (wanted - kept))
        }
        hide()
    }

    func restore() {
        defer {
            appliedStyle = nil
            NotificationCenter.default.post(name: Self.changed, object: nil)
        }
        guard isHidden else { return }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = [restoreScript.path]
        do {
            try p.run()
            p.waitUntilExit()
        } catch {
            NSLog("VerticalDock: couldn't run the Dock restore script: \(error.localizedDescription)")
        }
    }

    private func writeRestoreScript() {
        var lines = [
            "#!/bin/sh",
            "# Puts your macOS Dock settings back to how they were before Vertical Dock hid the Dock.",
            "# Vertical Dock runs this when it quits. To run it yourself:",
            "#   \(restoreCommand)",
            "",
        ]
        for key in managedKeys {
            lines.append(Self.restoreLine(key, CFPreferencesCopyAppValue(key as CFString, domain)))
        }
        lines += ["killall Dock", "rm -f \"$0\"", ""]
        do {
            try lines.joined(separator: "\n").write(to: restoreScript, atomically: true, encoding: .utf8)
        } catch {
            NSLog("VerticalDock: couldn't save the Dock restore script: \(error.localizedDescription)")
        }
    }

    /// A restore script saved by an older version lacks keys added since. Their
    /// values haven't been changed yet, so the user's own ones are saved now.
    private func addMissingRestoreLines() {
        guard let script = try? String(contentsOf: restoreScript, encoding: .utf8) else { return }
        let missing = managedKeys.map { ($0, CFPreferencesCopyAppValue($0 as CFString, domain) as Any?) }
        let updated = Self.addingRestoreLines(to: script, values: missing)
        if updated != script { try? updated.write(to: restoreScript, atomically: true, encoding: .utf8) }
    }

    /// Adds a restore line, before "killall Dock", for each key the script doesn't mention.
    nonisolated static func addingRestoreLines(to script: String, values: [(String, Any?)]) -> String {
        var lines = script.components(separatedBy: "\n")
        let mentioned = { (key: String) in lines.contains { $0.hasPrefix("defaults ") && $0.split(separator: " ").contains(Substring(key)) } }
        let new = values.filter { !mentioned($0.0) }.map { restoreLine($0.0, $0.1) }
        guard !new.isEmpty else { return script }
        let at = lines.firstIndex(of: "killall Dock") ?? lines.count
        lines.insert(contentsOf: new, at: at)
        return lines.joined(separator: "\n")
    }

    /// Marks `file` as this process's, in a file next to it. A watchdog acts
    /// only on a file its own process claimed: when Vertical Dock is relaunched,
    /// the old copy's watchdog wakes a moment after the new copy has written its
    /// own file, and must leave that alone.
    nonisolated static func claim(_ file: URL) {
        try? String(ProcessInfo.processInfo.processIdentifier)
            .write(to: ownerFile(for: file), atomically: true, encoding: .utf8)
    }

    nonisolated static func ownerFile(for file: URL) -> URL { file.appendingPathExtension("owner") }

    /// Shell test, with the process id as $1 and the file as $2: the file
    /// exists and that process claimed it.
    nonisolated static let ownedTest = "[ -f \"$2\" ] && [ \"$(cat \"$2.owner\" 2>/dev/null)\" = \"$1\" ]"

    nonisolated static func restoreLine(_ key: String, _ value: Any?) -> String {
        let base = "defaults write com.apple.dock \(key)"
        if let n = value as? NSNumber {
            if CFGetTypeID(n) == CFBooleanGetTypeID() { return "\(base) -bool \(n.boolValue ? "true" : "false")" }
            return "\(base) -float \(n.doubleValue)"
        }
        if let s = value as? String, !s.contains("'") { return "\(base) -string '\(s)'" }
        // The key wasn't set before, so remove it to get the macOS default back.
        return "defaults delete com.apple.dock \(key) 2>/dev/null"
    }

    private func restartDock() {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/killall")
        p.arguments = ["Dock"]
        try? p.run()
        p.waitUntilExit()
    }

    /// A tiny shell process that outlives a crash: when Vertical Dock's process is
    /// gone and the restore script is still there, it runs the script. After a
    /// normal quit the script is already gone, so it does nothing.
    private func startWatchdog() {
        Self.claim(restoreScript)
        if let w = watchdog, w.isRunning { return }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = [
            "-c",
            "while kill -0 \"$1\" 2>/dev/null; do sleep 1; done; \(Self.ownedTest) && /bin/sh \"$2\"",
            "verticaldock-watchdog",
            String(ProcessInfo.processInfo.processIdentifier),
            restoreScript.path,
        ]
        do {
            try p.run()
            watchdog = p
        } catch {
            NSLog("VerticalDock: couldn't start the Dock watchdog: \(error.localizedDescription)")
        }
    }
}
