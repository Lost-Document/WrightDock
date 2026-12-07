import AppKit
import Combine
import ServiceManagement
import SwiftUI

/// Whether the dock hides until hovered or stays on screen.
enum DockMode: String, CaseIterable { case peek, full }

/// Whether the dock keeps its own strip of the screen, so windows don't
/// cover it: off (it floats over windows), full (always shown with names), or
/// icons (an icon column that shows names on hover).
enum DockedStyle: String, CaseIterable { case off, full, icons }

/// How tall the dock is.
enum DockHeight: String, CaseIterable { case fit, full }

/// What a click on one window in a group or layout card does (BEHAVIOUR.md 2b').
enum MemberClick: String, CaseIterable { case whole, inPlace, onOwn }

/// Which keys open the app switcher, if any.
enum SwitcherShortcut: String, CaseIterable {
    case off, optionTab, commandTab

    var label: String {
        switch self {
        case .off: "Off"
        case .optionTab: "⌥Tab"
        case .commandTab: "⌘Tab"
        }
    }
}

/// Text size, with row height and icon size scaled to match.
enum TextSize: String, CaseIterable {
    case small, regular, large

    var font: CGFloat {
        switch self {
        case .small: 12
        case .regular: 13
        case .large: 15
        }
    }

    var row: CGFloat {
        switch self {
        case .small: 25
        case .regular: 28
        case .large: 32
        }
    }

    /// A little larger than the text: icon art has empty margins built in, so
    /// at the text's own size the visible icon looks smaller than the letters.
    var icon: CGFloat {
        switch self {
        case .small: 16
        case .regular: 19
        case .large: 22
        }
    }
}

/// Every user setting in one place, saved to UserDefaults.
///
/// To add a setting: add a property here (stored and saved in `didSet`, or
/// computed when another part of the system owns it), then a row in
/// `PreferencesView`. Anything that must react observes `Preferences.shared`.
@MainActor
final class Preferences: ObservableObject {
    static let shared = Preferences()

    private enum Key {
        static let visibility = "mode"
        static let height = "dockHeight"
        static let showIcons = "showIcons"
        static let textSize = "textSize"
        static let switcher = "switcherShortcut"
        static let pinnedPerSpace = "pinnedPerSpace"
        static let windowTitles = "windowTitles"
        static let docked = "docked"
        static let snapGroups = "snapGroups"
        static let clickToMinimize = "clickToMinimize"
        static let offerUndo = "offerUndo"
        static let showBack = "showBack"
        static let memberClick = "memberClick"
        static let switchBack = "switchBack"
    }

    @Published var memberClick: MemberClick {
        didSet { UserDefaults.standard.set(memberClick.rawValue, forKey: Key.memberClick) }
    }

    /// The switcher brings back a pick's group or layout (BEHAVIOUR.md
    /// rule 19). Off by default.
    @Published var switchBack: Bool {
        didSet { UserDefaults.standard.set(switchBack, forKey: Key.switchBack) }
    }

    /// A Back row at the top of the dock and ⌥` (BEHAVIOUR.md rule 10).
    /// Off by default.
    @Published var showBack: Bool {
        didSet { UserDefaults.standard.set(showBack, forKey: Key.showBack) }
    }

    /// After the dock moves or puts away several windows, say so beside it
    /// with Undo (BEHAVIOUR.md rule 8). Off by default.
    @Published var offerUndo: Bool {
        didSet { UserDefaults.standard.set(offerUndo, forKey: Key.offerUndo) }
    }

    /// Keeps a strip of the screen for the dock. Moving windows out of it
    /// needs Accessibility.
    @Published var docked: DockedStyle {
        didSet {
            UserDefaults.standard.set(docked.rawValue, forKey: Key.docked)
            if docked != .off && !Windows.isAllowed { Windows.requestPermission() }
        }
    }

