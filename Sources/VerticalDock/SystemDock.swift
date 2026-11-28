import AppKit

/// Hides the macOS Dock while Vertical Dock runs, and always puts it back.
///
/// The Dock is never disabled. Its settings are changed so it stays out of sight
/// (auto-hide with a very long delay), after the user's own values are saved
/// to a restore script. That script runs when Vertical Dock quits, from a
/// watchdog process if Vertical Dock crashes, or by hand from Terminal.
@MainActor
final class SystemDock {
    static let shared = SystemDock()

    private let domain = "com.apple.dock" as CFString
    private let managedKeys = [
        "orientation", "autohide", "autohide-delay", "autohide-time-modifier", "no-bouncing", "launchanim",
    ]
    private let hiddenValues: [(String, CFPropertyList)] = [
        // Same edge as Vertical Dock: maximized windows then stop at the left edge.
        ("orientation", "left" as CFString),
        ("autohide", true as CFBoolean),
        ("autohide-delay", 1000.0 as CFNumber),
        ("autohide-time-modifier", 0.0 as CFNumber),
        ("no-bouncing", true as CFBoolean),
        ("launchanim", false as CFBoolean),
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
        if !isHidden { writeRestoreScript() }
        for (key, value) in hiddenValues {
            CFPreferencesSetAppValue(key as CFString, value, domain)
        }
        CFPreferencesAppSynchronize(domain)
        restartDock()
        startWatchdog()
    }

    func restore() {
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

    private nonisolated static func restoreLine(_ key: String, _ value: Any?) -> String {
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
        if let w = watchdog, w.isRunning { return }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = [
            "-c",
            "while kill -0 \"$1\" 2>/dev/null; do sleep 1; done; if [ -f \"$2\" ]; then /bin/sh \"$2\"; fi",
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
