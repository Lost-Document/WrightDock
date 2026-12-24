import AppKit
import Carbon.HIToolbox
import DockCore

/// The menu bar icon and its menu: what you'd want without opening the dock.
/// The menu is made again each time it opens, so it says how things are now.
final class MenuBar: NSObject, NSMenuDelegate {
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    private let store = Store.shared
    private let settings = Settings.shared

    override init() {
        super.init()
        showIcon()
        Updates.shared.onChange = { [weak self] in self?.showIcon() }
        let menu = NSMenu()
        menu.autoenablesItems = false
        menu.delegate = self
        item.menu = menu
    }

    /// The mark, or an arrow while a new version is waiting.
    private func showIcon() {
        item.button?.image = Updates.shared.waiting
            ? NSImage(systemSymbolName: "arrow.down.circle.fill", accessibilityDescription: "Vertical Dock, update available")
            : Self.icon()
    }

    /// The brand mark as a template, so macOS colours it for the menu bar.
    private static func icon() -> NSImage {
        let image = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { bounds in
            let square = bounds.insetBy(dx: 1.5, dy: 1.5)
            NSColor.black.setFill()
            for part in BrandMark.rows + [BrandMark.bar] {
                let r = BrandMark.place(part, in: square)
                let radius = min(r.width, r.height) / 2
                NSBezierPath(roundedRect: r, xRadius: radius, yRadius: radius).fill()
            }
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "Vertical Dock"
        return image
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        @discardableResult
        func add(_ title: String, key: String = "", _ modifiers: NSEvent.ModifierFlags = .command,
                 on: Bool = false, to target: NSMenu? = nil, _ action: @escaping () -> Void) -> NSMenuItem {
            let item = ActionItem(title, action)
            item.keyEquivalent = key
            item.keyEquivalentModifierMask = modifiers
            item.state = on ? .on : .off
            (target ?? menu).addItem(item)
            return item
        }
        func submenu(_ title: String, _ fill: (NSMenu) -> Void) {
            let parent = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            let sub = NSMenu()
            sub.autoenablesItems = false
            fill(sub)
            parent.submenu = sub
            menu.addItem(parent)
        }

        if !settings.accessAllowed {
            add("Allow Accessibility…") {
                AX.prompt()
                AX.openSettings()
            }.image = NSImage(systemSymbolName: "exclamationmark.triangle.fill", accessibilityDescription: nil)
            menu.addItem(.separator())
        }

        add("Search", key: " ", .option) { DockController.shared.toggleSearch() }
        for row in store.rows {
            guard case .action(let action, _) = row.kind, action == .showDesktop || action == .bringBack else { continue }
            add(action == .bringBack ? "Bring Windows Back" : "Show Desktop") { [store] in store.pick(row) }
        }
        menu.addItem(.separator())

        add("Solo", on: settings.solo) { [settings] in settings.solo.toggle() }
        if settings.accessAllowed {
            submenu("Arrange Front Window") { sub in
                // The keys are shown only while they work.
                let keys: [String: String] = settings.arrangeKeys ? [
                    "Left Half": Self.arrow(NSLeftArrowFunctionKey), "Right Half": Self.arrow(NSRightArrowFunctionKey),
                    "Fill": "\r",
                ] : [:]
                for (i, (name, box)) in Arrange.named.enumerated() {
                    if i == 3 || i == 5 || i == 9 || i == 14 { sub.addItem(.separator()) }
                    add(name, key: keys[name] ?? "", [.control, .option], to: sub) { [store] in store.tileFront(box) }
                }
            }
            add("Save Windows as Layout…") { DockController.shared.saveLayoutByAsking() }
        }
        menu.addItem(.separator())

        menu.addItem(.sectionHeader(title: "Dock"))
        for mode in DockMode.allCases {
            add(mode.label, on: settings.mode == mode) { [settings] in settings.mode = mode }
        }
        submenu("Screen Edge") { sub in
            for edge in DockEdge.allCases {
                add(edge.label, on: settings.edge == edge, to: sub) { [settings] in settings.edge = edge }
            }
        }
        add("Hide the macOS Dock", on: settings.hideSystemDock) { [settings] in settings.hideSystemDock.toggle() }
        menu.addItem(.separator())

        add("Open at Login", on: settings.opensAtLogin) { [settings] in settings.opensAtLogin.toggle() }
        add("Settings…", key: ",") { SettingsWindow.show() }
        add(Updates.shared.menuTitle) { Updates.shared.act() }
        add("About Vertical Dock") {
            NSApp.activate(ignoringOtherApps: true)
            let centred = NSMutableParagraphStyle()
            centred.alignment = .center
            NSApp.orderFrontStandardAboutPanel(options: [.credits: NSAttributedString(
                string: "The dock you read.",
                attributes: [.font: NSFont.systemFont(ofSize: NSFont.smallSystemFontSize),
                             .foregroundColor: NSColor.secondaryLabelColor, .paragraphStyle: centred])])
        }
        add("Quit Vertical Dock", key: "q") { NSApp.terminate(nil) }
    }

    private static func arrow(_ key: Int) -> String { String(UnicodeScalar(UInt16(key)).map(Character.init) ?? " ") }
}
