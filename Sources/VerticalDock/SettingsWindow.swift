import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Settings, in an ordinary window (SwiftUI is fine there; the dock itself is AppKit).
enum SettingsWindow {
    private static var window: NSWindow?

    static func show() {
        if window == nil {
            let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 580, height: 560),
                             styleMask: [.titled, .closable], backing: .buffered, defer: false)
            w.title = "Vertical Dock"
            w.isReleasedWhenClosed = false
            w.contentView = NSHostingView(rootView: SettingsView())
            w.center()
            window = w
        }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }
}

private struct SettingsView: View {
    @ObservedObject var settings = Settings.shared

    var body: some View {
        TabView {
            Form {
            Section("Dock") {
                Picker("When not in use", selection: $settings.mode) {
                    ForEach(DockMode.allCases, id: \.self) { Text($0.label).tag($0) }
                }
                if settings.mode == .strip {
                    Toggle(isOn: $settings.openOnHover) {
                        Text("Open when pointed at")
                        Text("Off, the strip stays a column of icons, and pointing at one shows its name. Clicks, drags and right-clicks work on it as they are; ⌥Space and the switcher still open the dock.")
                    }
                }
                Picker("Screen edge", selection: $settings.edge) {
                    ForEach(DockEdge.allCases, id: \.self) { Text($0.label).tag($0) }
                }
                .pickerStyle(.segmented)
            }
            Section("Look") {
                Picker("Text size", selection: $settings.textSize) {
                    ForEach(TextSize.allCases, id: \.self) { Text($0.label).tag($0) }
                }
                Picker("Row spacing", selection: $settings.density) {
                    ForEach(Density.allCases, id: \.self) { Text($0.label).tag($0) }
                }
                Picker("Width when open", selection: $settings.width) {
                    ForEach(DockWidth.allCases, id: \.self) { Text($0.label).tag($0) }
                }
                Toggle(isOn: $settings.translucent) {
                    Text("See-through background")
                    Text("The desktop shows faintly through the dock, like a Finder sidebar.")
                }
            }
            Section("Keys") {
                LabeledContent("Search", value: "⌥Space")
                LabeledContent("Pick a row by its letter", value: "⌥Space, then ⌥ + letter")
                LabeledContent("Move, pick, leave", value: "↑ ↓  Return  Esc")
                LabeledContent("New window of an app", value: "⌘-click")
                LabeledContent("Close a window", value: "Middle-click")
                LabeledContent("Force quit", value: "Right-click, then hold ⌥")
                LabeledContent("Arrange windows", value: "Right-click a window or the dock")
            }
            }
            .formStyle(.grouped)
            .tabItem { Label("Dock", systemImage: "sidebar.left") }
            Form {
            Section("Windows") {
                Toggle("List an app's windows under it", isOn: $settings.showWindows)
                Toggle(isOn: $settings.clickAgainPutsAway) {
                    Text("Click again puts it away")
                    Text("Clicking the app in front hides it; clicking the window in front minimizes it.")
                }
                Toggle(isOn: $settings.redQuits) {
                    Text("Red button quits an app with its last window")
                    Text("Not Finder, an app with a menu bar icon, or one that's using sound. ⌘W only closes the window. Right-click an app in the dock to decide for that one.")
                }
                Toggle(isOn: $settings.greenFills) {
                    Text("Green button fills the screen")
                    Text("The window takes the whole screen where it is, with no desktop of its own; again puts it back. ⌥-click, ⌃⌘F and the menu still go full screen.")
                }
                if settings.greenFills {
                    if settings.greenActive {
                        Label("Answering the green button", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                    } else {
                        Label("Needs Accessibility (macOS tab)", systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                    }
                    DisclosureGroup("Keep full screen in these apps") {
                        ForEach(settings.fullScreenApps, id: \.self) { path in
                            HStack {
                                Image(nsImage: NSWorkspace.shared.icon(forFile: path)).resizable().frame(width: 18, height: 18)
                                Text(AppIndex.displayName(path))
                                Spacer()
                                Button { settings.fullScreenApps.removeAll { $0 == path } } label: { Image(systemName: "minus.circle") }
                                    .buttonStyle(.borderless)
                                    .help("Its green button fills the screen again")
                            }
                        }
                        Button("Add App…") {
                            let panel = NSOpenPanel()
                            panel.directoryURL = URL(fileURLWithPath: "/Applications")
                            panel.allowedContentTypes = [.application]
                            panel.allowsMultipleSelection = true
                            panel.prompt = "Keep Full Screen"
                            guard panel.runModal() == .OK else { return }
                            for path in panel.urls.map({ Paths.canonical($0) }) where !settings.fullScreenApps.contains(path) {
                                settings.fullScreenApps.append(path)
                            }
                        }
                    }
                }
                Toggle(isOn: $settings.solo) {
                    Text("Solo")
                    Text("Picking something hides every other app, so what you pick is what's on screen. ⌥-click to add an app to what's out.")
                }
                if settings.solo {
                    Toggle(isOn: $settings.soloFollows) {
                        Text("Also for apps opened elsewhere")
                        Text("Spotlight, a launcher, ⌘Tab, a link: an app that comes out any other way counts as a pick too. Going between windows already on screen hides nothing.")
                    }
                }
            }
            Section("Splits") {
                Toggle(isOn: $settings.tileAdded) {
                    Text("Tile what you add")
                    Text("An app you ⌥-click takes empty room, or half of the biggest window, and what you've snapped stays where it is. Keep adding, up to six. Off, it comes out where it was and nothing moves.")
                }
                Toggle(isOn: $settings.handles) {
                    Text("Bars between panes")
                    Text("Drag one to size the panes on both sides. Double-click to even them out.")
                }
                LabeledContent("Make one", value: "Drag a row onto another")
                LabeledContent("Bring it out", value: "Click its heading")
                LabeledContent("One window by itself", value: "Click its row")
                LabeledContent("Swap two panes", value: "Drag one to the middle of the other")
                LabeledContent("Put one beside another", value: "Drag it to that side of the other")
                LabeledContent("Take one out", value: "Drag its window loose, or its row off the card")
            }
            Section("Arranging") {
                Toggle(isOn: $settings.snap) {
                    Text("Drag a window to a screen edge to snap it")
                    Text("Left or right edge: that half. A corner: that quarter. Top edge: the whole screen. An outline shows where it will go.")
                }
                Toggle(isOn: $settings.makeRoom) {
                    Text("Other windows make room")
                    Text("Put a window in a half or a third and the other window on screen takes the rest; two share it. In a split all of them do; hide or minimize one and the ones beside it borrow its room until it's back. Hold ⌥ to move only that window.")
                }
                Toggle(isOn: $settings.arrangeKeys) {
                    Text("Keys for the window in front")
                    Text(settings.arrangeProblem ?? "⌃⌥← and ⌃⌥→ halves (again: a third, then two thirds). ⌃⌥↑ ↓ top and bottom. ⌃⌥U I J K corners. ⌃⌥Return fills, ⌃⌥C centres.")
                }
                Picker(selection: $settings.gap) {
                    ForEach(Gap.allCases, id: \.self) { Text($0.label).tag($0) }
                } label: {
                    Text("Gap around arranged windows")
                    Text("Saved layouts keep the places they were saved with.")
                }
            }
            }
            .formStyle(.grouped)
            .tabItem { Label("Windows", systemImage: "macwindow.on.rectangle") }
            Form {
            Section("Switching") {
                Picker(selection: $settings.switcher) {
                    ForEach(SwitcherKey.allCases, id: \.self) { Text($0.label).tag($0) }
                } label: {
                    Text("App switcher in the dock")
                    Text(settings.switcherProblem ?? "Hold the key, Tab to step. ↑ ↓ reach windows, Q quits, H hides, Esc cancels. ⌘Tab replaces macOS's own while Vertical Dock runs.")
                }
                Toggle(isOn: $settings.back) {
                    Text("Back")
                    Text("⌥` returns to the window you were in before; again flips back. A Back row sits at the top of the dock.")
                }
            }
            }
            .formStyle(.grouped)
            .tabItem { Label("Switching", systemImage: "arrow.left.arrow.right") }
            Form {
            Section("macOS") {
                Toggle(isOn: $settings.hideSystemDock) {
                    Text("Hide the macOS Dock")
                    Text("Put back when Vertical Dock quits. By hand: \(SystemDock.shared.restoreCommand)")
                }
                if settings.hideSystemDock, settings.mode == .strip {
                    Toggle(isOn: $settings.keepSpace) {
                        Text("Keep screen space for the icon strip")
                        Text("Windows stay clear of the strip. The macOS Dock holds the space, out of sight underneath.")
                    }
                }
                Toggle("Open at login", isOn: Binding(get: { settings.opensAtLogin }, set: { settings.opensAtLogin = $0 }))
                LabeledContent {
                    if settings.accessAllowed {
                        Label("Allowed", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                    } else {
                        Button("Allow…") {
                            AX.prompt()
                            AX.openSettings()
                        }
                    }
                } label: {
                    Text("Accessibility")
                    Text("Needed to list, show, minimize and close windows.")
                }
            }
            }
            .formStyle(.grouped)
            .tabItem { Label("macOS", systemImage: "apple.logo") }
            AboutView()
                .tabItem { Label("About", systemImage: "info.circle") }
        }
        .padding(.top, 8)
        .frame(width: 580, height: 560)
    }
}

/// Which version this is, how it updates, and where it comes from.
private struct AboutView: View {
    @ObservedObject var updates = Updates.shared

    var body: some View {
        Form {
            Section {
                HStack(spacing: 14) {
                    Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 56, height: 56)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Vertical Dock").font(.title3.weight(.semibold))
                        Text("Version \(Links.version)").foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button(updates.buttonTitle) { updates.act() }
                }
            }
            Section("Updates") {
                Toggle(isOn: Binding(get: { updates.checks }, set: { updates.checks = $0 })) {
                    Text("Look for updates")
                    Text("Once a day, from GitHub. Nothing about you or your Mac is sent along.")
                }
                Toggle(isOn: Binding(get: { updates.installs }, set: { updates.installs = $0 })) {
                    Text("Install them by themselves")
                    Text("Downloaded in the background and put in place when Vertical Dock next quits, or right away from its menu bar icon.")
                }
                .disabled(!updates.checks)
            }
            Section("Links") {
                Link("Source code and help", destination: Links.home)
                Link("What's new", destination: Links.releases)
                Link("Report a problem", destination: Links.issues)
                if let coffee = Links.coffee { Link("Buy me a coffee ☕", destination: coffee) }
            }
        }
        .formStyle(.grouped)
    }
}
