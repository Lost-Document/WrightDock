import AppKit
import Carbon.HIToolbox
import DockCore

/// The app switcher: hold ⌘ (or ⌥), Tab to step, let go to switch. It shows
/// in the dock itself, as the same rows.
///
/// Every key is a system-wide hot key, so the dock never needs the keyboard
/// and the app you're in keeps it until you let go.
final class AppSwitcher {
    static let shared = AppSwitcher()

    private var applied: SwitcherKey = .off
    private var triggers: [UInt32] = []
    private var session: [UInt32] = []
    private var poll: Timer?
    private var reassert: Timer?
    private var showWork: DispatchWorkItem?
    private var upReadings = 0

    private var modifier: UInt32 { applied == .command ? UInt32(cmdKey) : UInt32(optionKey) }
    private var heldFlag: CGEventFlags { applied == .command ? .maskCommand : .maskAlternate }

    /// Brings the shortcuts in line with the setting.
    func sync() {
        let wanted = Settings.shared.switcher
        guard wanted != applied else { return }
        finish(confirm: false)
        triggers.forEach { HotKeys.shared.unregister($0) }
        triggers = []
        reassert?.invalidate()
        reassert = nil
        SystemSwitcher.restore()
        applied = wanted
        Settings.shared.switcherProblem = nil
        guard wanted != .off else { return }

        let forward = HotKeys.shared.register(keyCode: UInt32(kVK_Tab), modifiers: modifier) { [weak self] in self?.step(1) }
        let backward = HotKeys.shared.register(keyCode: UInt32(kVK_Tab), modifiers: modifier | UInt32(shiftKey)) { [weak self] in self?.step(-1) }
        triggers = [forward, backward].compactMap { $0 }
        guard forward != nil else {
            Settings.shared.switcherProblem = "\(wanted.label) is taken by another app, so the switcher is off."
            return
        }
        if wanted == .command {
            // macOS's own ⌘Tab is turned off only now that ours is in place.
            guard SystemSwitcher.isAvailable else {
                Settings.shared.switcherProblem = "This macOS won't let ⌘Tab be replaced. ⌥Tab works."
                return
            }
            SystemSwitcher.replace()
            // macOS turns its own back on after sleep and at other moments.
            reassert = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { _ in SystemSwitcher.replace() }
        }
    }

    private func step(_ direction: Int) {
        let store = Store.shared
        if store.isSwitching {
            store.stepApp(direction)
            return
        }
        guard store.beginSwitch(backward: direction < 0) else { return }
        session = [
            HotKeys.shared.register(keyCode: UInt32(kVK_Escape), modifiers: modifier) { [weak self] in self?.finish(confirm: false) },
            HotKeys.shared.register(keyCode: UInt32(kVK_DownArrow), modifiers: modifier) { store.moveSelection(1) },
            HotKeys.shared.register(keyCode: UInt32(kVK_UpArrow), modifiers: modifier) { store.moveSelection(-1) },
            HotKeys.shared.register(keyCode: UInt32(kVK_RightArrow), modifiers: modifier) { store.stepApp(1) },
            HotKeys.shared.register(keyCode: UInt32(kVK_LeftArrow), modifiers: modifier) { store.stepApp(-1) },
        ].compactMap { $0 }
        let codes = KeyboardLayout.latinKeyCodes()
        if let q = codes["q"], let id = HotKeys.shared.register(keyCode: q, modifiers: modifier, { [weak self] in
            store.quitSwitcherSelection()
            if !store.isSwitching { self?.finish(confirm: false) }
        }) { session.append(id) }
        if let h = codes["h"], let id = HotKeys.shared.register(keyCode: h, modifiers: modifier, { store.hideSwitcherSelection() }) {
            session.append(id)
        }

        // A quick tap switches without the dock opening at all.
        let work = DispatchWorkItem { DockController.shared.showSwitcher() }
        showWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12, execute: work)

