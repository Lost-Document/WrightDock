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
/// computed when another part of the system owns it), then one row in a card
/// on the settings board (`SettingsView.swift`). Anything that must react
/// observes `Preferences.shared`.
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
        static let foldersListRunning = "foldersListRunning"
        static let oneFolderOpen = "oneFolderOpen"
        static let foldersCloseOnLeave = "foldersCloseOnLeave"
        static let foldersSpringOpen = "foldersSpringOpen"
        static let foldersListLimit = "foldersListLimit"
        static let arrangementTiles = "arrangementTiles"
        static let solo = "solo"
        static let smoothMotion = "smoothMotion"
    }

    /// Smooth motion (BEHAVIOUR.md rule 23): the dock hides the moving and
    /// resizing of windows behind a dissolve. Needs Screen Recording. Off by default.
    @Published var smoothMotion: Bool {
        didSet { UserDefaults.standard.set(smoothMotion, forKey: Key.smoothMotion) }
    }

    /// Whether macOS currently allows Screen Recording. Checked with Accessibility.
    @Published var screenAllowed = Cover.isAllowed

    /// A pick in the dock puts every other window away (BEHAVIOUR.md rule
    /// 22). Off by default.
    @Published var solo: Bool {
        didSet { UserDefaults.standard.set(solo, forKey: Key.solo) }
    }

    /// Group and layout cards draw their windows as they're arranged
    /// (BEHAVIOUR.md rule 21). Off by default.
    @Published var arrangementTiles: Bool {
        didSet { UserDefaults.standard.set(arrangementTiles, forKey: Key.arrangementTiles) }
    }

    /// A drag resting on a closed folder's heading springs it open (20l).
    /// On by default.
    @Published var foldersSpringOpen: Bool {
        didSet { UserDefaults.standard.set(foldersSpringOpen, forKey: Key.foldersSpringOpen) }
    }

    /// A closed folder keeps the rows of its running apps (BEHAVIOUR.md 20e).
    /// Off by default.
    @Published var foldersListRunning: Bool {
        didSet { UserDefaults.standard.set(foldersListRunning, forKey: Key.foldersListRunning) }
    }

    /// How many running apps a closed folder lists at most (20e). 0, the
    /// default, is all of them.
    @Published var foldersListLimit: Int {
        didSet { UserDefaults.standard.set(foldersListLimit, forKey: Key.foldersListLimit) }
    }

    /// Opening a folder closes the others (20f). Off by default.
    @Published var oneFolderOpen: Bool {
        didSet { UserDefaults.standard.set(oneFolderOpen, forKey: Key.oneFolderOpen) }
    }

    /// Open folders close once you've left the dock (20g). Off by default.
    @Published var foldersCloseOnLeave: Bool {
        didSet { UserDefaults.standard.set(foldersCloseOnLeave, forKey: Key.foldersCloseOnLeave) }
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
        foldersListRunning = d.bool(forKey: Key.foldersListRunning)
        foldersListLimit = max(d.integer(forKey: Key.foldersListLimit), 0)
        oneFolderOpen = d.bool(forKey: Key.oneFolderOpen)
        foldersCloseOnLeave = d.bool(forKey: Key.foldersCloseOnLeave)
        arrangementTiles = d.bool(forKey: Key.arrangementTiles)
        solo = d.bool(forKey: Key.solo)
        smoothMotion = d.bool(forKey: Key.smoothMotion)
        foldersSpringOpen = d.object(forKey: Key.foldersSpringOpen) as? Bool ?? true
        memberClick = MemberClick(rawValue: d.string(forKey: Key.memberClick) ?? "") ?? .whole
    }
}
