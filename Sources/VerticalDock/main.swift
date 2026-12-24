import AppKit
import Carbon.HIToolbox
import DockCore

// `VerticalDock --ctl <command>` talks to the running dock, for checking it
// from Terminal: dump, open, close, search, pick:<row id>, query:<text>.
// The running copy listens only when `defaults write dev.osama.verticaldock v2.debug -bool true`.
let ctl = Notification.Name("dev.osama.verticaldock.ctl")
if CommandLine.arguments.count >= 3, CommandLine.arguments[1] == "--ctl" {
    DistributedNotificationCenter.default().postNotificationName(ctl, object: CommandLine.arguments[2], userInfo: nil, deliverImmediately: true)
    Thread.sleep(forTimeInterval: 0.3)
    exit(0)
}

// Started by the switcher's watchdog after a crash, to give ⌘Tab back to macOS.
if CommandLine.arguments.contains("--restore-switcher") {
    SystemSwitcher.restore()
    exit(0)
}

#if DEMO
if Demo.run() { exit(0) }
#endif

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var statusItem: NSStatusItem?
    private var accessTimer: Timer?
    private var signalSources: [DispatchSourceSignal] = []

    func applicationDidFinishLaunching(_ notification: Notification) {
        // `kill`, Ctrl-C, a closed Terminal and logout all still put the macOS Dock back.
        for number in [SIGTERM, SIGINT, SIGHUP] {
            signal(number, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: number, queue: .main)
            source.setEventHandler { NSApp.terminate(nil) }
            source.resume()
            signalSources.append(source)
        }

        Store.shared.load()
        Scanner.shared.onState = { Store.shared.update($0) }
        Scanner.shared.onActivate = { Store.shared.appActivated($0) }
        Scanner.shared.onCameOut = { Store.shared.appCameOut($0) }
        DockController.shared.start()
        Scanner.shared.start()
        AppIndex.shared.refresh()
        SystemDock.shared.sync()
        AppSwitcher.shared.sync()
        NotificationCenter.default.addObserver(forName: Settings.changed, object: nil, queue: .main) { [unowned self] _ in
            SystemDock.shared.sync()
            AppSwitcher.shared.sync()
            self.syncBackKey()
            self.syncArrangeKeys()
            Snapper.shared.sync()
            RedButton.shared.sync()
            GreenButton.shared.sync()
            Store.shared.recompose()
        }
        syncBackKey()
        syncArrangeKeys()
        Snapper.shared.sync()
        RedButton.shared.sync()
        GreenButton.shared.sync()

        HotKeys.shared.register(keyCode: UInt32(kVK_Space), modifiers: UInt32(optionKey)) { DockController.shared.toggleSearch() }

        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        let menu = NSMenu()
        menu.addItem(ActionItem("Search  ⌥Space") { DockController.shared.toggleSearch() })
        menu.addItem(.separator())
        menu.addItem(ActionItem("Settings…") { SettingsWindow.show() })
        let update = ActionItem("") { Updates.shared.act() }
        menu.addItem(update)
        menu.addItem(.separator())
        menu.addItem(ActionItem("Quit Vertical Dock") { NSApp.terminate(nil) })
        item.menu = menu
        statusItem = item
        Updates.shared.onChange = {
            let waiting = Updates.shared.waiting
            update.title = Updates.shared.menuTitle
            item.button?.image = NSImage(systemSymbolName: waiting ? "arrow.down.circle.fill" : "sidebar.left",
                                         accessibilityDescription: waiting ? "Vertical Dock, update available" : "Vertical Dock")
        }
        Updates.shared.start()

        // Accessibility can be allowed (or taken away) at any time.
        if !AX.trusted { AX.prompt() }
        accessTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { _ in
            let allowed = AX.trusted
            guard allowed != Settings.shared.accessAllowed else { return }
            Settings.shared.accessAllowed = allowed
            RedButton.shared.sync()
            GreenButton.shared.sync()
            DockController.shared.coverStrip()
            Store.shared.recompose()
            Scanner.shared.request()
        }

        do {
            // Looked up for each command, so turning the default off stops it at once.
            DistributedNotificationCenter.default().addObserver(forName: ctl, object: nil, queue: .main) { note in
                guard Settings.shared.debug, let command = note.object as? String else { return }
                if command == "dump" {
                    let file = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("VerticalDock-dump.txt")
                    try? DockController.shared.describe().write(to: file, atomically: true, encoding: .utf8)
                } else {
                    DockController.shared.debug(command)
                }
            }
        }
    }

    /// ⌥` is taken only while Back is on; off, it types as usual.
    private var backKey: UInt32?

    private func syncBackKey() {
        if Settings.shared.back, backKey == nil {
            backKey = HotKeys.shared.register(keyCode: UInt32(kVK_ANSI_Grave), modifiers: UInt32(optionKey)) { Store.shared.goBack() }
        } else if !Settings.shared.back, let id = backKey {
            HotKeys.shared.unregister(id)
            backKey = nil
        }
    }

    private var arrangeIDs: [UInt32] = []
    private var arrangeOn = false

    /// The arranging keys for the window in front, only while the setting is on.
    private func syncArrangeKeys() {
        guard Settings.shared.arrangeKeys != arrangeOn else { return }
        arrangeOn = Settings.shared.arrangeKeys
        arrangeIDs.forEach(HotKeys.shared.unregister)
        arrangeIDs = []
        var problem: String?
        if arrangeOn {
            let letters = KeyboardLayout.latinKeyCodes()
            func letter(_ c: Character, _ fallback: Int) -> UInt32 { letters[c] ?? UInt32(fallback) }
            let keys: [(UInt32, String, () -> Void)] = [
                (UInt32(kVK_LeftArrow), "⌃⌥←", { Store.shared.tileFront(.left) }),
                (UInt32(kVK_RightArrow), "⌃⌥→", { Store.shared.tileFront(.right) }),
                (UInt32(kVK_UpArrow), "⌃⌥↑", { Store.shared.tileFront(Arrange.top) }),
                (UInt32(kVK_DownArrow), "⌃⌥↓", { Store.shared.tileFront(Arrange.bottom) }),
                (UInt32(kVK_Return), "⌃⌥Return", { Store.shared.tileFront(Arrange.full) }),
                (letter("c", kVK_ANSI_C), "⌃⌥C", { Store.shared.tileFront(Arrange.centre) }),
                (letter("u", kVK_ANSI_U), "⌃⌥U", { Store.shared.tileFront(Arrange.topLeft) }),
                (letter("i", kVK_ANSI_I), "⌃⌥I", { Store.shared.tileFront(Arrange.topRight) }),
                (letter("j", kVK_ANSI_J), "⌃⌥J", { Store.shared.tileFront(Arrange.bottomLeft) }),
                (letter("k", kVK_ANSI_K), "⌃⌥K", { Store.shared.tileFront(Arrange.bottomRight) }),
            ]
            var taken: [String] = []
            for (code, name, action) in keys {
                if let id = HotKeys.shared.register(keyCode: code, modifiers: UInt32(controlKey | optionKey), action) {
                    arrangeIDs.append(id)
                } else {
                    taken.append(name)
                }
            }
            if !taken.isEmpty { problem = "Another app already uses \(taken.joined(separator: ", ")). Free it there to use it here." }
        }
        if Settings.shared.arrangeProblem != problem { Settings.shared.arrangeProblem = problem }
    }

    func applicationWillTerminate(_ notification: Notification) {
        SystemDock.shared.restore()
        SystemSwitcher.restore()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        SettingsWindow.show()
        return false
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
