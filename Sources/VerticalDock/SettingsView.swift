import AppKit
import SwiftUI

// The settings window: one board of cards, every setting on it at once.
//
// To add a setting, add one row to the card it belongs to in
// `PreferencesView`:
//
//     ToggleRow("Title", "One line saying what it does.", $prefs.something)
//     ChoiceRow("Title", $prefs.choice, [(.a, "A"), (.b, "B")])
//     SettingRow("Title", note: "…") { any control }
//
// A row that only matters while another is on goes right under it, inside
// `if prefs.thatOne { … }`, with `.sub()` to set it in. A new section is a
// new `SettingsCard` in whichever column is shorter.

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
    @State private var boardHeight: CGFloat = 600

    /// Features that read or move windows, which macOS only allows with Accessibility.
    private var needsAccessibility: Bool {
        prefs.windowTitles || prefs.snapGroups || prefs.clickToMinimize || prefs.solo || prefs.docked != .off
    }

    var body: some View {
        // Taller than the screen (a small display, large text): it scrolls.
        let room = (NSScreen.main?.visibleFrame.height ?? 800) - 60
        ScrollView(.vertical) {
            HStack(alignment: .top, spacing: 14) {
                VStack(spacing: 14) {
                    lookCard
                    foldersCard
                }
                VStack(spacing: 14) {
                    windowsCard
                    switchingCard
                    systemCard
                }
            }
            .padding(16)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { boardHeight = $0 }
        }
        .scrollDisabled(boardHeight <= room)
        .frame(width: SettingsCard<EmptyView>.width * 2 + 14 + 32, height: min(boardHeight, room))
    }

    // MARK: Cards

    private var lookCard: some View {
        SettingsCard("Dock", symbol: "sidebar.left") {
            ChoiceRow("Height", $prefs.height, [(.fit, "Fits your apps"), (.full, "Full screen")])
            ChoiceRow("Keep space for it",
                      prefs.docked == .icons && !prefs.hideSystemDock
                          ? "Windows are moved out from under it. Hide the macOS Dock (System) to have macOS hold the space itself."
                          : "Windows stay out from under the dock.",
                      $prefs.docked, [(.off, "Off"), (.full, "Names"), (.icons, "Icons")])
            if prefs.docked == .off {
                ChoiceRow("When not in use", $prefs.visibility, [(.peek, "Hides"), (.full, "Stays")]).sub()
            }
            ChoiceRow("Text size", $prefs.textSize, [(.small, "Small"), (.regular, "Default"), (.large, "Large")])
            ToggleRow("App icons", prefs.docked == .icons ? "Always on while the dock is icons." : "A small icon before each name.",
                      $prefs.showIcons)
                .disabled(prefs.docked == .icons)
            ToggleRow("Pinned apps for each Space", "Each desktop has its own pinned list, and Open shows only what's on it.",
                      $prefs.pinnedPerSpace)
        }
    }

    private var foldersCard: some View {
        SettingsCard("Folders", symbol: "folder") {
            ToggleRow("Closed folders list running apps", "A closed folder still shows its apps that are running.",
                      $prefs.foldersListRunning)
            if prefs.foldersListRunning {
                ChoiceRow("Show at most", $prefs.foldersListLimit, [(1, "1"), (2, "2"), (3, "3"), (5, "5"), (0, "All")]).sub()
            }
            ToggleRow("One open at a time", "Opening a folder closes the others.", $prefs.oneFolderOpen)
            ToggleRow("Close when you leave the dock", "Folders you open close again once you're done.",
                      $prefs.foldersCloseOnLeave)
            ToggleRow("Spring open during a drag", "Hold a dragged app on a closed folder to drop it inside.",
                      $prefs.foldersSpringOpen)
        }
    }

    private var windowsCard: some View {
        SettingsCard("Windows", symbol: "macwindow.on.rectangle") {
            ToggleRow("Window titles", "Apps with two or more windows list them under their name.", $prefs.windowTitles)
            ToggleRow("Group snapped windows", "Windows snapped together share one card.", $prefs.snapGroups)
            if prefs.snapGroups {
                ToggleRow("Draw them as tiles", "Windows side by side share a line, the way they're arranged.",
                          $prefs.arrangementTiles).sub()
                ChoiceRow("Clicking one shows", $prefs.memberClick,
                          [(.whole, "All of them"), (.inPlace, "Just it, in its place"),
                           (.onOwn, "Just it, where it was alone")], style: .menu).sub()
            }
            ToggleRow("Solo", "Picking something in the dock puts every other window away. ⌥-click adds to what's out.",
                      $prefs.solo)
            ToggleRow("Click again to minimize", "A click on what's already in front puts it away.", $prefs.clickToMinimize)
            ToggleRow("Offer Undo", "After the dock moves several windows, a line says so, with Undo (⌘Z).", $prefs.offerUndo)
        }
    }

    private var switchingCard: some View {
        SettingsCard("Switching", symbol: "arrow.left.arrow.right") {
            ChoiceRow("App switcher", switcherNote.text, $prefs.switcherShortcut,
                      [(.off, "Off"), (.optionTab, "⌥Tab"), (.commandTab, "⌘Tab")], noteColor: switcherNote.color)
            if prefs.switcherShortcut != .off {
                ToggleRow("Brings back groups and layouts", "Choosing a window that's in one brings all of it back.",
                          $prefs.switchBack).sub()
            }
            ToggleRow("Back", "A row at the top, and ⌥`, return to the window you were in before.", $prefs.showBack)
        }
    }

    private var systemCard: some View {
        SettingsCard("System", symbol: "gearshape") {
            ToggleRow("Hide the macOS Dock", "While Vertical Dock runs. Quitting always brings it back.", $prefs.hideSystemDock)
            ToggleRow("Open at login", nil, $prefs.openAtLogin)
            SettingRow("Accessibility",
                       note: prefs.accessibilityAllowed || !needsAccessibility
                           ? "Lets the dock read window titles and move windows."
                           : "Needed by what's switched on above: allow Vertical Dock under Privacy & Security.",
                       noteColor: prefs.accessibilityAllowed || !needsAccessibility ? .secondary : .orange) {
                if prefs.accessibilityAllowed {
                    Text("Allowed").foregroundStyle(.secondary)
                } else {
                    Button("Open Settings…") { Windows.openPermissionSettings() }.controlSize(.small)
                }
            }
            ToggleRow("Smooth motion", "Windows the dock moves, resizes or puts away dissolve into place; you never see them slide.",
                      $prefs.smoothMotion)
            if prefs.smoothMotion {
                SettingRow("Screen Recording",
                           note: prefs.screenAllowed
                               ? "Lets the dock take the picture that dissolves away. Nothing is saved or sent."
                               : "Needed for smooth motion: allow Vertical Dock under Privacy & Security, then reopen it.",
                           noteColor: prefs.screenAllowed ? .secondary : .orange) {
                    if prefs.screenAllowed {
                        Text("Allowed").foregroundStyle(.secondary)
                    } else {
                        Button("Allow…") {
                            Cover.requestPermission()
                            Cover.openPermissionSettings()
                        }.controlSize(.small)
                    }
                }.sub()
            }
            SettingRow("Setup and permissions") {
                Button("Run setup again…", action: showSetup).controlSize(.small)
            }
        }
    }

    /// What's under the switcher's shortcut: a problem, a warning, or how it works.
    private var switcherNote: (text: String?, color: Color) {
        if let problem = prefs.switcherProblem { return (problem, .red) }
        if let note = prefs.switcherNote { return (note, .orange) }
        switch prefs.switcherShortcut {
        case .off: return (nil, .secondary)
        case .commandTab: return ("Replaces the macOS switcher while Vertical Dock runs.", .secondary)
        case .optionTab: return ("Hold ⌥, tap Tab to move down, or a letter to jump.", .secondary)
        }
    }
}

