import AppKit
import ServiceManagement

enum DockMode: String, CaseIterable {
    case strip   // a column of icons, always there; opens when pointed at
    case hidden  // nothing until the pointer reaches the screen's edge
    case open    // always open

    var label: String {
        switch self {
        case .strip: return "Icon strip"
        case .hidden: return "Hidden"
        case .open: return "Always open"
        }
    }
}

enum SwitcherKey: String, CaseIterable {
    case off, option, command

    var label: String {
        switch self {
        case .off: return "Off"
        case .option: return "⌥Tab"
        case .command: return "⌘Tab"
        }
    }
}

enum TextSize: String, CaseIterable {
    case small, regular, large

    var label: String { rawValue.capitalized }
}

/// Sizes that follow the text size.
struct Metrics: Equatable {
    var font: CGFloat
    var row: CGFloat
    var icon: CGFloat
    let pad: CGFloat = 14

    init(_ size: TextSize) {
        switch size {
        case .small: (font, row, icon) = (12, 26, 18)
        case .regular: (font, row, icon) = (13, 30, 22)
        case .large: (font, row, icon) = (15, 34, 26)
        }
    }

    var stripWidth: CGFloat { icon + pad * 2 }
    var fullWidth: CGFloat { 150 + font * 8 }
    var windowRow: CGFloat { row - 6 }
    /// Names start just past the strip, so the strip shows icons and nothing else.
    var textX: CGFloat { stripWidth + 2 }
    var searchHeight: CGFloat { row + 14 }
}

/// Your choices, kept in the app's defaults under "v2." names (the old app's
/// own keys are left alone).
final class Settings: ObservableObject {
    static let shared = Settings()
    static let changed = Notification.Name("VerticalDockSettingsChanged")

    private let defaults = UserDefaults.standard

    @Published var mode: DockMode { didSet { save("mode", mode.rawValue) } }
    @Published var textSize: TextSize { didSet { save("textSize", textSize.rawValue) } }
    @Published var showWindows: Bool { didSet { save("showWindows", showWindows) } }
    @Published var clickAgainPutsAway: Bool { didSet { save("clickAgainPutsAway", clickAgainPutsAway) } }
    @Published var solo: Bool { didSet { save("solo", solo) } }
    @Published var hideSystemDock: Bool { didSet { save("hideSystemDock", hideSystemDock) } }
    @Published var keepSpace: Bool { didSet { save("keepSpace", keepSpace) } }
    @Published var back: Bool { didSet { save("back", back) } }
    @Published var switcher: SwitcherKey { didSet { save("switcher", switcher.rawValue) } }
    @Published var arrangeKeys: Bool { didSet { save("arrangeKeys", arrangeKeys) } }
    /// Which arranging keys another app already holds, if any.
    @Published var arrangeProblem: String?
    @Published var accessAllowed = AXIsProcessTrusted()
    /// Why the switcher isn't working, if it isn't.
    @Published var switcherProblem: String?

    var metrics: Metrics { Metrics(textSize) }
    var debug: Bool { defaults.bool(forKey: "v2.debug") }

    private init() {
        let d = defaults
        if !d.bool(forKey: "v2.imported") {
            // First run of this version: start from what the old one was set to.
            d.set(true, forKey: "v2.imported")
            let strip = d.string(forKey: "docked") == "icons"
            d.set(strip ? "strip" : (d.string(forKey: "mode") == "full" ? "open" : "hidden"), forKey: "v2.mode")
            if let size = d.string(forKey: "textSize"), TextSize(rawValue: size) != nil { d.set(size, forKey: "v2.textSize") }
            if d.object(forKey: "clickToMinimize") != nil { d.set(d.bool(forKey: "clickToMinimize"), forKey: "v2.clickAgainPutsAway") }
            if d.object(forKey: "solo") != nil { d.set(d.bool(forKey: "solo"), forKey: "v2.solo") }
            if d.object(forKey: "hideSystemDock") != nil { d.set(d.bool(forKey: "hideSystemDock"), forKey: "v2.hideSystemDock") }
        }
        if !d.bool(forKey: "v2.imported2") {
            d.set(true, forKey: "v2.imported2")
            if d.object(forKey: "showBack") != nil { d.set(d.bool(forKey: "showBack"), forKey: "v2.back") }
            switch d.string(forKey: "switcherShortcut") {
            case "commandTab": d.set("command", forKey: "v2.switcher")
            case "optionTab": d.set("option", forKey: "v2.switcher")
            default: break
            }
        }
        d.register(defaults: [
            "v2.mode": "strip", "v2.textSize": "regular", "v2.showWindows": true,
            "v2.clickAgainPutsAway": false, "v2.solo": false, "v2.hideSystemDock": false, "v2.keepSpace": true,
        ])
        mode = DockMode(rawValue: d.string(forKey: "v2.mode") ?? "") ?? .strip
        textSize = TextSize(rawValue: d.string(forKey: "v2.textSize") ?? "") ?? .regular
        showWindows = d.bool(forKey: "v2.showWindows")
        clickAgainPutsAway = d.bool(forKey: "v2.clickAgainPutsAway")
        solo = d.bool(forKey: "v2.solo")
        hideSystemDock = d.bool(forKey: "v2.hideSystemDock")
        keepSpace = d.bool(forKey: "v2.keepSpace")
        back = d.bool(forKey: "v2.back")
        switcher = SwitcherKey(rawValue: d.string(forKey: "v2.switcher") ?? "") ?? .off
        arrangeKeys = d.bool(forKey: "v2.arrangeKeys")
    }

    private func save(_ key: String, _ value: Any) {
        defaults.set(value, forKey: "v2." + key)
        // After the property has its new value, so listeners read the new one.
        DispatchQueue.main.async { NotificationCenter.default.post(name: Self.changed, object: nil) }
    }

    var opensAtLogin: Bool {
        get { SMAppService.mainApp.status == .enabled }
        set {
            do {
                if newValue { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            } catch {
                NSLog("VerticalDock: open at login: \(error.localizedDescription)")
            }
            objectWillChange.send()
        }
    }
}
