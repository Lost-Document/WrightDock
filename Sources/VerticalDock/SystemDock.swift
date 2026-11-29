import AppKit

/// Hides the macOS Dock while Vertical Dock runs, and always puts it back.
///
/// The Dock is never disabled. Its settings are changed so it stays out of sight
/// (auto-hide with a very long delay, on the right edge, at its smallest
/// size), after the user's own values are saved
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
    private let hiddenValues: [(String, CFPropertyList)] = [
        // Away from Vertical Dock: dragging a file to the left edge would pop
        // the Dock out there (drags ignore the delay), and Mission Control,
        // which always shows the Dock, would cover Vertical Dock.
        ("orientation", "right" as CFString),
        ("autohide", true as CFBoolean),
        ("autohide-delay", 1000.0 as CFNumber),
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
