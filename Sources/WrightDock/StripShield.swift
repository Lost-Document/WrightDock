import AppKit

/// Keeps the macOS Dock from noticing the pointer on the strip.
///
/// While it holds the strip's space, the macOS Dock is right underneath, and
/// it follows the pointer even through a window that covers it: it would show
/// the name of whichever of its own icons is at that height, beside ours.
/// There's no setting for that, so moves of the pointer over the strip are
/// kept from every app and handed to the dock here instead. Clicks, drags and
/// scrolling aren't touched, and nothing is outside the strip.
///
/// It runs on a thread of its own, so the pointer never waits on the dock.
final class StripShield {
    static let shared = StripShield()

    /// The pointer moved over the strip. Main thread.
    var onMove: (() -> Void)?

    private let lock = NSLock()
    private var area: CGRect?
    private var told = false
    private var tap: CFMachPort?

    private init() {}

    /// The strip, top left origin; nil when there's nothing to shield.
    func cover(_ rect: CGRect?) {
        lock.lock()
        let changed = area != rect
        area = rect
        lock.unlock()
        guard changed || (rect != nil && tap == nil) else { return }
        if rect != nil { start() }
        if let tap { CGEvent.tapEnable(tap: tap, enable: rect != nil) }
    }

    private func start() {
        guard tap == nil, AX.trusted else { return }
        let callback: CGEventTapCallBack = { _, type, event, _ in
            let shield = StripShield.shared
            if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
                if let tap = shield.tap { CGEvent.tapEnable(tap: tap, enable: true) }
                return Unmanaged.passUnretained(event)
            }
            return shield.keeps(event.location) ? nil : Unmanaged.passUnretained(event)
        }
        guard let made = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
                                           eventsOfInterest: 1 << CGEventType.mouseMoved.rawValue, callback: callback, userInfo: nil),
              let source = CFMachPortCreateRunLoopSource(nil, made, 0) else { return }
        tap = made
        let thread = Thread {
            CFRunLoopAddSource(CFRunLoopGetCurrent(), source, .commonModes)
            CFRunLoopRun()
        }
        thread.name = "strip shield"
        thread.qualityOfService = .userInteractive
        thread.start()
    }

    private func keeps(_ p: CGPoint) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard let area, area.contains(p) else { return false }
        if !told {
            told = true
            DispatchQueue.main.async { [self] in
                lock.lock(); told = false; lock.unlock()
                onMove?()
            }
        }
        return true
    }
}
