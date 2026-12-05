import AppKit
import Carbon.HIToolbox
import Combine

/// Hold ⌥ or ⌘ and tap Tab: the dock pops out with your open apps, most
/// recent first. Tab moves down, ⇧Tab up, a letter jumps, and letting go of
/// the held key switches. Esc cancels.
///
/// No permissions: every key is a system shortcut (`HotKeys`), registered only
/// while the switcher is showing, and letting go is noticed by checking the
/// key state, not by watching the keyboard.
@MainActor
final class AppSwitcher {
    private let store: DockStore
    private let panel: DockPanelController
    private var triggerIDs: [UInt32] = []
    private var sessionIDs: [UInt32] = []
    private var releasePoll: Timer?
    private var heldFlag: CGEventFlags = .maskCommand
    private var bag = Set<AnyCancellable>()

    init(store: DockStore, panel: DockPanelController) {
        self.store = store
        self.panel = panel
        store.pickSwitcherRow = { [weak self] index, window in
            self?.store.switcherIndex = index
            self?.store.switcherWindow = window
            self?.finish(confirm: true)
        }
        Preferences.shared.$switcherShortcut.removeDuplicates().dropFirst().receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.apply() }
            .store(in: &bag)
        observeWake()
    }

    /// Registers the chosen shortcut and, for ⌘Tab, takes over from the macOS switcher.
    func apply() {
        finish(confirm: false)
        triggerIDs.forEach { HotKeys.shared.unregister($0) }
        triggerIDs = []
        reconcileTimer?.invalidate()
        reconcileTimer = nil

        let prefs = Preferences.shared
        let choice = prefs.switcherShortcut
        prefs.switcherProblem = nil
        prefs.switcherNote = nil
        guard choice != .off else {
            SystemSwitcher.shared.setReplaced(false)
            return
        }

        if choice == .commandTab && !SystemSwitcher.shared.isAvailable {
            prefs.switcherProblem = "This version of macOS doesn't let Vertical Dock turn off its ⌘Tab switcher. Use ⌥Tab instead."
            SystemSwitcher.shared.setReplaced(false)
            return
        }

        let modifier = UInt32(choice == .commandTab ? cmdKey : optionKey)
        heldFlag = choice == .commandTab ? .maskCommand : .maskAlternate
        let tab = UInt32(kVK_Tab)
        let ids = [
            HotKeys.shared.register(keyCode: tab, modifiers: modifier) { [weak self] in self?.tab(backwards: false) },
            HotKeys.shared.register(keyCode: tab, modifiers: modifier | UInt32(shiftKey)) { [weak self] in self?.tab(backwards: true) },
        ]
        triggerIDs = ids.compactMap { $0 }
        let ready = triggerIDs.count == 2
        if !ready {
            prefs.switcherProblem = "\(choice.label) is already used by another app (Vorssaint or Raycast, for example). Turn it off there, or pick another shortcut."
        }
        // Turn the macOS switcher off only once ours is listening. Otherwise a
        // shortcut another app holds would leave no ⌘Tab switcher at all.
        SystemSwitcher.shared.setReplaced(choice == .commandTab && ready)
        if choice == .commandTab && ready { startReconciling() }
    }

    private var reconcileTimer: Timer?

    /// Another switcher (Vorssaint, say) can hold ⌘Tab and later let it go,
    /// and macOS can turn it back on. Every few seconds: take over whatever is
    /// on again, and say in Settings if another app is still holding it.
    private func startReconciling() {
        reconcile()
        reconcileTimer = Timer.scheduledTimer(withTimeInterval: 4, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.reconcile() }
        }
    }

    private func reconcile() {
        guard Preferences.shared.switcherShortcut == .commandTab, !triggerIDs.isEmpty else { return }
        SystemSwitcher.shared.setReplaced(true)
        let note = SystemSwitcher.shared.isHeldByAnotherApp
            ? "Another app has turned off the macOS ⌘Tab switcher and is probably catching ⌘Tab first, so its switcher shows instead of this one. Turn its switcher off (in Vorssaint: Use the Vorssaint switcher), or use ⌥Tab here."
            : nil
        if Preferences.shared.switcherNote != note { Preferences.shared.switcherNote = note }
    }

    /// macOS can turn its ⌘Tab back on while the Mac sleeps. A few seconds
    /// after waking, once the system has settled, take it over again.
    private func observeWake() {
        NSWorkspace.shared.notificationCenter
            .publisher(for: NSWorkspace.didWakeNotification)
            .delay(for: .seconds(3), scheduler: RunLoop.main)
            .sink { [weak self] _ in
                guard self != nil, Preferences.shared.switcherShortcut == .commandTab,
                      Preferences.shared.switcherProblem == nil else { return }
                SystemSwitcher.shared.setReplaced(true)
            }
            .store(in: &bag)
    }

    private func tab(backwards: Bool) {
        if store.isSwitching {
            store.moveSwitcher(backwards ? -1 : 1)
            return
        }
        guard store.beginSwitcher(backwards: backwards) else { return }
        pointerAtStart = NSEvent.mouseLocation
        panel.showForSwitcher()
        registerSessionKeys()
        // Letting go usually happens while another app has the keyboard, so
        // check the real key state rather than waiting for an event. Letting go
        // counts when two readings in a row (about 30ms) say the key is up, so
        // one stale reading can't end the switcher early.
        releasedReadings = 0
        releasePoll = Timer.scheduledTimer(withTimeInterval: 0.015, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.releasedReadings = self.isHeld ? 0 : self.releasedReadings + 1
                if self.releasedReadings >= 2 { self.finish(confirm: true) }
            }
        }
    }

    private var releasedReadings = 0
    private var pointerAtStart: NSPoint = .zero

    /// The keyboard hardware's own state. (The session state used before can
    /// lag behind it, which kept the switcher up after letting go.)
    private var isHeld: Bool {
        CGEventSource.flagsState(.hidSystemState).contains(heldFlag)
    }

    /// While the switcher shows: Esc, arrows, and a letter for each row.
    private func registerSessionKeys() {
        let modifier = UInt32(heldFlag == .maskCommand ? cmdKey : optionKey)
        var ids: [UInt32?] = [
            HotKeys.shared.register(keyCode: UInt32(kVK_Escape), modifiers: modifier) { [weak self] in self?.finish(confirm: false) },
            HotKeys.shared.register(keyCode: UInt32(kVK_DownArrow), modifiers: modifier) { [weak self] in self?.store.stepSwitcherRow(1) },
            HotKeys.shared.register(keyCode: UInt32(kVK_UpArrow), modifiers: modifier) { [weak self] in self?.store.stepSwitcherRow(-1) },
            HotKeys.shared.register(keyCode: UInt32(kVK_ANSI_Grave), modifiers: modifier) { [weak self] in self?.store.cycleSwitcherWindow() },
            HotKeys.shared.register(keyCode: UInt32(kVK_RightArrow), modifiers: modifier) { [weak self] in self?.store.moveSwitcher(1) },
            HotKeys.shared.register(keyCode: UInt32(kVK_LeftArrow), modifiers: modifier) { [weak self] in self?.store.moveSwitcher(-1) },
        ]
        let codes = KeyboardLayout.latinKeyCodes()
        if let q = codes["q"] {
            ids.append(HotKeys.shared.register(keyCode: q, modifiers: modifier) { [weak self] in
                guard let self else { return }
                self.store.quitSwitcherSelection()
                if !self.store.isSwitching { self.finish(confirm: false) } // quit the last one
            })
        }
        if let h = codes["h"] {
            ids.append(HotKeys.shared.register(keyCode: h, modifiers: modifier) { [weak self] in
                self?.store.hideSwitcherSelection()
            })
        }
        let hints = store.switcherHints
        for (ch, code) in codes {
            guard let target = hints.first(where: { $0.value == ch })?.key, case .app(let key) = target else { continue }
            ids.append(HotKeys.shared.register(keyCode: code, modifiers: modifier) { [weak self] in
                guard let self, let index = self.store.switcherApps?.firstIndex(where: { $0.key == key }) else { return }
                self.store.switcherIndex = index
                self.finish(confirm: true)
            })
        }
        sessionIDs = ids.compactMap { $0 }
    }

    private func finish(confirm: Bool) {
        releasePoll?.invalidate()
        releasePoll = nil
        sessionIDs.forEach { HotKeys.shared.unregister($0) }
        sessionIDs = []
        guard store.isSwitching else { return }
        let p = NSEvent.mouseLocation
        let moved = hypot(p.x - pointerAtStart.x, p.y - pointerAtStart.y) > 4
        panel.closeSwitcher(pointerMovedIn: moved) { store.endSwitcher(confirm: confirm) }
    }
}