    /// List window titles under apps with two or more windows, and switch
    /// Spaces from the Desktop row. Off by default: needs Accessibility.
    @Published var windowTitles: Bool {
        didSet {
            UserDefaults.standard.set(windowTitles, forKey: Key.windowTitles)
            if windowTitles && !Windows.isAllowed { Windows.requestPermission() }
        }
    }

    /// Windows snapped side by side become one row that shows and minimizes
    /// them together. On by default; needs Accessibility.
    @Published var snapGroups: Bool {
        didSet {
            UserDefaults.standard.set(snapGroups, forKey: Key.snapGroups)
            if snapGroups && !Windows.isAllowed { Windows.requestPermission() }
        }
    }

    /// Clicking a window, a one-window app, or a group that's already in
    /// front minimizes it, as on Windows. Off by default.
    @Published var clickToMinimize: Bool {
        didSet { UserDefaults.standard.set(clickToMinimize, forKey: Key.clickToMinimize) }
    }

    /// Whether macOS currently allows Accessibility. Checked every few seconds,
    /// since it changes in System Settings, not here.
    @Published var accessibilityAllowed = Windows.isAllowed

    /// Each Space (desktop) has its own pinned apps, and Open shows only apps
    /// with windows on the Space in front. On by default.
    @Published var pinnedPerSpace: Bool {
        didSet { UserDefaults.standard.set(pinnedPerSpace, forKey: Key.pinnedPerSpace) }
    }

    /// Off by default. ⌘Tab also turns off the macOS switcher while Vertical Dock runs.
    @Published var switcherShortcut: SwitcherShortcut {
        didSet { UserDefaults.standard.set(switcherShortcut.rawValue, forKey: Key.switcher) }
    }

    /// Why the chosen switcher shortcut isn't working, if it isn't. Not saved.
    @Published var switcherProblem: String?
    /// A softer warning: the shortcut works, but another app may be answering it first.
    @Published var switcherNote: String?

    @Published var textSize: TextSize {
        didSet { UserDefaults.standard.set(textSize.rawValue, forKey: Key.textSize) }
    }

    /// Small app icons before each name, sized to the text.
    @Published var showIcons: Bool {
        didSet { UserDefaults.standard.set(showIcons, forKey: Key.showIcons) }
    }
    /// Icons mode is built from icons, so it always shows them.
    var iconsShown: Bool { showIcons || docked == .icons }

    @Published var visibility: DockMode {
        didSet { UserDefaults.standard.set(visibility.rawValue, forKey: Key.visibility) }
    }

    @Published var height: DockHeight {
        didSet { UserDefaults.standard.set(height.rawValue, forKey: Key.height) }
    }

    /// Owned by `SystemDock`, which also saves and restores the Dock's settings.
    var hideSystemDock: Bool {
        get { SystemDock.shared.wantsHidden }
        set {
            objectWillChange.send()
            SystemDock.shared.setHidden(newValue)
        }
    }

    /// Owned by macOS (Login Items).
    var openAtLogin: Bool {
        get { SMAppService.mainApp.status == .enabled }
        set {
            objectWillChange.send()
            do {
                if newValue { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            } catch {
                let alert = NSAlert()
                alert.messageText = "Couldn't change Open at login"
                alert.informativeText = error.localizedDescription
                alert.runModal()
            }
        }
    }

    private init() {
        let d = UserDefaults.standard
        visibility = DockMode(rawValue: d.string(forKey: Key.visibility) ?? "") ?? .peek
        height = DockHeight(rawValue: d.string(forKey: Key.height) ?? "") ?? .fit
        showIcons = d.bool(forKey: Key.showIcons)
        textSize = TextSize(rawValue: d.string(forKey: Key.textSize) ?? "") ?? .regular
        switcherShortcut = SwitcherShortcut(rawValue: d.string(forKey: Key.switcher) ?? "") ?? .off
        pinnedPerSpace = d.object(forKey: Key.pinnedPerSpace) as? Bool ?? true
        windowTitles = d.bool(forKey: Key.windowTitles)
        docked = DockedStyle(rawValue: d.string(forKey: Key.docked) ?? "") ?? .off
        snapGroups = d.object(forKey: Key.snapGroups) as? Bool ?? true
        clickToMinimize = d.bool(forKey: Key.clickToMinimize)
        offerUndo = d.bool(forKey: Key.offerUndo)
        showBack = d.bool(forKey: Key.showBack)
        switchBack = d.bool(forKey: Key.switchBack)
        memberClick = MemberClick(rawValue: d.string(forKey: Key.memberClick) ?? "") ?? .whole
    }
}

// MARK: Settings window

@MainActor
final class PreferencesWindowController {
    private var window: NSWindow?
    var showSetup: () -> Void = {}

