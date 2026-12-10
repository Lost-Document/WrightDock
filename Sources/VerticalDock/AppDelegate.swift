import AppKit
import Combine
import Carbon.HIToolbox

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var store: DockStore!
    private var debug: DebugChannel?
    private var controller: DockPanelController!
    private var switcher: AppSwitcher!
    private var statusItem: NSStatusItem!
    private let setup = SetupWindowController()
    private let settings = PreferencesWindowController()
    private var termSource: DispatchSourceSignal?
    private let reserver = SpaceReserver()
    private var dockedWatch: Any?
    private var backWatch: Any?
    private var backHotKey: UInt32?
    private var textSizeWatch: Any?

    func applicationDidFinishLaunching(_ notification: Notification) {
        store = DockStore()
        debug = DebugChannel(store: store)
        controller = DockPanelController(store: store)
        HotKeys.shared.register(keyCode: UInt32(kVK_Space), modifiers: UInt32(optionKey)) { [weak self] in
            self?.controller.toggleSearch()
        }
        // Rule 10b: back to the window you were in before, only with Back on,
        // so ⌥` otherwise types as usual.
        func backKey(_ on: Bool) {
            if on, backHotKey == nil {
                backHotKey = HotKeys.shared.register(keyCode: UInt32(kVK_ANSI_Grave), modifiers: UInt32(optionKey)) { [weak self] in
                    self?.store.goBack()
                }
            } else if !on, let id = backHotKey {
                HotKeys.shared.unregister(id)
                backHotKey = nil
            }
        }
        backKey(Preferences.shared.showBack)
        backWatch = Preferences.shared.$showBack.dropFirst().sink { backKey($0) }
        settings.showSetup = { [weak self] in self?.setup.show() }
        store.openSettings = { [weak self] in self?.settings.show() }
        // Accessibility is granted in System Settings, so check for it now and then.
        Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { _ in
            MainActor.assumeIsolated {
                let allowed = Windows.isAllowed
                if Preferences.shared.accessibilityAllowed != allowed { Preferences.shared.accessibilityAllowed = allowed }
                let screen = Cover.isAllowed
                if Preferences.shared.screenAllowed != screen { Preferences.shared.screenAllowed = screen }
            }
        }

        // `pkill` and logout send SIGTERM. Quit normally then, so the Dock gets restored.
        signal(SIGTERM, SIG_IGN)
        let source = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
        source.setEventHandler { NSApp.terminate(nil) }
        source.resume()
        termSource = source

        reserver.apply()
        dockedWatch = Preferences.shared.$docked.dropFirst().receive(on: RunLoop.main)
            .sink { [weak self] _ in
                self?.reserver.apply()
                SystemDock.shared.settingsChanged()
            }
        textSizeWatch = Preferences.shared.$textSize.dropFirst().removeDuplicates().receive(on: RunLoop.main)
            .sink { _ in SystemDock.shared.settingsChanged() }

        SystemDock.shared.applyPreferenceAtLaunch()
        // Registers the switcher shortcut, and turns the macOS ⌘Tab switcher off
        // (⌘Tab chosen) or back on (left over from a run that didn't clean up).
        switcher = AppSwitcher(store: store, panel: controller)
        switcher.apply()
        if !SetupWindowController.isDone { setup.show() }

        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        statusItem.button?.image = NSImage(systemSymbolName: "sidebar.left", accessibilityDescription: "Vertical Dock")
        let menu = NSMenu()
        menu.delegate = self
        statusItem.menu = menu
    }

    /// Kept short: quick actions here, every option in Settings.
    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let search = add(menu, "Search apps", #selector(search))
        search.keyEquivalent = " "
        search.keyEquivalentModifierMask = [.option]
        add(menu, "New folder", #selector(newFolder))
        add(menu, Preferences.shared.hideSystemDock ? "Show macOS Dock" : "Hide macOS Dock", #selector(toggleSystemDock))
        menu.addItem(.separator())
        add(menu, "Settings…", #selector(showSettings)).keyEquivalent = ","
        menu.addItem(.separator())
        add(menu, "Quit Vertical Dock", #selector(quit)).keyEquivalent = "q"
    }

    @discardableResult
    private func add(_ menu: NSMenu, _ title: String, _ action: Selector) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = self
        menu.addItem(item)
        return item
    }

    @objc private func search() { controller.toggleSearch() }
    @objc private func newFolder() {
        store.expanded = true
        store.newFolder()
    }
    @objc private func toggleSystemDock() { Preferences.shared.hideSystemDock.toggle() }
    @objc private func showSettings() { settings.show() }
    @objc private func quit() { NSApp.terminate(nil) }

    func applicationWillTerminate(_ notification: Notification) {
        SystemDock.shared.restore()
        SystemSwitcher.restore()
    }
}
