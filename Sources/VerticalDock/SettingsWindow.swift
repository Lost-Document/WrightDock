import AppKit
import SwiftUI

/// Settings, in an ordinary window (SwiftUI is fine there; the dock itself is AppKit).
enum SettingsWindow {
    private static var window: NSWindow?

    static func show() {
        if window == nil {
            let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 460, height: 560),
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
        Form {
            Section("Dock") {
                Picker("When not in use", selection: $settings.mode) {
                    ForEach(DockMode.allCases, id: \.self) { Text($0.label).tag($0) }
                }
                Picker("Text size", selection: $settings.textSize) {
                    ForEach(TextSize.allCases, id: \.self) { Text($0.label).tag($0) }
                }
            }
            Section("Windows") {
                Toggle("List an app's windows under it", isOn: $settings.showWindows)
                Toggle(isOn: $settings.clickAgainPutsAway) {
                    Text("Click again puts it away")
                    Text("Clicking the app in front hides it; clicking the window in front minimizes it.")
                }
                Toggle(isOn: $settings.solo) {
                    Text("Solo")
                    Text("Picking something hides every other app. ⌥-click to add without hiding.")
                }
            }
            Section("Arranging") {
                Toggle(isOn: $settings.arrangeKeys) {
                    Text("Keys for the window in front")
                    Text(settings.arrangeProblem ?? "⌃⌥← left half, ⌃⌥→ right half, ⌃⌥Return fills the screen.")
                }
            }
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
            Section("Keys") {
                LabeledContent("Search", value: "⌥Space")
                LabeledContent("Pick a row by its letter", value: "⌥Space, then ⌥ + letter")
                LabeledContent("Move, pick, leave", value: "↑ ↓  Return  Esc")
                LabeledContent("New window of an app", value: "⌘-click")
                LabeledContent("Arrange windows", value: "Right-click a window or the dock")
            }
        }
        .formStyle(.grouped)
        .frame(width: 460)
        .fixedSize(horizontal: false, vertical: true)
    }
}