        // Letting go usually happens while another app has the keyboard, so the
        // key's real state is read. Two readings in a row say it's up, so one
        // stale reading can't end the switcher early.
        upReadings = 0
        poll = Timer.scheduledTimer(withTimeInterval: 0.015, repeats: true) { [weak self] _ in
            guard let self else { return }
            let held = CGEventSource.flagsState(.hidSystemState).contains(self.heldFlag)
            self.upReadings = held ? 0 : self.upReadings + 1
            if self.upReadings >= 2 { self.finish(confirm: true) }
        }
        RunLoop.main.add(poll!, forMode: .common)
    }

    /// Ends the switcher without picking.
    func cancel() { finish(confirm: false) }

    private func finish(confirm: Bool) {
        poll?.invalidate()
        poll = nil
        showWork?.cancel()
        showWork = nil
        session.forEach { HotKeys.shared.unregister($0) }
        session = []
        guard Store.shared.isSwitching else { return }
        Store.shared.endSwitch(confirm: confirm)
        DockController.shared.hideSwitcher()
    }
}

/// Turns the macOS ⌘Tab switcher off and back on.
///
/// macOS has no public way to do this. These window server functions are what
/// other switchers use; they're looked up when the app runs, so if a future
/// macOS removes them, ⌘Tab is simply unavailable.
///
/// Only what this app turned off is turned back on. What was turned off is
/// written to a file first, so a watchdog can turn it back on if Vertical Dock
/// crashes, by starting it with `--restore-switcher`.
enum SystemSwitcher {
    /// macOS's ⌘Tab and ⌘⇧Tab shortcuts.
    private static let shortcuts: [Int32] = [1, 2]

    private typealias SetEnabled = @convention(c) (Int32, Bool) -> Int32
    private typealias IsEnabled = @convention(c) (Int32) -> Bool

    private static func function<T>(_ name: String, as: T.Type) -> T? {
        _ = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY)
        guard let p = dlsym(UnsafeMutableRawPointer(bitPattern: -2), name) else { return nil }
        return unsafeBitCast(p, to: T.self)
    }

    private static let setEnabled = function("CGSSetSymbolicHotKeyEnabled", as: SetEnabled.self)
    private static let isEnabled = function("CGSIsSymbolicHotKeyEnabled", as: IsEnabled.self)
    private static let marker = Store.directory.appendingPathComponent("switcher-restore.json")
    private static var watchdog: Process?

    static var isAvailable: Bool { setEnabled != nil && isEnabled != nil }

    private static func owned() -> Set<Int32> {
        guard let data = try? Data(contentsOf: marker), let ids = try? JSONDecoder().decode([Int32].self, from: data) else { return [] }
        return Set(ids)
    }

    /// Turns off the shortcuts that are on right now, recording them as ours
    /// before touching anything. Safe to call again: it only acts on what changed.
    static func replace() {
        guard let setEnabled, let isEnabled else { return }
        let onNow = Set(shortcuts.filter { isEnabled($0) })
        // Already off and ours from an earlier run: this process still has to
        // be the one whose watchdog gives it back.
        if onNow.isEmpty {
            if FileManager.default.fileExists(atPath: marker.path) { startWatchdog() }
            return
        }
        let mine = owned().union(onNow)
        guard let data = try? JSONEncoder().encode(mine.sorted()), (try? data.write(to: marker, options: .atomic)) != nil else { return }
        for id in onNow { _ = setEnabled(id, false) }
        startWatchdog()
    }

    /// Turns back on what this app turned off, then forgets it. Safe to call any time.
    static func restore() {
        guard FileManager.default.fileExists(atPath: marker.path) else { return }
        if let setEnabled { for id in owned() { _ = setEnabled(id, true) } }
        try? FileManager.default.removeItem(at: marker)
        try? FileManager.default.removeItem(at: marker.appendingPathExtension("owner"))
    }

    private static func startWatchdog() {
        let pid = String(ProcessInfo.processInfo.processIdentifier)
        try? pid.write(to: marker.appendingPathExtension("owner"), atomically: true, encoding: .utf8)
        if let w = watchdog, w.isRunning { return }
        guard let exe = Bundle.main.executablePath else { return }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = [
            "-c",
            "trap '' INT HUP; while kill -0 \"$1\" 2>/dev/null; do sleep 1; done; [ -f \"$2\" ] && [ \"$(cat \"$2.owner\" 2>/dev/null)\" = \"$1\" ] && \"$3\" --restore-switcher",
            "verticaldock-switcher-watchdog", pid, marker.path, exe,
        ]
        if (try? p.run()) != nil { watchdog = p }
    }
}