/// Turns the macOS ⌘Tab switcher off and back on.
///
/// macOS has no public way to do this. These functions are part of macOS's
/// window server and are what other switchers use. They're looked up when the
/// app runs, so if a future macOS removes them, ⌘Tab is simply unavailable.
///
/// Only what this app turned off is turned back on: if another app (Raycast,
/// for example) had already turned ⌘Tab off, it stays off. What was turned off
/// is written to a file first, so a watchdog can turn it back on if Vertical
/// Dock crashes, by starting it with `--restore-switcher`.
@MainActor
final class SystemSwitcher {
    static let shared = SystemSwitcher()

    /// macOS's ⌘Tab and ⌘⇧Tab shortcuts.
    nonisolated static let shortcutIDs: [Int32] = [1, 2]

    private typealias SetEnabled = @convention(c) (Int32, Bool) -> Int32
    private typealias IsEnabled = @convention(c) (Int32) -> Bool

    nonisolated private static func function<T>(_ name: String, as: T.Type) -> T? {
        _ = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY)
        guard let p = dlsym(UnsafeMutableRawPointer(bitPattern: -2), name) else { return nil } // RTLD_DEFAULT
        return unsafeBitCast(p, to: T.self)
    }

    nonisolated private static var setEnabled: SetEnabled? { function("CGSSetSymbolicHotKeyEnabled", as: SetEnabled.self) }
    nonisolated private static var isEnabled: IsEnabled? { function("CGSIsSymbolicHotKeyEnabled", as: IsEnabled.self) }

    nonisolated static var markerURL: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("VerticalDock", isDirectory: true)
            .appendingPathComponent("switcher-restore.json")
    }

    private var watchdog: Process?

    var isAvailable: Bool { Self.setEnabled != nil && Self.isEnabled != nil }

    /// macOS's ⌘Tab is off, and not because of us: another switcher app has
    /// it, and that app probably catches ⌘Tab before our shortcut can.
    var isHeldByAnotherApp: Bool {
        guard let isEnabled = Self.isEnabled else { return false }
        let owned = Self.ownedIDs()
        return Self.shortcutIDs.contains { !owned.contains($0) && !isEnabled($0) }
    }

    func setReplaced(_ replaced: Bool) {
        if replaced { replace() } else { _ = Self.restore() }
    }

    /// Turns off only the shortcuts that are on right now, and records them as
    /// ours before touching anything. A shortcut another app already turned off
    /// is left alone and never becomes ours, so quitting never turns it back on.
    /// Safe to call again (after wake, say): it only acts on what changed.
    private func replace() {
        guard let setEnabled = Self.setEnabled, let isEnabled = Self.isEnabled else { return }
        let onNow = Set(Self.shortcutIDs.filter { isEnabled($0) })
        let step = Self.takeover(owned: Self.ownedIDs(), onNow: onNow)
        if !step.turnOff.isEmpty {
            guard Self.saveOwned(step.owned) else { return } // Can't record it, so don't change it.
            for id in step.turnOff { _ = setEnabled(id, false) }
        }
        if !step.owned.isEmpty { startWatchdog() }
    }

    /// What a takeover does, as plain values (see `SelfTest`): turn off what's
    /// on, and own that plus whatever was already ours.
    nonisolated static func takeover(owned: Set<Int32>, onNow: Set<Int32>) -> (owned: Set<Int32>, turnOff: Set<Int32>) {
        (owned.union(onNow), onNow)
    }

    nonisolated private static func ownedIDs() -> Set<Int32> {
        guard let data = try? Data(contentsOf: markerURL),
              let ids = try? JSONDecoder().decode([Int32].self, from: data) else { return [] }
        return Set(ids)
    }

    nonisolated private static func saveOwned(_ ids: Set<Int32>) -> Bool {
        try? FileManager.default.createDirectory(at: markerURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard let data = try? JSONEncoder().encode(ids.sorted()) else { return false }
        return (try? data.write(to: markerURL, options: .atomic)) != nil
    }

    /// Turns back on what this app turned off, then forgets it. Safe to call any time.
    @discardableResult
    nonisolated static func restore() -> Bool {
        guard FileManager.default.fileExists(atPath: markerURL.path) else { return false }
        if let setEnabled { for id in ownedIDs() { _ = setEnabled(id, true) } }
        try? FileManager.default.removeItem(at: markerURL)
        return true
    }

    /// Like the Dock's watchdog: a tiny shell process that outlives a crash.
    private func startWatchdog() {
        SystemDock.claim(Self.markerURL)
        if let w = watchdog, w.isRunning { return }
        guard let exe = Bundle.main.executablePath else { return }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = [
            "-c",
            "while kill -0 \"$1\" 2>/dev/null; do sleep 1; done; \(SystemDock.ownedTest) && \"$3\" --restore-switcher",
            "verticaldock-switcher-watchdog",
            String(ProcessInfo.processInfo.processIdentifier),
            Self.markerURL.path,
            exe,
        ]
        if (try? p.run()) != nil { watchdog = p }
    }
}
