import AppKit
import DockCore

/// The green button fills the screen instead of making a desktop of its own
/// (see `GreenClick` for when).
///
/// The press has to be kept from the app, or the app would go full screen as
/// well, so this is an event tap and not a listener. It takes left presses
/// only, and only looks closer at one near a window's top left corner, so
/// other clicks never wait on an app. It runs on a thread of its own.
final class GreenButton {
    static let shared = GreenButton()

    private struct Press { var pid: pid_t; var window: CGWindowID; var button: CGRect; var what: GreenClick.Verdict }

    private let lock = NSLock()
    private var on = false
    private var keeps: Set<String> = []
    private var tap: CFMachPort?
    /// Only ever touched on the tap's thread.
    private var press: Press?
    /// What was done and how often, for `scripts/smoke.sh`.
    private(set) var did = "0:none"
    private var count = 0

    private init() {}

    /// Takes clicks only while the setting is on and Accessibility is allowed.
    func sync() {
        let settings = Settings.shared
        let wanted = settings.greenFills && AX.trusted
        if wanted { start() }
        lock.lock()
        on = wanted && tap != nil
        keeps = Set(settings.fullScreenApps)
        let now = on
        lock.unlock()
        if let tap { CGEvent.tapEnable(tap: tap, enable: now) }
        if settings.greenActive != now { settings.greenActive = now }
    }

    private func start() {
        guard tap == nil else { return }
        let callback: CGEventTapCallBack = { _, type, event, _ in
            let green = GreenButton.shared
            if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
                green.lock.lock(); let on = green.on; green.lock.unlock()
                if on, let tap = green.tap { CGEvent.tapEnable(tap: tap, enable: true) }
                return Unmanaged.passUnretained(event)
            }
            return green.takes(type, event) ? nil : Unmanaged.passUnretained(event)
        }
        let mask: CGEventMask = 1 << CGEventType.leftMouseDown.rawValue | 1 << CGEventType.leftMouseUp.rawValue
        guard let made = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
                                           eventsOfInterest: mask, callback: callback, userInfo: nil),
              let source = CFMachPortCreateRunLoopSource(nil, made, 0) else { return }
        tap = made
        let thread = Thread {
            CFRunLoopAddSource(CFRunLoopGetCurrent(), source, .commonModes)
            CFRunLoopRun()
        }
        thread.name = "green button"
        thread.qualityOfService = .userInteractive
        thread.start()
    }

    /// Whether this press or let-go is kept from the app.
    private func takes(_ type: CGEventType, _ event: CGEvent) -> Bool {
        let p = event.location
        if type == .leftMouseUp {
            guard let press else { return false }
            self.press = nil
            if press.button.insetBy(dx: -2, dy: -2).contains(p) { act(press) }
            return true
        }
        press = nil
        lock.lock()
        let on = self.on, keeps = self.keeps
        lock.unlock()
        guard on, Self.nearTopLeft(p), let hit = AX.fullScreenButton(at: p), hit.pid != ProcessInfo.processInfo.processIdentifier else { return false }
        let path = NSRunningApplication(processIdentifier: hit.pid)?.bundleURL.map { Paths.canonical($0) } ?? ""
        let what = GreenClick.verdict(setting: true, keeps: keeps.contains(path), option: event.flags.contains(.maskAlternate),
                                      isFullScreen: hit.isFullScreen)
        guard what != .leave else { return false }
        press = Press(pid: hit.pid, window: hit.window, button: hit.button, what: what)
        return true
    }

    /// Traffic lights are at a window's top left. Read from the window
    /// server, which answers at once whatever the app is doing.
    private static func nearTopLeft(_ p: CGPoint) -> Bool {
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        for w in list where (w[kCGWindowLayer as String] as? Int) == 0 {
            guard let b = w[kCGWindowBounds as String] as? NSDictionary, let r = CGRect(dictionaryRepresentation: b), r.contains(p) else { continue }
            return p.x - r.minX < 120 && p.y - r.minY < 64
        }
        return false
    }

    private func act(_ press: Press) {
        DispatchQueue.main.async { [self] in
            if press.what == .fullScreen {
                AX.actions.async { AX.setFullScreen(window: press.window, pid: press.pid) }
                note("fullscreen")
            } else {
                Store.shared.fillOrPutBack(window: press.window, pid: press.pid) { [self] in note($0) }
            }
        }
    }

    private func note(_ what: String) {
        count += 1
        did = "\(count):\(what)"
    }
}
