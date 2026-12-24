import AppKit
import CoreAudio
import DockCore

/// The red button on an app's last window can quit the app (see `LastWindow`
/// for when it does and doesn't).
///
/// A press on a red button is noted; nothing happens until that window is
/// really gone. So an app can still ask to save, and if you cancel, nothing
/// follows. Then it's looked at once more a moment later, since some apps
/// close one window to open the next.
final class RedButton {
    static let shared = RedButton()

    private struct Press { var pid: pid_t; var window: CGWindowID; var button: CGRect }

    private var monitors: [Any] = []
    private let queue = DispatchQueue(label: "dev.osama.verticaldock.redbutton", qos: .userInitiated)
    private var presses = 0
    private var press: Press?
    private var letGo: CGPoint?
    /// Windows on their way out, and when to stop waiting for them.
    private var closing: [CGWindowID: (pid: pid_t, until: Date)] = [:]
    private var looking = false
    /// What was decided and how often, for `scripts/smoke.sh`: other tools can quit apps too.
    private(set) var decided = "0:none"
    private var decisions = 0

    private init() {}

    // MARK: What you've said about single apps

    private(set) var rules: [String: String] = UserDefaults.standard.dictionary(forKey: "v2.whenClosed") as? [String: String] ?? [:]

    func rule(for path: String) -> LastWindow.Rule? { rules[path].flatMap(LastWindow.Rule.init) }

    func setRule(_ rule: LastWindow.Rule?, for path: String) {
        rules[path] = rule?.rawValue
        UserDefaults.standard.set(rules, forKey: "v2.whenClosed")
        sync()
    }

    private var wanted: Bool { Settings.shared.redQuits || rules.values.contains(LastWindow.Rule.quit.rawValue) }

    /// Listens for clicks only while something could come of them.
    func sync() {
        if wanted, AX.trusted, monitors.isEmpty {
            monitors.append(NSEvent.addGlobalMonitorForEvents(matching: .leftMouseDown) { [weak self] _ in self?.down(at: Snapper.pointer()) } as Any)
            monitors.append(NSEvent.addGlobalMonitorForEvents(matching: .leftMouseUp) { [weak self] _ in self?.up(at: Snapper.pointer()) } as Any)
        } else if !wanted, !monitors.isEmpty {
            monitors.forEach(NSEvent.removeMonitor)
            monitors = []
            closing = [:]
        }
    }

    private func down(at p: CGPoint) {
        press = nil
        letGo = nil
        presses += 1
        let this = presses
        queue.async {
            guard let (pid, window, button) = AX.closeButton(at: p) else { return }
            DispatchQueue.main.async { [self] in
                guard this == presses else { return }
                press = Press(pid: pid, window: window, button: button)
                if let letGo { up(at: letGo) }
            }
        }
    }

    private func up(at p: CGPoint) {
        letGo = p
        guard let press else { return }
        self.press = nil
        if press.button.insetBy(dx: -2, dy: -2).contains(p) { willClose(press.window, of: press.pid) }
    }

    // MARK: Until it's gone

    /// A window's red button was pressed, by you or by the dock for you.
    func willClose(_ window: CGWindowID, of pid: pid_t) {
        guard wanted, pid != ProcessInfo.processInfo.processIdentifier else { return }
        closing[window] = (pid, Date().addingTimeInterval(120))
        Scanner.shared.request()
    }

    /// Called with every new reading of the windows.
    func look() {
        closing = closing.filter { $0.value.until > Date() }
        guard !closing.isEmpty, !looking else { return }
        looking = true
        let waiting = closing
        queue.async {
            let gone = waiting.filter { id, w in
                // Some apps quit by themselves with their window.
                if kill(w.pid, 0) != 0 { return true }
                return AX.windowsLeft(pid: w.pid).map { !$0.contains(id) } ?? false
            }
            DispatchQueue.main.async { [self] in
                looking = false
                for id in gone.keys { closing[id] = nil }
                for pid in Set(gone.values.map(\.pid)) {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { self.decide(pid) }
                }
                // Still there, maybe asking to save: looked at again, now and then.
                if !closing.isEmpty { DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { self.look() } }
            }
        }
    }

    private func note(_ what: String) {
        decisions += 1
        decided = "\(decisions):\(what)"
    }

    private func decide(_ pid: pid_t) {
        guard let app = NSRunningApplication(processIdentifier: pid), !app.isTerminated else {
            if Settings.shared.redQuits { Store.shared.leftEmpty(by: pid) }
            return
        }
        guard let url = app.bundleURL else { return }
        let path = Paths.canonical(url), bundle = app.bundleIdentifier ?? ""
        queue.async {
            guard let left = AX.windowsLeft(pid: pid) else { return }
            let facts = LastWindow.Facts(windowsLeft: left.count, isFinder: bundle == "com.apple.finder",
                                         inMenuBar: AX.hasMenuBarItem(pid: pid), usingAudio: Self.usesAudio(pid: pid, bundle: bundle))
            DispatchQueue.main.async { [self] in
                guard left.isEmpty else { note("windows"); return }
                let verdict = LastWindow.verdict(facts, setting: Settings.shared.redQuits, rule: rule(for: path))
                note(verdict == .quit ? "quit" : "keep")
                switch verdict {
                case .quit: app.terminate()
                case .keep(let why?): Store.shared.onNotice?("\(app.localizedName ?? "The app") stays open: \(why)")
                case .keep: break
                }
                if Settings.shared.redQuits || verdict == .quit { Store.shared.leftEmpty(by: pid) }
                Scanner.shared.request()
            }
        }
    }

    /// Playing or recording now, itself or through a helper (browsers do).
    private static func usesAudio(pid: pid_t, bundle: String) -> Bool {
        guard #available(macOS 14.2, *) else { return false }
        func address(_ s: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
            AudioObjectPropertyAddress(mSelector: s, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        }
        let system = AudioObjectID(kAudioObjectSystemObject)
        var list = address(kAudioHardwarePropertyProcessObjectList)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(system, &list, 0, nil, &size) == noErr, size > 0 else { return false }
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(system, &list, 0, nil, &size, &ids) == noErr else { return false }
        func number(_ id: AudioObjectID, _ s: AudioObjectPropertySelector) -> UInt32 {
            var a = address(s), v: UInt32 = 0, n = UInt32(MemoryLayout<UInt32>.size)
            return AudioObjectGetPropertyData(id, &a, 0, nil, &n, &v) == noErr ? v : 0
        }
        return ids.contains { id in
            guard number(id, kAudioProcessPropertyIsRunningOutput) != 0 || number(id, kAudioProcessPropertyIsRunningInput) != 0 else { return false }
            if number(id, kAudioProcessPropertyPID) == UInt32(pid) { return true }
            var a = address(kAudioProcessPropertyBundleID), name: Unmanaged<CFString>?, n = UInt32(MemoryLayout<CFString?>.size)
            guard !bundle.isEmpty, AudioObjectGetPropertyData(id, &a, 0, nil, &n, &name) == noErr, let s = name?.takeRetainedValue() as String? else { return false }
            return s == bundle || s.hasPrefix(bundle + ".")
        }
    }
}
