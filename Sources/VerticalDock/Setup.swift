import AppKit
import SwiftUI

@MainActor
final class SetupWindowController: NSObject, NSWindowDelegate {
    private var window: NSWindow?

    static var isDone: Bool {
        get { UserDefaults.standard.bool(forKey: "setupDone") }
        set { UserDefaults.standard.set(newValue, forKey: "setupDone") }
    }

    func show() {
        if let window {
            NSApp.activate()
            window.makeKeyAndOrderFront(nil)
            return
        }
        let view = SetupView(
            restoreCommand: SystemDock.shared.restoreCommand,
            initiallyHidden: SystemDock.shared.wantsHidden || !Self.isDone,
            applyDockChoice: { SystemDock.shared.setHidden($0) },
            finish: { [weak self] in
                Self.isDone = true
                self?.window?.close()
            }
        )
        let w = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 560, height: 580),
            styleMask: [.titled, .closable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        w.titlebarAppearsTransparent = true
        w.titleVisibility = .hidden
        w.isMovableByWindowBackground = true
        w.isReleasedWhenClosed = false
        w.contentView = NSHostingView(rootView: view)
        w.delegate = self
        w.center()
        window = w
        NSApp.activate()
        w.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) { window = nil }
}

struct SetupView: View {
    let restoreCommand: String
    let applyDockChoice: (Bool) -> Void
    let finish: () -> Void

    @State private var page = 0
    @State private var hideDock: Bool
    @State private var understood = false
    @State private var copied = false
    private let pageCount = 4

    init(restoreCommand: String, initiallyHidden: Bool,
         applyDockChoice: @escaping (Bool) -> Void, finish: @escaping () -> Void) {
        self.restoreCommand = restoreCommand
        self.applyDockChoice = applyDockChoice
        self.finish = finish
        _hideDock = State(initialValue: initiallyHidden)
    }

