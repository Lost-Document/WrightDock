#if DEMO
import AppKit
import DockCore

/// What scripts/check-update.sh runs. Not in the app people get.
enum Demo {
    static func run() {
        if Bundle.main.bundleIdentifier?.hasSuffix(".updatecheck") == true { UpdateCheck.run() }
    }
}

/// An old copy that finds, checks, installs and opens a newer one by itself.
private enum UpdateCheck {
    static func run() -> Never {
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        let log = URL(fileURLWithPath: Bundle.main.object(forInfoDictionaryKey: "VDCheckLog") as! String)
        func say(_ s: String) {
            let old = (try? String(contentsOf: log, encoding: .utf8)) ?? ""
            try? (old + s + "\n").write(to: log, atomically: true, encoding: .utf8)
        }
        say("running \(Links.version)")
        if Links.version != "1.0.0" { exit(0) }
        let updates = Updates.shared
        updates.onChange = {
            say(updates.menuTitle)
            if updates.menuTitle.hasPrefix("Restart") { updates.act() }
        }
        updates.start()
        updates.installs = true
        updates.lookQuietly()
        app.run()
        exit(0)
    }
}
#endif
