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

enum DockEdge: String, CaseIterable {
    case left, right

    var label: String { self == .left ? "Left" : "Right" }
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

/// How much air each row has.
enum Density: String, CaseIterable {
    case compact, regular, roomy

    var label: String { rawValue.capitalized }
}

/// How wide the open dock is.
enum DockWidth: String, CaseIterable {
    case narrow, regular, wide

    var label: String { rawValue.capitalized }
}

/// The space left around windows the dock arranges.
enum Gap: String, CaseIterable {
    case none, small, large

    var label: String { rawValue.capitalized }
    var points: CGFloat { self == .none ? 0 : (self == .small ? 8 : 16) }
}

/// Sizes that follow the text size, the row spacing and the width.
struct Metrics: Equatable {
    var font: CGFloat
    var row: CGFloat
    var icon: CGFloat
    var fullWidth: CGFloat
    let pad: CGFloat = 14

    init(_ size: TextSize, density: Density = .regular, width: DockWidth = .regular) {
        switch size {
        case .small: (font, row, icon) = (12, 26, 18)
        case .regular: (font, row, icon) = (13, 30, 22)
        case .large: (font, row, icon) = (15, 34, 26)
        }
        row += density == .compact ? -4 : (density == .roomy ? 5 : 0)
        fullWidth = (width == .narrow ? 100 : (width == .wide ? 230 : 150)) + font * 8
    }

    var stripWidth: CGFloat { icon + pad * 2 }
    var windowRow: CGFloat { row - 6 }
    /// Names start just past the strip, so the strip shows icons and nothing else.
    var textX: CGFloat { stripWidth + 2 }
    var searchHeight: CGFloat { row + 14 }
}

/// Your choices, kept in the app's defaults under "v2." names.
final class Settings: ObservableObject {
    static let shared = Settings()
    static let changed = Notification.Name("VerticalDockSettingsChanged")

    private let defaults = UserDefaults.standard

    @Published var mode: DockMode { didSet { save("mode", mode.rawValue) } }
    @Published var openOnHover: Bool { didSet { save("openOnHover", openOnHover) } }
    /// Closing an app's last window with its red button quits the app.
    @Published var redQuits: Bool { didSet { save("redQuits", redQuits) } }
    /// The green button fills the screen; it doesn't make a desktop of its own.
    @Published var greenFills: Bool { didSet { save("greenFills", greenFills) } }
    /// Apps whose green button stays macOS's own, by path.
    @Published var fullScreenApps: [String] { didSet { save("fullScreenApps", fullScreenApps) } }
    /// The green button is being answered here now.
    @Published var greenActive = false
    @Published var edge: DockEdge { didSet { save("edge", edge.rawValue) } }
    @Published var textSize: TextSize { didSet { save("textSize", textSize.rawValue) } }
    @Published var showWindows: Bool { didSet { save("showWindows", showWindows) } }
    @Published var clickAgainPutsAway: Bool { didSet { save("clickAgainPutsAway", clickAgainPutsAway) } }
    @Published var solo: Bool { didSet { save("solo", solo) } }
    @Published var soloFollows: Bool { didSet { save("soloFollows", soloFollows) } }
    @Published var hideSystemDock: Bool { didSet { save("hideSystemDock", hideSystemDock) } }
    @Published var keepSpace: Bool { didSet { save("keepSpace", keepSpace) } }
    @Published var back: Bool { didSet { save("back", back) } }
    @Published var switcher: SwitcherKey { didSet { save("switcher", switcher.rawValue) } }
    @Published var arrangeKeys: Bool { didSet { save("arrangeKeys", arrangeKeys) } }
    @Published var snap: Bool { didSet { save("snap", snap) } }
    @Published var makeRoom: Bool { didSet { save("makeRoom", makeRoom) } }
    /// ⌥-click puts an app in a tile beside what's out; off, it only comes out.
    @Published var tileAdded: Bool { didSet { save("tileAdded", tileAdded) } }
    /// Bars between a split's panes.
    @Published var handles: Bool { didSet { save("handles", handles) } }
    @Published var gap: Gap { didSet { save("gap", gap.rawValue) } }
    @Published var density: Density { didSet { save("density", density.rawValue) } }
    @Published var width: DockWidth { didSet { save("width", width.rawValue) } }
    @Published var translucent: Bool { didSet { save("translucent", translucent) } }
    /// Which arranging keys another app already holds, if any.
    @Published var arrangeProblem: String?
    @Published var accessAllowed = AXIsProcessTrusted()
    /// Why the switcher isn't working, if it isn't.
    @Published var switcherProblem: String?

    var metrics: Metrics { Metrics(textSize, density: density, width: width) }
    var debug: Bool { defaults.bool(forKey: "v2.debug") }

    private init() {
        let d = defaults
        d.register(defaults: [
            "v2.mode": "strip", "v2.textSize": "regular", "v2.showWindows": true,
            "v2.clickAgainPutsAway": false, "v2.solo": false, "v2.soloFollows": true, "v2.hideSystemDock": false, "v2.keepSpace": true,
            "v2.snap": true, "v2.makeRoom": true, "v2.openOnHover": true, "v2.tileAdded": true, "v2.handles": true,
        ])
        mode = DockMode(rawValue: d.string(forKey: "v2.mode") ?? "") ?? .strip
        redQuits = d.bool(forKey: "v2.redQuits")
        greenFills = d.bool(forKey: "v2.greenFills")
        fullScreenApps = d.stringArray(forKey: "v2.fullScreenApps") ?? []
        openOnHover = d.bool(forKey: "v2.openOnHover")
        edge = DockEdge(rawValue: d.string(forKey: "v2.edge") ?? "") ?? .right
        textSize = TextSize(rawValue: d.string(forKey: "v2.textSize") ?? "") ?? .regular
        showWindows = d.bool(forKey: "v2.showWindows")
        clickAgainPutsAway = d.bool(forKey: "v2.clickAgainPutsAway")
        solo = d.bool(forKey: "v2.solo")
        soloFollows = d.bool(forKey: "v2.soloFollows")
        hideSystemDock = d.bool(forKey: "v2.hideSystemDock")
        keepSpace = d.bool(forKey: "v2.keepSpace")
        back = d.bool(forKey: "v2.back")
        switcher = SwitcherKey(rawValue: d.string(forKey: "v2.switcher") ?? "") ?? .off
        arrangeKeys = d.bool(forKey: "v2.arrangeKeys")
        snap = d.bool(forKey: "v2.snap")
        makeRoom = d.bool(forKey: "v2.makeRoom")
        tileAdded = d.bool(forKey: "v2.tileAdded")
        handles = d.bool(forKey: "v2.handles")
        gap = Gap(rawValue: d.string(forKey: "v2.gap") ?? "") ?? .none
        density = Density(rawValue: d.string(forKey: "v2.density") ?? "") ?? .regular
        width = DockWidth(rawValue: d.string(forKey: "v2.width") ?? "") ?? .regular
        translucent = d.bool(forKey: "v2.translucent")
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
