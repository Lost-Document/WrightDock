import AppKit

// `--self-test` runs the checks in SelfTest.swift and exits, without starting the app.
if CommandLine.arguments.contains("--self-test") {
    exit(MainActor.assumeIsolated { SelfTest.run() })
}

// `--restore-switcher` turns the macOS ⌘Tab switcher back on and exits. The
// switcher watchdog runs this if Vertical Dock stops without cleaning up.
if CommandLine.arguments.contains("--restore-switcher") {
    SystemSwitcher.restore()
    exit(0)
}

MainActor.assumeIsolated {
    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.delegate = delegate
    app.setActivationPolicy(.accessory)
    app.run()
}