    var body: some View {
        VStack(spacing: 0) {
            Group {
                switch page {
                case 0: welcome
                case 1: permissions
                case 2: dockChoice
                default: done
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .padding(.horizontal, 40)
            .padding(.top, 44)

            Divider()
            footer
        }
        .frame(width: 560, height: 580)
    }

    // MARK: Pages

    private var welcome: some View {
        VStack(alignment: .leading, spacing: 18) {
            title("Welcome to Vertical Dock")
            bodyText("A text-only dock on the left edge of your screen. Apps are listed by name, so you read down a list instead of hunting for icons.")
            preview
            VStack(alignment: .leading, spacing: 12) {
                tip("cursorarrow.motionlines", "Move the pointer to the left edge of the screen to open the dock.")
                tip("magnifyingglass", "Press ⌥Space to search every app by name.")
                tip("folder", "Drag names to reorder them. Drop one on a folder to group it.")
            }
        }
    }

    private var preview: some View {
        VStack(alignment: .leading, spacing: 5) {
            ForEach(Array(["Finder", "Firefox", "Mail", "Terminal"].enumerated()), id: \.offset) { i, name in
                HStack(spacing: 8) {
                    RoundedRectangle(cornerRadius: 1.5)
                        .fill(i == 0 ? Color.primary : (i == 3 ? Color.secondary : Color.clear))
                        .frame(width: 3, height: i == 0 ? 16 : 12)
                    Text(name)
                        .font(.system(size: 13, weight: i == 0 ? .medium : .regular))
                        .foregroundStyle(i == 2 ? HierarchicalShapeStyle.secondary : .primary)
                }
            }
        }
        .padding(.vertical, 12)
        .padding(.trailing, 40)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.05)))
    }

    private var permissions: some View {
        VStack(alignment: .leading, spacing: 18) {
            title("No permissions needed")
            bodyText("Vertical Dock works without access to your screen, your keyboard, or other apps, so macOS won't ask you to approve anything.")
            VStack(spacing: 0) {
                permissionRow("Screen Recording", "Not used")
                permissionRow("Accessibility", "Not used")
                permissionRow("Input Monitoring", "Not used")
                permissionRow("Files", "Only reads your Applications folders to list apps", last: true)
            }
            .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.05)))
            footnote("The ⌥Space shortcut uses the standard macOS shortcut system, which doesn't need Input Monitoring. If a future feature needs a permission, this screen will explain it first.")
        }
    }

    private var dockChoice: some View {
        VStack(alignment: .leading, spacing: 14) {
            title("The macOS Dock")
            bodyText("Two docks get in each other's way. Vertical Dock can hide the macOS Dock while it's running.")
            Picker("", selection: $hideDock) {
                Text("Hide the macOS Dock (recommended)").tag(true)
                Text("Keep both docks").tag(false)
            }
            .pickerStyle(.radioGroup)
            .labelsHidden()

            if hideDock {
                section("What changes") {
                    bodyText("Dock auto-hide turns on with a very long delay, so the Dock stays out of sight. It also moves to the left edge at its smallest size, behind Vertical Dock, so windows minimize toward it. Mission Control always shows the Dock, so you'll see a thin strip there. Your current Dock settings are saved first.")
                }
                section("Getting it back") {
                    VStack(alignment: .leading, spacing: 4) {
                        bullet("Quit Vertical Dock. Your Dock settings come back right away.")
                        bullet("If Vertical Dock crashes, a small helper puts them back.")
                        bullet("Or choose Show macOS Dock from the menu bar icon.")
                    }
                    footnote("If all else fails, run this in Terminal:")
                    HStack(spacing: 8) {
                        Text(restoreCommand)
                            .font(.system(size: 11, design: .monospaced))
                            .textSelection(.enabled)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Spacer(minLength: 4)
                        Button(copied ? "Copied" : "Copy") {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(restoreCommand, forType: .string)
                            copied = true
                        }
                        .controlSize(.small)
                    }
                    .padding(8)
                    .background(RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(0.06)))
                }
                Toggle("I understand that Vertical Dock changes these Dock settings, and that it's early software.", isOn: $understood)
                    .toggleStyle(.checkbox)
                    .font(.system(size: 12))
            }
        }
    }

    private var done: some View {
        VStack(alignment: .leading, spacing: 18) {
            title("You're set")
            bodyText(hideDock
                ? "The macOS Dock is hidden. Quit Vertical Dock any time to bring it back."
                : "Both docks stay visible. You can hide the macOS Dock later in Settings.")
            VStack(alignment: .leading, spacing: 12) {
                tip("cursorarrow.motionlines", "Move the pointer to the left edge to open the dock.")
                tip("magnifyingglass", "Press ⌥Space to search.")
                tip("sidebar.left", "Every option is in Settings, in the menu bar icon.")
            }
        }
    }

    // MARK: Footer

    private var footer: some View {
        HStack {
            HStack(spacing: 6) {
                ForEach(0..<pageCount, id: \.self) { i in
                    Circle()
                        .fill(i == page ? Color.primary : Color.secondary.opacity(0.35))
                        .frame(width: 6, height: 6)
                }
            }
            Spacer()
            if page > 0 && page < pageCount - 1 {
                Button("Back") { page -= 1 }
            }
            Button(page == pageCount - 1 ? "Start using Vertical Dock" : "Continue") { next() }
                .keyboardShortcut(.defaultAction)
                .disabled(page == 2 && hideDock && !understood)
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 16)
    }

    private func next() {
        if page == 2 { applyDockChoice(hideDock) }
        if page == pageCount - 1 {
            finish()
        } else {
            page += 1
        }
    }

    // MARK: Pieces

    private func title(_ s: String) -> some View {
        Text(s).font(.system(size: 24, weight: .semibold))
    }

    private func bodyText(_ s: String) -> some View {
        Text(s).font(.system(size: 13)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }

    private func footnote(_ s: String) -> some View {
        Text(s).font(.system(size: 11)).foregroundStyle(.tertiary).fixedSize(horizontal: false, vertical: true)
    }

    private func tip(_ symbol: String, _ s: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: symbol).frame(width: 18).foregroundStyle(.secondary)
            Text(s).font(.system(size: 13)).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func bullet(_ s: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text("•").foregroundStyle(.tertiary)
            Text(s).font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func section<Content: View>(_ heading: String, @ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(heading).font(.system(size: 12, weight: .semibold))
            content()
        }
    }

    private func permissionRow(_ name: String, _ status: String, last: Bool = false) -> some View {
        VStack(spacing: 0) {
            HStack {
                Text(name).font(.system(size: 13))
                Spacer()
                Text(status).font(.system(size: 12)).foregroundStyle(.secondary).multilineTextAlignment(.trailing)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            if !last { Divider().padding(.leading, 12) }
        }
    }
}