// MARK: The board's pieces

/// One section of the board: a heading and its rows.
struct SettingsCard<Content: View>: View {
    static var width: CGFloat { 372 }
    let title: String
    let symbol: String
    @ViewBuilder var content: Content

    init(_ title: String, symbol: String, @ViewBuilder content: () -> Content) {
        self.title = title
        self.symbol = symbol
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            Label(title, systemImage: symbol)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.secondary)
            content
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .frame(width: Self.width, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.primary.opacity(0.045)))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.primary.opacity(0.07), lineWidth: 0.5))
    }
}

/// A setting: its name and one line about it on the left, its control on the right.
struct SettingRow<Control: View>: View {
    let title: String
    var note: String?
    var noteColor: Color = .secondary
    @ViewBuilder var control: Control
    @Environment(\.isEnabled) private var enabled

    init(_ title: String, note: String? = nil, noteColor: Color = .secondary, @ViewBuilder control: () -> Control) {
        self.title = title
        self.note = note
        self.noteColor = noteColor
        self.control = control()
    }

    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.system(size: 13)).foregroundStyle(enabled ? .primary : .secondary)
                if let note {
                    Text(note)
                        .font(.system(size: 11))
                        .foregroundStyle(noteColor)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 0)
            control
        }
    }
}

/// An on/off setting.
struct ToggleRow: View {
    let title: String
    let note: String?
    @Binding var isOn: Bool

    init(_ title: String, _ note: String?, _ isOn: Binding<Bool>) {
        self.title = title
        self.note = note
        _isOn = isOn
    }

    var body: some View {
        SettingRow(title, note: note) {
            Toggle(title, isOn: $isOn).labelsHidden().toggleStyle(.switch).controlSize(.small)
        }
    }
}

/// A setting with a few named choices: side by side, or in a menu when
/// their names are long.
struct ChoiceRow<Value: Hashable>: View {
    enum Style { case segmented, menu }
    let title: String
    let note: String?
    @Binding var selection: Value
    let options: [(value: Value, name: String)]
    var style = Style.segmented
    var noteColor = Color.secondary

    init(_ title: String, _ selection: Binding<Value>, _ options: [(Value, String)], style: Style = .segmented) {
        self.init(title, nil, selection, options, style: style)
    }

    init(_ title: String, _ note: String?, _ selection: Binding<Value>, _ options: [(Value, String)],
         style: Style = .segmented, noteColor: Color = .secondary) {
        self.title = title
        self.note = note
        _selection = selection
        self.options = options.map { (value: $0.0, name: $0.1) }
        self.style = style
        self.noteColor = noteColor
    }

    var body: some View {
        SettingRow(title, note: note, noteColor: noteColor) {
            let picker = Picker(title, selection: $selection) {
                ForEach(options, id: \.value) { Text($0.name).tag($0.value) }
            }
            .labelsHidden()
            .controlSize(.small)
            .fixedSize()
            if style == .menu { picker.pickerStyle(.menu) } else { picker.pickerStyle(.segmented) }
        }
    }
}

extension View {
    /// A row that belongs to the one above it: set in, under it.
    func sub() -> some View { padding(.leading, 14) }
}