    func show() {
        if window == nil {
            let host = NSHostingController(rootView: PreferencesView(showSetup: { [weak self] in self?.showSetup() }))
            let w = NSWindow(contentViewController: host)
            w.title = "Vertical Dock Settings"
            w.styleMask = [.titled, .closable]
            w.isReleasedWhenClosed = false
            w.center()
            window = w
        }
        NSApp.activate()
        window?.makeKeyAndOrderFront(nil)
    }
}

struct PreferencesView: View {
    @ObservedObject private var prefs = Preferences.shared
    let showSetup: () -> Void

    var body: some View {
        Form {
            Section("Dock") {
                Picker("Height", selection: $prefs.height) {
                    Text("Fit to your apps").tag(DockHeight.fit)
                    Text("Full height of the screen").tag(DockHeight.full)
                }
                .pickerStyle(.radioGroup)

                Picker("Keep space for it", selection: $prefs.docked) {
                    Text("Off, floats over windows").tag(DockedStyle.off)
                    Text("Full, with names").tag(DockedStyle.full)
                    Text("Icons, names on hover").tag(DockedStyle.icons)
                }
                .pickerStyle(.radioGroup)

                if prefs.docked == .icons {
                    Text(prefs.hideSystemDock
                         ? "The macOS Dock holds this space, underneath Vertical Dock, so apps and snapping tools leave it free on their own."
                         : "Turn on Hide the macOS Dock (below) to have macOS hold this space itself. Until then, windows are moved out of it.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                if prefs.docked == .off {
                    Picker("When not in use", selection: $prefs.visibility) {
                        Text("Hide until hovered").tag(DockMode.peek)
                        Text("Always visible").tag(DockMode.full)
                    }
                    .pickerStyle(.radioGroup)
                } else if !prefs.accessibilityAllowed {
                    LabeledContent("Accessibility") {
                        Button("Open Privacy Settings…") { Windows.openPermissionSettings() }
                    }
                    Text("macOS has no way to set screen space aside for an app, so Vertical Dock moves windows out of its strip when they overlap it. That needs Accessibility.")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }

                Picker("Text size", selection: $prefs.textSize) {
                    Text("Small").tag(TextSize.small)
                    Text("Default").tag(TextSize.regular)
                    Text("Large").tag(TextSize.large)
                }
                .pickerStyle(.segmented)

                Toggle(isOn: $prefs.pinnedPerSpace) {
                    Text("Separate pinned apps for each Space")
                    Text("New Spaces start empty, and Open lists only apps with windows on the Space you're on.")
                }

                Toggle(isOn: $prefs.showIcons) {
                    Text("Show app icons")
                    Text(prefs.docked == .icons
                         ? "Always on in icons mode."
                         : "Small icons before each name, the same size as the text.")
                }
                .disabled(prefs.docked == .icons)
            }

            Section {
                Toggle(isOn: $prefs.windowTitles) {
                    Text("Show window titles")
                    Text("Apps with two or more windows on this Space list them under their name. Click one to bring it forward. Also lets you switch Spaces from the Desktop row.")
                }
                Toggle(isOn: $prefs.snapGroups) {
                    Text("Group snapped windows")
                    Text("Windows snapped side by side, by macOS or a tool like Rectangle, share one row that shows or minimizes them together. Their apps leave their usual place until the windows are moved apart.")
                }
                Toggle(isOn: $prefs.clickToMinimize) {
                    Text("Click again to minimize")
                    Text("Clicking a window, a group, or an app with one window that's already in front minimizes it, as on Windows.")
                }
                Picker("Clicking a window in a group or layout", selection: $prefs.memberClick) {
                    Text("Brings back the whole arrangement").tag(MemberClick.whole)
                    Text("Shows just that window, in its place").tag(MemberClick.inPlace)
                    Text("Shows just that window, where it was on its own").tag(MemberClick.onOwn)
                }
                .pickerStyle(.radioGroup)
                Toggle(isOn: $prefs.switchBack) {
                    Text("Switcher brings back groups and layouts")
                    Text("Choosing an app or window with ⌘Tab that's in a group or open layout brings the whole arrangement back, with it in front.")
                }
                Toggle(isOn: $prefs.showBack) {
                    Text("Back")
                    Text("A row at the top of the dock, and ⌥`, take you back to the window you were in before. Pressing again flips back.")
                }
                Toggle(isOn: $prefs.offerUndo) {
                    Text("Offer Undo")
                    Text("After the dock moves or puts away several windows, a short line beside it says what it did, with Undo (⌘Z).")
                }
                if prefs.windowTitles || prefs.snapGroups || prefs.clickToMinimize {
                    LabeledContent("Accessibility") {
                        if prefs.accessibilityAllowed {
                            Text("Allowed").foregroundStyle(.secondary)
                        } else {
                            Button("Open Privacy Settings…") { Windows.openPermissionSettings() }
                        }
                    }
                }
            } header: {
                Text("Windows")
            } footer: {
                if (prefs.windowTitles || prefs.snapGroups || prefs.clickToMinimize) && !prefs.accessibilityAllowed {
                    Text("macOS needs to allow Vertical Dock under Privacy & Security → Accessibility. It reads window titles and presses macOS's Space keys for you, nothing else.")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
            }

            Section {
                Picker("Shortcut", selection: $prefs.switcherShortcut) {
                    Text("Off").tag(SwitcherShortcut.off)
                    Text("⌥Tab").tag(SwitcherShortcut.optionTab)
                    Text("⌘Tab, instead of the macOS switcher").tag(SwitcherShortcut.commandTab)
                }
                .pickerStyle(.radioGroup)
            } header: {
                Text("App switcher")
            } footer: {
                Group {
                    if let problem = prefs.switcherProblem {
                        Text(problem).foregroundStyle(.red)
                    } else if let note = prefs.switcherNote {
                        Text(note).foregroundStyle(.orange)
                    } else if prefs.switcherShortcut == .commandTab {
                        Text("Turns off the macOS ⌘Tab switcher while Vertical Dock runs, using a setting Apple doesn't document. It comes back when you quit, switch this off, or if Vertical Dock crashes.")
                            .foregroundStyle(.secondary)
                    } else {
                        Text("Hold the keys and tap Tab to move down your open apps, ⇧Tab to move up, or a letter to jump. Let go to switch, or press Esc to cancel.")
                            .foregroundStyle(.secondary)
                    }
                }
                .font(.caption)
            }

            Section {
                Toggle("Hide the macOS Dock while Vertical Dock runs", isOn: $prefs.hideSystemDock)
            } header: {
                Text("macOS Dock")
            } footer: {
                Text("Quitting Vertical Dock always brings the macOS Dock back.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("General") {
                Toggle("Open at login", isOn: $prefs.openAtLogin)
                LabeledContent("Setup and permissions") {
                    Button("Run setup again…", action: showSetup)
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: 460)
        .fixedSize(horizontal: false, vertical: true)
    }
}
